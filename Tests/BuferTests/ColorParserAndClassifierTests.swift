import Foundation
import XCTest
@testable import BuferCore

final class ColorParserAndClassifierTests: XCTestCase {
    // MARK: - ColorParser

    func testParsesThreeAndSixDigitHex() throws {
        let short = try XCTUnwrap(ColorParser.parse("  #f80  "))
        XCTAssertEqual(short.red, 1, accuracy: 0.0001)
        XCTAssertEqual(short.green, 0x88 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(short.blue, 0, accuracy: 0.0001)
        XCTAssertEqual(short.alpha, 1, accuracy: 0.0001)
        XCTAssertEqual(short.rawValue, "#f80")
        XCTAssertEqual(short.hexString, "#FF8800")
        XCTAssertEqual(short.rgbString, "rgb(255, 136, 0)")

        let long = try XCTUnwrap(ColorParser.parse("#12ABEF"))
        XCTAssertEqual(long.hexString, "#12ABEF")
        XCTAssertEqual(long.rgbString, "rgb(18, 171, 239)")
        XCTAssertEqual(long.alpha, 1, accuracy: 0.0001)
        XCTAssertEqual(long.hslString, "hsl(198.5, 87.4%, 50.4%)")
    }

    func testParsesFourAndEightDigitHexWithAlpha() throws {
        let shortAlpha = try XCTUnwrap(ColorParser.parse("#0f08"))
        XCTAssertEqual(shortAlpha.alpha, 0x88 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(shortAlpha.hexString, "#00FF0088")
        XCTAssertTrue(shortAlpha.rgbString.hasPrefix("rgba(0, 255, 0, "))

        let longAlpha = try XCTUnwrap(ColorParser.parse("#FF000080"))
        XCTAssertEqual(longAlpha.red, 1, accuracy: 0.0001)
        XCTAssertEqual(longAlpha.alpha, 128.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(longAlpha.hexString, "#FF000080")
    }

    func testParsesRGBAndRGBAFunctions() throws {
        let rgb = try XCTUnwrap(ColorParser.parse("rgb(255, 0, 128)"))
        XCTAssertEqual(rgb.red, 1, accuracy: 0.0001)
        XCTAssertEqual(rgb.green, 0, accuracy: 0.0001)
        XCTAssertEqual(rgb.blue, 128.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(rgb.alpha, 1, accuracy: 0.0001)
        XCTAssertEqual(rgb.hexString, "#FF0080")

        let rgba = try XCTUnwrap(ColorParser.parse("RGBA(10 20 30 / 1)".replacingOccurrences(of: " / ", with: " ")))
        XCTAssertEqual(rgba.hexString, "#0A141E")
        XCTAssertEqual(rgba.alpha, 1, accuracy: 0.0001)

        let decimal = try XCTUnwrap(ColorParser.parse("rgba(255, 255, 255, 0.5)"))
        XCTAssertEqual(decimal.alpha, 0.5, accuracy: 0.0001)
        XCTAssertEqual(decimal.hexString, "#FFFFFF80")
        XCTAssertEqual(decimal.rgbString, "rgba(255, 255, 255, 0.5)")

        let percent = try XCTUnwrap(ColorParser.parse("rgb(50%, 100%, 0%)"))
        XCTAssertEqual(percent.red, 0.5, accuracy: 0.0001)
        XCTAssertEqual(percent.green, 1, accuracy: 0.0001)
        XCTAssertEqual(percent.blue, 0, accuracy: 0.0001)
    }

    func testParsesHSLAndHSLAFunctions() throws {
        let hsl = try XCTUnwrap(ColorParser.parse("hsl(120, 100%, 50%)"))
        XCTAssertEqual(hsl.red, 0, accuracy: 0.0001)
        XCTAssertEqual(hsl.green, 1, accuracy: 0.0001)
        XCTAssertEqual(hsl.blue, 0, accuracy: 0.0001)
        XCTAssertEqual(hsl.hexString, "#00FF00")
        XCTAssertEqual(hsl.hslString, "hsl(120, 100%, 50%)")

        let hsla = try XCTUnwrap(ColorParser.parse("hsla(240, 100%, 50%, 0.25)"))
        XCTAssertEqual(hsla.red, 0, accuracy: 0.0001)
        XCTAssertEqual(hsla.green, 0, accuracy: 0.0001)
        XCTAssertEqual(hsla.blue, 1, accuracy: 0.0001)
        XCTAssertEqual(hsla.alpha, 0.25, accuracy: 0.0001)
        XCTAssertTrue(hsla.hslString.hasPrefix("hsla(240, 100%, 50%, 0.25"))

        let wrap = try XCTUnwrap(ColorParser.parse("hsl(480deg, 100%, 50%)"))
        XCTAssertEqual(wrap.hexString, "#00FF00")

        let gray = try XCTUnwrap(ColorParser.parse("hsl(0, 0%, 50%)"))
        XCTAssertEqual(gray.rgbString, "rgb(128, 128, 128)")
    }

    func testParsesAndFormatsOKLCH() throws {
        let blue = try XCTUnwrap(ColorParser.parse("#3B82F6"))
        XCTAssertEqual(blue.oklchString, "oklch(62.3% 0.188 259.8)")

        let black = try XCTUnwrap(ColorParser.parse("#000000"))
        XCTAssertEqual(black.oklchString, "oklch(0% 0 0)")

        let white = try XCTUnwrap(ColorParser.parse("#FFFFFF"))
        XCTAssertEqual(white.oklchString, "oklch(100% 0 0)")

        let semiBlue = try XCTUnwrap(ColorParser.parse("#3B82F680"))
        XCTAssertEqual(semiBlue.oklchString, "oklch(62.3% 0.188 259.8 / 0.502)")

        let parsedBlue = try XCTUnwrap(ColorParser.parse("oklch(62.3% 0.188 259.8)"))
        XCTAssertEqual(parsedBlue.red, 59.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(parsedBlue.green, 130.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(parsedBlue.blue, 246.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(parsedBlue.alpha, 1, accuracy: 0.0001)

        let parsedDecimalAlpha = try XCTUnwrap(ColorParser.parse("oklch(0.623 0.188 259.8deg / 50%)"))
        XCTAssertEqual(parsedDecimalAlpha.red, 59.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(parsedDecimalAlpha.alpha, 0.5, accuracy: 0.0001)

        let achromatic = try XCTUnwrap(ColorParser.parse("oklch(100% 0 none)"))
        XCTAssertEqual(achromatic.hexString, "#FFFFFF")
    }

    func testRejectsInvalidColorStrings() {
        let invalid = [
            "",
            "   ",
            "red",
            "#",
            "#12",
            "#12345",
            "#1234567",
            "#123456789",
            "#GGGGGG",
            "#ＦＦＦ",
            "#fff extra",
            "rgb(1, 2)",
            "rgb(1, 2, 3, 4)",
            "rgba(1, 2, 3)",
            "rgb(256, 0, 0)",
            "rgb(-1, 0, 0)",
            "rgb(1, 2, 3)%",
            "rgb(10%, 20%, 30%, 40%)",
            "rgb(invalid, 0, 0)",
            "rgba(0, 0, 0, 1.5)",
            "hsl(0, 100, 50)",
            "hsl(0, 100%, 50)",
            "hsl(0, 101%, 50%)",
            "hsl(0, 100%, 101%)",
            "hsla(0, 100%, 50%)",
            "hsl(violet, 100%, 50%)",
            "hsl(0, 100%, 50%) trailing",
            "oklch(62.3% 0.214)",
            "oklch(120% 0.2 250)",
            "oklch(62.3% -0.1 250)",
            "oklch(62.3% 0.2 250 / 1.5)",
            "oklch(62.3% 0.2 250 / 0.5 / 0.5)"
        ]
        for raw in invalid {
            XCTAssertNil(ColorParser.parse(raw), "Expected rejection for '\(raw)'")
        }
    }

    // MARK: - ContentClassifier

    func testClassificationPriorityFilesThenImageThenColorThenLinkThenText() throws {
        let directory = try makeTestDirectory()
        defer { removeTestDirectory(directory) }
        let fileURL = directory.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: fileURL)

        let allTypes = PasteboardSnapshot(
            plainText: "#FF0000",
            imageData: makeTestPNG(),
            imageIsPNG: true,
            fileURLs: [fileURL],
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.finder", name: "Finder")
        )
        let fileResult = try XCTUnwrap(ContentClassifier.classify(allTypes))
        XCTAssertEqual(fileResult.type, .file)
        XCTAssertEqual(fileResult.files.count, 1)
        XCTAssertEqual(fileResult.files[0].name, "note.txt")
        XCTAssertEqual(fileResult.files[0].path, fileURL.path)
        XCTAssertEqual(fileResult.files[0].byteSize, 5)
        XCTAssertNil(fileResult.plainText)

        let imageAndText = PasteboardSnapshot(
            plainText: "#FF0000",
            imageData: makeTestPNG(),
            imageIsPNG: true
        )
        let imageResult = try XCTUnwrap(ContentClassifier.classify(imageAndText))
        XCTAssertEqual(imageResult.type, .image)

        let colorAndLink = PasteboardSnapshot(plainText: "#FF0000", urlString: "https://example.com")
        let colorResult = try XCTUnwrap(ContentClassifier.classify(colorAndLink))
        XCTAssertEqual(colorResult.type, .color)
        XCTAssertEqual(colorResult.color?.hexString, "#FF0000")

        let linkAndText = PasteboardSnapshot(plainText: "https://example.com/path?q=1")
        let linkResult = try XCTUnwrap(ContentClassifier.classify(linkAndText))
        XCTAssertEqual(linkResult.type, .link)
        XCTAssertEqual(linkResult.urlString, "https://example.com/path?q=1")

        let textResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "Hello world")))
        XCTAssertEqual(textResult.type, .text)
    }

    func testClassifierRejectsEmptySnapshotAndInvalidImage() {
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot()))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(plainText: "   \n  ")))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(imageData: Data([0x01, 0x02, 0x03]), imageIsPNG: true)))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(fileURLs: [URL(string: "https://example.com")!])))
    }

    func testMultiFileFinderCopyIsSingleFileEntryWithAllURLs() throws {
        let directory = try makeTestDirectory()
        defer { removeTestDirectory(directory) }
        let first = directory.appendingPathComponent("alpha.txt")
        let second = directory.appendingPathComponent("beta.pdf")
        try Data("1234".utf8).write(to: first)
        try Data("123456".utf8).write(to: second)

        let snapshot = PasteboardSnapshot(fileURLs: [first, second, first])
        let result = try XCTUnwrap(ContentClassifier.classify(snapshot))
        XCTAssertEqual(result.type, .file)
        XCTAssertEqual(result.files.map(\.name), ["alpha.txt", "beta.pdf", "alpha.txt"])
        XCTAssertEqual(result.files.map(\.byteSize), [4, 6, 4])
        XCTAssertTrue(result.title.contains("alpha.txt"))

        let reordered = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(fileURLs: [second, first])))
        let originalPair = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(fileURLs: [first, second])))
        XCTAssertEqual(reordered.contentHash, originalPair.contentHash)
    }

    func testImagePreferenceForPNGHashesExactPNGBytesAndGeneratesBoundedThumbnail() throws {
        let png = makeTestPNG(width: 320, height: 160)
        let snapshot = PasteboardSnapshot(imageData: png, imageIsPNG: true)
        let result = try XCTUnwrap(ContentClassifier.classify(snapshot))
        XCTAssertEqual(result.type, .image)
        let image = try XCTUnwrap(result.image)
        XCTAssertEqual(image.pngData, png)
        XCTAssertEqual(image.byteSize, png.count)
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 160)
        XCTAssertEqual(result.contentHash, testSHA256Hex(png))
        XCTAssertEqual(result.characterCount, 0)
        XCTAssertEqual(result.wordCount, 0)

        let thumbnail = preparePNGThumbnail(data: image.thumbnailData)
        XCTAssertLessThanOrEqual(thumbnail.width, 128)
        XCTAssertLessThanOrEqual(thumbnail.height, 128)
        XCTAssertEqual(thumbnail.width, 128)
        XCTAssertEqual(thumbnail.height, 64)
    }

    func testNonPNGImageIsTranscodedToPNGAndHashedByEncodedOutput() throws {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let jpeg = makeTestJPEG(width: 40, height: 30)
        XCTAssertNotEqual(Array(jpeg.prefix(8)), pngSignature)

        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(imageData: jpeg, imageIsPNG: false)))
        let image = try XCTUnwrap(result.image)
        XCTAssertEqual(result.type, .image)
        XCTAssertEqual(Array(image.pngData.prefix(8)), pngSignature)
        XCTAssertEqual(image.width, 40)
        XCTAssertEqual(image.height, 30)
        XCTAssertEqual(result.contentHash, testSHA256Hex(image.pngData))
        XCTAssertLessThanOrEqual(preparePNGThumbnail(data: image.thumbnailData).width, 128)
    }

    func testOversizedImagePayloadIsSkipped() {
        XCTAssertEqual(BuferConstants.maxImagePayloadBytes, 25 * 1024 * 1024)
        let oversized = makeOversizedDecodablePNG()
        XCTAssertNil(
            ContentClassifier.classify(
                PasteboardSnapshot(plainText: nil, imageData: oversized, imageIsPNG: true)
            )
        )
    }

    func testLinkValidationAndPlainTextFallback() throws {
        let https = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "  https://example.com/a?b=c#d  ")))
        XCTAssertEqual(https.type, .link)
        XCTAssertEqual(https.urlString, "https://example.com/a?b=c#d")
        XCTAssertEqual(https.title, "https://example.com/a?b=c#d")

        let mailto = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "mailto:test@example.com")))
        XCTAssertEqual(mailto.type, .email)
        XCTAssertEqual(mailto.title, "test@example.com")
        XCTAssertEqual(mailto.urlString, "mailto:test@example.com")

        let tel = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "tel:+15551234567")))
        XCTAssertEqual(tel.type, .link)
        XCTAssertEqual(tel.urlString, "tel:+15551234567")

        let spaceText = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "hello world")))
        XCTAssertEqual(spaceText.type, .text)

        let urlWithoutScheme = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "example.com")))
        XCTAssertEqual(urlWithoutScheme.type, .text)

        let textWithURLInSentence = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: "see https://example.com now")))
        XCTAssertEqual(textWithURLInSentence.type, .text)
    }

    func testTextClassificationPreservesPlainTextRichTextAndMetrics() throws {
        let rtf = Data("{\\rtf1\\ansi hello}".utf8)
        let html = Data("<b>hello</b>".utf8)
        let snapshot = PasteboardSnapshot(
            plainText: "\n\n  Hello,   world!\nSecond line",
            rtfData: rtf,
            htmlData: html,
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.TextEdit", name: "TextEdit")
        )
        let result = try XCTUnwrap(ContentClassifier.classify(snapshot))
        XCTAssertEqual(result.type, .text)
        XCTAssertEqual(result.plainText, snapshot.plainText)
        XCTAssertEqual(result.rtfData, rtf)
        XCTAssertEqual(result.htmlData, html)
        XCTAssertEqual(result.title, "Hello,   world!")
        XCTAssertEqual(result.characterCount, snapshot.plainText!.count)
        XCTAssertEqual(result.wordCount, 4)
        XCTAssertEqual(result.contentHash, testSHA256Hex(snapshot.plainText!))
        XCTAssertEqual(result.sourceApp?.name, "TextEdit")

        let emptyRichText = PasteboardSnapshot(plainText: "plain", rtfData: Data(), htmlData: Data())
        let plain = try XCTUnwrap(ContentClassifier.classify(emptyRichText))
        XCTAssertNil(plain.rtfData)
        XCTAssertNil(plain.htmlData)
    }

    func testOversizedTextPayloadsAreSkipped() {
        XCTAssertEqual(BuferConstants.maxTextPayloadBytes, 2 * 1024 * 1024)
        let oversizedText = String(repeating: "a", count: BuferConstants.maxTextPayloadBytes + 1)
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(plainText: oversizedText)))

        let oversizedRTF = Data(repeating: 0x20, count: BuferConstants.maxImagePayloadBytes + 1)
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(rtfData: oversizedRTF)))

        let oversizedHTML = Data(repeating: 0x20, count: BuferConstants.maxImagePayloadBytes + 1)
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(htmlData: oversizedHTML)))

        let boundaryText = String(repeating: "b", count: BuferConstants.maxTextPayloadBytes)
        XCTAssertNotNil(ContentClassifier.classify(PasteboardSnapshot(plainText: boundaryText)))
    }

    func testRTFOnlySnapshotExtractsPlainTextForTitleAndMetrics() throws {
        let rtf = Data("{\\rtf1\\ansi Hello from RTF}".utf8)
        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: rtf)))
        XCTAssertEqual(result.type, .text)
        XCTAssertEqual(result.rtfData, rtf)
        let extracted = try XCTUnwrap(result.plainText)
        XCTAssertTrue(extracted.contains("Hello from RTF"))
        XCTAssertEqual(result.title, "Hello from RTF")
        XCTAssertEqual(result.characterCount, extracted.count)
        XCTAssertEqual(result.wordCount, 3)
        XCTAssertEqual(result.contentHash, testSHA256Hex(rtf))
    }

    func testRTFOnlyOversizedExtractedTextIsNotStoredAsPlainText() throws {
        let oversizedBody = String(repeating: "a", count: BuferConstants.maxTextPayloadBytes + 1024)
        let rtf = Data("{\\rtf1\\ansi \(oversizedBody)}".utf8)
        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: rtf)))
        XCTAssertEqual(result.type, .text)
        XCTAssertEqual(result.rtfData, rtf)
        XCTAssertNil(result.plainText)
        XCTAssertEqual(result.title, "")
        XCTAssertEqual(result.characterCount, 0)
        XCTAssertEqual(result.wordCount, 0)
    }

    func testHTMLOnlySnapshotHasEmptyTitleInsteadOfHardcodedRichText() throws {
        let html = Data("<p>Hello</p>".utf8)
        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: html)))
        XCTAssertEqual(result.type, .text)
        XCTAssertNil(result.plainText)
        XCTAssertEqual(result.title, "")
        XCTAssertEqual(result.characterCount, 0)
        XCTAssertEqual(result.wordCount, 0)
        XCTAssertEqual(result.contentHash, testSHA256Hex(html))
    }

    func testColorClassificationStoresPayloadAndPlainText() throws {
        let result = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(plainText: "  rgb(255, 0, 0)  "))
        )
        XCTAssertEqual(result.type, .color)
        XCTAssertEqual(result.color?.hexString, "#FF0000")
        XCTAssertEqual(result.color?.rawValue, "rgb(255, 0, 0)")
        XCTAssertEqual(result.plainText, "rgb(255, 0, 0)")
        XCTAssertEqual(result.title, "rgb(255, 0, 0)")
        XCTAssertEqual(result.characterCount, 14)
        XCTAssertEqual(result.wordCount, 1)
        XCTAssertEqual(result.contentHash, testSHA256Hex("rgb(255, 0, 0)"))
    }

    func testEmailClassificationAcceptsValidEmailsAndRejectsInvalidOnes() throws {
        let plain = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(plainText: "  alice.smith+dev@sub.example.com  "))
        )
        XCTAssertEqual(plain.type, .email)
        XCTAssertEqual(plain.title, "alice.smith+dev@sub.example.com")
        XCTAssertEqual(plain.plainText, "alice.smith+dev@sub.example.com")
        XCTAssertEqual(plain.urlString, "mailto:alice.smith+dev@sub.example.com")

        for nonEmail in [
            "user@localhost",
            "@example.com",
            "user@",
            "user..name@example.com",
            "user@-example.com",
            "hello user@example.com"
        ] {
            let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: nonEmail)))
            XCTAssertEqual(result.type, .text, "Expected plain text for '\(nonEmail)'")
        }
    }

    // MARK: - Helpers

    private func preparePNGThumbnail(data: Data) -> (width: Int, height: Int) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        return (image.width, image.height)
    }

    // MARK: - BuferImageCodec & BuferLocalization regression tests

    func testBuferImageCodecScalesPreservesAspectRatioRedrawsSRGBAndEncodesPNG() throws {
        let landscapePNG = makeTestPNG(width: 400, height: 200)
        let landscapeSource = try XCTUnwrap(CGImageSourceCreateWithData(landscapePNG as CFData, nil))
        let landscapeImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(landscapeSource, 0, nil))

        XCTAssertNil(BuferImageCodec.scaleToSRGB(landscapeImage, maxDimension: 0))
        XCTAssertNil(BuferImageCodec.scaleToSRGB(landscapeImage, maxDimension: -16))

        let unchanged = try XCTUnwrap(
            BuferImageCodec.scaleToSRGB(landscapeImage, maxDimension: 400, redrawIfWithinBounds: false)
        )
        XCTAssertTrue(unchanged === landscapeImage)

        let redrawn = try XCTUnwrap(
            BuferImageCodec.scaleToSRGB(landscapeImage, maxDimension: 400, redrawIfWithinBounds: true)
        )
        XCTAssertEqual(redrawn.width, 400)
        XCTAssertEqual(redrawn.height, 200)
        XCTAssertEqual(redrawn.colorSpace?.name, CGColorSpace.sRGB)

        let downscaledLandscape = try XCTUnwrap(
            BuferImageCodec.scaleToSRGB(landscapeImage, maxDimension: 100, redrawIfWithinBounds: false)
        )
        XCTAssertEqual(downscaledLandscape.width, 100)
        XCTAssertEqual(downscaledLandscape.height, 50)
        XCTAssertEqual(downscaledLandscape.colorSpace?.name, CGColorSpace.sRGB)

        let portraitPNG = makeTestPNG(width: 100, height: 400)
        let portraitSource = try XCTUnwrap(CGImageSourceCreateWithData(portraitPNG as CFData, nil))
        let portraitImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(portraitSource, 0, nil))
        let downscaledPortrait = try XCTUnwrap(
            BuferImageCodec.scaleToSRGB(portraitImage, maxDimension: 80)
        )
        XCTAssertEqual(downscaledPortrait.width, 20)
        XCTAssertEqual(downscaledPortrait.height, 80)

        let thinPNG = makeTestPNG(width: 400, height: 1)
        let thinSource = try XCTUnwrap(CGImageSourceCreateWithData(thinPNG as CFData, nil))
        let thinImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(thinSource, 0, nil))
        let downscaledThin = try XCTUnwrap(
            BuferImageCodec.scaleToSRGB(thinImage, maxDimension: 10)
        )
        XCTAssertEqual(downscaledThin.width, 10)
        XCTAssertEqual(downscaledThin.height, 1)

        let encoded = try XCTUnwrap(BuferImageCodec.encodePNG(downscaledLandscape))
        XCTAssertEqual(Array(encoded.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let roundTripped = preparePNGThumbnail(data: encoded)
        XCTAssertEqual(roundTripped.width, 100)
        XCTAssertEqual(roundTripped.height, 50)
    }

    func testBuferLocalizationResolvesExplicitBundleAndFallbacks() throws {
        let root = try makeTestDirectory(prefix: "BuferLocalizationBundle")
        defer { removeTestDirectory(root) }
        let bundleURL = root.appendingPathComponent("Synthetic.bundle", isDirectory: true)
        let resourcesDir = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let lproj = resourcesDir.appendingPathComponent("Base.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        try """
        "greeting.title" = "Hello from Synthetic Bundle";
        """.write(
            to: lproj.appendingPathComponent("Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": "dev.gotacat.Bufer.SyntheticLocalizationTest",
            "CFBundleName": "Synthetic",
            "CFBundleDevelopmentRegion": "en",
            "CFBundlePackageType": "BNDL"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))

        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        XCTAssertEqual(
            BuferLocalization.localized("greeting.title", bundle: bundle, value: "Fallback", comment: "test"),
            "Hello from Synthetic Bundle"
        )
        XCTAssertEqual(
            BuferLocalization.localized("missing.key", bundle: bundle, value: "Explicit Fallback"),
            "Explicit Fallback"
        )
        XCTAssertEqual(
            BuferLocalization.localized("missing.key.no.value", bundle: bundle),
            "missing.key.no.value"
        )
    }
}
