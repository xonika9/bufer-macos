import AppKit
import BuferCore
import Foundation
import Observation
import UniformTypeIdentifiers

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

@MainActor
protocol ImageSaving: AnyObject {
    func savePNG(_ data: Data, suggestedName: String) -> Bool
}

@MainActor
final class SystemImageSaver: ImageSaving {
    func savePNG(_ data: Data, suggestedName: String) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedName.hasSuffix(".png")
            ? suggestedName
            : "\(suggestedName).png"
        guard panel.runModal() == .OK, let destination = panel.url else {
            return false
        }
        do {
            try data.write(to: destination, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

@MainActor
protocol ImageAnnotating: AnyObject {
    @discardableResult
    func openInPreview(_ data: Data, suggestedName: String) -> Bool
}

@MainActor
final class SystemImageAnnotator: ImageAnnotating {
    private let workspace: NSWorkspace
    private let fileManager: FileManager

    init(workspace: NSWorkspace = .shared, fileManager: FileManager = .default) {
        self.workspace = workspace
        self.fileManager = fileManager
    }

    @discardableResult
    func openInPreview(_ data: Data, suggestedName: String) -> Bool {
        guard !data.isEmpty else {
            return false
        }
        let tempDir = fileManager.temporaryDirectory.appendingPathComponent("bufer-preview", isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let safeBase = Self.sanitizedFilename(suggestedName)
            let uniqueSuffix = String(UUID().uuidString.prefix(8))
            let fileURL = tempDir.appendingPathComponent("\(safeBase)-\(uniqueSuffix).png", isDirectory: false)
            try data.write(to: fileURL, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

            if let previewURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
                workspace.open([fileURL], withApplicationAt: previewURL, configuration: NSWorkspace.OpenConfiguration())
                return true
            }
            return workspace.open(fileURL)
        } catch {
            return false
        }
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.map { scalar -> Character in
            let isAllowed = (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_"
            return isAllowed ? Character(scalar) : "-"
        }
        let collapsed = String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "Bufer-Image" : String(collapsed.prefix(48))
    }
}

@MainActor
protocol ItemSharing: AnyObject {
    @discardableResult
    func share(items: [Any]) -> Bool
}

@MainActor
final class NoopItemSharer: ItemSharing {
    func share(items: [Any]) -> Bool {
        false
    }
}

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

    init(
        kind: HistoryActionKind,
        title: String,
        systemImage: String,
        shortcutKeys: [String],
        isDestructive: Bool,
        group: HistoryActionGroup = .secondary,
        usesTargetAppIcon: Bool = false
    ) {
        self.kind = kind
        self.title = title
        self.systemImage = systemImage
        self.shortcutKeys = shortcutKeys
        self.isDestructive = isDestructive
        self.group = group
        self.usesTargetAppIcon = usesTargetAppIcon
    }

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
    var selectedItemID: UUID? {
        didSet {
            if let item = selectedItem, item.type == .link {
                ensureLinkMetadata(for: item)
            }
        }
    }
    var isActionsMenuOpen: Bool = false
    var actionSearchQuery: String = "" {
        didSet {
            let sanitized = Self.sanitizeSingleLineQuery(actionSearchQuery)
            if sanitized != actionSearchQuery {
                actionSearchQuery = sanitized
                return
            }
            if actionSearchQuery != oldValue {
                selectedActionIndex = 0
                clampActionSelection()
            }
        }
    }
    var selectedActionIndex: Int = 0
    private(set) var actionKeyboardScrollToken: Int = 0
    var isFilterMenuOpen: Bool = false
    var selectedFilterIndex: Int = 0
    var isClearConfirmationPresented: Bool = false
    var isDeleteRecentPresented: Bool = false
    var selectedDeleteRecentIndex: Int = 0
    var isQuickLookPresented: Bool = false
    var isRenameOverlayPresented: Bool = false
    var renameDraft: String = "" {
        didSet {
            let sanitized = Self.sanitizeSingleLineQuery(renameDraft)
            if sanitized != renameDraft {
                renameDraft = sanitized
            }
        }
    }
    var isEditOverlayPresented: Bool = false
    var editDraft: String = ""
    private(set) var isSavePanelPresented: Bool = false
    var isSharePickerPresented: Bool = false
    private(set) var statusBannerMessage: String?

    var targetAppName: String?
    var isAccessibilityGranted: Bool
    private(set) var totalItemCount: Int = 0
    private(set) var searchFocusRequestID: Int = 0

    @ObservationIgnored let store: HistoryStore
    @ObservationIgnored var targetApplication: TargetApplication?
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
    @ObservationIgnored private let linkPreviewImageCache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 12
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored private var linkPreviewImageCacheKeys: Set<UUID> = []
    @ObservationIgnored private var linkFaviconCache: [UUID: NSImage] = [:]
    @ObservationIgnored private var attemptedLinkMetadataIDs: Set<UUID> = []
    @ObservationIgnored private var inFlightLinkMetadataTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var appIconCache: [String: NSImage] = [:]
    @ObservationIgnored private var fileTextPreviewCache: [UUID: String?] = [:]
    @ObservationIgnored private var statusBannerTask: Task<Void, Never>?
    @ObservationIgnored private var suppressesFilterReload = false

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
        configProvider: @escaping () -> BuferConfig = { .default }
    ) {
        self.store = store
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
            let format = appLocalized("entry.imageTitle", fallback: "Image (%d×%d)")
            return String(format: format, image.width, image.height)
        }
        if item.type == .text, item.plainText == nil {
            return appLocalized("entry.richText.title", fallback: "Formatted text")
        }
        return item.title
    }

    var filteredActions: [HistoryActionItem] {
        let all = availableActions
        let trimmed = actionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return all
        }
        let terms = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return all.filter { action in
            terms.allSatisfy { term in
                action.title.localizedStandardContains(term)
            }
        }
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
                return [deleteRecentAction(), clearHistoryAction()]
            }
            return []
        }

        let pasteTitle: String
        if isAccessibilityGranted,
           let name = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            pasteTitle = String(
                format: appLocalized("history.action.pasteTo", fallback: "Paste to %@"),
                name
            )
        } else {
            pasteTitle = appLocalized("actions.paste", fallback: "Paste")
        }

        var actions: [HistoryActionItem] = [
            HistoryActionItem(
                kind: .paste,
                title: pasteTitle,
                systemImage: "doc.on.clipboard",
                shortcutKeys: ["↵"],
                isDestructive: false,
                group: .primary,
                usesTargetAppIcon: true
            )
        ]

        if supportsPlainTextPaste(item) {
            actions.append(
                HistoryActionItem(
                    kind: .pasteWithoutFormatting,
                    title: appLocalized("actions.pastePlainText", fallback: "Paste Without Formatting"),
                    systemImage: "doc.plaintext",
                    shortcutKeys: ["⇧", "↵"],
                    isDestructive: false,
                    group: .primary
                )
            )
        }

        if item.type == .image {
            actions.append(
                HistoryActionItem(
                    kind: .pasteAsPNG,
                    title: appLocalized("actions.pasteAsPNG", fallback: "Paste as PNG"),
                    systemImage: "photo.on.rectangle",
                    shortcutKeys: ["⇧", "↵"],
                    isDestructive: false,
                    group: .primary
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .pasteAndKeepOpen,
                title: appLocalized("actions.pasteKeepOpen", fallback: "Paste and Keep Window Open"),
                systemImage: "doc.on.clipboard",
                shortcutKeys: ["⌥", "↵"],
                isDestructive: false,
                group: .primary,
                usesTargetAppIcon: true
            )
        )

        actions.append(
            HistoryActionItem(
                kind: .copy,
                title: appLocalized("actions.copy", fallback: "Copy"),
                systemImage: "doc.on.doc",
                shortcutKeys: ["⌘", "C"],
                isDestructive: false,
                group: .primary
            )
        )

        if !isAccessibilityGranted {
            actions.append(
                HistoryActionItem(
                    kind: .enableAutoPaste,
                    title: appLocalized("actions.enableAutoPaste", fallback: "Enable Auto-Paste…"),
                    systemImage: "hand.raised",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .primary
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
                group: .secondary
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
                    group: .secondary
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyColorRGB,
                    title: appLocalized("actions.copyRGB", fallback: "Copy RGB"),
                    systemImage: "paintpalette",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyColorHSL,
                    title: appLocalized("actions.copyHSL", fallback: "Copy HSL"),
                    systemImage: "circle.lefthalf.filled",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyColorOKLCH,
                    title: appLocalized("actions.copyOKLCH", fallback: "Copy OKLCH"),
                    systemImage: "swatchpalette",
                    shortcutKeys: [],
                    isDestructive: false,
                    group: .secondary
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
                    group: .secondary
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .saveImage,
                    title: appLocalized("actions.saveImage", fallback: "Save Image…"),
                    systemImage: "square.and.arrow.down",
                    shortcutKeys: ["⌘", "S"],
                    isDestructive: false,
                    group: .secondary
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyTextFromImage,
                    title: appLocalized("actions.copyTextFromImage", fallback: "Copy Text from Image"),
                    systemImage: "text.viewfinder",
                    shortcutKeys: ["⌥", "⌘", "C"],
                    isDestructive: false,
                    group: .secondary
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyTextFromQRCode,
                    title: appLocalized("actions.copyTextFromQRCode", fallback: "Copy Text from QR Code"),
                    systemImage: "qrcode.viewfinder",
                    shortcutKeys: ["⌥", "⇧", "⌘", "C"],
                    isDestructive: false,
                    group: .secondary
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
                group: .secondary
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
                    group: .secondary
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
                group: .secondary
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
                group: .secondary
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
                    group: .secondary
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
                    group: .secondary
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
                    group: .secondary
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
                group: .destructive
            )
        )
        actions.append(deleteRecentAction())
        actions.append(clearHistoryAction())
        return actions
    }

    // MARK: - Loading and selection

    func reloadItems() {
        let allItems = store.items
        let validIDs = Set(allItems.map(\.id))
        thumbnailCache = thumbnailCache.filter { validIDs.contains($0.key) }
        linkFaviconCache = linkFaviconCache.filter { validIDs.contains($0.key) }
        fileTextPreviewCache = fileTextPreviewCache.filter { validIDs.contains($0.key) }
        attemptedLinkMetadataIDs.formIntersection(validIDs)
        for id in fullImageCacheKeys where !validIDs.contains(id) {
            fullImageCache.removeObject(forKey: id as NSUUID)
        }
        fullImageCacheKeys.formIntersection(validIDs)
        for id in linkPreviewImageCacheKeys where !validIDs.contains(id) {
            linkPreviewImageCache.removeObject(forKey: id as NSUUID)
        }
        linkPreviewImageCacheKeys.formIntersection(validIDs)
        for (id, task) in inFlightLinkMetadataTasks where !validIDs.contains(id) {
            task.cancel()
            inFlightLinkMetadataTasks.removeValue(forKey: id)
        }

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
        prefetchLinkMetadata(for: items)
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
        requestSearchFocus()
    }

    func requestSearchFocus() {
        searchFocusRequestID &+= 1
    }

    func dismissOverlays() {
        isActionsMenuOpen = false
        actionSearchQuery = ""
        isFilterMenuOpen = false
        isClearConfirmationPresented = false
        isDeleteRecentPresented = false
        isQuickLookPresented = false
        isRenameOverlayPresented = false
        isEditOverlayPresented = false
        selectedActionIndex = 0
    }

    func openSettings() {
        dismissOverlays()
        onOpenSettings?()
    }

    // MARK: - Filter menu (⌘P)

    func toggleFilterMenu() {
        if isFilterMenuOpen {
            isFilterMenuOpen = false
            return
        }
        isActionsMenuOpen = false
        selectedFilterIndex = ClipboardFilterType.allCases.firstIndex(of: selectedFilter) ?? 0
        isFilterMenuOpen = true
    }

    func moveFilterSelection(delta: Int) {
        let count = ClipboardFilterType.allCases.count
        guard isFilterMenuOpen, count > 0 else {
            return
        }
        selectedFilterIndex = min(max(selectedFilterIndex + delta, 0), count - 1)
    }

    func confirmFilterSelection() {
        let filters = ClipboardFilterType.allCases
        guard filters.indices.contains(selectedFilterIndex) else {
            isFilterMenuOpen = false
            return
        }
        selectedFilter = filters[selectedFilterIndex]
        isFilterMenuOpen = false
    }

    func selectFilter(_ filter: ClipboardFilterType) {
        selectedFilter = filter
        isFilterMenuOpen = false
    }

    // MARK: - Link metadata fetching & caches

    func handleFetchLinkPreviewsSettingChanged(_ enabled: Bool) {
        if enabled {
            attemptedLinkMetadataIDs.removeAll()
            prefetchLinkMetadata(for: flatItems)
        } else {
            for task in inFlightLinkMetadataTasks.values {
                task.cancel()
            }
            inFlightLinkMetadataTasks.removeAll()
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

    func ensureLinkMetadata(for item: ClipboardItem) {
        guard configProvider().fetchLinkPreviews,
              let fetcher = linkMetadataFetcher,
              needsLinkMetadataFetch(for: item),
              let urlString = item.urlString,
              !urlString.isEmpty,
              !attemptedLinkMetadataIDs.contains(item.id),
              inFlightLinkMetadataTasks[item.id] == nil else {
            return
        }

        attemptedLinkMetadataIDs.insert(item.id)
        let itemID = item.id
        let store = self.store
        let nowProvider = self.now
        let task = Task { [weak self] in
            let fetched = await fetcher.fetchMetadata(for: urlString)
            guard !Task.isCancelled else { return }
            if let fetched, !fetched.isEmpty {
                _ = try? store.updateLinkMetadata(
                    id: itemID,
                    pageTitle: fetched.pageTitle,
                    previewImageData: fetched.previewImageData,
                    faviconData: fetched.faviconData,
                    fetchedAt: nowProvider()
                )
            }
            await MainActor.run {
                guard let self else { return }
                self.inFlightLinkMetadataTasks.removeValue(forKey: itemID)
                self.linkPreviewImageCache.removeObject(forKey: itemID as NSUUID)
                self.linkPreviewImageCacheKeys.remove(itemID)
                self.linkFaviconCache.removeValue(forKey: itemID)
                if fetched != nil {
                    self.reloadItems()
                }
            }
        }
        inFlightLinkMetadataTasks[itemID] = task
    }

    private func prefetchLinkMetadata(for items: [ClipboardItem]) {
        guard configProvider().fetchLinkPreviews, linkMetadataFetcher != nil else {
            return
        }
        var scheduled = 0
        for item in items where needsLinkMetadataFetch(for: item) {
            ensureLinkMetadata(for: item)
            scheduled += 1
            if scheduled >= 8 {
                break
            }
        }
    }

    func linkPreviewImage(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.previewImageFilename != nil else {
            return nil
        }
        let key = item.id as NSUUID
        if let cached = linkPreviewImageCache.object(forKey: key) {
            return cached
        }
        guard let data = store.readLinkPreviewImageData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        linkPreviewImageCache.setObject(image, forKey: key, cost: Self.decodedByteCost(of: image))
        linkPreviewImageCacheKeys.insert(item.id)
        return image
    }

    func linkFavicon(for item: ClipboardItem) -> NSImage? {
        guard item.linkMetadata?.faviconFilename != nil else {
            return nil
        }
        if let cached = linkFaviconCache[item.id] {
            return cached
        }
        guard let data = store.readLinkFaviconData(for: item),
              let image = NSImage(data: data) else {
            return nil
        }
        linkFaviconCache[item.id] = image
        return image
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
        linkPreviewImageCache.removeAllObjects()
        linkPreviewImageCacheKeys.removeAll()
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
        linkFaviconCache.removeAll()
        fileTextPreviewCache.removeAll()
        releaseFullImageCache()
        appIconCache.removeAll()
    }

    func fileTextPreview(for item: ClipboardItem) -> String? {
        guard item.type == .file, item.files.count == 1, let file = item.files.first else {
            return nil
        }
        if let cached = fileTextPreviewCache[item.id] {
            return cached
        }
        let preview = Self.readTextFilePreview(atPath: file.path)
        fileTextPreviewCache[item.id] = preview
        return preview
    }

    private static let previewableTextExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "yaml", "yml", "toml", "xml", "html", "htm",
        "css", "scss", "js", "mjs", "cjs", "ts", "tsx", "jsx", "swift", "py", "rb",
        "go", "rs", "c", "h", "cpp", "hpp", "m", "mm", "java", "kt", "sh", "zsh",
        "bash", "fish", "sql", "csv", "tsv", "ini", "conf", "cfg", "env", "log",
        "gitignore", "dockerfile", "makefile", "strings", "plist"
    ]

    private static func readTextFilePreview(atPath path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let baseName = url.lastPathComponent.lowercased()
        let isKnownTextName = previewableTextExtensions.contains(ext)
            || baseName == "readme" || baseName == "license" || baseName == "makefile"
            || baseName == "dockerfile" || baseName == "agents.md"
        guard isKnownTextName else {
            return nil
        }

        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else {
            return nil
        }
        defer { Darwin.close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0,
              info.st_size <= 512 * 1024 else {
            return nil
        }

        let maxBytes = min(Int(info.st_size), 8 * 1024)
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        let bytesRead = Darwin.read(fd, &buffer, maxBytes)
        guard bytesRead > 0 else {
            return nil
        }
        let slice = buffer.prefix(bytesRead)
        guard !slice.contains(0) else {
            return nil
        }
        guard let decoded = String(bytes: slice, encoding: .utf8) else {
            return nil
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : decoded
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
            actionSearchQuery = ""
            requestSearchFocus()
            return
        }
        isFilterMenuOpen = false
        guard !availableActions.isEmpty else {
            isActionsMenuOpen = false
            selectedActionIndex = 0
            return
        }
        actionSearchQuery = ""
        selectedActionIndex = 0
        isActionsMenuOpen = true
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
        isActionsMenuOpen = false
        actionSearchQuery = ""
        await performAction(kind)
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
            _ = await performCopyTextFromImage()
        case .copyTextFromQRCode:
            _ = await performCopyTextFromQRCode()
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

    @discardableResult
    func performPrimaryAction() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        return await pasteDispatcher.paste(item: item, target: targetApplication)
    }

    @discardableResult
    func performPasteAndKeepOpen() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        let outcome = await pasteDispatcher.pasteAndKeepOpen(item: item, target: targetApplication)
        if outcome == .copiedOnly {
            showStatusBanner(appLocalized("history.action.copyDone", fallback: "Copied"))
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
        let shareables = shareableItems(for: item)
        guard !shareables.isEmpty else {
            return false
        }
        return itemSharer.share(items: shareables)
    }

    func shareableItems(for item: ClipboardItem) -> [Any] {
        switch item.type {
        case .image:
            if let data = store.readImageData(for: item), let image = NSImage(data: data) {
                return [image]
            }
            return []
        case .file:
            return item.files.compactMap { file in
                FileManager.default.fileExists(atPath: file.path) ? URL(fileURLWithPath: file.path) : nil
            }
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
        guard let item = selectedItem, item.type == .image,
              let data = store.readImageData(for: item) else {
            return false
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        let baseName: String
        if item.hasCustomTitle {
            baseName = item.displayTitle
        } else if let image = item.image {
            baseName = "Bufer-\(image.width)x\(image.height)"
        } else {
            baseName = "Bufer-Image"
        }
        return imageAnnotator.openInPreview(data, suggestedName: baseName)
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
    func performPasteAsPNG() async -> PasteOutcome? {
        guard let item = selectedItem, item.type == .image else {
            return nil
        }
        isActionsMenuOpen = false
        return await pasteDispatcher.pastePNG(item: item, target: targetApplication)
    }

    @discardableResult
    func performCopy() async -> PasteOutcome? {
        guard let item = selectedItem else {
            return nil
        }
        isActionsMenuOpen = false
        return await pasteDispatcher.copy(item: item, target: targetApplication)
    }

    enum ColorCopyFormat {
        case hex
        case rgb
        case hsl
        case oklch
    }

    @discardableResult
    func performCopyColorFormat(
        _ format: ColorCopyFormat,
        closePanelOnSuccess: Bool = true
    ) async -> PasteOutcome? {
        guard let item = selectedItem, let color = item.color else {
            return nil
        }
        isActionsMenuOpen = false
        let formatted: String
        switch format {
        case .hex:
            formatted = color.hexString
        case .rgb:
            formatted = color.rgbString
        case .hsl:
            formatted = color.hslString
        case .oklch:
            formatted = color.oklchString
        }
        let outcome = await pasteDispatcher.copyText(
            formatted,
            target: targetApplication,
            closePanelOnSuccess: closePanelOnSuccess
        )
        if !closePanelOnSuccess, outcome == .copiedOnly {
            showStatusBanner("\(appLocalized("history.action.copyDone", fallback: "Copied")): \(formatted)")
        }
        return outcome
    }

    func performEnableAutoPaste() {
        isActionsMenuOpen = false
        actionSearchQuery = ""
        if !accessibilityChecker.isTrusted {
            accessibilityChecker.requestTrustPrompt()
        }
        _ = urlOpener.open(AccessibilitySettingsLink.url)
    }

    @discardableResult
    func performCopyTextFromImage() async -> String? {
        guard let item = selectedItem, item.type == .image,
              let imageData = store.readImageData(for: item) else {
            showStatusBanner(appLocalized("status.ocr.noText", fallback: "No text found in image"))
            return nil
        }
        isActionsMenuOpen = false
        guard let extracted = await imageTextExtractor.extractText(from: imageData),
              !extracted.isEmpty else {
            showStatusBanner(appLocalized("status.ocr.noText", fallback: "No text found in image"))
            return nil
        }
        recordDerivedText(extracted)
        _ = await pasteDispatcher.copyText(extracted, target: targetApplication)
        return extracted
    }

    @discardableResult
    func performCopyTextFromQRCode() async -> String? {
        guard let item = selectedItem, item.type == .image,
              let imageData = store.readImageData(for: item) else {
            showStatusBanner(appLocalized("status.qr.none", fallback: "No QR code found in image"))
            return nil
        }
        isActionsMenuOpen = false
        guard let extracted = await imageTextExtractor.extractQRCode(from: imageData),
              !extracted.isEmpty else {
            showStatusBanner(appLocalized("status.qr.none", fallback: "No QR code found in image"))
            return nil
        }
        recordDerivedText(extracted)
        _ = await pasteDispatcher.copyText(extracted, target: targetApplication)
        return extracted
    }

    private func recordDerivedText(_ text: String) {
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
        if let recorded = try? store.record(snapshot: snapshot, config: currentConfig, now: now()) {
            reloadItems()
            selectedItemID = recorded.id
        }
    }

    @discardableResult
    func performSaveImage() -> Bool {
        guard let item = selectedItem, item.type == .image,
              let data = store.readImageData(for: item) else {
            return false
        }
        isActionsMenuOpen = false
        let baseName: String
        if item.hasCustomTitle {
            baseName = item.displayTitle
        } else if let image = item.image {
            baseName = "Bufer-\(image.width)x\(image.height)"
        } else {
            baseName = "Bufer-Image"
        }
        isSavePanelPresented = true
        defer { isSavePanelPresented = false }
        let saved = imageSaver.savePNG(data, suggestedName: baseName)
        if saved {
            showStatusBanner(appLocalized("status.image.saved", fallback: "Image saved"))
        }
        return saved
    }

    func toggleQuickLook() {
        if isQuickLookPresented {
            isQuickLookPresented = false
            return
        }
        guard selectedItem != nil else {
            return
        }
        isActionsMenuOpen = false
        isFilterMenuOpen = false
        isQuickLookPresented = true
    }

    // MARK: - Rename & Edit Content

    func beginRename() {
        guard let item = selectedItem else {
            return
        }
        isActionsMenuOpen = false
        isFilterMenuOpen = false
        isQuickLookPresented = false
        renameDraft = item.customTitle ?? ""
        isRenameOverlayPresented = true
    }

    @discardableResult
    func confirmRename() -> Bool {
        guard let item = selectedItem else {
            isRenameOverlayPresented = false
            return false
        }
        let draft = renameDraft
        isRenameOverlayPresented = false
        do {
            _ = try store.rename(id: item.id, customTitle: draft)
        } catch {
            return false
        }
        reloadItems()
        requestSearchFocus()
        return true
    }

    func cancelRename() {
        isRenameOverlayPresented = false
        requestSearchFocus()
    }

    func beginEditContent() {
        guard let item = selectedItem, supportsContentEditing(item) else {
            return
        }
        isActionsMenuOpen = false
        isFilterMenuOpen = false
        isQuickLookPresented = false
        editDraft = item.plainText ?? item.urlString ?? item.color?.rawValue ?? item.title
        isEditOverlayPresented = true
    }

    @discardableResult
    func confirmEditContent() -> Bool {
        guard let item = selectedItem, supportsContentEditing(item) else {
            isEditOverlayPresented = false
            return false
        }
        let draft = editDraft
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        isEditOverlayPresented = false
        do {
            let updated = try store.updateContent(id: item.id, newText: draft)
            if updated == nil {
                return false
            }
        } catch {
            return false
        }
        attemptedLinkMetadataIDs.remove(item.id)
        linkPreviewImageCache.removeObject(forKey: item.id as NSUUID)
        linkPreviewImageCacheKeys.remove(item.id)
        linkFaviconCache.removeValue(forKey: item.id)
        reloadItems()
        requestSearchFocus()
        return true
    }

    func cancelEditContent() {
        isEditOverlayPresented = false
        requestSearchFocus()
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

    func performComposeEmail() {
        guard let item = selectedItem, item.type == .email else {
            return
        }
        let candidate = item.urlString ?? item.plainText.map { $0.lowercased().hasPrefix("mailto:") ? $0 : "mailto:\($0)" }
        guard let rawURL = candidate, let url = URL(string: rawURL) else {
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

    func requestDeleteRecent() {
        guard totalItemCount > 0 else {
            return
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        isFilterMenuOpen = false
        isQuickLookPresented = false
        isClearConfirmationPresented = false
        selectedDeleteRecentIndex = 0
        isDeleteRecentPresented = true
    }

    func moveDeleteRecentSelection(delta: Int) {
        let count = RecentDeleteWindow.allCases.count
        guard isDeleteRecentPresented, count > 0 else {
            return
        }
        selectedDeleteRecentIndex = min(max(selectedDeleteRecentIndex + delta, 0), count - 1)
    }

    func countRecentEntries(in window: RecentDeleteWindow) -> Int {
        let cutoff = now().addingTimeInterval(-window.duration)
        return store.countRecentUnpinned(since: cutoff)
    }

    @discardableResult
    func confirmDeleteRecent(_ window: RecentDeleteWindow) -> Int {
        isDeleteRecentPresented = false
        let cutoff = now().addingTimeInterval(-window.duration)
        let removed: Int
        do {
            removed = try store.deleteRecentUnpinned(since: cutoff)
        } catch {
            return 0
        }
        if removed > 0 {
            clearCaches()
            selectedItemID = nil
            reloadItems()
        }
        requestSearchFocus()
        return removed
    }

    @discardableResult
    func confirmSelectedDeleteRecent() -> Int {
        let windows = RecentDeleteWindow.allCases
        guard windows.indices.contains(selectedDeleteRecentIndex) else {
            isDeleteRecentPresented = false
            return 0
        }
        return confirmDeleteRecent(windows[selectedDeleteRecentIndex])
    }

    func cancelDeleteRecent() {
        isDeleteRecentPresented = false
        requestSearchFocus()
    }

    func requestClearHistory() {
        guard totalItemCount > 0 else {
            return
        }
        isActionsMenuOpen = false
        actionSearchQuery = ""
        isFilterMenuOpen = false
        isQuickLookPresented = false
        isDeleteRecentPresented = false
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

    // MARK: - Status banner

    func showStatusBanner(_ message: String) {
        statusBannerTask?.cancel()
        statusBannerMessage = message
        statusBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.statusBannerMessage = nil
        }
    }

    func clearStatusBanner() {
        statusBannerTask?.cancel()
        statusBannerTask = nil
        statusBannerMessage = nil
    }

    // MARK: - Helpers

    func supportsPlainTextPaste(_ item: ClipboardItem) -> Bool {
        guard item.plainText?.isEmpty == false else {
            return false
        }
        switch item.type {
        case .text, .link, .email, .color:
            return true
        case .image, .file:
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
            group: .destructive
        )
    }

    private func clearHistoryAction() -> HistoryActionItem {
        HistoryActionItem(
            kind: .clearHistory,
            title: appLocalized("actions.clearHistory", fallback: "Clear History"),
            systemImage: "trash.slash",
            shortcutKeys: ["⌃", "⇧", "X"],
            isDestructive: true,
            group: .destructive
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
