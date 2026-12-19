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

    private let directoryURL: URL
    private let blobsDirectoryURL: URL
    private let historyFileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private var storedItems: [ClipboardItem]
    private var clearGeneration: UInt64 = 0
    private var hasUnreadableManifest = false

    public init(
        directoryURL: URL = BuferConstants.supportDirectoryURL(),
        fileManager: FileManager = .default
    ) {
        self.directoryURL = directoryURL
        self.blobsDirectoryURL = directoryURL.appendingPathComponent("blobs", isDirectory: true)
        self.historyFileURL = directoryURL.appendingPathComponent("history.json", isDirectory: false)
        self.fileManager = fileManager
        if let descriptor = try? BuferConstants.openOrCreatePrivateDirectory(
            at: directoryURL,
            fileManager: fileManager
        ) {
            close(descriptor)
        }
        if let descriptor = try? BuferConstants.openOrCreatePrivateDirectory(
            at: blobsDirectoryURL,
            fileManager: fileManager
        ) {
            close(descriptor)
        }
        let loadResult = Self.loadItems(
            from: historyFileURL,
            in: directoryURL,
            fileManager: fileManager
        )
        self.storedItems = loadResult.items
        self.hasUnreadableManifest = loadResult.hasUnreadableManifest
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
            let previousItems = storedItems

            if let index = storedItems.firstIndex(where: {
                $0.contentHash == classified.contentHash && $0.type == classified.type
            }) {
                let previousRichText = storedItems[index].richText
                var existing = storedItems[index]
                existing.timesCopied += 1
                existing.lastCopiedAt = now
                if let newSource = classified.sourceApp {
                    existing.sourceApp = newSource
                }
                var newlyWrittenBlobs: [String] = []
                do {
                    if classified.rtfData != nil || classified.htmlData != nil {
                        var rtfFilename: String?
                        var htmlFilename: String?
                        if let rtfData = classified.rtfData {
                            let filename = "\(UUID().uuidString).rtf"
                            try writeBlobLocked(rtfData, named: filename, written: &newlyWrittenBlobs)
                            rtfFilename = filename
                        }
                        if let htmlData = classified.htmlData {
                            let filename = "\(UUID().uuidString).html"
                            try writeBlobLocked(htmlData, named: filename, written: &newlyWrittenBlobs)
                            htmlFilename = filename
                        }
                        existing.richText = RichTextPayloadReference(
                            rtfBlobFilename: rtfFilename,
                            htmlBlobFilename: htmlFilename
                        )
                    }

                    storedItems.remove(at: index)
                    storedItems.insert(existing, at: 0)
                    let removed = pruneLocked(config: config, now: now)
                    try persistOrRollbackLocked(previousItems: previousItems)
                    deleteBlobsLocked(for: removed)

                    if let previousRichText, previousRichText != existing.richText {
                        let referenced = referencedBlobNamesLocked()
                        var oldNames: Set<String> = []
                        if let rtf = previousRichText.rtfBlobFilename {
                            oldNames.insert(rtf)
                        }
                        if let html = previousRichText.htmlBlobFilename {
                            oldNames.insert(html)
                        }
                        for name in oldNames where !referenced.contains(name) {
                            _ = BuferPrivateStorage.removeBlob(named: name, in: blobsDirectoryURL)
                        }
                    }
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

                var richTextReference: RichTextPayloadReference?
                if classified.rtfData != nil || classified.htmlData != nil {
                    var rtfFilename: String?
                    var htmlFilename: String?
                    if let rtfData = classified.rtfData {
                        let filename = "\(itemID.uuidString).rtf"
                        try writeBlobLocked(rtfData, named: filename, written: &newlyWrittenBlobs)
                        rtfFilename = filename
                    }
                    if let htmlData = classified.htmlData {
                        let filename = "\(itemID.uuidString).html"
                        try writeBlobLocked(htmlData, named: filename, written: &newlyWrittenBlobs)
                        htmlFilename = filename
                    }
                    richTextReference = RichTextPayloadReference(
                        rtfBlobFilename: rtfFilename,
                        htmlBlobFilename: htmlFilename
                    )
                }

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
                let removed = pruneLocked(config: config, now: now)
                try persistOrRollbackLocked(previousItems: previousItems)

                deleteBlobsLocked(for: removed)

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
            storedItems.reduce(into: 0) { count, item in
                if !item.isPinned && item.lastCopiedAt >= cutoff {
                    count += 1
                }
            }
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

    /// Enforces the configured count and age limits on unpinned entries only.
    @discardableResult
    public func applyRetention(config: BuferConfig = .default, now: Date = Date()) throws -> Int {
        try lock.withLock {
            guard !storedItems.isEmpty else {
                return 0
            }
            let previousItems = storedItems
            let removed = pruneLocked(config: config, now: now)
            guard !removed.isEmpty else {
                return 0
            }
            try persistOrRollbackLocked(previousItems: previousItems)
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
            guard let entries = try? fileManager.contentsOfDirectory(atPath: blobsDirectoryURL.path) else {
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
        guard let entries = try? fileManager.contentsOfDirectory(atPath: directoryURL.path) else {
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
        return readBlobLocked(named: filename)
    }

    public func readThumbnailData(for item: ClipboardItem) -> Data? {
        guard let filename = item.image?.thumbnailFilename else {
            return nil
        }
        return readBlobLocked(named: filename)
    }

    public func readRTFData(for item: ClipboardItem) -> Data? {
        guard let filename = item.richText?.rtfBlobFilename else {
            return nil
        }
        return readBlobLocked(named: filename)
    }

    public func readHTMLData(for item: ClipboardItem) -> Data? {
        guard let filename = item.richText?.htmlBlobFilename else {
            return nil
        }
        return readBlobLocked(named: filename)
    }

    public func readLinkPreviewImageData(for item: ClipboardItem) -> Data? {
        guard let filename = item.linkMetadata?.previewImageFilename else {
            return nil
        }
        return readBlobLocked(named: filename)
    }

    public func readLinkFaviconData(for item: ClipboardItem) -> Data? {
        guard let filename = item.linkMetadata?.faviconFilename else {
            return nil
        }
        return readBlobLocked(named: filename)
    }

    // MARK: - Private helpers

    private func writeBlobLocked(_ data: Data, named filename: String, written: inout [String]) throws {
        guard Self.isValidBlobFilename(filename) else {
            return
        }
        let url = blobsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try BuferPrivateStorage.writeAtomically(data, to: url, fileManager: fileManager)
        written.append(filename)
    }

    private func readBlobLocked(named filename: String) -> Data? {
        guard Self.isValidBlobFilename(filename) else {
            return nil
        }
        let url = blobsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        return BuferPrivateStorage.readRegularFileIfExists(
            at: url,
            maxBytes: BuferConstants.maxBlobBytes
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
        let manifest = HistoryManifest(
            schemaVersion: Self.currentSchemaVersion,
            items: storedItems
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(manifest)
        guard data.count <= BuferConstants.maxHistoryManifestBytes else {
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
        in directoryURL: URL,
        fileManager: FileManager
    ) -> (items: [ClipboardItem], hasUnreadableManifest: Bool) {
        var fileStat = stat()
        if lstat(historyFileURL.path, &fileStat) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return ([], false)
            }
            return preserveCorruptManifest(
                at: historyFileURL,
                in: directoryURL,
                fileManager: fileManager
            )
        }
        guard let data = BuferPrivateStorage.readRegularFileIfExists(
            at: historyFileURL,
            maxBytes: BuferConstants.maxHistoryManifestBytes
        ) else {
            return preserveCorruptManifest(
                at: historyFileURL,
                in: directoryURL,
                fileManager: fileManager
            )
        }
        let decoder = JSONDecoder()
        if let manifest = try? decoder.decode(HistoryManifest.self, from: data) {
            return (manifest.items, false)
        }
        if let items = try? decoder.decode([ClipboardItem].self, from: data) {
            return (items, false)
        }
        return preserveCorruptManifest(
            at: historyFileURL,
            in: directoryURL,
            fileManager: fileManager
        )
    }

    private static func preserveCorruptManifest(
        at historyFileURL: URL,
        in directoryURL: URL,
        fileManager: FileManager
    ) -> (items: [ClipboardItem], hasUnreadableManifest: Bool) {
        let timestamp = Int(Date().timeIntervalSince1970)
        var backupURL = directoryURL.appendingPathComponent(
            "history.corrupt-\(timestamp).json",
            isDirectory: false
        )
        var suffix = 1
        while entryExists(atPath: backupURL.path) {
            backupURL = directoryURL.appendingPathComponent(
                "history.corrupt-\(timestamp)-\(suffix).json",
                isDirectory: false
            )
            suffix += 1
        }
        do {
            try fileManager.moveItem(at: historyFileURL, to: backupURL)
            var backupStat = stat()
            if lstat(backupURL.path, &backupStat) == 0,
               (backupStat.st_mode & S_IFMT) == S_IFREG {
                try? fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: backupURL.path
                )
            }
            return ([], false)
        } catch {
            return ([], true)
        }
    }

    private static func entryExists(atPath path: String) -> Bool {
        var entryStat = stat()
        return lstat(path, &entryStat) == 0
    }
}
