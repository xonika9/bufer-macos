import AppKit
import BuferCore
import Foundation
import Observation

@MainActor
protocol FileRevealing: AnyObject {
    func reveal(files: [URL])
}

@MainActor
final class SystemFileRevealer: FileRevealing {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    func reveal(files: [URL]) {
        guard !files.isEmpty else {
            return
        }
        workspace.activateFileViewerSelecting(files)
    }
}

enum HistoryActionKind: String, CaseIterable, Sendable, Hashable {
    case paste
    case pasteWithoutFormatting
    case copy
    case togglePin
    case openLink
    case revealInFinder
    case delete
    case clearHistory
}

struct HistoryActionItem: Identifiable, Equatable {
    let kind: HistoryActionKind
    let title: String
    let systemImage: String
    let shortcutKeys: [String]
    let isDestructive: Bool

    var id: String {
        kind.rawValue
    }

    var shortcutDisplay: String {
        shortcutKeys.joined(separator: " ")
    }
}

@Observable
@MainActor
final class HistoryViewModel {
    var searchQuery: String = "" {
        didSet {
            guard !suppressesFilterReload, searchQuery != oldValue else {
                return
            }
            reloadItems()
        }
    }

    var selectedFilter: ClipboardFilterType = .all {
        didSet {
            guard !suppressesFilterReload, selectedFilter != oldValue else {
                return
            }
            reloadItems()
        }
    }

    private(set) var sections: [HistorySection] = []
    var selectedItemID: UUID?
    var isActionsMenuOpen: Bool = false
    var selectedActionIndex: Int = 0
    var isClearConfirmationPresented: Bool = false

    var targetAppName: String?
    var isAccessibilityGranted: Bool
    private(set) var totalItemCount: Int = 0
    private(set) var searchFocusRequestID: Int = 0

    @ObservationIgnored let store: HistoryStore
    @ObservationIgnored var targetApplication: TargetApplication?

    @ObservationIgnored private let accessibilityChecker: any AccessibilityTrustChecking
    @ObservationIgnored private let pasteDispatcher: PasteDispatcher
    @ObservationIgnored private let urlOpener: any URLOpening
    @ObservationIgnored private let fileRevealer: any FileRevealing
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let configProvider: () -> BuferConfig

    @ObservationIgnored private var thumbnailCache: [UUID: NSImage] = [:]
    @ObservationIgnored private let fullImageCache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 8
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored private var fullImageCacheKeys: Set<UUID> = []
    @ObservationIgnored private var appIconCache: [String: NSImage] = [:]
    @ObservationIgnored private var suppressesFilterReload = false

    init(
        store: HistoryStore,
        accessibilityChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        pasteDispatcher: PasteDispatcher? = nil,
        urlOpener: any URLOpening = SystemURLOpener(),
        fileRevealer: any FileRevealing = SystemFileRevealer(),
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        configProvider: @escaping () -> BuferConfig = { .default }
    ) {
        self.store = store
        self.accessibilityChecker = accessibilityChecker
        self.pasteDispatcher = pasteDispatcher ?? PasteDispatcher(trustChecker: accessibilityChecker)
        self.urlOpener = urlOpener
        self.fileRevealer = fileRevealer
        self.now = now
        self.calendar = calendar
        self.configProvider = configProvider
        self.isAccessibilityGranted = accessibilityChecker.isTrusted
        self.targetAppName = nil
        self.targetApplication = nil
        reloadItems()
    }

    // MARK: - Derived state

    var flatItems: [ClipboardItem] {
        sections.flatMap(\.items)
    }

    var selectedItem: ClipboardItem? {
        guard let selectedItemID else {
            return nil
        }
        for section in sections {
            if let match = section.items.first(where: { $0.id == selectedItemID }) {
                return match
            }
        }
        return nil
    }

    var primaryActionTitle: String {
        guard isAccessibilityGranted else {
            return appLocalized("history.action.copy", fallback: "Copy")
        }
        if let name = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            let format = appLocalized("history.action.pasteTo", fallback: "Paste to %@")
            return String(format: format, name)
        }
        return appLocalized("actions.paste", fallback: "Paste")
    }

    var availableActions: [HistoryActionItem] {
        guard let item = selectedItem else {
            if totalItemCount > 0 {
                return [clearHistoryAction()]
            }
            return []
        }

        var actions: [HistoryActionItem] = [
            HistoryActionItem(
                kind: .paste,
                title: appLocalized("actions.paste", fallback: "Paste"),
                systemImage: "doc.on.clipboard",
                shortcutKeys: ["↵"],
                isDestructive: false
            )
        ]

        if supportsPlainTextPaste(item) {
            actions.append(
                HistoryActionItem(
                    kind: .pasteWithoutFormatting,
                    title: appLocalized("actions.pastePlainText", fallback: "Paste Without Formatting"),
                    systemImage: "doc.plaintext",
                    shortcutKeys: ["⇧", "↵"],
                    isDestructive: false
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .copy,
                title: appLocalized("actions.copy", fallback: "Copy"),
                systemImage: "doc.on.doc",
                shortcutKeys: ["⌘", "C"],
                isDestructive: false
            )
        )

        actions.append(
            HistoryActionItem(
                kind: .togglePin,
                title: item.isPinned
                    ? appLocalized("actions.unpin", fallback: "Unpin")
                    : appLocalized("actions.pin", fallback: "Pin"),
                systemImage: item.isPinned ? "pin.slash" : "pin",
                shortcutKeys: ["⇧", "⌘", "P"],
                isDestructive: false
            )
        )

        if item.type == .link {
            actions.append(
                HistoryActionItem(
                    kind: .openLink,
                    title: appLocalized("actions.openLink", fallback: "Open Link"),
                    systemImage: "arrow.up.right.square",
                    shortcutKeys: ["⌘", "O"],
                    isDestructive: false
                )
            )
        }

        if item.type == .file {
            actions.append(
                HistoryActionItem(
                    kind: .revealInFinder,
                    title: appLocalized("actions.showInFinder", fallback: "Show in Finder"),
                    systemImage: "folder",
                    shortcutKeys: ["⌘", "O"],
                    isDestructive: false
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .delete,
                title: appLocalized("actions.delete", fallback: "Delete Entry"),
                systemImage: "trash",
                shortcutKeys: ["⌃", "X"],
                isDestructive: true
            )
        )
        actions.append(clearHistoryAction())
        return actions
    }

    // MARK: - Loading and selection

    func reloadItems() {
        let allItems = store.items
        let validIDs = Set(allItems.map(\.id))
        thumbnailCache = thumbnailCache.filter { validIDs.contains($0.key) }
        for id in fullImageCacheKeys where !validIDs.contains(id) {
            fullImageCache.removeObject(forKey: id as NSUUID)
        }
        fullImageCacheKeys.formIntersection(validIDs)
        totalItemCount = allItems.count
        sections = HistoryQuery.sections(
            from: allItems,
            filter: selectedFilter,
            searchText: searchQuery,
            now: now(),
            calendar: calendar
        )

        let items = flatItems
        if let currentID = selectedItemID, items.contains(where: { $0.id == currentID }) {
            // Keep the current selection when it is still visible.
        } else if let first = items.first {
            selectedItemID = first.id
        } else {
            selectedItemID = nil
        }
        clampActionSelection()
    }

    func moveSelection(delta: Int) {
        let items = flatItems
        guard !items.isEmpty else {
            selectedItemID = nil
            return
        }
        guard let currentIndex = items.firstIndex(where: { $0.id == selectedItemID }) else {
            selectedItemID = (delta < 0 ? items.last : items.first)?.id
            return
        }
        let nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        selectedItemID = items[nextIndex].id
    }

    func selectItem(_ id: UUID) {
        guard sections.contains(where: { section in
            section.items.contains(where: { $0.id == id })
        }) else {
            return
        }
        selectedItemID = id
    }

    // MARK: - Presentation helpers

    func setTargetApplication(_ target: TargetApplication?) {
        targetApplication = target
        targetAppName = target?.localizedName
    }

    func refreshAccessibility() {
        isAccessibilityGranted = accessibilityChecker.isTrusted
    }

    func prepareForPresentation(target: TargetApplication?) {
        setTargetApplication(target)
        refreshAccessibility()
        isActionsMenuOpen = false
        isClearConfirmationPresented = false
        selectedActionIndex = 0
        suppressesFilterReload = true
        if selectedFilter != .all {
            selectedFilter = .all
        }
        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        suppressesFilterReload = false
        selectedItemID = nil
        reloadItems()
        requestSearchFocus()
    }

    func requestSearchFocus() {
        searchFocusRequestID &+= 1
    }

    func dismissOverlays() {
        isActionsMenuOpen = false
        isClearConfirmationPresented = false
        selectedActionIndex = 0
    }

    // MARK: - Caches

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        if let cached = thumbnailCache[item.id] {
            return cached
        }
        let data = store.readThumbnailData(for: item) ?? store.readImageData(for: item)
        guard let data, let image = NSImage(data: data) else {
            return nil
        }
        thumbnailCache[item.id] = image
        return image
    }

    func fullImage(for item: ClipboardItem) -> NSImage? {
        let key = item.id as NSUUID
        if let cached = fullImageCache.object(forKey: key) {
            return cached
        }
        guard let data = store.readImageData(for: item), let image = NSImage(data: data) else {
            return nil
        }
        fullImageCache.setObject(image, forKey: key, cost: Self.decodedByteCost(of: image))
        fullImageCacheKeys.insert(item.id)
        return image
    }

    func releaseFullImageCache() {
        fullImageCache.removeAllObjects()
        fullImageCacheKeys.removeAll()
    }

    private static func decodedByteCost(of image: NSImage) -> Int {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cgImage.width * cgImage.height * 4)
        }
        return max(1, Int(image.size.width * image.size.height * 4))
    }

    func fileIcon(for item: ClipboardItem) -> NSImage? {
        guard item.type == .file, let first = item.files.first else {
            return nil
        }
        return cachedFileIcon(forPath: first.path)
    }

    func fileIcon(forPath path: String) -> NSImage {
        cachedFileIcon(forPath: path) ?? NSWorkspace.shared.icon(forFile: path)
    }

    func appIcon(for sourceApp: ClipboardSourceApp?) -> NSImage? {
        guard let bundleIdentifier = sourceApp?.bundleIdentifier, !bundleIdentifier.isEmpty else {
            return nil
        }
        if let cached = appIconCache[bundleIdentifier] {
            return cached
        }
        let workspace = NSWorkspace.shared
        guard let appURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let icon = workspace.icon(forFile: appURL.path)
        appIconCache[bundleIdentifier] = icon
        return icon
    }

    func clearCaches() {
        thumbnailCache.removeAll()
        releaseFullImageCache()
        appIconCache.removeAll()
    }

    var cachedThumbnailCount: Int {
        thumbnailCache.count
    }

    var cachedImageCount: Int {
        fullImageCacheKeys.filter { fullImageCache.object(forKey: $0 as NSUUID) != nil }.count
    }

    var cachedAppIconCount: Int {
        appIconCache.count
    }

    private func cachedFileIcon(forPath path: String) -> NSImage? {
        let key = "file:\(path)"
        if let cached = appIconCache[key] {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        appIconCache[key] = icon
        return icon
    }

    // MARK: - Actions menu

    func toggleActionsMenu() {
        if isActionsMenuOpen {
            isActionsMenuOpen = false
            return
        }
        guard !availableActions.isEmpty else {
            isActionsMenuOpen = false
            selectedActionIndex = 0
            return
        }
        selectedActionIndex = 0
        isActionsMenuOpen = true
    }

    func moveActionSelection(delta: Int) {
        let count = availableActions.count
        guard isActionsMenuOpen, count > 0 else {
            return
        }
        selectedActionIndex = min(max(selectedActionIndex + delta, 0), count - 1)
    }

    @discardableResult
    func performSelectedMenuAction() async -> Bool {
        guard isActionsMenuOpen else {
            return false
        }
        let actions = availableActions
        guard actions.indices.contains(selectedActionIndex) else {
            isActionsMenuOpen = false
            return false
        }
        let kind = actions[selectedActionIndex].kind
        isActionsMenuOpen = false
        await performAction(kind)
        return true
    }

    func performAction(_ kind: HistoryActionKind) async {
        switch kind {
        case .paste:
            _ = await performPrimaryAction()
        case .pasteWithoutFormatting:
            _ = await performPasteWithoutFormatting()
        case .copy:
            _ = await performCopy()
        case .togglePin:
            performTogglePin()
        case .openLink:
            performOpenLink()
        case .revealInFinder:
            performRevealInFinder()
        case .delete:
            performDeleteSelected()
        case .clearHistory:
            requestClearHistory()
        }
    }

    // MARK: - Action execution

    @discardableResult
    func performPrimaryAction() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        return await pasteDispatcher.paste(item: item, target: targetApplication)
    }

    @discardableResult
    func performPasteWithoutFormatting() async -> PasteOutcome? {
        guard let item = selectedItem, supportsPlainTextPaste(item) else {
            return nil
        }
        isActionsMenuOpen = false
        return await pasteDispatcher.pastePlainText(item: item, target: targetApplication)
    }

    @discardableResult
    func performCopy() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        return await pasteDispatcher.copy(item: item, target: targetApplication)
    }

    @discardableResult
    func performTogglePin() -> Bool {
        guard let item = selectedItem else {
            return false
        }
        isActionsMenuOpen = false
        do {
            _ = try store.togglePin(id: item.id, config: configProvider(), now: now())
        } catch {
            return false
        }
        reloadItems()
        return true
    }

    func performOpenLink() {
        guard let item = selectedItem, item.type == .link else {
            return
        }
        guard let rawURL = item.urlString ?? item.plainText,
              let url = URL(string: rawURL) else {
            return
        }
        isActionsMenuOpen = false
        _ = urlOpener.open(url)
    }

    func performRevealInFinder() {
        guard let item = selectedItem, item.type == .file else {
            return
        }
        let urls = item.files.map { URL(fileURLWithPath: $0.path) }
        guard !urls.isEmpty else {
            return
        }
        isActionsMenuOpen = false
        fileRevealer.reveal(files: urls)
    }

    func performOpenOrReveal() {
        guard let item = selectedItem else {
            return
        }
        switch item.type {
        case .link:
            performOpenLink()
        case .file:
            performRevealInFinder()
        case .text, .image, .color:
            break
        }
    }

    func performDeleteSelected() {
        guard let item = selectedItem else {
            return
        }
        isActionsMenuOpen = false
        let oldIndex = flatItems.firstIndex(where: { $0.id == item.id }) ?? 0
        do {
            _ = try store.delete(id: item.id)
        } catch {
            return
        }
        clearCaches()
        selectedItemID = nil
        reloadItems()
        let remaining = flatItems
        if !remaining.isEmpty {
            let targetIndex = min(oldIndex, remaining.count - 1)
            selectedItemID = remaining[targetIndex].id
        }
        clampActionSelection()
    }

    func requestClearHistory() {
        isActionsMenuOpen = false
        isClearConfirmationPresented = true
    }

    @discardableResult
    func confirmClearHistory() -> Int {
        isClearConfirmationPresented = false
        let removed: Int
        do {
            removed = try store.clearUnpinned()
        } catch {
            return 0
        }
        clearCaches()
        selectedItemID = nil
        reloadItems()
        return removed
    }

    func cancelClearHistory() {
        isClearConfirmationPresented = false
    }

    @discardableResult
    func triggerItemAtOneBasedIndex(_ index: Int) async -> Bool {
        guard index >= 1, index <= 9 else {
            return false
        }
        let items = flatItems
        guard items.indices.contains(index - 1) else {
            return false
        }
        let item = items[index - 1]
        selectedItemID = item.id
        _ = await performPrimaryAction()
        return true
    }

    // MARK: - Helpers

    private func supportsPlainTextPaste(_ item: ClipboardItem) -> Bool {
        guard item.plainText?.isEmpty == false else {
            return false
        }
        switch item.type {
        case .text, .link, .color:
            return true
        case .image, .file:
            return false
        }
    }

    private func clearHistoryAction() -> HistoryActionItem {
        HistoryActionItem(
            kind: .clearHistory,
            title: appLocalized("actions.clearHistory", fallback: "Clear History"),
            systemImage: "trash.slash",
            shortcutKeys: [],
            isDestructive: true
        )
    }

    private func clampActionSelection() {
        let count = availableActions.count
        if count == 0 {
            selectedActionIndex = 0
        } else {
            selectedActionIndex = min(max(selectedActionIndex, 0), count - 1)
        }
    }
}
