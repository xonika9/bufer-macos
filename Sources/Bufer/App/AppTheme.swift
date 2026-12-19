import AppKit
import BuferCore
import SwiftUI

enum AppTheme {
    // MARK: - Surfaces

    static let window = adaptive(
        light: srgb(0.988, 0.988, 0.984),
        dark: srgb(0.125, 0.129, 0.133)
    )
    static let surface = adaptive(
        light: srgb(0.957, 0.961, 0.953),
        dark: srgb(0.180, 0.188, 0.192)
    )
    static let raised = adaptive(
        light: srgb(1.0, 1.0, 1.0),
        dark: srgb(0.238, 0.246, 0.251)
    )

    // MARK: - Text

    static let text = adaptive(
        light: srgb(0.114, 0.129, 0.122),
        dark: srgb(0.941, 0.949, 0.941)
    )
    static let textSoft = adaptive(
        light: srgb(0.384, 0.408, 0.392),
        dark: srgb(0.714, 0.729, 0.718)
    )
    static let textFaint = adaptive(
        light: srgb(0.420, 0.443, 0.427),
        dark: srgb(0.659, 0.675, 0.663)
    )

    // MARK: - Borders and dividers

    static let line = adaptive(
        light: srgb(0.851, 0.867, 0.851),
        dark: srgb(0.282, 0.298, 0.302)
    )
    static let lineStrong = adaptive(
        light: srgb(0.776, 0.796, 0.780),
        dark: srgb(0.384, 0.404, 0.408)
    )
    static let hairline = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.08),
        dark: srgb(1.0, 1.0, 1.0, 0.10)
    )

    // MARK: - Controls and status

    static let accent = adaptive(
        light: srgb(0.157, 0.443, 0.353),
        dark: srgb(0.353, 0.737, 0.592)
    )
    static let accentSoft = adaptive(
        light: srgb(0.898, 0.945, 0.922),
        dark: srgb(0.129, 0.227, 0.184)
    )
    static let accentButtonFill = adaptive(
        light: srgb(0.157, 0.443, 0.353),
        dark: srgb(0.169, 0.478, 0.376)
    )
    static let accentButtonInk = adaptive(
        light: srgb(1.0, 1.0, 1.0),
        dark: srgb(1.0, 1.0, 1.0)
    )
    static let danger = adaptive(
        light: srgb(0.663, 0.247, 0.220),
        dark: srgb(0.949, 0.463, 0.427)
    )
    static let dangerSoft = adaptive(
        light: srgb(0.973, 0.914, 0.906),
        dark: srgb(0.290, 0.157, 0.149)
    )
    static let dangerButtonFill = adaptive(
        light: srgb(0.663, 0.247, 0.220),
        dark: srgb(0.725, 0.243, 0.212)
    )
    static let dangerButtonInk = adaptive(
        light: srgb(1.0, 1.0, 1.0),
        dark: srgb(1.0, 1.0, 1.0)
    )
    static let disabledButtonFill = adaptive(
        light: srgb(0.902, 0.914, 0.902),
        dark: srgb(0.208, 0.220, 0.224)
    )
    static let disabledButtonInk = adaptive(
        light: srgb(0.353, 0.376, 0.361),
        dark: srgb(0.659, 0.675, 0.663)
    )
    static let warning = adaptive(
        light: srgb(0.588, 0.361, 0.035),
        dark: srgb(0.984, 0.725, 0.306)
    )
    static let warningSoft = adaptive(
        light: srgb(0.992, 0.953, 0.855),
        dark: srgb(0.278, 0.216, 0.110)
    )

    static let checkerboardLight = adaptive(
        light: srgb(1.0, 1.0, 1.0),
        dark: srgb(0.180, 0.188, 0.192)
    )
    static let checkerboardDark = adaptive(
        light: srgb(0.851, 0.867, 0.851),
        dark: srgb(0.282, 0.298, 0.302)
    )

    static let hoverTint = text.opacity(0.06)
    static let pressedTint = text.opacity(0.10)

    // MARK: - Clipboard History panel tokens

    static let glassTint = adaptive(
        light: srgb(1.0, 1.0, 1.0, 0.32),
        dark: srgb(1.0, 1.0, 1.0, 0.04)
    )
    static let menuBackdrop = adaptive(
        light: srgb(0.985, 0.988, 0.988, 0.72),
        dark: srgb(0.145, 0.153, 0.161, 0.76)
    )
    static let panelRim = adaptive(
        light: srgb(1.0, 1.0, 1.0, 0.55),
        dark: srgb(1.0, 1.0, 1.0, 0.14)
    )
    static let selectionFill = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.07),
        dark: srgb(1.0, 1.0, 1.0, 0.12)
    )
    static let stripeFill = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.035),
        dark: srgb(1.0, 1.0, 1.0, 0.055)
    )
    static let floatingPillSurface = adaptive(
        light: srgb(1.0, 1.0, 1.0, 0.78),
        dark: srgb(1.0, 1.0, 1.0, 0.14)
    )
    static let floatingPillBorder = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.10),
        dark: srgb(1.0, 1.0, 1.0, 0.16)
    )
    static let appBadge = adaptive(
        light: srgb(0.914, 0.478, 0.078),
        dark: srgb(1.0, 0.600, 0.180)
    )
    static let appBadgeSoft = adaptive(
        light: srgb(0.992, 0.906, 0.792),
        dark: srgb(0.302, 0.188, 0.078)
    )

    // MARK: - Builders

    private static func srgb(
        _ red: CGFloat,
        _ green: CGFloat,
        _ blue: CGFloat,
        _ alpha: CGFloat = 1
    ) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        let dynamic = NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
        return Color(nsColor: dynamic)
    }

    // MARK: - Contrast inspection (WCAG 2.1)

    static func resolvedSRGB(
        _ color: Color,
        in appearance: NSAppearance
    ) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        var resolved = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
            let nsColor = NSColor(color)
            resolved = nsColor.usingColorSpace(.sRGB) ?? nsColor
        }
        return (
            red: Double(resolved.redComponent),
            green: Double(resolved.greenComponent),
            blue: Double(resolved.blueComponent),
            alpha: Double(resolved.alphaComponent)
        )
    }

    static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    static func contrastRatio(
        foreground: Color,
        background: Color,
        in appearance: NSAppearance
    ) -> Double {
        let fg = resolvedSRGB(foreground, in: appearance)
        let bg = resolvedSRGB(background, in: appearance)
        let l1 = relativeLuminance(red: fg.red, green: fg.green, blue: fg.blue)
        let l2 = relativeLuminance(red: bg.red, green: bg.green, blue: bg.blue)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

extension AppearanceMode {
    var nsAppearance: NSAppearance? {
        switch self {
        case .system:
            return nil
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}
