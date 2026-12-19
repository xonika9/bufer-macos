import AppKit
import BuferCore
import Foundation
import SwiftUI

final class ClipboardHistoryPanel: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
    }
}

@MainActor
private final class PanelCloser {
    weak var controller: ClipboardPanelController?

    func close() {
        controller?.hide(restoreFocus: false)
    }
}

@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    static let panelSize = NSSize(width: 760, height: 490)
    static let cornerRadius: CGFloat = 22

    let viewModel: HistoryViewModel

    private let panel: ClipboardHistoryPanel
    private let visualEffectView: NSVisualEffectView
    private let panelCloser: PanelCloser?
    private let hostingView: NSHostingView<ClipboardHistoryView>
    private var appearanceMode: AppearanceMode
    private var previousApplication: NSRunningApplication?
    private var keyMonitor: Any?
    private var resignActiveObserver: (any NSObjectProtocol)?

    init(
        store: HistoryStore,
        appearance: AppearanceMode = .system,
        accessibilityChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        urlOpener: any URLOpening = SystemURLOpener(),
        fileRevealer: any FileRevealing = SystemFileRevealer(),
        pasteDispatcher: PasteDispatcher? = nil,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        configProvider: @escaping () -> BuferConfig = { .default }
    ) {
        self.appearanceMode = appearance

        let closer: PanelCloser? = pasteDispatcher == nil ? PanelCloser() : nil
        let resolvedDispatcher = pasteDispatcher ?? PasteDispatcher(
            trustChecker: accessibilityChecker,
            payloadLoader: HistoryStorePastePayloadLoader(store: store),
            closePanel: { [weak closer] in
                closer?.close()
            }
        )
        let model = HistoryViewModel(
            store: store,
            accessibilityChecker: accessibilityChecker,
            pasteDispatcher: resolvedDispatcher,
            urlOpener: urlOpener,
            fileRevealer: fileRevealer,
            now: now,
            calendar: calendar,
            configProvider: configProvider
        )
        self.viewModel = model
        self.panelCloser = closer

        let panel = ClipboardHistoryPanel(size: Self.panelSize)
        self.panel = panel
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.panelSize))
        self.visualEffectView = effect
        let hosting = NSHostingView(rootView: ClipboardHistoryView(model: model))
        self.hostingView = hosting

        super.init()

        closer?.controller = self
        configurePanel(panel, effect: effect, hosting: hosting)
        applyAppearance(appearance)
    }

    // MARK: - Presentation

    var isVisible: Bool {
        panel.isVisible
    }

    var panelAppearance: NSAppearance? {
        panel.appearance
    }

    var effectMaskImage: NSImage? {
        visualEffectView.maskImage
    }

    var effectCornerRadius: CGFloat {
        visualEffectView.layer?.cornerRadius ?? 0
    }

    var effectCornerCurve: CALayerCornerCurve? {
        visualEffectView.layer?.cornerCurve
    }

    var effectMasksToBounds: Bool {
        visualEffectView.layer?.masksToBounds ?? false
    }

    func show(previousApplication: NSRunningApplication?) {
        self.previousApplication = previousApplication
        let target = previousApplication.map { TargetApplication(runningApplication: $0) }
        viewModel.prepareForPresentation(target: target)
        applyAppearance(appearanceMode)
        positionPanel()
        panel.invalidateShadow()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
        installResignActiveObserver()
        viewModel.requestSearchFocus()
    }

    func hide(restoreFocus: Bool = false) {
        removeKeyMonitor()
        removeResignActiveObserver()
        viewModel.dismissOverlays()
        viewModel.releaseFullImageCache()
        panel.orderOut(nil)
        let targetApp = previousApplication
        previousApplication = nil
        guard restoreFocus, let targetApp, !targetApp.isTerminated else {
            return
        }
        NSApp.yieldActivation(to: targetApp)
        _ = targetApp.activate(from: .current, options: [])
    }

    func toggle(previousApplication: NSRunningApplication?) {
        if panel.isVisible {
            hide(restoreFocus: true)
        } else {
            show(previousApplication: previousApplication)
        }
    }

    func applyAppearance(_ mode: AppearanceMode) {
        appearanceMode = mode
        panel.appearance = mode.nsAppearance
        visualEffectView.appearance = mode.nsAppearance
    }

    // MARK: - Panel configuration

    private func configurePanel(
        _ panel: ClipboardHistoryPanel,
        effect: NSVisualEffectView,
        hosting: NSHostingView<ClipboardHistoryView>
    ) {
        panel.delegate = self
        panel.contentView = effect
        panel.setContentSize(Self.panelSize)

        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.makeCornerMaskImage(cornerRadius: Self.cornerRadius)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.cornerRadius
        effect.layer?.cornerCurve = .circular
        effect.layer?.masksToBounds = true
        effect.frame = NSRect(origin: .zero, size: Self.panelSize)

        hosting.frame = effect.bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.wantsLayer = true
        effect.addSubview(hosting)
        panel.invalidateShadow()
    }

    static func makeCornerMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = ceil(cornerRadius * 2 + 2)
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(
                roundedRect: rect,
                xRadius: cornerRadius,
                yRadius: cornerRadius
            )
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }

    private func positionPanel() {
        let mouseLocation = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { screen in
            NSMouseInRect(mouseLocation, screen.frame, false)
        }
        guard let screen = pointerScreen ?? NSScreen.main ?? NSScreen.screens.first else {
            panel.center()
            return
        }

        let visibleFrame = screen.visibleFrame
        let size = Self.panelSize
        let x = (visibleFrame.midX - size.width / 2).rounded()
        let preferredCenterY = visibleFrame.minY + visibleFrame.height * 0.56
        let maxY = visibleFrame.maxY - size.height - 12
        let minY = visibleFrame.minY + 12
        var y = preferredCenterY - size.height / 2
        if maxY >= minY {
            y = min(max(y, minY), maxY)
        } else {
            y = minY
        }
        let frame = NSRect(x: x, y: y.rounded(), width: size.width, height: size.height)
        panel.setFrame(frame, display: false)
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard !viewModel.isClearConfirmationPresented else {
            return
        }
        // In-app popups such as the Type Filter NSMenu briefly take key status
        // while Bufer itself remains active; closing on external clicks is
        // handled by didResignActiveNotification (and here once inactive).
        if NSApp.isActive {
            return
        }
        hide(restoreFocus: false)
    }

    private func installResignActiveObserver() {
        guard resignActiveObserver == nil else {
            return
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.panel.isVisible,
                      !self.viewModel.isClearConfirmationPresented else {
                    return
                }
                self.hide(restoreFocus: false)
            }
        }
    }

    private func removeResignActiveObserver() {
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.requestSearchFocus()
    }

    // MARK: - Keyboard handling

    private func installKeyMonitor() {
        guard keyMonitor == nil else {
            return
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else {
                return event
            }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel || NSApp.keyWindow === panel else {
            return event
        }
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let handled = handlePanelKeyDown(
            keyCode: event.keyCode,
            modifiers: modifiers,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        )
        return handled ? nil : event
    }

    enum PanelCommand: Equatable {
        case paste
        case pasteWithoutFormatting
        case copy
        case togglePin
        case openOrReveal
        case delete
    }

    /// Shared keyboard router used both in normal mode and while the actions
    /// menu is open. Returns `true` when the event was consumed.
    func handlePanelKeyDown(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil
    ) -> Bool {
        let isReturn = keyCode == 36 || keyCode == 76
        let isEscape = keyCode == 53

        if viewModel.isClearConfirmationPresented {
            if isEscape {
                viewModel.cancelClearHistory()
            } else if isReturn && modifiers.isEmpty {
                _ = viewModel.confirmClearHistory()
            }
            return true
        }

        if viewModel.isActionsMenuOpen {
            if isEscape || (keyCode == 40 && modifiers == .command) {
                viewModel.isActionsMenuOpen = false
                return true
            }
            if modifiers.isEmpty && keyCode == 126 {
                viewModel.moveActionSelection(delta: -1)
                return true
            }
            if modifiers.isEmpty && keyCode == 125 {
                viewModel.moveActionSelection(delta: 1)
                return true
            }
            if isReturn && modifiers.isEmpty {
                Task { @MainActor in
                    _ = await viewModel.performSelectedMenuAction()
                }
                return true
            }
            if let command = actionCommand(
                keyCode: keyCode,
                modifiers: modifiers,
                isReturn: isReturn
            ) {
                execute(command)
                return true
            }
            return false
        }

        if modifiers.isEmpty && keyCode == 126 {
            viewModel.moveSelection(delta: -1)
            return true
        }
        if modifiers.isEmpty && keyCode == 125 {
            viewModel.moveSelection(delta: 1)
            return true
        }

        if keyCode == 40 && modifiers == .command {
            viewModel.toggleActionsMenu()
            return true
        }

        if let command = actionCommand(
            keyCode: keyCode,
            modifiers: modifiers,
            isReturn: isReturn
        ) {
            execute(command)
            return true
        }

        if modifiers == .command,
           let characters = charactersIgnoringModifiers,
           characters.count == 1,
           let digit = Int(characters),
           (1...9).contains(digit) {
            Task { @MainActor in
                _ = await viewModel.triggerItemAtOneBasedIndex(digit)
            }
            return true
        }

        if isEscape {
            if !viewModel.searchQuery.isEmpty {
                viewModel.searchQuery = ""
            } else {
                hide(restoreFocus: true)
            }
            return true
        }

        return false
    }

    private func actionCommand(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isReturn: Bool
    ) -> PanelCommand? {
        if isReturn {
            if modifiers == .shift {
                return .pasteWithoutFormatting
            }
            if modifiers.isEmpty {
                return .paste
            }
            return nil
        }
        if keyCode == 8 && modifiers == .command {
            if !viewModel.isActionsMenuOpen,
               let editor = panel.firstResponder as? NSTextView,
               editor.selectedRange().length > 0 {
                return nil
            }
            return .copy
        }
        if keyCode == 35 && modifiers == [.command, .shift] {
            return .togglePin
        }
        if keyCode == 31 && modifiers == .command {
            return .openOrReveal
        }
        if keyCode == 7 && modifiers == .control {
            return .delete
        }
        return nil
    }

    private func execute(_ command: PanelCommand) {
        if viewModel.isActionsMenuOpen {
            viewModel.isActionsMenuOpen = false
        }
        switch command {
        case .paste:
            Task { @MainActor in
                _ = await viewModel.performPrimaryAction()
            }
        case .pasteWithoutFormatting:
            Task { @MainActor in
                _ = await viewModel.performPasteWithoutFormatting()
            }
        case .copy:
            Task { @MainActor in
                _ = await viewModel.performCopy()
            }
        case .togglePin:
            viewModel.performTogglePin()
        case .openOrReveal:
            viewModel.performOpenOrReveal()
        case .delete:
            viewModel.performDeleteSelected()
        }
    }
}
