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
    private var storedItems: [ClipboardItem]
    private var clearGeneration: UInt64 = 0
    private let hasUnreadableManifest: Bool
    private let preservedCorruptManifest: Bool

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

        return try lock.withLock { () -> ClipboardItem? in
            if let expected = expectedClearGeneration, expected != clearGeneration {
                return nil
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
                existing.timesCopied += 1
                existing.lastCopiedAt = now
                if let newSource = classified.sourceApp {
                    existing.sourceApp = newSource
                }
                var newlyWrittenBlobs: [String] = []
                do {
                    if let richTextReference = try writeRichTextBlobsLocked(
                        rtfData: classified.rtfData,
                        htmlData: classified.htmlData,
                        prefix: nil,
                        written: &newlyWrittenBlobs
                    ) {
                        existing.richText = richTextReference
                    }

                    storedItems.remove(at: index)
                    storedItems.insert(existing, at: 0)
                    let pruned = pruneLocked(config: config, now: now)
                    let budgetEvicted = try persistWithBudgetEvictionLocked(
                        previousItems: previousItems,
                        protectedItemID: existing.id
                    )
                    deleteBlobsLocked(for: pruned + budgetEvicted + [previousItem])
                    return storedItems.first(where: { $0.id == existing.id }) ?? existing
                } catch {
                    storedItems = previousItems
                    for name in newlyWrittenBlobs {
                        _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
                    }
                    throw error
                }
            }

            let itemID = UUID()
            var newlyWrittenBlobs: [String] = []

            do {
                var imageMetadata: ImageMetadata?
                if let classifiedImage = classified.image {
                    let blobFilename = "\(itemID.uuidString).png"
                    let thumbnailFilename = "\(itemID.uuidString).thumb.png"
                    try writeBlobLocked(classifiedImage.pngData, named: blobFilename, written: &newlyWrittenBlobs)
                    try writeBlobLocked(classifiedImage.thumbnailData, named: thumbnailFilename, written: &newlyWrittenBlobs)
                    imageMetadata = ImageMetadata(
                        width: classifiedImage.width,
                        height: classifiedImage.height,
                        byteSize: classifiedImage.byteSize,
                        blobFilename: blobFilename,
                        thumbnailFilename: thumbnailFilename
                    )
                }

                let richTextReference = try writeRichTextBlobsLocked(
                    rtfData: classified.rtfData,
                    htmlData: classified.htmlData,
                    prefix: itemID.uuidString,
                    written: &newlyWrittenBlobs
                )

                let newItem = ClipboardItem(
                    id: itemID,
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

                storedItems.insert(newItem, at: 0)
                let pruned = pruneLocked(config: config, now: now)
                let budgetEvicted = try persistWithBudgetEvictionLocked(
                    previousItems: previousItems,
                    protectedItemID: itemID
                )

                deleteBlobsLocked(for: pruned + budgetEvicted)

                let referenced = referencedBlobNamesLocked()
                for name in newlyWrittenBlobs where !referenced.contains(name) {
                    _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
                }
                newlyWrittenBlobs.removeAll()

                return storedItems.first(where: { $0.id == itemID }) ?? newItem
            } catch {
                storedItems = previousItems
                for name in newlyWrittenBlobs {
                    _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
                }
                throw error
            }
        }
    }

    // MARK: - Mutation

    @discardableResult
    public func togglePin(
        id: UUID,
        config: BuferConfig? = nil,
        now: Date = Date()
    ) throws -> ClipboardItem? {
        try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return nil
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
            deleteBlobsLocked(for: removed)
            return updated
        }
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
        try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let existing = storedItems[index]
            guard existing.type != .image, existing.type != .file else {
                return nil
            }
            guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  newText.utf8.count <= BuferConstants.maxTextPayloadBytes else {
                return nil
            }
            let snapshot = PasteboardSnapshot(
                plainText: newText,
                sourceApp: existing.sourceApp,
                pasteboardTypes: ["public.utf8-plain-text"]
            )
            guard let classified = ContentClassifier.classify(snapshot) else {
                return nil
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
            deleteBlobsLocked(for: [previousItem])
            return updated
        }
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
        try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let existing = storedItems[index]
            guard existing.type == .link else {
                return nil
            }
            if let expectedURLString, existing.urlString != expectedURLString {
                return nil
            }

            let cleanedTitle: String? = {
                guard let raw = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else {
                    return nil
                }
                return String(raw.prefix(240))
            }()

            let previousItems = storedItems
            let previousItem = existing
            var newlyWrittenBlobs: [String] = []

            do {
                var previewFilename: String?
                if let previewImageData,
                   !previewImageData.isEmpty,
                   previewImageData.count <= BuferConstants.maxLinkPreviewImageBytes {
                    let filename = "\(id.uuidString).\(UUID().uuidString).linkpreview.png"
                    try writeBlobLocked(previewImageData, named: filename, written: &newlyWrittenBlobs)
                    previewFilename = filename
                }

                var faviconFilename: String?
                if let faviconData,
                   !faviconData.isEmpty,
                   faviconData.count <= BuferConstants.maxFaviconBytes {
                    let filename = "\(id.uuidString).\(UUID().uuidString).favicon.png"
                    try writeBlobLocked(faviconData, named: filename, written: &newlyWrittenBlobs)
                    faviconFilename = filename
                }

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
                deleteBlobsLocked(for: [previousItem])
                return updated
            } catch {
                storedItems = previousItems
                for name in newlyWrittenBlobs {
                    _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
                }
                throw error
            }
        }
    }

    @discardableResult
    public func delete(id: UUID) throws -> ClipboardItem? {
        try lock.withLock {
            guard let index = storedItems.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let previousItems = storedItems
            let removed = storedItems.remove(at: index)
            try persistOrRollbackLocked(previousItems: previousItems)
            deleteBlobsLocked(for: [removed])
            return removed
        }
    }

    /// Removes every unpinned entry and its blobs, preserving pinned entries.
    @discardableResult
    public func clearUnpinned() throws -> Int {
        try lock.withLock {
            clearGeneration &+= 1
            let previousItems = storedItems
            let removed = storedItems.filter { !$0.isPinned }
            guard !removed.isEmpty else {
                return 0
            }
            storedItems.removeAll { !$0.isPinned }
            try persistOrRollbackLocked(previousItems: previousItems)
            deleteBlobsLocked(for: removed)
            return removed.count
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
        try lock.withLock {
            clearGeneration &+= 1
            let previousItems = storedItems
            let removed = storedItems.filter { !$0.isPinned && $0.lastCopiedAt >= cutoff }
            guard !removed.isEmpty else {
                return 0
            }
            let removedIDs = Set(removed.map(\.id))
            storedItems.removeAll { removedIDs.contains($0.id) }
            try persistOrRollbackLocked(previousItems: previousItems)
            deleteBlobsLocked(for: removed)
            return removed.count
        }
    }

    /// Enforces the configured count, age, and manifest size limits on unpinned entries only.
    @discardableResult
    public func applyRetention(config: BuferConfig = .default, now: Date = Date()) throws -> Int {
        try lock.withLock {
            guard !storedItems.isEmpty else {
                return 0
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
                return 0
            }
            deleteBlobsLocked(for: removed)
            return removed.count
        }
    }

    /// Deletes blob files on disk that are not referenced by any stored item.
    /// Skips deletion whenever an unreadable or preserved corrupt manifest exists so
    /// blobs needed to recover a broken history file are never wiped automatically.
    @discardableResult
    public func cleanupOrphanBlobs() -> Int {
        lock.withLock {
            guard !hasUnreadableManifest, !hasPreservedCorruptManifestLocked() else {
                return 0
            }
            let referenced = referencedBlobNamesLocked()
            guard let entries = BuferPrivateStorage.listDirectoryEntriesWithoutFollowingSymlinks(at: blobsDirectoryURL) else {
                return 0
            }
            var removed = 0
            for name in entries where !referenced.contains(name) {
                if BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL) {
                    removed += 1
                }
            }
            return removed
        }
    }

    private func hasPreservedCorruptManifestLocked() -> Bool {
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
        return readBlobLocked(named: filename, maxBytes: BuferConstants.maxBlobBytes)
    }

    public func readThumbnailData(for item: ClipboardItem) -> Data? {
        guard let filename = item.image?.thumbnailFilename else {
            return nil
        }
        return readBlobLocked(named: filename, maxBytes: Self.maxThumbnailBlobBytes)
    }

    public func readRTFData(for item: ClipboardItem) -> Data? {
        guard let filename = item.richText?.rtfBlobFilename else {
            return nil
        }
        return readBlobLocked(named: filename, maxBytes: BuferConstants.maxBlobBytes)
    }

    public func readHTMLData(for item: ClipboardItem) -> Data? {
        guard let filename = item.richText?.htmlBlobFilename else {
            return nil
        }
        return readBlobLocked(named: filename, maxBytes: BuferConstants.maxBlobBytes)
    }

    public func readLinkPreviewImageData(for item: ClipboardItem) -> Data? {
        guard let filename = item.linkMetadata?.previewImageFilename else {
            return nil
        }
        return readBlobLocked(named: filename, maxBytes: BuferConstants.maxLinkPreviewImageBytes)
    }

    public func readLinkFaviconData(for item: ClipboardItem) -> Data? {
        guard let filename = item.linkMetadata?.faviconFilename else {
            return nil
        }
        return readBlobLocked(named: filename, maxBytes: BuferConstants.maxFaviconBytes)
    }

    // MARK: - Private helpers

    private func writeRichTextBlobsLocked(
        rtfData: Data?,
        htmlData: Data?,
        prefix: String?,
        written: inout [String]
    ) throws -> RichTextPayloadReference? {
        guard rtfData != nil || htmlData != nil else {
            return nil
        }
        var rtfFilename: String?
        var htmlFilename: String?
        if let rtfData {
            let filename = "\(prefix ?? UUID().uuidString).rtf"
            try writeBlobLocked(rtfData, named: filename, written: &written)
            rtfFilename = filename
        }
        if let htmlData {
            let filename = "\(prefix ?? UUID().uuidString).html"
            try writeBlobLocked(htmlData, named: filename, written: &written)
            htmlFilename = filename
        }
        return RichTextPayloadReference(
            rtfBlobFilename: rtfFilename,
            htmlBlobFilename: htmlFilename
        )
    }

    internal func writeBlobLocked(_ data: Data, named filename: String, written: inout [String]) throws {
        guard Self.isValidBlobFilename(filename) else {
            throw BuferPrivateStorageError.writeFailed(EINVAL)
        }
        let url = blobsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try BuferPrivateStorage.writeAtomically(data, to: url, fileManager: fileManager)
        written.append(filename)
    }

    private func readBlobLocked(named filename: String, maxBytes: Int) -> Data? {
        guard Self.isValidBlobFilename(filename) else {
            return nil
        }
        let url = blobsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        return BuferPrivateStorage.readRegularFileIfExists(
            at: url,
            maxBytes: maxBytes
        )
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
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var data = try encodeManifest(storedItems, using: encoder)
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
                    return lhs.id.uuidString > rhs.id.uuidString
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
                    let itemBytes = (try? encoder.encode(candidate).count) ?? 0
                    estimatedSaved += itemBytes + (remainingCount > 1 ? 1 : 0)
                    remainingCount -= 1
                }

                storedItems.removeAll { batchIDs.contains($0.id) }
                data = try encodeManifest(storedItems, using: encoder)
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encodeManifest(storedItems, using: encoder)
        guard data.count <= maxManifestBytes else {
            throw HistoryStoreError.manifestTooLarge
        }
        try BuferPrivateStorage.writeAtomically(data, to: historyFileURL, fileManager: fileManager)
    }

    private func pruneLocked(config: BuferConfig, now: Date) -> [ClipboardItem] {
        var removedSet: Set<UUID> = []

        if let maxAge = config.retentionPeriod.maxAge {
            let cutoff = now.addingTimeInterval(-maxAge)
            for item in storedItems where !item.isPinned && item.lastCopiedAt < cutoff {
                removedSet.insert(item.id)
            }
        }

        let limit = config.historyLimit.rawValue
        let unpinned = storedItems.filter { !$0.isPinned }
        if unpinned.count > limit {
            let sortedUnpinned = unpinned.sorted { lhs, rhs in
                if lhs.lastCopiedAt != rhs.lastCopiedAt {
                    return lhs.lastCopiedAt > rhs.lastCopiedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            for item in sortedUnpinned.dropFirst(limit) {
                removedSet.insert(item.id)
            }
        }

        guard !removedSet.isEmpty else {
            return []
        }
        let removed = storedItems.filter { removedSet.contains($0.id) }
        storedItems.removeAll { removedSet.contains($0.id) }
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

    private func deleteBlobsLocked(for removedItems: [ClipboardItem]) {
        guard !removedItems.isEmpty else {
            return
        }
        let referenced = referencedBlobNamesLocked()
        var candidates: Set<String> = []
        for item in removedItems {
            collectBlobNames(of: item, into: &candidates)
        }
        for name in candidates.subtracting(referenced) {
            _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
        }
    }

    private static func loadItems(
        from historyFileURL: URL,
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
        let decoder = JSONDecoder()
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
