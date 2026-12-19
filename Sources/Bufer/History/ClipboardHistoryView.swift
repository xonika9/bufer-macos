import AppKit
import BuferCore
import SwiftUI

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView {
        DragNSView()
    }

    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

struct SingleLineSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let fontSize: CGFloat
    let focusRequestID: Int
    let accessibilityIdentifier: String
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: fontSize, weight: .regular)
        field.textColor = NSColor(AppTheme.text)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: NSColor(AppTheme.textFaint)
            ]
        )
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(accessibilityIdentifier)
        field.setAccessibilityLabel(accessibilityLabel)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.text = $text
        let sanitized = HistoryViewModel.sanitizeSingleLineQuery(text)
        if nsView.stringValue != sanitized {
            let hadMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
            if !hadMarkedText {
                nsView.stringValue = sanitized
            }
        }
        nsView.textColor = NSColor(AppTheme.text)
        nsView.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: NSColor(AppTheme.textFaint)
            ]
        )
        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            DispatchQueue.main.async {
                guard let window = nsView.window, window.isVisible else { return }
                if window.firstResponder !== nsView.currentEditor() {
                    window.makeFirstResponder(nsView)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var lastFocusRequestID: Int = -1

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else {
                return
            }
            let raw = field.stringValue
            let sanitized = HistoryViewModel.sanitizeSingleLineQuery(raw)
            if sanitized != raw {
                let editor = field.currentEditor() as? NSTextView
                let selection = editor?.selectedRange()
                field.stringValue = sanitized
                if let editor, let selection {
                    let clamped = min(selection.location, (sanitized as NSString).length)
                    editor.setSelectedRange(NSRange(location: clamped, length: 0))
                }
            }
            if text.wrappedValue != sanitized {
                text.wrappedValue = sanitized
            }
        }
    }
}

struct ClipboardHistoryView: View {
    let model: HistoryViewModel

    @State private var isAppPillHovering = false
    @State private var isFilterHovering = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            bodyArea
        }
        .frame(width: 760, height: 490)
        .background(AppTheme.glassTint)
        .overlay(alignment: .bottom) {
            bottomPills
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .overlay {
            if model.isFilterMenuOpen {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.isFilterMenuOpen = false
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.isFilterMenuOpen {
                TypeFilterMenuView(model: model, titleProvider: filterTitle(_:))
                    .padding(.top, 46)
                    .padding(.trailing, 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
            }
        }
        .overlay {
            if model.isActionsMenuOpen {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.toggleActionsMenu()
                    }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.isActionsMenuOpen {
                ActionsMenuView(model: model)
                    .padding(.trailing, 14)
                    .padding(.bottom, 58)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
            }
        }
        .overlay(alignment: .bottom) {
            if let message = model.statusBannerMessage {
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                    .padding(.bottom, 58)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityIdentifier("history.statusBanner")
            }
        }
        .overlay {
            if model.isQuickLookPresented, let item = model.selectedItem {
                ZStack {
                    Color.black.opacity(0.20)
                        .ignoresSafeArea()
                        .onTapGesture {
                            model.toggleQuickLook()
                        }
                    QuickLookOverlayView(item: item, model: model)
                }
            }
        }
        .overlay {
            if model.isRenameOverlayPresented {
                ZStack {
                    Color.black.opacity(0.18)
                        .ignoresSafeArea()
                    RenameEntryOverlayView(model: model)
                }
            }
        }
        .overlay {
            if model.isEditOverlayPresented {
                ZStack {
                    Color.black.opacity(0.18)
                        .ignoresSafeArea()
                    EditContentOverlayView(model: model)
                }
            }
        }
        .overlay {
            if model.isDeleteRecentPresented {
                ZStack {
                    Color.black.opacity(0.18)
                        .ignoresSafeArea()
                    DeleteRecentOverlayView(model: model)
                }
                .accessibilityIdentifier("history.deleteRecentContainer")
            }
        }
        .overlay {
            if model.isClearConfirmationPresented {
                ZStack {
                    Color.black.opacity(0.18)
                        .ignoresSafeArea()
                    ClearHistoryConfirmationView(model: model)
                }
                .accessibilityIdentifier("history.clearConfirmationOverlay")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: ClipboardPanelController.cornerRadius, style: .circular))
        .overlay(
            RoundedRectangle(cornerRadius: ClipboardPanelController.cornerRadius, style: .circular)
                .strokeBorder(AppTheme.panelRim, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .animation(.easeOut(duration: 0.12), value: model.isActionsMenuOpen)
        .animation(.easeOut(duration: 0.12), value: model.isFilterMenuOpen)
        .animation(.easeOut(duration: 0.12), value: model.isQuickLookPresented)
        .animation(.easeOut(duration: 0.12), value: model.isRenameOverlayPresented)
        .animation(.easeOut(duration: 0.12), value: model.isEditOverlayPresented)
        .animation(.easeOut(duration: 0.12), value: model.isDeleteRecentPresented)
        .animation(.easeOut(duration: 0.12), value: model.isClearConfirmationPresented)
        .animation(.easeOut(duration: 0.14), value: model.statusBannerMessage)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(AppTheme.textFaint)

                SingleLineSearchField(
                    text: Binding(
                        get: { model.searchQuery },
                        set: { model.searchQuery = HistoryViewModel.sanitizeSingleLineQuery($0) }
                    ),
                    placeholder: appLocalized("history.searchPlaceholder", fallback: "Type to filter entries…"),
                    fontSize: 17,
                    focusRequestID: model.searchFocusRequestID,
                    accessibilityIdentifier: "history.searchField",
                    accessibilityLabel: appLocalized("history.searchPlaceholder", fallback: "Type to filter entries…")
                )
                .frame(height: 24)
                .accessibilityIdentifier("history.searchField")

                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                        model.requestSearchFocus()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.textFaint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history.searchClearButton")
                    .accessibilityLabel(Text(appLocalized("confirm.cancel", fallback: "Cancel")))
                }
            }

            Spacer(minLength: 8)

            filterButton
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .background(WindowDragArea())
    }

    private var filterButton: some View {
        Button {
            model.toggleFilterMenu()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 12, weight: .medium))
                Text(filterTitle(model.selectedFilter))
                    .font(.system(size: 13, weight: .regular))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(AppTheme.textFaint)
            }
            .foregroundStyle(AppTheme.textSoft)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isFilterHovering || model.isFilterMenuOpen ? AppTheme.hoverTint : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            isFilterHovering = hovering
        }
        .help("\(filterTitle(model.selectedFilter)) (⌘P)")
        .accessibilityIdentifier("history.typeFilter")
        .accessibilityLabel(Text(filterTitle(model.selectedFilter)))
    }

    // MARK: - Body

    @ViewBuilder
    private var bodyArea: some View {
        if model.sections.isEmpty {
            emptyState
        } else {
            splitBody
        }
    }

    private var emptyState: some View {
        let isEmptyHistory = model.totalItemCount == 0
        let title = isEmptyHistory
            ? appLocalized("history.empty.title", fallback: "No clipboard history yet")
            : appLocalized("history.emptySearch.title", fallback: "No results")
        let detail = isEmptyHistory
            ? appLocalized("history.empty.detail", fallback: "Copy something and it will appear here.")
            : appLocalized("history.emptySearch.detail", fallback: "Try a different search or filter.")

        return VStack(spacing: 8) {
            Image(systemName: isEmptyHistory ? "clipboard" : "magnifyingglass")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(AppTheme.textFaint)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.text)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.textSoft)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
        .accessibilityIdentifier("history.emptyState")
    }

    private var splitBody: some View {
        HStack(spacing: 0) {
            entryList
                .frame(width: 290)

            Rectangle()
                .fill(AppTheme.hairline.opacity(0.65))
                .frame(width: 1)
                .padding(.top, 4)
                .padding(.bottom, 54)

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var entryList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.sections) { section in
                        sectionView(section)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .padding(.bottom, 68)
            }
            .scrollIndicators(.hidden)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.035),
                        .init(color: .black, location: 0.78),
                        .init(color: .black.opacity(0.32), location: 0.88),
                        .init(color: .black.opacity(0.06), location: 0.94),
                        .init(color: .clear, location: 0.985)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .accessibilityIdentifier("history.list")
            .onChange(of: model.selectedItemID) { _, newID in
                guard let newID else {
                    return
                }
                withAnimation(.easeInOut(duration: 0.12)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func sectionView(_ section: HistorySection) -> some View {
        let offset = offsetBefore(section)
        return VStack(alignment: .leading, spacing: 2) {
            Text(HistoryFormatting.sectionTitle(for: section.kind))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AppTheme.textFaint)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)

            ForEach(Array(section.items.enumerated()), id: \.element.id) { localIndex, item in
                let index = offset + localIndex
                EntryRowView(
                    item: item,
                    isSelected: model.selectedItemID == item.id,
                    index: index,
                    thumbnail: item.type == .image ? model.thumbnailImage(for: item) : nil,
                    favicon: item.type == .link ? model.linkFavicon(for: item) : nil,
                    fileIcon: item.type == .file ? model.fileIcon(for: item) : nil,
                    onSelect: {
                        model.selectItem(item.id)
                    }
                )
                .id(item.id)
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        model.selectItem(item.id)
                        Task { @MainActor in
                            _ = await model.performPrimaryAction()
                        }
                    }
                )
            }
        }
    }

    private func offsetBefore(_ section: HistorySection) -> Int {
        var offset = 0
        for candidate in model.sections {
            if candidate.id == section.id {
                break
            }
            offset += candidate.items.count
        }
        return offset
    }

    private var detailPane: some View {
        VStack(spacing: 0) {
            if let item = model.selectedItem {
                EntryPreviewView(item: item, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView {
                    EntryInformationView(item: item, model: model)
                }
                .scrollIndicators(.hidden)
                .frame(height: 196)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.72),
                            .init(color: .black.opacity(0.32), location: 0.86),
                            .init(color: .black.opacity(0.05), location: 0.94),
                            .init(color: .clear, location: 0.99)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Bottom pills

    private var bottomPills: some View {
        HStack(alignment: .center, spacing: 10) {
            appBadgePill
            WindowDragArea()
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
            primaryActionsPill
        }
    }

    private var appBadgePill: some View {
        Button {
            model.openSettings()
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(AppTheme.appBadge)
                    .frame(width: 20, height: 20)
                    .overlay(
                        Image(systemName: "clipboard")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Color.white)
                    )

                Text(appLocalized("settings.appName", fallback: "Bufer"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(AppTheme.text)
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .glassEffect(.regular, in: .capsule)
            .overlay(
                Capsule()
                    .fill(isAppPillHovering ? AppTheme.hoverTint : Color.clear)
            )
            .overlay(
                Capsule()
                    .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            isAppPillHovering = hovering
        }
        .help("\(appLocalized("menuBar.menu.settings", fallback: "Settings…")) (⌘,)")
        .accessibilityIdentifier("history.appPill")
        .accessibilityLabel(Text(appLocalized("menuBar.menu.settings", fallback: "Settings…")))
    }

    private var primaryActionsPill: some View {
        HStack(spacing: 4) {
            Button {
                Task { @MainActor in
                    _ = await model.performPrimaryAction()
                }
            } label: {
                HStack(spacing: 7) {
                    Text(model.primaryActionTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    HistoryKeycapView(text: "↵")
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.selectedItem == nil)
            .opacity(model.selectedItem == nil ? 0.5 : 1)
            .help(
                model.isAccessibilityGranted
                    ? model.primaryActionTitle
                    : appLocalized(
                        "history.action.copyHint",
                        fallback: "Grant Accessibility in Settings so Return pastes directly."
                    )
            )
            .accessibilityIdentifier("history.primaryAction")
            .accessibilityLabel(Text(model.primaryActionTitle))

            Button {
                model.toggleActionsMenu()
            } label: {
                HStack(spacing: 6) {
                    Text(appLocalized("history.action.actions", fallback: "Actions"))
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(AppTheme.textSoft)
                    HStack(spacing: 3) {
                        HistoryKeycapView(text: "⌘")
                        HistoryKeycapView(text: "K")
                    }
                }
                .padding(.leading, 6)
                .padding(.trailing, 10)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.availableActions.isEmpty)
            .opacity(model.availableActions.isEmpty ? 0.5 : 1)
            .accessibilityIdentifier("history.actionsButton")
            .accessibilityLabel(Text(appLocalized("history.action.actions", fallback: "Actions")))
        }
        .glassEffect(.regular, in: .capsule)
        .overlay(
            Capsule()
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private func filterTitle(_ filter: ClipboardFilterType) -> String {
        let fallback: String
        switch filter {
        case .all:
            fallback = "All Types"
        case .text:
            fallback = "Text"
        case .link:
            fallback = "Links"
        case .email:
            fallback = "Emails"
        case .image:
            fallback = "Images"
        case .file:
            fallback = "Files"
        case .color:
            fallback = "Colors"
        }
        return appLocalized("history.filter.\(filter.rawValue)", fallback: fallback)
    }
}
