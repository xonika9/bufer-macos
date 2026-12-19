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
        Button(action: onSelect) {
            HStack(spacing: 8) {
                leadingVisual
                    .frame(width: 20, height: 20)

                Text(rowTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AppTheme.textFaint)
                        .help(appLocalized("actions.unpin", fallback: "Unpin"))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityIdentifier("history.row.\(index)")
        .accessibilityLabel(Text(rowTitle))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private var backgroundColor: Color {
        if isSelected {
            return AppTheme.selectionFill
        }
        return isHovering ? AppTheme.hoverTint : .clear
    }

    private var rowTitle: String {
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

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.type {
        case .text:
            Image(systemName: "doc.text")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(AppTheme.surface.opacity(0.85))
                )
        case .link:
            if let favicon {
                Image(nsImage: favicon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: "link")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 20, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(AppTheme.accentSoft.opacity(0.85))
                    )
            }
        case .email:
            Image(systemName: "envelope")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(AppTheme.accentSoft.opacity(0.85))
                )
        case .image:
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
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
        let payload = item.color
        let fill = Color(
            .sRGB,
            red: payload?.red ?? 0.5,
            green: payload?.green ?? 0.5,
            blue: payload?.blue ?? 0.5,
            opacity: payload?.alpha ?? 1
        )
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(fill)
            .frame(width: 18, height: 18)
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(AppTheme.lineStrong.opacity(0.8), lineWidth: 1)
            )
            .frame(width: 20, height: 20)
    }
}
