import AppKit
import BuferCore
import SwiftUI

struct EntryRowView: View {
    let item: ClipboardItem
    let isSelected: Bool
    let index: Int
    let thumbnail: NSImage?
    let favicon: NSImage?
    let fileIcon: NSImage?
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        let title = rowTitle
        Button(action: onSelect) {
            HStack(spacing: 10) {
                leadingVisual
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)

                Text(title)
                    .font(AppFont.content)
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AppTheme.textFaint)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityIdentifier("history.row.\(index)")
        .accessibilityLabel(Text(title))
        .accessibilityValue(
            item.isPinned ? Text(appLocalized("entry.pinned", fallback: "Pinned")) : Text("")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private var backgroundColor: Color {
        if isSelected {
            return AppTheme.selectionFill
        }
        return isHovering ? AppTheme.hoverTint : .clear
    }

    private var rowTitle: String {
        if !item.hasCustomTitle, item.type == .text, let plainText = item.plainText {
            let flattened = plainText
                .prefix(240)
                .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
                .joined(separator: " ")
            if !flattened.isEmpty {
                return flattened
            }
        }
        return HistoryFormatting.entryTitle(for: item)
    }

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.type {
        case .text:
            Image(systemName: "doc.text")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(AppTheme.textSoft)
                .frame(width: 20, height: 20)
        case .link:
            if let favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.keycap, style: .continuous))
            } else {
                Image(systemName: "link")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .frame(width: 20, height: 20)
            }
        case .email:
            Image(systemName: "at")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .frame(width: 20, height: 20)
        case .image:
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 1)
                    )
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .frame(width: 20, height: 20)
            }
        case .file:
            if let fileIcon {
                Image(nsImage: fileIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "doc")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .frame(width: 20, height: 20)
            }
        case .color:
            colorSwatch
        }
    }

    private var colorSwatch: some View {
        ColorSwatchFill(payload: item.color, tileSize: 4.5)
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous))
            .frame(width: 18, height: 18)
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.thumbnail, style: .continuous)
                    .stroke(AppTheme.lineStrong.opacity(0.8), lineWidth: 1)
            )
            .frame(width: 20, height: 20)
    }
}
