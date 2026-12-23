import Darwin
import Foundation

/// Case- and diacritic-folded UTF-8 text of the non-ASCII fields that history search has visited.
///
/// Folding once and scanning bytes afterwards keeps typing responsive on large Cyrillic or accented
/// histories. Every cached field remembers the string it was folded from, so an edited, renamed, or
/// re-fetched field is folded again on its next lookup without explicit invalidation.
public struct HistorySearchIndex: Sendable {
    enum Field: Hashable, Sendable {
        case title
        case customTitle
        case pageTitle
        case urlString
        case sourceAppName
        case sourceAppBundleIdentifier
        case fileName(Int)
        case filePath(Int)
        case plainText
    }

    private struct Entry: Sendable {
        let source: String
        let folded: HistorySearchText
    }

    private var entries: [UUID: [Field: Entry]] = [:]

    public init() {}

    var itemCount: Int {
        entries.count
    }

    /// Drops the folded text of items that left the history.
    public mutating func prune(keeping validIDs: Set<UUID>) {
        guard !entries.isEmpty else {
            return
        }
        entries = entries.filter { validIDs.contains($0.key) }
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    func cachedText(for field: Field, of itemID: UUID, matching source: String) -> HistorySearchText? {
        guard let entry = entries[itemID]?[field], entry.source == source else {
            return nil
        }
        return entry.folded
    }

    mutating func foldedText(for field: Field, of itemID: UUID, source: String) -> HistorySearchText {
        let folded = HistorySearchText(folding: source)
        entries[itemID, default: [:]][field] = Entry(source: source, folded: folded)
        return folded
    }
}

struct HistorySearchText: Sendable {
    static let compareOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    let utf8: [UInt8]
    /// `true` when a byte match in `utf8` is always a match for `String.range(of:options:)`.
    /// Otherwise a byte match may split a grapheme cluster or an expanded letter such as `ß`,
    /// and only its absence is conclusive.
    let isExact: Bool

    init(folding source: String) {
        utf8 = Array(source.folding(options: Self.compareOptions, locale: nil).utf8)
        isExact = source.unicodeScalars.allSatisfy(Self.foldsToSingleScalar)
    }

    func contains(_ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= utf8.count else {
            return false
        }
        return utf8.withUnsafeBytes { haystack in
            needle.withUnsafeBytes { pattern in
                memmem(haystack.baseAddress!, haystack.count, pattern.baseAddress!, pattern.count) != nil
            }
        }
    }

    /// Latin, Greek, and Cyrillic scalars that stand for one character and fold to one scalar.
    static func foldsToSingleScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xAD, 0xDF, 0x149, 0x483...0x489:
            return false
        case 0..<0x250, 0x370..<0x530:
            return true
        default:
            return false
        }
    }
}
