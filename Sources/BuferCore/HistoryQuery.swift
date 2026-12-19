import Foundation

public enum HistorySectionKind: Hashable, Sendable {
    case pinned
    case today
    case yesterday
    case date(Date)
}

public struct HistorySection: Identifiable, Equatable, Sendable {
    public let kind: HistorySectionKind
    public let items: [ClipboardItem]

    public var id: String {
        switch kind {
        case .pinned:
            return "pinned"
        case .today:
            return "today"
        case .yesterday:
            return "yesterday"
        case let .date(date):
            return "date-\(Int(date.timeIntervalSince1970))"
        }
    }

    public init(kind: HistorySectionKind, items: [ClipboardItem]) {
        self.kind = kind
        self.items = items
    }
}

public enum HistoryQuery {
    /// Filters by type and case/diacritic-insensitive search terms, ordered newest first.
    public static func filteredItems(
        from items: [ClipboardItem],
        filter: ClipboardFilterType = .all,
        searchText: String = ""
    ) -> [ClipboardItem] {
        let terms = searchText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)

        let filtered = items.filter { item in
            guard filter.matches(item.type) else {
                return false
            }
            guard !terms.isEmpty else {
                return true
            }
            let haystack = searchableText(for: item)
            return terms.allSatisfy { term in
                haystack.range(
                    of: term,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ) != nil
            }
        }

        return filtered.sorted { lhs, rhs in
            if lhs.lastCopiedAt != rhs.lastCopiedAt {
                return lhs.lastCopiedAt > rhs.lastCopiedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Groups filtered entries into `Pinned`, then `Today`, `Yesterday`, and older date buckets descending.
    public static func sections(
        from items: [ClipboardItem],
        filter: ClipboardFilterType = .all,
        searchText: String = "",
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [HistorySection] {
        let filtered = filteredItems(from: items, filter: filter, searchText: searchText)
        var sections: [HistorySection] = []

        let pinned = filtered
            .filter(\.isPinned)
            .sorted { lhs, rhs in
                let lhsDate = lhs.pinnedAt ?? lhs.lastCopiedAt
                let rhsDate = rhs.pinnedAt ?? rhs.lastCopiedAt
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        if !pinned.isEmpty {
            sections.append(HistorySection(kind: .pinned, items: pinned))
        }

        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)
            ?? todayStart.addingTimeInterval(-24 * 60 * 60)

        var buckets: [Date: [ClipboardItem]] = [:]
        for item in filtered where !item.isPinned {
            let day = calendar.startOfDay(for: item.lastCopiedAt)
            buckets[day, default: []].append(item)
        }

        for day in buckets.keys.sorted(by: >) {
            guard let bucket = buckets[day] else {
                continue
            }
            let sortedBucket = bucket.sorted { lhs, rhs in
                if lhs.lastCopiedAt != rhs.lastCopiedAt {
                    return lhs.lastCopiedAt > rhs.lastCopiedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            let kind: HistorySectionKind
            if day == todayStart {
                kind = .today
            } else if day == yesterdayStart {
                kind = .yesterday
            } else {
                kind = .date(day)
            }
            sections.append(HistorySection(kind: kind, items: sortedBucket))
        }

        return sections
    }

    public static func matchesSearch(_ item: ClipboardItem, searchText: String) -> Bool {
        let terms = searchText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)
        guard !terms.isEmpty else {
            return true
        }
        let haystack = searchableText(for: item)
        return terms.allSatisfy { term in
            haystack.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private static func searchableText(for item: ClipboardItem) -> String {
        var fields: [String] = [item.title]
        if let plainText = item.plainText {
            fields.append(plainText)
        }
        if let urlString = item.urlString {
            fields.append(urlString)
        }
        if let color = item.color {
            fields.append(color.rawValue)
            fields.append(color.hexString)
            fields.append(color.rgbString)
            fields.append(color.hslString)
        }
        for file in item.files {
            fields.append(file.name)
            fields.append(file.path)
        }
        if let sourceApp = item.sourceApp {
            fields.append(sourceApp.name)
            fields.append(sourceApp.bundleIdentifier)
        }
        return fields.joined(separator: "\n")
    }
}
