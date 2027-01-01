import AppKit
@testable import BuferCore
import Foundation
import XCTest
@testable import Bufer

@MainActor
final class AppDelegateTests: XCTestCase {
    // MARK: - Status item routing

    func testStatusItemClickActionRouting() throws {
        let cases: [(NSEvent?, AppDelegate.StatusItemClickAction)] = [
            (nil, .togglePanel),
            (try makeMouseEvent(type: .leftMouseUp, modifiers: []), .togglePanel),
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
        XCTAssertEqual(editSubmenu.items.count, 7)
        XCTAssertTrue(editSubmenu.items[2].isSeparatorItem)
        let editItems = editSubmenu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(editItems.map(\.title), ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All"])
        XCTAssertEqual(editItems.map(\.keyEquivalent), ["z", "z", "x", "c", "v", "a"])
        XCTAssertEqual(
            editItems.map(\.keyEquivalentModifierMask),
            [[.command], [.command, .shift], [.command], [.command], [.command], [.command]]
        )
        XCTAssertEqual(
            editItems.map(\.action),
            [
                NSSelectorFromString("undo:"),
                NSSelectorFromString("redo:"),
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
                "Clear History…",
                "Settings…",
                "Quit"
            ]
        )
        XCTAssertTrue(activeItems.dropFirst().allSatisfy { $0.target === delegate })
        XCTAssertTrue(activeItems.dropFirst().allSatisfy { $0.action != nil })

        let settingsItem = activeItems[4]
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
                "Clear History…",
                "Settings…",
                "Quit"
            ]
        )

        delegate.contextToggleTracking()
        XCTAssertFalse(delegate.settings.isTrackingPaused)
        let resumedItems = delegate.makeContextMenu().items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(resumedItems[2].title, "Pause Tracking")
    }

    func testClearHistoryAlertAndConfirmedMenuActionPreservesPinnedEntries() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        let alert = delegate.makeClearHistoryAlert()
        XCTAssertEqual(alert.alertStyle, .warning)
        XCTAssertEqual(alert.messageText, "Clear history?")
        XCTAssertEqual(alert.informativeText, "All unpinned entries and their attachments will be removed. Pinned entries will stay.")
        XCTAssertEqual(alert.buttons.map(\.title), ["Clear", "Cancel"])
        XCTAssertEqual(alert.buttons.first?.hasDestructiveAction, true)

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
        await delegate.waitForPendingContextClearHistory()
        XCTAssertEqual(context.confirmationBox.confirmCount, 2)
        XCTAssertEqual(context.historyStore.items.map(\.id), [pinned.id])
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 1)
    }

    func testContextClearHistoryFailureOpensSettingsPopover() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "unpinned"),
            config: .default
        )
        let historyDirectory = context.directory.appendingPathComponent("history", isDirectory: true)
        try FileManager.default.removeItem(at: historyDirectory)
        try Data("not a directory".utf8).write(to: historyDirectory)

        XCTAssertFalse(delegate.panelController.isVisible)
        context.confirmationBox.result = true
        delegate.contextClearHistory()
        await delegate.waitForPendingContextClearHistory()

        XCTAssertNil(delegate.pendingContextClearHistoryTask)
        XCTAssertNil(delegate.settings.configErrorMessage)
        XCTAssertNotNil(delegate.settings.historyErrorMessage)
        XCTAssertTrue(delegate.settings.hasHistoryStorageIssue)
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)
        XCTAssertEqual(context.historyStore.itemCount, 1)
    }

    func testContextClearHistoryWithCorruptConfigDoesNotOpenSettingsOnSuccess() async throws {
        let fixture = try makeCorruptConfigContext(
            prefix: "BuferCorruptConfigClearSuccess",
            preservedText: "clear-me"
        )
        defer { removeTestDirectory(fixture.directory) }
        let context = try makeContext(
            environment: [
                AppDelegate.disableUpdaterEnvironmentKey: "1",
                AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
            ],
            directory: fixture.directory,
            historyStore: fixture.historyStore,
            savesInitialConfig: false
        )
        let delegate = context.delegate
        defer {
            delegate.applicationWillTerminate(
                Notification(name: NSApplication.willTerminateNotification)
            )
        }

        XCTAssertTrue(delegate.settings.hasUnreadableConfig)
        let corruptConfigMessage = try XCTUnwrap(delegate.settings.configErrorMessage)
        XCTAssertFalse(delegate.panelController.isVisible)
        XCTAssertEqual(fixture.historyStore.itemCount, 1)

        context.confirmationBox.result = true
        delegate.contextClearHistory()
        await delegate.waitForPendingContextClearHistory()

        XCTAssertNil(delegate.pendingContextClearHistoryTask)
        XCTAssertEqual(fixture.historyStore.itemCount, 0)
        XCTAssertEqual(delegate.settings.configErrorMessage, corruptConfigMessage)
        XCTAssertNil(delegate.settings.historyErrorMessage)
        XCTAssertFalse(delegate.panelController.isVisible)
    }

    func testContextClearHistoryWithCorruptConfigFailurePreservesConfigErrorAndOpensSettings() async throws {
        let fixture = try makeCorruptConfigContext(
            prefix: "BuferCorruptConfigClearFailure",
            preservedText: "cannot-clear"
        )
        defer { removeTestDirectory(fixture.directory) }
        let context = try makeContext(
            environment: [
                AppDelegate.disableUpdaterEnvironmentKey: "1",
                AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
            ],
            directory: fixture.directory,
            historyStore: fixture.historyStore,
            savesInitialConfig: false
        )
        let delegate = context.delegate
        defer {
            delegate.applicationWillTerminate(
                Notification(name: NSApplication.willTerminateNotification)
            )
        }

        XCTAssertTrue(delegate.settings.hasUnreadableConfig)
        let corruptConfigMessage = try XCTUnwrap(delegate.settings.configErrorMessage)

        let historyDirectory = fixture.directory.appendingPathComponent("history", isDirectory: true)
        try FileManager.default.removeItem(at: historyDirectory)
        try Data("not a directory".utf8).write(to: historyDirectory)

        XCTAssertFalse(delegate.panelController.isVisible)
        context.confirmationBox.result = true
        delegate.contextClearHistory()
        await delegate.waitForPendingContextClearHistory()

        XCTAssertNil(delegate.pendingContextClearHistoryTask)
        XCTAssertEqual(delegate.settings.configErrorMessage, corruptConfigMessage)
        XCTAssertTrue(delegate.settings.hasUnreadableConfig)
        XCTAssertNotNil(delegate.settings.historyErrorMessage)
        XCTAssertTrue(delegate.settings.hasHistoryStorageIssue)
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)
        XCTAssertEqual(fixture.historyStore.itemCount, 1)
    }

    func testContextClearHistorySkipsLaunchWhenTerminationStartsDuringConfirmation() async throws {
        let context = try makeContext(shutdownFlushTimeout: .seconds(2))
        defer { cleanUp(context) }
        let delegate = context.delegate

        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "keep-on-shutdown"),
            config: .default
        )
        delegate.historyViewModel.reloadItems()

        context.confirmationBox.result = true
        context.confirmationBox.onConfirm = {
            _ = delegate.applicationShouldTerminate(.shared)
        }
        delegate.contextClearHistory()
        XCTAssertEqual(context.confirmationBox.confirmCount, 1)
        XCTAssertNil(delegate.pendingContextClearHistoryTask)

        await delegate.terminationTask?.value
        await delegate.waitForPendingContextClearHistory()

        XCTAssertEqual(context.terminationRecorder.replies, [true])
        XCTAssertEqual(context.historyStore.itemCount, 1)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 1)
    }

    func testContextClearHistoryClearsTaskOnCompletionAndPreventsInFlightOverwrite() async throws {
        let context = try makeContext(shutdownFlushTimeout: .seconds(2))
        defer { cleanUp(context) }
        let delegate = context.delegate

        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "clear-me"),
            config: .default
        )

        let gate = MutationHookGate()
        context.historyStore.onBeforeAsyncOperationForTesting = { gate.enter() }
        context.confirmationBox.result = true

        delegate.contextClearHistory()
        let firstTask = try XCTUnwrap(delegate.pendingContextClearHistoryTask)
        await gate.waitUntilEntered()
        XCTAssertEqual(context.confirmationBox.confirmCount, 1)

        delegate.contextClearHistory()
        XCTAssertEqual(context.confirmationBox.confirmCount, 1)
        XCTAssertEqual(delegate.pendingContextClearHistoryTask, firstTask)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(
            context.terminationRecorder.replies.isEmpty,
            "Termination must await the original in-flight clear history task"
        )

        gate.release()
        await firstTask.value
        await delegate.waitForPendingContextClearHistory()
        await delegate.terminationTask?.value
        context.historyStore.onBeforeAsyncOperationForTesting = nil

        XCTAssertNil(delegate.pendingContextClearHistoryTask)
        XCTAssertEqual(context.terminationRecorder.replies, [true])
        XCTAssertEqual(context.historyStore.itemCount, 0)
    }

    func testContextClearHistoryAllowsSubsequentClearAfterCompletion() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "first"),
            config: .default
        )
        context.confirmationBox.result = true
        delegate.contextClearHistory()
        XCTAssertNotNil(delegate.pendingContextClearHistoryTask)
        await delegate.waitForPendingContextClearHistory()
        XCTAssertNil(delegate.pendingContextClearHistoryTask)
        XCTAssertEqual(context.historyStore.itemCount, 0)

        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "second"),
            config: .default
        )
        delegate.contextClearHistory()
        XCTAssertNotNil(delegate.pendingContextClearHistoryTask)
        await delegate.waitForPendingContextClearHistory()
        XCTAssertNil(delegate.pendingContextClearHistoryTask)
        XCTAssertEqual(context.confirmationBox.confirmCount, 2)
        XCTAssertEqual(context.historyStore.itemCount, 0)
    }

    func testRetentionChangesReloadHistoryWithoutPurgingPreviewFiles() async throws {
        var config = BuferConfig.default
        config.historyLimit = .items1000
        config.retentionPeriod = .forever
        let context = try makeContext(initialConfig: config)
        defer { cleanUp(context) }
        let delegate = context.delegate

        let (staleFile, recentFile) = try seedPreviewFiles(
            in: context.previewDirectory,
            staleName: "active-stale.png",
            recentName: "active-recent.png"
        )

        let oldDate = Date(timeIntervalSince1970: 1_577_836_800)
        let recentBase = Date(timeIntervalSince1970: 4_102_444_800)
        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "expired-by-retention"),
            config: config,
            now: oldDate
        )
        for index in 0..<105 {
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "limit-\(index)"),
                config: config,
                now: recentBase.addingTimeInterval(TimeInterval(index))
            )
        }
        delegate.historyViewModel.reloadItems()
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 106)

        await delegate.settings.setRetentionPeriod(.sevenDays)
        XCTAssertEqual(context.historyStore.itemCount, 105)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 105)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentFile.path))

        await delegate.settings.setHistoryLimit(.items100)
        XCTAssertEqual(context.historyStore.itemCount, 100)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 100)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentFile.path))

        _ = await delegate.settings.clearUnpinnedHistory()
        XCTAssertEqual(context.historyStore.itemCount, 0)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentFile.path))
    }

    // MARK: - PendingMutationTracker

    func testPendingMutationTrackerIdleFastPath() async {
        let tracker = PendingMutationTracker()
        XCTAssertTrue(tracker.isIdle)
        await tracker.waitUntilIdle()
        XCTAssertTrue(tracker.isIdle)
    }

    func testPendingMutationTrackerWaitsForOutermostNestedEnd() async {
        let tracker = PendingMutationTracker()
        tracker.begin()
        tracker.begin()
        XCTAssertFalse(tracker.isIdle)

        var waiterStarted = false
        var events: [String] = []
        let waiter = Task { @MainActor in
            waiterStarted = true
            await tracker.waitUntilIdle()
            events.append("resumed")
        }
        while !waiterStarted {
            await Task.yield()
        }

        tracker.end()
        events.append("inner-ended")
        XCTAssertFalse(tracker.isIdle)
        for _ in 0..<5 {
            await Task.yield()
        }
        XCTAssertEqual(events, ["inner-ended"])

        tracker.end()
        events.append("outer-ended")
        XCTAssertTrue(tracker.isIdle)
        await waiter.value
        XCTAssertEqual(events, ["inner-ended", "outer-ended", "resumed"])
    }

    func testPendingMutationTrackerResumesAllConcurrentWaiters() async {
        let tracker = PendingMutationTracker()
        tracker.begin()
        XCTAssertFalse(tracker.isIdle)

        let waiterCount = 5
        var startedCount = 0
        var resumedIDs: [Int] = []
        let waiters = (0..<waiterCount).map { id in
            Task { @MainActor in
                startedCount += 1
                await tracker.waitUntilIdle()
                resumedIDs.append(id)
            }
        }
        while startedCount < waiterCount {
            await Task.yield()
        }
        XCTAssertTrue(resumedIDs.isEmpty)

        tracker.end()
        XCTAssertTrue(tracker.isIdle)
        for waiter in waiters {
            await waiter.value
        }

        XCTAssertEqual(resumedIDs.count, waiterCount)
        XCTAssertEqual(Set(resumedIDs), Set(0..<waiterCount))

        // Subsequent idle wait and fresh begin/end cycle still work cleanly.
        await tracker.waitUntilIdle()
        tracker.begin()
        XCTAssertFalse(tracker.isIdle)
        tracker.end()
        XCTAssertTrue(tracker.isIdle)
    }

    func testPresentExcludedAppPickerPreservesSettingsPanelAndRejectsBundlelessApp() throws {
        let pickerBox = AppDelegateExcludedAppPickerBox()
        let context = try makeContext(excludedAppPicker: pickerBox)
        defer { cleanUp(context) }
        let delegate = context.delegate

        delegate.showSettings()
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)

        let validAppURL = context.directory.appendingPathComponent("Vault.app", isDirectory: true)
        let validContents = validAppURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: validContents, withIntermediateDirectories: true)
        let validPlist = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.Vault",
                "CFBundleDisplayName": "Vault"
            ],
            format: .xml,
            options: 0
        )
        try validPlist.write(to: validContents.appendingPathComponent("Info.plist"))

        pickerBox.handler = { validAppURL }

        XCTAssertTrue(delegate.presentExcludedAppPicker())
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)
        XCTAssertTrue(
            delegate.settings.excludedApps.contains(
                ExcludedApp(bundleIdentifier: "com.example.Vault", displayName: "Vault")
            )
        )

        let bundlelessURL = context.directory.appendingPathComponent("NoID.app", isDirectory: false)
        try Data("plain".utf8).write(to: bundlelessURL)
        pickerBox.handler = { bundlelessURL }

        let countBeforeReject = delegate.settings.excludedApps.count
        XCTAssertFalse(delegate.presentExcludedAppPicker())
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)
        XCTAssertEqual(delegate.settings.excludedApps.count, countBeforeReject)
        XCTAssertNotNil(delegate.settings.excludedAppErrorMessage)

        pickerBox.handler = { nil }

        XCTAssertFalse(delegate.presentExcludedAppPicker())
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)
    }

    func testShowSettingsRefreshesAccessibilityLoginItemAndUnpinnedCount() throws {
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        context.trust.trusted = false
        context.loginService.status = .requiresApproval
        try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "unpinned"),
            config: .default
        )

        delegate.showSettings()

        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)
        XCTAssertFalse(delegate.settings.isAccessibilityGranted)
        XCTAssertEqual(delegate.settings.loginItemStatus, .requiresApproval)
        XCTAssertEqual(delegate.settings.unpinnedItemCount, 1)
    }

    func testSettingsModeDismissesOnFocusLossUnlessExternalModalOrRecordingAndSupportsShortcuts() async throws {
        _ = NSApplication.shared
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        delegate.showSettings()
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)

        let otherWindow = delegate.panelController.withExternalModalPresented {
            let window = requestKeyStatusForAnotherWindow()
            delegate.panelController.windowDidResignKey(
                Notification(name: NSWindow.didResignKeyNotification)
            )
            return window
        }
        defer { otherWindow.close() }
        XCTAssertFalse(delegate.panelController.panel.isKeyWindow)
        try await waitForDeferredResignKeyDismissal()
        XCTAssertTrue(delegate.panelController.isVisible)

        delegate.panelController.windowDidResignKey(
            Notification(name: NSWindow.didResignKeyNotification)
        )
        try await waitForDeferredResignKeyDismissal()
        XCTAssertFalse(delegate.panelController.isVisible)

        delegate.showSettings()
        XCTAssertTrue(delegate.panelController.handleSettingsKeyDown(keyCode: 53, modifiers: []))
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .history)

        delegate.showSettings()
        XCTAssertEqual(delegate.panelController.mode, .settings)
        XCTAssertTrue(delegate.panelController.handleSettingsKeyDown(keyCode: 13, modifiers: .command))
        XCTAssertFalse(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .history)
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

    func testStatusItemReflectsPasteboardAccessNeedsAttentionLive() throws {
        _ = NSApplication.shared
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        XCTAssertEqual(
            AppDelegate.statusItemSymbolName(isPaused: false, pasteboardAccessNeedsAttention: false),
            "clipboard"
        )
        XCTAssertEqual(
            AppDelegate.statusItemSymbolName(isPaused: false, pasteboardAccessNeedsAttention: true),
            "exclamationmark.triangle"
        )
        XCTAssertEqual(
            AppDelegate.statusItemSymbolName(isPaused: true, pasteboardAccessNeedsAttention: true),
            "pause.circle"
        )
        XCTAssertEqual(
            AppDelegate.statusItemDescription(
                isPaused: false,
                hasHistoryWriteFailure: true,
                pasteboardAccessNeedsAttention: true
            ),
            "Bufer — clipboard history\nPasteboard access required — allow in System Settings\nCouldn't update history on disk"
        )

        delegate.configureStatusItem()
        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.clipboardMonitor.start()
        XCTAssertEqual(button.toolTip, "Bufer — clipboard history")

        context.reader.accessBehavior = .ask
        context.reader.changeCount = 1
        delegate.clipboardMonitor.pollOnce()
        XCTAssertEqual(delegate.settings.pasteboardAccessState, .requiresApproval)
        XCTAssertTrue(delegate.settings.pasteboardAccessNeedsAttention)
        XCTAssertNotNil(button.image)
        XCTAssertFalse(button.appearsDisabled)
        XCTAssertEqual(
            button.toolTip,
            "Bufer — clipboard history\nPasteboard access required — allow in System Settings"
        )

        delegate.settings.setTrackingPaused(true)
        XCTAssertTrue(button.appearsDisabled)
        XCTAssertEqual(
            button.toolTip,
            "Bufer — tracking paused\nPasteboard access required — allow in System Settings"
        )

        delegate.settings.setTrackingPaused(false)
        context.reader.accessBehavior = .alwaysDeny
        delegate.settings.refreshPermissions()
        XCTAssertEqual(delegate.settings.pasteboardAccessState, .denied)
        XCTAssertEqual(
            button.toolTip,
            "Bufer — clipboard history\nPasteboard access required — allow in System Settings"
        )

        context.reader.accessBehavior = .alwaysAllow
        delegate.settings.refreshPermissions()
        XCTAssertFalse(delegate.settings.pasteboardAccessNeedsAttention)
        XCTAssertEqual(button.toolTip, "Bufer — clipboard history")
    }

    // MARK: - Updater configuration and startup

    func testUpdaterConfigurationStatusValidatesKeysAndFeedURLs() {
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

        let validFeeds = [
            "https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml",
            "https://updates.example.com./appcast.xml"
        ]
        for feed in validFeeds {
            XCTAssertEqual(
                AppDelegate.updaterConfigurationStatus(info: [
                    "SUFeedURL": feed,
                    "SUPublicEDKey": validKey
                ]),
                .valid,
                "Expected valid feed URL: \(feed)"
            )
        }

        let rejectedFeeds = [
            "https://user:pass@github.com/appcast.xml",
            "https://user@github.com/appcast.xml",
            "https://:pass@github.com/appcast.xml",
            "https://@github.com/appcast.xml",
            "https://localhost/appcast.xml",
            "https://LOCALHOST/appcast.xml",
            "https://localhost:8443/appcast.xml",
            "https://localhost./appcast.xml",
            "https://updates.localhost/appcast.xml",
            "https://intranet/appcast.xml",
            "https://intranet:8443/appcast.xml",
            "https://intranet./appcast.xml",
            "https://.github.com/appcast.xml",
            "https://github..com/appcast.xml"
        ]
        for feed in rejectedFeeds {
            XCTAssertEqual(
                AppDelegate.updaterConfigurationStatus(info: [
                    "SUFeedURL": feed,
                    "SUPublicEDKey": validKey
                ]),
                .invalid,
                "Expected invalid feed URL: \(feed)"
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

    func testApplicationShouldTerminateBoundsHangingFlushAndCancelsBackgroundWork() async throws {
        let captureStarted = DispatchSemaphore(value: 0)
        let releaseCapture = DispatchSemaphore(value: 0)
        var didReleaseCapture = false
        defer {
            if !didReleaseCapture {
                releaseCapture.signal()
            }
        }

        let linkFetcher = AppDelegateSuspendingLinkMetadataFetcher()
        let imageExtractor = AppDelegateSuspendingImageTextExtractor()
        var config = BuferConfig.default
        config.fetchLinkPreviews = true

        let context = try makeContext(
            initialConfig: config,
            environment: [AppDelegate.disableUpdaterEnvironmentKey: "1"],
            recordCapture: { _, _, _, _ in
                captureStarted.signal()
                _ = releaseCapture.wait(timeout: .now() + .seconds(5))
                return true
            },
            linkMetadataFetcher: linkFetcher,
            imageTextExtractor: imageExtractor,
            shutdownFlushTimeout: .milliseconds(80)
        )
        defer { cleanUp(context) }
        let delegate = context.delegate
        let app = NSApplication.shared

        _ = try context.historyStore.record(
            snapshot: PasteboardSnapshot(
                plainText: "https://example.com/shutdown-test",
                urlString: "https://example.com/shutdown-test"
            ),
            config: config,
            now: Date()
        )
        let imageItem = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(), imageIsPNG: true),
                config: config,
                now: Date().addingTimeInterval(1)
            )
        )

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        XCTAssertNotNil(delegate.maintenanceTimer)
        let initialMaintenanceTask = delegate.maintenanceTask
        XCTAssertNotNil(initialMaintenanceTask)

        delegate.historyViewModel.reloadItems()
        delegate.historyViewModel.selectItem(imageItem.id)
        delegate.historyViewModel.startCopyTextFromImageTask()
        delegate.historyViewModel.showStatusBanner("Working")
        XCTAssertEqual(delegate.historyViewModel.statusBannerMessage, "Working")

        let linkStarted = await linkFetcher.waitUntilStarted(timeout: .seconds(2))
        XCTAssertTrue(linkStarted)
        let extractionStarted = await imageExtractor.waitUntilStarted(timeout: .seconds(2))
        XCTAssertTrue(extractionStarted)

        context.reader.changeCount = 1
        context.reader.snapshot = PasteboardSnapshot(plainText: "hanging-shutdown-capture")
        delegate.clipboardMonitor.pollOnce()
        XCTAssertEqual(captureStarted.wait(timeout: .now() + .seconds(2)), .success)

        let start = ContinuousClock.now
        let firstReply = delegate.applicationShouldTerminate(app)
        let secondReply = delegate.applicationShouldTerminate(app)
        XCTAssertEqual(firstReply, .terminateLater)
        XCTAssertEqual(secondReply, .terminateLater)
        XCTAssertTrue(delegate.isTerminating)
        XCTAssertNil(delegate.maintenanceTimer)
        XCTAssertNil(delegate.maintenanceTask)
        XCTAssertTrue(initialMaintenanceTask?.isCancelled ?? false)
        XCTAssertNil(delegate.historyViewModel.statusBannerMessage)

        await delegate.terminationTask?.value
        let elapsed = ContinuousClock.now - start

        XCTAssertLessThan(elapsed, .seconds(2), "Shutdown flush must be bounded by shutdownFlushTimeout")
        XCTAssertEqual(context.terminationRecorder.replies, [true])

        let linkCancelled = await linkFetcher.waitUntilCancelled(timeout: .seconds(2))
        XCTAssertTrue(linkCancelled)
        let extractionCancelled = await imageExtractor.waitUntilCancelled(timeout: .seconds(2))
        XCTAssertTrue(extractionCancelled)

        didReleaseCapture = true
        releaseCapture.signal()
        await delegate.clipboardMonitor.flushPendingCaptures()
        XCTAssertEqual(context.terminationRecorder.replies, [true])
        XCTAssertEqual(delegate.applicationShouldTerminate(app), .terminateLater)
        XCTAssertEqual(context.terminationRecorder.replies, [true])
    }

    func testRunMaintenanceRespectsCancellationWithoutModifyingHistory() async throws {
        var config = BuferConfig.default
        config.retentionPeriod = .sevenDays
        let context = try makeContext(
            initialConfig: config,
            environment: [AppDelegate.disableUpdaterEnvironmentKey: "1"]
        )
        defer { cleanUp(context) }
        let delegate = context.delegate

        let oldDate = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        let oldItem = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(plainText: "expired-before-cancel"),
                config: .default,
                now: oldDate
            )
        )

        let cancelledTask = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await delegate.runMaintenance()
        }
        let removed = await cancelledTask.value

        XCTAssertEqual(removed, 0)
        XCTAssertTrue(context.historyStore.items.contains(where: { $0.id == oldItem.id }))
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 0)
    }

    func testMonitorAndHistoryClearCallbacksReloadHistoryViewModel() async throws {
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

        let cleared = await delegate.settings.clearUnpinnedHistory()
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(delegate.historyViewModel.totalItemCount, 0)
        XCTAssertTrue(delegate.historyViewModel.sections.isEmpty)
    }

    func testHotkeyTriggerClosesPopoverAndTogglesPanel() throws {
        _ = NSApplication.shared
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate
        let activeID = try XCTUnwrap(context.registrar.activeIDs.last)

        delegate.showSettings()
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .settings)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertFalse(delegate.panelController.isVisible)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .history)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID &+ 99)
        XCTAssertTrue(delegate.panelController.isVisible)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertFalse(delegate.panelController.isVisible)

        delegate.hotkeyManager.handleHotKeyPressed(id: activeID)
        XCTAssertTrue(delegate.panelController.isVisible)
    }

    func testOpenHistoryBringsAlreadyVisiblePanelToFrontPreservingState() async throws {
        _ = NSApplication.shared
        let context = try makeContext()
        defer { cleanUp(context) }
        let delegate = context.delegate

        delegate.contextOpenHistory()
        XCTAssertTrue(delegate.panelController.isVisible)
        delegate.historyViewModel.searchQuery = "keep-filter"
        context.trust.trusted = true

        let generationBefore = delegate.panelController.presentationGeneration
        let focusBefore = delegate.historyViewModel.searchFocusRequestID

        // Queue a stale resign-key dismissal right before openHistory() brings the panel to front.
        delegate.panelController.windowDidResignKey(
            Notification(name: NSWindow.didResignKeyNotification)
        )
        delegate.contextOpenHistory()

        await Task.yield()
        try await Task.sleep(for: .milliseconds(25))

        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertGreaterThan(delegate.panelController.presentationGeneration, generationBefore)
        XCTAssertGreaterThan(delegate.historyViewModel.searchFocusRequestID, focusBefore)
        XCTAssertEqual(delegate.historyViewModel.searchQuery, "keep-filter")
        XCTAssertTrue(delegate.historyViewModel.isAccessibilityGranted)

        let generationBeforeDirectOpen = delegate.panelController.presentationGeneration
        delegate.openHistory()
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertGreaterThan(
            delegate.panelController.presentationGeneration,
            generationBeforeDirectOpen
        )
    }

    func testAppearancePropagationUpdatesPanelAndContent() throws {
        let context = try makeContext(initialConfig: BuferConfig(appearanceMode: .light))
        defer { cleanUp(context) }
        let delegate = context.delegate

        XCTAssertEqual(delegate.panelController.panelAppearance?.name, .aqua)

        delegate.settings.setAppearance(.dark)
        XCTAssertEqual(delegate.settings.appearance, .dark)
        XCTAssertEqual(delegate.panelController.panelAppearance?.name, .darkAqua)

        delegate.showSettings()
        XCTAssertEqual(delegate.panelController.panelAppearance?.name, .darkAqua)

        delegate.settings.setAppearance(.system)
        XCTAssertNil(delegate.panelController.panelAppearance)
    }

    func testSecondaryInstanceActivationAndReopenShowPanelIdempotently() throws {
        _ = NSApplication.shared
        let context = try makeContext(
            initialConfig: BuferConfig(isTrackingPaused: true),
            environment: [AppDelegate.disableUpdaterEnvironmentKey: "1"]
        )
        defer { cleanUp(context) }
        let delegate = context.delegate

        XCTAssertEqual(context.gate.claimSession(), .primary)
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )

        XCTAssertFalse(delegate.panelController.isVisible)

        context.channel.trigger()
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .history)

        delegate.panelController.hide(restoreFocus: false)
        XCTAssertFalse(delegate.panelController.isVisible)

        XCTAssertTrue(
            delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        )
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.mode, .history)

        context.channel.trigger()
        XCTAssertTrue(delegate.panelController.isVisible)

        XCTAssertTrue(
            delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        )
        XCTAssertTrue(delegate.panelController.isVisible)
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
        let fixture = try makeCorruptConfigContext(
            prefix: "BuferCorruptConfig",
            preservedText: "keep old history"
        )
        defer { removeTestDirectory(fixture.directory) }
        let context = try makeContext(
            environment: [
                AppDelegate.disableUpdaterEnvironmentKey: "1",
                AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
            ],
            directory: fixture.directory,
            historyStore: fixture.historyStore,
            savesInitialConfig: false
        )
        let delegate = context.delegate

        XCTAssertTrue(delegate.settings.hasUnreadableConfig)
        XCTAssertTrue(delegate.settings.isTrackingPaused)
        XCTAssertFalse(delegate.settings.fetchLinkPreviews)
        XCTAssertNotNil(delegate.settings.configErrorMessage)

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.maintenanceTask?.value

        XCTAssertFalse(delegate.clipboardMonitor.isRunning)
        XCTAssertEqual(fixture.historyStore.items.map(\.id), [fixture.preservedItem.id])
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    func testProductionBootstrapLoadsCorruptConfigOnceAndPreservesDegradedMode() async throws {
        _ = NSApplication.shared
        let fixture = try makeCorruptConfigContext(
            prefix: "BuferProductionBootstrapCorruptConfig",
            preservedText: "keep old history across production bootstrap",
            recordedAt: Date().addingTimeInterval(-90 * 24 * 60 * 60)
        )
        defer { removeTestDirectory(fixture.directory) }
        let directory = fixture.directory
        let configDirectory = fixture.configDirectory
        let historyStore = fixture.historyStore
        let configStore = fixture.configStore
        let updaterFactory = AppDelegateUpdaterFactoryStub()
        var monitorBootstrapConfig: BuferConfig?
        let delegate = AppDelegate(
            bootstrappingConfigStore: configStore,
            historyStore: historyStore,
            makeClipboardMonitor: { store, config in
                monitorBootstrapConfig = config
                return ClipboardMonitor(
                    reader: TestPasteboardReader(),
                    frontmostAppProvider: TestFrontmostAppProvider(),
                    store: store,
                    config: config
                )
            },
            hotkeyManager: HotkeyManager(
                registrar: TestHotkeyRegistrar(),
                notificationCenter: NotificationCenter(),
                wakeNotificationName: Notification.Name("BuferProductionBootstrapCorruptConfig.wake")
            ),
            updates: UpdateViewModel(installedVersion: "26.12.19.1", canonicalVersion: "26.12.19.1"),
            accessibilityChecker: TestAccessibilityTrustChecker(),
            urlOpener: TestURLOpener(),
            loginItem: LoginItemController(service: TestLoginItemService()),
            singleInstanceGate: SingleInstanceGate(
                lock: InstanceLock(url: directory.appendingPathComponent("instance.lock")),
                channel: AppDelegateActivationChannel(),
                sleep: { _ in }
            ),
            workspaceNotificationCenter: NotificationCenter(),
            environment: [
                AppDelegate.disableUpdaterEnvironmentKey: "1",
                AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
            ],
            makeUpdater: { updaterFactory.make(report: $0) }
        )
        defer {
            delegate.applicationWillTerminate(
                Notification(name: NSApplication.willTerminateNotification)
            )
        }

        XCTAssertEqual(monitorBootstrapConfig, BuferConfigStore.degradedDefault)
        XCTAssertTrue(delegate.settings.hasUnreadableConfig)
        XCTAssertTrue(delegate.settings.isTrackingPaused)
        XCTAssertFalse(delegate.settings.fetchLinkPreviews)
        XCTAssertNotNil(delegate.settings.configErrorMessage)
        XCTAssertFalse(delegate.clipboardMonitor.isRunning)

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        await delegate.maintenanceTask?.value

        XCTAssertFalse(delegate.clipboardMonitor.isRunning)
        let removed = await delegate.runMaintenance()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(fixture.historyStore.items.map(\.id), [fixture.preservedItem.id])

        let entries = try FileManager.default.contentsOfDirectory(atPath: configDirectory.path)
        let backups = entries.filter {
            $0.hasPrefix("config.corrupt-") && $0.hasSuffix(".json")
        }
        XCTAssertEqual(backups.count, 1)
        XCTAssertFalse(entries.contains("config.json"))
        let backupURL = configDirectory.appendingPathComponent(try XCTUnwrap(backups.first))
        XCTAssertEqual(try Data(contentsOf: backupURL), fixture.corruptPayload)
    }

    func testMaintenanceCleansStalePreviewFilesAndKeepsRecentOnes() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }

        let (staleFile, recentFile) = try seedPreviewFiles(
            in: context.previewDirectory,
            staleName: "stale-shot.png",
            recentName: "recent-shot.png"
        )
        let externalFile = context.directory.appendingPathComponent("outside.png")
        try Data("outside".utf8).write(to: externalFile)

        let symlinkInside = context.previewDirectory.appendingPathComponent("link-to-outside.png")
        try FileManager.default.createSymbolicLink(at: symlinkInside, withDestinationURL: externalFile)

        _ = await context.delegate.runMaintenance()

        XCTAssertFalse(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalFile.path))

        let attributes = try FileManager.default.attributesOfItem(atPath: context.previewDirectory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(permissions, 0o700)
    }

    func testMaintenanceAndPurgeRefuseSymlinkedPreviewDirectoryWithoutTouchingTarget() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }

        let targetDirectory = context.directory.appendingPathComponent("target-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        let targetFile = targetDirectory.appendingPathComponent("important.png")
        try Data("do-not-delete".utf8).write(to: targetFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-48 * 60 * 60)],
            ofItemAtPath: targetFile.path
        )

        try FileManager.default.createSymbolicLink(
            at: context.previewDirectory,
            withDestinationURL: targetDirectory
        )

        _ = await context.delegate.runMaintenance()
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFile.path))

        let purged = SystemImageAnnotator.purgeAllPreviews(in: context.previewDirectory)
        XCTAssertEqual(purged, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFile.path))
    }

    func testClearHistoryPurgesAllPreviewFiles() async throws {
        let context = try makeContext()
        defer { cleanUp(context) }

        let (staleFile, recentFile) = try seedPreviewFiles(
            in: context.previewDirectory,
            staleName: "old.png",
            recentName: "new.png"
        )

        _ = try context.historyStore.record(
            snapshot: PasteboardSnapshot(plainText: "entry"),
            config: .default
        )
        context.confirmationBox.result = true
        context.delegate.contextClearHistory()
        await context.delegate.waitForPendingContextClearHistory()

        XCTAssertFalse(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentFile.path))
    }

    func testSystemImageAnnotatorLazyCleanupOnOpenInPreview() throws {
        let directory = try makeTestDirectory(prefix: "BuferAnnotatorTests")
        defer { removeTestDirectory(directory) }

        let previewDirectory = directory.appendingPathComponent("bufer-preview", isDirectory: true)
        let fixedNow = Date(timeIntervalSince1970: 1_766_000_000)
        let (staleFile, recentFile) = try seedPreviewFiles(
            in: previewDirectory,
            now: fixedNow
        )

        var openedURLs: [URL] = []
        let annotator = SystemImageAnnotator(
            previewDirectoryURL: previewDirectory,
            now: { fixedNow },
            openHandler: { url in
                openedURLs.append(url)
                return true
            }
        )

        XCTAssertTrue(annotator.openInPreview(Data([0x89, 0x50, 0x4E, 0x47]), suggestedName: "Shot"))
        XCTAssertEqual(openedURLs.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(openedURLs.first).path))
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
        XCTAssertEqual(thirdFile.lastPathComponent.count, 48 + "-".count + 8 + ".png".count)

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

    func testCorruptConfigStaysDegradedAcrossLaunchesUntilSettingsAreSaved() async throws {
        let fixture = try makeCorruptConfigContext(
            prefix: "BuferCorruptRelaunch",
            preservedText: "older than default retention",
            recordedAt: Date().addingTimeInterval(-90 * 24 * 60 * 60)
        )
        defer { removeTestDirectory(fixture.directory) }

        func launch() async throws -> AppDelegateTestContext {
            let context = try makeContext(
                environment: [
                    AppDelegate.disableUpdaterEnvironmentKey: "1",
                    AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
                ],
                directory: fixture.directory,
                savesInitialConfig: false
            )
            context.delegate.applicationDidFinishLaunching(
                Notification(name: NSApplication.didFinishLaunchingNotification)
            )
            await context.delegate.maintenanceTask?.value
            return context
        }
        func quit(_ context: AppDelegateTestContext) {
            context.delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }

        for launchNumber in 1...2 {
            let context = try await launch()
            XCTAssertEqual(context.delegate.settings.configLoadStatus, .corruptPreserved, "Launch \(launchNumber)")
            XCTAssertTrue(context.delegate.settings.isTrackingPaused, "Launch \(launchNumber)")
            XCTAssertFalse(context.delegate.clipboardMonitor.isRunning, "Launch \(launchNumber)")
            XCTAssertEqual(context.historyStore.items.map(\.id), [fixture.preservedItem.id], "Launch \(launchNumber)")
            if launchNumber == 2 {
                context.delegate.settings.setTrackingPaused(false)
            }
            quit(context)
        }

        let recovered = try await launch()
        XCTAssertEqual(recovered.delegate.settings.configLoadStatus, .loaded)
        XCTAssertFalse(recovered.delegate.settings.isTrackingPaused)
        XCTAssertTrue(recovered.delegate.clipboardMonitor.isRunning)
        quit(recovered)
    }

    func testCaptureWriteFailureShowsContentFreeStatusUntilNextSuccess() async throws {
        let attempts = LockedCounter()
        let context = try makeContext(recordCapture: { _, _, _, _ in
            if attempts.increment() == 1 {
                throw BuferPrivateStorageError.writeFailed(ENOSPC)
            }
            return true
        })
        defer { cleanUp(context) }
        let delegate = context.delegate
        delegate.configureStatusItem()
        let button = try XCTUnwrap(delegate.statusItem?.button)
        let normalToolTip = button.toolTip
        delegate.clipboardMonitor.start()

        context.reader.snapshot = PasteboardSnapshot(plainText: "secret clipboard text")
        context.reader.changeCount = 1
        delegate.clipboardMonitor.pollOnce()
        await delegate.clipboardMonitor.flushPendingCaptures()
        XCTAssertTrue(delegate.settings.hasHistoryWriteFailure)
        XCTAssertEqual(
            button.toolTip,
            "Bufer — clipboard history\nCouldn't update history on disk"
        )

        context.reader.changeCount = 2
        delegate.clipboardMonitor.pollOnce()
        await delegate.clipboardMonitor.flushPendingCaptures()
        XCTAssertFalse(delegate.settings.hasHistoryWriteFailure)
        XCTAssertEqual(button.toolTip, normalToolTip)
    }

    func testTerminationAwaitsPendingUserMutationBeforeFlushAndReply() async throws {
        let context = try makeContext(shutdownFlushTimeout: .seconds(2))
        defer { cleanUp(context) }
        let delegate = context.delegate
        let item = try XCTUnwrap(
            try context.historyStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "delete-on-termination",
                    pasteboardTypes: ["public.utf8-plain-text"]
                ),
                config: .default,
                now: Date()
            )
        )
        delegate.historyViewModel.reloadItems()
        delegate.historyViewModel.selectItem(item.id)

        let gate = MutationHookGate()
        context.historyStore.onBeforeAsyncOperationForTesting = { gate.enter() }
        let deleteTask = Task { @MainActor in
            await delegate.historyViewModel.performDeleteSelected()
        }
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(
            context.terminationRecorder.replies.isEmpty,
            "Termination must await pending user mutations before flushing and replying"
        )

        gate.release()
        await deleteTask.value
        await delegate.terminationTask?.value
        context.historyStore.onBeforeAsyncOperationForTesting = nil

        XCTAssertEqual(context.terminationRecorder.replies, [true])
        XCTAssertNil(context.historyStore.items.first(where: { $0.id == item.id }))
        let reloaded = HistoryStore(
            directoryURL: context.directory.appendingPathComponent("history", isDirectory: true)
        )
        XCTAssertNil(reloaded.items.first(where: { $0.id == item.id }))
    }

    func testTerminationIsBoundedWhileAnotherWriteHoldsTheStoreLock() async throws {
        let parent = try makeTestDirectory(prefix: "BuferBlockedStore")
        defer { removeTestDirectory(parent) }
        let fileManager = BlockingDirectoryFileManager()
        defer { fileManager.release() }
        let storeRoot = parent.appendingPathComponent("root", isDirectory: true)
        let store = HistoryStore(
            directoryURL: storeRoot.appendingPathComponent("history", isDirectory: true),
            fileManager: fileManager
        )
        let context = try makeContext(shutdownFlushTimeout: .milliseconds(80), historyStore: store)
        defer { cleanUp(context) }

        // With its parent gone, the next write recreates the directory while holding the store lock.
        try FileManager.default.removeItem(at: storeRoot)
        fileManager.blockNextCreation()
        let blockedWrite = Task.detached { _ = try? store.flush() }
        XCTAssertEqual(fileManager.waitUntilBlocked(), .success)

        let start = ContinuousClock.now
        XCTAssertEqual(context.delegate.applicationShouldTerminate(.shared), .terminateLater)
        await context.delegate.terminationTask?.value
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        XCTAssertEqual(context.terminationRecorder.replies, [true])

        fileManager.release()
        await blockedWrite.value
    }

    func testNormalTerminationUpgradesLegacyHistoryManifest() async throws {
        let directory = try makeTestDirectory(prefix: "BuferLegacyQuit")
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        let historyURL = historyDirectory.appendingPathComponent("history.json")
        try JSONEncoder().encode([makeItem(title: "legacy", plainText: "legacy")]).write(to: historyURL)
        let context = try makeContext(directory: directory)
        defer { cleanUp(context) }

        XCTAssertEqual(context.delegate.applicationShouldTerminate(.shared), .terminateLater)
        await context.delegate.terminationTask?.value

        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any]
        XCTAssertEqual(manifest?["schemaVersion"] as? Int, HistoryStore.currentSchemaVersion)
    }

    func testDataDirectoryOverrideIsolatesPreviewCleanupAndPurge() async throws {
        let directory = try makeTestDirectory(prefix: "BuferPreviewIsolation")
        let context = try makeContext(
            environment: [BuferConstants.dataDirectoryEnvironmentKey: directory.path],
            directory: directory,
            usesDefaultPreviewDirectory: true
        )
        defer { cleanUp(context) }
        try seedPreviewFiles(in: context.previewDirectory)

        _ = await context.delegate.runMaintenance()
        XCTAssertEqual(directoryEntryNames(at: context.previewDirectory), ["recent.png"])

        _ = await context.delegate.settings.clearUnpinnedHistory()
        XCTAssertEqual(directoryEntryNames(at: context.previewDirectory), [])
    }

    func testCopyFromPanelIsNotCapturedBackIntoHistory() async throws {
        let writer = AppDelegatePasteboardWriterStub(changeCount: 41)
        let context = try makeContext(pasteboardWriter: writer)
        defer { cleanUp(context) }
        let delegate = context.delegate
        _ = try context.historyStore.record(snapshot: PasteboardSnapshot(plainText: "own copy"))
        delegate.historyViewModel.reloadItems()
        context.reader.changeCount = 41
        delegate.clipboardMonitor.start()

        let copied = await delegate.historyViewModel.performCopy()
        XCTAssertNotNil(copied)
        XCTAssertEqual(writer.payloads.map(\.plainText), ["own copy"])
        let timesCopied = context.historyStore.items.first?.timesCopied

        context.reader.snapshot = PasteboardSnapshot(plainText: "own copy")
        context.reader.changeCount = writer.changeCount
        delegate.clipboardMonitor.pollOnce()
        await delegate.clipboardMonitor.flushPendingCaptures()
        XCTAssertEqual(context.reader.payloadReadCount, 0)
        XCTAssertEqual(context.historyStore.items.map(\.timesCopied), [timesCopied])

        context.reader.changeCount += 1
        delegate.clipboardMonitor.pollOnce()
        await delegate.clipboardMonitor.flushPendingCaptures()
        XCTAssertEqual(context.reader.payloadReadCount, 1, "A later external copy must still be read")
    }

    func testApplicationShouldTerminateCancelsInFlightPasteAndKeepOpenWithoutReopeningPanel() async throws {
        let writer = AppDelegatePasteboardWriterStub(changeCount: 10)
        let context = try makeContext(
            shutdownFlushTimeout: .seconds(2),
            pasteboardWriter: writer
        )
        defer { cleanUp(context) }
        let delegate = context.delegate

        let item = try XCTUnwrap(
            try context.historyStore.record(snapshot: PasteboardSnapshot(plainText: "keep-open-shutdown"))
        )
        delegate.historyViewModel.reloadItems()
        delegate.panelController.show(previousApplication: NSRunningApplication.current)
        XCTAssertTrue(delegate.panelController.isVisible)

        // Non-matching PID guarantees SystemTargetAppActivator never reports frontmost and never posts ⌘V.
        let nonFrontmostTarget = TargetApplication(processIdentifier: -1)
        let pasteTask = Task { @MainActor in
            await delegate.pasteDispatcher.pasteAndKeepOpen(item: item, target: nonFrontmostTarget)
        }
        let closeDeadline = ContinuousClock.now + .seconds(1)
        while delegate.panelController.isVisible && ContinuousClock.now < closeDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(delegate.panelController.isVisible)
        let generationAfterClose = delegate.panelController.presentationGeneration

        let start = ContinuousClock.now
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        let outcome = await pasteTask.value
        let cancelElapsed = ContinuousClock.now - start

        await delegate.terminationTask?.value

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertLessThan(cancelElapsed, .milliseconds(450))
        XCTAssertEqual(context.terminationRecorder.replies, [true])
        XCTAssertFalse(delegate.panelController.isVisible)
        XCTAssertEqual(delegate.panelController.presentationGeneration, generationAfterClose)
    }

    func testAppDelegateManualShowCancelsInFlightPasteAndKeepOpen() async throws {
        let writer = AppDelegatePasteboardWriterStub(changeCount: 10)
        let context = try makeContext(pasteboardWriter: writer)
        defer { cleanUp(context) }
        let delegate = context.delegate

        let item = try XCTUnwrap(
            try context.historyStore.record(snapshot: PasteboardSnapshot(plainText: "keep-open-reopen"))
        )
        delegate.historyViewModel.reloadItems()
        delegate.panelController.show(previousApplication: nil)

        let nonFrontmostTarget = TargetApplication(processIdentifier: -1)
        let pasteTask = Task { @MainActor in
            await delegate.pasteDispatcher.pasteAndKeepOpen(item: item, target: nonFrontmostTarget)
        }
        let closeDeadline = ContinuousClock.now + .seconds(1)
        while delegate.panelController.isVisible && ContinuousClock.now < closeDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(delegate.panelController.isVisible)

        let start = ContinuousClock.now
        delegate.panelController.show(previousApplication: NSRunningApplication.current)
        let outcome = await pasteTask.value
        let cancelElapsed = ContinuousClock.now - start

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertLessThan(cancelElapsed, .milliseconds(450))
        XCTAssertTrue(delegate.panelController.isVisible)
        XCTAssertEqual(
            delegate.panelController.viewModel.targetApplication?.processIdentifier,
            NSRunningApplication.current.processIdentifier
        )
    }

    func testManualPanelRepresentationCancelsInFlightPasteAndKeepOpenWithoutClobberingTargetOrReopening() async throws {
        let directory = try makeTestDirectory(prefix: "BuferPanelCancelDispatch")
        defer { removeTestDirectory(directory) }
        let store = HistoryStore(directoryURL: directory)
        let item = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "reopen-guard"))
        )

        let closer = PanelCloser()
        let trust = TestAccessibilityTrustChecker()
        let writer = AppDelegatePasteboardWriterStub(changeCount: 20)
        let activator = AppDelegateTargetActivatorStub()
        let poster = AppDelegateEventPosterStub()
        let sleepGate = AppDelegateSleepGate()
        var reopenCount = 0

        let dispatcher = PasteDispatcher(
            trustChecker: trust,
            pasteboard: writer,
            payloadLoader: HistoryStorePastePayloadLoader(store: store),
            activator: activator,
            modifierChecker: AppDelegateModifierCheckerStub(),
            eventPoster: poster,
            closePanel: { closer.close() },
            reopenPanel: {
                reopenCount += 1
                closer.reopen()
            },
            sleep: { _ in
                await sleepGate.wait()
            },
            activationPollAttempts: 10,
            modifierWaitAttempts: 10
        )
        let controller = ClipboardPanelController(
            store: store,
            accessibilityChecker: trust,
            pasteDispatcher: dispatcher
        )
        closer.controller = controller

        // 1. Normal pasteAndKeepOpen still reopens via reappearPreservingState().
        activator.defaultFrontmost = true
        let normalOutcome = await dispatcher.pasteAndKeepOpen(
            item: item,
            target: TargetApplication(runningApplication: .current)
        )
        XCTAssertEqual(normalOutcome, .pasted)
        XCTAssertEqual(poster.postCount, 1)
        XCTAssertEqual(reopenCount, 1)
        XCTAssertTrue(controller.isVisible)

        // 2. Manual show() during activation wait cancels stale pasteAndKeepOpen and keeps new target.
        activator.defaultFrontmost = false
        poster.reset()
        reopenCount = 0
        sleepGate.arm()
        let staleTarget = TargetApplication(processIdentifier: 99_999, bundleIdentifier: "com.example.Old")
        controller.show(previousApplication: nil)
        let showTask = Task { @MainActor in
            await dispatcher.pasteAndKeepOpen(item: item, target: staleTarget)
        }
        await sleepGate.waitUntilEntered()
        XCTAssertFalse(controller.isVisible)

        controller.show(previousApplication: .current)
        let generationAfterShow = controller.presentationGeneration
        sleepGate.release()
        let showCancelledOutcome = await showTask.value

        XCTAssertEqual(showCancelledOutcome, .cancelled)
        XCTAssertEqual(poster.postCount, 0)
        XCTAssertEqual(reopenCount, 0)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.presentationGeneration, generationAfterShow)
        XCTAssertEqual(
            controller.viewModel.targetApplication?.processIdentifier,
            NSRunningApplication.current.processIdentifier
        )

        // 3. Manual showSettings() during activation wait cancels stale pasteAndKeepOpen and keeps settings mode.
        sleepGate.arm()
        controller.show(previousApplication: nil)
        let settingsTask = Task { @MainActor in
            await dispatcher.pasteAndKeepOpen(item: item, target: staleTarget)
        }
        await sleepGate.waitUntilEntered()
        XCTAssertFalse(controller.isVisible)

        controller.showSettings(previousApplication: .current)
        let generationAfterSettings = controller.presentationGeneration
        sleepGate.release()
        let settingsCancelledOutcome = await settingsTask.value

        XCTAssertEqual(settingsCancelledOutcome, .cancelled)
        XCTAssertEqual(poster.postCount, 0)
        XCTAssertEqual(reopenCount, 0)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.mode, .settings)
        XCTAssertEqual(controller.presentationGeneration, generationAfterSettings)
        XCTAssertEqual(
            controller.viewModel.targetApplication?.processIdentifier,
            NSRunningApplication.current.processIdentifier
        )
    }

    private static func validUpdaterInfo() -> [String: Any] {
        [
            "SUFeedURL": "https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml",
            "SUPublicEDKey": Data(repeating: 0x11, count: 32).base64EncodedString()
        ]
    }

    private struct CorruptConfigContext {
        let directory: URL
        let configDirectory: URL
        let configURL: URL
        let corruptPayload: Data
        let configStore: BuferConfigStore
        let historyStore: HistoryStore
        let preservedItem: ClipboardItem
    }

    private func makeCorruptConfigContext(
        prefix: String,
        preservedText: String,
        recordedAt: Date = Date(timeIntervalSince1970: 1_577_836_800)
    ) throws -> CorruptConfigContext {
        let directory = try makeTestDirectory(prefix: prefix)
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let corruptPayload = Data("{corrupt".utf8)
        let configURL = configDirectory.appendingPathComponent("config.json")
        try corruptPayload.write(to: configURL)
        let historyStore = HistoryStore(directoryURL: historyDirectory)
        var unlimited = BuferConfig.default
        unlimited.retentionPeriod = .forever
        let preservedItem = try XCTUnwrap(
            try historyStore.record(
                snapshot: PasteboardSnapshot(plainText: preservedText),
                config: unlimited,
                now: recordedAt
            )
        )
        return CorruptConfigContext(
            directory: directory,
            configDirectory: configDirectory,
            configURL: configURL,
            corruptPayload: corruptPayload,
            configStore: BuferConfigStore(fileURL: configURL),
            historyStore: historyStore,
            preservedItem: preservedItem
        )
    }

    @discardableResult
    private func seedPreviewFiles(
        in previewDirectory: URL,
        staleName: String = "stale.png",
        recentName: String = "recent.png",
        now: Date = Date()
    ) throws -> (stale: URL, recent: URL) {
        try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
        let staleFile = previewDirectory.appendingPathComponent(staleName)
        let recentFile = previewDirectory.appendingPathComponent(recentName)
        try Data("stale".utf8).write(to: staleFile)
        try Data("recent".utf8).write(to: recentFile)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-25 * 60 * 60)],
            ofItemAtPath: staleFile.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60 * 60)],
            ofItemAtPath: recentFile.path
        )
        return (staleFile, recentFile)
    }

    private func makeContext(
        initialConfig: BuferConfig = .default,
        environment: [String: String] = [:],
        recordCapture: (@Sendable (PasteboardSnapshot, BuferConfig, Date, UInt64) throws -> Bool)? = nil,
        linkMetadataFetcher: (any LinkMetadataFetching)? = nil,
        imageTextExtractor: any ImageTextExtracting = VisionImageExtractor(),
        shutdownFlushTimeout: Duration = AppDelegate.defaultShutdownFlushTimeout,
        excludedAppPicker: AppDelegateExcludedAppPickerBox? = nil,
        directory existingDirectory: URL? = nil,
        historyStore existingHistoryStore: HistoryStore? = nil,
        savesInitialConfig: Bool = true,
        usesDefaultPreviewDirectory: Bool = false,
        pasteboardWriter: any PasteboardWriting = SystemPasteboardWriter()
    ) throws -> AppDelegateTestContext {
        _ = NSApplication.shared
        let directory = try existingDirectory ?? makeTestDirectory(prefix: "BuferAppDelegateTests")
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        let previewDirectory = directory.appendingPathComponent("bufer-preview", isDirectory: true)
        let historyStore = existingHistoryStore ?? HistoryStore(directoryURL: historyDirectory)
        let configStore = BuferConfigStore(
            fileURL: configDirectory.appendingPathComponent("config.json", isDirectory: false)
        )
        if savesInitialConfig {
            try configStore.save(initialConfig)
        }

        let reader = TestPasteboardReader()
        let provider = TestFrontmostAppProvider()
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: provider,
            store: historyStore,
            config: initialConfig,
            recordCapture: recordCapture
        )
        let registrar = TestHotkeyRegistrar()
        let hotkeyManager = HotkeyManager(
            registrar: registrar,
            notificationCenter: NotificationCenter(),
            wakeNotificationName: Notification.Name("BuferAppDelegateTests.wake")
        )
        let trust = TestAccessibilityTrustChecker()
        let opener = TestURLOpener()
        let loginService = TestLoginItemService()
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

        let pickerClosure: (@MainActor () -> URL?)? = excludedAppPicker.map { box in
            { @MainActor in box.pick() }
        }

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
            },
            linkMetadataFetcher: linkMetadataFetcher,
            imageTextExtractor: imageTextExtractor,
            pasteboardWriter: pasteboardWriter,
            shutdownFlushTimeout: shutdownFlushTimeout,
            previewDirectoryURL: usesDefaultPreviewDirectory ? nil : previewDirectory,
            excludedAppPicker: pickerClosure
        )

        return AppDelegateTestContext(
            delegate: delegate,
            directory: directory,
            previewDirectory: previewDirectory,
            historyStore: historyStore,
            registrar: registrar,
            reader: reader,
            trust: trust,
            loginService: loginService,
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
    let previewDirectory: URL
    let historyStore: HistoryStore
    let registrar: TestHotkeyRegistrar
    let reader: TestPasteboardReader
    let trust: TestAccessibilityTrustChecker
    let loginService: TestLoginItemService
    let updates: UpdateViewModel
    let gate: SingleInstanceGate
    let channel: AppDelegateActivationChannel
    let updaterFactory: AppDelegateUpdaterFactoryStub
    let scheduler: ManualUpdaterScheduler
    let terminationRecorder: AppDelegateTerminationRecorder
    let confirmationBox: AppDelegateConfirmationBox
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
    var onConfirm: (@MainActor () -> Void)?
    private(set) var confirmCount = 0

    func confirm() -> Bool {
        confirmCount += 1
        onConfirm?()
        return result
    }
}

@MainActor
private final class AppDelegateExcludedAppPickerBox {
    var handler: (@MainActor () -> URL?)?

    func pick() -> URL? {
        handler?()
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

private func pollUntil(timeout: Duration, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

private final class AppDelegateSuspendingLinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var cancelled = false

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        _ = urlString
        lock.withLock { started = true }
        do {
            try await Task.sleep(for: .seconds(30))
        } catch {
            lock.withLock { cancelled = true }
        }
        if Task.isCancelled {
            lock.withLock { cancelled = true }
        }
        return nil
    }

    func waitUntilStarted(timeout: Duration) async -> Bool {
        await pollUntil(timeout: timeout) { lock.withLock { started } }
    }

    func waitUntilCancelled(timeout: Duration) async -> Bool {
        await pollUntil(timeout: timeout) { lock.withLock { cancelled } }
    }
}

private final class AppDelegateSuspendingImageTextExtractor: ImageTextExtracting, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var cancelled = false

    func extractText(from imageData: Data) async -> String? {
        _ = imageData
        lock.withLock { started = true }
        do {
            try await Task.sleep(for: .seconds(30))
        } catch {
            lock.withLock { cancelled = true }
        }
        if Task.isCancelled {
            lock.withLock { cancelled = true }
        }
        return nil
    }

    func extractQRCode(from imageData: Data) async -> String? {
        await extractText(from: imageData)
    }

    func waitUntilStarted(timeout: Duration) async -> Bool {
        await pollUntil(timeout: timeout) { lock.withLock { started } }
    }

    func waitUntilCancelled(timeout: Duration) async -> Bool {
        await pollUntil(timeout: timeout) { lock.withLock { cancelled } }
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

@MainActor
private final class AppDelegatePasteboardWriterStub: PasteboardWriting {
    private(set) var changeCount: Int
    private(set) var payloads: [PasteboardPayload] = []

    init(changeCount: Int) {
        self.changeCount = changeCount
    }

    func write(_ payload: PasteboardPayload) -> Int? {
        payloads.append(payload)
        changeCount += 1
        return changeCount
    }
}

@MainActor
private final class AppDelegateTargetActivatorStub: TargetAppActivating {
    var defaultFrontmost = false

    func yieldActivation(to target: TargetApplication) {}
    func requestActivation(of target: TargetApplication) {}
    func isTargetFrontmost(_ target: TargetApplication) -> Bool { defaultFrontmost }
    func isTargetTerminated(_ target: TargetApplication) -> Bool { false }
}

@MainActor
private final class AppDelegateModifierCheckerStub: ModifierStateChecking {
    var hasHeldModifiers: Bool { false }
}

@MainActor
private final class AppDelegateEventPosterStub: SyntheticPastePosting {
    private(set) var postCount = 0

    func postCommandV() {
        postCount += 1
    }

    func reset() {
        postCount = 0
    }
}

private final class AppDelegateSleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var entered = false
    private var released = false
    private var enterWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func arm() {
        lock.withLock {
            armed = true
            entered = false
            released = false
            enterWaiter = nil
            releaseWaiter = nil
        }
    }

    func wait() async {
        let shouldSuspend = lock.withLock { armed && !released }
        guard shouldSuspend else { return }
        await withCheckedContinuation { continuation in
            let waiterToResume = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                entered = true
                if released {
                    continuation.resume()
                } else {
                    releaseWaiter = continuation
                }
                let waiter = enterWaiter
                enterWaiter = nil
                return waiter
            }
            waiterToResume?.resume()
        }
    }

    func waitUntilEntered() async {
        let alreadyEntered = lock.withLock { entered }
        if alreadyEntered { return }
        await withCheckedContinuation { continuation in
            lock.withLock {
                if entered {
                    continuation.resume()
                } else {
                    enterWaiter = continuation
                }
            }
        }
    }

    func release() {
        let waiters = lock.withLock { () -> (CheckedContinuation<Void, Never>?, CheckedContinuation<Void, Never>?) in
            armed = false
            released = true
            let result = (enterWaiter, releaseWaiter)
            enterWaiter = nil
            releaseWaiter = nil
            return result
        }
        waiters.0?.resume()
        waiters.1?.resume()
    }
}
