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
        let body = lowered.dropFirst()
        let isHex = body.hasPrefix("x")
        let digits = isHex ? body.dropFirst() : body
        guard !digits.isEmpty else {
            return nil
        }
        let hasValidDigits = isHex
            ? digits.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
            : digits.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        guard hasValidDigits,
              let codePoint = UInt32(digits, radix: isHex ? 16 : 10),
              codePoint > 0,
              let scalar = Unicode.Scalar(codePoint) else {
            return nil
        }
        return String(scalar)
    }
}
