import Foundation

public enum ColorFormat: String, CaseIterable, Sendable {
    case hex
    case rgb
    case hsl
    case oklch

    public var label: String {
        rawValue.uppercased()
    }
}

public struct ColorPayload: Codable, Sendable, Equatable, Hashable {
    /// Normalized RGBA components in the `0...1` range.
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double
    public let rawValue: String

    private enum CodingKeys: String, CodingKey {
        case red
        case green
        case blue
        case alpha
        case rawValue
    }

    public init(red: Double, green: Double, blue: Double, alpha: Double, rawValue: String) {
        self.red = ColorParser.clamp(red)
        self.green = ColorParser.clamp(green)
        self.blue = ColorParser.clamp(blue)
        self.alpha = ColorParser.clamp(alpha)
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let red = try container.decode(Double.self, forKey: .red)
        let green = try container.decode(Double.self, forKey: .green)
        let blue = try container.decode(Double.self, forKey: .blue)
        let alpha = try container.decode(Double.self, forKey: .alpha)
        let rawValue = try container.decode(String.self, forKey: .rawValue)
        self.init(red: red, green: green, blue: blue, alpha: alpha, rawValue: rawValue)
    }

    public func formatted(_ format: ColorFormat) -> String {
        switch format {
        case .hex:
            return hexString
        case .rgb:
            return rgbString
        case .hsl:
            return hslString
        case .oklch:
            return oklchString
        }
    }

    public var hexString: String {
        let r = Self.byte(red)
        let g = Self.byte(green)
        let b = Self.byte(blue)
        if isOpaque {
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        let a = Self.byte(alpha)
        return String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    public var rgbString: String {
        let r = Self.byte(red)
        let g = Self.byte(green)
        let b = Self.byte(blue)
        if isOpaque {
            return "rgb(\(r), \(g), \(b))"
        }
        return "rgba(\(r), \(g), \(b), \(ColorParser.formatDecimal(alpha, maxFractionDigits: 3)))"
    }

    public var hslString: String {
        let hsl = ColorParser.rgbToHSL(red: red, green: green, blue: blue)
        let h = ColorParser.formatHue(hsl.hue, maxFractionDigits: 1)
        let s = ColorParser.formatDecimal(hsl.saturation * 100, maxFractionDigits: 1)
        let l = ColorParser.formatDecimal(hsl.lightness * 100, maxFractionDigits: 1)
        if isOpaque {
            return "hsl(\(h), \(s)%, \(l)%)"
        }
        return "hsla(\(h), \(s)%, \(l)%, \(ColorParser.formatDecimal(alpha, maxFractionDigits: 3)))"
    }

    public var oklchString: String {
        let oklch = ColorParser.rgbToOKLCH(red: red, green: green, blue: blue)
        let l = ColorParser.formatDecimal(oklch.lightness * 100, maxFractionDigits: 1)
        let c = ColorParser.formatDecimal(oklch.chroma, maxFractionDigits: 3)
        let h = ColorParser.formatHue(oklch.hue, maxFractionDigits: 1)
        if isOpaque {
            return "oklch(\(l)% \(c) \(h))"
        }
        return "oklch(\(l)% \(c) \(h) / \(ColorParser.formatDecimal(alpha, maxFractionDigits: 3)))"
    }

    private var isOpaque: Bool {
        alpha >= 1 - 0.0005
    }

    private static func byte(_ component: Double) -> Int {
        Int((component * 255).rounded())
    }
}

public enum ColorParser {
    public static func parse(_ raw: String) -> ColorPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 128,
              !trimmed.contains(where: \.isNewline) else {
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
        if lowered.hasPrefix("oklch(") {
            return parseOKLCHFunction(trimmed)
        }
        return nil
    }

    // MARK: - Hex

    private static func parseHex(_ raw: String) -> ColorPayload? {
        let digits = String(raw.dropFirst())
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return nil
        }

        let values: [Double]
        switch digits.count {
        case 3, 4:
            values = digits.compactMap(\.hexDigitValue).map { Double($0 * 17) / 255.0 }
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

    // MARK: - Functional syntax

    private static func parseRGBFunction(_ raw: String) -> ColorPayload? {
        let isRGBA = raw.lowercased().hasPrefix("rgba(")
        guard let parsed = parseColorFunctionArguments(
            raw,
            prefix: isRGBA ? "rgba(" : "rgb(",
            requiresAlphaWithoutSlash: isRGBA
        ) else {
            return nil
        }

        guard let red = parseRGBChannel(parsed.channels[0]),
              let green = parseRGBChannel(parsed.channels[1]),
              let blue = parseRGBChannel(parsed.channels[2]) else {
            return nil
        }

        return ColorPayload(red: red, green: green, blue: blue, alpha: parsed.alpha, rawValue: raw)
    }

    private static func parseHSLFunction(_ raw: String) -> ColorPayload? {
        let isHSLA = raw.lowercased().hasPrefix("hsla(")
        guard let parsed = parseColorFunctionArguments(
            raw,
            prefix: isHSLA ? "hsla(" : "hsl(",
            requiresAlphaWithoutSlash: isHSLA
        ) else {
            return nil
        }

        guard let normalizedHue = parseAngleDegrees(parsed.channels[0]),
              let saturation = parsePercentage(parsed.channels[1]),
              let lightness = parsePercentage(parsed.channels[2]) else {
            return nil
        }

        let rgb = hslToRGB(hue: normalizedHue, saturation: saturation, lightness: lightness)
        return ColorPayload(
            red: rgb.red,
            green: rgb.green,
            blue: rgb.blue,
            alpha: parsed.alpha,
            rawValue: raw
        )
    }

    private static func parseOKLCHFunction(_ raw: String) -> ColorPayload? {
        guard !raw.contains(","),
              let parsed = parseColorFunctionArguments(
                raw,
                prefix: "oklch(",
                requiresAlphaWithoutSlash: false
              ) else {
            return nil
        }

        guard let lightness = parseUnitValue(parsed.channels[0]),
              let chroma = parseOKLCHChroma(parsed.channels[1]),
              let hue = parseAngleDegrees(parsed.channels[2]) else {
            return nil
        }

        let rgb = oklchToRGB(lightness: lightness, chroma: chroma, hue: hue)
        return ColorPayload(
            red: rgb.red,
            green: rgb.green,
            blue: rgb.blue,
            alpha: parsed.alpha,
            rawValue: raw
        )
    }

    private static func parseOKLCHChroma(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("%") {
            guard let fraction = parsePercentage(trimmed) else {
                return nil
            }
            return fraction * 0.4
        }
        guard let value = parseCSSNumber(trimmed), value >= 0, value <= 0.5 else {
            return nil
        }
        return value
    }

    private static func parseAngleDegrees(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces).lowercased()
        if trimmed == "none" {
            return 0
        }
        let rawDegrees: Double?
        if trimmed.hasSuffix("deg") {
            rawDegrees = parseCSSNumber(trimmed.dropLast(3))
        } else if trimmed.hasSuffix("grad") {
            rawDegrees = parseCSSNumber(trimmed.dropLast(4)).map { $0 * 0.9 }
        } else if trimmed.hasSuffix("rad") {
            rawDegrees = parseCSSNumber(trimmed.dropLast(3)).map { $0 * 180.0 / .pi }
        } else if trimmed.hasSuffix("turn") {
            rawDegrees = parseCSSNumber(trimmed.dropLast(4)).map { $0 * 360.0 }
        } else {
            rawDegrees = parseCSSNumber(trimmed)
        }
        guard let degrees = rawDegrees, degrees.isFinite else {
            return nil
        }
        return ((degrees.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
    }

    private static func parseColorFunctionArguments(
        _ raw: String,
        prefix: String,
        requiresAlphaWithoutSlash: Bool
    ) -> (channels: [String], alpha: Double)? {
        let openLength = prefix.count
        guard raw.hasSuffix(")"), raw.count > openLength + 1 else {
            return nil
        }
        let start = raw.index(raw.startIndex, offsetBy: openLength)
        let inner = String(raw[start..<raw.index(before: raw.endIndex)])

        if let slashIndex = inner.firstIndex(of: "/") {
            let colorPart = String(inner[..<slashIndex])
            let alphaPart = String(inner[inner.index(after: slashIndex)...])
            guard !alphaPart.contains("/"),
                  !colorPart.contains(","),
                  !alphaPart.contains(","),
                  let parsedAlpha = parseUnitValue(alphaPart) else {
                return nil
            }
            let channels = colorPart.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard channels.count == 3 else {
                return nil
            }
            return (channels, parsedAlpha)
        }

        let tokens = splitArguments(inner)
        if requiresAlphaWithoutSlash {
            guard tokens.count == 4, let parsedAlpha = parseUnitValue(tokens[3]) else {
                return nil
            }
            return (Array(tokens[0..<3]), parsedAlpha)
        }
        guard tokens.count == 3 else {
            return nil
        }
        return (tokens, 1)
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
            return parsePercentage(trimmed)
        }
        guard let value = parseCSSNumber(trimmed), (0...255).contains(value) else {
            return nil
        }
        return value / 255
    }

    private static func parsePercentage(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("%"),
              let value = parseCSSNumber(trimmed.dropLast()),
              (0...100).contains(value) else {
            return nil
        }
        return value / 100
    }

    private static func parseUnitValue(_ token: String) -> Double? {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("%") {
            return parsePercentage(trimmed)
        }
        guard let value = parseCSSNumber(trimmed), (0...1).contains(value) else {
            return nil
        }
        return value
    }

    /// Strict CSS decimal `<number>` parser (rejects `0x` hex/hex-float, `nan`, `inf`, and `_`).
    private static func parseCSSNumber<S: StringProtocol>(_ token: S) -> Double? {
        let utf8 = token.utf8
        guard !utf8.isEmpty else {
            return nil
        }

        let end = utf8.endIndex
        var index = utf8.startIndex
        if utf8[index] == UInt8(ascii: "+") || utf8[index] == UInt8(ascii: "-") {
            index = utf8.index(after: index)
        }

        let integerStart = index
        while index < end, isASCIIDigit(utf8[index]) {
            index = utf8.index(after: index)
        }
        let hasIntegerDigits = index > integerStart

        var hasFractionDigits = false
        if index < end, utf8[index] == UInt8(ascii: ".") {
            index = utf8.index(after: index)
            let fractionStart = index
            while index < end, isASCIIDigit(utf8[index]) {
                index = utf8.index(after: index)
            }
            guard index > fractionStart else {
                return nil
            }
            hasFractionDigits = true
        }

        guard hasIntegerDigits || hasFractionDigits else {
            return nil
        }

        if index < end, utf8[index] == UInt8(ascii: "e") || utf8[index] == UInt8(ascii: "E") {
            index = utf8.index(after: index)
            if index < end, utf8[index] == UInt8(ascii: "+") || utf8[index] == UInt8(ascii: "-") {
                index = utf8.index(after: index)
            }
            let exponentStart = index
            while index < end, isASCIIDigit(utf8[index]) {
                index = utf8.index(after: index)
            }
            guard index > exponentStart else {
                return nil
            }
        }

        guard index == end, let value = Double(token), value.isFinite else {
            return nil
        }
        return value
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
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
        let r = clamp(red)
        let g = clamp(green)
        let b = clamp(blue)
        let maxComponent = max(r, g, b)
        let minComponent = min(r, g, b)
        let delta = maxComponent - minComponent
        let lightness = clamp((maxComponent + minComponent) / 2)

        guard delta > 0.0000001 else {
            return (0, 0, lightness)
        }

        let denominator = 1 - abs(2 * lightness - 1)
        let saturation = denominator > 0 ? clamp(delta / denominator) : 0
        let hue: Double
        if maxComponent == r {
            hue = 60 * (((g - b) / delta).truncatingRemainder(dividingBy: 6))
        } else if maxComponent == g {
            hue = 60 * (((b - r) / delta) + 2)
        } else {
            hue = 60 * (((r - g) / delta) + 4)
        }
        let wrappedHue = hue < 0 ? hue + 360 : hue
        let normalizedHue = wrappedHue >= 360 ? 0 : wrappedHue
        return (normalizedHue, saturation, lightness)
    }

    static func rgbToOKLCH(
        red: Double,
        green: Double,
        blue: Double
    ) -> (lightness: Double, chroma: Double, hue: Double) {
        let r = srgbToLinear(clamp(red))
        let g = srgbToLinear(clamp(green))
        let b = srgbToLinear(clamp(blue))

        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let lRoot = cbrt(l)
        let mRoot = cbrt(m)
        let sRoot = cbrt(s)

        let lightness = clamp(0.2104542553 * lRoot + 0.7936177850 * mRoot - 0.0040720468 * sRoot)
        let a = 1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot
        let bComponent = 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot

        let chroma = hypot(a, bComponent)
        guard chroma >= 0.0001 else {
            return (lightness, 0, 0)
        }
        let degrees = atan2(bComponent, a) * 180.0 / .pi
        let wrappedHue = degrees < 0 ? degrees + 360.0 : degrees
        let normalizedHue = wrappedHue >= 360.0 ? 0.0 : wrappedHue
        return (lightness, chroma, normalizedHue)
    }

    static func oklchToRGB(
        lightness: Double,
        chroma: Double,
        hue: Double
    ) -> (red: Double, green: Double, blue: Double) {
        let radians = hue * .pi / 180.0
        let a = chroma * cos(radians)
        let bComponent = chroma * sin(radians)

        let lRoot = lightness + 0.3963377774 * a + 0.2158037573 * bComponent
        let mRoot = lightness - 0.1055613458 * a - 0.0638541728 * bComponent
        let sRoot = lightness - 0.0894841775 * a - 1.2914855480 * bComponent

        let l = lRoot * lRoot * lRoot
        let m = mRoot * mRoot * mRoot
        let s = sRoot * sRoot * sRoot

        let linearR = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let linearG = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let linearB = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        return (
            linearToSRGB(linearR),
            linearToSRGB(linearG),
            linearToSRGB(linearB)
        )
    }

    private static func srgbToLinear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func linearToSRGB(_ value: Double) -> Double {
        let clamped = clamp(value)
        return clamped <= 0.0031308
            ? 12.92 * clamped
            : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
    }

    static func formatHue(_ value: Double, maxFractionDigits: Int) -> String {
        guard value.isFinite else {
            return "0"
        }
        let wrapped = ((value.truncatingRemainder(dividingBy: 360.0)) + 360.0)
            .truncatingRemainder(dividingBy: 360.0)
        let text = formatDecimal(wrapped, maxFractionDigits: maxFractionDigits)
        return text == "360" ? "0" : text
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
