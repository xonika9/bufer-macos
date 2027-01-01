import AppKit
import BuferCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
protocol UpdaterStarting: UpdateChecking {
    func start() throws
}

extension SparkleUpdaterService: UpdaterStarting {}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    enum StatusItemClickAction: Equatable {
        case togglePanel
        case showContextMenu
    }

    enum UpdaterConfigurationStatus: Equatable {
        case unconfigured
        case valid
        case invalid
    }

    static let disableUpdaterEnvironmentKey = "BUFER_DISABLE_UPDATER"
    static let disableLinkPreviewsEnvironmentKey = "BUFER_DISABLE_LINK_PREVIEWS"
    static let maintenanceInterval: TimeInterval = 6 * 60 * 60
    static let maintenanceTolerance: TimeInterval = 10 * 60
    static let defaultShutdownFlushTimeout: Duration = .milliseconds(2500)

    let configStore: BuferConfigStore
    let historyStore: HistoryStore
    let hotkeyManager: HotkeyManager
    let clipboardMonitor: ClipboardMonitor
    let pasteDispatcher: PasteDispatcher
    let updates: UpdateViewModel
    let settings: SettingsViewModel
    let historyViewModel: HistoryViewModel
    let panelController: ClipboardPanelController
    var statusItem: NSStatusItem?

    private let singleInstanceGate: SingleInstanceGate
    private let workspace: NSWorkspace
    private let workspaceNotificationCenter: NotificationCenter
    private let ownProcessIdentifier: pid_t
    private let environment: [String: String]
    private let makeUpdater: (@escaping (UpdateReport) -> Void) -> any UpdaterStarting
    private let scheduleUpdater: (@escaping @MainActor () -> Void) -> Task<Void, Never>
    private let replyToTermination: @MainActor (NSApplication, Bool) -> Void
    private let clearHistoryConfirmation: (@MainActor () -> Bool)?
    private let shutdownFlushTimeout: Duration
    private let previewDirectoryURL: URL
    private let excludedAppPicker: (@MainActor () -> URL?)?

    private var workspaceActivationObserver: (any NSObjectProtocol)?
    private var lastExternalApplication: NSRunningApplication?
    private var updater: (any UpdaterStarting)?
    private var updaterStartup: Task<Void, Never>?
    private var updaterStartupID: UUID?
    private var hasRepliedToTermination = false
    private(set) var isTerminating = false
    private(set) var pendingContextClearHistoryTask: Task<Void, Never>?
    private var pendingContextClearHistoryTaskID: UUID?
    private var isPresentingClearHistoryConfirmation = false
    private(set) var terminationTask: Task<Void, Never>?
    private(set) var maintenanceTimer: Timer?
    private(set) var maintenanceTask: Task<Void, Never>?

    override convenience init() {
        self.init(
            bootstrappingConfigStore: BuferConfigStore(),
            historyStore: HistoryStore()
        )
    }

    convenience init(
        bootstrappingConfigStore configStore: BuferConfigStore,
        historyStore: HistoryStore,
        makeClipboardMonitor: (HistoryStore, BuferConfig) -> ClipboardMonitor = {
            ClipboardMonitor(store: $0, config: $1)
        },
        hotkeyManager: HotkeyManager = HotkeyManager(),
        updates: UpdateViewModel = UpdateViewModel(),
        accessibilityChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        urlOpener: any URLOpening = SystemURLOpener(),
        loginItem: LoginItemController = LoginItemController(),
        singleInstanceGate: SingleInstanceGate = .shared,
        workspace: NSWorkspace = .shared,
        workspaceNotificationCenter: NotificationCenter? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        makeUpdater: @escaping (@escaping (UpdateReport) -> Void) -> any UpdaterStarting = {
            SparkleUpdaterService(report: $0)
        }
    ) {
        let initialConfigLoadResult = configStore.loadWithStatus()
        let monitor = makeClipboardMonitor(historyStore, initialConfigLoadResult.config)
        self.init(
            configStore: configStore,
            historyStore: historyStore,
            clipboardMonitor: monitor,
            hotkeyManager: hotkeyManager,
            updates: updates,
            accessibilityChecker: accessibilityChecker,
            urlOpener: urlOpener,
            loginItem: loginItem,
            singleInstanceGate: singleInstanceGate,
            workspace: workspace,
            workspaceNotificationCenter: workspaceNotificationCenter,
            environment: environment,
            makeUpdater: makeUpdater,
            initialConfigLoadResult: initialConfigLoadResult
        )
    }

    init(
        configStore: BuferConfigStore,
        historyStore: HistoryStore,
        clipboardMonitor: ClipboardMonitor,
        hotkeyManager: HotkeyManager,
        updates: UpdateViewModel,
        accessibilityChecker: any AccessibilityTrustChecking,
        urlOpener: any URLOpening,
        loginItem: LoginItemController,
        singleInstanceGate: SingleInstanceGate = .shared,
        workspace: NSWorkspace = .shared,
        workspaceNotificationCenter: NotificationCenter? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        makeUpdater: @escaping (@escaping (UpdateReport) -> Void) -> any UpdaterStarting,
        scheduleUpdater: @escaping (@escaping @MainActor () -> Void) -> Task<Void, Never> = { operation in
            Task { @MainActor in operation() }
        },
        replyToTermination: @escaping @MainActor (NSApplication, Bool) -> Void = { sender, allowed in
            sender.reply(toApplicationShouldTerminate: allowed)
        },
        clearHistoryConfirmation: (@MainActor () -> Bool)? = nil,
        initialConfigLoadResult: BuferConfigStore.LoadResult? = nil,
        linkMetadataFetcher: (any LinkMetadataFetching)? = nil,
        imageTextExtractor: any ImageTextExtracting = VisionImageExtractor(),
        pasteboardWriter: any PasteboardWriting = SystemPasteboardWriter(),
        shutdownFlushTimeout: Duration = AppDelegate.defaultShutdownFlushTimeout,
        previewDirectoryURL: URL? = nil,
        excludedAppPicker: (@MainActor () -> URL?)? = nil
    ) {
        self.configStore = configStore
        self.historyStore = historyStore
        self.clipboardMonitor = clipboardMonitor
        self.hotkeyManager = hotkeyManager
        self.updates = updates
        self.singleInstanceGate = singleInstanceGate
        self.workspace = workspace
        let resolvedNotificationCenter = workspaceNotificationCenter ?? workspace.notificationCenter
        self.workspaceNotificationCenter = resolvedNotificationCenter
        self.ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        self.environment = environment
        self.makeUpdater = makeUpdater
        self.scheduleUpdater = scheduleUpdater
        self.replyToTermination = replyToTermination
        self.clearHistoryConfirmation = clearHistoryConfirmation
        self.shutdownFlushTimeout = shutdownFlushTimeout
        let resolvedPreviewDirectoryURL = previewDirectoryURL
            ?? BuferConstants.validatedOverrideDirectoryURL(
                from: environment[BuferConstants.dataDirectoryEnvironmentKey]
            )?.appendingPathComponent("bufer-preview", isDirectory: true)
            ?? SystemImageAnnotator.defaultPreviewDirectoryURL()
        self.previewDirectoryURL = resolvedPreviewDirectoryURL
        self.excludedAppPicker = excludedAppPicker

        if let frontmost = workspace.frontmostApplication,
           frontmost.processIdentifier != ownProcessIdentifier {
            lastExternalApplication = frontmost
        }

        let closeRelay = PanelCloser()
        let dispatcher = PasteDispatcher(
            trustChecker: accessibilityChecker,
            pasteboard: pasteboardWriter,
            payloadLoader: HistoryStorePastePayloadLoader(store: historyStore),
            closePanel: { closeRelay.close() },
            reopenPanel: { closeRelay.reopen() },
            suppressChangeCount: { [weak clipboardMonitor] changeCount in
                clipboardMonitor?.suppressChangeCount(changeCount)
            }
        )
        let settings = SettingsViewModel(
            configStore: configStore,
            historyStore: historyStore,
            monitor: clipboardMonitor,
            hotkeyManager: hotkeyManager,
            accessibilityChecker: accessibilityChecker,
            urlOpener: urlOpener,
            loginItem: loginItem,
            updates: updates,
            initialConfigLoadResult: initialConfigLoadResult
        )
        let resolvedLinkMetadataFetcher: (any LinkMetadataFetching)?
        if let linkMetadataFetcher {
            resolvedLinkMetadataFetcher = linkMetadataFetcher
        } else if environment[Self.disableLinkPreviewsEnvironmentKey] == "1" {
            resolvedLinkMetadataFetcher = nil
        } else {
            resolvedLinkMetadataFetcher = LinkMetadataFetcher()
        }
        let panelController = ClipboardPanelController(
            store: historyStore,
            settingsViewModel: settings,
            appearance: settings.appearance,
            initialPanelOrigin: settings.config.panelOrigin,
            accessibilityChecker: accessibilityChecker,
            urlOpener: urlOpener,
            imageAnnotator: SystemImageAnnotator(
                workspace: workspace,
                previewDirectoryURL: resolvedPreviewDirectoryURL
            ),
            imageTextExtractor: imageTextExtractor,
            linkMetadataFetcher: resolvedLinkMetadataFetcher,
            pasteDispatcher: dispatcher,
            configProvider: { settings.config },
            onPanelOriginChanged: { [weak settings] origin in
                settings?.setPanelOrigin(origin)
            }
        )
        closeRelay.controller = panelController

        self.pasteDispatcher = dispatcher
        self.panelController = panelController
        self.historyViewModel = panelController.viewModel
        self.settings = settings

        super.init()

        applyAppearance(settings.appearance)
        wireCallbacks()
        observeWorkspaceActivations(in: resolvedNotificationCenter)
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = notification
        guard !isTerminating else { return }
        configureMainMenu()
        configureStatusItem()
        singleInstanceGate.onActivationRequest = { [weak self] in
            self?.openHistory()
        }
        scheduleUpdaterStartup()
        runMaintenanceInBackground()
        installMaintenanceTimer()
        if !settings.isTrackingPaused {
            clipboardMonitor.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = notification
        tearDownForTermination { hotkeyManager.removeEventHandler() }
        singleInstanceGate.onActivationRequest = nil
        if let observer = workspaceActivationObserver {
            workspaceNotificationCenter.removeObserver(observer)
            workspaceActivationObserver = nil
        }
        removeStatusItem()
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        tearDownForTermination { hotkeyManager.unregister() }

        let monitor = clipboardMonitor
        let store = historyStore
        let panelController = panelController
        let historyViewModel = historyViewModel
        let settings = settings
        let pendingContextClearTask = pendingContextClearHistoryTask
        let timeout = shutdownFlushTimeout
        let reply = replyToTermination
        terminationTask = Task { @MainActor [weak self] in
            await Self.awaitWithTimeout(timeout) {
                await monitor.flushPendingCaptures()
                await pendingContextClearTask?.value
                // Drain user mutation queues before flushing so a pending delete, clear, rename,
                // edit, or retention write is not dropped when the app quits.
                while true {
                    let hadPendingWork = panelController.hasPendingHistoryActions
                        || historyViewModel.hasPendingMutations
                        || settings.hasPendingMutations
                    await panelController.waitForPendingHistoryActions()
                    await historyViewModel.waitForPendingMutations()
                    await settings.waitForPendingMutations()
                    await Task.yield()
                    let hasPendingWork = panelController.hasPendingHistoryActions
                        || historyViewModel.hasPendingMutations
                        || settings.hasPendingMutations
                    if !hasPendingWork && !hadPendingWork {
                        break
                    }
                    if !hasPendingWork {
                        await Task.yield()
                        if !panelController.hasPendingHistoryActions,
                           !historyViewModel.hasPendingMutations,
                           !settings.hasPendingMutations {
                            break
                        }
                    }
                }
                // Off the main actor: the store write lock may be held by a wedged write, and a
                // blocked main thread could not run the timeout.
                await Task.detached(priority: .userInitiated) {
                    _ = try? store.flush()
                }.value
            }
            if let self {
                self.deliverTerminationReplyOnce(sender: sender, reply: reply)
            } else {
                reply(sender, true)
            }
        }
        return .terminateLater
    }

    private func tearDownForTermination(releaseHotkeys: () -> Void) {
        isTerminating = true
        cancelUpdaterStartup()
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        maintenanceTask?.cancel()
        maintenanceTask = nil
        pasteDispatcher.cancelPendingDispatch()
        historyViewModel.cancelBackgroundWork()
        clipboardMonitor.stop()
        releaseHotkeys()
        if panelController.isVisible {
            panelController.hide(restoreFocus: false)
        }
        panelController.flushSavedPanelOrigin()
    }

    private func deliverTerminationReplyOnce(
        sender: NSApplication,
        reply: @MainActor (NSApplication, Bool) -> Void
    ) {
        guard !hasRepliedToTermination else { return }
        hasRepliedToTermination = true
        reply(sender, true)
    }

    /// Races an uninterruptible async operation against `timeout` without waiting for a
    /// wedged child task to exit (unlike `withTaskGroup`, which waits for every child).
    private static func awaitWithTimeout(
        _ timeout: Duration,
        operation: @escaping @MainActor () async -> Void
    ) async {
        guard timeout > .zero else { return }
        await withCheckedContinuation { continuation in
            let gate = ShutdownTimeoutGate(continuation: continuation)
            gate.operationTask = Task { @MainActor in
                await operation()
                gate.finish()
            }
            gate.timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: timeout)
                gate.finish()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        _ = sender
        return false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        _ = sender
        _ = flag
        guard !isTerminating else { return false }
        openHistory()
        return true
    }

    // MARK: - External application tracking

    private func observeWorkspaceActivations(in center: NotificationCenter) {
        workspaceActivationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.handleWorkspaceActivation(application)
            }
        }
    }

    private func handleWorkspaceActivation(_ application: NSRunningApplication?) {
        guard let application,
              application.processIdentifier != ownProcessIdentifier else {
            return
        }
        lastExternalApplication = application
    }

    func currentExternalApplication() -> NSRunningApplication? {
        if let frontmost = workspace.frontmostApplication,
           frontmost.processIdentifier != ownProcessIdentifier {
            lastExternalApplication = frontmost
            return frontmost
        }
        guard let lastExternalApplication, !lastExternalApplication.isTerminated else {
            return nil
        }
        return lastExternalApplication
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        clipboardMonitor.onItemsChanged = { [weak self] in
            guard let self, !self.isTerminating else { return }
            self.historyViewModel.reloadItems()
            self.settings.refreshHistoryStatus()
            self.settings.setHistoryWriteFailure(false)
        }
        clipboardMonitor.onRecordError = { [weak self] _ in
            guard let self, !self.isTerminating else { return }
            self.settings.setHistoryWriteFailure(true)
        }
        settings.onHistoryWriteFailureChanged = { [weak self] _ in
            self?.updateStatusItemAppearance()
        }
        settings.onPasteboardAccessStateChanged = { [weak self] _ in
            self?.updateStatusItemAppearance()
        }
        settings.onHistoryChanged = { [weak self] in
            self?.historyViewModel.reloadItems()
        }
        settings.onHistoryCleared = { [weak self] in
            guard let self else { return }
            _ = SystemImageAnnotator.purgeAllPreviews(in: self.previewDirectoryURL)
            self.historyViewModel.reloadItems()
        }
        settings.onTrackingPausedChanged = { [weak self] _ in
            self?.updateStatusItemAppearance()
        }
        settings.onAppearanceChanged = { [weak self] mode in
            self?.applyAppearance(mode)
        }
        settings.onFetchLinkPreviewsChanged = { [weak self] enabled in
            self?.historyViewModel.handleFetchLinkPreviewsSettingChanged(enabled)
        }
        settings.onResetPanelOrigin = { [weak self] in
            self?.panelController.resetPanelOriginToCenter()
        }
        historyViewModel.onOpenSettings = { [weak self] in
            self?.showSettings()
        }
        panelController.onAddExcludedApp = { [weak self] in
            _ = self?.presentExcludedAppPicker()
        }
        panelController.onQuit = { [weak self] in
            self?.quit()
        }
        panelController.isClickInsideStatusItem = { [weak self] screenPoint in
            guard let button = self?.statusItem?.button,
                  let window = button.window else {
                return false
            }
            return window.frame.contains(screenPoint)
        }
        hotkeyManager.onTrigger = { [weak self] in
            self?.handleHotkeyTriggered()
        }
    }

    private func handleHotkeyTriggered() {
        guard !settings.isRecordingShortcut else { return }
        togglePanel()
    }

    func openHistory() {
        guard !isTerminating else { return }
        panelController.showHistory(previousApplication: currentExternalApplication())
    }

    // MARK: - Panel and appearance

    @discardableResult
    func presentExcludedAppPicker() -> Bool {
        panelController.withExternalModalPresented {
            defer {
                if panelController.isVisible {
                    panelController.bringToFront()
                }
            }

            let selectedURL: URL?
            if let excludedAppPicker {
                selectedURL = excludedAppPicker()
            } else {
                selectedURL = Self.runExcludedAppOpenPanel()
            }
            guard let selectedURL else {
                return false
            }
            return settings.addExcludedApp(at: selectedURL)
        }
    }

    private static func runExcludedAppOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = appLocalized("settings.excluded.addPanelTitle", fallback: "Choose an Application")
        panel.prompt = appLocalized("settings.excluded.addPanelPrompt", fallback: "Add")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if FileManager.default.fileExists(atPath: "/Applications") {
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
        guard panel.runModal() == .OK else {
            return nil
        }
        return panel.url
    }

    func applyAppearance(_ mode: AppearanceMode) {
        panelController.applyAppearance(mode)
    }

    func showSettings() {
        guard !isTerminating else { return }
        panelController.showSettings(previousApplication: currentExternalApplication())
    }

    private func togglePanel() {
        guard !isTerminating else { return }
        panelController.toggle(previousApplication: currentExternalApplication())
    }

    func quit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Main menu

    func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: appLocalized("settings.appName", fallback: "Bufer"))
        appendApplicationMenuItems(to: appMenu)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: appLocalized("menu.edit.title", fallback: "Edit"))
        appendEditMenuItems(to: editMenu)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        return mainMenu
    }

    func configureMainMenu() {
        NSApplication.shared.mainMenu = makeMainMenu()
    }

    private func appendApplicationMenuItems(to menu: NSMenu) {
        menu.addItem(makeSettingsMenuItem())
        menu.addItem(.separator())
        menu.addItem(makeQuitMenuItem())
    }

    private func makeSettingsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: appLocalized("menuBar.menu.settings", fallback: "Settings…"),
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        )
        item.keyEquivalentModifierMask = [.command]
        item.target = self
        return item
    }

    private func makeQuitMenuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: appLocalized("menuBar.menu.quit", fallback: "Quit"),
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        item.keyEquivalentModifierMask = [.command]
        item.target = self
        return item
    }

    private func appendEditMenuItems(to menu: NSMenu) {
        let entries: [(
            key: String,
            fallback: String,
            selector: Selector,
            keyEquivalent: String,
            modifiers: NSEvent.ModifierFlags
        )] = [
            ("menu.edit.undo", "Undo", NSSelectorFromString("undo:"), "z", [.command]),
            ("menu.edit.redo", "Redo", NSSelectorFromString("redo:"), "z", [.command, .shift]),
            ("menu.edit.cut", "Cut", #selector(NSText.cut(_:)), "x", [.command]),
            ("menu.edit.copy", "Copy", #selector(NSText.copy(_:)), "c", [.command]),
            ("menu.edit.paste", "Paste", #selector(NSText.paste(_:)), "v", [.command]),
            ("menu.edit.selectAll", "Select All", #selector(NSText.selectAll(_:)), "a", [.command])
        ]

        for (index, entry) in entries.enumerated() {
            if index == 2 {
                menu.addItem(.separator())
            }
            let item = NSMenuItem(
                title: appLocalized(entry.key, fallback: entry.fallback),
                action: entry.selector,
                keyEquivalent: entry.keyEquivalent
            )
            item.keyEquivalentModifierMask = entry.modifiers
            menu.addItem(item)
        }
    }

    @objc func openSettingsFromMenu() {
        showSettings()
    }

    @objc func quitFromMenu() {
        quit()
    }

    // MARK: - Status item

    func configureStatusItem() {
        guard statusItem == nil else {
            updateStatusItemAppearance()
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else {
            return
        }
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
        updateStatusItemAppearance()
    }

    func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let isPaused = settings.isTrackingPaused
        let pasteboardAccessNeedsAttention = settings.pasteboardAccessNeedsAttention
        let description = Self.statusItemDescription(
            isPaused: isPaused,
            hasHistoryWriteFailure: settings.hasHistoryWriteFailure,
            pasteboardAccessNeedsAttention: pasteboardAccessNeedsAttention
        )
        let image = NSImage(
            systemSymbolName: Self.statusItemSymbolName(
                isPaused: isPaused,
                pasteboardAccessNeedsAttention: pasteboardAccessNeedsAttention
            ),
            accessibilityDescription: description
        )
        image?.isTemplate = true
        button.image = image
        button.toolTip = description
        button.setAccessibilityLabel(description)
        button.appearsDisabled = isPaused
        button.alphaValue = isPaused ? 0.45 : 1
    }

    static func statusItemSymbolName(
        isPaused: Bool,
        pasteboardAccessNeedsAttention: Bool = false
    ) -> String {
        if isPaused {
            return "pause.circle"
        }
        return pasteboardAccessNeedsAttention ? "exclamationmark.triangle" : "clipboard"
    }

    static func statusItemDescription(
        isPaused: Bool,
        hasHistoryWriteFailure: Bool = false,
        pasteboardAccessNeedsAttention: Bool = false
    ) -> String {
        var lines = [
            isPaused
                ? appLocalized("menuBar.tooltip.paused", fallback: "Bufer — tracking paused")
                : appLocalized("menuBar.tooltip", fallback: "Bufer — clipboard history")
        ]
        if pasteboardAccessNeedsAttention {
            lines.append(
                appLocalized(
                    "menuBar.tooltip.pasteboardAccess",
                    fallback: "Pasteboard access required — allow in System Settings"
                )
            )
        }
        if hasHistoryWriteFailure {
            lines.append(
                appLocalized("status.storageError", fallback: "Couldn't update history on disk")
            )
        }
        return lines.joined(separator: "\n")
    }

    static func statusItemClickAction(for event: NSEvent?) -> StatusItemClickAction {
        guard let event else {
            return .togglePanel
        }

        switch event.type {
        case .rightMouseUp:
            return .showContextMenu
        case .leftMouseUp where event.modifierFlags.contains(.control):
            return .showContextMenu
        default:
            return .togglePanel
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        _ = sender
        guard !isTerminating else { return }
        switch Self.statusItemClickAction(for: NSApplication.shared.currentEvent) {
        case .showContextMenu:
            showContextMenu()
        case .togglePanel:
            togglePanel()
        }
    }

    private func showContextMenu() {
        if panelController.isVisible {
            panelController.hide(restoreFocus: false)
        }
        guard let statusItem, let button = statusItem.button else {
            return
        }
        let menu = makeContextMenu()
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(
            title: AppMetadata.menuHeader,
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let openHistoryItem = NSMenuItem(
            title: appLocalized("menuBar.menu.openHistory", fallback: "Open History"),
            action: #selector(contextOpenHistory),
            keyEquivalent: ""
        )
        openHistoryItem.target = self
        menu.addItem(openHistoryItem)

        let isPaused = settings.isTrackingPaused
        let trackingItem = NSMenuItem(
            title: appLocalized(
                isPaused ? "menuBar.menu.resumeTracking" : "menuBar.menu.pauseTracking",
                fallback: isPaused ? "Resume Tracking" : "Pause Tracking"
            ),
            action: #selector(contextToggleTracking),
            keyEquivalent: ""
        )
        trackingItem.target = self
        menu.addItem(trackingItem)

        let clearHistoryItem = NSMenuItem(
            title: appLocalized("menuBar.menu.clearHistory", fallback: "Clear History…"),
            action: #selector(contextClearHistory),
            keyEquivalent: ""
        )
        clearHistoryItem.target = self
        menu.addItem(clearHistoryItem)

        menu.addItem(.separator())

        menu.addItem(makeSettingsMenuItem())

        menu.addItem(.separator())

        menu.addItem(makeQuitMenuItem())

        return menu
    }

    @objc func contextOpenHistory() {
        openHistory()
    }

    @objc func contextToggleTracking() {
        guard !isTerminating else { return }
        settings.toggleTrackingPause()
    }

    @objc func contextClearHistory() {
        guard !isTerminating,
              !isPresentingClearHistoryConfirmation,
              pendingContextClearHistoryTask == nil else {
            return
        }
        isPresentingClearHistoryConfirmation = true
        let confirmed: Bool
        if let clearHistoryConfirmation {
            confirmed = clearHistoryConfirmation()
        } else {
            let alert = makeClearHistoryAlert()
            NSApp.activate(ignoringOtherApps: true)
            alert.window.level = .modalPanel
            confirmed = alert.runModal() == .alertFirstButtonReturn
        }
        isPresentingClearHistoryConfirmation = false
        guard !isTerminating,
              confirmed,
              pendingContextClearHistoryTask == nil else {
            return
        }
        let id = UUID()
        pendingContextClearHistoryTaskID = id
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.pendingContextClearHistoryTaskID == id {
                    self.pendingContextClearHistoryTaskID = nil
                    self.pendingContextClearHistoryTask = nil
                }
            }
            _ = await self.settings.clearUnpinnedHistory()
            if !self.isTerminating, self.settings.historyErrorMessage != nil {
                self.showSettings()
            }
        }
        if pendingContextClearHistoryTaskID == id {
            pendingContextClearHistoryTask = task
        }
    }

    func waitForPendingContextClearHistory() async {
        await pendingContextClearHistoryTask?.value
    }

    func makeClearHistoryAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = appLocalized(
            "confirm.clearHistory.title",
            fallback: "Clear history?"
        )
        alert.informativeText = appLocalized(
            "confirm.clearHistory.message",
            fallback: "All unpinned entries and their attachments will be removed. Pinned entries will stay."
        )
        let clearButton = alert.addButton(withTitle: appLocalized(
            "confirm.clearHistory.confirm",
            fallback: "Clear"
        ))
        clearButton.hasDestructiveAction = true
        alert.addButton(withTitle: appLocalized(
            "confirm.cancel",
            fallback: "Cancel"
        ))
        return alert
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    // MARK: - Maintenance

    private func installMaintenanceTimer() {
        maintenanceTimer?.invalidate()
        let timer = Timer(timeInterval: Self.maintenanceInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isTerminating else { return }
                self.runMaintenanceInBackground()
            }
        }
        timer.tolerance = Self.maintenanceTolerance
        RunLoop.main.add(timer, forMode: .common)
        maintenanceTimer = timer
    }

    private func runMaintenanceInBackground() {
        maintenanceTask?.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self, !self.isTerminating, !Task.isCancelled else { return }
            _ = await self.runMaintenance()
        }
        maintenanceTask = task
    }

    @discardableResult
    func runMaintenance() async -> Int {
        guard !isTerminating, !Task.isCancelled, !settings.hasUnreadableConfig else {
            return 0
        }
        let store = historyStore
        let config = settings.config
        let previewDirectory = previewDirectoryURL
        let work = Task.detached(priority: .utility) { () -> Int in
            guard !Task.isCancelled else {
                return 0
            }
            let pruned = (try? store.applyRetention(config: config)) ?? 0
            guard !Task.isCancelled else {
                return pruned
            }
            _ = store.cleanupOrphanBlobs()
            _ = SystemImageAnnotator.cleanupStalePreviews(in: previewDirectory)
            return pruned
        }
        let removed = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !isTerminating, !Task.isCancelled else {
            return removed
        }
        if removed > 0 {
            historyViewModel.reloadItems()
            settings.refreshHistoryStatus()
        }
        return removed
    }

    // MARK: - Updater startup

    func scheduleUpdaterStartup(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        guard !isTerminating, updater == nil, updaterStartup == nil else {
            return
        }
        if environment[Self.disableUpdaterEnvironmentKey] == "1" {
            return
        }
        switch Self.updaterConfigurationStatus(info: info) {
        case .unconfigured:
            return
        case .invalid:
            updates.startupFailed()
            return
        case .valid:
            break
        }

        updates.beginPreparing()
        let id = UUID()
        updaterStartupID = id
        let task = scheduleUpdater { [weak self] in
            guard let self, !self.isTerminating, self.updaterStartupID == id else {
                return
            }
            self.updaterStartupID = nil
            self.updaterStartup = nil
            let service = self.makeUpdater { [weak self] report in
                guard let self, !self.isTerminating else { return }
                self.updates.handle(report)
            }
            do {
                try service.start()
                self.updater = service
                self.updates.attach(service)
            } catch {
                self.updates.startupFailed()
            }
        }
        if updaterStartupID == id {
            updaterStartup = task
        }
    }

    private func cancelUpdaterStartup() {
        updaterStartupID = nil
        updaterStartup?.cancel()
        updaterStartup = nil
    }

    static func updaterConfigurationStatus(info: [String: Any]) -> UpdaterConfigurationStatus {
        let rawFeedURL = info["SUFeedURL"]
        let rawPublicKey = info["SUPublicEDKey"]

        if rawFeedURL == nil && rawPublicKey == nil {
            return .unconfigured
        }

        guard let feedURL = rawFeedURL as? String,
              let publicKey = rawPublicKey as? String,
              isValidFeedURL(feedURL),
              isValidEdDSAPublicKey(publicKey) else {
            return .invalid
        }

        return .valid
    }

    private static func isValidFeedURL(_ rawValue: String) -> Bool {
        guard !rawValue.isEmpty,
              rawValue.unicodeScalars.allSatisfy({
                  !CharacterSet.whitespacesAndNewlines.contains($0) &&
                  !CharacterSet.controlCharacters.contains($0)
              }),
              let components = URLComponents(string: rawValue),
              components.url != nil,
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host,
              !host.isEmpty else {
            return false
        }

        let normalizedHost = host.lowercased()
        let trimmedHost = normalizedHost.hasSuffix(".")
            ? String(normalizedHost.dropLast())
            : normalizedHost
        let labels = trimmedHost.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              labels.allSatisfy({ !$0.isEmpty }),
              trimmedHost != "localhost",
              !trimmedHost.hasSuffix(".localhost") else {
            return false
        }
        return true
    }

    private static func isValidEdDSAPublicKey(_ rawValue: String) -> Bool {
        guard let keyData = Data(base64Encoded: rawValue),
              keyData.count == 32 else {
            return false
        }
        return true
    }
}

@MainActor
private final class ShutdownTimeoutGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var operationTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?

    init(continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func finish() {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        operationTask?.cancel()
        operationTask = nil
        continuation.resume()
    }
}
