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

    func reopen() {
        controller?.reappearPreservingState()
    }
}

@MainActor
private final class PanelItemSharer: NSObject, ItemSharing, @MainActor NSSharingServicePickerDelegate {
    weak var controller: ClipboardPanelController?

    @discardableResult
    func share(items: [Any]) -> Bool {
        guard !items.isEmpty, let controller else {
            return false
        }
        return controller.presentSharePicker(items: items, delegate: self)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        controller?.handleSharePickerDismissed(choseService: service != nil)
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
    private let panelSharer: PanelItemSharer?
    private let hostingView: NSHostingView<ClipboardHistoryView>
    private var appearanceMode: AppearanceMode
    private(set) var savedPanelOrigin: PanelOrigin?
    private let onPanelOriginChanged: ((PanelOrigin?) -> Void)?
    private var isProgrammaticMove = false
    private var hasPendingOriginSave = false
    private var pendingOriginSaveTask: Task<Void, Never>?
    private var previousApplication: NSRunningApplication?
    private var suspendedPreviousApplication: NSRunningApplication?
    private var activeSharePicker: NSSharingServicePicker?
    private var keyMonitor: Any?
    private var outsideClickMonitor: Any?
    private var resignActiveObserver: (any NSObjectProtocol)?

    init(
        store: HistoryStore,
        appearance: AppearanceMode = .system,
        initialPanelOrigin: PanelOrigin? = nil,
        accessibilityChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        urlOpener: any URLOpening = SystemURLOpener(),
        fileRevealer: any FileRevealing = SystemFileRevealer(),
        imageSaver: any ImageSaving = SystemImageSaver(),
        imageAnnotator: any ImageAnnotating = SystemImageAnnotator(),
        itemSharer: (any ItemSharing)? = nil,
        imageTextExtractor: any ImageTextExtracting = VisionImageExtractor(),
        linkMetadataFetcher: (any LinkMetadataFetching)? = nil,
        pasteDispatcher: PasteDispatcher? = nil,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        configProvider: @escaping () -> BuferConfig = { .default },
        onPanelOriginChanged: ((PanelOrigin?) -> Void)? = nil
    ) {
        self.appearanceMode = appearance
        self.savedPanelOrigin = initialPanelOrigin.flatMap { $0.isFinite ? $0 : nil }
        self.onPanelOriginChanged = onPanelOriginChanged

        let closer: PanelCloser? = pasteDispatcher == nil ? PanelCloser() : nil
        let resolvedDispatcher = pasteDispatcher ?? PasteDispatcher(
            trustChecker: accessibilityChecker,
            payloadLoader: HistoryStorePastePayloadLoader(store: store),
            closePanel: { [weak closer] in
                closer?.close()
            },
            reopenPanel: { [weak closer] in
                closer?.reopen()
            }
        )
        let defaultSharer: PanelItemSharer? = itemSharer == nil ? PanelItemSharer() : nil
        let model = HistoryViewModel(
            store: store,
            accessibilityChecker: accessibilityChecker,
            pasteDispatcher: resolvedDispatcher,
            urlOpener: urlOpener,
            fileRevealer: fileRevealer,
            imageSaver: imageSaver,
            imageAnnotator: imageAnnotator,
            itemSharer: itemSharer ?? defaultSharer ?? NoopItemSharer(),
            imageTextExtractor: imageTextExtractor,
            linkMetadataFetcher: linkMetadataFetcher,
            now: now,
            calendar: calendar,
            configProvider: configProvider
        )
        self.viewModel = model
        self.panelCloser = closer
        self.panelSharer = defaultSharer

        let panel = ClipboardHistoryPanel(size: Self.panelSize)
        self.panel = panel
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.panelSize))
        self.visualEffectView = effect
        let hosting = NSHostingView(rootView: ClipboardHistoryView(model: model))
        self.hostingView = hosting

        super.init()

        closer?.controller = self
        defaultSharer?.controller = self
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
        self.suspendedPreviousApplication = previousApplication
        let target = previousApplication.map { TargetApplication(runningApplication: $0) }
        viewModel.prepareForPresentation(target: target)
        applyAppearance(appearanceMode)
        positionPanel()
        panel.invalidateShadow()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
        installOutsideClickMonitor()
        installResignActiveObserver()
        viewModel.requestSearchFocus()
    }

    func reappearPreservingState() {
        if previousApplication == nil {
            previousApplication = suspendedPreviousApplication
        }
        if let prev = previousApplication {
            viewModel.setTargetApplication(TargetApplication(runningApplication: prev))
        }
        applyAppearance(appearanceMode)
        positionPanel()
        panel.invalidateShadow()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
        installOutsideClickMonitor()
        installResignActiveObserver()
    }

    func hide(restoreFocus: Bool = false) {
        removeKeyMonitor()
        removeOutsideClickMonitor()
        removeResignActiveObserver()
        flushSavedPanelOrigin()
        viewModel.isSharePickerPresented = false
        activeSharePicker = nil
        viewModel.dismissOverlays()
        viewModel.releaseFullImageCache()
        panel.orderOut(nil)
        let targetApp = previousApplication
        if !restoreFocus {
            suspendedPreviousApplication = targetApp
        } else {
            suspendedPreviousApplication = nil
        }
        previousApplication = nil
        guard restoreFocus, let targetApp, !targetApp.isTerminated else {
            return
        }
        NSApp.yieldActivation(to: targetApp)
        _ = targetApp.activate(from: .current, options: [])
    }

    func presentSharePicker(items: [Any], delegate: NSSharingServicePickerDelegate) -> Bool {
        guard panel.isVisible else {
            return false
        }
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = delegate
        activeSharePicker = picker
        viewModel.isSharePickerPresented = true
        let anchorRect = NSRect(
            x: max(16, visualEffectView.bounds.maxX - 96),
            y: 54,
            width: 1,
            height: 1
        )
        picker.show(relativeTo: anchorRect, of: visualEffectView, preferredEdge: .maxY)
        return true
    }

    func handleSharePickerDismissed(choseService: Bool) {
        viewModel.isSharePickerPresented = false
        activeSharePicker = nil
        if choseService {
            hide(restoreFocus: false)
        }
    }

    func flushSavedPanelOrigin() {
        pendingOriginSaveTask?.cancel()
        pendingOriginSaveTask = nil
        guard hasPendingOriginSave else {
            return
        }
        hasPendingOriginSave = false
        onPanelOriginChanged?(savedPanelOrigin)
    }

    func resetPanelPosition() {
        pendingOriginSaveTask?.cancel()
        pendingOriginSaveTask = nil
        hasPendingOriginSave = false
        if savedPanelOrigin != nil {
            savedPanelOrigin = nil
            onPanelOriginChanged?(nil)
        }
        if panel.isVisible {
            positionPanel()
            panel.invalidateShadow()
        }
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

        effect.material = .hudWindow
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
        let screens = NSScreen.screens
        let mouseLocation = NSEvent.mouseLocation
        let pointerScreen = screens.first { screen in
            NSMouseInRect(mouseLocation, screen.frame, false)
        }
        let preferredScreen = pointerScreen ?? NSScreen.main ?? screens.first
        guard let preferredVisibleFrame = preferredScreen?.visibleFrame else {
            isProgrammaticMove = true
            panel.center()
            isProgrammaticMove = false
            return
        }

        let frame = Self.resolvedFrame(
            savedOrigin: savedPanelOrigin,
            panelSize: Self.panelSize,
            availableVisibleFrames: screens.map(\.visibleFrame),
            preferredVisibleFrame: preferredVisibleFrame
        )
        isProgrammaticMove = true
        panel.setFrame(frame, display: false)
        isProgrammaticMove = false
    }

    static func resolvedFrame(
        savedOrigin: PanelOrigin?,
        panelSize: NSSize,
        availableVisibleFrames: [NSRect],
        preferredVisibleFrame: NSRect
    ) -> NSRect {
        let margin: CGFloat = 12

        func clamp(_ origin: NSPoint, within visibleFrame: NSRect) -> NSRect {
            let minX = visibleFrame.minX + margin
            let maxX = visibleFrame.maxX - panelSize.width - margin
            let x: CGFloat
            if maxX >= minX {
                x = min(max(origin.x, minX), maxX)
            } else {
                x = visibleFrame.minX
            }

            let minY = visibleFrame.minY + margin
            let maxY = visibleFrame.maxY - panelSize.height - margin
            let y: CGFloat
            if maxY >= minY {
                y = min(max(origin.y, minY), maxY)
            } else {
                y = visibleFrame.minY
            }

            return NSRect(x: x.rounded(), y: y.rounded(), width: panelSize.width, height: panelSize.height)
        }

        if let savedOrigin, savedOrigin.isFinite, !availableVisibleFrames.isEmpty {
            let savedRect = NSRect(
                x: CGFloat(savedOrigin.x),
                y: CGFloat(savedOrigin.y),
                width: panelSize.width,
                height: panelSize.height
            )
            let center = NSPoint(x: savedRect.midX, y: savedRect.midY)
            let targetVisibleFrame = availableVisibleFrames.first(where: { $0.contains(center) })
                ?? availableVisibleFrames
                    .compactMap { frame -> (NSRect, CGFloat)? in
                        let intersection = frame.intersection(savedRect)
                        guard !intersection.isNull, !intersection.isEmpty else {
                            return nil
                        }
                        return (frame, intersection.width * intersection.height)
                    }
                    .max(by: { $0.1 < $1.1 })?
                    .0

            if let targetVisibleFrame {
                return clamp(savedRect.origin, within: targetVisibleFrame)
            }
        }

        let defaultX = (preferredVisibleFrame.midX - panelSize.width / 2).rounded()
        let preferredCenterY = preferredVisibleFrame.minY + preferredVisibleFrame.height * 0.56
        let defaultY = preferredCenterY - panelSize.height / 2
        return clamp(NSPoint(x: defaultX, y: defaultY), within: preferredVisibleFrame)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        _ = notification
        guard !isProgrammaticMove, panel.isVisible else {
            return
        }
        recordMovedOrigin(panel.frame.origin)
    }

    func recordMovedOrigin(_ origin: NSPoint) {
        let candidate = PanelOrigin(
            x: Double(origin.x.rounded()),
            y: Double(origin.y.rounded())
        )
        guard candidate.isFinite, candidate != savedPanelOrigin else {
            return
        }
        savedPanelOrigin = candidate
        hasPendingOriginSave = true
        pendingOriginSaveTask?.cancel()
        pendingOriginSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else {
                return
            }
            self?.flushSavedPanelOrigin()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !viewModel.suppressesAutoDismiss else {
            return
        }
        // Delay one turn so an in-app popup (e.g. Share picker or Settings popover)
        // finishes updating `suppressesAutoDismiss` or taking key window first.
        Task { @MainActor [weak self] in
            guard let self,
                  self.panel.isVisible,
                  !self.viewModel.suppressesAutoDismiss,
                  NSApp.keyWindow !== self.panel else {
                return
            }
            self.hide(restoreFocus: false)
        }
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else {
            return
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.panel.isVisible,
                      !self.viewModel.suppressesAutoDismiss else {
                    return
                }
                let screenPoint = NSEvent.mouseLocation
                if !self.panel.frame.contains(screenPoint) {
                    self.hide(restoreFocus: false)
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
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
                      !self.viewModel.suppressesAutoDismiss else {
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
        case pasteSecondary
        case pasteAndKeepOpen
        case copy
        case copyTextFromImage
        case copyTextFromQRCode
        case togglePin
        case openOrReveal
        case delete
        case deleteRecent
        case clearHistory
        case quickLook
        case editContent
        case rename
        case saveImage
        case annotateInPreview
        case openSettings
    }

    /// Shared keyboard router used across normal mode, filter menu, actions menu,
    /// Quick Look, and inline editors. Returns `true` when the event was consumed.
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

        if viewModel.isDeleteRecentPresented {
            if isEscape {
                viewModel.cancelDeleteRecent()
                return true
            }
            if modifiers.isEmpty && keyCode == 126 {
                viewModel.moveDeleteRecentSelection(delta: -1)
                return true
            }
            if modifiers.isEmpty && keyCode == 125 {
                viewModel.moveDeleteRecentSelection(delta: 1)
                return true
            }
            if isReturn && modifiers.isEmpty {
                _ = viewModel.confirmSelectedDeleteRecent()
                return true
            }
            return true
        }

        if viewModel.isRenameOverlayPresented {
            if isEscape {
                viewModel.cancelRename()
                return true
            }
            if isReturn && modifiers.isEmpty {
                _ = viewModel.confirmRename()
                return true
            }
            return false
        }

        if viewModel.isEditOverlayPresented {
            if isEscape {
                viewModel.cancelEditContent()
                return true
            }
            if isReturn && modifiers == .command {
                _ = viewModel.confirmEditContent()
                return true
            }
            return false
        }

        if viewModel.isQuickLookPresented {
            if isEscape || (keyCode == 16 && modifiers == .command) {
                viewModel.toggleQuickLook()
                return true
            }
            return true
        }

        if viewModel.isFilterMenuOpen {
            if isEscape || (keyCode == 35 && modifiers == .command) {
                viewModel.isFilterMenuOpen = false
                return true
            }
            if modifiers.isEmpty && keyCode == 126 {
                viewModel.moveFilterSelection(delta: -1)
                return true
            }
            if modifiers.isEmpty && keyCode == 125 {
                viewModel.moveFilterSelection(delta: 1)
                return true
            }
            if isReturn && modifiers.isEmpty {
                viewModel.confirmFilterSelection()
                return true
            }
            return false
        }

        if viewModel.isActionsMenuOpen {
            if isEscape {
                if !viewModel.actionSearchQuery.isEmpty {
                    viewModel.actionSearchQuery = ""
                } else {
                    viewModel.toggleActionsMenu()
                }
                return true
            }
            if keyCode == 40 && modifiers == .command {
                viewModel.toggleActionsMenu()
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

        if keyCode == 35 && modifiers == .command {
            viewModel.toggleFilterMenu()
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
            if modifiers == .command {
                return .copy
            }
            if modifiers == .shift {
                return .pasteSecondary
            }
            if modifiers == .option {
                return .pasteAndKeepOpen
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
        if keyCode == 8 && modifiers == [.option, .command] {
            return .copyTextFromImage
        }
        if keyCode == 8 && modifiers == [.option, .shift, .command] {
            return .copyTextFromQRCode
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
        if keyCode == 7 && modifiers == [.shift, .command] {
            return .deleteRecent
        }
        if keyCode == 7 && modifiers == [.control, .shift] {
            return .clearHistory
        }
        if keyCode == 16 && modifiers == .command {
            return .quickLook
        }
        if keyCode == 14 && modifiers == .command {
            return .editContent
        }
        if keyCode == 15 && modifiers == [.command, .shift] {
            return .rename
        }
        if keyCode == 1 && modifiers == .command {
            return .saveImage
        }
        if keyCode == 0 && modifiers == [.shift, .command] {
            return .annotateInPreview
        }
        if keyCode == 43 && modifiers == .command {
            return .openSettings
        }
        return nil
    }

    private func execute(_ command: PanelCommand) {
        if viewModel.isActionsMenuOpen {
            viewModel.isActionsMenuOpen = false
            viewModel.actionSearchQuery = ""
        }
        switch command {
        case .paste:
            Task { @MainActor in
                _ = await viewModel.performPrimaryAction()
            }
        case .pasteSecondary:
            Task { @MainActor in
                if viewModel.selectedItem?.type == .image {
                    _ = await viewModel.performPasteAsPNG()
                } else {
                    _ = await viewModel.performPasteWithoutFormatting()
                }
            }
        case .pasteAndKeepOpen:
            Task { @MainActor in
                _ = await viewModel.performPasteAndKeepOpen()
            }
        case .copy:
            Task { @MainActor in
                _ = await viewModel.performCopy()
            }
        case .copyTextFromImage:
            Task { @MainActor in
                _ = await viewModel.performCopyTextFromImage()
            }
        case .copyTextFromQRCode:
            Task { @MainActor in
                _ = await viewModel.performCopyTextFromQRCode()
            }
        case .togglePin:
            viewModel.performTogglePin()
        case .openOrReveal:
            viewModel.performOpenOrReveal()
        case .delete:
            viewModel.performDeleteSelected()
        case .deleteRecent:
            viewModel.requestDeleteRecent()
        case .clearHistory:
            viewModel.requestClearHistory()
        case .quickLook:
            viewModel.toggleQuickLook()
        case .editContent:
            viewModel.beginEditContent()
        case .rename:
            viewModel.beginRename()
        case .saveImage:
            _ = viewModel.performSaveImage()
        case .annotateInPreview:
            _ = viewModel.performAnnotateInPreview()
        case .openSettings:
            viewModel.openSettings()
        }
    }
}
