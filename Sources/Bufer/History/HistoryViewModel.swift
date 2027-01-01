import AppKit
import BuferCore
import Foundation
import Observation

enum RecentDeleteWindow: String, CaseIterable, Identifiable, Sendable {
    case fiveMinutes
    case fifteenMinutes
    case oneHour
    case twentyFourHours

    var id: String { rawValue }

    var duration: TimeInterval {
        switch self {
        case .fiveMinutes:
            return 5 * 60
        case .fifteenMinutes:
            return 15 * 60
        case .oneHour:
            return 60 * 60
        case .twentyFourHours:
            return 24 * 60 * 60
        }
    }
}

enum HistoryActionGroup: Int, Sendable, Hashable {
    case primary
    case secondary
    case destructive
}

enum HistoryActionKind: String, CaseIterable, Sendable, Hashable {
    case paste
    case pasteWithoutFormatting
    case pasteAsPNG
    case pasteAndKeepOpen
    case copy
    case enableAutoPaste
    case share
    case copyColorHEX
    case copyColorRGB
    case copyColorHSL
    case copyColorOKLCH
    case copyTextFromImage
    case copyTextFromQRCode
    case saveImage
    case annotateInPreview
    case quickLook
    case editContent
    case rename
    case togglePin
    case openLink
    case composeEmail
    case revealInFinder
    case delete
    case deleteRecent
    case clearHistory
}

struct HistoryActionItem: Identifiable, Equatable {
    let kind: HistoryActionKind
    let title: String
    let systemImage: String
    let shortcutKeys: [String]
    let group: HistoryActionGroup
    let usesTargetAppIcon: Bool
    let searchKeywords: [String]

    init(
        kind: HistoryActionKind,
        title: String,
        systemImage: String,
        shortcutKeys: [String],
        group: HistoryActionGroup = .secondary,
        usesTargetAppIcon: Bool = false,
        searchKeywords: [String] = []
    ) {
        self.kind = kind
        self.title = title
        self.systemImage = systemImage
        self.shortcutKeys = shortcutKeys
        self.group = group
        self.usesTargetAppIcon = usesTargetAppIcon
        self.searchKeywords = searchKeywords
    }

    var id: String {
        kind.rawValue
    }

    var isDestructive: Bool {
        group == .destructive
    }
}

enum HistoryOverlay: Equatable {
    case actionsMenu
    case filterMenu
    case quickLook
    case rename
    case editContent
    case deleteRecent
    case clearConfirmation
}

struct RenameConfirmationRequest: Equatable {
    let itemID: UUID
    let draft: String
    let overlayToken: UInt64
}

struct EditContentConfirmationRequest: Equatable {
    let itemID: UUID
    let draft: String
    let overlayToken: UInt64
}

struct DeleteRecentConfirmationRequest: Equatable {
    let window: RecentDeleteWindow
    let overlayToken: UInt64
}

struct ClearHistoryConfirmationRequest: Equatable {
    let overlayToken: UInt64
}

struct SelectedMenuActionRequest: Equatable {
    let kind: HistoryActionKind
    let itemID: UUID?
    let overlayToken: UInt64
}

@Observable
@MainActor
final class HistoryViewModel {
    static let maxConcurrentLinkMetadataFetches = 6
    static let maxLinkMetadataPrefetchBatch = 8
    static let linkMetadataRetryCooldown: TimeInterval = 5 * 60

    static func sanitizeSingleLineQuery(_ raw: String) -> String {
        guard raw.contains(where: { $0.isNewline }) else {
            return raw
        }
        var result = ""
        result.reserveCapacity(raw.count)
        var previousWasNewline = false
        for character in raw {
            if character.isNewline {
                if !previousWasNewline {
                    result.append(" ")
                    previousWasNewline = true
                }
            } else {
                result.append(character)
                previousWasNewline = false
            }
        }
        return result
    }

    var searchQuery: String = "" {
        didSet {
            let sanitized = Self.sanitizeSingleLineQuery(searchQuery)
            if sanitized != searchQuery {
                searchQuery = sanitized
                return
            }
            guard !suppressesFilterReload, searchQuery != oldValue else {
                return
            }
            recomputeFilteredSections()
        }
    }

    var selectedFilter: ClipboardFilterType = .all {
        didSet {
            guard !suppressesFilterReload, selectedFilter != oldValue else {
                return
            }
            recomputeFilteredSections()
        }
    }

    private(set) var sections: [HistorySection] = []
    var selectedItemID: UUID? {
        didSet {
            if selectedItemID != oldValue {
                invalidateCachedActions()
                if mediaCache.cancelImagePreviewLoads(where: { $0 != selectedItemID }) {
                    imagePreviewRevision &+= 1
                }
            }
            if !suppressesSelectionLinkFetch, let item = selectedItem, item.type == .link {
                ensureLinkMetadata(for: item)
            }
        }
    }
    private(set) var selectionKeyboardScrollToken: Int = 0
    var activeOverlay: HistoryOverlay? = nil {
        didSet {
            if oldValue == .actionsMenu || activeOverlay == .actionsMenu {
                hasCommittedActionsMenuSelection = false
            }
            if oldValue == .actionsMenu && activeOverlay != .actionsMenu {
                actionSearchQuery = ""
                invalidateCachedActions()
                actionsMenuOverlaySession &+= 1
            }
            if oldValue == .rename && activeOverlay != .rename {
                renamingItemID = nil
                renameOverlaySession &+= 1
            }
            if oldValue == .editContent && activeOverlay != .editContent {
                editingItemID = nil
                editOverlaySession &+= 1
            }
            if oldValue == .deleteRecent && activeOverlay != .deleteRecent {
                deleteRecentCounts = [:]
                deleteRecentOverlaySession &+= 1
            }
            if oldValue == .clearConfirmation && activeOverlay != .clearConfirmation {
                clearHistoryOverlaySession &+= 1
            }
            if oldValue != nil && activeOverlay == nil && !suppressesOverlayFocusRestore {
                requestSearchFocus()
            }
        }
    }

    private func overlayFlag(_ overlay: HistoryOverlay) -> Bool {
        activeOverlay == overlay
    }
    private func setOverlayFlag(_ overlay: HistoryOverlay, _ isOn: Bool) {
        if isOn {
            activeOverlay = overlay
        } else if activeOverlay == overlay {
            activeOverlay = nil
        }
    }
    var isActionsMenuOpen: Bool {
        get { overlayFlag(.actionsMenu) }
        set { setOverlayFlag(.actionsMenu, newValue) }
    }
    var actionSearchQuery: String = "" {
        didSet {
            let sanitized = Self.sanitizeSingleLineQuery(actionSearchQuery)
            if sanitized != actionSearchQuery {
                actionSearchQuery = sanitized
                return
            }
            if actionSearchQuery != oldValue {
                invalidateFilteredActions()
                selectedActionIndex = 0
                clampActionSelection()
            }
        }
    }
    var selectedActionIndex: Int = 0
    private(set) var actionKeyboardScrollToken: Int = 0
    var isFilterMenuOpen: Bool {
        get { overlayFlag(.filterMenu) }
        set { setOverlayFlag(.filterMenu, newValue) }
    }
    var selectedFilterIndex: Int = 0
    var isClearConfirmationPresented: Bool {
        get { overlayFlag(.clearConfirmation) }
        set { setOverlayFlag(.clearConfirmation, newValue) }
    }
    var isDeleteRecentPresented: Bool {
        get { overlayFlag(.deleteRecent) }
        set { setOverlayFlag(.deleteRecent, newValue) }
    }
    var selectedDeleteRecentIndex: Int = 0
    private(set) var deleteRecentKeyboardScrollToken: Int = 0
    var isQuickLookPresented: Bool {
        get { overlayFlag(.quickLook) }
        set { setOverlayFlag(.quickLook, newValue) }
    }
    var isRenameOverlayPresented: Bool {
        get { overlayFlag(.rename) }
        set { setOverlayFlag(.rename, newValue) }
    }
    var renameDraft: String = "" {
        didSet {
            let sanitized = Self.sanitizeSingleLineQuery(renameDraft)
            if sanitized != renameDraft {
                renameDraft = sanitized
            }
        }
    }
    var isEditOverlayPresented: Bool {
        get { overlayFlag(.editContent) }
        set { setOverlayFlag(.editContent, newValue) }
    }
    var editDraft: String = ""
    private(set) var isSavePanelPresented: Bool = false
    var isSharePickerPresented: Bool = false
    private(set) var statusBannerMessage: String?

    var targetAppName: String? {
        targetApplication?.localizedName
    }
    var targetApplication: TargetApplication? {
        didSet {
            if targetApplication?.processIdentifier != oldValue?.processIdentifier
                || targetApplication?.bundleIdentifier != oldValue?.bundleIdentifier
                || targetApplication?.localizedName != oldValue?.localizedName {
                invalidateCachedActions()
            }
        }
    }
    var isAccessibilityGranted: Bool {
        didSet {
            if isAccessibilityGranted != oldValue {
                invalidateCachedActions()
            }
        }
    }
    private(set) var totalItemCount: Int = 0 {
        didSet {
            if totalItemCount != oldValue {
                invalidateCachedActions()
            }
        }
    }
    private(set) var searchFocusRequestID: Int = 0
    private(set) var deleteRecentCounts: [RecentDeleteWindow: Int] = [:]
    private var actionsCacheVersion: Int = 0
    /// Read by preview getters, so views refresh when a background decode finishes or must be requested again.
    private(set) var imagePreviewRevision: Int = 0

    @ObservationIgnored let store: HistoryStore
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored var onOpenSettings: (() -> Void)?
    @ObservationIgnored var onEnqueueHistoryAction: ((@escaping @MainActor () async -> Void) -> Void)?
    @ObservationIgnored var captureOverlayPresentationGuard: (() -> @MainActor () -> Bool)?
    @ObservationIgnored var itemSharer: any ItemSharing

    @ObservationIgnored private let accessibilityChecker: any AccessibilityTrustChecking
    @ObservationIgnored private let pasteDispatcher: PasteDispatcher
    @ObservationIgnored private let urlOpener: any URLOpening
    @ObservationIgnored private let fileRevealer: any FileRevealing
    @ObservationIgnored private let imageSaver: any ImageSaving
    @ObservationIgnored private let imageAnnotator: any ImageAnnotating
    @ObservationIgnored private let imageTextExtractor: any ImageTextExtracting
    @ObservationIgnored private let linkMetadataFetcher: (any LinkMetadataFetching)?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let configProvider: () -> BuferConfig
    @ObservationIgnored private let accessibilityAnnouncer: @MainActor (String) -> Void

    @ObservationIgnored private let mediaCache: HistoryMediaCache
    @ObservationIgnored private var hasInterruptedImagePreview = false
    @ObservationIgnored private var allItemsSnapshot: [ClipboardItem] = []
    @ObservationIgnored private(set) var flatItemIndexByID: [UUID: Int] = [:]
    @ObservationIgnored private var searchIndex = HistorySearchIndex()
    @ObservationIgnored private var attemptedLinkMetadataAt: [UUID: Date] = [:]
    @ObservationIgnored private var inFlightLinkMetadataTasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    private enum ImageExtractionMode: Hashable {
        case ocr
        case qr
    }

    private struct ImageExtractionCacheKey: Hashable {
        let contentHash: String
        let mode: ImageExtractionMode
    }

    private enum CachedImageExtractionResult: Equatable {
        case found(String)
        case empty
    }

    static let maxImageExtractionCacheEntries = 64

    @ObservationIgnored private var remainingLinkPrefetchBudget: Int = 0
    @ObservationIgnored private var activeImageExtractionTask: Task<Void, Never>?
    @ObservationIgnored private var activeImageExtractionToken: UUID?
    @ObservationIgnored private var imageExtractionGeneration: UInt64 = 0
    @ObservationIgnored private var imageExtractionCache: [ImageExtractionCacheKey: CachedImageExtractionResult] = [:]
    @ObservationIgnored private var imageExtractionCacheOrder: [ImageExtractionCacheKey] = []
    @ObservationIgnored private var activeScanningBannerMessage: String?
    @ObservationIgnored private var renamingItemID: UUID?
    @ObservationIgnored private var renameOverlaySession: UInt64 = 0
    @ObservationIgnored private var editOverlaySession: UInt64 = 0
    @ObservationIgnored private var deleteRecentOverlaySession: UInt64 = 0
    @ObservationIgnored private var clearHistoryOverlaySession: UInt64 = 0
    @ObservationIgnored private var actionsMenuOverlaySession: UInt64 = 0
    @ObservationIgnored private var hasCommittedActionsMenuSelection = false
    @ObservationIgnored private let mutationTracker = PendingMutationTracker()
    @ObservationIgnored private var isHistoryConfirmationInFlight = false
    @ObservationIgnored private var standaloneActionTask: Task<Void, Never>?
    @ObservationIgnored private var standaloneActionGeneration: UInt64 = 0
    private var editingItemID: UUID?
    private(set) var editingItemIsFormattedText = false
    @ObservationIgnored private var statusBannerTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStorageErrorBannerOnNextPresentation = false
    @ObservationIgnored private var suppressesFilterReload = false
    @ObservationIgnored private var suppressesSelectionLinkFetch = false
    @ObservationIgnored private var suppressesOverlayFocusRestore = false
    @ObservationIgnored private var cachedAvailableActions: [HistoryActionItem]?
    @ObservationIgnored private var cachedFilteredActions: [HistoryActionItem]?
    @ObservationIgnored private(set) var availableActionsBuildCount: Int = 0

    private(set) var flatItems: [ClipboardItem] = []

    init(
        store: HistoryStore,
        accessibilityChecker: any AccessibilityTrustChecking = SystemAccessibilityTrustChecker(),
        pasteDispatcher: PasteDispatcher? = nil,
        urlOpener: any URLOpening = SystemURLOpener(),
        fileRevealer: any FileRevealing = SystemFileRevealer(),
        imageSaver: any ImageSaving = SystemImageSaver(),
        imageAnnotator: any ImageAnnotating = SystemImageAnnotator(),
        itemSharer: any ItemSharing = NoopItemSharer(),
        imageTextExtractor: any ImageTextExtracting = VisionImageExtractor(),
        linkMetadataFetcher: (any LinkMetadataFetching)? = nil,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        configProvider: @escaping () -> BuferConfig = { .default },
        accessibilityAnnouncer: @escaping @MainActor (String) -> Void = HistoryViewModel.postAccessibilityAnnouncement
    ) {
        self.store = store
        self.mediaCache = HistoryMediaCache(store: store)
        self.accessibilityChecker = accessibilityChecker
        self.pasteDispatcher = pasteDispatcher ?? PasteDispatcher(trustChecker: accessibilityChecker)
        self.urlOpener = urlOpener
        self.fileRevealer = fileRevealer
        self.imageSaver = imageSaver
        self.imageAnnotator = imageAnnotator
        self.itemSharer = itemSharer
        self.imageTextExtractor = imageTextExtractor
        self.linkMetadataFetcher = linkMetadataFetcher
        self.now = now
        self.calendar = calendar
        self.configProvider = configProvider
        self.accessibilityAnnouncer = accessibilityAnnouncer
        self.isAccessibilityGranted = accessibilityChecker.isTrusted
        self.targetApplication = nil
        mediaCache.onImagePreviewLoaded = { [weak self] in
            self?.imagePreviewRevision &+= 1
        }
        reloadItems()
    }

    // MARK: - Derived state

    var currentDate: Date {
        now()
    }

    var selectedItem: ClipboardItem? {
        guard let selectedItemID,
              let index = flatItemIndexByID[selectedItemID],
              flatItems.indices.contains(index) else {
            return nil
        }
        return flatItems[index]
    }

    var editingItem: ClipboardItem? {
        if let editingItemID {
            return store.item(id: editingItemID)
        }
        return selectedItem
    }

    var hasAvailableActions: Bool {
        selectedItem != nil || totalItemCount > 0
    }

    var suppressesAutoDismiss: Bool {
        isClearConfirmationPresented
            || isDeleteRecentPresented
            || isRenameOverlayPresented
            || isEditOverlayPresented
            || isSavePanelPresented
            || isSharePickerPresented
    }

    var targetAppIcon: NSImage? {
        if let icon = targetApplication?.runningApplication?.icon {
            return icon
        }
        if let bundleID = targetApplication?.bundleIdentifier, !bundleID.isEmpty {
            return appIcon(for: ClipboardSourceApp(bundleIdentifier: bundleID, name: targetAppName ?? ""))
        }
        return nil
    }

    var actionsMenuHeaderTitle: String {
        guard let item = selectedItem else {
            return appLocalized("actions.menuTitle", fallback: "Actions")
        }
        return HistoryFormatting.entryTitle(for: item)
    }

    var canAutoPaste: Bool {
        isAccessibilityGranted && targetApplication != nil
    }

    var filteredActions: [HistoryActionItem] {
        _ = actionsCacheVersion
        if isActionsMenuOpen, let cached = cachedFilteredActions {
            return cached
        }
        let all = availableActions
        let trimmed = actionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let computed: [HistoryActionItem]
        if trimmed.isEmpty {
            computed = all
        } else {
            let terms = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            computed = all.filter { action in
                terms.allSatisfy { term in
                    action.title.localizedStandardContains(term)
                        || action.searchKeywords.contains { $0.localizedStandardContains(term) }
                }
            }
        }
        if isActionsMenuOpen {
            cachedFilteredActions = computed
        }
        return computed
    }

    var primaryActionTitle: String {
        guard canAutoPaste else {
            return appLocalized("history.action.copy", fallback: "Copy")
        }
        if let name = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            let format = appLocalized("history.action.pasteTo", fallback: "Paste to %@")
            return String(format: format, name)
        }
        return appLocalized("actions.paste", fallback: "Paste")
    }

    var primaryActionHelp: String {
        if !isAccessibilityGranted {
            return appLocalized(
                "history.action.copyHint",
                fallback: "Grant Accessibility in Settings so Return pastes directly."
            )
        }
        if targetApplication == nil {
            return appLocalized(
                "history.action.noTarget",
                fallback: "No active app to paste into"
            )
        }
        return primaryActionTitle
    }

    var availableActions: [HistoryActionItem] {
        _ = actionsCacheVersion
        if isActionsMenuOpen, let cached = cachedAvailableActions {
            return cached
        }
        let computed = buildAvailableActions()
        if isActionsMenuOpen {
            cachedAvailableActions = computed
        }
        return computed
    }

    private func invalidateCachedActions() {
        cachedAvailableActions = nil
        cachedFilteredActions = nil
        if isActionsMenuOpen {
            actionsCacheVersion &+= 1
        }
    }

    private func invalidateFilteredActions() {
        cachedFilteredActions = nil
        if isActionsMenuOpen {
            actionsCacheVersion &+= 1
        }
    }

    private func buildAvailableActions() -> [HistoryActionItem] {
        availableActionsBuildCount += 1
        guard let item = selectedItem else {
            return totalItemCount > 0 ? HistoryActionCatalog.historyWideActions() : []
        }
        return HistoryActionCatalog.actions(
            for: item,
            canAutoPaste: canAutoPaste,
            isAccessibilityGranted: isAccessibilityGranted,
            primaryActionTitle: primaryActionTitle,
            supportsPlainTextPaste: supportsPlainTextPaste(item),
            supportsContentEditing: supportsContentEditing(item)
        )
    }

    // MARK: - Loading and selection

    func reloadItems() {
        syncFromStore(prefetchLinks: true)
    }

    private func syncFromStore(prefetchLinks: Bool) {
        let allItems = store.items
        allItemsSnapshot = allItems
        let validIDs = Set(allItems.map(\.id))
        mediaCache.prune(
            keeping: allItems,
            validIDs: validIDs,
            activeTargetBundleID: targetApplication?.bundleIdentifier
        )
        searchIndex.prune(keeping: validIDs)
        if !imageExtractionCache.isEmpty {
            let validImageHashes = Set(allItems.lazy.filter { $0.type == .image }.map(\.contentHash))
            imageExtractionCache = imageExtractionCache.filter { validImageHashes.contains($0.key.contentHash) }
            imageExtractionCacheOrder.removeAll { !validImageHashes.contains($0.contentHash) }
        }
        attemptedLinkMetadataAt = attemptedLinkMetadataAt.filter { validIDs.contains($0.key) }
        for (id, entry) in inFlightLinkMetadataTasks where !validIDs.contains(id) {
            entry.task.cancel()
            inFlightLinkMetadataTasks.removeValue(forKey: id)
        }

        totalItemCount = allItems.count
        recomputeFilteredSections()
        switch activeOverlay {
        case .rename:
            let isEvicted = renamingItemID.map { !validIDs.contains($0) } ?? (selectedItem == nil)
            if isEvicted {
                activeOverlay = nil
                showEntryRemovedBanner()
            }
        case .editContent:
            let isEvicted = editingItemID.map { !validIDs.contains($0) } ?? (selectedItem == nil)
            if isEvicted {
                activeOverlay = nil
                showEntryRemovedBanner()
            }
        case .deleteRecent:
            snapshotDeleteRecentCounts(from: allItems)
            clampDeleteRecentSelection()
        case .quickLook, .actionsMenu, .filterMenu, .clearConfirmation, nil:
            break
        }
        if prefetchLinks {
            prefetchLinkMetadata(for: flatItems)
        }
    }

    private func recomputeFilteredSections() {
        sections = HistoryQuery.sections(
            from: allItemsSnapshot,
            filter: selectedFilter,
            searchText: searchQuery,
            now: now(),
            calendar: calendar,
            index: &searchIndex
        )

        var flattened: [ClipboardItem] = []
        flattened.reserveCapacity(allItemsSnapshot.count)
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(allItemsSnapshot.count)
        for section in sections {
            for item in section.items {
                indexByID[item.id] = flattened.count
                flattened.append(item)
            }
        }
        flatItems = flattened
        flatItemIndexByID = indexByID

        if selectedItemID.flatMap({ flatItemIndexByID[$0] }) == nil {
            let hadSelection = selectedItemID != nil
            suppressesSelectionLinkFetch = true
            selectedItemID = flattened.first?.id
            suppressesSelectionLinkFetch = false
            if hadSelection {
                selectionKeyboardScrollToken &+= 1
            }
        }
        invalidateCachedActions()
        switch activeOverlay {
        case .quickLook:
            if selectedItem == nil {
                activeOverlay = nil
            }
        case .actionsMenu:
            if !hasAvailableActions {
                activeOverlay = nil
            }
        case .rename, .editContent, .filterMenu, .deleteRecent, .clearConfirmation, nil:
            break
        }
        clampActionSelection()
    }

    func moveSelection(delta: Int) {
        guard !flatItems.isEmpty else {
            selectedItemID = nil
            return
        }
        guard let selectedItemID, let currentIndex = flatItemIndexByID[selectedItemID] else {
            self.selectedItemID = (delta < 0 ? flatItems.last : flatItems.first)?.id
            selectionKeyboardScrollToken &+= 1
            return
        }
        let nextIndex = min(max(currentIndex + delta, 0), flatItems.count - 1)
        self.selectedItemID = flatItems[nextIndex].id
        selectionKeyboardScrollToken &+= 1
    }

    func selectFirstItem() {
        guard let firstID = flatItems.first?.id else {
            selectedItemID = nil
            return
        }
        selectedItemID = firstID
        selectionKeyboardScrollToken &+= 1
    }

    func selectLastItem() {
        guard let lastID = flatItems.last?.id else {
            selectedItemID = nil
            return
        }
        selectedItemID = lastID
        selectionKeyboardScrollToken &+= 1
    }

    func selectItem(_ id: UUID) {
        guard flatItemIndexByID[id] != nil else {
            return
        }
        selectedItemID = id
    }

    // MARK: - Presentation helpers

    func setTargetApplication(_ target: TargetApplication?) {
        targetApplication = target
    }

    func refreshAccessibility() {
        isAccessibilityGranted = accessibilityChecker.isTrusted
    }

    func prepareForPresentation(target: TargetApplication?) {
        cancelPendingImageExtraction()
        setTargetApplication(target)
        refreshAccessibility()
        dismissOverlays()
        clearStatusBanner()
        if pendingStorageErrorBannerOnNextPresentation {
            pendingStorageErrorBannerOnNextPresentation = false
            showStorageErrorBanner()
        }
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
        selectionKeyboardScrollToken &+= 1
        requestSearchFocus()
    }

    func cancelPendingImageExtraction() {
        imageExtractionGeneration &+= 1
        activeImageExtractionTask?.cancel()
        activeImageExtractionTask = nil
        activeImageExtractionToken = nil
        clearScanningBannerIfActive()
    }

    func cancelBackgroundWork() {
        cancelAllLinkMetadataTasks()
        mediaCache.cancelImagePreviewLoads { _ in true }
        cancelPendingImageExtraction()
        clearStatusBanner()
    }

    var hasPendingMutations: Bool {
        !mutationTracker.isIdle
    }

    func waitForPendingMutations() async {
        await mutationTracker.waitUntilIdle()
    }

    var hasPendingUIActions: Bool {
        standaloneActionTask != nil
    }

    func waitForPendingUIActions() async {
        while let task = standaloneActionTask {
            await task.value
        }
    }

    private func enqueueUIAction(_ operation: @escaping @MainActor () async -> Void) {
        if let onEnqueueHistoryAction {
            onEnqueueHistoryAction(operation)
            return
        }
        let previous = standaloneActionTask
        standaloneActionGeneration &+= 1
        let generation = standaloneActionGeneration
        standaloneActionTask = Task { @MainActor [weak self] in
            await previous?.value
            await operation()
            guard let self, self.standaloneActionGeneration == generation else {
                return
            }
            self.standaloneActionTask = nil
        }
    }

    func requestSearchFocus() {
        searchFocusRequestID &+= 1
    }

    func dismissOverlays() {
        suppressesOverlayFocusRestore = true
        activeOverlay = nil
        suppressesOverlayFocusRestore = false
        actionSearchQuery = ""
        selectedActionIndex = 0
    }

    func openSettings() {
        cancelPendingImageExtraction()
        dismissOverlays()
        onOpenSettings?()
    }

    // MARK: - Filter menu (⌘P)

    func toggleFilterMenu() {
        if activeOverlay == .filterMenu {
            activeOverlay = nil
            return
        }
        selectedFilterIndex = ClipboardFilterType.allCases.firstIndex(of: selectedFilter) ?? 0
        activeOverlay = .filterMenu
    }

    func moveFilterSelection(delta: Int) {
        let count = ClipboardFilterType.allCases.count
        guard activeOverlay == .filterMenu, count > 0 else {
            return
        }
        selectedFilterIndex = min(max(selectedFilterIndex + delta, 0), count - 1)
    }

    func confirmFilterSelection() {
        let filters = ClipboardFilterType.allCases
        guard filters.indices.contains(selectedFilterIndex) else {
            activeOverlay = nil
            return
        }
        selectedFilter = filters[selectedFilterIndex]
        activeOverlay = nil
    }

    func selectFilter(_ filter: ClipboardFilterType) {
        selectedFilter = filter
        activeOverlay = nil
    }

    func resetSearchAndFilter() {
        let needsReload = !searchQuery.isEmpty || selectedFilter != .all
        suppressesFilterReload = true
        if !searchQuery.isEmpty {
            searchQuery = ""
        }
        if selectedFilter != .all {
            selectedFilter = .all
        }
        suppressesFilterReload = false
        if needsReload {
            recomputeFilteredSections()
        }
        requestSearchFocus()
    }

    // MARK: - Link metadata fetching & caches

    func handleFetchLinkPreviewsSettingChanged(_ enabled: Bool) {
        if enabled {
            attemptedLinkMetadataAt.removeAll()
            prefetchLinkMetadata(for: flatItems)
        } else {
            cancelAllLinkMetadataTasks()
        }
    }

    private func cancelAllLinkMetadataTasks() {
        remainingLinkPrefetchBudget = 0
        for entry in inFlightLinkMetadataTasks.values {
            entry.task.cancel()
        }
        inFlightLinkMetadataTasks.removeAll()
    }

    private func finishLinkMetadataTask(id: UUID, token: UUID) {
        guard inFlightLinkMetadataTasks[id]?.token == token else {
            return
        }
        inFlightLinkMetadataTasks.removeValue(forKey: id)
    }

    func flushPendingLinkMetadataFetches() async {
        while !inFlightLinkMetadataTasks.isEmpty {
            let tasks = inFlightLinkMetadataTasks.values.map(\.task)
            for task in tasks {
                await task.value
            }
        }
    }

    private func needsLinkMetadataFetch(for item: ClipboardItem) -> Bool {
        guard item.type == .link else {
            return false
        }
        guard let metadata = item.linkMetadata else {
            return true
        }
        return metadata.needsRefresh
    }

    @discardableResult
    func ensureLinkMetadata(for item: ClipboardItem) -> Bool {
        guard configProvider().fetchLinkPreviews,
              let fetcher = linkMetadataFetcher,
              needsLinkMetadataFetch(for: item),
              let urlString = item.urlString,
              !urlString.isEmpty,
              inFlightLinkMetadataTasks[item.id] == nil,
              inFlightLinkMetadataTasks.count < Self.maxConcurrentLinkMetadataFetches else {
            return false
        }

        let attemptDate = now()
        if let lastAttempt = attemptedLinkMetadataAt[item.id] {
            let elapsed = attemptDate.timeIntervalSince(lastAttempt)
            if elapsed >= 0 && elapsed < Self.linkMetadataRetryCooldown {
                return false
            }
        }
        // `attemptedLinkMetadataAt` does not survive a relaunch; the stored fetch date does.
        if let metadata = item.linkMetadata, metadata.isAwaitingPartialRetry {
            let elapsed = attemptDate.timeIntervalSince(metadata.fetchedAt)
            if elapsed >= 0 && elapsed < Self.linkMetadataRetryCooldown {
                return false
            }
        }

        attemptedLinkMetadataAt[item.id] = attemptDate
        let itemID = item.id
        let wasAwaitingPartialRetry = item.linkMetadata?.isAwaitingPartialRetry == true
        let taskToken = UUID()
        let store = self.store
        let task = Task.detached(priority: .utility) { [weak self] in
            let fetched = await fetcher.fetchMetadata(for: urlString)
            guard !Task.isCancelled else {
                await self?.finishLinkMetadataTask(id: itemID, token: taskToken)
                return
            }
            var updatedItem: ClipboardItem?
            let metadata: LinkMetadataResult? = if let fetched,
                !fetched.isEmpty || fetched.hasTransientAssetFailure {
                fetched
            } else if wasAwaitingPartialRetry {
                LinkMetadataResult(
                    pageTitle: nil,
                    previewImageData: nil,
                    faviconData: nil,
                    hasTransientAssetFailure: true
                )
            } else {
                nil
            }
            if let metadata {
                let fetchedAt = await MainActor.run { self?.now() ?? Date() }
                guard !Task.isCancelled else {
                    await self?.finishLinkMetadataTask(id: itemID, token: taskToken)
                    return
                }
                updatedItem = try? store.updateLinkMetadata(
                    id: itemID,
                    expectedURLString: urlString,
                    pageTitle: metadata.pageTitle,
                    previewImageData: metadata.previewImageData,
                    faviconData: metadata.faviconData,
                    hasTransientAssetFailure: metadata.hasTransientAssetFailure,
                    fetchedAt: fetchedAt
                )
            }
            await MainActor.run {
                guard let self else { return }
                self.finishLinkMetadataTask(id: itemID, token: taskToken)
                if updatedItem != nil {
                    self.mediaCache.invalidateLinkMetadata(for: itemID)
                    self.syncFromStore(prefetchLinks: false)
                }
                self.drainPendingLinkMetadataPrefetch()
            }
        }
        inFlightLinkMetadataTasks[itemID] = (token: taskToken, task: task)
        return true
    }

    private func prefetchLinkMetadata(for items: [ClipboardItem]) {
        guard configProvider().fetchLinkPreviews, linkMetadataFetcher != nil else {
            remainingLinkPrefetchBudget = 0
            return
        }
        remainingLinkPrefetchBudget = Self.maxLinkMetadataPrefetchBatch
        drainPendingLinkMetadataPrefetch(from: items)
    }

    private func drainPendingLinkMetadataPrefetch(from items: [ClipboardItem]? = nil) {
        guard remainingLinkPrefetchBudget > 0,
              configProvider().fetchLinkPreviews,
              linkMetadataFetcher != nil else {
            remainingLinkPrefetchBudget = 0
            return
        }
        let candidates = items ?? flatItems
        for item in candidates where needsLinkMetadataFetch(for: item) {
            if inFlightLinkMetadataTasks.count >= Self.maxConcurrentLinkMetadataFetches {
                return
            }
            if ensureLinkMetadata(for: item) {
                remainingLinkPrefetchBudget -= 1
                if remainingLinkPrefetchBudget <= 0 {
                    return
                }
            }
        }
        remainingLinkPrefetchBudget = 0
    }

    func linkPreviewImage(for item: ClipboardItem) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.linkPreviewImage(for: item)
    }

    func linkPreviewImageTask(for id: UUID) -> Task<Void, Never>? {
        mediaCache.linkPreviewImageTask(for: id)
    }

    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.linkFavicon(for: item)
    }

    func linkFaviconTask(for id: UUID) -> Task<Void, Never>? {
        mediaCache.linkFaviconTask(for: id)
    }

    // MARK: - Caches

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.thumbnailImage(for: item)
    }

    func thumbnailTask(for id: UUID) -> Task<Void, Never>? {
        mediaCache.thumbnailTask(for: id)
    }

    func imagePreview(for item: ClipboardItem) -> EntryImagePreview? {
        _ = imagePreviewRevision
        return mediaCache.imagePreview(for: item)
    }

    func isLoadingImagePreview(for item: ClipboardItem) -> Bool {
        _ = imagePreviewRevision
        return mediaCache.isLoadingImagePreview(for: item.id)
    }

    func imagePreviewTask(for id: UUID) -> Task<Void, Never>? {
        mediaCache.imagePreviewTask(for: id)
    }

    /// Hiding the panel cancels a running decode without refreshing the hidden view, so the view
    /// has to ask for it again once the panel is back on screen.
    func resumeInterruptedImagePreview() {
        guard hasInterruptedImagePreview else {
            return
        }
        hasInterruptedImagePreview = false
        imagePreviewRevision &+= 1
    }

    func filePreviewImage(for item: ClipboardItem) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.filePreviewImage(for: item)
    }

    func isLoadingFileImagePreview(for item: ClipboardItem) -> Bool {
        _ = imagePreviewRevision
        return mediaCache.isLoadingFileImagePreview(for: item.id)
    }

    func fileImagePreviewTask(for id: UUID) -> Task<Void, Never>? {
        mediaCache.fileImagePreviewTask(for: id)
    }

    func releaseFullImageCache() {
        if mediaCache.releaseLargeImages() {
            hasInterruptedImagePreview = true
        }
        searchIndex.removeAll()
    }

    func fileIcon(for item: ClipboardItem) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.fileIcon(for: item)
    }

    func fileIcon(forPath path: String) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.fileIcon(forPath: path)
    }

    func fileIconTask(forPath path: String) -> Task<Void, Never>? {
        mediaCache.fileIconTask(forPath: path)
    }

    func appIcon(for sourceApp: ClipboardSourceApp?) -> NSImage? {
        _ = imagePreviewRevision
        return mediaCache.appIcon(for: sourceApp)
    }

    func appIconTask(for bundleIdentifier: String) -> Task<Void, Never>? {
        mediaCache.appIconTask(for: bundleIdentifier)
    }

    func clearCaches() {
        if mediaCache.clearAll() {
            imagePreviewRevision &+= 1
        }
        searchIndex.removeAll()
        imageExtractionCache.removeAll()
        imageExtractionCacheOrder.removeAll()
    }

    func fileTextPreview(for item: ClipboardItem) -> String? {
        _ = imagePreviewRevision
        return mediaCache.fileTextPreview(for: item)
    }

    func isLoadingFileTextPreview(for item: ClipboardItem) -> Bool {
        _ = imagePreviewRevision
        return mediaCache.isLoadingFileTextPreview(for: item.id)
    }

    func fileTextPreviewTask(for id: UUID) -> Task<Void, Never>? {
        mediaCache.fileTextPreviewTask(for: id)
    }

    var cachedThumbnailCount: Int {
        mediaCache.cachedThumbnailCount
    }

    var cachedImageCount: Int {
        mediaCache.cachedImageCount
    }

    var mediaCachePruneCount: Int {
        mediaCache.pruneCount
    }

    // MARK: - Actions menu

    func toggleActionsMenu() {
        if isActionsMenuOpen {
            isActionsMenuOpen = false
            return
        }
        guard hasAvailableActions else {
            if isFilterMenuOpen {
                isFilterMenuOpen = false
            }
            selectedActionIndex = 0
            return
        }
        actionSearchQuery = ""
        selectedActionIndex = 0
        actionsMenuOverlaySession &+= 1
        activeOverlay = .actionsMenu
    }

    func closeActionsMenu(restoreSearchFocus: Bool = true) {
        let previousSuppress = suppressesOverlayFocusRestore
        if !restoreSearchFocus {
            suppressesOverlayFocusRestore = true
        }
        isActionsMenuOpen = false
        suppressesOverlayFocusRestore = previousSuppress
        actionSearchQuery = ""
    }

    private func dismissActionsMenuIfMatching(token: UInt64?) {
        if let token {
            guard isActionsMenuOpen, actionsMenuOverlaySession == token else {
                return
            }
        }
        closeActionsMenu()
    }

    func moveActionSelection(delta: Int) {
        let count = filteredActions.count
        guard isActionsMenuOpen, count > 0 else {
            return
        }
        selectedActionIndex = min(max(selectedActionIndex + delta, 0), count - 1)
        actionKeyboardScrollToken &+= 1
    }

    func makeSelectedMenuActionRequest() -> SelectedMenuActionRequest? {
        guard isActionsMenuOpen, !hasCommittedActionsMenuSelection else {
            return nil
        }
        let actions = filteredActions
        guard actions.indices.contains(selectedActionIndex) else {
            closeActionsMenu()
            return nil
        }
        hasCommittedActionsMenuSelection = true
        return SelectedMenuActionRequest(
            kind: actions[selectedActionIndex].kind,
            itemID: selectedItem?.id,
            overlayToken: actionsMenuOverlaySession
        )
    }

    func makeMenuActionRequest(for kind: HistoryActionKind) -> SelectedMenuActionRequest? {
        guard isActionsMenuOpen, !hasCommittedActionsMenuSelection else {
            return nil
        }
        guard filteredActions.contains(where: { $0.kind == kind }) else {
            return nil
        }
        hasCommittedActionsMenuSelection = true
        return SelectedMenuActionRequest(
            kind: kind,
            itemID: selectedItem?.id,
            overlayToken: actionsMenuOverlaySession
        )
    }

    @discardableResult
    func submitActionsMenuAction(_ kind: HistoryActionKind) -> Bool {
        guard let request = makeMenuActionRequest(for: kind) else {
            return false
        }
        let canPresentOverlay = captureOverlayPresentationGuard?() ?? { true }
        enqueueUIAction { [weak self] in
            guard let self else { return }
            _ = await self.performSelectedMenuAction(
                request,
                canPresentOverlay: canPresentOverlay()
            )
        }
        return true
    }

    @discardableResult
    func performSelectedMenuAction() async -> Bool {
        guard let request = makeSelectedMenuActionRequest() else {
            return false
        }
        return await performSelectedMenuAction(request)
    }

    @discardableResult
    func performSelectedMenuAction(
        _ request: SelectedMenuActionRequest,
        canPresentOverlay: Bool = true
    ) async -> Bool {
        switch request.kind {
        case .quickLook, .editContent, .rename, .deleteRecent, .clearHistory:
            let canReplaceCurrentOverlay = activeOverlay == nil
                || (activeOverlay == .actionsMenu && actionsMenuOverlaySession == request.overlayToken)
            guard canPresentOverlay, canReplaceCurrentOverlay else {
                return false
            }
            await performAction(
                request.kind,
                itemID: request.itemID,
                actionsMenuToken: request.overlayToken
            )
            dismissActionsMenuIfMatching(token: request.overlayToken)
            return true
        default:
            dismissActionsMenuIfMatching(token: request.overlayToken)
            await performAction(
                request.kind,
                itemID: request.itemID,
                actionsMenuToken: request.overlayToken
            )
            return true
        }
    }

    func performAction(_ kind: HistoryActionKind) async {
        await performAction(kind, itemID: selectedItem?.id)
    }

    func performAction(
        _ kind: HistoryActionKind,
        itemID: UUID?,
        actionsMenuToken: UInt64? = nil
    ) async {
        switch kind {
        case .paste:
            if let itemID {
                _ = await performPrimaryAction(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .pasteWithoutFormatting:
            if let itemID {
                _ = await performPasteWithoutFormatting(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .pasteAsPNG:
            if let itemID {
                _ = await performPasteAsPNG(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .pasteAndKeepOpen:
            if let itemID {
                _ = await performPasteAndKeepOpen(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copy:
            if let itemID {
                _ = await performCopy(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .enableAutoPaste:
            performEnableAutoPaste(actionsMenuToken: actionsMenuToken)
        case .share:
            if let itemID {
                _ = performShare(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copyColorHEX:
            if let itemID {
                _ = await performCopyColorFormat(.hex, itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copyColorRGB:
            if let itemID {
                _ = await performCopyColorFormat(.rgb, itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copyColorHSL:
            if let itemID {
                _ = await performCopyColorFormat(.hsl, itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copyColorOKLCH:
            if let itemID {
                _ = await performCopyColorFormat(.oklch, itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copyTextFromImage:
            if let itemID {
                startCopyTextFromImageTask(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .copyTextFromQRCode:
            if let itemID {
                startCopyTextFromQRCodeTask(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .saveImage:
            if let itemID {
                _ = performSaveImage(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .annotateInPreview:
            if let itemID {
                _ = performAnnotateInPreview(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .quickLook:
            if let itemID {
                openQuickLook(itemID: itemID)
            }
        case .editContent:
            if let itemID {
                beginEditContent(itemID: itemID)
            }
        case .rename:
            if let itemID {
                beginRename(itemID: itemID)
            }
        case .togglePin:
            if let itemID {
                _ = await performTogglePin(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .openLink:
            if let itemID {
                performOpenLink(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .composeEmail:
            if let itemID {
                performComposeEmail(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .revealInFinder:
            if let itemID {
                performRevealInFinder(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .delete:
            if let itemID {
                await performDelete(itemID: itemID, actionsMenuToken: actionsMenuToken)
            }
        case .deleteRecent:
            requestDeleteRecent()
        case .clearHistory:
            requestClearHistory()
        }
    }

    // MARK: - Action execution

    private func promoteItemAfterClipboardWrite(
        id: UUID,
        scrollToSelection: Bool,
        hidesPanel: Bool
    ) async -> Bool {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        let promoted: ClipboardItem?
        do {
            promoted = try await store.markCopiedAsync(id: id, now: now())
        } catch {
            if hidesPanel {
                pendingStorageErrorBannerOnNextPresentation = true
            }
            showStorageErrorBanner()
            return true
        }
        guard promoted != nil else {
            return false
        }
        syncFromStore(prefetchLinks: false)
        if scrollToSelection {
            selectionKeyboardScrollToken &+= 1
        }
        return false
    }

    private struct ClipboardWriteResult {
        let outcome: PasteOutcome
        let showedStorageError: Bool
    }

    private func item(for itemID: UUID) -> ClipboardItem? {
        store.item(id: itemID)
    }

    /// Runs a clipboard write for `item`; a successful write promotes the entry before any banner is shown.
    private func performClipboardWrite(
        of item: ClipboardItem,
        checksMissingFiles: Bool = false,
        scrollToSelection: Bool = false,
        hidesPanel: Bool = true,
        actionsMenuToken: UInt64? = nil,
        using write: @MainActor (
            ClipboardItem,
            TargetApplication?,
            (@MainActor () -> Void)?
        ) async -> PasteOutcome
    ) async -> ClipboardWriteResult {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        if checksMissingFiles, hasMissingFilePayload(for: item) {
            showMissingFileBanner()
            return ClipboardWriteResult(outcome: .failed, showedStorageError: false)
        }
        var didWriteToPasteboard = false
        let outcome = await write(item, targetApplication) { didWriteToPasteboard = true }
        var showedStorageError = false
        if didWriteToPasteboard {
            showedStorageError = await promoteItemAfterClipboardWrite(
                id: item.id,
                scrollToSelection: scrollToSelection,
                hidesPanel: hidesPanel
            )
        }
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return ClipboardWriteResult(outcome: outcome, showedStorageError: showedStorageError)
    }

    @discardableResult
    func submitPrimaryAction() -> Bool {
        guard let itemID = selectedItem?.id else {
            return false
        }
        return submitPrimaryAction(for: itemID)
    }

    @discardableResult
    func submitPrimaryAction(for itemID: UUID) -> Bool {
        guard flatItemIndexByID[itemID] != nil else {
            return false
        }
        selectItem(itemID)
        enqueueUIAction { [weak self] in
            guard let self else { return }
            _ = await self.performPrimaryAction(itemID: itemID)
        }
        return true
    }

    @discardableResult
    func performPrimaryAction() async -> PasteOutcome? {
        guard let itemID = selectedItem?.id else {
            return nil
        }
        return await performPrimaryAction(itemID: itemID)
    }

    @discardableResult
    func performPrimaryAction(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) async -> PasteOutcome? {
        guard let item = item(for: itemID) else {
            return nil
        }
        return await performClipboardWrite(
            of: item,
            checksMissingFiles: true,
            actionsMenuToken: actionsMenuToken,
            using: pasteDispatcher.paste(item:target:onDidWriteToPasteboard:)
        ).outcome
    }

    @discardableResult
    func performPasteAndKeepOpen() async -> PasteOutcome? {
        guard let itemID = selectedItem?.id else {
            return nil
        }
        return await performPasteAndKeepOpen(itemID: itemID)
    }

    @discardableResult
    func performPasteAndKeepOpen(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) async -> PasteOutcome? {
        guard let item = item(for: itemID) else {
            return nil
        }
        let result = await performClipboardWrite(
            of: item,
            checksMissingFiles: true,
            scrollToSelection: true,
            hidesPanel: false,
            actionsMenuToken: actionsMenuToken,
            using: pasteDispatcher.pasteAndKeepOpen(item:target:onDidWriteToPasteboard:)
        )
        if !result.showedStorageError {
            switch result.outcome {
            case .copiedOnly:
                showStatusBanner(appLocalized("history.action.copyDone", fallback: "Copied"))
            case .cancelled:
                showStatusBanner(appLocalized("status.paste.copiedManual", fallback: "Copied — paste with ⌘V"))
            case .pasted, .failed:
                break
            }
        }
        return result.outcome
    }

    @discardableResult
    func performShare() -> Bool {
        guard let itemID = selectedItem?.id else {
            return false
        }
        return performShare(itemID: itemID)
    }

    @discardableResult
    func performShare(itemID: UUID, actionsMenuToken: UInt64? = nil) -> Bool {
        guard let item = item(for: itemID) else {
            return false
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        if hasMissingFilePayload(for: item) {
            showMissingFileBanner()
            return false
        }
        let shareables = shareableItems(for: item)
        guard !shareables.isEmpty, itemSharer.share(items: shareables) else {
            showStatusBanner(appLocalized("status.share.failed", fallback: "Couldn't share item"))
            return false
        }
        return true
    }

    func shareableItems(for item: ClipboardItem) -> [Any] {
        switch item.type {
        case .image:
            if let data = store.readImageData(for: item), let image = NSImage(data: data) {
                return [image]
            }
            return []
        case .file:
            return existingFileURLs(for: item)
        case .link:
            if let raw = item.urlString ?? item.plainText, let url = URL(string: raw) {
                return [url]
            }
            return item.plainText.map { [$0] } ?? []
        case .email:
            return [item.plainText ?? item.title]
        case .text, .color:
            if let text = item.plainText ?? item.color?.rawValue, !text.isEmpty {
                return [text]
            }
            return item.title.isEmpty ? [] : [item.title]
        }
    }

    @discardableResult
    func performAnnotateInPreview() -> Bool {
        guard let itemID = selectedItem?.id else {
            return false
        }
        return performAnnotateInPreview(itemID: itemID)
    }

    @discardableResult
    func performAnnotateInPreview(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) -> Bool {
        guard let item = item(for: itemID), item.type == .image else {
            return false
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        guard let data = store.readImageData(for: item),
              imageAnnotator.openInPreview(data, suggestedName: suggestedImageBaseName(for: item)) else {
            showStatusBanner(appLocalized("status.annotate.failed", fallback: "Couldn't open image in Preview"))
            return false
        }
        return true
    }

    @discardableResult
    func performPasteWithoutFormatting() async -> PasteOutcome? {
        guard let itemID = selectedItem?.id else {
            return nil
        }
        return await performPasteWithoutFormatting(itemID: itemID)
    }

    @discardableResult
    func performPasteWithoutFormatting(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) async -> PasteOutcome? {
        guard let item = item(for: itemID), supportsPlainTextPaste(item) else {
            return nil
        }
        return await performClipboardWrite(
            of: item,
            checksMissingFiles: true,
            actionsMenuToken: actionsMenuToken,
            using: pasteDispatcher.pastePlainText(item:target:onDidWriteToPasteboard:)
        ).outcome
    }

    @discardableResult
    func performPasteAsPNG() async -> PasteOutcome? {
        guard let itemID = selectedItem?.id else {
            return nil
        }
        return await performPasteAsPNG(itemID: itemID)
    }

    @discardableResult
    func performPasteAsPNG(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) async -> PasteOutcome? {
        guard let item = item(for: itemID), item.type == .image else {
            return nil
        }
        return await performClipboardWrite(
            of: item,
            actionsMenuToken: actionsMenuToken,
            using: pasteDispatcher.pastePNG(item:target:onDidWriteToPasteboard:)
        ).outcome
    }

    @discardableResult
    func performCopy() async -> PasteOutcome? {
        guard let itemID = selectedItem?.id else {
            return nil
        }
        return await performCopy(itemID: itemID)
    }

    @discardableResult
    func performCopy(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) async -> PasteOutcome? {
        guard let item = item(for: itemID) else {
            return nil
        }
        return await performClipboardWrite(
            of: item,
            checksMissingFiles: true,
            actionsMenuToken: actionsMenuToken,
            using: pasteDispatcher.copy(item:target:onDidWriteToPasteboard:)
        ).outcome
    }

    @discardableResult
    func performCopyColorFormat(
        _ format: ColorFormat,
        closePanelOnSuccess: Bool = true
    ) async -> PasteOutcome? {
        guard let itemID = selectedItem?.id else {
            return nil
        }
        return await performCopyColorFormat(
            format,
            itemID: itemID,
            closePanelOnSuccess: closePanelOnSuccess
        )
    }

    @discardableResult
    func performCopyColorFormat(
        _ format: ColorFormat,
        itemID: UUID,
        closePanelOnSuccess: Bool = true,
        actionsMenuToken: UInt64? = nil
    ) async -> PasteOutcome? {
        guard let item = item(for: itemID), let color = item.color else {
            return nil
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        let formatted = color.formatted(format)
        let outcome = await pasteDispatcher.copyText(
            formatted,
            target: targetApplication,
            closePanelOnSuccess: closePanelOnSuccess
        )
        if outcome == .failed {
            showPasteFailedBanner()
        } else if !closePanelOnSuccess, outcome == .copiedOnly {
            showStatusBanner(HistoryFormatting.copiedValueBanner(formatted))
        }
        return outcome
    }

    func performEnableAutoPaste(actionsMenuToken: UInt64? = nil) {
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        accessibilityChecker.openSettings(using: urlOpener)
    }

    @discardableResult
    func performCopyTextFromImage(
        itemID: UUID? = nil,
        actionsMenuToken: UInt64? = nil
    ) async -> String? {
        await performImageExtraction(
            itemID: itemID,
            actionsMenuToken: actionsMenuToken,
            mode: .ocr,
            scanningMessage: appLocalized("status.ocr.scanning", fallback: "Recognizing text…"),
            emptyMessage: appLocalized("status.ocr.noText", fallback: "No text found in image"),
            extract: { await self.imageTextExtractor.extractText(from: $0) }
        )
    }

    @discardableResult
    func performCopyTextFromQRCode(
        itemID: UUID? = nil,
        actionsMenuToken: UInt64? = nil
    ) async -> String? {
        await performImageExtraction(
            itemID: itemID,
            actionsMenuToken: actionsMenuToken,
            mode: .qr,
            scanningMessage: appLocalized("status.qr.scanning", fallback: "Scanning QR code…"),
            emptyMessage: appLocalized("status.qr.none", fallback: "No QR code found in image"),
            extract: { await self.imageTextExtractor.extractQRCode(from: $0) }
        )
    }

    func startCopyTextFromImageTask() {
        guard let itemID = selectedItem?.id else {
            closeActionsMenu()
            cancelPendingImageExtraction()
            return
        }
        startCopyTextFromImageTask(itemID: itemID)
    }

    func startCopyTextFromImageTask(itemID: UUID, actionsMenuToken: UInt64? = nil) {
        startImageExtractionTask(actionsMenuToken: actionsMenuToken) {
            await $0.performCopyTextFromImage(itemID: itemID, actionsMenuToken: actionsMenuToken)
        }
    }

    func startCopyTextFromQRCodeTask() {
        guard let itemID = selectedItem?.id else {
            closeActionsMenu()
            cancelPendingImageExtraction()
            return
        }
        startCopyTextFromQRCodeTask(itemID: itemID)
    }

    func startCopyTextFromQRCodeTask(itemID: UUID, actionsMenuToken: UInt64? = nil) {
        startImageExtractionTask(actionsMenuToken: actionsMenuToken) {
            await $0.performCopyTextFromQRCode(itemID: itemID, actionsMenuToken: actionsMenuToken)
        }
    }

    private func startImageExtractionTask(
        actionsMenuToken: UInt64? = nil,
        _ operation: @escaping @MainActor (HistoryViewModel) async -> String?
    ) {
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        cancelPendingImageExtraction()
        let token = UUID()
        activeImageExtractionToken = token
        activeImageExtractionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await operation(self)
            if self.activeImageExtractionToken == token {
                self.activeImageExtractionTask = nil
                self.activeImageExtractionToken = nil
            }
        }
    }

    private func performImageExtraction(
        itemID: UUID?,
        actionsMenuToken: UInt64? = nil,
        mode: ImageExtractionMode,
        scanningMessage: String,
        emptyMessage: String,
        extract: (Data) async -> String?
    ) async -> String? {
        guard !Task.isCancelled else {
            return nil
        }
        let targetItem: ClipboardItem? = if let itemID {
            item(for: itemID)
        } else {
            selectedItem
        }
        guard let item = targetItem, item.type == .image else {
            return nil
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        imageExtractionGeneration &+= 1
        let generation = imageExtractionGeneration
        let expectedClearGeneration = store.currentClearGeneration()
        let itemID = item.id
        let capturedTarget = targetApplication
        let cacheKey = ImageExtractionCacheKey(contentHash: item.contentHash, mode: mode)

        if let cached = cachedImageExtraction(for: cacheKey) {
            guard !Task.isCancelled else {
                return nil
            }
            switch cached {
            case .empty:
                showStatusBanner(emptyMessage)
                return nil
            case let .found(extracted):
                guard store.currentClearGeneration() == expectedClearGeneration,
                      store.contains(id: itemID) else {
                    return nil
                }
                await recordDerivedText(
                    extracted,
                    expectedClearGeneration: expectedClearGeneration,
                    extractionGeneration: generation
                )
                guard isImageExtractionCurrent(
                    generation: generation,
                    expectedClearGeneration: expectedClearGeneration
                ) else {
                    return nil
                }
                let outcome = await pasteDispatcher.copyText(extracted, target: capturedTarget)
                if outcome == .failed {
                    showPasteFailedBanner()
                }
                return extracted
            }
        }

        showPersistentStatusBanner(scanningMessage)
        let imageData = await readImageDataOffMainActor(for: item)
        guard !Task.isCancelled, imageExtractionGeneration == generation else {
            if imageExtractionGeneration == generation {
                clearScanningBannerIfActive()
            }
            return nil
        }
        guard store.currentClearGeneration() == expectedClearGeneration,
              store.contains(id: itemID) else {
            clearScanningBannerIfActive()
            return nil
        }
        guard let imageData else {
            showStatusBanner(
                appLocalized("status.image.unavailable", fallback: "Image unavailable")
            )
            return nil
        }

        let extracted = await extract(imageData)
        guard !Task.isCancelled, imageExtractionGeneration == generation else {
            if imageExtractionGeneration == generation {
                clearScanningBannerIfActive()
            }
            return nil
        }
        clearScanningBannerIfActive()

        guard store.currentClearGeneration() == expectedClearGeneration,
              store.contains(id: itemID) else {
            return nil
        }
        guard let extracted, !extracted.isEmpty else {
            storeImageExtractionCache(.empty, for: cacheKey)
            showStatusBanner(emptyMessage)
            return nil
        }
        await recordDerivedText(
            extracted,
            expectedClearGeneration: expectedClearGeneration,
            extractionGeneration: generation
        )
        guard isImageExtractionCurrent(
            generation: generation,
            expectedClearGeneration: expectedClearGeneration
        ) else {
            return nil
        }
        if store.contains(type: .image, contentHash: cacheKey.contentHash) {
            storeImageExtractionCache(.found(extracted), for: cacheKey)
        }
        let outcome = await pasteDispatcher.copyText(extracted, target: capturedTarget)
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return extracted
    }

    private func isImageExtractionCurrent(
        generation: UInt64,
        expectedClearGeneration: UInt64
    ) -> Bool {
        !Task.isCancelled
            && imageExtractionGeneration == generation
            && store.currentClearGeneration() == expectedClearGeneration
    }

    private func readImageDataOffMainActor(for item: ClipboardItem) async -> Data? {
        guard !Task.isCancelled else {
            return nil
        }
        let store = self.store
        let readTask = Task.detached(priority: .userInitiated) { () -> Data? in
            guard !Task.isCancelled else {
                return nil
            }
            return store.readImageData(for: item)
        }
        return await withTaskCancellationHandler {
            await readTask.value
        } onCancel: {
            readTask.cancel()
        }
    }

    private func cachedImageExtraction(for key: ImageExtractionCacheKey) -> CachedImageExtractionResult? {
        guard let result = imageExtractionCache[key] else {
            return nil
        }
        if let existingIndex = imageExtractionCacheOrder.firstIndex(of: key) {
            imageExtractionCacheOrder.remove(at: existingIndex)
        }
        imageExtractionCacheOrder.append(key)
        return result
    }

    private func storeImageExtractionCache(
        _ result: CachedImageExtractionResult,
        for key: ImageExtractionCacheKey
    ) {
        if let existingIndex = imageExtractionCacheOrder.firstIndex(of: key) {
            imageExtractionCacheOrder.remove(at: existingIndex)
        }
        imageExtractionCache[key] = result
        imageExtractionCacheOrder.append(key)
        while imageExtractionCacheOrder.count > Self.maxImageExtractionCacheEntries {
            let evicted = imageExtractionCacheOrder.removeFirst()
            imageExtractionCache.removeValue(forKey: evicted)
        }
    }

    private func suggestedImageBaseName(for item: ClipboardItem) -> String {
        if item.hasCustomTitle {
            return item.displayTitle
        }
        if let image = item.image {
            return "Bufer-\(image.width)x\(image.height)"
        }
        return "Bufer-Image"
    }

    private func recordDerivedText(
        _ text: String,
        expectedClearGeneration: UInt64,
        extractionGeneration: UInt64
    ) async {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        guard isImageExtractionCurrent(
            generation: extractionGeneration,
            expectedClearGeneration: expectedClearGeneration
        ) else {
            return
        }
        let currentConfig = configProvider()
        guard !currentConfig.isTrackingPaused else {
            return
        }
        let snapshot = PasteboardSnapshot(
            plainText: text,
            sourceApp: ClipboardSourceApp(
                bundleIdentifier: BuferConstants.appBundleIdentifier,
                name: BuferConstants.appName
            ),
            pasteboardTypes: ["public.utf8-plain-text"]
        )
        if let recorded = try? await store.recordAsync(
            snapshot: snapshot,
            config: currentConfig,
            now: now(),
            expectedClearGeneration: expectedClearGeneration
        ) {
            guard isImageExtractionCurrent(
                generation: extractionGeneration,
                expectedClearGeneration: expectedClearGeneration
            ) else {
                syncFromStore(prefetchLinks: false)
                return
            }
            reloadItems()
            selectedItemID = recorded.id
        }
    }

    @discardableResult
    func performSaveImage() -> Bool {
        guard let itemID = selectedItem?.id else {
            return false
        }
        return performSaveImage(itemID: itemID)
    }

    @discardableResult
    func performSaveImage(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) -> Bool {
        guard let item = item(for: itemID), item.type == .image else {
            return false
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        guard let data = store.readImageData(for: item) else {
            showStatusBanner(appLocalized("status.image.saveFailed", fallback: "Couldn't save image"))
            return false
        }
        isSavePanelPresented = true
        defer { isSavePanelPresented = false }
        switch imageSaver.savePNG(data, suggestedName: suggestedImageBaseName(for: item)) {
        case .saved:
            showStatusBanner(appLocalized("status.image.saved", fallback: "Image saved"))
            return true
        case .cancelled:
            return false
        case .failed:
            showStatusBanner(appLocalized("status.image.saveFailed", fallback: "Couldn't save image"))
            return false
        }
    }

    func toggleQuickLook() {
        if activeOverlay == .quickLook {
            activeOverlay = nil
            return
        }
        guard selectedItem != nil else {
            return
        }
        activeOverlay = .quickLook
    }

    private func openQuickLook(itemID: UUID) {
        guard item(for: itemID) != nil, flatItemIndexByID[itemID] != nil else {
            return
        }
        if selectedItemID != itemID {
            selectedItemID = itemID
        }
        activeOverlay = .quickLook
    }

    // MARK: - Rename & Edit Content

    func beginRename() {
        guard let itemID = selectedItem?.id else {
            return
        }
        beginRename(itemID: itemID)
    }

    func beginRename(itemID: UUID) {
        guard let item = item(for: itemID) else {
            return
        }
        renameOverlaySession &+= 1
        renameDraft = item.customTitle ?? ""
        renamingItemID = item.id
        activeOverlay = .rename
    }

    func makeRenameConfirmationRequest() -> RenameConfirmationRequest? {
        guard activeOverlay == .rename else {
            return nil
        }
        guard let itemID = renamingItemID ?? selectedItem?.id else {
            return nil
        }
        return RenameConfirmationRequest(
            itemID: itemID,
            draft: renameDraft,
            overlayToken: renameOverlaySession
        )
    }

    @discardableResult
    func submitRenameConfirmation() -> Bool {
        guard let request = makeRenameConfirmationRequest() else {
            return false
        }
        enqueueUIAction { [weak self] in
            guard let self else { return }
            _ = await self.confirmRename(request)
        }
        return true
    }

    @discardableResult
    func confirmRename() async -> Bool {
        guard !isHistoryConfirmationInFlight else { return false }
        let token = renameOverlaySession
        guard let itemID = renamingItemID ?? selectedItem?.id else {
            dismissRenameOverlayIfStillPresenting(token: token)
            return false
        }
        return await performConfirmRename(
            itemID: itemID,
            draft: renameDraft,
            overlayToken: token
        )
    }

    @discardableResult
    func confirmRename(_ request: RenameConfirmationRequest) async -> Bool {
        guard !isHistoryConfirmationInFlight else { return false }
        guard activeOverlay == .rename, renameOverlaySession == request.overlayToken else {
            return false
        }
        return await performConfirmRename(
            itemID: request.itemID,
            draft: request.draft,
            overlayToken: request.overlayToken
        )
    }

    private func performConfirmRename(
        itemID: UUID,
        draft: String,
        overlayToken: UInt64
    ) async -> Bool {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        isHistoryConfirmationInFlight = true
        defer { isHistoryConfirmationInFlight = false }
        let renamed: ClipboardItem?
        do {
            renamed = try await store.renameAsync(id: itemID, customTitle: draft)
        } catch {
            showStorageErrorBanner()
            return false
        }
        guard renamed != nil else {
            dismissRenameOverlayIfStillPresenting(token: overlayToken)
            showEntryRemovedBanner()
            reloadItems()
            return false
        }
        dismissRenameOverlayIfStillPresenting(token: overlayToken)
        reloadItems()
        return true
    }

    private func dismissRenameOverlayIfStillPresenting(token: UInt64) {
        guard activeOverlay == .rename, renameOverlaySession == token else {
            return
        }
        activeOverlay = nil
    }

    func cancelRename() {
        activeOverlay = nil
    }

    func beginEditContent() {
        guard let itemID = selectedItem?.id else {
            return
        }
        beginEditContent(itemID: itemID)
    }

    func beginEditContent(itemID: UUID) {
        guard let item = item(for: itemID), supportsContentEditing(item) else {
            return
        }
        editOverlaySession &+= 1
        editDraft = item.plainText ?? item.urlString ?? item.color?.rawValue ?? item.title
        editingItemID = item.id
        editingItemIsFormattedText = item.richText != nil
        activeOverlay = .editContent
    }

    func makeEditContentConfirmationRequest() -> EditContentConfirmationRequest? {
        guard activeOverlay == .editContent else {
            return nil
        }
        guard let itemID = editingItemID ?? selectedItem?.id else {
            return nil
        }
        return EditContentConfirmationRequest(
            itemID: itemID,
            draft: editDraft,
            overlayToken: editOverlaySession
        )
    }

    @discardableResult
    func submitEditContentConfirmation() -> Bool {
        guard let request = makeEditContentConfirmationRequest() else {
            return false
        }
        enqueueUIAction { [weak self] in
            guard let self else { return }
            _ = await self.confirmEditContent(request)
        }
        return true
    }

    @discardableResult
    func confirmEditContent() async -> Bool {
        guard !isHistoryConfirmationInFlight else { return false }
        let token = editOverlaySession
        guard let item = editingItem, supportsContentEditing(item) else {
            let hadTarget = editingItemID != nil
            dismissEditOverlayIfStillPresenting(token: token)
            if hadTarget {
                showEntryRemovedBanner()
                reloadItems()
            }
            return false
        }
        return await performConfirmEditContent(
            itemID: item.id,
            draft: editDraft,
            overlayToken: token
        )
    }

    @discardableResult
    func confirmEditContent(_ request: EditContentConfirmationRequest) async -> Bool {
        guard !isHistoryConfirmationInFlight else { return false }
        guard activeOverlay == .editContent, editOverlaySession == request.overlayToken else {
            return false
        }
        guard let item = store.item(id: request.itemID),
              supportsContentEditing(item) else {
            dismissEditOverlayIfStillPresenting(token: request.overlayToken)
            showEntryRemovedBanner()
            reloadItems()
            return false
        }
        return await performConfirmEditContent(
            itemID: item.id,
            draft: request.draft,
            overlayToken: request.overlayToken
        )
    }

    private func performConfirmEditContent(
        itemID: UUID,
        draft: String,
        overlayToken: UInt64
    ) async -> Bool {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard draft.utf8.count <= BuferConstants.maxTextPayloadBytes else {
            showStatusBanner(
                appLocalized("status.edit.tooLarge", fallback: "Text is too large: 2 MB max")
            )
            return false
        }
        isHistoryConfirmationInFlight = true
        defer { isHistoryConfirmationInFlight = false }
        let updated: ClipboardItem?
        do {
            updated = try await store.updateContentAsync(id: itemID, newText: draft)
        } catch {
            showStorageErrorBanner()
            return false
        }
        guard let updated else {
            if !store.contains(id: itemID) {
                dismissEditOverlayIfStillPresenting(token: overlayToken)
                showEntryRemovedBanner()
                reloadItems()
            }
            return false
        }
        dismissEditOverlayIfStillPresenting(token: overlayToken)
        for id in Set([itemID, updated.id]) {
            inFlightLinkMetadataTasks.removeValue(forKey: id)?.task.cancel()
            attemptedLinkMetadataAt.removeValue(forKey: id)
            mediaCache.invalidateLinkMetadata(for: id)
        }
        reloadItems()
        if updated.id != itemID, flatItemIndexByID[updated.id] != nil {
            selectedItemID = updated.id
        }
        return true
    }

    private func dismissEditOverlayIfStillPresenting(token: UInt64) {
        guard activeOverlay == .editContent, editOverlaySession == token else {
            return
        }
        activeOverlay = nil
    }

    func cancelEditContent() {
        activeOverlay = nil
    }

    @discardableResult
    func performTogglePin() async -> Bool {
        guard let itemID = selectedItem?.id else {
            return false
        }
        return await performTogglePin(itemID: itemID)
    }

    @discardableResult
    func performTogglePin(
        itemID: UUID,
        actionsMenuToken: UInt64? = nil
    ) async -> Bool {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        guard store.contains(id: itemID) else {
            return false
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        do {
            _ = try await store.togglePinAsync(id: itemID, config: configProvider(), now: now())
        } catch {
            showStorageErrorBanner()
            return false
        }
        reloadItems()
        selectionKeyboardScrollToken &+= 1
        return true
    }

    private static let allowedLinkSchemes: Set<String> = [
        "http", "https", "ftp", "ftps", "mailto", "tel", "sms"
    ]

    func performOpenLink() {
        guard let itemID = selectedItem?.id else {
            return
        }
        performOpenLink(itemID: itemID)
    }

    func performOpenLink(itemID: UUID, actionsMenuToken: UInt64? = nil) {
        guard let item = item(for: itemID), item.type == .link else {
            return
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        guard let rawURL = (item.urlString ?? item.plainText)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              Self.allowedLinkSchemes.contains(scheme),
              urlOpener.open(url) else {
            showStatusBanner(appLocalized("status.openLink.failed", fallback: "Couldn't open link"))
            return
        }
    }

    func performComposeEmail() {
        guard let itemID = selectedItem?.id else {
            return
        }
        performComposeEmail(itemID: itemID)
    }

    func performComposeEmail(itemID: UUID, actionsMenuToken: UInt64? = nil) {
        guard let item = item(for: itemID), item.type == .email else {
            return
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        let candidate = item.urlString ?? item.plainText.map { text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.lowercased().hasPrefix("mailto:") ? trimmed : "mailto:\(trimmed)"
        }
        guard let rawURL = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL),
              url.scheme?.lowercased() == "mailto",
              urlOpener.open(url) else {
            showStatusBanner(appLocalized("status.composeEmail.failed", fallback: "Couldn't open mail app"))
            return
        }
    }

    func performRevealInFinder() {
        guard let itemID = selectedItem?.id else {
            return
        }
        performRevealInFinder(itemID: itemID)
    }

    func performRevealInFinder(itemID: UUID, actionsMenuToken: UInt64? = nil) {
        guard let item = item(for: itemID), item.type == .file else {
            return
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        let urls = existingFileURLs(for: item)
        guard !urls.isEmpty else {
            showMissingFileBanner()
            return
        }
        fileRevealer.reveal(files: urls)
    }

    func performOpenOrReveal() {
        guard let item = selectedItem else {
            return
        }
        switch item.type {
        case .link:
            performOpenLink()
        case .email:
            performComposeEmail()
        case .file:
            performRevealInFinder()
        case .text, .image, .color:
            break
        }
    }

    func performDeleteSelected() async {
        guard let itemID = selectedItem?.id else {
            return
        }
        await performDelete(itemID: itemID)
    }

    func performDelete(itemID: UUID, actionsMenuToken: UInt64? = nil) async {
        mutationTracker.begin()
        defer { mutationTracker.end() }
        guard store.contains(id: itemID) else {
            return
        }
        dismissActionsMenuIfMatching(token: actionsMenuToken)
        let oldIndex = flatItemIndexByID[itemID] ?? 0
        do {
            _ = try await store.deleteAsync(id: itemID)
        } catch {
            showStorageErrorBanner()
            return
        }
        inFlightLinkMetadataTasks.removeValue(forKey: itemID)?.task.cancel()
        let wasSelected = selectedItemID == itemID
        if wasSelected {
            selectedItemID = nil
        }
        reloadItems()
        if wasSelected, !flatItems.isEmpty {
            let targetIndex = min(oldIndex, flatItems.count - 1)
            selectedItemID = flatItems[targetIndex].id
        }
        clampActionSelection()
    }

    func requestDeleteRecent() {
        guard totalItemCount > 0 else {
            return
        }
        deleteRecentOverlaySession &+= 1
        snapshotDeleteRecentCounts(from: store.items)
        let windows = RecentDeleteWindow.allCases
        selectedDeleteRecentIndex = windows.firstIndex(where: { deleteRecentCount(for: $0) > 0 }) ?? 0
        activeOverlay = .deleteRecent
    }

    func moveDeleteRecentSelection(delta: Int) {
        let windows = RecentDeleteWindow.allCases
        guard activeOverlay == .deleteRecent, !windows.isEmpty else {
            return
        }
        snapshotDeleteRecentCounts(from: store.items)
        clampDeleteRecentSelection()
        let enabledIndices = windows.indices.filter { deleteRecentCount(for: windows[$0]) > 0 }
        if !enabledIndices.isEmpty {
            if let currentPosition = enabledIndices.firstIndex(of: selectedDeleteRecentIndex) {
                let nextPosition = min(max(currentPosition + delta, 0), enabledIndices.count - 1)
                selectedDeleteRecentIndex = enabledIndices[nextPosition]
            } else {
                selectedDeleteRecentIndex = enabledIndices.first!
            }
        } else {
            selectedDeleteRecentIndex = min(max(selectedDeleteRecentIndex + delta, 0), windows.count - 1)
        }
        deleteRecentKeyboardScrollToken &+= 1
    }

    private func clampDeleteRecentSelection() {
        let windows = RecentDeleteWindow.allCases
        guard !windows.isEmpty else {
            selectedDeleteRecentIndex = 0
            return
        }
        let enabledIndices = windows.indices.filter { deleteRecentCount(for: windows[$0]) > 0 }
        if !enabledIndices.isEmpty {
            if !enabledIndices.contains(selectedDeleteRecentIndex) {
                selectedDeleteRecentIndex = enabledIndices.first!
            }
        } else {
            selectedDeleteRecentIndex = min(max(selectedDeleteRecentIndex, 0), windows.count - 1)
        }
    }

    func countRecentEntries(in window: RecentDeleteWindow) -> Int {
        let cutoff = now().addingTimeInterval(-window.duration)
        return store.countRecentUnpinned(since: cutoff)
    }

    func deleteRecentCount(for window: RecentDeleteWindow) -> Int {
        deleteRecentCounts[window] ?? 0
    }

    private func snapshotDeleteRecentCounts(from items: [ClipboardItem]) {
        let currentNow = now()
        let cutoffs = RecentDeleteWindow.allCases.map { window in
            (window: window, date: currentNow.addingTimeInterval(-window.duration))
        }
        var counts = Dictionary(uniqueKeysWithValues: cutoffs.map { ($0.window, 0) })
        for item in items where !item.isPinned {
            for cutoff in cutoffs where item.lastCopiedAt >= cutoff.date {
                counts[cutoff.window, default: 0] += 1
            }
        }
        deleteRecentCounts = counts
    }

    func makeDeleteRecentConfirmationRequest() -> DeleteRecentConfirmationRequest? {
        let windows = RecentDeleteWindow.allCases
        guard windows.indices.contains(selectedDeleteRecentIndex) else {
            return nil
        }
        return makeDeleteRecentConfirmationRequest(for: windows[selectedDeleteRecentIndex])
    }

    func makeDeleteRecentConfirmationRequest(
        for window: RecentDeleteWindow
    ) -> DeleteRecentConfirmationRequest? {
        guard activeOverlay == .deleteRecent else {
            return nil
        }
        return DeleteRecentConfirmationRequest(
            window: window,
            overlayToken: deleteRecentOverlaySession
        )
    }

    @discardableResult
    func submitDeleteRecentConfirmation(for window: RecentDeleteWindow) -> Bool {
        guard let request = makeDeleteRecentConfirmationRequest(for: window) else {
            return false
        }
        enqueueUIAction { [weak self] in
            guard let self else { return }
            _ = await self.confirmDeleteRecentCaptured(request)
        }
        return true
    }

    @discardableResult
    func confirmDeleteRecent(_ window: RecentDeleteWindow) async -> Int {
        guard !isHistoryConfirmationInFlight else { return 0 }
        return await performConfirmDeleteRecent(window, overlayToken: nil)
    }

    @discardableResult
    func confirmDeleteRecentCaptured(_ request: DeleteRecentConfirmationRequest) async -> Int {
        guard !isHistoryConfirmationInFlight else { return 0 }
        guard activeOverlay == .deleteRecent,
              deleteRecentOverlaySession == request.overlayToken else {
            return 0
        }
        snapshotDeleteRecentCounts(from: store.items)
        guard deleteRecentCount(for: request.window) > 0 else {
            clampDeleteRecentSelection()
            return 0
        }
        return await performConfirmDeleteRecent(
            request.window,
            overlayToken: request.overlayToken
        )
    }

    private func performConfirmDeleteRecent(
        _ window: RecentDeleteWindow,
        overlayToken: UInt64?
    ) async -> Int {
        guard !isHistoryConfirmationInFlight else { return 0 }
        mutationTracker.begin()
        defer { mutationTracker.end() }
        if let overlayToken {
            guard activeOverlay == .deleteRecent,
                  deleteRecentOverlaySession == overlayToken else {
                return 0
            }
        }
        activeOverlay = nil
        cancelPendingImageExtraction()
        isHistoryConfirmationInFlight = true
        defer { isHistoryConfirmationInFlight = false }
        let cutoff = now().addingTimeInterval(-window.duration)
        let removed: Int
        do {
            removed = try await store.deleteRecentUnpinnedAsync(since: cutoff)
        } catch {
            showStorageErrorBanner()
            return 0
        }
        if removed > 0 {
            remainingLinkPrefetchBudget = 0
            clearCaches()
            selectedItemID = nil
            reloadItems()
            showDeleteRecentBanner(removed: removed)
        }
        return removed
    }

    @discardableResult
    func confirmSelectedDeleteRecent() async -> Int {
        guard let request = makeDeleteRecentConfirmationRequest() else {
            if activeOverlay == .deleteRecent {
                activeOverlay = nil
            }
            return 0
        }
        return await confirmDeleteRecentCaptured(request)
    }

    func cancelDeleteRecent() {
        activeOverlay = nil
    }

    func requestClearHistory() {
        guard totalItemCount > 0 else {
            return
        }
        clearHistoryOverlaySession &+= 1
        activeOverlay = .clearConfirmation
    }

    func makeClearHistoryConfirmationRequest() -> ClearHistoryConfirmationRequest? {
        guard activeOverlay == .clearConfirmation else {
            return nil
        }
        return ClearHistoryConfirmationRequest(overlayToken: clearHistoryOverlaySession)
    }

    @discardableResult
    func submitClearHistoryConfirmation() -> Bool {
        guard let request = makeClearHistoryConfirmationRequest() else {
            return false
        }
        enqueueUIAction { [weak self] in
            guard let self else { return }
            _ = await self.confirmClearHistory(request)
        }
        return true
    }

    @discardableResult
    func confirmClearHistory() async -> Int {
        guard !isHistoryConfirmationInFlight else { return 0 }
        return await performConfirmClearHistory(overlayToken: nil)
    }

    @discardableResult
    func confirmClearHistory(_ request: ClearHistoryConfirmationRequest) async -> Int {
        guard !isHistoryConfirmationInFlight else { return 0 }
        guard activeOverlay == .clearConfirmation,
              clearHistoryOverlaySession == request.overlayToken else {
            return 0
        }
        return await performConfirmClearHistory(overlayToken: request.overlayToken)
    }

    private func performConfirmClearHistory(overlayToken: UInt64?) async -> Int {
        guard !isHistoryConfirmationInFlight else { return 0 }
        mutationTracker.begin()
        defer { mutationTracker.end() }
        if let overlayToken {
            guard activeOverlay == .clearConfirmation,
                  clearHistoryOverlaySession == overlayToken else {
                return 0
            }
        }
        activeOverlay = nil
        cancelPendingImageExtraction()
        isHistoryConfirmationInFlight = true
        defer { isHistoryConfirmationInFlight = false }
        let removed: Int
        do {
            removed = try await store.clearUnpinnedAsync()
        } catch {
            showStorageErrorBanner()
            return 0
        }
        _ = imageAnnotator.purgeAllPreviews()
        remainingLinkPrefetchBudget = 0
        clearCaches()
        selectedItemID = nil
        reloadItems()
        return removed
    }

    func cancelClearHistory() {
        activeOverlay = nil
    }

    private func showStorageErrorBanner() {
        showStatusBanner(
            appLocalized("status.storageError", fallback: "Couldn't update history on disk")
        )
    }

    private func showEntryRemovedBanner() {
        showStatusBanner(
            appLocalized("status.entryRemoved", fallback: "Entry is no longer in history")
        )
    }

    private func showDeleteRecentBanner(removed: Int) {
        let message: String
        if removed == 1 {
            message = appLocalized("status.deleteRecent.removedOne", fallback: "Removed 1 entry")
        } else {
            let format = appLocalized("status.deleteRecent.removedCount", fallback: "Removed %d entries")
            message = String(format: format, Int32(clamping: removed))
        }
        showStatusBanner(message)
    }

    private func showMissingFileBanner() {
        showStatusBanner(
            appLocalized("status.file.missing", fallback: "File no longer exists")
        )
    }

    private func showPasteFailedBanner() {
        showStatusBanner(
            appLocalized("status.paste.failed", fallback: "Couldn't copy to clipboard")
        )
    }

    private func existingFileURLs(for item: ClipboardItem) -> [URL] {
        item.files.compactMap { file in
            FileManager.default.fileExists(atPath: file.path) ? URL(fileURLWithPath: file.path) : nil
        }
    }

    private func hasMissingFilePayload(for item: ClipboardItem) -> Bool {
        item.type == .file && existingFileURLs(for: item).isEmpty
    }

    func itemID(atOneBasedIndex index: Int) -> UUID? {
        guard index >= 1, index <= 9 else {
            return nil
        }
        let items = flatItems
        guard items.indices.contains(index - 1) else {
            return nil
        }
        return items[index - 1].id
    }

    @discardableResult
    func triggerItemAtOneBasedIndex(_ index: Int) async -> Bool {
        guard let itemID = itemID(atOneBasedIndex: index) else {
            return false
        }
        selectedItemID = itemID
        _ = await performPrimaryAction(itemID: itemID)
        return true
    }

    // MARK: - Status banner

    static func postAccessibilityAnnouncement(_ message: String) {
        guard let app = NSApp else {
            return
        }
        let element: Any = app.keyWindow ?? app
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }

    func showStatusBanner(_ message: String) {
        statusBannerTask?.cancel()
        activeScanningBannerMessage = nil
        statusBannerMessage = message
        if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            accessibilityAnnouncer(message)
        }
        statusBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.statusBannerMessage = nil
        }
    }

    private func showPersistentStatusBanner(_ message: String) {
        statusBannerTask?.cancel()
        statusBannerTask = nil
        statusBannerMessage = message
        activeScanningBannerMessage = message
    }

    private func clearScanningBannerIfActive() {
        guard let active = activeScanningBannerMessage else {
            return
        }
        activeScanningBannerMessage = nil
        if statusBannerMessage == active {
            clearStatusBanner()
        }
    }

    func clearStatusBanner() {
        statusBannerTask?.cancel()
        statusBannerTask = nil
        activeScanningBannerMessage = nil
        statusBannerMessage = nil
    }

    // MARK: - Helpers

    func supportsPlainTextPaste(_ item: ClipboardItem) -> Bool {
        switch item.type {
        case .text, .link, .email, .color:
            return item.plainText?.isEmpty == false
        case .file:
            return !item.files.isEmpty
        case .image:
            return false
        }
    }

    func supportsContentEditing(_ item: ClipboardItem) -> Bool {
        switch item.type {
        case .text, .link, .email, .color:
            return true
        case .image, .file:
            return false
        }
    }

    private func clampActionSelection() {
        guard isActionsMenuOpen else {
            return
        }
        let count = filteredActions.count
        if count == 0 {
            selectedActionIndex = 0
        } else {
            selectedActionIndex = min(max(selectedActionIndex, 0), count - 1)
        }
    }
}
