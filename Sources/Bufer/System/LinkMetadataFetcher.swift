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

final class LinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private static let maxPreviewDimension = 960
    private static let maxFaviconDimension = 64
    private static let maxSourceImageDimension = 16_384
    private static let maxSourceImagePixels = 64_000_000
    private static let dnsLookupTimeoutSeconds: TimeInterval = 8
    private static let dnsResolutionQueue = DispatchQueue(
        label: "dev.gotacat.Bufer.link-metadata.dns",
        qos: .utility,
        attributes: .concurrent
    )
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
              await Self.isSafePublicURLAsync(url, resolveHostAddresses: resolveHostAddresses) else {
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
                      await Self.isSafePublicURLAsync(fallbackURL, resolveHostAddresses: resolveHostAddresses) else {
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
                  await Self.isSafePublicURLAsync(imageURL, resolveHostAddresses: self.resolveHostAddresses) else {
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
                guard await Self.isSafePublicURLAsync(candidate, resolveHostAddresses: self.resolveHostAddresses) else {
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

    /// Resolves DNS on a dedicated queue off Swift's cooperative pool with a bounded timeout.
    fileprivate static func isSafePublicURLAsync(
        _ url: URL,
        resolveHostAddresses: @escaping @Sendable (String) -> [String]
    ) async -> Bool {
        guard isSyntacticallySafePublicURL(url),
              let host = normalizedHost(from: url) else {
            return false
        }
        if isIPAddressLiteral(host) {
            return isPublicIPAddress(host)
        }
        let resolved = await resolveHostAddressesBounded(host, using: resolveHostAddresses)
        guard !resolved.isEmpty else {
            return false
        }
        return resolved.allSatisfy { isPublicIPAddress($0) }
    }

    fileprivate static func resolveSafePublicURLWithCallback(
        _ url: URL,
        resolveHostAddresses: @escaping @Sendable (String) -> [String],
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard isSyntacticallySafePublicURL(url),
              let host = normalizedHost(from: url) else {
            completion(false)
            return
        }
        if isIPAddressLiteral(host) {
            completion(isPublicIPAddress(host))
            return
        }
        resolveHostAddressesWithTimeout(host, using: resolveHostAddresses) { resolved in
            completion(!resolved.isEmpty && resolved.allSatisfy { isPublicIPAddress($0) })
        }
    }

    private static func resolveHostAddressesBounded(
        _ host: String,
        using resolver: @escaping @Sendable (String) -> [String]
    ) async -> [String] {
        await withCheckedContinuation { continuation in
            resolveHostAddressesWithTimeout(host, using: resolver) { addresses in
                continuation.resume(returning: addresses)
            }
        }
    }

    private static func resolveHostAddressesWithTimeout(
        _ host: String,
        using resolver: @escaping @Sendable (String) -> [String],
        completion: @escaping @Sendable ([String]) -> Void
    ) {
        final class OnceBox: @unchecked Sendable {
            private let lock = NSLock()
            private var completed = false
            func finish(_ block: () -> Void) {
                let shouldRun = lock.withLock { () -> Bool in
                    guard !completed else { return false }
                    completed = true
                    return true
                }
                if shouldRun {
                    block()
                }
            }
        }
        let gate = OnceBox()
        dnsResolutionQueue.asyncAfter(deadline: .now() + dnsLookupTimeoutSeconds) {
            gate.finish { completion([]) }
        }
        dnsResolutionQueue.async {
            let addresses = resolver(host)
            gate.finish { completion(addresses) }
        }
    }

    private static func normalizedHost(from url: URL) -> String? {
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

    fileprivate struct DownloadedPayload: Sendable {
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
        let bounded: String
        if html.utf8.count > BuferConstants.maxLinkHTMLBytes {
            bounded = String(html.prefix(BuferConstants.maxLinkHTMLBytes))
        } else {
            bounded = html
        }
        let rawHead: String
        if let endHead = bounded.range(of: "</head>", options: .caseInsensitive) {
            rawHead = String(bounded[..<endHead.upperBound])
        } else {
            rawHead = bounded
        }
        return stripNonMetadataBlocks(from: rawHead)
    }

    private static func stripNonMetadataBlocks(from html: String) -> String {
        let withoutScripts = stripRawElement("script", from: html)
        let withoutStyles = stripRawElement("style", from: withoutScripts)
        return stripHTMLComments(from: withoutStyles)
    }

    private static func stripRawElement(_ tagName: String, from html: String) -> String {
        let openToken = "<\(tagName)"
        let closeToken = "</\(tagName)"
        var result = ""
        result.reserveCapacity(html.count)
        var cursor = html.startIndex

        while cursor < html.endIndex {
            guard let openRange = html.range(
                of: openToken,
                options: .caseInsensitive,
                range: cursor..<html.endIndex
            ) else {
                result.append(contentsOf: html[cursor...])
                break
            }

            let afterName = openRange.upperBound
            if afterName < html.endIndex {
                let nextChar = html[afterName]
                if !(nextChar.isWhitespace || nextChar == ">" || nextChar == "/") {
                    result.append(contentsOf: html[cursor..<afterName])
                    cursor = afterName
                    continue
                }
            }

            result.append(contentsOf: html[cursor..<openRange.lowerBound])

            guard let openEnd = findTagEnd(in: html, from: afterName) else {
                break
            }
            let bodyStart = html.index(after: openEnd)
            guard let closeStart = html.range(
                of: closeToken,
                options: .caseInsensitive,
                range: bodyStart..<html.endIndex
            ), let closeEnd = html[closeStart.upperBound...].firstIndex(of: ">") else {
                break
            }
            cursor = html.index(after: closeEnd)
        }
        return result
    }

    private static func stripHTMLComments(from html: String) -> String {
        var result = ""
        result.reserveCapacity(html.count)
        var cursor = html.startIndex

        while cursor < html.endIndex {
            guard let start = html.range(of: "<!--", range: cursor..<html.endIndex) else {
                result.append(contentsOf: html[cursor...])
                break
            }
            result.append(contentsOf: html[cursor..<start.lowerBound])
            guard let end = html.range(of: "-->", range: start.upperBound..<html.endIndex) else {
                break
            }
            cursor = end.upperBound
        }
        return result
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
        guard !data.isEmpty, data.count <= maxBytes, maxDimension > 0 else {
            return nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
           let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int {
            guard rawWidth > 0,
                  rawHeight > 0,
                  rawWidth <= maxSourceImageDimension,
                  rawHeight <= maxSourceImageDimension,
                  Int64(rawWidth) * Int64(rawHeight) <= Int64(maxSourceImagePixels) else {
                return nil
            }
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0,
              height > 0,
              width <= maxSourceImageDimension,
              height <= maxSourceImageDimension,
              Int64(width) * Int64(height) <= Int64(maxSourceImagePixels) else {
            return nil
        }

        guard let targetImage = BuferImageCodec.scaleToSRGB(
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

private final class SafeRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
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
    }

    private let resolveHostAddresses: @Sendable (String) -> [String]
    private let lock = NSLock()
    private var redirectCounts: [Int: Int] = [:]
    private var transfers: [Int: ActiveTransfer] = [:]
    private var preCancelledTaskIDs: Set<Int> = []

    init(resolveHostAddresses: @escaping @Sendable (String) -> [String]) {
        self.resolveHostAddresses = resolveHostAddresses
    }

    func register(
        task: URLSessionDataTask,
        originalURL: URL,
        maxBytes: Int,
        stopAtEndHead: Bool,
        continuation: CheckedContinuation<LinkMetadataFetcher.DownloadedPayload?, Never>
    ) -> Bool {
        let alreadyCancelled: Bool = lock.withLock {
            if preCancelledTaskIDs.remove(task.taskIdentifier) != nil {
                return true
            }
            transfers[task.taskIdentifier] = ActiveTransfer(
                originalURL: originalURL,
                maxBytes: maxBytes,
                stopAtEndHead: stopAtEndHead,
                finalURL: originalURL,
                mimeType: nil,
                textEncodingName: nil,
                data: Data(),
                finishedEarly: false,
                rejected: false,
                continuation: continuation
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
        let shouldCancelTask: Bool = lock.withLock {
            if var transfer = transfers[task.taskIdentifier] {
                transfer.rejected = true
                transfers[task.taskIdentifier] = transfer
                return true
            }
            preCancelledTaskIDs.insert(task.taskIdentifier)
            return false
        }
        if shouldCancelTask {
            task.cancel()
        }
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
        LinkMetadataFetcher.resolveSafePublicURLWithCallback(
            destination,
            resolveHostAddresses: resolveHostAddresses
        ) { [weak self] isSafe in
            guard let self, isSafe else {
                self?.markRejected(taskIdentifier: taskID)
                completionBox.value(nil)
                return
            }
            let isStillActive: Bool = self.lock.withLock {
                guard let transfer = self.transfers[taskID] else {
                    return false
                }
                return !transfer.rejected
            }
            guard isStillActive else {
                completionBox.value(nil)
                return
            }
            var sanitized = request
            sanitized.httpShouldHandleCookies = false
            completionBox.value(sanitized)
        }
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

        let finalURL = httpResponse.url ?? lock.withLock { transfers[dataTask.taskIdentifier]?.originalURL }
        guard let finalURL else {
            markRejected(taskIdentifier: dataTask.taskIdentifier)
            completionHandler(.cancel)
            return
        }

        let taskID = dataTask.taskIdentifier
        let mimeType = httpResponse.mimeType
        let textEncodingName = httpResponse.textEncodingName
        let expectedContentLength = httpResponse.expectedContentLength
        let completionBox = UncheckedSendableBox(value: completionHandler)

        LinkMetadataFetcher.resolveSafePublicURLWithCallback(
            finalURL,
            resolveHostAddresses: resolveHostAddresses
        ) { [weak self] isSafe in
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
                let hitEndHead = Self.containsEndHeadMarker(in: transfer.data, from: scanStart)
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
        let finished: (CheckedContinuation<LinkMetadataFetcher.DownloadedPayload?, Never>?, LinkMetadataFetcher.DownloadedPayload?) = lock.withLock {
            redirectCounts.removeValue(forKey: task.taskIdentifier)
            guard var transfer = transfers.removeValue(forKey: task.taskIdentifier) else {
                return (nil, nil)
            }
            let continuation = transfer.continuation
            transfer.continuation = nil

            let succeeded = !transfer.rejected
                && !transfer.data.isEmpty
                && (error == nil || transfer.finishedEarly)
            guard succeeded else {
                return (continuation, nil)
            }
            let payload = LinkMetadataFetcher.DownloadedPayload(
                data: transfer.data,
                finalURL: transfer.finalURL,
                mimeType: transfer.mimeType,
                textEncodingName: transfer.textEncodingName
            )
            return (continuation, payload)
        }
        finished.0?.resume(returning: finished.1)
    }

    private func markRejected(taskIdentifier: Int) {
        lock.withLock {
            if var transfer = transfers[taskIdentifier] {
                transfer.rejected = true
                transfers[taskIdentifier] = transfer
            }
        }
    }

    private static let endHeadASCIIBytes = Array("</head>".utf8)

    private static func containsEndHeadMarker(in data: Data, from startOffset: Int) -> Bool {
        let target = Self.endHeadASCIIBytes
        let count = data.count
        guard count >= target.count else { return false }
        let start = max(0, min(startOffset, count - target.count))
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            let limit = count - target.count
            var i = start
            while i <= limit {
                if bytes[i] == UInt8(ascii: "<") && bytes[i + 1] == UInt8(ascii: "/") {
                    var matched = true
                    for j in 2..<target.count {
                        let byte = bytes[i + j]
                        let lowered = (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")) ? (byte + 32) : byte
                        if lowered != target[j] {
                            matched = false
                            break
                        }
                    }
                    if matched {
                        return true
                    }
                }
                i += 1
            }
            return false
        }
    }
}
