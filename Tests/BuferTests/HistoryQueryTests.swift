import Foundation
import XCTest
@testable import BuferCore

final class HistoryQueryTests: XCTestCase {
    private let calendar = fixedCalendar()
    private let now = fixedDate(year: 2026, month: 12, day: 19, hour: 12, minute: 0)

    private func date(
        year: Int = 2026,
        month: Int = 12,
        day: Int,
        hour: Int,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        fixedDate(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    }

    private func sampleItems() -> [ClipboardItem] {
        let pink = makeItem(
            type: .link,
            title: "https://example.com/swift-guide",
            plainText: "https://example.com/swift-guide",
            urlString: "https://example.com/swift-guide",
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari"),
            lastCopiedAt: date(day: 19, hour: 9)
        )
        let text = makeItem(
            type: .text,
            title: "Hello Swift clipboard",
            plainText: "Hello Swift clipboard",
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Notes", name: "Notes"),
            lastCopiedAt: date(day: 19, hour: 10)
        )
        let image = makeItem(
            type: .image,
            title: "320×160",
            lastCopiedAt: date(day: 18, hour: 23, minute: 59)
        )
        let file = makeItem(
            type: .file,
            title: "report.pdf",
            files: [FileEntryMetadata(path: "/Volumes/Work/Documents/report.pdf", name: "report.pdf", byteSize: 1024)],
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.finder", name: "Finder"),
            lastCopiedAt: date(day: 18, hour: 8)
        )
        let color = makeItem(
            type: .color,
            title: "#FF8800",
            plainText: "#FF8800",
            color: ColorParser.parse("#FF8800"),
            lastCopiedAt: date(day: 15, hour: 12)
        )
        let pinnedOld = makeItem(
            type: .text,
            title: "pinned old note",
            plainText: "pinned old note with Safari",
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari"),
            lastCopiedAt: date(day: 1, hour: 9),
            pinned: true,
            pinnedAt: date(day: 19, hour: 11)
        )
        let pinnedSecond = makeItem(
            type: .text,
            title: "pinned second",
            plainText: "pinned second note",
            lastCopiedAt: date(day: 19, hour: 11, minute: 30),
            pinned: true,
            pinnedAt: date(day: 19, hour: 8)
        )
        let cyrillic = makeItem(
            type: .text,
            title: "Привет мир",
            plainText: "Привет мир",
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.TextEdit", name: "Заметки"),
            lastCopiedAt: date(day: 16, hour: 10)
        )
        return [pinnedSecond, text, pink, image, file, color, pinnedOld, cyrillic]
    }

    func testFiltersByType() {
        let items = sampleItems()

        XCTAssertEqual(HistoryQuery.filteredItems(from: items, filter: .all).count, items.count)
        XCTAssertEqual(
            Set(HistoryQuery.filteredItems(from: items, filter: .text).map(\.type)),
            [.text]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, filter: .link).map(\.id),
            [items[2].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, filter: .image).map(\.id),
            [items[3].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, filter: .file).map(\.id),
            [items[4].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, filter: .color).map(\.id),
            [items[5].id]
        )
        for filter in ClipboardFilterType.allCases {
            XCTAssertEqual(filter.matches(.text), filter == .all || filter == .text)
            XCTAssertEqual(filter.matches(.color), filter == .all || filter == .color)
        }
        XCTAssertTrue(ClipboardFilterType.all.matches(.color))
        XCTAssertTrue(ClipboardFilterType.color.matches(.color))
        XCTAssertFalse(ClipboardFilterType.color.matches(.text))
    }

    func testSearchMatchesAcrossTextURLFilePathColorAndSourceApp() {
        let items = sampleItems()

        let swiftMatches = HistoryQuery.filteredItems(from: items, searchText: "SWIFT")
        XCTAssertEqual(
            Set(swiftMatches.map(\.id)),
            Set([items[1].id, items[2].id])
        )

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "swift-guide").map(\.id),
            [items[2].id]
        )

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "REPORT.PDF").map(\.id),
            [items[4].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "/documents/").map(\.id),
            [items[4].id]
        )

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "#ff8800").map(\.id),
            [items[5].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "rgb(255, 136, 0)").map(\.id),
            [items[5].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "hsl(32").map(\.id),
            [items[5].id]
        )

        XCTAssertEqual(
            Set(HistoryQuery.filteredItems(from: items, searchText: "safari").map(\.id)),
            Set([items[2].id, items[6].id])
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "com.apple.notes").map(\.id),
            [items[1].id]
        )

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "привет").map(\.id),
            [items[7].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "заметки").map(\.id),
            [items[7].id]
        )

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "hello clipboard").map(\.id),
            [items[1].id]
        )
        XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "hello report").isEmpty)
        XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "no-such-entry").isEmpty)
        XCTAssertEqual(HistoryQuery.filteredItems(from: items, searchText: "   ").count, items.count)

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, filter: .link, searchText: "swift").map(\.id),
            [items[2].id]
        )
        XCTAssertTrue(
            HistoryQuery.filteredItems(from: items, filter: .image, searchText: "swift").isEmpty
        )
        XCTAssertTrue(HistoryQuery.matchesSearch(items[0], searchText: "PINNED SECOND"))
        XCTAssertFalse(HistoryQuery.matchesSearch(items[0], searchText: "missing"))
    }

    func testSectionsOrderPinnedThenTodayYesterdayThenOlderDatesDescending() {
        let items = sampleItems()
        let sections = HistoryQuery.sections(from: items, now: now, calendar: calendar)

        XCTAssertEqual(sections.count, 5)
        XCTAssertEqual(sections[0].kind, .pinned)
        XCTAssertEqual(sections[1].kind, .today)
        XCTAssertEqual(sections[2].kind, .yesterday)
        XCTAssertEqual(sections[3].kind, .date(calendar.startOfDay(for: date(day: 16, hour: 10))))
        XCTAssertEqual(sections[4].kind, .date(calendar.startOfDay(for: date(day: 15, hour: 12))))

        XCTAssertEqual(sections[0].items.map(\.id), [items[6].id, items[0].id])

        XCTAssertEqual(sections[1].items.map(\.id), [items[1].id, items[2].id])

        XCTAssertEqual(sections[2].items.map(\.id), [items[3].id, items[4].id])

        XCTAssertEqual(sections[3].items.map(\.id), [items[7].id])
        XCTAssertEqual(sections[4].items.map(\.id), [items[5].id])

        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
    }

    func testPinnedItemWithoutPinnedAtFallsBackToLastCopiedAt() {
        let first = makeItem(
            title: "older pin",
            lastCopiedAt: date(day: 10, hour: 9),
            pinned: true,
            pinnedAt: nil
        )
        let second = makeItem(
            title: "newer pin",
            lastCopiedAt: date(day: 18, hour: 9),
            pinned: true,
            pinnedAt: nil
        )
        let sections = HistoryQuery.sections(from: [first, second], now: now, calendar: calendar)
        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].kind, .pinned)
        XCTAssertEqual(sections[0].items.map(\.id), [second.id, first.id])
    }

    func testSectionsRespectFilterAndSearchAndDayBoundaries() {
        let items = sampleItems()

        let linksOnly = HistoryQuery.sections(from: items, filter: .link, now: now, calendar: calendar)
        XCTAssertEqual(linksOnly.count, 1)
        XCTAssertEqual(linksOnly[0].kind, .today)
        XCTAssertEqual(linksOnly[0].items.map(\.id), [items[2].id])

        let searchSwift = HistoryQuery.sections(from: items, searchText: "swift", now: now, calendar: calendar)
        XCTAssertEqual(searchSwift.map(\.kind), [.today])
        XCTAssertEqual(searchSwift[0].items.map(\.id), [items[1].id, items[2].id])

        let searchSafari = HistoryQuery.sections(from: items, searchText: "safari", now: now, calendar: calendar)
        XCTAssertEqual(searchSafari.map(\.kind), [.pinned, .today])
        XCTAssertEqual(searchSafari[0].items.map(\.id), [items[6].id])
        XCTAssertEqual(searchSafari[1].items.map(\.id), [items[2].id])

        let startOfToday = makeItem(title: "midnight", lastCopiedAt: date(day: 19, hour: 0, minute: 0, second: 0))
        let endOfYesterday = makeItem(title: "last second", lastCopiedAt: date(day: 18, hour: 23, minute: 59, second: 59))
        let boundarySections = HistoryQuery.sections(
            from: [endOfYesterday, startOfToday],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(boundarySections.map(\.kind), [.today, .yesterday])
        XCTAssertEqual(boundarySections[0].items.map(\.id), [startOfToday.id])
        XCTAssertEqual(boundarySections[1].items.map(\.id), [endOfYesterday.id])
    }

    func testEmailFilterAndSearchAcrossCustomTitleAndLinkPageTitle() {
        var link = makeItem(
            type: .link,
            title: "https://example.com/a",
            plainText: "https://example.com/a",
            urlString: "https://example.com/a",
            lastCopiedAt: date(day: 19, hour: 10)
        )
        link.linkMetadata = LinkPreviewMetadata(
            pageTitle: "Raycast Clipboard Guide",
            previewImageFilename: nil,
            faviconFilename: nil,
            fetchedAt: date(day: 19, hour: 10)
        )

        var renamed = makeItem(
            type: .text,
            title: "ssh prod@10.0.0.1",
            plainText: "ssh prod@10.0.0.1",
            lastCopiedAt: date(day: 19, hour: 11)
        )
        renamed.customTitle = "Production Bastion Login"

        let email = makeItem(
            type: .email,
            title: "team@example.org",
            plainText: "team@example.org",
            urlString: "mailto:team@example.org",
            lastCopiedAt: date(day: 19, hour: 11, minute: 30)
        )

        let items = [email, renamed, link]
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, filter: .email).map(\.id),
            [email.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "bastion").map(\.id),
            [renamed.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "raycast guide").map(\.id),
            [link.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "team@example").map(\.id),
            [email.id]
        )
    }

    func testMultiTermSearchIgnoresDiacriticsAcrossTextAndSourceApp() {
        let terminal = ClipboardSourceApp(bundleIdentifier: "com.apple.Terminal", name: "Terminal")
        let notes = ClipboardSourceApp(bundleIdentifier: "com.apple.Notes", name: "Notes")
        let target = makeItem(title: "Target", plainText: "Résumé at Café naïve", sourceApp: terminal)
        let otherApp = makeItem(title: "Other app", plainText: "Résumé at Café naïve", sourceApp: notes)
        let missingTerm = makeItem(title: "Missing term", plainText: "Café guide", sourceApp: terminal)

        XCTAssertEqual(
            HistoryQuery.filteredItems(
                from: [otherApp, missingTerm, target],
                searchText: "cafe resume terminal"
            ).map(\.id),
            [target.id]
        )
    }

    func testImageSearchMatchesASCIIXDimensions() {
        let titleOnlyImage = makeItem(
            type: .image,
            title: "320×160",
            lastCopiedAt: date(day: 19, hour: 10)
        )
        let metadataImage = ClipboardItem(
            type: .image,
            contentHash: testSHA256Hex("img-1920x1080"),
            title: "1920×1080",
            customTitle: "Hero Screenshot",
            image: ImageMetadata(
                width: 1920,
                height: 1080,
                byteSize: 2048,
                blobFilename: "img.png",
                thumbnailFilename: "thumb.png"
            ),
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.screencaptureui", name: "Screenshot"),
            firstCopiedAt: date(day: 19, hour: 11),
            lastCopiedAt: date(day: 19, hour: 11)
        )
        let textItem = makeItem(
            type: .text,
            title: "320×160 note",
            plainText: "320×160 note",
            lastCopiedAt: date(day: 19, hour: 9)
        )
        let items = [titleOnlyImage, metadataImage, textItem]

        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "320x160").map(\.id),
            [titleOnlyImage.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "320X160").map(\.id),
            [titleOnlyImage.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "1920x1080").map(\.id),
            [metadataImage.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "hero 1920x1080 screenshot").map(\.id),
            [metadataImage.id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "320×160").map(\.id),
            [titleOnlyImage.id, textItem.id]
        )
    }

    func testFutureClockSkewUnpinnedItemsBucketIntoToday() {
        let futureTomorrow = makeItem(
            title: "Future tomorrow",
            lastCopiedAt: date(day: 21, hour: 15)
        )
        let futureLaterToday = makeItem(
            title: "Future later today",
            lastCopiedAt: date(day: 19, hour: 23, minute: 30)
        )
        let normalToday = makeItem(
            title: "Normal today",
            lastCopiedAt: date(day: 19, hour: 10)
        )
        let yesterday = makeItem(
            title: "Yesterday",
            lastCopiedAt: date(day: 18, hour: 14)
        )
        let pinnedFuture = makeItem(
            title: "Pinned future",
            lastCopiedAt: date(day: 25, hour: 9),
            pinned: true,
            pinnedAt: date(day: 25, hour: 9)
        )

        let sections = HistoryQuery.sections(
            from: [normalToday, yesterday, futureTomorrow, futureLaterToday, pinnedFuture],
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(sections.map(\.kind), [.pinned, .today, .yesterday])
        XCTAssertEqual(sections[0].items.map(\.id), [pinnedFuture.id])
        XCTAssertEqual(
            sections[1].items.map(\.id),
            [futureTomorrow.id, futureLaterToday.id, normalToday.id]
        )
        XCTAssertEqual(sections[2].items.map(\.id), [yesterday.id])
    }

    func testSectionIDsUseDSTSafeCalendarYYYYMMDD() throws {
        var nyCalendar = Calendar(identifier: .gregorian)
        nyCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        func nyDate(year: Int, month: Int, day: Int, hour: Int) -> Date {
            DateComponents(
                calendar: nyCalendar,
                timeZone: nyCalendar.timeZone,
                year: year,
                month: month,
                day: day,
                hour: hour
            ).date!
        }

        // Fall-back DST transition in America/New_York happens on 2026-11-01
        let nyNow = nyDate(year: 2026, month: 11, day: 5, hour: 12)
        let pinned = makeItem(title: "Pinned", lastCopiedAt: nyDate(year: 2026, month: 10, day: 1, hour: 9), pinned: true)
        let today = makeItem(title: "Today", lastCopiedAt: nyDate(year: 2026, month: 11, day: 5, hour: 9))
        let yesterday = makeItem(title: "Yesterday", lastCopiedAt: nyDate(year: 2026, month: 11, day: 4, hour: 9))
        let fallBackDay = makeItem(title: "Fall back", lastCopiedAt: nyDate(year: 2026, month: 11, day: 1, hour: 10))
        let springForwardDay = makeItem(title: "Spring forward", lastCopiedAt: nyDate(year: 2026, month: 3, day: 8, hour: 10))

        let sections = HistoryQuery.sections(
            from: [springForwardDay, fallBackDay, yesterday, today, pinned],
            now: nyNow,
            calendar: nyCalendar
        )

        XCTAssertEqual(
            sections.map(\.id),
            ["pinned", "today", "yesterday", "date-2026-11-01", "date-2026-03-08"]
        )

        let utcFallBack = HistorySection(
            kind: .date(fixedCalendar().startOfDay(for: fixedDate(year: 2026, month: 11, day: 1, hour: 10))),
            items: [fallBackDay],
            calendar: fixedCalendar()
        )
        XCTAssertEqual(utcFallBack.id, "date-2026-11-01")
    }

    func testSectionsIncludeYesterdayOnMidnightSpringForwardDST() throws {
        var havanaCalendar = Calendar(identifier: .gregorian)
        havanaCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Havana"))

        func havanaDate(year: Int, month: Int, day: Int, hour: Int) -> Date {
            DateComponents(
                calendar: havanaCalendar,
                timeZone: havanaCalendar.timeZone,
                year: year,
                month: month,
                day: day,
                hour: hour
            ).date!
        }

        // America/Havana springs forward at midnight on 2026-03-08 (00:00 -> 01:00).
        let havanaNow = havanaDate(year: 2026, month: 3, day: 8, hour: 12)
        let today = makeItem(title: "Today", lastCopiedAt: havanaDate(year: 2026, month: 3, day: 8, hour: 9))
        let yesterday = makeItem(title: "Yesterday", lastCopiedAt: havanaDate(year: 2026, month: 3, day: 7, hour: 15))

        let sections = HistoryQuery.sections(
            from: [yesterday, today],
            now: havanaNow,
            calendar: havanaCalendar
        )

        XCTAssertEqual(sections.map(\.kind), [.today, .yesterday])
        XCTAssertEqual(sections.map(\.id), ["today", "yesterday"])
        XCTAssertEqual(sections[0].items.map(\.id), [today.id])
        XCTAssertEqual(sections[1].items.map(\.id), [yesterday.id])
    }

    func testEqualTimestampTieBreakerMatchesUUIDStringOrder() {
        let sameDate = date(day: 19, hour: 10)
        let items = (0..<25).map { index in
            makeItem(title: "Tie \(index)", lastCopiedAt: sameDate)
        }
        let sorted = HistoryQuery.filteredItems(from: items)
        let expected = items.sorted { $0.id.uuidString < $1.id.uuidString }
        XCTAssertEqual(items.map(\.id).sorted(), expected.map(\.id))
        XCTAssertEqual(sorted.map(\.id), expected.map(\.id))
    }

    // MARK: - Folded search index

    func testNonASCIISearchFoldsCaseDiacriticsAndCombiningMarks() {
        let cases: [(text: String, query: String, matches: Bool)] = [
            ("Привет, Мир", "привет", true),
            ("Привет, Мир", "МИР", true),
            ("Привет, Мир", "мира", false),
            ("Ёлка и йод", "елка", true),
            ("Елка", "ёлка", true),
            ("cafe", "café", true),
            ("Résumé at the Café", "resume cafe", true),
            ("RÉSUMÉ", "résumé", true),
            ("cafe\u{301}", "café", true),
            ("café", "cafe\u{301}", true),
            ("и\u{306}од", "йод", true),
            ("ΟΔΟΣ", "οδος", true),
            ("Straße", "STRASSE", true),
            ("plain ascii", "привет", false),
            ("👨‍👩‍👧 семья", "семья", true),
            ("👨‍👩‍👧 семья", "👨", false),
            ("a\u{200D}b", "a", false),
            ("\u{1C80}", "В", true)
        ]
        for (text, query, matches) in cases {
            let item = makeItem(title: "0", plainText: text)
            XCTAssertEqual(HistoryQuery.matchesSearch(item, searchText: query), matches, "\(query) in \(text)")
        }
    }

    func testIndexedSearchAgreesWithFoundationOnMixedUnicode() {
        let alphabet: [String] = [
            "а", "Б", "й", "ё", "и", "\u{306}", "\u{301}", "e", "É", "s", "S", "ß", "ŉ", "n", "K", "\u{212A}",
            "ς", "Σ", "İ", "ı", "i", "ﬁ", "f", "が", "か", "\u{3099}", "한", "\u{1112}", "👨", "\u{200D}", "👩", "\u{FE0F}",
            "🇷", "🇺", "—", "«", "1", "\u{AD}", "\u{483}"
        ]
        var generator = SeededGenerator(state: 0x5EED)
        var positives = 0
        for _ in 0..<6_000 {
            let text = (0..<Int.random(in: 1...8, using: &generator))
                .map { _ in alphabet.randomElement(using: &generator)! }.joined()
            let query = (0..<Int.random(in: 1...2, using: &generator))
                .map { _ in alphabet.randomElement(using: &generator)! }.joined()
            let expected = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            positives += expected ? 1 : 0
            let item = makeItem(title: "0", plainText: text)
            XCTAssertEqual(
                HistoryQuery.matchesSearch(item, searchText: query),
                expected,
                "\(query.unicodeScalars.map(\.value)) in \(text.unicodeScalars.map(\.value))"
            )
        }
        XCTAssertGreaterThan(positives, 300)
    }

    func testSearchIndexFollowsEditsRenamesAndMetadataAndPrunesRemovedItems() {
        var item = makeItem(type: .link, title: "Старый заголовок", plainText: "первый текст")
        let other = makeItem(title: "другая запись")
        var index = HistorySearchIndex()
        func matches(_ query: String) -> Bool {
            HistoryQuery.filteredItems(from: [item, other], searchText: query, index: &index)
                .contains { $0.id == item.id }
        }

        XCTAssertTrue(matches("первый"))
        XCTAssertFalse(matches("второй"))
        XCTAssertEqual(index.itemCount, 2)

        item.plainText = "второй текст"
        XCTAssertTrue(matches("второй"))
        XCTAssertFalse(matches("первый"))

        item.customTitle = "Имя"
        XCTAssertTrue(matches("имя"))
        item.customTitle = "Псевдоним"
        XCTAssertTrue(matches("псевдоним"))
        XCTAssertFalse(matches("имя"))

        item.linkMetadata = LinkPreviewMetadata(pageTitle: "Страница")
        XCTAssertTrue(matches("страница"))
        item.linkMetadata = LinkPreviewMetadata(pageTitle: "Обложка")
        XCTAssertTrue(matches("обложка"))
        XCTAssertFalse(matches("страница"))

        index.prune(keeping: [other.id])
        XCTAssertEqual(index.itemCount, 1)
        index.removeAll()
        XCTAssertEqual(index.itemCount, 0)
    }

    func testRepeatedCyrillicSearchIsMuchFasterThanFoundationScan() {
        let text = String(repeating: "Съешь же ещё этих мягких французских булок, да выпей чаю. ", count: 1_000)
        let items = (0..<20).map { makeItem(title: "Запись \($0)", plainText: text + "\($0)") }
        let clock = ContinuousClock()

        let foundation = clock.measure {
            for item in items {
                XCTAssertNil(item.plainText?.range(of: "щщщ", options: [.caseInsensitive, .diacriticInsensitive]))
            }
        }
        var index = HistorySearchIndex()
        XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "щщ", index: &index).isEmpty)
        let indexed = clock.measure {
            XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "щщщ", index: &index).isEmpty)
        }
        XCTAssertLessThan(indexed * 5, foundation)
    }

    func testFastRejectClassificationForPunctuationCurrencyEmojiAndUnsafeScalars() {
        let exactSamples = [
            "Привет мир",
            "Hello «world» 123",
            "Résumé Café ΟΔΟΣ"
        ]
        for sample in exactSamples {
            let folded = HistorySearchText(folding: sample)
            XCTAssertTrue(folded.isExact, "Expected isExact for: \(sample)")
            XCTAssertTrue(folded.canFastReject, "Expected canFastReject for: \(sample)")
        }

        let fastRejectSamples = [
            "Текст — тире, – дефис, … многоточие, “кавычки”, • пункт",
            "Итого: 1 500 ₽ / 20 € — №42 ™ ≠ 0 ⌘V",
            "Статус ✅ ❤️ ⚠️ 👨‍👩‍👧 🇷🇺 1️⃣ 🚀",
            "Straße ﬁle ﬃce ＡＢＣ cafe\u{0301} и\u{0306}од",
            "Kelvin K and Angstrom Å"
        ]
        let missingNeedle = Array("щщщ".utf8)
        for sample in fastRejectSamples {
            let folded = HistorySearchText(folding: sample)
            XCTAssertFalse(folded.isExact, "Expected !isExact for: \(sample)")
            XCTAssertTrue(folded.canFastReject, "Expected canFastReject for: \(sample)")
            XCTAssertFalse(folded.contains(missingNeedle), "Expected memmem miss for: \(sample)")
        }

        let unsafeSamples = [
            "\u{1C80}есна",
            "\u{1C82}кно",
            "soft\u{00AD}hyphen",
            "zero\u{200B}width",
            "non\u{200C}joiner",
            "\u{FEFF}bom",
            "join\u{034F}er",
            "а\u{0483}б",
            "Ⱥ\u{0301}a",
            "Ⱦ\u{FE0F}a",
            "Ԑ\u{0301}a",
            "ԑ\u{200C}a"
        ]
        for sample in unsafeSamples {
            let folded = HistorySearchText(folding: sample)
            XCTAssertFalse(folded.isExact, "Expected !isExact for: \(sample)")
            XCTAssertFalse(folded.canFastReject, "Expected !canFastReject for: \(sample)")
        }
    }

    func testIndexedSearchMatchesFoundationOnAdversarialUnicodeEdgeCases() {
        let cases: [(text: String, queries: [String])] = [
            ("a\u{00AD}b", ["ab", "a", "b", "xyz"]),
            ("a\u{200B}b", ["ab", "a", "b", "xyz"]),
            ("a\u{200C}b", ["ab", "a", "b", "xyz"]),
            ("a\u{200D}b", ["ab", "a", "b", "xyz"]),
            ("\u{FEFF}Hello", ["hello", "he", "missing"]),
            ("a\u{034F}b", ["ab", "a", "b", "xyz"]),
            ("a\u{FE0E}b a\u{FE0F}b", ["ab", "a", "b", "xyz"]),
            ("—\u{FE0F}a ₽\u{200C}b", ["—a", "₽b", "a", "b", "missing"]),
            ("№ 42 — счет", ["№", "no", "42", "счет", "счёт", "нет"]),
            ("ﬁle ﬃce ﬂow", ["fi", "file", "f", "ffi", "fl", "missing"]),
            ("ＡＢＣ １２３", ["abc", "a", "123", "ａｂｃ", "xyz"]),
            ("Straße STRAẞE ſtraße", ["strasse", "ss", "s", "missing"]),
            ("İSTANBUL ıstanbul", ["istanbul", "i", "İ", "ı", "missing"]),
            ("Kelvin Ångstrom µm ΟΔΟΣ ς", ["kelvin", "angstrom", "μm", "οδος", "σ", "missing"]),
            ("cafe\u{0301}\u{0323} и\u{0306}\u{0301}од", ["cafe", "café", "йод", "иод", "missing"]),
            ("1\u{FE0F}\u{20E3}2 — ❤️ привет 👨‍👩‍👧 🇷🇺", ["12", "1", "привет", "👨", "missing"]),
            ("\u{1C80}есна \u{1C81}ом \u{1C82}кно \u{1C83}вет \u{1C84}ест \u{1C85}ест \u{1C86} \u{1C87}", ["весна", "дом", "окно", "свет", "тест", "ъ", "ѣ", "нет"]),
            ("Ⱥ\u{0301}a Ⱦ\u{FE0F}a Ԑ\u{0301}a ԑ\u{200C}a", ["Ⱥa", "Ⱦa", "Ԑa", "ԑa", "a", "missing"]),
            ("Привет — 1 500 ₽, €20 • «тест»… 🚀", ["привет", "тест", "1", "₽", "€", "missing", "щщщ"])
        ]

        var index = HistorySearchIndex()
        for (text, queries) in cases {
            let item = makeItem(title: "0", plainText: text)
            for query in queries {
                let expected = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                XCTAssertEqual(
                    HistoryQuery.matchesSearch(item, searchText: query),
                    expected,
                    "Fresh search mismatch for query \(query.unicodeScalars.map(\.value)) in \(text.unicodeScalars.map(\.value))"
                )
                let cachedMatch = !HistoryQuery.filteredItems(from: [item], searchText: query, index: &index).isEmpty
                XCTAssertEqual(
                    cachedMatch,
                    expected,
                    "Indexed search mismatch for query \(query.unicodeScalars.map(\.value)) in \(text.unicodeScalars.map(\.value))"
                )
            }
        }
    }

    func testFastRejectAgreesWithFoundationAcrossAdversarialFuzz() {
        let alphabet: [String] = [
            "a", "A", "b", "e", "É", "i", "I", "İ", "ı", "s", "S", "ß", "ẞ", "ſ", "ŉ", "n",
            "а", "Б", "в", "В", "е", "ё", "и", "й", "о", "с", "т", "\u{1C80}", "\u{1C82}", "\u{1C84}",
            "Ⱥ", "Ԑ", "ԑ", "σ", "ς", "Σ", "µ", "μ",
            "ﬁ", "ﬃ", "№", "K", "Å", "Ａ", "ａ", "1",
            "—", "–", "…", "”", "•", "«", "₽", "€", "≠", "⌘",
            "❤️", "👨", "👩", "🚀", "🇷", "🇺",
            "\u{00AD}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{034F}",
            "\u{FE0E}", "\u{FE0F}", "\u{0301}", "\u{0306}", "\u{0308}", "\u{0323}", "\u{0483}", "\u{20E3}"
        ]
        var generator = SeededGenerator(state: 0xFADED_C0DE)
        var fastRejectCount = 0
        var positiveCount = 0

        for _ in 0..<8_000 {
            let text = (0..<Int.random(in: 1...8, using: &generator))
                .map { _ in alphabet.randomElement(using: &generator)! }.joined()
            let query = (0..<Int.random(in: 1...2, using: &generator))
                .map { _ in alphabet.randomElement(using: &generator)! }.joined()
            let expected = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            positiveCount += expected ? 1 : 0

            let folded = HistorySearchText(folding: text)
            let composedQuery = query.precomposedStringWithCanonicalMapping
            if !folded.isExact && folded.canFastReject
                && composedQuery.unicodeScalars.allSatisfy(HistorySearchText.foldsToSingleScalar) {
                let needle = HistorySearchText(folding: composedQuery).utf8
                if !needle.isEmpty && !folded.contains(needle) {
                    fastRejectCount += 1
                    XCTAssertFalse(
                        expected,
                        "Fast-reject false negative for \(query.unicodeScalars.map(\.value)) in \(text.unicodeScalars.map(\.value))"
                    )
                }
            }

            let item = makeItem(title: "0", plainText: text)
            var index = HistorySearchIndex()
            // Run twice so both populate and cached-lookup paths are exercised.
            XCTAssertEqual(
                !HistoryQuery.filteredItems(from: [item], searchText: query, index: &index).isEmpty,
                expected,
                "First search mismatch for \(query.unicodeScalars.map(\.value)) in \(text.unicodeScalars.map(\.value))"
            )
            XCTAssertEqual(
                !HistoryQuery.filteredItems(from: [item], searchText: query, index: &index).isEmpty,
                expected,
                "Cached search mismatch for \(query.unicodeScalars.map(\.value)) in \(text.unicodeScalars.map(\.value))"
            )
        }
        XCTAssertGreaterThan(fastRejectCount, 500)
        XCTAssertGreaterThan(positiveCount, 200)
    }

    func testRepeatedNegativeSearchWithPunctuationCurrencyAndEmojiUsesFastReject() {
        let baseChunk = "Счёт №42 — «Bufer» • 1 500 ₽ / €20… Release notes – ready 🚀 ❤️ 👨‍👩‍👧 "
        let text = String(repeating: baseChunk, count: 800)
        let folded = HistorySearchText(folding: text)
        XCTAssertFalse(folded.isExact)
        XCTAssertTrue(folded.canFastReject)

        let items = (0..<20).map { makeItem(title: "Запись — \($0) ₽", plainText: text + "\($0)") }
        let clock = ContinuousClock()

        let foundation = clock.measure {
            for item in items {
                XCTAssertNil(item.plainText?.range(of: "щщщ", options: [.caseInsensitive, .diacriticInsensitive]))
            }
        }
        var index = HistorySearchIndex()
        // Warm up the index once.
        XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "щщ", index: &index).isEmpty)

        let indexed = clock.measure {
            XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "щщщ", index: &index).isEmpty)
        }
        XCTAssertLessThan(indexed * 5, foundation)
        XCTAssertEqual(HistoryQuery.filteredItems(from: items, searchText: "счет ready", index: &index).count, items.count)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
