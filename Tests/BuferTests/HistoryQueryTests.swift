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

    // MARK: - 1,000-item scale regression tests

    func testScaleSearchFilterAndSectionGroupingAcross1000Items() {
        let totalCount = HistoryLimitOption.items1000.rawValue
        let pinnedCount = 20
        var items: [ClipboardItem] = []
        items.reserveCapacity(totalCount)

        for index in 0..<totalCount {
            let isPinned = index < pinnedCount
            let dayOffset = index % 10 // spreads across today (0), yesterday (1), and 8 older days
            let copiedAt = now.addingTimeInterval(-Double(dayOffset) * 24 * 60 * 60 - Double(index))
            let pinnedAt = isPinned ? now.addingTimeInterval(-Double(index) * 10) : nil
            let item: ClipboardItem
            switch index % 5 {
            case 0:
                item = makeItem(
                    type: .text,
                    title: "scale-note-\(index)",
                    plainText: "scale-note-\(index) project-alpha batch-\(index % 25)",
                    sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Notes", name: "Notes"),
                    lastCopiedAt: copiedAt,
                    pinned: isPinned,
                    pinnedAt: pinnedAt
                )
            case 1:
                let url = "https://example.org/item/\(index)?ref=batch-\(index % 25)"
                item = makeItem(
                    type: .link,
                    title: url,
                    plainText: url,
                    urlString: url,
                    sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari"),
                    lastCopiedAt: copiedAt,
                    pinned: isPinned,
                    pinnedAt: pinnedAt
                )
            case 2:
                let email = "user\(index)@scale.example.org"
                item = makeItem(
                    type: .email,
                    title: email,
                    plainText: email,
                    urlString: "mailto:\(email)",
                    sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.mail", name: "Mail"),
                    lastCopiedAt: copiedAt,
                    pinned: isPinned,
                    pinnedAt: pinnedAt
                )
            case 3:
                item = makeItem(
                    type: .color,
                    title: "#112233",
                    plainText: "#112233",
                    color: ColorParser.parse("#112233"),
                    sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.dt.Xcode", name: "Xcode"),
                    lastCopiedAt: copiedAt,
                    pinned: isPinned,
                    pinnedAt: pinnedAt
                )
            default:
                item = makeItem(
                    type: .file,
                    title: "artifact-\(index).txt",
                    files: [FileEntryMetadata(path: "/tmp/scale/artifact-\(index).txt", name: "artifact-\(index).txt", byteSize: index + 1)],
                    sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.finder", name: "Finder"),
                    lastCopiedAt: copiedAt,
                    pinned: isPinned,
                    pinnedAt: pinnedAt
                )
            }
            items.append(item)
        }

        let sections = HistoryQuery.sections(from: items, now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.items.count).reduce(0, +), totalCount)
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
        XCTAssertEqual(sections.first?.kind, .pinned)
        XCTAssertEqual(sections.first?.items.count, pinnedCount)
        XCTAssertEqual(sections[1].kind, .today)
        XCTAssertEqual(sections[2].kind, .yesterday)

        // Verify pinned section is descending by pinnedAt
        let pinnedDates = sections[0].items.compactMap(\.pinnedAt)
        XCTAssertEqual(pinnedDates, pinnedDates.sorted(by: >))

        // Verify older date sections are strictly descending and internally descending by lastCopiedAt
        var previousOlderDay: Date?
        for section in sections.dropFirst(3) {
            if case let .date(day) = section.kind {
                if let prev = previousOlderDay {
                    XCTAssertLessThan(day, prev)
                }
                previousOlderDay = day
            } else {
                XCTFail("Expected .date section after yesterday, got \(section.kind)")
            }
            let timestamps = section.items.map(\.lastCopiedAt)
            XCTAssertEqual(timestamps, timestamps.sorted(by: >))
        }

        // Exact filter + multi-token search across 1,000 items
        let linkBatch21 = HistoryQuery.filteredItems(from: items, filter: .link, searchText: "safari batch-21")
        // index % 5 == 1 AND index % 25 == 21 -> indices 21, 46, 71, ..., 996 (40 items)
        XCTAssertEqual(linkBatch21.count, 40)
        XCTAssertTrue(linkBatch21.allSatisfy { $0.type == .link })

        let exactMatch = HistoryQuery.filteredItems(from: items, filter: .text, searchText: "scale-note-995 project-alpha")
        XCTAssertEqual(exactMatch.map(\.title), ["scale-note-995"])
    }
}
