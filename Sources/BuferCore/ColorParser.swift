import Foundation

public struct ColorPayload: Codable, Sendable, Equatable, Hashable {
    /// Normalized RGBA components in the `0...1` range.
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double
    public let rawValue: String

    public init(red: Double, green: Double, blue: Double, alpha: Double, rawValue: String) {
        self.red = ColorParser.clamp(red)
        self.green = ColorParser.clamp(green)
        self.blue = ColorParser.clamp(blue)
        self.alpha = ColorParser.clamp(alpha)
        self.rawValue = rawValue
    }

    public var hexString: String {
        let r = Self.byte(red)
        let g = Self.byte(green)
        let b = Self.byte(blue)
        if alpha >= 1 - 0.0005 {
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        let a = Self.byte(alpha)
        return String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    public var rgbString: String {
        let r = Self.byte(red)
        let g = Self.byte(green)
        let b = Self.byte(blue)
        if alpha >= 1 - 0.0005 {
            return "rgb(\(r), \(g), \(b))"
        }
        return "rgba(\(r), \(g), \(b), \(ColorParser.formatDecimal(alpha, maxFractionDigits: 3)))"
    }

    public var hslString: String {
        let hsl = ColorParser.rgbToHSL(red: red, green: green, blue: blue)
        let h = ColorParser.formatDecimal(hsl.hue, maxFractionDigits: 1)
        let s = ColorParser.formatDecimal(hsl.saturation * 100, maxFractionDigits: 1)
        let l = ColorParser.formatDecimal(hsl.lightness * 100, maxFractionDigits: 1)
        if alpha >= 1 - 0.0005 {
            return "hsl(\(h), \(s)%, \(l)%)"
        }
        return "hsla(\(h), \(s)%, \(l)%, \(ColorParser.formatDecimal(alpha, maxFractionDigits: 3)))"
    }

    private static func byte(_ component: Double) -> Int {
        Int((component * 255).rounded())
    }
}

public enum ColorParser {
    public static func parse(_ raw: String) -> ColorPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        if trimmed.hasPrefix("#") {
            return parseHex(trimmed)
        }

        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("rgb(") || lowered.hasPrefix("rgba(") {
            return parseRGBFunction(trimmed)
        }
        if lowered.hasPrefix("hsl(") || lowered.hasPrefix("hsla(") {
            return parseHSLFunction(trimmed)
        }
        return nil
    }

    // MARK: - Hex

    private static func parseHex(_ raw: String) -> ColorPayload? {
        let digits = String(raw.dropFirst())
        guard digits.allSatisfy(isASCIIHexDigit) else {
            return nil
        }

        let values: [Double]
        switch digits.count {
        case 3, 4:
            values = digits.map { character in
                let nibble = hexNibble(character)
                return Double(nibble * 17) / 255.0
            }
        case 6, 8:
            var bytes: [Double] = []
            var index = digits.startIndex
            while index < digits.endIndex {
                let next = digits.index(index, offsetBy: 2)
                guard let byte = UInt8(digits[index..<next], radix: 16) else {
                    return nil
                }
                bytes.append(Double(byte) / 255.0)
                index = next
            }
            values = bytes
        default:
            return nil
        }

        let alpha = values.count == 4 ? values[3] : 1.0
        return ColorPayload(
            red: values[0],
            green: values[1],
            blue: values[2],
            alpha: alpha,
            rawValue: raw
        )
    }

    private static func isASCIIHexDigit(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else {
            return false
        }
        return (ascii >= 48 && ascii <= 57)
            || (ascii >= 65 && ascii <= 70)
            || (ascii >= 97 && ascii <= 102)
    }

    private static func hexNibble(_ character: Character) -> Int {
        switch character {
        case "0"..."9":
            return Int(character.asciiValue! - 48)
        case "a"..."f":
            return Int(character.asciiValue! - 97 + 10)
        case "A"..."F":
            return Int(character.asciiValue! - 65 + 10)
        default:
            return 0
        }
    }

    // MARK: - Functional syntax

    private static func parseRGBFunction(_ raw: String) -> ColorPayload? {
        let lowered = raw.lowercased()
        let isRGBA = lowered.hasPrefix("rgba(")
        let openLength = isRGBA ? 5 : 4
        guard lowered.hasSuffix(")"),
              lowered.count > openLength + 1 else {
            return nil
        }
        let start = raw.index(raw.startIndex, offsetBy: openLength)
        let inner = raw[start..<raw.index(before: raw.endIndex)]
        let tokens = splitArguments(String(inner))
        let expectedCount = isRGBA ? 4 : 3
        guard tokens.count == expectedCount else {
            return nil
        }

        guard let red = parseRGBChannel(tokens[0]),
              let green = parseRGBChannel(tokens[1]),
              let blue = parseRGBChannel(tokens[2]) else {
            return nil
        }

        let alpha: Double
        if isRGBA {
            guard let parsedAlpha = parseAlpha(tokens[3]) else {
                return nil
            }
            alpha = parsedAlpha
        } else {
            alpha = 1
        }

        return ColorPayload(red: red, green: green, blue: blue, alpha: alpha, rawValue: raw)
    }

    private static func parseHSLFunction(_ raw: String) -> ColorPayload? {
        let lowered = raw.lowercased()
        let isHSLA = lowered.hasPrefix("hsla(")
        let openLength = isHSLA ? 5 : 4
        guard lowered.hasSuffix(")"),
              lowered.count > openLength + 1 else {
            return nil
        }
        let start = raw.index(raw.startIndex, offsetBy: openLength)
        let inner = raw[start..<raw.index(before: raw.endIndex)]
        let tokens = splitArguments(String(inner))
        let expectedCount = isHSLA ? 4 : 3
        guard tokens.count == expectedCount else {
            return nil
        }

        var hueToken = tokens[0].trimmingCharacters(in: .whitespaces).lowercased()
        if hueToken.hasSuffix("deg") {
            hueToken = String(hueToken.dropLast(3))
        }
        guard let rawHue = Double(hueToken), rawHue.isFinite else {
            return nil
        }
        guard let saturation = parsePercentage(tokens[1]),
              let lightness = parsePercentage(tokens[2]) else {
            return nil
        }
        let alpha: Double
        if isHSLA {
            guard let parsedAlpha = parseAlpha(tokens[3]) else {
                return nil
            }
            alpha = parsedAlpha
        } else {
            alpha = 1
        }

        let normalizedHue = ((rawHue.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
        let rgb = hslToRGB(hue: normalizedHue, saturation: saturation, lightness: lightness)
        return ColorPayload(
            red: rgb.red,
            green: rgb.green,
            blue: rgb.blue,
            alpha: alpha,
            rawValue: raw
        )
    }

    private static func splitArguments(_ inner: String) -> [String] {
        if inner.contains(",") {
            return inner.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return inner.split(whereSeparator: { $0.isWhitespace })
            .map { String($0) }
    }

    private static func parseRGBChannel(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("%") {
            guard let value = Double(trimmed.dropLast()), value.isFinite, (0...100).contains(value) else {
                return nil
            }
            return value / 100
        }
        guard let value = Double(trimmed), value.isFinite, (0...255).contains(value) else {
            return nil
        }
        return value / 255
    }

    private static func parsePercentage(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("%"),
              let value = Double(trimmed.dropLast()),
              value.isFinite,
              (0...100).contains(value) else {
            return nil
        }
        return value / 100
    }

    private static func parseAlpha(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("%") {
            guard let value = Double(trimmed.dropLast()), value.isFinite, (0...100).contains(value) else {
                return nil
            }
            return value / 100
        }
        guard let value = Double(trimmed), value.isFinite, (0...1).contains(value) else {
            return nil
        }
        return value
    }

    // MARK: - Conversions & formatting

    static func clamp(_ value: Double) -> Double {
        guard value.isFinite else {
            return 0
        }
        return min(1, max(0, value))
    }

    static func hslToRGB(hue: Double, saturation: Double, lightness: Double) -> (red: Double, green: Double, blue: Double) {
        let c = (1 - abs(2 * lightness - 1)) * saturation
        let hPrime = hue / 60
        let x = c * (1 - abs(hPrime.truncatingRemainder(dividingBy: 2) - 1))
        let m = lightness - c / 2

        let (r1, g1, b1): (Double, Double, Double)
        switch hPrime {
        case 0..<1:
            (r1, g1, b1) = (c, x, 0)
        case 1..<2:
            (r1, g1, b1) = (x, c, 0)
        case 2..<3:
            (r1, g1, b1) = (0, c, x)
        case 3..<4:
            (r1, g1, b1) = (0, x, c)
        case 4..<5:
            (r1, g1, b1) = (x, 0, c)
        default:
            (r1, g1, b1) = (c, 0, x)
        }

        return (r1 + m, g1 + m, b1 + m)
    }

    static func rgbToHSL(red: Double, green: Double, blue: Double) -> (hue: Double, saturation: Double, lightness: Double) {
        let maxComponent = max(red, green, blue)
        let minComponent = min(red, green, blue)
        let delta = maxComponent - minComponent
        let lightness = (maxComponent + minComponent) / 2

        guard delta > 0.0000001 else {
            return (0, 0, lightness)
        }

        let saturation = delta / (1 - abs(2 * lightness - 1))
        let hue: Double
        if maxComponent == red {
            hue = 60 * (((green - blue) / delta).truncatingRemainder(dividingBy: 6))
        } else if maxComponent == green {
            hue = 60 * (((blue - red) / delta) + 2)
        } else {
            hue = 60 * (((red - green) / delta) + 4)
        }
        let normalizedHue = hue < 0 ? hue + 360 : hue
        return (normalizedHue, saturation, lightness)
    }

    static func formatDecimal(_ value: Double, maxFractionDigits: Int) -> String {
        let rounded: Double
        let factor = pow(10.0, Double(maxFractionDigits))
        rounded = (value * factor).rounded() / factor
        var text = String(
            format: "%.\(maxFractionDigits)f",
            locale: Locale(identifier: "en_US_POSIX"),
            rounded
        )
        if text.contains(".") {
            while text.hasSuffix("0") {
                text.removeLast()
            }
            if text.hasSuffix(".") {
                text.removeLast()
            }
        }
        if text == "-0" {
            return "0"
        }
        return text
    }
}
