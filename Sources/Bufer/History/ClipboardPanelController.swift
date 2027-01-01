import AppKit
import BuferCore
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftUI

enum PanelMode: Equatable {
    case history
    case settings
}

@Observable
@MainActor
final class PanelNavigationState {
    var mode: PanelMode = .history
}

struct ClipboardPanelRootView: View {
    let navigation: PanelNavigationState
    let historyViewModel: HistoryViewModel
    let settingsViewModel: SettingsViewModel?
    let onBackToHistory: () -> Void
    let onAddExcludedApp: () -> Void
    let onQuit: () -> Void

    var body: some View {
        Group {
            if navigation.mode == .settings, let settingsViewModel {
                SettingsView(
                    model: settingsViewModel,
                    onBack: onBackToHistory,
                    onAddExcludedApp: onAddExcludedApp,
                    onQuit: onQuit
                )
            } else {
                ClipboardHistoryView(model: historyViewModel)
            }
        }
        .frame(
            width: ClipboardPanelController.panelSize.width,
            height: ClipboardPanelController.panelSize.height
        )
    }
}

final class ClipboardHistoryPanel: NSPanel {
    static let postDragMoveGraceInterval: TimeInterval = 0.35

    private var activeDragDepth = 0
    private var hasUnmatchedLeftMouseDown = false
    private var isPendingWindowServerDrag = false
    private var lastDragActivityUptime: TimeInterval?
    var pressedMouseButtonsProvider: () -> Int = { NSEvent.pressedMouseButtons }
    var uptimeProvider: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var onResetOriginRequested: (() -> Void)?
    var onUserDragDidFinish: ((NSPoint) -> Void)?

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    var isActivelyUserDragging: Bool {
        if activeDragDepth > 0 {
            lastDragActivityUptime = uptimeProvider()
            return true
        }
        let isLeftButtonPressed = (pressedMouseButtonsProvider() & 1) != 0
        if hasUnmatchedLeftMouseDown && isLeftButtonPressed {
            isPendingWindowServerDrag = true
            lastDragActivityUptime = uptimeProvider()
            return true
        }
        if isPendingWindowServerDrag {
            let now = uptimeProvider()
            if isLeftButtonPressed {
                lastDragActivityUptime = now
                return true
            }
            if let lastActivity = lastDragActivityUptime,
               now - lastActivity <= Self.postDragMoveGraceInterval {
                return true
            }
            isPendingWindowServerDrag = false
            hasUnmatchedLeftMouseDown = false
            lastDragActivityUptime = nil
        }
        return false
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

    func requestResetOrigin() {
        resetDragTracking()
        onResetOriginRequested?()
    }

    func resetDragTracking() {
        hasUnmatchedLeftMouseDown = false
        isPendingWindowServerDrag = false
        lastDragActivityUptime = nil
    }

    func noteWindowServerDragStarted() {
        isPendingWindowServerDrag = true
        lastDragActivityUptime = uptimeProvider()
    }

    override func performDrag(with event: NSEvent) {
        let originBefore = frame.origin
        activeDragDepth += 1
        noteWindowServerDragStarted()
        defer {
            activeDragDepth -= 1
            if frame.origin != originBefore {
                resetDragTracking()
                onUserDragDidFinish?(frame.origin)
            }
        }
        super.performDrag(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            hasUnmatchedLeftMouseDown = true
            activeDragDepth += 1
            defer { activeDragDepth -= 1 }
            super.sendEvent(event)
        case .leftMouseDragged:
            activeDragDepth += 1
            lastDragActivityUptime = uptimeProvider()
            defer { activeDragDepth -= 1 }
            super.sendEvent(event)
        case .leftMouseUp:
            hasUnmatchedLeftMouseDown = false
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }
}

@MainActor
private final class PanelActionRelay {
    weak var controller: ClipboardPanelController?

    func backToHistory() {
        controller?.showHistory()
    }

    func addExcludedApp() {
        controller?.onAddExcludedApp?()
    }

    func quit() {
        controller?.onQuit?()
    }
}

@MainActor
final class PanelCloser {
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
private final class PanelImageSaver: ImageSaving {
    private let wrapped: any ImageSaving
    weak var controller: ClipboardPanelController?

    init(wrapped: any ImageSaving) {
        self.wrapped = wrapped
    }

    func savePNG(_ data: Data, suggestedName: String) -> ImageSaveResult {
        let result = wrapped.savePNG(data, suggestedName: suggestedName)
        controller?.handleSavePanelDismissed()
        return result
    }
}

@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    static let panelSize = NSSize(width: 760, height: 474)
    static let cornerRadius: CGFloat = 22

    let viewModel: HistoryViewModel
    let panel: ClipboardHistoryPanel
    let navigationState = PanelNavigationState()
    private var pendingHistoryActionTask: Task<Void, Never>?
    private var historyActionGeneration: UInt64 = 0

    var onAddExcludedApp: (() -> Void)?
    var onQuit: (() -> Void)?
    var isClickInsideStatusItem: ((NSPoint) -> Bool)?

    private let settingsViewModel: SettingsViewModel?
    private let pasteDispatcher: PasteDispatcher
    private let rootActionRelay: PanelActionRelay
    private let visualEffectView: NSVisualEffectView
    private let panelCloser: PanelCloser?
    private let panelSharer: PanelItemSharer?
    private let notificationCenter: NotificationCenter
    private let addLocalKeyMonitor: (@escaping (NSEvent) -> NSEvent?) -> Any?
    private let addGlobalOutsideClickMonitor: (@escaping @Sendable (NSEvent) -> Void) -> Any?
    private let removeEventMonitor: (Any) -> Void
    private var appearanceMode: AppearanceMode
    private(set) var savedPanelOrigin: PanelOrigin?
    private(set) var presentationGeneration: UInt64 = 0
    private let isAppActive: () -> Bool
    private let mouseLocation: () -> NSPoint
    private let onPanelOriginChanged: ((PanelOrigin?) -> Void)?
    private var isExternalModalPresented = false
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
        settingsViewModel: SettingsViewModel? = nil,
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
        isAppActive: @escaping () -> Bool = { NSApp?.isActive ?? false },
        mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
        onPanelOriginChanged: ((PanelOrigin?) -> Void)? = nil,
        notificationCenter: NotificationCenter = .default,
        addLocalKeyMonitor: @escaping (@escaping (NSEvent) -> NSEvent?) -> Any? = { handler in
            NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
        },
        addGlobalOutsideClickMonitor: @escaping (@escaping @Sendable (NSEvent) -> Void) -> Any? = { handler in
            NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                handler: handler
            )
        },
        removeEventMonitor: @escaping (Any) -> Void = { monitor in
            NSEvent.removeMonitor(monitor)
        }
    ) {
        self.settingsViewModel = settingsViewModel
        self.appearanceMode = appearance
        self.savedPanelOrigin = initialPanelOrigin.flatMap { $0.isFinite ? $0 : nil }
        self.isAppActive = isAppActive
        self.mouseLocation = mouseLocation
        self.onPanelOriginChanged = onPanelOriginChanged
        self.notificationCenter = notificationCenter
        self.addLocalKeyMonitor = addLocalKeyMonitor
        self.addGlobalOutsideClickMonitor = addGlobalOutsideClickMonitor
        self.removeEventMonitor = removeEventMonitor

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
        let wrappedImageSaver = PanelImageSaver(wrapped: imageSaver)
        let model = HistoryViewModel(
            store: store,
            accessibilityChecker: accessibilityChecker,
            pasteDispatcher: resolvedDispatcher,
            urlOpener: urlOpener,
            fileRevealer: fileRevealer,
            imageSaver: wrappedImageSaver,
            imageAnnotator: imageAnnotator,
            itemSharer: itemSharer ?? defaultSharer ?? NoopItemSharer(),
            imageTextExtractor: imageTextExtractor,
            linkMetadataFetcher: linkMetadataFetcher,
            now: now,
            calendar: calendar,
            configProvider: configProvider
        )
        self.viewModel = model
        self.pasteDispatcher = resolvedDispatcher
        self.panelCloser = closer
        self.panelSharer = defaultSharer

        let panel = ClipboardHistoryPanel(size: Self.panelSize)
        self.panel = panel
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.panelSize))
        self.visualEffectView = effect
        let rootRelay = PanelActionRelay()
        let hosting = NSHostingView(
            rootView: ClipboardPanelRootView(
                navigation: navigationState,
                historyViewModel: model,
                settingsViewModel: settingsViewModel,
                onBackToHistory: { [weak rootRelay] in
                    rootRelay?.backToHistory()
                },
                onAddExcludedApp: { [weak rootRelay] in
                    rootRelay?.addExcludedApp()
                },
                onQuit: { [weak rootRelay] in
                    rootRelay?.quit()
                }
            )
        )
        self.rootActionRelay = rootRelay

        super.init()

        rootRelay.controller = self
        closer?.controller = self
        defaultSharer?.controller = self
        wrappedImageSaver.controller = self
        model.onEnqueueHistoryAction = { [weak self] operation in
            self?.enqueueHistoryAction(operation)
        }
        model.captureOverlayPresentationGuard = { [weak self] in
            guard let self else {
                return { false }
            }
            return self.makeOverlayPresentationGuard()
        }
        configurePanel(panel, effect: effect, hosting: hosting)
        applyAppearance(appearance)
    }

    isolated deinit {
        removeKeyMonitor()
        removeOutsideClickMonitor()
        removeResignActiveObserver()
        pendingOriginSaveTask?.cancel()
        pendingOriginSaveTask = nil
        viewModel.cancelPendingImageExtraction()
        panel.delegate = nil
        panel.orderOut(nil)
    }

    // MARK: - Presentation

    var isVisible: Bool {
        panel.isVisible
    }

    var mode: PanelMode {
        navigationState.mode
    }

    private var suppressesAutoDismiss: Bool {
        isExternalModalPresented
            || settingsViewModel?.isRecordingShortcut == true
            || viewModel.suppressesAutoDismiss
    }

    func withExternalModalPresented<T>(_ operation: () -> T) -> T {
        let previous = isExternalModalPresented
        isExternalModalPresented = true
        defer {
            isExternalModalPresented = previous
        }
        return operation()
    }

    var panelFrame: NSRect {
        panel.frame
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
        navigationState.mode = .history
        beginPresentation(previousApplication: previousApplication)
        presentPanel()
        viewModel.requestSearchFocus()
    }

    /// Resets the search, selection, and paste target left over from the previous presentation.
    private func beginPresentation(previousApplication: NSRunningApplication?) {
        pasteDispatcher.cancelPendingDispatch()
        self.previousApplication = previousApplication
        suspendedPreviousApplication = previousApplication
        viewModel.prepareForPresentation(
            target: previousApplication.map { TargetApplication(runningApplication: $0) }
        )
    }

    func showHistory(previousApplication: NSRunningApplication? = nil) {
        if !panel.isVisible {
            show(previousApplication: previousApplication)
            return
        }
        let wasShowingSettings = navigationState.mode == .settings
        navigationState.mode = .history
        if wasShowingSettings {
            viewModel.reloadItems()
        }
        bringToFront()
    }

    func showSettings(previousApplication: NSRunningApplication? = nil) {
        flushSavedPanelOrigin()
        if !panel.isVisible {
            beginPresentation(previousApplication: previousApplication)
        } else if previousApplication != nil, self.previousApplication == nil {
            self.previousApplication = previousApplication
            self.suspendedPreviousApplication = previousApplication
        }
        viewModel.cancelPendingImageExtraction()
        viewModel.dismissOverlays()
        navigationState.mode = .settings
        if panel.isVisible {
            bringToFront()
        } else {
            settingsViewModel?.refreshStatus()
            presentPanel()
        }
    }

    func reappearPreservingState() {
        if previousApplication == nil {
            previousApplication = suspendedPreviousApplication
        }
        if let prev = previousApplication, !prev.isTerminated {
            viewModel.setTargetApplication(TargetApplication(runningApplication: prev))
        } else {
            previousApplication = nil
            suspendedPreviousApplication = nil
            viewModel.setTargetApplication(nil)
        }
        viewModel.refreshAccessibility()
        presentPanel()
        if viewModel.activeOverlay == nil {
            viewModel.requestSearchFocus()
        }
    }

    func bringToFront() {
        guard panel.isVisible else {
            return
        }
        pasteDispatcher.cancelPendingDispatch()
        presentationGeneration &+= 1
        applyAppearance(appearanceMode)
        if navigationState.mode == .settings {
            settingsViewModel?.refreshStatus()
        } else {
            viewModel.refreshAccessibility()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if navigationState.mode == .history, viewModel.activeOverlay == nil {
            viewModel.requestSearchFocus()
        }
    }

    private func presentPanel() {
        presentationGeneration &+= 1
        viewModel.resumeInterruptedImagePreview()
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
        presentationGeneration &+= 1
        panel.resetDragTracking()
        removeKeyMonitor()
        removeOutsideClickMonitor()
        removeResignActiveObserver()
        flushSavedPanelOrigin()
        viewModel.cancelPendingImageExtraction()
        viewModel.isSharePickerPresented = false
        activeSharePicker = nil
        viewModel.dismissOverlays()
        viewModel.releaseFullImageCache()
        let wasVisible = panel.isVisible
        panel.orderOut(nil)
        navigationState.mode = .history
        let targetApp = previousApplication
        if !restoreFocus {
            if let targetApp {
                suspendedPreviousApplication = targetApp
            } else if wasVisible {
                suspendedPreviousApplication = nil
            }
        } else {
            suspendedPreviousApplication = nil
            viewModel.setTargetApplication(nil)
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
        } else {
            reconcileVisibilityAfterTransientSystemUI()
        }
    }

    func handleSavePanelDismissed() {
        reconcileVisibilityAfterTransientSystemUI()
    }

    private func reconcileVisibilityAfterTransientSystemUI() {
        guard panel.isVisible else {
            return
        }
        if isAppActive() {
            presentationGeneration &+= 1
            panel.makeKeyAndOrderFront(nil)
            if viewModel.activeOverlay == nil {
                viewModel.requestSearchFocus()
            }
        } else {
            hide(restoreFocus: false)
        }
    }

    func resetPanelOriginToCenter() {
        pendingOriginSaveTask?.cancel()
        pendingOriginSaveTask = nil
        hasPendingOriginSave = false
        savedPanelOrigin = nil
        onPanelOriginChanged?(nil)
        positionPanel()
        if panel.isVisible {
            panel.invalidateShadow()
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
        hosting: NSHostingView<ClipboardPanelRootView>
    ) {
        panel.delegate = self
        panel.onResetOriginRequested = { [weak self] in
            self?.resetPanelOriginToCenter()
        }
        panel.onUserDragDidFinish = { [weak self] origin in
            guard let self, !self.isProgrammaticMove, self.panel.isVisible else {
                return
            }
            self.recordMovedOrigin(origin)
        }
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
        panel.setFrame(frame, display: panel.isVisible)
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
        guard !isProgrammaticMove, panel.isVisible, panel.isActivelyUserDragging else {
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
        guard !suppressesAutoDismiss else {
            return
        }
        let generation = presentationGeneration
        Task { @MainActor [weak self] in
            guard let self,
                  self.presentationGeneration == generation,
                  self.panel.isVisible,
                  !self.suppressesAutoDismiss,
                  self.isClickInsideStatusItem?(self.mouseLocation()) != true,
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
        outsideClickMonitor = addGlobalOutsideClickMonitor { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.panel.isVisible,
                      !self.suppressesAutoDismiss else {
                    return
                }
                let screenPoint = self.mouseLocation()
                if self.isClickInsideStatusItem?(screenPoint) == true {
                    return
                }
                if !self.panel.frame.contains(screenPoint) {
                    self.hide(restoreFocus: false)
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            removeEventMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func installResignActiveObserver() {
        guard resignActiveObserver == nil else {
            return
        }
        resignActiveObserver = notificationCenter.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.panel.isVisible,
                      !self.suppressesAutoDismiss,
                      self.isClickInsideStatusItem?(self.mouseLocation()) != true else {
                    return
                }
                self.hide(restoreFocus: false)
            }
        }
    }

    private func removeResignActiveObserver() {
        if let observer = resignActiveObserver {
            notificationCenter.removeObserver(observer)
            resignActiveObserver = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        _ = notification
        if navigationState.mode == .settings {
            settingsViewModel?.refreshStatus()
            return
        }
        guard viewModel.activeOverlay == nil else {
            return
        }
        viewModel.requestSearchFocus()
    }

    // MARK: - Keyboard handling

    private func installKeyMonitor() {
        guard keyMonitor == nil else {
            return
        }
        keyMonitor = addLocalKeyMonitor { [weak self] event in
            guard let self else {
                return event
            }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            removeEventMonitor(monitor)
            keyMonitor = nil
        }
    }

    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel || NSApp.keyWindow === panel else {
            return event
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // When Command is held without Control/Option, `event.characters` already reflects the
        // Command-layer layout (e.g. Dvorak - QWERTY ⌘, Hebrew - PC); Control/Option stay on
        // `charactersIgnoringModifiers` because `characters` carries control codes or option glyphs.
        let shortcutCharacters: String? =
            if modifiers.contains(.command),
               modifiers.isDisjoint(with: [.control, .option]),
               let commandCharacters = event.characters,
               !commandCharacters.isEmpty {
                commandCharacters
            } else {
                event.charactersIgnoringModifiers
            }
        if navigationState.mode == .settings {
            if settingsViewModel?.isRecordingShortcut == true {
                return event
            }
            let handled = handleSettingsKeyDown(
                keyCode: event.keyCode,
                modifiers: modifiers,
                charactersIgnoringModifiers: shortcutCharacters,
                isRepeat: event.isARepeat
            )
            return handled ? nil : event
        }
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() {
            return event
        }

        let handled = handlePanelKeyDown(
            keyCode: event.keyCode,
            modifiers: modifiers,
            charactersIgnoringModifiers: shortcutCharacters,
            isRepeat: event.isARepeat
        )
        return handled ? nil : event
    }

    func handleSettingsKeyDown(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil,
        isRepeat: Bool = false
    ) -> Bool {
        let shortcutKey = Self.shortcutKeyCode(
            keyCode: keyCode,
            charactersIgnoringModifiers: charactersIgnoringModifiers
        )
        if keyCode == UInt16(kVK_Escape) && modifiers.isEmpty && !isRepeat {
            showHistory()
            return true
        }
        if shortcutKey == UInt16(kVK_ANSI_Comma) && modifiers == .command && !isRepeat {
            showHistory()
            return true
        }
        if shortcutKey == UInt16(kVK_ANSI_W) && modifiers == .command && !isRepeat {
            hide(restoreFocus: true)
            return true
        }
        return false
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
        case closePanel
    }

    var hasPendingHistoryActions: Bool {
        pendingHistoryActionTask != nil
    }

    func waitForPendingHistoryAction() async {
        while let task = pendingHistoryActionTask {
            await task.value
        }
    }

    func waitForPendingHistoryActions() async {
        await waitForPendingHistoryAction()
    }

    private func makeOverlayPresentationGuard() -> @MainActor () -> Bool {
        let presentationGeneration = self.presentationGeneration
        let wasVisible = self.isVisible
        return { [weak self] in
            guard let self else {
                return false
            }
            return (!wasVisible || self.isVisible)
                && self.presentationGeneration == presentationGeneration
                && self.navigationState.mode == .history
        }
    }

    private func enqueueHistoryAction(_ operation: @escaping @MainActor () async -> Void) {
        let previous = pendingHistoryActionTask
        historyActionGeneration &+= 1
        let generation = historyActionGeneration
        pendingHistoryActionTask = Task { @MainActor [weak self] in
            await previous?.value
            await operation()
            guard let self, self.historyActionGeneration == generation else {
                return
            }
            self.pendingHistoryActionTask = nil
        }
    }

    func handlePanelKeyDown(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil,
        isRepeat: Bool = false
    ) -> Bool {
        let shortcutKey = Self.shortcutKeyCode(
            keyCode: keyCode,
            charactersIgnoringModifiers: charactersIgnoringModifiers
        )
        let isReturn = keyCode == UInt16(kVK_Return) || keyCode == UInt16(kVK_ANSI_KeypadEnter)
        let isEscape = keyCode == UInt16(kVK_Escape)
        let isMoveUp = (modifiers.isEmpty && keyCode == UInt16(kVK_UpArrow))
            || (modifiers == .control && shortcutKey == UInt16(kVK_ANSI_P))
        let isMoveDown = (modifiers.isEmpty && keyCode == UInt16(kVK_DownArrow))
            || (modifiers == .control && shortcutKey == UInt16(kVK_ANSI_N))
        let passesThroughMenuShortcut = modifiers == .command
            && Self.isCommandMenuShortcut(shortcutKey: shortcutKey)
        let isCommandW = modifiers == .command
            && shortcutKey == UInt16(kVK_ANSI_W)

        if let overlay = viewModel.activeOverlay {
            switch overlay {
            case .clearConfirmation:
                if isCommandW {
                    guard !isRepeat else { return true }
                    hide(restoreFocus: true)
                    return true
                }
                if isEscape {
                    viewModel.cancelClearHistory()
                } else if isReturn && modifiers.isEmpty && !isRepeat {
                    if let request = viewModel.makeClearHistoryConfirmationRequest() {
                        enqueueHistoryAction { [viewModel] in
                            _ = await viewModel.confirmClearHistory(request)
                        }
                    }
                }
                if passesThroughMenuShortcut {
                    return false
                }
                return true

            case .deleteRecent:
                if isCommandW {
                    guard !isRepeat else { return true }
                    hide(restoreFocus: true)
                    return true
                }
                if isEscape {
                    viewModel.cancelDeleteRecent()
                    return true
                }
                if isMoveUp {
                    viewModel.moveDeleteRecentSelection(delta: -1)
                    return true
                }
                if isMoveDown {
                    viewModel.moveDeleteRecentSelection(delta: 1)
                    return true
                }
                if isReturn && modifiers.isEmpty && !isRepeat {
                    if let request = viewModel.makeDeleteRecentConfirmationRequest() {
                        enqueueHistoryAction { [viewModel] in
                            _ = await viewModel.confirmDeleteRecentCaptured(request)
                        }
                    }
                    return true
                }
                if passesThroughMenuShortcut {
                    return false
                }
                return true

            case .rename:
                if isEscape {
                    viewModel.cancelRename()
                    return true
                }
                if isReturn && (modifiers.isEmpty || modifiers == .command) {
                    guard !isRepeat else { return true }
                    if let request = viewModel.makeRenameConfirmationRequest() {
                        enqueueHistoryAction { [viewModel] in
                            _ = await viewModel.confirmRename(request)
                        }
                    }
                    return true
                }
                return false

            case .editContent:
                if isEscape {
                    viewModel.cancelEditContent()
                    return true
                }
                if isReturn && modifiers == .command {
                    guard !isRepeat else { return true }
                    if let request = viewModel.makeEditContentConfirmationRequest() {
                        enqueueHistoryAction { [viewModel] in
                            _ = await viewModel.confirmEditContent(request)
                        }
                    }
                    return true
                }
                return false

            case .quickLook:
                if isCommandW {
                    guard !isRepeat else { return true }
                    hide(restoreFocus: true)
                    return true
                }
                if isEscape {
                    viewModel.toggleQuickLook()
                    return true
                }
                if (shortcutKey == UInt16(kVK_ANSI_Y) && modifiers == .command)
                    || (keyCode == UInt16(kVK_Space) && modifiers.isEmpty) {
                    guard !isRepeat else { return true }
                    viewModel.toggleQuickLook()
                    return true
                }
                if passesThroughMenuShortcut {
                    return false
                }
                if modifiers == .command
                    && (shortcutKey == UInt16(kVK_ANSI_C)
                        || shortcutKey == UInt16(kVK_ANSI_A)) {
                    return isSearchFieldFirstResponder
                }
                let quickLookNavigationKeys: [UInt16] = [
                    UInt16(kVK_UpArrow), UInt16(kVK_DownArrow),
                    UInt16(kVK_PageUp), UInt16(kVK_PageDown),
                    UInt16(kVK_Home), UInt16(kVK_End), UInt16(kVK_Tab)
                ]
                if quickLookNavigationKeys.contains(keyCode) {
                    return false
                }
                return true

            case .filterMenu:
                if isCommandW {
                    guard !isRepeat else { return true }
                    hide(restoreFocus: true)
                    return true
                }
                if isEscape {
                    viewModel.activeOverlay = nil
                    return true
                }
                if shortcutKey == UInt16(kVK_ANSI_P) && modifiers == .command {
                    guard !isRepeat else { return true }
                    viewModel.activeOverlay = nil
                    return true
                }
                if isMoveUp {
                    viewModel.moveFilterSelection(delta: -1)
                    return true
                }
                if isMoveDown {
                    viewModel.moveFilterSelection(delta: 1)
                    return true
                }
                if (isReturn || keyCode == UInt16(kVK_Space)) && modifiers.isEmpty {
                    guard !isRepeat else { return true }
                    viewModel.confirmFilterSelection()
                    return true
                }
                if passesThroughMenuShortcut {
                    return false
                }
                return true

            case .actionsMenu:
                if isEscape {
                    guard !isRepeat else { return true }
                    if !viewModel.actionSearchQuery.isEmpty {
                        viewModel.actionSearchQuery = ""
                    } else {
                        viewModel.toggleActionsMenu()
                    }
                    return true
                }
                if shortcutKey == UInt16(kVK_ANSI_K) && modifiers == .command {
                    guard !isRepeat else { return true }
                    viewModel.toggleActionsMenu()
                    return true
                }
                if handleListNavigation(
                    keyCode: keyCode, modifiers: modifiers, isMoveUp: isMoveUp, isMoveDown: isMoveDown,
                    move: viewModel.moveActionSelection(delta:),
                    selectBoundary: { isFirst in
                        viewModel.moveActionSelection(
                            delta: (isFirst ? -1 : 1) * max(viewModel.filteredActions.count, 1)
                        )
                    }
                ) {
                    return true
                }
                if isReturn && modifiers.isEmpty {
                    guard !isRepeat else { return true }
                    if let request = viewModel.makeSelectedMenuActionRequest() {
                        let canPresentOverlay = makeOverlayPresentationGuard()
                        enqueueHistoryAction { [viewModel] in
                            _ = await viewModel.performSelectedMenuAction(
                                request,
                                canPresentOverlay: canPresentOverlay()
                            )
                        }
                    }
                    return true
                }
                return handleActionCommand(
                    shortcutKey: shortcutKey,
                    modifiers: modifiers,
                    isReturn: isReturn,
                    isRepeat: isRepeat
                )
            }
        }

        if handleListNavigation(
            keyCode: keyCode, modifiers: modifiers, isMoveUp: isMoveUp, isMoveDown: isMoveDown,
            move: viewModel.moveSelection(delta:),
            selectBoundary: { $0 ? viewModel.selectFirstItem() : viewModel.selectLastItem() }
        ) {
            return true
        }

        if shortcutKey == UInt16(kVK_ANSI_K) && modifiers == .command {
            guard !isRepeat else { return true }
            viewModel.toggleActionsMenu()
            return true
        }

        if shortcutKey == UInt16(kVK_ANSI_P) && modifiers == .command {
            guard !isRepeat else { return true }
            viewModel.toggleFilterMenu()
            return true
        }

        if handleActionCommand(
            shortcutKey: shortcutKey,
            modifiers: modifiers,
            isReturn: isReturn,
            isRepeat: isRepeat
        ) {
            return true
        }

        if modifiers == .command,
           let digit = Self.commandDigit(
               keyCode: keyCode,
               charactersIgnoringModifiers: charactersIgnoringModifiers
           ) {
            guard !isRepeat else { return true }
            if let itemID = viewModel.itemID(atOneBasedIndex: digit) {
                viewModel.selectItem(itemID)
                enqueueHistoryAction { [viewModel] in
                    _ = await viewModel.performPrimaryAction(itemID: itemID)
                }
            }
            return true
        }

        if isEscape {
            guard !isRepeat else { return true }
            if !viewModel.searchQuery.isEmpty {
                viewModel.searchQuery = ""
            } else if viewModel.selectedFilter != .all {
                viewModel.selectedFilter = .all
            } else {
                hide(restoreFocus: true)
            }
            return true
        }

        return false
    }

    private static let shortcutKeyCodesByCharacter: [Character: Int] = [
        "a": kVK_ANSI_A,
        "c": kVK_ANSI_C,
        "e": kVK_ANSI_E,
        "h": kVK_ANSI_H,
        "k": kVK_ANSI_K,
        "n": kVK_ANSI_N,
        "o": kVK_ANSI_O,
        "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q,
        "r": kVK_ANSI_R,
        "s": kVK_ANSI_S,
        "w": kVK_ANSI_W,
        "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y,
        ",": kVK_ANSI_Comma
    ]

    private static func isCommandMenuShortcut(shortcutKey: UInt16) -> Bool {
        let menuKeys: [UInt16] = [
            UInt16(kVK_ANSI_Q), UInt16(kVK_ANSI_Comma), UInt16(kVK_ANSI_H)
        ]
        return menuKeys.contains(shortcutKey)
    }

    private var isSearchFieldFirstResponder: Bool {
        guard let editor = panel.firstResponder as? NSTextView,
              editor.isFieldEditor,
              let field = editor.delegate as? NSTextField else {
            return false
        }
        return field.accessibilityIdentifier() == "history.searchField"
    }

    /// Maps the typed character to the ANSI key code used by letter and comma shortcuts, so they
    /// follow the printed keys on QWERTZ, AZERTY, and Dvorak. Layouts that type a non-ASCII
    /// character, such as Cyrillic, keep the physical key. Visible ASCII that no shortcut uses
    /// maps to a code that matches nothing.
    static func shortcutKeyCode(keyCode: UInt16, charactersIgnoringModifiers: String?) -> UInt16 {
        guard let characters = charactersIgnoringModifiers?.lowercased(),
              characters.count == 1,
              let character = characters.first,
              let ascii = character.asciiValue,
              (0x21...0x7E).contains(ascii) else {
            return keyCode
        }
        return shortcutKeyCodesByCharacter[character].map(UInt16.init) ?? .max
    }

    static func commandDigit(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?
    ) -> Int? {
        if let characters = charactersIgnoringModifiers,
           characters.count == 1,
           let digit = Int(characters),
           (1...9).contains(digit) {
            return digit
        }
        switch Int(keyCode) {
        case kVK_ANSI_1, kVK_ANSI_Keypad1: return 1
        case kVK_ANSI_2, kVK_ANSI_Keypad2: return 2
        case kVK_ANSI_3, kVK_ANSI_Keypad3: return 3
        case kVK_ANSI_4, kVK_ANSI_Keypad4: return 4
        case kVK_ANSI_5, kVK_ANSI_Keypad5: return 5
        case kVK_ANSI_6, kVK_ANSI_Keypad6: return 6
        case kVK_ANSI_7, kVK_ANSI_Keypad7: return 7
        case kVK_ANSI_8, kVK_ANSI_Keypad8: return 8
        case kVK_ANSI_9, kVK_ANSI_Keypad9: return 9
        default: return nil
        }
    }

    private func handleListNavigation(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isMoveUp: Bool,
        isMoveDown: Bool,
        move: (Int) -> Void,
        selectBoundary: (Bool) -> Void
    ) -> Bool {
        let delta: Int? = if isMoveUp {
            -1
        } else if isMoveDown {
            1
        } else if modifiers.isEmpty && keyCode == UInt16(kVK_PageUp) {
            -10
        } else if modifiers.isEmpty && keyCode == UInt16(kVK_PageDown) {
            10
        } else {
            nil
        }
        if let delta {
            move(delta)
            return true
        }
        if modifiers == .command && (keyCode == UInt16(kVK_UpArrow) || keyCode == UInt16(kVK_DownArrow)) {
            selectBoundary(keyCode == UInt16(kVK_UpArrow))
            return true
        }
        return false
    }

    private func handleActionCommand(
        shortcutKey: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isReturn: Bool,
        isRepeat: Bool
    ) -> Bool {
        guard let command = actionCommand(
            shortcutKey: shortcutKey,
            modifiers: modifiers,
            isReturn: isReturn
        ) else {
            return false
        }
        guard !isRepeat else { return true }
        execute(command)
        return true
    }

    private func actionCommand(
        shortcutKey: UInt16,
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
        if shortcutKey == UInt16(kVK_ANSI_C) && modifiers == .command {
            if let editor = panel.firstResponder as? NSTextView,
               editor.selectedRange().length > 0 {
                return nil
            }
            return .copy
        }
        if shortcutKey == UInt16(kVK_ANSI_C) && modifiers == [.option, .command] {
            return .copyTextFromImage
        }
        if shortcutKey == UInt16(kVK_ANSI_C) && modifiers == [.option, .shift, .command] {
            return .copyTextFromQRCode
        }
        if shortcutKey == UInt16(kVK_ANSI_P) && modifiers == [.command, .shift] {
            return .togglePin
        }
        if shortcutKey == UInt16(kVK_ANSI_O) && modifiers == .command {
            return .openOrReveal
        }
        if shortcutKey == UInt16(kVK_ANSI_X) && modifiers == .control {
            return .delete
        }
        if shortcutKey == UInt16(kVK_ANSI_X) && modifiers == [.shift, .command] {
            return .deleteRecent
        }
        if shortcutKey == UInt16(kVK_ANSI_X) && modifiers == [.control, .shift] {
            return .clearHistory
        }
        if shortcutKey == UInt16(kVK_ANSI_Y) && modifiers == .command {
            return .quickLook
        }
        if shortcutKey == UInt16(kVK_ANSI_E) && modifiers == .command {
            return .editContent
        }
        if shortcutKey == UInt16(kVK_ANSI_R) && modifiers == [.command, .shift] {
            return .rename
        }
        if shortcutKey == UInt16(kVK_ANSI_S) && modifiers == .command {
            return .saveImage
        }
        if shortcutKey == UInt16(kVK_ANSI_A) && modifiers == [.shift, .command] {
            return .annotateInPreview
        }
        if shortcutKey == UInt16(kVK_ANSI_Comma) && modifiers == .command {
            return .openSettings
        }
        if shortcutKey == UInt16(kVK_ANSI_W) && modifiers == .command {
            return .closePanel
        }
        return nil
    }

    private func execute(_ command: PanelCommand) {
        let wasActionsMenuOpen = viewModel.isActionsMenuOpen
        let replacesOverlay: Bool
        let leavesHistory: Bool
        switch command {
        case .deleteRecent, .clearHistory, .quickLook, .editContent, .rename:
            replacesOverlay = true
            leavesHistory = false
        case .openSettings, .closePanel:
            replacesOverlay = false
            leavesHistory = true
        default:
            replacesOverlay = false
            leavesHistory = false
        }
        if wasActionsMenuOpen {
            viewModel.closeActionsMenu(restoreSearchFocus: !(replacesOverlay || leavesHistory))
        }
        switch command {
        case .paste:
            if let itemID = viewModel.selectedItem?.id {
                enqueueHistoryAction { [viewModel] in
                    _ = await viewModel.performPrimaryAction(itemID: itemID)
                }
            }
        case .pasteSecondary:
            if let item = viewModel.selectedItem {
                let itemID = item.id
                let isImage = item.type == .image
                enqueueHistoryAction { [viewModel] in
                    if isImage {
                        _ = await viewModel.performPasteAsPNG(itemID: itemID)
                    } else {
                        _ = await viewModel.performPasteWithoutFormatting(itemID: itemID)
                    }
                }
            }
        case .pasteAndKeepOpen:
            if let itemID = viewModel.selectedItem?.id {
                enqueueHistoryAction { [viewModel] in
                    _ = await viewModel.performPasteAndKeepOpen(itemID: itemID)
                }
            }
        case .copy:
            if let itemID = viewModel.selectedItem?.id {
                enqueueHistoryAction { [viewModel] in
                    _ = await viewModel.performCopy(itemID: itemID)
                }
            }
        case .copyTextFromImage:
            viewModel.startCopyTextFromImageTask()
        case .copyTextFromQRCode:
            viewModel.startCopyTextFromQRCodeTask()
        case .togglePin:
            if let itemID = viewModel.selectedItem?.id {
                enqueueHistoryAction { [viewModel] in
                    _ = await viewModel.performTogglePin(itemID: itemID)
                }
            }
        case .openOrReveal:
            viewModel.performOpenOrReveal()
        case .delete:
            if let itemID = viewModel.selectedItem?.id {
                enqueueHistoryAction { [viewModel] in
                    await viewModel.performDelete(itemID: itemID)
                }
            }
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
        case .closePanel:
            hide(restoreFocus: true)
        }
        if wasActionsMenuOpen && replacesOverlay && viewModel.activeOverlay == nil {
            viewModel.requestSearchFocus()
        }
    }
}
