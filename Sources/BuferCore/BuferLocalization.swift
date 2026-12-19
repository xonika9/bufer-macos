import Foundation

public enum BuferLocalization {
    /// Resolves a localized string from an explicitly supplied bundle.
    /// The app owns `ru.lproj` / `en.lproj` resources; `Bundle.module` is intentionally never used.
    public static func localized(
        _ key: String,
        bundle: Bundle,
        value: String? = nil,
        comment: String = ""
    ) -> String {
        _ = comment
        return bundle.localizedString(forKey: key, value: value ?? key, table: nil)
    }
}
