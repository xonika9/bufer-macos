import AppKit
import ApplicationServices
import BuferCore
import Carbon.HIToolbox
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

    init(
        item: ClipboardItem,
        rtfData: Data? = nil,
        htmlData: Data? = nil,
        imagePNGData: Data? = nil
    ) {
        self.init(
            plainText: item.plainText ?? item.color?.rawValue,
            rtfData: rtfData,
            htmlData: htmlData,
            urlString: item.urlString,
            imagePNGData: imagePNGData,
            fileURLs: item.files.map { URL(fileURLWithPath: $0.path) }
        )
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
    func loadPayloadAsync(for item: ClipboardItem) async -> PasteboardPayload
    func loadImagePNGDataAsync(for item: ClipboardItem) async -> Data?
}

extension PastePayloadLoading {
    func loadPlainTextPayload(for item: ClipboardItem) -> PasteboardPayload {
        loadPayload(for: item).plainTextOnlyVariant()
    }

    func loadPayloadAsync(for item: ClipboardItem) async -> PasteboardPayload {
        loadPayload(for: item)
    }

    func loadImagePNGDataAsync(for item: ClipboardItem) async -> Data? {
        loadPayload(for: item).imagePNGData
    }
}

@MainActor
final class ItemPastePayloadLoader: PastePayloadLoading {
    func loadPayload(for item: ClipboardItem) -> PasteboardPayload {
        PasteboardPayload(item: item)
    }
}

@MainActor
final class HistoryStorePastePayloadLoader: PastePayloadLoading {
    private let store: HistoryStore

    init(store: HistoryStore) {
        self.store = store
    }

    func loadPayload(for item: ClipboardItem) -> PasteboardPayload {
        Self.readFullPayload(for: item, from: store)
    }

    func loadPayloadAsync(for item: ClipboardItem) async -> PasteboardPayload {
        let hasBlobPayload = item.richText?.rtfBlobFilename != nil
            || item.richText?.htmlBlobFilename != nil
            || item.image?.blobFilename != nil
        guard hasBlobPayload else {
            return PasteboardPayload(item: item)
        }
        let store = self.store
        return await Task.detached(priority: .userInitiated) {
            Self.readFullPayload(for: item, from: store)
        }.value
    }

    func loadPlainTextPayload(for item: ClipboardItem) -> PasteboardPayload {
        PasteboardPayload(item: item).plainTextOnlyVariant()
    }

    func loadImagePNGDataAsync(for item: ClipboardItem) async -> Data? {
        guard item.image?.blobFilename != nil else {
            return nil
        }
        let store = self.store
        return await Task.detached(priority: .userInitiated) {
            store.readImageData(for: item)
        }.value
    }

    private nonisolated static func readFullPayload(
        for item: ClipboardItem,
        from store: HistoryStore
    ) -> PasteboardPayload {
        PasteboardPayload(
            item: item,
            rtfData: store.readRTFData(for: item),
            htmlData: store.readHTMLData(for: item),
            imagePNGData: store.readImageData(for: item)
        )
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

    func openSettings(using urlOpener: any URLOpening) {
        if !isTrusted {
            requestTrustPrompt()
        }
        _ = urlOpener.open(AccessibilitySettingsLink.url)
    }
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
final class PasteKeyCodeResolver {
    static let fallbackKeyCode = CGKeyCode(HotkeyDescriptor.kVK_ANSI_V)
    static let targetScalar: UnicodeScalar = "v"
    static let inputSourceChangedNotificationName = Notification.Name(
        kTISNotifySelectedKeyboardInputSourceChanged as String
    )

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedKeyCode: CGKeyCode?
        private var invalidationGeneration: UInt64 = 0

        func load() -> (keyCode: CGKeyCode?, generation: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            return (cachedKeyCode, invalidationGeneration)
        }

        func store(_ keyCode: CGKeyCode, ifGenerationMatches generation: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            guard invalidationGeneration == generation else {
                return
            }
            cachedKeyCode = keyCode
        }

        func invalidate() {
            lock.lock()
            defer { lock.unlock() }
            cachedKeyCode = nil
            invalidationGeneration &+= 1
        }
    }

    private let cache = CacheBox()
    private let resolveKeyCode: @MainActor () -> CGKeyCode
    private let notificationCenter: NotificationCenter
    private nonisolated(unsafe) var inputSourceObserver: (any NSObjectProtocol)?

    init(
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        resolveKeyCode: @escaping @MainActor () -> CGKeyCode = PasteKeyCodeResolver.resolveCurrentPasteKeyCode
    ) {
        self.notificationCenter = notificationCenter
        self.resolveKeyCode = resolveKeyCode
        let cache = self.cache
        self.inputSourceObserver = notificationCenter.addObserver(
            forName: Self.inputSourceChangedNotificationName,
            object: nil,
            queue: nil
        ) { _ in
            cache.invalidate()
        }
    }

    deinit {
        if let observer = inputSourceObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    func resolvedPasteKeyCode() -> CGKeyCode {
        let snapshot = cache.load()
        if let cached = snapshot.keyCode {
            return cached
        }
        let resolved = resolveKeyCode()
        cache.store(resolved, ifGenerationMatches: snapshot.generation)
        return resolved
    }

    static func resolveCurrentPasteKeyCode() -> CGKeyCode {
        resolveVirtualKeyCode(
            for: targetScalar,
            in: currentASCIICapableLayoutData(),
            keyboardType: UInt32(LMGetKbdType()),
            fallback: fallbackKeyCode
        )
    }

    static func currentASCIICapableLayoutData() -> Data? {
        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawProperty = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let cfData = Unmanaged<CFData>.fromOpaque(rawProperty).takeUnretainedValue()
        let length = CFDataGetLength(cfData)
        guard length > 0, let bytes = CFDataGetBytePtr(cfData) else {
            return nil
        }
        return Data(bytes: bytes, count: length)
    }

    static func resolveVirtualKeyCode(
        for targetScalar: UnicodeScalar = PasteKeyCodeResolver.targetScalar,
        in layoutData: Data?,
        keyboardType: UInt32 = UInt32(LMGetKbdType()),
        fallback: CGKeyCode = PasteKeyCodeResolver.fallbackKeyCode
    ) -> CGKeyCode {
        guard targetScalar.value <= UInt32(UInt16.max),
              let layoutData,
              layoutData.count >= MemoryLayout<UCKeyboardLayout>.size else {
            return fallback
        }
        let targetUnit = UniChar(targetScalar.value)
        return withAlignedKeyboardLayout(from: layoutData) { layoutPtr in
            guard layoutPtr.pointee.keyLayoutHeaderFormat == UInt16(kUCKeyLayoutHeaderFormat),
                  layoutPtr.pointee.keyboardTypeCount > 0 else {
                return fallback
            }
            let fallbackUInt16 = UInt16(fallback)
            if fallbackUInt16 < 128,
               matchesKeyCode(
                   fallbackUInt16,
                   targetUnit: targetUnit,
                   layoutPtr: layoutPtr,
                   keyboardType: keyboardType
               ) {
                return fallback
            }
            for candidate in UInt16(0)..<UInt16(128) where candidate != fallbackUInt16 {
                if matchesKeyCode(
                    candidate,
                    targetUnit: targetUnit,
                    layoutPtr: layoutPtr,
                    keyboardType: keyboardType
                ) {
                    return CGKeyCode(candidate)
                }
            }
            return fallback
        }
    }

    private static func matchesKeyCode(
        _ keyCode: UInt16,
        targetUnit: UniChar,
        layoutPtr: UnsafePointer<UCKeyboardLayout>,
        keyboardType: UInt32
    ) -> Bool {
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var actualLength = 0
        let status = UCKeyTranslate(
            layoutPtr,
            keyCode,
            UInt16(kUCKeyActionDown),
            0,
            keyboardType,
            OptionBits(kUCKeyTranslateNoDeadKeysMask),
            &deadKeyState,
            chars.count,
            &actualLength,
            &chars
        )
        return status == noErr && actualLength == 1 && chars[0] == targetUnit
    }

    private static func withAlignedKeyboardLayout<T>(
        from data: Data,
        body: (UnsafePointer<UCKeyboardLayout>) -> T
    ) -> T {
        let alignment = MemoryLayout<UCKeyboardLayout>.alignment
        return data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                preconditionFailure("Expected non-empty layout buffer")
            }
            if Int(bitPattern: baseAddress) % alignment == 0 {
                return body(baseAddress.assumingMemoryBound(to: UCKeyboardLayout.self))
            }
            let aligned = UnsafeMutableRawBufferPointer.allocate(
                byteCount: rawBuffer.count,
                alignment: alignment
            )
            defer { aligned.deallocate() }
            aligned.copyMemory(from: rawBuffer)
            return body(aligned.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self))
        }
    }
}

@MainActor
protocol SyntheticPastePosting: AnyObject {
    func postCommandV()
}

@MainActor
final class CGEventPastePoster: SyntheticPastePosting {
    private let keyCodeResolver: PasteKeyCodeResolver

    init(keyCodeResolver: PasteKeyCodeResolver = PasteKeyCodeResolver()) {
        self.keyCodeResolver = keyCodeResolver
    }

    func postCommandV() {
        let source = CGEventSource(stateID: .privateState)
        let keyCode = keyCodeResolver.resolvedPasteKeyCode()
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
    private enum ActivationWaitResult {
        case alreadyFrontmost
        case becameFrontmost
        case cancelled
    }

    static let activationPollAttempts = 20
    static let activationPollInterval: Duration = .milliseconds(25)
    static let postActivationSettleDelay: Duration = .milliseconds(25)
    static let modifierWaitAttempts = 40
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
    private let sleep: (@Sendable (Duration) async -> Void)?
    private let activationPollAttempts: Int
    private let activationPollInterval: Duration
    private let postActivationSettleDelay: Duration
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
        sleep: (@Sendable (Duration) async -> Void)? = nil,
        activationPollAttempts: Int = PasteDispatcher.activationPollAttempts,
        activationPollInterval: Duration = PasteDispatcher.activationPollInterval,
        postActivationSettleDelay: Duration = PasteDispatcher.postActivationSettleDelay,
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
        self.postActivationSettleDelay = postActivationSettleDelay
        self.modifierWaitAttempts = modifierWaitAttempts
        self.modifierPollInterval = modifierPollInterval
    }

    @discardableResult
    func dispatch(
        item: ClipboardItem,
        plainTextOnly: Bool = false,
        mode: PasteMode = .paste,
        target: TargetApplication?,
        keepPanelOpen: Bool = false,
        onDidWriteToPasteboard: (@MainActor () -> Void)? = nil
    ) async -> PasteOutcome {
        guard !Task.isCancelled else {
            return .cancelled
        }
        let generation = beginDispatch()

        let payload: PasteboardPayload
        if plainTextOnly {
            payload = payloadLoader.loadPlainTextPayload(for: item)
        } else {
            payload = await payloadLoader.loadPayloadAsync(for: item)
        }

        guard isCurrent(generation) else {
            return .cancelled
        }

        return await dispatchPayload(
            payload,
            generation: generation,
            mode: mode,
            target: target,
            keepPanelOpen: keepPanelOpen,
            onDidWriteToPasteboard: onDidWriteToPasteboard
        )
    }

    @discardableResult
    func paste(
        item: ClipboardItem,
        target: TargetApplication?,
        onDidWriteToPasteboard: (@MainActor () -> Void)? = nil
    ) async -> PasteOutcome {
        await dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: target,
            onDidWriteToPasteboard: onDidWriteToPasteboard
        )
    }

    @discardableResult
    func pasteAndKeepOpen(
        item: ClipboardItem,
        target: TargetApplication?,
        onDidWriteToPasteboard: (@MainActor () -> Void)? = nil
    ) async -> PasteOutcome {
        await dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: target,
            keepPanelOpen: true,
            onDidWriteToPasteboard: onDidWriteToPasteboard
        )
    }

    @discardableResult
    func pastePlainText(
        item: ClipboardItem,
        target: TargetApplication?,
        onDidWriteToPasteboard: (@MainActor () -> Void)? = nil
    ) async -> PasteOutcome {
        await dispatch(
            item: item,
            plainTextOnly: true,
            mode: .paste,
            target: target,
            onDidWriteToPasteboard: onDidWriteToPasteboard
        )
    }

    @discardableResult
    func pastePNG(
        item: ClipboardItem,
        target: TargetApplication?,
        onDidWriteToPasteboard: (@MainActor () -> Void)? = nil
    ) async -> PasteOutcome {
        guard !Task.isCancelled else {
            return .cancelled
        }
        let generation = beginDispatch()

        let pngData = await payloadLoader.loadImagePNGDataAsync(for: item)
        guard isCurrent(generation) else {
            return .cancelled
        }
        guard let pngData, !pngData.isEmpty else {
            return .failed
        }
        return await dispatchPayload(
            PasteboardPayload(imagePNGData: pngData),
            generation: generation,
            mode: .paste,
            target: target,
            keepPanelOpen: false,
            onDidWriteToPasteboard: onDidWriteToPasteboard
        )
    }

    @discardableResult
    func copy(
        item: ClipboardItem,
        target: TargetApplication? = nil,
        onDidWriteToPasteboard: (@MainActor () -> Void)? = nil
    ) async -> PasteOutcome {
        await dispatch(
            item: item,
            plainTextOnly: false,
            mode: .copyOnly,
            target: target,
            onDidWriteToPasteboard: onDidWriteToPasteboard
        )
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
        guard !Task.isCancelled else {
            return .cancelled
        }
        let generation = beginDispatch()
        return await dispatchPayload(
            PasteboardPayload(plainText: text),
            generation: generation,
            mode: .copyOnly,
            target: target,
            keepPanelOpen: !closePanelOnSuccess,
            onDidWriteToPasteboard: nil
        )
    }

    private final class SleepGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var sleepTask: Task<Void, Never>?
        private var isFinished = false

        func attach(continuation: CheckedContinuation<Void, Never>, sleepTask: Task<Void, Never>) {
            let shouldCancel: Bool
            lock.lock()
            if isFinished {
                shouldCancel = true
            } else {
                self.continuation = continuation
                self.sleepTask = sleepTask
                shouldCancel = false
            }
            lock.unlock()
            if shouldCancel {
                sleepTask.cancel()
                continuation.resume()
            }
        }

        func finish() {
            let continuationToResume: CheckedContinuation<Void, Never>?
            let taskToCancel: Task<Void, Never>?
            lock.lock()
            guard !isFinished else {
                lock.unlock()
                return
            }
            isFinished = true
            continuationToResume = continuation
            taskToCancel = sleepTask
            continuation = nil
            sleepTask = nil
            lock.unlock()
            taskToCancel?.cancel()
            continuationToResume?.resume()
        }
    }

    private var dispatchGeneration: UInt64 = 0
    private var activeSleepGate: SleepGate?

    func cancelPendingDispatch() {
        dispatchGeneration &+= 1
        let gate = activeSleepGate
        activeSleepGate = nil
        gate?.finish()
    }

    private func beginDispatch() -> UInt64 {
        cancelPendingDispatch()
        return dispatchGeneration
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        dispatchGeneration == generation && !Task.isCancelled
    }

    private func reopenIfCurrent(_ generation: UInt64) {
        if isCurrent(generation) {
            reopenPanel()
        }
    }

    private func sleepForWait(_ duration: Duration, generation: UInt64) async {
        guard isCurrent(generation) else {
            return
        }
        if let sleep {
            await sleep(duration)
            return
        }
        let gate = SleepGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard isCurrent(generation) else {
                    continuation.resume()
                    return
                }
                let sleepTask = Task {
                    try? await Task.sleep(for: duration)
                    gate.finish()
                }
                activeSleepGate = gate
                gate.attach(continuation: continuation, sleepTask: sleepTask)
            }
        } onCancel: {
            gate.finish()
        }
        if activeSleepGate === gate {
            activeSleepGate = nil
        }
    }

    private func dispatchPayload(
        _ payload: PasteboardPayload,
        generation: UInt64,
        mode: PasteMode,
        target: TargetApplication?,
        keepPanelOpen: Bool,
        onDidWriteToPasteboard: (@MainActor () -> Void)?
    ) async -> PasteOutcome {
        guard isCurrent(generation) else {
            return .cancelled
        }

        guard let writtenChangeCount = pasteboard.write(payload) else {
            return .failed
        }
        suppressChangeCount(writtenChangeCount)
        onDidWriteToPasteboard?()

        guard mode == .paste, trustChecker.isTrusted, let target else {
            if !keepPanelOpen {
                closePanel()
                restoreFocus(to: target)
            }
            return .copiedOnly
        }

        closePanel()

        guard !activator.isTargetTerminated(target) else {
            if keepPanelOpen { reopenIfCurrent(generation) }
            return .cancelled
        }

        activator.yieldActivation(to: target)
        activator.requestActivation(of: target)

        let activationResult = await waitForTargetFrontmost(target, generation: generation)
        guard activationResult != .cancelled,
              isCurrent(generation) else {
            if keepPanelOpen { reopenIfCurrent(generation) }
            return .cancelled
        }

        if activationResult == .becameFrontmost, postActivationSettleDelay > .zero {
            await sleepForWait(postActivationSettleDelay, generation: generation)
            guard isCurrent(generation) else {
                return .cancelled
            }
        }

        guard await waitForModifiersToRelease(target: target, generation: generation),
              isCurrent(generation) else {
            if keepPanelOpen { reopenIfCurrent(generation) }
            return .cancelled
        }

        guard !activator.isTargetTerminated(target),
              activator.isTargetFrontmost(target),
              trustChecker.isTrusted,
              pasteboard.changeCount == writtenChangeCount else {
            if keepPanelOpen { reopenIfCurrent(generation) }
            return .cancelled
        }

        eventPoster.postCommandV()
        if keepPanelOpen {
            await sleepForWait(.milliseconds(120), generation: generation)
            guard isCurrent(generation) else {
                return .cancelled
            }
            reopenPanel()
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

    private func waitForTargetFrontmost(
        _ target: TargetApplication,
        generation: UInt64
    ) async -> ActivationWaitResult {
        let attempts = max(1, activationPollAttempts)
        for attempt in 0..<attempts {
            guard isCurrent(generation) else {
                return .cancelled
            }
            if activator.isTargetTerminated(target) {
                return .cancelled
            }
            if activator.isTargetFrontmost(target) {
                return attempt == 0 ? .alreadyFrontmost : .becameFrontmost
            }
            if attempt + 1 < attempts {
                await sleepForWait(activationPollInterval, generation: generation)
                guard isCurrent(generation) else {
                    return .cancelled
                }
            }
        }
        return .cancelled
    }

    private func waitForModifiersToRelease(
        target: TargetApplication,
        generation: UInt64
    ) async -> Bool {
        let attempts = max(1, modifierWaitAttempts)
        for attempt in 0..<attempts {
            guard isCurrent(generation) else {
                return false
            }
            if activator.isTargetTerminated(target) {
                return false
            }
            if !modifierChecker.hasHeldModifiers {
                return true
            }
            if attempt + 1 < attempts {
                await sleepForWait(modifierPollInterval, generation: generation)
                guard isCurrent(generation) else {
                    return false
                }
            }
        }
        return false
    }
}
