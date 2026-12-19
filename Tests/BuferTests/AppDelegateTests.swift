import AppKit
import BuferCore
import Foundation
import XCTest
@testable import Bufer

@MainActor
final class AppDelegateTests: XCTestCase {
    // MARK: - Status item routing

    func testStatusItemClickActionRouting() throws {
        let cases: [(NSEvent?, AppDelegate.StatusItemClickAction)] = [
            (nil, .togglePopover),
            (try makeMouseEvent(type: .leftMouseUp, modifiers: []), .togglePopover),
            (try makeMouseEvent(type: .rightMouseUp, modifiers: []), .showContextMenu),
            (try makeMouseEvent(type: .leftMouseUp, modifiers: [.control]), .showContextMenu)
        ]
        for (event, expected) in cases {
            XCTAssertEqual(AppDelegate.statusItemClickAction(for: event), expected)
        }
    }

    // MARK: - Main menu

    func testMainMenuContainsSettingsQuitAndStandardEditShortcuts() throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        let mainMenu = delegate.makeMainMenu()
        XCTAssertEqual(mainMenu.items.count, 2)

        let appSubmenu = try XCTUnwrap(mainMenu.items.first?.submenu)
        XCTAssertEqual(appSubmenu.title, "Bufer")
        let appItems = appSubmenu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(appItems.map(\.keyEquivalent), [",", "q"])
        XCTAssertEqual(appItems.map(\.keyEquivalentModifierMask), [[.command], [.command]])
        XCTAssertTrue(appItems.allSatisfy { $0.target === delegate })
        XCTAssertTrue(appItems.allSatisfy { $0.action != nil })

        let editSubmenu = try XCTUnwrap(mainMenu.items.last?.submenu)
        XCTAssertEqual(editSubmenu.title, "Edit")
        let editItems = editSubmenu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(editItems.map(\.title), ["Undo", "Cut", "Copy", "Paste", "Select All"])
        XCTAssertEqual(editItems.map(\.keyEquivalent), ["z", "x", "c", "v", "a"])
        XCTAssertEqual(
            editItems.map(\.keyEquivalentModifierMask),
            [[.command], [.command], [.command], [.command], [.command]]
        )
        XCTAssertEqual(
            editItems.map(\.action),
            [
                NSSelectorFromString("undo:"),
                #selector(NSText.cut(_:)),
                #selector(NSText.copy(_:)),
                #selector(NSText.paste(_:)),
                #selector(NSText.selectAll(_:))
            ]
        )
        XCTAssertTrue(editItems.allSatisfy { $0.target == nil })
    }

    // MARK: - Context menu

    func testContextMenuStructureAndPauseResumeToggling() throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        let activeMenu = delegate.makeContextMenu()
        XCTAssertFalse(activeMenu.autoenablesItems)
        let activeItems = activeMenu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(activeItems.count, 6)
        XCTAssertEqual(activeItems[0].title, AppMetadata.menuHeader)
        XCTAssertFalse(activeItems[0].isEnabled)
        XCTAssertNil(activeItems[0].action)
        XCTAssertEqual(
            activeItems.dropFirst().map(\.title),
            [
                "Open History",
                "Pause Tracking",
                "Settings…",
                "Clear History…",
                "Quit Bufer"
            ]
        )
        XCTAssertTrue(activeItems.dropFirst().allSatisfy { $0.target === delegate })
        XCTAssertTrue(activeItems.dropFirst().allSatisfy { $0.action != nil })

        let settingsItem = activeItems[3]
        XCTAssertEqual(settingsItem.keyEquivalent, ",")
        XCTAssertEqual(settingsItem.keyEquivalentModifierMask, [.command])
        let quitItem = activeItems[5]
        XCTAssertEqual(quitItem.keyEquivalent, "q")
        XCTAssertEqual(quitItem.keyEquivalentModifierMask, [.command])

        delegate.contextToggleTracking()
        XCTAssertTrue(delegate.settings.isTrackingPaused)

        let pausedItems = delegate.makeContextMenu().items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(
            pausedItems.dropFirst().map(\.title),
            [
                "Open History",
                "Resume Tracking",
                "Settings…",
                "Clear History…",
                "Quit Bufer"
            ]
        )

        delegate.contextToggleTracking()
        XCTAssertFalse(delegate.settings.isTrackingPaused)
        let resumedItems = delegate.makeContextMenu().items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(resumedItems[2].title, "Pause Tracking")
    }

    func testClearHistoryAlertAndConfirmedMenuActionPreservesPinnedEntries() throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        let alert = delegate.makeClearHistoryAlert()
        XCTAssertEqual(alert.messageText, "Clear all unpinned entries?")
        XCTAssertEqual(alert.informativeText, "Pinned entries stay safe.")
        XCTAssertEqual(alert.buttons.map(\.title), ["Clear", "Cancel"])

        let anchor = Date(timeIntervalSince1970: 1_797_681_600)
        let pinned = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "keep pinned"),
                config: .default,
                now: anchor
            )
        )
        try context.historyStore.togglePin(id: pinned.id, now: anchor)
        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "remove unpinned"),
            config: .default,
            now: anchor.addingTimeInterval(1)
        )
        delegate.historyViewModel.reloadItems()
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 2)

        context.confirmationBox.result = false
        delegate.contextClearHistory()
        XCTAssertEqual(context.confirmationBox.confirmCount, 1)
        XCTAssertEqual(context.historyStore.itemCount, 2)

        context.confirmationBox.result = true
        delegate.contextClearHistory()
        XCTAssertEqual(context.confirmationBox.confirmCount, 2)
        XCTAssertEqual(context.historyStore.items.map(\.id), [pinned.id])
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 1)
    }

    // MARK: - Status item appearance

    func testStatusItemReflectsActiveAndPausedStateLive() throws {
        _ = NSApplication.shared
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        delegate.configureStatusItem()
        let button = try XCTUnwrap(delegate.statusItem?.button)
        XCTAssertFalse(button.appearsDisabled)
        XCTAssertEqual(button.alphaValue, 1, accuracy: 0.001)
        XCTAssertEqual(button.toolTip, "Bufer — clipboard history")
        XCTAssertEqual(AppDelegate.statusItemSymbolName(isPaused: false), "clipboard")

        delegate.settings.setTrackingPaused(true)
        XCTAssertTrue(button.appearsDisabled)
        XCTAssertEqual(button.alphaValue, 0.45, accuracy: 0.001)
        XCTAssertEqual(button.toolTip, "Bufer — tracking paused")
        XCTAssertEqual(AppDelegate.statusItemSymbolName(isPaused: true), "pause.circle")

        delegate.contextToggleTracking()
        XCTAssertFalse(button.appearsDisabled)
        XCTAssertEqual(button.alphaValue, 1, accuracy: 0.001)
        XCTAssertEqual(button.toolTip, "Bufer — clipboard history")
    }

    // MARK: - Updater configuration and startup

    func testUpdaterConfigurationStatusValidation() {
        let validKey = Data(repeating: 0x11, count: 32).base64EncodedString()
        let validFeed = "https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml"
        let validInfo: [String: Any] = [
            "SUFeedURL": validFeed,
            "SUPublicEDKey": validKey
        ]

        XCTAssertEqual(AppDelegate.updaterConfigurationStatus(info: validInfo), .valid)
        XCTAssertEqual(AppDelegate.updaterConfigurationStatus(info: [:]), .unconfigured)

        let invalidInfos: [[String: Any]] = [
            ["SUFeedURL": validFeed],
            ["SUPublicEDKey": validKey],
            ["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": validKey],
            ["SUFeedURL": "ftp://example.com/appcast.xml", "SUPublicEDKey": validKey],
            ["SUFeedURL": "", "SUPublicEDKey": validKey],
            ["SUFeedURL": "https://example.com/app cast.xml", "SUPublicEDKey": validKey],
            [
                "SUFeedURL": validFeed,
                "SUPublicEDKey": Data(repeating: 0x22, count: 31).base64EncodedString()
            ],
            ["SUFeedURL": validFeed, "SUPublicEDKey": "not-base64"],
            ["SUFeedURL": 42, "SUPublicEDKey": validKey]
        ]
        for invalidInfo in invalidInfos {
            XCTAssertEqual(
                AppDelegate.updaterConfigurationStatus(info: invalidInfo),
                .invalid,
                "Expected invalid updater configuration for \(invalidInfo)"
            )
        }
    }

    func testUpdaterStartupSkipsUnconfiguredDisabledAndInvalidInfo() throws {
        let validKey = Data(repeating: 0x11, count: 32).base64EncodedString()
        let validInfo: [String: Any] = [
            "SUFeedURL": "https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml",
            "SUPublicEDKey": validKey
        ]

        let disabledContext = try makeContext(
            environment: [AppDelegate.disableUpdaterEnvironmentKey: "1"]
        )
        defer { cleanUp(disabledContext) }
        disabledContext.delegate.scheduleUpdaterStartup(info: validInfo)
        XCTAssertEqual(disabledContext.updaterFactory.makeCount, 0)
        XCTAssertEqual(disabledContext.scheduler.pendingCount, 0)
        XCTAssertEqual(disabledContext.updates.state, .idle)
        XCTAssertFalse(disabledContext.updates.isAvailable)

        let unconfiguredContext = try makeContext()
        defer { cleanUp(unconfiguredContext) }
        unconfiguredContext.delegate.scheduleUpdaterStartup(info: [:])
        XCTAssertEqual(unconfiguredContext.updaterFactory.makeCount, 0)
        XCTAssertEqual(unconfiguredContext.scheduler.pendingCount, 0)
        XCTAssertEqual(unconfiguredContext.updates.state, .idle)

        let invalidContext = try makeContext()
        defer { cleanUp(invalidContext) }
        invalidContext.delegate.scheduleUpdaterStartup(info: [
            "SUFeedURL": "http://example.com/appcast.xml",
            "SUPublicEDKey": validKey
        ])
        XCTAssertEqual(invalidContext.updaterFactory.makeCount, 0)
        XCTAssertEqual(invalidContext.scheduler.pendingCount, 0)
        XCTAssertEqual(
            invalidContext.updates.state,
            .failed("Couldn't prepare updates. Restart the app.")
        )
        XCTAssertFalse(invalidContext.updates.isAvailable)
    }

    func testUpdaterStartupDefersValidConfigurationAndForwardsReports() throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate
        let validInfo = Self.validUpdaterInfo()

        delegate.scheduleUpdaterStartup(info: validInfo)
        XCTAssertEqual(context.updates.state, .preparing)
        XCTAssertEqual(context.scheduler.pendingCount, 1)
        XCTAssertEqual(context.updaterFactory.makeCount, 0)

        context.scheduler.runNext()
        XCTAssertEqual(context.updaterFactory.makeCount, 1)
        let service = try XCTUnwrap(context.updaterFactory.services.first)
        XCTAssertEqual(service.startCount, 1)
        XCTAssertTrue(context.updates.isAvailable)
        XCTAssertTrue(context.updates.canCheck)
        XCTAssertEqual(context.updates.state, .idle)

        service.send(.foundUpdate(version: "26.12.20.1"))
        XCTAssertEqual(context.updates.state, .available(version: "26.12.20.1"))

        delegate.scheduleUpdaterStartup(info: validInfo)
        XCTAssertEqual(context.scheduler.pendingCount, 0)
        XCTAssertEqual(context.updaterFactory.makeCount, 1)
    }

    func testUpdaterStartupFailureAndCancellationBeforeDeferredStart() throws {
        let failingContext = try makeContext()
        defer { cleanUp(failingContext) }
        failingContext.updaterFactory.startError = NSError(
            domain: "AppDelegateTests",
            code: 1
        )
        failingContext.delegate.scheduleUpdaterStartup(info: Self.validUpdaterInfo())
        failingContext.scheduler.runNext()
        XCTAssertEqual(
            failingContext.updates.state,
            .failed("Couldn't prepare updates. Restart the app.")
        )
        XCTAssertFalse(failingContext.updates.isAvailable)

        let canceledContext = try makeContext()
        defer { cleanUp(canceledContext) }
        canceledContext.delegate.scheduleUpdaterStartup(info: Self.validUpdaterInfo())
        XCTAssertEqual(canceledContext.scheduler.pendingCount, 1)
        canceledContext.delegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )
        canceledContext.scheduler.runNext()
        XCTAssertEqual(canceledContext.updaterFactory.makeCount, 0)
        XCTAssertFalse(canceledContext.updates.isAvailable)
    }

    // MARK: - Shutdown and wiring

    func testApplicationShouldTerminateFlushesPendingCaptureAndRepliesOnce() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate
        let app = NSApplication.shared
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(app))

        delegate.scheduleUpdaterStartup(info: Self.validUpdaterInfo())
        XCTAssertEqual(context.scheduler.pendingCount, 1)

        delegate.clipboardMonitor.start()
        XCTAssertTrue(delegate.clipboardMonitor.isRunning)
        context.reader.changeCount = 1
        context.reader.snapshot = PasteboardSnapshot(plainText: "pending-shutdown-copy")
        delegate.clipboardMonitor.pollOnce()

        delegate.panelController.show(previousApplication: nil)
        XCTAssertTrue(delegate.panelController.isVisible)

        let first = delegate.applicationShouldTerminate(app)
        XCTAssertEqual(first, .terminateLater)
        XCTAssertTrue(delegate.isTerminating)
        XCTAssertFalse(delegate.clipboardMonitor.isRunning)
        XCTAssertEqual(delegate.hotkeyManager.state, .unregistered)
        XCTAssertTrue(context.registrar.activeIDs.isEmpty)
        XCTAssertFalse(delegate.panelController.isVisible)

        let second = delegate.applicationShouldTerminate(app)
        XCTAssertEqual(second, .terminateLater)

        await delegate.terminationTask?.value
        XCTAssertEqual(context.terminationRecorder.replies, [true])
        XCTAssertTrue(
            delegate.historyStore.items.contains(where: { $0.plainText == "pending-shutdown-copy" })
        )
        let reloadedStore = HistoryStore(
            directoryURL: context.directory.appendingPathComponent("history", isDirectory: true)
        )
        XCTAssertTrue(
            reloadedStore.items.contains(where: { $0.plainText == "pending-shutdown-copy" })
        )

        context.scheduler.runNext()
        XCTAssertEqual(context.updaterFactory.makeCount, 0)

        let third = delegate.applicationShouldTerminate(app)
        XCTAssertEqual(third, .terminateLater)
        XCTAssertEqual(context.terminationRecorder.replies, [true])
    }

    func testMonitorAndHistoryClearCallbacksReloadHistoryViewModel() throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate
        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "observed"),
            config: .default
        )
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 0)

        delegate.clipboardMonitor.onItemsChanged?()
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 1)
        XCTAssertEqual(delegate.historyViewModel.flatItems.map(\.plainText), ["observed"])

        XCTAssertEqual(delegate.settings.clearUnpinnedHistory(), 1)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 0)
        XCTAssertTrue(delegate.historyViewModel.sections.isEmpty)
    }

    func testHotkeyTriggerClosesPopoverAndTogglesPanel() throws {
        _ = NSApplication.shared
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate
        let activeID = try XCTUnwrap(context.registrar.activeIDs.last)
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
        delegate.popover.show(
            relativeTo: anchorView.bounds,
            of: anchorView,
            preferredEdge: .minY
        )
        XCTAssertTrue(delegate.popover.isShown)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertTrue(delegate.panelController.isVisible)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID &+ 99)
        XCTAssertTrue(delegate.panelController.isVisible)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertFalse(delegate.panelController.isVisible)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertTrue(delegate.panelController.isVisible)
    }

    func testAppearancePropagationUpdatesPopoverPanelAndContent() throws {
        let context = try makeContext(initialConfig: BuferConfig(appearanceMode: .light))
        defer { cleanUp(context) }
        let delegate = context.delegate

        XCTAssertEqual(delegate.popover.appearance?.name, .aqua)
        XCTAssertEqual(delegate.panelController.panelAppearance?.name, .aqua)

        delegate.settings.setAppearance(.dark)
        XCTAssertEqual(delegate.settings.appearance, .dark)
        XCTAssertEqual(delegate.popover.appearance?.name, .darkAqua)
        XCTAssertEqual(delegate.panelController.panelAppearance?.name, .darkAqua)

        delegate.showSettings()
        XCTAssertEqual(delegate.popover.contentViewController?.view.appearance?.name, .darkAqua)

        delegate.settings.setAppearance(.system)
        XCTAssertNil(delegate.popover.appearance)
        XCTAssertNil(delegate.panelController.panelAppearance)
        XCTAssertNil(delegate.popover.contentViewController?.view.appearance)
    }

    func testSecondaryInstanceActivationAndReopenShowSettingsIdempotently() throws {
        _ = NSApplication.shared
        let context = try makeContext(
            initialConfig: BuferConfig(isTrackingPaused: true),
            environment: [AppDelegate.disableUpdaterEnvironmentKey: "1"]
        )
        defer { cleanUp(context) }
        let delegate = context.delegate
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

        XCTAssertEqual(context.gate.claimSession(), .primary)
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )

        delegate.panelController.show(previousApplication: nil)
        XCTAssertTrue(delegate.panelController.isVisible)
        delegate.popover.contentViewController = nil

        context.channel.trigger()
        XCTAssertFalse(delegate.panelController.isVisible)
        XCTAssertNotNil(delegate.popover.contentViewController)

        delegate.panelController.show(previousApplication: nil)
        XCTAssertTrue(delegate.panelController.isVisible)
        delegate.popover.contentViewController = nil
        XCTAssertTrue(
            delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        )
        XCTAssertFalse(delegate.panelController.isVisible)
        XCTAssertNotNil(delegate.popover.contentViewController)

        delegate.popover.show(
            relativeTo: anchorView.bounds,
            of: anchorView,
            preferredEdge: .minY
        )
        XCTAssertTrue(delegate.popover.isShown)

        context.channel.trigger()
        XCTAssertTrue(delegate.popover.isShown)

        XCTAssertTrue(
            delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        )
        XCTAssertTrue(delegate.popover.isShown)
        delegate.popover.animates = false
        delegate.popover.performClose(nil)
        XCTAssertFalse(delegate.popover.isShown)
    }

    func testLaunchMaintenanceAppliesRetentionReloadsModelAndCleansOrphans() async throws {
        var config = BuferConfig.default
        config.historyLimit = .items100
        config.retentionPeriod = .sevenDays
        let context = try makeContext(initialConfig: config)
        defer { cleanUp(context) }
        let delegate = context.delegate
        let oldDate = Date(timeIntervalSince1970: 1_577_836_800)
        let freshDate = Date(timeIntervalSince1970: 4_102_444_800)
        var seedConfig = BuferConfig.default
        seedConfig.retentionPeriod = .forever
        let oldUnpinned = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "old unpinned"),
                config: seedConfig,
                now: oldDate
            )
        )
        let oldPinned = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "old pinned"),
                config: seedConfig,
                now: oldDate.addingTimeInterval(1)
            )
        )
        _ = try context.historyStore.togglePin(id: oldPinned.id, now: oldDate.addingTimeInterval(2))
        let fresh = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "fresh"),
                config: seedConfig,
                now: freshDate
            )
        )
        let blobsDirectory = context.directory
            .appendingPathComponent("history", isDirectory: true)
            .appendingPathComponent("blobs", isDirectory: true)
        let orphan = blobsDirectory.appendingPathComponent("orphan.png")
        try Data("orphan".utf8).write(to: orphan)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 0)

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        XCTAssertNotNil(delegate.maintenanceTimer)
        XCTAssertEqual(delegate.maintenanceTimer?.timeInterval, AppDelegate.maintenanceInterval)
        XCTAssertEqual(delegate.maintenanceTimer?.tolerance, AppDelegate.maintenanceTolerance)
        await delegate.maintenanceTask?.value

        XCTAssertNil(context.historyStore.items.first(where: { $0.id == oldUnpinned.id }))
        XCTAssertNotNil(context.historyStore.items.first(where: { $0.id == oldPinned.id }))
        XCTAssertNotNil(context.historyStore.items.first(where: { $0.id == fresh.id }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 2)

        delegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )
        XCTAssertNil(delegate.maintenanceTimer)
    }

    func testCorruptConfigSkipsDestructiveStartupMaintenanceAndKeepsTrackingPaused() async throws {
        let directory = try makeTestDirectory(prefix: "BuferCorruptConfig")
        defer { removeTestDirectory(directory) }
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let configURL = configDirectory.appendingPathComponent("config.json")
        try Data("{corrupt".utf8).write(to: configURL)

        let historyStore = HistoryStore(directoryURL: historyDirectory)
        let oldDate = Date(timeIntervalSince1970: 1_577_836_800)
        var unlimited = BuferConfig.default
        unlimited.retentionPeriod = .forever
        let preservedItem = try XCTUnwrap(
            try historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "keep old history"),
                config: unlimited,
                now: oldDate
            )
        )

        let configStore = BuferConfigStore(fileURL: configURL)
        let monitor = ClipboardMonitor(
            reader: TestPasteboardReader(),
            frontmostAppProvider: TestFrontmostAppProvider(),
            store: historyStore
        )
        let updaterFactory = AppDelegateUpdaterFactoryStub()
        let delegate = AppDelegate(
            configStore: configStore,
            historyStore: historyStore,
            clipboardMonitor: monitor,
            hotkeyManager: HotkeyManager(
                registrar: AppDelegateHotkeyRegistrar(),
                notificationCenter: NotificationCenter(),
                wakeNotificationName: Notification.Name("BuferCorruptConfig.wake")
            ),
            updates: UpdateViewModel(installedVersion: "26.12.19.1", canonicalVersion: "26.12.19.1"),
            accessibilityChecker: TestAccessibilityTrustChecker(),
            urlOpener: TestURLOpener(),
            loginItem: LoginItemController(service: AppDelegateLoginItemServiceStub()),
            singleInstanceGate: SingleInstanceGate(
                lock: InstanceLock(url: directory.appendingPathComponent("instance.lock")),
                channel: AppDelegateActivationChannel(),
                sleep: { _ in }
            ),
            environment: [AppDelegate.disableUpdaterEnvironmentKey: "1", AppDelegate.disableLinkPreviewsEnvironmentKey: "1"],
            makeUpdater: { updaterFactory.make(report: $0) }
        )

        XCTAssertTrue(delegate.settings.hasUnreadableConfig)
        XCTAssertTrue(delegate.settings.isTrackingPaused)
        XCTAssertFalse(delegate.settings.fetchLinkPreviews)
        XCTAssertNotNil(delegate.settings.configErrorMessage)

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.maintenanceTask?.value

        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(historyStore.items.map(\.id), [preservedItem.id])
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    // MARK: - SystemImageAnnotator regression tests

    func testSystemImageAnnotatorSanitizesNamesUsesPrivateTempStorageAndFallsBackWhenPreviewMissing() throws {
        let tempRoot = try makeTestDirectory(prefix: "BuferAnnotator")
        defer { removeTestDirectory(tempRoot) }
        let fileManager = AnnotatorTestFileManager(customTemporaryDirectory: tempRoot)
        let workspace = AnnotatorTestWorkspace()
        let fakePreviewURL = URL(fileURLWithPath: "/System/Applications/Preview.app")
        workspace.previewAppURL = fakePreviewURL
        let annotator = SystemImageAnnotator(workspace: workspace, fileManager: fileManager)

        XCTAssertFalse(annotator.openInPreview(Data(), suggestedName: "empty"))
        XCTAssertTrue(workspace.openedWithAppCalls.isEmpty)
        XCTAssertTrue(workspace.fallbackOpenedURLs.isEmpty)

        let png = makeTestPNG(width: 20, height: 16)
        XCTAssertTrue(annotator.openInPreview(png, suggestedName: "../../etc/passwd?*\n"))
        XCTAssertEqual(workspace.openedWithAppCalls.count, 1)
        let firstCall = try XCTUnwrap(workspace.openedWithAppCalls.first)
        XCTAssertEqual(firstCall.appURL, fakePreviewURL)
        let firstFile = try XCTUnwrap(firstCall.urls.first)
        let previewDir = tempRoot.appendingPathComponent("bufer-preview", isDirectory: true)
        XCTAssertEqual(firstFile.deletingLastPathComponent().standardizedFileURL, previewDir.standardizedFileURL)
        XCTAssertFalse(firstFile.lastPathComponent.contains("/"))
        XCTAssertFalse(firstFile.lastPathComponent.contains(".."))
        XCTAssertTrue(firstFile.lastPathComponent.hasSuffix(".png"))
        XCTAssertEqual(try Data(contentsOf: firstFile), png)
        XCTAssertEqual(posixPermissions(at: previewDir), 0o700)
        XCTAssertEqual(posixPermissions(at: firstFile), 0o600)

        let blankNameOK = annotator.openInPreview(png, suggestedName: "   ///   ")
        XCTAssertTrue(blankNameOK)
        let secondFile = try XCTUnwrap(workspace.openedWithAppCalls.last?.urls.first)
        XCTAssertTrue(secondFile.lastPathComponent.hasPrefix("Bufer-Image-"))

        let longName = String(repeating: "a", count: 80)
        XCTAssertTrue(annotator.openInPreview(png, suggestedName: longName))
        let thirdFile = try XCTUnwrap(workspace.openedWithAppCalls.last?.urls.first)
        // 48-char prefix + "-" + 8-char suffix + ".png" = 61 chars
        XCTAssertEqual(thirdFile.lastPathComponent.count, 61)

        workspace.previewAppURL = nil
        workspace.fallbackOpenResult = true
        XCTAssertTrue(annotator.openInPreview(png, suggestedName: "Fallback-OK"))
        XCTAssertEqual(workspace.fallbackOpenedURLs.count, 1)
        XCTAssertTrue(workspace.fallbackOpenedURLs[0].lastPathComponent.hasPrefix("Fallback-OK-"))

        workspace.fallbackOpenResult = false
        XCTAssertFalse(annotator.openInPreview(png, suggestedName: "Fallback-Fail"))
        XCTAssertEqual(workspace.fallbackOpenedURLs.count, 2)

        let blockedRoot = try makeTestDirectory(prefix: "BuferAnnotatorBlocked")
        defer { removeTestDirectory(blockedRoot) }
        try Data("blocker".utf8).write(to: blockedRoot.appendingPathComponent("bufer-preview"))
        let blockedAnnotator = SystemImageAnnotator(
            workspace: workspace,
            fileManager: AnnotatorTestFileManager(customTemporaryDirectory: blockedRoot)
        )
        let callsBeforeBlocked = workspace.fallbackOpenedURLs.count
        XCTAssertFalse(blockedAnnotator.openInPreview(png, suggestedName: "Blocked"))
        XCTAssertEqual(workspace.fallbackOpenedURLs.count, callsBeforeBlocked)
    }

    // MARK: - Helpers

    private static func validUpdaterInfo() -> [String: Any] {
        [
            "SUFeedURL": "https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml",
            "SUPublicEDKey": Data(repeating: 0x11, count: 32).base64EncodedString()
        ]
    }

    private func makeContext(
        initialConfig: BuferConfig = .default,
        environment: [String: String] = [:]
    ) throws -> AppDelegateTestContext {
        _ = NSApplication.shared
        let directory = try makeTestDirectory(prefix: "BuferAppDelegateTests")
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        let historyStore = HistoryStore(directoryURL: historyDirectory)
        let configStore = BuferConfigStore(
            fileURL: configDirectory.appendingPathComponent("config.json", isDirectory: false)
        )
        try configStore.save(initialConfig)

        let reader = TestPasteboardReader()
        let provider = TestFrontmostAppProvider()
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: provider,
            store: historyStore,
            config: initialConfig
        )
        let registrar = AppDelegateHotkeyRegistrar()
        let hotkeyManager = HotkeyManager(
            registrar: registrar,
            notificationCenter: NotificationCenter(),
            wakeNotificationName: Notification.Name("BuferAppDelegateTests.wake")
        )
        let trust = TestAccessibilityTrustChecker()
        let opener = TestURLOpener()
        let loginService = AppDelegateLoginItemServiceStub()
        let loginItem = LoginItemController(service: loginService)
        let updates = UpdateViewModel(
            installedVersion: "26.12.19.1",
            canonicalVersion: "26.12.19.1"
        )
        let channel = AppDelegateActivationChannel()
        let gate = SingleInstanceGate(
            lock: InstanceLock(url: directory.appendingPathComponent("instance.lock")),
            channel: channel,
            sleep: { _ in }
        )
        let scheduler = ManualUpdaterScheduler()
        let updaterFactory = AppDelegateUpdaterFactoryStub()
        let terminationRecorder = AppDelegateTerminationRecorder()
        let confirmationBox = AppDelegateConfirmationBox()

        let delegate = AppDelegate(
            configStore: configStore,
            historyStore: historyStore,
            clipboardMonitor: monitor,
            hotkeyManager: hotkeyManager,
            updates: updates,
            accessibilityChecker: trust,
            urlOpener: opener,
            loginItem: loginItem,
            singleInstanceGate: gate,
            workspace: .shared,
            workspaceNotificationCenter: NotificationCenter(),
            environment: environment,
            makeUpdater: { [updaterFactory] report in
                updaterFactory.make(report: report)
            },
            scheduleUpdater: { [scheduler] operation in
                scheduler.schedule(operation)
            },
            replyToTermination: { [terminationRecorder] _, allowed in
                terminationRecorder.record(allowed)
            },
            clearHistoryConfirmation: { [confirmationBox] in
                confirmationBox.confirm()
            }
        )

        return AppDelegateTestContext(
            delegate: delegate,
            directory: directory,
            configStore: configStore,
            historyStore: historyStore,
            clipboardMonitor: monitor,
            hotkeyManager: hotkeyManager,
            registrar: registrar,
            reader: reader,
            provider: provider,
            trust: trust,
            opener: opener,
            loginItem: loginItem,
            updates: updates,
            gate: gate,
            channel: channel,
            updaterFactory: updaterFactory,
            scheduler: scheduler,
            terminationRecorder: terminationRecorder,
            confirmationBox: confirmationBox
        )
    }

    private func cleanUp(_ context: AppDelegateTestContext) {
        context.delegate.applicationWillTerminate(
            Notification(name: NSApplication.willTerminateNotification)
        )
        removeTestDirectory(context.directory)
    }

    private func makeMouseEvent(
        type: NSEvent.EventType,
        modifiers: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
    }
}

// MARK: - Test doubles

@MainActor
private struct AppDelegateTestContext {
    let delegate: AppDelegate
    let directory: URL
    let configStore: BuferConfigStore
    let historyStore: HistoryStore
    let clipboardMonitor: ClipboardMonitor
    let hotkeyManager: HotkeyManager
    let registrar: AppDelegateHotkeyRegistrar
    let reader: TestPasteboardReader
    let provider: TestFrontmostAppProvider
    let trust: TestAccessibilityTrustChecker
    let opener: TestURLOpener
    let loginItem: LoginItemController
    let updates: UpdateViewModel
    let gate: SingleInstanceGate
    let channel: AppDelegateActivationChannel
    let updaterFactory: AppDelegateUpdaterFactoryStub
    let scheduler: ManualUpdaterScheduler
    let terminationRecorder: AppDelegateTerminationRecorder
    let confirmationBox: AppDelegateConfirmationBox
}

@MainActor
private final class AppDelegateHotkeyRegistrar: HotkeyRegistrar {
    var installStatus: OSStatus = noErr
    var registerStatuses: [OSStatus] = []
    private(set) var installedOnPress: (@Sendable (UInt32) -> Void)?
    private(set) var registerRequests: [HotkeyDescriptor] = []
    private(set) var activeIDs: [UInt32] = []

    func installEventHandler(onPress: @escaping @Sendable (UInt32) -> Void) -> OSStatus {
        if installStatus == noErr {
            installedOnPress = onPress
        }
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
private final class AppDelegateLoginItemServiceStub: LoginItemServicing {
    var status: LoginItemController.Status = .disabled

    func register() throws {
        status = .enabled
    }

    func unregister() throws {
        status = .disabled
    }

    func openSystemSettings() {}
}

@MainActor
private final class AppDelegateUpdateServiceStub: UpdaterStarting {
    var canCheckForUpdates = true
    var startError: Error?
    private(set) var startCount = 0
    private(set) var checkCount = 0
    private let report: (UpdateReport) -> Void

    init(report: @escaping (UpdateReport) -> Void) {
        self.report = report
    }

    func start() throws {
        startCount += 1
        if let startError {
            throw startError
        }
    }

    func checkForUpdates() {
        checkCount += 1
    }

    func send(_ updateReport: UpdateReport) {
        report(updateReport)
    }
}

@MainActor
private final class AppDelegateUpdaterFactoryStub {
    var startError: Error?
    private(set) var makeCount = 0
    private(set) var services: [AppDelegateUpdateServiceStub] = []

    func make(report: @escaping (UpdateReport) -> Void) -> any UpdaterStarting {
        makeCount += 1
        let service = AppDelegateUpdateServiceStub(report: report)
        service.startError = startError
        services.append(service)
        return service
    }
}

@MainActor
private final class ManualUpdaterScheduler {
    private var operations: [@MainActor () -> Void] = []

    var pendingCount: Int {
        operations.count
    }

    func schedule(_ operation: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        operations.append(operation)
        return Task {}
    }

    func runNext() {
        guard !operations.isEmpty else { return }
        let operation = operations.removeFirst()
        operation()
    }
}

@MainActor
private final class AppDelegateTerminationRecorder {
    private(set) var replies: [Bool] = []

    func record(_ allowed: Bool) {
        replies.append(allowed)
    }
}

@MainActor
private final class AppDelegateConfirmationBox {
    var result = true
    private(set) var confirmCount = 0

    func confirm() -> Bool {
        confirmCount += 1
        return result
    }
}

private final class AppDelegateActivationChannel: InstanceActivationChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock {
            self.handler = handler
        }
    }

    func postActivationRequest() {}

    func trigger() {
        let currentHandler = lock.withLock { handler }
        currentHandler?()
    }
}

private final class AnnotatorTestFileManager: FileManager {
    private let customTemporaryDirectory: URL

    init(customTemporaryDirectory: URL) {
        self.customTemporaryDirectory = customTemporaryDirectory
        super.init()
    }

    override var temporaryDirectory: URL {
        customTemporaryDirectory
    }
}

private final class AnnotatorTestWorkspace: NSWorkspace {
    var previewAppURL: URL?
    var fallbackOpenResult = true
    private(set) var openedWithAppCalls: [(urls: [URL], appURL: URL)] = []
    private(set) var fallbackOpenedURLs: [URL] = []

    override func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
        bundleIdentifier == "com.apple.Preview" ? previewAppURL : nil
    }

    override func open(
        _ urls: [URL],
        withApplicationAt applicationURL: URL,
        configuration: NSWorkspace.OpenConfiguration,
        completionHandler: ((NSRunningApplication?, (any Error)?) -> Void)? = nil
    ) {
        _ = configuration
        openedWithAppCalls.append((urls: urls, appURL: applicationURL))
        completionHandler?(nil, nil)
    }

    override func open(_ url: URL) -> Bool {
        fallbackOpenedURLs.append(url)
        return fallbackOpenResult
    }
}
