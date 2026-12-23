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
            let cleanedPrefix = stripNonMetadataBlocks(from: asciiPrefix)
            if let sniffedCharset = sniffHTMLCharset(in: cleanedPrefix),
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
            return String.Encoding(rawValue: nsEncoding)
        }
    }

    private static func sniffHTMLCharset(in htmlPrefix: String) -> String? {
        for tag in extractTags(named: "meta", in: htmlPrefix) {
            let attributes = parseAttributes(in: tag)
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
        let headSlice = extractHeadSection(from: html)

        var ogTitle: String?
        var twitterTitle: String?
        var ogImage: URL?
        var twitterImage: URL?
        var scoredFavicons: [(priority: Int, url: URL)] = []

        for tag in extractTags(named: "meta", in: headSlice) {
            let attributes = parseAttributes(in: tag)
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

        for tag in extractTags(named: "link", in: headSlice) {
            let attributes = parseAttributes(in: tag)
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

        let documentTitle = extractTitleElement(in: headSlice).map(decodeHTMLEntities)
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
        let decoded = decodeHTMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func extractHeadSection(from html: String) -> String {
        let bounded = prefixUTF8Bytes(html, maxBytes: BuferConstants.maxLinkHTMLBytes)
        let cleaned = stripNonMetadataBlocks(from: bounded)
        if let endHead = findClosingTagRange(named: "head", in: cleaned) {
            return String(cleaned[..<endHead.upperBound])
        }
        return cleaned
    }

    private static func stripNonMetadataBlocks(from html: String) -> String {
        var result = ""
        var copyStart = html.startIndex
        var scanCursor = html.startIndex
        let end = html.endIndex

        while scanCursor < end {
            guard let lt = html[scanCursor...].firstIndex(of: "<") else {
                break
            }

            if matchesASCIIPrefix("<!--", in: html, at: lt) {
                if result.isEmpty {
                    result.reserveCapacity(html.count)
                }
                result.append(contentsOf: html[copyStart..<lt])
                let afterOpen = html.utf8.index(lt, offsetBy: 4)
                guard afterOpen < html.utf8.endIndex,
                      let searchFrom = afterOpen.samePosition(in: html),
                      let commentEnd = html.range(of: "-->", range: searchFrom..<end) else {
                    copyStart = end
                    break
                }
                copyStart = commentEnd.upperBound
                scanCursor = commentEnd.upperBound
                continue
            }

            if let matched = matchRawElementOpen(in: html, at: lt) {
                if result.isEmpty {
                    result.reserveCapacity(html.count)
                }
                result.append(contentsOf: html[copyStart..<lt])
                guard let openEnd = findTagEnd(in: html, from: matched.afterName) else {
                    copyStart = end
                    break
                }
                let bodyStart = html.index(after: openEnd)
                guard let closeRange = findClosingTagRange(named: matched.tagName, in: html, from: bodyStart) else {
                    copyStart = end
                    break
                }
                copyStart = closeRange.upperBound
                scanCursor = closeRange.upperBound
                continue
            }

            scanCursor = html.index(after: lt)
        }

        if copyStart == html.startIndex {
            return html
        }
        if copyStart < end {
            result.append(contentsOf: html[copyStart...])
        }
        return result
    }

    private static func matchRawElementOpen(
        in html: String,
        at lt: String.Index
    ) -> (tagName: String, afterName: String.Index)? {
        let afterLT = html.utf8.index(after: lt)
        guard afterLT < html.utf8.endIndex else {
            return nil
        }
        for (tagName, literal): (String, StaticString) in [("script", "script"), ("style", "style")] {
            guard let afterName = matchASCIIPrefixEnd(literal, in: html, at: afterLT) else {
                continue
            }
            if afterName == html.utf8.endIndex {
                return (tagName, html.endIndex)
            }
            guard let charIndex = afterName.samePosition(in: html) else {
                continue
            }
            let nextChar = html[charIndex]
            if nextChar.isWhitespace || nextChar == ">" || nextChar == "/" {
                return (tagName, charIndex)
            }
        }
        return nil
    }

    private static func matchesASCIIPrefix(_ target: StaticString, in html: String, at start: String.Index) -> Bool {
        matchASCIIPrefixEnd(target, in: html, at: start) != nil
    }

    private static func matchASCIIPrefixEnd(
        _ target: StaticString,
        in html: String,
        at start: String.Index
    ) -> String.Index? {
        let utf8 = html.utf8
        var idx = start
        return target.withUTF8Buffer { bytes in
            for expected in bytes {
                guard idx < utf8.endIndex else { return nil }
                let byte = utf8[idx]
                let lowered = (byte >= 65 && byte <= 90) ? (byte + 32) : byte
                if lowered != expected {
                    return nil
                }
                idx = utf8.index(after: idx)
            }
            return idx
        }
    }

    private static func findClosingTagRange(
        named tagName: String,
        in html: String,
        from start: String.Index? = nil
    ) -> Range<String.Index>? {
        let closeToken = "</\(tagName)"
        var searchStart = start ?? html.startIndex
        while searchStart < html.endIndex,
              let match = html.range(of: closeToken, options: .caseInsensitive, range: searchStart..<html.endIndex) {
            var cursor = match.upperBound
            while cursor < html.endIndex, html[cursor].isWhitespace {
                cursor = html.index(after: cursor)
            }
            if cursor < html.endIndex, html[cursor] == ">" {
                return match.lowerBound..<html.index(after: cursor)
            }
            searchStart = match.upperBound
        }
        return nil
    }

    private static func extractTitleElement(in html: String) -> String? {
        var searchStart = html.startIndex
        while searchStart < html.endIndex,
              let openRange = html.range(of: "<title", options: .caseInsensitive, range: searchStart..<html.endIndex) {
            let afterName = openRange.upperBound
            if afterName < html.endIndex {
                let nextChar = html[afterName]
                if !(nextChar.isWhitespace || nextChar == ">" || nextChar == "/") {
                    searchStart = afterName
                    continue
                }
            }
            guard let openClose = findTagEnd(in: html, from: afterName) else {
                return nil
            }
            if html[afterName..<openClose].trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/") {
                searchStart = html.index(after: openClose)
                continue
            }
            let contentStart = html.index(after: openClose)
            guard let closeRange = findClosingTagRange(named: "title", in: html, from: contentStart) else {
                return nil
            }
            return String(html[contentStart..<closeRange.lowerBound])
        }
        return nil
    }

    private static func extractTags(named tagName: String, in html: String) -> [String] {
        var tags: [String] = []
        let target = "<\(tagName)"
        var searchStart = html.startIndex
        while searchStart < html.endIndex,
              let range = html.range(of: target, options: .caseInsensitive, range: searchStart..<html.endIndex) {
            let afterName = range.upperBound
            if afterName < html.endIndex {
                let nextChar = html[afterName]
                if !(nextChar.isWhitespace || nextChar == "/" || nextChar == ">") {
                    searchStart = afterName
                    continue
                }
            }
            guard let endIndex = findTagEnd(in: html, from: afterName) else {
                break
            }
            tags.append(String(html[afterName..<endIndex]))
            searchStart = html.index(after: endIndex)
        }
        return tags
    }

    private static func findTagEnd(in html: String, from start: String.Index) -> String.Index? {
        var index = start
        var quote: Character?
        while index < html.endIndex {
            let char = html[index]
            if let activeQuote = quote {
                if char == activeQuote {
                    quote = nil
                }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == ">" {
                return index
            }
            index = html.index(after: index)
        }
        return nil
    }

    private static func parseAttributes(in tagBody: String) -> [String: String] {
        var attributes: [String: String] = [:]
        var index = tagBody.startIndex
        let end = tagBody.endIndex

        while index < end {
            while index < end, tagBody[index].isWhitespace || tagBody[index] == "/" {
                index = tagBody.index(after: index)
            }
            guard index < end else { break }

            let nameStart = index
            while index < end, !tagBody[index].isWhitespace, tagBody[index] != "=", tagBody[index] != "/" {
                index = tagBody.index(after: index)
            }
            let name = String(tagBody[nameStart..<index]).lowercased()
            guard !name.isEmpty else {
                index = tagBody.index(after: index)
                continue
            }

            while index < end, tagBody[index].isWhitespace {
                index = tagBody.index(after: index)
            }
            guard index < end, tagBody[index] == "=" else {
                attributes[name] = ""
                continue
            }
            index = tagBody.index(after: index)
            while index < end, tagBody[index].isWhitespace {
                index = tagBody.index(after: index)
            }
            guard index < end else { break }

            let value: String
            let delimiter = tagBody[index]
            if delimiter == "\"" || delimiter == "'" {
                index = tagBody.index(after: index)
                let valueStart = index
                while index < end, tagBody[index] != delimiter {
                    index = tagBody.index(after: index)
                }
                value = String(tagBody[valueStart..<index])
                if index < end {
                    index = tagBody.index(after: index)
                }
            } else {
                let valueStart = index
                while index < end, !tagBody[index].isWhitespace {
                    index = tagBody.index(after: index)
                }
                var rawValue = String(tagBody[valueStart..<index])
                if rawValue.count > 1,
                   rawValue.hasSuffix("/"),
                   tagBody[index...].allSatisfy(\.isWhitespace) {
                    rawValue.removeLast()
                }
                value = rawValue
            }
            attributes[name] = value
        }

        return attributes
    }

    static func decodeHTMLEntities(_ text: String) -> String {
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
                if let decoded = decodeSingleEntity(entity) {
                    result.append(decoded)
                    index = text.index(after: semicolon)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func decodeSingleEntity(_ entity: String) -> String? {
        let lowered = entity.lowercased()
        switch lowered {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        case "laquo": return "«"
        case "raquo": return "»"
        case "copy": return "©"
        case "reg": return "®"
        case "trade": return "™"
        case "lsquo": return "‘"
        case "rsquo": return "’"
        case "ldquo": return "“"
        case "rdquo": return "”"
        case "bull": return "•"
        case "middot": return "·"
        case "times": return "×"
        default:
            if lowered.hasPrefix("#x") {
                let hex = String(lowered.dropFirst(2))
                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            } else if lowered.hasPrefix("#") {
                let dec = String(lowered.dropFirst())
                if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            }
            return nil
        }
    }
}
