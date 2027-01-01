import AppKit
import SwiftUI

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView {
        DragNSView()
    }

    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                (window as? ClipboardHistoryPanel)?.requestResetOrigin()
                return
            }
            window?.performDrag(with: event)
        }
    }
}

struct SingleLineSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let fontSize: CGFloat
    let focusRequestID: Int
    let accessibilityIdentifier: String
    let accessibilityLabel: String
    var selectAllOnFocus: Bool = false
    var canFocus: () -> Bool = { true }

    static func applyFocus(
        to field: NSTextField,
        in window: NSWindow,
        selectAll: Bool,
        canFocus: () -> Bool = { true }
    ) {
        guard canFocus() else { return }
        if window.firstResponder !== field.currentEditor() {
            window.makeFirstResponder(field)
        }
        if selectAll, let editor = field.currentEditor() as? NSTextView {
            editor.selectAll(nil)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: fontSize, weight: .regular)
        field.textColor = NSColor(AppTheme.text)
        applyPlaceholder(to: field, coordinator: context.coordinator)
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(accessibilityIdentifier)
        field.setAccessibilityLabel(accessibilityLabel)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.canFocus = canFocus
        let sanitized = HistoryViewModel.sanitizeSingleLineQuery(text)
        if nsView.stringValue != sanitized {
            let hadMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
            if !hadMarkedText {
                nsView.stringValue = sanitized
            }
        }
        nsView.textColor = NSColor(AppTheme.text)
        applyPlaceholder(to: nsView, coordinator: context.coordinator)
        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            let shouldSelectAll = selectAllOnFocus
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                guard let window = nsView.window, window.isVisible else { return }
                Self.applyFocus(
                    to: nsView,
                    in: window,
                    selectAll: shouldSelectAll,
                    canFocus: coordinator.canFocus
                )
            }
        }
    }

    private func applyPlaceholder(to field: NSTextField, coordinator: Coordinator) {
        guard coordinator.lastPlaceholder != placeholder || coordinator.lastFontSize != fontSize else {
            return
        }
        coordinator.lastPlaceholder = placeholder
        coordinator.lastFontSize = fontSize
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: NSColor(AppTheme.textFaint)
            ]
        )
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var canFocus: () -> Bool = { true }
        var lastFocusRequestID: Int = -1
        var lastPlaceholder: String?
        var lastFontSize: CGFloat?

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else {
                return
            }
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
                return
            }
            let raw = field.stringValue
            let sanitized = HistoryViewModel.sanitizeSingleLineQuery(raw)
            if sanitized != raw {
                let editor = field.currentEditor() as? NSTextView
                let selection = editor?.selectedRange()
                field.stringValue = sanitized
                if let editor, let selection {
                    let clamped = min(selection.location, (sanitized as NSString).length)
                    editor.setSelectedRange(NSRange(location: clamped, length: 0))
                }
            }
            if text.wrappedValue != sanitized {
                text.wrappedValue = sanitized
            }
        }
    }
}
