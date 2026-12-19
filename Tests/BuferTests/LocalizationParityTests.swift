import Foundation
import XCTest
@testable import BuferCore

final class LocalizationParityTests: XCTestCase {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private var resources: URL {
        Self.repositoryRoot.appendingPathComponent("Sources/Bufer/Resources", isDirectory: true)
    }

    private func assertParity(
        fileName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let russian = loadStrings(
            from: resources.appendingPathComponent("ru.lproj/\(fileName)"),
            file: file,
            line: line
        )
        let english = loadStrings(
            from: resources.appendingPathComponent("en.lproj/\(fileName)"),
            file: file,
            line: line
        )

        XCTAssertFalse(russian.isEmpty, "Russian \(fileName) is empty", file: file, line: line)
        XCTAssertFalse(english.isEmpty, "English \(fileName) is empty", file: file, line: line)

        let russianKeys = Set(russian.keys)
        let englishKeys = Set(english.keys)
        XCTAssertEqual(
            russianKeys.subtracting(englishKeys),
            [],
            "Keys missing from English \(fileName)",
            file: file,
            line: line
        )
        XCTAssertEqual(
            englishKeys.subtracting(russianKeys),
            [],
            "Keys missing from Russian \(fileName)",
            file: file,
            line: line
        )

        for (language, table) in [("ru", russian), ("en", english)] {
            for (key, value) in table {
                XCTAssertFalse(
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty \(language) translation for \(key) in \(fileName)",
                    file: file,
                    line: line
                )
            }
        }

        let formatViolations = FormatSpecifierValidator.validateParity(russian: russian, english: english)
        XCTAssertEqual(
            formatViolations,
            [],
            "Format specifier parity violations in \(fileName): \(formatViolations.joined(separator: "; "))",
            file: file,
            line: line
        )
    }

    func testLocalizableStringsHaveParity() {
        assertParity(fileName: "Localizable.strings")
    }

    func testInfoPlistStringsHaveParity() {
        assertParity(fileName: "InfoPlist.strings")

        let russian = loadStrings(from: resources.appendingPathComponent("ru.lproj/InfoPlist.strings"))
        let english = loadStrings(from: resources.appendingPathComponent("en.lproj/InfoPlist.strings"))
        XCTAssertEqual(russian["CFBundleDisplayName"], "Bufer")
        XCTAssertEqual(russian["CFBundleName"], "Bufer")
        XCTAssertEqual(english["CFBundleDisplayName"], "Bufer")
        XCTAssertEqual(english["CFBundleName"], "Bufer")
    }

    func testAllSourceLocalizationKeysExistInBothLanguages() throws {
        let russian = loadStrings(from: resources.appendingPathComponent("ru.lproj/Localizable.strings"))
        let english = loadStrings(from: resources.appendingPathComponent("en.lproj/Localizable.strings"))
        let calls = try scanAllSourceLocalizationCalls()

        var discoveredKeys = Set(calls.map(\.key))
        for filter in ClipboardFilterType.allCases {
            discoveredKeys.insert("history.filter.\(filter.rawValue)")
        }

        let textHelperCallCount = calls.filter { $0.callee == "text" }.count
        XCTAssertGreaterThanOrEqual(
            textHelperCallCount,
            90,
            "Expected to discover text(...) helper calls from SettingsView and ShortcutRecorderView"
        )
        XCTAssertGreaterThan(discoveredKeys.count, 190)
        for key in discoveredKeys.sorted() {
            XCTAssertNotNil(russian[key], "Missing Russian localization for source key '\(key)'")
            XCTAssertFalse((russian[key] ?? "").isEmpty, "Empty Russian localization for '\(key)'")
            XCTAssertNotNil(english[key], "Missing English localization for source key '\(key)'")
            XCTAssertFalse((english[key] ?? "").isEmpty, "Empty English localization for '\(key)'")
        }
    }

    func testAllSourceLocalizationFallbacksMatchEnglishStrings() throws {
        let english = loadStrings(from: resources.appendingPathComponent("en.lproj/Localizable.strings"))
        let calls = try scanAllSourceLocalizationCalls()
        let callsWithFallback = calls.filter { $0.fallback != nil }

        XCTAssertGreaterThan(callsWithFallback.count, 190)
        let violations = SourceLocalizationScanner.validateFallbacks(calls: calls, english: english)
        XCTAssertEqual(
            violations,
            [],
            "Inline localization fallback drift vs en.lproj/Localizable.strings:\n\(violations.joined(separator: "\n"))"
        )
    }

    func testSourceLocalizationScannerCoversAllCalleeFormsAndDetectsFallbackDrift() {
        let sample = ##"""
        // text("commented.line", "Ignored")
        /* text("commented.block", "Ignored") */
        let fake = "text(\"in.string\", \"Ignored\")"
        private func text(_ key: String, _ fallback: String) -> String { "" }
        other.text("member.call", "Ignored")
        let a = text("settings.title", "Settings")
        let b = text(
            "settings.multiline",
            "Line with \"quotes\" and \\backslash"
        )
        let c = appLocalized("entry.plain", fallback: "Plain")
        let d = BuferLocalization.localized("core.key", bundle: Bundle(for: Self.self), value: "Core Value")
        let e = appLocalized("dynamic.\(value)", fallback: "Ignored")
        let f = "\(appLocalized("interp.key", fallback: "Interp")) (⌘,)"
        let g = #"\#(text("raw.interp", "Raw Interp"))"#
        """##

        let calls = SourceLocalizationScanner.scan(sample, file: "Sample.swift")
        XCTAssertEqual(
            calls,
            [
                SourceLocalizationCall(
                    file: "Sample.swift",
                    line: 6,
                    callee: "text",
                    key: "settings.title",
                    fallback: "Settings"
                ),
                SourceLocalizationCall(
                    file: "Sample.swift",
                    line: 7,
                    callee: "text",
                    key: "settings.multiline",
                    fallback: "Line with \"quotes\" and \\backslash"
                ),
                SourceLocalizationCall(
                    file: "Sample.swift",
                    line: 11,
                    callee: "appLocalized",
                    key: "entry.plain",
                    fallback: "Plain"
                ),
                SourceLocalizationCall(
                    file: "Sample.swift",
                    line: 12,
                    callee: "BuferLocalization.localized",
                    key: "core.key",
                    fallback: "Core Value"
                ),
                SourceLocalizationCall(
                    file: "Sample.swift",
                    line: 14,
                    callee: "appLocalized",
                    key: "interp.key",
                    fallback: "Interp"
                ),
                SourceLocalizationCall(
                    file: "Sample.swift",
                    line: 15,
                    callee: "text",
                    key: "raw.interp",
                    fallback: "Raw Interp"
                )
            ]
        )

        let english: [String: String] = [
            "settings.title": "Settings",
            "settings.multiline": "Line with \"quotes\" and \\backslash",
            "entry.plain": "Different English Value",
            "core.key": "Core Value",
            "interp.key": "Interp",
            "raw.interp": "Raw Interp"
        ]
        let violations = SourceLocalizationScanner.validateFallbacks(calls: calls, english: english)
        XCTAssertEqual(violations.count, 1)
        XCTAssertTrue(violations[0].contains("Sample.swift:11"))
        XCTAssertTrue(violations[0].contains("entry.plain"))
    }

    func testCriticalUISurfaceKeysExistInBothLanguages() {
        let tables = [
            loadStrings(from: resources.appendingPathComponent("ru.lproj/Localizable.strings")),
            loadStrings(from: resources.appendingPathComponent("en.lproj/Localizable.strings"))
        ]
        let requiredKeys = [
            "history.title",
            "history.searchPlaceholder",
            "history.search.clear",
            "history.emptySearch.reset",
            "history.filter.all",
            "history.filter.text",
            "history.filter.link",
            "history.filter.email",
            "history.filter.image",
            "history.filter.file",
            "history.filter.color",
            "history.section.pinned",
            "history.section.today",
            "history.section.yesterday",
            "history.action.pasteTo",
            "history.action.copy",
            "history.action.noTarget",
            "history.action.actions",
            "entry.information",
            "entry.source",
            "entry.type",
            "entry.characters",
            "entry.words",
            "entry.dimensions",
            "entry.size",
            "entry.timesCopied",
            "entry.lastCopied",
            "entry.link.url",
            "entry.link.title",
            "entry.pinned",
            "type.email",
            "actions.paste",
            "actions.pastePlainText",
            "actions.copyPlainText",
            "actions.pastePathAsPlainText",
            "actions.copyPath",
            "actions.pasteAsPNG",
            "actions.copyAsPNG",
            "actions.pasteKeepOpen",
            "actions.copyKeepOpen",
            "actions.copy",
            "actions.share",
            "actions.copyHex",
            "actions.copyRGB",
            "actions.copyHSL",
            "actions.copyTextFromImage",
            "actions.copyTextFromQRCode",
            "actions.saveImage",
            "actions.annotateInPreview",
            "actions.quickLook",
            "actions.editContent",
            "actions.rename",
            "actions.pin",
            "actions.unpin",
            "actions.openLink",
            "actions.composeEmail",
            "actions.showInFinder",
            "actions.delete",
            "actions.deleteRecent",
            "actions.clearHistory",
            "actions.searchPlaceholder",
            "actions.search.clear",
            "actions.noMatches",
            "deleteRecent.title",
            "deleteRecent.fiveMinutes",
            "deleteRecent.fifteenMinutes",
            "deleteRecent.oneHour",
            "deleteRecent.twentyFourHours",
            "rename.title",
            "editContent.title",
            "editContent.richTextNote",
            "action.save",
            "quickLook.close",
            "status.ocr.scanning",
            "status.ocr.noText",
            "status.qr.scanning",
            "status.qr.none",
            "status.image.unavailable",
            "status.image.saved",
            "status.edit.tooLarge",
            "status.entryRemoved",
            "status.deleteRecent.removedOne",
            "status.deleteRecent.removedCount",
            "status.image.saveFailed",
            "status.file.missing",
            "status.paste.failed",
            "status.paste.copiedManual",
            "status.share.failed",
            "status.openLink.failed",
            "status.composeEmail.failed",
            "status.annotate.failed",
            "settings.general.linkPreviews",
            "confirm.clearHistory.title",
            "confirm.clearHistory.message",
            "confirm.clearHistory.confirm",
            "confirm.cancel",
            "settings.title",
            "settings.openHistory",
            "settings.tracking.pause",
            "settings.tracking.resume",
            "settings.shortcut.record",
            "settings.shortcut.recording",
            "settings.shortcut.conflict",
            "settings.shortcut.disallowed",
            "settings.shortcut.reserved",
            "settings.shortcut.reset",
            "settings.accessibility.title",
            "settings.accessibility.granted",
            "settings.accessibility.denied",
            "settings.pasteboard.title",
            "settings.pasteboard.allowed",
            "settings.pasteboard.denied",
            "settings.pasteboard.ask",
            "settings.pasteboard.default",
            "settings.pasteboard.openSettings",
            "settings.excluded.section",
            "settings.excluded.add",
            "settings.excluded.remove",
            "settings.excluded.reset",
            "settings.excluded.empty",
            "settings.excluded.missingBundleIdentifier",
            "settings.storage.section",
            "settings.storage.limitLabel",
            "settings.storage.retentionLabel",
            "settings.storage.retention.sevenDays",
            "settings.storage.retention.thirtyDays",
            "settings.storage.retention.ninetyDays",
            "settings.storage.retention.forever",
            "settings.storage.degradedTitle",
            "settings.storage.degradedDetail",
            "settings.config.corruptError",
            "settings.config.unreadableError",
            "settings.config.restoreDefaults",
            "settings.appearance.section",
            "settings.appearance.system",
            "settings.appearance.light",
            "settings.appearance.dark",
            "settings.general.launchAtLogin",
            "settings.updates.section",
            "settings.updates.checkNow",
            "settings.updates.upToDateTitle",
            "settings.updates.failedTitle",
            "settings.footer.version",
            "settings.footer.quit",
            "menuBar.menu.versionFormat",
            "menuBar.menu.openHistory",
            "menuBar.menu.pauseTracking",
            "menuBar.menu.resumeTracking",
            "menuBar.menu.settings",
            "menuBar.menu.clearHistory",
            "menuBar.menu.quit",
            "menu.edit.undo",
            "menu.edit.redo"
        ]
        for table in tables {
            for key in requiredKeys {
                let value = table[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                XCTAssertFalse(value.isEmpty, "Missing localization key \(key)")
            }
        }
    }

    func testRawStringsScannerDetectsDuplicateKeysAndHandlesCommentsAndEscapes() throws {
        let validSource = """
        // "dup.key" = "commented line";
        /*
         "dup.key" = "commented block";
         */
        "dup.key" = "value with /* not a comment */ and // not a comment";
        "escaped\\"key" = "quote \\"here\\" and backslash \\\\";
        unquoted.key = "ok";
        """
        let validParsed = try StringsFileScanner.parse(validSource)
        XCTAssertEqual(validParsed.duplicateKeys, [])
        XCTAssertEqual(validParsed.entries["dup.key"], "value with /* not a comment */ and // not a comment")
        XCTAssertEqual(validParsed.entries["escaped\"key"], "quote \"here\" and backslash \\")
        XCTAssertEqual(validParsed.entries["unquoted.key"], "ok")

        let duplicateSource = """
        "alpha" = "First";
        "beta" = "Second";
        "alpha" = "Duplicate";
        """
        let duplicateParsed = try StringsFileScanner.parse(duplicateSource)
        XCTAssertEqual(duplicateParsed.duplicateKeys, ["alpha"])

        let escapedDuplicateSource = """
        "quoted\\"key" = "First";
        "quoted\\"key" = "Second";
        """
        let escapedDuplicateParsed = try StringsFileScanner.parse(escapedDuplicateSource)
        XCTAssertEqual(escapedDuplicateParsed.duplicateKeys, ["quoted\"key"])
    }

    func testFormatSpecifierParityAcceptsValidSpecifiersReorderingAndEscapedPercent() {
        let english: [String: String] = [
            "reordered": "%1$d items in %2$@",
            "sequentialToPositional": "%d items in %@",
            "escapedPercent": "Progress: 100%% for %@",
            "numericTypes": "%u %ld %lld %.2f",
            "plain": "No placeholders here"
        ]
        let russian: [String: String] = [
            "reordered": "В %2$@ найдено %1$d",
            "sequentialToPositional": "В %2$@ найдено %1$d",
            "escapedPercent": "Готово на 100%% для %@",
            "numericTypes": "%u %ld %lld %f",
            "plain": "Без плейсхолдеров"
        ]
        XCTAssertEqual(
            FormatSpecifierValidator.validateParity(russian: russian, english: english),
            []
        )
    }

    func testFormatSpecifierParityRejectsMissingArgumentsTypeMismatchesAndMalformedSpecifiers() {
        let missingSecondArg = FormatSpecifierValidator.validateParity(
            russian: ["version": "Версия %@"],
            english: ["version": "Version %@ (%@)"]
        )
        XCTAssertEqual(missingSecondArg.count, 1)

        let mismatchedType = FormatSpecifierValidator.validateParity(
            russian: ["count": "Файлов: %@"],
            english: ["count": "Files: %d"]
        )
        XCTAssertEqual(mismatchedType.count, 1)

        let mismatchedLength = FormatSpecifierValidator.validateParity(
            russian: ["bytes": "%d байт"],
            english: ["bytes": "%lld bytes"]
        )
        XCTAssertEqual(mismatchedLength.count, 1)

        let malformedBothDangling = FormatSpecifierValidator.validateParity(
            russian: ["dangling": "Прогресс 50%"],
            english: ["dangling": "Progress 50%"]
        )
        XCTAssertEqual(malformedBothDangling.count, 2)

        let malformedBothUnknown = FormatSpecifierValidator.validateParity(
            russian: ["unknown": "Значение %q"],
            english: ["unknown": "Value %q"]
        )
        XCTAssertEqual(malformedBothUnknown.count, 2)

        let malformedBothZeroPosition = FormatSpecifierValidator.validateParity(
            russian: ["zero": "%0$@"],
            english: ["zero": "%0$@"]
        )
        XCTAssertEqual(malformedBothZeroPosition.count, 2)

        let malformedMixed = FormatSpecifierValidator.validateParity(
            russian: ["mixed": "%1$@ и %@"],
            english: ["mixed": "%1$@ and %2$@" ]
        )
        XCTAssertEqual(malformedMixed.count, 1)
    }

    // MARK: - Helpers

    private func scanAllSourceLocalizationCalls() throws -> [SourceLocalizationCall] {
        let sourcesRoot = Self.repositoryRoot.appendingPathComponent("Sources", isDirectory: true)
        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(
                at: sourcesRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        )

        var fileURLs: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            fileURLs.append(fileURL)
        }
        fileURLs.sort { $0.path < $1.path }

        var calls: [SourceLocalizationCall] = []
        for fileURL in fileURLs {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            let relativePath = fileURL.path.replacingOccurrences(
                of: Self.repositoryRoot.path + "/",
                with: ""
            )
            calls.append(contentsOf: SourceLocalizationScanner.scan(contents, file: relativePath))
        }
        return calls
    }

    private func loadStrings(
        from url: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> [String: String] {
        let rawContents: String
        do {
            rawContents = try String(contentsOf: url, encoding: .utf8)
        } catch {
            XCTFail("Unable to read UTF-8 strings file at \(url.path): \(error)", file: file, line: line)
            return [:]
        }

        let parsed: StringsFileScanner.ParsedTable
        do {
            parsed = try StringsFileScanner.parse(rawContents)
        } catch {
            XCTFail("Unable to parse strings file at \(url.path): \(error)", file: file, line: line)
            return [:]
        }

        XCTAssertEqual(
            parsed.duplicateKeys,
            [],
            "Duplicate keys in \(url.path): \(parsed.duplicateKeys.joined(separator: ", "))",
            file: file,
            line: line
        )

        guard let dictionary = NSDictionary(contentsOf: url) else {
            XCTFail("Unable to read strings file at \(url.path)", file: file, line: line)
            return [:]
        }
        var result: [String: String] = [:]
        for (key, value) in dictionary {
            if let key = key as? String, let value = value as? String {
                result[key] = value
            }
        }
        XCTAssertEqual(
            Set(parsed.entries.keys),
            Set(result.keys),
            "Raw scanner keys diverged from Foundation parser in \(url.path)",
            file: file,
            line: line
        )
        return result
    }
}

private enum StringsFileScanner {
    struct ParsedTable: Equatable {
        let entries: [String: String]
        let duplicateKeys: [String]
    }

    enum ParseError: Error, Equatable, CustomStringConvertible {
        case unterminatedComment
        case unterminatedString
        case unexpectedCharacter(String)
        case expectedEqualsOrSemicolon
        case expectedSemicolon

        var description: String {
            switch self {
            case .unterminatedComment:
                return "Unterminated block comment"
            case .unterminatedString:
                return "Unterminated quoted string"
            case let .unexpectedCharacter(char):
                return "Unexpected character '\(char)'"
            case .expectedEqualsOrSemicolon:
                return "Expected '=' or ';' after key"
            case .expectedSemicolon:
                return "Expected ';' after value"
            }
        }
    }

    static func parse(_ source: String) throws -> ParsedTable {
        let scalars = source.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex

        if index < end, scalars[index] == "\u{FEFF}" {
            index = scalars.index(after: index)
        }

        var entries: [String: String] = [:]
        var seenKeys: Set<String> = []
        var duplicateKeys: [String] = []

        func skipTrivia() throws {
            while index < end {
                let scalar = scalars[index]
                if scalar.properties.isWhitespace {
                    index = scalars.index(after: index)
                    continue
                }
                if scalar == "/" {
                    let next = scalars.index(after: index)
                    if next < end, scalars[next] == "/" {
                        index = scalars.index(after: next)
                        while index < end, scalars[index] != "\n", scalars[index] != "\r" {
                            index = scalars.index(after: index)
                        }
                        continue
                    }
                    if next < end, scalars[next] == "*" {
                        index = scalars.index(after: next)
                        var closed = false
                        while index < end {
                            if scalars[index] == "*" {
                                let afterStar = scalars.index(after: index)
                                if afterStar < end, scalars[afterStar] == "/" {
                                    index = scalars.index(after: afterStar)
                                    closed = true
                                    break
                                }
                            }
                            index = scalars.index(after: index)
                        }
                        if !closed {
                            throw ParseError.unterminatedComment
                        }
                        continue
                    }
                }
                break
            }
        }

        func parseQuotedString() throws -> String {
            index = scalars.index(after: index) // consume opening '"'
            var output = String.UnicodeScalarView()
            while index < end {
                let scalar = scalars[index]
                if scalar == "\"" {
                    index = scalars.index(after: index)
                    return String(output)
                }
                if scalar == "\\" {
                    index = scalars.index(after: index)
                    guard index < end else {
                        throw ParseError.unterminatedString
                    }
                    let escaped = scalars[index]
                    switch escaped {
                    case "\\":
                        output.append("\\")
                        index = scalars.index(after: index)
                    case "\"":
                        output.append("\"")
                        index = scalars.index(after: index)
                    case "n":
                        output.append("\n")
                        index = scalars.index(after: index)
                    case "r":
                        output.append("\r")
                        index = scalars.index(after: index)
                    case "t":
                        output.append("\t")
                        index = scalars.index(after: index)
                    case "U":
                        index = scalars.index(after: index)
                        var hex = ""
                        for _ in 0..<4 {
                            guard index < end, isHexDigit(scalars[index]) else { break }
                            hex.unicodeScalars.append(scalars[index])
                            index = scalars.index(after: index)
                        }
                        if hex.count == 4, let code = UInt32(hex, radix: 16), let unicode = UnicodeScalar(code) {
                            output.append(unicode)
                        } else {
                            output.append("U")
                            output.append(contentsOf: hex.unicodeScalars)
                        }
                    case "0"..."7":
                        var octal = ""
                        for _ in 0..<3 {
                            guard index < end, scalars[index] >= "0", scalars[index] <= "7" else { break }
                            octal.unicodeScalars.append(scalars[index])
                            index = scalars.index(after: index)
                        }
                        if let code = UInt32(octal, radix: 8), let unicode = UnicodeScalar(code) {
                            output.append(unicode)
                        }
                    default:
                        output.append(escaped)
                        index = scalars.index(after: index)
                    }
                    continue
                }
                output.append(scalar)
                index = scalars.index(after: index)
            }
            throw ParseError.unterminatedString
        }

        func parseStringToken() throws -> String {
            guard index < end else {
                throw ParseError.unterminatedString
            }
            if scalars[index] == "\"" {
                return try parseQuotedString()
            }
            let start = index
            while index < end, isUnquotedTokenScalar(scalars[index]) {
                index = scalars.index(after: index)
            }
            if index == start {
                throw ParseError.unexpectedCharacter(String(scalars[index]))
            }
            return String(scalars[start..<index])
        }

        while true {
            try skipTrivia()
            if index >= end {
                break
            }

            let key = try parseStringToken()
            try skipTrivia()
            guard index < end else {
                throw ParseError.expectedEqualsOrSemicolon
            }

            let value: String
            if scalars[index] == ";" {
                index = scalars.index(after: index)
                value = key
            } else if scalars[index] == "=" {
                index = scalars.index(after: index)
                try skipTrivia()
                value = try parseStringToken()
                try skipTrivia()
                guard index < end, scalars[index] == ";" else {
                    throw ParseError.expectedSemicolon
                }
                index = scalars.index(after: index)
            } else {
                throw ParseError.expectedEqualsOrSemicolon
            }

            if !seenKeys.insert(key).inserted, !duplicateKeys.contains(key) {
                duplicateKeys.append(key)
            }
            entries[key] = value
        }

        return ParsedTable(entries: entries, duplicateKeys: duplicateKeys)
    }

    private static func isHexDigit(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "0" && scalar <= "9")
            || (scalar >= "a" && scalar <= "f")
            || (scalar >= "A" && scalar <= "F")
    }

    private static func isUnquotedTokenScalar(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z")
            || (scalar >= "a" && scalar <= "z")
            || (scalar >= "0" && scalar <= "9")
            || scalar == "_" || scalar == "." || scalar == "$"
            || scalar == ":" || scalar == "/" || scalar == "-"
    }
}

private enum FormatSpecifierValidator {
    enum ValidationError: Error, Equatable, CustomStringConvertible {
        case malformedSpecifier(String)
        case mixedPositionalAndSequential
        case conflictingTypesForPosition(Int, String, String)
        case missingPositionalIndex(Int)

        var description: String {
            switch self {
            case let .malformedSpecifier(fragment):
                return "Malformed format specifier '\(fragment)'"
            case .mixedPositionalAndSequential:
                return "Mixed positional and non-positional format specifiers"
            case let .conflictingTypesForPosition(position, first, second):
                return "Conflicting types for argument \(position): '\(first)' vs '\(second)'"
            case let .missingPositionalIndex(position):
                return "Missing positional argument index \(position)"
            }
        }
    }

    static func validateParity(russian: [String: String], english: [String: String]) -> [String] {
        var violations: [String] = []
        let keys = Set(russian.keys).union(english.keys).sorted()

        for key in keys {
            var russianSpecifiers: [String]?
            var englishSpecifiers: [String]?

            if let russianValue = russian[key] {
                do {
                    russianSpecifiers = try extractSpecifiers(from: russianValue)
                } catch {
                    violations.append("[\(key)] invalid ru format: \(error)")
                }
            }

            if let englishValue = english[key] {
                do {
                    englishSpecifiers = try extractSpecifiers(from: englishValue)
                } catch {
                    violations.append("[\(key)] invalid en format: \(error)")
                }
            }

            if let russianSpecifiers, let englishSpecifiers, russianSpecifiers != englishSpecifiers {
                violations.append("[\(key)] format mismatch ru=\(russianSpecifiers) en=\(englishSpecifiers)")
            }
        }

        return violations
    }

    static func extractSpecifiers(from format: String) throws -> [String] {
        let scalars = format.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex

        var byPosition: [Int: String] = [:]
        var nextSequential = 1
        var sawPositional = false
        var sawSequential = false

        func record(position: Int?, type: String) throws {
            let resolvedPosition: Int
            if let position {
                sawPositional = true
                resolvedPosition = position
            } else {
                sawSequential = true
                resolvedPosition = nextSequential
                nextSequential += 1
            }

            if sawPositional && sawSequential {
                throw ValidationError.mixedPositionalAndSequential
            }

            if let existing = byPosition[resolvedPosition], existing != type {
                throw ValidationError.conflictingTypesForPosition(resolvedPosition, existing, type)
            }
            byPosition[resolvedPosition] = type
        }

        func consumePositionalIndex(specStart: String.UnicodeScalarView.Index) throws -> Int? {
            let saved = index
            var digits = ""
            while index < end, scalars[index] >= "0", scalars[index] <= "9" {
                digits.unicodeScalars.append(scalars[index])
                index = scalars.index(after: index)
            }
            if !digits.isEmpty, index < end, scalars[index] == "$" {
                index = scalars.index(after: index)
                guard let position = Int(digits), position > 0 else {
                    throw ValidationError.malformedSpecifier(String(scalars[specStart..<index]))
                }
                return position
            }
            index = saved
            return nil
        }

        while index < end {
            guard scalars[index] == "%" else {
                index = scalars.index(after: index)
                continue
            }

            let specStart = index
            index = scalars.index(after: index)
            guard index < end else {
                throw ValidationError.malformedSpecifier("%")
            }

            if scalars[index] == "%" {
                index = scalars.index(after: index)
                continue
            }

            let explicitPosition = try consumePositionalIndex(specStart: specStart)

            while index < end, isFlag(scalars[index]) {
                index = scalars.index(after: index)
            }

            if index < end, scalars[index] == "*" {
                index = scalars.index(after: index)
                let widthPosition = try consumePositionalIndex(specStart: specStart)
                try record(position: widthPosition, type: "d")
            } else {
                while index < end, scalars[index] >= "0", scalars[index] <= "9" {
                    index = scalars.index(after: index)
                }
            }

            if index < end, scalars[index] == "." {
                index = scalars.index(after: index)
                if index < end, scalars[index] == "*" {
                    index = scalars.index(after: index)
                    let precisionPosition = try consumePositionalIndex(specStart: specStart)
                    try record(position: precisionPosition, type: "d")
                } else {
                    while index < end, scalars[index] >= "0", scalars[index] <= "9" {
                        index = scalars.index(after: index)
                    }
                }
            }

            let length = consumeLengthModifier(in: scalars, index: &index)

            guard index < end else {
                throw ValidationError.malformedSpecifier(String(scalars[specStart..<index]))
            }
            let conversion = scalars[index]
            index = scalars.index(after: index)

            guard let canonicalType = canonicalSpecifierType(length: length, conversion: conversion) else {
                throw ValidationError.malformedSpecifier(String(scalars[specStart..<index]))
            }

            try record(position: explicitPosition, type: canonicalType)
        }

        guard let maxPosition = byPosition.keys.max() else {
            return []
        }

        var ordered: [String] = []
        ordered.reserveCapacity(maxPosition)
        for position in 1...maxPosition {
            guard let type = byPosition[position] else {
                throw ValidationError.missingPositionalIndex(position)
            }
            ordered.append(type)
        }
        return ordered
    }

    private static func isFlag(_ scalar: UnicodeScalar) -> Bool {
        scalar == "-" || scalar == "+" || scalar == " " || scalar == "#" || scalar == "0" || scalar == "'"
    }

    private static func consumeLengthModifier(
        in scalars: String.UnicodeScalarView,
        index: inout String.UnicodeScalarView.Index
    ) -> String {
        let end = scalars.endIndex
        guard index < end else { return "" }
        let first = scalars[index]
        let next = scalars.index(after: index)

        if (first == "h" || first == "l"), next < end, scalars[next] == first {
            index = scalars.index(after: next)
            return first == "h" ? "hh" : "ll"
        }

        switch first {
        case "h", "l", "q", "L", "z", "t", "j":
            index = next
            return String(first)
        default:
            return ""
        }
    }

    private static func canonicalSpecifierType(length: String, conversion: UnicodeScalar) -> String? {
        let integerLengths: Set<String> = ["", "hh", "h", "l", "ll", "q", "z", "t", "j"]
        let normalizedIntegerLength = length == "q" ? "ll" : length

        switch conversion {
        case "@":
            return length.isEmpty ? "@" : nil
        case "d", "i":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)d" : nil
        case "D":
            return length.isEmpty ? "ld" : nil
        case "u":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)u" : nil
        case "U":
            return length.isEmpty ? "lu" : nil
        case "o":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)o" : nil
        case "O":
            return length.isEmpty ? "lo" : nil
        case "x", "X":
            return integerLengths.contains(length) ? "\(normalizedIntegerLength)x" : nil
        case "f", "F", "e", "E", "g", "G", "a", "A":
            guard length.isEmpty || length == "l" || length == "L" else { return nil }
            let normalizedFloatLength = length == "l" ? "" : length
            return "\(normalizedFloatLength)f"
        case "c":
            return (length.isEmpty || length == "l") ? "\(length)c" : nil
        case "C":
            return length.isEmpty ? "lc" : nil
        case "s":
            return (length.isEmpty || length == "l") ? "\(length)s" : nil
        case "S":
            return length.isEmpty ? "ls" : nil
        case "p":
            return length.isEmpty ? "p" : nil
        default:
            return nil
        }
    }
}

private struct SourceLocalizationCall: Equatable {
    let file: String
    let line: Int
    let callee: String
    let key: String
    let fallback: String?
}

private enum SourceLocalizationScanner {
    static func validateFallbacks(
        calls: [SourceLocalizationCall],
        english: [String: String]
    ) -> [String] {
        var violations: [String] = []
        for call in calls {
            guard let fallback = call.fallback else {
                continue
            }
            guard let expected = english[call.key] else {
                violations.append(
                    "\(call.file):\(call.line) [\(call.key)] missing from en.lproj/Localizable.strings"
                )
                continue
            }
            if fallback != expected {
                violations.append(
                    "\(call.file):\(call.line) [\(call.key)] fallback='\(fallback)' != en.lproj='\(expected)'"
                )
            }
        }
        return violations
    }

    static func scan(_ source: String, file: String) -> [SourceLocalizationCall] {
        let scalars = source.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex
        var line = 1

        func advance() -> UnicodeScalar {
            let scalar = scalars[index]
            if scalar == "\n" {
                line += 1
            }
            index = scalars.index(after: index)
            return scalar
        }

        func peek(_ offset: Int = 0) -> UnicodeScalar? {
            var current = index
            for _ in 0..<offset {
                guard current < end else { return nil }
                current = scalars.index(after: current)
            }
            return current < end ? scalars[current] : nil
        }

        func skipLineComment() {
            while index < end, scalars[index] != "\n" {
                _ = advance()
            }
        }

        func skipBlockComment() {
            var depth = 1
            while index < end, depth > 0 {
                if scalars[index] == "/", peek(1) == "*" {
                    _ = advance()
                    _ = advance()
                    depth += 1
                } else if scalars[index] == "*", peek(1) == "/" {
                    _ = advance()
                    _ = advance()
                    depth -= 1
                } else {
                    _ = advance()
                }
            }
        }

        func skipTrivia() {
            while index < end {
                let scalar = scalars[index]
                if scalar.properties.isWhitespace {
                    _ = advance()
                    continue
                }
                if scalar == "/", peek(1) == "/" {
                    _ = advance()
                    _ = advance()
                    skipLineComment()
                    continue
                }
                if scalar == "/", peek(1) == "*" {
                    _ = advance()
                    _ = advance()
                    skipBlockComment()
                    continue
                }
                break
            }
        }

        var calls: [SourceLocalizationCall] = []

        func skipAnyStringLiteral(hashCount: Int) {
            for _ in 0..<hashCount {
                _ = advance()
            }
            guard index < end, scalars[index] == "\"" else { return }
            let isMultiline = peek(1) == "\"" && peek(2) == "\""
            if isMultiline {
                _ = advance()
                _ = advance()
                _ = advance()
            } else {
                _ = advance()
            }

            while index < end {
                let scalar = scalars[index]
                if scalar == "\\" {
                    var trailingHashes = 0
                    var lookahead = 1
                    while trailingHashes < hashCount, peek(lookahead) == "#" {
                        trailingHashes += 1
                        lookahead += 1
                    }
                    if trailingHashes == hashCount {
                        _ = advance()
                        for _ in 0..<hashCount { _ = advance() }
                        if index < end, scalars[index] == "(" {
                            _ = advance()
                            scanTokens(stopAtClosingParen: true)
                        } else if index < end {
                            _ = advance()
                        }
                        continue
                    }
                }
                if isMultiline {
                    if scalar == "\"", peek(1) == "\"", peek(2) == "\"" {
                        var closingHashes = 0
                        while closingHashes < hashCount, peek(3 + closingHashes) == "#" {
                            closingHashes += 1
                        }
                        if closingHashes == hashCount {
                            _ = advance()
                            _ = advance()
                            _ = advance()
                            for _ in 0..<hashCount { _ = advance() }
                            return
                        }
                    }
                } else if scalar == "\"" {
                    var closingHashes = 0
                    while closingHashes < hashCount, peek(1 + closingHashes) == "#" {
                        closingHashes += 1
                    }
                    if closingHashes == hashCount {
                        _ = advance()
                        for _ in 0..<hashCount { _ = advance() }
                        return
                    }
                }
                _ = advance()
            }
        }

        /// Parses a single-line double-quoted Swift string literal with no interpolation.
        /// Returns `nil` and restores position if the next token is not a constant string literal.
        func parsePlainStringLiteral() -> String? {
            let savedIndex = index
            let savedLine = line
            guard index < end, scalars[index] == "\"", !(peek(1) == "\"" && peek(2) == "\"") else {
                return nil
            }
            _ = advance() // consume '"'
            var output = String.UnicodeScalarView()
            while index < end {
                let scalar = scalars[index]
                if scalar == "\"" {
                    _ = advance()
                    return String(output)
                }
                if scalar == "\n" || scalar == "\r" {
                    index = savedIndex
                    line = savedLine
                    return nil
                }
                if scalar == "\\" {
                    _ = advance()
                    guard index < end else {
                        index = savedIndex
                        line = savedLine
                        return nil
                    }
                    let escaped = advance()
                    switch escaped {
                    case "(":
                        // String interpolation — not a constant literal.
                        index = savedIndex
                        line = savedLine
                        return nil
                    case "\\":
                        output.append("\\")
                    case "\"":
                        output.append("\"")
                    case "'":
                        output.append("'")
                    case "n":
                        output.append("\n")
                    case "r":
                        output.append("\r")
                    case "t":
                        output.append("\t")
                    case "0":
                        output.append("\0")
                    case "u":
                        guard index < end, scalars[index] == "{" else {
                            index = savedIndex
                            line = savedLine
                            return nil
                        }
                        _ = advance()
                        var hex = ""
                        while index < end, scalars[index] != "}" {
                            hex.unicodeScalars.append(advance())
                        }
                        guard index < end, scalars[index] == "}",
                              let value = UInt32(hex, radix: 16),
                              let unicode = UnicodeScalar(value) else {
                            index = savedIndex
                            line = savedLine
                            return nil
                        }
                        _ = advance()
                        output.append(unicode)
                    default:
                        output.append(escaped)
                    }
                    continue
                }
                output.append(advance())
            }
            index = savedIndex
            line = savedLine
            return nil
        }

        func readIdentifier() -> String {
            let start = index
            while index < end, isIdentifierContinue(scalars[index]) {
                _ = advance()
            }
            return String(scalars[start..<index])
        }

        func parseCallArguments(callee: String, callLine: Int) -> SourceLocalizationCall? {
            let savedAfterOpenParen = index
            let savedLineAfterOpenParen = line

            skipTrivia()
            guard let key = parsePlainStringLiteral() else {
                index = savedAfterOpenParen
                line = savedLineAfterOpenParen
                return nil
            }

            var fallback: String?
            var argumentIndex = 0
            var depth = 1

            while index < end, depth > 0 {
                skipTrivia()
                guard index < end else { break }
                let scalar = scalars[index]
                if scalar == ")" {
                    _ = advance()
                    depth -= 1
                    continue
                }
                if scalar == ",", depth == 1 {
                    _ = advance()
                    argumentIndex += 1
                    skipTrivia()
                    guard index < end else { break }

                    var label: String?
                    if isIdentifierStart(scalars[index]) {
                        let labelStart = index
                        let labelLine = line
                        let candidate = readIdentifier()
                        skipTrivia()
                        if index < end, scalars[index] == ":" {
                            _ = advance()
                            skipTrivia()
                            label = candidate
                        } else {
                            index = labelStart
                            line = labelLine
                        }
                    }

                    let wantsFallback: Bool
                    switch callee {
                    case "text":
                        wantsFallback = (label == nil && argumentIndex == 1)
                    case "appLocalized":
                        wantsFallback = (label == "fallback")
                    case "BuferLocalization.localized":
                        wantsFallback = (label == "value")
                    default:
                        wantsFallback = false
                    }

                    if wantsFallback, let literal = parsePlainStringLiteral() {
                        fallback = literal
                    }
                    continue
                }

                if scalar == "(" || scalar == "[" || scalar == "{" {
                    depth += 1
                    _ = advance()
                } else if scalar == "]" || scalar == "}" {
                    depth = max(1, depth - 1)
                    _ = advance()
                } else if scalar == "\"" {
                    skipAnyStringLiteral(hashCount: 0)
                } else if scalar == "#" {
                    let hashes = countHashesAtCurrentIndex()
                    if peek(hashes) == "\"" {
                        skipAnyStringLiteral(hashCount: hashes)
                    } else {
                        _ = advance()
                    }
                } else {
                    _ = advance()
                }
            }

            return SourceLocalizationCall(
                file: file,
                line: callLine,
                callee: callee,
                key: key,
                fallback: fallback
            )
        }

        func countHashesAtCurrentIndex() -> Int {
            var count = 0
            while peek(count) == "#" {
                count += 1
            }
            return count
        }

        func scanTokens(stopAtClosingParen: Bool) {
            var previousIdentifier: String?
            var previousWasDot = false
            var previousIdentifierBeforeDot: String?
            var previousWasFunc = false
            var parenDepth = 0

            while index < end {
                skipTrivia()
                guard index < end else { break }
                let scalar = scalars[index]

                if stopAtClosingParen {
                    if scalar == "(" {
                        parenDepth += 1
                        _ = advance()
                        previousIdentifier = nil
                        previousWasDot = false
                        previousIdentifierBeforeDot = nil
                        previousWasFunc = false
                        continue
                    }
                    if scalar == ")" {
                        _ = advance()
                        if parenDepth == 0 {
                            return
                        }
                        parenDepth -= 1
                        previousIdentifier = nil
                        previousWasDot = false
                        previousIdentifierBeforeDot = nil
                        previousWasFunc = false
                        continue
                    }
                }

                if scalar == "\"" {
                    skipAnyStringLiteral(hashCount: 0)
                    previousIdentifier = nil
                    previousWasDot = false
                    previousIdentifierBeforeDot = nil
                    previousWasFunc = false
                    continue
                }

                if scalar == "#" {
                    let hashes = countHashesAtCurrentIndex()
                    if peek(hashes) == "\"" {
                        skipAnyStringLiteral(hashCount: hashes)
                        previousIdentifier = nil
                        previousWasDot = false
                        previousIdentifierBeforeDot = nil
                        previousWasFunc = false
                        continue
                    }
                    _ = advance()
                    continue
                }

                if scalar == "." {
                    previousIdentifierBeforeDot = previousIdentifier
                    previousWasDot = true
                    previousWasFunc = false
                    _ = advance()
                    continue
                }

                if isIdentifierStart(scalar) {
                    let identLine = line
                    let ident = readIdentifier()

                    var matchedCallee: String?
                    if ident == "appLocalized", !previousWasDot, !previousWasFunc {
                        matchedCallee = "appLocalized"
                    } else if ident == "text", !previousWasDot, !previousWasFunc {
                        matchedCallee = "text"
                    } else if ident == "localized", previousWasDot, previousIdentifierBeforeDot == "BuferLocalization" {
                        matchedCallee = "BuferLocalization.localized"
                    }

                    if let callee = matchedCallee {
                        let savedIndex = index
                        let savedLine = line
                        skipTrivia()
                        if index < end, scalars[index] == "(" {
                            _ = advance()
                            if let call = parseCallArguments(callee: callee, callLine: identLine) {
                                calls.append(call)
                            }
                        } else {
                            index = savedIndex
                            line = savedLine
                        }
                    }

                    previousWasFunc = (ident == "func")
                    previousIdentifier = ident
                    previousWasDot = false
                    previousIdentifierBeforeDot = nil
                    continue
                }

                _ = advance()
                previousIdentifier = nil
                previousWasDot = false
                previousIdentifierBeforeDot = nil
                previousWasFunc = false
            }
        }

        scanTokens(stopAtClosingParen: false)

        return calls
    }

    private static func isIdentifierStart(_ scalar: UnicodeScalar) -> Bool {
        (scalar >= "A" && scalar <= "Z")
            || (scalar >= "a" && scalar <= "z")
            || scalar == "_"
    }

    private static func isIdentifierContinue(_ scalar: UnicodeScalar) -> Bool {
        isIdentifierStart(scalar) || (scalar >= "0" && scalar <= "9")
    }
}
