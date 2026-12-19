import AppKit
import BuferCore
import Foundation

func appLocalized(_ key: String, fallback: String) -> String {
    BuferLocalization.localized(key, bundle: .main, value: fallback)
}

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
