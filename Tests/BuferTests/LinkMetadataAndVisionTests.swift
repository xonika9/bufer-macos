import AppKit
import BuferCore
import CoreImage
import Foundation
import XCTest
@testable import Bufer

final class LinkMetadataAndVisionTests: XCTestCase {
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
        let parsed = LinkMetadataFetcher.parseHTMLMetadata(html, baseURL: baseURL)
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
        let parsed = LinkMetadataFetcher.parseHTMLMetadata(html, baseURL: baseURL)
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
        let parsed = LinkMetadataFetcher.parseHTMLMetadata(html, baseURL: baseURL)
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
        let parsed = LinkMetadataFetcher.parseHTMLMetadata(html, baseURL: baseURL)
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

    func testNormalizeRasterImageRejectsPixelBombDimensions() {
        let bombPNG = makeTinyFakeHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                bombPNG,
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
            case "https://downgrade.example.com/start":
                return .redirect(to: "http://downgrade.example.com/target")
            case "https://private-redirect.example.com/start":
                return .redirect(to: "https://internal.example.com/secret")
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
            case "https://nonhtml.example.com/":
                return .response(statusCode: 200, mimeType: "application/pdf", chunks: [Data("%PDF-1.7".utf8)])
            case "https://status404.example.com/":
                return .response(statusCode: 404, mimeType: "text/html", chunks: [Data("<title>Not Found</title>".utf8)])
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
            resolveHostAddresses: { host in
                host == "internal.example.com" ? ["127.0.0.1"] : ["93.184.216.34"]
            }
        )

        let fullResult = await fetcher.fetchMetadata(for: "https://sub.example.com/deep/page")
        let full = try XCTUnwrap(fullResult)
        XCTAssertEqual(full.pageTitle, "Deep Page")
        XCTAssertNotNil(full.previewImageData)
        XCTAssertNotNil(full.faviconData)

        let downgrade = await fetcher.fetchMetadata(for: "https://downgrade.example.com/start")
        XCTAssertNil(downgrade)

        let privateRedirect = await fetcher.fetchMetadata(for: "https://private-redirect.example.com/start")
        XCTAssertNil(privateRedirect)

        let tooManyRedirects = await fetcher.fetchMetadata(for: "https://loop.example.com/0")
        XCTAssertNil(tooManyRedirects)

        let nonHTML = await fetcher.fetchMetadata(for: "https://nonhtml.example.com/")
        XCTAssertNil(nonHTML)

        let notFound = await fetcher.fetchMetadata(for: "https://status404.example.com/")
        XCTAssertNil(notFound)

        let oversizedImgResult = await fetcher.fetchMetadata(for: "https://oversized-img.example.com/")
        let oversizedImg = try XCTUnwrap(oversizedImgResult)
        XCTAssertEqual(oversizedImg.pageTitle, "Big")
        XCTAssertNil(oversizedImg.previewImageData)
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

        // Control: valid primary HTML without og:image still falls back to root page.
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
                // Valid PNG bytes with text/html MIME: proves rejection happens at headers, not decode.
                return .response(statusCode: 200, mimeType: "text/html", chunks: [previewPNG])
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

    private func makeTinyFakeHeaderPNG(width: UInt32, height: UInt32) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data()
        var w = width.bigEndian
        var h = height.bigEndian
        ihdr.append(Data(bytes: &w, count: 4))
        ihdr.append(Data(bytes: &h, count: 4))
        ihdr.append(contentsOf: [8, 2, 0, 0, 0])
        var len = UInt32(ihdr.count).bigEndian
        data.append(Data(bytes: &len, count: 4))
        data.append(Data("IHDR".utf8))
        data.append(ihdr)
        data.append(Data(repeating: 0, count: 4))
        return data
    }

    // MARK: - Vision offline OCR & QR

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

    private func makeTextImagePNG(_ text: String) throws -> Data {
        let size = NSSize(width: 480, height: 140)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 42, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        NSAttributedString(string: text, attributes: attributes).draw(at: NSPoint(x: 24, y: 44))
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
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
        case response(statusCode: Int, mimeType: String, chunks: [Data])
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
        case let .response(statusCode, mimeType, chunks):
            let total = chunks.reduce(0) { $0 + $1.count }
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
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
