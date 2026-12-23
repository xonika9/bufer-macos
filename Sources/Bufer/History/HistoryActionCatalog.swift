import BuferCore

enum HistoryActionCatalog {
    static func historyWideActions() -> [HistoryActionItem] {
        [deleteRecentAction(), clearHistoryAction()]
    }

    static func actions(
        for item: ClipboardItem,
        canAutoPaste: Bool,
        isAccessibilityGranted: Bool,
        primaryActionTitle: String,
        supportsPlainTextPaste: Bool,
        supportsContentEditing: Bool
    ) -> [HistoryActionItem] {
        let primaryTitle = canAutoPaste
            ? primaryActionTitle
            : appLocalized("actions.copy", fallback: "Copy")

        var actions: [HistoryActionItem] = [
            HistoryActionItem(
                kind: .paste,
                title: primaryTitle,
                systemImage: canAutoPaste ? "doc.on.clipboard" : "doc.on.doc",
                shortcutKeys: ["↵"],
                group: .primary,
                usesTargetAppIcon: canAutoPaste,
                searchKeywords: canAutoPaste
                    ? ["paste", "insert", "вставить"]
                    : ["copy", "paste", "clipboard", "копировать", "вставить"]
            )
        ]

        if supportsPlainTextPaste {
            let plainTextTitle: String
            let plainTextKeywords: [String]
            if item.type == .file {
                plainTextTitle = canAutoPaste
                    ? appLocalized("actions.pastePathAsPlainText", fallback: "Paste Path as Plain Text")
                    : appLocalized("actions.copyPath", fallback: "Copy Path")
                plainTextKeywords = [
                    "path", "plain", "text", "file", "paste", "copy",
                    "путь", "текст", "файл", "копировать", "вставить"
                ]
            } else {
                plainTextTitle = canAutoPaste
                    ? appLocalized("actions.pastePlainText", fallback: "Paste Without Formatting")
                    : appLocalized("actions.copyPlainText", fallback: "Copy Without Formatting")
                plainTextKeywords = [
                    "plain", "text", "unformatted", "strip", "paste", "copy",
                    "текст", "без форматирования"
                ]
            }
            actions.append(
                HistoryActionItem(
                    kind: .pasteWithoutFormatting,
                    title: plainTextTitle,
                    systemImage: "doc.plaintext",
                    shortcutKeys: ["⇧", "↵"],
                    group: .primary,
                    searchKeywords: plainTextKeywords
                )
            )
        }

        if item.type == .image {
            actions.append(
                HistoryActionItem(
                    kind: .pasteAsPNG,
                    title: canAutoPaste
                        ? appLocalized("actions.pasteAsPNG", fallback: "Paste as PNG")
                        : appLocalized("actions.copyAsPNG", fallback: "Copy as PNG"),
                    systemImage: "photo.on.rectangle",
                    shortcutKeys: ["⇧", "↵"],
                    group: .primary,
                    searchKeywords: ["png", "image", "paste", "copy", "картинка", "изображение"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .pasteAndKeepOpen,
                title: canAutoPaste
                    ? appLocalized("actions.pasteKeepOpen", fallback: "Paste and Keep Window Open")
                    : appLocalized("actions.copyKeepOpen", fallback: "Copy and Keep Window Open"),
                systemImage: canAutoPaste ? "doc.on.clipboard" : "doc.on.doc",
                shortcutKeys: ["⌥", "↵"],
                group: .primary,
                usesTargetAppIcon: canAutoPaste,
                searchKeywords: ["keep", "open", "window", "stay", "paste", "copy", "окно", "не закрывать"]
            )
        )

        if canAutoPaste {
            actions.append(
                HistoryActionItem(
                    kind: .copy,
                    title: appLocalized("actions.copy", fallback: "Copy"),
                    systemImage: "doc.on.doc",
                    shortcutKeys: ["⌘", "C"],
                    group: .primary,
                    searchKeywords: ["copy", "clipboard", "копировать"]
                )
            )
        }

        if !isAccessibilityGranted {
            actions.append(
                HistoryActionItem(
                    kind: .enableAutoPaste,
                    title: appLocalized("actions.enableAutoPaste", fallback: "Enable Auto-Paste…"),
                    systemImage: "hand.raised",
                    shortcutKeys: [],
                    group: .primary,
                    searchKeywords: ["auto", "paste", "accessibility", "permission", "settings", "автовставка", "доступ"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .share,
                title: appLocalized("actions.share", fallback: "Share…"),
                systemImage: "square.and.arrow.up",
                shortcutKeys: [],
                group: .secondary,
                searchKeywords: ["share", "send", "airdrop", "поделиться"]
            )
        )

        if item.type == .color, item.color != nil {
            let colorActions: [(kind: HistoryActionKind, title: String, systemImage: String, keyword: String)] = [
                (.copyColorHEX, appLocalized("actions.copyHex", fallback: "Copy HEX"), "number", "hex"),
                (.copyColorRGB, appLocalized("actions.copyRGB", fallback: "Copy RGB"), "paintpalette", "rgb"),
                (.copyColorHSL, appLocalized("actions.copyHSL", fallback: "Copy HSL"), "circle.lefthalf.filled", "hsl"),
                (.copyColorOKLCH, appLocalized("actions.copyOKLCH", fallback: "Copy OKLCH"), "swatchpalette", "oklch")
            ]
            for color in colorActions {
                actions.append(
                    HistoryActionItem(
                        kind: color.kind,
                        title: color.title,
                        systemImage: color.systemImage,
                        shortcutKeys: [],
                        group: .secondary,
                        searchKeywords: [color.keyword, "color", "copy", "цвет"]
                    )
                )
            }
        }

        if item.type == .image {
            actions.append(
                HistoryActionItem(
                    kind: .annotateInPreview,
                    title: appLocalized("actions.annotateInPreview", fallback: "Annotate in Preview"),
                    systemImage: "pencil.tip.crop.circle",
                    shortcutKeys: ["⇧", "⌘", "A"],
                    group: .secondary,
                    searchKeywords: ["annotate", "preview", "markup", "draw", "image", "просмотр", "разметка"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .saveImage,
                    title: appLocalized("actions.saveImage", fallback: "Save Image…"),
                    systemImage: "square.and.arrow.down",
                    shortcutKeys: ["⌘", "S"],
                    group: .secondary,
                    searchKeywords: ["save", "export", "download", "image", "сохранить", "изображение"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyTextFromImage,
                    title: appLocalized("actions.copyTextFromImage", fallback: "Copy Text from Image"),
                    systemImage: "text.viewfinder",
                    shortcutKeys: ["⌥", "⌘", "C"],
                    group: .secondary,
                    searchKeywords: ["ocr", "recognize", "text", "image", "scan", "extract", "copy", "текст", "распознать"]
                )
            )
            actions.append(
                HistoryActionItem(
                    kind: .copyTextFromQRCode,
                    title: appLocalized("actions.copyTextFromQRCode", fallback: "Copy Text from QR Code"),
                    systemImage: "qrcode.viewfinder",
                    shortcutKeys: ["⌥", "⇧", "⌘", "C"],
                    group: .secondary,
                    searchKeywords: ["qr", "qrcode", "barcode", "scan", "code", "copy", "код"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .quickLook,
                title: appLocalized("actions.quickLook", fallback: "Quick Look"),
                systemImage: "eye",
                shortcutKeys: ["⌘", "Y"],
                group: .secondary,
                searchKeywords: ["quick", "look", "quicklook", "preview", "inspect", "просмотр"]
            )
        )

        if supportsContentEditing {
            actions.append(
                HistoryActionItem(
                    kind: .editContent,
                    title: appLocalized("actions.editContent", fallback: "Edit Content…"),
                    systemImage: "pencil",
                    shortcutKeys: ["⌘", "E"],
                    group: .secondary,
                    searchKeywords: ["edit", "modify", "change", "content", "редактировать", "изменить"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .rename,
                title: appLocalized("actions.rename", fallback: "Rename…"),
                systemImage: "character.cursor.ibeam",
                shortcutKeys: ["⇧", "⌘", "R"],
                group: .secondary,
                searchKeywords: ["rename", "title", "name", "label", "переименовать", "название"]
            )
        )

        actions.append(
            HistoryActionItem(
                kind: .togglePin,
                title: item.isPinned
                    ? appLocalized("actions.unpin", fallback: "Unpin")
                    : appLocalized("actions.pin", fallback: "Pin"),
                systemImage: item.isPinned ? "pin.slash" : "pin",
                shortcutKeys: ["⇧", "⌘", "P"],
                group: .secondary,
                searchKeywords: item.isPinned
                    ? ["unpin", "pin", "открепить", "закрепить"]
                    : ["pin", "favorite", "закрепить"]
            )
        )

        if item.type == .link {
            actions.append(
                HistoryActionItem(
                    kind: .openLink,
                    title: appLocalized("actions.openLink", fallback: "Open Link"),
                    systemImage: "arrow.up.right.square",
                    shortcutKeys: ["⌘", "O"],
                    group: .secondary,
                    searchKeywords: ["open", "link", "url", "browser", "website", "открыть", "ссылка"]
                )
            )
        }

        if item.type == .email {
            actions.append(
                HistoryActionItem(
                    kind: .composeEmail,
                    title: appLocalized("actions.composeEmail", fallback: "Compose Email"),
                    systemImage: "envelope",
                    shortcutKeys: ["⌘", "O"],
                    group: .secondary,
                    searchKeywords: ["compose", "email", "mail", "mailto", "send", "письмо", "почта"]
                )
            )
        }

        if item.type == .file {
            actions.append(
                HistoryActionItem(
                    kind: .revealInFinder,
                    title: appLocalized("actions.showInFinder", fallback: "Show in Finder"),
                    systemImage: "folder",
                    shortcutKeys: ["⌘", "O"],
                    group: .secondary,
                    searchKeywords: ["finder", "reveal", "show", "file", "folder", "показать", "файл"]
                )
            )
        }

        actions.append(
            HistoryActionItem(
                kind: .delete,
                title: appLocalized("actions.delete", fallback: "Delete Entry"),
                systemImage: "trash",
                shortcutKeys: ["⌃", "X"],
                group: .destructive,
                searchKeywords: ["delete", "remove", "trash", "entry", "удалить"]
            )
        )
        actions.append(contentsOf: historyWideActions())
        return actions
    }

    private static func deleteRecentAction() -> HistoryActionItem {
        HistoryActionItem(
            kind: .deleteRecent,
            title: appLocalized("actions.deleteRecent", fallback: "Delete Recent Entries…"),
            systemImage: "clock.arrow.circlepath",
            shortcutKeys: ["⇧", "⌘", "X"],
            group: .destructive,
            searchKeywords: ["delete", "recent", "remove", "history", "удалить", "недавние"]
        )
    }

    private static func clearHistoryAction() -> HistoryActionItem {
        HistoryActionItem(
            kind: .clearHistory,
            title: appLocalized("actions.clearHistory", fallback: "Clear History"),
            systemImage: "trash.slash",
            shortcutKeys: ["⌃", "⇧", "X"],
            group: .destructive,
            searchKeywords: ["clear", "history", "wipe", "remove", "all", "очистить", "история"]
        )
    }
}
