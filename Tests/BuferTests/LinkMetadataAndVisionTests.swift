import AppKit
import BuferCore
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Bufer

final class LinkMetadataAndVisionTests: TemporaryDirectoryTestCase {
    // MARK: - LinkMetadataFetcher SSRF & privacy guards

    func testLinkMetadataSafetyAcceptsPublicURLsAndRejectsPrivateAndSensitiveOnes() throws {
        let publicResolver: @Sendable (String) -> [String] = { _ in ["93.184.216.34"] }
        let publicURL = try XCTUnwrap(URL(string: "https://app.t3.codes/threads/8048c859"))
        XCTAssertTrue(LinkMetadataFetcher.isSafePublicURL(publicURL, resolveHostAddresses: publicResolver))

        let blockedURLs = [
            "file:///etc/passwd",
            "ftp://example.com/file.txt",
            "https://user:pass@example.com/private",
            "http://localhost:3000/secret",
            "http://my-mac.local/dashboard",
            "http://service.internal/admin",
            "http://intranet/path",
            "http://127.0.0.1/status",
            "http://10.0.0.5/internal",
            "http://172.16.0.10/internal",
            "http://192.168.1.1/router",
            "http://169.254.169.254/latest/meta-data/",
            "http://100.64.0.1/cgnat",
            "http://[::1]/loopback",
            "http://[fc00::1]/ula",
            "http://[fe80::1]/link-local",
            "http://[::ffff:127.0.0.1]/mapped",
            "https://example.com/callback?token=secret123",
            "https://example.com/api?api_key=abc",
            "https://example.com/api?api-key=abc",
            "https://example.com/api?api.key=abc",
            "https://example.com/api?apiKey=abc",
            "https://example.com/reset?reset_token=xyz",
            "https://example.com/login?magic-token=xyz",
            "https://example.com/login?auth_token=xyz",
            "https://example.com/login?resetToken=xyz",
            "https://example.com/app?client-secret=abc",
            "https://example.com/app?user.password=123",
            "https://example.com/app?db-passwd=123",
            "https://example.com/app?hmac_signature=deadbeef",
            "https://example.com/app?aws.credential=cred",
            "https://example.com/app?sso-auth=xyz",
            "https://example.com/app?id_jwt=header.payload.sig",
            "https://example.com/app?oauth-bearer=xyz",
            "https://example.com/app?email_otp=123456",
            "https://example.com/app?session-id=sess123",
            "https://example.com/app?user.session.id=sess123",
            "https://example.com/app?sessionId=sess123",
            "https://s3.amazonaws.com/bucket/key?X-Amz-Signature=deadbeef",
            "https://s3.amazonaws.com/bucket/key?X-Amz-Security-Token=abc",
            "https://example.com/reset?password=123"
        ]
        for raw in blockedURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                LinkMetadataFetcher.isSafePublicURL(url, resolveHostAddresses: publicResolver),
                "Expected URL to be rejected: \(raw)"
            )
        }

        let allowedURLs = [
            "https://example.com/docs?page=2",
            "https://example.com/docs?lang=en",
            "https://example.com/docs?utm_source=newsletter&utm_medium=email&utm_campaign=spring",
            "https://example.com/watch?v=dQw4w9WgXcQ",
            "https://example.com/search?q=swift+clipboard",
            "https://example.com/item?id=42",
            "https://example.com/article?ref=homepage&tab=overview&sort=desc",
            "https://example.com/blog?author=alice&keyword=token&country_code=us"
        ]
        for raw in allowedURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(
                LinkMetadataFetcher.isSafePublicURL(url, resolveHostAddresses: publicResolver),
                "Expected benign URL to be accepted: \(raw)"
            )
        }

        let mixedResolver: @Sendable (String) -> [String] = { _ in ["93.184.216.34", "127.0.0.1"] }
        XCTAssertFalse(LinkMetadataFetcher.isSafePublicURL(publicURL, resolveHostAddresses: mixedResolver))

        let emptyResolver: @Sendable (String) -> [String] = { _ in [] }
        XCTAssertFalse(LinkMetadataFetcher.isSafePublicURL(publicURL, resolveHostAddresses: emptyResolver))
    }

    func testHTMLMetadataParserExtractsOGTitleImageFaviconsAndDecodesEntities() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://app.t3.codes/threads/abc"))
        let html = """
        <!doctype html>
        <html>
          <head>
            <title>Fallback &amp; Title</title>
            <meta property="og:title" content="T3 Code &mdash; Control Plane &#39;Live&#39;">
            <meta property="og:image" content="/og-banner.png?v=2">
            <link rel="icon" type="image/svg+xml" href="/icon.svg">
            <link rel="icon" type="image/png" href="/icon-32.png">
            <link rel="apple-touch-icon" href="https://cdn.t3.codes/apple-touch.png">
          </head>
          <body><h1>Body</h1></body>
        </html>
        """
        let parsed = LinkHTMLParser.parseHTMLMetadata(html, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "T3 Code — Control Plane 'Live'")
        XCTAssertEqual(parsed.previewImageURL?.absoluteString, "https://app.t3.codes/og-banner.png?v=2")
        XCTAssertEqual(
            parsed.faviconURLs.map(\.absoluteString),
            [
                "https://cdn.t3.codes/apple-touch.png",
                "https://app.t3.codes/icon-32.png",
                "https://app.t3.codes/favicon.ico"
            ]
        )
    }

    func testHTMLMetadataParserFallsBackToDocumentTitleAndTwitterImage() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.org/docs/start"))
        let html = """
        <html><head>
          <title>  Example   Docs &amp; Guide </title>
          <meta name="twitter:image" content="//images.example.org/card.jpg">
        </head></html>
        """
        let parsed = LinkHTMLParser.parseHTMLMetadata(html, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "Example Docs & Guide")
        XCTAssertEqual(parsed.previewImageURL?.absoluteString, "https://images.example.org/card.jpg")
        XCTAssertEqual(parsed.faviconURLs.map(\.absoluteString), ["https://example.org/favicon.ico"])
    }

    func testHTMLMetadataParserIgnoresTagsInsideScriptsStylesAndComments() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://app.t3.codes/threads/abc"))
        let html = """
        <!doctype html>
        <html>
          <head>
            <style>/* <title>Fake CSS Title</title> <meta property="og:image" content="/bad.png"> */</style>
            <script>
              // Desktop's preload injects branding. Titling before the <title> below
              // parses keeps Electron from reporting the web build's channel first.
              const fake = '<meta property="og:title" content="Wrong JS Title"><meta property="og:image" content="/js.png">';
            </script>
            <!-- <title>Commented Title</title> <meta property="og:image" content="/comment.png"> -->
            <title>T3 Code</title>
            <link rel="icon" href="/favicon.ico" />
          </head>
        </html>
        """
        let parsed = LinkHTMLParser.parseHTMLMetadata(html, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "T3 Code")
        XCTAssertNil(parsed.previewImageURL)
        XCTAssertEqual(parsed.faviconURLs.map(\.absoluteString), ["https://app.t3.codes/favicon.ico"])
    }

    func testHTMLMetadataParserHandlesLargeYouTubeStyleHeadBeyond512KB() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=JN9UiIttHX0"))
        let largeScriptPadding = String(repeating: "x", count: 600_000)
        let html = """
        <!doctype html><html><head>
        <script>\(largeScriptPadding)</script>
        <title>Ищу лучший город в США для жизни и работы - YouTube</title>
        <meta property="og:title" content="Ищу лучший город в США для жизни и работы">
        <meta property="og:image" content="https://i.ytimg.com/vi/JN9UiIttHX0/maxresdefault.jpg">
        <link rel="icon" href="/favicon.ico">
        </head><body></body></html>
        """
        let parsed = LinkHTMLParser.parseHTMLMetadata(html, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "Ищу лучший город в США для жизни и работы")
        XCTAssertEqual(
            parsed.previewImageURL?.absoluteString,
            "https://i.ytimg.com/vi/JN9UiIttHX0/maxresdefault.jpg"
        )
    }

    func testFallbackPageURLsResolvesRootAndParentDomainWhileSkippingPublicAndMultiTenantSuffixes() throws {
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://app.t3.codes/threads/123"))).map(\.absoluteString),
            ["https://app.t3.codes/", "https://t3.codes/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://app.t3.codes/"))).map(\.absoluteString),
            ["https://t3.codes/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://t3.codes/docs"))).map(\.absoluteString),
            ["https://t3.codes/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://t3.codes/"))).map(\.absoluteString),
            []
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://alice.github.io/project"))).map(\.absoluteString),
            ["https://alice.github.io/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://demo.vercel.app/page"))).map(\.absoluteString),
            ["https://demo.vercel.app/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://shop.co.uk/item"))).map(\.absoluteString),
            ["https://shop.co.uk/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://bucket.s3.amazonaws.com/object.html"))).map(\.absoluteString),
            ["https://bucket.s3.amazonaws.com/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://bucket.s3.amazonaws.com/"))).map(\.absoluteString),
            []
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://bucket.s3.us-east-1.amazonaws.com/object.html"))).map(\.absoluteString),
            ["https://bucket.s3.us-east-1.amazonaws.com/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://org.atlassian.net/browse/PROJ-1"))).map(\.absoluteString),
            ["https://org.atlassian.net/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://org.atlassian.net/"))).map(\.absoluteString),
            []
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://team.slack.com/archives/C123"))).map(\.absoluteString),
            ["https://team.slack.com/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://team.slack.com/"))).map(\.absoluteString),
            []
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://shop.com.ru/item"))).map(\.absoluteString),
            ["https://shop.com.ru/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://shop.com.ru/"))).map(\.absoluteString),
            []
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://blog.shop.com.ru/post"))).map(\.absoluteString),
            ["https://blog.shop.com.ru/", "https://shop.com.ru/"]
        )
        XCTAssertEqual(
            LinkMetadataFetcher.fallbackPageURLs(for: try XCTUnwrap(URL(string: "https://storage.blob.core.windows.net/container/file"))).map(\.absoluteString),
            ["https://storage.blob.core.windows.net/"]
        )
    }

    func testNormalizeRasterImageDownscalesAndReencodesPNG() throws {
        let largeJPEG = makeTestJPEG(width: 1200, height: 600)
        let normalized = try XCTUnwrap(
            LinkMetadataFetcher.normalizeRasterImage(
                largeJPEG,
                maxDimension: 600,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )
        XCTAssertEqual(Array(normalized.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let image = try XCTUnwrap(NSImage(data: normalized))
        let rep = try XCTUnwrap(image.representations.first)
        XCTAssertEqual(rep.pixelsWide, 600)
        XCTAssertEqual(rep.pixelsHigh, 300)

        XCTAssertNil(LinkMetadataFetcher.normalizeRasterImage(Data([0x00, 0x01]), maxDimension: 64, maxBytes: 1024))
    }

    func testPublicIPURLsRespectSensitiveQueryKeysAndIPv6Allowlist() throws {
        let publicIPWithToken = try XCTUnwrap(URL(string: "https://93.184.216.34/callback?access_token=secret"))
        let publicIPv6WithKey = try XCTUnwrap(URL(string: "https://[2606:2800:220:1:248:1893:25c8:1946]/?api_key=secret"))
        let cleanPublicIP = try XCTUnwrap(URL(string: "https://93.184.216.34/docs?page=2"))
        let cleanPublicIPv6 = try XCTUnwrap(URL(string: "https://[2606:2800:220:1:248:1893:25c8:1946]/docs"))

        XCTAssertFalse(LinkMetadataFetcher.isSyntacticallySafePublicURL(publicIPWithToken))
        XCTAssertFalse(LinkMetadataFetcher.isSyntacticallySafePublicURL(publicIPv6WithKey))
        XCTAssertTrue(LinkMetadataFetcher.isSyntacticallySafePublicURL(cleanPublicIP))
        XCTAssertTrue(LinkMetadataFetcher.isSyntacticallySafePublicURL(cleanPublicIPv6))

        let blockedIPv6 = [
            "64:ff9b::169.254.169.254",
            "64:ff9b::127.0.0.1",
            "64:ff9b:1::1",
            "::ffff:0:127.0.0.1",
            "::127.0.0.1",
            "fec0::1",
            "100::1",
            "2001::1",
            "2001:2::1",
            "2001:10::1",
            "2001:db8::1",
            "2002:7f00:0001::1",
            "::ffff:127.0.0.1"
        ]
        for address in blockedIPv6 {
            XCTAssertFalse(LinkMetadataFetcher.isPublicIPAddress(address), "Expected \(address) to be blocked")
        }
        XCTAssertTrue(LinkMetadataFetcher.isPublicIPAddress("2606:2800:220:1:248:1893:25c8:1946"))
        XCTAssertTrue(LinkMetadataFetcher.isPublicIPAddress("::ffff:93.184.216.34"))
    }

    func testIPv6DocumentationPrefixRFC9637IsRejected() throws {
        let rejectedAddresses = [
            "3fff::",
            "3fff::1",
            "3fff:0fff:ffff::1",
            "3fff:0fff:ffff:ffff:ffff:ffff:ffff:ffff",
            "4000::"
        ]
        for address in rejectedAddresses {
            XCTAssertFalse(
                LinkMetadataFetcher.isPublicIPAddress(address),
                "Expected \(address) to be rejected as non-public"
            )
        }

        XCTAssertTrue(LinkMetadataFetcher.isPublicIPAddress("3ffe::1"))
        XCTAssertTrue(LinkMetadataFetcher.isPublicIPAddress("3ffe:ffff:ffff:ffff:ffff:ffff:ffff:ffff"))
        XCTAssertTrue(LinkMetadataFetcher.isPublicIPAddress("3fff:1000::1"))

        let docURL = try XCTUnwrap(URL(string: "https://[3fff::1]/docs"))
        let docEndURL = try XCTUnwrap(URL(string: "https://[3fff:0fff:ffff::1]/docs"))
        let adjacentPublicURL = try XCTUnwrap(URL(string: "https://[3ffe::1]/docs"))
        XCTAssertFalse(LinkMetadataFetcher.isSyntacticallySafePublicURL(docURL))
        XCTAssertFalse(LinkMetadataFetcher.isSyntacticallySafePublicURL(docEndURL))
        XCTAssertTrue(LinkMetadataFetcher.isSyntacticallySafePublicURL(adjacentPublicURL))
    }

    func testAmbiguousLeadingZeroAndNonCanonicalIPv4LiteralsAreRejected() async throws {
        let ambiguousAddresses = [
            "0177.0.0.1",
            "012.0.0.1",
            "0177.0000.0000.0001",
            "0177.0.0.01",
            "01.0.0.1",
            "1.00.0.1",
            "00.0.0.1",
            "::ffff:0177.0.0.1",
            "::ffff:012.0.0.1",
            "::ffff:0177.0000.0000.0001",
            "::ffff:1.0.0.01",
            "2001:4860:4860::8888%en0",
            "2606:2800:220:1:248:1893:25c8:1946%en0",
            "::ffff:5db8:d822%en0",
            "2001:4860:4860::8888\0junk",
            "127.1",
            "127.0.1",
            "0x7f.0.0.1",
            "0x7f000001",
            "2130706433",
            "127.0.0.1."
        ]
        for address in ambiguousAddresses {
            XCTAssertFalse(
                LinkMetadataFetcher.isPublicIPAddress(address),
                "Expected non-canonical or ambiguous IP to be rejected: \(address)"
            )
        }

        let ambiguousURLs = [
            "http://0177.0.0.1/",
            "http://012.0.0.1/",
            "http://0177.0000.0000.0001/secret",
            "http://0177.0.0.01/",
            "https://01.0.0.1/path",
            "http://[::ffff:0177.0.0.1]/",
            "http://[::ffff:012.0.0.1]/",
            "http://[2001:4860:4860::8888%25en0]/",
            "http://[::ffff:5db8:d822%25en0]/",
            "http://127.1/",
            "http://127.0.1/",
            "http://0177.1/",
            "http://0x7f.0.0.1/",
            "http://0x7f000001/",
            "http://0x7f000001./",
            "http://2130706433/",
            "http://2130706433./",
            "http://127.0.0.1./"
        ]
        let dnsCalls = LockedCounter()
        let resolver = DNSSafetyResolver(
            resolveHostAddresses: { _ in
                _ = dnsCalls.increment()
                return ["93.184.216.34"]
            }
        )
        for raw in ambiguousURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                LinkMetadataFetcher.isSyntacticallySafePublicURL(url),
                "Expected ambiguous URL to be rejected syntactically: \(raw)"
            )
            let safety = await resolver.publicURLSafety(of: url)
            XCTAssertEqual(
                safety,
                .unsafe,
                "Expected DNSSafetyResolver to classify ambiguous URL as .unsafe: \(raw)"
            )
        }
        XCTAssertEqual(dnsCalls.count, 0, "Ambiguous numeric hosts must fail before DNS lookup")

        // Valid canonical public IPv4 (including single-digit `0` octets) remains accepted.
        let validPublicAddresses = [
            "1.0.0.1",
            "93.184.216.34",
            "::ffff:1.0.0.1",
            "::ffff:93.184.216.34"
        ]
        for address in validPublicAddresses {
            XCTAssertTrue(
                LinkMetadataFetcher.isPublicIPAddress(address),
                "Expected canonical public IP to be accepted: \(address)"
            )
        }
        for raw in ["http://1.0.0.1/", "https://93.184.216.34/docs", "https://[::ffff:1.0.0.1]/"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(LinkMetadataFetcher.isSyntacticallySafePublicURL(url), "Expected valid IP URL: \(raw)")
            let safety = await resolver.publicURLSafety(of: url)
            XCTAssertEqual(safety, .safe, "Expected canonical public IP URL to be .safe: \(raw)")
        }

        // Canonical non-public IPv4 with single-digit `0` octets remains blocked by range rules.
        for blocked in ["192.0.2.1", "10.0.0.1", "127.0.0.1", "0.0.0.0"] {
            XCTAssertFalse(LinkMetadataFetcher.isPublicIPAddress(blocked))
            let url = try XCTUnwrap(URL(string: "http://\(blocked)/"))
            XCTAssertFalse(LinkMetadataFetcher.isSyntacticallySafePublicURL(url))
        }
    }

    func testDelegateQueueSerializesMultiChunkAssemblyAndMetricsBeforeCompletion() async throws {
        let pngData = makeTestPNG(width: 24, height: 16)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]

        let htmlChunks = [
            "<!doc", "type ", "html>", "<html>", "<head>",
            "<tit", "le>", "Order", "ed ", "Mul", "ti-", "Chunk", "</ti", "tle>",
            "<meta property=\"og:image\" content=\"/img.png\">",
            "</he", "ad>", "<body>tail</body></html>"
        ].map { Data($0.utf8) }
        let imageChunkSize = max(1, pngData.count / 10)
        var imageChunks: [Data] = []
        var offset = 0
        while offset < pngData.count {
            let end = min(offset + imageChunkSize, pngData.count)
            imageChunks.append(pngData.subdata(in: offset..<end))
            offset = end
        }

        MockLinkURLProtocol.setHandler { request in
            switch request.url?.absoluteString {
            case "https://serial.example.com/page":
                return .response(statusCode: 200, mimeType: "text/html", chunks: htmlChunks)
            case "https://serial.example.com/img.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: imageChunks)
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )
        XCTAssertEqual(fetcher.delegateQueue.maxConcurrentOperationCount, 1)

        // End-to-end ordered multi-chunk assembly through URLSession.
        let fetchedResult = await fetcher.fetchMetadata(for: "https://serial.example.com/page")
        let fetched = try XCTUnwrap(fetchedResult)
        XCTAssertEqual(fetched.pageTitle, "Ordered Multi-Chunk")
        XCTAssertNotNil(fetched.previewImageData)

        // Deterministic delegateQueue ordering check:
        // 1) Earlier chunks sleeping briefly must still assemble in exact FIFO order with no overlap.
        let dummySession = URLSession(configuration: .ephemeral)
        defer { dummySession.invalidateAndCancel() }
        let orderedURL = try XCTUnwrap(URL(string: "https://serial.example.com/ordered"))
        let orderedTask = dummySession.dataTask(with: URLRequest(url: orderedURL))
        let parts = (0..<6).map { Data("chunk-\($0)|".utf8) }
        let concurrency = ConcurrencyTracker()
        let orderedOutcome: LinkMetadataFetcher.DownloadOutcome = await withCheckedContinuation { continuation in
            let registered = fetcher.redirectDelegate.register(
                task: orderedTask,
                originalURL: orderedURL,
                maxBytes: 4096,
                stopAtEndHead: false,
                continuation: continuation
            )
            XCTAssertTrue(registered)
            for (idx, part) in parts.enumerated() {
                fetcher.delegateQueue.addOperation {
                    concurrency.enter(host: "ordered")
                    defer { concurrency.leave() }
                    if idx == 0 {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                    fetcher.redirectDelegate.urlSession(dummySession, dataTask: orderedTask, didReceive: part)
                }
            }
            fetcher.delegateQueue.addOperation {
                concurrency.enter(host: "ordered")
                defer { concurrency.leave() }
                let metrics = MockTaskMetrics(remoteAddress: "93.184.216.34")
                fetcher.redirectDelegate.urlSession(dummySession, task: orderedTask, didFinishCollecting: metrics)
            }
            fetcher.delegateQueue.addOperation {
                concurrency.enter(host: "ordered")
                defer { concurrency.leave() }
                fetcher.redirectDelegate.urlSession(dummySession, task: orderedTask, didCompleteWithError: nil)
            }
        }
        let orderedPayload = try XCTUnwrap(orderedOutcome.payload)
        XCTAssertEqual(orderedPayload.data, parts.reduce(Data(), +))
        XCTAssertEqual(concurrency.maxConcurrent, 1)

        // 2) Slow didFinishCollecting with a private IP must run before didCompleteWithError
        // so the task is rejected rather than resolving .success on a concurrent queue.
        let rebindURL = try XCTUnwrap(URL(string: "https://serial.example.com/rebind"))
        let rebindTask = dummySession.dataTask(with: URLRequest(url: rebindURL))
        let rebindOutcome: LinkMetadataFetcher.DownloadOutcome = await withCheckedContinuation { continuation in
            let registered = fetcher.redirectDelegate.register(
                task: rebindTask,
                originalURL: rebindURL,
                maxBytes: 4096,
                stopAtEndHead: false,
                continuation: continuation
            )
            XCTAssertTrue(registered)
            fetcher.delegateQueue.addOperation {
                fetcher.redirectDelegate.urlSession(
                    dummySession,
                    dataTask: rebindTask,
                    didReceive: Data("<html><head><title>Secret</title></head></html>".utf8)
                )
            }
            fetcher.delegateQueue.addOperation {
                Thread.sleep(forTimeInterval: 0.02)
                let metrics = MockTaskMetrics(remoteAddress: "127.0.0.1")
                fetcher.redirectDelegate.urlSession(dummySession, task: rebindTask, didFinishCollecting: metrics)
            }
            fetcher.delegateQueue.addOperation {
                fetcher.redirectDelegate.urlSession(dummySession, task: rebindTask, didCompleteWithError: nil)
            }
        }
        if case .rejected = rebindOutcome {
            // Expected: didFinishCollecting marked the transfer rejected before didCompleteWithError ran.
        } else {
            XCTFail("Expected .rejected when didFinishCollecting reports private remoteAddress, got \(rebindOutcome)")
        }
    }

    func testIncrementalEndHeadScannerHandlesRawBlocksSplitTagsAndLinearScan() async throws {
        func scan(html: String, chunkSize: Int) -> (found: Bool, bytesScanned: Int) {
            let data = Data(html.utf8)
            var scanner = SafeRedirectDelegate.EndHeadScanner()
            var offset = 0
            while offset < data.count {
                let end = min(offset + chunkSize, data.count)
                if scanner.consume(data.subdata(in: offset..<end)) {
                    return (true, scanner.bytesScanned)
                }
                offset = end
            }
            return (scanner.isFound, scanner.bytesScanned)
        }

        let matchingCases: [(name: String, html: String)] = [
            ("simple", "<html><head><title>A</title></head><body>x</body></html>"),
            ("uppercase with whitespace", "<html><head></HEAD \t\r\n><body>x</body>"),
            ("script raw block", #"<html><head><script>const s = "</head>";</script><title>OK</title></head><body></body>"#),
            ("script open tag quoted gt", #"<html><head><script type="text/javascript" data-x=">">var a = "</head>";</script></head>"#),
            ("style raw block", "<html><head><style>/* </head> */ body { content: '</head>'; }</style></head>"),
            ("style open tag single-quoted gt", "<html><head><style data-a='>'></head></style></head>"),
            ("comment raw block", "<html><head><!-- </head> --><title>OK</title></head>"),
            ("empty comment and extra dashes", "<html><head><!----><!-- ---></head>"),
            ("non-matching prefixes before real close", "<html><head></header><scriptx><stylesheet></head>"),
            ("adjacent lt restarts", "<html><head></head</head>"),
            ("whitespace then lt restart", "<html><head></head   </head>"),
            ("comment prefix then script", "<html><head><!-<script></head></script></head>"),
            ("double lt before script close", "<html><head><script><</script></head>"),
            ("partial script close before real close", "<html><head><script></scrip</script></head>"),
            ("script close with whitespace", "<html><head><script></head></SCRIPT \n></head>"),
            ("self-closing-like script opens raw block", "<html><head><script/></head></script></head>"),
            ("comment inside script does not swallow close", "<html><head><script><!--</script></head>"),
            ("script inside comment does not open raw block", "<html><head><!-- <script> --></head>"),
            ("meta double-quoted end head and gt", #"<html><head><meta name="description" content="a > </head> b"><meta property="og:title" content="OK"></head><body>x</body>"#),
            ("meta single-quoted end head and gt", "<html><head><meta name='description' content='a > </head> b'><meta property='og:title' content='OK'></head><body>x</body>"),
            ("unquoted apostrophe does not open quote", #"<html><head><meta name=publisher content=O'Reilly><meta property="og:title" content="OK"></head><body>x</body>"#),
            ("s-prefixed ordinary tag quoted end head", #"<html><head><span data-x="</head>"></span><scriptx data-x="</head>"></scriptx></head><body>x</body>"#),
            ("t-prefixed ordinary tag quoted end head", #"<html><head><table data-x="</head>"></table><titlex data-x="</head>"></titlex></head><body>x</body>"#),
            ("title rcdata ignores embedded end head", #"<html><head><title>Guide to </head> tags</title><meta property="og:title" content="OK"></head><body>x</body>"#),
            ("title with quoted gt attribute and uppercase close", "<html><head><title data-x=\">\">A </head> B</TITLE \n></head><body>x</body>"),
            ("self-closing title without space", #"<html><head><title/><meta property="og:title" content="OK"></head><body>x</body>"#),
            ("self-closing title with space", #"<html><head><title /><meta property="og:title" content="OK"></head><body>x</body>"#),
            ("self-closing title with attribute", #"<html><head><title data-x="1" /><meta property="og:title" content="OK"></head><body>x</body>"#)
        ]

        for testCase in matchingCases {
            let full = scan(html: testCase.html, chunkSize: testCase.html.utf8.count)
            let byteByByte = scan(html: testCase.html, chunkSize: 1)
            let threeByte = scan(html: testCase.html, chunkSize: 3)
            XCTAssertTrue(full.found, "Expected match (full) for \(testCase.name)")
            XCTAssertTrue(byteByByte.found, "Expected match (1-byte chunks) for \(testCase.name)")
            XCTAssertTrue(threeByte.found, "Expected match (3-byte chunks) for \(testCase.name)")
            XCTAssertEqual(byteByByte.bytesScanned, full.bytesScanned, "Scan byte count differed for \(testCase.name)")
            XCTAssertEqual(threeByte.bytesScanned, full.bytesScanned, "3-byte scan count differed for \(testCase.name)")
            XCTAssertLessThanOrEqual(byteByByte.bytesScanned, testCase.html.utf8.count)
        }

        // Verify scanner stops at the real </head>, not the fake one inside quotes or <title>.
        let quotedPrefix = #"<html><head><meta name="description" content="a > </head> b"><title>x </head> y</title><meta property="og:title" content="OK"></head>"#
        let quotedFull = scan(html: quotedPrefix + "<body>tail</body>", chunkSize: 3)
        XCTAssertTrue(quotedFull.found)
        XCTAssertEqual(quotedFull.bytesScanned, quotedPrefix.utf8.count)

        let nonMatchingCases: [(name: String, html: String)] = [
            ("only fake inside script", "<html><head><script></head></script>"),
            ("only fake inside style", "<html><head><style></head></style>"),
            ("only fake inside comment", "<html><head><!-- </head> -->"),
            ("unterminated comment", "<html><head><!-- </head>"),
            ("short comment opener not closed", "<html><head><!--></head>"),
            ("short comment opener three dashes", "<html><head><!---></head>"),
            ("unterminated script", "<html><head><script></head>"),
            ("unterminated script open tag quote", #"<html><head><script data-x="></head>"#),
            ("mismatched style close inside script", "<html><head><script></style></head>"),
            ("closing header tag only", "<html><head></header>"),
            ("only fake inside meta double quotes", #"<html><head><meta name="description" content="</head>">"#),
            ("only fake inside meta single quotes", "<html><head><meta name='description' content='</head>'>"),
            ("unterminated meta quote", #"<html><head><meta content="></head>"#),
            ("only fake inside title", "<html><head><title></head></title>"),
            ("unterminated title", "<html><head><title></head>")
        ]

        for testCase in nonMatchingCases {
            XCTAssertFalse(scan(html: testCase.html, chunkSize: testCase.html.utf8.count).found, "Unexpected match (full) for \(testCase.name)")
            XCTAssertFalse(scan(html: testCase.html, chunkSize: 1).found, "Unexpected match (1-byte chunks) for \(testCase.name)")
            XCTAssertFalse(scan(html: testCase.html, chunkSize: 3).found, "Unexpected match (3-byte chunks) for \(testCase.name)")
        }

        // Linear scanning with many repeated </head> chunks inside <script> before final </head>.
        var scanner = SafeRedirectDelegate.EndHeadScanner()
        let openChunk = Data("<html><head><script>".utf8)
        let fakeChunk = Data("const fake = \"</head>\"; // padding 0123456789abcdef\n".utf8)
        let closePrefix = Data("</script><title>Linear Head</title></head>".utf8)
        let trailingBody = Data("<body>ignored body</body></html>".utf8)
        let finalChunk = closePrefix + trailingBody

        XCTAssertFalse(scanner.consume(openChunk))
        let repeatCount = 2_000
        for _ in 0..<repeatCount {
            XCTAssertFalse(scanner.consume(fakeChunk))
        }
        XCTAssertTrue(scanner.consume(finalChunk))
        let expectedScannedBytes = openChunk.count + repeatCount * fakeChunk.count + closePrefix.count
        XCTAssertEqual(scanner.bytesScanned, expectedScannedBytes)

        // End-to-end streaming check through LinkMetadataFetcher with repeated fake </head> chunks.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        var streamedChunks: [Data] = [openChunk]
        streamedChunks.append(contentsOf: Array(repeating: fakeChunk, count: 500))
        streamedChunks.append(Data("</script><title>Streamed Linear</title></he".utf8))
        streamedChunks.append(Data("ad><body>body</body></html>".utf8))

        MockLinkURLProtocol.setHandler { request in
            if request.url?.absoluteString == "https://linear-head.example.com/page" {
                return .response(statusCode: 200, mimeType: "text/html", chunks: streamedChunks)
            }
            return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )
        let clock = ContinuousClock()
        var fetched: LinkMetadataResult?
        let elapsed = await clock.measure {
            fetched = await fetcher.fetchMetadata(for: "https://linear-head.example.com/page")
        }
        let result = try XCTUnwrap(fetched)
        XCTAssertEqual(result.pageTitle, "Streamed Linear")
        XCTAssertLessThan(elapsed, .seconds(3))

        // End-to-end streaming check: </head> inside quoted attributes, unquoted apostrophe
        // attributes, and <title> RCDATA must not cancel download before subsequent OG/icon tags,
        // and self-closing <title/> must not swallow the real </head>.
        let previewPNG = makeTestPNG(width: 32, height: 18)
        let faviconPNG = makeTestPNG(width: 16, height: 16)
        let trickyHTML = """
        <!doctype html><html><head>\
        <meta name="description" content="Intro > </head> tail">\
        <meta name='summary' content='Single > </head> quote'>\
        <meta name=publisher content=O'Reilly>\
        <title>Docs </head> Guide</title>\
        <meta property="og:title" content="Recovered After Embedded EndHead">\
        <meta property="og:image" content="/og.png">\
        <link rel="icon" type="image/png" href="/icon.png">\
        </head><body><meta property="og:title" content="Body Should Not Override"></body></html>
        """
        let trickyBytes = Data(trickyHTML.utf8)
        var trickyChunks: [Data] = []
        var chunkOffset = 0
        while chunkOffset < trickyBytes.count {
            let chunkEnd = min(chunkOffset + 7, trickyBytes.count)
            trickyChunks.append(trickyBytes.subdata(in: chunkOffset..<chunkEnd))
            chunkOffset = chunkEnd
        }

        let selfClosingTitleChunks = [
            Data(#"<html><head><title/><meta property="og:title" content="After Self-Closing Title"></he"#.utf8),
            Data(#"ad><body><meta property="og:title" content="Ignored Body"></body></html>"#.utf8)
        ]

        MockLinkURLProtocol.setHandler { request in
            switch request.url?.absoluteString {
            case "https://tricky-head.example.com/page":
                return .response(statusCode: 200, mimeType: "text/html", chunks: trickyChunks)
            case "https://tricky-head.example.com/og.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [previewPNG])
            case "https://tricky-head.example.com/icon.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [faviconPNG])
            case "https://tricky-head.example.com/self-closing-title":
                return .response(statusCode: 200, mimeType: "text/html", chunks: selfClosingTitleChunks)
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }

        let trickyFetched = await fetcher.fetchMetadata(for: "https://tricky-head.example.com/page")
        let trickyResult = try XCTUnwrap(trickyFetched)
        XCTAssertEqual(trickyResult.pageTitle, "Recovered After Embedded EndHead")
        XCTAssertNotNil(trickyResult.previewImageData)
        XCTAssertNotNil(trickyResult.faviconData)

        let selfClosingFetched = await fetcher.fetchMetadata(for: "https://tricky-head.example.com/self-closing-title")
        let selfClosingResult = try XCTUnwrap(selfClosingFetched)
        XCTAssertEqual(selfClosingResult.pageTitle, "After Self-Closing Title")
    }

    func testNormalizeRasterImageRejectsPixelBombDimensionsAndMissingHeaderDimensions() {
        let bombPNG = makeCraftedHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertLessThan(bombPNG.count, 1024)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                bombPNG,
                maxDimension: 960,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )

        let pixelCountBomb = makeCraftedHeaderPNG(width: 10_000, height: 10_000)
        XCTAssertLessThan(pixelCountBomb.count, 1024)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                pixelCountBomb,
                maxDimension: 960,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )

        let wideBomb = makeCraftedHeaderPNG(width: 20_000, height: 4)
        XCTAssertLessThan(wideBomb.count, 1024)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                wideBomb,
                maxDimension: 960,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )

        let pdfPayload = Data("%PDF-1.4\n%%EOF\n".utf8)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                pdfPayload,
                maxDimension: 960,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )
    }

    func testFetchMetadataRuntimeGuardsAndFallbackViaURLProtocol() async throws {
        let previewPNG = makeTestPNG(width: 40, height: 24)
        let faviconPNG = makeTestPNG(width: 16, height: 16)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.protocolClasses = [MockLinkURLProtocol.self]

        MockLinkURLProtocol.setHandler { request in
            guard let url = request.url else {
                return .error(URLError(.badURL))
            }
            switch url.absoluteString {
            case "https://sub.example.com/deep/page":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [
                        Data("<html><head><title>Deep Page</title>".utf8),
                        Data("</he".utf8),
                        Data("ad><body>ignored body</body></html>".utf8)
                    ]
                )
            case "https://sub.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [
                        Data(#"<html><head><meta property="og:image" content="https://cdn.example.com/og.png"><link rel="icon" href="/favicon.png"></head></html>"#.utf8)
                    ]
                )
            case "https://cdn.example.com/og.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [previewPNG])
            case "https://sub.example.com/favicon.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [faviconPNG])
            case "https://loop.example.com/0":
                return .redirect(to: "https://loop.example.com/1")
            case "https://loop.example.com/1":
                return .redirect(to: "https://loop.example.com/2")
            case "https://loop.example.com/2":
                return .redirect(to: "https://loop.example.com/3")
            case "https://loop.example.com/3":
                return .redirect(to: "https://loop.example.com/4")
            case "https://loop.example.com/4":
                return .redirect(to: "https://loop.example.com/5")
            case "https://loop.example.com/5":
                return .redirect(to: "https://loop.example.com/6")
            case "https://loop.example.com/6":
                return .response(statusCode: 200, mimeType: "text/html", chunks: [Data("<title>Too Deep</title>".utf8)])
            case "https://oversized-img.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><title>Big</title><meta property="og:image" content="https://oversized-img.example.com/huge.png"></head></html>"#.utf8)]
                )
            case "https://oversized-img.example.com/huge.png":
                let oversized = Data(repeating: 0xAA, count: BuferConstants.maxLinkPreviewImageBytes + 128)
                return .response(statusCode: 200, mimeType: "image/png", chunks: [oversized])
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )

        let fullResult = await fetcher.fetchMetadata(for: "https://sub.example.com/deep/page")
        let full = try XCTUnwrap(fullResult)
        XCTAssertEqual(full.pageTitle, "Deep Page")
        XCTAssertNotNil(full.previewImageData)
        XCTAssertNotNil(full.faviconData)

        let tooManyRedirects = await fetcher.fetchMetadata(for: "https://loop.example.com/0")
        XCTAssertNil(tooManyRedirects)

        let oversizedImgResult = await fetcher.fetchMetadata(for: "https://oversized-img.example.com/")
        let oversizedImg = try XCTUnwrap(oversizedImgResult)
        XCTAssertEqual(oversizedImg.pageTitle, "Big")
        XCTAssertNil(oversizedImg.previewImageData)
    }

    func testCancelFetchMetadataDuringBlockingInitialDNSReturnsNilQuicklyWithoutDoubleResume() async throws {
        let dnsEntered = DispatchSemaphore(value: 0)
        let releaseDNS = DispatchSemaphore(value: 0)
        defer { releaseDNS.signal() }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { _ in
            .response(statusCode: 200, mimeType: "text/html", chunks: [Data("<head><title>Never</title></head>".utf8)])
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in
                dnsEntered.signal()
                _ = releaseDNS.wait(timeout: .now() + 5)
                return ["93.184.216.34"]
            }
        )

        let task = Task {
            await fetcher.fetchMetadata(for: "https://blocking-dns.example.com/page")
        }

        XCTAssertEqual(dnsEntered.wait(timeout: .now() + 2), .success, "Expected blocking DNS stub to be invoked")
        let cancelStart = ProcessInfo.processInfo.systemUptime
        task.cancel()
        let result = await task.value
        let elapsed = ProcessInfo.processInfo.systemUptime - cancelStart

        XCTAssertNil(result)
        XCTAssertLessThan(elapsed, 0.2, "Cancelled fetch waited \(elapsed)s instead of returning immediately")

        releaseDNS.signal()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(fetcher.redirectDelegate.preCancelledTaskCount, 0)
    }

    func testCancelFetchMetadataDuringBlockingDelegateDNSReturnsNilQuicklyWithoutDoubleResume() async throws {
        let responseDNSEntered = DispatchSemaphore(value: 0)
        let releaseResponseDNS = DispatchSemaphore(value: 0)
        let redirectDNSEntered = DispatchSemaphore(value: 0)
        let releaseRedirectDNS = DispatchSemaphore(value: 0)
        defer {
            releaseResponseDNS.signal()
            releaseRedirectDNS.signal()
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { request in
            switch request.url?.absoluteString {
            case "https://resp-block.example.com/page":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Blocked Response</title></head></html>".utf8)]
                )
            case "https://redir-start.example.com/go":
                return .redirect(to: "https://redir-slow.example.com/target")
            case "https://redir-slow.example.com/target":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Blocked Redirect</title></head></html>".utf8)]
                )
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        // DNS cache is disabled so the delegate's didReceive(response) check performs a second lookup.
        let responseCalls = LockedCounter()
        let responseFetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { host in
                if host == "resp-block.example.com" {
                    let callNumber = responseCalls.increment()
                    if callNumber == 2 {
                        responseDNSEntered.signal()
                        _ = releaseResponseDNS.wait(timeout: .now() + 5)
                    }
                }
                return ["93.184.216.34"]
            },
            dnsCacheTTLSeconds: 0
        )

        let responseTask = Task {
            await responseFetcher.fetchMetadata(for: "https://resp-block.example.com/page")
        }
        XCTAssertEqual(responseDNSEntered.wait(timeout: .now() + 2), .success)
        let responseCancelStart = ProcessInfo.processInfo.systemUptime
        responseTask.cancel()
        let responseResult = await responseTask.value
        let responseElapsed = ProcessInfo.processInfo.systemUptime - responseCancelStart

        XCTAssertNil(responseResult)
        XCTAssertLessThan(responseElapsed, 0.2)
        releaseResponseDNS.signal()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(responseFetcher.redirectDelegate.preCancelledTaskCount, 0)

        let redirectFetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { host in
                if host == "redir-slow.example.com" {
                    redirectDNSEntered.signal()
                    _ = releaseRedirectDNS.wait(timeout: .now() + 5)
                }
                return ["93.184.216.34"]
            }
        )

        let redirectTask = Task {
            await redirectFetcher.fetchMetadata(for: "https://redir-start.example.com/go")
        }
        XCTAssertEqual(redirectDNSEntered.wait(timeout: .now() + 2), .success)
        let redirectCancelStart = ProcessInfo.processInfo.systemUptime
        redirectTask.cancel()
        let redirectResult = await redirectTask.value
        let redirectElapsed = ProcessInfo.processInfo.systemUptime - redirectCancelStart

        XCTAssertNil(redirectResult)
        XCTAssertLessThan(redirectElapsed, 0.2)
        releaseRedirectDNS.signal()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(redirectFetcher.redirectDelegate.preCancelledTaskCount, 0)
    }

    func testConcurrentDNSLookupsRespectConcurrencyCapAndPositiveCache() async throws {
        final class WaveGate: @unchecked Sendable {
            private let lock = NSLock()
            private let target: Int
            private var arrived = 0
            private var opened = false
            private let releaseSemaphore = DispatchSemaphore(value: 0)
            private let filledSemaphore = DispatchSemaphore(value: 0)
            private var waiterCount = 0

            init(target: Int) {
                self.target = target
            }

            func arriveAndWaitIfNeeded(timeout: DispatchTime) {
                let (shouldWait, didFill) = lock.withLock { () -> (Bool, Bool) in
                    arrived += 1
                    let filled = arrived == target
                    let wait = !opened && arrived <= target
                    if wait {
                        waiterCount += 1
                    }
                    return (wait, filled)
                }
                if didFill {
                    filledSemaphore.signal()
                }
                if shouldWait {
                    _ = releaseSemaphore.wait(timeout: timeout)
                }
            }

            func waitUntilFilled(timeout: DispatchTime) async -> Bool {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async { [filledSemaphore] in
                        continuation.resume(returning: filledSemaphore.wait(timeout: timeout) == .success)
                    }
                }
            }

            func open() {
                let toSignal = lock.withLock { () -> Int in
                    opened = true
                    let count = waiterCount
                    waiterCount = 0
                    return count
                }
                for _ in 0..<toSignal {
                    releaseSemaphore.signal()
                }
            }
        }

        let tracker = ConcurrencyTracker()
        let concurrencyCap = LinkMetadataFetcher.maxConcurrentDNSLookups
        let waveGate = WaveGate(target: concurrencyCap)
        defer { waveGate.open() }

        let faviconPNG = makeTestPNG(width: 16, height: 16)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { request in
            switch request.url?.absoluteString {
            case "https://cached.example.com/deep/page":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><title>Cached Host</title><link rel="icon" href="/favicon.png"></head></html>"#.utf8)]
                )
            case "https://cached.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Root</title></head></html>".utf8)]
                )
            case "https://cached.example.com/favicon.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [faviconPNG])
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { host in
                tracker.enter(host: host)
                defer { tracker.leave() }
                if host == "flaky-private.example.com" {
                    return tracker.lookupCount(for: host) == 1 ? ["127.0.0.1"] : ["93.184.216.34"]
                }
                if host.hasPrefix("host-") {
                    waveGate.arriveAndWaitIfNeeded(timeout: .now() + 5)
                }
                return ["93.184.216.34"]
            }
        )

        let totalLookups = 12
        let results = await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<totalLookups {
                let url = URL(string: "https://host-\(idx).example.com/path")!
                group.addTask {
                    await fetcher.dnsResolver.isSafePublicURLAsync(url)
                }
            }
            let filled = await waveGate.waitUntilFilled(timeout: .now() + 5)
            XCTAssertTrue(filled, "Timed out waiting for \(concurrencyCap) concurrent DNS lookups")
            // Briefly hold all cap slots open so any regression above the cap can enter.
            try? await Task.sleep(nanoseconds: 15_000_000)
            XCTAssertEqual(
                tracker.maxConcurrent,
                concurrencyCap,
                "Observed \(tracker.maxConcurrent) concurrent DNS lookups; expected cap \(concurrencyCap)"
            )
            waveGate.open()

            var collected: [Bool] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        XCTAssertEqual(results.count, totalLookups)
        XCTAssertTrue(results.allSatisfy { $0 })
        XCTAssertEqual(
            tracker.maxConcurrent,
            concurrencyCap,
            "Observed \(tracker.maxConcurrent) concurrent DNS lookups; expected cap \(concurrencyCap)"
        )

        let metadataResult = await fetcher.fetchMetadata(for: "https://cached.example.com/deep/page")
        let metadata = try XCTUnwrap(metadataResult)
        XCTAssertEqual(metadata.pageTitle, "Cached Host")
        XCTAssertNotNil(metadata.faviconData)
        XCTAssertEqual(tracker.lookupCount(for: "cached.example.com"), 1)

        let flakyURL = try XCTUnwrap(URL(string: "https://flaky-private.example.com/"))
        let firstCheck = await fetcher.dnsResolver.isSafePublicURLAsync(flakyURL)
        let secondCheck = await fetcher.dnsResolver.isSafePublicURLAsync(flakyURL)
        XCTAssertFalse(firstCheck)
        XCTAssertTrue(secondCheck)
        XCTAssertEqual(tracker.lookupCount(for: "flaky-private.example.com"), 2)
    }

    func testDNSTimeoutAndPositiveCacheTTLExpiryAndEviction() async throws {
        let releaseSlow = DispatchSemaphore(value: 0)
        defer { releaseSlow.signal() }
        let timeoutResolver = DNSSafetyResolver(
            resolveHostAddresses: { _ in
                _ = releaseSlow.wait(timeout: .now() + 3)
                return ["93.184.216.34"]
            },
            timeoutSeconds: 0.08,
            cacheTTLSeconds: 8
        )
        let timeoutURL = try XCTUnwrap(URL(string: "https://timeout.example.com/"))
        let start = ProcessInfo.processInfo.systemUptime
        let timedOutSafe = await timeoutResolver.isSafePublicURLAsync(timeoutURL)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertFalse(timedOutSafe)
        XCTAssertLessThan(elapsed, 0.5)
        releaseSlow.signal()
        try await Task.sleep(nanoseconds: 30_000_000)

        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            private var current: TimeInterval = 100
            func now() -> TimeInterval { lock.withLock { current } }
            func advance(by delta: TimeInterval) { lock.withLock { current += delta } }
        }
        let clock = FakeClock()
        let counts = ConcurrencyTracker()
        let cacheResolver = DNSSafetyResolver(
            resolveHostAddresses: { host in
                counts.enter(host: host)
                defer { counts.leave() }
                return ["93.184.216.34"]
            },
            timeoutSeconds: 2,
            cacheTTLSeconds: 5,
            maxConcurrentLookups: 4,
            maxCacheEntries: 2,
            now: { clock.now() }
        )

        let urlA = try XCTUnwrap(URL(string: "https://a.cache.example.com/"))
        let urlB = try XCTUnwrap(URL(string: "https://b.cache.example.com/"))
        let urlC = try XCTUnwrap(URL(string: "https://c.cache.example.com/"))

        let a1 = await cacheResolver.isSafePublicURLAsync(urlA)
        clock.advance(by: 1)
        let b1 = await cacheResolver.isSafePublicURLAsync(urlB)
        let a2 = await cacheResolver.isSafePublicURLAsync(urlA)
        XCTAssertTrue(a1 && b1 && a2)
        XCTAssertEqual(counts.lookupCount(for: "a.cache.example.com"), 1)
        XCTAssertEqual(counts.lookupCount(for: "b.cache.example.com"), 1)

        clock.advance(by: 1)
        let c1 = await cacheResolver.isSafePublicURLAsync(urlC)
        let a3 = await cacheResolver.isSafePublicURLAsync(urlA)
        XCTAssertTrue(c1 && a3)
        XCTAssertEqual(counts.lookupCount(for: "a.cache.example.com"), 2)

        clock.advance(by: 10)
        let c2 = await cacheResolver.isSafePublicURLAsync(urlC)
        XCTAssertTrue(c2)
        XCTAssertEqual(counts.lookupCount(for: "c.cache.example.com"), 2)
    }

    func testPostCompletionCancelDoesNotGrowPreCancelledTaskIDs() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { _ in
            .response(
                statusCode: 200,
                mimeType: "text/html",
                chunks: [Data("<html><head><title>OK</title></head></html>".utf8)]
            )
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let resolver = DNSSafetyResolver(resolveHostAddresses: { _ in ["93.184.216.34"] })
        let delegate = SafeRedirectDelegate(dnsResolver: resolver)
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: delegateQueue)
        defer { session.invalidateAndCancel() }

        let url = try XCTUnwrap(URL(string: "https://post-cancel.example.com/"))

        for _ in 0..<20 {
            let task = session.dataTask(with: URLRequest(url: url))
            let payload = await withCheckedContinuation { continuation in
                let shouldResume = delegate.register(
                    task: task,
                    originalURL: url,
                    maxBytes: 4096,
                    stopAtEndHead: true,
                    continuation: continuation
                )
                if shouldResume {
                    task.resume()
                }
            }
            XCTAssertNotNil(payload.payload)
            delegate.cancel(task: task)
            delegate.cancel(task: task)
        }
        XCTAssertEqual(delegate.preCancelledTaskCount, 0)

        let syntheticTask = session.dataTask(with: URLRequest(url: url))
        let syntheticPayload = await withCheckedContinuation { continuation in
            _ = delegate.register(
                task: syntheticTask,
                originalURL: url,
                maxBytes: 4096,
                stopAtEndHead: true,
                continuation: continuation
            )
            delegate.urlSession(session, task: syntheticTask, didCompleteWithError: URLError(.cancelled))
        }
        XCTAssertNil(syntheticPayload.payload)
        delegate.cancel(task: syntheticTask)
        delegate.cancel(task: syntheticTask)
        XCTAssertEqual(delegate.preCancelledTaskCount, 0)

        let preCancelledTask = session.dataTask(with: URLRequest(url: url))
        delegate.cancel(task: preCancelledTask)
        XCTAssertEqual(delegate.preCancelledTaskCount, 1)
        let preCancelledPayload = await withCheckedContinuation { continuation in
            let shouldResume = delegate.register(
                task: preCancelledTask,
                originalURL: url,
                maxBytes: 4096,
                stopAtEndHead: true,
                continuation: continuation
            )
            XCTAssertFalse(shouldResume)
        }
        XCTAssertNil(preCancelledPayload.payload)
        XCTAssertEqual(delegate.preCancelledTaskCount, 0)
        delegate.cancel(task: preCancelledTask)
        XCTAssertEqual(delegate.preCancelledTaskCount, 0)
    }

    func testHTMLParserHandlesFakeEndHeadSelfClosingUnquotedAttrsTitleEdgeCasesAndEntities() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        let html = """
        <!doctype html>
        <html>
          <head>
            <script>const s = "</head>";</script>
            <!-- </head> <meta property="og:title" content="Commented"> -->
            <style>/* </head> */</style>
            <meta property="og:title" content="Real &LAQUO;Title&RAQUO; &COPY; &AMP; 2026">
            <link rel=icon href=/favicon.png/>
            <link rel=apple-touch-icon href=/assets/apple-icon.png/>
          </head>
          <body><meta property="og:title" content="Body Title"></body>
        </html>
        """
        let parsed = LinkHTMLParser.parseHTMLMetadata(html, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "Real «Title» © & 2026")
        XCTAssertEqual(
            parsed.faviconURLs.map(\.absoluteString),
            [
                "https://example.com/assets/apple-icon.png",
                "https://example.com/favicon.png",
                "https://example.com/favicon.ico"
            ]
        )

        let titleHTML = """
        <html><head>
          <title-bar>Wrong Custom Element</title-bar>
          <title/>
          <title lang="en">  Actual\n\tDocument   &laquo;Title&raquo; &copy; </title >
        </head></html>
        """
        let parsedTitle = LinkHTMLParser.parseHTMLMetadata(titleHTML, baseURL: baseURL)
        XCTAssertEqual(parsedTitle.title, "Actual Document «Title» ©")

        let onlyCustomTitleHTML = "<html><head><title-bar>Only Custom</title-bar></head></html>"
        XCTAssertNil(LinkHTMLParser.parseHTMLMetadata(onlyCustomTitleHTML, baseURL: baseURL).title)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { request in
            if request.url?.absoluteString == "https://script-head.example.com/page" {
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [
                        Data(#"<html><head><script>const s="</head>";</script>"#.utf8),
                        Data(#"<meta property="og:title" content="Streamed After Fake End Head"><link rel=icon href=/favicon.png/></head><body></body></html>"#.utf8)
                    ]
                )
            }
            return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )
        let streamedResult = await fetcher.fetchMetadata(for: "https://script-head.example.com/page")
        let streamed = try XCTUnwrap(streamedResult)
        XCTAssertEqual(streamed.pageTitle, "Streamed After Fake End Head")
    }

    func testDecodeHTMLStringSniffsWindows1251WithoutHTTPCharsetHeader() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://cyrillic.example.ru/news"))
        let metaCharsetHTML = """
        <!doctype html>
        <html>
          <head>
            <meta charset="windows-1251">
            <title>Привет, &laquo;Буфер&raquo; &copy; 2026</title>
          </head>
          <body>Текст страницы</body>
        </html>
        """
        let cp1251Data = try XCTUnwrap(metaCharsetHTML.data(using: .windowsCP1251))
        let decoded = try XCTUnwrap(LinkHTMLParser.decodeHTMLString(from: cp1251Data, encodingName: nil))
        let parsed = LinkHTMLParser.parseHTMLMetadata(decoded, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "Привет, «Буфер» © 2026")

        let httpEquivHTML = """
        <html>
          <head>
            <meta http-equiv="Content-Type" content="text/html; charset=windows-1251">
            <meta property="og:title" content="Новости дня — Кириллица">
          </head>
        </html>
        """
        let httpEquivData = try XCTUnwrap(httpEquivHTML.data(using: .windowsCP1251))
        let decodedEquiv = try XCTUnwrap(LinkHTMLParser.decodeHTMLString(from: httpEquivData, encodingName: nil))
        XCTAssertEqual(
            LinkHTMLParser.parseHTMLMetadata(decodedEquiv, baseURL: baseURL).title,
            "Новости дня — Кириллица"
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { request in
            if request.url?.absoluteString == "https://cyrillic.example.ru/news" {
                return .response(statusCode: 200, mimeType: "text/html", chunks: [cp1251Data])
            }
            return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )
        let fetchedResult = await fetcher.fetchMetadata(for: "https://cyrillic.example.ru/news")
        let fetched = try XCTUnwrap(fetchedResult)
        XCTAssertEqual(fetched.pageTitle, "Привет, «Буфер» © 2026")
    }

    func testMultibyteUTF8TruncationEnforcesByteLimitWithoutCorruptingCharacters() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://utf8.example.com/page"))
        let cyrillicPadding = String(repeating: "Я", count: 1_100_000)
        let oversizedHTML = """
        <html><head><title>Early Title</title><!-- \(cyrillicPadding) --><meta property="og:title" content="Past Byte Cap"></head></html>
        """
        XCTAssertGreaterThan(oversizedHTML.utf8.count, BuferConstants.maxLinkHTMLBytes)
        XCTAssertLessThan(oversizedHTML.count, BuferConstants.maxLinkHTMLBytes)

        let truncated = LinkHTMLParser.prefixUTF8Bytes(oversizedHTML, maxBytes: BuferConstants.maxLinkHTMLBytes)
        XCTAssertLessThanOrEqual(truncated.utf8.count, BuferConstants.maxLinkHTMLBytes)
        XCTAssertFalse(truncated.contains("\u{FFFD}"))

        let parsed = LinkHTMLParser.parseHTMLMetadata(oversizedHTML, baseURL: baseURL)
        XCTAssertEqual(parsed.title, "Early Title")

        let mixed = "AЯ中🚀Z" // 1 + 2 + 3 + 4 + 1 = 11 UTF-8 bytes
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 1), "A")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 2), "A")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 3), "AЯ")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 5), "AЯ")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 6), "AЯ中")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 9), "AЯ中")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 10), "AЯ中🚀")
        XCTAssertEqual(LinkHTMLParser.prefixUTF8Bytes(mixed, maxBytes: 11), mixed)
    }

    func testPrimaryFetchFailureAbortsWithoutFallbackOrFaviconRequests() async throws {
        let previewPNG = makeTestPNG(width: 40, height: 24)
        let faviconPNG = makeTestPNG(width: 16, height: 16)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.protocolClasses = [MockLinkURLProtocol.self]

        let recorder = MockRequestRecorder()
        let fallbackHTML = Data(#"<html><head><title>Unrelated Home</title><meta property="og:image" content="https://cdn.example.com/home.png"></head></html>"#.utf8)

        MockLinkURLProtocol.setHandler { request in
            guard let url = request.url else {
                return .error(URLError(.badURL))
            }
            recorder.record(url.absoluteString)
            switch url.absoluteString {
            case "https://nonhtml.example.com/report.pdf":
                return .response(statusCode: 200, mimeType: "application/pdf", chunks: [Data("%PDF-1.7".utf8)])
            case "https://status404.example.com/missing":
                return .response(statusCode: 404, mimeType: "text/html", chunks: [Data("<title>Not Found</title>".utf8)])
            case "https://downgrade.example.com/start":
                return .redirect(to: "http://downgrade.example.com/target")
            case "https://private-redirect.example.com/start":
                return .redirect(to: "https://internal.example.com/secret")
            case "https://nonhtml.example.com/",
                 "https://status404.example.com/",
                 "https://downgrade.example.com/",
                 "https://private-redirect.example.com/",
                 "https://example.com/":
                return .response(statusCode: 200, mimeType: "text/html", chunks: [fallbackHTML])
            case "https://nonhtml.example.com/favicon.ico",
                 "https://status404.example.com/favicon.ico",
                 "https://downgrade.example.com/favicon.ico",
                 "https://private-redirect.example.com/favicon.ico":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [faviconPNG])
            case "https://cdn.example.com/home.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [previewPNG])
            case "https://sub.example.com/deep/page":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Deep Page</title></head><body></body></html>".utf8)]
                )
            case "https://sub.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><meta property="og:image" content="https://cdn.example.com/home.png"><link rel="icon" href="/favicon.png"></head></html>"#.utf8)]
                )
            case "https://sub.example.com/favicon.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [faviconPNG])
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { host in
                host == "internal.example.com" ? ["127.0.0.1"] : ["93.184.216.34"]
            }
        )

        let failingCases: [(url: String, forbidden: [String])] = [
            (
                "https://nonhtml.example.com/report.pdf",
                ["https://nonhtml.example.com/", "https://nonhtml.example.com/favicon.ico", "https://example.com/"]
            ),
            (
                "https://status404.example.com/missing",
                ["https://status404.example.com/", "https://status404.example.com/favicon.ico", "https://example.com/"]
            ),
            (
                "https://downgrade.example.com/start",
                [
                    "http://downgrade.example.com/target",
                    "https://downgrade.example.com/",
                    "https://downgrade.example.com/favicon.ico",
                    "https://example.com/"
                ]
            ),
            (
                "https://private-redirect.example.com/start",
                [
                    "https://internal.example.com/secret",
                    "https://private-redirect.example.com/",
                    "https://private-redirect.example.com/favicon.ico",
                    "https://example.com/"
                ]
            )
        ]

        for testCase in failingCases {
            _ = recorder.takeAll()
            let result = await fetcher.fetchMetadata(for: testCase.url)
            let requested = recorder.takeAll()
            XCTAssertNil(result, "Expected nil metadata for \(testCase.url)")
            XCTAssertEqual(requested, [testCase.url], "Expected only primary request for \(testCase.url), got \(requested)")
            for forbidden in testCase.forbidden {
                XCTAssertFalse(requested.contains(forbidden), "Unexpected fallback/blocked request \(forbidden) for \(testCase.url)")
            }
        }

        _ = recorder.takeAll()
        let fallbackResult = await fetcher.fetchMetadata(for: "https://sub.example.com/deep/page")
        let fallbackSuccess = try XCTUnwrap(fallbackResult)
        let fallbackRequests = recorder.takeAll()
        XCTAssertEqual(fallbackSuccess.pageTitle, "Deep Page")
        XCTAssertNotNil(fallbackSuccess.previewImageData)
        XCTAssertNotNil(fallbackSuccess.faviconData)
        XCTAssertTrue(fallbackRequests.contains("https://sub.example.com/"))
    }

    func testMixedContentSubresourcesSkippedAndImageMIMEValidatedAtHeaders() async throws {
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType(nil))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType(""))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType("image/png"))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType("image/jpeg"))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType("image/webp"))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType("image/x-icon"))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType("application/octet-stream"))
        XCTAssertTrue(LinkMetadataFetcher.isAllowedImageMIMEType("binary/octet-stream"))
        XCTAssertFalse(LinkMetadataFetcher.isAllowedImageMIMEType("text/html"))
        XCTAssertFalse(LinkMetadataFetcher.isAllowedImageMIMEType("image/svg+xml"))
        XCTAssertFalse(LinkMetadataFetcher.isAllowedImageMIMEType("image/svg+xml; charset=utf-8"))
        XCTAssertFalse(LinkMetadataFetcher.isAllowedImageMIMEType("application/pdf"))

        let previewPNG = makeTestPNG(width: 40, height: 24)
        let validPNGServedAsHTML = previewPNG
        let faviconPNG = makeTestPNG(width: 16, height: 16)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.protocolClasses = [MockLinkURLProtocol.self]

        let recorder = MockRequestRecorder()

        MockLinkURLProtocol.setHandler { request in
            guard let url = request.url else {
                return .error(URLError(.badURL))
            }
            recorder.record(url.absoluteString)
            switch url.absoluteString {
            case "https://mixed.example.com/article":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"""
                    <html><head>
                      <title>Mixed Page</title>
                      <meta property="og:image" content="http://cdn.example.com/insecure-og.png">
                      <link rel="icon" href="http://cdn.example.com/insecure-icon.png">
                      <link rel="icon" href="https://mixed.example.com/safe-icon.png">
                    </head></html>
                    """#.utf8)]
                )
            case "http://cdn.example.com/insecure-og.png",
                 "http://cdn.example.com/insecure-icon.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [previewPNG])
            case "https://mixed.example.com/safe-icon.png":
                return .response(statusCode: 200, mimeType: "image/png", chunks: [faviconPNG])
            case "http://plain.example.com/article":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><title>Plain HTTP</title><meta property="og:image" content="http://cdn.example.com/insecure-og.png"></head></html>"#.utf8)]
                )
            case "https://mime-html.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><title>HTML Image</title><meta property="og:image" content="https://mime-html.example.com/og.png"></head></html>"#.utf8)]
                )
            case "https://mime-html.example.com/og.png":
                return .response(statusCode: 200, mimeType: "text/html", chunks: [validPNGServedAsHTML])
            case "https://mime-svg.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><title>SVG Image</title><meta property="og:image" content="https://mime-svg.example.com/og.svg"></head></html>"#.utf8)]
                )
            case "https://mime-svg.example.com/og.svg":
                return .response(statusCode: 200, mimeType: "image/svg+xml", chunks: [previewPNG])
            case "https://mime-octet.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<html><head><title>Octet Image</title><meta property="og:image" content="https://mime-octet.example.com/raw"></head></html>"#.utf8)]
                )
            case "https://mime-octet.example.com/raw":
                return .response(statusCode: 200, mimeType: "application/octet-stream", chunks: [previewPNG])
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )

        _ = recorder.takeAll()
        let mixedResult = await fetcher.fetchMetadata(for: "https://mixed.example.com/article")
        let mixed = try XCTUnwrap(mixedResult)
        let mixedRequests = recorder.takeAll()
        XCTAssertEqual(mixed.pageTitle, "Mixed Page")
        XCTAssertNil(mixed.previewImageData)
        XCTAssertNotNil(mixed.faviconData)
        XCTAssertFalse(mixedRequests.contains("http://cdn.example.com/insecure-og.png"))
        XCTAssertFalse(mixedRequests.contains("http://cdn.example.com/insecure-icon.png"))
        XCTAssertTrue(mixedRequests.allSatisfy { $0.hasPrefix("https://") })

        let plainResult = await fetcher.fetchMetadata(for: "http://plain.example.com/article")
        let plain = try XCTUnwrap(plainResult)
        XCTAssertEqual(plain.pageTitle, "Plain HTTP")
        XCTAssertNotNil(plain.previewImageData)

        let mimeHTMLResult = await fetcher.fetchMetadata(for: "https://mime-html.example.com/")
        let mimeHTML = try XCTUnwrap(mimeHTMLResult)
        XCTAssertEqual(mimeHTML.pageTitle, "HTML Image")
        XCTAssertNil(mimeHTML.previewImageData)

        let mimeSVGResult = await fetcher.fetchMetadata(for: "https://mime-svg.example.com/")
        let mimeSVG = try XCTUnwrap(mimeSVGResult)
        XCTAssertEqual(mimeSVG.pageTitle, "SVG Image")
        XCTAssertNil(mimeSVG.previewImageData)

        let mimeOctetResult = await fetcher.fetchMetadata(for: "https://mime-octet.example.com/")
        let mimeOctet = try XCTUnwrap(mimeOctetResult)
        XCTAssertEqual(mimeOctet.pageTitle, "Octet Image")
        XCTAssertNotNil(mimeOctet.previewImageData)
    }

    // MARK: - Transient and permanent asset failures

    private static let assetPageURL = "https://assets.example.com/page"
    private static let assetImageURL = "https://img.example.com/og.png"
    private static let assetIconURL = "https://assets.example.com/icon.png"

    /// Serves a page with one `og:image` and one declared icon. `/favicon.ico` answers 404.
    private func fetchAssetPage(
        imageURL: String = LinkMetadataAndVisionTests.assetImageURL,
        image: MockLinkURLProtocol.Action,
        icon: MockLinkURLProtocol.Action,
        resolveHostAddresses: @escaping @Sendable (String) -> [String] = { _ in ["93.184.216.34"] },
        dnsLookupTimeoutSeconds: TimeInterval = 5
    ) async throws -> LinkMetadataResult {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.protocolClasses = [MockLinkURLProtocol.self]
        let html = #"<html><head><title>Assets</title><meta property="og:image" content="\#(imageURL)"><link rel="icon" href="/icon.png"></head></html>"#
        MockLinkURLProtocol.setHandler { request in
            switch request.url?.absoluteString {
            case Self.assetPageURL:
                return .response(statusCode: 200, mimeType: "text/html", chunks: [Data(html.utf8)])
            case imageURL:
                return image
            case Self.assetIconURL:
                return icon
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }
        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: resolveHostAddresses,
            dnsLookupTimeoutSeconds: dnsLookupTimeoutSeconds
        )
        let result = await fetcher.fetchMetadata(for: Self.assetPageURL)
        return try XCTUnwrap(result)
    }

    private func pngResponse(width: Int = 32, height: Int = 24) -> MockLinkURLProtocol.Action {
        .response(statusCode: 200, mimeType: "image/png", chunks: [makeTestPNG(width: width, height: height)])
    }

    func testTransientAssetFailuresAreReportedForRetry() async throws {
        let failures: [(String, MockLinkURLProtocol.Action)] = [
            ("HTTP 503", .response(statusCode: 503, mimeType: "text/plain", chunks: [Data("busy".utf8)])),
            ("timeout", .error(URLError(.timedOut))),
            ("connection lost", .error(URLError(.networkConnectionLost)))
        ]
        for (name, failure) in failures {
            let result = try await fetchAssetPage(image: failure, icon: pngResponse())
            XCTAssertTrue(result.hasTransientAssetFailure, name)
            XCTAssertNil(result.previewImageData, name)
            XCTAssertNotNil(result.faviconData, name)

            let iconResult = try await fetchAssetPage(image: pngResponse(), icon: failure)
            XCTAssertTrue(iconResult.hasTransientAssetFailure, "favicon: \(name)")
            XCTAssertNotNil(iconResult.previewImageData, name)
        }

        let unresolved = try await fetchAssetPage(
            image: pngResponse(),
            icon: pngResponse(),
            resolveHostAddresses: { $0 == "img.example.com" ? [] : ["93.184.216.34"] }
        )
        XCTAssertTrue(unresolved.hasTransientAssetFailure)
        XCTAssertNil(unresolved.previewImageData)

        let releaseSlowDNS = DispatchSemaphore(value: 0)
        defer { releaseSlowDNS.signal() }
        let slowDNS = try await fetchAssetPage(
            image: pngResponse(),
            icon: pngResponse(),
            resolveHostAddresses: { host in
                if host == "img.example.com" {
                    _ = releaseSlowDNS.wait(timeout: .now() + 5)
                }
                return ["93.184.216.34"]
            },
            dnsLookupTimeoutSeconds: 0.08
        )
        releaseSlowDNS.signal()
        XCTAssertTrue(slowDNS.hasTransientAssetFailure)

        let unresolvedRedirect = try await fetchAssetPage(
            image: .redirect(to: "https://cdn.example.com/og.png"),
            icon: pngResponse(),
            resolveHostAddresses: { $0 == "cdn.example.com" ? [] : ["93.184.216.34"] }
        )
        XCTAssertTrue(unresolvedRedirect.hasTransientAssetFailure)

        // A title-less page whose assets fail transiently must still report the failure
        // so callers persist retry state instead of retrying forever.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/page":
                let html = #"<html><head><meta property="og:image" content="https://img.example.com/og.png"></head></html>"#
                return .response(statusCode: 200, mimeType: "text/html", chunks: [Data(html.utf8)])
            default:
                return .response(statusCode: 503, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }
        let titlelessFetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )
        let fetchedTitleless = await titlelessFetcher.fetchMetadata(for: Self.assetPageURL)
        let titleless = try XCTUnwrap(fetchedTitleless)
        XCTAssertTrue(titleless.isEmpty)
        XCTAssertTrue(titleless.hasTransientAssetFailure)
    }

    func testFaviconFallbackSuccessHidesTransientCandidateFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        let icon = pngResponse(width: 16, height: 16)
        MockLinkURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/page":
                let html = #"<html><head><title>Icons</title><link rel="icon" href="/icon.png"></head></html>"#
                return .response(statusCode: 200, mimeType: "text/html", chunks: [Data(html.utf8)])
            case "/icon.png":
                return .response(statusCode: 500, mimeType: "text/plain", chunks: [])
            case "/favicon.ico":
                return icon
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }
        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )
        let fetched = await fetcher.fetchMetadata(for: Self.assetPageURL)
        let result = try XCTUnwrap(fetched)
        XCTAssertNotNil(result.faviconData)
        XCTAssertFalse(result.hasTransientAssetFailure)
    }

    func testPermanentAssetRejectionsAreNotRetried() async throws {
        let store = HistoryStore(directoryURL: try makeDirectory())
        let link = try recordAssetLink(in: store)
        let oversized = Data(repeating: 0xAA, count: BuferConstants.maxLinkPreviewImageBytes + 1)
        let rejections: [(String, String, MockLinkURLProtocol.Action)] = [
            ("HTTP 404", Self.assetImageURL, .response(statusCode: 404, mimeType: "text/plain", chunks: [])),
            ("wrong MIME type", Self.assetImageURL, .response(statusCode: 200, mimeType: "text/html", chunks: [makeTestPNG()])),
            ("undecodable", Self.assetImageURL, .response(statusCode: 200, mimeType: "image/png", chunks: [Data("junk".utf8)])),
            ("oversized", Self.assetImageURL, .response(statusCode: 200, mimeType: "image/png", chunks: [oversized])),
            ("private address", "https://127.0.0.1/og.png", pngResponse()),
            ("private DNS answer", "https://private.example.com/og.png", pngResponse()),
            ("private redirect", Self.assetImageURL, .redirect(to: "https://private.example.com/og.png"))
        ]
        for (name, imageURL, action) in rejections {
            let result = try await fetchAssetPage(
                imageURL: imageURL,
                image: action,
                icon: pngResponse(),
                resolveHostAddresses: { $0 == "private.example.com" ? ["10.0.0.1"] : ["93.184.216.34"] }
            )
            XCTAssertFalse(result.hasTransientAssetFailure, name)
            XCTAssertNil(result.previewImageData, name)
            let metadata = try storeResult(result, for: link, in: store)
            XCTAssertNil(metadata.partialRetryCount, name)
            XCTAssertFalse(metadata.needsRefresh, name)
        }
    }

    func testLaterSuccessfulFetchCompletesPartialLinkMetadata() async throws {
        let store = HistoryStore(directoryURL: try makeDirectory())
        let link = try recordAssetLink(in: store)
        let failure = MockLinkURLProtocol.Action.response(statusCode: 502, mimeType: "text/plain", chunks: [])

        let partial = try storeResult(
            try await fetchAssetPage(image: failure, icon: pngResponse()),
            for: link,
            in: store
        )
        XCTAssertEqual(partial.partialRetryCount, 1)
        XCTAssertTrue(partial.needsRefresh)
        XCTAssertNil(partial.previewImageFilename)
        let faviconName = try XCTUnwrap(partial.faviconFilename)

        let stillPartial = try storeResult(
            try await fetchAssetPage(image: failure, icon: failure),
            for: link,
            in: store
        )
        XCTAssertEqual(stillPartial.partialRetryCount, 2)
        XCTAssertTrue(stillPartial.needsRefresh)
        XCTAssertEqual(stillPartial.faviconFilename, faviconName)

        let complete = try storeResult(
            try await fetchAssetPage(image: pngResponse(), icon: pngResponse()),
            for: link,
            in: store
        )
        XCTAssertNil(complete.partialRetryCount)
        XCTAssertFalse(complete.needsRefresh)
        XCTAssertNotNil(complete.previewImageFilename)
    }

    private func recordAssetLink(in store: HistoryStore) throws -> ClipboardItem {
        try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: Self.assetPageURL, urlString: Self.assetPageURL),
                config: .default,
                now: fixedDate()
            )
        )
    }

    private func storeResult(
        _ result: LinkMetadataResult,
        for link: ClipboardItem,
        in store: HistoryStore
    ) throws -> LinkPreviewMetadata {
        let updated = try store.updateLinkMetadata(
            id: link.id,
            pageTitle: result.pageTitle,
            previewImageData: result.previewImageData,
            faviconData: result.faviconData,
            hasTransientAssetFailure: result.hasTransientAssetFailure,
            fetchedAt: fixedDate()
        )
        return try XCTUnwrap(updated?.linkMetadata)
    }

    // MARK: - Vision offline OCR & QR

    func testVisionRejectsPixelBombPNGWithoutDecodingAndDownsamplesWideImages() throws {
        let dimensionBomb = makeCraftedHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertLessThan(dimensionBomb.count, 1024)
        XCTAssertNil(VisionImageExtractor.decodeCGImage(from: dimensionBomb))
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: dimensionBomb))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: dimensionBomb))

        let pixelCountBomb = makeCraftedHeaderPNG(width: 10_000, height: 10_000)
        XCTAssertLessThan(pixelCountBomb.count, 1024)
        XCTAssertNil(VisionImageExtractor.decodeCGImage(from: pixelCountBomb))
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: pixelCountBomb))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: pixelCountBomb))

        let wideBomb = makeCraftedHeaderPNG(width: 20_000, height: 4)
        XCTAssertLessThan(wideBomb.count, 1024)
        XCTAssertNil(VisionImageExtractor.decodeCGImage(from: wideBomb))
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: wideBomb))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: wideBomb))

        let widePNG = makeTestPNG(width: 4400, height: 160)
        let bounded = try XCTUnwrap(BuferImageCodec.decodeBoundedImage(from: widePNG, maxPixelSize: 4096))
        XCTAssertLessThanOrEqual(bounded.width, 4096)
        XCTAssertLessThanOrEqual(bounded.height, 4096)
    }

    func testVisionDetectsQRCodeOffline() throws {
        let payload = "https://bufer.gotacat.dev/qr-check"
        let qrPNG = try makeQRCodePNG(for: payload)
        let detected = VisionImageExtractor.detectQRCodeSync(from: qrPNG)
        XCTAssertEqual(detected, payload)
    }

    func testVisionRecognizesHighContrastTextOffline() throws {
        let textPNG = try makeTextImagePNG("HELLO BUFER 2026")
        let recognized = try XCTUnwrap(VisionImageExtractor.recognizeTextSync(from: textPNG))
        XCTAssertTrue(
            recognized.uppercased().contains("BUFER"),
            "Expected OCR to recognize 'BUFER', got: \(recognized)"
        )
    }

    func testVisionPreservesSingleLetterWordsAndCyrillicWhileStrippingMenuIcons() throws {
        let prosePNG = try makeMultilineProseImagePNG([
            "A quick brown fox",
            "I am a developer",
            "С новым годом",
            "• Regular bullet"
        ])
        let prose = try XCTUnwrap(VisionImageExtractor.recognizeTextSync(from: prosePNG))
        XCTAssertTrue(prose.contains("A quick brown fox"), "Unexpected prose OCR: \(prose)")
        XCTAssertTrue(prose.contains("I am a developer"), "Unexpected prose OCR: \(prose)")
        XCTAssertTrue(prose.contains("С новым годом"), "Unexpected Cyrillic OCR: \(prose)")
        XCTAssertTrue(prose.contains("Regular bullet"), "Unexpected bullet OCR: \(prose)")

        let iconMenuPNG = try makeIconMenuImagePNG([
            "Save as File...",
            "Copy Text from Image",
            "Delete Entry"
        ])
        let menuText = try XCTUnwrap(VisionImageExtractor.recognizeTextSync(from: iconMenuPNG))
        let menuLines = menuText.split(separator: "\n").map(String.init)
        XCTAssertTrue(menuLines.contains("Save as File..."), "Expected clean line without leading icon, got: \(menuLines)")
        XCTAssertTrue(menuLines.contains("Copy Text from Image"), "Expected clean line without leading icon, got: \(menuLines)")
        XCTAssertTrue(menuLines.contains("Delete Entry"), "Expected clean line without leading icon, got: \(menuLines)")
    }

    func testVisionCancelledExtractTextAndExtractQRCodeReturnNil() async throws {
        let extractor = VisionImageExtractor()
        let textPNG = try makeTextImagePNG("CANCELLED OCR 2026")
        let qrPNG = try makeQRCodePNG(for: "https://bufer.gotacat.dev/cancelled-qr")

        let cancelledTextTask = Task<String?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await extractor.extractText(from: textPNG)
        }
        let cancelledText = await cancelledTextTask.value
        XCTAssertNil(cancelledText)

        let cancelledQRTask = Task<String?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await extractor.extractQRCode(from: qrPNG)
        }
        let cancelledQR = await cancelledQRTask.value
        XCTAssertNil(cancelledQR)

        let inFlightTextTask = Task<String?, Never> {
            await extractor.extractText(from: textPNG)
        }
        inFlightTextTask.cancel()
        let inFlightText = await inFlightTextTask.value
        XCTAssertNil(inFlightText)

        let inFlightQRTask = Task<String?, Never> {
            await extractor.extractQRCode(from: qrPNG)
        }
        inFlightQRTask.cancel()
        let inFlightQR = await inFlightQRTask.value
        XCTAssertNil(inFlightQR)
    }

    func testVisionOCRRespectsEXIF90DegreeRotatedJPEG() throws {
        let uprightPNG = try makeTextImagePNG("UPRIGHT PNG")
        let decodedUpright = try XCTUnwrap(VisionImageExtractor.decodeCGImage(from: uprightPNG))
        XCTAssertGreaterThan(decodedUpright.width, decodedUpright.height)

        let rotatedJPEG = try makeRotatedEXIFTextJPEG("EXIF ROTATED 2026", orientation: .right)
        let decoded = try XCTUnwrap(VisionImageExtractor.decodeCGImage(from: rotatedJPEG))
        XCTAssertGreaterThan(decoded.width, decoded.height)

        let recognized = try XCTUnwrap(VisionImageExtractor.recognizeTextSync(from: rotatedJPEG))
        let uppercased = recognized.uppercased()
        XCTAssertTrue(
            uppercased.contains("EXIF") && uppercased.contains("2026"),
            "Expected EXIF-rotated OCR to recognize 'EXIF ROTATED 2026', got: \(recognized)"
        )
    }

    func testVisionOCRRecognizesMixedCyrillicAndLatinAndResolvesLanguageHints() throws {
        let resolved = VisionImageExtractor.resolvedRecognitionLanguages(
            preferredLanguages: ["fr-FR", "en-GB", "zz-ZZ"],
            supportedLanguages: ["en-US", "fr-FR", "ru-RU", "de-DE"]
        )
        XCTAssertEqual(resolved, ["fr-FR", "en-US", "ru-RU"])

        let resolvedRuFirst = VisionImageExtractor.resolvedRecognitionLanguages(
            preferredLanguages: ["ru", "en"],
            supportedLanguages: ["en-US", "ru-RU"]
        )
        XCTAssertEqual(resolvedRuFirst, ["ru-RU", "en-US"])

        let mixedPNG = try makeTextImagePNG("Настройки Settings 2026", width: 640, height: 140, fontSize: 38)
        let recognized = try XCTUnwrap(VisionImageExtractor.recognizeTextSync(from: mixedPNG))
        XCTAssertTrue(
            recognized.contains("Настройки"),
            "Expected Cyrillic word 'Настройки' in OCR result, got: \(recognized)"
        )
        XCTAssertTrue(
            recognized.contains("Settings"),
            "Expected Latin word 'Settings' in OCR result, got: \(recognized)"
        )
        XCTAssertTrue(
            recognized.contains("2026"),
            "Expected '2026' in OCR result, got: \(recognized)"
        )
    }

    func testLeadingTokenBoundaryHelperUsesExactIndexSlices() throws {
        XCTAssertNil(VisionImageExtractor.extractLeadingTokenParts(from: "1. Item"))
        XCTAssertNil(VisionImageExtractor.extractLeadingTokenParts(from: "   1.   Item  "))
        XCTAssertNil(VisionImageExtractor.extractLeadingTokenParts(from: "SingleWord"))
        XCTAssertNil(VisionImageExtractor.extractLeadingTokenParts(from: "• A"))
        XCTAssertNil(VisionImageExtractor.extractLeadingTokenParts(from: "   \n  "))

        let bullet = "• Item"
        let bulletParts = try XCTUnwrap(VisionImageExtractor.extractLeadingTokenParts(from: bullet))
        XCTAssertEqual(bulletParts.trimmed, "• Item")
        XCTAssertEqual(bulletParts.firstToken, "•")
        XCTAssertEqual(bulletParts.rest, "Item")
        XCTAssertEqual(bulletParts.nextWord, "Item")
        XCTAssertEqual(String(bullet[bulletParts.firstTokenRange]), "•")
        XCTAssertEqual(String(bullet[bulletParts.nextWordRange]), "Item")

        let padded = "   •   Item details  \n"
        let paddedParts = try XCTUnwrap(VisionImageExtractor.extractLeadingTokenParts(from: padded))
        XCTAssertEqual(paddedParts.trimmed, "•   Item details")
        XCTAssertEqual(paddedParts.firstToken, "•")
        XCTAssertEqual(paddedParts.rest, "Item details")
        XCTAssertEqual(paddedParts.nextWord, "Item")
        XCTAssertEqual(String(padded[paddedParts.firstTokenRange]), "•")
        XCTAssertEqual(String(padded[paddedParts.nextWordRange]), "Item")

        let repeated = "  C Copy C"
        let repeatedParts = try XCTUnwrap(VisionImageExtractor.extractLeadingTokenParts(from: repeated))
        XCTAssertEqual(String(repeated[repeatedParts.firstTokenRange]), "C")
        XCTAssertEqual(String(repeated[repeatedParts.nextWordRange]), "Copy")
        XCTAssertEqual(repeated.distance(from: repeated.startIndex, to: repeatedParts.firstTokenRange.lowerBound), 2)
        XCTAssertEqual(repeated.distance(from: repeated.startIndex, to: repeatedParts.nextWordRange.lowerBound), 4)
    }

    func testVisionOrdersMultipleQRCodesTopToBottomThenLeftToRight() throws {
        let scrambled: [(payload: String, boundingBox: CGRect)] = [
            ("BR", CGRect(x: 0.60, y: 0.10, width: 0.25, height: 0.25)),
            ("TR", CGRect(x: 0.60, y: 0.61, width: 0.25, height: 0.25)),
            ("BL", CGRect(x: 0.10, y: 0.09, width: 0.25, height: 0.25)),
            ("TL", CGRect(x: 0.10, y: 0.60, width: 0.25, height: 0.25)),
            ("TL", CGRect(x: 0.11, y: 0.60, width: 0.25, height: 0.25))
        ]
        XCTAssertEqual(
            VisionImageExtractor.orderedQRPayloads(from: scrambled),
            ["TL", "TR", "BL", "BR"]
        )

        let gridPNG = try makeMultiQRCodeGridPNG(
            topLeft: "QR-1-TL",
            topRight: "QR-2-TR",
            bottomLeft: "QR-3-BL",
            bottomRight: "QR-4-BR"
        )
        let detected = try XCTUnwrap(VisionImageExtractor.detectQRCodeSync(from: gridPNG))
        XCTAssertEqual(detected, "QR-1-TL\nQR-2-TR\nQR-3-BL\nQR-4-BR")
    }

    // MARK: - Additional LinkMetadataFetcher & VisionImageExtractor edge cases

    func testHTMLMetadataParserHandlesMalformedCommentsUnterminatedBlocksQuotesAndEntities() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.org/post"))

        let unterminatedCommentHTML = """
        <html><head>
          <meta property="og:title" content="Before &amp; Unterminated &#x2605;">
          <!-- <meta property="og:image" content="/should-not-parse.png">
          <title>Inside Unterminated Comment</title>
        </head></html>
        """
        let parsedUnterminated = LinkHTMLParser.parseHTMLMetadata(unterminatedCommentHTML, baseURL: baseURL)
        XCTAssertEqual(parsedUnterminated.title, "Before & Unterminated ★")
        XCTAssertNil(parsedUnterminated.previewImageURL)

        let quotedAngleHTML = """
        <html><head>
          <!-- one --><!-- two -->
          <meta property="og:title" content="A > B &#169; &notanentity; &#xZZ;">
          <meta property="og:image" content="https://cdn.example.org/pic.png?a=1&amp;b=2">
          <script>const unclosed = '<title>Bad</title>';
        </head></html>
        """
        let parsedQuoted = LinkHTMLParser.parseHTMLMetadata(quotedAngleHTML, baseURL: baseURL)
        XCTAssertEqual(parsedQuoted.title, "A > B © &notanentity; &#xZZ;")
        XCTAssertEqual(parsedQuoted.previewImageURL?.absoluteString, "https://cdn.example.org/pic.png?a=1&b=2")
    }

    func testHTMLMetadataParserIgnoresEmbeddedTagsInsideTitleAndQuotedAttributes() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.org/article"))

        let titleWithFakeTagsHTML = """
        <html><head>
          <title>Docs for <meta property="og:title" content="Wrong Title"> <meta property="og:image" content="/wrong-title.png"> <link rel="icon" type="image/png" href="/wrong-title-icon.png"> &amp; more</title>
          <meta property="og:image" content="/real-after-title.png">
          <link rel="icon" type="image/png" href="/real-after-title-icon.png">
        </head></html>
        """
        let parsedTitle = LinkHTMLParser.parseHTMLMetadata(titleWithFakeTagsHTML, baseURL: baseURL)
        XCTAssertEqual(
            parsedTitle.title,
            #"Docs for <meta property="og:title" content="Wrong Title"> <meta property="og:image" content="/wrong-title.png"> <link rel="icon" type="image/png" href="/wrong-title-icon.png"> & more"#
        )
        XCTAssertEqual(parsedTitle.previewImageURL?.absoluteString, "https://example.org/real-after-title.png")
        XCTAssertEqual(
            parsedTitle.faviconURLs.map(\.absoluteString),
            ["https://example.org/real-after-title-icon.png", "https://example.org/favicon.ico"]
        )

        let titleOnlyWithFakeTagsHTML = """
        <html><head>
          <title>Real Title with <meta property="og:title" content="Wrong"> <meta property="og:image" content="/bad.png"> <link rel="icon" href="/bad.png"></title>
        </head></html>
        """
        let parsedTitleOnly = LinkHTMLParser.parseHTMLMetadata(titleOnlyWithFakeTagsHTML, baseURL: baseURL)
        XCTAssertEqual(
            parsedTitleOnly.title,
            #"Real Title with <meta property="og:title" content="Wrong"> <meta property="og:image" content="/bad.png"> <link rel="icon" href="/bad.png">"#
        )
        XCTAssertNil(parsedTitleOnly.previewImageURL)
        XCTAssertEqual(parsedTitleOnly.faviconURLs.map(\.absoluteString), ["https://example.org/favicon.ico"])

        let quotedAttrFakeTagsHTML = """
        <html><head>
          <meta name="description" content="Example <meta property='og:title' content='Wrong Double'> <meta property='og:image' content='/wrong-double.png'> <link rel='icon' href='/wrong-double-icon.png'> </head>">
          <div data-snippet='<meta property="og:title" content="Wrong Single"><meta property="og:image" content="/wrong-single.png"><link rel="apple-touch-icon" href="/wrong-apple.png">'></div>
          <meta property="og:title" content="Real OG Title">
          <meta property="og:image" content="/real-og.png">
          <link rel="icon" type="image/png" href="/real-icon.png">
        </head></html>
        """
        let parsedQuotedAttr = LinkHTMLParser.parseHTMLMetadata(quotedAttrFakeTagsHTML, baseURL: baseURL)
        XCTAssertEqual(parsedQuotedAttr.title, "Real OG Title")
        XCTAssertEqual(parsedQuotedAttr.previewImageURL?.absoluteString, "https://example.org/real-og.png")
        XCTAssertEqual(
            parsedQuotedAttr.faviconURLs.map(\.absoluteString),
            ["https://example.org/real-icon.png", "https://example.org/favicon.ico"]
        )
    }

    func testHTMLMetadataParserHandlesQuotesInUnquotedAttributesAndQuotedAngleBrackets() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.org/books"))

        let unquotedApostropheHTML = """
        <html><head>
          <meta name=author content=O'Reilly>
          <meta property="og:title" content="Real Title">
          <meta property="og:image" content="/cover.png">
          <link rel="icon" type="image/png" href="/icon.png">
        </head></html>
        """
        let parsedApostrophe = LinkHTMLParser.parseHTMLMetadata(unquotedApostropheHTML, baseURL: baseURL)
        XCTAssertEqual(parsedApostrophe.title, "Real Title")
        XCTAssertEqual(parsedApostrophe.previewImageURL?.absoluteString, "https://example.org/cover.png")
        XCTAssertEqual(
            parsedApostrophe.faviconURLs.map(\.absoluteString),
            ["https://example.org/icon.png", "https://example.org/favicon.ico"]
        )

        let unquotedWithLaterQuotedApostropheHTML = """
        <html><head>
          <meta name=author content=O'Reilly>
          <meta property="og:title" content="It's a test">
          <meta property="og:image" content="/card.png">
          <link rel="icon" type="image/png" href="/fav.png">
        </head><body><meta property="og:title" content="Body Title"></body></html>
        """
        let parsedLaterApostrophe = LinkHTMLParser.parseHTMLMetadata(unquotedWithLaterQuotedApostropheHTML, baseURL: baseURL)
        XCTAssertEqual(parsedLaterApostrophe.title, "It's a test")
        XCTAssertEqual(parsedLaterApostrophe.previewImageURL?.absoluteString, "https://example.org/card.png")
        XCTAssertEqual(
            parsedLaterApostrophe.faviconURLs.map(\.absoluteString),
            ["https://example.org/fav.png", "https://example.org/favicon.ico"]
        )

        let unquotedDoubleQuoteAndQuotedGTHtml = """
        <html><head>
          <meta name=publisher content=A"B>
          <meta name="expr" content="left > right">
          <meta property="og:title" content='She said "A > B"'>
          <meta property="og:image" content="/quoted-gt.png">
          <link rel="icon" type="image/png" href="/quoted-gt-icon.png">
        </head></html>
        """
        let parsedDoubleQuote = LinkHTMLParser.parseHTMLMetadata(unquotedDoubleQuoteAndQuotedGTHtml, baseURL: baseURL)
        XCTAssertEqual(parsedDoubleQuote.title, #"She said "A > B""#)
        XCTAssertEqual(parsedDoubleQuote.previewImageURL?.absoluteString, "https://example.org/quoted-gt.png")
        XCTAssertEqual(
            parsedDoubleQuote.faviconURLs.map(\.absoluteString),
            ["https://example.org/quoted-gt-icon.png", "https://example.org/favicon.ico"]
        )
    }

    func testHTMLMetadataParserHandlesCombiningMarksAfterDelimitersAndUnknownCharsetFallback() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.org/unicode"))

        let combiningAfterCommentHTML = """
        <html><head>
          <!--\u{0301} <meta property="og:title" content="Wrong"> -->\u{0301}
          <script>\u{0301}const x = '<meta property="og:title" content="WrongJS">';</script>\u{0301}
          <style>\u{0301}/* <meta property="og:image" content="/wrong.png"> */</style>\u{0301}
          <meta property="og:title" content="\u{0301}Combining Safe Title">\u{0301}
          <meta property="og:image" content="/unicode.png">
        </head></html>
        """
        let parsedCombining = LinkHTMLParser.parseHTMLMetadata(combiningAfterCommentHTML, baseURL: baseURL)
        XCTAssertEqual(parsedCombining.title, "\u{0301}Combining Safe Title")
        XCTAssertEqual(parsedCombining.previewImageURL?.absoluteString, "https://example.org/unicode.png")

        let utf8WithUnknownMetaCharset = Data(
            #"<html><head><meta charset="x-unknown-bogus-charset"><title>Привет Fallback</title></head></html>"#.utf8
        )
        let decodedFromInvalidHeader = try XCTUnwrap(
            LinkHTMLParser.decodeHTMLString(from: utf8WithUnknownMetaCharset, encodingName: "x-invalid-http-charset")
        )
        XCTAssertEqual(
            LinkHTMLParser.parseHTMLMetadata(decodedFromInvalidHeader, baseURL: baseURL).title,
            "Привет Fallback"
        )

        let decodedFromUnknownMeta = try XCTUnwrap(
            LinkHTMLParser.decodeHTMLString(from: utf8WithUnknownMetaCharset, encodingName: nil)
        )
        XCTAssertEqual(
            LinkHTMLParser.parseHTMLMetadata(decodedFromUnknownMeta, baseURL: baseURL).title,
            "Привет Fallback"
        )
    }

    func testFetchMetadataAbortsOnOversizedExpectedContentLengthAndRejectsDNSRebindingMetrics() async throws {
        let tinyPNG = makeTestPNG(width: 20, height: 16)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.protocolClasses = [MockLinkURLProtocol.self]

        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )

        MockLinkURLProtocol.setHandler { request in
            guard let url = request.url else {
                return .error(URLError(.badURL))
            }
            switch url.absoluteString {
            case "https://declared-oversized.example.com/":
                // HTML response with Content-Length > maxLinkHTMLBytes should still stream until </head>
                let html = Data(#"<html><head><title>Large Page</title><meta property="og:image" content="https://declared-oversized.example.com/og.png"><link rel="icon" href="/favicon.png"></head><body>rest</body></html>"#.utf8)
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [html],
                    declaredContentLength: Int64(BuferConstants.maxLinkHTMLBytes + 4_000_000)
                )
            case "https://declared-oversized.example.com/og.png":
                return .response(
                    statusCode: 200,
                    mimeType: "image/png",
                    chunks: [tinyPNG],
                    declaredContentLength: Int64(BuferConstants.maxLinkPreviewImageBytes + 1)
                )
            case "https://declared-oversized.example.com/favicon.png":
                return .response(
                    statusCode: 200,
                    mimeType: "image/png",
                    chunks: [tinyPNG],
                    declaredContentLength: Int64(BuferConstants.maxFaviconBytes + 1)
                )
            case "https://rebind-v4.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Rebound V4</title></head></html>".utf8)],
                    remoteAddressMetrics: (delegate: fetcher.redirectDelegate, address: "127.0.0.1")
                )
            case "https://rebind-v6.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Rebound V6</title></head></html>".utf8)],
                    remoteAddressMetrics: (delegate: fetcher.redirectDelegate, address: "::1")
                )
            case "https://rebind-nat64.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Rebound NAT64</title></head></html>".utf8)],
                    remoteAddressMetrics: (delegate: fetcher.redirectDelegate, address: "64:ff9b::127.0.0.1")
                )
            case "https://public-metrics.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Public Metrics OK</title></head></html>".utf8)],
                    remoteAddressMetrics: (delegate: fetcher.redirectDelegate, address: "93.184.216.34")
                )
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }

        let declaredRaw = await fetcher.fetchMetadata(for: "https://declared-oversized.example.com/")
        let declaredResult = try XCTUnwrap(declaredRaw)
        XCTAssertEqual(declaredResult.pageTitle, "Large Page")
        XCTAssertNil(declaredResult.previewImageData)
        XCTAssertNil(declaredResult.faviconData)

        let rebindV4 = await fetcher.fetchMetadata(for: "https://rebind-v4.example.com/")
        XCTAssertNil(rebindV4)

        let rebindV6 = await fetcher.fetchMetadata(for: "https://rebind-v6.example.com/")
        XCTAssertNil(rebindV6)

        let rebindNAT64 = await fetcher.fetchMetadata(for: "https://rebind-nat64.example.com/")
        XCTAssertNil(rebindNAT64)

        let publicMetricsRaw = await fetcher.fetchMetadata(for: "https://public-metrics.example.com/")
        let publicMetrics = try XCTUnwrap(publicMetricsRaw)
        XCTAssertEqual(publicMetrics.pageTitle, "Public Metrics OK")
    }

    func testHTMLParserStripsManyAdjacentEmptyBlocksQuickly() throws {
        let blocks = String(repeating: "<!----><script></script>", count: 20_000)
        let html = "\(blocks)<title>After blocks</title>" // Blocks come first: nothing has been copied to the output yet.
        let clock = ContinuousClock()
        var title: String?
        let elapsed = clock.measure {
            title = LinkHTMLParser.parseHTMLMetadata(html, baseURL: URL(string: "https://example.com/")!).title
        }
        XCTAssertEqual(title, "After blocks")
        XCTAssertLessThan(elapsed, .seconds(3))
    }

    func testHTMLEntityDecodingMapsNBSPToSpaceAndKeepsInvalidCodePoints() {
        XCTAssertEqual(
            LinkHTMLParser.decodeHTMLEntities("&LAQUO;a&nbsp;b&#160;c&raquo; &Middot; &#0;&#xD800;&unknown;"),
            "«a b c» · &#0;&#xD800;&unknown;"
        )
        let metadata = LinkHTMLParser.parseHTMLMetadata(
            #"<head><title>a&nbsp;b</title><meta property="og:image" content="/a&#160;b.png"></head>"#,
            baseURL: URL(string: "https://example.com/")!
        )
        XCTAssertEqual(metadata.title, "a b")
        XCTAssertEqual(metadata.previewImageURL?.absoluteString, "https://example.com/a%C2%A0b.png")
    }

    func testChunkedOversizedImageWithoutContentLengthIsCancelledMidStream() async throws {
        let stream = MockChunkStream(chunk: Data(repeating: 0xAA, count: 512 * 1024), chunkCount: 200)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockLinkURLProtocol.self]
        MockLinkURLProtocol.setHandler { request in
            switch request.url?.absoluteString {
            case "https://chunked.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data(#"<head><title>Chunked</title><meta property="og:image" content="/huge.png"></head>"#.utf8)]
                )
            case "https://chunked.example.com/huge.png":
                return .chunkedStream(mimeType: "image/png", stream)
            default:
                return .response(statusCode: 404, mimeType: "text/plain", chunks: [])
            }
        }
        defer { MockLinkURLProtocol.setHandler(nil) }
        let fetcher = LinkMetadataFetcher(
            configuration: config,
            resolveHostAddresses: { _ in ["93.184.216.34"] }
        )

        let fetched = await fetcher.fetchMetadata(for: "https://chunked.example.com/")
        let result = try XCTUnwrap(fetched)
        XCTAssertEqual(result.pageTitle, "Chunked")
        XCTAssertNil(result.previewImageData)

        let deadline = ContinuousClock.now + .seconds(5)
        while stream.deliveredCountAtStop == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let delivered = try XCTUnwrap(stream.deliveredCountAtStop, "stopLoading was never called")
        XCTAssertGreaterThan(delivered * stream.chunk.count, BuferConstants.maxLinkPreviewImageBytes)
        XCTAssertLessThan(delivered, stream.chunkCount)
    }

    func testVisionHandlesEmptyCorruptAndBlankInputsCleanly() async throws {
        let extractor = VisionImageExtractor()

        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: Data()))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: Data()))
        let emptyOCR = await extractor.extractText(from: Data())
        let emptyQR = await extractor.extractQRCode(from: Data())
        XCTAssertNil(emptyOCR)
        XCTAssertNil(emptyQR)

        let corrupt = Data([0xFF, 0x00, 0xDE, 0xAD, 0xBE, 0xEF])
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: corrupt))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: corrupt))
        let corruptOCR = await extractor.extractText(from: corrupt)
        let corruptQR = await extractor.extractQRCode(from: corrupt)
        XCTAssertNil(corruptOCR)
        XCTAssertNil(corruptQR)

        let blankWhitePNG = makeTestImageData(
            width: 120,
            height: 80,
            type: "public.png" as CFString,
            red: 1,
            green: 1,
            blue: 1
        )
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: blankWhitePNG))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: blankWhitePNG))
        let blankOCR = await extractor.extractText(from: blankWhitePNG)
        let blankQR = await extractor.extractQRCode(from: blankWhitePNG)
        XCTAssertNil(blankOCR)
        XCTAssertNil(blankQR)

        let textOnlyPNG = try makeTextImagePNG("NO QR HERE")
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: textOnlyPNG))
    }

    // MARK: - Helpers

    private func makeMultilineProseImagePNG(_ lines: [String]) throws -> Data {
        let size = NSSize(width: 560, height: 220)
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .regular),
            .foregroundColor: NSColor.black
        ]
        for (idx, line) in lines.enumerated() {
            NSAttributedString(string: line, attributes: attributes)
                .draw(at: NSPoint(x: 24, y: 170 - idx * 44))
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeIconMenuImagePNG(_ labels: [String]) throws -> Data {
        let size = NSSize(width: 520, height: 190)
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width),
                pixelsHigh: Int(size.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .regular),
            .foregroundColor: NSColor.black
        ]
        for (idx, label) in labels.enumerated() {
            let y = CGFloat(134 - idx * 50)
            NSColor.black.setStroke()
            let iconPath = NSBezierPath(roundedRect: NSRect(x: 20, y: y + 1, width: 24, height: 24), xRadius: 5, yRadius: 5)
            iconPath.lineWidth = 2.2
            iconPath.stroke()
            NSAttributedString(string: label, attributes: attributes)
                .draw(at: NSPoint(x: 68, y: y))
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeQRCodePNG(for payload: String) throws -> Data {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let output = try XCTUnwrap(filter.outputImage)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let paddedRect = scaled.extent.insetBy(dx: -24, dy: -24)
        let whiteBackground = CIImage(color: .white).cropped(to: paddedRect)
        let composited = scaled.composited(over: whiteBackground)
        let context = CIContext()
        let cgImage = try XCTUnwrap(context.createCGImage(composited, from: paddedRect))
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeTextImagePNG(
        _ text: String,
        width: CGFloat = 480,
        height: CGFloat = 140,
        fontSize: CGFloat = 42
    ) throws -> Data {
        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        NSAttributedString(string: text, attributes: attributes).draw(at: NSPoint(x: 24, y: 44))
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeRotatedEXIFTextJPEG(
        _ text: String,
        orientation: CGImagePropertyOrientation
    ) throws -> Data {
        let uprightPNG = try makeTextImagePNG(text, width: 520, height: 140, fontSize: 40)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(uprightPNG as CFData, nil))
        let uprightImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))

        let rotatedWidth = uprightImage.height
        let rotatedHeight = uprightImage.width
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: rotatedWidth,
                height: rotatedHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: rotatedWidth, height: rotatedHeight))
        context.translateBy(x: CGFloat(rotatedWidth), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(uprightImage, in: CGRect(x: 0, y: 0, width: uprightImage.width, height: uprightImage.height))
        let rotatedCGImage = try XCTUnwrap(context.makeImage())

        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(
                output as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        )
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation.rawValue,
            kCGImageDestinationLossyCompressionQuality: 0.95
        ]
        CGImageDestinationAddImage(destination, rotatedCGImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func makeMultiQRCodeGridPNG(
        topLeft: String,
        topRight: String,
        bottomLeft: String,
        bottomRight: String
    ) throws -> Data {
        func renderQRCGImage(_ payload: String) throws -> CGImage {
            let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
            filter.setValue(Data(payload.utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            let output = try XCTUnwrap(filter.outputImage)
            let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
            let context = CIContext()
            return try XCTUnwrap(context.createCGImage(scaled, from: scaled.extent))
        }

        let tl = try renderQRCGImage(topLeft)
        let tr = try renderQRCGImage(topRight)
        let bl = try renderQRCGImage(bottomLeft)
        let br = try renderQRCGImage(bottomRight)

        let canvasSize = 800
        let cellSize = 260
        let margin = 80
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: canvasSize,
                height: canvasSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.interpolationQuality = .none
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

        // CGContext origin is bottom-left.
        context.draw(tl, in: CGRect(x: margin, y: canvasSize - margin - cellSize, width: cellSize, height: cellSize))
        context.draw(tr, in: CGRect(x: canvasSize - margin - cellSize, y: canvasSize - margin - cellSize, width: cellSize, height: cellSize))
        context.draw(bl, in: CGRect(x: margin, y: margin, width: cellSize, height: cellSize))
        context.draw(br, in: CGRect(x: canvasSize - margin - cellSize, y: margin, width: cellSize, height: cellSize))

        let gridCGImage = try XCTUnwrap(context.makeImage())
        let rep = NSBitmapImageRep(cgImage: gridCGImage)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}

private final class MockRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []

    func record(_ url: String) {
        lock.withLock { urls.append(url) }
    }

    func takeAll() -> [String] {
        lock.withLock {
            let snapshot = urls
            urls.removeAll()
            return snapshot
        }
    }
}

private final class MockLinkURLProtocol: URLProtocol, @unchecked Sendable {
    enum Action {
        case response(
            statusCode: Int,
            mimeType: String,
            chunks: [Data],
            declaredContentLength: Int64? = nil,
            remoteAddressMetrics: (delegate: any URLSessionTaskDelegate, address: String)? = nil
        )
        case chunkedStream(mimeType: String, MockChunkStream)
        case redirect(to: String)
        case error(Error)
    }

    private static let lock = NSLock()
    private static nonisolated(unsafe) var handler: ((URLRequest) -> Action)?

    static func setHandler(_ newHandler: ((URLRequest) -> Action)?) {
        lock.withLock { handler = newHandler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let current = Self.lock.withLock { Self.handler }
        guard let current, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch current(request) {
        case let .error(error):
            client?.urlProtocol(self, didFailWithError: error)
        case let .chunkedStream(mimeType, stream):
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": mimeType, "Transfer-Encoding": "chunked"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            activeStream = stream
            // Paced on the loading thread's run loop so `stopLoading` can interrupt the stream.
            let timer = Timer(timeInterval: 0.005, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if stream.takeNextChunk() {
                    self.client?.urlProtocol(self, didLoad: stream.chunk)
                } else {
                    timer.invalidate()
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }
            streamTimer = timer
            RunLoop.current.add(timer, forMode: .common)
        case let .redirect(destination):
            guard let nextURL = URL(string: destination),
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": destination]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: nextURL), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
        case let .response(statusCode, mimeType, chunks, declaredContentLength, remoteAddressMetrics):
            let total = declaredContentLength ?? Int64(chunks.reduce(0) { $0 + $1.count })
            let headers = [
                "Content-Type": mimeType,
                "Content-Length": "\(total)"
            ]
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            if let metricsInfo = remoteAddressMetrics,
               let task = self.task {
                let fakeMetrics = MockTaskMetrics(remoteAddress: metricsInfo.address)
                metricsInfo.delegate.urlSession?(.shared, task: task, didFinishCollecting: fakeMetrics)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private var activeStream: MockChunkStream?
    private var streamTimer: Timer?

    override func stopLoading() {
        streamTimer?.invalidate()
        streamTimer = nil
        activeStream?.recordStop()
        activeStream = nil
    }
}

private final class MockChunkStream: @unchecked Sendable {
    let chunk: Data
    let chunkCount: Int
    private let lock = NSLock()
    private var deliveredCount = 0
    private var stoppedAt: Int?

    init(chunk: Data, chunkCount: Int) {
        self.chunk = chunk
        self.chunkCount = chunkCount
    }

    var deliveredCountAtStop: Int? {
        lock.withLock { stoppedAt }
    }

    func takeNextChunk() -> Bool {
        lock.withLock {
            guard deliveredCount < chunkCount else {
                return false
            }
            deliveredCount += 1
            return true
        }
    }

    func recordStop() {
        lock.withLock { stoppedAt = stoppedAt ?? deliveredCount }
    }
}

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var maxActive = 0
    private var countsByHost: [String: Int] = [:]

    var maxConcurrent: Int {
        lock.withLock { maxActive }
    }

    func enter(host: String) {
        lock.withLock {
            active += 1
            if active > maxActive {
                maxActive = active
            }
            countsByHost[host, default: 0] += 1
        }
    }

    func leave() {
        lock.withLock {
            active -= 1
        }
    }

    func lookupCount(for host: String) -> Int {
        lock.withLock { countsByHost[host, default: 0] }
    }
}

private final class MockTransactionMetrics: URLSessionTaskTransactionMetrics, @unchecked Sendable {
    private let stubRemoteAddress: String?

    init(remoteAddress: String?) {
        self.stubRemoteAddress = remoteAddress
        super.init()
    }

    override var remoteAddress: String? {
        stubRemoteAddress
    }
}

private final class MockTaskMetrics: URLSessionTaskMetrics, @unchecked Sendable {
    private let stubTransactions: [URLSessionTaskTransactionMetrics]

    init(remoteAddress: String?) {
        self.stubTransactions = [MockTransactionMetrics(remoteAddress: remoteAddress)]
        super.init()
    }

    override var transactionMetrics: [URLSessionTaskTransactionMetrics] {
        stubTransactions
    }
}
