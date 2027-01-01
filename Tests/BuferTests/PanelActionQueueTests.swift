import AppKit
import Carbon.HIToolbox
import Foundation
import XCTest
@testable import Bufer
@testable import BuferCore

final class PanelActionQueueTests: TemporaryDirectoryTestCase {
    @MainActor
    func testActionsMenuReturnFollowedSynchronouslyByDownArrowExecutesCapturedActionAndItem() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let first = try recordText("First entry", at: date(14, 0), in: harness.store)
        let second = try recordText("Second entry", at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        XCTAssertEqual(viewModel.activeOverlay, .actionsMenu)

        let pinIndex = try XCTUnwrap(viewModel.filteredActions.firstIndex(where: { $0.kind == .togglePin }))
        let deleteIndex = try XCTUnwrap(viewModel.filteredActions.firstIndex(where: { $0.kind == .delete }))
        XCTAssertEqual(deleteIndex, pinIndex + 1, "Expected Delete immediately after Toggle Pin in Actions menu")
        viewModel.selectedActionIndex = pinIndex

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)

        // Rapidly move selection onto Delete before the enqueued task runs.
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedActionIndex, deleteIndex)

        await controller.waitForPendingHistoryActions()
        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertFalse(viewModel.isActionsMenuOpen)

        let updatedFirst = try XCTUnwrap(harness.store.items.first(where: { $0.id == first.id }))
        let updatedSecond = try XCTUnwrap(harness.store.items.first(where: { $0.id == second.id }))
        XCTAssertTrue(updatedFirst.isPinned)
        XCTAssertFalse(updatedSecond.isPinned)
    }

    @MainActor
    func testActionsMenuReturnFollowedSynchronouslyByEscapeAndSelectionMoveExecutesCapturedActionAndItem() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let first = try recordText("First entry", at: date(14, 0), in: harness.store)
        let second = try recordText("Second entry", at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.actionSearchQuery = "pin"
        XCTAssertEqual(viewModel.filteredActions.map(\.kind), [.togglePin])
        XCTAssertEqual(viewModel.selectedActionIndex, 0)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)

        // Escape clears the action filter, second Escape closes the menu, and Down moves list selection.
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertEqual(viewModel.actionSearchQuery, "")
        XCTAssertTrue(viewModel.isActionsMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, second.id)

        await controller.waitForPendingHistoryActions()
        XCTAssertFalse(controller.hasPendingHistoryActions)

        let updatedFirst = try XCTUnwrap(harness.store.items.first(where: { $0.id == first.id }))
        let updatedSecond = try XCTUnwrap(harness.store.items.first(where: { $0.id == second.id }))
        XCTAssertTrue(updatedFirst.isPinned)
        XCTAssertFalse(updatedSecond.isPinned)
    }

    @MainActor
    func testActionsMenuReturnDoubleTapBeforeExecutionDoesNotToggleTwice() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let item = try recordText("Single entry", at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .togglePin })
        )

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)

        await controller.waitForPendingHistoryActions()
        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == item.id })?.isPinned, true)
    }

    @MainActor
    func testActionsMenuReturnTracksPendingActionsAndMutationsUntilDrained() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let item = try recordText("Delete me", at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .delete })
        )

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer { harness.store.onBeforeAsyncOperationForTesting = nil }

        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)

        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(viewModel.hasPendingMutations)

        var didDrain = false
        let drainTask = Task { @MainActor in
            await controller.waitForPendingHistoryActions()
            await viewModel.waitForPendingMutations()
            didDrain = true
        }
        await Task.yield()
        XCTAssertFalse(didDrain)

        gate.release()
        await drainTask.value

        XCTAssertTrue(didDrain)
        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertFalse(viewModel.hasPendingMutations)
        XCTAssertNil(harness.store.items.first(where: { $0.id == item.id }))
    }

    @MainActor
    func testActionsMenuReturnCopyFollowedSynchronouslyByDownArrowAndEscapeCopiesCapturedItem() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let first = try recordText("Copy target", at: date(14, 0), in: harness.store)
        let second = try recordText("Other item", at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        let copyIndex = try XCTUnwrap(viewModel.filteredActions.firstIndex(where: { $0.kind == .copy }))
        viewModel.selectedActionIndex = copyIndex

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)

        // Move inside the menu, close the menu, and move list selection all before the queued task runs.
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, second.id)

        await controller.waitForPendingHistoryActions()
        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertEqual(harness.writer.payloads.map(\.plainText), ["Copy target"])
    }

    @MainActor
    func testActionsMenuReturnDeleteDrainsBeforeApplicationShouldTerminateReplies() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory(prefix: "BuferPanelActionQueueTerminationTests")
        let historyDirectory = directory.appendingPathComponent("history", isDirectory: true)
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        let historyStore = HistoryStore(directoryURL: historyDirectory)
        let configStore = BuferConfigStore(
            fileURL: configDirectory.appendingPathComponent("config.json", isDirectory: false)
        )
        try configStore.save(.default)

        let victim = try recordText("Quit delete victim", at: date(14, 0), in: historyStore)
        let survivor = try recordText("Quit survivor", at: date(13, 0), in: historyStore)

        let reader = TestPasteboardReader()
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: TestFrontmostAppProvider(),
            store: historyStore,
            config: .default
        )
        let hotkeyManager = HotkeyManager(
            registrar: TestHotkeyRegistrar(),
            notificationCenter: NotificationCenter(),
            wakeNotificationName: Notification.Name("PanelActionQueueTests.wake")
        )
        var terminationReplies: [Bool] = []
        let delegate = AppDelegate(
            configStore: configStore,
            historyStore: historyStore,
            clipboardMonitor: monitor,
            hotkeyManager: hotkeyManager,
            updates: UpdateViewModel(installedVersion: "26.12.27.1", canonicalVersion: "26.12.27.1"),
            accessibilityChecker: TestAccessibilityTrustChecker(trusted: false),
            urlOpener: TestURLOpener(),
            loginItem: LoginItemController(service: TestLoginItemService()),
            singleInstanceGate: SingleInstanceGate(
                lock: InstanceLock(url: directory.appendingPathComponent("instance.lock")),
                channel: NoopActivationChannel(),
                sleep: { _ in }
            ),
            workspaceNotificationCenter: NotificationCenter(),
            environment: [
                AppDelegate.disableUpdaterEnvironmentKey: "1",
                AppDelegate.disableLinkPreviewsEnvironmentKey: "1"
            ],
            makeUpdater: { _ in NoopUpdaterStarter() },
            replyToTermination: { _, allowed in
                terminationReplies.append(allowed)
            },
            pasteboardWriter: QueuePasteboardWriter(),
            shutdownFlushTimeout: .seconds(5),
            previewDirectoryURL: directory.appendingPathComponent("preview", isDirectory: true)
        )
        defer { delegate.panelController.hide() }

        delegate.historyViewModel.reloadItems()
        delegate.historyViewModel.selectItem(victim.id)

        XCTAssertTrue(
            delegate.panelController.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command)
        )
        delegate.historyViewModel.selectedActionIndex = try XCTUnwrap(
            delegate.historyViewModel.filteredActions.firstIndex(where: { $0.kind == .delete })
        )

        let gate = MutationHookGate()
        historyStore.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer { historyStore.onBeforeAsyncOperationForTesting = nil }

        // Trigger Return in ActionsMenu and quit synchronously on the very same MainActor tick.
        XCTAssertTrue(
            delegate.panelController.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: [])
        )
        XCTAssertTrue(delegate.panelController.hasPendingHistoryActions)
        let reply = delegate.applicationShouldTerminate(NSApp)
        XCTAssertEqual(reply, .terminateLater)

        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)
        XCTAssertTrue(terminationReplies.isEmpty)

        gate.release()
        if let terminationTask = delegate.terminationTask {
            await terminationTask.value
        } else {
            XCTFail("Expected terminationTask to be scheduled")
        }

        XCTAssertEqual(terminationReplies, [true])
        XCTAssertFalse(delegate.panelController.hasPendingHistoryActions)
        XCTAssertFalse(delegate.historyViewModel.hasPendingMutations)

        let reloaded = HistoryStore(directoryURL: historyDirectory)
        XCTAssertEqual(reloaded.items.map(\.id), [survivor.id])
    }

    @MainActor
    func testActionsMenuReturnOverlayActionDoesNotClobberNewerOverlayOrOpenOnHiddenPanel() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let item = try recordText("Overlay target", at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        // 1. Return on Rename followed synchronously by switching to Delete Recent must not clobber Delete Recent.
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .rename })
        )
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.shift, .command]))
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)

        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        viewModel.cancelDeleteRecent()

        // 2. Return on Rename followed synchronously by hiding the panel (Command-W) must not open Rename on a hidden panel.
        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        viewModel.selectItem(item.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .rename })
        )
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_W), modifiers: .command))
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(viewModel.activeOverlay)

        await controller.waitForPendingHistoryActions()
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(viewModel.activeOverlay)
    }

    @MainActor
    func testActionsMenuReturnQuickLookFollowedByEscapeAndCommandYDoesNotToggleQuickLookOff() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let item = try recordText("Quick Look target", at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .quickLook })
        )

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command))
        XCTAssertEqual(viewModel.activeOverlay, .quickLook)

        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(viewModel.activeOverlay, .quickLook)

        // Direct item-targeted Quick Look open is also idempotent and never toggles Quick Look off.
        await viewModel.performAction(.quickLook, itemID: item.id)
        XCTAssertEqual(viewModel.activeOverlay, .quickLook)
    }

    @MainActor
    func testActionsMenuReturnFollowedByReopeningActionsMenuDoesNotCloseNewSession() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel

        let first = try recordText("First entry", at: date(14, 0), in: harness.store)
        let second = try recordText("Second entry", at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        // 1. Committed non-overlay action (Toggle Pin) still executes, without closing a reopened ActionsMenu session.
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .togglePin })
        )
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        XCTAssertTrue(viewModel.isActionsMenuOpen)

        await controller.waitForPendingHistoryActions()
        XCTAssertTrue(viewModel.isActionsMenuOpen)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == first.id })?.isPinned, true)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == second.id })?.isPinned, false)

        // 2. Overlay action (Rename) does not clobber a newly reopened ActionsMenu session either.
        viewModel.selectedActionIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .rename })
        )
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        XCTAssertEqual(viewModel.activeOverlay, .actionsMenu)

        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(viewModel.activeOverlay, .actionsMenu)
    }

    @MainActor
    func testReturnCopyKeepOpenAndSecondaryShortcutsFollowedByDownArrowActOnCapturedItem() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let richText = try record(
            PasteboardSnapshot(
                plainText: "Formatted Alpha",
                rtfData: Data("{\\rtf1\\ansi Formatted Alpha}".utf8),
                pasteboardTypes: ["public.utf8-plain-text", "public.rtf"]
            ),
            at: date(14, 40),
            in: harness.store
        )
        let imageItem = try recordImage(at: date(14, 30), in: harness.store)
        let beta = try recordText("Beta entry", at: date(14, 20), in: harness.store)
        let gamma = try recordText("Gamma entry", at: date(14, 10), in: harness.store)
        viewModel.reloadItems()

        // 1. Return (.paste) followed synchronously by Down Arrow.
        viewModel.selectItem(richText.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, imageItem.id)
        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(harness.writer.payloads.count, 1)
        XCTAssertEqual(harness.poster.postCount, 1)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Formatted Alpha")
        XCTAssertNotNil(harness.writer.payloads.last?.rtfData)

        // 2. Command-C (.copy) followed synchronously by Down Arrow.
        viewModel.selectItem(beta.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, gamma.id)
        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(harness.writer.payloads.count, 2)
        XCTAssertEqual(harness.poster.postCount, 1)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Beta entry")

        // 3. Option-Return (.pasteAndKeepOpen) followed synchronously by Down Arrow.
        viewModel.selectItem(beta.id)
        let nextAfterBeta = viewModel.flatItems[(viewModel.flatItemIndexByID[beta.id] ?? 0) + 1].id
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .option))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, nextAfterBeta)
        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(harness.writer.payloads.count, 3)
        XCTAssertEqual(harness.poster.postCount, 2)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Beta entry")

        // 4. Shift-Return (.pasteSecondary on formatted text -> plain text) followed synchronously by Down Arrow onto image.
        viewModel.selectItem(richText.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .shift))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(harness.writer.payloads.count, 4)
        XCTAssertEqual(harness.poster.postCount, 3)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Formatted Alpha")
        XCTAssertNil(harness.writer.payloads.last?.rtfData)
        XCTAssertNil(harness.writer.payloads.last?.imagePNGData)

        // 5. Shift-Return (.pasteSecondary on image -> PNG) followed synchronously by Down Arrow onto text.
        viewModel.selectItem(imageItem.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .shift))
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        await controller.waitForPendingHistoryActions()
        XCTAssertEqual(harness.writer.payloads.count, 5)
        XCTAssertEqual(harness.poster.postCount, 4)
        XCTAssertNotNil(harness.writer.payloads.last?.imagePNGData)
        XCTAssertNil(harness.writer.payloads.last?.plainText)
        XCTAssertFalse(controller.hasPendingHistoryActions)
    }

    @MainActor
    func testCommandDigitFollowedSynchronouslyByDownArrowPastesCapturedIndexItem() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let first = try recordText("First entry", at: date(14, 0), in: harness.store)
        let second = try recordText("Second entry", at: date(13, 0), in: harness.store)
        let third = try recordText("Third entry", at: date(12, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, second.id, third.id])
        viewModel.selectItem(first.id)

        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_2),
                modifiers: .command,
                charactersIgnoringModifiers: "2"
            )
        )
        XCTAssertTrue(controller.hasPendingHistoryActions)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, third.id)

        await controller.waitForPendingHistoryActions()
        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertEqual(harness.writer.payloads.map(\.plainText), ["Second entry"])
    }

    @MainActor
    func testControlXFollowedByReturnOnDifferentItemExecutesInStrictFIFOOrder() async throws {
        _ = NSApplication.shared
        let events = LockedEventLog()
        let harness = try makeHarness(
            trustInitially: true,
            onWrite: { payload in
                events.append("write:\(payload.plainText ?? "<nil>")")
            }
        )
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let first = try recordText("First victim", at: date(14, 0), in: harness.store)
        let second = try recordText("Second paste", at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = {
            events.append("store-op")
            gate.enter()
        }
        defer { harness.store.onBeforeAsyncOperationForTesting = nil }

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: .control))
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(viewModel.selectedItemID, second.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.hasPendingHistoryActions)

        // While Control-X is blocked, Return must wait in the FIFO queue rather than racing ahead.
        for _ in 0..<5 {
            await Task.yield()
        }
        XCTAssertTrue(harness.writer.payloads.isEmpty)

        gate.release()
        await controller.waitForPendingHistoryActions()

        XCTAssertFalse(controller.hasPendingHistoryActions)
        XCTAssertNil(harness.store.items.first(where: { $0.id == first.id }))
        XCTAssertNotNil(harness.store.items.first(where: { $0.id == second.id }))
        XCTAssertEqual(harness.writer.payloads.map(\.plainText), ["Second paste"])
        // First store-op is delete(first), followed by write(second), followed by markCopied(second).
        XCTAssertEqual(events.snapshot, ["store-op", "write:Second paste", "store-op"])
    }

    @MainActor
    func testControlXFollowedByReturnOnSameItemDoesNotPasteDeletedOrNextItem() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let first = try recordText("First victim", at: date(14, 0), in: harness.store)
        let second = try recordText("Second untouched", at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer { harness.store.onBeforeAsyncOperationForTesting = nil }

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: .control))
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        // Press Return while the soon-to-be-deleted item is still selected.
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        gate.release()
        await controller.waitForPendingHistoryActions()

        XCTAssertNil(harness.store.items.first(where: { $0.id == first.id }))
        XCTAssertNotNil(harness.store.items.first(where: { $0.id == second.id }))
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(harness.poster.postCount, 0)
    }

    @MainActor
    func testControlXFollowedByCommandDigitTargetsOriginalIndexItemInFIFOOrder() async throws {
        _ = NSApplication.shared
        let harness = try makeHarness(trustInitially: true)
        let controller = harness.controller
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let first = try recordText("First victim", at: date(14, 0), in: harness.store)
        let second = try recordText("Second target", at: date(13, 0), in: harness.store)
        let third = try recordText("Third shifted", at: date(12, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, second.id, third.id])
        viewModel.selectItem(first.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer { harness.store.onBeforeAsyncOperationForTesting = nil }

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: .control))
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        // Command-2 at keypress time refers to `second` (before `first` disappears and shifts `third` to index 2).
        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_2),
                modifiers: .command,
                charactersIgnoringModifiers: "2"
            )
        )
        for _ in 0..<5 {
            await Task.yield()
        }
        XCTAssertTrue(harness.writer.payloads.isEmpty)

        gate.release()
        await controller.waitForPendingHistoryActions()

        XCTAssertNil(harness.store.items.first(where: { $0.id == first.id }))
        XCTAssertEqual(harness.writer.payloads.map(\.plainText), ["Second target"])
    }

    // MARK: - Helpers

    @MainActor
    private struct QueueHarness {
        let store: HistoryStore
        let writer: QueuePasteboardWriter
        let poster: QueueEventPoster
        let controller: ClipboardPanelController
    }

    @MainActor
    private func makeHarness(
        trustInitially: Bool,
        onWrite: (@MainActor (PasteboardPayload) -> Void)? = nil
    ) throws -> QueueHarness {
        let directory = try makeDirectory(prefix: "BuferPanelActionQueueTests")
        let store = HistoryStore(directoryURL: directory)
        let trust = TestAccessibilityTrustChecker(trusted: trustInitially)
        let writer = QueuePasteboardWriter(onWrite: onWrite)
        let activator = QueueActivator()
        let modifiers = QueueModifierChecker()
        let poster = QueueEventPoster()
        let dispatcher = PasteDispatcher(
            trustChecker: trust,
            pasteboard: writer,
            payloadLoader: HistoryStorePastePayloadLoader(store: store),
            activator: activator,
            modifierChecker: modifiers,
            eventPoster: poster,
            closePanel: {},
            reopenPanel: {},
            sleep: { _ in },
            activationPollAttempts: 2,
            activationPollInterval: .zero,
            postActivationSettleDelay: .zero,
            modifierWaitAttempts: 2,
            modifierPollInterval: .zero
        )
        let controller = ClipboardPanelController(
            store: store,
            accessibilityChecker: trust,
            pasteDispatcher: dispatcher,
            now: { self.date(15, 0) },
            calendar: fixedCalendar(),
            addLocalKeyMonitor: { _ in nil },
            addGlobalOutsideClickMonitor: { _ in nil },
            removeEventMonitor: { _ in }
        )
        return QueueHarness(store: store, writer: writer, poster: poster, controller: controller)
    }

    private func date(_ hour: Int, _ minute: Int) -> Date {
        fixedDate(year: 2026, month: 12, day: 19, hour: hour, minute: minute, second: 0)
    }

    private func record(
        _ snapshot: PasteboardSnapshot,
        at timestamp: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try XCTUnwrap(store.record(snapshot: snapshot, config: .default, now: timestamp))
    }

    private func recordText(
        _ text: String,
        at timestamp: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try record(
            PasteboardSnapshot(
                plainText: text,
                pasteboardTypes: ["public.utf8-plain-text"]
            ),
            at: timestamp,
            in: store
        )
    }

    private func recordImage(
        at timestamp: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try record(
            PasteboardSnapshot(
                imageData: makeTestPNG(width: 24, height: 18),
                pasteboardTypes: ["public.png"]
            ),
            at: timestamp,
            in: store
        )
    }
}

@MainActor
private final class QueuePasteboardWriter: PasteboardWriting {
    var changeCount = 0
    private(set) var payloads: [PasteboardPayload] = []
    private let onWrite: (@MainActor (PasteboardPayload) -> Void)?

    init(onWrite: (@MainActor (PasteboardPayload) -> Void)? = nil) {
        self.onWrite = onWrite
    }

    @discardableResult
    func write(_ payload: PasteboardPayload) -> Int? {
        changeCount += 1
        payloads.append(payload)
        onWrite?(payload)
        return changeCount
    }
}

@MainActor
private final class QueueActivator: TargetAppActivating {
    func yieldActivation(to target: TargetApplication) {}
    func requestActivation(of target: TargetApplication) {}
    func isTargetFrontmost(_ target: TargetApplication) -> Bool { true }
    func isTargetTerminated(_ target: TargetApplication) -> Bool { false }
}

@MainActor
private final class QueueModifierChecker: ModifierStateChecking {
    var hasHeldModifiers = false
}

@MainActor
private final class QueueEventPoster: SyntheticPastePosting {
    private(set) var postCount = 0
    func postCommandV() {
        postCount += 1
    }
}

private final class LockedEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) {
        lock.withLock { entries.append(entry) }
    }

    var snapshot: [String] {
        lock.withLock { entries }
    }
}

@MainActor
private final class NoopUpdaterStarter: UpdaterStarting {
    var canCheckForUpdates = false
    func start() throws {}
    func checkForUpdates() {}
}

private final class NoopActivationChannel: InstanceActivationChannel {
    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {}
    func postActivationRequest() {}
}
