import BuferCore
import CoreGraphics
import Darwin
import Foundation

struct LinkMetadataResult: Sendable, Equatable {
    let pageTitle: String?
    let previewImageData: Data?
    let faviconData: Data?
    /// The preview image, or every usable favicon candidate, failed in a way worth retrying later.
    var hasTransientAssetFailure: Bool = false

    var isEmpty: Bool {
        pageTitle == nil && previewImageData == nil && faviconData == nil
    }
}

protocol LinkMetadataFetching: Sendable {
    func fetchMetadata(for urlString: String) async -> LinkMetadataResult?
}

final class LinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private static let maxPreviewDimension = 960
    private static let maxFaviconDimension = 64
    static let maxConcurrentDNSLookups = 4
    private static let defaultDNSLookupTimeoutSeconds: TimeInterval = 8
    private static let defaultDNSCacheTTLSeconds: TimeInterval = 8
    fileprivate static let maxRedirects = 5
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let sensitiveQueryKeys: Set<String> = [
        "token", "access_token", "id_token", "refresh_token",
        "accesstoken", "idtoken", "refreshtoken", "authtoken", "resettoken", "magictoken",
        "api_key", "apikey", "key", "secret", "client_secret", "clientsecret",
        "password", "passwd", "pwd", "pass",
        "auth", "authorization", "bearer", "jwt",
        "sig", "signature", "session", "sessionid", "session_id", "sid",
        "cookie", "code", "otp", "totp", "hotp", "nonce",
        "x_amz_signature", "x_amz_credential", "x_amz_security_token",
        "x_goog_signature", "x_goog_credential"
    ]

    private static let sensitiveQuerySuffixes: [String] = [
        "_token", "_secret", "_key", "_password", "_passwd",
        "_signature", "_credential", "_auth", "_jwt", "_bearer", "_otp", "_session_id"
    ]

    private static let sensitiveQuerySegments: Set<String> = [
        "token", "secret", "key", "password", "passwd",
        "signature", "credential", "auth", "jwt", "bearer", "otp", "totp", "hotp"
    ]

    private let session: URLSession
    let redirectDelegate: SafeRedirectDelegate
    let dnsResolver: DNSSafetyResolver

    var delegateQueue: OperationQueue {
        session.delegateQueue
    }

    init(
        configuration: URLSessionConfiguration? = nil,
        resolveHostAddresses: @escaping @Sendable (String) -> [String] = LinkMetadataFetcher.systemResolveHostAddresses,
        dnsLookupTimeoutSeconds: TimeInterval = LinkMetadataFetcher.defaultDNSLookupTimeoutSeconds,
        dnsCacheTTLSeconds: TimeInterval = LinkMetadataFetcher.defaultDNSCacheTTLSeconds,
        maxConcurrentDNSLookups: Int = LinkMetadataFetcher.maxConcurrentDNSLookups
    ) {
        let resolver = DNSSafetyResolver(
            resolveHostAddresses: resolveHostAddresses,
            timeoutSeconds: dnsLookupTimeoutSeconds,
            cacheTTLSeconds: dnsCacheTTLSeconds,
            maxConcurrentLookups: maxConcurrentDNSLookups
        )
        self.dnsResolver = resolver
        let delegate = SafeRedirectDelegate(dnsResolver: resolver)
        self.redirectDelegate = delegate
        let resolvedConfig = configuration ?? Self.makeEphemeralConfiguration()
        let delegateQueue = OperationQueue()
        delegateQueue.name = "dev.gotacat.Bufer.link-metadata.delegate"
        delegateQueue.qualityOfService = .utility
        // URLSession requires a serial delegate queue so chunk delivery, metrics collection,
        // and completion callbacks run strictly in order without racing each other.
        delegateQueue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: resolvedConfig, delegate: delegate, delegateQueue: delegateQueue)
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
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        return config
    }

    // MARK: - Public fetch

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        guard !Task.isCancelled,
              let url = URL(string: urlString),
              await dnsResolver.isSafePublicURLAsync(url) else {
            return nil
        }

        guard let primary = await fetchParsedHTML(from: url),
              !Task.isCancelled else {
            return nil
        }
        let effectiveBaseURL = primary.finalURL
        var resolvedTitle = primary.parsed.title
        var resolvedPreviewImageURL = primary.parsed.previewImageURL
        var resolvedFaviconURLs = primary.parsed.faviconURLs.filter {
            Self.isAllowedSubresourceURL($0, forBaseURL: effectiveBaseURL)
        }

        if resolvedPreviewImageURL == nil {
            for fallbackURL in Self.fallbackPageURLs(for: effectiveBaseURL) {
                guard !Task.isCancelled else { break }
                guard Self.isAllowedSubresourceURL(fallbackURL, forBaseURL: effectiveBaseURL),
                      await dnsResolver.isSafePublicURLAsync(fallbackURL) else {
                    continue
                }
                guard let fallback = await fetchParsedHTML(from: fallbackURL) else {
                    continue
                }
                if resolvedPreviewImageURL == nil,
                   let imageURL = fallback.parsed.previewImageURL,
                   Self.isAllowedSubresourceURL(imageURL, forBaseURL: effectiveBaseURL) {
                    resolvedPreviewImageURL = imageURL
                }
                if resolvedTitle == nil, let title = fallback.parsed.title {
                    resolvedTitle = title
                }
                for favicon in fallback.parsed.faviconURLs
                where Self.isAllowedSubresourceURL(favicon, forBaseURL: effectiveBaseURL)
                    && !resolvedFaviconURLs.contains(favicon) {
                    resolvedFaviconURLs.append(favicon)
                }
                if resolvedPreviewImageURL != nil {
                    break
                }
            }
        }

        guard !Task.isCancelled else { return nil }
        let targetPreviewImageURL = resolvedPreviewImageURL.flatMap {
            Self.isAllowedSubresourceURL($0, forBaseURL: effectiveBaseURL) ? $0 : nil
        }
        let targetFaviconURLs = resolvedFaviconURLs

        async let previewImageTask: AssetOutcome = {
            guard let imageURL = targetPreviewImageURL else {
                return .rejected
            }
            return await self.fetchImageAsset(
                from: imageURL,
                maxDimension: Self.maxPreviewDimension,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes,
                accept: "image/*"
            )
        }()

        async let faviconTask: AssetOutcome = {
            var sawTransientFailure = false
            for candidate in targetFaviconURLs.prefix(5) {
                guard !Task.isCancelled else { break }
                let outcome = await self.fetchImageAsset(
                    from: candidate,
                    maxDimension: Self.maxFaviconDimension,
                    maxBytes: BuferConstants.maxFaviconBytes,
                    accept: "image/png,image/x-icon,image/vnd.microsoft.icon,image/webp,image/*;q=0.8"
                )
                switch outcome {
                case .image:
                    return outcome
                case .transientFailure:
                    sawTransientFailure = true
                case .rejected:
                    break
                }
            }
            return sawTransientFailure ? .transientFailure : .rejected
        }()

        let previewImage = await previewImageTask
        let favicon = await faviconTask
        let result = LinkMetadataResult(
            pageTitle: resolvedTitle,
            previewImageData: previewImage.data,
            faviconData: favicon.data,
            hasTransientAssetFailure: !Task.isCancelled
                && (previewImage.isTransientFailure || favicon.isTransientFailure)
        )
        return (result.isEmpty && !result.hasTransientAssetFailure) ? nil : result
    }

    private enum AssetOutcome: Sendable {
        case image(Data)
        case transientFailure
        case rejected

        var data: Data? {
            if case let .image(data) = self { return data }
            return nil
        }

        var isTransientFailure: Bool {
            if case .transientFailure = self { return true }
            return false
        }
    }

    private func fetchImageAsset(
        from url: URL,
        maxDimension: Int,
        maxBytes: Int,
        accept: String
    ) async -> AssetOutcome {
        guard !Task.isCancelled else {
            return .rejected
        }
        switch await dnsResolver.publicURLSafety(of: url) {
        case .safe:
            break
        case .unresolved:
            return .transientFailure
        case .unsafe:
            return .rejected
        }
        switch await fetchBoundedData(from: url, maxBytes: maxBytes, accept: accept) {
        case let .success(payload):
            return Self.normalizeRasterImage(payload.data, maxDimension: maxDimension, maxBytes: maxBytes)
                .map(AssetOutcome.image) ?? .rejected
        case .transientFailure:
            return .transientFailure
        case .rejected:
            return .rejected
        }
    }

    private func fetchParsedHTML(from url: URL) async -> (parsed: ParsedLinkHTML, finalURL: URL)? {
        guard let htmlPayload = await fetchBoundedData(
            from: url,
            maxBytes: BuferConstants.maxLinkHTMLBytes,
            accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1",
            stopAtEndHead: true
        ).payload else {
            return nil
        }
        guard Self.isHTMLMIMEType(htmlPayload.mimeType),
              let htmlString = LinkHTMLParser.decodeHTMLString(
                from: htmlPayload.data,
                encodingName: htmlPayload.textEncodingName
              ) else {
            return nil
        }
        let parsed = LinkHTMLParser.parseHTMLMetadata(htmlString, baseURL: htmlPayload.finalURL)
        return (parsed, htmlPayload.finalURL)
    }

    fileprivate static func isHTMLMIMEType(_ mimeType: String?) -> Bool {
        guard let mime = mimeType?.lowercased(), !mime.isEmpty else {
            return true
        }
        return mime.contains("html") || mime.contains("xhtml") || mime.contains("xml")
    }

    static func isAllowedImageMIMEType(_ mimeType: String?) -> Bool {
        guard let raw = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return true
        }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? raw
        if mediaType.isEmpty {
            return true
        }
        if mediaType == "image/svg+xml" || mediaType.contains("svg") {
            return false
        }
        if mediaType.hasPrefix("image/") {
            return true
        }
        return mediaType == "application/octet-stream" || mediaType == "binary/octet-stream"
    }

    fileprivate static func isAllowedSubresourceURL(_ subresourceURL: URL, forBaseURL baseURL: URL) -> Bool {
        guard let subScheme = subresourceURL.scheme?.lowercased(),
              subScheme == "http" || subScheme == "https" else {
            return false
        }
        if baseURL.scheme?.lowercased() == "https" {
            return subScheme == "https"
        }
        return true
    }

    static func fallbackPageURLs(for url: URL) -> [URL] {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            return []
        }

        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        var candidates: [URL] = []

        let hasDeepPathOrQuery = (!url.path.isEmpty && url.path != "/") || url.query != nil
        if hasDeepPathOrQuery {
            var rootComponents = URLComponents()
            rootComponents.scheme = scheme
            rootComponents.host = host
            rootComponents.port = url.port
            rootComponents.path = "/"
            if let rootURL = rootComponents.url {
                candidates.append(rootURL)
            }
        }

        if let parentHost = parentRegistrableHost(for: host) {
            var parentComponents = URLComponents()
            parentComponents.scheme = scheme
            parentComponents.host = parentHost
            parentComponents.path = "/"
            if let parentURL = parentComponents.url, !candidates.contains(parentURL) {
                candidates.append(parentURL)
            }
        }

        return Array(candidates.prefix(2))
    }

    private static let twoLabelPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "co.kr", "or.kr", "go.kr", "ac.kr",
        "co.nz", "net.nz", "org.nz", "ac.nz", "govt.nz",
        "co.za", "org.za", "net.za", "ac.za", "gov.za",
        "co.in", "net.in", "org.in", "ac.in", "edu.in", "gov.in",
        "co.il", "org.il", "net.il", "ac.il", "gov.il",
        "co.id", "or.id", "ac.id", "go.id", "web.id",
        "co.th", "or.th", "ac.th", "in.th",
        "com.br", "net.br", "org.br", "gov.br", "edu.br",
        "com.cn", "org.cn", "net.cn", "gov.cn", "edu.cn",
        "com.hk", "org.hk", "net.hk", "edu.hk", "gov.hk",
        "com.mx", "org.mx", "net.mx", "gob.mx", "edu.mx",
        "com.sg", "org.sg", "net.sg", "edu.sg", "gov.sg",
        "com.tr", "org.tr", "net.tr", "gov.tr", "edu.tr",
        "com.tw", "org.tw", "net.tw", "edu.tw", "gov.tw",
        "com.ua", "org.ua", "net.ua", "kiev.ua", "kyiv.ua",
        "com.ar", "org.ar", "net.ar", "gob.ar", "edu.ar",
        "com.pl", "net.pl", "org.pl", "gov.pl", "edu.pl",
        "com.es", "org.es", "nom.es",
        "com.co", "com.pe", "com.ve", "com.uy", "com.my", "com.ph",
        "com.vn", "com.pk", "com.eg", "com.sa", "com.ng", "com.kz", "com.by",
        "com.ru", "org.ru", "net.ru", "pp.ru", "edu.ru", "gov.ru", "spb.ru", "msk.ru"
    ]

    private static let multiTenantHostingDomains: Set<String> = [
        "github.io", "github.dev", "githubusercontent.com", "gitlab.io", "bitbucket.io",
        "vercel.app", "netlify.app", "pages.dev", "workers.dev", "r2.dev",
        "web.app", "firebaseapp.com", "herokuapp.com", "appspot.com",
        "cloudfront.net", "amazonaws.com", "awsapprunner.com", "amplifyapp.com", "elasticbeanstalk.com",
        "googleapis.com", "googleusercontent.com", "run.app", "cloudfunctions.net",
        "azurewebsites.net", "azure.com", "azurefd.net", "azureedge.net", "azurestaticapps.net", "windows.net",
        "digitaloceanspaces.com", "ondigitalocean.app",
        "fastly.net", "akamaized.net",
        "fly.dev", "onrender.com", "railway.app", "deno.dev", "koyeb.app", "zeabur.app",
        "substack.com", "medium.com", "notion.site", "blogspot.com",
        "wordpress.com", "tumblr.com", "wixsite.com", "shopify.com",
        "myshopify.com", "squarespace.com", "webflow.io", "framer.website", "framer.app", "carrd.co",
        "ghost.io", "beehiiv.com", "hashnode.dev", "itch.io", "bandcamp.com",
        "atlassian.net", "slack.com", "zendesk.com", "salesforce.com", "force.com",
        "sharepoint.com", "okta.com", "auth0.com",
        "gitbook.io", "readthedocs.io", "readthedocs.org", "readme.io",
        "statuspage.io", "freshdesk.com", "intercom.help", "helpscoutdocs.com",
        "hubspot.net", "bamboohr.com", "workday.com", "myworkdayjobs.com",
        "service-now.com", "servicenowservices.com", "databricks.com", "snowflakecomputing.com",
        "repl.co", "replit.app", "replit.dev", "glitch.me", "surge.sh",
        "ngrok.io", "ngrok.app", "ngrok-free.app", "ngrok-free.dev",
        "trycloudflare.com", "loca.lt", "ts.net"
    ]

    private static func isMultiTenantHostingDomain(_ host: String) -> Bool {
        multiTenantHostingDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    private static func parentRegistrableHost(for host: String) -> String? {
        guard !isIPAddressLiteral(host) else {
            return nil
        }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 3 else {
            return nil
        }
        let parent = labels.dropFirst().joined(separator: ".")
        guard !twoLabelPublicSuffixes.contains(parent),
              !isMultiTenantHostingDomain(parent) else {
            return nil
        }
        return parent
    }

    // MARK: - Privacy & SSRF guards

    static func isSafePublicURL(
        _ url: URL,
        resolveHostAddresses: @Sendable (String) -> [String] = LinkMetadataFetcher.systemResolveHostAddresses
    ) -> Bool {
        guard isSyntacticallySafePublicURL(url) else {
            return false
        }
        guard let host = normalizedHost(from: url) else {
            return false
        }
        return allPublic(resolveHostAddresses(host))
    }

    /// Fails closed: an empty resolution is never public.
    fileprivate static func allPublic(_ addresses: [String]) -> Bool {
        !addresses.isEmpty && addresses.allSatisfy { isPublicIPAddress($0) }
    }

    fileprivate static func normalizedHost(from url: URL) -> String? {
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        if rawHost.hasPrefix("[") && rawHost.hasSuffix("]") {
            return String(rawHost.dropFirst().dropLast())
        }
        return rawHost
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
            guard isPublicIPAddress(host) else {
                return false
            }
        } else {
            guard host.contains(".") else {
                return false
            }
        }

        if let queryItems = components.queryItems {
            for item in queryItems {
                if isSensitiveQueryKey(item.name) {
                    return false
                }
            }
        }
        return true
    }

    private static func normalizeQueryKey(_ rawKey: String) -> String {
        var normalized = ""
        normalized.reserveCapacity(rawKey.count + 4)
        let scalars = Array(rawKey.unicodeScalars)
        for index in scalars.indices {
            let scalar = scalars[index]
            if scalar == "-" || scalar == "." {
                normalized.append("_")
                continue
            }
            let isUpper = ("A"..."Z").contains(scalar)
            if isUpper, index > 0 {
                let prev = scalars[index - 1]
                let prevIsLowerOrDigit = ("a"..."z").contains(prev) || ("0"..."9").contains(prev)
                let prevIsUpper = ("A"..."Z").contains(prev)
                let nextIsLower = (index + 1 < scalars.count) && ("a"..."z").contains(scalars[index + 1])
                if prevIsLowerOrDigit || (prevIsUpper && nextIsLower) {
                    normalized.append("_")
                }
            }
            normalized.append(String(scalar).lowercased())
        }
        return normalized
    }

    private static func isSensitiveQueryKey(_ rawKey: String) -> Bool {
        let normalized = normalizeQueryKey(rawKey)
        if sensitiveQueryKeys.contains(normalized) {
            return true
        }
        if sensitiveQuerySuffixes.contains(where: { normalized.hasSuffix($0) }) {
            return true
        }
        let segments = normalized.split(separator: "_").map(String.init)
        if segments.contains(where: { sensitiveQuerySegments.contains($0) }) {
            return true
        }
        if segments.count >= 2 {
            for index in 0..<(segments.count - 1)
            where segments[index] == "session" && segments[index + 1] == "id" {
                return true
            }
        }
        return false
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

    /// Parses a strictly canonical RFC 3986 IPv4 literal (`a.b.c.d`, decimal 0...255, no leading zeros).
    /// Avoids macOS `inet_pton(AF_INET, ...)` accepting ambiguous leading-zero octets (e.g. `0177.0.0.1`
    /// as decimal `177.0.0.1` while `inet_aton`/WHATWG/proxies interpret them as octal `127.0.0.1`).
    private static func parseCanonicalIPv4(_ address: String) -> UInt32? {
        let bytes = Array(address.utf8)
        guard !bytes.isEmpty else { return nil }
        var octets: UInt32 = 0
        var octetCount = 0
        var index = 0
        while index < bytes.count {
            guard octetCount < 4 else { return nil }
            let start = index
            var value: UInt32 = 0
            while index < bytes.count, bytes[index] != UInt8(ascii: ".") {
                let byte = bytes[index]
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else {
                    return nil
                }
                if index > start && bytes[start] == UInt8(ascii: "0") {
                    return nil
                }
                value = value * 10 + UInt32(byte - UInt8(ascii: "0"))
                guard value <= 255 else { return nil }
                index += 1
            }
            guard index > start else { return nil }
            octets = (octets << 8) | value
            octetCount += 1
            if index < bytes.count {
                index += 1
                guard index < bytes.count else { return nil }
            }
        }
        guard octetCount == 4 else { return nil }
        return octets
    }

    /// Parses a canonical IPv6 literal, restricting characters to `[0-9a-fA-F:.]` (rejecting Darwin
    /// `inet_pton` `%<zone>` suffixes and embedded NULs) and requiring any trailing IPv4-embedded
    /// suffix (e.g. `::ffff:a.b.c.d`) to satisfy `parseCanonicalIPv4`.
    private static func parseCanonicalIPv6(_ address: String) -> in6_addr? {
        let bytes = Array(address.utf8)
        guard !bytes.isEmpty else {
            return nil
        }
        var hasColon = false
        var hasDot = false
        for byte in bytes {
            if byte == UInt8(ascii: ":") {
                hasColon = true
            } else if byte == UInt8(ascii: ".") {
                hasDot = true
            } else if !(
                (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                    || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
                    || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
            ) {
                return nil
            }
        }
        guard hasColon else {
            return nil
        }
        if hasDot {
            guard let lastColon = address.lastIndex(of: ":") else {
                return nil
            }
            let ipv4Suffix = String(address[address.index(after: lastColon)...])
            guard parseCanonicalIPv4(ipv4Suffix) != nil else {
                return nil
            }
        }
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, address, &ipv6) == 1 else {
            return nil
        }
        return ipv6
    }

    /// Matches hosts whose final non-empty label is decimal or `0x`-hex (WHATWG "ends in a number"),
    /// catching non-canonical IPv4 forms such as leading-zero octets (`0177.0.0.1`), shorthand
    /// (`127.1`, `127.0.1`), hex (`0x7f.0.0.1`, `0x7f000001`), single-integer (`2130706433`),
    /// and trailing-dot numeric hosts (`127.0.0.1.`).
    private static func endsInNumericLabel(_ host: String) -> Bool {
        var trimmed = host[...]
        while trimmed.last == "." {
            trimmed = trimmed.dropLast()
        }
        guard !trimmed.isEmpty else {
            return false
        }
        let lastLabel: Substring
        if let dot = trimmed.lastIndex(of: ".") {
            lastLabel = trimmed[trimmed.index(after: dot)...]
        } else {
            lastLabel = trimmed
        }
        let bytes = Array(lastLabel.utf8)
        guard !bytes.isEmpty else {
            return false
        }
        if bytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) {
            return true
        }
        if bytes.count >= 2,
           bytes[0] == UInt8(ascii: "0"),
           bytes[1] == UInt8(ascii: "x") || bytes[1] == UInt8(ascii: "X"),
           bytes.dropFirst(2).allSatisfy({
               ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
                   || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
                   || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "F"))
           }) {
            return true
        }
        return false
    }

    fileprivate static func isIPAddressLiteral(_ host: String) -> Bool {
        if parseCanonicalIPv4(host) != nil {
            return true
        }
        if host.contains(":") {
            return true
        }
        if endsInNumericLabel(host) {
            return true
        }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            return true
        }
        return false
    }

    static func isPublicIPAddress(_ address: String) -> Bool {
        if let ipv4 = parseCanonicalIPv4(address) {
            return isPublicIPv4(ipv4)
        }
        if let ipv6 = parseCanonicalIPv6(address) {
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

        // IPv4-mapped ::ffff:a.b.c.d delegates to IPv4 public checks.
        if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isPublicIPv4(v4)
        }

        // Allowlist: IANA Global Unicast 2000::/3 only; rejects ::, ::1, ::/96, ::ffff:0:0:0/96,
        // 64:ff9b::/96 (NAT64), 64:ff9b:1::/48, 100::/64, fc00::/7, fe80::/10, fec0::/10, ff00::/8.
        guard (bytes[0] & 0xE0) == 0x20 else {
            return false
        }

        // Exclude special-purpose sub-ranges inside 2000::/3:
        // 2001::/23 covers IETF protocol assignments (Teredo 2001::/32, benchmarking 2001:2::/48,
        // ORCHID 2001:10::/28, ORCHIDv2 2001:20::/28, etc.).
        if bytes[0] == 0x20 && bytes[1] == 0x01 && (bytes[2] & 0xFE) == 0x00 {
            return false
        }
        // Documentation 2001:db8::/32 (RFC 3849)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 {
            return false
        }
        // Documentation 3fff::/20 (RFC 9637)
        if bytes[0] == 0x3F && bytes[1] == 0xFF && (bytes[2] & 0xF0) == 0x00 {
            return false
        }
        // 6to4 2002::/16 (can embed private IPv4 targets)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            return false
        }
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

    struct DownloadedPayload: Sendable {
        let data: Data
        let finalURL: URL
        let mimeType: String?
        let textEncodingName: String?
    }

    enum DownloadOutcome: Sendable {
        case success(DownloadedPayload)
        /// Transport error, timeout, HTTP 5xx, or an unresolved host: a later attempt may succeed.
        case transientFailure
        /// Policy rejection, HTTP 4xx, unusable content, or cancellation: never retried.
        case rejected

        var payload: DownloadedPayload? {
            if case let .success(payload) = self { return payload }
            return nil
        }
    }

    /// Transport errors that retrying the same URL cannot fix.
    fileprivate static func isTransientTransportError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else {
            return true
        }
        switch urlError.code {
        case .cancelled, .badURL, .unsupportedURL, .httpTooManyRedirects,
             .appTransportSecurityRequiresSecureConnection, .dataLengthExceedsMaximum:
            return false
        default:
            return true
        }
    }

    private func fetchBoundedData(
        from url: URL,
        maxBytes: Int,
        accept: String,
        stopAtEndHead: Bool = false
    ) async -> DownloadOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")

        guard !Task.isCancelled else {
            return .rejected
        }

        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let shouldResume = redirectDelegate.register(
                    task: task,
                    originalURL: url,
                    maxBytes: maxBytes,
                    stopAtEndHead: stopAtEndHead,
                    continuation: continuation
                )
                if shouldResume {
                    task.resume()
                }
            }
        } onCancel: {
            redirectDelegate.cancel(task: task)
        }
    }

    // MARK: - Image normalization

    static func normalizeRasterImage(
        _ data: Data,
        maxDimension: Int,
        maxBytes: Int
    ) -> Data? {
        guard !data.isEmpty, data.count <= maxBytes, maxDimension > 0 else {
            return nil
        }
        guard let cgImage = BuferImageCodec.decodeBoundedImage(
            from: data,
            maxPixelSize: maxDimension
        ),
              let pngData = BuferImageCodec.encodePNG(cgImage) else {
            return nil
        }
        return pngData.count <= maxBytes ? pngData : nil
    }
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

final class DNSLookupHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var timer: DispatchSourceTimer?
    private weak var operation: Operation?
    private var onComplete: (@Sendable ([String]) -> Void)?

    var isCompleted: Bool {
        lock.withLock { completed }
    }

    init(onComplete: @escaping @Sendable ([String]) -> Void) {
        self.onComplete = onComplete
    }

    func attach(
        operation: Operation,
        makeTimer: () -> DispatchSourceTimer
    ) -> Bool {
        let shouldStart: Bool = lock.withLock {
            guard !completed else { return false }
            let timer = makeTimer()
            self.operation = operation
            self.timer = timer
            timer.resume()
            return true
        }
        if !shouldStart {
            operation.cancel()
        }
        return shouldStart
    }

    func finish(with addresses: [String], cancelOperation: Bool = false) {
        let cleanup: (DispatchSourceTimer?, Operation?, (@Sendable ([String]) -> Void)?) = lock.withLock {
            guard !completed else {
                return (nil, nil, nil)
            }
            completed = true
            let timer = self.timer
            let operation = self.operation
            let callback = self.onComplete
            self.timer = nil
            self.operation = nil
            self.onComplete = nil
            return (timer, operation, callback)
        }
        cleanup.0?.cancel()
        if cancelOperation {
            cleanup.1?.cancel()
        }
        cleanup.2?(addresses)
    }

    func cancel() {
        finish(with: [], cancelOperation: true)
    }
}

final class DNSSafetyResolver: @unchecked Sendable {
    private struct CachedEntry {
        let addresses: [String]
        let expiresAt: TimeInterval
    }

    private let resolveHostAddresses: @Sendable (String) -> [String]
    private let timeoutSeconds: TimeInterval
    private let cacheTTLSeconds: TimeInterval
    private let maxCacheEntries: Int
    private let now: @Sendable () -> TimeInterval
    private let operationQueue: OperationQueue
    private let timerQueue: DispatchQueue
    private let cacheLock = NSLock()
    private var positiveCache: [String: CachedEntry] = [:]

    init(
        resolveHostAddresses: @escaping @Sendable (String) -> [String],
        timeoutSeconds: TimeInterval = 8,
        cacheTTLSeconds: TimeInterval = 8,
        maxConcurrentLookups: Int = LinkMetadataFetcher.maxConcurrentDNSLookups,
        maxCacheEntries: Int = 128,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.resolveHostAddresses = resolveHostAddresses
        self.timeoutSeconds = max(0.01, timeoutSeconds)
        self.cacheTTLSeconds = max(0, cacheTTLSeconds)
        self.maxCacheEntries = max(1, maxCacheEntries)
        self.now = now

        let queue = OperationQueue()
        queue.name = "dev.gotacat.Bufer.link-metadata.dns"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = max(1, maxConcurrentLookups)
        self.operationQueue = queue
        self.timerQueue = DispatchQueue(
            label: "dev.gotacat.Bufer.link-metadata.dns.timer",
            qos: .utility
        )
    }

    enum URLSafety: Sendable, Equatable {
        case safe
        case unsafe
        /// The lookup timed out or returned nothing. Never fetched, but may resolve later.
        case unresolved

        init(resolvedAddresses: [String]) {
            if resolvedAddresses.isEmpty {
                self = .unresolved
            } else {
                self = LinkMetadataFetcher.allPublic(resolvedAddresses) ? .safe : .unsafe
            }
        }
    }

    func isSafePublicURLAsync(_ url: URL) async -> Bool {
        await publicURLSafety(of: url) == .safe
    }

    func publicURLSafety(of url: URL) async -> URLSafety {
        guard !Task.isCancelled,
              LinkMetadataFetcher.isSyntacticallySafePublicURL(url),
              let host = LinkMetadataFetcher.normalizedHost(from: url) else {
            return .unsafe
        }
        if LinkMetadataFetcher.isIPAddressLiteral(host) {
            return LinkMetadataFetcher.isPublicIPAddress(host) ? .safe : .unsafe
        }
        return URLSafety(resolvedAddresses: await resolveHostAddressesBounded(host))
    }

    @discardableResult
    func resolveSafePublicURLWithCallback(
        _ url: URL,
        completion: @escaping @Sendable (URLSafety) -> Void
    ) -> DNSLookupHandle? {
        guard LinkMetadataFetcher.isSyntacticallySafePublicURL(url),
              let host = LinkMetadataFetcher.normalizedHost(from: url) else {
            completion(.unsafe)
            return nil
        }
        if LinkMetadataFetcher.isIPAddressLiteral(host) {
            completion(LinkMetadataFetcher.isPublicIPAddress(host) ? .safe : .unsafe)
            return nil
        }
        if let cached = cachedPublicAddresses(for: host) {
            completion(URLSafety(resolvedAddresses: cached))
            return nil
        }
        return resolveHostAddressesWithTimeout(host) { resolved in
            completion(URLSafety(resolvedAddresses: resolved))
        }
    }

    func resolveHostAddressesBounded(_ host: String) async -> [String] {
        if Task.isCancelled {
            return []
        }
        if let cached = cachedPublicAddresses(for: host) {
            return cached
        }

        final class AsyncLookupBox: @unchecked Sendable {
            private let lock = NSLock()
            private var cancelled = false
            private var continuation: CheckedContinuation<[String], Never>?
            private var handle: DNSLookupHandle?

            func start(
                continuation: CheckedContinuation<[String], Never>,
                launch: (@escaping @Sendable ([String]) -> Void) -> DNSLookupHandle
            ) {
                let shouldResumeImmediately: Bool = lock.withLock {
                    if cancelled {
                        return true
                    }
                    self.continuation = continuation
                    return false
                }
                if shouldResumeImmediately {
                    continuation.resume(returning: [])
                    return
                }

                let createdHandle = launch { [weak self] addresses in
                    self?.complete(with: addresses)
                }

                let shouldCancelNow: Bool = lock.withLock {
                    if cancelled || self.continuation == nil {
                        return true
                    }
                    self.handle = createdHandle
                    return false
                }
                if shouldCancelNow {
                    createdHandle.cancel()
                }
            }

            func cancel() {
                let toClean: (CheckedContinuation<[String], Never>?, DNSLookupHandle?) = lock.withLock {
                    cancelled = true
                    let continuation = self.continuation
                    let handle = self.handle
                    self.continuation = nil
                    self.handle = nil
                    return (continuation, handle)
                }
                toClean.1?.cancel()
                toClean.0?.resume(returning: [])
            }

            private func complete(with addresses: [String]) {
                let continuation: CheckedContinuation<[String], Never>? = lock.withLock {
                    let current = self.continuation
                    self.continuation = nil
                    self.handle = nil
                    return current
                }
                continuation?.resume(returning: addresses)
            }
        }

        let box = AsyncLookupBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.start(continuation: continuation) { completion in
                    self.resolveHostAddressesWithTimeout(host, completion: completion)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    @discardableResult
    func resolveHostAddressesWithTimeout(
        _ host: String,
        completion: @escaping @Sendable ([String]) -> Void
    ) -> DNSLookupHandle {
        let handle = DNSLookupHandle(onComplete: completion)
        let resolver = resolveHostAddresses
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled != true, !handle.isCompleted else {
                return
            }
            let addresses = resolver(host)
            if !handle.isCompleted {
                self?.recordResolution(addresses, for: host)
            }
            handle.finish(with: addresses)
        }

        let timeout = timeoutSeconds
        let timerQueue = self.timerQueue
        if handle.attach(operation: operation, makeTimer: {
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { [weak handle] in
                handle?.cancel()
            }
            return timer
        }) {
            operationQueue.addOperation(operation)
        }
        return handle
    }

    private func cachedPublicAddresses(for host: String) -> [String]? {
        guard cacheTTLSeconds > 0 else { return nil }
        let currentTime = now()
        return cacheLock.withLock {
            guard let entry = positiveCache[host] else {
                return nil
            }
            if entry.expiresAt > currentTime {
                return entry.addresses
            }
            positiveCache.removeValue(forKey: host)
            return nil
        }
    }

    private func recordResolution(_ addresses: [String], for host: String) {
        guard cacheTTLSeconds > 0 else { return }
        let isPublic = LinkMetadataFetcher.allPublic(addresses)
        let currentTime = now()
        cacheLock.withLock {
            guard isPublic else {
                positiveCache.removeValue(forKey: host)
                return
            }
            if positiveCache[host] == nil && positiveCache.count >= maxCacheEntries {
                positiveCache = positiveCache.filter { $0.value.expiresAt > currentTime }
                if positiveCache.count >= maxCacheEntries,
                   let oldestKey = positiveCache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                    positiveCache.removeValue(forKey: oldestKey)
                }
            }
            positiveCache[host] = CachedEntry(
                addresses: addresses,
                expiresAt: currentTime + cacheTTLSeconds
            )
        }
    }
}

final class SafeRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Mutable per-task state, only accessed while `lock` is held. A reference type so that
    /// received chunks append in place instead of copying the accumulated buffer.
    private final class ActiveTransfer {
        let originalURL: URL
        let maxBytes: Int
        let stopAtEndHead: Bool
        var finalURL: URL
        var mimeType: String?
        var textEncodingName: String?
        var data = Data()
        var endHeadScanner = EndHeadScanner()
        var finishedEarly = false
        var rejected = false
        /// Set together with `rejected` when the failure may resolve on a later attempt.
        var failedTransiently = false
        var continuation: CheckedContinuation<LinkMetadataFetcher.DownloadOutcome, Never>?
        var activeDNSHandle: DNSLookupHandle?

        init(
            originalURL: URL,
            maxBytes: Int,
            stopAtEndHead: Bool,
            continuation: CheckedContinuation<LinkMetadataFetcher.DownloadOutcome, Never>
        ) {
            self.originalURL = originalURL
            self.maxBytes = maxBytes
            self.stopAtEndHead = stopAtEndHead
            self.finalURL = originalURL
            self.continuation = continuation
        }
    }

    private static let maxRecentlyCompletedTaskIDs = 256

    private let dnsResolver: DNSSafetyResolver
    private let lock = NSLock()
    private var redirectCounts: [Int: Int] = [:]
    private var transfers: [Int: ActiveTransfer] = [:]
    private var preCancelledTaskIDs: Set<Int> = []
    private var recentlyCompletedTaskIDs: Set<Int> = []
    private var recentlyCompletedOrder: [Int] = []

    var preCancelledTaskCount: Int {
        lock.withLock { preCancelledTaskIDs.count }
    }

    init(dnsResolver: DNSSafetyResolver) {
        self.dnsResolver = dnsResolver
    }

    func register(
        task: URLSessionDataTask,
        originalURL: URL,
        maxBytes: Int,
        stopAtEndHead: Bool,
        continuation: CheckedContinuation<LinkMetadataFetcher.DownloadOutcome, Never>
    ) -> Bool {
        let taskID = task.taskIdentifier
        let alreadyCancelled: Bool = lock.withLock {
            if preCancelledTaskIDs.remove(taskID) != nil {
                recordCompletedTaskIDLocked(taskID)
                return true
            }
            transfers[taskID] = ActiveTransfer(
                originalURL: originalURL,
                maxBytes: maxBytes,
                stopAtEndHead: stopAtEndHead,
                continuation: continuation
            )
            return false
        }
        if alreadyCancelled {
            continuation.resume(returning: .rejected)
            return false
        }
        return true
    }

    func cancel(task: URLSessionDataTask) {
        let taskID = task.taskIdentifier
        let taskState = task.state
        let action: (
            shouldCancelTask: Bool,
            continuation: CheckedContinuation<LinkMetadataFetcher.DownloadOutcome, Never>?,
            dnsHandle: DNSLookupHandle?
        ) = lock.withLock {
            if let transfer = transfers[taskID] {
                transfer.rejected = true
                let continuation = transfer.continuation
                transfer.continuation = nil
                let dnsHandle = transfer.activeDNSHandle
                transfer.activeDNSHandle = nil
                return (true, continuation, dnsHandle)
            }
            if taskState == .suspended && !recentlyCompletedTaskIDs.contains(taskID) {
                preCancelledTaskIDs.insert(taskID)
            }
            return (false, nil, nil)
        }
        action.dnsHandle?.cancel()
        if action.shouldCancelTask {
            task.cancel()
        }
        action.continuation?.resume(returning: .rejected)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let taskID = task.taskIdentifier
        let redirectState: (alreadyRejected: Bool, count: Int, originalIsHTTPS: Bool) = lock.withLock {
            guard let transfer = transfers[taskID], !transfer.rejected else {
                return (true, 0, false)
            }
            let next = (redirectCounts[taskID] ?? 0) + 1
            redirectCounts[taskID] = next
            return (false, next, transfer.originalURL.scheme?.lowercased() == "https")
        }
        guard !redirectState.alreadyRejected else {
            completionHandler(nil)
            return
        }
        guard redirectState.count <= LinkMetadataFetcher.maxRedirects, let destination = request.url else {
            markRejected(taskIdentifier: taskID)
            completionHandler(nil)
            return
        }
        let isHTTPSOrigin = redirectState.originalIsHTTPS || response.url?.scheme?.lowercased() == "https"
        if isHTTPSOrigin,
           destination.scheme?.lowercased() != "https" {
            markRejected(taskIdentifier: taskID)
            completionHandler(nil)
            return
        }
        let completionBox = UncheckedSendableBox(value: completionHandler)
        let handle = dnsResolver.resolveSafePublicURLWithCallback(destination) { [weak self] safety in
            self?.clearCompletedDNSHandle(for: taskID)
            guard let self, safety == .safe else {
                self?.markRejected(taskIdentifier: taskID, isTransient: safety == .unresolved)
                completionBox.value(nil)
                return
            }
            guard self.isTransferActive(taskID) else {
                completionBox.value(nil)
                return
            }
            var sanitized = request
            sanitized.httpShouldHandleCookies = false
            completionBox.value(sanitized)
        }
        storeActiveDNSHandle(handle, for: taskID)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            markRejected(
                taskIdentifier: dataTask.taskIdentifier,
                isTransient: (500...599).contains(statusCode)
            )
            completionHandler(.cancel)
            return
        }

        let taskID = dataTask.taskIdentifier
        let finalURL = httpResponse.url ?? lock.withLock { transfers[taskID]?.originalURL }
        guard let finalURL else {
            markRejected(taskIdentifier: taskID)
            completionHandler(.cancel)
            return
        }

        let mimeType = httpResponse.mimeType
        let textEncodingName = httpResponse.textEncodingName
        let expectedContentLength = httpResponse.expectedContentLength
        let completionBox = UncheckedSendableBox(value: completionHandler)

        let handle = dnsResolver.resolveSafePublicURLWithCallback(finalURL) { [weak self] safety in
            self?.clearCompletedDNSHandle(for: taskID)
            guard let self, safety == .safe else {
                self?.markRejected(taskIdentifier: taskID, isTransient: safety == .unresolved)
                completionBox.value(.cancel)
                return
            }

            let shouldCancel: Bool = self.lock.withLock {
                guard let transfer = self.transfers[taskID], !transfer.rejected else {
                    return true
                }
                if transfer.stopAtEndHead {
                    if !LinkMetadataFetcher.isHTMLMIMEType(mimeType) {
                        transfer.rejected = true
                        return true
                    }
                } else {
                    if !LinkMetadataFetcher.isAllowedImageMIMEType(mimeType) {
                        transfer.rejected = true
                        return true
                    }
                    if expectedContentLength > 0,
                       expectedContentLength > Int64(transfer.maxBytes) {
                        transfer.rejected = true
                        return true
                    }
                }
                transfer.finalURL = finalURL
                transfer.mimeType = mimeType
                transfer.textEncodingName = textEncodingName
                return false
            }

            completionBox.value(shouldCancel ? .cancel : .allow)
        }
        storeActiveDNSHandle(handle, for: taskID)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        for transaction in metrics.transactionMetrics {
            if let remoteAddress = transaction.remoteAddress,
               !remoteAddress.isEmpty,
               !LinkMetadataFetcher.isPublicIPAddress(remoteAddress) {
                // A blocked address outranks an earlier transient failure such as an HTTP 5xx.
                lock.withLock {
                    transfers[task.taskIdentifier]?.rejected = true
                    transfers[task.taskIdentifier]?.failedTransiently = false
                }
                return
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let shouldCancel: Bool = lock.withLock {
            guard let transfer = transfers[dataTask.taskIdentifier], !transfer.rejected, !transfer.finishedEarly else {
                return true
            }

            if transfer.stopAtEndHead {
                let remaining = transfer.maxBytes - transfer.data.count
                guard remaining > 0 else {
                    transfer.finishedEarly = true
                    return true
                }
                let acceptedChunk = chunk.count <= remaining ? chunk : chunk.prefix(remaining)
                transfer.data.append(acceptedChunk)
                let reachedLimit = transfer.data.count >= transfer.maxBytes
                let hitEndHead = !reachedLimit && transfer.endHeadScanner.consume(acceptedChunk)
                if hitEndHead || reachedLimit {
                    transfer.finishedEarly = true
                    return true
                }
                return false
            } else {
                if transfer.data.count + chunk.count > transfer.maxBytes {
                    transfer.rejected = true
                    transfer.data.removeAll(keepingCapacity: false)
                    return true
                }
                transfer.data.append(chunk)
                return false
            }
        }

        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskID = task.taskIdentifier
        let finished: (
            continuation: CheckedContinuation<LinkMetadataFetcher.DownloadOutcome, Never>?,
            outcome: LinkMetadataFetcher.DownloadOutcome,
            dnsHandle: DNSLookupHandle?
        ) = lock.withLock {
            redirectCounts.removeValue(forKey: taskID)
            recordCompletedTaskIDLocked(taskID)
            guard let transfer = transfers.removeValue(forKey: taskID) else {
                return (nil, .rejected, nil)
            }
            let continuation = transfer.continuation
            transfer.continuation = nil
            let dnsHandle = transfer.activeDNSHandle
            transfer.activeDNSHandle = nil

            let succeeded = !transfer.rejected
                && !transfer.data.isEmpty
                && (error == nil || transfer.finishedEarly)
            guard succeeded else {
                let isTransient = transfer.rejected
                    ? transfer.failedTransiently
                    : error.map(LinkMetadataFetcher.isTransientTransportError) ?? false
                return (continuation, isTransient ? .transientFailure : .rejected, dnsHandle)
            }
            let payload = LinkMetadataFetcher.DownloadedPayload(
                data: transfer.data,
                finalURL: transfer.finalURL,
                mimeType: transfer.mimeType,
                textEncodingName: transfer.textEncodingName
            )
            return (continuation, .success(payload), dnsHandle)
        }
        finished.dnsHandle?.cancel()
        finished.continuation?.resume(returning: finished.outcome)
    }

    private func isTransferActive(_ taskID: Int) -> Bool {
        lock.withLock {
            guard let transfer = transfers[taskID] else { return false }
            return !transfer.rejected
        }
    }

    private func storeActiveDNSHandle(_ handle: DNSLookupHandle?, for taskID: Int) {
        guard let handle, !handle.isCompleted else { return }
        let handlesToCancel: (previous: DNSLookupHandle?, cancelNew: Bool) = lock.withLock {
            guard !handle.isCompleted else { return (nil, false) }
            guard let transfer = transfers[taskID], !transfer.rejected else {
                return (nil, true)
            }
            let previous = transfer.activeDNSHandle
            transfer.activeDNSHandle = handle
            return (previous, false)
        }
        handlesToCancel.previous?.cancel()
        if handlesToCancel.cancelNew {
            handle.cancel()
        }
    }

    private func clearCompletedDNSHandle(for taskID: Int) {
        lock.withLock {
            if let transfer = transfers[taskID], transfer.activeDNSHandle?.isCompleted == true {
                transfer.activeDNSHandle = nil
            }
        }
    }

    private func recordCompletedTaskIDLocked(_ taskID: Int) {
        preCancelledTaskIDs.remove(taskID)
        if recentlyCompletedTaskIDs.insert(taskID).inserted {
            recentlyCompletedOrder.append(taskID)
            if recentlyCompletedOrder.count > Self.maxRecentlyCompletedTaskIDs {
                let oldest = recentlyCompletedOrder.removeFirst()
                recentlyCompletedTaskIDs.remove(oldest)
            }
        }
    }

    /// The first rejection decides whether the failure is transient; cancelling the task
    /// afterwards must not reclassify it.
    private func markRejected(taskIdentifier: Int, isTransient: Bool = false) {
        lock.withLock {
            if let transfer = transfers[taskIdentifier], !transfer.rejected {
                transfer.rejected = true
                transfer.failedTransiently = isTransient
            }
        }
    }

    struct EndHeadScanner: Sendable {
        private enum RawTag: Equatable, Sendable {
            case script
            case style
            case title

            var nameBytes: [UInt8] {
                switch self {
                case .script: Self.scriptBytes
                case .style: Self.styleBytes
                case .title: Self.titleBytes
                }
            }

            var closingBytes: [UInt8] {
                switch self {
                case .script: Self.closingScriptBytes
                case .style: Self.closingStyleBytes
                case .title: Self.closingTitleBytes
                }
            }

            var honorsSelfClosingSlash: Bool {
                self == .title
            }

            private static let scriptBytes = Array("script".utf8)
            private static let styleBytes = Array("style".utf8)
            private static let titleBytes = Array("title".utf8)
            private static let closingScriptBytes = Array("</script".utf8)
            private static let closingStyleBytes = Array("</style".utf8)
            private static let closingTitleBytes = Array("</title".utf8)
        }

        private enum OpenTagKind: Equatable, Sendable {
            case ordinary
            case raw(RawTag)
        }

        private enum TagAttrState: Equatable, Sendable {
            case beforeAttributeName
            case attributeName
            case afterAttributeName
            case beforeAttributeValue
            case doubleQuotedValue
            case singleQuotedValue
            case unquotedValue
        }

        private enum State: Equatable, Sendable {
            case normal
            case tagStart
            case commentOpen(matched: Int)
            case inComment(dashes: Int)
            case endHeadName(matched: Int)
            case endHeadAfterName
            case rawTagStartS
            case rawTagName(tag: RawTag, matched: Int)
            case rawTagAfterName(tag: RawTag)
            case inTagName
            case inOpenTag(kind: OpenTagKind, attr: TagAttrState, sawTrailingSlash: Bool)
            case inRawBody(tag: RawTag, matched: Int)
            case inRawBodyClosingAfterName(tag: RawTag)
            case found
        }

        private static let endHeadNameBytes = Array("head".utf8)

        private var state: State = .normal
        private(set) var bytesScanned: Int = 0

        var isFound: Bool {
            state == .found
        }

        @discardableResult
        mutating func consume(_ data: Data) -> Bool {
            if state == .found {
                return true
            }
            guard !data.isEmpty else {
                return false
            }
            return data.withUnsafeBytes { raw in
                guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else {
                    return false
                }
                let count = raw.count
                var index = 0
                while index < count {
                    let byte = bytes[index]
                    index += 1

                    switch state {
                    case .normal:
                        if byte == UInt8(ascii: "<") {
                            state = .tagStart
                        }

                    case .tagStart:
                        switch byte {
                        case UInt8(ascii: "!"):
                            state = .commentOpen(matched: 1)
                        case UInt8(ascii: "/"):
                            state = .endHeadName(matched: 0)
                        case UInt8(ascii: "s"), UInt8(ascii: "S"):
                            state = .rawTagStartS
                        case UInt8(ascii: "t"), UInt8(ascii: "T"):
                            state = .rawTagName(tag: .title, matched: 1)
                        case UInt8(ascii: "<"):
                            state = .tagStart
                        default:
                            state = Self.isASCIIAlpha(byte) ? .inTagName : .normal
                        }

                    case let .commentOpen(matched):
                        if byte == UInt8(ascii: "-") {
                            state = matched == 1 ? .commentOpen(matched: 2) : .inComment(dashes: 0)
                        } else if byte == UInt8(ascii: "<") {
                            state = .tagStart
                        } else {
                            state = .normal
                        }

                    case let .inComment(dashes):
                        if byte == UInt8(ascii: "-") {
                            if dashes < 2 {
                                state = .inComment(dashes: dashes + 1)
                            }
                        } else if byte == UInt8(ascii: ">"), dashes == 2 {
                            state = .normal
                        } else if dashes != 0 {
                            state = .inComment(dashes: 0)
                        }

                    case let .endHeadName(matched):
                        if Self.asciiLowercased(byte) == Self.endHeadNameBytes[matched] {
                            state = matched == 3 ? .endHeadAfterName : .endHeadName(matched: matched + 1)
                        } else if byte == UInt8(ascii: "<") {
                            state = .tagStart
                        } else {
                            state = .normal
                        }

                    case .endHeadAfterName:
                        if byte == UInt8(ascii: ">") {
                            state = .found
                            bytesScanned += index
                            return true
                        } else if Self.isASCIIWhitespace(byte) {
                            break
                        } else if byte == UInt8(ascii: "<") {
                            state = .tagStart
                        } else {
                            state = .normal
                        }

                    case .rawTagStartS:
                        switch Self.asciiLowercased(byte) {
                        case UInt8(ascii: "c"):
                            state = .rawTagName(tag: .script, matched: 2)
                        case UInt8(ascii: "t"):
                            state = .rawTagName(tag: .style, matched: 2)
                        case UInt8(ascii: ">"):
                            state = .normal
                        case UInt8(ascii: "/"):
                            state = .inOpenTag(kind: .ordinary, attr: .beforeAttributeName, sawTrailingSlash: true)
                        default:
                            if Self.isASCIIWhitespace(byte) {
                                state = .inOpenTag(kind: .ordinary, attr: .beforeAttributeName, sawTrailingSlash: false)
                            } else {
                                state = .inTagName
                            }
                        }

                    case let .rawTagName(tag, matched):
                        let nameBytes = tag.nameBytes
                        if Self.asciiLowercased(byte) == nameBytes[matched] {
                            let next = matched + 1
                            state = next == nameBytes.count
                                ? .rawTagAfterName(tag: tag)
                                : .rawTagName(tag: tag, matched: next)
                        } else if byte == UInt8(ascii: ">") {
                            state = .normal
                        } else if byte == UInt8(ascii: "/") {
                            state = .inOpenTag(kind: .ordinary, attr: .beforeAttributeName, sawTrailingSlash: true)
                        } else if Self.isASCIIWhitespace(byte) {
                            state = .inOpenTag(kind: .ordinary, attr: .beforeAttributeName, sawTrailingSlash: false)
                        } else {
                            state = .inTagName
                        }

                    case let .rawTagAfterName(tag):
                        if byte == UInt8(ascii: ">") {
                            state = .inRawBody(tag: tag, matched: 0)
                        } else if byte == UInt8(ascii: "/") {
                            state = .inOpenTag(kind: .raw(tag), attr: .beforeAttributeName, sawTrailingSlash: true)
                        } else if Self.isASCIIWhitespace(byte) {
                            state = .inOpenTag(kind: .raw(tag), attr: .beforeAttributeName, sawTrailingSlash: false)
                        } else {
                            state = .inTagName
                        }

                    case .inTagName:
                        if byte == UInt8(ascii: ">") {
                            state = .normal
                        } else if byte == UInt8(ascii: "/") {
                            state = .inOpenTag(kind: .ordinary, attr: .beforeAttributeName, sawTrailingSlash: true)
                        } else if Self.isASCIIWhitespace(byte) {
                            state = .inOpenTag(kind: .ordinary, attr: .beforeAttributeName, sawTrailingSlash: false)
                        }

                    case let .inOpenTag(kind, attr, sawTrailingSlash):
                        switch attr {
                        case .beforeAttributeName:
                            if byte == UInt8(ascii: ">") {
                                state = Self.stateAfterOpenTagClose(kind: kind, isSelfClosing: sawTrailingSlash)
                            } else if byte == UInt8(ascii: "/") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeName, sawTrailingSlash: true)
                            } else if !Self.isASCIIWhitespace(byte) {
                                state = .inOpenTag(kind: kind, attr: .attributeName, sawTrailingSlash: false)
                            }

                        case .attributeName:
                            if byte == UInt8(ascii: ">") {
                                state = Self.stateAfterOpenTagClose(kind: kind, isSelfClosing: false)
                            } else if byte == UInt8(ascii: "=") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeValue, sawTrailingSlash: false)
                            } else if byte == UInt8(ascii: "/") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeName, sawTrailingSlash: true)
                            } else if Self.isASCIIWhitespace(byte) {
                                state = .inOpenTag(kind: kind, attr: .afterAttributeName, sawTrailingSlash: false)
                            }

                        case .afterAttributeName:
                            if byte == UInt8(ascii: ">") {
                                state = Self.stateAfterOpenTagClose(kind: kind, isSelfClosing: false)
                            } else if byte == UInt8(ascii: "=") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeValue, sawTrailingSlash: false)
                            } else if byte == UInt8(ascii: "/") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeName, sawTrailingSlash: true)
                            } else if !Self.isASCIIWhitespace(byte) {
                                state = .inOpenTag(kind: kind, attr: .attributeName, sawTrailingSlash: false)
                            }

                        case .beforeAttributeValue:
                            if byte == UInt8(ascii: ">") {
                                state = Self.stateAfterOpenTagClose(kind: kind, isSelfClosing: false)
                            } else if byte == UInt8(ascii: "\"") {
                                state = .inOpenTag(kind: kind, attr: .doubleQuotedValue, sawTrailingSlash: false)
                            } else if byte == UInt8(ascii: "'") {
                                state = .inOpenTag(kind: kind, attr: .singleQuotedValue, sawTrailingSlash: false)
                            } else if !Self.isASCIIWhitespace(byte) {
                                state = .inOpenTag(kind: kind, attr: .unquotedValue, sawTrailingSlash: false)
                            }

                        case .doubleQuotedValue:
                            if byte == UInt8(ascii: "\"") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeName, sawTrailingSlash: false)
                            }

                        case .singleQuotedValue:
                            if byte == UInt8(ascii: "'") {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeName, sawTrailingSlash: false)
                            }

                        case .unquotedValue:
                            if byte == UInt8(ascii: ">") {
                                state = Self.stateAfterOpenTagClose(kind: kind, isSelfClosing: false)
                            } else if Self.isASCIIWhitespace(byte) {
                                state = .inOpenTag(kind: kind, attr: .beforeAttributeName, sawTrailingSlash: false)
                            }
                        }

                    case let .inRawBody(tag, matched):
                        let closingBytes = tag.closingBytes
                        if matched == 0 {
                            if byte == UInt8(ascii: "<") {
                                state = .inRawBody(tag: tag, matched: 1)
                            }
                        } else if Self.asciiLowercased(byte) == closingBytes[matched] {
                            let next = matched + 1
                            state = next == closingBytes.count
                                ? .inRawBodyClosingAfterName(tag: tag)
                                : .inRawBody(tag: tag, matched: next)
                        } else if byte == UInt8(ascii: "<") {
                            state = .inRawBody(tag: tag, matched: 1)
                        } else {
                            state = .inRawBody(tag: tag, matched: 0)
                        }

                    case let .inRawBodyClosingAfterName(tag):
                        if byte == UInt8(ascii: ">") {
                            state = .normal
                        } else if Self.isASCIIWhitespace(byte) {
                            break
                        } else if byte == UInt8(ascii: "<") {
                            state = .inRawBody(tag: tag, matched: 1)
                        } else {
                            state = .inRawBody(tag: tag, matched: 0)
                        }

                    case .found:
                        bytesScanned += index
                        return true
                    }
                }
                bytesScanned += index
                return false
            }
        }

        @inline(__always)
        private static func stateAfterOpenTagClose(
            kind: OpenTagKind,
            isSelfClosing: Bool
        ) -> State {
            switch kind {
            case .ordinary:
                return .normal
            case let .raw(tag):
                if isSelfClosing && tag.honorsSelfClosingSlash {
                    return .normal
                }
                return .inRawBody(tag: tag, matched: 0)
            }
        }

        @inline(__always)
        private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
            (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")) ? (byte + 32) : byte
        }

        @inline(__always)
        private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
            (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
        }

        @inline(__always)
        private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
        }
    }
}
