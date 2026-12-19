import AppKit
import BuferCore
import Foundation

enum PasteboardAccessState: Equatable, Sendable {
    case allowed
    case requiresApproval
    case denied
}

enum PasteboardReadOutcome: Equatable, Sendable {
    case noItems
    case ignored
    case snapshot(PasteboardSnapshot)
    case changeCountMismatch
}

@MainActor
protocol PasteboardReading: AnyObject {
    var changeCount: Int { get }
    var accessBehavior: NSPasteboard.AccessBehavior { get }
    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool
    ) -> PasteboardReadOutcome
    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool,
        shouldIgnoreSourceBundleID: (String) -> Bool
    ) -> PasteboardReadOutcome
}

extension PasteboardReading {
    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool,
        shouldIgnoreSourceBundleID: (String) -> Bool
    ) -> PasteboardReadOutcome {
        readOutcome(
            expectedChangeCount: expectedChangeCount,
            sourceApp: sourceApp,
            shouldIgnore: shouldIgnore
        )
    }
}

@MainActor
protocol FrontmostAppProviding: AnyObject {
    var frontmostApp: ClipboardSourceApp? { get }
}

@MainActor
final class SystemPasteboardReader: PasteboardReading {
    private static let sourceBundlePasteboardTypeLowercased = "org.nspasteboard.source"
    static let maxMainActorRTFFallbackBytes = 512 * 1024

    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int {
        pasteboard.changeCount
    }

    var accessBehavior: NSPasteboard.AccessBehavior {
        pasteboard.accessBehavior
    }

    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool
    ) -> PasteboardReadOutcome {
        readOutcome(
            expectedChangeCount: expectedChangeCount,
            sourceApp: sourceApp,
            shouldIgnore: shouldIgnore,
            shouldIgnoreSourceBundleID: { _ in false }
        )
    }

    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool,
        shouldIgnoreSourceBundleID: (String) -> Bool
    ) -> PasteboardReadOutcome {
        guard pasteboard.changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else {
            return pasteboard.changeCount == expectedChangeCount ? .noItems : .changeCountMismatch
        }

        let flattenedTypes = items.flatMap { item in
            item.types.map(\.rawValue)
        }
        if shouldIgnore(flattenedTypes) {
            return pasteboard.changeCount == expectedChangeCount ? .ignored : .changeCountMismatch
        }

        var primarySourceBundleID: String?
        if flattenedTypes.contains(where: { $0.lowercased() == Self.sourceBundlePasteboardTypeLowercased }) {
            guard pasteboard.changeCount == expectedChangeCount else {
                return .changeCountMismatch
            }
            let sourceBundleIDs = Self.extractSourceBundleIdentifiers(from: items)
            guard pasteboard.changeCount == expectedChangeCount else {
                return .changeCountMismatch
            }
            primarySourceBundleID = sourceBundleIDs.first
            for bundleID in sourceBundleIDs {
                if shouldIgnoreSourceBundleID(bundleID) {
                    return pasteboard.changeCount == expectedChangeCount ? .ignored : .changeCountMismatch
                }
            }
            guard pasteboard.changeCount == expectedChangeCount else {
                return .changeCountMismatch
            }
        }

        let resolvedSourceApp = Self.resolveSourceApp(
            sourceApp,
            fallbackBundleIdentifier: primarySourceBundleID
        )
        let snapshot = Self.extractSnapshot(from: items, sourceApp: resolvedSourceApp)
        guard pasteboard.changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        return .snapshot(snapshot)
    }

    private static func extractSourceBundleIdentifiers(from items: [NSPasteboardItem]) -> [String] {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))
        var identifiers: [String] = []
        var seenLowercased: Set<String> = []
        for item in items {
            for type in item.types where type.rawValue.lowercased() == sourceBundlePasteboardTypeLowercased {
                let rawValue = item.string(forType: type)
                    ?? item.data(forType: type).flatMap { String(data: $0, encoding: .utf8) }
                guard let trimmed = rawValue?.trimmingCharacters(in: trimSet), !trimmed.isEmpty else {
                    continue
                }
                if seenLowercased.insert(trimmed.lowercased()).inserted {
                    identifiers.append(trimmed)
                }
            }
        }
        return identifiers
    }

    private static func resolveSourceApp(
        _ sourceApp: ClipboardSourceApp?,
        fallbackBundleIdentifier: String?
    ) -> ClipboardSourceApp? {
        if let sourceApp,
           !sourceApp.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sourceApp
        }
        guard let fallbackBundleIdentifier else {
            return sourceApp
        }
        let runningName = NSRunningApplication.runningApplications(
            withBundleIdentifier: fallbackBundleIdentifier
        )
        .first?
        .localizedName?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        let existingName = sourceApp?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if let runningName, !runningName.isEmpty {
            resolvedName = runningName
        } else if let existingName, !existingName.isEmpty {
            resolvedName = existingName
        } else {
            resolvedName = fallbackBundleIdentifier
        }
        return ClipboardSourceApp(bundleIdentifier: fallbackBundleIdentifier, name: resolvedName)
    }

    static func extractSnapshot(
        from items: [NSPasteboardItem],
        sourceApp: ClipboardSourceApp?
    ) -> PasteboardSnapshot {
        var plainText: String?
        var rtfData: Data?
        var htmlData: Data?
        var urlString: String?
        var imageData: Data?
        var imageIsPNG = false
        var fileURLs: [URL] = []
        var allTypes: [String] = []
        var seenTypes: Set<String> = []

        for item in items {
            let types = Set(item.types)
            for type in item.types where seenTypes.insert(type.rawValue).inserted {
                allTypes.append(type.rawValue)
            }

            var itemHasValidFileURL = false
            if types.contains(.fileURL),
               let value = item.string(forType: .fileURL),
               let url = URL(string: value) {
                let resolvedURL = ((url as NSURL).filePathURL ?? url).standardizedFileURL
                fileURLs.append(resolvedURL)
                itemHasValidFileURL = resolvedURL.isFileURL
            }

            if plainText == nil, types.contains(.string),
               let value = item.string(forType: .string), !value.isEmpty {
                plainText = value
            }
            if rtfData == nil, types.contains(.rtf),
               let data = item.data(forType: .rtf), !data.isEmpty {
                rtfData = data
            }
            if htmlData == nil, types.contains(.html),
               let data = item.data(forType: .html), !data.isEmpty {
                htmlData = data
            }
            if urlString == nil, types.contains(.URL),
               let value = item.string(forType: .URL), !value.isEmpty {
                urlString = value
            }
            if imageData == nil {
                if types.contains(.png),
                   let data = item.data(forType: .png), !data.isEmpty {
                    imageData = data
                    imageIsPNG = true
                } else if !itemHasValidFileURL,
                          types.contains(.tiff),
                          let data = item.data(forType: .tiff), !data.isEmpty {
                    imageData = data
                    imageIsPNG = false
                }
            }
        }

        let rtfPlainTextFallback: String?
        if plainText == nil,
           let rtfData,
           rtfData.count <= Self.maxMainActorRTFFallbackBytes,
           let extracted = NSAttributedString(rtf: rtfData, documentAttributes: nil)?.string,
           extracted.utf8.count <= BuferConstants.maxTextPayloadBytes,
           !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rtfPlainTextFallback = extracted
        } else {
            rtfPlainTextFallback = nil
        }

        return PasteboardSnapshot(
            plainText: plainText,
            rtfData: rtfData,
            rtfPlainTextFallback: rtfPlainTextFallback,
            htmlData: htmlData,
            urlString: urlString,
            imageData: imageData,
            imageIsPNG: imageIsPNG,
            fileURLs: fileURLs,
            sourceApp: sourceApp,
            pasteboardTypes: allTypes
        )
    }
}

@MainActor
final class SystemFrontmostAppProvider: FrontmostAppProviding {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    var frontmostApp: ClipboardSourceApp? {
        guard let application = workspace.frontmostApplication else {
            return nil
        }
        let bundleIdentifier = application.bundleIdentifier ?? ""
        let name = application.localizedName ?? bundleIdentifier
        return ClipboardSourceApp(bundleIdentifier: bundleIdentifier, name: name)
    }
}

@MainActor
final class ClipboardMonitor {
    static let pollInterval: TimeInterval = 0.35
    static let pollTolerance: TimeInterval = 0.1
    private static let maxSuppressedChangeCounts = 64

    private let reader: any PasteboardReading
    private let frontmostAppProvider: any FrontmostAppProviding
    private let store: HistoryStore
    private let now: () -> Date
    private let recordCapture: @Sendable (PasteboardSnapshot, BuferConfig, Date, UInt64) throws -> Bool
    private let workspaceNotificationCenter: NotificationCenter

    var config: BuferConfig
    var onItemsChanged: (() -> Void)?
    var onAccessStateChanged: ((PasteboardAccessState) -> Void)?
    var onRecordError: ((any Error) -> Void)?

    private(set) var lastChangeCount: Int = 0
    private(set) var accessState: PasteboardAccessState = .allowed {
        didSet {
            if oldValue != accessState {
                onAccessStateChanged?(accessState)
            }
        }
    }
    private(set) var isRunning = false
    private(set) var isPaused = false
    private(set) var pollingTimer: Timer?

    private var suppressedChangeCounts: Set<Int> = []
    private var pendingCaptures: [UUID: Task<Void, Never>] = [:]
    private var lastCaptureTask: Task<Void, Never>?
    private var deactivateObserver: (any NSObjectProtocol)?

    init(
        reader: any PasteboardReading = SystemPasteboardReader(),
        frontmostAppProvider: any FrontmostAppProviding = SystemFrontmostAppProvider(),
        store: HistoryStore,
        config: BuferConfig = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        now: @escaping () -> Date = { Date() },
        recordCapture: (@Sendable (PasteboardSnapshot, BuferConfig, Date, UInt64) throws -> Bool)? = nil
    ) {
        self.reader = reader
        self.frontmostAppProvider = frontmostAppProvider
        self.store = store
        self.config = config
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.now = now
        self.recordCapture = recordCapture ?? { snapshot, config, capturedAt, generation in
            try store.record(
                snapshot: snapshot,
                config: config,
                now: capturedAt,
                expectedClearGeneration: generation
            ) != nil
        }
    }

    isolated deinit {
        pollingTimer?.invalidate()
        pollingTimer = nil
        if let observer = deactivateObserver {
            workspaceNotificationCenter.removeObserver(observer)
            deactivateObserver = nil
        }
    }

    func start() {
        guard !isRunning else {
            return
        }
        resume()
    }

    func stop() {
        pollingTimer?.invalidate()
        pollingTimer = nil
        removeDeactivateObserver()
        isRunning = false
    }

    func pause() {
        stop()
        isPaused = true
    }

    func resume() {
        lastChangeCount = reader.changeCount
        isPaused = false
        installTimer()
        installDeactivateObserver()
        isRunning = true
        refreshAccessState()
    }

    func refreshAccessState() {
        switch reader.accessBehavior {
        case .alwaysAllow, .default:
            accessState = .allowed
        case .ask:
            accessState = .requiresApproval
        case .alwaysDeny:
            accessState = .denied
        @unknown default:
            break
        }
    }

    func suppressChangeCount(_ changeCount: Int) {
        suppressedChangeCounts.insert(changeCount)
        if suppressedChangeCounts.count > Self.maxSuppressedChangeCounts {
            let sorted = suppressedChangeCounts.sorted()
            for value in sorted.prefix(suppressedChangeCounts.count - Self.maxSuppressedChangeCounts) {
                suppressedChangeCounts.remove(value)
            }
        }
    }

    func pollOnce(sourceAppOverride: ClipboardSourceApp? = nil) {
        guard isRunning else {
            return
        }

        let currentChangeCount = reader.changeCount
        guard currentChangeCount != lastChangeCount else {
            return
        }

        suppressedChangeCounts = suppressedChangeCounts.filter { $0 >= currentChangeCount }
        if suppressedChangeCounts.remove(currentChangeCount) != nil {
            lastChangeCount = currentChangeCount
            return
        }

        let behavior = reader.accessBehavior
        switch behavior {
        case .alwaysAllow:
            accessState = .allowed
            captureIfAllowed(at: currentChangeCount, sourceAppOverride: sourceAppOverride)
        case .ask:
            lastChangeCount = currentChangeCount
            accessState = .requiresApproval
        case .alwaysDeny:
            lastChangeCount = currentChangeCount
            accessState = .denied
        case .default:
            handleDefaultAccessBehavior(at: currentChangeCount, sourceAppOverride: sourceAppOverride)
        @unknown default:
            lastChangeCount = currentChangeCount
        }
    }

    func flushPendingCaptures() async {
        while !pendingCaptures.isEmpty {
            let tasks = Array(pendingCaptures.values)
            for task in tasks {
                await task.value
            }
        }
    }

    // MARK: - Polling internals

    private func installTimer() {
        pollingTimer?.invalidate()
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollOnce()
            }
        }
        timer.tolerance = Self.pollTolerance
        RunLoop.main.add(timer, forMode: .common)
        pollingTimer = timer
    }

    private func installDeactivateObserver() {
        removeDeactivateObserver()
        deactivateObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let sourceApp: ClipboardSourceApp? = app.map { runningApp in
                let bundleIdentifier = runningApp.bundleIdentifier ?? ""
                let name = runningApp.localizedName ?? bundleIdentifier
                return ClipboardSourceApp(bundleIdentifier: bundleIdentifier, name: name)
            }
            MainActor.assumeIsolated {
                self?.pollOnce(sourceAppOverride: sourceApp)
            }
        }
    }

    private func removeDeactivateObserver() {
        if let observer = deactivateObserver {
            workspaceNotificationCenter.removeObserver(observer)
            deactivateObserver = nil
        }
    }

    private func readCaptureCandidate(
        expectedChangeCount: Int,
        sourceAppOverride: ClipboardSourceApp?
    ) -> PasteboardReadOutcome {
        let sourceApp = sourceAppOverride ?? frontmostAppProvider.frontmostApp
        let config = config
        return reader.readOutcome(
            expectedChangeCount: expectedChangeCount,
            sourceApp: sourceApp,
            shouldIgnore: { pasteboardTypes in
                PrivacyFilter.shouldIgnore(
                    pasteboardTypes: pasteboardTypes,
                    sourceApp: sourceApp,
                    config: config
                )
            },
            shouldIgnoreSourceBundleID: { bundleIdentifier in
                PrivacyFilter.isExcludedApp(
                    bundleIdentifier: bundleIdentifier,
                    config: config
                )
            }
        )
    }

    private func handleDefaultAccessBehavior(
        at currentChangeCount: Int,
        sourceAppOverride: ClipboardSourceApp?
    ) {
        let outcome = readCaptureCandidate(
            expectedChangeCount: currentChangeCount,
            sourceAppOverride: sourceAppOverride
        )
        switch outcome {
        case .changeCountMismatch:
            return
        case .noItems, .ignored:
            lastChangeCount = currentChangeCount
            return
        case .snapshot(let snapshot):
            lastChangeCount = currentChangeCount
            if snapshot.hasReadablePayload {
                accessState = .allowed
                submitCapture(snapshot)
                return
            }
            switch reader.accessBehavior {
            case .ask:
                accessState = .requiresApproval
            case .alwaysDeny:
                accessState = .denied
            default:
                break
            }
        }
    }

    private func captureIfAllowed(
        at currentChangeCount: Int,
        sourceAppOverride: ClipboardSourceApp?
    ) {
        let outcome = readCaptureCandidate(
            expectedChangeCount: currentChangeCount,
            sourceAppOverride: sourceAppOverride
        )
        switch outcome {
        case .changeCountMismatch:
            return
        case .noItems, .ignored:
            lastChangeCount = currentChangeCount
        case .snapshot(let snapshot):
            lastChangeCount = currentChangeCount
            guard snapshot.hasReadablePayload else {
                return
            }
            submitCapture(snapshot)
        }
    }

    private func submitCapture(_ snapshot: PasteboardSnapshot) {
        let captureID = UUID()
        let capturedAt = now()
        let generation = store.currentClearGeneration()
        let config = config
        let recordCapture = recordCapture
        let previousTask = lastCaptureTask
        let task = Task.detached(priority: .utility) { [weak self] in
            await previousTask?.value
            let outcome: Result<Bool, any Error>
            do {
                outcome = .success(try recordCapture(snapshot, config, capturedAt, generation))
            } catch {
                outcome = .failure(error)
            }
            await self?.finishCapture(id: captureID, outcome: outcome)
        }
        lastCaptureTask = task
        pendingCaptures[captureID] = task
    }

    private func finishCapture(id: UUID, outcome: Result<Bool, any Error>) {
        pendingCaptures.removeValue(forKey: id)
        if pendingCaptures.isEmpty {
            lastCaptureTask = nil
        }
        switch outcome {
        case .success(true):
            onItemsChanged?()
        case .success(false):
            break
        case .failure(let error):
            onRecordError?(error)
        }
    }
}

private extension PasteboardSnapshot {
    var hasReadablePayload: Bool {
        if let plainText, !plainText.isEmpty {
            return true
        }
        if let rtfData, !rtfData.isEmpty {
            return true
        }
        if let htmlData, !htmlData.isEmpty {
            return true
        }
        if let urlString, !urlString.isEmpty {
            return true
        }
        if let imageData, !imageData.isEmpty {
            return true
        }
        if !fileURLs.isEmpty {
            return true
        }
        return false
    }
}
