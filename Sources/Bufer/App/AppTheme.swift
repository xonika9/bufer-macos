import AppKit
import BuferCore
import SwiftUI

/// Adaptive semantic palette shared by the Settings popover and the floating
/// Clipboard History panel. Every token is a dynamic `NSColor` so it resolves
/// cleanly in both Light (`.aqua`) and Dark (`.darkAqua`) appearances.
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
        dark: srgb(0.565, 0.580, 0.569)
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
    static let danger = adaptive(
        light: srgb(0.663, 0.247, 0.220),
        dark: srgb(0.949, 0.463, 0.427)
    )
    static let dangerSoft = adaptive(
        light: srgb(0.973, 0.914, 0.906),
        dark: srgb(0.290, 0.157, 0.149)
    )
    static let warning = adaptive(
        light: srgb(0.639, 0.396, 0.051),
        dark: srgb(0.984, 0.725, 0.306)
    )
    static let warningSoft = adaptive(
        light: srgb(0.992, 0.953, 0.855),
        dark: srgb(0.278, 0.216, 0.110)
    )

    static let hoverTint = text.opacity(0.06)
    static let pressedTint = text.opacity(0.10)

    // MARK: - Clipboard History panel tokens

    /// Subtle wash layered over native HUD glass material.
    static let glassTint = adaptive(
        light: srgb(1.0, 1.0, 1.0, 0.32),
        dark: srgb(1.0, 1.0, 1.0, 0.04)
    )
    /// Soft opaque-leaning wash backing floating menus so text stays crisp over dark previews.
    static let menuBackdrop = adaptive(
        light: srgb(0.985, 0.988, 0.988, 0.72),
        dark: srgb(0.145, 0.153, 0.161, 0.76)
    )
    /// Crisp inner specular highlight along the floating panel perimeter.
    static let panelRim = adaptive(
        light: srgb(1.0, 1.0, 1.0, 0.55),
        dark: srgb(1.0, 1.0, 1.0, 0.14)
    )
    /// Neutral rounded selection pill for the history list.
    static let selectionFill = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.07),
        dark: srgb(1.0, 1.0, 1.0, 0.12)
    )
    /// Alternating stripe fill for the `Information` metadata table.
    static let stripeFill = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.035),
        dark: srgb(1.0, 1.0, 1.0, 0.055)
    )
    /// Surface of the floating bottom pill controls.
    static let floatingPillSurface = adaptive(
        light: srgb(1.0, 1.0, 1.0, 0.78),
        dark: srgb(1.0, 1.0, 1.0, 0.14)
    )
    /// Hairline border around floating pill controls.
    static let floatingPillBorder = adaptive(
        light: srgb(0.0, 0.0, 0.0, 0.10),
        dark: srgb(1.0, 1.0, 1.0, 0.16)
    )
    /// Warm amber/orange accent used for the app clipboard badge.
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
}

extension AppearanceMode {
    /// `nil` follows the system appearance; otherwise forces Light or Dark.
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

    /// SwiftUI override mirroring `nsAppearance`.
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
