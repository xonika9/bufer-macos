import AppKit
import BuferCore
import Foundation
import XCTest
@testable import Bufer

final class SettingsViewModelTests: TemporaryDirectoryTestCase {
    // MARK: - Initialization

    @MainActor
    func testLoadsPersistedConfigAndSyncsRuntimeState() throws {
        let directory = try makeDirectory()
        let customHotkey = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x0B,
                carbonModifiers: HotkeyDescriptor.commandKey
            )
        )
        let excluded = [ExcludedApp(bundleIdentifier: "com.example.Custom", displayName: "Custom")]
        let config = BuferConfig(
            isTrackingPaused: true,
            hotkey: customHotkey,
            historyLimit: .items200,
            retentionPeriod: .ninetyDays,
            excludedApps: excluded,
            appearanceMode: .dark
        )
        let sut = try makeSUT(
            directory: directory,
            initialConfig: config,
            trustInitially: true,
            startMonitor: true
        )
        defer { sut.monitor.stop() }

        XCTAssertEqual(sut.model.config, config)
        XCTAssertTrue(sut.model.isTrackingPaused)
        XCTAssertEqual(sut.model.hotkey, customHotkey)
        XCTAssertEqual(sut.model.hotkeyState, .registered(customHotkey))
        XCTAssertEqual(sut.model.historyLimit, .items200)
        XCTAssertEqual(sut.model.retentionPeriod, .ninetyDays)
        XCTAssertEqual(sut.model.excludedApps, excluded)
        XCTAssertEqual(sut.model.appearance, .dark)
        XCTAssertTrue(sut.model.isAccessibilityGranted)
        XCTAssertEqual(sut.trust.checkCount, 1)
        XCTAssertEqual(sut.registrar.registerRequests, [customHotkey])
        XCTAssertEqual(sut.monitor.config, config)
        XCTAssertTrue(sut.monitor.isPaused)
        XCTAssertFalse(sut.monitor.isRunning)
        XCTAssertEqual(sut.model.pasteboardAccessState, .allowed)
    }

    @MainActor
    func testSetPanelOriginPersistsAndSurvivesOtherSettingsUpdates() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }

        XCTAssertNil(sut.configStore.load().panelOrigin)
        sut.model.setPanelOrigin(PanelOrigin(x: 245, y: 311))
        XCTAssertEqual(sut.model.config.panelOrigin, PanelOrigin(x: 245, y: 311))
        XCTAssertEqual(sut.configStore.load().panelOrigin, PanelOrigin(x: 245, y: 311))

        sut.model.setAppearance(.dark)
        XCTAssertEqual(sut.configStore.load().appearanceMode, .dark)
        XCTAssertEqual(sut.configStore.load().panelOrigin, PanelOrigin(x: 245, y: 311))

        sut.model.setPanelOrigin(nil)
        XCTAssertNil(sut.configStore.load().panelOrigin)
    }

    @MainActor
    func testFetchLinkPreviewsDefaultsTruePersistsAndNotifies() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        var changes: [Bool] = []
        sut.model.onFetchLinkPreviewsChanged = { changes.append($0) }

        XCTAssertTrue(sut.model.fetchLinkPreviews)
        XCTAssertTrue(sut.configStore.load().fetchLinkPreviews)

        sut.model.setFetchLinkPreviews(false)
        XCTAssertFalse(sut.model.fetchLinkPreviews)
        XCTAssertFalse(sut.model.config.fetchLinkPreviews)
        XCTAssertFalse(sut.configStore.load().fetchLinkPreviews)
        XCTAssertEqual(changes, [false])

        sut.model.setFetchLinkPreviews(false)
        XCTAssertEqual(changes, [false])

        sut.model.setFetchLinkPreviews(true)
        XCTAssertTrue(sut.model.fetchLinkPreviews)
        XCTAssertTrue(sut.configStore.load().fetchLinkPreviews)
        XCTAssertEqual(changes, [false, true])
    }

    // MARK: - Tracking

    @MainActor
    func testTrackingPauseTogglePersistsSyncsMonitorAndNotifies() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory, startMonitor: true)
        defer { sut.monitor.stop() }
        var pausedCallbacks: [Bool] = []
        sut.model.onTrackingPausedChanged = { pausedCallbacks.append($0) }

        XCTAssertFalse(sut.model.isTrackingPaused)
        XCTAssertTrue(sut.monitor.isRunning)

        sut.model.setTrackingPaused(true)
        XCTAssertTrue(sut.model.isTrackingPaused)
        XCTAssertTrue(sut.configStore.load().isTrackingPaused)
        XCTAssertTrue(sut.model.config.isTrackingPaused)
        XCTAssertTrue(sut.monitor.isPaused)
        XCTAssertFalse(sut.monitor.isRunning)
        XCTAssertEqual(pausedCallbacks, [true])

        sut.model.setTrackingPaused(true)
        XCTAssertEqual(pausedCallbacks, [true])

        sut.model.toggleTrackingPause()
        XCTAssertFalse(sut.model.isTrackingPaused)
        XCTAssertFalse(sut.configStore.load().isTrackingPaused)
        XCTAssertFalse(sut.monitor.isPaused)
        XCTAssertTrue(sut.monitor.isRunning)
        XCTAssertEqual(pausedCallbacks, [true, false])
    }

    @MainActor
    func testPasteboardAccessStateTracksMonitorAndRefreshPermissions() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(
            directory: directory,
            accessBehavior: .alwaysDeny,
            trustInitially: false,
            startMonitor: true
        )
        defer { sut.monitor.stop() }
        XCTAssertEqual(sut.monitor.accessState, .denied)
        XCTAssertEqual(sut.model.pasteboardAccessState, .denied)
        XCTAssertTrue(sut.model.pasteboardAccessNeedsAttention)
        XCTAssertFalse(sut.model.isAccessibilityGranted)

        sut.reader.changeCount = 1
        sut.monitor.pollOnce()
        XCTAssertEqual(sut.monitor.accessState, .denied)
        XCTAssertEqual(sut.model.pasteboardAccessState, .denied)
        XCTAssertTrue(sut.model.pasteboardAccessNeedsAttention)

        sut.reader.accessBehavior = .ask
        sut.reader.changeCount = 2
        sut.monitor.pollOnce()
        XCTAssertEqual(sut.model.pasteboardAccessState, .requiresApproval)
        XCTAssertTrue(sut.model.pasteboardAccessNeedsAttention)

        sut.trust.trusted = true
        sut.model.refreshPermissions()
        XCTAssertTrue(sut.model.isAccessibilityGranted)
        XCTAssertEqual(sut.model.pasteboardAccessState, .requiresApproval)
        XCTAssertEqual(sut.trust.checkCount, 2)

        sut.reader.accessBehavior = .default
        sut.model.refreshPermissions()
        XCTAssertEqual(sut.monitor.accessState, .allowed)
        XCTAssertEqual(sut.model.pasteboardAccessState, .allowed)
        XCTAssertFalse(sut.model.pasteboardAccessNeedsAttention)
    }

    // MARK: - Global shortcut

    @MainActor
    func testUpdateHotkeyRegistersPersistsAndReportsSuccess() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x00,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.shiftKey
            )
        )

        sut.model.updateHotkey(custom)

        XCTAssertEqual(sut.model.hotkey, custom)
        XCTAssertEqual(sut.model.hotkeyState, .registered(custom))
        XCTAssertEqual(sut.model.config.hotkey, custom)
        XCTAssertEqual(sut.configStore.load().hotkey, custom)
        XCTAssertEqual(sut.registrar.registerRequests.last, custom)
        XCTAssertFalse(sut.model.hotkeyStatusIsError)
        XCTAssertTrue(sut.model.hotkeyStatusMessage?.contains(custom.displayString) == true)
    }

    @MainActor
    func testUpdateHotkeyConflictKeepsPreviousShortcutAndSurfacesError() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x01,
                carbonModifiers: HotkeyDescriptor.controlKey | HotkeyDescriptor.optionKey
            )
        )
        sut.registrar.registerStatuses = [OSStatus(-9878)]

        sut.model.updateHotkey(custom)

        XCTAssertEqual(sut.model.hotkeyState, .conflict(custom))
        XCTAssertEqual(sut.model.hotkey, .default)
        XCTAssertEqual(sut.model.config.hotkey, .default)
        XCTAssertEqual(sut.configStore.load().hotkey, .default)
        XCTAssertEqual(sut.hotkeyManager.activeDescriptor, .default)
        XCTAssertTrue(sut.model.hotkeyStatusIsError)
        XCTAssertFalse(sut.model.hotkeyStatusMessage?.isEmpty ?? true)
    }

    @MainActor
    func testUpdateHotkeyDisallowedAndFailedStatesSurfaceGuidance() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let disallowed = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x02,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.shiftKey
            )
        )
        let failed = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x03,
                carbonModifiers: HotkeyDescriptor.optionKey
            )
        )

        sut.registrar.registerStatuses = [OSStatus(-9868)]
        sut.model.updateHotkey(disallowed)
        XCTAssertEqual(sut.model.hotkeyState, .disallowedBySystem(disallowed))
        XCTAssertEqual(sut.model.hotkey, .default)
        XCTAssertTrue(sut.model.hotkeyStatusIsError)
        XCTAssertFalse(sut.model.hotkeyStatusMessage?.isEmpty ?? true)

        sut.registrar.registerStatuses = [OSStatus(-50)]
        sut.model.updateHotkey(failed)
        XCTAssertEqual(sut.model.hotkeyState, .failed(failed, OSStatus(-50)))
        XCTAssertEqual(sut.model.hotkey, .default)
        XCTAssertTrue(sut.model.hotkeyStatusIsError)
        XCTAssertFalse(sut.model.hotkeyStatusMessage?.isEmpty ?? true)
        XCTAssertEqual(sut.configStore.load().hotkey, .default)
    }

    @MainActor
    func testResetHotkeyToDefaultRestoresAndPersistsDefault() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x0B,
                carbonModifiers: HotkeyDescriptor.commandKey
            )
        )
        sut.model.updateHotkey(custom)
        XCTAssertEqual(sut.model.hotkey, custom)

        sut.model.resetHotkeyToDefault()
        XCTAssertEqual(sut.model.hotkey, .default)
        XCTAssertEqual(sut.model.hotkeyState, .registered(.default))
        XCTAssertEqual(sut.model.config.hotkey, .default)
        XCTAssertEqual(sut.configStore.load().hotkey, .default)

        let registrationCount = sut.registrar.registerRequests.count
        sut.model.resetHotkeyToDefault()
        XCTAssertEqual(sut.registrar.registerRequests.count, registrationCount)
    }

    // MARK: - History and storage

    @MainActor
    func testSetHistoryLimitPersistsAndPrunesImmediately() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let base = Date().addingTimeInterval(-3600)
        for index in 0..<105 {
            try sut.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "item-\(index)"),
                config: .default,
                now: base.addingTimeInterval(TimeInterval(index))
            )
        }
        XCTAssertEqual(sut.historyStore.itemCount, 105)

        sut.model.setHistoryLimit(.items100)

        XCTAssertEqual(sut.model.historyLimit, .items100)
        XCTAssertEqual(sut.model.config.historyLimit, .items100)
        XCTAssertEqual(sut.configStore.load().historyLimit, .items100)
        XCTAssertEqual(sut.historyStore.itemCount, 100)
        XCTAssertNil(sut.historyStore.items.first(where: { $0.plainText == "item-0" }))
        XCTAssertNotNil(sut.historyStore.items.first(where: { $0.plainText == "item-104" }))
    }

    @MainActor
    func testSetRetentionPeriodPersistsAndPrunesExpiredItems() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let foreverConfig = BuferConfig(
            historyLimit: .items1000,
            retentionPeriod: .forever
        )
        try sut.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "old"),
            config: foreverConfig,
            now: Date().addingTimeInterval(-40 * 24 * 60 * 60)
        )
        try sut.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "recent"),
            config: foreverConfig,
            now: Date()
        )
        XCTAssertEqual(sut.historyStore.itemCount, 2)

        sut.model.setRetentionPeriod(.sevenDays)

        XCTAssertEqual(sut.model.retentionPeriod, .sevenDays)
        XCTAssertEqual(sut.model.config.retentionPeriod, .sevenDays)
        XCTAssertEqual(sut.configStore.load().retentionPeriod, .sevenDays)
        XCTAssertEqual(sut.historyStore.items.map(\.plainText), ["recent"])
    }

    @MainActor
    func testClearUnpinnedHistoryPreservesPinnedAndNotifies() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let now = Date()
        let pinned = try XCTUnwrap(
            try sut.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "pinned"),
                config: .default,
                now: now
            )
        )
        try sut.historyStore.togglePin(id: pinned.id, now: now)
        try sut.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "one"),
            config: .default,
            now: now.addingTimeInterval(1)
        )
        try sut.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "two"),
            config: .default,
            now: now.addingTimeInterval(2)
        )
        XCTAssertEqual(sut.historyStore.itemCount, 3)

        var clearedCount = 0
        sut.model.onHistoryCleared = { clearedCount += 1 }

        let removed = sut.model.clearUnpinnedHistory()

        XCTAssertEqual(removed, 2)
        XCTAssertEqual(clearedCount, 1)
        XCTAssertEqual(sut.historyStore.items.map(\.id), [pinned.id])
        XCTAssertEqual(sut.historyStore.items.first?.isPinned, true)
    }

    // MARK: - Excluded applications

    @MainActor
    func testExcludedAppsAddDedupeRemoveAndReset() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        let initialCount = sut.model.excludedApps.count
        XCTAssertEqual(initialCount, BuferConfig.defaultExcludedApps.count)

        XCTAssertTrue(sut.model.addExcludedApp(bundleIdentifier: "com.example.Bank", displayName: "Bank"))
        XCTAssertEqual(sut.model.excludedApps.count, initialCount + 1)
        XCTAssertEqual(
            sut.model.excludedApps.last,
            ExcludedApp(bundleIdentifier: "com.example.Bank", displayName: "Bank")
        )
        XCTAssertEqual(sut.configStore.load().excludedApps, sut.model.excludedApps)
        XCTAssertEqual(sut.monitor.config.excludedApps, sut.model.excludedApps)
        XCTAssertNil(sut.model.excludedAppErrorMessage)

        XCTAssertFalse(sut.model.addExcludedApp(bundleIdentifier: "COM.EXAMPLE.BANK", displayName: "Bank Copy"))
        XCTAssertEqual(sut.model.excludedApps.count, initialCount + 1)
        XCTAssertNotNil(sut.model.excludedAppErrorMessage)

        XCTAssertFalse(sut.model.addExcludedApp(bundleIdentifier: "  com.example.bank  ", displayName: "Spaced"))
        XCTAssertEqual(sut.model.excludedApps.count, initialCount + 1)

        XCTAssertFalse(sut.model.addExcludedApp(bundleIdentifier: "   ", displayName: "Empty"))
        XCTAssertEqual(sut.model.excludedApps.count, initialCount + 1)

        XCTAssertTrue(sut.model.addExcludedApp(bundleIdentifier: "com.example.Mail", displayName: "  Mail  "))
        XCTAssertNil(sut.model.excludedAppErrorMessage)
        XCTAssertEqual(
            sut.model.excludedApps.last,
            ExcludedApp(bundleIdentifier: "com.example.Mail", displayName: "Mail")
        )

        sut.model.removeExcludedApp(bundleIdentifier: "COM.EXAMPLE.BANK")
        XCTAssertFalse(sut.model.excludedApps.contains(where: {
            $0.bundleIdentifier.lowercased() == "com.example.bank"
        }))
        XCTAssertEqual(sut.configStore.load().excludedApps, sut.model.excludedApps)
        XCTAssertEqual(sut.monitor.config.excludedApps, sut.model.excludedApps)

        sut.model.removeExcludedApp(bundleIdentifier: "com.apple.keychainaccess")
        XCTAssertEqual(sut.model.excludedApps.count, initialCount)
        sut.model.resetExcludedAppsToDefault()
        XCTAssertEqual(sut.model.excludedApps, BuferConfig.defaultExcludedApps)
        XCTAssertEqual(sut.configStore.load().excludedApps, BuferConfig.defaultExcludedApps)
        XCTAssertEqual(sut.monitor.config.excludedApps, BuferConfig.defaultExcludedApps)
    }

    // MARK: - Appearance

    @MainActor
    func testAppearanceChangePersistsNotifiesAndMapsAllModes() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        var changes: [AppearanceMode] = []
        sut.model.onAppearanceChanged = { changes.append($0) }

        XCTAssertEqual(sut.model.appearance, .system)
        XCTAssertNil(AppearanceMode.system.preferredColorScheme)
        XCTAssertNil(AppearanceMode.system.nsAppearance)
        XCTAssertEqual(AppearanceMode.light.preferredColorScheme, .light)
        XCTAssertEqual(AppearanceMode.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppearanceMode.dark.preferredColorScheme, .dark)
        XCTAssertEqual(AppearanceMode.dark.nsAppearance?.name, .darkAqua)

        sut.model.setAppearance(.dark)
        XCTAssertEqual(sut.model.appearance, .dark)
        XCTAssertEqual(sut.model.config.appearanceMode, .dark)
        XCTAssertEqual(sut.configStore.load().appearanceMode, .dark)
        XCTAssertEqual(changes, [.dark])

        sut.model.setAppearance(.dark)
        XCTAssertEqual(changes, [.dark])

        sut.model.setAppearance(.light)
        XCTAssertEqual(sut.model.appearance, .light)
        XCTAssertEqual(sut.configStore.load().appearanceMode, .light)
        XCTAssertEqual(changes, [.dark, .light])

        sut.model.setAppearance(.system)
        XCTAssertEqual(sut.model.appearance, .system)
        XCTAssertEqual(sut.configStore.load().appearanceMode, .system)
        XCTAssertEqual(changes, [.dark, .light, .system])
    }

    // MARK: - Permissions

    @MainActor
    func testAccessibilityRefreshAndOpeningSystemSettings() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory, trustInitially: false)
        defer { sut.monitor.stop() }
        XCTAssertFalse(sut.model.isAccessibilityGranted)
        XCTAssertEqual(sut.trust.checkCount, 1)
        XCTAssertTrue(sut.opener.openedURLs.isEmpty)

        sut.trust.trusted = true
        sut.model.refreshPermissions()
        XCTAssertTrue(sut.model.isAccessibilityGranted)
        XCTAssertEqual(sut.trust.checkCount, 2)

        sut.trust.trusted = false
        sut.model.refreshPermissions()
        XCTAssertFalse(sut.model.isAccessibilityGranted)
        XCTAssertEqual(sut.trust.checkCount, 3)

        sut.model.openAccessibilitySettings()
        XCTAssertEqual(sut.opener.openedURLs, [AccessibilitySettingsLink.url])
        XCTAssertEqual(
            sut.opener.openedURLs.first?.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
    }

    // MARK: - Launch at Login

    @MainActor
    func testLaunchAtLoginStatusToggleErrorAndSettingsOpener() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory, loginStatus: .disabled)
        defer { sut.monitor.stop() }
        XCTAssertEqual(sut.model.loginItemStatus, .disabled)
        XCTAssertFalse(sut.model.launchAtLogin)
        XCTAssertTrue(sut.model.canLaunchAtLogin)

        sut.model.setLaunchAtLogin(true)
        XCTAssertEqual(sut.loginService.registerCount, 1)
        XCTAssertEqual(sut.model.loginItemStatus, .enabled)
        XCTAssertTrue(sut.model.launchAtLogin)
        XCTAssertNil(sut.model.loginItemErrorMessage)

        sut.model.setLaunchAtLogin(false)
        XCTAssertEqual(sut.loginService.unregisterCount, 1)
        XCTAssertEqual(sut.model.loginItemStatus, .disabled)
        XCTAssertFalse(sut.model.launchAtLogin)

        sut.loginService.status = .requiresApproval
        sut.model.refreshLoginItemStatus()
        XCTAssertEqual(sut.model.loginItemStatus, .requiresApproval)
        XCTAssertTrue(sut.model.loginItemRequiresApproval)
        XCTAssertTrue(sut.model.launchAtLogin)

        sut.model.openLoginItemSettings()
        XCTAssertEqual(sut.loginService.openSettingsCount, 1)

        sut.loginService.status = .unavailable
        sut.model.refreshLoginItemStatus()
        XCTAssertEqual(sut.model.loginItemStatus, .unavailable)
        XCTAssertFalse(sut.model.canLaunchAtLogin)

        sut.loginService.status = .disabled
        sut.model.refreshLoginItemStatus()
        sut.loginService.registerError = LoginItemError.applicationMustBeInstalled
        sut.model.setLaunchAtLogin(true)
        XCTAssertEqual(sut.model.loginItemStatus, .disabled)
        XCTAssertFalse(sut.model.launchAtLogin)
        XCTAssertFalse(sut.model.loginItemErrorMessage?.isEmpty ?? true)

        let rawDetail = "Raw failure at /private/example/secret"
        sut.loginService.registerError = NSError(
            domain: "SettingsTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: rawDetail]
        )
        sut.model.setLaunchAtLogin(true)
        XCTAssertEqual(sut.model.loginItemStatus, .disabled)
        let genericMessage = try XCTUnwrap(sut.model.loginItemErrorMessage)
        XCTAssertFalse(genericMessage.isEmpty)
        XCTAssertFalse(genericMessage.contains(rawDetail))
        XCTAssertFalse(genericMessage.contains("/private/example"))

        sut.loginService.registerError = nil
        sut.model.setLaunchAtLogin(true)
        XCTAssertEqual(sut.model.loginItemStatus, .enabled)
        XCTAssertTrue(sut.model.launchAtLogin)
        XCTAssertNil(sut.model.loginItemErrorMessage)
    }

    // MARK: - Updates

    @MainActor
    func testSparkleUpdateAvailabilityAndCheckFlow() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        XCTAssertTrue(sut.model.updates.isAvailable)
        XCTAssertTrue(sut.model.canCheckForUpdates)
        XCTAssertEqual(sut.model.updates.state, .idle)

        sut.model.checkForUpdates()
        XCTAssertEqual(sut.checker.checkCount, 1)
        XCTAssertEqual(sut.model.updates.state, .checking)
        XCTAssertFalse(sut.model.canCheckForUpdates)

        sut.model.checkForUpdates()
        XCTAssertEqual(sut.checker.checkCount, 1)

        sut.model.updates.handle(.foundUpdate(version: "26.12.20.1"))
        XCTAssertEqual(sut.model.updates.state, .available(version: "26.12.20.1"))
        XCTAssertTrue(sut.model.canCheckForUpdates)

        sut.model.checkForUpdates()
        XCTAssertEqual(sut.checker.checkCount, 2)
        sut.model.updates.handle(.noUpdateFound)
        XCTAssertEqual(sut.model.updates.state, .upToDate)
        XCTAssertTrue(sut.model.canCheckForUpdates)

        sut.model.checkForUpdates()
        sut.model.updates.handle(.failed(message: "Update check failed"))
        XCTAssertEqual(sut.model.updates.state, .failed("Update check failed"))
        XCTAssertTrue(sut.model.canCheckForUpdates)
    }

    // MARK: - Persistence failures

    @MainActor
    func testPersistenceFailureShowsGenericErrorWithoutLeakingPaths() throws {
        let directory = try makeDirectory()
        let blockerURL = directory.appendingPathComponent("blocker", isDirectory: false)
        try Data("not a directory".utf8).write(to: blockerURL)
        let invalidStore = BuferConfigStore(
            fileURL: blockerURL.appendingPathComponent("config.json", isDirectory: false)
        )
        let sut = try makeSUT(directory: directory, configStore: invalidStore)
        defer { sut.monitor.stop() }
        var appearanceCallbacks: [AppearanceMode] = []
        sut.model.onAppearanceChanged = { appearanceCallbacks.append($0) }

        XCTAssertTrue(sut.model.hasUnreadableConfig)
        XCTAssertTrue(sut.model.isTrackingPaused)
        XCTAssertTrue(sut.monitor.isPaused)
        let loadMessage = try XCTUnwrap(sut.model.configErrorMessage)
        XCTAssertFalse(loadMessage.contains(directory.path))
        XCTAssertFalse(loadMessage.contains("blocker"))

        sut.model.setTrackingPaused(false)
        XCTAssertTrue(sut.model.isTrackingPaused)
        XCTAssertTrue(sut.monitor.isPaused)
        XCTAssertTrue(sut.model.config.isTrackingPaused)
        let message = try XCTUnwrap(sut.model.configErrorMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertNotEqual(message, loadMessage)
        XCTAssertFalse(message.contains(directory.path))
        XCTAssertFalse(message.contains("blocker"))

        sut.model.setAppearance(.dark)
        XCTAssertEqual(sut.model.appearance, .system)
        XCTAssertEqual(appearanceCallbacks, [])

        XCTAssertFalse(sut.model.addExcludedApp(bundleIdentifier: "com.example.Bank", displayName: "Bank"))
        XCTAssertFalse(sut.model.excludedApps.contains(where: {
            $0.bundleIdentifier == "com.example.Bank"
        }))
    }

    @MainActor
    func testUpdateHotkeyRollsBackWhenPersistenceFails() throws {
        let directory = try makeDirectory()
        let blockerURL = directory.appendingPathComponent("blocker", isDirectory: false)
        try Data("not a directory".utf8).write(to: blockerURL)
        let invalidStore = BuferConfigStore(
            fileURL: blockerURL.appendingPathComponent("config.json", isDirectory: false)
        )
        let sut = try makeSUT(directory: directory, configStore: invalidStore)
        defer { sut.monitor.stop() }

        XCTAssertEqual(sut.model.hotkey, .default)
        XCTAssertEqual(sut.hotkeyManager.activeDescriptor, .default)
        XCTAssertEqual(sut.model.hotkeyState, .registered(.default))

        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x00,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.shiftKey
            )
        )
        sut.model.updateHotkey(custom)

        XCTAssertEqual(sut.model.hotkey, .default)
        XCTAssertEqual(sut.model.config.hotkey, .default)
        XCTAssertEqual(sut.hotkeyManager.activeDescriptor, .default)
        XCTAssertEqual(sut.model.hotkeyState, .registered(.default))
        XCTAssertEqual(sut.registrar.registerRequests, [.default, custom, .default])
        XCTAssertNotNil(sut.model.configErrorMessage)
    }

    @MainActor
    func testIsRecordingShortcutSuppressesGlobalHotkeyTrigger() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let historyStore = HistoryStore(
            directoryURL: directory.appendingPathComponent("history", isDirectory: true)
        )
        let configStore = BuferConfigStore(
            fileURL: directory.appendingPathComponent("config/config.json", isDirectory: false)
        )
        try configStore.save(.default)

        let monitor = ClipboardMonitor(
            reader: TestPasteboardReader(),
            frontmostAppProvider: TestFrontmostAppProvider(),
            store: historyStore,
            config: .default
        )
        let registrar = SettingsHotkeyRegistrar()
        let hotkeyManager = HotkeyManager(
            registrar: registrar,
            notificationCenter: NotificationCenter(),
            wakeNotificationName: Notification.Name("BuferSettingsTests.recordingWake")
        )
        let delegate = AppDelegate(
            configStore: configStore,
            historyStore: historyStore,
            clipboardMonitor: monitor,
            hotkeyManager: hotkeyManager,
            updates: UpdateViewModel(installedVersion: "26.12.19.1", canonicalVersion: "26.12.19.1"),
            accessibilityChecker: TestAccessibilityTrustChecker(),
            urlOpener: TestURLOpener(),
            loginItem: LoginItemController(service: SettingsLoginItemServiceStub()),
            environment: [
                AppDelegate.disableUpdaterEnvironmentKey: "1",
                AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
            ],
            makeUpdater: { _ in SettingsNoOpUpdater() }
        )
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }

        let activeID = try XCTUnwrap(registrar.activeIDs.last)
        delegate.popover.animates = false
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 160, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        let anchorView = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 120))
        anchorWindow.contentView = anchorView
        anchorWindow.orderFront(nil)
        defer { anchorWindow.close() }

        delegate.showSettings()
        delegate.popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertFalse(delegate.panelController.isVisible)

        delegate.settings.setRecordingShortcut(true)
        XCTAssertTrue(delegate.settings.isRecordingShortcut)
        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertFalse(delegate.panelController.isVisible)

        delegate.settings.setRecordingShortcut(false)
        XCTAssertFalse(delegate.settings.isRecordingShortcut)
        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertTrue(delegate.panelController.isVisible)
    }

    // MARK: - Navigation

    @MainActor
    func testOpenHistoryInvokesCallback() throws {
        let directory = try makeDirectory()
        let sut = try makeSUT(directory: directory)
        defer { sut.monitor.stop() }
        var openCount = 0
        sut.model.onOpenHistory = { openCount += 1 }

        sut.model.openHistory()

        XCTAssertEqual(openCount, 1)
    }

    // MARK: - Helpers

    @MainActor
    private func makeDirectory() throws -> URL {
        try super.makeDirectory(prefix: "BuferSettingsTests")
    }

    @MainActor
    private func makeSUT(
        directory: URL,
        initialConfig: BuferConfig? = nil,
        configStore: BuferConfigStore? = nil,
        accessBehavior: NSPasteboard.AccessBehavior = .alwaysAllow,
        trustInitially: Bool = true,
        loginStatus: LoginItemController.Status = .disabled,
        startMonitor: Bool = false
    ) throws -> SettingsSUT {
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        let store = configStore ?? BuferConfigStore(
            fileURL: configDirectory.appendingPathComponent("config.json", isDirectory: false)
        )
        if let initialConfig, configStore == nil {
            try store.save(initialConfig)
        }

        let historyStore = HistoryStore(directoryURL: historyDirectory)
        let reader = TestPasteboardReader()
        reader.accessBehavior = accessBehavior
        let appProvider = TestFrontmostAppProvider()
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: appProvider,
            store: historyStore,
            config: .default
        )
        if startMonitor {
            monitor.start()
        }

        let registrar = SettingsHotkeyRegistrar()
        let hotkeyManager = HotkeyManager(
            registrar: registrar,
            notificationCenter: NotificationCenter(),
            wakeNotificationName: Notification.Name("BuferSettingsTests.wake")
        )
        let trust = TestAccessibilityTrustChecker(trusted: trustInitially)
        let opener = TestURLOpener()
        let loginService = SettingsLoginItemServiceStub()
        loginService.status = loginStatus
        let loginItem = LoginItemController(service: loginService)
        let updates = UpdateViewModel(
            installedVersion: "26.12.19.1",
            canonicalVersion: "26.12.19.1"
        )
        let checker = SettingsUpdateCheckerStub()
        updates.attach(checker)

        let model = SettingsViewModel(
            configStore: store,
            historyStore: historyStore,
            monitor: monitor,
            hotkeyManager: hotkeyManager,
            accessibilityChecker: trust,
            urlOpener: opener,
            loginItem: loginItem,
            updates: updates
        )

        return SettingsSUT(
            model: model,
            monitor: monitor,
            historyStore: historyStore,
            configStore: store,
            hotkeyManager: hotkeyManager,
            registrar: registrar,
            loginService: loginService,
            loginItem: loginItem,
            trust: trust,
            opener: opener,
            updates: updates,
            checker: checker,
            reader: reader,
            appProvider: appProvider
        )
    }
}

@MainActor
final class ShortcutRecorderViewTests: XCTestCase {
    private func keyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    func testEscapeCancelsRecording() throws {
        let event = try keyEvent(keyCode: ShortcutRecorderView.escapeKeyCode, modifiers: [])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: event), .cancel)
    }

    func testModifierOnlyKeyIsIgnored() throws {
        let event = try keyEvent(keyCode: 0x3A, modifiers: [.option])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: event), .ignore)
    }

    func testBareAndShiftOnlyKeysAreRejected() throws {
        let unmodified = try keyEvent(keyCode: 0x09, modifiers: [])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: unmodified), .reject)

        let shiftOnly = try keyEvent(keyCode: 0x09, modifiers: [.shift])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: shiftOnly), .reject)
    }

    func testRequiredModifierCombinationIsAccepted() throws {
        let optionV = try keyEvent(keyCode: 0x09, modifiers: [.option])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: optionV), .record(.default))

        let commandShiftA = try keyEvent(keyCode: 0x00, modifiers: [.command, .shift])
        let expected = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x00,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.shiftKey
            )
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(for: commandShiftA),
            .record(expected)
        )
    }
}

// MARK: - Stubs

@MainActor
private struct SettingsSUT {
    let model: SettingsViewModel
    let monitor: ClipboardMonitor
    let historyStore: HistoryStore
    let configStore: BuferConfigStore
    let hotkeyManager: HotkeyManager
    let registrar: SettingsHotkeyRegistrar
    let loginService: SettingsLoginItemServiceStub
    let loginItem: LoginItemController
    let trust: TestAccessibilityTrustChecker
    let opener: TestURLOpener
    let updates: UpdateViewModel
    let checker: SettingsUpdateCheckerStub
    let reader: TestPasteboardReader
    let appProvider: TestFrontmostAppProvider
}

@MainActor
private final class SettingsHotkeyRegistrar: HotkeyRegistrar {
    var registerStatuses: [OSStatus] = []
    var installStatus: OSStatus = noErr
    private(set) var registerRequests: [HotkeyDescriptor] = []
    private(set) var activeIDs: [UInt32] = []

    func installEventHandler(onPress: @escaping @Sendable (UInt32) -> Void) -> OSStatus {
        _ = onPress
        return installStatus
    }

    func registerHotKey(descriptor: HotkeyDescriptor, id: UInt32) -> OSStatus {
        registerRequests.append(descriptor)
        let status = registerStatuses.isEmpty ? noErr : registerStatuses.removeFirst()
        if status == noErr {
            activeIDs.append(id)
        }
        return status
    }

    func unregisterHotKey(id: UInt32) {
        activeIDs.removeAll { $0 == id }
    }

    func removeEventHandler() {
        activeIDs.removeAll()
    }
}

@MainActor
private final class SettingsLoginItemServiceStub: LoginItemServicing {
    var status: LoginItemController.Status = .disabled
    var registerError: Error?
    var unregisterError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    func register() throws {
        registerCount += 1
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError {
            throw unregisterError
        }
        status = .disabled
    }

    func openSystemSettings() {
        openSettingsCount += 1
    }
}

@MainActor
private final class SettingsUpdateCheckerStub: UpdateChecking {
    var canCheckForUpdates = true
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}

@MainActor
private final class SettingsNoOpUpdater: UpdaterStarting {
    var canCheckForUpdates = false
    func start() throws {}
    func checkForUpdates() {}
}
