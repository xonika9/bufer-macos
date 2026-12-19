import AppKit
import BuferCore
import SwiftUI

struct HistoryKeycapView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(AppTheme.textSoft)
            .lineLimit(1)
            .frame(minWidth: 20, minHeight: 20)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(AppTheme.text.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 1)
            )
    }
}

struct ActionsMenuView: View {
    let model: HistoryViewModel
    @FocusState private var isActionSearchFocused: Bool

    var body: some View {
        let actions = model.filteredActions
        VStack(alignment: .leading, spacing: 0) {
            Text(model.actionsMenuHeaderTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 6)

            ScrollViewReader { proxy in
                ScrollView {
                    if actions.isEmpty {
                        Text(appLocalized("actions.noMatches", fallback: "No matching actions"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(AppTheme.textFaint)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                                if index > 0 && actions[index - 1].group != action.group {
                                    Rectangle()
                                        .fill(AppTheme.hairline)
                                        .frame(height: 1)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                }
                                actionRow(action, index: index)
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 288)
                .onChange(of: model.selectedActionIndex) { _, newIndex in
                    proxy.scrollTo(newIndex, anchor: .center)
                }
            }

            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 1)

            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    if model.actionSearchQuery.isEmpty {
                        Text(appLocalized("actions.searchPlaceholder", fallback: "Search for actions…"))
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(AppTheme.textFaint)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    TextField(
                        "",
                        text: Binding(
                            get: { model.actionSearchQuery },
                            set: { model.actionSearchQuery = $0 }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(AppTheme.text)
                    .focused($isActionSearchFocused)
                    .accessibilityIdentifier("history.actionsSearchField")
                    .accessibilityLabel(
                        Text(appLocalized("actions.searchPlaceholder", fallback: "Search for actions…"))
                    )
                }

                if !model.actionSearchQuery.isEmpty {
                    Button {
                        model.actionSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.textFaint)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
        }
        .frame(width: 344)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.24), radius: 22, y: 10)
        .accessibilityIdentifier("history.actionsMenu")
        .onAppear {
            Task { @MainActor in
                isActionSearchFocused = true
            }
        }
    }

    private func actionRow(_ action: HistoryActionItem, index: Int) -> some View {
        Button {
            Task { @MainActor in
                await model.performAction(action.kind)
            }
        } label: {
            HStack(spacing: 10) {
                actionIcon(for: action)
                    .frame(width: 18, height: 18)

                Text(action.title)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(action.isDestructive ? AppTheme.danger : AppTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 12)

                if !action.shortcutKeys.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(Array(action.shortcutKeys.enumerated()), id: \.offset) { _, key in
                            HistoryKeycapView(text: key)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(index == model.selectedActionIndex ? AppTheme.selectionFill : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history.action.\(action.id)")
        .accessibilityLabel(Text(action.title))
        .onHover { hovering in
            if hovering {
                model.selectedActionIndex = index
            }
        }
    }

    @ViewBuilder
    private func actionIcon(for action: HistoryActionItem) -> some View {
        if action.usesTargetAppIcon, let targetIcon = model.targetAppIcon {
            Image(nsImage: targetIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Image(systemName: action.systemImage)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(action.isDestructive ? AppTheme.danger : AppTheme.text)
        }
    }
}

struct TypeFilterMenuView: View {
    let model: HistoryViewModel
    let titleProvider: (ClipboardFilterType) -> String

    var body: some View {
        let filters = ClipboardFilterType.allCases
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(filters.enumerated()), id: \.element) { index, filter in
                Button {
                    model.selectFilter(filter)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: symbolName(for: filter))
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 16)
                            .foregroundStyle(AppTheme.textSoft)

                        Text(titleProvider(filter))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)

                        Spacer(minLength: 10)

                        if filter == model.selectedFilter {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(index == model.selectedFilterIndex ? AppTheme.selectionFill : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.filterOption.\(filter.rawValue)")
                .onHover { hovering in
                    if hovering {
                        model.selectedFilterIndex = index
                    }
                }
            }
        }
        .padding(6)
        .frame(width: 186)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.20), radius: 16, y: 8)
        .accessibilityIdentifier("history.typeFilterMenu")
    }

    private func symbolName(for filter: ClipboardFilterType) -> String {
        switch filter {
        case .all:
            return "list.bullet"
        case .text:
            return "doc.text"
        case .link:
            return "link"
        case .email:
            return "envelope"
        case .image:
            return "photo"
        case .file:
            return "folder"
        case .color:
            return "paintpalette"
        }
    }
}

struct RenameEntryOverlayView: View {
    let model: HistoryViewModel
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                Text(appLocalized("rename.title", fallback: "Rename Entry"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }

            TextField(
                "",
                text: Binding(
                    get: { model.renameDraft },
                    set: { model.renameDraft = $0 }
                ),
                prompt: Text(appLocalized("rename.placeholder", fallback: "Custom title (leave empty to reset)"))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(AppTheme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.lineStrong, lineWidth: 1)
            )
            .focused($isFocused)
            .accessibilityIdentifier("history.renameField")

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button {
                    model.cancelRename()
                } label: {
                    Text(appLocalized("confirm.cancel", fallback: "Cancel"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(AppTheme.lineStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.renameCancelButton")

                Button {
                    _ = model.confirmRename()
                } label: {
                    Text(appLocalized("action.save", fallback: "Save"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.accent)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.renameSaveButton")
            }
        }
        .padding(16)
        .frame(width: 360)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .accessibilityIdentifier("history.renameOverlay")
        .onAppear {
            Task { @MainActor in
                isFocused = true
            }
        }
    }
}

struct EditContentOverlayView: View {
    let model: HistoryViewModel
    @FocusState private var isFocused: Bool

    var body: some View {
        let canSave = !model.editDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                Text(appLocalized("editContent.title", fallback: "Edit Content"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                Spacer(minLength: 0)
                Text(appLocalized("editContent.saveHint", fallback: "⌘↵ to save"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.textFaint)
            }

            TextEditor(
                text: Binding(
                    get: { model.editDraft },
                    set: { model.editDraft = $0 }
                )
            )
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(AppTheme.text)
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(height: 190)
            .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.lineStrong, lineWidth: 1)
            )
            .focused($isFocused)
            .accessibilityIdentifier("history.editContentEditor")

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button {
                    model.cancelEditContent()
                } label: {
                    Text(appLocalized("confirm.cancel", fallback: "Cancel"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(AppTheme.lineStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.editCancelButton")

                Button {
                    _ = model.confirmEditContent()
                } label: {
                    Text(appLocalized("action.save", fallback: "Save"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canSave ? AppTheme.accent : AppTheme.lineStrong)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .accessibilityIdentifier("history.editSaveButton")
            }
        }
        .padding(16)
        .frame(width: 480)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .accessibilityIdentifier("history.editContentOverlay")
        .onAppear {
            Task { @MainActor in
                isFocused = true
            }
        }
    }
}

struct QuickLookOverlayView: View {
    let item: ClipboardItem
    let model: HistoryViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(item.displayTitle.isEmpty ? HistoryFormatting.typeTitle(item.type) : item.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                Button {
                    model.toggleQuickLook()
                } label: {
                    HStack(spacing: 4) {
                        Text(appLocalized("quickLook.close", fallback: "Close"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AppTheme.textSoft)
                        HistoryKeycapView(text: "Esc")
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.quickLookCloseButton")
            }
            .padding(.horizontal, 16)
            .frame(height: 44)

            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 1)

            quickLookContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 420)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.26), radius: 24, y: 10)
        .accessibilityIdentifier("history.quickLookOverlay")
    }

    @ViewBuilder
    private var quickLookContent: some View {
        switch item.type {
        case .image:
            if let image = model.fullImage(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(16)
            } else {
                Text(appLocalized("entry.preview.unavailable", fallback: "Preview unavailable"))
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
            }
        case .link:
            if let ogImage = model.linkPreviewImage(for: item) {
                VStack(spacing: 12) {
                    Image(nsImage: ogImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    if let urlString = item.urlString ?? item.plainText {
                        Text(urlString)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(AppTheme.textSoft)
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                }
                .padding(18)
            } else {
                ScrollView {
                    Text(item.urlString ?? item.plainText ?? item.title)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(AppTheme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                }
            }
        case .file:
            if let first = item.files.first,
               FileManager.default.fileExists(atPath: first.path),
               let fileImage = NSImage(contentsOfFile: first.path) {
                VStack(spacing: 10) {
                    Image(nsImage: fileImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text(first.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AppTheme.textSoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(18)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(item.files.enumerated()), id: \.offset) { _, file in
                            HStack(spacing: 10) {
                                Image(nsImage: model.fileIcon(forPath: file.path))
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(AppTheme.text)
                                    Text(file.path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(AppTheme.textSoft)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                }
            }
        case .color:
            let payload = item.color
            VStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        Color(
                            .sRGB,
                            red: payload?.red ?? 0.5,
                            green: payload?.green ?? 0.5,
                            blue: payload?.blue ?? 0.5,
                            opacity: payload?.alpha ?? 1
                        )
                    )
                    .frame(height: 180)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(AppTheme.lineStrong, lineWidth: 1)
                    )
                HStack(spacing: 14) {
                    Text(payload?.hexString ?? item.title)
                    Text(payload?.rgbString ?? "")
                    Text(payload?.hslString ?? "")
                }
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .textSelection(.enabled)
            }
            .padding(20)
        case .text, .email:
            ScrollView {
                Text(EntryPreviewView.displayText(for: item))
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }
        }
    }
}

struct ClearHistoryConfirmationView: View {
    let model: HistoryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.danger)
                Text(appLocalized("confirm.clearHistory.title", fallback: "Clear history?"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }

            Text(
                appLocalized(
                    "confirm.clearHistory.message",
                    fallback: "All unpinned entries and their attachments will be removed. Pinned entries will stay."
                )
            )
            .font(.system(size: 12))
            .foregroundStyle(AppTheme.textSoft)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button {
                    model.cancelClearHistory()
                } label: {
                    Text(appLocalized("confirm.cancel", fallback: "Cancel"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(AppTheme.lineStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.clearCancelButton")
                .accessibilityLabel(Text(appLocalized("confirm.cancel", fallback: "Cancel")))

                Button {
                    _ = model.confirmClearHistory()
                } label: {
                    Text(appLocalized("confirm.clearHistory.confirm", fallback: "Clear"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.danger)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.clearConfirmButton")
                .accessibilityLabel(Text(appLocalized("confirm.clearHistory.confirm", fallback: "Clear")))
            }
        }
        .padding(16)
        .frame(width: 332)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .accessibilityIdentifier("history.clearConfirmation")
    }
}

struct DeleteRecentOverlayView: View {
    let model: HistoryViewModel

    var body: some View {
        let windows = RecentDeleteWindow.allCases
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.danger)
                Text(appLocalized("deleteRecent.title", fallback: "Delete Recent Entries"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }

            Text(
                appLocalized(
                    "deleteRecent.message",
                    fallback: "Choose a time range to remove unpinned entries. Pinned entries stay safe."
                )
            )
            .font(.system(size: 12))
            .foregroundStyle(AppTheme.textSoft)
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 3) {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    let count = model.countRecentEntries(in: window)
                    Button {
                        _ = model.confirmDeleteRecent(window)
                    } label: {
                        HStack(spacing: 10) {
                            Text(windowTitle(window))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(count > 0 ? AppTheme.danger : AppTheme.textSoft)
                            Spacer(minLength: 8)
                            Text("\(count)")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundStyle(AppTheme.textFaint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AppTheme.text.opacity(0.06), in: Capsule())
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(index == model.selectedDeleteRecentIndex ? AppTheme.selectionFill : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history.deleteRecent.\(window.rawValue)")
                    .onHover { hovering in
                        if hovering {
                            model.selectedDeleteRecentIndex = index
                        }
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    model.cancelDeleteRecent()
                } label: {
                    Text(appLocalized("confirm.cancel", fallback: "Cancel"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(AppTheme.lineStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.deleteRecentCancelButton")
            }
        }
        .padding(16)
        .frame(width: 344)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .accessibilityIdentifier("history.deleteRecentOverlay")
    }

    private func windowTitle(_ window: RecentDeleteWindow) -> String {
        switch window {
        case .fiveMinutes:
            return appLocalized("deleteRecent.fiveMinutes", fallback: "Last 5 minutes")
        case .fifteenMinutes:
            return appLocalized("deleteRecent.fifteenMinutes", fallback: "Last 15 minutes")
        case .oneHour:
            return appLocalized("deleteRecent.oneHour", fallback: "Last hour")
        case .twentyFourHours:
            return appLocalized("deleteRecent.twentyFourHours", fallback: "Last 24 hours")
        }
    }
}
