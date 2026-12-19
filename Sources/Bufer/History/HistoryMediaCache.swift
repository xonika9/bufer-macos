import AppKit
import BuferCore
import Darwin
import Foundation
import ImageIO

@MainActor
final class HistoryMediaCache {
    private static let previewableTextExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "yaml", "yml", "toml", "xml", "html", "htm",
        "css", "scss", "js", "mjs", "cjs", "ts", "tsx", "jsx", "swift", "py", "rb",
        "go", "rs", "c", "h", "cpp", "hpp", "m", "mm", "java", "kt", "sh", "zsh",
        "bash", "fish", "sql", "csv", "tsv", "ini", "conf", "cfg", "env", "log",
        "gitignore", "dockerfile", "makefile", "strings", "plist"
    ]

    private let store: HistoryStore

    private var thumbnailCache: [UUID: NSImage] = [:]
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

    private var linkFaviconCache: [UUID: NSImage] = [:]
    private var appIconCache: [String: NSImage?] = [:]
    private var fileIconCache: [String: NSImage?] = [:]
    private var fileTextPreviewCache: [UUID: String?] = [:]

    init(store: HistoryStore) {
        self.store = store
    }

    var cachedThumbnailCount: Int {
        thumbnailCache.count
    }

    var cachedImageCount: Int {
        fullImageCacheKeys.count(where: { fullImageCache.object(forKey: $0 as NSUUID) != nil })
    }

    func prune(keeping items: [ClipboardItem], activeTargetBundleID: String? = nil) {
        let validIDs = Set(items.map(\.id))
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

        thumbnailCache = thumbnailCache.filter { validIDs.contains($0.key) }
        linkFaviconCache = linkFaviconCache.filter { validIDs.contains($0.key) }
        fileTextPreviewCache = fileTextPreviewCache.filter { validIDs.contains($0.key) }
        appIconCache = appIconCache.filter { validBundleIDs.contains($0.key) }
        fileIconCache = fileIconCache.filter { validFilePaths.contains($0.key) }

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
        linkFaviconCache.removeValue(forKey: id)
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
        thumbnailCache.removeAll()
        linkFaviconCache.removeAll()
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
        linkPreviewImageCache.setObject(image, forKey: key, cost: Self.decodedByteCost(of: image))
        linkPreviewImageCacheKeys.insert(item.id)
        return image
    }

    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.faviconFilename != nil else {
            return nil
        }
        if let cached = linkFaviconCache[item.id] {
            return cached
        }
        guard let data = store.readLinkFaviconData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        linkFaviconCache[item.id] = image
        return image
    }

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        if let cached = thumbnailCache[item.id] {
            return cached
        }
        let data = store.readThumbnailData(for: item) ?? store.readImageData(for: item)
        guard let data, let image = NSImage(data: data) else {
            return nil
        }
        thumbnailCache[item.id] = image
        return image
    }

    func fullImage(for item: ClipboardItem) -> NSImage? {
        let key = item.id as NSUUID
        if let cached = fullImageCache.object(forKey: key) {
            return cached
        }
        guard let data = store.readImageData(for: item), let image = NSImage(data: data) else {
            return nil
        }
        fullImageCache.setObject(image, forKey: key, cost: Self.decodedByteCost(of: image))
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

    private static func decodedByteCost(of image: NSImage) -> Int {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cgImage.width * cgImage.height * 4)
        }
        return max(1, Int(image.size.width * image.size.height * 4))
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

        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              cgImage.width > 0,
              cgImage.height > 0 else {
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

        let fd = Darwin.open(path, O_RDONLY)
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
        let bytesRead = Darwin.read(fd, &buffer, maxBytes)
        guard bytesRead > 0 else {
            return nil
        }
        let slice = buffer.prefix(bytesRead)
        guard !slice.contains(0) else {
            return nil
        }
        guard let decoded = String(bytes: slice, encoding: .utf8) else {
            return nil
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : decoded
    }
}
