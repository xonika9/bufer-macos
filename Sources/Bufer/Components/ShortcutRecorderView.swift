import AppKit
import BuferCore
import Observation
import SwiftUI

struct ShortcutRecorderView: View {
    enum RecordingEventResult: Equatable {
        case cancel
        case record(HotkeyDescriptor)
        case reject
        case rejectReserved
        case ignore
    }

    static let modifierKeyCodes: Set<UInt16> = [
        0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F
    ]
    static let escapeKeyCode: UInt16 = 0x35
    static let quitKeyCode: UInt16 = 0x0C

    let hotkey: HotkeyDescriptor
    let registrationState: HotkeyManager.RegistrationState
    let onShortcutRecorded: (HotkeyDescriptor) -> Void
    let onReset: () -> Void
    var onRecordingChanged: (Bool) -> Void = { _ in }

    @State private var session = ShortcutRecordingSession()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                recorderButton
                if showsReset {
                    resetButton
                }
            }

            if let rejectionMessage = session.rejectionMessage {
                Text(rejectionMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.warning)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            } else if session.isRecording {
                Text(text("settings.shortcut.recordingHint", "Press a combination with ⌘, ⌃, or ⌥. Esc cancels."))
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textFaint)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear {
            session.stop()
        }
    }

    // MARK: - Controls

    private var recorderButton: some View {
        Button {
            if session.isRecording {
                session.stop()
            } else {
                session.start(
                    onShortcutRecorded: onShortcutRecorded,
                    onRecordingChanged: onRecordingChanged
                )
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: session.isRecording ? "record.circle" : "keyboard")
                    .font(.system(size: 11, weight: .medium))
                Text(session.isRecording ? recordingText : hotkey.displayString)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(PopoverSecondaryButtonStyle())
        .background(
            RecorderAnchorView { view in
                session.anchorView = view
            }
        )
        .overlay {
            if session.isRecording {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(AppTheme.accent, lineWidth: 1.5)
            }
        }
        .help(session.isRecording
            ? text("settings.shortcut.recordingHint", "Press a combination with ⌘, ⌃, or ⌥. Esc cancels.")
            : text("settings.shortcut.record", "Record Shortcut"))
        .accessibilityIdentifier("settings.shortcutRecorder")
        .accessibilityLabel(Text(text("settings.shortcut.recorderAccessibility", "Shortcut recorder")))
        .accessibilityValue(Text(session.isRecording ? recordingText : hotkey.displayString))
    }

    private var resetButton: some View {
        Button(text("settings.shortcut.reset", "Reset")) {
            session.stop()
            onReset()
        }
        .buttonStyle(PopoverSecondaryButtonStyle())
        .help(text("settings.shortcut.resetHint", "Restore ⌥V"))
        .accessibilityIdentifier("settings.resetShortcut")
        .accessibilityLabel(Text(text("settings.shortcut.reset", "Reset")))
    }

    private var recordingText: String {
        text("settings.shortcut.recording", "Press keys…")
    }

    private var showsReset: Bool {
        if hotkey != .default {
            return true
        }
        switch registrationState {
        case .registered:
            return false
        case .unregistered, .conflict, .disallowedBySystem, .failed:
            return true
        }
    }

    // MARK: - Key event classification

    static func recordingResult(for event: NSEvent) -> RecordingEventResult {
        if event.isARepeat {
            return .ignore
        }
        if modifierKeyCodes.contains(event.keyCode) {
            return .ignore
        }
        let activeModifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .control, .option, .shift])
        if event.keyCode == escapeKeyCode && activeModifiers.isEmpty {
            return .cancel
        }
        guard let descriptor = descriptor(for: event) else {
            return .reject
        }
        if descriptor.keyCode == UInt32(quitKeyCode)
            && descriptor.carbonModifiers == HotkeyDescriptor.commandKey {
            return .rejectReserved
        }
        return .record(descriptor)
    }

    static func descriptor(for event: NSEvent) -> HotkeyDescriptor? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbonModifiers: UInt32 = 0
        if flags.contains(.command) {
            carbonModifiers |= HotkeyDescriptor.commandKey
        }
        if flags.contains(.control) {
            carbonModifiers |= HotkeyDescriptor.controlKey
        }
        if flags.contains(.option) {
            carbonModifiers |= HotkeyDescriptor.optionKey
        }
        if flags.contains(.shift) {
            carbonModifiers |= HotkeyDescriptor.shiftKey
        }
        guard carbonModifiers & HotkeyDescriptor.requiredModifiersMask != 0 else {
            return nil
        }
        return HotkeyDescriptor(keyCode: UInt32(event.keyCode), carbonModifiers: carbonModifiers)
    }

    private func text(_ key: String, _ fallback: String) -> String {
        appLocalized(key, fallback: fallback)
    }
}

@Observable
@MainActor
final class ShortcutRecordingSession {
    typealias AddMonitor = (NSEvent.EventTypeMask, @escaping (NSEvent) -> NSEvent?) -> Any?
    typealias RemoveMonitor = (Any) -> Void

    private(set) var isRecording = false
    private(set) var rejectionMessage: String?

    @ObservationIgnored weak var anchorView: NSView?

    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let addLocalMonitor: AddMonitor
    @ObservationIgnored private let removeMonitor: RemoveMonitor

    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var mouseMonitor: Any?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var onShortcutRecorded: ((HotkeyDescriptor) -> Void)?
    @ObservationIgnored private var onRecordingChanged: ((Bool) -> Void)?

    init(
        notificationCenter: NotificationCenter = .default,
        addLocalMonitor: @escaping AddMonitor = { mask, handler in
            NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
        },
        removeMonitor: @escaping RemoveMonitor = { token in
            NSEvent.removeMonitor(token)
        }
    ) {
        self.notificationCenter = notificationCenter
        self.addLocalMonitor = addLocalMonitor
        self.removeMonitor = removeMonitor
    }

    isolated deinit {
        stop()
    }

    func start(
        onShortcutRecorded: @escaping (HotkeyDescriptor) -> Void,
        onRecordingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        guard !isRecording else {
            return
        }
        tearDownMonitorsAndObservers()
        rejectionMessage = nil
        isRecording = true
        self.onShortcutRecorded = onShortcutRecorded
        self.onRecordingChanged = onRecordingChanged
        onRecordingChanged(true)

        keyMonitor = addLocalMonitor(.keyDown) { [weak self] event in
            guard let self, self.isRecording else {
                return event
            }
            self.handleKeyDown(event)
            return nil
        }

        mouseMonitor = addLocalMonitor([.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, self.isRecording else {
                return event
            }
            if event.type == .leftMouseDown && self.isInsideAnchorView(event) {
                return event
            }
            self.stop()
            return event
        }

        let handleCancellation: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRecording else {
                    return
                }
                self.stop()
            }
        }

        let window = anchorView?.window
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observers.append(
                notificationCenter.addObserver(
                    forName: name,
                    object: window,
                    queue: .main,
                    using: handleCancellation
                )
            )
        }
        for name in [
            NSPopover.willCloseNotification,
            NSPopover.didCloseNotification,
            NSApplication.didResignActiveNotification
        ] {
            observers.append(
                notificationCenter.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main,
                    using: handleCancellation
                )
            )
        }
    }

    func stop() {
        let wasRecording = isRecording
        tearDownMonitorsAndObservers()
        isRecording = false
        rejectionMessage = nil
        let recordingChanged = onRecordingChanged
        onShortcutRecorded = nil
        onRecordingChanged = nil
        if wasRecording {
            recordingChanged?(false)
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        switch ShortcutRecorderView.recordingResult(for: event) {
        case .cancel:
            stop()
        case let .record(descriptor):
            let recordedCallback = onShortcutRecorded
            stop()
            recordedCallback?(descriptor)
        case .reject:
            rejectionMessage = appLocalized(
                "settings.shortcut.requiresModifier",
                fallback: "Use at least one of ⌘, ⌃, or ⌥."
            )
        case .rejectReserved:
            rejectionMessage = appLocalized(
                "settings.shortcut.reserved",
                fallback: "⌘Q is reserved for quitting apps. Choose another shortcut."
            )
        case .ignore:
            break
        }
    }

    private func tearDownMonitorsAndObservers() {
        if let keyMonitor {
            removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        if !observers.isEmpty {
            for observer in observers {
                notificationCenter.removeObserver(observer)
            }
            observers.removeAll()
        }
    }

    private func isInsideAnchorView(_ event: NSEvent) -> Bool {
        guard let anchorView,
              let anchorWindow = anchorView.window,
              event.window === anchorWindow else {
            return false
        }
        let localPoint = anchorView.convert(event.locationInWindow, from: nil)
        return anchorView.bounds.contains(localPoint)
    }
}

private final class NonInteractiveAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        _ = point
        return nil
    }
}

private struct RecorderAnchorView: NSViewRepresentable {
    let onAttach: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        _ = context
        let view = NonInteractiveAnchorView(frame: .zero)
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        _ = context
        onAttach(nsView)
    }
}
