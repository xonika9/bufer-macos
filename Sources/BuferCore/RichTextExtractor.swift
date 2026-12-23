import CoreFoundation
import Foundation

/// Plain-text extraction from rich clipboard payloads. Uses Foundation only so `BuferCore`
/// never links `AppKit`, and never loads remote resources.
enum RichTextExtractor {
    static func plainText(fromRTF data: Data) -> String? {
        data.withUnsafeBytes { rawBuffer in
            var parser = RTFPlainTextParser(bytes: rawBuffer.bindMemory(to: UInt8.self))
            return parser.parse()
        }
    }

    static func plainText(fromHTML data: Data) -> String? {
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
                let isTagStart = ContentClassifier.isASCIIAlphaScalar(firstAfterOpen)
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
                    if ContentClassifier.isASCIIAlphaScalar(ch) || (ch >= "0" && ch <= "9") {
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

private struct RTFPlainTextParser {
    private struct GroupState {
        var skip: Bool
        var fallbackLength: Int
    }

    private static let signature = Array("{\\rtf".utf8)
    private static let openBrace = UInt8(ascii: "{")
    private static let closeBrace = UInt8(ascii: "}")
    private static let backslash = UInt8(ascii: "\\")
    private static let apostrophe = UInt8(ascii: "'")
    private static let minus = UInt8(ascii: "-")
    private static let carriageReturn = UInt8(ascii: "\r")
    private static let lineFeed = UInt8(ascii: "\n")

    private static let skippedDestinations: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "object",
        "header", "footer", "headerl", "headerr", "headerf", "footerl",
        "footerr", "footerf", "listtable", "listoverridetable", "revtbl",
        "rsidtbl", "generator", "fldinst", "themedata", "colorschememapping"
    ]

    private static let controlWordText: [String: String] = [
        "par": "\n",
        "line": "\n",
        "tab": "\t",
        "emdash": "\u{2014}",
        "endash": "\u{2013}",
        "lquote": "\u{2018}",
        "rquote": "\u{2019}",
        "ldblquote": "\u{201C}",
        "rdblquote": "\u{201D}",
        "bullet": "\u{2022}"
    ]

    private let bytes: UnsafeBufferPointer<UInt8>
    private let maxOutputUTF8 = BuferConstants.maxTextPayloadBytes
    private var index = 0
    private var stack: [GroupState] = []
    private var skip = false
    private var fallbackLength = 1
    private var textEncoding: String.Encoding = .windowsCP1252
    private var pendingEncodedBytes: [UInt8] = []
    private var pendingHighSurrogate: UInt16?
    private var output = ""

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    mutating func parse() -> String? {
        guard bytes.starts(with: Self.signature) else {
            return nil
        }

        while index < bytes.count && (output.utf8.count + pendingEncodedBytes.count) <= maxOutputUTF8 {
            let byte = bytes[index]
            index += 1
            switch byte {
            case Self.openBrace:
                breakTextRun()
                stack.append(GroupState(skip: skip, fallbackLength: fallbackLength))
            case Self.closeBrace:
                breakTextRun()
                if let previous = stack.popLast() {
                    skip = previous.skip
                    fallbackLength = previous.fallbackLength
                }
            case Self.carriageReturn, Self.lineFeed:
                break
            case Self.backslash:
                parseControlSequence()
            default:
                appendTextByte(byte)
            }
        }

        flushEncodedBytes()
        guard !output.isEmpty, output.utf8.count <= maxOutputUTF8 else {
            return nil
        }
        return output
    }

    // MARK: - Text runs

    private mutating func flushEncodedBytes() {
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

    private mutating func breakTextRun() {
        flushEncodedBytes()
        pendingHighSurrogate = nil
    }

    private mutating func appendTextByte(_ byte: UInt8) {
        guard !skip else {
            return
        }
        pendingHighSurrogate = nil
        if byte >= 0x80 {
            pendingEncodedBytes.append(byte)
        } else {
            flushEncodedBytes()
            output.append(Character(UnicodeScalar(byte)))
        }
    }

    private mutating func appendLiteral(_ text: String) {
        breakTextRun()
        if !skip {
            output.append(text)
        }
    }

    // MARK: - Control sequences

    private mutating func parseControlSequence() {
        guard index < bytes.count else {
            return
        }
        let symbol = bytes[index]
        if Self.isASCIIAlpha(symbol) {
            parseControlWord()
            return
        }
        index += 1
        switch symbol {
        case Self.backslash, Self.openBrace, Self.closeBrace:
            appendLiteral(String(UnicodeScalar(symbol)))
        case UInt8(ascii: "~"):
            appendLiteral("\u{00A0}")
        case UInt8(ascii: "_"):
            appendLiteral("-")
        case UInt8(ascii: "-"):
            breakTextRun()
        case UInt8(ascii: "*"):
            breakTextRun()
            skip = true
        case Self.apostrophe:
            parseHexEscape()
        default:
            break
        }
    }

    private mutating func parseHexEscape() {
        pendingHighSurrogate = nil
        guard index + 1 < bytes.count else {
            index = bytes.count
            return
        }
        guard let high = Self.hexValue(bytes[index]),
              let low = Self.hexValue(bytes[index + 1]) else {
            return
        }
        if !skip {
            pendingEncodedBytes.append((high << 4) | low)
        }
        index += 2
    }

    private mutating func parseControlWord() {
        let wordStart = index
        while index < bytes.count && Self.isASCIIAlpha(bytes[index]) {
            index += 1
        }
        let word = String(decoding: bytes[wordStart..<index], as: UTF8.self)
        let parameter = parseControlWordParameter()
        let hasDelimitingSpace = index < bytes.count && bytes[index] == UInt8(ascii: " ")
        if hasDelimitingSpace {
            index += 1
        }

        if Self.skippedDestinations.contains(word) {
            breakTextRun()
            skip = true
        } else if word == "uc", let parameter, parameter >= 0 {
            fallbackLength = parameter
        } else if !skip {
            applyControlWord(word, parameter: parameter)
        }
    }

    private mutating func parseControlWordParameter() -> Int? {
        var scan = index
        let isNegative = scan < bytes.count && bytes[scan] == Self.minus
        if isNegative {
            scan += 1
        }
        let digitsStart = scan
        var value = 0
        var overflow = false
        while scan < bytes.count, Self.isASCIIDigit(bytes[scan]) {
            let digit = Int(bytes[scan] - UInt8(ascii: "0"))
            let (product, productOverflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, sumOverflow) = product.addingReportingOverflow(digit)
            if productOverflow || sumOverflow {
                overflow = true
            } else {
                value = sum
            }
            scan += 1
        }
        guard scan > digitsStart else {
            return nil
        }
        index = scan
        guard !overflow else {
            return nil
        }
        return isNegative ? -value : value
    }

    private mutating func applyControlWord(_ word: String, parameter: Int?) {
        if let text = Self.controlWordText[word] {
            appendLiteral(text)
            return
        }
        switch word {
        case "ansicpg":
            switchEncoding(to: parameter.flatMap(Self.encoding(forCodepage:)))
        case "mac":
            switchEncoding(to: .macOSRoman)
        case "pc":
            switchEncoding(to: Self.encoding(forCodepage: 437))
        case "pca":
            switchEncoding(to: Self.encoding(forCodepage: 850))
        case "u":
            flushEncodedBytes()
            if let parameter {
                appendUTF16CodeUnit(parameter < 0 ? parameter + 65_536 : parameter)
                skipUnicodeFallback()
            }
        default:
            break
        }
    }

    private mutating func switchEncoding(to encoding: String.Encoding?) {
        guard let encoding else {
            return
        }
        breakTextRun()
        textEncoding = encoding
    }

    private mutating func appendUTF16CodeUnit(_ codeUnit: Int) {
        if (0xD800...0xDBFF).contains(codeUnit) {
            pendingHighSurrogate = UInt16(codeUnit)
            return
        }
        let high = pendingHighSurrogate
        pendingHighSurrogate = nil
        if (0xDC00...0xDFFF).contains(codeUnit) {
            guard let high else {
                return
            }
            let scalarValue = 0x10000 + ((UInt32(high - 0xD800) << 10) | UInt32(codeUnit - 0xDC00))
            if let scalar = UnicodeScalar(scalarValue) {
                output.append(Character(scalar))
            }
        } else if let scalar = UnicodeScalar(codeUnit) {
            output.append(Character(scalar))
        }
    }

    private mutating func skipUnicodeFallback() {
        var remaining = fallbackLength
        while remaining > 0 && index < bytes.count {
            switch bytes[index] {
            case Self.carriageReturn, Self.lineFeed:
                index += 1
                continue
            case Self.openBrace, Self.closeBrace:
                return
            case Self.backslash:
                guard let length = escapedFallbackLength() else {
                    return
                }
                index = min(index + length, bytes.count)
            default:
                index += 1
            }
            remaining -= 1
        }
    }

    /// Length of the escape at `index` that stands for one fallback character,
    /// or `nil` when a control word starts there.
    private func escapedFallbackLength() -> Int? {
        guard index + 1 < bytes.count else {
            return 1
        }
        let next = bytes[index + 1]
        if Self.isASCIIAlpha(next) {
            return nil
        }
        switch next {
        case Self.apostrophe:
            return 4
        case Self.backslash, Self.openBrace, Self.closeBrace:
            return 2
        default:
            return 1
        }
    }

    // MARK: - Byte classification

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return byte - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return byte - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return byte - UInt8(ascii: "a") + 10
        default:
            return nil
        }
    }

    private static func encoding(forCodepage codepage: Int) -> String.Encoding? {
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
}
