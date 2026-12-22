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
    let isDestructive: Bool
    let group: HistoryActionGroup
    let usesTargetAppIcon: Bool
    let searchKeywords: [String]

    init(
        kind: HistoryActionKind,
        title: String,
        systemImage: String,
        shortcutKeys: [String],
        isDestructive: Bool,
        group: HistoryActionGroup = .secondary,
        usesTargetAppIcon: Bool = false,
        searchKeywords: [String] = []
    ) {
        self.kind = kind
        self.title = title
        self.systemImage = systemImage
        self.shortcutKeys = shortcutKeys
        self.isDestructive = isDestructive
        self.group = group
        self.usesTargetAppIcon = usesTargetAppIcon
        self.searchKeywords = searchKeywords
    }

    var id: String {
        kind.rawValue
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
            }
            if !suppressesSelectionLinkFetch, let item = selectedItem, item.type == .link {
                ensureLinkMetadata(for: item)
            }
        }
    }
    private(set) var selectionKeyboardScrollToken: Int = 0
    var activeOverlay: HistoryOverlay? = nil {
        didSet {
            if oldValue == .actionsMenu && activeOverlay != .actionsMenu {
                actionSearchQuery = ""
                invalidateCachedActions()
            }
            if oldValue == .rename && activeOverlay != .rename {
                renamingItemID = nil
            }
            if oldValue == .editContent && activeOverlay != .editContent {
                editingItemID = nil
            }
            if oldValue == .deleteRecent && activeOverlay != .deleteRecent {
                deleteRecentCounts = [:]
            }
            if oldValue != nil && activeOverlay == nil && !suppressesOverlayFocusRestore {
                requestSearchFocus()
            }
        }
    }

    var isActionsMenuOpen: Bool {
        get { activeOverlay == .actionsMenu }
        set {
            if newValue {
                activeOverlay = .actionsMenu
            } else if activeOverlay == .actionsMenu {
                activeOverlay = nil
            }
        }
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
        get { activeOverlay == .filterMenu }
        set {
            if newValue {
                activeOverlay = .filterMenu
            } else if activeOverlay == .filterMenu {
                activeOverlay = nil
            }
        }
    }
    var selectedFilterIndex: Int = 0
    var isClearConfirmationPresented: Bool {
        get { activeOverlay == .clearConfirmation }
        set {
            if newValue {
                activeOverlay = .clearConfirmation
            } else if activeOverlay == .clearConfirmation {
                activeOverlay = nil
            }
        }
    }
    var isDeleteRecentPresented: Bool {
        get { activeOverlay == .deleteRecent }
        set {
            if newValue {
                activeOverlay = .deleteRecent
            } else if activeOverlay == .deleteRecent {
                activeOverlay = nil
            }
        }
    }
    var selectedDeleteRecentIndex: Int = 0
    private(set) var deleteRecentKeyboardScrollToken: Int = 0
    var isQuickLookPresented: Bool {
        get { activeOverlay == .quickLook }
        set {
            if newValue {
                activeOverlay = .quickLook
            } else if activeOverlay == .quickLook {
                activeOverlay = nil
            }
        }
    }
    var isRenameOverlayPresented: Bool {
        get { activeOverlay == .rename }
        set {
            if newValue {
                activeOverlay = .rename
            } else if activeOverlay == .rename {
                activeOverlay = nil
            }
        }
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
        get { activeOverlay == .editContent }
        set {
            if newValue {
                activeOverlay = .editContent
            } else if activeOverlay == .editContent {
                activeOverlay = nil
            }
        }
    }
    var editDraft: String = ""
    private(set) var isSavePanelPresented: Bool = false
    var isSharePickerPresented: Bool = false
    private(set) var statusBannerMessage: String?

    var targetAppName: String? {
        didSet {
            if targetAppName != oldValue {
                invalidateCachedActions()
            }
        }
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

    @ObservationIgnored let store: HistoryStore
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored var onOpenSettings: (() -> Void)?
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
    @ObservationIgnored private var allItemsSnapshot: [ClipboardItem] = []
    @ObservationIgnored private(set) var flatItemIndexByID: [UUID: Int] = [:]
    @ObservationIgnored private var sectionStartOffsets: [HistorySection.ID: Int] = [:]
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
    private var editingItemID: UUID?
    @ObservationIgnored private var statusBannerTask: Task<Void, Never>?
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
        self.targetAppName = nil
        self.targetApplication = nil
        reloadItems()
    }

    // MARK: - Derived state

    var currentDate: Date {
        now()
    }

    func sectionStartOffset(for sectionID: HistorySection.ID) -> Int {
        sectionStartOffsets[sectionID] ?? 0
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
            return store.items.first(where: { $0.id == editingItemID })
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
        if item.hasCustomTitle {
            return item.displayTitle
        }
        if item.type == .image, let image = item.image {
            return HistoryFormatting.imageTitle(width: image.width, height: image.height)
        }
        if item.type == .text, item.plainText == nil {
            return appLocalized("entry.richText.title", fallback: "Formatted text")
        }
        return item.title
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
            if totalItemCount > 0 {
                return [deleteRecentAction(), clearHistoryAction()]
            }
            return []
        }

        let autoPaste = canAutoPaste
        let primaryTitle = autoPaste
            ? primaryActionTitle
            : appLocalized("actions.copy", fallback: "Copy")

        var actions: [HistoryActionItem] = [
            HistoryActionItem(
                kind: .paste,
                title: primaryTitle,
                systemImage: autoPaste ? "doc.on.clipboard" : "doc.on.doc",
                shortcutKeys: ["↵"],
                isDestructive: false,
                group: .primary,
                usesTargetAppIcon: autoPaste,
                searchKeywords: autoPaste
                    ? ["paste", "insert", "вставить"]
                    : ["copy", "paste", "clipboard", "копировать", "вставить"]
            )
        ]

        if supportsPlainTextPaste(item) {
            let plainTextTitle: String
            let plainTextKeywords: [String]
            if item.type == .file {
                plainTextTitle = autoPaste
                    ? appLocalized("actions.pastePathAsPlainText", fallback: "Paste Path as Plain Text")
                    : appLocalized("actions.copyPath", fallback: "Copy Path")
                plainTextKeywords = [
                    "path", "plain", "text", "file", "paste", "copy",
                    "путь", "текст", "файл", "копировать", "вставить"
                ]
            } else {
                plainTextTitle = autoPaste
                    ? appLocalized("actions.pastePlainText", fallback: "Paste Without Formatting")
                    : appLocalized("actions.copyPlainText", fallback: "Copy Without Formatting")
                plainTextKeywords = [
                    "plain", "text", "unformatted", "strip", "paste", "copy",
                    "текст", "без форматирования"
                ]
            }
            actions.append(
                HistoryActionItem(
                    kind: .pasteWithoutFormatting,
                    title: plainTextTitle,
                    systemImage: "doc.plaintext",
                    shortcutKeys: ["⇧", "↵"],
                    isDestructive: false,
                    group: .primary,
                    searchKeywords: plainTextKeywords
                )
            )
        }

        if item.type == .image {
            actions.append(
                HistoryActionItem(
                    kind: .pasteAsPNG,
                    title: autoPaste
                        ? appLocalized("actions.pasteAsPNG", fallback: "Paste as PNG")
                        : appLocalized("actions.copyAsPNG", fallback: "Copy as PNG"),
                    systemImage: "photo.on.rectangle",
                    shortcutKeys: ["⇧", "↵"],
                    isDestructive: false,
                    group: .primary,
                    searchKeywords: ["png", "image", "paste", "copy", "картинка", "изображение"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .pasteAndKeepOpen,
                title: autoPaste
                    ? appLocalized("actions.pasteKeepOpen", fallback: "Paste and Keep Window Open")
                    : appLocalized("actions.copyKeepOpen", fallback: "Copy and Keep Window Open"),
                systemImage: autoPaste ? "doc.on.clipboard" : "doc.on.doc",
                shortcutKeys: ["⌥", "↵"],
                isDestructive: false,
                group: .primary,
                usesTargetAppIcon: autoPaste,
                searchKeywords: ["keep", "open", "window", "stay", "paste", "copy", "окно", "не закрывать"]
            )
        )

        if autoPaste {
            actions.append(
                HistoryActionItem(
                    kind: .copy,
                    title: appLocalized("actions.copy", fallback: "Copy"),
                    systemImage: "doc.on.doc",
                    shortcutKeys: ["⌘", "C"],
                    isDestructive: false,
                    group: .primary,
                    searchKeywords: ["copy", "clipboard", "копировать"]
                )
            )
        }

        if !isAccessibilityGranted {
            actions.append(
                HistoryActionItem(
                    kind: .enableAutoPaste,
                    title: appLocalized("actions.enableAutoPaste", fallback: "Enable Auto-Paste…"),
                    systemImage: "hand.raised",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .primary,
                    searchKeywords: ["auto", "paste", "accessibility", "permission", "settings", "автовставка", "доступ"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .share,
                title: appLocalized("actions.share", fallback: "Share…"),
                systemImage: "square.and.arrow.up",
                shortcutKeys: [],
                isDestructive: false,
                group: .secondary,
                searchKeywords: ["share", "send", "airdrop", "поделиться"]
            )
        )

        if item.type == .color, item.color != nil {
            actions.append(
                HistoryActionItem(
                    kind: .copyColorHEX,
                    title: appLocalized("actions.copyHex", fallback: "Copy HEX"),
                    systemImage: "number",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["hex", "color", "copy", "цвет"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyColorRGB,
                    title: appLocalized("actions.copyRGB", fallback: "Copy RGB"),
                    systemImage: "paintpalette",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["rgb", "color", "copy", "цвет"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyColorHSL,
                    title: appLocalized("actions.copyHSL", fallback: "Copy HSL"),
                    systemImage: "circle.lefthalf.filled",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["hsl", "color", "copy", "цвет"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyColorOKLCH,
                    title: appLocalized("actions.copyOKLCH", fallback: "Copy OKLCH"),
                    systemImage: "swatchpalette",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["oklch", "color", "copy", "цвет"]
                )
            )
        }

        if item.type == .image {
            actions.append(
                HistoryActionItem(
                    kind: .annotateInPreview,
                    title: appLocalized("actions.annotateInPreview", fallback: "Annotate in Preview"),
                    systemImage: "pencil.tip.crop.circle",
                    shortcutKeys: ["⇧", "⌘", "A"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["annotate", "preview", "markup", "draw", "image", "просмотр", "разметка"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .saveImage,
                    title: appLocalized("actions.saveImage", fallback: "Save Image…"),
                    systemImage: "square.and.arrow.down",
                    shortcutKeys: ["⌘", "S"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["save", "export", "download", "image", "сохранить", "изображение"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyTextFromImage,
                    title: appLocalized("actions.copyTextFromImage", fallback: "Copy Text from Image"),
                    systemImage: "text.viewfinder",
                    shortcutKeys: ["⌥", "⌘", "C"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["ocr", "recognize", "text", "image", "scan", "extract", "copy", "текст", "распознать"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyTextFromQRCode,
                    title: appLocalized("actions.copyTextFromQRCode", fallback: "Copy Text from QR Code"),
                    systemImage: "qrcode.viewfinder",
                    shortcutKeys: ["⌥", "⇧", "⌘", "C"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["qr", "qrcode", "barcode", "scan", "code", "copy", "код"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .quickLook,
                title: appLocalized("actions.quickLook", fallback: "Quick Look"),
                systemImage: "eye",
                shortcutKeys: ["⌘", "Y"],
                isDestructive: false,
                group: .secondary,
                searchKeywords: ["quick", "look", "quicklook", "preview", "inspect", "просмотр"]
            )
        )

        if supportsContentEditing(item) {
            actions.append(
                HistoryActionItem(
                    kind: .editContent,
                    title: appLocalized("actions.editContent", fallback: "Edit Content…"),
                    systemImage: "pencil",
                    shortcutKeys: ["⌘", "E"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["edit", "modify", "change", "content", "редактировать", "изменить"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .rename,
                title: appLocalized("actions.rename", fallback: "Rename…"),
                systemImage: "character.cursor.ibeam",
                shortcutKeys: ["⇧", "⌘", "R"],
                isDestructive: false,
                group: .secondary,
                searchKeywords: ["rename", "title", "name", "label", "переименовать", "название"]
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
                isDestructive: false,
                group: .secondary,
                searchKeywords: item.isPinned
                    ? ["unpin", "pin", "открепить", "закрепить"]
                    : ["pin", "favorite", "закрепить"]
            )
        )

        if item.type == .link {
            actions.append(
                HistoryActionItem(
                    kind: .openLink,
                    title: appLocalized("actions.openLink", fallback: "Open Link"),
                    systemImage: "arrow.up.right.square",
                    shortcutKeys: ["⌘", "O"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["open", "link", "url", "browser", "website", "открыть", "ссылка"]
                )
            )
        }

        if item.type == .email {
            actions.append(
                HistoryActionItem(
                    kind: .composeEmail,
                    title: appLocalized("actions.composeEmail", fallback: "Compose Email"),
                    systemImage: "envelope",
                    shortcutKeys: ["⌘", "O"],
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["compose", "email", "mail", "mailto", "send", "письмо", "почта"]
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
                    isDestructive: false,
                    group: .secondary,
                    searchKeywords: ["finder", "reveal", "show", "file", "folder", "показать", "файл"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .delete,
                title: appLocalized("actions.delete", fallback: "Delete Entry"),
                systemImage: "trash",
                shortcutKeys: ["⌃", "X"],
                isDestructive: true,
                group: .destructive,
                searchKeywords: ["delete", "remove", "trash", "entry", "удалить"]
            )
        )
        actions.append(deleteRecentAction())
        actions.append(clearHistoryAction())
        return actions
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
            calendar: calendar
        )

        var flattened: [ClipboardItem] = []
        flattened.reserveCapacity(allItemsSnapshot.count)
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(allItemsSnapshot.count)
        var offsets: [HistorySection.ID: Int] = [:]
        offsets.reserveCapacity(sections.count)
        for section in sections {
            offsets[section.id] = flattened.count
            for item in section.items {
                indexByID[item.id] = flattened.count
                flattened.append(item)
            }
        }
        flatItems = flattened
        flatItemIndexByID = indexByID
        sectionStartOffsets = offsets

        if selectedItemID.flatMap({ flatItemIndexByID[$0] }) == nil {
            suppressesSelectionLinkFetch = true
            selectedItemID = flattened.first?.id
            suppressesSelectionLinkFetch = false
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
        targetAppName = target?.localizedName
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
        for entry in inFlightLinkMetadataTasks.values {
            entry.task.cancel()
        }
        inFlightLinkMetadataTasks.removeAll()
        remainingLinkPrefetchBudget = 0
        cancelPendingImageExtraction()
        clearStatusBanner()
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
            remainingLinkPrefetchBudget = 0
            for entry in inFlightLinkMetadataTasks.values {
                entry.task.cancel()
            }
            inFlightLinkMetadataTasks.removeAll()
        }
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

        attemptedLinkMetadataAt[item.id] = attemptDate
        let itemID = item.id
        let taskToken = UUID()
        let store = self.store
        let task = Task.detached(priority: .utility) { [weak self] in
            let fetched = await fetcher.fetchMetadata(for: urlString)
            guard !Task.isCancelled else {
                await MainActor.run {
                    guard let self, self.inFlightLinkMetadataTasks[itemID]?.token == taskToken else { return }
                    self.inFlightLinkMetadataTasks.removeValue(forKey: itemID)
                }
                return
            }
            var updatedItem: ClipboardItem?
            if let fetched, !fetched.isEmpty {
                let fetchedAt = await MainActor.run { self?.now() ?? Date() }
                guard !Task.isCancelled else {
                    await MainActor.run {
                        guard let self, self.inFlightLinkMetadataTasks[itemID]?.token == taskToken else { return }
                        self.inFlightLinkMetadataTasks.removeValue(forKey: itemID)
                    }
                    return
                }
                updatedItem = try? store.updateLinkMetadata(
                    id: itemID,
                    expectedURLString: urlString,
                    pageTitle: fetched.pageTitle,
                    previewImageData: fetched.previewImageData,
                    faviconData: fetched.faviconData,
                    fetchedAt: fetchedAt
                )
            }
            await MainActor.run {
                guard let self else { return }
                if self.inFlightLinkMetadataTasks[itemID]?.token == taskToken {
                    self.inFlightLinkMetadataTasks.removeValue(forKey: itemID)
                }
                self.mediaCache.invalidateLinkMetadata(for: itemID)
                if updatedItem != nil {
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
        mediaCache.linkPreviewImage(for: item)
    }

    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        mediaCache.linkFavicon(for: item)
    }

    // MARK: - Caches

    func thumbnailImage(for item: ClipboardItem) -> NSImage? {
        mediaCache.thumbnailImage(for: item)
    }

    func fullImage(for item: ClipboardItem) -> NSImage? {
        mediaCache.fullImage(for: item)
    }

    func filePreviewImage(for item: ClipboardItem) -> NSImage? {
        mediaCache.filePreviewImage(for: item)
    }

    func releaseFullImageCache() {
        mediaCache.releaseLargeImages()
    }

    func fileIcon(for item: ClipboardItem) -> NSImage? {
        mediaCache.fileIcon(for: item)
    }

    func fileIcon(forPath path: String) -> NSImage {
        mediaCache.fileIcon(forPath: path)
    }

    func appIcon(for sourceApp: ClipboardSourceApp?) -> NSImage? {
        mediaCache.appIcon(for: sourceApp)
    }

    func clearCaches() {
        mediaCache.clearAll()
        imageExtractionCache.removeAll()
        imageExtractionCacheOrder.removeAll()
    }

    func fileTextPreview(for item: ClipboardItem) -> String? {
        mediaCache.fileTextPreview(for: item)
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
        activeOverlay = .actionsMenu
    }

    func moveActionSelection(delta: Int) {
        let count = filteredActions.count
        guard isActionsMenuOpen, count > 0 else {
            return
        }
        selectedActionIndex = min(max(selectedActionIndex + delta, 0), count - 1)
        actionKeyboardScrollToken &+= 1
    }

    @discardableResult
    func performSelectedMenuAction() async -> Bool {
        guard isActionsMenuOpen else {
            return false
        }
        let actions = filteredActions
        guard actions.indices.contains(selectedActionIndex) else {
            isActionsMenuOpen = false
            actionSearchQuery = ""
            return false
        }
        let kind = actions[selectedActionIndex].kind
        switch kind {
        case .quickLook, .editContent, .rename, .deleteRecent, .clearHistory:
            await performAction(kind)
            if isActionsMenuOpen {
                isActionsMenuOpen = false
            }
        default:
            isActionsMenuOpen = false
            await performAction(kind)
        }
        return true
    }

    func performAction(_ kind: HistoryActionKind) async {
        switch kind {
        case .paste:
            _ = await performPrimaryAction()
        case .pasteWithoutFormatting:
            _ = await performPasteWithoutFormatting()
        case .pasteAsPNG:
            _ = await performPasteAsPNG()
        case .pasteAndKeepOpen:
            _ = await performPasteAndKeepOpen()
        case .copy:
            _ = await performCopy()
        case .enableAutoPaste:
            performEnableAutoPaste()
        case .share:
            _ = performShare()
        case .copyColorHEX:
            _ = await performCopyColorFormat(.hex)
        case .copyColorRGB:
            _ = await performCopyColorFormat(.rgb)
        case .copyColorHSL:
            _ = await performCopyColorFormat(.hsl)
        case .copyColorOKLCH:
            _ = await performCopyColorFormat(.oklch)
        case .copyTextFromImage:
            startCopyTextFromImageTask()
        case .copyTextFromQRCode:
            startCopyTextFromQRCodeTask()
        case .saveImage:
            _ = performSaveImage()
        case .annotateInPreview:
            _ = performAnnotateInPreview()
        case .quickLook:
            toggleQuickLook()
        case .editContent:
            beginEditContent()
        case .rename:
            beginRename()
        case .togglePin:
            performTogglePin()
        case .openLink:
            performOpenLink()
        case .composeEmail:
            performComposeEmail()
        case .revealInFinder:
            performRevealInFinder()
        case .delete:
            performDeleteSelected()
        case .deleteRecent:
            requestDeleteRecent()
        case .clearHistory:
            requestClearHistory()
        }
    }

    // MARK: - Action execution

    private func promoteItemAfterClipboardWrite(id: UUID, scrollToSelection: Bool) {
        guard (try? store.markCopied(id: id, now: now())) != nil else {
            return
        }
        syncFromStore(prefetchLinks: false)
        if scrollToSelection {
            selectionKeyboardScrollToken &+= 1
        }
    }

    @discardableResult
    func performPrimaryAction() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        if hasMissingFilePayload(for: item) {
            showMissingFileBanner()
            return .failed
        }
        var didWriteToPasteboard = false
        let outcome = await pasteDispatcher.paste(
            item: item,
            target: targetApplication,
            onDidWriteToPasteboard: { didWriteToPasteboard = true }
        )
        if didWriteToPasteboard {
            promoteItemAfterClipboardWrite(id: item.id, scrollToSelection: false)
        }
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return outcome
    }

    @discardableResult
    func performPasteAndKeepOpen() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        if hasMissingFilePayload(for: item) {
            showMissingFileBanner()
            return .failed
        }
        var didWriteToPasteboard = false
        let outcome = await pasteDispatcher.pasteAndKeepOpen(
            item: item,
            target: targetApplication,
            onDidWriteToPasteboard: { didWriteToPasteboard = true }
        )
        if didWriteToPasteboard {
            promoteItemAfterClipboardWrite(id: item.id, scrollToSelection: true)
        }
        switch outcome {
        case .pasted:
            break
        case .copiedOnly:
            showStatusBanner(appLocalized("history.action.copyDone", fallback: "Copied"))
        case .cancelled:
            showStatusBanner(appLocalized("status.paste.copiedManual", fallback: "Copied — paste with ⌘V"))
        case .failed:
            showPasteFailedBanner()
        }
        return outcome
    }

    @discardableResult
    func performShare() -> Bool {
        guard let item = selectedItem else {
            return false
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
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
        guard let item = selectedItem, item.type == .image else {
            return false
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        guard let data = store.readImageData(for: item),
              imageAnnotator.openInPreview(data, suggestedName: suggestedImageBaseName(for: item)) else {
            showStatusBanner(appLocalized("status.annotate.failed", fallback: "Couldn't open image in Preview"))
            return false
        }
        return true
    }

    @discardableResult
    func performPasteWithoutFormatting() async -> PasteOutcome? {
        guard let item = selectedItem, supportsPlainTextPaste(item) else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        var didWriteToPasteboard = false
        let outcome = await pasteDispatcher.pastePlainText(
            item: item,
            target: targetApplication,
            onDidWriteToPasteboard: { didWriteToPasteboard = true }
        )
        if didWriteToPasteboard {
            promoteItemAfterClipboardWrite(id: item.id, scrollToSelection: false)
        }
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return outcome
    }

    @discardableResult
    func performPasteAsPNG() async -> PasteOutcome? {
        guard let item = selectedItem, item.type == .image else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        var didWriteToPasteboard = false
        let outcome = await pasteDispatcher.pastePNG(
            item: item,
            target: targetApplication,
            onDidWriteToPasteboard: { didWriteToPasteboard = true }
        )
        if didWriteToPasteboard {
            promoteItemAfterClipboardWrite(id: item.id, scrollToSelection: false)
        }
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return outcome
    }

    @discardableResult
    func performCopy() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        if hasMissingFilePayload(for: item) {
            showMissingFileBanner()
            return .failed
        }
        var didWriteToPasteboard = false
        let outcome = await pasteDispatcher.copy(
            item: item,
            target: targetApplication,
            onDidWriteToPasteboard: { didWriteToPasteboard = true }
        )
        if didWriteToPasteboard {
            promoteItemAfterClipboardWrite(id: item.id, scrollToSelection: false)
        }
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return outcome
    }

    typealias ColorCopyFormat = ColorFormat

    @discardableResult
    func performCopyColorFormat(
        _ format: ColorCopyFormat,
        closePanelOnSuccess: Bool = true
    ) async -> PasteOutcome? {
        guard let item = selectedItem, let color = item.color else {
            return nil
        }
        isActionsMenuOpen = false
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

    func performEnableAutoPaste() {
        isActionsMenuOpen = false
        if !accessibilityChecker.isTrusted {
            accessibilityChecker.requestTrustPrompt()
        }
        _ = urlOpener.open(AccessibilitySettingsLink.url)
    }

    @discardableResult
    func performCopyTextFromImage() async -> String? {
        await performImageExtraction(
            mode: .ocr,
            scanningMessage: appLocalized("status.ocr.scanning", fallback: "Recognizing text…"),
            emptyMessage: appLocalized("status.ocr.noText", fallback: "No text found in image"),
            extract: { await self.imageTextExtractor.extractText(from: $0) }
        )
    }

    @discardableResult
    func performCopyTextFromQRCode() async -> String? {
        await performImageExtraction(
            mode: .qr,
            scanningMessage: appLocalized("status.qr.scanning", fallback: "Scanning QR code…"),
            emptyMessage: appLocalized("status.qr.none", fallback: "No QR code found in image"),
            extract: { await self.imageTextExtractor.extractQRCode(from: $0) }
        )
    }

    func startCopyTextFromImageTask() {
        isActionsMenuOpen = false
        actionSearchQuery = ""
        cancelPendingImageExtraction()
        let token = UUID()
        activeImageExtractionToken = token
        activeImageExtractionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performCopyTextFromImage()
            if self.activeImageExtractionToken == token {
                self.activeImageExtractionTask = nil
                self.activeImageExtractionToken = nil
            }
        }
    }

    func startCopyTextFromQRCodeTask() {
        isActionsMenuOpen = false
        actionSearchQuery = ""
        cancelPendingImageExtraction()
        let token = UUID()
        activeImageExtractionToken = token
        activeImageExtractionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performCopyTextFromQRCode()
            if self.activeImageExtractionToken == token {
                self.activeImageExtractionTask = nil
                self.activeImageExtractionToken = nil
            }
        }
    }

    private func performImageExtraction(
        mode: ImageExtractionMode,
        scanningMessage: String,
        emptyMessage: String,
        extract: (Data) async -> String?
    ) async -> String? {
        guard let item = selectedItem, item.type == .image else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        imageExtractionGeneration &+= 1
        let generation = imageExtractionGeneration
        let expectedClearGeneration = store.currentClearGeneration()
        let itemID = item.id
        let capturedTarget = targetApplication
        let cacheKey = ImageExtractionCacheKey(contentHash: item.contentHash, mode: mode)

        if let cached = cachedImageExtraction(for: cacheKey) {
            switch cached {
            case .empty:
                showStatusBanner(emptyMessage)
                return nil
            case let .found(extracted):
                guard store.currentClearGeneration() == expectedClearGeneration,
                      store.items.contains(where: { $0.id == itemID }) else {
                    return nil
                }
                recordDerivedText(extracted, expectedClearGeneration: expectedClearGeneration)
                _ = await pasteDispatcher.copyText(extracted, target: capturedTarget)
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
              store.items.contains(where: { $0.id == itemID }) else {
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
              store.items.contains(where: { $0.id == itemID }) else {
            return nil
        }
        guard let extracted, !extracted.isEmpty else {
            storeImageExtractionCache(.empty, for: cacheKey)
            showStatusBanner(emptyMessage)
            return nil
        }
        storeImageExtractionCache(.found(extracted), for: cacheKey)
        recordDerivedText(extracted, expectedClearGeneration: expectedClearGeneration)
        let outcome = await pasteDispatcher.copyText(extracted, target: capturedTarget)
        if outcome == .failed {
            showPasteFailedBanner()
        }
        return extracted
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

    private func recordDerivedText(_ text: String, expectedClearGeneration: UInt64) {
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
        if let recorded = try? store.record(
            snapshot: snapshot,
            config: currentConfig,
            now: now(),
            expectedClearGeneration: expectedClearGeneration
        ) {
            reloadItems()
            selectedItemID = recorded.id
        }
    }

    @discardableResult
    func performSaveImage() -> Bool {
        guard let item = selectedItem, item.type == .image else {
            return false
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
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

    // MARK: - Rename & Edit Content

    func beginRename() {
        guard let item = selectedItem else {
            return
        }
        renameDraft = item.customTitle ?? ""
        renamingItemID = item.id
        activeOverlay = .rename
    }

    @discardableResult
    func confirmRename() -> Bool {
        guard let itemID = renamingItemID ?? selectedItem?.id else {
            activeOverlay = nil
            return false
        }
        let draft = renameDraft
        let renamed: ClipboardItem?
        do {
            renamed = try store.rename(id: itemID, customTitle: draft)
        } catch {
            showStorageErrorBanner()
            return false
        }
        guard renamed != nil else {
            activeOverlay = nil
            showEntryRemovedBanner()
            reloadItems()
            return false
        }
        activeOverlay = nil
        reloadItems()
        return true
    }

    func cancelRename() {
        activeOverlay = nil
    }

    func beginEditContent() {
        guard let item = selectedItem, supportsContentEditing(item) else {
            return
        }
        editDraft = item.plainText ?? item.urlString ?? item.color?.rawValue ?? item.title
        editingItemID = item.id
        activeOverlay = .editContent
    }

    @discardableResult
    func confirmEditContent() -> Bool {
        guard let item = editingItem, supportsContentEditing(item) else {
            let hadTarget = editingItemID != nil
            activeOverlay = nil
            if hadTarget {
                showEntryRemovedBanner()
                reloadItems()
            }
            return false
        }
        let draft = editDraft
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard draft.utf8.count <= BuferConstants.maxTextPayloadBytes else {
            showStatusBanner(
                appLocalized("status.edit.tooLarge", fallback: "Text is too large to save (2 MB max).")
            )
            return false
        }
        let updated: ClipboardItem?
        do {
            updated = try store.updateContent(id: item.id, newText: draft)
        } catch {
            showStorageErrorBanner()
            return false
        }
        guard updated != nil else {
            if !store.items.contains(where: { $0.id == item.id }) {
                activeOverlay = nil
                showEntryRemovedBanner()
                reloadItems()
            }
            return false
        }
        activeOverlay = nil
        inFlightLinkMetadataTasks.removeValue(forKey: item.id)?.task.cancel()
        attemptedLinkMetadataAt.removeValue(forKey: item.id)
        mediaCache.invalidateLinkMetadata(for: item.id)
        reloadItems()
        return true
    }

    func cancelEditContent() {
        activeOverlay = nil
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
            showStorageErrorBanner()
            return false
        }
        reloadItems()
        return true
    }

    private static let allowedLinkSchemes: Set<String> = [
        "http", "https", "ftp", "ftps", "mailto", "tel", "sms"
    ]

    func performOpenLink() {
        guard let item = selectedItem, item.type == .link else {
            return
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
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
        guard let item = selectedItem, item.type == .email else {
            return
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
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
        guard let item = selectedItem, item.type == .file else {
            return
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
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

    func performDeleteSelected() {
        guard let item = selectedItem else {
            return
        }
        isActionsMenuOpen = false
        let oldIndex = flatItemIndexByID[item.id] ?? 0
        do {
            _ = try store.delete(id: item.id)
        } catch {
            showStorageErrorBanner()
            return
        }
        inFlightLinkMetadataTasks.removeValue(forKey: item.id)?.task.cancel()
        selectedItemID = nil
        reloadItems()
        if !flatItems.isEmpty {
            let targetIndex = min(oldIndex, flatItems.count - 1)
            selectedItemID = flatItems[targetIndex].id
        }
        clampActionSelection()
    }

    func requestDeleteRecent() {
        guard totalItemCount > 0 else {
            return
        }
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
        let enabledIndices = windows.indices.filter { countRecentEntries(in: windows[$0]) > 0 }
        if !enabledIndices.isEmpty {
            if let currentPosition = enabledIndices.firstIndex(of: selectedDeleteRecentIndex) {
                let nextPosition = min(max(currentPosition + delta, 0), enabledIndices.count - 1)
                selectedDeleteRecentIndex = enabledIndices[nextPosition]
            } else {
                selectedDeleteRecentIndex = delta < 0 ? enabledIndices.last! : enabledIndices.first!
            }
        } else {
            selectedDeleteRecentIndex = min(max(selectedDeleteRecentIndex + delta, 0), windows.count - 1)
        }
        deleteRecentKeyboardScrollToken &+= 1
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
        let cutoff5m = currentNow.addingTimeInterval(-RecentDeleteWindow.fiveMinutes.duration)
        let cutoff15m = currentNow.addingTimeInterval(-RecentDeleteWindow.fifteenMinutes.duration)
        let cutoff1h = currentNow.addingTimeInterval(-RecentDeleteWindow.oneHour.duration)
        let cutoff24h = currentNow.addingTimeInterval(-RecentDeleteWindow.twentyFourHours.duration)

        var fiveMinutes = 0
        var fifteenMinutes = 0
        var oneHour = 0
        var twentyFourHours = 0

        for item in items where !item.isPinned {
            let copiedAt = item.lastCopiedAt
            if copiedAt >= cutoff24h {
                twentyFourHours += 1
                if copiedAt >= cutoff1h {
                    oneHour += 1
                    if copiedAt >= cutoff15m {
                        fifteenMinutes += 1
                        if copiedAt >= cutoff5m {
                            fiveMinutes += 1
                        }
                    }
                }
            }
        }

        deleteRecentCounts = [
            .fiveMinutes: fiveMinutes,
            .fifteenMinutes: fifteenMinutes,
            .oneHour: oneHour,
            .twentyFourHours: twentyFourHours
        ]
    }

    @discardableResult
    func confirmDeleteRecent(_ window: RecentDeleteWindow) -> Int {
        activeOverlay = nil
        cancelPendingImageExtraction()
        let cutoff = now().addingTimeInterval(-window.duration)
        let removed: Int
        do {
            removed = try store.deleteRecentUnpinned(since: cutoff)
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
    func confirmSelectedDeleteRecent() -> Int {
        let windows = RecentDeleteWindow.allCases
        guard windows.indices.contains(selectedDeleteRecentIndex) else {
            activeOverlay = nil
            return 0
        }
        let window = windows[selectedDeleteRecentIndex]
        guard countRecentEntries(in: window) > 0 else {
            return 0
        }
        return confirmDeleteRecent(window)
    }

    func cancelDeleteRecent() {
        activeOverlay = nil
    }

    func requestClearHistory() {
        guard totalItemCount > 0 else {
            return
        }
        activeOverlay = .clearConfirmation
    }

    @discardableResult
    func confirmClearHistory() -> Int {
        activeOverlay = nil
        cancelPendingImageExtraction()
        let removed: Int
        do {
            removed = try store.clearUnpinned()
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
            appLocalized("status.storageError", fallback: "Couldn't update history on disk.")
        )
    }

    private func showEntryRemovedBanner() {
        showStatusBanner(
            appLocalized("status.entryRemoved", fallback: "Entry is no longer in history.")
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

    private func deleteRecentAction() -> HistoryActionItem {
        HistoryActionItem(
            kind: .deleteRecent,
            title: appLocalized("actions.deleteRecent", fallback: "Delete Recent Entries…"),
            systemImage: "clock.arrow.circlepath",
            shortcutKeys: ["⇧", "⌘", "X"],
            isDestructive: true,
            group: .destructive,
            searchKeywords: ["delete", "recent", "remove", "history", "удалить", "недавние"]
        )
    }

    private func clearHistoryAction() -> HistoryActionItem {
        HistoryActionItem(
            kind: .clearHistory,
            title: appLocalized("actions.clearHistory", fallback: "Clear History"),
            systemImage: "trash.slash",
            shortcutKeys: ["⌃", "⇧", "X"],
            isDestructive: true,
            group: .destructive,
            searchKeywords: ["clear", "history", "wipe", "remove", "all", "очистить", "история"]
        )
    }

    private func clampActionSelection() {
        let count = filteredActions.count
        if count == 0 {
            selectedActionIndex = 0
        } else {
            selectedActionIndex = min(max(selectedActionIndex, 0), count - 1)
        }
    }
}
