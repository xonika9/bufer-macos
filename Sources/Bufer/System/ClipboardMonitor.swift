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
    /// Grabs the pasteboard items once, validates `expectedChangeCount` before
    /// and after reading, and invokes `shouldIgnore` with the types of that exact
    /// item snapshot before any payload bytes are read.
    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool
    ) -> PasteboardReadOutcome
}

@MainActor
protocol FrontmostAppProviding: AnyObject {
    var frontmostApp: ClipboardSourceApp? { get }
}

@MainActor
final class SystemPasteboardReader: PasteboardReading {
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

        let snapshot = Self.extractSnapshot(from: items, sourceApp: sourceApp)
        guard pasteboard.changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        return .snapshot(snapshot)
    }

    private static func extractSnapshot(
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
                } else if types.contains(.tiff),
                          let data = item.data(forType: .tiff), !data.isEmpty {
                    imageData = data
                    imageIsPNG = false
                }
            }
            if types.contains(.fileURL),
               let value = item.string(forType: .fileURL),
               let url = URL(string: value) {
                fileURLs.append(url)
            }
        }

        return PasteboardSnapshot(
            plainText: plainText,
            rtfData: rtfData,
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
    private let recordCapture: @Sendable (PasteboardSnapshot, BuferConfig, UInt64) -> Void

    var config: BuferConfig
    var onItemsChanged: (() -> Void)?
    var onAccessStateChanged: ((PasteboardAccessState) -> Void)?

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

    init(
        reader: any PasteboardReading = SystemPasteboardReader(),
        frontmostAppProvider: any FrontmostAppProviding = SystemFrontmostAppProvider(),
        store: HistoryStore,
        config: BuferConfig = .default,
        recordCapture: (@Sendable (PasteboardSnapshot, BuferConfig, UInt64) -> Void)? = nil
    ) {
        self.reader = reader
        self.frontmostAppProvider = frontmostAppProvider
        self.store = store
        self.config = config
        self.recordCapture = recordCapture ?? { snapshot, config, generation in
            _ = try? store.record(
                snapshot: snapshot,
                config: config,
                expectedClearGeneration: generation
            )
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
        isRunning = true
    }

    /// Records a pasteboard change count written by `Bufer` itself so the next
    /// poll advances past it without reading payload data or creating entries.
    func suppressChangeCount(_ changeCount: Int) {
        suppressedChangeCounts.insert(changeCount)
        if suppressedChangeCounts.count > Self.maxSuppressedChangeCounts {
            let sorted = suppressedChangeCounts.sorted()
            for value in sorted.prefix(suppressedChangeCounts.count - Self.maxSuppressedChangeCounts) {
                suppressedChangeCounts.remove(value)
            }
        }
    }

    func pollOnce() {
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
            captureIfAllowed(at: currentChangeCount)
        case .ask:
            lastChangeCount = currentChangeCount
            accessState = .requiresApproval
        case .alwaysDeny:
            lastChangeCount = currentChangeCount
            accessState = .denied
        case .default:
            handleDefaultAccessBehavior(at: currentChangeCount)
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
            Task { @MainActor [weak self] in
                self?.pollOnce()
            }
        }
        timer.tolerance = Self.pollTolerance
        RunLoop.main.add(timer, forMode: .common)
        pollingTimer = timer
    }

    private func readCaptureCandidate(expectedChangeCount: Int) -> PasteboardReadOutcome {
        let sourceApp = frontmostAppProvider.frontmostApp
        let config = config
        return reader.readOutcome(
            expectedChangeCount: expectedChangeCount,
            sourceApp: sourceApp
        ) { pasteboardTypes in
            PrivacyFilter.shouldIgnore(
                pasteboardTypes: pasteboardTypes,
                sourceApp: sourceApp,
                config: config
            )
        }
    }

    private func handleDefaultAccessBehavior(at currentChangeCount: Int) {
        let outcome = readCaptureCandidate(expectedChangeCount: currentChangeCount)
        switch outcome {
        case .changeCountMismatch:
            // A newer copy landed mid-read; leave lastChangeCount alone so the
            // next poll inspects the latest pasteboard content cleanly.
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

    private func captureIfAllowed(at currentChangeCount: Int) {
        let outcome = readCaptureCandidate(expectedChangeCount: currentChangeCount)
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
        let generation = store.currentClearGeneration()
        let config = config
        let recordCapture = recordCapture
        let previousTask = lastCaptureTask
        let task = Task.detached(priority: .utility) { [weak self] in
            await previousTask?.value
            recordCapture(snapshot, config, generation)
            await self?.finishCapture(id: captureID)
        }
        lastCaptureTask = task
        pendingCaptures[captureID] = task
    }

    private func finishCapture(id: UUID) {
        pendingCaptures.removeValue(forKey: id)
        if pendingCaptures.isEmpty {
            lastCaptureTask = nil
        }
        onItemsChanged?()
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
