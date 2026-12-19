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
            "https://s3.amazonaws.com/bucket/key?X-Amz-Signature=deadbeef",
            "https://example.com/reset?password=123"
        ]
        for raw in blockedURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                LinkMetadataFetcher.isSafePublicURL(url, resolveHostAddresses: publicResolver),
                "Expected URL to be rejected: \(raw)"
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

    // MARK: - Additional LinkMetadataFetcher & VisionImageExtractor edge cases

    func testHTMLMetadataParserHandlesMalformedCommentsUnterminatedBlocksQuotesAndEntities() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://example.org/post"))

        // Unterminated HTML comment hides trailing tags while preserving preceding metadata
        let unterminatedCommentHTML = """
        <html><head>
          <meta property="og:title" content="Before &amp; Unterminated &#x2605;">
          <!-- <meta property="og:image" content="/should-not-parse.png">
          <title>Inside Unterminated Comment</title>
        </head></html>
        """
        let parsedUnterminated = LinkMetadataFetcher.parseHTMLMetadata(unterminatedCommentHTML, baseURL: baseURL)
        XCTAssertEqual(parsedUnterminated.title, "Before & Unterminated ★")
        XCTAssertNil(parsedUnterminated.previewImageURL)

        // Adjacent comments and '>' inside quoted attributes
        let quotedAngleHTML = """
        <html><head>
          <!-- one --><!-- two -->
          <meta property="og:title" content="A > B &#169; &notanentity; &#xZZ;">
          <meta property="og:image" content="https://cdn.example.org/pic.png?a=1&amp;b=2">
          <script>const unclosed = '<title>Bad</title>';
        </head></html>
        """
        let parsedQuoted = LinkMetadataFetcher.parseHTMLMetadata(quotedAngleHTML, baseURL: baseURL)
        XCTAssertEqual(parsedQuoted.title, "A > B © &notanentity; &#xZZ;")
        XCTAssertEqual(parsedQuoted.previewImageURL?.absoluteString, "https://cdn.example.org/pic.png?a=1&b=2")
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
        let fetcherSession = try XCTUnwrap(
            Mirror(reflecting: fetcher).children.first(where: { $0.label == "session" })?.value as? URLSession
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
                // Even with a tiny PNG body, declared Content-Length > maxLinkPreviewImageBytes must abort in didReceive(response)
                return .response(
                    statusCode: 200,
                    mimeType: "image/png",
                    chunks: [tinyPNG],
                    declaredContentLength: Int64(BuferConstants.maxLinkPreviewImageBytes + 1)
                )
            case "https://declared-oversized.example.com/favicon.png":
                // Declared Content-Length > maxFaviconBytes must abort in didReceive(response)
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
                    remoteAddressMetrics: (session: fetcherSession, address: "127.0.0.1")
                )
            case "https://rebind-v6.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Rebound V6</title></head></html>".utf8)],
                    remoteAddressMetrics: (session: fetcherSession, address: "::1")
                )
            case "https://rebind-nat64.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Rebound NAT64</title></head></html>".utf8)],
                    remoteAddressMetrics: (session: fetcherSession, address: "64:ff9b::127.0.0.1")
                )
            case "https://public-metrics.example.com/":
                return .response(
                    statusCode: 200,
                    mimeType: "text/html",
                    chunks: [Data("<html><head><title>Public Metrics OK</title></head></html>".utf8)],
                    remoteAddressMetrics: (session: fetcherSession, address: "93.184.216.34")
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

private final class MockLinkURLProtocol: URLProtocol, @unchecked Sendable {
    enum Action {
        case response(
            statusCode: Int,
            mimeType: String,
            chunks: [Data],
            declaredContentLength: Int64? = nil,
            remoteAddressMetrics: (session: URLSession, address: String)? = nil
        )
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
               let task = self.task,
               let taskDelegate = metricsInfo.session.delegate as? URLSessionTaskDelegate {
                let fakeMetrics = MockTaskMetrics(remoteAddress: metricsInfo.address)
                taskDelegate.urlSession?(metricsInfo.session, task: task, didFinishCollecting: fakeMetrics)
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
