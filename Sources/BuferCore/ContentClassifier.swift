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

    public static let maxLinkPayloadBytes = 64 * 1024
    public static let maxFileEntries = 500
    private static let maxTitleCharacters = 200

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
                title: String(link.prefix(maxTitleCharacters)),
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
        var seenPaths: Set<String> = []
        var fileURLs: [URL] = []
        fileURLs.reserveCapacity(min(snapshot.fileURLs.count, maxFileEntries))

        for url in snapshot.fileURLs where url.isFileURL {
            let dedupKey = url.standardizedFileURL.path
            guard seenPaths.insert(dedupKey).inserted else {
                continue
            }
            fileURLs.append(url)
            if fileURLs.count >= maxFileEntries {
                break
            }
        }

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
            guard !remainder.hasPrefix("//") else {
                return nil
            }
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
        guard let tld = labels.last else {
            return false
        }
        let isASCIIAlphaTLD = tld.count >= 2
            && tld.unicodeScalars.allSatisfy { ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") }
        if isASCIIAlphaTLD {
            return true
        }
        let loweredTLD = tld.lowercased()
        if loweredTLD.hasPrefix("xn--") {
            let suffix = loweredTLD.dropFirst(4)
            let alphanumericCount = suffix.unicodeScalars.reduce(into: 0) { count, scalar in
                if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                    count += 1
                }
            }
            return suffix.count >= 2
                && !suffix.hasPrefix("-")
                && alphanumericCount >= 2
                && suffix.unicodeScalars.allSatisfy { scalar in
                    (scalar >= "a" && scalar <= "z")
                        || (scalar >= "0" && scalar <= "9")
                        || scalar == "-"
                }
        }
        return false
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
              trimmed.utf8.count <= maxLinkPayloadBytes,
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
            guard let host = components.host,
                  !host.isEmpty,
                  !host.allSatisfy({ $0 == "." }),
                  !host.hasPrefix("."),
                  !host.contains("..") else {
                return nil
            }
            return trimmed
        case "mailto":
            guard components.host == nil else {
                return nil
            }
            let remainder = String(trimmed.dropFirst("mailto:".count))
            let addressPart = remainder.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            let recipients = addressPart.split(separator: ",", omittingEmptySubsequences: false)
            guard !recipients.isEmpty,
                  recipients.allSatisfy({ isValidEmailAddress(String($0)) }) else {
                return nil
            }
            return trimmed
        case "tel", "sms":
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
        if resolvedText == nil, rtfData == nil, let htmlData {
            if let extracted = extractPlainTextFromHTML(htmlData),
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
        data.withUnsafeBytes { rawBuffer -> String? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            guard count >= 5,
                  bytes[0] == 0x7B, // '{'
                  bytes[1] == 0x5C, // '\'
                  bytes[2] == 0x72, // 'r'
                  bytes[3] == 0x74, // 't'
                  bytes[4] == 0x66  // 'f'
            else {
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
            var textEncoding: String.Encoding = .windowsCP1252
            var pendingEncodedBytes: [UInt8] = []
            var pendingHighSurrogate: UInt16?
            var output = ""
            var i = 0
            let maxOutputUTF8 = BuferConstants.maxTextPayloadBytes

            func flushEncodedBytes() {
                guard !pendingEncodedBytes.isEmpty else {
                    return
                }
                if let decoded = String(bytes: pendingEncodedBytes, encoding: textEncoding) {
                    output.append(decoded)
                } else {
                    for byte in pendingEncodedBytes {
                        if let decodedByte = String(bytes: [byte], encoding: textEncoding) {
                            output.append(decodedByte)
                        } else if let fallbackByte = String(bytes: [byte], encoding: .windowsCP1252) {
                            output.append(fallbackByte)
                        } else {
                            output.append(Character(UnicodeScalar(byte)))
                        }
                    }
                }
                pendingEncodedBytes.removeAll(keepingCapacity: true)
            }

            while i < count && (output.utf8.count + pendingEncodedBytes.count) <= maxOutputUTF8 {
                let byte = bytes[i]
                if byte == 0x7B { // '{'
                    flushEncodedBytes()
                    pendingHighSurrogate = nil
                    stack.append(GroupState(skip: skip, uc: uc))
                    i += 1
                    continue
                }
                if byte == 0x7D { // '}'
                    flushEncodedBytes()
                    pendingHighSurrogate = nil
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
                        flushEncodedBytes()
                        pendingHighSurrogate = nil
                        if !skip { output.append(Character(UnicodeScalar(next))) }
                        i += 1
                    } else if next == 0x7E { // \~ non-breaking space
                        flushEncodedBytes()
                        pendingHighSurrogate = nil
                        if !skip { output.append("\u{00A0}") }
                        i += 1
                    } else if next == 0x2D || next == 0x5F { // \- or \_
                        flushEncodedBytes()
                        pendingHighSurrogate = nil
                        if !skip && next == 0x5F { output.append("-") }
                        i += 1
                    } else if next == 0x2A { // \* ignorable destination
                        flushEncodedBytes()
                        pendingHighSurrogate = nil
                        skip = true
                        i += 1
                    } else if next == 0x27 { // \'hh hex escape
                        pendingHighSurrogate = nil
                        if i + 2 < count {
                            if let hi = asciiHexValue(bytes[i + 1]),
                               let lo = asciiHexValue(bytes[i + 2]) {
                                if !skip {
                                    pendingEncodedBytes.append((hi << 4) | lo)
                                }
                                i += 3
                            } else {
                                i += 1
                            }
                        } else {
                            // Truncated \' escape at EOF
                            i = count
                        }
                    } else if isASCIIAlpha(next) {
                        let wordStart = i
                        while i < count && isASCIIAlpha(bytes[i]) {
                            i += 1
                        }
                        let word = String(
                            decoding: UnsafeBufferPointer(rebasing: bytes[wordStart..<i]),
                            as: UTF8.self
                        )
                        var param: Int?
                        if i < count && (bytes[i] == 0x2D || isASCIIDigit(bytes[i])) {
                            var negative = false
                            var scan = i
                            if bytes[scan] == 0x2D {
                                negative = true
                                scan += 1
                            }
                            let digitsStart = scan
                            var value = 0
                            var overflow = false
                            while scan < count && isASCIIDigit(bytes[scan]) {
                                let digit = Int(bytes[scan] - 0x30)
                                let (mul, o1) = value.multipliedReportingOverflow(by: 10)
                                let (add, o2) = mul.addingReportingOverflow(digit)
                                if o1 || o2 {
                                    overflow = true
                                } else {
                                    value = add
                                }
                                scan += 1
                            }
                            if scan > digitsStart {
                                i = scan
                                if !overflow {
                                    param = negative ? -value : value
                                }
                            }
                        }
                        if i < count && bytes[i] == 0x20 { // optional delimiting space
                            i += 1
                        }
                        if skippedDestinations.contains(word) {
                            flushEncodedBytes()
                            pendingHighSurrogate = nil
                            skip = true
                        } else if word == "uc", let value = param, value >= 0 {
                            uc = value
                        } else if !skip {
                            switch word {
                            case "ansicpg":
                                if let codepage = param, let encoding = rtfEncoding(forCodepage: codepage) {
                                    flushEncodedBytes()
                                    pendingHighSurrogate = nil
                                    textEncoding = encoding
                                }
                            case "mac":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                textEncoding = .macOSRoman
                            case "pc":
                                if let encoding = rtfEncoding(forCodepage: 437) {
                                    flushEncodedBytes()
                                    pendingHighSurrogate = nil
                                    textEncoding = encoding
                                }
                            case "pca":
                                if let encoding = rtfEncoding(forCodepage: 850) {
                                    flushEncodedBytes()
                                    pendingHighSurrogate = nil
                                    textEncoding = encoding
                                }
                            case "par", "line":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\n")
                            case "tab":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\t")
                            case "emdash":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{2014}")
                            case "endash":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{2013}")
                            case "lquote":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{2018}")
                            case "rquote":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{2019}")
                            case "ldblquote":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{201C}")
                            case "rdblquote":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{201D}")
                            case "bullet":
                                flushEncodedBytes()
                                pendingHighSurrogate = nil
                                output.append("\u{2022}")
                            case "u":
                                flushEncodedBytes()
                                if let rawCode = param {
                                    let normalized = rawCode < 0 ? rawCode + 65_536 : rawCode
                                    if (0xD800...0xDBFF).contains(normalized) {
                                        pendingHighSurrogate = UInt16(normalized)
                                    } else if (0xDC00...0xDFFF).contains(normalized) {
                                        if let high = pendingHighSurrogate {
                                            let low = UInt16(normalized)
                                            let scalarValue = 0x10000
                                                + ((UInt32(high - 0xD800) << 10) | UInt32(low - 0xDC00))
                                            if let scalar = UnicodeScalar(scalarValue) {
                                                output.append(Character(scalar))
                                            }
                                        }
                                        pendingHighSurrogate = nil
                                    } else {
                                        pendingHighSurrogate = nil
                                        if let scalar = UnicodeScalar(normalized) {
                                            output.append(Character(scalar))
                                        }
                                    }
                                    var remainingSkips = uc
                                    while remainingSkips > 0 && i < count {
                                        let current = bytes[i]
                                        if current == 0x0D || current == 0x0A {
                                            i += 1
                                            continue
                                        }
                                        if current == 0x7B || current == 0x7D {
                                            break
                                        }
                                        if current == 0x5C {
                                            if i + 1 < count && bytes[i + 1] == 0x27 {
                                                if i + 3 < count {
                                                    i += 4
                                                } else {
                                                    i = count
                                                    break
                                                }
                                            } else if i + 1 < count
                                                && (bytes[i + 1] == 0x5C || bytes[i + 1] == 0x7B || bytes[i + 1] == 0x7D) {
                                                i += 2
                                            } else if i + 1 < count && isASCIIAlpha(bytes[i + 1]) {
                                                // Do not eat into a following control word if fallback char is missing.
                                                break
                                            } else {
                                                i += 1
                                            }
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
                    pendingHighSurrogate = nil
                    if byte >= 0x80 {
                        pendingEncodedBytes.append(byte)
                    } else {
                        flushEncodedBytes()
                        output.append(Character(UnicodeScalar(byte)))
                    }
                }
                i += 1
            }

            flushEncodedBytes()
            guard !output.isEmpty, output.utf8.count <= maxOutputUTF8 else {
                return nil
            }
            return output
        }
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private static func asciiHexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39:
            return byte - 0x30
        case 0x41...0x46:
            return byte - 0x41 + 10
        case 0x61...0x66:
            return byte - 0x61 + 10
        default:
            return nil
        }
    }

    private static func rtfEncoding(forCodepage codepage: Int) -> String.Encoding? {
        guard codepage > 0, let rawCodepage = UInt32(exactly: codepage) else {
            return nil
        }
        let cfEncoding = CFStringConvertWindowsCodepageToEncoding(rawCodepage)
        guard cfEncoding != kCFStringEncodingInvalidId else {
            return nil
        }
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        guard nsEncoding != UInt(kCFStringEncodingInvalidId) else {
            return nil
        }
        return String.Encoding(rawValue: nsEncoding)
    }

    /// Pure-Foundation zero-network HTML tag-stripping fallback for HTML-only snapshots.
    private static func extractPlainTextFromHTML(_ data: Data) -> String? {
        guard let html = decodeHTMLString(data), !html.isEmpty else {
            return nil
        }

        let skippedTags: Set<String> = ["script", "style", "head", "noscript", "template"]
        let blockTags: Set<String> = [
            "br", "hr", "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6",
            "blockquote", "pre", "section", "article", "header", "footer", "main",
            "aside", "dt", "dd", "figcaption"
        ]

        let scalars = html.unicodeScalars
        let end = scalars.endIndex
        var idx = scalars.startIndex
        if idx < end && scalars[idx] == "\u{FEFF}" {
            idx = scalars.index(after: idx)
        }

        var output = ""
        var pendingSpace = false
        var pendingNewline = false
        let maxOutputUTF8 = BuferConstants.maxTextPayloadBytes

        func requestNewline() {
            if !output.isEmpty {
                pendingNewline = true
                pendingSpace = false
            }
        }

        func requestSpace() {
            if !output.isEmpty && !pendingNewline {
                pendingSpace = true
            }
        }

        func appendVisibleScalar(_ scalar: UnicodeScalar) {
            if pendingNewline {
                if !output.isEmpty && !output.hasSuffix("\n") {
                    output.append("\n")
                }
                pendingNewline = false
                pendingSpace = false
            } else if pendingSpace {
                if !output.isEmpty && !output.hasSuffix("\n") && !output.hasSuffix(" ") {
                    output.append(" ")
                }
                pendingSpace = false
            }
            output.unicodeScalars.append(scalar)
        }

        func appendTextScalar(_ scalar: UnicodeScalar) {
            if scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" || scalar == "\u{000C}" {
                requestSpace()
                return
            }
            appendVisibleScalar(scalar)
        }

        let commentOpen: [UnicodeScalar] = ["<", "!", "-", "-"]
        let commentClose: [UnicodeScalar] = ["-", "-", ">"]
        let cdataOpen: [UnicodeScalar] = ["<", "!", "[", "C", "D", "A", "T", "A", "["]
        let cdataClose: [UnicodeScalar] = ["]", "]", ">"]

        func matchesScalars(_ expected: [UnicodeScalar], at start: String.UnicodeScalarView.Index) -> String.UnicodeScalarView.Index? {
            var cursor = start
            for target in expected {
                guard cursor < end, scalars[cursor] == target else {
                    return nil
                }
                cursor = scalars.index(after: cursor)
            }
            return cursor
        }

        while idx < end && output.utf8.count <= maxOutputUTF8 {
            let scalar = scalars[idx]

            if scalar == "<" {
                let afterOpen = scalars.index(after: idx)
                guard afterOpen < end else {
                    appendVisibleScalar("<")
                    break
                }

                // HTML comment <!-- ... -->
                if let commentBody = matchesScalars(commentOpen, at: idx) {
                    var scan = commentBody
                    var closed = false
                    while scan < end {
                        if scalars[scan] == "-", let afterComment = matchesScalars(commentClose, at: scan) {
                            idx = afterComment
                            closed = true
                            break
                        }
                        scan = scalars.index(after: scan)
                    }
                    if !closed {
                        idx = end
                    }
                    continue
                }

                // CDATA section <![CDATA[ ... ]]>
                if let cdataBody = matchesScalars(cdataOpen, at: idx) {
                    var scan = cdataBody
                    var closed = false
                    while scan < end && output.utf8.count <= maxOutputUTF8 {
                        if scalars[scan] == "]", let afterCDATA = matchesScalars(cdataClose, at: scan) {
                            idx = afterCDATA
                            closed = true
                            break
                        }
                        appendTextScalar(scalars[scan])
                        scan = scalars.index(after: scan)
                    }
                    if !closed {
                        idx = end
                    }
                    continue
                }

                let firstAfterOpen = scalars[afterOpen]
                let isTagStart = isASCIIAlphaScalar(firstAfterOpen)
                    || firstAfterOpen == "/"
                    || firstAfterOpen == "!"
                    || firstAfterOpen == "?"
                if !isTagStart {
                    appendVisibleScalar("<")
                    idx = afterOpen
                    continue
                }

                var scan = afterOpen
                var isClosing = false
                if scalars[scan] == "/" {
                    isClosing = true
                    scan = scalars.index(after: scan)
                }

                let nameStart = scan
                while scan < end {
                    let ch = scalars[scan]
                    if isASCIIAlphaScalar(ch) || (ch >= "0" && ch <= "9") {
                        scan = scalars.index(after: scan)
                    } else {
                        break
                    }
                }
                let tagName = String(scalars[nameStart..<scan]).lowercased()

                var quote: UnicodeScalar?
                var lastNonWhitespace: UnicodeScalar?
                while scan < end {
                    let ch = scalars[scan]
                    if let activeQuote = quote {
                        if ch == activeQuote {
                            quote = nil
                        }
                    } else if ch == "\"" || ch == "'" {
                        quote = ch
                    } else if ch == ">" {
                        scan = scalars.index(after: scan)
                        break
                    } else if ch != " " && ch != "\t" && ch != "\r" && ch != "\n" {
                        lastNonWhitespace = ch
                    }
                    scan = scalars.index(after: scan)
                }
                idx = scan

                let isSelfClosing = lastNonWhitespace == "/"
                if !isClosing && !isSelfClosing && skippedTags.contains(tagName) {
                    idx = advancePastClosingTag(named: tagName, in: scalars, from: idx)
                    continue
                }

                if blockTags.contains(tagName) {
                    requestNewline()
                } else if isClosing && (tagName == "td" || tagName == "th") {
                    requestSpace()
                }
                continue
            }

            if scalar == "&" {
                if let (decoded, nextIndex) = decodeHTMLEntity(in: scalars, from: idx) {
                    if decoded == "\u{00A0}" {
                        requestSpace()
                    } else {
                        for decodedScalar in decoded.unicodeScalars {
                            appendTextScalar(decodedScalar)
                        }
                    }
                    idx = nextIndex
                    continue
                }
                appendVisibleScalar("&")
                idx = scalars.index(after: idx)
                continue
            }

            appendTextScalar(scalar)
            idx = scalars.index(after: idx)
        }

        guard !output.isEmpty, output.utf8.count <= maxOutputUTF8 else {
            return nil
        }
        return output
    }

    private static func decodeHTMLString(_ data: Data) -> String? {
        guard !data.isEmpty else {
            return nil
        }
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                return String(data: data, encoding: .utf16)
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let cp1252 = String(data: data, encoding: .windowsCP1252) {
            return cp1252
        }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func isASCIIAlphaScalar(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z")
    }

    private static func advancePastClosingTag(
        named tagName: String,
        in scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index {
        let end = scalars.endIndex
        let expectedScalars = Array(tagName.unicodeScalars)
        var scan = start
        while scan < end {
            if scalars[scan] == "<" {
                let slashIdx = scalars.index(after: scan)
                if slashIdx < end && scalars[slashIdx] == "/" {
                    var cursor = scalars.index(after: slashIdx)
                    var matched = true
                    for expected in expectedScalars {
                        guard cursor < end else {
                            matched = false
                            break
                        }
                        let current = scalars[cursor]
                        let loweredValue = (current.value >= 0x41 && current.value <= 0x5A)
                            ? current.value + 32
                            : current.value
                        if loweredValue != expected.value {
                            matched = false
                            break
                        }
                        cursor = scalars.index(after: cursor)
                    }
                    if matched {
                        while cursor < end && (scalars[cursor] == " " || scalars[cursor] == "\t"
                            || scalars[cursor] == "\r" || scalars[cursor] == "\n") {
                            cursor = scalars.index(after: cursor)
                        }
                        if cursor < end && scalars[cursor] == ">" {
                            return scalars.index(after: cursor)
                        }
                    }
                }
            }
            scan = scalars.index(after: scan)
        }
        return end
    }

    private static func decodeHTMLEntity(
        in scalars: String.UnicodeScalarView,
        from start: String.UnicodeScalarView.Index
    ) -> (String, String.UnicodeScalarView.Index)? {
        let end = scalars.endIndex
        let bodyStart = scalars.index(after: start)
        var scan = bodyStart
        var length = 0
        while scan < end && length < 16 {
            let ch = scalars[scan]
            if ch == ";" {
                let entity = String(scalars[bodyStart..<scan])
                let afterSemi = scalars.index(after: scan)
                if let resolved = resolveHTMLEntity(entity) {
                    return (resolved, afterSemi)
                }
                return nil
            }
            if ch == "&" || ch == "<" || ch == " " || ch == "\n" || ch == "\r" || ch == "\t" {
                return nil
            }
            scan = scalars.index(after: scan)
            length += 1
        }
        return nil
    }

    private static func resolveHTMLEntity(_ entity: String) -> String? {
        guard !entity.isEmpty else {
            return nil
        }
        if entity.hasPrefix("#") {
            let numeric = entity.dropFirst()
            let codePoint: UInt32?
            if numeric.hasPrefix("x") || numeric.hasPrefix("X") {
                codePoint = UInt32(numeric.dropFirst(), radix: 16)
            } else {
                codePoint = UInt32(numeric, radix: 10)
            }
            guard let value = codePoint, value > 0, let scalar = UnicodeScalar(value) else {
                return nil
            }
            return String(scalar)
        }
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        case "mdash": return "\u{2014}"
        case "ndash": return "\u{2013}"
        case "hellip": return "\u{2026}"
        case "lsquo": return "\u{2018}"
        case "rsquo": return "\u{2019}"
        case "ldquo": return "\u{201C}"
        case "rdquo": return "\u{201D}"
        case "bull": return "\u{2022}"
        case "copy": return "\u{00A9}"
        case "reg": return "\u{00AE}"
        case "trade": return "\u{2122}"
        default:
            return nil
        }
    }
}
