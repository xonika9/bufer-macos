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

        // Plain text (case-insensitive).
        let swiftMatches = HistoryQuery.filteredItems(from: items, searchText: "SWIFT")
        XCTAssertEqual(
            Set(swiftMatches.map(\.id)),
            Set([items[1].id, items[2].id])
        )

        // URL string and title.
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "swift-guide").map(\.id),
            [items[2].id]
        )

        // File name and full path.
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "REPORT.PDF").map(\.id),
            [items[4].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "/documents/").map(\.id),
            [items[4].id]
        )

        // Color raw, hex, rgb, and hsl formatted strings.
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

        // Source app name and bundle identifier.
        XCTAssertEqual(
            Set(HistoryQuery.filteredItems(from: items, searchText: "safari").map(\.id)),
            Set([items[2].id, items[6].id])
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "com.apple.notes").map(\.id),
            [items[1].id]
        )

        // Diacritic/case-insensitive Cyrillic search across text and app name.
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "привет").map(\.id),
            [items[7].id]
        )
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "заметки").map(\.id),
            [items[7].id]
        )

        // Multiple whitespace-separated terms are ANDed.
        XCTAssertEqual(
            HistoryQuery.filteredItems(from: items, searchText: "hello clipboard").map(\.id),
            [items[1].id]
        )
        XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "hello report").isEmpty)
        XCTAssertTrue(HistoryQuery.filteredItems(from: items, searchText: "no-such-entry").isEmpty)
        XCTAssertEqual(HistoryQuery.filteredItems(from: items, searchText: "   ").count, items.count)

        // Search combines with type filter.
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

        // Pinned ordered by pinnedAt descending (fallback to lastCopiedAt).
        XCTAssertEqual(sections[0].items.map(\.id), [items[6].id, items[0].id])

        // Today ordered by lastCopiedAt descending, excluding pinned entries.
        XCTAssertEqual(sections[1].items.map(\.id), [items[1].id, items[2].id])

        // Yesterday ordered by lastCopiedAt descending.
        XCTAssertEqual(sections[2].items.map(\.id), [items[3].id, items[4].id])

        XCTAssertEqual(sections[3].items.map(\.id), [items[7].id])
        XCTAssertEqual(sections[4].items.map(\.id), [items[5].id])

        // Section ids are unique.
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

        // Midnight boundary: 00:00 today is Today, 23:59:59 yesterday is Yesterday.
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
}
