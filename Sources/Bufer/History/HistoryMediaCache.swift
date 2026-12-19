import AppKit
import BuferCore
import Darwin
import Foundation
import ImageIO

@MainActor
final class HistoryMediaCache {
    private static let maxFilePreviewDimension = 1600

    private static let previewableTextExtensions: Set<String> = [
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

    private static let maxSourceImageDimension = 16_384
    private static let maxSourceImagePixels = 64_000_000

    private let store: HistoryStore

    private let thumbnailCache = NSCache<NSUUID, NSImage>()
    private var thumbnailCacheKeys: Set<UUID> = []
    private let fullImageCache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 8
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private var fullImageCacheKeys: Set<UUID> = []

    private let linkPreviewImageCache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 12
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private var linkPreviewImageCacheKeys: Set<UUID> = []

    private let fileImagePreviewCache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 4
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private var fileImagePreviewCacheKeys: Set<UUID> = []
    private var missingFileImagePreviewIDs: Set<UUID> = []

    private let linkFaviconCache = NSCache<NSUUID, NSImage>()
    private var linkFaviconCacheKeys: Set<UUID> = []
    private var appIconCache: [String: NSImage?] = [:]
    private var fileIconCache: [String: NSImage?] = [:]
    private var fileTextPreviewCache: [UUID: String?] = [:]
    private(set) var pruneCount: Int = 0

    init(
        store: HistoryStore,
        thumbnailCountLimit: Int = defaultThumbnailCountLimit,
        thumbnailTotalCostLimit: Int = defaultThumbnailTotalCostLimit,
        linkFaviconCountLimit: Int = defaultLinkFaviconCountLimit,
        linkFaviconTotalCostLimit: Int = defaultLinkFaviconTotalCostLimit
    ) {
        self.store = store
        thumbnailCache.countLimit = thumbnailCountLimit
        thumbnailCache.totalCostLimit = thumbnailTotalCostLimit
        linkFaviconCache.countLimit = linkFaviconCountLimit
        linkFaviconCache.totalCostLimit = linkFaviconTotalCostLimit
    }

    var cachedThumbnailCount: Int {
        thumbnailCacheKeys.count(where: { thumbnailCache.object(forKey: $0 as NSUUID) != nil })
    }

    var cachedFaviconCount: Int {
        linkFaviconCacheKeys.count(where: { linkFaviconCache.object(forKey: $0 as NSUUID) != nil })
    }

    var cachedImageCount: Int {
        fullImageCacheKeys.count(where: { fullImageCache.object(forKey: $0 as NSUUID) != nil })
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
        appIconCache = appIconCache.filter { validBundleIDs.contains($0.key) }
        fileIconCache = fileIconCache.filter { validFilePaths.contains($0.key) }

        for id in thumbnailCacheKeys where !validIDs.contains(id) {
            thumbnailCache.removeObject(forKey: id as NSUUID)
        }
        thumbnailCacheKeys.formIntersection(validIDs)

        for id in linkFaviconCacheKeys where !validIDs.contains(id) {
            linkFaviconCache.removeObject(forKey: id as NSUUID)
        }
        linkFaviconCacheKeys.formIntersection(validIDs)

        for id in fullImageCacheKeys where !validIDs.contains(id) {
            fullImageCache.removeObject(forKey: id as NSUUID)
        }
        fullImageCacheKeys.formIntersection(validIDs)

        for id in linkPreviewImageCacheKeys where !validIDs.contains(id) {
            linkPreviewImageCache.removeObject(forKey: id as NSUUID)
        }
        linkPreviewImageCacheKeys.formIntersection(validIDs)

        for id in fileImagePreviewCacheKeys where !validIDs.contains(id) {
            fileImagePreviewCache.removeObject(forKey: id as NSUUID)
        }
        fileImagePreviewCacheKeys.formIntersection(validIDs)
        missingFileImagePreviewIDs.formIntersection(validIDs)
    }

    func invalidateLinkMetadata(for id: UUID) {
        linkPreviewImageCache.removeObject(forKey: id as NSUUID)
        linkPreviewImageCacheKeys.remove(id)
        linkFaviconCache.removeObject(forKey: id as NSUUID)
        linkFaviconCacheKeys.remove(id)
    }

    func releaseLargeImages() {
        fullImageCache.removeAllObjects()
        fullImageCacheKeys.removeAll()
        linkPreviewImageCache.removeAllObjects()
        linkPreviewImageCacheKeys.removeAll()
        fileImagePreviewCache.removeAllObjects()
        fileImagePreviewCacheKeys.removeAll()
        missingFileImagePreviewIDs.removeAll()
    }

    func clearAll() {
        thumbnailCache.removeAllObjects()
        thumbnailCacheKeys.removeAll()
        linkFaviconCache.removeAllObjects()
        linkFaviconCacheKeys.removeAll()
        fileTextPreviewCache.removeAll()
        releaseLargeImages()
        appIconCache.removeAll()
        fileIconCache.removeAll()
    }

    func linkPreviewImage(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.previewImageFilename != nil else {
            return nil
        }
        let key = item.id as NSUUID
        if let cached = linkPreviewImageCache.object(forKey: key) {
            return cached
        }
        guard let data = store.readLinkPreviewImageData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        let cost = Self.decodedByteCost(from: data, fallbackImage: image)
        linkPreviewImageCache.setObject(image, forKey: key, cost: cost)
        linkPreviewImageCacheKeys.insert(item.id)
        return image
    }

    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.faviconFilename != nil else {
            return nil
        }
        let key = item.id as NSUUID
        if let cached = linkFaviconCache.object(forKey: key) {
            return cached
        }
        guard let data = store.readLinkFaviconData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        let cost = Self.decodedByteCost(from: data, fallbackImage: image)
        linkFaviconCache.setObject(image, forKey: key, cost: cost)
        linkFaviconCacheKeys.insert(item.id)
        return image
    }

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        let key = item.id as NSUUID
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        if let thumbnailData = store.readThumbnailData(for: item),
           let image = NSImage(data: thumbnailData) {
            let cost = Self.decodedByteCost(from: thumbnailData, fallbackImage: image)
            thumbnailCache.setObject(image, forKey: key, cost: cost)
            thumbnailCacheKeys.insert(item.id)
            return image
        }
        guard let imageData = store.readImageData(for: item),
              let fallback = Self.downsampledThumbnailImage(
                  from: imageData,
                  maxPixelSize: Self.fallbackThumbnailMaxPixelSize
              ) else {
            return nil
        }
        thumbnailCache.setObject(fallback.image, forKey: key, cost: fallback.cost)
        thumbnailCacheKeys.insert(item.id)
        return fallback.image
    }

    func fullImage(for item: ClipboardItem) -> NSImage? {
        let key = item.id as NSUUID
        if let cached = fullImageCache.object(forKey: key) {
            return cached
        }
        guard let data = store.readImageData(for: item), let image = NSImage(data: data) else {
            return nil
        }
        let cost = Self.decodedByteCost(from: data, fallbackImage: image)
        fullImageCache.setObject(image, forKey: key, cost: cost)
        fullImageCacheKeys.insert(item.id)
        return image
    }

    func filePreviewImage(for item: ClipboardItem) -> NSImage? {
        guard item.type == .file, let first = item.files.first else {
            return nil
        }
        let key = item.id as NSUUID
        if let cached = fileImagePreviewCache.object(forKey: key) {
            return cached
        }
        if missingFileImagePreviewIDs.contains(item.id) {
            return nil
        }
        guard let image = Self.readBoundedImageFile(atPath: first.path) else {
            missingFileImagePreviewIDs.insert(item.id)
            return nil
        }
        fileImagePreviewCache.setObject(image, forKey: key, cost: Self.decodedByteCost(of: image))
        fileImagePreviewCacheKeys.insert(item.id)
        return image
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

    func fileTextPreview(for item: ClipboardItem) -> String? {
        guard item.type == .file, item.files.count == 1, let file = item.files.first else {
            return nil
        }
        if let cached = fileTextPreviewCache[item.id] {
            return cached
        }
        let preview = Self.readTextFilePreview(atPath: file.path)
        fileTextPreviewCache[item.id] = preview
        return preview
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
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0,
              height > 0 else {
            return nil
        }
        return (width, height)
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
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0,
              rawHeight > 0,
              rawWidth <= maxSourceImageDimension,
              rawHeight <= maxSourceImageDimension,
              Int64(rawWidth) * Int64(rawHeight) <= Int64(maxSourceImagePixels) else {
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

    private static func readBoundedImageFile(atPath path: String) -> NSImage? {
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

        guard let cgImage = BuferImageCodec.decodeBoundedImage(
            from: data,
            maxPixelSize: Self.maxFilePreviewDimension
        ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private static func readTextFilePreview(atPath path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let baseName = url.lastPathComponent.lowercased()
        let isKnownTextName = previewableTextExtensions.contains(ext)
            || baseName == "readme" || baseName == "license" || baseName == "makefile"
            || baseName == "dockerfile"
        guard isKnownTextName else {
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
        guard totalRead > 0 else {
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

    /// Trims an incomplete trailing multibyte UTF-8 sequence created by a fixed byte cutoff.
    private static func utf8SafePrefixLength(in bytes: [UInt8], count: Int) -> Int {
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
