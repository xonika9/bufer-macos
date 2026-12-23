import Foundation

public enum ClipboardItemType: String, Codable, CaseIterable, Sendable, Equatable {
    case text
    case link
    case email
    case image
    case file
    case color
}

public enum ClipboardFilterType: String, Codable, CaseIterable, Sendable, Equatable {
    case all
    case text
    case link
    case email
    case image
    case file
    case color

    public init(itemType: ClipboardItemType) {
        switch itemType {
        case .text:
            self = .text
        case .link:
            self = .link
        case .email:
            self = .email
        case .image:
            self = .image
        case .file:
            self = .file
        case .color:
            self = .color
        }
    }

    public func matches(_ type: ClipboardItemType) -> Bool {
        self == .all || self == Self(itemType: type)
    }
}

public struct FileEntryMetadata: Codable, Sendable, Equatable, Hashable {
    public var path: String
    public var name: String
    public var byteSize: Int

    public init(path: String, name: String, byteSize: Int = 0) {
        self.path = path
        self.name = name
        self.byteSize = byteSize
    }
}

public struct ImageMetadata: Codable, Sendable, Equatable, Hashable {
    public var width: Int
    public var height: Int
    public var byteSize: Int
    public var blobFilename: String
    public var thumbnailFilename: String

    public init(
        width: Int,
        height: Int,
        byteSize: Int,
        blobFilename: String,
        thumbnailFilename: String
    ) {
        self.width = width
        self.height = height
        self.byteSize = byteSize
        self.blobFilename = blobFilename
        self.thumbnailFilename = thumbnailFilename
    }
}

public struct RichTextPayloadReference: Codable, Sendable, Equatable, Hashable {
    public var rtfBlobFilename: String?
    public var htmlBlobFilename: String?

    public init(rtfBlobFilename: String? = nil, htmlBlobFilename: String? = nil) {
        self.rtfBlobFilename = rtfBlobFilename
        self.htmlBlobFilename = htmlBlobFilename
    }
}

public struct LinkPreviewMetadata: Codable, Sendable, Equatable, Hashable {
    public static let currentVersion = 2
    public static let maxPartialRetries = 3

    public var pageTitle: String?
    public var previewImageFilename: String?
    public var faviconFilename: String?
    public var fetchedAt: Date
    public var metadataVersion: Int?
    /// Consecutive fetches whose preview image or favicon failed transiently; `nil` once complete.
    public var partialRetryCount: Int?

    public var needsRefresh: Bool {
        (metadataVersion ?? 1) < Self.currentVersion || isAwaitingPartialRetry
    }

    /// The page itself is up to date, but a transiently failed asset may still be retried.
    public var isAwaitingPartialRetry: Bool {
        guard (metadataVersion ?? 1) >= Self.currentVersion, let retries = partialRetryCount else {
            return false
        }
        return retries > 0 && retries < Self.maxPartialRetries
    }

    public init(
        pageTitle: String? = nil,
        previewImageFilename: String? = nil,
        faviconFilename: String? = nil,
        fetchedAt: Date = Date(),
        metadataVersion: Int? = LinkPreviewMetadata.currentVersion,
        partialRetryCount: Int? = nil
    ) {
        self.pageTitle = pageTitle
        self.previewImageFilename = previewImageFilename
        self.faviconFilename = faviconFilename
        self.fetchedAt = fetchedAt
        self.metadataVersion = metadataVersion
        self.partialRetryCount = partialRetryCount
    }
}

public struct ClipboardSourceApp: Codable, Sendable, Equatable, Hashable {
    public var bundleIdentifier: String
    public var name: String

    public init(bundleIdentifier: String, name: String) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }
}

public struct ClipboardItem: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var type: ClipboardItemType
    public var contentHash: String
    public var title: String
    public var customTitle: String?
    public var plainText: String?
    public var urlString: String?
    public var color: ColorPayload?
    public var image: ImageMetadata?
    public var files: [FileEntryMetadata]
    public var richText: RichTextPayloadReference?
    public var linkMetadata: LinkPreviewMetadata?
    public var sourceApp: ClipboardSourceApp?
    public var characterCount: Int
    public var wordCount: Int
    public var timesCopied: Int
    public var firstCopiedAt: Date
    public var lastCopiedAt: Date
    public var isPinned: Bool
    public var pinnedAt: Date?

    public var displayTitle: String {
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? title : trimmed
    }

    public var hasCustomTitle: Bool {
        !(customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    public init(
        id: UUID = UUID(),
        type: ClipboardItemType,
        contentHash: String,
        title: String,
        customTitle: String? = nil,
        plainText: String? = nil,
        urlString: String? = nil,
        color: ColorPayload? = nil,
        image: ImageMetadata? = nil,
        files: [FileEntryMetadata] = [],
        richText: RichTextPayloadReference? = nil,
        linkMetadata: LinkPreviewMetadata? = nil,
        sourceApp: ClipboardSourceApp? = nil,
        characterCount: Int = 0,
        wordCount: Int = 0,
        timesCopied: Int = 1,
        firstCopiedAt: Date,
        lastCopiedAt: Date,
        isPinned: Bool = false,
        pinnedAt: Date? = nil
    ) {
        self.id = id
        self.type = type
        self.contentHash = contentHash
        self.title = title
        self.customTitle = customTitle
        self.plainText = plainText
        self.urlString = urlString
        self.color = color
        self.image = image
        self.files = files
        self.richText = richText
        self.linkMetadata = linkMetadata
        self.sourceApp = sourceApp
        self.characterCount = characterCount
        self.wordCount = wordCount
        self.timesCopied = timesCopied
        self.firstCopiedAt = firstCopiedAt
        self.lastCopiedAt = lastCopiedAt
        self.isPinned = isPinned
        self.pinnedAt = pinnedAt
    }
}

extension ClipboardItem {
    /// Newest `lastCopiedAt` first; equal dates fall back to ascending `id` for a stable order.
    static func isOrderedNewestFirst(_ lhs: ClipboardItem, _ rhs: ClipboardItem) -> Bool {
        if lhs.lastCopiedAt != rhs.lastCopiedAt {
            return lhs.lastCopiedAt > rhs.lastCopiedAt
        }
        return lhs.id < rhs.id
    }
}
