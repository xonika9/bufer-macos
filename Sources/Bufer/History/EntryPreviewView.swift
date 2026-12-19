import AppKit
import BuferCore
import SwiftUI

struct EntryPreviewView: View {
    static let maxPreviewCharacters = 20_000

    let item: ClipboardItem
    let model: HistoryViewModel

    var body: some View {
        previewBody
            .accessibilityIdentifier("history.preview")
    }

    @ViewBuilder
    private var previewBody: some View {
        switch item.type {
        case .image:
            imagePreview
        case .link:
            if let ogImage = model.linkPreviewImage(for: item) {
                linkHeroImagePreview(ogImage)
            } else {
                scrollablePreview { linkFallbackPreview }
            }
        case .color:
            colorPreview
        case .text:
            scrollablePreview { textPreview }
        case .email:
            scrollablePreview { emailPreview }
        case .file:
            scrollablePreview { filePreview }
        }
    }

    private func scrollablePreview<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Text

    static func displayText(for item: ClipboardItem) -> String {
        if item.type == .text, item.plainText == nil {
            return appLocalized("entry.richText.title", fallback: "Formatted text")
        }
        return item.plainText ?? item.title
    }

    static func previewDisplayText(for fullText: String) -> (text: String, isTruncated: Bool) {
        if let cutoff = fullText.index(
            fullText.startIndex,
            offsetBy: maxPreviewCharacters,
            limitedBy: fullText.endIndex
        ), cutoff < fullText.endIndex {
            return (String(fullText[..<cutoff]), true)
        }
        return (fullText, false)
    }

    private var textPreview: some View {
        let fullContent = Self.displayText(for: item)
        let preview = Self.previewDisplayText(for: fullContent)
        let content = preview.text
        return VStack(alignment: .leading, spacing: 10) {
            if item.richText != nil {
                Text(appLocalized("entry.richText.badge", fallback: "Formatted text"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.textSoft)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.surface, in: Capsule())
            }
            Text(content)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if preview.isTruncated {
                Text(
                    String(
                        format: appLocalized(
                            "entry.preview.truncated",
                            fallback: "Showing first %@ of %@ characters"
                        ),
                        String(Self.maxPreviewCharacters),
                        String(item.characterCount > 0 ? item.characterCount : fullContent.count)
                    )
                )
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.textFaint)
                .accessibilityIdentifier("history.preview.truncated")
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Link

    private func linkHeroImagePreview(_ image: NSImage) -> some View {
        ZStack {
            WindowDragArea()

            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
                .frame(
                    maxWidth: image.size.width > 0 ? image.size.width : .infinity,
                    maxHeight: image.size.height > 0 ? image.size.height : .infinity
                )
                .padding(.horizontal, 14)
                .padding(.top, 2)
                .padding(.bottom, 6)
                .accessibilityLabel(Text(item.linkMetadata?.pageTitle ?? item.displayTitle))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var linkFallbackPreview: some View {
        let rawURL = item.urlString ?? item.plainText ?? item.title
        let components = URLComponents(string: rawURL)
        let host = components?.host ?? ""
        let heading = item.linkMetadata?.pageTitle ?? (host.isEmpty ? rawURL : host)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                if let favicon = model.linkFavicon(for: item) {
                    Image(nsImage: favicon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.accentSoft)
                        )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(heading)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    if !host.isEmpty, heading != host {
                        Text(host)
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.textFaint)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            Text(rawURL)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(AppTheme.textSoft)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Email

    private var emailPreview: some View {
        let address = item.title
        let rawValue = item.plainText ?? address
        return VStack(alignment: .leading, spacing: 6) {
            Text(address)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if rawValue != address {
                Text(rawValue)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(AppTheme.textSoft)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Image

    private var imagePreview: some View {
        ZStack {
            WindowDragArea()

            if let image = model.fullImage(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
                    .frame(
                        maxWidth: image.size.width > 0 ? image.size.width : .infinity,
                        maxHeight: image.size.height > 0 ? image.size.height : .infinity
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .accessibilityLabel(Text(appLocalized("entry.imagePreview", fallback: "Image preview")))
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(AppTheme.textFaint)
                    Text(appLocalized("entry.preview.unavailable", fallback: "Preview unavailable"))
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSoft)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - File

    private var filePreview: some View {
        Group {
            if let textContent = model.fileTextPreview(for: item) {
                Text(textContent)
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(AppTheme.text)
                    .lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.42))
                    )
            } else if let first = item.files.first {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(nsImage: model.fileIcon(forPath: first.path))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 48, height: 48)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(primaryFileName(in: first))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(AppTheme.text)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            if item.files.count == 1, first.byteSize > 0 {
                                Text(HistoryFormatting.byteCount(first.byteSize))
                                    .font(.system(size: 11))
                                    .foregroundStyle(AppTheme.textFaint)
                            } else if item.files.count > 1 {
                                Text(
                                    String(
                                        format: appLocalized("entry.multiFileCount", fallback: "%d files"),
                                        item.files.count
                                    )
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(AppTheme.textFaint)
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    Text(first.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AppTheme.textSoft)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if item.files.count > 1 {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.files.prefix(6).enumerated()), id: \.offset) { _, file in
                                HStack(alignment: .center, spacing: 8) {
                                    Image(nsImage: model.fileIcon(forPath: file.path))
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 18, height: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(file.name)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(AppTheme.text)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(file.path)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(AppTheme.textFaint)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            if item.files.count > 6 {
                                Text(
                                    String(
                                        format: appLocalized("entry.multiFileMore", fallback: "+%d more"),
                                        item.files.count - 6
                                    )
                                )
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(AppTheme.textSoft)
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AppTheme.surface.opacity(0.55))
                        )
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(AppTheme.surface.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 1)
                )
            } else {
                Text(appLocalized("entry.file.unavailable", fallback: "File unavailable"))
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.textSoft)
            }
        }
    }

    private func primaryFileName(in file: FileEntryMetadata) -> String {
        if item.files.count == 1 {
            return file.name
        }
        return item.title
    }

    // MARK: - Color

    private var colorPreview: some View {
        let payload = item.color
        let red = payload?.red ?? 0.5
        let green = payload?.green ?? 0.5
        let blue = payload?.blue ?? 0.5
        let alpha = payload?.alpha ?? 1
        let label = payload?.rawValue ?? payload?.hexString ?? item.title
        let hex = payload?.hexString ?? item.title
        let rgb = payload?.rgbString ?? item.title
        let hsl = payload?.hslString ?? item.title
        let oklch = payload?.oklchString ?? item.title

        return ZStack {
            WindowDragArea()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha))
                        .frame(width: 118, height: 112)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.hairline, lineWidth: 1)
                        )

                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                        .frame(width: 112, alignment: .leading)
                        .padding(.horizontal, 3)
                        .padding(.bottom, 2)
                }
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.raised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)

                VStack(spacing: 5) {
                    ColorFormatCopyRow(label: "HEX", value: hex) {
                        Task { @MainActor in
                            _ = await model.performCopyColorFormat(.hex, closePanelOnSuccess: false)
                        }
                    }
                    ColorFormatCopyRow(label: "RGB", value: rgb) {
                        Task { @MainActor in
                            _ = await model.performCopyColorFormat(.rgb, closePanelOnSuccess: false)
                        }
                    }
                    ColorFormatCopyRow(label: "HSL", value: hsl) {
                        Task { @MainActor in
                            _ = await model.performCopyColorFormat(.hsl, closePanelOnSuccess: false)
                        }
                    }
                    ColorFormatCopyRow(label: "OKLCH", value: oklch) {
                        Task { @MainActor in
                            _ = await model.performCopyColorFormat(.oklch, closePanelOnSuccess: false)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ColorFormatCopyRow: View {
    let label: String
    let value: String
    let onCopy: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onCopy) {
            HStack(alignment: .center, spacing: 6) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.textFaint)
                    .frame(width: 40, alignment: .leading)

                Text(value)
                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .opacity(isHovering ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovering ? AppTheme.selectionFill : AppTheme.stripeFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            isHovering = hovering
        }
        .help("\(appLocalized("actions.copy", fallback: "Copy")) \(label)")
        .accessibilityIdentifier("history.colorFormat.\(label.lowercased())")
        .accessibilityLabel(Text("\(label): \(value)"))
    }
}
