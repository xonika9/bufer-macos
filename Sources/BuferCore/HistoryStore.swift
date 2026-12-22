import Darwin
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
    internal static let maxThumbnailBlobBytes = 2 * 1024 * 1024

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
    private let lock = NSLock()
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
            let descriptor = try BuferConstants.openOrCreatePrivateDirectory(
                at: directoryURL,
                fileManager: fileManager
            )
            close(descriptor)
        } catch {
            self.storedItems = []
            self.hasUnreadableManifest = true
            self.preservedCorruptManifest = false
            return
        }
        do {
            let descriptor = try BuferConstants.openOrCreatePrivateDirectory(
                at: blobsDirectoryURL,
                fileManager: fileManager
            )
            close(descriptor)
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
    }

    public var isStorageDegraded: Bool {
        hasUnreadableManifest
    }

    public var didPreserveCorruptManifest: Bool {
        preservedCorruptManifest
    }

    public var items: [ClipboardItem] {
        lock.withLock { storedItems }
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
        try lock.withLock {
            try persistLocked()
            return storedItems.count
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

        let hasIncomingBlobs = classified.image != nil
            || classified.rtfData != nil
            || classified.htmlData != nil
        if !hasIncomingBlobs {
            let (recordedItem, blobsToRemove): (ClipboardItem?, [String]) = try lock.withLock {
                if let expected = expectedClearGeneration, expected != clearGeneration {
                    return (nil, [])
                }
                if hasUnreadableManifest {
                    throw HistoryStoreError.unreadableHistoryPreserved
                }
                let previousItems = storedItems

                if let index = storedItems.firstIndex(where: {
                    $0.contentHash == classified.contentHash && $0.type == classified.type
                }) {
                    var existing = storedItems[index]
                    existing.timesCopied += 1
                    existing.lastCopiedAt = now
                    if let newSource = classified.sourceApp {
                        existing.sourceApp = newSource
                    }
                    storedItems.remove(at: index)
                    storedItems.insert(existing, at: 0)
                    let pruned = pruneLocked(config: config, now: now)
                    let budgetEvicted = try persistWithBudgetEvictionLocked(
                        previousItems: previousItems,
                        protectedItemID: existing.id
                    )
                    let blobsToRemove = unreferencedBlobNamesLocked(for: pruned + budgetEvicted)
                    let result = storedItems.first(where: { $0.id == existing.id }) ?? existing
                    return (result, blobsToRemove)
                }

                let itemID = UUID()
                let newItem = makeNewItem(
                    id: itemID,
                    classified: classified,
                    imageMetadata: nil,
                    richTextReference: nil,
                    now: now
                )
                storedItems.insert(newItem, at: 0)
                let pruned = pruneLocked(config: config, now: now)
                let budgetEvicted = try persistWithBudgetEvictionLocked(
                    previousItems: previousItems,
                    protectedItemID: itemID
                )
                let blobsToRemove = unreferencedBlobNamesLocked(for: pruned + budgetEvicted)
                let result = storedItems.first(where: { $0.id == itemID }) ?? newItem
                return (result, blobsToRemove)
            }
            removeBlobs(blobsToRemove)
            return recordedItem
        }

        return try recordWithBlobs(
            classified: classified,
            config: config,
            now: now,
            expectedClearGeneration: expectedClearGeneration
        )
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

    private func recordWithBlobs(
        classified: ContentClassifier.ClassifiedContent,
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
                            blobExistsAsRegularFile(named: $0, maxBytes: Self.maxThumbnailBlobBytes)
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
                        validateExisting: { readBlob(named: $0) == incomingRTF },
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
                        validateExisting: { readBlob(named: $0) == incomingHTML },
                        inFlightNames: &inFlightNames,
                        writtenNames: &writtenNames,
                        stagedAny: &stagedInThisIteration
                    )
                }

                if stagedInThisIteration {
                    onAfterStageBlobsForTesting?()
                }

                let outcome: CommitOutcome = try lock.withLock {
                    if let expected = expectedClearGeneration, expected != clearGeneration {
                        return .stale
                    }
                    if hasUnreadableManifest {
                        throw HistoryStoreError.unreadableHistoryPreserved
                    }

                    let previousItems = storedItems

                    if let index = storedItems.firstIndex(where: {
                        $0.contentHash == classified.contentHash && $0.type == classified.type
                    }) {
                        let previousItem = storedItems[index]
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

                        storedItems.remove(at: index)
                        storedItems.insert(existing, at: 0)
                        let pruned = pruneLocked(config: config, now: now)
                        let budgetEvicted = try persistWithBudgetEvictionLocked(
                            previousItems: previousItems,
                            protectedItemID: existing.id
                        )

                        for name in inFlightNames {
                            inFlightStagedBlobs.remove(name)
                        }
                        inFlightNames.removeAll()
                        let blobsToRemove = unreferencedBlobNamesLocked(
                            for: pruned + budgetEvicted + [previousItem],
                            extraCandidates: writtenNames
                        )
                        writtenNames.removeAll()
                        let result = storedItems.first(where: { $0.id == existing.id }) ?? existing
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
                        storedItems.insert(newItem, at: 0)
                        let pruned = pruneLocked(config: config, now: now)
                        let budgetEvicted = try persistWithBudgetEvictionLocked(
                            previousItems: previousItems,
                            protectedItemID: newItemID
                        )

                        for name in inFlightNames {
                            inFlightStagedBlobs.remove(name)
                        }
                        inFlightNames.removeAll()
                        let blobsToRemove = unreferencedBlobNamesLocked(
                            for: pruned + budgetEvicted,
                            extraCandidates: writtenNames
                        )
                        writtenNames.removeAll()
                        let result = storedItems.first(where: { $0.id == newItemID }) ?? newItem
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
        try lock.withLock {
            if hasUnreadableManifest {
                throw HistoryStoreError.unreadableHistoryPreserved
            }
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let previousItems = storedItems
            var updated = storedItems[index]
            updated.timesCopied += 1
            updated.lastCopiedAt = now
            storedItems.remove(at: index)
            storedItems.insert(updated, at: 0)
            try persistOrRollbackLocked(previousItems: previousItems)
            return updated
        }
    }

    @discardableResult
    public func togglePin(
        id: UUID,
        config: BuferConfig? = nil,
        now: Date = Date()
    ) throws -> ClipboardItem? {
        let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return (nil, [])
            }
            let previousItems = storedItems
            var didUnpin = false
            if storedItems[index].isPinned {
                storedItems[index].isPinned = false
                storedItems[index].pinnedAt = nil
                didUnpin = true
            } else {
                storedItems[index].isPinned = true
                storedItems[index].pinnedAt = now
            }
            let updated = storedItems[index]
            var removed: [ClipboardItem] = []
            if didUnpin, let config {
                removed = pruneLocked(config: config, now: now)
            }
            try persistOrRollbackLocked(previousItems: previousItems)
            let blobsToRemove = unreferencedBlobNamesLocked(for: removed)
            return (updated, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return updatedItem
    }

    /// Sets or clears a user-assigned display name for an entry.
    @discardableResult
    public func rename(id: UUID, customTitle: String?) throws -> ClipboardItem? {
        try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let previousItems = storedItems
            let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let normalized: String? = trimmed.isEmpty ? nil : String(trimmed.prefix(200))
            storedItems[index].customTitle = normalized
            let updated = storedItems[index]
            try persistOrRollbackLocked(previousItems: previousItems)
            return updated
        }
    }

    /// Replaces the text content of an editable entry (`.text`, `.link`, `.email`, `.color`),
    /// re-classifying type, metrics, and color/URL payloads while preserving pinning and custom title.
    @discardableResult
    public func updateContent(id: UUID, newText: String) throws -> ClipboardItem? {
        let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return (nil, [])
            }
            let existing = storedItems[index]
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

            let previousItems = storedItems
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

            storedItems[index] = updated
            try persistOrRollbackLocked(previousItems: previousItems)
            let blobsToRemove = unreferencedBlobNamesLocked(for: [previousItem])
            return (updated, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return updatedItem
    }

    /// Attaches fetched website metadata (title, preview image, favicon) to a `.link` entry.
    @discardableResult
    public func updateLinkMetadata(
        id: UUID,
        expectedURLString: String? = nil,
        pageTitle: String?,
        previewImageData: Data?,
        faviconData: Data?,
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

        if validPreviewData == nil && validFaviconData == nil {
            let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try lock.withLock {
                guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                    return (nil, [])
                }
                let existing = storedItems[index]
                guard existing.type == .link else {
                    return (nil, [])
                }
                if let expectedURLString, existing.urlString != expectedURLString {
                    return (nil, [])
                }

                let previousItems = storedItems
                let previousItem = existing
                var updated = existing
                updated.linkMetadata = LinkPreviewMetadata(
                    pageTitle: cleanedTitle,
                    previewImageFilename: nil,
                    faviconFilename: nil,
                    fetchedAt: fetchedAt,
                    metadataVersion: LinkPreviewMetadata.currentVersion
                )
                storedItems[index] = updated
                try persistOrRollbackLocked(previousItems: previousItems)
                let blobsToRemove = unreferencedBlobNamesLocked(for: [previousItem])
                return (updated, blobsToRemove)
            }
            removeBlobs(blobsToRemove)
            return updatedItem
        }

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

            let (updatedItem, blobsToRemove): (ClipboardItem?, [String]) = try lock.withLock {
                guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                    return (nil, [])
                }
                let existing = storedItems[index]
                guard existing.type == .link else {
                    return (nil, [])
                }
                if let expectedURLString, existing.urlString != expectedURLString {
                    return (nil, [])
                }

                let previousItems = storedItems
                let previousItem = existing
                var updated = existing
                updated.linkMetadata = LinkPreviewMetadata(
                    pageTitle: cleanedTitle,
                    previewImageFilename: previewFilename,
                    faviconFilename: faviconFilename,
                    fetchedAt: fetchedAt,
                    metadataVersion: LinkPreviewMetadata.currentVersion
                )
                storedItems[index] = updated
                try persistOrRollbackLocked(previousItems: previousItems)

                for name in inFlightNames {
                    inFlightStagedBlobs.remove(name)
                }
                inFlightNames.removeAll()
                let blobsToRemove = unreferencedBlobNamesLocked(
                    for: [previousItem],
                    extraCandidates: writtenNames
                )
                writtenNames.removeAll()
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
        let (removedItem, blobsToRemove): (ClipboardItem?, [String]) = try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return (nil, [])
            }
            let previousItems = storedItems
            let removed = storedItems.remove(at: index)
            try persistOrRollbackLocked(previousItems: previousItems)
            let blobsToRemove = unreferencedBlobNamesLocked(for: [removed])
            return (removed, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedItem
    }

    /// Removes every unpinned entry and its blobs, preserving pinned entries.
    @discardableResult
    public func clearUnpinned() throws -> Int {
        let (removedCount, blobsToRemove): (Int, [String]) = try lock.withLock {
            clearGeneration &+= 1
            let previousItems = storedItems
            let removed = storedItems.filter { !$0.isPinned }
            guard !removed.isEmpty else {
                return (0, [])
            }
            storedItems.removeAll { !$0.isPinned }
            try persistOrRollbackLocked(previousItems: previousItems)
            let blobsToRemove = unreferencedBlobNamesLocked(for: removed)
            return (removed.count, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedCount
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
        let (removedCount, blobsToRemove): (Int, [String]) = try lock.withLock {
            clearGeneration &+= 1
            let previousItems = storedItems
            let removed = storedItems.filter { !$0.isPinned && $0.lastCopiedAt >= cutoff }
            guard !removed.isEmpty else {
                return (0, [])
            }
            let removedIDs = Set(removed.map(\.id))
            storedItems.removeAll { removedIDs.contains($0.id) }
            try persistOrRollbackLocked(previousItems: previousItems)
            let blobsToRemove = unreferencedBlobNamesLocked(for: removed)
            return (removed.count, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedCount
    }

    /// Enforces the configured count, age, and manifest size limits on unpinned entries only.
    @discardableResult
    public func applyRetention(config: BuferConfig = .default, now: Date = Date()) throws -> Int {
        let (removedCount, blobsToRemove): (Int, [String]) = try lock.withLock {
            guard !storedItems.isEmpty else {
                return (0, [])
            }
            let previousItems = storedItems
            let pruned = pruneLocked(config: config, now: now)
            let budgetEvicted = try persistWithBudgetEvictionLocked(
                previousItems: previousItems,
                protectedItemID: nil,
                requireWrite: !pruned.isEmpty
            )
            let removed = pruned + budgetEvicted
            guard !removed.isEmpty else {
                return (0, [])
            }
            let blobsToRemove = unreferencedBlobNamesLocked(for: removed)
            return (removed.count, blobsToRemove)
        }
        removeBlobs(blobsToRemove)
        return removedCount
    }

    /// Deletes blob files on disk that are not referenced by any stored item.
    /// Skips deletion whenever an unreadable or preserved corrupt manifest exists so
    /// blobs needed to recover a broken history file are never wiped automatically.
    @discardableResult
    public func cleanupOrphanBlobs() -> Int {
        guard !lock.withLock({ hasUnreadableManifest }),
              !hasPreservedCorruptManifest() else {
            return 0
        }
        guard let entries = BuferPrivateStorage.listDirectoryEntriesWithoutFollowingSymlinks(at: blobsDirectoryURL),
              !entries.isEmpty else {
            return 0
        }
        let orphans: [String] = lock.withLock {
            guard !hasUnreadableManifest else {
                return []
            }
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

    private func hasPreservedCorruptManifest() -> Bool {
        guard let entries = BuferPrivateStorage.listDirectoryEntriesWithoutFollowingSymlinks(at: directoryURL) else {
            return true
        }
        return entries.contains { name in
            name.hasPrefix("history.corrupt-") && name.hasSuffix(".json")
        }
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
        let directoryDescriptor = open(blobsDirectoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryDescriptor >= 0 else {
            return false
        }
        defer { close(directoryDescriptor) }

        var dirStat = stat()
        guard fstat(directoryDescriptor, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR,
              dirStat.st_uid == getuid() else {
            return false
        }

        let descriptor = openat(directoryDescriptor, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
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

    /// Matches atomic temp files (`".<target>.<uuid>.tmp"`) belonging to any protected blob.
    private static func isActiveTempFile(_ name: String, protectedNames: Set<String>) -> Bool {
        guard name.count > 5, name.hasPrefix("."), name.hasSuffix(".tmp") else {
            return false
        }
        let withoutPrefixAndSuffix = name.dropFirst().dropLast(4)
        guard let separatorIndex = withoutPrefixAndSuffix.lastIndex(of: ".") else {
            return false
        }
        let targetFilename = String(withoutPrefixAndSuffix[..<separatorIndex])
        return protectedNames.contains(targetFilename)
    }

    private func encodeManifest(_ items: [ClipboardItem], using encoder: JSONEncoder) throws -> Data {
        let manifest = HistoryManifest(
            schemaVersion: Self.currentSchemaVersion,
            items: items
        )
        return try encoder.encode(manifest)
    }

    private func persistWithBudgetEvictionLocked(
        previousItems: [ClipboardItem],
        protectedItemID: UUID?,
        requireWrite: Bool = true
    ) throws -> [ClipboardItem] {
        do {
            if hasUnreadableManifest {
                throw HistoryStoreError.unreadableHistoryPreserved
            }
            var data = try encodeManifest(storedItems, using: manifestEncoder)
            if data.count <= maxManifestBytes {
                if requireWrite {
                    try BuferPrivateStorage.writeAtomically(data, to: historyFileURL, fileManager: fileManager)
                }
                return []
            }

            let evictable = storedItems
                .filter { !$0.isPinned && $0.id != protectedItemID }
                .sorted { lhs, rhs in
                    if lhs.lastCopiedAt != rhs.lastCopiedAt {
                        return lhs.lastCopiedAt < rhs.lastCopiedAt
                    }
                    return Self.isUUIDLessThan(rhs.id, lhs.id)
                }
            var evictableIndex = 0
            var evicted: [ClipboardItem] = []

            while data.count > maxManifestBytes {
                guard evictableIndex < evictable.count else {
                    throw HistoryStoreError.manifestTooLarge
                }
                let needed = data.count - maxManifestBytes
                var estimatedSaved = 0
                var batchIDs: Set<UUID> = []
                var remainingCount = storedItems.count

                while estimatedSaved < needed, evictableIndex < evictable.count {
                    let candidate = evictable[evictableIndex]
                    evictableIndex += 1
                    batchIDs.insert(candidate.id)
                    evicted.append(candidate)
                    let itemBytes = (try? manifestEncoder.encode(candidate).count) ?? 0
                    estimatedSaved += itemBytes + (remainingCount > 1 ? 1 : 0)
                    remainingCount -= 1
                }

                storedItems.removeAll { batchIDs.contains($0.id) }
                data = try encodeManifest(storedItems, using: manifestEncoder)
            }

            try BuferPrivateStorage.writeAtomically(data, to: historyFileURL, fileManager: fileManager)
            return evicted
        } catch {
            storedItems = previousItems
            throw error
        }
    }

    private func persistOrRollbackLocked(previousItems: [ClipboardItem]) throws {
        do {
            try persistLocked()
        } catch {
            storedItems = previousItems
            throw error
        }
    }

    private func persistLocked() throws {
        if hasUnreadableManifest {
            throw HistoryStoreError.unreadableHistoryPreserved
        }
        let data = try encodeManifest(storedItems, using: manifestEncoder)
        guard data.count <= maxManifestBytes else {
            throw HistoryStoreError.manifestTooLarge
        }
        try BuferPrivateStorage.writeAtomically(data, to: historyFileURL, fileManager: fileManager)
    }

    private static func isUUIDLessThan(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let a = lhs.uuid
        let b = rhs.uuid
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        if a.2 != b.2 { return a.2 < b.2 }
        if a.3 != b.3 { return a.3 < b.3 }
        if a.4 != b.4 { return a.4 < b.4 }
        if a.5 != b.5 { return a.5 < b.5 }
        if a.6 != b.6 { return a.6 < b.6 }
        if a.7 != b.7 { return a.7 < b.7 }
        if a.8 != b.8 { return a.8 < b.8 }
        if a.9 != b.9 { return a.9 < b.9 }
        if a.10 != b.10 { return a.10 < b.10 }
        if a.11 != b.11 { return a.11 < b.11 }
        if a.12 != b.12 { return a.12 < b.12 }
        if a.13 != b.13 { return a.13 < b.13 }
        if a.14 != b.14 { return a.14 < b.14 }
        return a.15 < b.15
    }

    private func pruneLocked(config: BuferConfig, now: Date) -> [ClipboardItem] {
        let cutoff = config.retentionPeriod.maxAge.map { now.addingTimeInterval(-$0) }
        var removedIndices: [Int] = []
        var survivingUnpinnedIndices: [Int] = []
        survivingUnpinnedIndices.reserveCapacity(storedItems.count)

        for index in storedItems.indices {
            let item = storedItems[index]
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
            survivingUnpinnedIndices.sort { lhsIndex, rhsIndex in
                let lhs = storedItems[lhsIndex]
                let rhs = storedItems[rhsIndex]
                if lhs.lastCopiedAt != rhs.lastCopiedAt {
                    return lhs.lastCopiedAt > rhs.lastCopiedAt
                }
                return Self.isUUIDLessThan(lhs.id, rhs.id)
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
        kept.reserveCapacity(storedItems.count - removedIndexSet.count)
        for index in storedItems.indices {
            if removedIndexSet.contains(index) {
                removed.append(storedItems[index])
            } else {
                kept.append(storedItems[index])
            }
        }
        storedItems = kept
        return removed
    }

    private func collectBlobNames(of item: ClipboardItem, into names: inout Set<String>) {
        if let image = item.image {
            names.insert(image.blobFilename)
            names.insert(image.thumbnailFilename)
        }
        if let richText = item.richText {
            if let rtf = richText.rtfBlobFilename {
                names.insert(rtf)
            }
            if let html = richText.htmlBlobFilename {
                names.insert(html)
            }
        }
        if let linkMetadata = item.linkMetadata {
            if let preview = linkMetadata.previewImageFilename {
                names.insert(preview)
            }
            if let favicon = linkMetadata.faviconFilename {
                names.insert(favicon)
            }
        }
    }

    private func referencedBlobNamesLocked() -> Set<String> {
        var names: Set<String> = []
        for item in storedItems {
            collectBlobNames(of: item, into: &names)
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

    private func unreferencedBlobNamesLocked(
        for removedItems: [ClipboardItem],
        extraCandidates: [String] = []
    ) -> [String] {
        var candidates: Set<String> = []
        for item in removedItems {
            collectBlobNames(of: item, into: &candidates)
        }
        for name in extraCandidates {
            candidates.insert(name)
        }
        guard !candidates.isEmpty else {
            return []
        }
        if !inFlightStagedBlobs.isEmpty {
            candidates.subtract(inFlightStagedBlobs)
            if candidates.isEmpty {
                return []
            }
        }
        for item in storedItems {
            if let image = item.image {
                candidates.remove(image.blobFilename)
                candidates.remove(image.thumbnailFilename)
            }
            if let richText = item.richText {
                if let rtf = richText.rtfBlobFilename {
                    candidates.remove(rtf)
                }
                if let html = richText.htmlBlobFilename {
                    candidates.remove(html)
                }
            }
            if let linkMetadata = item.linkMetadata {
                if let preview = linkMetadata.previewImageFilename {
                    candidates.remove(preview)
                }
                if let favicon = linkMetadata.faviconFilename {
                    candidates.remove(favicon)
                }
            }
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
        if preserve(historyFileURL, "history") {
            return LoadResult(items: [], hasUnreadableManifest: false, didPreserveCorruptManifest: true)
        }
        return LoadResult(items: [], hasUnreadableManifest: true, didPreserveCorruptManifest: false)
    }
}
