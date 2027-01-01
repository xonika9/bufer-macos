import BuferCore
import Foundation

struct ParsedLinkHTML: Sendable, Equatable {
    let title: String?
    let previewImageURL: URL?
    let faviconURLs: [URL]
}

/// Extracts link preview metadata from downloaded HTML. Pure parsing: it performs no network
/// access, and every URL it returns is untrusted until the fetcher validates it.
enum LinkHTMLParser {
    // MARK: - HTML parsing

    private static let charsetPrescanBytes = 8_192
    /// Longest `&…;` sequence considered an entity, including both delimiters.
    private static let maxEntityCharacters = 13

    static func decodeHTMLString(from data: Data, encodingName: String?) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        }
        if data.starts(with: [0xFE, 0xFF]), let decoded = String(data: data, encoding: .utf16BigEndian) {
            return decoded
        }
        if data.starts(with: [0xFF, 0xFE]), let decoded = String(data: data, encoding: .utf16LittleEndian) {
            return decoded
        }

        if let encodingName,
           let decoded = decodeString(data, charsetName: encodingName) {
            return decoded
        }

        if let asciiPrefix = String(data: data.prefix(charsetPrescanBytes), encoding: .isoLatin1) {
            if let sniffedCharset = sniffHTMLCharset(in: asciiPrefix),
               let decoded = decodeString(data, charsetName: sniffedCharset) {
                return decoded
            }
        }

        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func decodeString(_ data: Data, charsetName: String) -> String? {
        guard let encoding = stringEncoding(forCharsetName: charsetName) else {
            return nil
        }
        if let decoded = String(data: data, encoding: encoding) {
            return decoded
        }
        if encoding == .utf8 {
            return String(decoding: data, as: UTF8.self)
        }
        return nil
    }

    private static func stringEncoding(forCharsetName rawName: String) -> String.Encoding? {
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else {
            return nil
        }
        switch normalized {
        case "utf-8", "utf8":
            return .utf8
        case "windows-1251", "cp1251", "x-cp1251", "win-1251", "win1251":
            return .windowsCP1251
        case "windows-1252", "cp1252", "x-cp1252", "win-1252", "win1252":
            return .windowsCP1252
        case "iso-8859-1", "latin1", "latin-1", "l1":
            return .isoLatin1
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(normalized as CFString)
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

    private static func sniffHTMLCharset(in htmlPrefix: String) -> String? {
        let utf8 = htmlPrefix.utf8
        let scanned = scanHeadElements(in: htmlPrefix, stopAtHeadClose: false)
        for range in scanned.metaTagRanges {
            let attributes = parseAttributes(in: utf8[range])
            if let charset = attributes["charset"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !charset.isEmpty {
                return charset
            }
            if attributes["http-equiv"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "content-type",
               let content = attributes["content"],
               let charset = extractCharsetFromContentType(content) {
                return charset
            }
        }
        return nil
    }

    private static func extractCharsetFromContentType(_ content: String) -> String? {
        for part in content.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let equalsIndex = trimmed.firstIndex(of: "=") else {
                continue
            }
            let key = trimmed[..<equalsIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard key == "charset" else {
                continue
            }
            var value = trimmed[trimmed.index(after: equalsIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")) ||
               (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !value.isEmpty {
                return value
            }
        }
        return nil
    }

    static func parseHTMLMetadata(_ html: String, baseURL: URL) -> ParsedLinkHTML {
        let bounded = prefixUTF8Bytes(html, maxBytes: BuferConstants.maxLinkHTMLBytes)
        let utf8 = bounded.utf8
        let scanned = scanHeadElements(in: bounded, stopAtHeadClose: true)

        var ogTitle: String?
        var twitterTitle: String?
        var ogImage: URL?
        var twitterImage: URL?
        var scoredFavicons: [(priority: Int, url: URL)] = []

        for range in scanned.metaTagRanges {
            let attributes = parseAttributes(in: utf8[range])
            let key = (attributes["property"] ?? attributes["name"] ?? "").lowercased()
            guard let content = attributes["content"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty else {
                continue
            }
            switch key {
            case "og:title":
                if ogTitle == nil { ogTitle = decodeHTMLEntities(content) }
            case "twitter:title":
                if twitterTitle == nil { twitterTitle = decodeHTMLEntities(content) }
            case "og:image", "og:image:url", "og:image:secure_url":
                if ogImage == nil, let resolved = resolveResourceURL(content, relativeTo: baseURL) {
                    ogImage = resolved
                }
            case "twitter:image", "twitter:image:src":
                if twitterImage == nil, let resolved = resolveResourceURL(content, relativeTo: baseURL) {
                    twitterImage = resolved
                }
            default:
                break
            }
        }

        for range in scanned.linkTagRanges {
            let attributes = parseAttributes(in: utf8[range])
            guard let relRaw = attributes["rel"]?.lowercased(),
                  let href = attributes["href"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !href.isEmpty else {
                continue
            }
            let relTokens = Set(relRaw.split(whereSeparator: { $0.isWhitespace }).map(String.init))
            let isAppleTouch = relTokens.contains("apple-touch-icon") || relTokens.contains("apple-touch-icon-precomposed")
            let isIcon = relTokens.contains("icon")
            guard isAppleTouch || isIcon else {
                continue
            }
            guard let resolved = resolveResourceURL(href, relativeTo: baseURL) else {
                continue
            }
            let pathExt = resolved.pathExtension.lowercased()
            let mime = attributes["type"]?.lowercased() ?? ""
            let isSVG = pathExt == "svg" || mime.contains("svg")
            if isSVG {
                continue // CGImageSource cannot rasterize arbitrary SVG safely.
            }
            let priority: Int
            if isAppleTouch {
                priority = 1
            } else if pathExt == "png" || mime.contains("png") {
                priority = 2
            } else {
                priority = 3
            }
            scoredFavicons.append((priority, resolved))
        }

        let documentTitle = scanned.documentTitle.map { decodeHTMLEntities($0) }
        let resolvedTitle = [ogTitle, twitterTitle, documentTitle]
            .compactMap { candidate -> String? in
                guard let candidate else { return nil }
                let trimmed = candidate.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !trimmed.isEmpty else {
                    return nil
                }
                return String(trimmed.prefix(240))
            }
            .first

        var faviconURLs = scoredFavicons
            .sorted { $0.priority < $1.priority }
            .map(\.url)
        for fallback in fallbackFaviconURLs(for: baseURL) where !faviconURLs.contains(fallback) {
            faviconURLs.append(fallback)
        }

        return ParsedLinkHTML(
            title: resolvedTitle,
            previewImageURL: ogImage ?? twitterImage,
            faviconURLs: faviconURLs
        )
    }

    private static func fallbackFaviconURLs(for baseURL: URL) -> [URL] {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true),
              components.scheme != nil,
              components.host != nil else {
            return []
        }
        components.path = "/favicon.ico"
        components.query = nil
        components.fragment = nil
        guard let favicon = components.url else {
            return []
        }
        return [favicon]
    }

    private static func resolveResourceURL(_ raw: String, relativeTo baseURL: URL) -> URL? {
        let decoded = decodeHTMLEntities(raw, normalizeNonBreakingSpace: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else {
            return nil
        }
        if decoded.hasPrefix("//"), let scheme = baseURL.scheme {
            return URL(string: "\(scheme):\(decoded)")
        }
        return URL(string: decoded, relativeTo: baseURL)?.absoluteURL
    }

    static func prefixUTF8Bytes(_ string: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard string.utf8.count > maxBytes else { return string }
        let utf8 = string.utf8
        var endIndex = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while endIndex > utf8.startIndex, (utf8[endIndex] & 0xC0) == 0x80 {
            endIndex = utf8.index(before: endIndex)
        }
        while endIndex > utf8.startIndex, endIndex.samePosition(in: string) == nil {
            endIndex = utf8.index(before: endIndex)
        }
        guard let charIndex = endIndex.samePosition(in: string) else {
            return ""
        }
        return String(string[..<charIndex])
    }

    private struct ScannedHeadElements {
        var metaTagRanges: [Range<String.UTF8View.Index>] = []
        var linkTagRanges: [Range<String.UTF8View.Index>] = []
        var documentTitle: String?
    }

    private enum TagScanState {
        case beforeAttributeName
        case attributeName
        case afterAttributeName
        case beforeAttributeValue
        case doubleQuotedValue
        case singleQuotedValue
        case unquotedValue
    }

    private struct TagEndMatch {
        let index: String.UTF8View.Index
        let isSelfClosing: Bool
    }

    /// Single-pass UTF-8 scanner over HTML markup. Operating on UTF-8 bytes avoids Swift
    /// extended-grapheme-cluster boundary mismatches (e.g. a combining mark right after
    /// `<!--`, `-->`, `>`, or `"`) and skips comments, `<script>`, `<style>`, `<title>` RCDATA,
    /// and quoted attribute bodies without scanning inside them for tags.
    private static func scanHeadElements(
        in html: String,
        stopAtHeadClose: Bool
    ) -> ScannedHeadElements {
        var scanned = ScannedHeadElements()
        let utf8 = html.utf8
        let end = utf8.endIndex
        var cursor = utf8.startIndex

        while cursor < end {
            guard let lt = utf8[cursor...].firstIndex(of: UInt8(ascii: "<")) else {
                break
            }
            let afterLT = utf8.index(after: lt)
            guard afterLT < end else {
                break
            }
            let firstByte = utf8[afterLT]

            if firstByte == UInt8(ascii: "!"),
               let afterCommentOpen = matchASCIIPrefixEnd("<!--", in: utf8, at: lt) {
                guard let afterCommentClose = findCommentEnd(in: utf8, from: afterCommentOpen) else {
                    break
                }
                cursor = afterCommentClose
                continue
            }

            if firstByte == UInt8(ascii: "/") {
                if stopAtHeadClose,
                   let afterHeadName = matchASCIIPrefixEnd("</head", in: utf8, at: lt) {
                    var check = afterHeadName
                    while check < end, isASCIIWhitespace(utf8[check]) {
                        check = utf8.index(after: check)
                    }
                    if check < end, utf8[check] == UInt8(ascii: ">") {
                        break
                    }
                }
                cursor = afterLT
                continue
            }

            guard isASCIIAlpha(firstByte) else {
                cursor = afterLT
                continue
            }

            var nameEnd = utf8.index(after: afterLT)
            while nameEnd < end,
                  !isASCIIWhitespace(utf8[nameEnd]),
                  utf8[nameEnd] != UInt8(ascii: ">"),
                  utf8[nameEnd] != UInt8(ascii: "/") {
                nameEnd = utf8.index(after: nameEnd)
            }

            guard let tagEnd = findTagEnd(in: utf8, from: nameEnd) else {
                break
            }
            let afterTag = utf8.index(after: tagEnd.index)
            let nameSlice = utf8[afterLT..<nameEnd]

            if matchesASCIICaseInsensitive("script", in: nameSlice) {
                guard let closeRange = findClosingTagRange(named: "script", in: utf8, from: afterTag) else {
                    break
                }
                cursor = closeRange.upperBound
                continue
            }

            if matchesASCIICaseInsensitive("style", in: nameSlice) {
                guard let closeRange = findClosingTagRange(named: "style", in: utf8, from: afterTag) else {
                    break
                }
                cursor = closeRange.upperBound
                continue
            }

            if matchesASCIICaseInsensitive("title", in: nameSlice) {
                if tagEnd.isSelfClosing {
                    cursor = afterTag
                    continue
                }
                guard let closeRange = findClosingTagRange(named: "title", in: utf8, from: afterTag) else {
                    break
                }
                if scanned.documentTitle == nil {
                    scanned.documentTitle = String(decoding: utf8[afterTag..<closeRange.lowerBound], as: UTF8.self)
                }
                cursor = closeRange.upperBound
                continue
            }

            if matchesASCIICaseInsensitive("meta", in: nameSlice) {
                scanned.metaTagRanges.append(nameEnd..<tagEnd.index)
            } else if matchesASCIICaseInsensitive("link", in: nameSlice) {
                scanned.linkTagRanges.append(nameEnd..<tagEnd.index)
            }

            cursor = afterTag
        }

        return scanned
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }

    private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private static func matchASCIIPrefixEnd(
        _ target: StaticString,
        in utf8: String.UTF8View,
        at start: String.UTF8View.Index
    ) -> String.UTF8View.Index? {
        var idx = start
        return target.withUTF8Buffer { bytes in
            for expected in bytes {
                guard idx < utf8.endIndex else { return nil }
                let byte = utf8[idx]
                let lowered = (byte >= 0x41 && byte <= 0x5A) ? (byte + 0x20) : byte
                if lowered != expected {
                    return nil
                }
                idx = utf8.index(after: idx)
            }
            return idx
        }
    }

    private static func matchesASCIICaseInsensitive(
        _ expectedLowercased: StaticString,
        in slice: String.UTF8View.SubSequence
    ) -> Bool {
        expectedLowercased.withUTF8Buffer { expected in
            var sliceIndex = slice.startIndex
            for expectedByte in expected {
                guard sliceIndex < slice.endIndex else {
                    return false
                }
                let byte = slice[sliceIndex]
                let lowered = (byte >= 0x41 && byte <= 0x5A) ? (byte + 0x20) : byte
                if lowered != expectedByte {
                    return false
                }
                sliceIndex = slice.index(after: sliceIndex)
            }
            return sliceIndex == slice.endIndex
        }
    }

    private static func findCommentEnd(
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index
    ) -> String.UTF8View.Index? {
        var index = start
        let end = utf8.endIndex
        var dashes = 0
        while index < end {
            let byte = utf8[index]
            if byte == UInt8(ascii: "-") {
                if dashes < 2 {
                    dashes += 1
                }
            } else if byte == UInt8(ascii: ">"), dashes == 2 {
                return utf8.index(after: index)
            } else {
                dashes = 0
            }
            index = utf8.index(after: index)
        }
        return nil
    }

    private static func findClosingTagRange(
        named tagName: StaticString,
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index
    ) -> Range<String.UTF8View.Index>? {
        let end = utf8.endIndex
        var cursor = start
        while cursor < end,
              let lt = utf8[cursor...].firstIndex(of: UInt8(ascii: "<")) {
            let afterLT = utf8.index(after: lt)
            if afterLT < end,
               utf8[afterLT] == UInt8(ascii: "/"),
               let afterName = matchASCIIPrefixEnd(tagName, in: utf8, at: utf8.index(after: afterLT)) {
                var closeCursor = afterName
                while closeCursor < end, isASCIIWhitespace(utf8[closeCursor]) {
                    closeCursor = utf8.index(after: closeCursor)
                }
                if closeCursor < end, utf8[closeCursor] == UInt8(ascii: ">") {
                    return lt..<utf8.index(after: closeCursor)
                }
            }
            cursor = afterLT
        }
        return nil
    }

    private static func findTagEnd(
        in utf8: String.UTF8View,
        from start: String.UTF8View.Index
    ) -> TagEndMatch? {
        var index = start
        let end = utf8.endIndex
        var state: TagScanState = .beforeAttributeName
        var sawTrailingSlash = false

        while index < end {
            let byte = utf8[index]
            switch state {
            case .beforeAttributeName:
                if byte == UInt8(ascii: ">") {
                    return TagEndMatch(index: index, isSelfClosing: sawTrailingSlash)
                } else if byte == UInt8(ascii: "/") {
                    sawTrailingSlash = true
                } else if !isASCIIWhitespace(byte) {
                    sawTrailingSlash = false
                    state = .attributeName
                }

            case .attributeName:
                if byte == UInt8(ascii: ">") {
                    return TagEndMatch(index: index, isSelfClosing: false)
                } else if byte == UInt8(ascii: "=") {
                    state = .beforeAttributeValue
                } else if byte == UInt8(ascii: "/") {
                    sawTrailingSlash = true
                    state = .beforeAttributeName
                } else if isASCIIWhitespace(byte) {
                    state = .afterAttributeName
                }

            case .afterAttributeName:
                if byte == UInt8(ascii: ">") {
                    return TagEndMatch(index: index, isSelfClosing: false)
                } else if byte == UInt8(ascii: "=") {
                    state = .beforeAttributeValue
                } else if byte == UInt8(ascii: "/") {
                    sawTrailingSlash = true
                    state = .beforeAttributeName
                } else if !isASCIIWhitespace(byte) {
                    sawTrailingSlash = false
                    state = .attributeName
                }

            case .beforeAttributeValue:
                if byte == UInt8(ascii: ">") {
                    return TagEndMatch(index: index, isSelfClosing: false)
                } else if byte == UInt8(ascii: "\"") {
                    state = .doubleQuotedValue
                } else if byte == UInt8(ascii: "'") {
                    state = .singleQuotedValue
                } else if !isASCIIWhitespace(byte) {
                    state = .unquotedValue
                }

            case .doubleQuotedValue:
                if byte == UInt8(ascii: "\"") {
                    sawTrailingSlash = false
                    state = .beforeAttributeName
                }

            case .singleQuotedValue:
                if byte == UInt8(ascii: "'") {
                    sawTrailingSlash = false
                    state = .beforeAttributeName
                }

            case .unquotedValue:
                if byte == UInt8(ascii: ">") {
                    return TagEndMatch(index: index, isSelfClosing: false)
                } else if isASCIIWhitespace(byte) {
                    sawTrailingSlash = false
                    state = .beforeAttributeName
                }
            }
            index = utf8.index(after: index)
        }
        return nil
    }

    private static func parseAttributes(in tagBody: String.UTF8View.SubSequence) -> [String: String] {
        var attributes: [String: String] = [:]
        var index = tagBody.startIndex
        let end = tagBody.endIndex

        while index < end {
            while index < end, isASCIIWhitespace(tagBody[index]) || tagBody[index] == UInt8(ascii: "/") {
                index = tagBody.index(after: index)
            }
            guard index < end else { break }

            let nameStart = index
            while index < end,
                  !isASCIIWhitespace(tagBody[index]),
                  tagBody[index] != UInt8(ascii: "="),
                  tagBody[index] != UInt8(ascii: "/") {
                index = tagBody.index(after: index)
            }
            let name = String(decoding: tagBody[nameStart..<index], as: UTF8.self).lowercased()
            guard !name.isEmpty else {
                index = tagBody.index(after: index)
                continue
            }

            while index < end, isASCIIWhitespace(tagBody[index]) {
                index = tagBody.index(after: index)
            }
            guard index < end, tagBody[index] == UInt8(ascii: "=") else {
                attributes[name] = ""
                continue
            }
            index = tagBody.index(after: index)
            while index < end, isASCIIWhitespace(tagBody[index]) {
                index = tagBody.index(after: index)
            }
            guard index < end else { break }

            let value: String
            let delimiter = tagBody[index]
            if delimiter == UInt8(ascii: "\"") || delimiter == UInt8(ascii: "'") {
                index = tagBody.index(after: index)
                let valueStart = index
                while index < end, tagBody[index] != delimiter {
                    index = tagBody.index(after: index)
                }
                value = String(decoding: tagBody[valueStart..<index], as: UTF8.self)
                if index < end {
                    index = tagBody.index(after: index)
                }
            } else {
                let valueStart = index
                while index < end, !isASCIIWhitespace(tagBody[index]) {
                    index = tagBody.index(after: index)
                }
                var valueEnd = index
                if valueEnd > valueStart,
                   tagBody[tagBody.index(before: valueEnd)] == UInt8(ascii: "/"),
                   tagBody.index(after: valueStart) < valueEnd,
                   tagBody[index...].allSatisfy(isASCIIWhitespace) {
                    valueEnd = tagBody.index(before: valueEnd)
                }
                value = String(decoding: tagBody[valueStart..<valueEnd], as: UTF8.self)
            }
            attributes[name] = value
        }

        return attributes
    }

    static func decodeHTMLEntities(
        _ text: String,
        normalizeNonBreakingSpace: Bool = true
    ) -> String {
        guard text.contains("&") else {
            return text
        }
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&",
               let semicolon = text[index...].prefix(maxEntityCharacters).firstIndex(of: ";") {
                let entity = String(text[text.index(after: index)..<semicolon])
                if let decoded = HTMLEntityDecoder.resolve(entity) {
                    if normalizeNonBreakingSpace && decoded == "\u{00A0}" {
                        result.append(" ")
                    } else {
                        result.append(decoded)
                    }
                    index = text.index(after: semicolon)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }
}
