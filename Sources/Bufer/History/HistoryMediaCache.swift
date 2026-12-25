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
    static let fallbackThumbnailMaxPixelSize = 64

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
    private var imagePreviewLoads: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    private var fileImagePreviewLoads: [UUID: (token: UUID, lastCopiedAt: Date, task: Task<Void, Never>)] = [:]
    private var fileTextPreviewLoads: [UUID: (token: UUID, lastCopiedAt: Date, task: Task<Void, Never>)] = [:]
    private var failedImagePreviewIDs: Set<UUID> = []
    /// Called when a background preview load finishes, so observers can refresh.
    var onImagePreviewLoaded: (() -> Void)?
    private let linkFaviconCache: TrackedImageCache
    private var appIconCache: [String: NSImage?] = [:]
    private var fileIconCache: [String: NSImage?] = [:]
    private var fileTextPreviewCache: [UUID: FileTextPreview] = [:]
    private var previewLogicalSizes: [UUID: CGSize] = [:]
    private(set) var pruneCount: Int = 0

    init(
        store: HistoryStore,
        thumbnailCountLimit: Int = defaultThumbnailCountLimit,
        thumbnailTotalCostLimit: Int = defaultThumbnailTotalCostLimit,
        linkFaviconCountLimit: Int = defaultLinkFaviconCountLimit,
        linkFaviconTotalCostLimit: Int = defaultLinkFaviconTotalCostLimit,
        previewDecoder: @escaping @Sendable (Data) -> DecodedImagePreview? = HistoryMediaCache.decodeImagePreview,
        fileImageLoader: @escaping @Sendable (String) -> CGImage? = HistoryMediaCache.readBoundedImageFile,
        fileTextLoader: @escaping @Sendable (String) -> String? = HistoryMediaCache.readTextFilePreview
    ) {
        self.store = store
        self.previewDecoder = previewDecoder
        self.fileImageLoader = fileImageLoader
        self.fileTextLoader = fileTextLoader
        thumbnailCache = TrackedImageCache(
            countLimit: thumbnailCountLimit,
            totalCostLimit: thumbnailTotalCostLimit
        )
        linkFaviconCache = TrackedImageCache(
            countLimit: linkFaviconCountLimit,
            totalCostLimit: linkFaviconTotalCostLimit
        )
    }

    isolated deinit {
        cancelImagePreviewLoads { _ in true }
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
        appIconCache = appIconCache.filter { validBundleIDs.contains($0.key) }
        fileIconCache = fileIconCache.filter { validFilePaths.contains($0.key) }

        thumbnailCache.prune(keeping: validIDs)
        linkFaviconCache.prune(keeping: validIDs)
        fullImageCache.prune(keeping: validIDs)
        linkPreviewImageCache.prune(keeping: validIDs)
        fileImagePreviewCache.prune(keeping: validIDs)
        missingFileImagePreviewIDs.formIntersection(validIDs)
        failedImagePreviewIDs.formIntersection(validIDs)
        cancelImagePreviewLoads { !validIDs.contains($0) }
    }

    func invalidateLinkMetadata(for id: UUID) {
        linkPreviewImageCache.remove(id)
        linkFaviconCache.remove(id)
    }

    /// Drops large images and everything read from user files, so a file that was edited or
    /// restored while the panel was hidden is read again on the next presentation.
    /// Returns whether a preview decode was interrupted and has to be requested again.
    @discardableResult
    func releaseLargeImages() -> Bool {
        let interruptedLoad = cancelImagePreviewLoads { _ in true }
        failedImagePreviewIDs.removeAll()
        fullImageCache.removeAll()
        linkPreviewImageCache.removeAll()
        fileImagePreviewCache.removeAll()
        fileImagePreviewTimestamps.removeAll()
        missingFileImagePreviewIDs.removeAll()
        fileTextPreviewCache.removeAll()
        fileIconCache = fileIconCache.filter { $0.value != nil }
        return interruptedLoad
    }

    @discardableResult
    func clearAll() -> Bool {
        thumbnailCache.removeAll()
        linkFaviconCache.removeAll()
        let interruptedLoad = releaseLargeImages()
        previewLogicalSizes.removeAll()
        appIconCache.removeAll()
        fileIconCache.removeAll()
        return interruptedLoad
    }

    func linkPreviewImage(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.previewImageFilename != nil else {
            return nil
        }
        if let cached = linkPreviewImageCache.image(for: item.id) {
            return cached
        }
        guard let data = store.readLinkPreviewImageData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        let cost = Self.decodedByteCost(from: data, fallbackImage: image)
        linkPreviewImageCache.insert(image, for: item.id, cost: cost)
        return image
    }

    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.faviconFilename != nil else {
            return nil
        }
        if let cached = linkFaviconCache.image(for: item.id) {
            return cached
        }
        guard let data = store.readLinkFaviconData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        let cost = Self.decodedByteCost(from: data, fallbackImage: image)
        linkFaviconCache.insert(image, for: item.id, cost: cost)
        return image
    }

    private func cachedOrStoredThumbnailImage(for item: ClipboardItem) -> NSImage? {
        if let cached = thumbnailCache.image(for: item.id) {
            return cached
        }
        if let thumbnailData = store.readThumbnailData(for: item),
           let image = NSImage(data: thumbnailData) {
            let cost = Self.decodedByteCost(from: thumbnailData, fallbackImage: image)
            thumbnailCache.insert(image, for: item.id, cost: cost)
            return image
        }
        return nil
    }

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        if let cachedOrStored = cachedOrStoredThumbnailImage(for: item) {
            return cachedOrStored
        }
        guard let imageData = store.readImageData(for: item),
              let fallback = Self.downsampledThumbnailImage(
                  from: imageData,
                  maxPixelSize: Self.fallbackThumbnailMaxPixelSize
              ) else {
            return nil
        }
        thumbnailCache.insert(fallback.image, for: item.id, cost: fallback.cost)
        return fallback.image
    }

    /// Returns the decoded preview, or a cached/stored thumbnail while a background decode runs.
    /// Never decodes the original image synchronously on the main actor.
    func imagePreview(for item: ClipboardItem) -> EntryImagePreview? {
        if let cached = fullImageCache.image(for: item.id) {
            return EntryImagePreview(image: cached, displaySize: cached.size, isThumbnailFallback: false)
        }
        guard let metadata = item.image, !failedImagePreviewIDs.contains(item.id) else {
            return nil
        }
        startImagePreviewLoad(for: item)
        return cachedOrStoredThumbnailImage(for: item).map {
            EntryImagePreview(
                image: $0,
                displaySize: previewLogicalSizes[item.id]
                    ?? CGSize(width: metadata.width, height: metadata.height),
                isThumbnailFallback: true
            )
        }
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
        guard store.items.contains(where: { $0.id == id }) else {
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
        guard item.type == .file, let first = item.files.first else {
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

    private func startFileImagePreviewLoad(for item: ClipboardItem, path: String) {
        if let existing = fileImagePreviewLoads[item.id] {
            if existing.lastCopiedAt == item.lastCopiedAt {
                return
            }
            fileImagePreviewLoads.removeValue(forKey: item.id)?.task.cancel()
        }
        let id = item.id
        let lastCopiedAt = item.lastCopiedAt
        let token = UUID()
        let loader = fileImageLoader
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let cgImage = loader(path)
            guard !Task.isCancelled else { return }
            await self?.finishFileImagePreviewLoad(
                id: id,
                token: token,
                lastCopiedAt: lastCopiedAt,
                cgImage: cgImage
            )
        }
        fileImagePreviewLoads[id] = (token: token, lastCopiedAt: lastCopiedAt, task: task)
    }

    private func finishFileImagePreviewLoad(
        id: UUID,
        token: UUID,
        lastCopiedAt: Date,
        cgImage: CGImage?
    ) {
        // Cancelling or replacing a load drops its token, so a stale decode never reaches the cache.
        guard fileImagePreviewLoads[id]?.token == token else {
            return
        }
        fileImagePreviewLoads.removeValue(forKey: id)
        guard store.items.first(where: { $0.id == id })?.lastCopiedAt == lastCopiedAt else {
            return
        }
        fileImagePreviewTimestamps[id] = lastCopiedAt
        if let cgImage {
            let size = NSSize(width: cgImage.width, height: cgImage.height)
            let image = NSImage(cgImage: cgImage, size: size)
            let cost = Self.decodedByteCost(pixelWidth: cgImage.width, pixelHeight: cgImage.height)
            missingFileImagePreviewIDs.remove(id)
            fileImagePreviewCache.insert(image, for: id, cost: min(cost, fileImagePreviewCache.totalCostLimit))
        } else {
            fileImagePreviewCache.remove(id)
            missingFileImagePreviewIDs.insert(id)
        }
        onImagePreviewLoaded?()
    }

    func fileIcon(for item: ClipboardItem) -> NSImage? {
        guard item.type == .file, let first = item.files.first else {
            return nil
        }
        return cachedFileIcon(forPath: first.path)
    }

    func fileIcon(forPath path: String) -> NSImage {
        cachedFileIcon(forPath: path) ?? NSWorkspace.shared.icon(forFile: path)
    }

    func appIcon(for sourceApp: ClipboardSourceApp?) -> NSImage? {
        guard let bundleIdentifier = sourceApp?.bundleIdentifier, !bundleIdentifier.isEmpty else {
            return nil
        }
        if let cached = appIconCache[bundleIdentifier] {
            return cached
        }
        let workspace = NSWorkspace.shared
        guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            appIconCache.updateValue(nil, forKey: bundleIdentifier)
            return nil
        }
        let icon = workspace.icon(forFile: appURL.path)
        appIconCache[bundleIdentifier] = icon
        return icon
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
        if let existing = fileTextPreviewLoads[item.id] {
            if existing.lastCopiedAt == item.lastCopiedAt {
                return
            }
            fileTextPreviewLoads.removeValue(forKey: item.id)?.task.cancel()
        }
        let id = item.id
        let lastCopiedAt = item.lastCopiedAt
        let token = UUID()
        let loader = fileTextLoader
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let text = loader(path)
            guard !Task.isCancelled else { return }
            await self?.finishFileTextPreviewLoad(
                id: id,
                token: token,
                lastCopiedAt: lastCopiedAt,
                text: text
            )
        }
        fileTextPreviewLoads[id] = (token: token, lastCopiedAt: lastCopiedAt, task: task)
    }

    private func finishFileTextPreviewLoad(
        id: UUID,
        token: UUID,
        lastCopiedAt: Date,
        text: String?
    ) {
        // Cancelling or replacing a load drops its token, so a stale read never reaches the cache.
        guard fileTextPreviewLoads[id]?.token == token else {
            return
        }
        fileTextPreviewLoads.removeValue(forKey: id)
        guard store.items.first(where: { $0.id == id })?.lastCopiedAt == lastCopiedAt else {
            return
        }
        fileTextPreviewCache[id] = FileTextPreview(lastCopiedAt: lastCopiedAt, text: text)
        onImagePreviewLoaded?()
    }

    private func cachedFileIcon(forPath path: String) -> NSImage? {
        if let cached = fileIconCache[path] {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path) else {
            fileIconCache.updateValue(nil, forKey: path)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        fileIconCache[path] = icon
        return icon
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

    private static func downsampledThumbnailImage(
        from data: Data,
        maxPixelSize: Int
    ) -> (image: NSImage, cost: Int)? {
        guard !data.isEmpty, maxPixelSize > 0 else {
            return nil
        }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              BuferImageCodec.validateHeader(of: source) != nil else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
              cgImage.width > 0,
              cgImage.height > 0,
              cgImage.width <= maxPixelSize,
              cgImage.height <= maxPixelSize else {
            return nil
        }

        let size = NSSize(width: cgImage.width, height: cgImage.height)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        let cost = decodedByteCost(pixelWidth: cgImage.width, pixelHeight: cgImage.height)
        return (image, cost)
    }

    nonisolated static func readBoundedImageFile(atPath path: String) -> CGImage? {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { Darwin.close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0,
              info.st_size <= Int64(BuferConstants.maxImagePayloadBytes) else {
            return nil
        }

        let maxBytes = BuferConstants.maxImagePayloadBytes
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if Task.isCancelled {
                return nil
            }
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0..<bytesRead])
                if data.count > maxBytes {
                    return nil
                }
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard !Task.isCancelled else {
            return nil
        }

        return BuferImageCodec.decodeBoundedImage(
            from: data,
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
        guard isPreviewableTextFile(atPath: path) else {
            return nil
        }

        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { Darwin.close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0,
              info.st_size <= 512 * 1024 else {
            return nil
        }

        let maxBytes = min(Int(info.st_size), 8 * 1024)
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        var totalRead = 0
        while totalRead < maxBytes {
            if Task.isCancelled {
                return nil
            }
            let chunkRead = buffer.withUnsafeMutableBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: totalRead), maxBytes - totalRead)
            }
            if chunkRead > 0 {
                totalRead += chunkRead
            } else if chunkRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard totalRead > 0, !Task.isCancelled else {
            return nil
        }
        var endIndex = totalRead
        if totalRead < Int(info.st_size) {
            endIndex = Self.utf8SafePrefixLength(in: buffer, count: totalRead)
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
