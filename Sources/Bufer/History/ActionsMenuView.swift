import AppKit
import BuferCore
import SwiftUI

struct ArmHoverOnMoveModifier: ViewModifier {
    @Binding var isArmed: Bool
    @State private var lastHoverPoint: CGPoint?

    func body(content: Content) -> some View {
        content
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(location):
                    if let previous = lastHoverPoint {
                        if hypot(location.x - previous.x, location.y - previous.y) >= 3 {
                            isArmed = true
                            lastHoverPoint = location
                        }
                    } else {
                        lastHoverPoint = location
                    }
                case .ended:
                    lastHoverPoint = nil
                }
            }
            .onChange(of: isArmed) { _, armed in
                if !armed {
                    lastHoverPoint = nil
                }
            }
            .onAppear {
                isArmed = false
                lastHoverPoint = nil
            }
    }
}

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
            .accessibilityHidden(true)
    }
}

struct ActionsMenuView: View {
    let model: HistoryViewModel
    @State private var searchFocusRequestID = 1
    @State private var hoverArmed = false

    var body: some View {
        let actions = model.filteredActions
        let targetIcon = model.targetAppIcon
        let dividerCount = zip(actions, actions.dropFirst()).count(where: { $0.0.group != $0.1.group })
        let contentHeight: CGFloat = actions.isEmpty
            ? 64
            : CGFloat(actions.count) * 32 + CGFloat(max(0, actions.count - 1)) * 2 + CGFloat(dividerCount) * 11 + 8
        let scrollHeight = min(contentHeight, 264)
        VStack(alignment: .leading, spacing: 0) {
            Text(model.actionsMenuHeaderTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .padding(.top, 10)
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
                                        .padding(.vertical, 4)
                                }
                                actionRow(action, index: index, targetIcon: targetIcon)
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                    }
                }
                .defaultScrollAnchor(.top)
                .scrollIndicators(.automatic)
                .frame(height: scrollHeight)
                .onAppear {
                    if !actions.isEmpty {
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
                .onChange(of: model.actionKeyboardScrollToken) { _, _ in
                    hoverArmed = false
                    proxy.scrollTo(model.selectedActionIndex)
                }
                .onChange(of: model.actionSearchQuery) { _, _ in
                    if !actions.isEmpty {
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
            }

            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 1)

            HStack(spacing: 8) {
                SingleLineSearchField(
                    text: Binding(
                        get: { model.actionSearchQuery },
                        set: { model.actionSearchQuery = HistoryViewModel.sanitizeSingleLineQuery($0) }
                    ),
                    placeholder: appLocalized("actions.searchPlaceholder", fallback: "Search for actions…"),
                    fontSize: 13,
                    focusRequestID: searchFocusRequestID,
                    accessibilityIdentifier: "history.actionsSearchField",
                    accessibilityLabel: appLocalized("actions.searchPlaceholder", fallback: "Search for actions…")
                )
                .frame(height: 22)
                .accessibilityIdentifier("history.actionsSearchField")

                if !model.actionSearchQuery.isEmpty {
                    Button {
                        model.actionSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.textFaint)
                            .accessibilityHidden(true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history.actionsSearchClearButton")
                    .accessibilityLabel(
                        Text(appLocalized("actions.search.clear", fallback: "Clear actions search"))
                    )
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
        }
        .frame(width: 384)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(AppTheme.menuBackdrop)
        )
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.24), radius: 22, y: 10)
        .accessibilityIdentifier("history.actionsMenu")
        .modifier(ArmHoverOnMoveModifier(isArmed: $hoverArmed))
        .onAppear {
            searchFocusRequestID &+= 1
        }
    }

    private func actionRow(_ action: HistoryActionItem, index: Int, targetIcon: NSImage?) -> some View {
        Button {
            switch action.kind {
            case .copyTextFromImage:
                model.startCopyTextFromImageTask()
            case .copyTextFromQRCode:
                model.startCopyTextFromQRCodeTask()
            default:
                Task { @MainActor in
                    await model.performAction(action.kind)
                }
            }
        } label: {
            HStack(spacing: 9) {
                actionIcon(for: action, targetIcon: targetIcon)
                    .frame(width: 17, height: 17)
                    .accessibilityHidden(true)

                Text(action.title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(action.isDestructive ? AppTheme.danger : AppTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 10)

                if !action.shortcutKeys.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(Array(action.shortcutKeys.enumerated()), id: \.offset) { _, key in
                            HistoryKeycapView(text: key)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(index == model.selectedActionIndex ? AppTheme.selectionFill : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history.action.\(action.id)")
        .accessibilityLabel(Text(action.title))
        .accessibilityAddTraits(index == model.selectedActionIndex ? [.isButton, .isSelected] : [.isButton])
        .onHover { hovering in
            if hovering && hoverArmed && model.selectedActionIndex != index {
                model.selectedActionIndex = index
            }
        }
    }

    @ViewBuilder
    private func actionIcon(for action: HistoryActionItem, targetIcon: NSImage?) -> some View {
        if action.usesTargetAppIcon, let targetIcon {
            Image(nsImage: targetIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 17, height: 17)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Image(systemName: action.systemImage)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(action.isDestructive ? AppTheme.danger : AppTheme.text)
        }
    }
}

struct TypeFilterMenuView: View {
    let model: HistoryViewModel
    let titleProvider: (ClipboardFilterType) -> String
    @State private var hoverArmed = false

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
                            .accessibilityHidden(true)

                        Text(titleProvider(filter))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)

                        Spacer(minLength: 10)

                        if filter == model.selectedFilter {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(AppTheme.accent)
                                .accessibilityHidden(true)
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
                .accessibilityLabel(Text(titleProvider(filter)))
                .accessibilityAddTraits(
                    filter == model.selectedFilter ? [.isButton, .isSelected] : [.isButton]
                )
                .onHover { hovering in
                    if hovering && hoverArmed && model.selectedFilterIndex != index {
                        model.selectedFilterIndex = index
                    }
                }
            }
        }
        .padding(6)
        .frame(width: 186)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.menuBackdrop)
        )
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.floatingPillBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.20), radius: 16, y: 8)
        .accessibilityIdentifier("history.typeFilterMenu")
        .modifier(ArmHoverOnMoveModifier(isArmed: $hoverArmed))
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
