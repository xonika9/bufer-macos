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
        let saveObservation = CGRect(x: 0.0346, y: 0.65, width: 0.3462, height: 0.1368)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: saveToken,
                nextWordBox: saveNextWord,
                nextWordCount: 4,
                restBox: saveRest,
                restNonSpaceCount: 13,
                observationBox: saveObservation,
                isDisputed: false
            )
        )

        // Mirrors "• Copy Text from Image" (17 non-space chars in rest).
        let copyToken = CGRect(x: 0.0346, y: 0.40, width: 0.0500, height: 0.1368)
        let copyNextWord = CGRect(x: 0.0909, y: 0.40, width: 0.1312, height: 0.1368)
        let copyRest = CGRect(x: 0.0909, y: 0.40, width: 0.4400, height: 0.1368)
        let copyObservation = CGRect(x: 0.0346, y: 0.40, width: 0.4962, height: 0.1368)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: copyToken,
                nextWordBox: copyNextWord,
                nextWordCount: 4,
                restBox: copyRest,
                restNonSpaceCount: 17,
                observationBox: copyObservation,
                isDisputed: true
            )
        )

        // Mirrors "• Delete Entry" where Vision preserves the empty icon-to-label gap between boxes.
        let deleteToken = CGRect(x: 0.0346, y: 0.15, width: 0.0375, height: 0.1368)
        let deleteNextWord = CGRect(x: 0.1159, y: 0.15, width: 0.1312, height: 0.1368)
        let deleteRest = CGRect(x: 0.1159, y: 0.15, width: 0.2419, height: 0.1368)
        let deleteObservation = CGRect(x: 0.0346, y: 0.15, width: 0.3231, height: 0.1368)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: deleteToken,
                nextWordBox: deleteNextWord,
                nextWordCount: 6,
                restBox: deleteRest,
                restNonSpaceCount: 11,
                observationBox: deleteObservation,
                isDisputed: false
            )
        )
    }

    func testStripsNarrowSymbolAndDisputedTokenWithRealisticIconGap() {
        // Average char width = 0.020 (next word = 5 chars, width = 0.100).
        // Narrow symbol token (widthRatio = 0.45) + 1.20x visual gap -> spanRatio = 1.65 (< 1.72),
        // yet gapRatio = 1.20 (>= 1.15) identifies it as a separated icon.
        let narrowToken = CGRect(x: 0.040, y: 0.50, width: 0.009, height: 0.10)
        let nextWord = CGRect(x: 0.073, y: 0.50, width: 0.100, height: 0.10)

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

    func testStripsIconWhenObservationMinXExtendsLeftOfTokenBox() {
        // Average char width = 0.020. Token box alone looks normal (width = 0.018, ratio = 0.90),
        // but observationBox.minX starts 0.020 further left where the drawn icon begins,
        // giving effectiveTokenWidth = 0.038 (widthRatio = 1.90).
        let tokenBox = CGRect(x: 0.060, y: 0.50, width: 0.018, height: 0.10)
        let nextWordBox = CGRect(x: 0.083, y: 0.50, width: 0.100, height: 0.10)
        let observationBox = CGRect(x: 0.040, y: 0.50, width: 0.300, height: 0.10)

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: tokenBox,
                nextWordBox: nextWordBox,
                nextWordCount: 5,
                observationBox: observationBox,
                isDisputed: false
            )
        )

        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "O",
                tokenBox: tokenBox,
                nextWordBox: nextWordBox,
                nextWordCount: 5,
                observationBox: observationBox,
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

    func testPreservesNormalBulletedLists() {
        // Proportional "• Regular bullet" (13 non-space chars in "Regular bullet").
        let bulletToken = CGRect(x: 0.0393, y: 0.20, width: 0.0161, height: 0.1091)
        let regularNext = CGRect(x: 0.0607, y: 0.20, width: 0.1339, height: 0.1091)
        let bulletRest = CGRect(x: 0.0607, y: 0.20, width: 0.2464, height: 0.1091)
        let bulletObs = CGRect(x: 0.0393, y: 0.20, width: 0.2679, height: 0.1091)

        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: bulletToken,
                nextWordBox: regularNext,
                nextWordCount: 7,
                restBox: bulletRest,
                restNonSpaceCount: 13,
                observationBox: bulletObs,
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
                observationBox: CGRect(x: 0.040, y: 0.20, width: 0.30, height: 0.10),
                isDisputed: true
            )
        )

        // Hyphen and asterisk list items ("- Dash item", "* Star item").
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
                observationBox: CGRect(x: 0.0393, y: 0.75, width: 0.3071, height: 0.1000),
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
                observationBox: CGRect(x: 0.0352, y: 0.55, width: 0.2904, height: 0.1177),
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
                observationBox: CGRect(x: 0.035, y: 0.55, width: 0.236, height: 0.10),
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
                observationBox: CGRect(x: 0.0388, y: 0.35, width: 0.2797, height: 0.1138),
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

        // spanRatio boundary for symbol/disputed: 1.71 vs 1.721 (widthRatio = 1.00, gapRatio = 0.71 vs 0.721).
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

        // gapRatio boundary for narrow symbol: 1.14 vs 1.151 (widthRatio = 0.40, spanRatio = 1.54 vs 1.551 < 1.72).
        XCTAssertFalse(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 0.40, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.54),
                nextWordCount: 5,
                isDisputed: false
            )
        )
        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: CGRect(x: 0.040, y: 0.50, width: avg * 0.40, height: 0.10),
                nextWordBox: makeNext(0.040 + avg * 1.551),
                nextWordCount: 5,
                isDisputed: false
            )
        )
    }

    func testInvalidAndFallbackGeometryInputs() {
        let validToken = CGRect(x: 0.04, y: 0.50, width: 0.05, height: 0.10)
        let validNext = CGRect(x: 0.10, y: 0.50, width: 0.10, height: 0.10)

        // Invalid token strings, zero/negative sizes, and null/non-finite rects return false.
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

        // Invalid restBox / restNonSpaceCount falls back cleanly to nextWordBox (widthRatio = 2.50 -> true).
        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: validToken,
                nextWordBox: validNext,
                nextWordCount: 5,
                restBox: .zero,
                restNonSpaceCount: 0,
                observationBox: .null,
                isDisputed: false
            )
        )

        // Observation box starting to the right of tokenBox never shrinks tokenBox.
        XCTAssertTrue(
            VisionImageExtractor.shouldStripLeadingToken(
                firstToken: "•",
                tokenBox: validToken,
                nextWordBox: validNext,
                nextWordCount: 5,
                observationBox: CGRect(x: 0.08, y: 0.50, width: 0.12, height: 0.10),
                isDisputed: false
            )
        )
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
