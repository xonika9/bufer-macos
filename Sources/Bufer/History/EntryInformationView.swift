import AppKit
import BuferCore
import SwiftUI

struct EntryInformationView: View {
    let item: ClipboardItem
    let model: HistoryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(appLocalized("entry.information", fallback: "Information"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textSoft)
                .padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    informationRow(row, isStriped: index % 2 == 0)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 68)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("history.information")
    }

    private func informationRow(_ row: InformationRow, isStriped: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(row.label)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(AppTheme.textSoft)
                .lineLimit(1)

            Spacer(minLength: 10)

            if let icon = row.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }

            Text(row.value)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(row.isError ? AppTheme.danger : AppTheme.text)
                .multilineTextAlignment(.trailing)
                .lineLimit(row.lineLimit)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isStriped ? AppTheme.stripeFill : Color.clear)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(row.label))
        .accessibilityValue(Text(row.value))
    }

    private var rows: [InformationRow] {
        var result: [InformationRow] = []

        let sourceIcon = model.appIcon(for: item.sourceApp)
        let sourceName = item.sourceApp?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSource: String
        if let sourceName, !sourceName.isEmpty {
            resolvedSource = sourceName
        } else {
            resolvedSource = appLocalized("entry.unknownSource", fallback: "Unknown source")
        }
        result.append(
            InformationRow(
                label: appLocalized("entry.source", fallback: "Source"),
                value: resolvedSource,
                icon: sourceIcon
            )
        )
        result.append(
            InformationRow(
                label: appLocalized("entry.type", fallback: "Type"),
                value: HistoryFormatting.typeTitle(item.type)
            )
        )

        switch item.type {
        case .text:
            let characters = item.characterCount > 0
                ? item.characterCount
                : (item.plainText?.count ?? 0)
            result.append(
                InformationRow(
                    label: appLocalized("entry.characters", fallback: "Characters"),
                    value: HistoryFormatting.count(characters)
                )
            )
            result.append(
                InformationRow(
                    label: appLocalized("entry.words", fallback: "Words"),
                    value: HistoryFormatting.count(item.wordCount)
                )
            )
        case .link:
            if let urlString = item.urlString ?? item.plainText, !urlString.isEmpty {
                result.append(
                    InformationRow(
                        label: appLocalized("entry.link.url", fallback: "URL"),
                        value: urlString
                    )
                )
            }
            if let pageTitle = item.linkMetadata?.pageTitle, !pageTitle.isEmpty {
                result.append(
                    InformationRow(
                        label: appLocalized("entry.link.title", fallback: "Title"),
                        value: pageTitle
                    )
                )
            }
        case .email:
            result.append(
                InformationRow(
                    label: appLocalized("type.email", fallback: "Email"),
                    value: item.title
                )
            )
        case .image:
            if let image = item.image {
                result.append(
                    InformationRow(
                        label: appLocalized("entry.dimensions", fallback: "Dimensions"),
                        value: HistoryFormatting.dimensions(width: image.width, height: image.height)
                    )
                )
                result.append(
                    InformationRow(
                        label: appLocalized("entry.size", fallback: "Size"),
                        value: HistoryFormatting.byteCount(image.byteSize)
                    )
                )
            }
        case .file:
            if item.files.count > 1 {
                result.append(
                    InformationRow(
                        label: appLocalized("entry.files", fallback: "Files"),
                        value: HistoryFormatting.count(item.files.count)
                    )
                )
            }
            let totalSize = item.files.reduce(0) { $0 + $1.byteSize }
            if item.files.isEmpty {
                result.append(
                    InformationRow(
                        label: appLocalized("entry.file.path", fallback: "Path"),
                        value: appLocalized("entry.file.unavailable", fallback: "File unavailable"),
                        lineLimit: 2,
                        isError: true
                    )
                )
            } else {
                let formattedPaths = item.files
                    .map { ($0.path as NSString).abbreviatingWithTildeInPath }
                    .joined(separator: "\n")
                result.append(
                    InformationRow(
                        label: appLocalized("entry.file.path", fallback: "Path"),
                        value: formattedPaths,
                        lineLimit: item.files.count > 1 ? 2 : 1
                    )
                )
                result.append(
                    InformationRow(
                        label: appLocalized("entry.size", fallback: "Size"),
                        value: HistoryFormatting.byteCount(totalSize)
                    )
                )
            }
        case .color:
            break
        }

        if item.timesCopied > 1 {
            result.append(
                InformationRow(
                    label: appLocalized("entry.timesCopied", fallback: "Times copied"),
                    value: HistoryFormatting.count(item.timesCopied)
                )
            )
        }
        result.append(
            InformationRow(
                label: appLocalized("entry.lastCopied", fallback: "Last copied"),
                value: HistoryFormatting.lastCopiedText(
                    for: item.lastCopiedAt,
                    now: model.currentDate,
                    calendar: model.calendar
                ),
                lineLimit: 1
            )
        )
        return result
    }
}

private struct InformationRow {
    let label: String
    let value: String
    var icon: NSImage?
    var lineLimit: Int = 1
    var isError: Bool = false
}
