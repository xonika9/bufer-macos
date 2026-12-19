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
        center: NotificationCenter = NotificationCenter()
    ) -> HotkeyManager {
        HotkeyManager(
            registrar: registrar,
            notificationCenter: center,
            wakeNotificationName: wakeName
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

    func testWakeFailureClearsActiveRegistration() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        manager.register(.default)
        let oldID = try XCTUnwrap(spy.registerRequests.first?.id)

        spy.registerStatuses = [OSStatus(-9878)]
        manager.handleWake()
        XCTAssertEqual(manager.state, .conflict(.default))
        XCTAssertNil(manager.activeDescriptor)
        XCTAssertTrue(spy.activeIDs.isEmpty)
        XCTAssertEqual(spy.unregisterRequests, [oldID])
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

        XCTAssertEqual(manager.resetToDefault(), .registered(.default))
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(spy.registerRequests.count, 2)
        XCTAssertEqual(spy.activeIDs, [defaultID])
        XCTAssertEqual(manager.activeDescriptor, .default)
    }

    func testResetToDefaultRestoresDescriptorAndSkipsWhenAlreadyDefault() throws {
        let spy = HotkeyRegistrarSpy()
        let manager = makeManager(registrar: spy)
        let custom = try XCTUnwrap(
            HotkeyDescriptor(
                keyCode: 0x0B,
                carbonModifiers: HotkeyDescriptor.commandKey
            )
        )
        manager.register(custom)
        let customID = try XCTUnwrap(spy.registerRequests.first?.id)

        XCTAssertEqual(manager.resetToDefault(), .registered(.default))
        XCTAssertEqual(manager.state, .registered(.default))
        XCTAssertEqual(spy.activeIDs.count, 1)
        XCTAssertTrue(spy.unregisterRequests.contains(customID))
        let countAfterReset = spy.registerRequests.count

        XCTAssertEqual(manager.resetToDefault(), .registered(.default))
        XCTAssertEqual(spy.registerRequests.count, countAfterReset)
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
    }
}

@MainActor
final class CarbonHotkeyLiveSmokeTests: XCTestCase {
    /// Registers and immediately unregisters the default Option + V shortcut
    /// through the real Carbon registrar. If another process holds the key,
    /// Carbon reports a clean conflict/disallowed status instead of crashing.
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
