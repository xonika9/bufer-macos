import AppKit
import ApplicationServices
import BuferCore
import CoreGraphics
import Foundation

struct PasteboardPayload: Sendable, Equatable {
    var plainText: String?
    var rtfData: Data?
    var htmlData: Data?
    var urlString: String?
    var imagePNGData: Data?
    var fileURLs: [URL]

    init(
        plainText: String? = nil,
        rtfData: Data? = nil,
        htmlData: Data? = nil,
        urlString: String? = nil,
        imagePNGData: Data? = nil,
        fileURLs: [URL] = []
    ) {
        self.plainText = plainText
        self.rtfData = rtfData
        self.htmlData = htmlData
        self.urlString = urlString
        self.imagePNGData = imagePNGData
        self.fileURLs = fileURLs
    }

    func plainTextOnlyVariant() -> PasteboardPayload {
        let text: String?
        if let plainText, !plainText.isEmpty {
            text = plainText
        } else if let urlString, !urlString.isEmpty {
            text = urlString
        } else if !fileURLs.isEmpty {
            text = fileURLs.map(\.path).joined(separator: "\n")
        } else {
            text = nil
        }
        return PasteboardPayload(plainText: text)
    }
}

@MainActor
protocol PastePayloadLoading: AnyObject {
    func loadPayload(for item: ClipboardItem) -> PasteboardPayload
    func loadPlainTextPayload(for item: ClipboardItem) -> PasteboardPayload
}

extension PastePayloadLoading {
    func loadPlainTextPayload(for item: ClipboardItem) -> PasteboardPayload {
        loadPayload(for: item).plainTextOnlyVariant()
    }
}

@MainActor
final class ItemPastePayloadLoader: PastePayloadLoading {
    func loadPayload(for item: ClipboardItem) -> PasteboardPayload {
        PasteboardPayload(
            plainText: item.plainText ?? item.color?.rawValue,
            rtfData: nil,
            htmlData: nil,
            urlString: item.urlString,
            imagePNGData: nil,
            fileURLs: item.files.map { URL(fileURLWithPath: $0.path) }
        )
    }
}

@MainActor
final class HistoryStorePastePayloadLoader: PastePayloadLoading {
    private let store: HistoryStore

    init(store: HistoryStore) {
        self.store = store
    }

    func loadPayload(for item: ClipboardItem) -> PasteboardPayload {
        PasteboardPayload(
            plainText: item.plainText ?? item.color?.rawValue,
            rtfData: store.readRTFData(for: item),
            htmlData: store.readHTMLData(for: item),
            urlString: item.urlString,
            imagePNGData: store.readImageData(for: item),
            fileURLs: item.files.map { URL(fileURLWithPath: $0.path) }
        )
    }

    func loadPlainTextPayload(for item: ClipboardItem) -> PasteboardPayload {
        PasteboardPayload(
            plainText: item.plainText ?? item.color?.rawValue,
            urlString: item.urlString,
            fileURLs: item.files.map { URL(fileURLWithPath: $0.path) }
        ).plainTextOnlyVariant()
    }
}

@MainActor
protocol PasteboardWriting: AnyObject {
    var changeCount: Int { get }
    @discardableResult
    func write(_ payload: PasteboardPayload) -> Int?
}

@MainActor
final class SystemPasteboardWriter: PasteboardWriting {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int {
        pasteboard.changeCount
    }

    @discardableResult
    func write(_ payload: PasteboardPayload) -> Int? {
        var items: [NSPasteboardItem] = []
        let mainItem = NSPasteboardItem()
        var hasMainItem = false

        if let plainText = payload.plainText, !plainText.isEmpty {
            mainItem.setString(plainText, forType: .string)
            hasMainItem = true
        }
        if let rtfData = payload.rtfData, !rtfData.isEmpty {
            mainItem.setData(rtfData, forType: .rtf)
            hasMainItem = true
        }
        if let htmlData = payload.htmlData, !htmlData.isEmpty {
            mainItem.setData(htmlData, forType: .html)
            hasMainItem = true
        }
        if let urlString = payload.urlString, !urlString.isEmpty {
            mainItem.setString(urlString, forType: .URL)
            hasMainItem = true
        }
        if let imagePNGData = payload.imagePNGData, !imagePNGData.isEmpty {
            mainItem.setData(imagePNGData, forType: .png)
            hasMainItem = true
        }
        if hasMainItem {
            items.append(mainItem)
        }

        for fileURL in payload.fileURLs where fileURL.isFileURL {
            let item = NSPasteboardItem()
            item.setString(fileURL.absoluteString, forType: .fileURL)
            items.append(item)
        }

        guard !items.isEmpty else {
            return nil
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else {
            return nil
        }
        return pasteboard.changeCount
    }
}

@MainActor
protocol AccessibilityTrustChecking: AnyObject {
    var isTrusted: Bool { get }
    func requestTrustPrompt()
}

extension AccessibilityTrustChecking {
    func requestTrustPrompt() {}
}

@MainActor
final class SystemAccessibilityTrustChecker: AccessibilityTrustChecking {
    var isTrusted: Bool {
        // Passing the prompt option as false queries live TCC state without triggering
        // a dialog. Avoid gating on `CGPreflightPostEventAccess()`, which caches `false`
        // for the process lifetime after the user grants Accessibility in System Settings.
        let options = ["AXTrustedCheckOptionPrompt": false] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func requestTrustPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}

enum AccessibilitySettingsLink {
    private static let urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    static let url = URL(string: urlString)!
}

enum PasteboardSettingsLink {
    private static let urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard"
    static let url = URL(string: urlString)!
}

@MainActor
final class TargetApplication {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let localizedName: String?
    let runningApplication: NSRunningApplication?

    init(runningApplication: NSRunningApplication) {
        self.runningApplication = runningApplication
        self.processIdentifier = runningApplication.processIdentifier
        self.bundleIdentifier = runningApplication.bundleIdentifier
        self.localizedName = runningApplication.localizedName
    }

    init(
        processIdentifier: pid_t,
        bundleIdentifier: String? = nil,
        localizedName: String? = nil
    ) {
        self.runningApplication = nil
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
    }
}

@MainActor
protocol TargetAppActivating: AnyObject {
    func yieldActivation(to target: TargetApplication)
    func requestActivation(of target: TargetApplication)
    func isTargetFrontmost(_ target: TargetApplication) -> Bool
    func isTargetTerminated(_ target: TargetApplication) -> Bool
}

@MainActor
final class SystemTargetAppActivator: TargetAppActivating {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    func yieldActivation(to target: TargetApplication) {
        guard let application = target.runningApplication else {
            return
        }
        NSApp.yieldActivation(to: application)
    }

    func requestActivation(of target: TargetApplication) {
        guard let application = target.runningApplication,
              !application.isTerminated else {
            return
        }
        _ = application.activate(from: .current, options: [])
    }

    func isTargetFrontmost(_ target: TargetApplication) -> Bool {
        workspace.frontmostApplication?.processIdentifier == target.processIdentifier
    }

    func isTargetTerminated(_ target: TargetApplication) -> Bool {
        target.runningApplication?.isTerminated ?? false
    }
}

@MainActor
protocol ModifierStateChecking: AnyObject {
    var hasHeldModifiers: Bool { get }
}

@MainActor
final class SystemModifierStateChecker: ModifierStateChecking {
    var hasHeldModifiers: Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let blocked: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
        return !flags.intersection(blocked).isEmpty
    }
}

@MainActor
protocol SyntheticPastePosting: AnyObject {
    func postCommandV()
}

@MainActor
final class CGEventPastePoster: SyntheticPastePosting {
    func postCommandV() {
        let source = CGEventSource(stateID: .privateState)
        let keyCode = CGKeyCode(HotkeyDescriptor.kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}

enum PasteMode: Equatable, Sendable {
    case paste
    case copyOnly
}

enum PasteOutcome: Equatable, Sendable {
    case pasted
    case copiedOnly
    case cancelled
    case failed
}

@MainActor
final class PasteDispatcher {
    static let activationPollAttempts = 20
    static let activationPollInterval: Duration = .milliseconds(25)
    static let modifierWaitAttempts = 20
    static let modifierPollInterval: Duration = .milliseconds(25)

    private let trustChecker: any AccessibilityTrustChecking
    private let pasteboard: any PasteboardWriting
    private let payloadLoader: any PastePayloadLoading
    private let activator: any TargetAppActivating
    private let modifierChecker: any ModifierStateChecking
    private let eventPoster: any SyntheticPastePosting
    private let closePanel: @MainActor () -> Void
    private let reopenPanel: @MainActor () -> Void
    private let suppressChangeCount: @MainActor (Int) -> Void
    private let sleep: @Sendable (Duration) async -> Void
    private let activationPollAttempts: Int
    private let activationPollInterval: Duration
    private let modifierWaitAttempts: Int
    private let modifierPollInterval: Duration

    init(
        trustChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        pasteboard: any PasteboardWriting = SystemPasteboardWriter(),
        payloadLoader: any PastePayloadLoading = ItemPastePayloadLoader(),
        activator: any TargetAppActivating = SystemTargetAppActivator(),
        modifierChecker: any ModifierStateChecking = SystemModifierStateChecker(),
        eventPoster: any SyntheticPastePosting = CGEventPastePoster(),
        closePanel: @escaping @MainActor () -> Void = {},
        reopenPanel: @escaping @MainActor () -> Void = {},
        suppressChangeCount: @escaping @MainActor (Int) -> Void = { _ in },
        sleep: @escaping @Sendable (Duration) async -> Void = { duration in
            try? await Task.sleep(for: duration)
        },
        activationPollAttempts: Int = PasteDispatcher.activationPollAttempts,
        activationPollInterval: Duration = PasteDispatcher.activationPollInterval,
        modifierWaitAttempts: Int = PasteDispatcher.modifierWaitAttempts,
        modifierPollInterval: Duration = PasteDispatcher.modifierPollInterval
    ) {
        self.trustChecker = trustChecker
        self.pasteboard = pasteboard
        self.payloadLoader = payloadLoader
        self.activator = activator
        self.modifierChecker = modifierChecker
        self.eventPoster = eventPoster
        self.closePanel = closePanel
        self.reopenPanel = reopenPanel
        self.suppressChangeCount = suppressChangeCount
        self.sleep = sleep
        self.activationPollAttempts = activationPollAttempts
        self.activationPollInterval = activationPollInterval
        self.modifierWaitAttempts = modifierWaitAttempts
        self.modifierPollInterval = modifierPollInterval
    }

    @discardableResult
    func dispatch(
        item: ClipboardItem,
        plainTextOnly: Bool = false,
        mode: PasteMode = .paste,
        target: TargetApplication?,
        keepPanelOpen: Bool = false
    ) async -> PasteOutcome {
        let payload = plainTextOnly
            ? payloadLoader.loadPlainTextPayload(for: item)
            : payloadLoader.loadPayload(for: item)
        return await dispatchPayload(
            payload,
            mode: mode,
            target: target,
            keepPanelOpen: keepPanelOpen
        )
    }

    @discardableResult
    func paste(item: ClipboardItem, target: TargetApplication?) async -> PasteOutcome {
        await dispatch(item: item, plainTextOnly: false, mode: .paste, target: target)
    }

    @discardableResult
    func pasteAndKeepOpen(item: ClipboardItem, target: TargetApplication?) async -> PasteOutcome {
        await dispatch(item: item, plainTextOnly: false, mode: .paste, target: target, keepPanelOpen: true)
    }

    @discardableResult
    func pastePlainText(item: ClipboardItem, target: TargetApplication?) async -> PasteOutcome {
        await dispatch(item: item, plainTextOnly: true, mode: .paste, target: target)
    }

    @discardableResult
    func pastePNG(item: ClipboardItem, target: TargetApplication?) async -> PasteOutcome {
        let fullPayload = payloadLoader.loadPayload(for: item)
        guard let pngData = fullPayload.imagePNGData, !pngData.isEmpty else {
            return .failed
        }
        return await dispatchPayload(
            PasteboardPayload(imagePNGData: pngData),
            mode: .paste,
            target: target,
            keepPanelOpen: false
        )
    }

    @discardableResult
    func copy(item: ClipboardItem, target: TargetApplication? = nil) async -> PasteOutcome {
        await dispatch(item: item, plainTextOnly: false, mode: .copyOnly, target: target)
    }

    @discardableResult
    func copyText(
        _ text: String,
        target: TargetApplication? = nil,
        closePanelOnSuccess: Bool = true
    ) async -> PasteOutcome {
        guard !text.isEmpty else {
            return .failed
        }
        return await dispatchPayload(
            PasteboardPayload(plainText: text),
            mode: .copyOnly,
            target: target,
            keepPanelOpen: !closePanelOnSuccess
        )
    }

    private var dispatchGeneration: UInt64 = 0

    private func dispatchPayload(
        _ payload: PasteboardPayload,
        mode: PasteMode,
        target: TargetApplication?,
        keepPanelOpen: Bool
    ) async -> PasteOutcome {
        dispatchGeneration &+= 1
        let generation = dispatchGeneration

        guard let writtenChangeCount = pasteboard.write(payload) else {
            return .failed
        }
        suppressChangeCount(writtenChangeCount)

        guard mode == .paste, trustChecker.isTrusted, let target else {
            if !keepPanelOpen {
                closePanel()
                restoreFocus(to: target)
            }
            return .copiedOnly
        }

        closePanel()

        guard !activator.isTargetTerminated(target) else {
            if keepPanelOpen && dispatchGeneration == generation { reopenPanel() }
            return .cancelled
        }

        activator.yieldActivation(to: target)
        activator.requestActivation(of: target)

        guard await waitForTargetFrontmost(target), dispatchGeneration == generation else {
            if keepPanelOpen && dispatchGeneration == generation { reopenPanel() }
            return .cancelled
        }

        guard await waitForModifiersToRelease(target: target), dispatchGeneration == generation else {
            if keepPanelOpen && dispatchGeneration == generation { reopenPanel() }
            return .cancelled
        }

        guard !activator.isTargetTerminated(target),
              activator.isTargetFrontmost(target),
              trustChecker.isTrusted,
              pasteboard.changeCount == writtenChangeCount else {
            if keepPanelOpen && dispatchGeneration == generation { reopenPanel() }
            return .cancelled
        }

        eventPoster.postCommandV()
        if keepPanelOpen {
            await sleep(.milliseconds(120))
            if dispatchGeneration == generation {
                reopenPanel()
            }
        }
        return .pasted
    }

    private func restoreFocus(to target: TargetApplication?) {
        guard let target, !activator.isTargetTerminated(target) else {
            return
        }
        activator.yieldActivation(to: target)
        activator.requestActivation(of: target)
    }

    private func waitForTargetFrontmost(_ target: TargetApplication) async -> Bool {
        let attempts = max(1, activationPollAttempts)
        for attempt in 0..<attempts {
            if activator.isTargetTerminated(target) {
                return false
            }
            if activator.isTargetFrontmost(target) {
                return true
            }
            if attempt + 1 < attempts {
                await sleep(activationPollInterval)
            }
        }
        return false
    }

    private func waitForModifiersToRelease(target: TargetApplication) async -> Bool {
        let attempts = max(1, modifierWaitAttempts)
        for attempt in 0..<attempts {
            if activator.isTargetTerminated(target) {
                return false
            }
            if !modifierChecker.hasHeldModifiers {
                return true
            }
            if attempt + 1 < attempts {
                await sleep(modifierPollInterval)
            }
        }
        return false
    }
}
