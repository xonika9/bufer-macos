import BuferCore
import Foundation

enum HistoryFormatting {
    static func byteCount(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .file)
    }

    static func count(_ value: Int) -> String {
        value.formatted()
    }

    static func dimensions(width: Int, height: Int) -> String {
        let format = appLocalized("entry.dimensionsValue", fallback: "%d × %d")
        return String(format: format, Int32(clamping: width), Int32(clamping: height))
    }

    static func imageTitle(width: Int, height: Int) -> String {
        let format = appLocalized("entry.imageTitle", fallback: "Image (%d×%d)")
        return String(format: format, Int32(clamping: width), Int32(clamping: height))
    }

    static func truncatedPreviewNotice(shown: Int, total: Int) -> String {
        String(
            format: appLocalized(
                "entry.preview.truncated",
                fallback: "Showing first %@ of %@ characters"
            ),
            count(shown),
            count(total)
        )
    }

    static func multiFileCount(_ fileCount: Int) -> String {
        String(
            format: appLocalized("entry.multiFileCount", fallback: "%@ files"),
            count(fileCount)
        )
    }

    static func multiFileMore(_ remainingCount: Int) -> String {
        String(
            format: appLocalized("entry.multiFileMore", fallback: "+%@ more"),
            count(remainingCount)
        )
    }

    static func copyColorFormatHelp(_ formatLabel: String) -> String {
        String(
            format: appLocalized("entry.color.copyFormat", fallback: "Copy %@"),
            formatLabel
        )
    }

    static func copiedValueBanner(_ value: String) -> String {
        String(
            format: appLocalized("history.action.copyDoneValue", fallback: "Copied: %@"),
            value
        )
    }

    static func typeTitle(_ type: ClipboardItemType) -> String {
        switch type {
        case .text:
            return appLocalized("type.text", fallback: "Text")
        case .link:
            return appLocalized("type.link", fallback: "Link")
        case .email:
            return appLocalized("type.email", fallback: "Email")
        case .image:
            return appLocalized("type.image", fallback: "Image")
        case .file:
            return appLocalized("type.file", fallback: "File")
        case .color:
            return appLocalized("type.color", fallback: "Color")
        }
    }

    static func entryTitle(for item: ClipboardItem) -> String {
        if item.hasCustomTitle {
            return item.displayTitle
        }
        if item.type == .image, let image = item.image {
            return imageTitle(width: image.width, height: image.height)
        }
        if item.type == .text, item.plainText == nil {
            return appLocalized("entry.richText.title", fallback: "Formatted text")
        }
        return item.title
    }

    static func sectionTitle(for kind: HistorySectionKind) -> String {
        switch kind {
        case .pinned:
            return appLocalized("history.section.pinned", fallback: "Pinned")
        case .today:
            return appLocalized("history.section.today", fallback: "Today")
        case .yesterday:
            return appLocalized("history.section.yesterday", fallback: "Yesterday")
        case let .date(date):
            return date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    static func lastCopiedText(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = sectionTitle(for: .today)
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            day = sectionTitle(for: .yesterday)
        } else {
            day = sectionTitle(for: .date(date))
        }
        let time = date.formatted(.dateTime.hour().minute().second())
        return "\(day), \(time)"
    }
}
