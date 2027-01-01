import AppKit
import BuferCore
import Carbon
import Foundation
import XCTest
@testable import Bufer

@MainActor
final class HotkeyManagerTests: XCTestCase {
    private let wakeName = Notification.Name("BuferTests.wake")

    private func makeManager(
        registrar: HotkeyRegistrarSpy,
        center: NotificationCenter = NotificationCenter(),
        wakeRetryDelay: Duration = .milliseconds(10)
    ) -> HotkeyManager {
        HotkeyManager(
            registrar: registrar,
            notificationCenter: center,
            wakeNotificationName: wakeName,
            wakeRetryDelay: wakeRetryDelay
        )
    }

    func testRegisterMapsSuccessAndInstallsHandlerOnce() {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        XCTAssertEqual(manager.state, .unregistered)

        let state = manager.register(.default)
        XCTAssertEqual(state, .registered(.default))
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(spy.installCallCount, 1)
        XCTAssertEqual(spy.registerRequests.count, 1)
        XCTAssertEqual(spy.registerRequests[0].descriptor, .default)
        XCTAssertEqual(spy.activeIDs, [spy.registerRequests[0].id])
        XCTAssertEqual(manager.activeDescriptor, .default)
    }

    func testRedundantRegistrationIsSkippedWhenDescriptorMatches() {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let firstCount = spy.registerRequests.count
        let firstInstallCount = spy.installCallCount

        XCTAssertEqual(manager.register(.default), .registered(.default))
        XCTAssertEqual(spy.registerRequests.count, firstCount)
        XCTAssertEqual(spy.installCallCount, firstInstallCount)
    }

    func testRebindRegistersNewShortcutBeforeUnregisteringOldOne() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let oldID = try XCTUnwrap(spy.registerRequests.first?.id)

        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x00,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.optionKey
            )
        )
        XCTAssertEqual(manager.register(custom), .registered(custom))
        XCTAssertEqual(spy.registerRequests.count, 2)
        let newID = spy.registerRequests[1].id
        XCTAssertNotEqual(newID, oldID)
        XCTAssertEqual(spy.events, ["register:\(oldID)", "register:\(newID)", "unregister:\(oldID)"])
        XCTAssertEqual(spy.activeIDs, [newID])
        XCTAssertEqual(spy.unregisterRequests, [oldID])
        XCTAssertEqual(manager.activeDescriptor, custom)
    }

    func testFailedRebindKeepsPreviousShortcutRegistered() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let oldID = try XCTUnwrap(spy.registerRequests.first?.id)

        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x01,
                carbonModifiers: HotkeyDescriptor.controlKey | HotkeyDescriptor.optionKey
            )
        )
        spy.registerStatuses = [OSStatus(-9878)]
        XCTAssertEqual(manager.register(custom), .conflict(custom))
        XCTAssertEqual(manager.state, .conflict(custom))
        XCTAssertEqual(spy.unregisterRequests, [])
        XCTAssertEqual(spy.activeIDs, [oldID])
        XCTAssertEqual(manager.activeDescriptor, .default)

        var triggers = 0
        manager.onTrigger = { triggers += 1 }
        manager.handleHotKeyPressed(id: oldID)
        XCTAssertEqual(triggers, 1)
    }

    func testDisallowedAndOtherErrorsMapToExplicitStates() throws {
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x02,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.shiftKey
            )
        )

        let disallowedSpy = HotkeyRegistrarSpy()
        let disallowedManager = makeManager(registrar: disallowedSpy)
        disallowedSpy.registerStatuses = [OSStatus(-9868)]
        XCTAssertEqual(disallowedManager.register(custom), .disallowedBySystem(custom))

        let failedSpy = HotkeyRegistrarSpy()
        let failedManager = makeManager(registrar: failedSpy)
        failedSpy.registerStatuses = [OSStatus(-50)]
        XCTAssertEqual(failedManager.register(custom), .failed(custom, OSStatus(-50)))

        let installSpy = HotkeyRegistrarSpy()
        installSpy.installStatus = OSStatus(-1)
        let installManager = makeManager(registrar: installSpy)
        XCTAssertEqual(installManager.register(.default), .failed(.default, OSStatus(-1)))
        XCTAssertEqual(installSpy.installCallCount, 1)
        XCTAssertEqual(installSpy.registerRequests.count, 0)
    }

    func testWakeReRegistersActiveShortcutWithFreshIDAndUnregistersOldOne() async throws {
        let center = NotificationCenter()
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy, center: center)
        manager.register(.default)
        let oldID = try XCTUnwrap(spy.registerRequests.first?.id)

        let wakeExpectation = expectation(description: "wake state update")
        manager.onStateChange = { state in
            if state == .registered(.default) {
                wakeExpectation.fulfill()
            }
        }
        center.post(name: wakeName, object: nil)
        await fulfillment(of: [wakeExpectation], timeout: 1)

        XCTAssertEqual(spy.registerRequests.count, 2)
        let newID = spy.registerRequests[1].id
        XCTAssertNotEqual(newID, oldID)
        XCTAssertEqual(spy.events, ["register:\(oldID)", "unregister:\(oldID)", "register:\(newID)"])
        let unregisterIndex = try XCTUnwrap(spy.events.firstIndex(of: "unregister:\(oldID)"))
        let reRegisterIndex = try XCTUnwrap(spy.events.firstIndex(of: "register:\(newID)"))
        XCTAssertLessThan(unregisterIndex, reRegisterIndex)
        XCTAssertEqual(spy.activeIDs, [newID])
        XCTAssertEqual(manager.state, .registered(.default))
    }

    func testWakePreservesPendingConflictForOtherDescriptor() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let defaultID = try XCTUnwrap(spy.registerRequests.first?.id)
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x04,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.optionKey
            )
        )

        spy.registerStatuses = [OSStatus(-9878)]
        XCTAssertEqual(manager.register(custom), .conflict(custom))

        manager.handleWake()
        XCTAssertEqual(manager.state, .conflict(custom))
        XCTAssertEqual(manager.activeDescriptor, .default)
        let newID = try XCTUnwrap(spy.registerRequests.last?.id)
        XCTAssertNotEqual(newID, defaultID)
        XCTAssertEqual(spy.activeIDs, [newID])
    }

    func testConflictOnOtherComboThenResetRestoresDefaultWithoutNewRegistration() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let defaultID = try XCTUnwrap(spy.registerRequests.first?.id)
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x03,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.optionKey
            )
        )

        spy.registerStatuses = [OSStatus(-9878)]
        XCTAssertEqual(manager.register(custom), .conflict(custom))
        XCTAssertEqual(spy.registerRequests.count, 2)
        XCTAssertEqual(spy.activeIDs, [defaultID])

        XCTAssertEqual(manager.register(.default), .registered(.default))
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(spy.registerRequests.count, 2)
        XCTAssertEqual(spy.activeIDs, [defaultID])
        XCTAssertEqual(manager.activeDescriptor, .default)
    }

    func testSecondFailedRegistrationKeepsFirstDesiredDescriptorForWakeRetry() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        let first = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x00,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.shiftKey
            )
        )
        let second = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x01,
                carbonModifiers: HotkeyDescriptor.controlKey | HotkeyDescriptor.optionKey
            )
        )
        XCTAssertNil(manager.activeDescriptor)

        spy.registerStatuses = [OSStatus(-9878), OSStatus(-9878), noErr]
        XCTAssertEqual(manager.register(first), .conflict(first))
        XCTAssertEqual(manager.register(second), .conflict(second))
        XCTAssertNil(manager.activeDescriptor)

        manager.handleWake()
        XCTAssertEqual(spy.registerRequests.map(\.descriptor), [first, second, first])
        XCTAssertEqual(manager.activeDescriptor, first)
        XCTAssertEqual(manager.state, .conflict(second))
    }

    func testTriggerOnlyFiresForActiveHotkeyID() async throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let activeID = try XCTUnwrap(spy.registerRequests.first?.id)

        var triggers = 0
        manager.onTrigger = { triggers += 1 }
        let triggerExpectation = expectation(description: "hotkey trigger")
        manager.onTrigger = {
            triggers += 1
            triggerExpectation.fulfill()
        }

        spy.simulatePress(id: activeID &+ 99)
        manager.handleHotKeyPressed(id: activeID &+ 99)
        XCTAssertEqual(triggers, 0)

        spy.simulatePress(id: activeID)
        await fulfillment(of: [triggerExpectation], timeout: 1)
        XCTAssertEqual(triggers, 1)
    }

    func testUnregisterClearsActiveRegistration() {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)

        manager.unregister()
        XCTAssertEqual(manager.state, .unregistered)
        XCTAssertNil(manager.activeDescriptor)
        XCTAssertTrue(spy.activeIDs.isEmpty)

        manager.handleWake()
        XCTAssertEqual(manager.state, .unregistered)
        XCTAssertNil(manager.activeDescriptor)
        XCTAssertEqual(spy.registerRequests.count, 1)
    }

    func testWakeTransientFailureRecoversOnDelayedRetry() async throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy, wakeRetryDelay: .milliseconds(10))
        manager.register(.default)

        let recovered = expectation(description: "recovered after transient wake failure")
        manager.onStateChange = { state in
            if state == .registered(.default) {
                recovered.fulfill()
            }
        }

        spy.registerStatuses = [OSStatus(-50), noErr]
        manager.handleWake()
        XCTAssertEqual(manager.state, .failed(.default, OSStatus(-50)))
        XCTAssertNil(manager.activeDescriptor)

        await fulfillment(of: [recovered], timeout: 1)
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(manager.activeDescriptor, .default)
        XCTAssertEqual(spy.registerRequests.count, 3)
        XCTAssertEqual(spy.activeIDs.count, 1)
    }

    func testWakeTransientFailureRetriesOnceThenRecoversOnNextWake() async throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy, wakeRetryDelay: .milliseconds(10))
        manager.register(.default)

        var failureStates = 0
        let retryFailed = expectation(description: "single delayed retry also failed")
        manager.onStateChange = { state in
            if state == .failed(.default, OSStatus(-50)) {
                failureStates += 1
                if failureStates == 2 {
                    retryFailed.fulfill()
                }
            }
        }

        spy.registerStatuses = [OSStatus(-50), OSStatus(-50), noErr]
        manager.handleWake()
        await fulfillment(of: [retryFailed], timeout: 1)

        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(spy.registerRequests.count, 3)
        XCTAssertEqual(manager.state, .failed(.default, OSStatus(-50)))
        XCTAssertNil(manager.activeDescriptor)

        manager.handleWake()
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(manager.activeDescriptor, .default)
        XCTAssertEqual(spy.registerRequests.count, 4)
        XCTAssertEqual(spy.activeIDs.count, 1)
    }

    func testWakeConflictClearsRegistrationWithoutAutoRetryAndRecoversOnNextWake() async throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy, wakeRetryDelay: .milliseconds(10))
        manager.register(.default)
        let oldID = try XCTUnwrap(spy.registerRequests.first?.id)

        spy.registerStatuses = [OSStatus(-9878), noErr]
        manager.handleWake()
        XCTAssertEqual(manager.state, .conflict(.default))
        XCTAssertNil(manager.activeDescriptor)
        XCTAssertTrue(spy.activeIDs.isEmpty)
        XCTAssertEqual(spy.unregisterRequests, [oldID])

        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(spy.registerRequests.count, 2)
        XCTAssertEqual(manager.state, .conflict(.default))
        XCTAssertNil(manager.activeDescriptor)

        manager.handleWake()
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(manager.activeDescriptor, .default)
        XCTAssertEqual(spy.registerRequests.count, 3)
        XCTAssertEqual(spy.activeIDs.count, 1)
    }

    func testHotkeyDescriptorDisplayNamesIncludeFunctionNavigationAndKeypadKeys() throws {
        let expectedKeys: [(UInt32, String)] = [
            (0x7A, "F1"), (0x78, "F2"), (0x63, "F3"), (0x76, "F4"),
            (0x60, "F5"), (0x61, "F6"), (0x62, "F7"), (0x64, "F8"),
            (0x65, "F9"), (0x6D, "F10"), (0x67, "F11"), (0x6F, "F12"),
            (0x69, "F13"), (0x6B, "F14"), (0x71, "F15"), (0x6A, "F16"),
            (0x40, "F17"), (0x4F, "F18"), (0x50, "F19"), (0x5A, "F20"),
            (0x73, "Home"), (0x77, "End"), (0x74, "Page Up"),
            (0x79, "Page Down"), (0x75, "⌦"), (0x72, "Help"),
            (0x52, "Keypad 0"), (0x53, "Keypad 1"), (0x54, "Keypad 2"),
            (0x55, "Keypad 3"), (0x56, "Keypad 4"), (0x57, "Keypad 5"),
            (0x58, "Keypad 6"), (0x59, "Keypad 7"), (0x5B, "Keypad 8"),
            (0x5C, "Keypad 9"), (0x41, "Keypad ."), (0x43, "Keypad *"),
            (0x45, "Keypad +"), (0x47, "Keypad Clear"), (0x4B, "Keypad /"),
            (0x4C, "Keypad Enter"), (0x4E, "Keypad -"), (0x51, "Keypad ="),
            (0x31, "Space"), (0x39, "Caps Lock")
        ]

        for (keyCode, expectedName) in expectedKeys {
            let descriptor = try XCTUnwrap(
                HotkeyDescriptor(keyCode: keyCode, carbonModifiers: HotkeyDescriptor.commandKey)
            )
            XCTAssertEqual(descriptor.keyDisplayName, expectedName, "Unexpected name for keyCode \(keyCode)")
            XCTAssertEqual(descriptor.displayString, "⌘\(expectedName)")
        }
    }

    func testShortcutRecorderResultRulesForQuitRepeatsAndEscape() throws {
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(for: try makeKeyEvent(keyCode: 0x0C, modifiers: [.command])),
            .rejectReserved
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(for: try makeKeyEvent(keyCode: 0x0C, modifiers: [.command, .capsLock])),
            .rejectReserved
        )
        let optionCommandQ = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x0C,
                carbonModifiers: HotkeyDescriptor.commandKey | HotkeyDescriptor.optionKey
            )
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(for: try makeKeyEvent(keyCode: 0x0C, modifiers: [.command, .option])),
            .record(optionCommandQ)
        )

        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(for: try makeKeyEvent(keyCode: 0x09, modifiers: [.option], isARepeat: true)),
            .ignore
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(
                for: try makeKeyEvent(keyCode: ShortcutRecorderView.escapeKeyCode, modifiers: [], isARepeat: true)
            ),
            .ignore
        )

        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(
                for: try makeKeyEvent(keyCode: ShortcutRecorderView.escapeKeyCode, modifiers: [])
            ),
            .cancel
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(
                for: try makeKeyEvent(keyCode: ShortcutRecorderView.escapeKeyCode, modifiers: [.capsLock])
            ),
            .cancel
        )
        let optionEscape = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: UInt32(ShortcutRecorderView.escapeKeyCode),
                carbonModifiers: HotkeyDescriptor.optionKey
            )
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(
                for: try makeKeyEvent(keyCode: ShortcutRecorderView.escapeKeyCode, modifiers: [.option])
            ),
            .record(optionEscape)
        )
        XCTAssertEqual(
            ShortcutRecorderView.recordingResult(
                for: try makeKeyEvent(keyCode: ShortcutRecorderView.escapeKeyCode, modifiers: [.shift])
            ),
            .reject
        )
    }

    func testModifierOnlyKeyIsIgnored() throws {
        let event = try makeKeyEvent(keyCode: 0x3A, modifiers: [.option])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: event), .ignore)
    }

    func testBareAndShiftOnlyKeysAreRejected() throws {
        let unmodified = try makeKeyEvent(keyCode: 0x09, modifiers: [])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: unmodified), .reject)

        let shiftOnly = try makeKeyEvent(keyCode: 0x09, modifiers: [.shift])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: shiftOnly), .reject)
    }

    func testRequiredModifierCombinationIsAccepted() throws {
        let optionV = try makeKeyEvent(keyCode: 0x09, modifiers: [.option])
        XCTAssertEqual(ShortcutRecorderView.recordingResult(for: optionV), .record(.default))

        let commandShiftA = try makeKeyEvent(keyCode: 0x00, modifiers: [.command, .shift])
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

    func testShortcutRecordingSessionRemovesMonitorsOnDeinitAndCancelsOnCloseOrClick() throws {
        let center = NotificationCenter()
        var installedHandlers: [String: (NSEvent) -> NSEvent?] = [:]
        var removedTokens: [String] = []
        var nextToken = 0

        let addMonitor: ShortcutRecordingSession.AddMonitor = { _, handler in
            nextToken += 1
            let token = "monitor-\(nextToken)"
            installedHandlers[token] = handler
            return token
        }
        let removeMonitor: ShortcutRecordingSession.RemoveMonitor = { token in
            if let key = token as? String {
                removedTokens.append(key)
                installedHandlers.removeValue(forKey: key)
            }
        }

        var recordingChanges: [Bool] = []
        do {
            let session = ShortcutRecordingSession(
                notificationCenter: center,
                addLocalMonitor: addMonitor,
                removeMonitor: removeMonitor
            )
            session.start(
                onShortcutRecorded: { _ in },
                onRecordingChanged: { recordingChanges.append($0) }
            )
            XCTAssertTrue(session.isRecording)
            XCTAssertEqual(installedHandlers.count, 2)
            XCTAssertEqual(recordingChanges, [true])
        }
        XCTAssertTrue(installedHandlers.isEmpty)
        XCTAssertEqual(removedTokens.count, 2)
        XCTAssertEqual(recordingChanges, [true, false])

        let session = ShortcutRecordingSession(
            notificationCenter: center,
            addLocalMonitor: addMonitor,
            removeMonitor: removeMonitor
        )
        session.start(onShortcutRecorded: { _ in })
        XCTAssertTrue(session.isRecording)
        center.post(name: NSPopover.willCloseNotification, object: nil)
        XCTAssertFalse(session.isRecording)
        XCTAssertTrue(installedHandlers.isEmpty)

        session.start(onShortcutRecorded: { _ in })
        XCTAssertTrue(session.isRecording)
        center.post(name: NSWindow.didResignKeyNotification, object: nil)
        XCTAssertFalse(session.isRecording)
        XCTAssertTrue(installedHandlers.isEmpty)

        session.start(onShortcutRecorded: { _ in })
        XCTAssertTrue(session.isRecording)
        let mouseEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        let mouseMonitorToken = try XCTUnwrap(installedHandlers.keys.sorted().last)
        let returnedEvent = installedHandlers[mouseMonitorToken]?(mouseEvent)
        XCTAssertNotNil(returnedEvent)
        XCTAssertFalse(session.isRecording)
        XCTAssertTrue(installedHandlers.isEmpty)
    }

    func testDispatchHotKeyEventVerifiesBuferSignature() {
        XCTAssertEqual(CarbonHotkeyRegistrar.signature, OSType(0x4255_4652))

        var dispatchedIDs: [UInt32] = []
        let otherSignature = "OTHR".utf8.reduce(OSType(0)) { ($0 << 8) | OSType($1) }

        for foreignSignature in [OSType(0), otherSignature] {
            let foreignID = EventHotKeyID(signature: foreignSignature, id: 77)
            let status = CarbonHotkeyRegistrar.dispatchHotKeyEvent(foreignID) { id in
                dispatchedIDs.append(id)
            }
            XCTAssertEqual(status, OSStatus(eventNotHandledErr))
        }
        XCTAssertTrue(dispatchedIDs.isEmpty)

        let matchingID = EventHotKeyID(signature: CarbonHotkeyRegistrar.signature, id: 42)
        let status = CarbonHotkeyRegistrar.dispatchHotKeyEvent(matchingID) { id in
            dispatchedIDs.append(id)
        }
        XCTAssertEqual(status, noErr)
        XCTAssertEqual(dispatchedIDs, [42])
    }
}

@MainActor
final class CarbonHotkeyLiveSmokeTests: XCTestCase {
    func testLiveRegistrationOfOptionVReturnsValidCarbonStatus() {
        let registrar = CarbonHotkeyRegistrar()
        let installStatus = registrar.installEventHandler { _ in }
        XCTAssertEqual(installStatus, noErr)

        let status = registrar.registerHotKey(descriptor: .default, id: 4_242_424)
        let validStatuses: [OSStatus] = [noErr, OSStatus(-9878), OSStatus(-9868)]
        XCTAssertTrue(
            validStatuses.contains(status),
            "Unexpected Carbon status registering Option + V: \(status)"
        )
        if status == noErr {
            registrar.unregisterHotKey(id: 4_242_424)
        }
        registrar.removeEventHandler()
    }

    func testRegistrarDeinitUnregistersHotkeyWithoutExplicitRemoveEventHandler() throws {
        let rareHotkey = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: UInt32(kVK_F19),
                carbonModifiers: HotkeyDescriptor.controlKey
                    | HotkeyDescriptor.optionKey
                    | HotkeyDescriptor.shiftKey
                    | HotkeyDescriptor.commandKey
            )
        )
        do {
            let registrar = CarbonHotkeyRegistrar()
            XCTAssertEqual(registrar.installEventHandler { _ in }, noErr)
            XCTAssertEqual(registrar.registerHotKey(descriptor: rareHotkey, id: 4_242_425), noErr)
        }

        let secondRegistrar = CarbonHotkeyRegistrar()
        defer { secondRegistrar.removeEventHandler() }
        XCTAssertEqual(secondRegistrar.installEventHandler { _ in }, noErr)
        XCTAssertEqual(secondRegistrar.registerHotKey(descriptor: rareHotkey, id: 4_242_426), noErr)
    }
}

@MainActor
private final class HotkeyRegistrarSpy: HotkeyRegistrar {
    var events: [String] = []
    var activeIDs: Set<UInt32> = []
    var registerRequests: [(descriptor: HotkeyDescriptor, id: UInt32)] = []
    var unregisterRequests: [UInt32] = []
    var registerStatuses: [OSStatus] = []
    var installStatus: OSStatus = noErr
    var installCallCount = 0
    private var onPress: (@Sendable (UInt32) -> Void)?

    func installEventHandler(onPress: @escaping @Sendable (UInt32) -> Void) -> OSStatus {
        installCallCount += 1
        guard installStatus == noErr else {
            return installStatus
        }
        self.onPress = onPress
        return noErr
    }

    func registerHotKey(descriptor: HotkeyDescriptor, id: UInt32) -> OSStatus {
        registerRequests.append((descriptor, id))
        events.append("register:\(id)")
        let status = registerStatuses.isEmpty ? noErr : registerStatuses.removeFirst()
        if status == noErr {
            activeIDs.insert(id)
        }
        return status
    }

    func unregisterHotKey(id: UInt32) {
        unregisterRequests.append(id)
        events.append("unregister:\(id)")
        activeIDs.remove(id)
    }

    func removeEventHandler() {
        events.append("removeHandler")
    }

    func simulatePress(id: UInt32) {
        onPress?(id)
    }
}
