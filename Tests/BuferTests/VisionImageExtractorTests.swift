import CoreGraphics
import XCTest
@testable import Bufer

final class VisionImageExtractorTests: XCTestCase {
    // MARK: - Menu-icon hallucinations (must strip)

    func testStripsBulletMenuIconWhenVisionAbsorbsGapIntoFirstWord() {
        // Mirrors macOS 27.3.1 Vision boxes for a 24x24 rounded icon + 24px gap before "Save as File..."
        // in a 520px-wide menu image: Vision folds the gap into "Save" (avgNext ≈ 17.1px), while
        // the full remaining label "Save as File..." (13 non-space chars) stays near ~11.8px/char.
        let saveToken = CGRect(x: 0.0346, y: 0.65, width: 0.0437, height: 0.1368)
        let saveNextWord = CGRect(x: 0.0846, y: 0.65, width: 0.1312, height: 0.1368)
        let saveRest = CGRect(x: 0.0846, y: 0.65, width: 0.2962, height: 0.1368)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: saveToken,
                nextWordBox: saveNextWord,
                nextWordCount: 4,
                restBox: saveRest,
                restNonSpaceCount: 13,
                isDisputed: false
            )
        )

        // Mirrors "• Copy Text from Image" (17 non-space chars in rest).
        let copyToken = CGRect(x: 0.0346, y: 0.40, width: 0.0500, height: 0.1368)
        let copyNextWord = CGRect(x: 0.0909, y: 0.40, width: 0.1312, height: 0.1368)
        let copyRest = CGRect(x: 0.0909, y: 0.40, width: 0.4400, height: 0.1368)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: copyToken,
                nextWordBox: copyNextWord,
                nextWordCount: 4,
                restBox: copyRest,
                restNonSpaceCount: 17,
                isDisputed: true
            )
        )

        // Mirrors "• Delete Entry" where Vision preserves the empty icon-to-label gap between boxes.
        let deleteToken = CGRect(x: 0.0346, y: 0.15, width: 0.0375, height: 0.1368)
        let deleteNextWord = CGRect(x: 0.1159, y: 0.15, width: 0.1312, height: 0.1368)
        let deleteRest = CGRect(x: 0.1159, y: 0.15, width: 0.2419, height: 0.1368)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: deleteToken,
                nextWordBox: deleteNextWord,
                nextWordCount: 6,
                restBox: deleteRest,
                restNonSpaceCount: 11,
                isDisputed: false
            )
        )
    }

    func testStripsNarrowSymbolAndDisputedTokenWithWideMenuSpan() {
        // Average char width = 0.020 (next word = 5 chars, width = 0.100).
        // Narrow symbol token (widthRatio = 0.60) + realistic 1.50x menu gap -> spanRatio = 2.10 (>= 1.72).
        let narrowToken = CGRect(x: 0.040, y: 0.50, width: 0.012, height: 0.10)
        let nextWord = CGRect(x: 0.082, y: 0.50, width: 0.100, height: 0.10)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: narrowToken,
                nextWordBox: nextWord,
                nextWordCount: 5,
                isDisputed: false
            )
        )

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "l",
                tokenBox: narrowToken,
                nextWordBox: nextWord,
                nextWordCount: 5,
                isDisputed: true
            )
        )

        // Undisputed narrow alphanumeric with a wide column gap stays preserved (e.g. tabular data).
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "A",
                tokenBox: narrowToken,
                nextWordBox: nextWord,
                nextWordCount: 5,
                isDisputed: false
            )
        )
    }

    func testStripsWideUndisputedAlphanumericIconHallucination() {
        // Average char width = 0.020; token width = 0.040 (widthRatio = 2.00 >= 1.80).
        let wideIconBox = CGRect(x: 0.040, y: 0.50, width: 0.040, height: 0.12)
        let nextWordBox = CGRect(x: 0.086, y: 0.50, width: 0.080, height: 0.12)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "C",
                tokenBox: wideIconBox,
                nextWordBox: nextWordBox,
                nextWordCount: 4,
                isDisputed: false
            )
        )
    }

    // MARK: - Legitimate prose and bullet lists (must preserve)

    func testPreservesNormalBulletedListsAndNarrowSpacedBullets() {
        // Proportional "• Regular bullet" (13 non-space chars in "Regular bullet").
        let bulletToken = CGRect(x: 0.0393, y: 0.20, width: 0.0161, height: 0.1091)
        let regularNext = CGRect(x: 0.0607, y: 0.20, width: 0.1339, height: 0.1091)
        let bulletRest = CGRect(x: 0.0607, y: 0.20, width: 0.2464, height: 0.1091)

        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: bulletToken,
                nextWordBox: regularNext,
                nextWordCount: 7,
                restBox: bulletRest,
                restNonSpaceCount: 13,
                isDisputed: true
            )
        )

        // Monospace "• Regular bullet" (wider bullet glyph, still under thresholds).
        let monoCharWidth = 0.020
        let monoBullet = CGRect(x: 0.040, y: 0.20, width: monoCharWidth * 1.38, height: 0.10)
        let monoNext = CGRect(x: 0.040 + monoCharWidth * 1.58, y: 0.20, width: monoCharWidth * 7.0, height: 0.10)
        let monoRest = CGRect(x: monoNext.minX, y: 0.20, width: monoCharWidth * 13.0, height: 0.10)

        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: monoBullet,
                nextWordBox: monoNext,
                nextWordCount: 7,
                restBox: monoRest,
                restNonSpaceCount: 13,
                isDisputed: true
            )
        )

        // Narrow bullet/dash (widthRatio = 0.40) with ~1.2x spacing -> spanRatio = 1.60 (< 1.72) stays preserved.
        let narrowBullet = CGRect(x: 0.040, y: 0.20, width: monoCharWidth * 0.40, height: 0.10)
        let spacedNext = CGRect(x: 0.040 + monoCharWidth * 1.60, y: 0.20, width: monoCharWidth * 5.0, height: 0.10)
        for marker in ["•", "-"] {
            XCTAssertFalse(
                VisionImageExtractor.shouldStripLeadingToken(
                    firstToken: marker,
                    tokenBox: narrowBullet,
                    nextWordBox: spacedNext,
                    nextWordCount: 5,
                    isDisputed: true
                ),
                "Narrow list marker '\(marker)' with 1.2x spacing should be preserved"
            )
        }

        // Hyphen, asterisk, and bullet list items ("- Dash item", "* Star item", "• Item text").
        let symbolToken = CGRect(x: 0.040, y: 0.40, width: 0.020, height: 0.10)
        let symbolNext = CGRect(x: 0.064, y: 0.40, width: 0.080, height: 0.10)
        let symbolRest = CGRect(x: 0.064, y: 0.40, width: 0.165, height: 0.10)

        for marker in ["-", "*", "•"] {
            XCTAssertFalse(
                VisionImageExtractor.shouldStripLeadingToken(
                    firstToken: marker,
                    tokenBox: symbolToken,
                    nextWordBox: symbolNext,
                    nextWordCount: 4,
                    restBox: symbolRest,
                    restNonSpaceCount: 8,
                    isDisputed: true
                ),
                "Normal list marker '\(marker)' should be preserved"
            )
        }
    }

    func testPreservesSingleLetterEnglishAndCyrillicWords() {
        // "A quick brown fox"
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "A",
                tokenBox: CGRect(x: 0.0393, y: 0.75, width: 0.0246, height: 0.1000),
                nextWordBox: CGRect(x: 0.0688, y: 0.75, width: 0.0982, height: 0.1000),
                nextWordCount: 5,
                restBox: CGRect(x: 0.0688, y: 0.75, width: 0.2776, height: 0.1000),
                restNonSpaceCount: 13,
                isDisputed: false
            )
        )

        // "I am a developer" (disputed with "l")
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "I",
                tokenBox: CGRect(x: 0.0352, y: 0.55, width: 0.0161, height: 0.1177),
                nextWordBox: CGRect(x: 0.0557, y: 0.55, width: 0.0572, height: 0.1177),
                nextWordCount: 2,
                restBox: CGRect(x: 0.0557, y: 0.55, width: 0.2698, height: 0.1177),
                restNonSpaceCount: 12,
                isDisputed: true
            )
        )

        // "I ill with fever" (disputed, narrow nextWord "ill" would overstate ratio without restBox)
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "I",
                tokenBox: CGRect(x: 0.035, y: 0.55, width: 0.015, height: 0.10),
                nextWordBox: CGRect(x: 0.055, y: 0.55, width: 0.027, height: 0.10),
                nextWordCount: 3,
                restBox: CGRect(x: 0.055, y: 0.55, width: 0.216, height: 0.10),
                restNonSpaceCount: 12,
                isDisputed: true
            )
        )

        // "С новым годом" (Cyrillic)
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "С",
                tokenBox: CGRect(x: 0.0388, y: 0.35, width: 0.0302, height: 0.1138),
                nextWordBox: CGRect(x: 0.0731, y: 0.35, width: 0.1186, height: 0.1138),
                nextWordCount: 5,
                restBox: CGRect(x: 0.0731, y: 0.35, width: 0.2453, height: 0.1138),
                restNonSpaceCount: 10,
                isDisputed: false
            )
        )

        // Wide single letters ("W", "Ж") stay under the 1.80 undisputed threshold.
        for wideLetter in ["W", "Ж"] {
            XCTAssertFalse(
                VisionImageExtractor.shouldStripLeadingToken(
                    firstToken: wideLetter,
                    tokenBox: CGRect(x: 0.040, y: 0.35, width: 0.034, height: 0.10),
                    nextWordBox: CGRect(x: 0.078, y: 0.35, width: 0.100, height: 0.10),
                    nextWordCount: 5,
                    isDisputed: false
                ),
                "Wide single-letter word '\(wideLetter)' should be preserved"
            )
        }
    }

    // MARK: - Boundary and invalid input cases

    func testThresholdBoundaryCases() {
        // avgChar = 0.020 (nextWord width = 0.100 over 5 chars).
        let avg = 0.020
        let makeNext: (Double) -> CGRect = { minX in
            CGRect(x: minX, y: 0.50, width: avg * 5.0, height: 0.10)
        }

        // widthRatio boundary for undisputed alphanumeric: 1.79 vs 1.801.
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "A",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 1.79, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.99),
                nextWordCount: 5,
                isDisputed: false
            )
        )
        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "A",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 1.801, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 2.001),
                nextWordCount: 5,
                isDisputed: false
            )
        )

        // widthRatio boundary for symbol/disputed: 1.41 vs 1.421 (with small gap 0.20).
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 1.41, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.61),
                nextWordCount: 5,
                isDisputed: false
            )
        )
        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 1.421, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.621),
                nextWordCount: 5,
                isDisputed: false
            )
        )

        // spanRatio boundary for symbol/disputed: 1.71 vs 1.721 (widthRatio = 1.00).
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 1.00, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.71),
                nextWordCount: 5,
                isDisputed: false
            )
        )
        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 1.00, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.721),
                nextWordCount: 5,
                isDisputed: false
            )
        )
    }

    func testInvalidNegativeAndFallbackGeometryInputs() {
        let validToken = CGRect(x: 0.04, y: 0.50, width: 0.05, height: 0.10)
        let validNext = CGRect(x: 0.10, y: 0.50, width: 0.10, height: 0.10)

        // Invalid token strings, zero sizes, null, and non-finite rects return false.
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "",
                tokenBox: validToken,
                nextWordBox: validNext,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "1.",
                tokenBox: validToken,
                nextWordBox: validNext,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: .zero,
                nextWordBox: validNext,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: validToken,
                nextWordBox: .null,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: validToken,
                nextWordBox: validNext,
                nextWordCount: 0,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: .nan, y: 0.5, width: 0.05, height: 0.1),
                nextWordBox: validNext,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.04, y: 0.5, width: .infinity, height: 0.1),
                nextWordBox: validNext,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: validToken,
                nextWordBox: CGRect(x: 0.10, y: 0.5, width: .infinity, height: 0.1),
                nextWordCount: 5,
                isDisputed: true
            )
        )

        // Negative size.width rects are rejected (CoreGraphics .width returns abs(size.width)).
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.09, y: 0.50, width: -0.05, height: 0.10),
                nextWordBox: validNext,
                nextWordCount: 5,
                isDisputed: true
            )
        )
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: validToken,
                nextWordBox: CGRect(x: 0.20, y: 0.50, width: -0.10, height: 0.10),
                nextWordCount: 5,
                isDisputed: true
            )
        )

        // Invalid, negative, or infinite restBox falls back cleanly to nextWordBox (widthRatio = 2.50 -> true).
        for invalidRest in [
            CGRect.zero,
            CGRect.null,
            CGRect(x: 0.30, y: 0.50, width: -0.20, height: 0.10),
            CGRect(x: 0.10, y: 0.50, width: .infinity, height: 0.10)
        ] {
            XCTAssertTrue(
                VisionImageExtractor.shouldStripLeadingToken(
                    firstToken: "•",
                    tokenBox: validToken,
                    nextWordBox: validNext,
                    nextWordCount: 5,
                    restBox: invalidRest,
                    restNonSpaceCount: 10,
                    isDisputed: false
                )
            )
        }
    }

    func testExtractLeadingTokenPartsExposesExactRestRange() throws {
        let padded = "   •   Save as File...  \n"
        let parts = try XCTUnwrap(VisionImageExtractor.extractLeadingTokenParts(from: padded))
        XCTAssertEqual(parts.firstToken, "•")
        XCTAssertEqual(parts.nextWord, "Save")
        XCTAssertEqual(parts.rest, "Save as File...")
        XCTAssertEqual(String(padded[parts.restRange]), "Save as File...")
    }
}
