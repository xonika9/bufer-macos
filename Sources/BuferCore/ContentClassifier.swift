import CoreGraphics
import Foundation
import ImageIO

public struct PasteboardSnapshot: Sendable, Equatable {
    public var plainText: String?
    public var rtfData: Data?
    public var rtfPlainTextFallback: String?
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
        rtfPlainTextFallback: String? = nil,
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
        self.rtfPlainTextFallback = rtfPlainTextFallback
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

        let trimmedPlainText = snapshot.plainText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyTrimmedText = (trimmedPlainText?.isEmpty == false) ? trimmedPlainText : nil

        if let trimmed = nonEmptyTrimmedText, let color = ColorParser.parse(trimmed) {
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

        if let email = classifyEmail(snapshot, pretrimmedPlainText: nonEmptyTrimmedText) {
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

        if let link = classifyLink(snapshot, pretrimmedPlainText: nonEmptyTrimmedText) {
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

        return classifyText(snapshot, hasNonEmptyPlainText: nonEmptyTrimmedText != nil)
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
        guard imageData.count <= BuferConstants.maxImagePayloadBytes else {
            return nil
        }
        if snapshot.imageIsPNG, !isPNGData(imageData) {
            return nil
        }

        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let header = BuferImageCodec.validateHeader(of: source) else {
            return nil
        }

        let encodedPNG: Data
        let width: Int
        let height: Int
        let thumbnailSource: CGImage

        if snapshot.imageIsPNG && !header.requiresOrientationTransform {
            guard let decodedThumbnail = BuferImageCodec.decodeBoundedImage(
                from: source,
                header: header,
                maxPixelSize: BuferConstants.maxThumbnailDimension
            ) else {
                return nil
            }
            encodedPNG = imageData
            width = header.orientedWidth
            height = header.orientedHeight
            thumbnailSource = decodedThumbnail
        } else {
            guard let cgImage = BuferImageCodec.decodeBoundedImage(
                from: source,
                header: header
            ),
                  let transcoded = BuferImageCodec.encodePNG(cgImage) else {
                return nil
            }
            encodedPNG = transcoded
            width = cgImage.width
            height = cgImage.height
            thumbnailSource = cgImage
        }

        guard encodedPNG.count <= BuferConstants.maxImagePayloadBytes else {
            return nil
        }

        guard let thumbnail = makeThumbnail(from: thumbnailSource),
              let thumbnailData = BuferImageCodec.encodePNG(thumbnail) else {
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

    private static func makeThumbnail(from image: CGImage) -> CGImage? {
        BuferImageCodec.scaleToSRGB(
            image,
            maxDimension: BuferConstants.maxThumbnailDimension,
            redrawIfWithinBounds: true
        )
    }

    // MARK: - Emails

    private struct ClassifiedEmail {
        let address: String
        let rawValue: String
        let mailtoURL: String
    }

    private static func classifyEmail(
        _ snapshot: PasteboardSnapshot,
        pretrimmedPlainText: String?
    ) -> ClassifiedEmail? {
        if let rawURL = snapshot.urlString {
            let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let email = validEmail(fromTrimmed: trimmedURL) {
                return email
            }
        }
        if let trimmedText = pretrimmedPlainText,
           let email = validEmail(fromTrimmed: trimmedText) {
            return email
        }
        return nil
    }

    private static func validEmail(fromTrimmed trimmed: String) -> ClassifiedEmail? {
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 320,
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

    private static func classifyLink(
        _ snapshot: PasteboardSnapshot,
        pretrimmedPlainText: String?
    ) -> String? {
        if let rawURL = snapshot.urlString {
            let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let link = validLink(fromTrimmed: trimmedURL) {
                return link
            }
        }
        if let trimmedText = pretrimmedPlainText,
           let link = validLink(fromTrimmed: trimmedText) {
            return link
        }
        return nil
    }

    private static func validLink(fromTrimmed trimmed: String) -> String? {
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

    private static func classifyText(
        _ snapshot: PasteboardSnapshot,
        hasNonEmptyPlainText: Bool
    ) -> ClassifiedContent? {
        let rtfData = snapshot.rtfData.flatMap { data in
            data.isEmpty || data.count > BuferConstants.maxImagePayloadBytes ? nil : data
        }
        let htmlData = snapshot.htmlData.flatMap { data in
            data.isEmpty || data.count > BuferConstants.maxImagePayloadBytes ? nil : data
        }
        let plainText = snapshot.plainText.flatMap { text in
            text.utf8.count > BuferConstants.maxTextPayloadBytes ? nil : text
        }

        let hasPlainText = plainText != nil && hasNonEmptyPlainText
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
        if resolvedText == nil, let rtfData {
            let candidate = snapshot.rtfPlainTextFallback ?? extractPlainTextFromRTF(rtfData)
            if let extracted = candidate,
               extracted.utf8.count <= BuferConstants.maxTextPayloadBytes,
               !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedText = extracted
            }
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
        guard let text, !text.isEmpty else {
            return ""
        }
        let nonWhitespace = CharacterSet.whitespaces.inverted
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let newlineRange = text.rangeOfCharacter(from: .newlines, range: lineStart..<text.endIndex)
            let lineEnd = newlineRange?.lowerBound ?? text.endIndex
            let line = text[lineStart..<lineEnd]
            if let firstNonWhitespaceRange = line.rangeOfCharacter(from: nonWhitespace) {
                let afterLeading = line[firstNonWhitespaceRange.lowerBound..<lineEnd]
                if let cutoff = afterLeading.index(afterLeading.startIndex, offsetBy: 200, limitedBy: afterLeading.endIndex),
                   cutoff < afterLeading.endIndex,
                   afterLeading[cutoff..<afterLeading.endIndex].rangeOfCharacter(from: nonWhitespace) != nil {
                    return String(afterLeading[..<cutoff])
                }
                let trimmedLine = afterLeading.trimmingCharacters(in: .whitespaces)
                if !trimmedLine.isEmpty {
                    return String(trimmedLine.prefix(200))
                }
            }
            guard let nextStart = newlineRange?.upperBound else {
                break
            }
            lineStart = nextStart
        }
        return ""
    }

    // MARK: - Hashing & metrics

    public static func hashData(_ data: Data) -> String {
        BuferHashing.sha256Hex(data)
    }

    public static func hashString(_ string: String) -> String {
        BuferHashing.sha256Hex(string)
    }

    public static func wordCount(of text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// Pure-Foundation fallback RTF plain-text extractor so `BuferCore` never links `AppKit`.
    private static func extractPlainTextFromRTF(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: Array("{\\rtf".utf8)) else {
            return nil
        }

        let skippedDestinations: Set<String> = [
            "fonttbl", "colortbl", "stylesheet", "info", "pict", "object",
            "header", "footer", "headerl", "headerr", "headerf", "footerl",
            "footerr", "footerf", "listtable", "listoverridetable", "revtbl",
            "rsidtbl", "generator", "fldinst", "themedata", "colorschememapping"
        ]

        struct GroupState {
            var skip: Bool
            var uc: Int
        }

        var stack: [GroupState] = []
        var skip = false
        var uc = 1
        var output = ""
        var i = 0
        let count = bytes.count
        let maxOutputUTF8 = BuferConstants.maxTextPayloadBytes + 1

        while i < count && output.utf8.count <= maxOutputUTF8 {
            let byte = bytes[i]
            if byte == 0x7B { // '{'
                stack.append(GroupState(skip: skip, uc: uc))
                i += 1
                continue
            }
            if byte == 0x7D { // '}'
                if let previous = stack.popLast() {
                    skip = previous.skip
                    uc = previous.uc
                }
                i += 1
                continue
            }
            if byte == 0x0D || byte == 0x0A {
                i += 1
                continue
            }
            if byte == 0x5C { // '\\'
                i += 1
                guard i < count else { break }
                let next = bytes[i]
                if next == 0x5C || next == 0x7B || next == 0x7D {
                    if !skip { output.append(Character(UnicodeScalar(next))) }
                    i += 1
                } else if next == 0x7E { // \~ non-breaking space
                    if !skip { output.append("\u{00A0}") }
                    i += 1
                } else if next == 0x2D || next == 0x5F { // \- or \_
                    if !skip && next == 0x5F { output.append("-") }
                    i += 1
                } else if next == 0x2A { // \* ignorable destination
                    skip = true
                    i += 1
                } else if next == 0x27 { // \'hh hex escape
                    if i + 2 < count,
                       let hex = String(bytes: bytes[(i + 1)...(i + 2)], encoding: .ascii),
                       let value = UInt8(hex, radix: 16) {
                        if !skip {
                            output.append(Character(UnicodeScalar(value)))
                        }
                        i += 3
                    } else {
                        i += 1
                    }
                } else if (next >= 0x41 && next <= 0x5A) || (next >= 0x61 && next <= 0x7A) {
                    let wordStart = i
                    while i < count && ((bytes[i] >= 0x41 && bytes[i] <= 0x5A) || (bytes[i] >= 0x61 && bytes[i] <= 0x7A)) {
                        i += 1
                    }
                    let word = String(bytes: bytes[wordStart..<i], encoding: .ascii) ?? ""
                    let paramStart = i
                    if i < count && bytes[i] == 0x2D { // '-'
                        i += 1
                    }
                    let digitsStart = i
                    while i < count && bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                        i += 1
                    }
                    let param: Int? = (i > digitsStart)
                        ? Int(String(bytes: bytes[paramStart..<i], encoding: .ascii) ?? "")
                        : nil
                    if i < count && bytes[i] == 0x20 { // optional delimiting space
                        i += 1
                    }
                    if skippedDestinations.contains(word) {
                        skip = true
                    } else if word == "uc", let value = param, value >= 0 {
                        uc = value
                    } else if !skip {
                        switch word {
                        case "par", "line":
                            output.append("\n")
                        case "tab":
                            output.append("\t")
                        case "u":
                            if let rawCode = param {
                                let codeUnit = rawCode < 0 ? rawCode + 65_536 : rawCode
                                if let scalar = UnicodeScalar(codeUnit) {
                                    output.append(Character(scalar))
                                }
                                var remainingSkips = uc
                                while remainingSkips > 0 && i < count {
                                    if bytes[i] == 0x5C && i + 3 < count && bytes[i + 1] == 0x27 {
                                        i += 4
                                    } else if bytes[i] == 0x7B || bytes[i] == 0x7D {
                                        break
                                    } else {
                                        i += 1
                                    }
                                    remainingSkips -= 1
                                }
                            }
                        default:
                            break
                        }
                    }
                } else {
                    i += 1
                }
                continue
            }

            if !skip {
                output.append(Character(UnicodeScalar(byte)))
            }
            i += 1
        }

        return output.isEmpty ? nil : output
    }
}
