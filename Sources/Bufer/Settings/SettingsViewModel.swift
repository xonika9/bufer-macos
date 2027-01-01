import AppKit
import BuferCore
import Foundation
import Observation

@Observable
@MainActor
final class SettingsViewModel {
    private(set) var config: BuferConfig
    private(set) var pasteboardAccessState: PasteboardAccessState
    private(set) var hotkey: HotkeyDescriptor
    private(set) var hotkeyState: HotkeyManager.RegistrationState
    private(set) var isRecordingShortcut = false
    private(set) var isAccessibilityGranted: Bool
    private(set) var loginItemStatus: LoginItemController.Status
    private(set) var loginItemErrorMessage: String?
    private(set) var excludedAppErrorMessage: String?
    private(set) var configErrorMessage: String?
    private(set) var historyErrorMessage: String?
    private(set) var configLoadStatus: BuferConfigStore.LoadStatus
    private(set) var hasDegradedHistoryStorage: Bool
    private(set) var hasPreservedCorruptHistory: Bool
    private(set) var hasHistoryWriteFailure = false
    private(set) var unpinnedItemCount: Int

    var hasHistoryStorageIssue: Bool {
        hasDegradedHistoryStorage
            || hasHistoryWriteFailure
            || hasPreservedCorruptHistory
            || historyErrorMessage != nil
    }
    var hasUnreadableConfig: Bool { configLoadStatus.isDegraded }
    var isTrackingPaused: Bool { config.isTrackingPaused }
    var historyLimit: HistoryLimitOption { config.historyLimit }
    var retentionPeriod: RetentionPeriodOption { config.retentionPeriod }
    var excludedApps: [ExcludedApp] { config.excludedApps }
    var appearance: AppearanceMode { config.appearanceMode }
    var fetchLinkPreviews: Bool { config.fetchLinkPreviews }
    var hasCustomPanelOrigin: Bool { config.panelOrigin != nil }

    let updates: UpdateViewModel

    @ObservationIgnored var onTrackingPausedChanged: ((Bool) -> Void)?
    @ObservationIgnored var onHistoryWriteFailureChanged: ((Bool) -> Void)?
    @ObservationIgnored var onPasteboardAccessStateChanged: ((PasteboardAccessState) -> Void)?
    @ObservationIgnored var onHistoryChanged: (() -> Void)?
    @ObservationIgnored var onHistoryCleared: (() -> Void)?
    @ObservationIgnored var onAppearanceChanged: ((AppearanceMode) -> Void)?
    @ObservationIgnored var onFetchLinkPreviewsChanged: ((Bool) -> Void)?
    @ObservationIgnored var onResetPanelOrigin: (() -> Void)?

    @ObservationIgnored private let configStore: BuferConfigStore
    @ObservationIgnored private let historyStore: HistoryStore
    @ObservationIgnored private let monitor: ClipboardMonitor
    @ObservationIgnored private let hotkeyManager: HotkeyManager
    @ObservationIgnored private let accessibilityChecker: any AccessibilityTrustChecking
    @ObservationIgnored private let urlOpener: any URLOpening
    @ObservationIgnored private let loginItem: LoginItemController
    @ObservationIgnored private var appIconCache: [String: NSImage?] = [:]
    @ObservationIgnored private let mutationTracker = PendingMutationTracker()

    init(
        configStore: BuferConfigStore,
        historyStore: HistoryStore,
        monitor: ClipboardMonitor,
        hotkeyManager: HotkeyManager,
        accessibilityChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        urlOpener: any URLOpening = SystemURLOpener(),
        loginItem: LoginItemController = LoginItemController(),
        updates: UpdateViewModel = UpdateViewModel(),
        initialConfigLoadResult: BuferConfigStore.LoadResult? = nil
    ) {
        self.configStore = configStore
        self.historyStore = historyStore
        self.monitor = monitor
        self.hotkeyManager = hotkeyManager
        self.accessibilityChecker = accessibilityChecker
        self.urlOpener = urlOpener
        self.loginItem = loginItem
        self.updates = updates

        let loadResult = initialConfigLoadResult ?? configStore.loadWithStatus()
        let loadedConfig = loadResult.config
        config = loadedConfig
        configLoadStatus = loadResult.status
        hasDegradedHistoryStorage = historyStore.isStorageDegraded
        hasPreservedCorruptHistory = historyStore.hasPreservedCorruptManifest
        unpinnedItemCount = historyStore.unpinnedItemCount
        pasteboardAccessState = monitor.accessState
        hotkey = loadedConfig.hotkey
        hotkeyState = hotkeyManager.state
        isAccessibilityGranted = accessibilityChecker.isTrusted
        loginItemStatus = loginItem.status
        loginItemErrorMessage = nil
        excludedAppErrorMessage = nil
        configErrorMessage = Self.configLoadErrorMessage(for: loadResult.status)
        historyErrorMessage = nil

        monitor.config = loadedConfig
        if loadedConfig.isTrackingPaused {
            monitor.pause()
        } else if monitor.isPaused {
            monitor.resume()
        }

        let previousAccessHandler = monitor.onAccessStateChanged
        monitor.onAccessStateChanged = { [weak self] state in
            self?.updatePasteboardAccessState(state)
            previousAccessHandler?(state)
        }

        hotkeyManager.onStateChange = { [weak self] state in
            self?.hotkeyState = state
        }
        if hotkeyManager.state == .unregistered {
            hotkeyManager.register(loadedConfig.hotkey)
        }
        hotkeyState = hotkeyManager.state
    }

    // MARK: - Derived state

    var pasteboardAccessNeedsAttention: Bool {
        pasteboardAccessState == .requiresApproval || pasteboardAccessState == .denied
    }

    var launchAtLogin: Bool {
        loginItemStatus == .enabled || loginItemStatus == .requiresApproval
    }

    var loginItemRequiresApproval: Bool {
        loginItemStatus == .requiresApproval
    }

    var canLaunchAtLogin: Bool {
        loginItemStatus != .unavailable
    }

    var canCheckForUpdates: Bool {
        updates.canCheck
    }

    var hotkeyStatusMessage: String? {
        switch hotkeyState {
        case .unregistered:
            return appLocalized("settings.shortcut.notRegistered", fallback: "Not registered")
        case let .registered(descriptor):
            return String(
                format: appLocalized("settings.shortcut.registered", fallback: "Active: %@"),
                descriptor.displayString
            )
        case .conflict:
            return appLocalized(
                "settings.shortcut.conflict",
                fallback: "This shortcut is already taken by another app. Choose another."
            )
        case .disallowedBySystem:
            return appLocalized(
                "settings.shortcut.disallowed",
                fallback: "macOS did not allow this shortcut. Choose another."
            )
        case .failed:
            return appLocalized(
                "settings.shortcut.failed",
                fallback: "Couldn't register the shortcut."
            )
        }
    }

    var hotkeyStatusIsError: Bool {
        switch hotkeyState {
        case .conflict, .disallowedBySystem, .failed:
            return true
        case .registered, .unregistered:
            return false
        }
    }

    // MARK: - Tracking

    func setTrackingPaused(_ paused: Bool) {
        guard paused != isTrackingPaused else {
            return
        }
        var updated = config
        updated.isTrackingPaused = paused
        guard persist(updated) else {
            return
        }
        monitor.config = config
        if paused {
            monitor.pause()
        } else {
            monitor.resume()
        }
        onTrackingPausedChanged?(paused)
    }

    func toggleTrackingPause() {
        setTrackingPaused(!isTrackingPaused)
    }

    // MARK: - Global shortcut

    func setRecordingShortcut(_ recording: Bool) {
        isRecordingShortcut = recording
    }

    func updateHotkey(_ descriptor: HotkeyDescriptor) {
        let previousHotkey = hotkey
        let previousActiveDescriptor = hotkeyManager.activeDescriptor
        let state = hotkeyManager.register(descriptor)
        hotkeyState = state
        guard case let .registered(active) = state, active == descriptor else {
            return
        }
        var updated = config
        updated.hotkey = descriptor
        guard persist(updated) else {
            hotkey = previousHotkey
            if let previousActiveDescriptor {
                hotkeyState = hotkeyManager.register(previousActiveDescriptor)
            } else {
                hotkeyManager.unregister()
                hotkeyState = hotkeyManager.state
            }
            return
        }
        hotkey = descriptor
    }

    func resetHotkeyToDefault() {
        updateHotkey(.default)
    }

    // MARK: - Permissions and status

    func refreshStatus() {
        refreshPermissions()
        refreshLoginItemStatus()
        refreshHistoryStatus()
        hasPreservedCorruptHistory = historyStore.hasPreservedCorruptManifest
        appIconCache = appIconCache.filter { $0.value != nil }
    }

    func refreshPermissions() {
        isAccessibilityGranted = accessibilityChecker.isTrusted
        monitor.refreshAccessState()
        updatePasteboardAccessState(monitor.accessState)
    }

    private func updatePasteboardAccessState(_ state: PasteboardAccessState) {
        guard state != pasteboardAccessState else {
            return
        }
        pasteboardAccessState = state
        onPasteboardAccessStateChanged?(state)
    }

    func refreshHistoryStatus() {
        hasDegradedHistoryStorage = historyStore.isStorageDegraded
        unpinnedItemCount = historyStore.unpinnedItemCount
    }

    /// Records whether the latest clipboard capture reached the disk. Carries no error details,
    /// so paths and clipboard contents can't leak into the UI.
    func setHistoryWriteFailure(_ failed: Bool) {
        guard failed != hasHistoryWriteFailure else {
            return
        }
        hasHistoryWriteFailure = failed
        onHistoryWriteFailureChanged?(failed)
    }

    func openAccessibilitySettings() {
        accessibilityChecker.openSettings(using: urlOpener)
    }

    func openPasteboardSettings() {
        _ = urlOpener.open(PasteboardSettingsLink.url)
    }

    @discardableResult
    func restoreDefaultConfig() -> Bool {
        let previousTrackingPaused = config.isTrackingPaused
        let previousAppearance = config.appearanceMode
        let previousFetchLinkPreviews = config.fetchLinkPreviews
        let previousHotkey = hotkey
        let previousActiveDescriptor = hotkeyManager.activeDescriptor

        let target = BuferConfig.default
        let hotkeyChanged = previousHotkey != target.hotkey
        if hotkeyChanged {
            let state = hotkeyManager.register(target.hotkey)
            hotkeyState = state
            guard case let .registered(active) = state, active == target.hotkey else {
                return false
            }
        }
        guard persist(target) else {
            if hotkeyChanged {
                if let previousActiveDescriptor {
                    hotkeyState = hotkeyManager.register(previousActiveDescriptor)
                } else {
                    hotkeyManager.unregister()
                    hotkeyState = hotkeyManager.state
                }
            }
            return false
        }

        excludedAppErrorMessage = nil
        monitor.config = config
        if previousTrackingPaused != config.isTrackingPaused || monitor.isPaused {
            if config.isTrackingPaused {
                monitor.pause()
            } else {
                monitor.resume()
            }
        }
        if previousTrackingPaused != config.isTrackingPaused {
            onTrackingPausedChanged?(config.isTrackingPaused)
        }
        if previousAppearance != config.appearanceMode {
            onAppearanceChanged?(config.appearanceMode)
        }
        if previousFetchLinkPreviews != config.fetchLinkPreviews {
            onFetchLinkPreviewsChanged?(config.fetchLinkPreviews)
        }
        if hotkeyChanged {
            hotkey = target.hotkey
        }
        return true
    }

    // MARK: - History and storage

    var hasPendingMutations: Bool {
        !mutationTracker.isIdle
    }

    func waitForPendingMutations() async {
        await mutationTracker.waitUntilIdle()
    }

    func setHistoryLimit(_ option: HistoryLimitOption) async {
        guard option != historyLimit else {
            return
        }
        mutationTracker.begin()
        defer { mutationTracker.end() }
        var updated = config
        updated.historyLimit = option
        guard persist(updated) else {
            return
        }
        monitor.config = config
        await applyRetentionToHistory()
    }

    func setRetentionPeriod(_ option: RetentionPeriodOption) async {
        guard option != retentionPeriod else {
            return
        }
        mutationTracker.begin()
        defer { mutationTracker.end() }
        var updated = config
        updated.retentionPeriod = option
        guard persist(updated) else {
            return
        }
        monitor.config = config
        await applyRetentionToHistory()
    }

    private func applyRetentionToHistory() async {
        let removed: Int
        do {
            removed = try await historyStore.applyRetentionAsync(config: config)
        } catch {
            refreshHistoryStatus()
            historyErrorMessage = appLocalized(
                "status.storageError",
                fallback: "Couldn't update history on disk"
            )
            return
        }
        historyErrorMessage = nil
        if removed > 0 {
            // HistoryStore skips writing when retention removes nothing, so only clear
            // a prior capture write failure after an actual disk write succeeds.
            setHistoryWriteFailure(false)
        }
        refreshHistoryStatus()
        if removed > 0 {
            onHistoryChanged?()
        }
    }

    @discardableResult
    func clearUnpinnedHistory() async -> Int {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        let removed: Int
        do {
            removed = try await historyStore.clearUnpinnedAsync()
        } catch {
            refreshHistoryStatus()
            historyErrorMessage = appLocalized(
                "settings.history.clearError",
                fallback: "Couldn't clear history."
            )
            return 0
        }
        historyErrorMessage = nil
        if removed > 0 {
            setHistoryWriteFailure(false)
        }
        refreshHistoryStatus()
        onHistoryCleared?()
        return removed
    }

    // MARK: - Excluded applications

    @discardableResult
    func addExcludedApp(at url: URL) -> Bool {
        let bundle = Bundle(url: url)
        let identifier = bundle?.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !identifier.isEmpty else {
            excludedAppErrorMessage = appLocalized(
                "settings.excluded.missingBundleIdentifier",
                fallback: "Couldn't read a bundle identifier for this application."
            )
            return false
        }
        let rawDisplayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBundleName = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String
        if let rawDisplayName, !rawDisplayName.isEmpty {
            displayName = rawDisplayName
        } else if let rawBundleName, !rawBundleName.isEmpty {
            displayName = rawBundleName
        } else {
            displayName = url.deletingPathExtension().lastPathComponent
        }
        return addExcludedApp(bundleIdentifier: identifier, displayName: displayName)
    }

    func appIcon(for bundleIdentifier: String) -> NSImage? {
        let key = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else {
            return nil
        }
        if let cached = appIconCache[key] {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            appIconCache.updateValue(nil, forKey: key)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        appIconCache[key] = icon
        return icon
    }

    @discardableResult
    func addExcludedApp(bundleIdentifier: String, displayName: String) -> Bool {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else {
            return false
        }
        let key = identifier.lowercased()
        if excludedApps.contains(where: { $0.bundleIdentifier.lowercased() == key }) {
            excludedAppErrorMessage = appLocalized(
                "settings.excluded.duplicate",
                fallback: "This application is already in the list."
            )
            return false
        }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? identifier : trimmedName
        var updatedApps = config.excludedApps
        updatedApps.append(
            ExcludedApp(bundleIdentifier: identifier, displayName: resolvedName)
        )
        return applyExcludedApps(BuferConfig.normalizedExcludedApps(updatedApps))
    }

    func removeExcludedApp(bundleIdentifier: String) {
        let key = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else {
            return
        }
        let remaining = excludedApps.filter { $0.bundleIdentifier.lowercased() != key }
        guard remaining.count != excludedApps.count else {
            return
        }
        _ = applyExcludedApps(remaining)
    }

    func resetExcludedAppsToDefault() {
        _ = applyExcludedApps(BuferConfig.defaultExcludedApps)
    }

    @discardableResult
    private func applyExcludedApps(_ updatedApps: [ExcludedApp]) -> Bool {
        var updated = config
        updated.excludedApps = updatedApps
        guard persist(updated) else {
            return false
        }
        excludedAppErrorMessage = nil
        let activeKeys = Set(config.excludedApps.map { $0.bundleIdentifier.lowercased() })
        appIconCache = appIconCache.filter { activeKeys.contains($0.key) }
        monitor.config = config
        return true
    }

    // MARK: - Appearance

    func setAppearance(_ mode: AppearanceMode) {
        guard mode != appearance else {
            return
        }
        var updated = config
        updated.appearanceMode = mode
        guard persist(updated) else {
            return
        }
        onAppearanceChanged?(mode)
    }

    func setFetchLinkPreviews(_ enabled: Bool) {
        guard enabled != fetchLinkPreviews else {
            return
        }
        var updated = config
        updated.fetchLinkPreviews = enabled
        guard persist(updated) else {
            return
        }
        onFetchLinkPreviewsChanged?(enabled)
    }

    func setPanelOrigin(_ origin: PanelOrigin?) {
        guard !hasUnreadableConfig else {
            return
        }
        let normalized = origin.flatMap { $0.isFinite ? $0 : nil }
        guard config.panelOrigin != normalized else {
            return
        }
        var updated = config
        updated.panelOrigin = normalized
        _ = persist(updated)
    }

    func resetPanelOrigin() {
        setPanelOrigin(nil)
        onResetPanelOrigin?()
    }

    // MARK: - Launch at Login

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemErrorMessage = nil
        do {
            try loginItem.setEnabled(enabled)
        } catch {
            loginItemErrorMessage = loginItemErrorMessage(for: error, enabling: enabled)
        }
        refreshLoginItemStatus()
    }

    func refreshLoginItemStatus() {
        let status = loginItem.status
        if loginItemStatus != status {
            loginItemStatus = status
        }
    }

    func openLoginItemSettings() {
        loginItem.openSystemSettings()
    }

    // MARK: - Updates

    func checkForUpdates() {
        updates.checkForUpdates()
    }

    // MARK: - Persistence

    @discardableResult
    private func persist(_ updated: BuferConfig) -> Bool {
        do {
            try configStore.save(updated)
            config = updated.normalized()
            configLoadStatus = .loaded
            configErrorMessage = nil
            return true
        } catch {
            configErrorMessage = appLocalized(
                "settings.saveError",
                fallback: "Couldn't save settings."
            )
            return false
        }
    }

    private static func configLoadErrorMessage(for status: BuferConfigStore.LoadStatus) -> String? {
        switch status {
        case .loaded, .missing:
            return nil
        case .corruptPreserved:
            return appLocalized(
                "settings.config.corruptError",
                fallback: "Settings file was corrupted and backed up. Tracking and link previews are paused until you restore defaults or save settings."
            )
        case .unreadable:
            return appLocalized(
                "settings.config.unreadableError",
                fallback: "Settings folder or file couldn't be read. Tracking and link previews are paused until permissions are fixed."
            )
        }
    }

    private func loginItemErrorMessage(for error: Error, enabling: Bool) -> String {
        if let loginItemError = error as? LoginItemError,
           let description = loginItemError.errorDescription {
            return description
        }
        if enabling {
            return appLocalized(
                "loginItem.error.enableFailed",
                fallback: "Couldn't enable launch at login."
            )
        }
        return appLocalized(
            "loginItem.error.disableFailed",
            fallback: "Couldn't disable launch at login."
        )
    }
}
