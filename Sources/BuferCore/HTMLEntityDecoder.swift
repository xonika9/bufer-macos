public enum HTMLEntityDecoder {
    private static let namedEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "mdash": "—",
        "ndash": "–",
        "hellip": "…",
        "laquo": "«",
        "raquo": "»",
        "copy": "©",
        "reg": "®",
        "trade": "™",
        "lsquo": "‘",
        "rsquo": "’",
        "ldquo": "“",
        "rdquo": "”",
        "bull": "•",
        "middot": "·",
        "times": "×"
    ]

    /// Resolves the text between `&` and `;`, ignoring case. Returns `nil` for unknown names,
    /// NUL, surrogates, and code points outside Unicode, so callers keep the original text.
    public static func resolve(_ entity: String) -> String? {
        let lowered = entity.lowercased()
        guard lowered.hasPrefix("#") else {
            return namedEntities[lowered]
        }
        let digits = lowered.dropFirst()
        let codePoint = digits.hasPrefix("x")
            ? UInt32(digits.dropFirst(), radix: 16)
            : UInt32(digits, radix: 10)
        guard let codePoint, codePoint > 0, let scalar = Unicode.Scalar(codePoint) else {
            return nil
        }
        return String(scalar)
    }
}
