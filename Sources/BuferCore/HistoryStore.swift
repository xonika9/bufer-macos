import Darwin
import Dispatch
import Foundation

private struct HistoryManifest: Codable {
    var schemaVersion: Int
    var items: [ClipboardItem]
}

public enum HistoryStoreError: Error, Equatable, Sendable {
    case manifestTooLarge
    case unreadableHistoryPreserved
}

public final class HistoryStore: @unchecked Sendable {
    public static let currentSchemaVersion = 1
    private static let corruptBackupPrefix = "history"
    internal static let maxThumbnailBlobBytes = 2 * 1024 * 1024
    /// Corrupt manifest backups are kept only for a bounded window and count so they cannot
    /// block orphan-blob cleanup forever.
    internal static let corruptBackupRetentionInterval: TimeInterval = 30 * 24 * 60 * 60
    internal static let maxCorruptBackupCount = 5

    private struct LoadResult {
        let items: [ClipboardItem]
        let hasUnreadableManifest: Bool
        let didPreserveCorruptManifest: Bool
    }

    private let directoryURL: URL
    private let blobsDirectoryURL: URL
    private let historyFileURL: URL
    private let fileManager: FileManager
    private let maxManifestBytes: Int
    /// Protects the in-memory committed snapshot and clear generation only. Never held across
    /// JSON encoding, blob staging, atomic writes, or `fsync`, so readers never wait on disk I/O.
    private let lock = NSLock()
    /// Serializes every mutation from snapshot through persistence to commit. Disk I/O runs while
    /// holding this lock instead of `lock`, so in-memory readers stay responsive.
    private let mutationLock = NSLock()
    /// Serial queue for UI mutations so manifest encoding, atomic writes and `fsync` never block
    /// the main actor, while preserving call order and rollback semantics.
    private let persistenceQueue = DispatchQueue(
        label: "dev.gotacat.Bufer.HistoryStore.persistence",
        qos: .userInitiated
    )
    private let manifestEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let manifestDecoder = JSONDecoder()
    private var storedItems: [ClipboardItem]
    private var clearGeneration: UInt64 = 0
    private let hasUnreadableManifest: Bool
    private let preservedCorruptManifest: Bool
    private var inFlightStagedBlobs: Set<String> = []
    internal var onAfterStageBlobsForTesting: (() -> Void)?
    internal var onBeforeAsyncOperationForTesting: (() -> Void)?

    public convenience init(
        directoryURL: URL = BuferConstants.supportDirectoryURL(),
        fileManager: FileManager = .default,
        preserveCorruptFile: (URL, String) -> Bool = BuferPrivateStorage.preserveCorruptFile
    ) {
        self.init(
            directoryURL: directoryURL,
            fileManager: fileManager,
            preserveCorruptFile: preserveCorruptFile,
            maxManifestBytes: BuferConstants.maxHistoryManifestBytes
        )
    }

    internal init(
        directoryURL: URL = BuferConstants.supportDirectoryURL(),
        fileManager: FileManager = .default,
        preserveCorruptFile: (URL, String) -> Bool = BuferPrivateStorage.preserveCorruptFile,
        maxManifestBytes: Int
    ) {
        self.directoryURL = directoryURL
        self.blobsDirectoryURL = BuferConstants.blobsDirectoryURL(in: directoryURL)
        self.historyFileURL = BuferConstants.historyFileURL(in: directoryURL)
        self.fileManager = fileManager
        self.maxManifestBytes = maxManifestBytes
        do {
            for url in [directoryURL, blobsDirectoryURL] {
                let descriptor = try BuferConstants.openOrCreatePrivateDirectory(
                    at: url,
                    fileManager: fileManager
                )
                close(descriptor)
            }
        } catch {
            self.storedItems = []
            self.hasUnreadableManifest = true
            self.preservedCorruptManifest = false
            return
        }
        let loadResult = Self.loadItems(
            from: historyFileURL,
            decoder: manifestDecoder,
            preserveCorruptFile: preserveCorruptFile
        )
        self.storedItems = loadResult.items
        self.hasUnreadableManifest = loadResult.hasUnreadableManifest
        self.preservedCorruptManifest = loadResult.didPreserveCorruptManifest
        _ = pruneCorruptManifests(now: Date())
    }

    private func performOffMain<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            persistenceQueue.async {
                self.onBeforeAsyncOperationForTesting?()
                do {
                    continuation.resume(returning: try operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public var isStorageDegraded: Bool {
        hasUnreadableManifest
    }

    public var didPreserveCorruptManifest: Bool {
        preservedCorruptManifest
    }

    /// Whether an active (unexpired and within the retained count) backup of a damaged history
    /// file still sits beside `history.json`. Reads the support directory on every call.
    public var hasPreservedCorruptManifest: Bool {
        hasPreservedCorruptManifest(now: Date())
    }

    internal func hasPreservedCorruptManifest(now: Date) -> Bool {
        guard let backups = BuferPrivateStorage.listPreservedCorruptFiles(
            in: directoryURL,
            backupPrefix: Self.corruptBackupPrefix
        ) else {
            return false
        }
        return !Self.activeCorruptBackups(backups, now: now).isEmpty
    }

    public var items: [ClipboardItem] {
        lock.withLock { storedItems }
    }

    public func item(id: UUID) -> ClipboardItem? {
        lock.withLock { storedItems.first(where: { $0.id == id }) }
    }

    public func contains(id: UUID) -> Bool {
        lock.withLock { storedItems.contains(where: { $0.id == id }) }
    }

    public func contains(type: ClipboardItemType, contentHash: String) -> Bool {
        lock.withLock { storedItems.contains(where: { $0.type == type && $0.contentHash == contentHash }) }
    }

    public var itemCount: Int {
        lock.withLock { storedItems.count }
    }

    public var unpinnedItemCount: Int {
        lock.withLock { storedItems.count(where: { !$0.isPinned }) }
    }

    public func currentClearGeneration() -> UInt64 {
        lock.withLock { clearGeneration }
    }

    @discardableResult
    public func flush() throws -> Int {
        try mutationLock.withLock {
            let snapshot = lock.withLock { storedItems }
            try persist(snapshot)
            return snapshot.count
        }
    }

    // MARK: - Recording

    /// Records a pasteboard snapshot, deduplicating by content hash.
    /// Returns the stored item, or `nil` when the snapshot is not classifiable, an image exceeds 25 MB,
    /// or an in-flight capture predates a Clear History request.
    @discardableResult
    public func record(
        snapshot: PasteboardSnapshot,
        config: BuferConfig = .default,
        now: Date = Date(),
        expectedClearGeneration: UInt64? = nil
    ) throws -> ClipboardItem? {
        guard let classified = ContentClassifier.classify(snapshot) else {
            return nil
        }
        if let image = classified.image, image.byteSize > BuferConstants.maxImagePayloadBytes {
            return nil
        }

        return try recordClassified(
            classified,
            config: config,
            now: now,
            expectedClearGeneration: expectedClearGeneration
        )
    }

    /// Off-main async variant of `record(snapshot:config:now:expectedClearGeneration:)` for UI callers.
    @discardableResult
    public func recordAsync(
        snapshot: PasteboardSnapshot,
        config: BuferConfig = .default,
        now: Date = Date(),
        expectedClearGeneration: UInt64? = nil
    ) async throws -> ClipboardItem? {
        try await performOffMain {
            try self.record(
                snapshot: snapshot,
                config: config,
                now: now,
                expectedClearGeneration: expectedClearGeneration
            )
        }
    }

    private struct StagedBlobSlot {
        var stagedFilename: String?
        var checkedExistingFilename: String?
        var checkedExistingValid = false

        func resolvedFilename(currentExisting: String?, forceStage: Bool) -> String? {
            if let currentExisting, currentExisting == checkedExistingFilename, checkedExistingValid {
                return currentExisting
            }
            if let stagedFilename,
               forceStage || currentExisting == nil || currentExisting == checkedExistingFilename {
                return stagedFilename
            }
            return nil
        }
    }

    private func prepareBlobSlot(
        _ slot: inout StagedBlobSlot,
        hasExistingItem: Bool,
        existingFilename: String?,
        forceStage: Bool,
        incomingData: Data,
        stagedFilenameProvider: () -> String,
        validateExisting: (String) -> Bool,
        inFlightNames: inout [String],
        writtenNames: inout [String],
        stagedAny: inout Bool
    ) throws {
        if hasExistingItem && !forceStage {
            if existingFilename != slot.checkedExistingFilename || !slot.checkedExistingValid {
                slot.checkedExistingFilename = existingFilename
                slot.checkedExistingValid = existingFilename.map(validateExisting) ?? false
            }
            guard !slot.checkedExistingValid else {
                return
            }
        }
        if slot.stagedFilename == nil {
            let name = stagedFilenameProvider()
            try stageBlob(
                incomingData,
                named: name,
                inFlightNames: &inFlightNames,
                writtenNames: &writtenNames
            )
            slot.stagedFilename = name
            stagedAny = true
        }
    }

    private func recordClassified(
        _ classified: ContentClassifier.ClassifiedContent,
        config: BuferConfig,
        now: Date,
        expectedClearGeneration: UInt64?
    ) throws -> ClipboardItem? {
        let newItemID = UUID()
        var inFlightNames: [String] = []
        var writtenNames: [String] = []

        var mainImageSlot = StagedBlobSlot()
        var thumbImageSlot = StagedBlobSlot()
        var rtfSlot = StagedBlobSlot()
        var htmlSlot = StagedBlobSlot()

        enum CommitOutcome {
            case stale
            case retry
            case committed(ClipboardItem, [String])
        }

        do {
            var attempt = 0
            while true {
                defer { attempt += 1 }
                let forceStage = attempt >= 4

                let precheck: (stale: Bool, existing: ClipboardItem?) = try lock.withLock {
                    if let expected = expectedClearGeneration, expected != clearGeneration {
                        return (true, nil)
                    }
                    if hasUnreadableManifest {
                        throw HistoryStoreError.unreadableHistoryPreserved
                    }
                    let existing = storedItems.first(where: {
                        $0.contentHash == classified.contentHash && $0.type == classified.type
                    })
                    return (false, existing)
                }

                if precheck.stale {
                    cleanupStagedBlobs(inFlightNames: &inFlightNames, writtenNames: &writtenNames)
                    return nil
                }

                let hasExisting = precheck.existing != nil
                var stagedInThisIteration = false

                if let classifiedImage = classified.image {
                    try prepareBlobSlot(
                        &mainImageSlot,
                        hasExistingItem: hasExisting,
                        existingFilename: precheck.existing?.image?.blobFilename,
                        forceStage: forceStage,
                        incomingData: classifiedImage.pngData,
                        stagedFilenameProvider: {
                            hasExisting ? "\(UUID().uuidString).png" : "\(newItemID.uuidString).png"
                        },
                        validateExisting: {
                            blobExistsAsRegularFile(named: $0, maxBytes: BuferConstants.maxBlobBytes)
                        },
                        inFlightNames: &inFlightNames,
                        writtenNames: &writtenNames,
                        stagedAny: &stagedInThisIteration
                    )
                    try prepareBlobSlot(
                        &thumbImageSlot,
                        hasExistingItem: hasExisting,
                        existingFilename: precheck.existing?.image?.thumbnailFilename,
                        forceStage: forceStage,
                        incomingData: classifiedImage.thumbnailData,
                        stagedFilenameProvider: {
                            hasExisting ? "\(UUID().uuidString).thumb.png" : "\(newItemID.uuidString).thumb.png"
                        },
                        validateExisting: {
                            blobExistsAsRegularFile(named: $0, maxBytes: Self.maxThumbnailBlobBytes)
                        },
                        inFlightNames: &inFlightNames,
                        writtenNames: &writtenNames,
                        stagedAny: &stagedInThisIteration
                    )
                }

                if let incomingRTF = classified.rtfData {
                    try prepareBlobSlot(
                        &rtfSlot,
                        hasExistingItem: hasExisting,
                        existingFilename: precheck.existing?.richText?.rtfBlobFilename,
                        forceStage: forceStage,
                        incomingData: incomingRTF,
                        stagedFilenameProvider: {
                            hasExisting ? "\(UUID().uuidString).rtf" : "\(newItemID.uuidString).rtf"
                        },
                        validateExisting: { readBlob(named: $0, maxBytes: incomingRTF.count) == incomingRTF },
                        inFlightNames: &inFlightNames,
                        writtenNames: &writtenNames,
                        stagedAny: &stagedInThisIteration
                    )
                }

                if let incomingHTML = classified.htmlData {
                    try prepareBlobSlot(
                        &htmlSlot,
                        hasExistingItem: hasExisting,
                        existingFilename: precheck.existing?.richText?.htmlBlobFilename,
                        forceStage: forceStage,
                        incomingData: incomingHTML,
                        stagedFilenameProvider: {
                            hasExisting ? "\(UUID().uuidString).html" : "\(newItemID.uuidString).html"
                        },
                        validateExisting: { readBlob(named: $0, maxBytes: incomingHTML.count) == incomingHTML },
                        inFlightNames: &inFlightNames,
                        writtenNames: &writtenNames,
                        stagedAny: &stagedInThisIteration
                    )
                }

                if stagedInThisIteration {
                    onAfterStageBlobsForTesting?()
                }

                let outcome: CommitOutcome = try mutationLock.withLock {
                    let (currentGeneration, currentItems) = lock.withLock {
                        (clearGeneration, storedItems)
                    }
                    if let expected = expectedClearGeneration, expected != currentGeneration {
                        return .stale
                    }
                    if hasUnreadableManifest {
                        throw HistoryStoreError.unreadableHistoryPreserved
                    }

                    var candidate = currentItems

                    if let index = candidate.firstIndex(where: {
                        $0.contentHash == classified.contentHash && $0.type == classified.type
                    }) {
                        let previousItem = candidate[index]
                        var existing = previousItem

                        if let classifiedImage = classified.image {
                            guard let finalMain = mainImageSlot.resolvedFilename(
                                currentExisting: previousItem.image?.blobFilename,
                                forceStage: forceStage
                            ),
                                  let finalThumb = thumbImageSlot.resolvedFilename(
                                      currentExisting: previousItem.image?.thumbnailFilename,
                                      forceStage: forceStage
                                  ) else {
                                return .retry
                            }
                            existing.image = ImageMetadata(
                                width: classifiedImage.width,
                                height: classifiedImage.height,
                                byteSize: classifiedImage.byteSize,
                                blobFilename: finalMain,
                                thumbnailFilename: finalThumb
                            )
                        }

                        if classified.rtfData != nil || classified.htmlData != nil {
                            var finalRTF: String?
                            if classified.rtfData != nil {
                                guard let resolved = rtfSlot.resolvedFilename(
                                    currentExisting: previousItem.richText?.rtfBlobFilename,
                                    forceStage: forceStage
                                ) else {
                                    return .retry
                                }
                                finalRTF = resolved
                            }
                            var finalHTML: String?
                            if classified.htmlData != nil {
                                guard let resolved = htmlSlot.resolvedFilename(
                                    currentExisting: previousItem.richText?.htmlBlobFilename,
                                    forceStage: forceStage
                                ) else {
                                    return .retry
                                }
                                finalHTML = resolved
                            }
                            existing.richText = RichTextPayloadReference(
                                rtfBlobFilename: finalRTF,
                                htmlBlobFilename: finalHTML
                            )
                        }

                        existing.timesCopied += 1
                        existing.lastCopiedAt = now
                        if let newSource = classified.sourceApp {
                            existing.sourceApp = newSource
                        }

                        candidate.remove(at: index)
                        let (result, blobsToRemove) = try commitRecordedItem(
                            existing,
                            replacing: previousItem,
                            candidate: &candidate,
                            config: config,
                            now: now,
                            inFlightNames: &inFlightNames,
                            writtenNames: &writtenNames
                        )
                        return .committed(result, blobsToRemove)
                    } else {
                        var imageMetadata: ImageMetadata?
                        if let classifiedImage = classified.image {
                            guard let mainBlob = mainImageSlot.stagedFilename,
                                  let thumbBlob = thumbImageSlot.stagedFilename else {
                                return .retry
                            }
                            imageMetadata = ImageMetadata(
                                width: classifiedImage.width,
                                height: classifiedImage.height,
                                byteSize: classifiedImage.byteSize,
                                blobFilename: mainBlob,
                                thumbnailFilename: thumbBlob
                            )
                        }

                        var richTextReference: RichTextPayloadReference?
                        if classified.rtfData != nil || classified.htmlData != nil {
                            if (classified.rtfData != nil && rtfSlot.stagedFilename == nil)
                                || (classified.htmlData != nil && htmlSlot.stagedFilename == nil) {
                                return .retry
                            }
                            richTextReference = RichTextPayloadReference(
                                rtfBlobFilename: rtfSlot.stagedFilename,
                                htmlBlobFilename: htmlSlot.stagedFilename
                            )
                        }

                        let newItem = makeNewItem(
                            id: newItemID,
                            classified: classified,
                            imageMetadata: imageMetadata,
                            richTextReference: richTextReference,
                            now: now
                        )
                        let (result, blobsToRemove) = try commitRecordedItem(
                            newItem,
                            replacing: nil,
                            candidate: &candidate,
                            config: config,
                            now: now,
                            inFlightNames: &inFlightNames,
                            writtenNames: &writtenNames
                        )
                        return .committed(result, blobsToRemove)
                    }
                }

                switch outcome {
                case .stale:
                    cleanupStagedBlobs(inFlightNames: &inFlightNames, writtenNames: &writtenNames)
                    return nil
                case .retry:
                    continue
                case let .committed(item, blobsToRemove):
                    removeBlobs(blobsToRemove)
                    return item
                }
            }
        } catch {
            cleanupStagedBlobs(inFlightNames: &inFlightNames, writtenNames: &writtenNames)
            throw error
        }
    }

    private func commitRecordedItem(
        _ item: ClipboardItem,
        replacing replacedItem: ClipboardItem?,
        candidate: inout [ClipboardItem],
        config: BuferConfig,
        now: Date,
        inFlightNames: inout [String],
        writtenNames: inout [String]
    ) throws -> (item: ClipboardItem, blobsToRemove: [String]) {
        candidate.insert(item, at: 0)
        let pruned = prune(items: &candidate, config: config, now: now)
        let budgetEvicted = try persistWithBudgetEviction(
            items: &candidate,
            protectedItemID: item.id
        )
        let result = candidate.first(where: { $0.id == item.id }) ?? item
        lock.withLock { storedItems = candidate }
        let blobsToRemove = finishStagedBlobs(
            finalItems: candidate,
            replacedItems: pruned + budgetEvicted + (replacedItem.map { [$0] } ?? []),
            inFlightNames: &inFlightNames,
            writtenNames: &writtenNames
        )
        return (result, blobsToRemove)
    }

    private func makeNewItem(
        id: UUID,
        classified: ContentClassifier.ClassifiedContent,
        imageMetadata: ImageMetadata?,
        richTextReference: RichTextPayloadReference?,
        now: Date
    ) -> ClipboardItem {
        ClipboardItem(
            id: id,
            type: classified.type,
            contentHash: classified.contentHash,
            title: classified.title,
            plainText: classified.plainText,
            urlString: classified.urlString,
            color: classified.color,
            image: imageMetadata,
            files: classified.files,
            richText: richTextReference,
            sourceApp: classified.sourceApp,
            characterCount: classified.characterCount,
            wordCount: classified.wordCount,
            timesCopied: 1,
            firstCopiedAt: now,
            lastCopiedAt: now,
            isPinned: false,
            pinnedAt: nil
        )
    }

    // MARK: - Mutation

    /// Moves an existing entry to the top of history by updating `lastCopiedAt`
    /// and incrementing `timesCopied`, while preserving pinning, `pinnedAt`, `sourceApp`,
    /// `firstCopiedAt`, custom title, link metadata, and blobs.
    @discardableResult
    public func markCopied(id: UUID, now: Date = Date()) throws -> ClipboardItem? {
        try mutationLock.withLock {
            if hasUnreadableManifest {
                throw HistoryStoreError.unreadableHistoryPreserved
            }
            var candidate = lock.withLock { storedItems }
            guard let index = candidate.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            var updated = candidate[index]
            updated.timesCopied += 1
            updated.lastCopiedAt = now
            candidate.remove(at: index)
            candidate.insert(updated, at: 0)
            try persist(candidate)
            lock.withLock { storedItems = candidate }
            return updated
        }
    }

    /// Off-main async variant of `markCopied(id:now:)` for UI callers.
    @discardableResult
    public func markCopiedAsync(id: UUID, now: Date = Date()) async throws -> ClipboardItem? {
        try await performOffMain {
            try self.markCopied(id: id, now: now)
        }
    }

    @discardableResult
    public func togglePin(
        id: UUID,
        config: BuferConfig? = nil,
        now: Date = Date()
    ) throws -> ClipboardItem? {
        let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try mutationLock.withLock {
            var candidate = lock.withLock { storedItems }
            guard let index = candidate.firstIndex(where: { $0.id == id }) else {
                return (nil, [])
            }
            var didUnpin = false
            if candidate[index].isPinned {
                candidate[index].isPinned = false
                candidate[index].pinnedAt = nil
                didUnpin = true
            } else {
                candidate[index].isPinned = true
                candidate[index].pinnedAt = now
            }
            let updated = candidate[index]
            var removed: [ClipboardItem] = []
            if didUnpin, let config {
                removed = prune(items: &candidate, config: config, now: now)
            }
            try persist(candidate)
            let inFlight = lock.withLock { inFlightStagedBlobs }
            let blobsToRemove = unreferencedBlobNames(
                for: removed,
                finalItems: candidate,
                inFlight: inFlight
            )
            lock.withLock { storedItems = candidate }
            return (updated, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return updatedItem
    }

    /// Off-main async variant of `togglePin(id:config:now:)` for UI callers.
    @discardableResult
    public func togglePinAsync(
        id: UUID,
        config: BuferConfig? = nil,
        now: Date = Date()
    ) async throws -> ClipboardItem? {
        try await performOffMain {
            try self.togglePin(id: id, config: config, now: now)
        }
    }

    /// Sets or clears a user-assigned display name for an entry.
    @discardableResult
    public func rename(id: UUID, customTitle: String?) throws -> ClipboardItem? {
        try mutationLock.withLock {
            var candidate = lock.withLock { storedItems }
            guard let index = candidate.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let normalized: String? = trimmed.isEmpty ? nil : String(trimmed.prefix(200))
            candidate[index].customTitle = normalized
            let updated = candidate[index]
            try persist(candidate)
            lock.withLock { storedItems = candidate }
            return updated
        }
    }

    /// Off-main async variant of `rename(id:customTitle:)` for UI callers.
    @discardableResult
    public func renameAsync(id: UUID, customTitle: String?) async throws -> ClipboardItem? {
        try await performOffMain {
            try self.rename(id: id, customTitle: customTitle)
        }
    }

    /// Replaces the text content of an editable entry (`.text`, `.link`, `.email`, `.color`),
    /// re-classifying type, metrics, and color/URL payloads while preserving pinning and custom title.
    ///
    /// Deduplication policy: when the edited content matches another entry's `(type, contentHash)`,
    /// the pre-existing matching entry stays canonical and absorbs the edited entry's pin state,
    /// custom title, copy count, timestamps, and most recent source/metadata; the edited duplicate
    /// is removed and any blobs it no longer references are deleted. The surviving item is returned
    /// so callers can keep selection on it.
    @discardableResult
    public func updateContent(id: UUID, newText: String) throws -> ClipboardItem? {
        let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try mutationLock.withLock {
            var candidate = lock.withLock { storedItems }
            guard let index = candidate.firstIndex(where: { $0.id == id }) else {
                return (nil, [])
            }
            let existing = candidate[index]
            guard existing.type != .image, existing.type != .file else {
                return (nil, [])
            }
            guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  newText.utf8.count <= BuferConstants.maxTextPayloadBytes else {
                return (nil, [])
            }
            let snapshot = PasteboardSnapshot(
                plainText: newText,
                sourceApp: existing.sourceApp,
                pasteboardTypes: ["public.utf8-plain-text"]
            )
            guard let classified = ContentClassifier.classify(snapshot) else {
                return (nil, [])
            }

            let previousItem = existing
            var updated = existing
            updated.type = classified.type
            updated.contentHash = classified.contentHash
            updated.title = classified.title
            updated.plainText = classified.plainText
            updated.urlString = classified.urlString
            updated.color = classified.color
            updated.characterCount = classified.characterCount
            updated.wordCount = classified.wordCount
            updated.richText = nil
            if updated.type != .link || updated.urlString != existing.urlString {
                updated.linkMetadata = nil
            }

            guard let duplicateIndex = candidate.firstIndex(where: {
                $0.id != existing.id
                    && $0.type == updated.type
                    && $0.contentHash == updated.contentHash
            }) else {
                candidate[index] = updated
                try persist(candidate)
                let inFlight = lock.withLock { inFlightStagedBlobs }
                let blobsToRemove = unreferencedBlobNames(
                    for: [previousItem],
                    finalItems: candidate,
                    inFlight: inFlight
                )
                lock.withLock { storedItems = candidate }
                return (updated, blobsToRemove)
            }

            let duplicate = candidate[duplicateIndex]
            var merged = duplicate
            merged.type = updated.type
            merged.contentHash = updated.contentHash
            merged.title = updated.title
            merged.plainText = updated.plainText
            merged.urlString = updated.urlString
            merged.color = updated.color
            merged.characterCount = updated.characterCount
            merged.wordCount = updated.wordCount
            merged.customTitle = updated.customTitle ?? duplicate.customTitle
            merged.isPinned = duplicate.isPinned || existing.isPinned
            if duplicate.isPinned {
                merged.pinnedAt = duplicate.pinnedAt
            } else if existing.isPinned {
                merged.pinnedAt = existing.pinnedAt
            } else {
                merged.pinnedAt = nil
            }
            merged.timesCopied = duplicate.timesCopied + existing.timesCopied
            merged.firstCopiedAt = min(duplicate.firstCopiedAt, existing.firstCopiedAt)
            merged.lastCopiedAt = max(duplicate.lastCopiedAt, existing.lastCopiedAt)
            if existing.lastCopiedAt > duplicate.lastCopiedAt {
                merged.sourceApp = existing.sourceApp ?? duplicate.sourceApp
            } else {
                merged.sourceApp = duplicate.sourceApp ?? existing.sourceApp
            }
            merged.linkMetadata = Self.fresherLinkMetadata(updated.linkMetadata, duplicate.linkMetadata)

            candidate.remove(at: index)
            if let survivingIndex = candidate.firstIndex(where: { $0.id == merged.id }) {
                candidate[survivingIndex] = merged
            }
            try persist(candidate)
            let inFlight = lock.withLock { inFlightStagedBlobs }
            let blobsToRemove = unreferencedBlobNames(
                for: [previousItem, duplicate],
                finalItems: candidate,
                inFlight: inFlight
            )
            let result = candidate.first(where: { $0.id == merged.id }) ?? merged
            lock.withLock { storedItems = candidate }
            return (result, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return updatedItem
    }

    private static func fresherLinkMetadata(
        _ lhs: LinkPreviewMetadata?,
        _ rhs: LinkPreviewMetadata?
    ) -> LinkPreviewMetadata? {
        switch (lhs, rhs) {
        case (nil, let rhs):
            return rhs
        case (let lhs, nil):
            return lhs
        case let (lhs?, rhs?):
            return rhs.fetchedAt > lhs.fetchedAt ? rhs : lhs
        }
    }

    /// Off-main async variant of `updateContent(id:newText:)` for UI callers.
    @discardableResult
    public func updateContentAsync(id: UUID, newText: String) async throws -> ClipboardItem? {
        try await performOffMain {
            try self.updateContent(id: id, newText: newText)
        }
    }

    /// Attaches fetched website metadata (title, preview image, favicon) to a `.link` entry.
    /// A transient asset failure keeps previously cached assets and counts towards the bounded retries.
    @discardableResult
    public func updateLinkMetadata(
        id: UUID,
        expectedURLString: String? = nil,
        pageTitle: String?,
        previewImageData: Data?,
        faviconData: Data?,
        hasTransientAssetFailure: Bool = false,
        fetchedAt: Date = Date()
    ) throws -> ClipboardItem? {
        let cleanedTitle: String? = {
            guard let raw = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return String(raw.prefix(240))
        }()

        let validPreviewData: Data? = {
            guard let previewImageData,
                  !previewImageData.isEmpty,
                  previewImageData.count <= BuferConstants.maxLinkPreviewImageBytes else {
                return nil
            }
            return previewImageData
        }()

        let validFaviconData: Data? = {
            guard let faviconData,
                  !faviconData.isEmpty,
                  faviconData.count <= BuferConstants.maxFaviconBytes else {
                return nil
            }
            return faviconData
        }()

        let isEligible: Bool = lock.withLock {
            guard !hasUnreadableManifest,
                  let existing = storedItems.first(where: { $0.id == id }),
                  existing.type == .link else {
                return false
            }
            if let expectedURLString, existing.urlString != expectedURLString {
                return false
            }
            return true
        }
        guard isEligible else {
            return nil
        }

        var inFlightNames: [String] = []
        var writtenNames: [String] = []

        do {
            var previewFilename: String?
            if let validPreviewData {
                let filename = "\(id.uuidString).\(UUID().uuidString).linkpreview.png"
                try stageBlob(
                    validPreviewData,
                    named: filename,
                    inFlightNames: &inFlightNames,
                    writtenNames: &writtenNames
                )
                previewFilename = filename
            }

            var faviconFilename: String?
            if let validFaviconData {
                let filename = "\(id.uuidString).\(UUID().uuidString).favicon.png"
                try stageBlob(
                    validFaviconData,
                    named: filename,
                    inFlightNames: &inFlightNames,
                    writtenNames: &writtenNames
                )
                faviconFilename = filename
            }

            if !writtenNames.isEmpty {
                onAfterStageBlobsForTesting?()
            }

            let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try mutationLock.withLock {
                var candidate = lock.withLock { storedItems }
                guard let index = candidate.firstIndex(where: { $0.id == id }) else {
                    return (nil, [])
                }
                let existing = candidate[index]
                guard existing.type == .link else {
                    return (nil, [])
                }
                if let expectedURLString, existing.urlString != expectedURLString {
                    return (nil, [])
                }

                let previousItem = existing
                var updated = existing
                let previous = existing.linkMetadata
                let preservePreviousAssets = hasTransientAssetFailure || (previous?.isAwaitingPartialRetry == true)
                let resolvedTitle = cleanedTitle ?? (preservePreviousAssets ? previous?.pageTitle : nil)
                if preservePreviousAssets {
                    if previewFilename == nil,
                       let filename = previous?.previewImageFilename,
                       blobExistsAsRegularFile(named: filename, maxBytes: BuferConstants.maxLinkPreviewImageBytes) {
                        previewFilename = filename
                    }
                    if faviconFilename == nil,
                       let filename = previous?.faviconFilename,
                       blobExistsAsRegularFile(named: filename, maxBytes: BuferConstants.maxFaviconBytes) {
                        faviconFilename = filename
                    }
                }
                let partialRetryCount: Int? = hasTransientAssetFailure
                    ? min((previous?.partialRetryCount ?? 0) + 1, LinkPreviewMetadata.maxPartialRetries)
                    : nil
                updated.linkMetadata = LinkPreviewMetadata(
                    pageTitle: resolvedTitle,
                    previewImageFilename: previewFilename,
                    faviconFilename: faviconFilename,
                    fetchedAt: fetchedAt,
                    metadataVersion: LinkPreviewMetadata.currentVersion,
                    partialRetryCount: partialRetryCount
                )
                candidate[index] = updated
                try persist(candidate)
                lock.withLock { storedItems = candidate }

                let blobsToRemove = finishStagedBlobs(
                    finalItems: candidate,
                    replacedItems: [previousItem],
                    inFlightNames: &inFlightNames,
                    writtenNames: &writtenNames
                )
                return (updated, blobsToRemove)
            }

            if updatedItem == nil {
                cleanupStagedBlobs(inFlightNames: &inFlightNames, writtenNames: &writtenNames)
                return nil
            }
            removeBlobs(blobsToRemove)
            return updatedItem
        } catch {
            cleanupStagedBlobs(inFlightNames: &inFlightNames, writtenNames: &writtenNames)
            throw error
        }
    }

    @discardableResult
    public func delete(id: UUID) throws -> ClipboardItem? {
        let (removedItem, blobsToRemove): (ClipboardItem?, [String]) = try mutationLock.withLock {
            var candidate = lock.withLock { storedItems }
            guard let index = candidate.firstIndex(where: { $0.id == id }) else {
                return (nil, [])
            }
            let removed = candidate.remove(at: index)
            try persist(candidate)
            lock.withLock { storedItems = candidate }
            let inFlight = lock.withLock { inFlightStagedBlobs }
            let blobsToRemove = unreferencedBlobNames(
                for: [removed],
                finalItems: candidate,
                inFlight: inFlight
            )
            return (removed, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedItem
    }

    /// Off-main async variant of `delete(id:)` for UI callers.
    @discardableResult
    public func deleteAsync(id: UUID) async throws -> ClipboardItem? {
        try await performOffMain {
            try self.delete(id: id)
        }
    }

    /// Removes every unpinned entry and its blobs, preserving pinned entries.
    @discardableResult
    public func clearUnpinned() throws -> Int {
        try removeUnpinned { _ in true }
    }

    /// Off-main async variant of `clearUnpinned()` for UI callers.
    @discardableResult
    public func clearUnpinnedAsync() async throws -> Int {
        try await performOffMain {
            try self.clearUnpinned()
        }
    }

    /// Counts unpinned entries copied at or after `cutoff`.
    public func countRecentUnpinned(since cutoff: Date) -> Int {
        lock.withLock {
            storedItems.count(where: { !$0.isPinned && $0.lastCopiedAt >= cutoff })
        }
    }

    /// Removes unpinned entries copied at or after `cutoff` and deletes their unreferenced blobs.
    @discardableResult
    public func deleteRecentUnpinned(since cutoff: Date) throws -> Int {
        try removeUnpinned { $0.lastCopiedAt >= cutoff }
    }

    /// Off-main async variant of `deleteRecentUnpinned(since:)` for UI callers.
    @discardableResult
    public func deleteRecentUnpinnedAsync(since cutoff: Date) async throws -> Int {
        try await performOffMain {
            try self.deleteRecentUnpinned(since: cutoff)
        }
    }

    private func removeUnpinned(where shouldRemove: (ClipboardItem) -> Bool) throws -> Int {
        let (removedCount, blobsToRemove): (Int, [String]) = try mutationLock.withLock {
            var candidate = lock.withLock { storedItems }
            let advancedGeneration = lock.withLock { clearGeneration &+ 1 }
            let removed = candidate.filter { !$0.isPinned && shouldRemove($0) }
            if !removed.isEmpty {
                candidate.removeAll { !$0.isPinned && shouldRemove($0) }
                try persist(candidate)
            }
            lock.withLock {
                storedItems = candidate
                clearGeneration = advancedGeneration
            }
            if removed.isEmpty {
                return (0, [])
            }
            let inFlight = lock.withLock { inFlightStagedBlobs }
            let blobsToRemove = unreferencedBlobNames(
                for: removed,
                finalItems: candidate,
                inFlight: inFlight
            )
            return (removed.count, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedCount
    }

    /// Enforces the configured count, age, and manifest size limits on unpinned entries only.
    @discardableResult
    public func applyRetention(config: BuferConfig = .default, now: Date = Date()) throws -> Int {
        let (removedCount, blobsToRemove): (Int, [String]) = try mutationLock.withLock {
            var candidate = lock.withLock { storedItems }
            guard !candidate.isEmpty else {
                return (0, [])
            }
            let pruned = prune(items: &candidate, config: config, now: now)
            let budgetEvicted = try persistWithBudgetEviction(
                items: &candidate,
                protectedItemID: nil,
                requireWrite: !pruned.isEmpty
            )
            let removed = pruned + budgetEvicted
            guard !removed.isEmpty else {
                return (0, [])
            }
            lock.withLock { storedItems = candidate }
            let inFlight = lock.withLock { inFlightStagedBlobs }
            let blobsToRemove = unreferencedBlobNames(
                for: removed,
                finalItems: candidate,
                inFlight: inFlight
            )
            return (removed.count, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedCount
    }

    /// Off-main async variant of `applyRetention(config:now:)` for UI callers.
    @discardableResult
    public func applyRetentionAsync(
        config: BuferConfig = .default,
        now: Date = Date()
    ) async throws -> Int {
        try await performOffMain {
            try self.applyRetention(config: config, now: now)
        }
    }

    /// Deletes blob files on disk that are not referenced by any stored item.
    /// Expired or excess corrupt manifest backups are pruned first; deletion is skipped while an
    /// active unexpired backup exists (or the support directory cannot be verified) so blobs
    /// needed to recover a broken history file are never wiped automatically.
    @discardableResult
    public func cleanupOrphanBlobs() -> Int {
        cleanupOrphanBlobs(now: Date())
    }

    @discardableResult
    internal func cleanupOrphanBlobs(now: Date) -> Int {
        guard !hasUnreadableManifest,
              pruneCorruptManifests(now: now) else {
            return 0
        }
        guard let entries = BuferPrivateStorage.listDirectoryEntriesWithoutFollowingSymlinks(at: blobsDirectoryURL),
              !entries.isEmpty else {
            return 0
        }
        let orphans: [String] = lock.withLock {
            let protected = protectedBlobNamesLocked()
            return entries.filter { name in
                !protected.contains(name) && !Self.isActiveTempFile(name, protectedNames: protected)
            }
        }
        var removed = 0
        for name in orphans {
            if BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL) {
                removed += 1
            }
        }
        return removed
    }

    /// Deletes expired and excess corrupt backups safely. Returns `true` only when the support
    /// directory was readable and no active unexpired backup remains.
    private func pruneCorruptManifests(now: Date) -> Bool {
        guard let backups = BuferPrivateStorage.listPreservedCorruptFiles(
            in: directoryURL,
            backupPrefix: Self.corruptBackupPrefix
        ) else {
            return false
        }
        let activeNames = Set(Self.activeCorruptBackups(backups, now: now).map(\.name))
        for backup in backups where !activeNames.contains(backup.name) {
            _ = BuferPrivateStorage.removeRegularFile(named: backup.name, in: directoryURL)
        }
        guard let remaining = BuferPrivateStorage.listPreservedCorruptFiles(
            in: directoryURL,
            backupPrefix: Self.corruptBackupPrefix
        ) else {
            return false
        }
        return Self.activeCorruptBackups(remaining, now: now).isEmpty
    }

    private static func activeCorruptBackups(
        _ backups: [BuferPrivateStorage.PreservedCorruptFileInfo],
        now: Date
    ) -> [BuferPrivateStorage.PreservedCorruptFileInfo] {
        let cutoff = now.timeIntervalSince1970 - corruptBackupRetentionInterval
        var undated: [BuferPrivateStorage.PreservedCorruptFileInfo] = []
        var dated: [BuferPrivateStorage.PreservedCorruptFileInfo] = []
        for backup in backups {
            if let timestamp = backup.timestamp {
                if Double(timestamp) > cutoff {
                    dated.append(backup)
                }
            } else {
                // Unknown backup names are kept conservatively so cleanup fails closed.
                undated.append(backup)
            }
        }
        dated.sort { ($0.timestamp ?? 0) > ($1.timestamp ?? 0) }
        return undated + Array(dated.prefix(maxCorruptBackupCount))
    }

    // MARK: - Blob reads

    public func readImageData(for item: ClipboardItem) -> Data? {
        guard let filename = item.image?.blobFilename else {
            return nil
        }
        return readBlob(named: filename, maxBytes: BuferConstants.maxBlobBytes)
    }

    public func readThumbnailData(for item: ClipboardItem) -> Data? {
        guard let filename = item.image?.thumbnailFilename else {
            return nil
        }
        return readBlob(named: filename, maxBytes: Self.maxThumbnailBlobBytes)
    }

    public func readRTFData(for item: ClipboardItem) -> Data? {
        guard let filename = item.richText?.rtfBlobFilename else {
            return nil
        }
        return readBlob(named: filename, maxBytes: BuferConstants.maxBlobBytes)
    }

    public func readHTMLData(for item: ClipboardItem) -> Data? {
        guard let filename = item.richText?.htmlBlobFilename else {
            return nil
        }
        return readBlob(named: filename, maxBytes: BuferConstants.maxBlobBytes)
    }

    public func readLinkPreviewImageData(for item: ClipboardItem) -> Data? {
        guard let filename = item.linkMetadata?.previewImageFilename else {
            return nil
        }
        return readBlob(named: filename, maxBytes: BuferConstants.maxLinkPreviewImageBytes)
    }

    public func readLinkFaviconData(for item: ClipboardItem) -> Data? {
        guard let filename = item.linkMetadata?.faviconFilename else {
            return nil
        }
        return readBlob(named: filename, maxBytes: BuferConstants.maxFaviconBytes)
    }

    // MARK: - Private helpers

    private func stageBlob(
        _ data: Data,
        named filename: String,
        inFlightNames: inout [String],
        writtenNames: inout [String]
    ) throws {
        lock.withLock {
            _ = inFlightStagedBlobs.insert(filename)
        }
        inFlightNames.append(filename)
        writtenNames.append(filename)
        try writeBlob(data, named: filename)
    }

    private func cleanupStagedBlobs(
        inFlightNames: inout [String],
        writtenNames: inout [String]
    ) {
        if !inFlightNames.isEmpty {
            let names = inFlightNames
            inFlightNames.removeAll()
            lock.withLock {
                for name in names {
                    inFlightStagedBlobs.remove(name)
                }
            }
        }
        if !writtenNames.isEmpty {
            let toDelete = writtenNames
            writtenNames.removeAll()
            removeBlobs(toDelete)
        }
    }

    /// Releases the in-flight protection of staged blobs after a successful persist and returns
    /// the names, staged or previously referenced by `replacedItems`, that nothing references anymore.
    private func finishStagedBlobs(
        finalItems: [ClipboardItem],
        replacedItems: [ClipboardItem],
        inFlightNames: inout [String],
        writtenNames: inout [String]
    ) -> [String] {
        let remainingInFlight: Set<String> = lock.withLock {
            for name in inFlightNames {
                inFlightStagedBlobs.remove(name)
            }
            return inFlightStagedBlobs
        }
        inFlightNames.removeAll()
        let blobsToRemove = unreferencedBlobNames(
            for: replacedItems,
            finalItems: finalItems,
            inFlight: remainingInFlight,
            extraCandidates: writtenNames
        )
        writtenNames.removeAll()
        return blobsToRemove
    }

    internal func writeBlob(_ data: Data, named filename: String) throws {
        guard Self.isValidBlobFilename(filename) else {
            throw BuferPrivateStorageError.writeFailed(EINVAL)
        }
        let url = blobsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try BuferPrivateStorage.writeAtomically(data, to: url, fileManager: fileManager)
    }

    private func readBlob(named filename: String, maxBytes: Int = BuferConstants.maxBlobBytes) -> Data? {
        guard Self.isValidBlobFilename(filename) else {
            return nil
        }
        let url = blobsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        return BuferPrivateStorage.readRegularFileIfExists(
            at: url,
            maxBytes: maxBytes
        )
    }

    private func blobExistsAsRegularFile(named filename: String, maxBytes: Int = BuferConstants.maxBlobBytes) -> Bool {
        guard Self.isValidBlobFilename(filename) else {
            return false
        }
        guard let directoryDescriptor = BuferPrivateStorage.openOwnedDirectory(blobsDirectoryURL.path) else {
            return false
        }
        defer { close(directoryDescriptor) }

        let descriptor = BuferPrivateStorage.retryOnEINTR {
            openat(directoryDescriptor, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            return false
        }
        defer { close(descriptor) }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid(),
              fileStat.st_size > 0,
              fileStat.st_size <= Int64(maxBytes) else {
            return false
        }
        return true
    }

    private func removeBlobs(_ filenames: [String]) {
        guard !filenames.isEmpty else {
            return
        }
        for name in filenames {
            _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
        }
    }

    private static func isValidBlobFilename(_ filename: String) -> Bool {
        guard !filename.isEmpty, filename != ".", filename != ".." else {
            return false
        }
        guard filename.unicodeScalars.allSatisfy({ scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-"
                || scalar == "_"
                || scalar == "."
        }) else {
            return false
        }
        return !filename.hasPrefix(".")
    }

    private static func isActiveTempFile(_ name: String, protectedNames: Set<String>) -> Bool {
        guard let targetFilename = BuferPrivateStorage.targetFileName(fromTemporary: name) else {
            return false
        }
        return protectedNames.contains(targetFilename)
    }

    private func encodeManifest(_ items: [ClipboardItem], using encoder: JSONEncoder) throws -> Data {
        let manifest = HistoryManifest(
            schemaVersion: Self.currentSchemaVersion,
            items: items
        )
        return try encoder.encode(manifest)
    }

    private func persistWithBudgetEviction(
        items: inout [ClipboardItem],
        protectedItemID: UUID?,
        requireWrite: Bool = true
    ) throws -> [ClipboardItem] {
        if hasUnreadableManifest {
            throw HistoryStoreError.unreadableHistoryPreserved
        }
        var data = try encodeManifest(items, using: manifestEncoder)
        if data.count <= maxManifestBytes {
            if requireWrite {
                try writeManifest(data)
            }
            return []
        }

        let evictable = items
            .filter { !$0.isPinned && $0.id != protectedItemID }
            .sorted { ClipboardItem.isOrderedNewestFirst($1, $0) }
        var evictableIndex = 0
        var evicted: [ClipboardItem] = []

        while data.count > maxManifestBytes {
            guard evictableIndex < evictable.count else {
                throw HistoryStoreError.manifestTooLarge
            }
            let needed = data.count - maxManifestBytes
            var estimatedSaved = 0
            var batchIDs: Set<UUID> = []
            var remainingCount = items.count

            while estimatedSaved < needed, evictableIndex < evictable.count {
                let candidate = evictable[evictableIndex]
                evictableIndex += 1
                batchIDs.insert(candidate.id)
                evicted.append(candidate)
                let itemBytes = (try? manifestEncoder.encode(candidate).count) ?? 0
                estimatedSaved += itemBytes + (remainingCount > 1 ? 1 : 0)
                remainingCount -= 1
            }

            items.removeAll { batchIDs.contains($0.id) }
            data = try encodeManifest(items, using: manifestEncoder)
        }

        try writeManifest(data)
        return evicted
    }

    private func persist(_ items: [ClipboardItem]) throws {
        if hasUnreadableManifest {
            throw HistoryStoreError.unreadableHistoryPreserved
        }
        let data = try encodeManifest(items, using: manifestEncoder)
        guard data.count <= maxManifestBytes else {
            throw HistoryStoreError.manifestTooLarge
        }
        try writeManifest(data)
    }

    private func writeManifest(_ data: Data) throws {
        try BuferPrivateStorage.writeAtomically(data, to: historyFileURL, fileManager: fileManager)
    }

    private func prune(
        items: inout [ClipboardItem],
        config: BuferConfig,
        now: Date
    ) -> [ClipboardItem] {
        let cutoff = config.retentionPeriod.maxAge.map { now.addingTimeInterval(-$0) }
        var removedIndices: [Int] = []
        var survivingUnpinnedIndices: [Int] = []
        survivingUnpinnedIndices.reserveCapacity(items.count)

        for index in items.indices {
            let item = items[index]
            guard !item.isPinned else {
                continue
            }
            if let cutoff, item.lastCopiedAt < cutoff {
                removedIndices.append(index)
            } else {
                survivingUnpinnedIndices.append(index)
            }
        }

        let limit = max(0, config.historyLimit.rawValue)
        if survivingUnpinnedIndices.count > limit {
            survivingUnpinnedIndices.sort {
                ClipboardItem.isOrderedNewestFirst(items[$0], items[$1])
            }
            removedIndices.append(contentsOf: survivingUnpinnedIndices.dropFirst(limit))
        }

        guard !removedIndices.isEmpty else {
            return []
        }

        let removedIndexSet = Set(removedIndices)
        var removed: [ClipboardItem] = []
        removed.reserveCapacity(removedIndexSet.count)
        var kept: [ClipboardItem] = []
        kept.reserveCapacity(items.count - removedIndexSet.count)
        for index in items.indices {
            if removedIndexSet.contains(index) {
                removed.append(items[index])
            } else {
                kept.append(items[index])
            }
        }
        items = kept
        return removed
    }

    private static func forEachBlobName(of item: ClipboardItem, _ body: (String) -> Void) {
        if let image = item.image {
            body(image.blobFilename)
            body(image.thumbnailFilename)
        }
        item.richText?.rtfBlobFilename.map(body)
        item.richText?.htmlBlobFilename.map(body)
        item.linkMetadata?.previewImageFilename.map(body)
        item.linkMetadata?.faviconFilename.map(body)
    }

    private func referencedBlobNamesLocked() -> Set<String> {
        var names: Set<String> = []
        for item in storedItems {
            Self.forEachBlobName(of: item) { names.insert($0) }
        }
        return names
    }

    private func protectedBlobNamesLocked() -> Set<String> {
        var names = referencedBlobNamesLocked()
        if !inFlightStagedBlobs.isEmpty {
            names.formUnion(inFlightStagedBlobs)
        }
        return names
    }

    private func unreferencedBlobNames(
        for removedItems: [ClipboardItem],
        finalItems: [ClipboardItem],
        inFlight: Set<String>,
        extraCandidates: [String] = []
    ) -> [String] {
        var candidates: Set<String> = []
        for item in removedItems {
            Self.forEachBlobName(of: item) { candidates.insert($0) }
        }
        for name in extraCandidates {
            candidates.insert(name)
        }
        guard !candidates.isEmpty else {
            return []
        }
        if !inFlight.isEmpty {
            candidates.subtract(inFlight)
            if candidates.isEmpty {
                return []
            }
        }
        for item in finalItems {
            Self.forEachBlobName(of: item) { candidates.remove($0) }
            if candidates.isEmpty {
                return []
            }
        }
        return Array(candidates)
    }

    private static func loadItems(
        from historyFileURL: URL,
        decoder: JSONDecoder,
        preserveCorruptFile: (URL, String) -> Bool
    ) -> LoadResult {
        let probe = BuferPrivateStorage.entryExistsWithoutFollowingSymlinks(at: historyFileURL)
        guard probe.directoryValid else {
            return LoadResult(items: [], hasUnreadableManifest: true, didPreserveCorruptManifest: false)
        }
        guard probe.exists else {
            return LoadResult(items: [], hasUnreadableManifest: false, didPreserveCorruptManifest: false)
        }
        guard let data = BuferPrivateStorage.readRegularFileIfExists(
            at: historyFileURL,
            maxBytes: BuferConstants.maxHistoryManifestBytes
        ) else {
            return preserveCorruptManifest(at: historyFileURL, preserve: preserveCorruptFile)
        }
        if let manifest = try? decoder.decode(HistoryManifest.self, from: data) {
            guard manifest.schemaVersion >= 1, manifest.schemaVersion <= Self.currentSchemaVersion else {
                return preserveCorruptManifest(at: historyFileURL, preserve: preserveCorruptFile)
            }
            return LoadResult(
                items: deduplicatedByID(manifest.items),
                hasUnreadableManifest: false,
                didPreserveCorruptManifest: false
            )
        }
        if let items = try? decoder.decode([ClipboardItem].self, from: data) {
            return LoadResult(
                items: deduplicatedByID(items),
                hasUnreadableManifest: false,
                didPreserveCorruptManifest: false
            )
        }
        return preserveCorruptManifest(at: historyFileURL, preserve: preserveCorruptFile)
    }

    private static func deduplicatedByID(_ items: [ClipboardItem]) -> [ClipboardItem] {
        var seen: Set<UUID> = []
        seen.reserveCapacity(items.count)
        return items.filter { seen.insert($0.id).inserted }
    }

    private static func preserveCorruptManifest(
        at historyFileURL: URL,
        preserve: (URL, String) -> Bool
    ) -> LoadResult {
        if preserve(historyFileURL, corruptBackupPrefix) {
            return LoadResult(items: [], hasUnreadableManifest: false, didPreserveCorruptManifest: true)
        }
        return LoadResult(items: [], hasUnreadableManifest: true, didPreserveCorruptManifest: false)
    }
}
