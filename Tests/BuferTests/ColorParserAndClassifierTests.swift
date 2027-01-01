import CoreGraphics
import Foundation
import ImageIO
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

        let slashRGB = try XCTUnwrap(ColorParser.parse("rgb(255 128 0 / 50%)"))
        XCTAssertEqual(slashRGB.red, 1, accuracy: 0.0001)
        XCTAssertEqual(slashRGB.green, 128.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(slashRGB.blue, 0, accuracy: 0.0001)
        XCTAssertEqual(slashRGB.alpha, 0.5, accuracy: 0.0001)

        let slashRGBA = try XCTUnwrap(ColorParser.parse("rgba(10 20 30 / 0.25)"))
        XCTAssertEqual(slashRGBA.red, 10.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(slashRGBA.green, 20.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(slashRGBA.blue, 30.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(slashRGBA.alpha, 0.25, accuracy: 0.0001)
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

        let turnSlash = try XCTUnwrap(ColorParser.parse("hsl(0.5turn 100% 50% / 0.25)"))
        XCTAssertEqual(turnSlash.red, 0, accuracy: 0.0001)
        XCTAssertEqual(turnSlash.green, 1, accuracy: 0.0001)
        XCTAssertEqual(turnSlash.blue, 1, accuracy: 0.0001)
        XCTAssertEqual(turnSlash.alpha, 0.25, accuracy: 0.0001)

        let gradHSL = try XCTUnwrap(ColorParser.parse("hsl(200grad, 100%, 50%)"))
        XCTAssertEqual(gradHSL.hexString, "#00FFFF")

        let radHSL = try XCTUnwrap(ColorParser.parse("hsla(3.141592653589793rad 100% 50% / 50%)"))
        XCTAssertEqual(radHSL.red, 0, accuracy: 0.001)
        XCTAssertEqual(radHSL.green, 1, accuracy: 0.001)
        XCTAssertEqual(radHSL.blue, 1, accuracy: 0.001)
        XCTAssertEqual(radHSL.alpha, 0.5, accuracy: 0.0001)
    }

    func testColorPayloadDecodeClampsOutOfRangeChannels() throws {
        let json = """
        {"red": 2.5, "green": -0.75, "blue": 0.5, "alpha": 99.0, "rawValue": "#custom"}
        """
        let decoded = try JSONDecoder().decode(ColorPayload.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.red, 1.0, accuracy: 0.0001)
        XCTAssertEqual(decoded.green, 0.0, accuracy: 0.0001)
        XCTAssertEqual(decoded.blue, 0.5, accuracy: 0.0001)
        XCTAssertEqual(decoded.alpha, 1.0, accuracy: 0.0001)
        XCTAssertEqual(decoded.rawValue, "#custom")
        XCTAssertEqual(decoded.hexString, "#FF0080")
        XCTAssertEqual(decoded.rgbString, "rgb(255, 0, 128)")

        let negativeAlphaJSON = """
        {"red": -10, "green": 0.25, "blue": 5, "alpha": -0.5, "rawValue": "#neg"}
        """
        let decodedNeg = try JSONDecoder().decode(ColorPayload.self, from: Data(negativeAlphaJSON.utf8))
        XCTAssertEqual(decodedNeg.red, 0.0, accuracy: 0.0001)
        XCTAssertEqual(decodedNeg.green, 0.25, accuracy: 0.0001)
        XCTAssertEqual(decodedNeg.blue, 1.0, accuracy: 0.0001)
        XCTAssertEqual(decodedNeg.alpha, 0.0, accuracy: 0.0001)
        XCTAssertEqual(decodedNeg.hexString, "#0040FF00")
    }

    func testRGBToHSLClampsSaturationNearWhiteAndBlack() {
        let nearWhite = ColorParser.rgbToHSL(red: 1.0, green: 1.0 - 2e-7, blue: 1.0 - 2e-7)
        XCTAssertTrue(nearWhite.saturation.isFinite)
        XCTAssertGreaterThanOrEqual(nearWhite.saturation, 0.0)
        XCTAssertLessThanOrEqual(nearWhite.saturation, 1.0)
        XCTAssertGreaterThanOrEqual(nearWhite.lightness, 0.0)
        XCTAssertLessThanOrEqual(nearWhite.lightness, 1.0)
        XCTAssertGreaterThanOrEqual(nearWhite.hue, 0.0)
        XCTAssertLessThan(nearWhite.hue, 360.0)

        let nearBlack = ColorParser.rgbToHSL(red: 2e-7, green: 0.0, blue: 0.0)
        XCTAssertTrue(nearBlack.saturation.isFinite)
        XCTAssertGreaterThanOrEqual(nearBlack.saturation, 0.0)
        XCTAssertLessThanOrEqual(nearBlack.saturation, 1.0)
        XCTAssertGreaterThanOrEqual(nearBlack.lightness, 0.0)
        XCTAssertLessThanOrEqual(nearBlack.lightness, 1.0)

        let outOfRange = ColorParser.rgbToHSL(red: 1.5, green: -0.2, blue: 0.5)
        XCTAssertGreaterThanOrEqual(outOfRange.saturation, 0.0)
        XCTAssertLessThanOrEqual(outOfRange.saturation, 1.0)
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
            "oklch(62.3% 0.2 250 / 0.5 / 0.5)",
            "rgb(255, 128, 0 / 50%)",
            "rgb(255 128 0 / 1.5)",
            "rgb(255 128 0 / 0.5 / 0.5)",
            "rgb(255 128 0 / )",
            "hsl(120, 100%, 50% / 0.5)",
            "hsl(120 100% 50% / 150%)"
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
        XCTAssertEqual(result.files.map(\.name), ["alpha.txt", "beta.pdf"])
        XCTAssertEqual(result.files.map(\.byteSize), [4, 6])
        XCTAssertEqual(result.title, "alpha.txt +1")

        let reordered = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(fileURLs: [second, first])))
        let originalPair = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(fileURLs: [first, second])))
        XCTAssertEqual(reordered.contentHash, originalPair.contentHash)
        XCTAssertEqual(result.contentHash, originalPair.contentHash)
    }

    func testFileClassificationDeduplicatesStandardizedPathsAndCapsAt500() throws {
        let directory = try makeTestDirectory()
        defer { removeTestDirectory(directory) }

        let dupA = directory.appendingPathComponent("same.txt")
        let dupB = directory.appendingPathComponent(".").appendingPathComponent("same.txt")
        let dupResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(fileURLs: [dupA, dupB])))
        XCTAssertEqual(dupResult.type, .file)
        XCTAssertEqual(dupResult.files.count, 1)
        XCTAssertEqual(dupResult.title, "same.txt")

        let manyURLs = (0..<650).map { index in
            directory.appendingPathComponent("file-\(index).txt")
        }
        let cappedResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(fileURLs: manyURLs)))
        XCTAssertEqual(cappedResult.type, .file)
        XCTAssertEqual(cappedResult.files.count, ContentClassifier.maxFileEntries)
        XCTAssertEqual(cappedResult.files.count, 500)
        XCTAssertEqual(cappedResult.title, "file-0.txt +499")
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

        for invalidLink in [
            "https://...",
            "https://.",
            "https://..",
            "https://a..b",
            "https://.example.com",
            "mailto:not-an-email",
            "mailto://alice@example.com",
            "mailto:"
        ] {
            let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: invalidLink)))
            XCTAssertEqual(result.type, .text, "Expected plain text for invalid link '\(invalidLink)'")
            XCTAssertNil(result.urlString)
        }

        let longValidURL = "https://example.com/" + String(repeating: "a", count: 300)
        let longLink = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: longValidURL)))
        XCTAssertEqual(longLink.type, .link)
        XCTAssertEqual(longLink.urlString, longValidURL)
        XCTAssertEqual(longLink.title.count, 200)
        XCTAssertTrue(longValidURL.hasPrefix(longLink.title))

        let oversizedURL = "https://example.com/" + String(repeating: "x", count: ContentClassifier.maxLinkPayloadBytes)
        let oversizedResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: oversizedURL)))
        XCTAssertEqual(oversizedResult.type, .text)
        XCTAssertNil(oversizedResult.urlString)
        XCTAssertEqual(oversizedResult.title.count, 200)

        let multiMBURL = "https://example.com/" + String(repeating: "z", count: BuferConstants.maxTextPayloadBytes)
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(plainText: multiMBURL)))

        let longValidMailto = "mailto:alice@example.com?body=" + String(repeating: "m", count: 400)
        let longMailtoResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: longValidMailto)))
        XCTAssertEqual(longMailtoResult.type, .link)
        XCTAssertEqual(longMailtoResult.urlString, longValidMailto)
        XCTAssertEqual(longMailtoResult.title.count, 200)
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

    func testRTFOnlyExtractorHandlesSurrogatesCodepagesTypographyAndEdgeCases() throws {
        // UTF-16 surrogate pair for 😀 (U+1F600 = 0xD83D 0xDE00 = -10179, -8704)
        let emojiRTF = Data("{\\rtf1\\ansi\\uc1 Hi \\u-10179?\\u-8704?!}".utf8)
        let emojiResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: emojiRTF)))
        XCTAssertEqual(emojiResult.plainText, "Hi 😀!")
        XCTAssertEqual(emojiResult.title, "Hi 😀!")

        // Cyrillic CP1251 (\'cf\'f0\'e8\'e2\'e5\'f2 = Привет)
        let cyrillicRTF = Data("{\\rtf1\\ansi\\ansicpg1251 \\'cf\\'f0\\'e8\\'e2\\'e5\\'f2, \\'ec\\'e8\\'f0!}".utf8)
        let cyrillicResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: cyrillicRTF)))
        XCTAssertEqual(cyrillicResult.plainText, "Привет, мир!")
        XCTAssertEqual(cyrillicResult.title, "Привет, мир!")

        // CP1252 default smart quotes (\'93 / \'94) and typography controls
        let typographyRTF = Data(
            "{\\rtf1\\ansi \\'93Hi\\'94\\emdash a\\endash b \\lquote c\\rquote  \\ldblquote d\\rdblquote \\bullet item}".utf8
        )
        let typographyResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: typographyRTF)))
        XCTAssertEqual(typographyResult.plainText, "\u{201C}Hi\u{201D}\u{2014}a\u{2013}b \u{2018}c\u{2019} \u{201C}d\u{201D}\u{2022}item")

        let ucRTF = Data("{\\rtf1\\ansi\\uc2 {\\uc0 \\u1040}B\\u1041\\'3f\\'3fC}".utf8)
        let ucResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: ucRTF)))
        XCTAssertEqual(ucResult.plainText, "АBБC")

        // A missing \ucN fallback character must not swallow the control word that follows
        let missingFallbackRTF = Data("{\\rtf1\\ansi\\uc1 \\u1040\\b B}".utf8)
        let missingFallbackResult = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(rtfData: missingFallbackRTF))
        )
        XCTAssertEqual(missingFallbackResult.plainText, "\u{0410}B")

        // 2-byte control symbols (\~, \_, \-) and malformed \' fallbacks after \uN
        let fallbackCases: [(rtf: String, expected: String)] = [
            ("{\\rtf1\\ansi\\uc1 \\u160\\~Hello}", "\u{00A0}Hello"),
            ("{\\rtf1\\ansi\\uc1 \\u8209\\_word}", "\u{2011}word"),
            ("{\\rtf1\\ansi\\uc1 \\u173\\-word}", "\u{00AD}word"),
            ("{\\rtf1\\ansi\\uc2 \\u1041\\'3f\\'3fHello}", "\u{0411}Hello"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\'ZzHello}", "\u{0410}ZzHello"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\'aZHello}", "\u{0410}aZHello"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\'a", "\u{0410}"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\'", "\u{0410}"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\'a}", "\u{0410}a"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\'}Hello", "\u{0410}Hello"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\\r\nHello}", "\u{0410}Hello"),
            ("{\\rtf1\\ansi\\uc1 \\u1040\\", "\u{0410}")
        ]
        for testCase in fallbackCases {
            let result = try XCTUnwrap(
                ContentClassifier.classify(PasteboardSnapshot(rtfData: Data(testCase.rtf.utf8)))
            )
            XCTAssertEqual(result.plainText, testCase.expected, "Unexpected output for RTF: \(testCase.rtf)")
        }

        let skippedRTF = Data(
            "{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}}{\\*\\generator Secret;}Visible text}".utf8
        )
        let skippedResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: skippedRTF)))
        XCTAssertEqual(skippedResult.plainText, "Visible text")
        XCTAssertEqual(skippedResult.title, "Visible text")

        for truncated in [
            "{\\rtf1\\ansi Safe\\'",
            "{\\rtf1\\ansi Safe\\'a",
            "{\\rtf1\\ansi Safe\\",
            "{\\rtf1\\ansi Safe\\u-10179"
        ] {
            let result = try XCTUnwrap(
                ContentClassifier.classify(PasteboardSnapshot(rtfData: Data(truncated.utf8)))
            )
            XCTAssertEqual(result.plainText, "Safe", "Unexpected output for truncated RTF: \(truncated)")
        }
    }

    func testHTMLOnlySnapshotExtractsSearchablePlainTextAndTitle() throws {
        let html = Data(
            "<html><head><style>body{color:red}</style><title>Hidden</title></head><body><!--StartFragment--><p>Hello &amp; <b>world</b> &#x1F600;</p><p>Second line</p><script>alert(1)</script><!--EndFragment--></body></html>".utf8
        )
        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: html)))
        XCTAssertEqual(result.type, .text)
        XCTAssertEqual(result.plainText, "Hello & world 😀\nSecond line")
        XCTAssertEqual(result.title, "Hello & world 😀")
        XCTAssertEqual(result.characterCount, result.plainText?.count)
        XCTAssertEqual(result.wordCount, 6)
        XCTAssertEqual(result.contentHash, testSHA256Hex(html))

        let markupOnlyHTML = Data("<div><!-- comment --><img src=\"icon.png\"></div>".utf8)
        let emptyResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: markupOnlyHTML)))
        XCTAssertEqual(emptyResult.type, .text)
        XCTAssertNil(emptyResult.plainText)
        XCTAssertEqual(emptyResult.title, "")
        XCTAssertEqual(emptyResult.characterCount, 0)
        XCTAssertEqual(emptyResult.wordCount, 0)
        XCTAssertEqual(emptyResult.contentHash, testSHA256Hex(markupOnlyHTML))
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

        let idnEmail = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(plainText: "user@example.xn--p1ai"))
        )
        XCTAssertEqual(idnEmail.type, .email)
        XCTAssertEqual(idnEmail.title, "user@example.xn--p1ai")
        XCTAssertEqual(idnEmail.urlString, "mailto:user@example.xn--p1ai")
        XCTAssertTrue(ContentClassifier.isValidEmailAddress("user@example.XN--P1AI"))
        XCTAssertTrue(ContentClassifier.isValidEmailAddress("user@example.xn--vermgensberatung-pwb"))

        for nonEmail in [
            "user@localhost",
            "@example.com",
            "user@",
            "user..name@example.com",
            "user@-example.com",
            "hello user@example.com",
            "user@example.xn--",
            "user@example.xn--a",
            "user@example.xn---a",
            "user@example.xn--a-"
        ] {
            let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: nonEmail)))
            XCTAssertEqual(result.type, .text, "Expected plain text for '\(nonEmail)'")
        }
    }

    func testClassifierRejectsPixelBombAndTruncatedPNGs() throws {
        XCTAssertEqual(BuferConstants.maxImageDimension, 16_384)
        XCTAssertEqual(BuferConstants.maxImagePixels, 64_000_000)

        let bombPNG = makeCraftedHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertLessThan(bombPNG.count, 1024)
        let bombSource = try XCTUnwrap(CGImageSourceCreateWithData(bombPNG as CFData, nil))
        XCTAssertNil(BuferImageCodec.validateHeader(of: bombSource))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(imageData: bombPNG, imageIsPNG: true)))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(imageData: bombPNG, imageIsPNG: false)))

        let wideBombPNG = makeCraftedHeaderPNG(width: 20_000, height: 4)
        XCTAssertLessThan(wideBombPNG.count, 1024)
        let wideSource = try XCTUnwrap(CGImageSourceCreateWithData(wideBombPNG as CFData, nil))
        let wideProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(wideSource, 0, nil) as? [CFString: Any])
        XCTAssertEqual((wideProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 20_000)
        XCTAssertEqual((wideProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 4)
        XCTAssertNil(BuferImageCodec.validateHeader(of: wideSource))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(imageData: wideBombPNG, imageIsPNG: true)))
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(imageData: wideBombPNG, imageIsPNG: false)))

        let squarePNG = makeTestPNG(width: 80, height: 80)
        let squareSource = try XCTUnwrap(CGImageSourceCreateWithData(squarePNG as CFData, nil))
        XCTAssertNotNil(BuferImageCodec.validateHeader(of: squareSource, maxDimension: 100, maxPixels: 6_400))
        XCTAssertNil(BuferImageCodec.validateHeader(of: squareSource, maxDimension: 100, maxPixels: 6_399))

        let truncatedPNG = makeCraftedHeaderPNG(width: 32, height: 32, includeIDAT: false)
        XCTAssertNil(ContentClassifier.classify(PasteboardSnapshot(imageData: truncatedPNG, imageIsPNG: true)))

        let pdfData = Data("%PDF-1.4\n%%EOF\n".utf8)
        if let pdfSource = CGImageSourceCreateWithData(pdfData as CFData, nil) {
            XCTAssertNil(BuferImageCodec.validateHeader(of: pdfSource))
        }
        XCTAssertNil(BuferImageCodec.decodeBoundedImage(from: pdfData))
    }

    func testClassifierNormalizesEXIFRotatedJPEGDimensionsOutputAndThumbnail() throws {
        let rotatedJPEG = makeEXIFRotatedSplitJPEG(rawWidth: 200, rawHeight: 100, orientation: 6, quality: 0.95)
        let result = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(imageData: rotatedJPEG, imageIsPNG: false))
        )
        XCTAssertEqual(result.type, .image)
        let image = try XCTUnwrap(result.image)
        XCTAssertEqual(image.width, 100)
        XCTAssertEqual(image.height, 200)
        XCTAssertEqual(result.title, "100×200")

        let decodedFull = try XCTUnwrap(decodeRawCGImage(from: image.pngData))
        XCTAssertEqual(decodedFull.width, 100)
        XCTAssertEqual(decodedFull.height, 200)
        let fullTop = try XCTUnwrap(sampleRGBPixel(in: decodedFull, xFromLeft: 50, yFromTop: 25))
        let fullBottom = try XCTUnwrap(sampleRGBPixel(in: decodedFull, xFromLeft: 50, yFromTop: 175))
        XCTAssertGreaterThan(fullTop.r, 200)
        XCTAssertLessThan(fullTop.b, 60)
        XCTAssertGreaterThan(fullBottom.b, 200)
        XCTAssertLessThan(fullBottom.r, 60)

        let decodedThumb = try XCTUnwrap(decodeRawCGImage(from: image.thumbnailData))
        XCTAssertEqual(decodedThumb.width, 64)
        XCTAssertEqual(decodedThumb.height, 128)
        let thumbTop = try XCTUnwrap(sampleRGBPixel(in: decodedThumb, xFromLeft: 32, yFromTop: 16))
        let thumbBottom = try XCTUnwrap(sampleRGBPixel(in: decodedThumb, xFromLeft: 32, yFromTop: 112))
        XCTAssertGreaterThan(thumbTop.r, 200)
        XCTAssertLessThan(thumbTop.b, 60)
        XCTAssertGreaterThan(thumbBottom.b, 200)
        XCTAssertLessThan(thumbBottom.r, 60)
    }

    func testBuferHashingSHA256HexMatchesReference() {
        XCTAssertEqual(
            BuferHashing.sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            BuferHashing.sha256Hex(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )

        let samples: [Data] = [
            Data(),
            Data("hello world".utf8),
            Data("Привет, мир! 🚀".utf8),
            Data(0...255)
        ]
        for sample in samples {
            let actual = BuferHashing.sha256Hex(sample)
            let expected = testSHA256Hex(sample)
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(actual.count, 64)
        }
    }

    // MARK: - Helpers

    private func preparePNGThumbnail(data: Data) -> (width: Int, height: Int) {
        let image = decodeRawCGImage(from: data)!
        return (image.width, image.height)
    }

    private func decodeRawCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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

    func testHTMLOnlySnapshotDecodesTypographicAndUppercaseEntities() throws {
        let html = Data("<p>&laquo;A&raquo; &middot; 2&times;3 &AMP; &LAQUO;B&RAQUO;&NBSP;&#x41;&#0;&#xD800;</p>".utf8)
        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: html)))
        XCTAssertEqual(result.plainText, "«A» · 2×3 & «B» A&#0;&#xD800;")
    }

    func testColorHueRoundingNeverEmits360() throws {
        let sample1 = try XCTUnwrap(ColorParser.parse("rgb(120, 50, 75)"))
        XCTAssertTrue(sample1.oklchString.hasSuffix(" 0)"), "Expected OKLCH hue 0, got \(sample1.oklchString)")

        let sample2 = try XCTUnwrap(ColorParser.parse("rgb(125, 45, 75)"))
        XCTAssertTrue(sample2.oklchString.hasSuffix(" 0)"), "Expected OKLCH hue 0, got \(sample2.oklchString)")

        let nearRed = try XCTUnwrap(ColorParser.parse("hsl(359.98, 100%, 50%)"))
        XCTAssertEqual(nearRed.hslString, "hsl(0, 100%, 50%)")
        XCTAssertEqual(ColorParser.formatHue(359.98, maxFractionDigits: 1), "0")
        XCTAssertEqual(ColorParser.formatHue(360.0, maxFractionDigits: 1), "0")
        XCTAssertEqual(ColorParser.formatHue(359.94, maxFractionDigits: 1), "359.9")
    }

    func testColorParserRejectsHexFloatsAndNonCSSNumbersWhileAllowingScientificNotation() throws {
        for invalid in [
            "rgb(0xff, 0x0, 0x80)",
            "hsl(0x78deg, 100%, 50%)",
            "oklch(0x1p-1 0.1 120)",
            "rgb(0X10, 0, 0)",
            "rgb(nan, 0, 0)",
            "rgb(inf, 0, 0)",
            "rgb(1_00, 0, 0)",
            "rgb(1., 0, 0)",
            "hsl(0x1p4, 100%, 50%)",
            "oklch(0.5 0x1p-2 120)"
        ] {
            XCTAssertNil(ColorParser.parse(invalid), "Expected rejection for '\(invalid)'")
        }

        let sciRGB = try XCTUnwrap(ColorParser.parse("rgb(1e2, 50, 25)"))
        XCTAssertEqual(sciRGB.rgbString, "rgb(100, 50, 25)")

        let sciOKLCH = try XCTUnwrap(ColorParser.parse("oklch(5e-1 0.1 1.2e2)"))
        XCTAssertEqual(sciOKLCH.alpha, 1, accuracy: 0.0001)
        let expectedOKLCH = ColorParser.oklchToRGB(lightness: 0.5, chroma: 0.1, hue: 120)
        XCTAssertEqual(sciOKLCH.red, expectedOKLCH.red, accuracy: 0.0001)
        XCTAssertEqual(sciOKLCH.green, expectedOKLCH.green, accuracy: 0.0001)
        XCTAssertEqual(sciOKLCH.blue, expectedOKLCH.blue, accuracy: 0.0001)
    }

    func testHTMLRawTextTagsAreNeverSelfClosing() throws {
        let scriptHTML = Data("<script src=https://example.com/>alert(1)</script><p>Safe</p>".utf8)
        let scriptResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: scriptHTML)))
        XCTAssertEqual(scriptResult.plainText, "Safe")

        let styleHTML = Data("<style id=x/>body{color:red}</style><p>Safe</p>".utf8)
        let styleResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: styleHTML)))
        XCTAssertEqual(styleResult.plainText, "Safe")
    }

    func testRTFExtractorDropsEmbeddedNULs() throws {
        let rtf = Data("{\\rtf1\\ansi A\\u0?B\\'00C}".utf8)
        let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: rtf)))
        XCTAssertEqual(result.plainText, "ABC")
        XCTAssertFalse(result.plainText?.unicodeScalars.contains("\0") ?? true)

        var rawBytes = Array("{\\rtf1\\ansi X".utf8)
        rawBytes.append(0x00)
        rawBytes.append(contentsOf: "Y}".utf8)
        let rawResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: Data(rawBytes))))
        XCTAssertEqual(rawResult.plainText, "XY")
        XCTAssertFalse(rawResult.plainText?.unicodeScalars.contains("\0") ?? true)

        // UTF-7 (+AAA-) decodes from non-zero bytes to U+0000 and must be stripped
        let utf7RTF = Data("{\\rtf1\\ansicpg65000 A\\'2b\\'41\\'41\\'41\\'2dB}".utf8)
        let utf7Result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: utf7RTF)))
        XCTAssertEqual(utf7Result.plainText, "AB")
        XCTAssertFalse(utf7Result.plainText?.unicodeScalars.contains("\0") ?? true)

        // Dropped NUL must flush pending multibyte sequences so bytes do not splice into "é"
        let splitUTF8RTF = Data("{\\rtf1\\ansicpg65001 \\'c3\\'00\\'a9}".utf8)
        let splitUTF8Result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: splitUTF8RTF)))
        XCTAssertNotEqual(splitUTF8Result.plainText, "é")
        XCTAssertFalse(splitUTF8Result.plainText?.unicodeScalars.contains("\0") ?? true)
    }

    func testHTMLEntityDecoderRejectsSignedNumericEntities() {
        XCTAssertNil(HTMLEntityDecoder.resolve("#+65"))
        XCTAssertNil(HTMLEntityDecoder.resolve("#x+41"))
        XCTAssertNil(HTMLEntityDecoder.resolve("#-65"))
        XCTAssertEqual(HTMLEntityDecoder.resolve("#65"), "A")
        XCTAssertEqual(HTMLEntityDecoder.resolve("#x41"), "A")

        let html = Data("<p>&#+65; &#x+41; &#-65; &#65; &#x41;</p>".utf8)
        let result = ContentClassifier.classify(PasteboardSnapshot(htmlData: html))
        XCTAssertEqual(result?.plainText, "&#+65; &#x+41; &#-65; A A")
    }

    func testRTFExtractorTreatsEscapedLineBreaksAsParagraphBreaks() throws {
        for escapedBreak in ["\n", "\r\n", "\r"] {
            let rtf = Data("{\\rtf1\\ansi First line\\\(escapedBreak)Second line}".utf8)
            let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(rtfData: rtf)))
            XCTAssertEqual(result.plainText, "First line\nSecond line")
            XCTAssertEqual(result.title, "First line")
            XCTAssertEqual(result.wordCount, 4)
        }
    }

    func testHTMLExtractorPreservesCustomElementNamesAndSkipsRealRawTags() throws {
        let customHTML = Data(
            "<template-card>Hello</template-card><head-bar>Nav</head-bar><p>World</p>".utf8
        )
        let customResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: customHTML)))
        XCTAssertEqual(customResult.plainText, "HelloNav\nWorld")

        let badgeHTML = Data("<p-badge>A</p-badge><p-badge>B</p-badge>".utf8)
        let badgeResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: badgeHTML)))
        XCTAssertEqual(badgeResult.plainText, "AB")

        let realSkippedHTML = Data(
            "<template>Hidden</template><script>/*</script-fake>*/x()</script><p>Visible</p>".utf8
        )
        let realSkippedResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: realSkippedHTML)))
        XCTAssertEqual(realSkippedResult.plainText, "Visible")

        let xmlNameHTML = Data(
            "<script_x>One</script_x><style.x>Two</style.x><head:bar>Three</head:bar>".utf8
        )
        let xmlNameResult = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(htmlData: xmlNameHTML)))
        XCTAssertEqual(xmlNameResult.plainText, "OneTwoThree")
    }

    func testClassifierRejectsQueryOnlyMailtoAndPreservesValidMailto() throws {
        for queryOnly in [
            "mailto:?to=user@example.com",
            "mailto:?subject=foo@bar.com",
            "mailto:?cc=a@b.com,b@c.com",
            "mailto:?user@example.com"
        ] {
            let result = try XCTUnwrap(ContentClassifier.classify(PasteboardSnapshot(plainText: queryOnly)))
            XCTAssertEqual(result.type, .text, "Expected plain text for '\(queryOnly)'")
            XCTAssertNil(result.urlString, "Expected nil urlString for '\(queryOnly)'")
        }

        let singleMailto = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(plainText: "mailto:user@example.com?subject=hi"))
        )
        XCTAssertEqual(singleMailto.type, .email)
        XCTAssertEqual(singleMailto.title, "user@example.com")
        XCTAssertEqual(singleMailto.urlString, "mailto:user@example.com?subject=hi")

        let multiMailto = try XCTUnwrap(
            ContentClassifier.classify(PasteboardSnapshot(plainText: "mailto:a@b.com,b@c.com?subject=hi"))
        )
        XCTAssertEqual(multiMailto.type, .link)
        XCTAssertEqual(multiMailto.urlString, "mailto:a@b.com,b@c.com?subject=hi")
    }
}
