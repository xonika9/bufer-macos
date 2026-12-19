import BuferCore
import SwiftUI

struct HistoryKeycapView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(AppTheme.textSoft)
            .lineLimit(1)
            .frame(minWidth: 18, minHeight: 18)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(AppTheme.raised.opacity(0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 1)
            )
    }
}

struct ActionsMenuView: View {
    let model: HistoryViewModel

    var body: some View {
        let actions = model.availableActions
        VStack(alignment: .leading, spacing: 2) {
            Text(appLocalized("actions.menuTitle", fallback: "Actions"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.textFaint)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 2)

            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                Button {
                    Task { @MainActor in
                        await model.performAction(action.kind)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16)
                            .foregroundStyle(action.isDestructive ? AppTheme.danger : AppTheme.textSoft)

                        Text(action.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(action.isDestructive ? AppTheme.danger : AppTheme.text)
                            .lineLimit(1)

                        Spacer(minLength: 12)

                        if !action.shortcutKeys.isEmpty {
                            HStack(spacing: 3) {
                                ForEach(Array(action.shortcutKeys.enumerated()), id: \.offset) { _, key in
                                    HistoryKeycapView(text: key)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(index == model.selectedActionIndex ? AppTheme.selectionFill : Color.clear)
                    )
                    .contentShape(Rectangle())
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
        }
        .padding(6)
        .frame(width: 258)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .accessibilityIdentifier("history.actionsMenu")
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
