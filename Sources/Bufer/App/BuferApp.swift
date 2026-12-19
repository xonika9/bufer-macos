import AppKit
import BuferCore
import Foundation

func appLocalized(_ key: String, fallback: String) -> String {
    BuferLocalization.localized(key, bundle: .main, value: fallback)
}

/// Minimal placeholder delegate so U2 builds and runs as a menu-bar accessory.
/// The full status-item delegate replaces this in a later unit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {}

@MainActor
enum BuferApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        _ = application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
