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

    private nonisolated static let codeDeclarationRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:public|private|internal|fileprivate|open|static|final|export|default|async|abstract|pub)\s+)*(?:func|function|def|fn)\s+[A-Za-z_]\w*\s*[<(]|^(?:(?:public|private|internal|fileprivate|open|final|export|abstract|pub)\s+)*(?:struct|class|enum|protocol|interface|trait|impl)\s+[A-Za-z_]\w*[\s:{<(]|^(?:export\s+)?(?:const|let|var)\s+[A-Za-z_{\[][A-Za-z0-9_\s,}\]:?<>]*=\s*\S|^(?:@testable\s+)?import\s+(?:\{[^}]+\}|[A-Za-z_*][A-Za-z0-9_.*]*)(?:\s+from\s+["'][^"']+["'])?;?$|^#(?:include|define|pragma|ifdef|ifndef|endif)\b|^@(?:MainActor|Observable|State|Published|Binding|Environment|ViewBuilder|available|objc|discardableResult)\b"#
    )

    private nonisolated static let shellCommandRegex = try! NSRegularExpression(
        pattern: #"^(?:\$\s+[A-Za-z0-9_./~-]+\b|export\s+[A-Za-z_][A-Za-z0-9_]*=|(?:git|swift|npm|npx|yarn|pnpm|bun|cargo|python|python3|pip|pip3|brew|docker|kubectl|curl|wget|ssh|scp|rsync|chmod|chown|mkdir|rm|cp|mv|ls|cat|grep|rg|sed|awk|find|tar|make|cmake|xcodebuild|codesign|plutil|defaults|launchctl|sudo)\s+(?:-[A-Za-z0-9-]+|\+[rwxXst]+|\./|\~/|/|.*(?:\s--?[A-Za-z0-9]|\s\|\s|\s&&\s|\s\|\|\s|>\s*/|\$\()|(?:status|diff|log|commit|checkout|switch|branch|push|pull|fetch|merge|rebase|clone|add|stash|reset|build|test|run|install|uninstall|upgrade|update|exec|compose|ps|images|up|down|init)\b))"#
    )

    private nonisolated static let sqlStatementRegex = try! NSRegularExpression(
        pattern: #"^(?:SELECT\b.+\bFROM\b|INSERT\s+INTO\b|UPDATE\b.+\bSET\b|DELETE\s+FROM\b|CREATE\s+(?:TABLE|INDEX|VIEW)\b|ALTER\s+TABLE\b)"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    private nonisolated static let htmlTagRegex = try! NSRegularExpression(
        pattern: #"<(?:/?[A-Za-z][A-Za-z0-9-]*(?:\s+[^<>]*)?/?>|!DOCTYPE\b|\?xml\b)"#
    )

    private nonisolated static let methodCallRegex = try! NSRegularExpression(
        pattern: #"\b[A-Za-z_]\w*\.[A-Za-z_]\w*\s*\("#
    )

    nonisolated static func looksLikeCode(_ text: String) -> Bool {
        let sample = String(text.prefix(4_000))
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        if trimmed.hasPrefix("#!/") || trimmed.contains("```") {
            return true
        }

        if ((trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")))
            && (trimmed.contains("\":") || trimmed.contains("\" :")) {
            return true
        }

        let trimmedRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if sqlStatementRegex.firstMatch(in: trimmed, range: trimmedRange) != nil {
            return true
        }

        if trimmed.hasPrefix("<"),
           htmlTagRegex.firstMatch(in: trimmed, range: trimmedRange) != nil,
           (trimmed.contains("</") || trimmed.contains("/>") || trimmed.hasPrefix("<!") || trimmed.hasPrefix("<?")) {
            return true
        }

        let rawLines = sample.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let lines = rawLines.prefix(40)
        var score = 0
        var indentedCodeLines = 0
        var semicolonEndingLines = 0
        var braceLines = 0
        var operatorSignals: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                continue
            }
            let lineRange = NSRange(line.startIndex..<line.endIndex, in: line)

            if codeDeclarationRegex.firstMatch(in: line, range: lineRange) != nil {
                score += 3
            } else if shellCommandRegex.firstMatch(in: line, range: lineRange) != nil {
                score += 3
            }

            if line.hasPrefix("//") || line.hasPrefix("/*") || line.hasPrefix("*/") {
                score += 2
            }

            if line == "}" || line == "};" || line == "})" || line == "}," || line.hasSuffix(" {") || line.hasSuffix("{") {
                braceLines += 1
            }

            if line.hasSuffix(";") {
                semicolonEndingLines += 1
            }

            if (rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t"))
                && (line.contains("(") || line.contains("{") || line.contains("}") || line.contains("=") || line.contains(";")) {
                indentedCodeLines += 1
            }

            if methodCallRegex.firstMatch(in: line, range: lineRange) != nil {
                operatorSignals.insert("methodCall")
            }

            for token in ["===", "!==", "=>", "::", "&&", "||", "$("] where line.contains(token) {
                operatorSignals.insert(token)
            }
            if line.contains("-> ") && (line.contains("(") || line.contains("{") || line.contains(":")) {
                operatorSignals.insert("->")
            }

            if score >= 3 {
                return true
            }
        }

        score += min(operatorSignals.count * 2, 4)
        if braceLines >= 2 {
            score += 3
        } else if braceLines == 1 && (indentedCodeLines >= 1 || !operatorSignals.isEmpty) {
            score += 2
        }
        if semicolonEndingLines >= 2 {
            score += 2
        } else if semicolonEndingLines == 1 && !operatorSignals.isEmpty {
            score += 1
        }
        if indentedCodeLines >= 2 {
            score += 2
        }

        return score >= 3
    }

    private var textPreview: some View {
        let fullContent = Self.displayText(for: item)
        let preview = Self.previewDisplayText(for: fullContent)
        let content = preview.text
        let isCode = Self.looksLikeCode(content)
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
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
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
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                        .accessibilityHidden(true)
                    Text(appLocalized("entry.preview.unavailable", fallback: "Preview unavailable"))
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.textSoft)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - File

    @ViewBuilder
    private var filePreview: some View {
        if let textContent = model.fileTextPreview(for: item) {
            scrollablePreview {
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
            }
        } else if item.files.count == 1,
                  let first = item.files.first,
                  let fileImage = model.filePreviewImage(for: item) {
            ZStack {
                WindowDragArea()

                Image(nsImage: fileImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
                    .frame(
                        maxWidth: fileImage.size.width > 0 ? fileImage.size.width : .infinity,
                        maxHeight: fileImage.size.height > 0 ? fileImage.size.height : .infinity
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .accessibilityLabel(Text(first.name))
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
                    Image(nsImage: model.fileIcon(forPath: first.path))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 48, height: 48)
                        .accessibilityHidden(true)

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
                                    .accessibilityHidden(true)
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

        return ZStack {
            WindowDragArea()

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    ZStack {
                        if alpha < 0.999 {
                            AlphaCheckerboardView(tileSize: 8)
                        }
                        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .frame(width: 118, height: 112)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 1)
                    )
                    .accessibilityHidden(true)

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
                    .accessibilityHidden(true)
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
