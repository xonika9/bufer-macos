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
    public let id: String

    public init(
        kind: HistorySectionKind,
        items: [ClipboardItem],
        calendar: Calendar = .current
    ) {
        self.kind = kind
        self.items = items
        self.id = Self.makeID(for: kind, calendar: calendar)
    }

    public static func == (lhs: HistorySection, rhs: HistorySection) -> Bool {
        lhs.kind == rhs.kind && lhs.items == rhs.items
    }

    private static func makeID(for kind: HistorySectionKind, calendar: Calendar) -> String {
        switch kind {
        case .pinned:
            return "pinned"
        case .today:
            return "today"
        case .yesterday:
            return "yesterday"
        case let .date(date):
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            let year = components.year ?? 0
            let month = components.month ?? 0
            let day = components.day ?? 0
            return "date-\(padded(year, width: 4))-\(padded(month, width: 2))-\(padded(day, width: 2))"
        }
    }

    private static func padded(_ value: Int, width: Int) -> String {
        let raw = String(value)
        if raw.count >= width {
            return raw
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }
}

public enum HistoryQuery {
    private static let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    private struct PreparedTerm {
        let raw: String
        let lowercasedASCII: [UInt8]?
        let canMatchHex: Bool
        let canMatchRGB: Bool
        let canMatchHSL: Bool
        let canMatchOKLCH: Bool

        init(_ raw: String) {
            self.raw = raw
            var bytes: [UInt8] = []
            bytes.reserveCapacity(raw.utf8.count)
            var isASCII = true
            var hex = true
            var rgb = true
            var hsl = true
            var oklch = true

            for byte in raw.utf8 {
                if byte >= 0x80 {
                    isASCII = false
                    break
                }
                let lower = (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
                bytes.append(lower)
                if hex {
                    hex = (lower >= 0x30 && lower <= 0x39)
                        || (lower >= 0x61 && lower <= 0x66)
                        || lower == 0x23 // '#'
                }
                if rgb {
                    rgb = (lower >= 0x30 && lower <= 0x39)
                        || lower == 0x72 || lower == 0x67 || lower == 0x62 || lower == 0x61 // r g b a
                        || lower == 0x28 || lower == 0x29 || lower == 0x2C || lower == 0x2E || lower == 0x20 // ( ) , . ' '
                }
                if hsl {
                    hsl = (lower >= 0x30 && lower <= 0x39)
                        || lower == 0x68 || lower == 0x73 || lower == 0x6C || lower == 0x61 // h s l a
                        || lower == 0x28 || lower == 0x29 || lower == 0x2C || lower == 0x2E || lower == 0x25 || lower == 0x20 // ( ) , . % ' '
                }
                if oklch {
                    oklch = (lower >= 0x30 && lower <= 0x39)
                        || lower == 0x6F || lower == 0x6B || lower == 0x6C || lower == 0x63 || lower == 0x68 // o k l c h
                        || lower == 0x28 || lower == 0x29 || lower == 0x2E || lower == 0x25 || lower == 0x2F || lower == 0x20 // ( ) . % / ' '
                }
            }

            if isASCII {
                self.lowercasedASCII = bytes
                self.canMatchHex = hex
                self.canMatchRGB = rgb
                self.canMatchHSL = hsl
                self.canMatchOKLCH = oklch
            } else {
                self.lowercasedASCII = nil
                self.canMatchHex = true
                self.canMatchRGB = true
                self.canMatchHSL = true
                self.canMatchOKLCH = true
            }
        }
    }

    private struct LazyItemSearchCache {
        var computedImageDimensions = false
        var imageDimensions: String?
        var hexString: String?
        var rgbString: String?
        var hslString: String?
        var oklchString: String?
    }

    /// Filters by type and case/diacritic-insensitive search terms, ordered newest first.
    public static func filteredItems(
        from items: [ClipboardItem],
        filter: ClipboardFilterType = .all,
        searchText: String = ""
    ) -> [ClipboardItem] {
        let terms = searchTerms(from: searchText)

        let filtered = items.filter { item in
            filter.matches(item.type) && matches(item, terms: terms)
        }

        return filtered.sorted { lhs, rhs in
            if lhs.lastCopiedAt != rhs.lastCopiedAt {
                return lhs.lastCopiedAt > rhs.lastCopiedAt
            }
            return isUUIDLessThan(lhs.id, rhs.id)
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
                return isUUIDLessThan(lhs.id, rhs.id)
            }
        if !pinned.isEmpty {
            sections.append(HistorySection(kind: .pinned, items: pinned, calendar: calendar))
        }

        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)
            ?? todayStart.addingTimeInterval(-24 * 60 * 60)

        var buckets: [Date: [ClipboardItem]] = [:]
        for item in filtered where !item.isPinned {
            let rawDay = calendar.startOfDay(for: item.lastCopiedAt)
            let day = rawDay > todayStart ? todayStart : rawDay
            buckets[day, default: []].append(item)
        }

        for day in buckets.keys.sorted(by: >) {
            guard let bucket = buckets[day] else {
                continue
            }
            let kind: HistorySectionKind
            if day == todayStart {
                kind = .today
            } else if day == yesterdayStart {
                kind = .yesterday
            } else {
                kind = .date(day)
            }
            sections.append(HistorySection(kind: kind, items: bucket, calendar: calendar))
        }

        return sections
    }

    public static func matchesSearch(_ item: ClipboardItem, searchText: String) -> Bool {
        matches(item, terms: searchTerms(from: searchText))
    }

    private static func searchTerms(from searchText: String) -> [PreparedTerm] {
        searchText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map { PreparedTerm(String($0)) }
    }

    private static func matches(_ item: ClipboardItem, terms: [PreparedTerm]) -> Bool {
        guard !terms.isEmpty else {
            return true
        }
        var cache = LazyItemSearchCache()
        for term in terms {
            if !matchesAnyField(term: term, in: item, cache: &cache) {
                return false
            }
        }
        return true
    }

    private static func matchesAnyField(
        term: PreparedTerm,
        in item: ClipboardItem,
        cache: inout LazyItemSearchCache
    ) -> Bool {
        if field(item.title, contains: term) {
            return true
        }
        if let customTitle = item.customTitle, field(customTitle, contains: term) {
            return true
        }
        if let pageTitle = item.linkMetadata?.pageTitle, field(pageTitle, contains: term) {
            return true
        }
        if let urlString = item.urlString,
           !isSameString(urlString, item.title),
           field(urlString, contains: term) {
            return true
        }
        if let sourceApp = item.sourceApp {
            if field(sourceApp.name, contains: term) || field(sourceApp.bundleIdentifier, contains: term) {
                return true
            }
        }
        for file in item.files {
            if (!isSameString(file.name, item.title) && field(file.name, contains: term))
                || field(file.path, contains: term) {
                return true
            }
        }

        if item.type == .image {
            if !cache.computedImageDimensions {
                cache.computedImageDimensions = true
                if let image = item.image {
                    cache.imageDimensions = "\(image.width)x\(image.height)"
                } else if item.title.contains("×") {
                    cache.imageDimensions = item.title.replacingOccurrences(of: "×", with: "x")
                }
            }
            if let dimensions = cache.imageDimensions, field(dimensions, contains: term) {
                return true
            }
        }

        if item.type == .color, let color = item.color {
            if !isSameString(color.rawValue, item.title), field(color.rawValue, contains: term) {
                return true
            }
            if term.canMatchHex {
                let hex = cache.hexString ?? {
                    let value = color.hexString
                    cache.hexString = value
                    return value
                }()
                if field(hex, contains: term) {
                    return true
                }
            }
            if term.canMatchRGB {
                let rgb = cache.rgbString ?? {
                    let value = color.rgbString
                    cache.rgbString = value
                    return value
                }()
                if field(rgb, contains: term) {
                    return true
                }
            }
            if term.canMatchHSL {
                let hsl = cache.hslString ?? {
                    let value = color.hslString
                    cache.hslString = value
                    return value
                }()
                if field(hsl, contains: term) {
                    return true
                }
            }
            if term.canMatchOKLCH {
                let oklch = cache.oklchString ?? {
                    let value = color.oklchString
                    cache.oklchString = value
                    return value
                }()
                if field(oklch, contains: term) {
                    return true
                }
            }
        }

        if let plainText = item.plainText, !isSameString(plainText, item.title) {
            if field(plainText, contains: term) {
                return true
            }
        }

        return false
    }

    @inline(__always)
    private static func isSameString(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.count == rhs.utf8.count && lhs == rhs
    }

    private static func field(_ value: String, contains term: PreparedTerm) -> Bool {
        guard !value.isEmpty else {
            return false
        }
        if let needle = term.lowercasedASCII {
            let asciiResult: Bool?? = value.utf8.withContiguousStorageIfAvailable { haystack -> Bool? in
                var orBits: UInt8 = 0
                for byte in haystack {
                    orBits |= byte
                }
                guard orBits < 0x80 else {
                    return nil
                }
                let needleCount = needle.count
                let haystackCount = haystack.count
                guard needleCount <= haystackCount else {
                    return false
                }
                let firstNeedle = needle[0]
                let lastStart = haystackCount - needleCount
                var start = 0
                while start <= lastStart {
                    let candidate = haystack[start]
                    let loweredCandidate = (candidate >= 0x41 && candidate <= 0x5A) ? (candidate | 0x20) : candidate
                    if loweredCandidate == firstNeedle {
                        var offset = 1
                        while offset < needleCount {
                            let h = haystack[start + offset]
                            let loweredH = (h >= 0x41 && h <= 0x5A) ? (h | 0x20) : h
                            if loweredH != needle[offset] {
                                break
                            }
                            offset += 1
                        }
                        if offset == needleCount {
                            return true
                        }
                    }
                    start += 1
                }
                return false
            }
            if let matched = asciiResult ?? nil {
                return matched
            }
        }
        return value.range(of: term.raw, options: searchOptions) != nil
    }

    /// Compares two UUIDs in the exact same lexicographical order as `uuidString` without heap allocation.
    private static func isUUIDLessThan(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let a = lhs.uuid
        let b = rhs.uuid
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        if a.2 != b.2 { return a.2 < b.2 }
        if a.3 != b.3 { return a.3 < b.3 }
        if a.4 != b.4 { return a.4 < b.4 }
        if a.5 != b.5 { return a.5 < b.5 }
        if a.6 != b.6 { return a.6 < b.6 }
        if a.7 != b.7 { return a.7 < b.7 }
        if a.8 != b.8 { return a.8 < b.8 }
        if a.9 != b.9 { return a.9 < b.9 }
        if a.10 != b.10 { return a.10 < b.10 }
        if a.11 != b.11 { return a.11 < b.11 }
        if a.12 != b.12 { return a.12 < b.12 }
        if a.13 != b.13 { return a.13 < b.13 }
        if a.14 != b.14 { return a.14 < b.14 }
        return a.15 < b.15
    }
}
