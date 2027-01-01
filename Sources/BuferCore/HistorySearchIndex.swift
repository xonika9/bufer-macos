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
    let isExact: Bool
    /// `true` when a missing byte match in `utf8` guarantees `String.range(of:options:)` is `nil`
    /// for any query whose precomposed scalars satisfy `foldsToSingleScalar(_:)`.
    /// When `isExact` is `false` and `canFastReject` is `true`, a byte match still verifies through
    /// Foundation so grapheme boundaries and expanded letters such as `ß` or `ﬁ` never false-positive.
    let canFastReject: Bool

    init(folding source: String) {
        utf8 = Array(source.folding(options: Self.compareOptions, locale: nil).utf8)
        var exact = true
        var fastReject = true
        for scalar in source.unicodeScalars {
            if !Self.foldsToSingleScalar(scalar) {
                exact = false
                if !Self.canFastRejectNonExactScalar(scalar) {
                    fastReject = false
                    break
                }
            }
        }
        isExact = exact
        canFastReject = fastReject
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

    /// Latin, Greek, and Cyrillic scalars that stand for one character, fold to one scalar, and
    /// strip following combining marks and variation selectors identically in `String.folding` and
    /// `String.range(of:options:)`.
    static func foldsToSingleScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xAD, 0xDF, 0x149, 0x23A, 0x23E, 0x483...0x489:
            return false
        case 0..<0x250, 0x370..<0x510:
            return true
        default:
            return false
        }
    }

    /// Non-exact scalars that never cause `String.folding` to miss a Foundation `range(of:options:)`
    /// match for a `foldsToSingleScalar` query.
    ///
    /// Keeps Cyrillic Extended-C (`U+1C80...U+1C8F`, where Foundation matches historic variants like
    /// `ᲀ` to `в` while `String.folding` leaves them unfolded), soft hyphen (`U+00AD`), zero-width/
    /// bidi/BOM format controls, `U+034F` (CGJ), and unfamiliar blocks on the direct Foundation path.
    static func canFastRejectNonExactScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xDF, 0x149:
            return true
        case 0x300...0x34E, 0x350...0x36F:
            return true
        case 0x1E00...0x1FFF:
            return true
        case 0x2000...0x200A, 0x200D, 0x2010...0x2029, 0x202F...0x205F:
            return true
        case 0x2070...0x2BFF:
            return true
        case 0x2E00...0x2E7F:
            return true
        case 0x3000...0x30FF, 0x4E00...0x9FFF, 0xAC00...0xD7AF:
            return true
        case 0xFB00...0xFB06:
            return true
        case 0xFE0E, 0xFE0F:
            return true
        case 0xFF00...0xFF9F, 0xFFA1...0xFFEF:
            return true
        case 0x1F000...0x1FAFF:
            return true
        default:
            return false
        }
    }
}
