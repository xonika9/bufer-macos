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
        /// Case- and diacritic-folded bytes, or `nil` when only Foundation can compare this term.
        let foldedNeedle: [UInt8]?
        let isFoldedNeedleASCII: Bool
        let matchableColorFormats: Set<ColorFormat>

        init(_ raw: String) {
            self.raw = raw
            let composed = raw.precomposedStringWithCanonicalMapping
            guard composed.unicodeScalars.allSatisfy(HistorySearchText.foldsToSingleScalar) else {
                self.foldedNeedle = nil
                self.isFoldedNeedleASCII = false
                self.matchableColorFormats = Set(ColorFormat.allCases)
                return
            }
            let bytes = HistorySearchText(folding: composed).utf8
            self.foldedNeedle = bytes.isEmpty ? nil : bytes
            self.isFoldedNeedleASCII = bytes.allSatisfy { $0 < 0x80 }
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
        var index = HistorySearchIndex()
        return filteredItems(from: items, filter: filter, searchText: searchText, index: &index)
    }

    /// Same as `filteredItems(from:filter:searchText:)`, reusing folded text across queries.
    public static func filteredItems(
        from items: [ClipboardItem],
        filter: ClipboardFilterType = .all,
        searchText: String = "",
        index: inout HistorySearchIndex
    ) -> [ClipboardItem] {
        let terms = searchTerms(from: searchText)

        let filtered = items.filter { item in
            filter.matches(item.type) && matches(item, terms: terms, index: &index)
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
        var index = HistorySearchIndex()
        return sections(
            from: items,
            filter: filter,
            searchText: searchText,
            now: now,
            calendar: calendar,
            index: &index
        )
    }

    /// Same as `sections(from:filter:searchText:now:calendar:)`, reusing folded text across queries.
    public static func sections(
        from items: [ClipboardItem],
        filter: ClipboardFilterType = .all,
        searchText: String = "",
        now: Date = Date(),
        calendar: Calendar = .current,
        index: inout HistorySearchIndex
    ) -> [HistorySection] {
        let filtered = filteredItems(from: items, filter: filter, searchText: searchText, index: &index)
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
        let yesterdayStart = calendar.startOfDay(
            for: calendar.date(byAdding: .day, value: -1, to: todayStart)
                ?? todayStart.addingTimeInterval(-24 * 60 * 60)
        )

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
        var index = HistorySearchIndex()
        return matches(item, terms: searchTerms(from: searchText), index: &index)
    }

    private static func searchTerms(from searchText: String) -> [PreparedTerm] {
        searchText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map { PreparedTerm(String($0)) }
    }

    private static func matches(
        _ item: ClipboardItem,
        terms: [PreparedTerm],
        index: inout HistorySearchIndex
    ) -> Bool {
        guard !terms.isEmpty else {
            return true
        }
        var cache = LazyItemSearchCache()
        for term in terms {
            if !matchesAnyField(term: term, in: item, cache: &cache, index: &index) {
                return false
            }
        }
        return true
    }

    private static func matchesAnyField(
        term: PreparedTerm,
        in item: ClipboardItem,
        cache: inout LazyItemSearchCache,
        index: inout HistorySearchIndex
    ) -> Bool {
        func field(_ value: String, _ slot: HistorySearchIndex.Field) -> Bool {
            contains(term, in: value, slot: slot, of: item.id, index: &index)
        }

        if field(item.title, .title) {
            return true
        }
        if let customTitle = item.customTitle, field(customTitle, .customTitle) {
            return true
        }
        if let pageTitle = item.linkMetadata?.pageTitle, field(pageTitle, .pageTitle) {
            return true
        }
        if let urlString = item.urlString,
           !isSameString(urlString, item.title),
           field(urlString, .urlString) {
            return true
        }
        if let sourceApp = item.sourceApp {
            if field(sourceApp.name, .sourceAppName) || field(sourceApp.bundleIdentifier, .sourceAppBundleIdentifier) {
                return true
            }
        }
        for (offset, file) in item.files.enumerated() {
            if (!isSameString(file.name, item.title) && field(file.name, .fileName(offset)))
                || field(file.path, .filePath(offset)) {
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
            if let dimensions = cache.imageDimensions, contains(term, in: dimensions) {
                return true
            }
        }

        if item.type == .color, let color = item.color {
            if !isSameString(color.rawValue, item.title), contains(term, in: color.rawValue) {
                return true
            }
            for format in ColorFormat.allCases where term.matchableColorFormats.contains(format) {
                let formatted = cache.formattedColors[format] ?? color.formatted(format)
                cache.formattedColors[format] = formatted
                if contains(term, in: formatted) {
                    return true
                }
            }
        }

        if let plainText = item.plainText, !isSameString(plainText, item.title) {
            if field(plainText, .plainText) {
                return true
            }
        }

        return false
    }

    @inline(__always)
    private static func isSameString(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.count == rhs.utf8.count && lhs == rhs
    }

    private static func contains(
        _ term: PreparedTerm,
        in value: String,
        slot: HistorySearchIndex.Field,
        of itemID: UUID,
        index: inout HistorySearchIndex
    ) -> Bool {
        guard !value.isEmpty else {
            return false
        }
        guard let needle = term.foldedNeedle else {
            return containsUsingFoundation(term, in: value)
        }
        if let cached = index.cachedText(for: slot, of: itemID, matching: value) {
            return contains(term, needle: needle, in: value, folded: cached)
        }
        if let matched = containsInASCII(term, needle: needle, in: value) {
            return matched
        }
        let folded = index.foldedText(for: slot, of: itemID, source: value)
        return contains(term, needle: needle, in: value, folded: folded)
    }

    /// Matches short derived text that is not worth indexing.
    private static func contains(_ term: PreparedTerm, in value: String) -> Bool {
        guard !value.isEmpty else {
            return false
        }
        if let needle = term.foldedNeedle,
           let matched = containsInASCII(term, needle: needle, in: value) {
            return matched
        }
        return containsUsingFoundation(term, in: value)
    }

    private static func contains(
        _ term: PreparedTerm,
        needle: [UInt8],
        in value: String,
        folded: HistorySearchText
    ) -> Bool {
        if folded.isExact {
            return folded.contains(needle)
        }
        if folded.canFastReject, !folded.contains(needle) {
            return false
        }
        return containsUsingFoundation(term, in: value)
    }

    private static func containsUsingFoundation(_ term: PreparedTerm, in value: String) -> Bool {
        value.range(of: term.raw, options: HistorySearchText.compareOptions) != nil
    }

    /// Returns `nil` when `value` is not ASCII or has no contiguous UTF-8 storage.
    private static func containsInASCII(
        _ term: PreparedTerm,
        needle: [UInt8],
        in value: String
    ) -> Bool? {
        let result: Bool?? = value.utf8.withContiguousStorageIfAvailable { haystack -> Bool? in
            var orBits: UInt8 = 0
            for byte in haystack {
                orBits |= byte
            }
            guard orBits < 0x80 else {
                return nil
            }
            let needleCount = needle.count
            let haystackCount = haystack.count
            guard term.isFoldedNeedleASCII, needleCount <= haystackCount else {
                return false
            }
            let firstNeedle = needle[0]
            let lastStart = haystackCount - needleCount
            var start = 0
            while start <= lastStart {
                if lowercasedASCII(haystack[start]) == firstNeedle {
                    var offset = 1
                    while offset < needleCount, lowercasedASCII(haystack[start + offset]) == needle[offset] {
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
        return result ?? nil
    }
}
