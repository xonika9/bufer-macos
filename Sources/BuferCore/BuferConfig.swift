import Foundation

public enum AppearanceMode: String, Codable, CaseIterable, Sendable, Equatable {
    case system
    case light
    case dark
}

public enum HistoryLimitOption: Int, Codable, CaseIterable, Sendable, Equatable {
    case items100 = 100
    case items200 = 200
    case items500 = 500
    case items1000 = 1000

    public static let defaultValue: HistoryLimitOption = .items500
}

public enum RetentionPeriodOption: String, Codable, CaseIterable, Sendable, Equatable {
    case sevenDays
    case thirtyDays
    case ninetyDays
    case forever

    public static let defaultValue: RetentionPeriodOption = .thirtyDays

    /// Maximum age for unpinned items, or `nil` when history never expires by age.
    public var maxAge: TimeInterval? {
        switch self {
        case .sevenDays:
            return 7 * 24 * 60 * 60
        case .thirtyDays:
            return 30 * 24 * 60 * 60
        case .ninetyDays:
            return 90 * 24 * 60 * 60
        case .forever:
            return nil
        }
    }
}

public struct PanelOrigin: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isFinite: Bool {
        x.isFinite && y.isFinite
    }
}

public struct ExcludedApp: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var bundleIdentifier: String
    public var displayName: String

    public var id: String {
        bundleIdentifier.lowercased()
    }

    public init(bundleIdentifier: String, displayName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
    }
}

public struct BuferConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public static let defaultExcludedApps: [ExcludedApp] = [
        ExcludedApp(bundleIdentifier: "com.apple.Passwords", displayName: "Passwords"),
        ExcludedApp(bundleIdentifier: "com.apple.keychainaccess", displayName: "Keychain Access"),
        ExcludedApp(bundleIdentifier: "com.1password.1password", displayName: "1Password"),
        ExcludedApp(bundleIdentifier: "com.agilebits.onepassword7", displayName: "1Password 7"),
        ExcludedApp(bundleIdentifier: "com.bitwarden.desktop", displayName: "Bitwarden"),
        ExcludedApp(bundleIdentifier: "org.keepassxc.keepassxc", displayName: "KeePassXC"),
        ExcludedApp(bundleIdentifier: "me.proton.pass.electron", displayName: "Proton Pass"),
        ExcludedApp(bundleIdentifier: "in.sinew.Enpass-Desktop", displayName: "Enpass"),
        ExcludedApp(bundleIdentifier: "com.dashlane.Dashlane", displayName: "Dashlane"),
        ExcludedApp(bundleIdentifier: "com.lastpass.LastPass", displayName: "LastPass")
    ]

    public var schemaVersion: Int
    public var isTrackingPaused: Bool
    public var hotkey: HotkeyDescriptor
    public var historyLimit: HistoryLimitOption
    public var retentionPeriod: RetentionPeriodOption
    public var excludedApps: [ExcludedApp]
    public var appearanceMode: AppearanceMode
    public var panelOrigin: PanelOrigin?
    public var fetchLinkPreviews: Bool

    public static let `default` = BuferConfig()

    public init(
        schemaVersion: Int = BuferConfig.currentSchemaVersion,
        isTrackingPaused: Bool = false,
        hotkey: HotkeyDescriptor = .default,
        historyLimit: HistoryLimitOption = .defaultValue,
        retentionPeriod: RetentionPeriodOption = .defaultValue,
        excludedApps: [ExcludedApp] = BuferConfig.defaultExcludedApps,
        appearanceMode: AppearanceMode = .system,
        panelOrigin: PanelOrigin? = nil,
        fetchLinkPreviews: Bool = true
    ) {
        self.schemaVersion = schemaVersion
        self.isTrackingPaused = isTrackingPaused
        self.hotkey = hotkey
        self.historyLimit = historyLimit
        self.retentionPeriod = retentionPeriod
        self.excludedApps = excludedApps
        self.appearanceMode = appearanceMode
        self.panelOrigin = panelOrigin
        self.fetchLinkPreviews = fetchLinkPreviews
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case isTrackingPaused
        case hotkey
        case historyLimit
        case retentionPeriod
        case excludedApps
        case appearanceMode
        case panelOrigin
        case fetchLinkPreviews
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSchemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        guard decodedSchemaVersion >= 1, decodedSchemaVersion <= Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "Unsupported config schema version"
            )
        }
        self.schemaVersion = decodedSchemaVersion
        self.isTrackingPaused = try container.decodeIfPresent(Bool.self, forKey: .isTrackingPaused) ?? false
        self.hotkey = try container.decodeIfPresent(HotkeyDescriptor.self, forKey: .hotkey) ?? .default
        self.historyLimit = try container.decodeIfPresent(HistoryLimitOption.self, forKey: .historyLimit) ?? .defaultValue
        self.retentionPeriod = try container.decodeIfPresent(RetentionPeriodOption.self, forKey: .retentionPeriod) ?? .defaultValue
        let decodedExcludedApps = try container.decodeIfPresent([ExcludedApp].self, forKey: .excludedApps)
        self.excludedApps = Self.normalizedExcludedApps(decodedExcludedApps ?? Self.defaultExcludedApps)
        self.appearanceMode = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? .system
        let decodedOrigin = try container.decodeIfPresent(PanelOrigin.self, forKey: .panelOrigin)
        self.panelOrigin = decodedOrigin.flatMap { $0.isFinite ? $0 : nil }
        self.fetchLinkPreviews = try container.decodeIfPresent(Bool.self, forKey: .fetchLinkPreviews) ?? true
    }

    public func normalized() -> BuferConfig {
        var copy = self
        copy.schemaVersion = Self.currentSchemaVersion
        copy.excludedApps = Self.normalizedExcludedApps(excludedApps)
        if let origin = copy.panelOrigin, !origin.isFinite {
            copy.panelOrigin = nil
        }
        return copy
    }

    public static func normalizedExcludedApps(_ apps: [ExcludedApp]) -> [ExcludedApp] {
        var result: [ExcludedApp] = []
        var seen: Set<String> = []
        for app in apps {
            let identifier = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty else {
                continue
            }
            let key = identifier.lowercased()
            guard !seen.contains(key) else {
                continue
            }
            seen.insert(key)
            let name = app.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(
                ExcludedApp(
                    bundleIdentifier: identifier,
                    displayName: name.isEmpty ? identifier : name
                )
            )
        }
        return result
    }
}

public enum BuferConfigStoreError: Error, Equatable, Sendable {
    case configTooLarge
}

public final class BuferConfigStore: @unchecked Sendable {
    public enum LoadStatus: Equatable, Sendable {
        case loaded
        case missing
        case corruptPreserved
        case unreadable

        public var isDegraded: Bool {
            self == .corruptPreserved || self == .unreadable
        }
    }

    public struct LoadResult: Equatable, Sendable {
        public let config: BuferConfig
        public let status: LoadStatus

        public var isDegraded: Bool {
            status.isDegraded
        }

        public init(config: BuferConfig, status: LoadStatus) {
            self.config = config
            self.status = status
        }
    }

    /// Safe fallback config used when an existing `config.json` is unreadable or corrupt:
    /// pauses clipboard capture and disables outbound link previews to prevent privacy regressions,
    /// and keeps the widest history limits because the user's own limits are unknown.
    public static var degradedDefault: BuferConfig {
        var config = BuferConfig.default
        config.isTrackingPaused = true
        config.fetchLinkPreviews = false
        config.historyLimit = .items1000
        config.retentionPeriod = .forever
        return config
    }

    private static let corruptBackupPrefix = "config"

    private let fileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(
        fileURL: URL = BuferConstants.configFileURL(),
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    /// Loads the persisted config along with whether an existing file was unreadable or preserved.
    /// After a corrupt config was moved aside, every load stays degraded until a config is saved.
    public func loadWithStatus() -> LoadResult {
        lock.withLock {
            let probe = BuferPrivateStorage.entryExistsWithoutFollowingSymlinks(at: fileURL)
            guard probe.directoryValid else {
                return LoadResult(config: Self.degradedDefault, status: .unreadable)
            }
            guard probe.exists else {
                switch BuferPrivateStorage.preservedCorruptFileState(
                    in: fileURL.deletingLastPathComponent(),
                    backupPrefix: Self.corruptBackupPrefix
                ) {
                case .present:
                    return LoadResult(config: Self.degradedDefault, status: .corruptPreserved)
                case .absent, .directoryMissing:
                    return LoadResult(config: .default, status: .missing)
                case .unreadable:
                    return LoadResult(config: Self.degradedDefault, status: .unreadable)
                }
            }
            if let data = BuferPrivateStorage.readRegularFileIfExists(
                at: fileURL,
                maxBytes: BuferConstants.maxConfigBytes
            ),
               let decoded = try? JSONDecoder().decode(BuferConfig.self, from: data) {
                return LoadResult(config: decoded.normalized(), status: .loaded)
            }
            let preserved = BuferPrivateStorage.preserveCorruptFile(
                at: fileURL,
                backupPrefix: Self.corruptBackupPrefix
            )
            return LoadResult(
                config: Self.degradedDefault,
                status: preserved ? .corruptPreserved : .unreadable
            )
        }
    }

    /// Loads the persisted config, returning `.default` when missing or `.degradedDefault`
    /// when an existing config file is corrupt or unreadable.
    public func load() -> BuferConfig {
        loadWithStatus().config
    }

    /// Persists the config atomically with `0o600` file permissions.
    public func save(_ config: BuferConfig) throws {
        try lock.withLock {
            let normalized = config.normalized()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(normalized)
            guard data.count <= BuferConstants.maxConfigBytes else {
                throw BuferConfigStoreError.configTooLarge
            }
            try BuferPrivateStorage.writeAtomically(data, to: fileURL, fileManager: fileManager)
        }
    }
}
