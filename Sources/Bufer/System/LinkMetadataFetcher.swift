import BuferCore
import CoreGraphics
import Darwin
import Foundation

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
        delegateQueue.maxConcurrentOperationCount = 4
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

        async let previewImageTask: Data? = {
            guard !Task.isCancelled,
                  let imageURL = targetPreviewImageURL,
                  await self.dnsResolver.isSafePublicURLAsync(imageURL) else {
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
            for candidate in targetFaviconURLs.prefix(5) {
                guard !Task.isCancelled else { break }
                guard await self.dnsResolver.isSafePublicURLAsync(candidate) else {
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
            pageTitle: resolvedTitle,
            previewImageData: previewImage,
            faviconData: favicon
        )
        return result.isEmpty ? nil : result
    }

    private func fetchParsedHTML(from url: URL) async -> (parsed: ParsedLinkHTML, finalURL: URL)? {
        guard let htmlPayload = await fetchBoundedData(
            from: url,
            maxBytes: BuferConstants.maxLinkHTMLBytes,
            accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1",
            stopAtEndHead: true
        ) else {
            return nil
        }
        guard Self.isHTMLMIMEType(htmlPayload.mimeType),
              let htmlString = Self.decodeHTMLString(
                from: htmlPayload.data,
                encodingName: htmlPayload.textEncodingName
              ) else {
            return nil
        }
        let parsed = Self.parseHTMLMetadata(htmlString, baseURL: htmlPayload.finalURL)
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
        let resolved = resolveHostAddresses(host)
        guard !resolved.isEmpty else {
            return false
        }
        return resolved.allSatisfy { isPublicIPAddress($0) }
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

    fileprivate static func isIPAddressLiteral(_ host: String) -> Bool {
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
        // Documentation 2001:db8::/32
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 {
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

    private func fetchBoundedData(
        from url: URL,
        maxBytes: Int,
        accept: String,
        stopAtEndHead: Bool = false
    ) async -> DownloadedPayload? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")

        guard !Task.isCancelled else {
            return nil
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

    // MARK: - HTML parsing

    private static let charsetPrescanBytes = 8_192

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
                let trimmed = Self.collapseWhitespace(candidate)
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

    private static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var pendingSpace = false
        for char in text {
            if char.isWhitespace {
                if !result.isEmpty {
                    pendingSpace = true
                }
            } else {
                if pendingSpace {
                    result.append(" ")
                    pendingSpace = false
                }
                result.append(char)
            }
        }
        return result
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
              let targetImage = BuferImageCodec.scaleToSRGB(
                cgImage,
                maxDimension: maxDimension,
                redrawIfWithinBounds: false
              ),
              let pngData = BuferImageCodec.encodePNG(targetImage) else {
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

    func isSafePublicURLAsync(_ url: URL) async -> Bool {
        guard !Task.isCancelled,
              LinkMetadataFetcher.isSyntacticallySafePublicURL(url),
              let host = LinkMetadataFetcher.normalizedHost(from: url) else {
            return false
        }
        if LinkMetadataFetcher.isIPAddressLiteral(host) {
            return LinkMetadataFetcher.isPublicIPAddress(host)
        }
        let resolved = await resolveHostAddressesBounded(host)
        guard !resolved.isEmpty else {
            return false
        }
        return resolved.allSatisfy { LinkMetadataFetcher.isPublicIPAddress($0) }
    }

    @discardableResult
    func resolveSafePublicURLWithCallback(
        _ url: URL,
        completion: @escaping @Sendable (Bool) -> Void
    ) -> DNSLookupHandle? {
        guard LinkMetadataFetcher.isSyntacticallySafePublicURL(url),
              let host = LinkMetadataFetcher.normalizedHost(from: url) else {
            completion(false)
            return nil
        }
        if LinkMetadataFetcher.isIPAddressLiteral(host) {
            completion(LinkMetadataFetcher.isPublicIPAddress(host))
            return nil
        }
        if let cached = cachedPublicAddresses(for: host) {
            completion(!cached.isEmpty && cached.allSatisfy { LinkMetadataFetcher.isPublicIPAddress($0) })
            return nil
        }
        return resolveHostAddressesWithTimeout(host) { resolved in
            completion(!resolved.isEmpty && resolved.allSatisfy { LinkMetadataFetcher.isPublicIPAddress($0) })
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
        let isPublic = !addresses.isEmpty && addresses.allSatisfy { LinkMetadataFetcher.isPublicIPAddress($0) }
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
    private struct ActiveTransfer {
        let originalURL: URL
        let maxBytes: Int
        let stopAtEndHead: Bool
        var finalURL: URL
        var mimeType: String?
        var textEncodingName: String?
        var data: Data
        var finishedEarly: Bool
        var rejected: Bool
        var continuation: CheckedContinuation<LinkMetadataFetcher.DownloadedPayload?, Never>?
        var activeDNSHandle: DNSLookupHandle?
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
        continuation: CheckedContinuation<LinkMetadataFetcher.DownloadedPayload?, Never>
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
                finalURL: originalURL,
                mimeType: nil,
                textEncodingName: nil,
                data: Data(),
                finishedEarly: false,
                rejected: false,
                continuation: continuation,
                activeDNSHandle: nil
            )
            return false
        }
        if alreadyCancelled {
            continuation.resume(returning: nil)
            return false
        }
        return true
    }

    func cancel(task: URLSessionDataTask) {
        let taskID = task.taskIdentifier
        let taskState = task.state
        let action: (
            shouldCancelTask: Bool,
            continuation: CheckedContinuation<LinkMetadataFetcher.DownloadedPayload?, Never>?,
            dnsHandle: DNSLookupHandle?
        ) = lock.withLock {
            if var transfer = transfers[taskID] {
                transfer.rejected = true
                let continuation = transfer.continuation
                transfer.continuation = nil
                let dnsHandle = transfer.activeDNSHandle
                transfer.activeDNSHandle = nil
                transfers[taskID] = transfer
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
        action.continuation?.resume(returning: nil)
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
        let handle = dnsResolver.resolveSafePublicURLWithCallback(destination) { [weak self] isSafe in
            self?.clearCompletedDNSHandle(for: taskID)
            guard let self, isSafe else {
                self?.markRejected(taskIdentifier: taskID)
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
            markRejected(taskIdentifier: dataTask.taskIdentifier)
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

        let handle = dnsResolver.resolveSafePublicURLWithCallback(finalURL) { [weak self] isSafe in
            self?.clearCompletedDNSHandle(for: taskID)
            guard let self, isSafe else {
                self?.markRejected(taskIdentifier: taskID)
                completionBox.value(.cancel)
                return
            }

            let shouldCancel: Bool = self.lock.withLock {
                guard var transfer = self.transfers[taskID], !transfer.rejected else {
                    return true
                }
                if transfer.stopAtEndHead {
                    if !LinkMetadataFetcher.isHTMLMIMEType(mimeType) {
                        transfer.rejected = true
                        self.transfers[taskID] = transfer
                        return true
                    }
                } else {
                    if !LinkMetadataFetcher.isAllowedImageMIMEType(mimeType) {
                        transfer.rejected = true
                        self.transfers[taskID] = transfer
                        return true
                    }
                    if expectedContentLength > 0,
                       expectedContentLength > Int64(transfer.maxBytes) {
                        transfer.rejected = true
                        self.transfers[taskID] = transfer
                        return true
                    }
                }
                transfer.finalURL = finalURL
                transfer.mimeType = mimeType
                transfer.textEncodingName = textEncodingName
                self.transfers[taskID] = transfer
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
                markRejected(taskIdentifier: task.taskIdentifier)
                return
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let shouldCancel: Bool = lock.withLock {
            guard var transfer = transfers[dataTask.taskIdentifier], !transfer.rejected, !transfer.finishedEarly else {
                return true
            }

            if transfer.stopAtEndHead {
                let remaining = transfer.maxBytes - transfer.data.count
                guard remaining > 0 else {
                    transfer.finishedEarly = true
                    transfers[dataTask.taskIdentifier] = transfer
                    return true
                }
                let scanStart = max(0, transfer.data.count - 8)
                if chunk.count <= remaining {
                    transfer.data.append(chunk)
                } else {
                    transfer.data.append(chunk.prefix(remaining))
                }
                let hasCandidateEndHead = Self.containsEndHeadMarker(in: transfer.data, from: scanStart)
                let hitEndHead = hasCandidateEndHead && Self.containsClosingHeadOutsideRawBlocks(in: transfer.data)
                if hitEndHead || transfer.data.count >= transfer.maxBytes {
                    transfer.finishedEarly = true
                    transfers[dataTask.taskIdentifier] = transfer
                    return true
                }
                transfers[dataTask.taskIdentifier] = transfer
                return false
            } else {
                if transfer.data.count + chunk.count > transfer.maxBytes {
                    transfer.rejected = true
                    transfer.data.removeAll(keepingCapacity: false)
                    transfers[dataTask.taskIdentifier] = transfer
                    return true
                }
                transfer.data.append(chunk)
                transfers[dataTask.taskIdentifier] = transfer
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
            continuation: CheckedContinuation<LinkMetadataFetcher.DownloadedPayload?, Never>?,
            payload: LinkMetadataFetcher.DownloadedPayload?,
            dnsHandle: DNSLookupHandle?
        ) = lock.withLock {
            redirectCounts.removeValue(forKey: taskID)
            recordCompletedTaskIDLocked(taskID)
            guard var transfer = transfers.removeValue(forKey: taskID) else {
                return (nil, nil, nil)
            }
            let continuation = transfer.continuation
            transfer.continuation = nil
            let dnsHandle = transfer.activeDNSHandle
            transfer.activeDNSHandle = nil

            let succeeded = !transfer.rejected
                && !transfer.data.isEmpty
                && (error == nil || transfer.finishedEarly)
            guard succeeded else {
                return (continuation, nil, dnsHandle)
            }
            let payload = LinkMetadataFetcher.DownloadedPayload(
                data: transfer.data,
                finalURL: transfer.finalURL,
                mimeType: transfer.mimeType,
                textEncodingName: transfer.textEncodingName
            )
            return (continuation, payload, dnsHandle)
        }
        finished.dnsHandle?.cancel()
        finished.continuation?.resume(returning: finished.payload)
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
            guard var transfer = transfers[taskID], !transfer.rejected else {
                return (nil, true)
            }
            let previous = transfer.activeDNSHandle
            transfer.activeDNSHandle = handle
            transfers[taskID] = transfer
            return (previous, false)
        }
        handlesToCancel.previous?.cancel()
        if handlesToCancel.cancelNew {
            handle.cancel()
        }
    }

    private func clearCompletedDNSHandle(for taskID: Int) {
        lock.withLock {
            if var transfer = transfers[taskID], transfer.activeDNSHandle?.isCompleted == true {
                transfer.activeDNSHandle = nil
                transfers[taskID] = transfer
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

    private func markRejected(taskIdentifier: Int) {
        lock.withLock {
            if var transfer = transfers[taskIdentifier] {
                transfer.rejected = true
                transfers[taskIdentifier] = transfer
            }
        }
    }

    private static let endHeadPrefixASCIIBytes = Array("</head".utf8)
    private static let scriptTagASCIIBytes = Array("script".utf8)
    private static let styleTagASCIIBytes = Array("style".utf8)

    private static func containsEndHeadMarker(in data: Data, from startOffset: Int) -> Bool {
        let target = Self.endHeadPrefixASCIIBytes
        let count = data.count
        guard count >= target.count else { return false }
        let start = max(0, min(startOffset, count - target.count))
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            let limit = count - target.count
            var i = start
            while i <= limit {
                if bytes[i] == UInt8(ascii: "<") && bytes[i + 1] == UInt8(ascii: "/") {
                    if matchesASCIILowercase(target, in: bytes, at: i, count: count) {
                        return true
                    }
                }
                i += 1
            }
            return false
        }
    }

    private static func containsClosingHeadOutsideRawBlocks(in data: Data) -> Bool {
        let count = data.count
        guard count >= 7 else { return false }
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            var i = 0
            while i < count {
                guard bytes[i] == UInt8(ascii: "<") else {
                    i += 1
                    continue
                }
                // HTML comment <!-- ... -->
                if i + 3 < count,
                   bytes[i + 1] == UInt8(ascii: "!"),
                   bytes[i + 2] == UInt8(ascii: "-"),
                   bytes[i + 3] == UInt8(ascii: "-") {
                    i += 4
                    var closed = false
                    while i + 2 < count {
                        if bytes[i] == UInt8(ascii: "-"),
                           bytes[i + 1] == UInt8(ascii: "-"),
                           bytes[i + 2] == UInt8(ascii: ">") {
                            i += 3
                            closed = true
                            break
                        }
                        i += 1
                    }
                    if !closed { return false }
                    continue
                }

                // Closing </head ... >
                if i + 6 < count,
                   matchesASCIILowercase(endHeadPrefixASCIIBytes, in: bytes, at: i, count: count) {
                    var cursor = i + endHeadPrefixASCIIBytes.count
                    while cursor < count && isASCIIWhitespace(bytes[cursor]) {
                        cursor += 1
                    }
                    if cursor < count && bytes[cursor] == UInt8(ascii: ">") {
                        return true
                    }
                }

                // Raw text blocks: <script>...</script>, <style>...</style>
                if let rawTag = matchedRawTagASCII(in: bytes, at: i, count: count) {
                    guard let openEnd = findTagEndASCII(in: bytes, from: i + 1 + rawTag.count, count: count) else {
                        return false
                    }
                    guard let closeEnd = findClosingTagEndASCII(rawTag, in: bytes, from: openEnd + 1, count: count) else {
                        return false
                    }
                    i = closeEnd + 1
                    continue
                }

                i += 1
            }
            return false
        }
    }

    private static func matchedRawTagASCII(
        in bytes: UnsafePointer<UInt8>,
        at ltIndex: Int,
        count: Int
    ) -> [UInt8]? {
        let nameStart = ltIndex + 1
        for tag in [scriptTagASCIIBytes, styleTagASCIIBytes] {
            guard matchesASCIILowercase(tag, in: bytes, at: nameStart, count: count) else {
                continue
            }
            let afterName = nameStart + tag.count
            if afterName >= count {
                return tag
            }
            let next = bytes[afterName]
            if isASCIIWhitespace(next) || next == UInt8(ascii: ">") || next == UInt8(ascii: "/") {
                return tag
            }
        }
        return nil
    }

    private static func findTagEndASCII(
        in bytes: UnsafePointer<UInt8>,
        from start: Int,
        count: Int
    ) -> Int? {
        var i = start
        var quote: UInt8 = 0
        while i < count {
            let b = bytes[i]
            if quote != 0 {
                if b == quote { quote = 0 }
            } else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") {
                quote = b
            } else if b == UInt8(ascii: ">") {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func findClosingTagEndASCII(
        _ tag: [UInt8],
        in bytes: UnsafePointer<UInt8>,
        from start: Int,
        count: Int
    ) -> Int? {
        let minLen = 2 + tag.count + 1
        guard start + minLen <= count else { return nil }
        var i = start
        let limit = count - minLen
        while i <= limit {
            if bytes[i] == UInt8(ascii: "<"),
               bytes[i + 1] == UInt8(ascii: "/"),
               matchesASCIILowercase(tag, in: bytes, at: i + 2, count: count) {
                var cursor = i + 2 + tag.count
                while cursor < count && isASCIIWhitespace(bytes[cursor]) {
                    cursor += 1
                }
                if cursor < count && bytes[cursor] == UInt8(ascii: ">") {
                    return cursor
                }
            }
            i += 1
        }
        return nil
    }

    private static func matchesASCIILowercase(
        _ target: [UInt8],
        in bytes: UnsafePointer<UInt8>,
        at offset: Int,
        count: Int
    ) -> Bool {
        guard offset + target.count <= count else { return false }
        for j in 0..<target.count {
            let byte = bytes[offset + j]
            let lowered = (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")) ? (byte + 32) : byte
            if lowered != target[j] {
                return false
            }
        }
        return true
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }
}
