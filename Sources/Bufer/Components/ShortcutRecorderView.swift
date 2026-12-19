import AppKit
import BuferCore
import SwiftUI

struct ShortcutRecorderView: View {
    enum RecordingEventResult: Equatable {
        case cancel
        case record(HotkeyDescriptor)
        case reject
        case ignore
    }

    /// Carbon modifier-only virtual key codes that never form a shortcut key.
    static let modifierKeyCodes: Set<UInt16> = [
        0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F
    ]
    static let escapeKeyCode: UInt16 = 0x35

    let hotkey: HotkeyDescriptor
    let registrationState: HotkeyManager.RegistrationState
    let onShortcutRecorded: (HotkeyDescriptor) -> Void
    let onReset: () -> Void

    @State private var isRecording = false
    @State private var rejectionMessage: String?
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                recorderButton
                if showsReset {
                    resetButton
                }
            }

            if isRecording {
                Text(text("settings.shortcut.recordingHint", "Press a combination with ⌘, ⌃, or ⌥. Esc cancels."))
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.textFaint)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let rejectionMessage {
                Text(rejectionMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.warning)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear {
            stopRecording(clearRejection: true)
        }
    }

    // MARK: - Controls

    private var recorderButton: some View {
        Button {
            if isRecording {
                stopRecording(clearRejection: true)
            } else {
                startRecording()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isRecording ? "record.circle" : "keyboard")
                    .font(.system(size: 11, weight: .medium))
                Text(isRecording ? recordingText : hotkey.displayString)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .buttonStyle(PopoverSecondaryButtonStyle())
        .overlay {
            if isRecording {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(AppTheme.accent, lineWidth: 1.5)
            }
        }
        .help(isRecording
            ? text("settings.shortcut.recordingHint", "Press a combination with ⌘, ⌃, or ⌥. Esc cancels.")
            : text("settings.shortcut.record", "Record Shortcut"))
        .accessibilityIdentifier("settings.shortcutRecorder")
        .accessibilityLabel(Text(text("settings.shortcut.recorderAccessibility", "Shortcut recorder")))
        .accessibilityValue(Text(isRecording ? recordingText : hotkey.displayString))
    }

    private var resetButton: some View {
        Button(text("settings.shortcut.reset", "Reset")) {
            stopRecording(clearRejection: true)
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

    // MARK: - Recording

    private func startRecording() {
        guard !isRecording else {
            return
        }
        rejectionMessage = nil
        isRecording = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            handleKeyDown(event)
            return nil
        }
    }

    private func stopRecording(clearRejection: Bool) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        isRecording = false
        if clearRejection {
            rejectionMessage = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        switch Self.recordingResult(for: event) {
        case .cancel:
            stopRecording(clearRejection: true)
        case let .record(descriptor):
            rejectionMessage = nil
            stopRecording(clearRejection: false)
            onShortcutRecorded(descriptor)
        case .reject:
            rejectionMessage = text(
                "settings.shortcut.requiresModifier",
                "Use at least one of ⌘, ⌃, or ⌥."
            )
        case .ignore:
            break
        }
    }

    /// Interprets a local `keyDown` event while recording is active.
    static func recordingResult(for event: NSEvent) -> RecordingEventResult {
        if event.keyCode == escapeKeyCode {
            return .cancel
        }
        if modifierKeyCodes.contains(event.keyCode) {
            return .ignore
        }
        guard let descriptor = descriptor(for: event) else {
            return .reject
        }
        return .record(descriptor)
    }

    /// Maps a shortcut event to a `HotkeyDescriptor`, requiring at least one of
    /// Command, Control, or Option so bare Shift + key cannot hijack typing.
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
