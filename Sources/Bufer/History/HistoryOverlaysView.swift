import AppKit
import BuferCore
import SwiftUI

private struct OverlayCancelButton: View {
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        let title = appLocalized("confirm.cancel", fallback: "Cancel")
        Button(action: action) {
            Text(title)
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
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityLabel(Text(title))
    }
}

private extension View {
    func historyOverlayCard(width: CGFloat, height: CGFloat? = nil, shadowOpacity: Double = 0.25) -> some View {
        frame(width: width, height: height)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
            )
            .shadow(color: .black.opacity(shadowOpacity), radius: 24, y: 10)
    }
}

struct RenameEntryOverlayView: View {
    let model: HistoryViewModel
    @State private var focusRequestID = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityHidden(true)
                Text(appLocalized("rename.title", fallback: "Rename Entry"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }

            SingleLineSearchField(
                text: Binding(
                    get: { model.renameDraft },
                    set: { model.renameDraft = HistoryViewModel.sanitizeSingleLineQuery($0) }
                ),
                placeholder: appLocalized("rename.placeholder", fallback: "Custom title (leave empty to reset)"),
                fontSize: 13,
                focusRequestID: focusRequestID,
                accessibilityIdentifier: "history.renameField",
                accessibilityLabel: appLocalized("rename.title", fallback: "Rename Entry"),
                selectAllOnFocus: true
            )
            .frame(height: 18)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(AppTheme.lineStrong, lineWidth: 1)
            )
            .accessibilityIdentifier("history.renameField")
            .accessibilityLabel(Text(appLocalized("rename.title", fallback: "Rename Entry")))

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                OverlayCancelButton(accessibilityIdentifier: "history.renameCancelButton") {
                    model.cancelRename()
                }

                Button {
                    _ = model.confirmRename()
                } label: {
                    Text(appLocalized("action.save", fallback: "Save"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.accentButtonInk)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.accentButtonFill)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.renameSaveButton")
                .accessibilityLabel(Text(appLocalized("action.save", fallback: "Save")))
            }
        }
        .padding(16)
        .historyOverlayCard(width: 360)
        .accessibilityIdentifier("history.renameOverlay")
        .onAppear {
            focusRequestID &+= 1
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
                    .accessibilityHidden(true)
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
            .accessibilityLabel(Text(appLocalized("editContent.title", fallback: "Edit Content")))

            if model.editingItem?.richText != nil {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text(
                        appLocalized(
                            "editContent.richTextNote",
                            fallback: "Saving converts formatted text to plain text."
                        )
                    )
                    .font(.system(size: 11))
                }
                .foregroundStyle(AppTheme.textSoft)
                .accessibilityIdentifier("history.editRichTextNote")
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                OverlayCancelButton(accessibilityIdentifier: "history.editCancelButton") {
                    model.cancelEditContent()
                }

                Button {
                    _ = model.confirmEditContent()
                } label: {
                    Text(appLocalized("action.save", fallback: "Save"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(canSave ? AppTheme.accentButtonInk : AppTheme.disabledButtonInk)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canSave ? AppTheme.accentButtonFill : AppTheme.disabledButtonFill)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .accessibilityIdentifier("history.editSaveButton")
                .accessibilityLabel(Text(appLocalized("action.save", fallback: "Save")))
            }
        }
        .padding(16)
        .historyOverlayCard(width: 480)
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
                .accessibilityLabel(Text(appLocalized("quickLook.close", fallback: "Close")))
            }
            .padding(.horizontal, 16)
            .frame(height: 44)

            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 1)

            quickLookContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .historyOverlayCard(width: 680, height: 420, shadowOpacity: 0.26)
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
               let fileImage = model.filePreviewImage(for: item) {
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
                                    .accessibilityHidden(true)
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
            let alpha = payload?.alpha ?? 1
            VStack(spacing: 14) {
                ZStack {
                    if alpha < 0.999 {
                        AlphaCheckerboardView(tileSize: 10)
                    }
                    Color(
                        .sRGB,
                        red: payload?.red ?? 0.5,
                        green: payload?.green ?? 0.5,
                        blue: payload?.blue ?? 0.5,
                        opacity: alpha
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(height: 180)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(AppTheme.lineStrong, lineWidth: 1)
                )
                .accessibilityHidden(true)
                VStack(spacing: 6) {
                    if let payload {
                        ForEach(ColorFormat.allCases, id: \.self) { format in
                            Text(payload.formatted(format))
                        }
                    } else {
                        Text(item.title)
                    }
                }
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .textSelection(.enabled)
            }
            .padding(20)
        case .text, .email:
            let displayText = EntryPreviewView.displayText(for: item)
            let isCode = item.type == .text && EntryPreviewView.looksLikeCode(displayText)
            ScrollView {
                Text(displayText)
                    .font(isCode ? .system(size: 13, design: .monospaced) : .system(size: 14))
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
                    .accessibilityHidden(true)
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

                OverlayCancelButton(accessibilityIdentifier: "history.clearCancelButton") {
                    model.cancelClearHistory()
                }

                Button {
                    _ = model.confirmClearHistory()
                } label: {
                    Text(appLocalized("confirm.clearHistory.confirm", fallback: "Clear"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.dangerButtonInk)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.dangerButtonFill)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.clearConfirmButton")
                .accessibilityLabel(Text(appLocalized("confirm.clearHistory.confirm", fallback: "Clear")))
            }
        }
        .padding(16)
        .historyOverlayCard(width: 332)
        .accessibilityIdentifier("history.clearConfirmation")
    }
}

struct DeleteRecentOverlayView: View {
    let model: HistoryViewModel
    @State private var hoverArmed = false

    var body: some View {
        let windows = RecentDeleteWindow.allCases
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AppTheme.danger)
                    .accessibilityHidden(true)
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
                    let count = model.deleteRecentCount(for: window)
                    let isEnabled = count > 0
                    Button {
                        _ = model.confirmDeleteRecent(window)
                    } label: {
                        HStack(spacing: 10) {
                            Text(windowTitle(window))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(isEnabled ? AppTheme.danger : AppTheme.textFaint)
                            Spacer(minLength: 8)
                            Text(HistoryFormatting.count(count))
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
                                .fill(isEnabled && index == model.selectedDeleteRecentIndex ? AppTheme.selectionFill : Color.clear)
                        )
                        .opacity(isEnabled ? 1 : 0.45)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .accessibilityIdentifier("history.deleteRecent.\(window.rawValue)")
                    .accessibilityLabel(Text("\(windowTitle(window)) (\(HistoryFormatting.count(count)))"))
                    .accessibilityAddTraits(
                        index == model.selectedDeleteRecentIndex ? [.isButton, .isSelected] : [.isButton]
                    )
                    .onHover { hovering in
                        if hovering && hoverArmed && isEnabled && model.selectedDeleteRecentIndex != index {
                            model.selectedDeleteRecentIndex = index
                        }
                    }
                }
            }

            HStack {
                Spacer(minLength: 0)
                OverlayCancelButton(accessibilityIdentifier: "history.deleteRecentCancelButton") {
                    model.cancelDeleteRecent()
                }
            }
        }
        .padding(16)
        .historyOverlayCard(width: 344)
        .accessibilityIdentifier("history.deleteRecentOverlay")
        .modifier(ArmHoverOnMoveModifier(isArmed: $hoverArmed))
        .onChange(of: model.deleteRecentKeyboardScrollToken) { _, _ in
            hoverArmed = false
        }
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
