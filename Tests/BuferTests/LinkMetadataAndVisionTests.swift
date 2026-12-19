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

    func testNormalizeRasterImageRejectsPixelBombDimensionsAndMissingHeaderDimensions() {
        let bombPNG = makeTinyFakeHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertLessThan(bombPNG.count, 1024)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                bombPNG,
                maxDimension: 960,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )

        let pixelCountBomb = makeTinyFakeHeaderPNG(width: 10_000, height: 10_000)
        XCTAssertLessThan(pixelCountBomb.count, 1024)
        XCTAssertNil(
            LinkMetadataFetcher.normalizeRasterImage(
                pixelCountBomb,
                maxDimension: 960,
                maxBytes: BuferConstants.maxLinkPreviewImageBytes
            )
        )

        let wideBomb = makeTinyFakeHeaderPNG(width: 20_000, height: 4)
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
        data.append(pngChunk(type: "IHDR", payload: ihdr))
        data.append(pngChunk(type: "IDAT", payload: Data([0x78, 0x01, 0x01, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01])))
        data.append(pngChunk(type: "IEND", payload: Data()))
        return data
    }

    private func pngChunk(type: String, payload: Data) -> Data {
        let typeBytes = Data(type.utf8)
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in typeBytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
            }
        }
        for byte in payload {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
            }
        }
        crc ^= 0xFFFF_FFFF

        var chunk = Data()
        var lengthBE = UInt32(payload.count).bigEndian
        var crcBE = crc.bigEndian
        chunk.append(Data(bytes: &lengthBE, count: 4))
        chunk.append(typeBytes)
        chunk.append(payload)
        chunk.append(Data(bytes: &crcBE, count: 4))
        return chunk
    }

    // MARK: - Vision offline OCR & QR

    func testVisionRejectsPixelBombPNGWithoutDecodingAndDownsamplesWideImages() throws {
        let dimensionBomb = makeTinyFakeHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertLessThan(dimensionBomb.count, 1024)
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: dimensionBomb))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: dimensionBomb))

        let pixelCountBomb = makeTinyFakeHeaderPNG(width: 10_000, height: 10_000)
        XCTAssertLessThan(pixelCountBomb.count, 1024)
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: pixelCountBomb))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: pixelCountBomb))

        let wideBomb = makeTinyFakeHeaderPNG(width: 20_000, height: 4)
        XCTAssertLessThan(wideBomb.count, 1024)
        XCTAssertNil(VisionImageExtractor.recognizeTextSync(from: wideBomb))
        XCTAssertNil(VisionImageExtractor.detectQRCodeSync(from: wideBomb))

        // Valid wide image (> 4096 px) within pixel cap is downsampled to <= 4096 px.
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
