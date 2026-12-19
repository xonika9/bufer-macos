import BuferCore
import CoreGraphics
import Darwin
import Foundation
import ImageIO

struct LinkMetadataResult: Sendable, Equatable {
    let pageTitle: String?
    let previewImageData: Data?
    let faviconData: Data?

    var isEmpty: Bool {
        pageTitle == nil && previewImageData == nil && faviconData == nil
    }
}

struct ParsedLinkHTML: Sendable, Equatable {
    let title: String?
    let previewImageURL: URL?
    let faviconURLs: [URL]
}

protocol LinkMetadataFetching: Sendable {
    func fetchMetadata(for urlString: String) async -> LinkMetadataResult?
}

/// Fetches website metadata (`og:title`/`<title>`, `og:image`, and `favicon`) for
/// public HTTP(S) links using an ephemeral, cookie-free `URLSession` with strict
/// SSRF, private-network, and sensitive-query safeguards.
final class LinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private static let maxPreviewDimension = 960
    private static let maxFaviconDimension = 64
    private static let maxRedirects = 5
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let sensitiveQueryKeys: Set<String> = [
        "token", "access_token", "id_token", "refresh_token",
        "api_key", "apikey", "key", "secret", "client_secret",
        "password", "passwd", "pwd", "pass",
        "auth", "authorization", "bearer", "jwt",
        "sig", "signature", "session", "sessionid", "sid",
        "cookie", "code", "otp", "nonce",
        "x-amz-signature", "x-amz-credential", "x-amz-security-token",
        "x-goog-signature", "x-goog-credential"
    ]

    private let session: URLSession
    private let redirectDelegate: SafeRedirectDelegate
    private let resolveHostAddresses: @Sendable (String) -> [String]

    init(
        configuration: URLSessionConfiguration? = nil,
        resolveHostAddresses: @escaping @Sendable (String) -> [String] = LinkMetadataFetcher.systemResolveHostAddresses
    ) {
        self.resolveHostAddresses = resolveHostAddresses
        let delegate = SafeRedirectDelegate(resolveHostAddresses: resolveHostAddresses)
        self.redirectDelegate = delegate
        let resolvedConfig = configuration ?? Self.makeEphemeralConfiguration()
        self.session = URLSession(configuration: resolvedConfig, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    private static func makeEphemeralConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        return config
    }

    // MARK: - Public fetch

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        guard let url = URL(string: urlString),
              Self.isSafePublicURL(url, resolveHostAddresses: resolveHostAddresses) else {
            return nil
        }

        let htmlPayload = await fetchBoundedData(
            from: url,
            maxBytes: BuferConstants.maxLinkHTMLBytes,
            accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1"
        )

        let effectiveBaseURL = htmlPayload?.finalURL ?? url
        let parsed: ParsedLinkHTML
        if let htmlPayload,
           let mime = htmlPayload.mimeType?.lowercased(),
           mime.isEmpty || mime.contains("html") || mime.contains("xhtml") || mime.contains("xml"),
           let htmlString = Self.decodeHTMLString(from: htmlPayload.data, encodingName: htmlPayload.textEncodingName) {
            parsed = Self.parseHTMLMetadata(htmlString, baseURL: effectiveBaseURL)
        } else if let htmlPayload,
                  htmlPayload.mimeType == nil,
                  let htmlString = Self.decodeHTMLString(from: htmlPayload.data, encodingName: htmlPayload.textEncodingName) {
            parsed = Self.parseHTMLMetadata(htmlString, baseURL: effectiveBaseURL)
        } else {
            parsed = ParsedLinkHTML(title: nil, previewImageURL: nil, faviconURLs: Self.fallbackFaviconURLs(for: effectiveBaseURL))
        }

        async let previewImageTask: Data? = {
            guard let imageURL = parsed.previewImageURL,
                  Self.isSafePublicURL(imageURL, resolveHostAddresses: self.resolveHostAddresses) else {
                return nil
            }
            guard let downloaded = await self.fetchBoundedData(
                from: imageURL,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes,
                accept: "image/*"
            ) else {
                return nil
            }
            return Self.normalizeRasterImage(
                downloaded.data,
                maxDimension: Self.maxPreviewDimension,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        }()

        async let faviconTask: Data? = {
            for candidate in parsed.faviconURLs.prefix(4) {
                guard Self.isSafePublicURL(candidate, resolveHostAddresses: self.resolveHostAddresses) else {
                    continue
                }
                guard let downloaded = await self.fetchBoundedData(
                    from: candidate,
                    maxBytes: BuferConstants.maxFaviconBytes,
                    accept: "image/png,image/x-icon,image/vnd.microsoft.icon,image/webp,image/*;q=0.8"
                ) else {
                    continue
                }
                if let normalized = Self.normalizeRasterImage(
                    downloaded.data,
                    maxDimension: Self.maxFaviconDimension,
                    maxBytes: BuferConstants.maxFaviconBytes
                ) {
                    return normalized
                }
            }
            return nil
        }()

        let previewImage = await previewImageTask
        let favicon = await faviconTask
        let result = LinkMetadataResult(
            pageTitle: parsed.title,
            previewImageData: previewImage,
            faviconData: favicon
        )
        return result.isEmpty ? nil : result
    }

    // MARK: - Privacy & SSRF guards

    static func isSafePublicURL(
        _ url: URL,
        resolveHostAddresses: @Sendable (String) -> [String] = LinkMetadataFetcher.systemResolveHostAddresses
    ) -> Bool {
        guard isSyntacticallySafePublicURL(url) else {
            return false
        }
        guard let host = url.host?.lowercased() else {
            return false
        }
        let resolved = resolveHostAddresses(host)
        guard !resolved.isEmpty else {
            return false
        }
        return resolved.allSatisfy { isPublicIPAddress($0) }
    }

    static func isSyntacticallySafePublicURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        if components.user != nil || components.password != nil {
            return false
        }
        guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
            ? String(rawHost.dropFirst().dropLast())
            : rawHost

        if isBlockedHostname(host) {
            return false
        }
        if isIPAddressLiteral(host) {
            return isPublicIPAddress(host)
        }
        guard host.contains(".") else {
            return false
        }

        if let queryItems = components.queryItems {
            for item in queryItems {
                let key = item.name.lowercased()
                if sensitiveQueryKeys.contains(key) {
                    return false
                }
            }
        }
        return true
    }

    private static func isBlockedHostname(_ host: String) -> Bool {
        if host == "localhost" || host == "localhost." || host == "ip6-localhost" || host == "ip6-loopback" {
            return true
        }
        let blockedSuffixes = [
            ".local", ".local.",
            ".localhost", ".localhost.",
            ".internal", ".internal.",
            ".lan", ".lan.",
            ".home.arpa", ".home.arpa.",
            ".localdomain", ".localdomain."
        ]
        return blockedSuffixes.contains { host.hasSuffix($0) }
    }

    private static func isIPAddressLiteral(_ host: String) -> Bool {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            return true
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            return true
        }
        return false
    }

    static func isPublicIPAddress(_ address: String) -> Bool {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, address, &ipv4) == 1 {
            return isPublicIPv4(UInt32(bigEndian: ipv4.s_addr))
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, address, &ipv6) == 1 {
            return isPublicIPv6(ipv6)
        }
        return false
    }

    private static func isPublicIPv4(_ value: UInt32) -> Bool {
        let a = (value >> 24) & 0xFF
        let b = (value >> 16) & 0xFF
        let c = (value >> 8) & 0xFF
        if a == 0 || a == 10 || a == 127 { return false }
        if a == 100 && (64...127).contains(b) { return false } // CGNAT 100.64.0.0/10
        if a == 169 && b == 254 { return false } // link-local 169.254.0.0/16
        if a == 172 && (16...31).contains(b) { return false } // RFC1918
        if a == 192 && b == 168 { return false } // RFC1918
        if a == 192 && b == 0 && (c == 0 || c == 2) { return false }
        if a == 198 && (b == 18 || b == 19) { return false } // benchmark
        if a == 198 && b == 51 && c == 100 { return false } // TEST-NET-2
        if a == 203 && b == 0 && c == 113 { return false } // TEST-NET-3
        if a >= 224 { return false } // multicast & reserved
        return true
    }

    private static func isPublicIPv6(_ value: in6_addr) -> Bool {
        let bytes: [UInt8] = withUnsafeBytes(of: value) { Array($0) }
        guard bytes.count == 16 else { return false }

        // Unspecified :: and loopback ::1
        if bytes.prefix(15).allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) {
            return false
        }
        // IPv4-mapped ::ffff:a.b.c.d
        if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isPublicIPv4(v4)
        }
        // Unique local fc00::/7
        if (bytes[0] & 0xFE) == 0xFC { return false }
        // Link-local fe80::/10
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        // Multicast ff00::/8
        if bytes[0] == 0xFF { return false }
        // Documentation 2001:db8::/32
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false }
        return true
    }

    static func systemResolveHostAddresses(_ host: String) -> [String] {
        if isIPAddressLiteral(host) {
            return [host]
        }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPointer: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &resultPointer) == 0, let first = resultPointer else {
            return []
        }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            let family = current.pointee.ai_family
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if family == AF_INET, let rawAddr = current.pointee.ai_addr {
                var sin = rawAddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                if inet_ntop(AF_INET, &sin, &buffer, socklen_t(buffer.count)) != nil {
                    addresses.append(Self.decodeCString(buffer))
                }
            } else if family == AF_INET6, let rawAddr = current.pointee.ai_addr {
                var sin6 = rawAddr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                if inet_ntop(AF_INET6, &sin6, &buffer, socklen_t(buffer.count)) != nil {
                    addresses.append(Self.decodeCString(buffer))
                }
            }
            cursor = current.pointee.ai_next
        }
        return addresses
    }

    private static func decodeCString(_ buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Bounded HTTP download

    private struct DownloadedPayload {
        let data: Data
        let finalURL: URL
        let mimeType: String?
        let textEncodingName: String?
    }

    private func fetchBoundedData(
        from url: URL,
        maxBytes: Int,
        accept: String
    ) async -> DownloadedPayload? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")

        do {
            let (asyncBytes, response) = try await session.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                return nil
            }
            let finalURL = httpResponse.url ?? url
            guard Self.isSafePublicURL(finalURL, resolveHostAddresses: resolveHostAddresses) else {
                return nil
            }
            if httpResponse.expectedContentLength > 0,
               httpResponse.expectedContentLength > Int64(maxBytes) {
                return nil
            }

            var data = Data()
            data.reserveCapacity(min(maxBytes, 64 * 1024))
            for try await byte in asyncBytes {
                data.append(byte)
                if data.count >= maxBytes {
                    break
                }
            }
            guard !data.isEmpty else {
                return nil
            }
            return DownloadedPayload(
                data: data,
                finalURL: finalURL,
                mimeType: httpResponse.mimeType,
                textEncodingName: httpResponse.textEncodingName
            )
        } catch {
            return nil
        }
    }

    // MARK: - HTML parsing

    private static func decodeHTMLString(from data: Data, encodingName: String?) -> String? {
        if let encodingName {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let decoded = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return decoded
                }
            }
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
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
            case "og:image", "og:image:secure_url":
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
                guard let trimmed = candidate?
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !trimmed.isEmpty else {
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

    private static func extractHeadSection(from html: String) -> String {
        let limit = min(html.count, 131_072)
        let bounded = String(html.prefix(limit))
        if let endHead = bounded.range(of: "</head>", options: .caseInsensitive) {
            return String(bounded[..<endHead.upperBound])
        }
        return bounded
    }

    private static func extractTitleElement(in html: String) -> String? {
        guard let openRange = html.range(of: "<title", options: .caseInsensitive),
              let openClose = html[openRange.upperBound...].firstIndex(of: ">") else {
            return nil
        }
        let contentStart = html.index(after: openClose)
        guard let closeRange = html[contentStart...].range(of: "</title>", options: .caseInsensitive) else {
            return nil
        }
        return String(html[contentStart..<closeRange.lowerBound])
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
                value = String(tagBody[valueStart..<index])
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
               let semicolon = text[index...].firstIndex(of: ";"),
               text.distance(from: index, to: semicolon) <= 12 {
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
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                let hex = String(entity.dropFirst(2))
                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            } else if entity.hasPrefix("#") {
                let dec = String(entity.dropFirst())
                if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            }
            return nil
        }
    }

    // MARK: - Image normalization

    static func normalizeRasterImage(
        _ data: Data,
        maxDimension: Int,
        maxBytes: Int
    ) -> Data? {
        guard !data.isEmpty, data.count <= maxBytes else {
            return nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            return nil
        }

        let targetImage: CGImage
        let largest = max(width, height)
        if largest > maxDimension {
            let scale = Double(maxDimension) / Double(largest)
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
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            guard let scaled = context.makeImage() else {
                return nil
            }
            targetImage = scaled
        } else {
            targetImage = cgImage
        }

        guard let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, targetImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        let pngData = output as Data
        return pngData.count <= maxBytes ? pngData : nil
    }
}

private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let resolveHostAddresses: @Sendable (String) -> [String]
    private let lock = NSLock()
    private var redirectCounts: [Int: Int] = [:]

    init(resolveHostAddresses: @escaping @Sendable (String) -> [String]) {
        self.resolveHostAddresses = resolveHostAddresses
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let count = lock.withLock { () -> Int in
            let next = (redirectCounts[task.taskIdentifier] ?? 0) + 1
            redirectCounts[task.taskIdentifier] = next
            return next
        }
        guard count <= 5, let destination = request.url else {
            completionHandler(nil)
            return
        }
        if response.url?.scheme?.lowercased() == "https",
           destination.scheme?.lowercased() != "https" {
            completionHandler(nil)
            return
        }
        guard LinkMetadataFetcher.isSafePublicURL(destination, resolveHostAddresses: resolveHostAddresses) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        sanitized.httpShouldHandleCookies = false
        completionHandler(sanitized)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        _ = lock.withLock {
            redirectCounts.removeValue(forKey: task.taskIdentifier)
        }
    }
}
