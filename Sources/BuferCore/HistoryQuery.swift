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

    private static let asciiDigits = UInt8(ascii: "0")...UInt8(ascii: "9")
    private static let asciiUppercaseLetters = UInt8(ascii: "A")...UInt8(ascii: "Z")
    private static let hexLetters = UInt8(ascii: "a")...UInt8(ascii: "f")
    private static let hashSign = UInt8(ascii: "#")
    private static let rgbSymbols: [UInt8] = [
        UInt8(ascii: "r"), UInt8(ascii: "g"), UInt8(ascii: "b"), UInt8(ascii: "a"),
        UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: ","), UInt8(ascii: "."), UInt8(ascii: " ")
    ]
    private static let hslSymbols: [UInt8] = [
        UInt8(ascii: "h"), UInt8(ascii: "s"), UInt8(ascii: "l"), UInt8(ascii: "a"),
        UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: ","), UInt8(ascii: "."),
        UInt8(ascii: "%"), UInt8(ascii: " ")
    ]
    private static let oklchSymbols: [UInt8] = [
        UInt8(ascii: "o"), UInt8(ascii: "k"), UInt8(ascii: "l"), UInt8(ascii: "c"), UInt8(ascii: "h"),
        UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "."), UInt8(ascii: "%"),
        UInt8(ascii: "/"), UInt8(ascii: " ")
    ]

    @inline(__always)
    private static func lowercasedASCII(_ byte: UInt8) -> UInt8 {
        asciiUppercaseLetters.contains(byte) ? (byte | 0x20) : byte
    }

    private static func canAppear(_ lowercasedByte: UInt8, in format: ColorFormat) -> Bool {
        if asciiDigits.contains(lowercasedByte) {
            return true
        }
        switch format {
        case .hex:
            return hexLetters.contains(lowercasedByte) || lowercasedByte == hashSign
        case .rgb:
            return rgbSymbols.contains(lowercasedByte)
        case .hsl:
            return hslSymbols.contains(lowercasedByte)
        case .oklch:
            return oklchSymbols.contains(lowercasedByte)
        }
    }

    private struct PreparedTerm {
        let raw: String
        let lowercasedASCII: [UInt8]?
        let matchableColorFormats: Set<ColorFormat>

        init(_ raw: String) {
            self.raw = raw
            guard raw.utf8.allSatisfy({ $0 < 0x80 }) else {
                self.lowercasedASCII = nil
                self.matchableColorFormats = Set(ColorFormat.allCases)
                return
            }
            let bytes = raw.utf8.map(HistoryQuery.lowercasedASCII)
            self.lowercasedASCII = bytes
            self.matchableColorFormats = Set(ColorFormat.allCases.filter { format in
                bytes.allSatisfy { HistoryQuery.canAppear($0, in: format) }
            })
        }
    }

    private struct LazyItemSearchCache {
        var computedImageDimensions = false
        var imageDimensions: String?
        var formattedColors: [ColorFormat: String] = [:]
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

        return filtered.sorted(by: ClipboardItem.isOrderedNewestFirst)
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
                return lhs.id < rhs.id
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
            for format in ColorFormat.allCases where term.matchableColorFormats.contains(format) {
                let formatted = cache.formattedColors[format] ?? color.formatted(format)
                cache.formattedColors[format] = formatted
                if field(formatted, contains: term) {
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
                    if lowercasedASCII(candidate) == firstNeedle {
                        var offset = 1
                        while offset < needleCount {
                            let h = haystack[start + offset]
                            if lowercasedASCII(h) != needle[offset] {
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
}
