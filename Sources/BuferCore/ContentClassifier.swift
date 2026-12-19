import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

public struct PasteboardSnapshot: Sendable, Equatable {
    public var plainText: String?
    public var rtfData: Data?
    public var htmlData: Data?
    public var urlString: String?
    public var imageData: Data?
    public var imageIsPNG: Bool
    public var fileURLs: [URL]
    public var sourceApp: ClipboardSourceApp?
    public var pasteboardTypes: [String]

    public init(
        plainText: String? = nil,
        rtfData: Data? = nil,
        htmlData: Data? = nil,
        urlString: String? = nil,
        imageData: Data? = nil,
        imageIsPNG: Bool = false,
        fileURLs: [URL] = [],
        sourceApp: ClipboardSourceApp? = nil,
        pasteboardTypes: [String] = []
    ) {
        self.plainText = plainText
        self.rtfData = rtfData
        self.htmlData = htmlData
        self.urlString = urlString
        self.imageData = imageData
        self.imageIsPNG = imageIsPNG
        self.fileURLs = fileURLs
        self.sourceApp = sourceApp
        self.pasteboardTypes = pasteboardTypes
    }
}

public enum ContentClassifier {
    public struct ClassifiedImage: Sendable, Equatable {
        public let pngData: Data
        public let thumbnailData: Data
        public let width: Int
        public let height: Int
        public let byteSize: Int

        public init(pngData: Data, thumbnailData: Data, width: Int, height: Int) {
            self.pngData = pngData
            self.thumbnailData = thumbnailData
            self.width = width
            self.height = height
            self.byteSize = pngData.count
        }
    }

    public struct ClassifiedContent: Sendable, Equatable {
        public let type: ClipboardItemType
        public let contentHash: String
        public let title: String
        public let plainText: String?
        public let urlString: String?
        public let color: ColorPayload?
        public let image: ClassifiedImage?
        public let files: [FileEntryMetadata]
        public let rtfData: Data?
        public let htmlData: Data?
        public let sourceApp: ClipboardSourceApp?
        public let characterCount: Int
        public let wordCount: Int

        public init(
            type: ClipboardItemType,
            contentHash: String,
            title: String,
            plainText: String? = nil,
            urlString: String? = nil,
            color: ColorPayload? = nil,
            image: ClassifiedImage? = nil,
            files: [FileEntryMetadata] = [],
            rtfData: Data? = nil,
            htmlData: Data? = nil,
            sourceApp: ClipboardSourceApp? = nil,
            characterCount: Int = 0,
            wordCount: Int = 0
        ) {
            self.type = type
            self.contentHash = contentHash
            self.title = title
            self.plainText = plainText
            self.urlString = urlString
            self.color = color
            self.image = image
            self.files = files
            self.rtfData = rtfData
            self.htmlData = htmlData
            self.sourceApp = sourceApp
            self.characterCount = characterCount
            self.wordCount = wordCount
        }
    }

    /// Classifies a pasteboard snapshot with priority:
    /// file URLs -> image -> color -> email -> link -> text.
    public static func classify(_ snapshot: PasteboardSnapshot) -> ClassifiedContent? {
        if let fileContent = classifyFiles(snapshot) {
            return fileContent
        }
        if let imageContent = classifyImage(snapshot) {
            return imageContent
        }

        let trimmedText = snapshot.plainText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasText = !(trimmedText ?? "").isEmpty

        if hasText, let rawText = snapshot.plainText, let color = ColorParser.parse(rawText) {
            return ClassifiedContent(
                type: .color,
                contentHash: hashString(color.rawValue),
                title: color.rawValue,
                plainText: color.rawValue,
                color: color,
                sourceApp: snapshot.sourceApp,
                characterCount: color.rawValue.count,
                wordCount: 1
            )
        }

        if let email = classifyEmail(snapshot) {
            return ClassifiedContent(
                type: .email,
                contentHash: hashString(email.rawValue),
                title: email.address,
                plainText: email.rawValue,
                urlString: email.mailtoURL,
                sourceApp: snapshot.sourceApp,
                characterCount: email.rawValue.count,
                wordCount: 1
            )
        }

        if let link = classifyLink(snapshot) {
            return ClassifiedContent(
                type: .link,
                contentHash: hashString(link),
                title: link,
                plainText: link,
                urlString: link,
                sourceApp: snapshot.sourceApp,
                characterCount: link.count,
                wordCount: wordCount(of: link)
            )
        }

        return classifyText(snapshot)
    }

    // MARK: - Files

    private static func classifyFiles(_ snapshot: PasteboardSnapshot) -> ClassifiedContent? {
        let fileURLs = snapshot.fileURLs.filter { $0.isFileURL }
        guard !fileURLs.isEmpty else {
            return nil
        }

        let fileManager = FileManager.default
        let metadata: [FileEntryMetadata] = fileURLs.map { url in
            let path = url.path
            let attributes = try? fileManager.attributesOfItem(atPath: path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            return FileEntryMetadata(
                path: path,
                name: url.lastPathComponent,
                byteSize: max(0, size)
            )
        }

        let title: String
        if metadata.count == 1 {
            title = metadata[0].name
        } else {
            title = "\(metadata[0].name) +\(metadata.count - 1)"
        }

        let hashInput = metadata.map(\.path).sorted().joined(separator: "\n")
        return ClassifiedContent(
            type: .file,
            contentHash: hashString(hashInput),
            title: title,
            files: metadata,
            sourceApp: snapshot.sourceApp
        )
    }

    // MARK: - Images

    private static func classifyImage(_ snapshot: PasteboardSnapshot) -> ClassifiedContent? {
        guard let imageData = snapshot.imageData, !imageData.isEmpty else {
            return nil
        }
        // Skip oversized raw payloads before decoding.
        guard imageData.count <= BuferConstants.maxImagePayloadBytes else {
            return nil
        }

        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            return nil
        }

        let encodedPNG: Data
        if snapshot.imageIsPNG {
            guard isPNGData(imageData) else {
                return nil
            }
            encodedPNG = imageData
        } else {
            guard let transcoded = encodePNG(cgImage) else {
                return nil
            }
            encodedPNG = transcoded
        }

        guard encodedPNG.count <= BuferConstants.maxImagePayloadBytes else {
            return nil
        }

        guard let thumbnail = makeThumbnail(from: cgImage),
              let thumbnailData = encodePNG(thumbnail) else {
            return nil
        }

        let image = ClassifiedImage(
            pngData: encodedPNG,
            thumbnailData: thumbnailData,
            width: width,
            height: height
        )

        return ClassifiedContent(
            type: .image,
            contentHash: hashData(encodedPNG),
            title: "\(width)×\(height)",
            image: image,
            sourceApp: snapshot.sourceApp
        )
    }

    private static func isPNGData(_ data: Data) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= signature.count else {
            return false
        }
        return data.prefix(signature.count).elementsEqual(signature)
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        guard let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    private static func makeThumbnail(from image: CGImage) -> CGImage? {
        let maxDimension = BuferConstants.maxThumbnailDimension
        let width = image.width
        let height = image.height
        let largest = max(width, height)
        guard largest > 0 else {
            return nil
        }

        let scale = min(1.0, Double(maxDimension) / Double(largest))
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(height) * scale).rounded()))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    // MARK: - Emails

    private struct ClassifiedEmail {
        let address: String
        let rawValue: String
        let mailtoURL: String
    }

    private static func classifyEmail(_ snapshot: PasteboardSnapshot) -> ClassifiedEmail? {
        let candidates = [snapshot.urlString, snapshot.plainText]
        for candidate in candidates {
            guard let raw = candidate else {
                continue
            }
            if let email = validEmail(from: raw) {
                return email
            }
        }
        return nil
    }

    private static func validEmail(from raw: String) -> ClassifiedEmail? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 320,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }

        let address: String
        let mailtoURL: String
        if trimmed.lowercased().hasPrefix("mailto:") {
            let remainder = String(trimmed.dropFirst("mailto:".count))
            let addressPart = remainder.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            guard isValidEmailAddress(addressPart) else {
                return nil
            }
            address = addressPart
            mailtoURL = trimmed
        } else {
            guard isValidEmailAddress(trimmed) else {
                return nil
            }
            address = trimmed
            mailtoURL = "mailto:\(trimmed)"
        }

        return ClassifiedEmail(address: address, rawValue: trimmed, mailtoURL: mailtoURL)
    }

    public static func isValidEmailAddress(_ value: String) -> Bool {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return false
        }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, local.count <= 64,
              !domain.isEmpty, domain.count <= 253 else {
            return false
        }
        if local.hasPrefix(".") || local.hasSuffix(".") || local.contains("..") {
            return false
        }
        let allowedLocalPunctuation = Set(".!#$%&'*+/=?^_`{|}~-")
        guard local.unicodeScalars.allSatisfy({ scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || allowedLocalPunctuation.contains(Character(scalar))
        }) else {
            return false
        }

        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else {
            return false
        }
        for label in labels {
            guard !label.isEmpty, label.count <= 63,
                  !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
            guard label.unicodeScalars.allSatisfy({ scalar in
                (scalar >= "A" && scalar <= "Z")
                    || (scalar >= "a" && scalar <= "z")
                    || (scalar >= "0" && scalar <= "9")
                    || scalar == "-"
            }) else {
                return false
            }
        }
        guard let tld = labels.last,
              tld.count >= 2,
              tld.unicodeScalars.allSatisfy({ ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") }) else {
            return false
        }
        return true
    }

    // MARK: - Links

    private static func classifyLink(_ snapshot: PasteboardSnapshot) -> String? {
        let candidates = [snapshot.urlString, snapshot.plainText]
        for candidate in candidates {
            guard let raw = candidate else {
                continue
            }
            if let link = validLink(from: raw) {
                return link
            }
        }
        return nil
    }

    private static func validLink(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let url = URL(string: trimmed),
              url.scheme != nil else {
            return nil
        }

        switch scheme {
        case "http", "https", "ftp", "ftps":
            guard let host = components.host, !host.isEmpty else {
                return nil
            }
            return trimmed
        case "mailto", "tel", "sms":
            guard !components.path.isEmpty || components.host?.isEmpty == false else {
                return nil
            }
            return trimmed
        default:
            return nil
        }
    }

    // MARK: - Text

    private static func classifyText(_ snapshot: PasteboardSnapshot) -> ClassifiedContent? {
        let rtfData = snapshot.rtfData.flatMap { data in
            data.isEmpty || data.count > BuferConstants.maxImagePayloadBytes ? nil : data
        }
        let htmlData = snapshot.htmlData.flatMap { data in
            data.isEmpty || data.count > BuferConstants.maxImagePayloadBytes ? nil : data
        }
        let plainText = snapshot.plainText.flatMap { text in
            text.utf8.count > BuferConstants.maxTextPayloadBytes ? nil : text
        }

        let hasPlainText = !(plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        guard hasPlainText || rtfData != nil || htmlData != nil else {
            return nil
        }

        let contentHash: String
        if let plainText, hasPlainText {
            contentHash = hashString(plainText)
        } else if let rtfData {
            contentHash = hashData(rtfData)
        } else if let htmlData {
            contentHash = hashData(htmlData)
        } else {
            return nil
        }

        var resolvedText = hasPlainText ? plainText : nil
        if resolvedText == nil,
           let rtfData,
           let extracted = NSAttributedString(rtf: rtfData, documentAttributes: nil)?.string,
           extracted.utf8.count <= BuferConstants.maxTextPayloadBytes,
           !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedText = extracted
        }
        let title = makeTitle(from: resolvedText)
        let characterCount = resolvedText?.count ?? 0
        let words = resolvedText.map { wordCount(of: $0) } ?? 0

        return ClassifiedContent(
            type: .text,
            contentHash: contentHash,
            title: title,
            plainText: resolvedText,
            rtfData: rtfData,
            htmlData: htmlData,
            sourceApp: snapshot.sourceApp,
            characterCount: characterCount,
            wordCount: words
        )
    }

    private static func makeTitle(from text: String?) -> String {
        if let text {
            for line in text.components(separatedBy: .newlines) {
                let trimmedLine = line.trimmingCharacters(in: .whitespaces)
                if !trimmedLine.isEmpty {
                    return String(trimmedLine.prefix(200))
                }
            }
        }
        return ""
    }

    // MARK: - Hashing & metrics

    public static func hashData(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func hashString(_ string: String) -> String {
        hashData(Data(string.utf8))
    }

    public static func wordCount(of text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }
}
