import AppKit
import BuferCore
import SwiftUI

/// Tokens of the floating glass panel. The shared palette lives in `FamilyTheme.swift`.
extension AppTheme {
    // MARK: - Clipboard History panel tokens

    static let glassTint = adaptive(light: srgb(0xFFFFFF, 0.32), dark: srgb(0xFFFFFF, 0.04))
    static let menuBackdrop = adaptive(light: srgb(0xFBFCFC, 0.72), dark: srgb(0x252729, 0.76))
    static let panelRim = adaptive(light: srgb(0xFFFFFF, 0.55), dark: srgb(0xFFFFFF, 0.14))
    static let selectionFill = adaptive(light: srgb(0x000000, 0.07), dark: srgb(0xFFFFFF, 0.12))
    static let stripeFill = adaptive(light: srgb(0x000000, 0.035), dark: srgb(0xFFFFFF, 0.055))
    static let floatingPillBorder = adaptive(
        light: srgb(0x000000, 0.10),
        dark: srgb(0xFFFFFF, 0.16),
        highContrastLight: srgb(0x000000, 0.40),
        highContrastDark: srgb(0xFFFFFF, 0.45)
    )
    static let appBadge = adaptive(light: srgb(0xE97A14), dark: srgb(0xFF992E))

    static let checkerboardLight = adaptive(light: srgb(0xFFFFFF), dark: srgb(0x2E3031))
    static let checkerboardDark = adaptive(light: srgb(0xD9DDD9), dark: srgb(0x484C4D))
}

/// Radii of the floating panel and its overlays. Shared control radii live in `AppRadius`.
extension AppRadius {
    static let thumbnail: CGFloat = 4
    static let preview: CGFloat = 12
    static let modal: CGFloat = 16
    static let menu: CGFloat = 18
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
