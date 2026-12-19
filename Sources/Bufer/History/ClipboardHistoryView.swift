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

struct ClipboardHistoryView: View {
    let model: HistoryViewModel

    @FocusState private var isSearchFocused: Bool
    @State private var isAppPillHovering = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 1)
            bodyArea
        }
        .frame(width: 760, height: 490)
        .background(AppTheme.glassTint)
        .overlay(alignment: .bottom) {
            bottomFade
        }
        .overlay(alignment: .bottom) {
            bottomPills
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .overlay(alignment: .topTrailing) {
            if model.isFilterMenuOpen {
                TypeFilterMenuView(model: model, titleProvider: filterTitle(_:))
                    .padding(.top, 46)
                    .padding(.trailing, 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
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
        .animation(.easeOut(duration: 0.12), value: model.isActionsMenuOpen)
        .animation(.easeOut(duration: 0.12), value: model.isFilterMenuOpen)
        .animation(.easeOut(duration: 0.12), value: model.isQuickLookPresented)
        .animation(.easeOut(duration: 0.12), value: model.isRenameOverlayPresented)
        .animation(.easeOut(duration: 0.12), value: model.isEditOverlayPresented)
        .animation(.easeOut(duration: 0.12), value: model.isClearConfirmationPresented)
        .animation(.easeOut(duration: 0.14), value: model.statusBannerMessage)
        .onAppear {
            focusSearchField()
        }
        .onChange(of: model.searchFocusRequestID) { _, _ in
            focusSearchField()
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppTheme.textFaint)

                ZStack(alignment: .leading) {
                    if model.searchQuery.isEmpty {
                        Text(
                            appLocalized("history.searchPlaceholder", fallback: "Type to filter entries…")
                        )
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(AppTheme.textFaint)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }

                    TextField(
                        "",
                        text: Binding(
                            get: { model.searchQuery },
                            set: { model.searchQuery = $0 }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(AppTheme.text)
                    .focused($isSearchFocused)
                    .accessibilityIdentifier("history.searchField")
                    .accessibilityLabel(
                        Text(appLocalized("history.searchPlaceholder", fallback: "Type to filter entries…"))
                    )
                }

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
        .frame(height: 52)
        .background(WindowDragArea())
    }

    private var filterButton: some View {
        Button {
            model.toggleFilterMenu()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                    .font(.system(size: 11, weight: .medium))
                Text(filterTitle(model.selectedFilter))
                    .font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(AppTheme.textFaint)
            }
            .foregroundStyle(AppTheme.textSoft)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.surface.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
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
                .fill(AppTheme.hairline)
                .frame(width: 1)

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
                .padding(.top, 8)
                .padding(.bottom, 58)
            }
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
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(AppTheme.textFaint)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 3)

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
                .frame(height: 214)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Bottom pills

    private var bottomFade: some View {
        LinearGradient(
            stops: [
                .init(color: Color.clear, location: 0),
                .init(color: AppTheme.window.opacity(0.38), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 76)
        .allowsHitTesting(false)
    }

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
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(AppTheme.appBadge)
                    .frame(width: 22, height: 22)
                    .overlay(
                        Image(systemName: "clipboard")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white)
                    )

                Text(appLocalized("settings.appName", fallback: "Bufer"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }
            .padding(.horizontal, 10)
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
        HStack(spacing: 0) {
            Button {
                Task { @MainActor in
                    _ = await model.performPrimaryAction()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(model.primaryActionTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    HistoryKeycapView(text: "↵")
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.selectedItem == nil)
            .opacity(model.selectedItem == nil ? 0.5 : 1)
            .accessibilityIdentifier("history.primaryAction")
            .accessibilityLabel(Text(model.primaryActionTitle))

            Rectangle()
                .fill(AppTheme.hairline)
                .frame(width: 1, height: 18)
                .padding(.horizontal, 2)

            Button {
                model.toggleActionsMenu()
            } label: {
                HStack(spacing: 5) {
                    Text(appLocalized("history.action.actions", fallback: "Actions"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(AppTheme.textSoft)
                    HStack(spacing: 3) {
                        HistoryKeycapView(text: "⌘")
                        HistoryKeycapView(text: "K")
                    }
                }
                .padding(.horizontal, 10)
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

    private func focusSearchField() {
        Task { @MainActor in
            isSearchFocused = true
        }
    }
}
