import AppKit
import BuferCore
import Carbon
import Foundation

@MainActor
protocol HotkeyRegistrar: AnyObject {
    func installEventHandler(onPress: @escaping @Sendable (UInt32) -> Void) -> OSStatus
    func registerHotKey(descriptor: HotkeyDescriptor, id: UInt32) -> OSStatus
    func unregisterHotKey(id: UInt32)
    func removeEventHandler()
}

private final class HotkeyEventCallbackBox: @unchecked Sendable {
    let onPress: @Sendable (UInt32) -> Void

    init(onPress: @escaping @Sendable (UInt32) -> Void) {
        self.onPress = onPress
    }
}

private func buferHotkeyEventHandler(
    _ callRef: EventHandlerCallRef?,
    _ eventRef: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    _ = callRef
    guard let eventRef, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = withUnsafeMutablePointer(to: &hotKeyID) { pointer in
        GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            UnsafeMutableRawPointer(pointer)
        )
    }
    guard status == noErr else {
        return OSStatus(eventNotHandledErr)
    }

    let box = Unmanaged<HotkeyEventCallbackBox>.fromOpaque(userData).takeUnretainedValue()
    return CarbonHotkeyRegistrar.dispatchHotKeyEvent(hotKeyID, onPress: box.onPress)
}

@MainActor
final class CarbonHotkeyRegistrar: HotkeyRegistrar {
    nonisolated static let signature: OSType = "BUFR".utf8.reduce(OSType(0)) { ($0 << 8) | OSType($1) }

    nonisolated static func dispatchHotKeyEvent(
        _ hotKeyID: EventHotKeyID,
        onPress: (UInt32) -> Void
    ) -> OSStatus {
        guard hotKeyID.signature == signature else {
            return OSStatus(eventNotHandledErr)
        }
        onPress(hotKeyID.id)
        return noErr
    }

    private var eventHandlerRef: EventHandlerRef?
    private var callbackBox: HotkeyEventCallbackBox?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]

    init() {}

    isolated deinit {
        removeEventHandler()
    }

    func installEventHandler(onPress: @escaping @Sendable (UInt32) -> Void) -> OSStatus {
        if eventHandlerRef != nil {
            return noErr
        }

        let box = HotkeyEventCallbackBox(onPress: onPress)
        callbackBox = box
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            buferHotkeyEventHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(box).toOpaque(),
            &handlerRef
        )
        guard status == noErr else {
            callbackBox = nil
            return status
        }
        eventHandlerRef = handlerRef
        return noErr
    }

    func registerHotKey(descriptor: HotkeyDescriptor, id: UInt32) -> OSStatus {
        guard hotKeyRefs[id] == nil else {
            return OSStatus(paramErr)
        }
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            descriptor.keyCode,
            descriptor.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &hotKeyRef
        )
        if status == noErr, let hotKeyRef {
            hotKeyRefs[id] = hotKeyRef
        }
        return status
    }

    func unregisterHotKey(id: UInt32) {
        guard let hotKeyRef = hotKeyRefs.removeValue(forKey: id) else {
            return
        }
        _ = UnregisterEventHotKey(hotKeyRef)
    }

    func removeEventHandler() {
        for id in Array(hotKeyRefs.keys) {
            unregisterHotKey(id: id)
        }
        if let eventHandlerRef {
            _ = RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        callbackBox = nil
    }
}

@MainActor
final class HotkeyManager {
    enum RegistrationState: Equatable {
        case unregistered
        case registered(HotkeyDescriptor)
        case conflict(HotkeyDescriptor)
        case disallowedBySystem(HotkeyDescriptor)
        case failed(HotkeyDescriptor, OSStatus)
    }

    static let wakeRetryDelay: Duration = .milliseconds(500)

    private static let hotKeyExistsStatus = OSStatus(eventHotKeyExistsErr)
    private static let hotKeyDisallowedStatus = OSStatus(eventInternalErr)

    private let registrar: any HotkeyRegistrar
    private let notificationCenter: NotificationCenter
    private let wakeRetryDelay: Duration
    private var nextID: UInt32 = 1
    private var activeRegistration: (descriptor: HotkeyDescriptor, id: UInt32)?
    private var desiredDescriptor: HotkeyDescriptor?
    private var handlerInstalled = false
    private var wakeObserver: (any NSObjectProtocol)?
    private var wakeRetryTask: Task<Void, Never>?
    private var wakeRetryGeneration: UInt64 = 0

    private(set) var state: RegistrationState = .unregistered
    var onTrigger: (() -> Void)?
    var onStateChange: ((RegistrationState) -> Void)?

    init(
        registrar: any HotkeyRegistrar = CarbonHotkeyRegistrar(),
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        wakeNotificationName: Notification.Name = NSWorkspace.didWakeNotification,
        wakeRetryDelay: Duration = HotkeyManager.wakeRetryDelay
    ) {
        self.registrar = registrar
        self.notificationCenter = notificationCenter
        self.wakeRetryDelay = wakeRetryDelay
        wakeObserver = notificationCenter.addObserver(
            forName: wakeNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWake()
            }
        }
    }

    isolated deinit {
        wakeRetryTask?.cancel()
        if let wakeObserver {
            notificationCenter.removeObserver(wakeObserver)
        }
    }

    var activeDescriptor: HotkeyDescriptor? {
        activeRegistration?.descriptor
    }

    @discardableResult
    func register(_ descriptor: HotkeyDescriptor) -> RegistrationState {
        cancelWakeRetry()
        if activeRegistration?.descriptor == descriptor {
            desiredDescriptor = descriptor
            updateState(.registered(descriptor))
            return state
        }
        let installStatus = ensureHandlerInstalled()
        guard installStatus == noErr else {
            if activeRegistration == nil && desiredDescriptor == nil {
                desiredDescriptor = descriptor
            }
            updateState(.failed(descriptor, installStatus))
            return state
        }

        let newID = makeNextID()
        let status = registrar.registerHotKey(descriptor: descriptor, id: newID)
        guard status == noErr else {
            if activeRegistration == nil && desiredDescriptor == nil {
                desiredDescriptor = descriptor
            }
            let failureState = mapFailure(status, descriptor: descriptor)
            updateState(failureState)
            return state
        }

        if let previous = activeRegistration, previous.id != newID {
            registrar.unregisterHotKey(id: previous.id)
        }
        activeRegistration = (descriptor, newID)
        desiredDescriptor = descriptor
        updateState(.registered(descriptor))
        return state
    }

    func unregister() {
        cancelWakeRetry()
        desiredDescriptor = nil
        if let active = activeRegistration {
            registrar.unregisterHotKey(id: active.id)
            activeRegistration = nil
        }
        updateState(.unregistered)
    }

    func removeEventHandler() {
        unregister()
        if let wakeObserver {
            notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if handlerInstalled {
            registrar.removeEventHandler()
            handlerInstalled = false
        }
    }

    func handleHotKeyPressed(id: UInt32) {
        guard let activeRegistration, activeRegistration.id == id else {
            return
        }
        onTrigger?()
    }

    func handleWake() {
        reregisterOnWake(allowRetry: true)
    }

    private func reregisterOnWake(allowRetry: Bool) {
        cancelWakeRetry()
        guard let descriptor = activeRegistration?.descriptor ?? desiredDescriptor else {
            return
        }
        if let active = activeRegistration {
            registrar.unregisterHotKey(id: active.id)
            activeRegistration = nil
        }
        let installStatus = ensureHandlerInstalled()
        guard installStatus == noErr else {
            updateState(.failed(descriptor, installStatus))
            if allowRetry {
                scheduleWakeRetry(for: descriptor)
            }
            return
        }
        let newID = makeNextID()
        let status = registrar.registerHotKey(descriptor: descriptor, id: newID)
        guard status == noErr else {
            updateState(mapFailure(status, descriptor: descriptor))
            if allowRetry && isTransientWakeFailure(status) {
                scheduleWakeRetry(for: descriptor)
            }
            return
        }
        activeRegistration = (descriptor, newID)
        desiredDescriptor = descriptor

        if shouldRestoreRegisteredState(for: descriptor) {
            updateState(.registered(descriptor))
        }
    }

    private func ensureHandlerInstalled() -> OSStatus {
        guard !handlerInstalled else {
            return noErr
        }
        let status = registrar.installEventHandler { [weak self] id in
            Task { @MainActor [weak self] in
                self?.handleHotKeyPressed(id: id)
            }
        }
        handlerInstalled = status == noErr
        return status
    }

    private func isTransientWakeFailure(_ status: OSStatus) -> Bool {
        status != Self.hotKeyExistsStatus && status != Self.hotKeyDisallowedStatus
    }

    private func scheduleWakeRetry(for descriptor: HotkeyDescriptor) {
        cancelWakeRetry()
        let generation = wakeRetryGeneration
        let delay = wakeRetryDelay
        wakeRetryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.wakeRetryGeneration == generation,
                  self.activeRegistration == nil,
                  self.desiredDescriptor == descriptor else {
                return
            }
            self.wakeRetryTask = nil
            self.reregisterOnWake(allowRetry: false)
        }
    }

    private func cancelWakeRetry() {
        wakeRetryGeneration &+= 1
        wakeRetryTask?.cancel()
        wakeRetryTask = nil
    }

    private func shouldRestoreRegisteredState(for descriptor: HotkeyDescriptor) -> Bool {
        switch state {
        case .registered(let current),
             .conflict(let current),
             .disallowedBySystem(let current),
             .failed(let current, _):
            return current == descriptor
        case .unregistered:
            return true
        }
    }

    private func mapFailure(_ status: OSStatus, descriptor: HotkeyDescriptor) -> RegistrationState {
        switch status {
        case Self.hotKeyExistsStatus:
            return .conflict(descriptor)
        case Self.hotKeyDisallowedStatus:
            return .disallowedBySystem(descriptor)
        default:
            return .failed(descriptor, status)
        }
    }

    private func makeNextID() -> UInt32 {
        let id = nextID
        nextID &+= 1
        if nextID == 0 {
            nextID = 1
        }
        return id
    }

    private func updateState(_ newState: RegistrationState) {
        state = newState
        onStateChange?(newState)
    }
}
