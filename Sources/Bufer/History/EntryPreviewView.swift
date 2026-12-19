import AppKit
import BuferCore
import SwiftUI

struct EntryPreviewView: View {
    static let maxPreviewCharacters = 20_000

    let item: ClipboardItem
    let model: HistoryViewModel

    var body: some View {
        ScrollView {
            previewContent
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("history.preview")
    }

    @ViewBuilder
    private var previewContent: some View {
        switch item.type {
        case .text:
            textPreview
        case .link:
            linkPreview
        case .image:
            imagePreview
        case .file:
            filePreview
        case .color:
            colorPreview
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
        if fullText.count <= maxPreviewCharacters {
            return (fullText, false)
        }
        return (String(fullText.prefix(maxPreviewCharacters)), true)
    }

    private var textPreview: some View {
        let fullContent = Self.displayText(for: item)
        let preview = Self.previewDisplayText(for: fullContent)
        let content = preview.text
        let isCodeLike = Self.looksCodeLike(content)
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
                .font(
                    .system(
                        size: isCodeLike ? 13 : 14,
                        weight: .regular,
                        design: isCodeLike ? .monospaced : .default
                    )
                )
                .foregroundStyle(AppTheme.text)
                .lineSpacing(isCodeLike ? 2 : 4)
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
                        String(fullContent.count)
                    )
                )
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.textFaint)
                .accessibilityIdentifier("history.preview.truncated")
            }
        }
        .padding(isCodeLike ? 12 : 2)
        .background {
            if isCodeLike {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.surface.opacity(0.55))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 1)
                    )
            }
        }
    }

    static func looksCodeLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        if words.count <= 1 {
            return true
        }
        let codeMarkers = ["{", "}", "[", "]", "(", ")", ";", "=", "<", ">", "\\", "|", "`"]
        if codeMarkers.contains(where: { trimmed.contains($0) }) && !trimmed.contains("://") {
            return true
        }
        if trimmed.contains("://") || trimmed.contains("func ") || trimmed.contains("let ") || trimmed.contains("var ") {
            return true
        }
        return false
    }

    // MARK: - Link (strictly local; parsed components + system icon only)

    private var linkPreview: some View {
        let rawURL = item.urlString ?? item.plainText ?? item.title
        let components = URLComponents(string: rawURL)
        let scheme = components?.scheme ?? ""
        let host = components?.host ?? ""
        let path = components?.path ?? ""
        let query = components?.query ?? ""
        let fragment = components?.fragment ?? ""

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AppTheme.accentSoft)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(host.isEmpty ? rawURL : host)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !scheme.isEmpty {
                        Text(scheme.uppercased())
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(AppTheme.textFaint)
                    }
                }
                Spacer(minLength: 0)
            }

            Text(rawURL)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !path.isEmpty && path != "/" || !query.isEmpty || !fragment.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if !path.isEmpty && path != "/" {
                        linkDetailRow(
                            label: appLocalized("entry.link.path", fallback: "Path"),
                            value: path
                        )
                    }
                    if !query.isEmpty {
                        linkDetailRow(
                            label: appLocalized("entry.link.query", fallback: "Query"),
                            value: query
                        )
                    }
                    if !fragment.isEmpty {
                        linkDetailRow(
                            label: appLocalized("entry.link.fragment", fallback: "Fragment"),
                            value: fragment
                        )
                    }
                }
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
    }

    private func linkDetailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(AppTheme.textFaint)
                .lineLimit(1)
                .frame(width: 82, alignment: .leading)
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(AppTheme.textSoft)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Image

    private var imagePreview: some View {
        Group {
            if let image = model.fullImage(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 154)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 1)
                    )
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
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(AppTheme.surface.opacity(0.55))
                )
            }
        }
    }

    // MARK: - File

    private var filePreview: some View {
        Group {
            if let first = item.files.first {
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
        let hex = payload?.hexString ?? item.title
        let rgb = payload?.rgbString ?? item.title
        let hsl = payload?.hslString ?? item.title

        return VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha))
                .frame(height: 62)
                .frame(maxWidth: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(AppTheme.lineStrong.opacity(0.75), lineWidth: 1)
                )

            VStack(spacing: 4) {
                colorFormatRow(label: "HEX", value: hex)
                colorFormatRow(label: "RGB", value: rgb)
                colorFormatRow(label: "HSL", value: hsl)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.surface.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 1)
        )
    }

    private func colorFormatRow(label: String, value: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(AppTheme.textFaint)
                .frame(width: 34, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(AppTheme.text)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AppTheme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
