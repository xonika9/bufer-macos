import AppKit
import BuferCore
import Darwin
import Foundation
import ImageIO

@MainActor
private final class TrackedImageCache {
    private let cache = NSCache<NSUUID, NSImage>()
    private var trackedIDs: Set<UUID> = []

    init(countLimit: Int, totalCostLimit: Int) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    var totalCostLimit: Int {
        cache.totalCostLimit
    }

    var liveCount: Int {
        trackedIDs.count(where: { image(for: $0) != nil })
    }

    func image(for id: UUID) -> NSImage? {
        cache.object(forKey: id as NSUUID)
    }

    func insert(_ image: NSImage, for id: UUID, cost: Int) {
        cache.setObject(image, forKey: id as NSUUID, cost: cost)
        trackedIDs.insert(id)
    }

    func remove(_ id: UUID) {
        cache.removeObject(forKey: id as NSUUID)
        trackedIDs.remove(id)
    }

    func prune(keeping validIDs: Set<UUID>) {
        for id in trackedIDs where !validIDs.contains(id) {
            cache.removeObject(forKey: id as NSUUID)
        }
        trackedIDs.formIntersection(validIDs)
    }

    func removeAll() {
        cache.removeAllObjects()
        trackedIDs.removeAll()
    }
}

/// Count-bounded LRU cache storing optional icon images so missing lookups are negative-cached
/// without letting positive or negative entries grow without bound.
@MainActor
private final class BoundedIconCache {
    struct Entry {
        let image: NSImage?
    }

    private let countLimit: Int
    private var entries: [String: Entry] = [:]
    private var order: [String] = [] // oldest first, most recently used last

    init(countLimit: Int) {
        self.countLimit = max(0, countLimit)
    }

    var count: Int {
        entries.count
    }

    func entry(forKey key: String) -> Entry? {
        guard let entry = entries[key] else {
            return nil
        }
        touch(key)
        return entry
    }

    func set(_ image: NSImage?, forKey key: String) {
        guard countLimit > 0 else {
            return
        }
        entries[key] = Entry(image: image)
        touch(key)
        evictIfNeeded()
    }

    func prune(keeping validKeys: Set<String>) {
        entries = entries.filter { validKeys.contains($0.key) }
        order.removeAll { !validKeys.contains($0) }
    }

    func removeMissing() {
        let missingKeys = Set(entries.compactMap { $0.value.image == nil ? $0.key : nil })
        guard !missingKeys.isEmpty else {
            return
        }
        for key in missingKeys {
            entries.removeValue(forKey: key)
        }
        order.removeAll { missingKeys.contains($0) }
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
    }

    private func touch(_ key: String) {
        if let index = order.firstIndex(of: key) {
            if index == order.count - 1 {
                return
            }
            order.remove(at: index)
        }
        order.append(key)
    }

    private func evictIfNeeded() {
        while entries.count > countLimit, !order.isEmpty {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}

/// A bounded decode of an image entry. `logicalSize` is the point size of the original image,
/// so a downscaled bitmap is still laid out like the original.
struct DecodedImagePreview: Sendable {
    let cgImage: CGImage
    let logicalSize: CGSize
}

/// What an image entry shows right now: the decoded preview, or its thumbnail while decoding.
struct EntryImagePreview {
    let image: NSImage
    let displaySize: CGSize
    let isThumbnailFallback: Bool
}

@MainActor
final class HistoryMediaCache {
    private struct FileTextPreview {
        let lastCopiedAt: Date
        let text: String?
    }

    private typealias FilePreviewLoad = (token: UUID, lastCopiedAt: Date, task: Task<Void, Never>)

    private struct MediaLoad {
        let token: UUID
        let sourceKey: String
        let task: Task<Void, Never>
    }

    nonisolated static let maxFilePreviewDimension = 1600

    private nonisolated static let previewableTextExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "yaml", "yml", "toml", "xml", "html", "htm",
        "css", "scss", "js", "mjs", "cjs", "ts", "tsx", "jsx", "swift", "py", "rb",
        "go", "rs", "c", "h", "cpp", "hpp", "m", "mm", "java", "kt", "sh", "zsh",
        "bash", "fish", "sql", "csv", "tsv", "ini", "conf", "cfg", "env", "log",
        "gitignore", "dockerfile", "makefile", "strings", "plist"
    ]

    static let defaultThumbnailCountLimit = 128
    static let defaultThumbnailTotalCostLimit = 8 * 1024 * 1024
    static let defaultLinkFaviconCountLimit = 128
    static let defaultLinkFaviconTotalCostLimit = 2 * 1024 * 1024
    static let defaultFileIconCountLimit = 128
    static let defaultAppIconCountLimit = 64
    nonisolated static let fallbackThumbnailMaxPixelSize = 64

    private let store: HistoryStore

    private let thumbnailCache: TrackedImageCache
    private let fullImageCache = TrackedImageCache(countLimit: 8, totalCostLimit: 64 * 1024 * 1024)
    private let linkPreviewImageCache = TrackedImageCache(countLimit: 12, totalCostLimit: 32 * 1024 * 1024)
    private let fileImagePreviewCache = TrackedImageCache(countLimit: 4, totalCostLimit: 32 * 1024 * 1024)
    private var fileImagePreviewTimestamps: [UUID: Date] = [:]
    private var missingFileImagePreviewIDs: Set<UUID> = []
    private let previewDecoder: @Sendable (Data) -> DecodedImagePreview?
    private let fileImageLoader: @Sendable (String) -> CGImage?
    private let fileTextLoader: @Sendable (String) -> String?
    private let fileIconLoader: @Sendable (String) -> CGImage?
    private let appIconLoader: @Sendable (String) -> CGImage?
    private var imagePreviewLoads: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    private var fileImagePreviewLoads: [UUID: FilePreviewLoad] = [:]
    private var fileTextPreviewLoads: [UUID: FilePreviewLoad] = [:]
    private var thumbnailLoads: [UUID: MediaLoad] = [:]
    private var linkPreviewImageLoads: [UUID: MediaLoad] = [:]
    private var linkFaviconLoads: [UUID: MediaLoad] = [:]
    private var fileIconLoads: [String: MediaLoad] = [:]
    private var appIconLoads: [String: MediaLoad] = [:]
    private var failedImagePreviewIDs: Set<UUID> = []
    private var failedThumbnailSources: [UUID: String] = [:]
    private var failedLinkPreviewSources: [UUID: String] = [:]
    private var failedLinkFaviconSources: [UUID: String] = [:]
    /// Called when a background preview load finishes, so observers can refresh.
    var onImagePreviewLoaded: (() -> Void)?
    private let linkFaviconCache: TrackedImageCache
    private let appIconCache: BoundedIconCache
    private let fileIconCache: BoundedIconCache
    private var fileTextPreviewCache: [UUID: FileTextPreview] = [:]
    private var previewLogicalSizes: [UUID: CGSize] = [:]
    private(set) var pruneCount: Int = 0

    init(
        store: HistoryStore,
        thumbnailCountLimit: Int = defaultThumbnailCountLimit,
        thumbnailTotalCostLimit: Int = defaultThumbnailTotalCostLimit,
        linkFaviconCountLimit: Int = defaultLinkFaviconCountLimit,
        linkFaviconTotalCostLimit: Int = defaultLinkFaviconTotalCostLimit,
        fileIconCountLimit: Int = defaultFileIconCountLimit,
        appIconCountLimit: Int = defaultAppIconCountLimit,
        previewDecoder: @escaping @Sendable (Data) -> DecodedImagePreview? = HistoryMediaCache.decodeImagePreview,
        fileImageLoader: @escaping @Sendable (String) -> CGImage? = HistoryMediaCache.readBoundedImageFile,
        fileTextLoader: @escaping @Sendable (String) -> String? = HistoryMediaCache.readTextFilePreview,
        fileIconLoader: @escaping @Sendable (String) -> CGImage? = HistoryMediaCache.loadFileIconCGImage,
        appIconLoader: @escaping @Sendable (String) -> CGImage? = HistoryMediaCache.loadAppIconCGImage
    ) {
        self.store = store
        self.previewDecoder = previewDecoder
        self.fileImageLoader = fileImageLoader
        self.fileTextLoader = fileTextLoader
        self.fileIconLoader = fileIconLoader
        self.appIconLoader = appIconLoader
        thumbnailCache = TrackedImageCache(
            countLimit: thumbnailCountLimit,
            totalCostLimit: thumbnailTotalCostLimit
        )
        linkFaviconCache = TrackedImageCache(
            countLimit: linkFaviconCountLimit,
            totalCostLimit: linkFaviconTotalCostLimit
        )
        fileIconCache = BoundedIconCache(countLimit: fileIconCountLimit)
        appIconCache = BoundedIconCache(countLimit: appIconCountLimit)
    }

    isolated deinit {
        cancelAllMediaLoads()
    }

    var cachedThumbnailCount: Int {
        thumbnailCache.liveCount
    }

    var cachedFaviconCount: Int {
        linkFaviconCache.liveCount
    }

    var cachedImageCount: Int {
        fullImageCache.liveCount
    }

    var cachedFileImageCount: Int {
        fileImagePreviewCache.liveCount
    }

    var cachedFileIconCount: Int {
        fileIconCache.count
    }

    var cachedAppIconCount: Int {
        appIconCache.count
    }

    func prune(
        keeping items: [ClipboardItem],
        validIDs: Set<UUID>? = nil,
        activeTargetBundleID: String? = nil
    ) {
        pruneCount += 1
        let validIDs = validIDs ?? Set(items.map(\.id))
        var validBundleIDs: Set<String> = []
        var validFilePaths: Set<String> = []
        if let activeTargetBundleID, !activeTargetBundleID.isEmpty {
            validBundleIDs.insert(activeTargetBundleID)
        }
        for item in items {
            if let bundleID = item.sourceApp?.bundleIdentifier, !bundleID.isEmpty {
                validBundleIDs.insert(bundleID)
            }
            for file in item.files {
                validFilePaths.insert(file.path)
            }
        }

        fileTextPreviewCache = fileTextPreviewCache.filter { validIDs.contains($0.key) }
        fileImagePreviewTimestamps = fileImagePreviewTimestamps.filter { validIDs.contains($0.key) }
        previewLogicalSizes = previewLogicalSizes.filter { validIDs.contains($0.key) }
        appIconCache.prune(keeping: validBundleIDs)
        fileIconCache.prune(keeping: validFilePaths)
        failedThumbnailSources = failedThumbnailSources.filter { validIDs.contains($0.key) }
        failedLinkPreviewSources = failedLinkPreviewSources.filter { validIDs.contains($0.key) }
        failedLinkFaviconSources = failedLinkFaviconSources.filter { validIDs.contains($0.key) }

        thumbnailCache.prune(keeping: validIDs)
        linkFaviconCache.prune(keeping: validIDs)
        fullImageCache.prune(keeping: validIDs)
        linkPreviewImageCache.prune(keeping: validIDs)
        fileImagePreviewCache.prune(keeping: validIDs)
        missingFileImagePreviewIDs.formIntersection(validIDs)
        failedImagePreviewIDs.formIntersection(validIDs)
        cancelImagePreviewLoads { !validIDs.contains($0) }
        cancelMediaLoads(
            keepingIDs: validIDs,
            bundleIDs: validBundleIDs,
            filePaths: validFilePaths
        )
    }

    func invalidateLinkMetadata(for id: UUID) {
        linkPreviewImageCache.remove(id)
        linkFaviconCache.remove(id)
        failedLinkPreviewSources.removeValue(forKey: id)
        failedLinkFaviconSources.removeValue(forKey: id)
        linkPreviewImageLoads.removeValue(forKey: id)?.task.cancel()
        linkFaviconLoads.removeValue(forKey: id)?.task.cancel()
    }

    /// Drops large images and everything read from user files, so a file that was edited or
    /// restored while the panel was hidden is read again on the next presentation.
    /// Returns whether a preview decode was interrupted and has to be requested again.
    @discardableResult
    func releaseLargeImages() -> Bool {
        let interruptedLoad = cancelAllMediaLoads()
        failedImagePreviewIDs.removeAll()
        failedThumbnailSources.removeAll()
        failedLinkPreviewSources.removeAll()
        failedLinkFaviconSources.removeAll()
        fullImageCache.removeAll()
        linkPreviewImageCache.removeAll()
        fileImagePreviewCache.removeAll()
        fileImagePreviewTimestamps.removeAll()
        missingFileImagePreviewIDs.removeAll()
        fileTextPreviewCache.removeAll()
        fileIconCache.removeAll()
        appIconCache.removeMissing()
        return interruptedLoad
    }

    @discardableResult
    func clearAll() -> Bool {
        thumbnailCache.removeAll()
        linkFaviconCache.removeAll()
        let interruptedLoad = releaseLargeImages()
        previewLogicalSizes.removeAll()
        appIconCache.removeAll()
        return interruptedLoad
    }

    /// Cache-only lookup; on a miss starts an off-main load and returns `nil` until it finishes.
    func linkPreviewImage(for item: ClipboardItem) -> NSImage? {
        if let cached = linkPreviewImageCache.image(for: item.id) {
            return cached
        }
        guard let filename = item.linkMetadata?.previewImageFilename else {
            return nil
        }
        if failedLinkPreviewSources[item.id] == filename {
            return nil
        }
        startLinkPreviewImageLoad(for: item, filename: filename)
        return nil
    }

    /// Cache-only lookup; on a miss starts an off-main load and returns `nil` until it finishes.
    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        if let cached = linkFaviconCache.image(for: item.id) {
            return cached
        }
        guard let filename = item.linkMetadata?.faviconFilename else {
            return nil
        }
        if failedLinkFaviconSources[item.id] == filename {
            return nil
        }
        startLinkFaviconLoad(for: item, filename: filename)
        return nil
    }

    /// Cache-only lookup; on a miss starts an off-main read/decode and returns `nil` until it finishes.
    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        if let cached = thumbnailCache.image(for: item.id) {
            return cached
        }
        guard item.image != nil else {
            return nil
        }
        let sourceKey = Self.thumbnailSourceKey(for: item)
        if failedThumbnailSources[item.id] == sourceKey {
            return nil
        }
        startThumbnailLoad(for: item, sourceKey: sourceKey)
        return nil
    }

    /// Returns the decoded preview, or a cached thumbnail while a background decode runs.
    /// Never decodes or reads images synchronously on the main actor.
    func imagePreview(for item: ClipboardItem) -> EntryImagePreview? {
        if let cached = fullImageCache.image(for: item.id) {
            return EntryImagePreview(image: cached, displaySize: cached.size, isThumbnailFallback: false)
        }
        guard let metadata = item.image, !failedImagePreviewIDs.contains(item.id) else {
            return nil
        }
        startImagePreviewLoad(for: item)
        guard let thumbnail = thumbnailCache.image(for: item.id) else {
            return nil
        }
        return EntryImagePreview(
            image: thumbnail,
            displaySize: previewLogicalSizes[item.id]
                ?? CGSize(width: metadata.width, height: metadata.height),
            isThumbnailFallback: true
        )
    }

    func isLoadingThumbnail(for id: UUID) -> Bool {
        thumbnailLoads[id] != nil
    }

    func thumbnailTask(for id: UUID) -> Task<Void, Never>? {
        thumbnailLoads[id]?.task
    }

    func linkPreviewImageTask(for id: UUID) -> Task<Void, Never>? {
        linkPreviewImageLoads[id]?.task
    }

    func linkFaviconTask(for id: UUID) -> Task<Void, Never>? {
        linkFaviconLoads[id]?.task
    }

    func fileIconTask(forPath path: String) -> Task<Void, Never>? {
        fileIconLoads[path]?.task
    }

    func appIconTask(for bundleIdentifier: String) -> Task<Void, Never>? {
        appIconLoads[bundleIdentifier]?.task
    }

    private static func thumbnailSourceKey(for item: ClipboardItem) -> String {
        "\(item.image?.blobFilename ?? "")|\(item.image?.thumbnailFilename ?? "")"
    }

    private static func makeImage(from cgImage: CGImage, logicalSize: CGSize? = nil) -> NSImage {
        let size = logicalSize ?? CGSize(width: cgImage.width, height: cgImage.height)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private func startThumbnailLoad(for item: ClipboardItem, sourceKey: String) {
        if let existing = thumbnailLoads[item.id] {
            if existing.sourceKey == sourceKey {
                return
            }
            thumbnailLoads.removeValue(forKey: item.id)?.task.cancel()
        }
        let id = item.id
        let token = UUID()
        let store = self.store
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let cgImage = Self.loadThumbnailCGImage(from: store, item: item)
            guard !Task.isCancelled else { return }
            await self?.finishThumbnailLoad(id: id, token: token, sourceKey: sourceKey, cgImage: cgImage)
        }
        thumbnailLoads[id] = MediaLoad(token: token, sourceKey: sourceKey, task: task)
    }

    private nonisolated static func loadThumbnailCGImage(
        from store: HistoryStore,
        item: ClipboardItem
    ) -> CGImage? {
        if let thumbnailData = store.readThumbnailData(for: item),
           let cgImage = BuferImageCodec.decodeBoundedImage(from: thumbnailData) {
            return cgImage
        }
        guard let imageData = store.readImageData(for: item) else {
            return nil
        }
        return BuferImageCodec.decodeBoundedImage(
            from: imageData,
            maxPixelSize: fallbackThumbnailMaxPixelSize
        )
    }

    private func finishThumbnailLoad(id: UUID, token: UUID, sourceKey: String, cgImage: CGImage?) {
        // Cancelling or replacing a load drops its token, so a stale decode never reaches the cache.
        guard thumbnailLoads[id]?.token == token else {
            return
        }
        thumbnailLoads.removeValue(forKey: id)
        guard let current = store.item(id: id),
              Self.thumbnailSourceKey(for: current) == sourceKey else {
            return
        }
        if let cgImage {
            let image = Self.makeImage(from: cgImage)
            let cost = Self.decodedByteCost(pixelWidth: cgImage.width, pixelHeight: cgImage.height)
            thumbnailCache.insert(image, for: id, cost: min(cost, thumbnailCache.totalCostLimit))
            failedThumbnailSources.removeValue(forKey: id)
        } else {
            failedThumbnailSources[id] = sourceKey
        }
        onImagePreviewLoaded?()
    }

    private func startLinkPreviewImageLoad(for item: ClipboardItem, filename: String) {
        if let existing = linkPreviewImageLoads[item.id] {
            if existing.sourceKey == filename {
                return
            }
            linkPreviewImageLoads.removeValue(forKey: item.id)?.task.cancel()
        }
        let id = item.id
        let token = UUID()
        let store = self.store
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let data = store.readLinkPreviewImageData(for: item)
            let cgImage = data.flatMap { BuferImageCodec.decodeBoundedImage(from: $0) }
            guard !Task.isCancelled else { return }
            await self?.finishLinkPreviewImageLoad(
                id: id,
                token: token,
                filename: filename,
                cgImage: cgImage
            )
        }
        linkPreviewImageLoads[id] = MediaLoad(token: token, sourceKey: filename, task: task)
    }

    private func finishLinkPreviewImageLoad(
        id: UUID,
        token: UUID,
        filename: String,
        cgImage: CGImage?
    ) {
        guard linkPreviewImageLoads[id]?.token == token else {
            return
        }
        linkPreviewImageLoads.removeValue(forKey: id)
        guard let current = store.item(id: id),
              current.linkMetadata?.previewImageFilename == filename else {
            return
        }
        if let cgImage {
            let image = Self.makeImage(from: cgImage)
            let cost = Self.decodedByteCost(pixelWidth: cgImage.width, pixelHeight: cgImage.height)
            linkPreviewImageCache.insert(
                image,
                for: id,
                cost: min(cost, linkPreviewImageCache.totalCostLimit)
            )
            failedLinkPreviewSources.removeValue(forKey: id)
        } else {
            failedLinkPreviewSources[id] = filename
        }
        onImagePreviewLoaded?()
    }

    private func startLinkFaviconLoad(for item: ClipboardItem, filename: String) {
        if let existing = linkFaviconLoads[item.id] {
            if existing.sourceKey == filename {
                return
            }
            linkFaviconLoads.removeValue(forKey: item.id)?.task.cancel()
        }
        let id = item.id
        let token = UUID()
        let store = self.store
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let data = store.readLinkFaviconData(for: item)
            let cgImage = data.flatMap { BuferImageCodec.decodeBoundedImage(from: $0) }
            guard !Task.isCancelled else { return }
            await self?.finishLinkFaviconLoad(
                id: id,
                token: token,
                filename: filename,
                cgImage: cgImage
            )
        }
        linkFaviconLoads[id] = MediaLoad(token: token, sourceKey: filename, task: task)
    }

    private func finishLinkFaviconLoad(
        id: UUID,
        token: UUID,
        filename: String,
        cgImage: CGImage?
    ) {
        guard linkFaviconLoads[id]?.token == token else {
            return
        }
        linkFaviconLoads.removeValue(forKey: id)
        guard let current = store.item(id: id),
              current.linkMetadata?.faviconFilename == filename else {
            return
        }
        if let cgImage {
            let image = Self.makeImage(from: cgImage)
            let cost = Self.decodedByteCost(pixelWidth: cgImage.width, pixelHeight: cgImage.height)
            linkFaviconCache.insert(
                image,
                for: id,
                cost: min(cost, linkFaviconCache.totalCostLimit)
            )
            failedLinkFaviconSources.removeValue(forKey: id)
        } else {
            failedLinkFaviconSources[id] = filename
        }
        onImagePreviewLoaded?()
    }

    private func cancelMediaLoads(
        keepingIDs validIDs: Set<UUID>,
        bundleIDs validBundleIDs: Set<String>,
        filePaths validFilePaths: Set<String>
    ) {
        for id in thumbnailLoads.keys where !validIDs.contains(id) {
            thumbnailLoads.removeValue(forKey: id)?.task.cancel()
        }
        for id in linkPreviewImageLoads.keys where !validIDs.contains(id) {
            linkPreviewImageLoads.removeValue(forKey: id)?.task.cancel()
        }
        for id in linkFaviconLoads.keys where !validIDs.contains(id) {
            linkFaviconLoads.removeValue(forKey: id)?.task.cancel()
        }
        for bundleID in appIconLoads.keys where !validBundleIDs.contains(bundleID) {
            appIconLoads.removeValue(forKey: bundleID)?.task.cancel()
        }
        for path in fileIconLoads.keys where !validFilePaths.contains(path) {
            fileIconLoads.removeValue(forKey: path)?.task.cancel()
        }
    }

    @discardableResult
    private func cancelAllMediaLoads() -> Bool {
        var didCancel = cancelImagePreviewLoads { _ in true }
        for id in thumbnailLoads.keys {
            thumbnailLoads.removeValue(forKey: id)?.task.cancel()
            didCancel = true
        }
        for id in linkPreviewImageLoads.keys {
            linkPreviewImageLoads.removeValue(forKey: id)?.task.cancel()
            didCancel = true
        }
        for id in linkFaviconLoads.keys {
            linkFaviconLoads.removeValue(forKey: id)?.task.cancel()
            didCancel = true
        }
        for bundleID in appIconLoads.keys {
            appIconLoads.removeValue(forKey: bundleID)?.task.cancel()
            didCancel = true
        }
        for path in fileIconLoads.keys {
            fileIconLoads.removeValue(forKey: path)?.task.cancel()
            didCancel = true
        }
        return didCancel
    }

    func isLoadingImagePreview(for id: UUID) -> Bool {
        imagePreviewLoads[id] != nil
    }

    func imagePreviewTask(for id: UUID) -> Task<Void, Never>? {
        imagePreviewLoads[id]?.task
    }

    func isLoadingFileImagePreview(for id: UUID) -> Bool {
        fileImagePreviewLoads[id] != nil
    }

    func fileImagePreviewTask(for id: UUID) -> Task<Void, Never>? {
        fileImagePreviewLoads[id]?.task
    }

    func isLoadingFileTextPreview(for id: UUID) -> Bool {
        fileTextPreviewLoads[id] != nil
    }

    func fileTextPreviewTask(for id: UUID) -> Task<Void, Never>? {
        fileTextPreviewLoads[id]?.task
    }

    @discardableResult
    func cancelImagePreviewLoads(where shouldCancel: (UUID) -> Bool) -> Bool {
        var didCancel = false
        for id in imagePreviewLoads.keys.filter(shouldCancel) {
            imagePreviewLoads.removeValue(forKey: id)?.task.cancel()
            didCancel = true
        }
        for id in fileImagePreviewLoads.keys.filter(shouldCancel) {
            fileImagePreviewLoads.removeValue(forKey: id)?.task.cancel()
            didCancel = true
        }
        for id in fileTextPreviewLoads.keys.filter(shouldCancel) {
            fileTextPreviewLoads.removeValue(forKey: id)?.task.cancel()
            didCancel = true
        }
        return didCancel
    }

    private func startImagePreviewLoad(for item: ClipboardItem) {
        guard imagePreviewLoads[item.id] == nil else {
            return
        }
        let id = item.id
        let token = UUID()
        let store = self.store
        let decoder = previewDecoder
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let data = store.readImageData(for: item)
            guard !Task.isCancelled else { return }
            let decoded = data.flatMap(decoder)
            await self?.finishImagePreviewLoad(id: id, token: token, decoded: decoded)
        }
        imagePreviewLoads[id] = (token: token, task: task)
    }

    private func finishImagePreviewLoad(id: UUID, token: UUID, decoded: DecodedImagePreview?) {
        // Cancelling a load drops its token, so a stale decode never gets past this guard.
        guard imagePreviewLoads[id]?.token == token else {
            return
        }
        imagePreviewLoads.removeValue(forKey: id)
        guard store.contains(id: id) else {
            return
        }
        if let decoded {
            let cost = Self.decodedByteCost(
                pixelWidth: decoded.cgImage.width,
                pixelHeight: decoded.cgImage.height
            )
            let rep = NSBitmapImageRep(cgImage: decoded.cgImage)
            rep.size = decoded.logicalSize
            let image = NSImage(size: decoded.logicalSize)
            image.addRepresentation(rep)
            previewLogicalSizes[id] = decoded.logicalSize
            // `NSCache` evicts an entry immediately when its cost alone exceeds the total limit.
            fullImageCache.insert(image, for: id, cost: min(cost, fullImageCache.totalCostLimit))
        } else {
            failedImagePreviewIDs.insert(id)
        }
        onImagePreviewLoaded?()
    }

    nonisolated static func decodeImagePreview(from data: Data) -> DecodedImagePreview? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let header = BuferImageCodec.validateHeader(of: source),
              let cgImage = BuferImageCodec.decodeBoundedImage(
                  from: source,
                  header: header,
                  maxPixelSize: maxFilePreviewDimension
              ) else {
            return nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        func pointsPerPixel(_ key: CFString) -> Double {
            guard let dpi = (properties?[key] as? NSNumber)?.doubleValue, dpi.isFinite, dpi > 0 else {
                return 1
            }
            return 72 / dpi
        }
        return DecodedImagePreview(
            cgImage: cgImage,
            logicalSize: CGSize(
                width: Double(header.orientedWidth) * pointsPerPixel(kCGImagePropertyDPIWidth),
                height: Double(header.orientedHeight) * pointsPerPixel(kCGImagePropertyDPIHeight)
            )
        )
    }

    /// Returns the cached decoded image preview for a file item, or kicks off an off-main-actor
    /// read/decode and returns `nil` until it completes.
    func filePreviewImage(for item: ClipboardItem) -> NSImage? {
        guard item.type == .file,
              item.files.count == 1,
              let first = item.files.first,
              !Self.isPreviewableTextFile(atPath: first.path) else {
            return nil
        }
        if fileImagePreviewTimestamps[item.id] == item.lastCopiedAt {
            if let cached = fileImagePreviewCache.image(for: item.id) {
                return cached
            }
            if missingFileImagePreviewIDs.contains(item.id) {
                return nil
            }
        } else {
            fileImagePreviewCache.remove(item.id)
            missingFileImagePreviewIDs.remove(item.id)
            fileImagePreviewTimestamps.removeValue(forKey: item.id)
        }
        startFileImagePreviewLoad(for: item, path: first.path)
        return nil
    }

    private func startFilePreviewLoad<Value: Sendable>(
        for item: ClipboardItem,
        path: String,
        loads keyPath: ReferenceWritableKeyPath<HistoryMediaCache, [UUID: FilePreviewLoad]>,
        loader: @escaping @Sendable (String) -> Value,
        finish: @escaping @MainActor @Sendable (UUID, UUID, Date, Value) -> Void
    ) {
        if let existing = self[keyPath: keyPath][item.id] {
            if existing.lastCopiedAt == item.lastCopiedAt { return }
            self[keyPath: keyPath].removeValue(forKey: item.id)?.task.cancel()
        }
        let id = item.id, lastCopiedAt = item.lastCopiedAt, token = UUID()
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let value = loader(path)
            guard !Task.isCancelled else { return }
            await finish(id, token, lastCopiedAt, value)
        }
        self[keyPath: keyPath][id] = (token: token, lastCopiedAt: lastCopiedAt, task: task)
    }

    private func finishFilePreviewLoad<Value>(
        id: UUID, token: UUID, lastCopiedAt: Date,
        loads keyPath: ReferenceWritableKeyPath<HistoryMediaCache, [UUID: FilePreviewLoad]>,
        value: Value,
        commit: @MainActor @Sendable (HistoryMediaCache, UUID, Date, Value) -> Void
    ) {
        // Cancelling or replacing a load drops its token, so a stale decode never reaches the cache.
        guard self[keyPath: keyPath][id]?.token == token else { return }
        self[keyPath: keyPath].removeValue(forKey: id)
        guard store.item(id: id)?.lastCopiedAt == lastCopiedAt else { return }
        commit(self, id, lastCopiedAt, value)
        onImagePreviewLoaded?()
    }

    private func startFileImagePreviewLoad(for item: ClipboardItem, path: String) {
        startFilePreviewLoad(
            for: item, path: path, loads: \.fileImagePreviewLoads, loader: fileImageLoader
        ) { [weak self] id, token, lastCopiedAt, cgImage in
            self?.finishFilePreviewLoad(
                id: id, token: token, lastCopiedAt: lastCopiedAt,
                loads: \.fileImagePreviewLoads, value: cgImage
            ) { cache, id, lastCopiedAt, cgImage in
                cache.fileImagePreviewTimestamps[id] = lastCopiedAt
                if let cgImage {
                    let size = NSSize(width: cgImage.width, height: cgImage.height)
                    let image = NSImage(cgImage: cgImage, size: size)
                    let cost = Self.decodedByteCost(pixelWidth: cgImage.width, pixelHeight: cgImage.height)
                    cache.missingFileImagePreviewIDs.remove(id)
                    cache.fileImagePreviewCache.insert(
                        image, for: id, cost: min(cost, cache.fileImagePreviewCache.totalCostLimit)
                    )
                } else {
                    cache.fileImagePreviewCache.remove(id)
                    cache.missingFileImagePreviewIDs.insert(id)
                }
            }
        }
    }

    /// Cache-only lookup; on a miss starts an off-main icon load and returns `nil` until it finishes.
    func fileIcon(for item: ClipboardItem) -> NSImage? {
        guard item.type == .file, let first = item.files.first else {
            return nil
        }
        return fileIcon(forPath: first.path)
    }

    /// Cache-only lookup; on a miss starts an off-main icon load and returns `nil` until it finishes.
    func fileIcon(forPath path: String) -> NSImage? {
        if let entry = fileIconCache.entry(forKey: path) {
            return entry.image
        }
        if fileIconLoads[path] == nil {
            let token = UUID()
            let loader = fileIconLoader
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled else { return }
                let cgImage = loader(path)
                guard !Task.isCancelled else { return }
                await self?.finishFileIconLoad(path: path, token: token, cgImage: cgImage)
            }
            fileIconLoads[path] = MediaLoad(token: token, sourceKey: path, task: task)
        }
        return nil
    }

    /// Cache-only lookup; on a miss starts an off-main icon load and returns `nil` until it finishes.
    func appIcon(for sourceApp: ClipboardSourceApp?) -> NSImage? {
        guard let bundleIdentifier = sourceApp?.bundleIdentifier, !bundleIdentifier.isEmpty else {
            return nil
        }
        if let entry = appIconCache.entry(forKey: bundleIdentifier) {
            return entry.image
        }
        if appIconLoads[bundleIdentifier] == nil {
            let token = UUID()
            let loader = appIconLoader
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled else { return }
                let cgImage = loader(bundleIdentifier)
                guard !Task.isCancelled else { return }
                await self?.finishAppIconLoad(
                    bundleIdentifier: bundleIdentifier,
                    token: token,
                    cgImage: cgImage
                )
            }
            appIconLoads[bundleIdentifier] = MediaLoad(
                token: token,
                sourceKey: bundleIdentifier,
                task: task
            )
        }
        return nil
    }

    nonisolated static func loadFileIconCGImage(forPath path: String) -> CGImage? {
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        return icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func finishFileIconLoad(path: String, token: UUID, cgImage: CGImage?) {
        guard fileIconLoads[path]?.token == token else {
            return
        }
        fileIconLoads.removeValue(forKey: path)
        let image = cgImage.map { Self.makeImage(from: $0) }
        fileIconCache.set(image, forKey: path)
        onImagePreviewLoaded?()
    }

    nonisolated static func loadAppIconCGImage(
        forBundleIdentifier bundleIdentifier: String
    ) -> CGImage? {
        let workspace = NSWorkspace.shared
        guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let icon = workspace.icon(forFile: appURL.path)
        return icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func finishAppIconLoad(
        bundleIdentifier: String,
        token: UUID,
        cgImage: CGImage?
    ) {
        guard appIconLoads[bundleIdentifier]?.token == token else {
            return
        }
        appIconLoads.removeValue(forKey: bundleIdentifier)
        let image = cgImage.map { Self.makeImage(from: $0) }
        appIconCache.set(image, forKey: bundleIdentifier)
        onImagePreviewLoaded?()
    }

    /// Returns the cached text preview for a single previewable text file, or kicks off an
    /// off-main-actor read and returns `nil` until it completes.
    func fileTextPreview(for item: ClipboardItem) -> String? {
        guard item.type == .file, item.files.count == 1, let file = item.files.first else {
            return nil
        }
        if let cached = fileTextPreviewCache[item.id], cached.lastCopiedAt == item.lastCopiedAt {
            return cached.text
        }
        guard Self.isPreviewableTextFile(atPath: file.path) else {
            return nil
        }
        startFileTextPreviewLoad(for: item, path: file.path)
        return nil
    }

    private func startFileTextPreviewLoad(for item: ClipboardItem, path: String) {
        startFilePreviewLoad(
            for: item, path: path, loads: \.fileTextPreviewLoads, loader: fileTextLoader
        ) { [weak self] id, token, lastCopiedAt, text in
            self?.finishFilePreviewLoad(
                id: id, token: token, lastCopiedAt: lastCopiedAt,
                loads: \.fileTextPreviewLoads, value: text
            ) { cache, id, lastCopiedAt, text in
                cache.fileTextPreviewCache[id] = FileTextPreview(lastCopiedAt: lastCopiedAt, text: text)
            }
        }
    }

    static func decodedByteCost(from data: Data, fallbackImage: NSImage? = nil) -> Int {
        if let dimensions = imagePixelDimensions(from: data) {
            return decodedByteCost(pixelWidth: dimensions.width, pixelHeight: dimensions.height)
        }
        if let fallbackImage {
            return decodedByteCost(of: fallbackImage)
        }
        return max(1, data.count)
    }

    static func decodedByteCost(of image: NSImage) -> Int {
        let width = image.size.width
        let height = image.size.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            return 1
        }
        let maxSafeDimension = Double(Int32.max)
        guard width <= maxSafeDimension, height <= maxSafeDimension else {
            return Int.max
        }
        return decodedByteCost(
            pixelWidth: Int(width.rounded(.up)),
            pixelHeight: Int(height.rounded(.up))
        )
    }

    private static func decodedByteCost(pixelWidth: Int, pixelHeight: Int) -> Int {
        guard pixelWidth > 0, pixelHeight > 0 else {
            return 1
        }
        let (pixels, pixelsOverflow) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        if pixelsOverflow {
            return Int.max
        }
        let (bytes, bytesOverflow) = pixels.multipliedReportingOverflow(by: 4)
        if bytesOverflow {
            return Int.max
        }
        return max(1, bytes)
    }

    private static func imagePixelDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard !data.isEmpty else {
            return nil
        }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              let header = BuferImageCodec.validateHeader(of: source, maxDimension: .max, maxPixels: .max) else {
            return nil
        }
        return (header.pixelWidth, header.pixelHeight)
    }

    private nonisolated static func readRegularFile(
        atPath path: String,
        maxFileSize: Int64,
        readLimit: (Int64) -> Int,
        stopAtLimit: Bool
    ) -> (data: Data, fileSize: Int)? {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { Darwin.close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0,
              info.st_size <= maxFileSize else {
            return nil
        }

        let limit = readLimit(info.st_size)
        let maxBytes = stopAtLimit ? limit : limit + 1
        var data = Data()
        data.reserveCapacity(min(Int(info.st_size), limit))
        var buffer = [UInt8](repeating: 0, count: min(maxBytes, 65_536))
        while data.count < maxBytes {
            if Task.isCancelled {
                return nil
            }
            let bytesRead = Darwin.read(fd, &buffer, min(buffer.count, maxBytes - data.count))
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard data.count <= limit, !Task.isCancelled else {
            return nil
        }
        return (data, Int(info.st_size))
    }

    nonisolated static func readBoundedImageFile(atPath path: String) -> CGImage? {
        guard let file = readRegularFile(
            atPath: path,
            maxFileSize: Int64(BuferConstants.maxImagePayloadBytes),
            readLimit: { _ in BuferConstants.maxImagePayloadBytes },
            stopAtLimit: false
        ) else {
            return nil
        }
        return BuferImageCodec.decodeBoundedImage(
            from: file.data,
            maxPixelSize: Self.maxFilePreviewDimension
        )
    }

    nonisolated static func isPreviewableTextFile(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let baseName = url.lastPathComponent.lowercased()
        let isKnownDotfile = ext.isEmpty && baseName.hasPrefix(".")
            && previewableTextExtensions.contains(String(baseName.dropFirst()))
        return isKnownDotfile || previewableTextExtensions.contains(ext)
            || baseName == "readme" || baseName == "license" || baseName == "makefile"
            || baseName == "dockerfile"
    }

    nonisolated static func readTextFilePreview(atPath path: String) -> String? {
        guard isPreviewableTextFile(atPath: path),
              let file = readRegularFile(
                  atPath: path,
                  maxFileSize: 512 * 1024,
                  readLimit: { min(Int($0), 8 * 1024) },
                  stopAtLimit: true
              ),
              !file.data.isEmpty else {
            return nil
        }
        let buffer = [UInt8](file.data)
        var endIndex = buffer.count
        if buffer.count < file.fileSize {
            endIndex = Self.utf8SafePrefixLength(in: buffer, count: buffer.count)
        }
        let slice = buffer.prefix(endIndex)
        guard !slice.isEmpty, !slice.contains(0) else {
            return nil
        }
        guard let decoded = String(bytes: slice, encoding: .utf8) else {
            return nil
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : decoded
    }

    private nonisolated static func utf8SafePrefixLength(in bytes: [UInt8], count: Int) -> Int {
        guard count > 0 else { return 0 }
        var index = count - 1
        var continuationCount = 0
        while index >= 0 && (bytes[index] & 0xC0) == 0x80 && continuationCount < 3 {
            continuationCount += 1
            index -= 1
        }
        guard index >= 0 else {
            return count
        }
        let lead = bytes[index]
        let expectedLength: Int
        if lead < 0x80 {
            expectedLength = 1
        } else if (lead & 0xE0) == 0xC0 {
            expectedLength = 2
        } else if (lead & 0xF0) == 0xE0 {
            expectedLength = 3
        } else if (lead & 0xF8) == 0xF0 {
            expectedLength = 4
        } else {
            return count
        }
        let availableLength = count - index
        return availableLength < expectedLength ? index : count
    }
}
