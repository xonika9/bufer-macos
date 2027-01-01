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
            filePreview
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

    /// Text laid out by the preview pane and Quick Look, capped so SwiftUI never lays out megabytes
    /// on the main thread, with a notice when part of the entry is hidden.
    static func boundedText(for item: ClipboardItem) -> (text: String, truncationNotice: String?) {
        let fullText = displayText(for: item)
        let preview = previewDisplayText(for: fullText)
        guard preview.isTruncated else {
            return (preview.text, nil)
        }
        let notice = HistoryFormatting.truncatedPreviewNotice(
            shown: maxPreviewCharacters,
            total: item.characterCount > 0 ? item.characterCount : fullText.count
        )
        return (preview.text, notice)
    }

    private var textPreview: some View {
        let preview = Self.boundedText(for: item)
        let content = preview.text
        let isCode = CodeDetector.looksLikeCode(content)
        return VStack(alignment: .leading, spacing: 10) {
            if item.richText != nil {
                Text(appLocalized("entry.richText.badge", fallback: "Formatted text"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.textSoft)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.surface, in: Capsule())
            }
            if isCode {
                Text(content)
                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                    .foregroundStyle(AppTheme.text)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 1)
                    )
                    .accessibilityIdentifier("history.preview.code")
            } else {
                Text(content)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(AppTheme.text)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("history.preview.text")
            }
            if let notice = preview.truncationNotice {
                Text(notice)
                    .font(AppFont.helper)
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
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.preview, style: .continuous))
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
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
                                .fill(AppTheme.accentSoft)
                        )
                        .accessibilityHidden(true)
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
                .font(.system(size: 12, design: .monospaced))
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
                    .font(.system(size: 11, design: .monospaced))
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

            if let preview = model.imagePreview(for: item) {
                imageHero(
                    preview.image,
                    displaySize: preview.displaySize,
                    accessibilityLabel: appLocalized("entry.imagePreview", fallback: "Image preview")
                )
            } else if model.isLoadingImagePreview(for: item) {
                Color.clear
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(AppTheme.textFaint)
                        .accessibilityHidden(true)
                    Text(appLocalized("entry.preview.unavailable", fallback: "Preview unavailable"))
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSoft)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func imageHero(_ image: NSImage, displaySize: CGSize, accessibilityLabel: String) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
            .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
            .frame(
                maxWidth: displaySize.width > 0 ? displaySize.width : .infinity,
                maxHeight: displaySize.height > 0 ? displaySize.height : .infinity
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .accessibilityLabel(Text(accessibilityLabel))
    }

    // MARK: - File

    /// Skips image decoding for single files already classified as previewable text so an empty
    /// or non-UTF-8 text file never falls through into a bounded image read.
    static func fileImagePreviewFallback(for item: ClipboardItem, model: HistoryViewModel) -> NSImage? {
        guard item.type == .file,
              item.files.count == 1,
              let first = item.files.first,
              !HistoryMediaCache.isPreviewableTextFile(atPath: first.path),
              !model.isLoadingFileTextPreview(for: item) else {
            return nil
        }
        return model.filePreviewImage(for: item)
    }

    @ViewBuilder
    private var filePreview: some View {
        if let textContent = model.fileTextPreview(for: item) {
            scrollablePreview {
                Text(textContent)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(AppTheme.text)
                    .lineSpacing(2.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.preview, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.42))
                    )
            }
        } else if let first = item.files.first,
                  let fileImage = Self.fileImagePreviewFallback(for: item, model: model) {
            ZStack {
                WindowDragArea()

                imageHero(fileImage, displaySize: fileImage.size, accessibilityLabel: first.name)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            scrollablePreview {
                fileCardPreview
            }
        }
    }

    @ViewBuilder
    private var fileCardPreview: some View {
        if let first = item.files.first {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    if let icon = model.fileIcon(forPath: first.path) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "doc")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(AppTheme.textSoft)
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                    }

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
                            Text(HistoryFormatting.multiFileCount(item.files.count))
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
                                if let icon = model.fileIcon(forPath: file.path) {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 18, height: 18)
                                        .accessibilityHidden(true)
                                } else {
                                    Image(systemName: "doc")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(AppTheme.textSoft)
                                        .frame(width: 18, height: 18)
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(file.name)
                                        .font(AppFont.caption)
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
                            Text(HistoryFormatting.multiFileMore(item.files.count - 6))
                                .font(AppFont.caption)
                                .foregroundStyle(AppTheme.textSoft)
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.55))
                    )
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.preview, style: .continuous)
                    .fill(AppTheme.surface.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppRadius.preview, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 1)
            )
        } else {
            Text(appLocalized("entry.file.unavailable", fallback: "File unavailable"))
                .font(AppFont.body)
                .foregroundStyle(AppTheme.textSoft)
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
        let label = payload?.rawValue ?? payload?.hexString ?? item.title

        return ZStack {
            WindowDragArea()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    ColorSwatchFill(payload: payload, tileSize: 8)
                        .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
                        .frame(width: 118, height: 112)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                                .stroke(AppTheme.hairline, lineWidth: 1)
                        )
                        .accessibilityHidden(true)

                    Text(label)
                        .font(AppFont.row)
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
                    RoundedRectangle(cornerRadius: AppRadius.preview, style: .continuous)
                        .fill(AppTheme.raised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.preview, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)

                VStack(spacing: 5) {
                    ForEach(ColorFormat.allCases, id: \.self) { format in
                        ColorFormatCopyRow(
                            label: format.label,
                            value: payload?.formatted(format) ?? item.title
                        ) {
                            Task { @MainActor in
                                _ = await model.performCopyColorFormat(format, closePanelOnSuccess: false)
                            }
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
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppTheme.textSoft)
                    .opacity(isHovering ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous)
                    .fill(isHovering ? AppTheme.selectionFill : AppTheme.stripeFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(HistoryFormatting.copyColorFormatHelp(label))
        .accessibilityIdentifier("history.colorFormat.\(label.lowercased())")
        .accessibilityLabel(Text("\(label): \(value)"))
    }
}

struct ColorSwatchFill: View {
    let payload: ColorPayload?
    let tileSize: CGFloat

    var body: some View {
        let alpha = payload?.alpha ?? 1
        ZStack {
            if alpha < 0.999 {
                AlphaCheckerboardView(tileSize: tileSize)
            }
            Color(
                .sRGB,
                red: payload?.red ?? 0.5,
                green: payload?.green ?? 0.5,
                blue: payload?.blue ?? 0.5,
                opacity: alpha
            )
        }
    }
}

struct AlphaCheckerboardView: View {
    var tileSize: CGFloat = 6

    var body: some View {
        Canvas { context, size in
            let step = max(2, tileSize)
            let cols = Int(ceil(size.width / step))
            let rows = Int(ceil(size.height / step))
            for row in 0..<rows {
                for col in 0..<cols where (row + col).isMultiple(of: 2) {
                    let rect = CGRect(
                        x: CGFloat(col) * step,
                        y: CGFloat(row) * step,
                        width: step,
                        height: step
                    )
                    context.fill(Path(rect), with: .color(AppTheme.checkerboardDark))
                }
            }
        }
        .background(AppTheme.checkerboardLight)
        .accessibilityHidden(true)
    }
}
