import AppKit
import BuferCore
import Carbon.HIToolbox
import Foundation
import SwiftUI
import XCTest
@testable import Bufer

final class HistoryViewModelTests: TemporaryDirectoryTestCase {
    // MARK: - Search and filtering

    @MainActor
    func testFiltersByTypeAndSearchAcrossAllFiveTypes() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let textItem = try recordText("Alpha beta note", source: textEditSource, at: date(14, 0), in: harness.store)
        let linkItem = try recordLink(
            "https://example.com/docs/plan?q=swift",
            source: textEditSource,
            at: date(13, 50),
            in: harness.store
        )
        let imageItem = try recordImage(
            width: 60,
            height: 40,
            source: textEditSource,
            at: date(13, 40),
            in: harness.store
        )
        let fileItem = try recordFile(
            named: "report.txt",
            source: textEditSource,
            in: directory,
            at: date(13, 30),
            store: harness.store
        )
        let colorItem = try recordColor("#FF8800", source: textEditSource, at: date(13, 20), in: harness.store)

        viewModel.reloadItems()
        XCTAssertEqual(viewModel.totalItemCount, 5)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [textItem.id, linkItem.id, imageItem.id, fileItem.id, colorItem.id])
        XCTAssertEqual(viewModel.selectedItemID, textItem.id)

        viewModel.selectedFilter = .image
        XCTAssertEqual(viewModel.flatItems.map(\.id), [imageItem.id])
        XCTAssertEqual(viewModel.selectedItemID, imageItem.id)
        XCTAssertEqual(viewModel.selectedItem?.type, .image)

        viewModel.selectedFilter = .all
        viewModel.searchQuery = "example.com/docs"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [linkItem.id])
        XCTAssertEqual(viewModel.selectedItemID, linkItem.id)
        XCTAssertEqual(viewModel.selectedItem?.type, .link)

        viewModel.searchQuery = "swift"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [linkItem.id])

        viewModel.searchQuery = "textedit"
        XCTAssertEqual(viewModel.flatItems.count, 5)
        XCTAssertEqual(viewModel.selectedItemID, linkItem.id)
        viewModel.selectItem(textItem.id)
        XCTAssertEqual(viewModel.selectedItemID, textItem.id)

        viewModel.searchQuery = "zzzz-no-match"
        XCTAssertTrue(viewModel.sections.isEmpty)
        XCTAssertNil(viewModel.selectedItemID)
        XCTAssertEqual(viewModel.totalItemCount, 5)
        XCTAssertEqual(viewModel.availableActions.map(\.kind), [.deleteRecent, .clearHistory])

        viewModel.searchQuery = ""
        viewModel.selectedFilter = .color
        XCTAssertEqual(viewModel.flatItems.map(\.id), [colorItem.id])

        viewModel.selectedFilter = .file
        viewModel.searchQuery = "report"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [fileItem.id])
    }

    // MARK: - Sections and selection

    @MainActor
    func testSectionsGroupPinnedTodayYesterdayAndOlderDates() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let oldItem = try recordText("Older entry", source: nil, at: dayDate(day: 15, hour: 9), in: harness.store)
        let yesterdayItem = try recordText("Yesterday entry", source: nil, at: dayDate(day: 18, hour: 10), in: harness.store)
        let todayEarlier = try recordText("Today earlier", source: nil, at: dayDate(day: 19, hour: 10), in: harness.store)
        let todayLater = try recordText("Today later", source: nil, at: dayDate(day: 19, hour: 11), in: harness.store)
        let pinnedItem = try recordText("Pinned entry", source: nil, at: dayDate(day: 19, hour: 9), in: harness.store)
        _ = try harness.store.togglePin(id: pinnedItem.id, now: dayDate(day: 19, hour: 12))

        viewModel.reloadItems()

        XCTAssertEqual(viewModel.sections.count, 4)
        XCTAssertEqual(viewModel.sections[0].kind, .pinned)
        XCTAssertEqual(viewModel.sections[0].items.map(\.id), [pinnedItem.id])
        XCTAssertEqual(viewModel.sections[1].kind, .today)
        XCTAssertEqual(viewModel.sections[1].items.map(\.id), [todayLater.id, todayEarlier.id])
        XCTAssertEqual(viewModel.sections[2].kind, .yesterday)
        XCTAssertEqual(viewModel.sections[2].items.map(\.id), [yesterdayItem.id])
        if case let .date(day) = viewModel.sections[3].kind {
            XCTAssertEqual(day, fixedCalendar().startOfDay(for: dayDate(day: 15)))
        } else {
            XCTFail("Expected older date section")
        }
        XCTAssertEqual(viewModel.sections[3].items.map(\.id), [oldItem.id])

        XCTAssertEqual(
            viewModel.flatItems.map(\.id),
            [pinnedItem.id, todayLater.id, todayEarlier.id, yesterdayItem.id, oldItem.id]
        )
        XCTAssertEqual(viewModel.selectedItemID, pinnedItem.id)
    }

    @MainActor
    func testSelectionMovementAcrossSectionsClampsAndPreservesOnReload() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let oldItem = try recordText("Older entry", source: nil, at: dayDate(day: 15, hour: 9), in: harness.store)
        let yesterdayItem = try recordText("Yesterday entry", source: nil, at: dayDate(day: 18, hour: 10), in: harness.store)
        let todayItem = try recordText("Today entry", source: nil, at: dayDate(day: 19, hour: 10), in: harness.store)
        let pinnedItem = try recordText("Pinned entry", source: nil, at: dayDate(day: 19, hour: 9), in: harness.store)
        _ = try harness.store.togglePin(id: pinnedItem.id, now: dayDate(day: 19, hour: 12))
        viewModel.reloadItems()

        XCTAssertEqual(viewModel.selectedItemID, pinnedItem.id)
        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedItemID, todayItem.id)
        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedItemID, yesterdayItem.id)
        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedItemID, oldItem.id)
        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedItemID, oldItem.id)
        viewModel.moveSelection(delta: -10)
        XCTAssertEqual(viewModel.selectedItemID, pinnedItem.id)

        viewModel.selectItem(yesterdayItem.id)
        XCTAssertEqual(viewModel.selectedItemID, yesterdayItem.id)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.selectedItemID, yesterdayItem.id)

        viewModel.selectItem(UUID())
        XCTAssertEqual(viewModel.selectedItemID, yesterdayItem.id)
    }

    // MARK: - Primary action label

    @MainActor
    func testPrimaryActionTitleReflectsAccessibilityAndTargetApp() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel
        let target = TargetApplication(
            processIdentifier: 4242,
            bundleIdentifier: "com.apple.TextEdit",
            localizedName: "TextEdit"
        )

        viewModel.setTargetApplication(target)
        XCTAssertFalse(viewModel.isAccessibilityGranted)
        XCTAssertEqual(viewModel.targetAppName, "TextEdit")
        XCTAssertEqual(
            viewModel.primaryActionTitle,
            appLocalized("history.action.copy", fallback: "Copy")
        )

        harness.trust.trusted = true
        viewModel.refreshAccessibility()
        XCTAssertTrue(viewModel.isAccessibilityGranted)
        XCTAssertEqual(
            viewModel.primaryActionTitle,
            String(format: appLocalized("history.action.pasteTo", fallback: "Paste to %@"), "TextEdit")
        )

        viewModel.setTargetApplication(nil)
        XCTAssertNil(viewModel.targetAppName)
        XCTAssertEqual(
            viewModel.primaryActionTitle,
            appLocalized("actions.paste", fallback: "Paste")
        )

        viewModel.setTargetApplication(TargetApplication(processIdentifier: 77, localizedName: "   "))
        XCTAssertEqual(
            viewModel.primaryActionTitle,
            appLocalized("actions.paste", fallback: "Paste")
        )

        harness.trust.trusted = false
        viewModel.refreshAccessibility()
        viewModel.setTargetApplication(target)
        XCTAssertEqual(
            viewModel.primaryActionTitle,
            appLocalized("history.action.copy", fallback: "Copy")
        )
    }

    // MARK: - Paste, paste without formatting, copy

    @MainActor
    func testPasteWithoutFormattingWritesPlainTextOnly() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )

        let rtfData = Data("{\\rtf1\\ansi Formatted hello}".utf8)
        let htmlData = Data("<b>Formatted hello</b>".utf8)
        let item = try record(
            PasteboardSnapshot(
                plainText: "Formatted hello",
                rtfData: rtfData,
                htmlData: htmlData,
                sourceApp: textEditSource,
                pasteboardTypes: ["public.utf8-plain-text", "public.rtf", "public.html"]
            ),
            at: date(14, 0),
            in: harness.store
        )
        XCTAssertNotNil(item.richText?.rtfBlobFilename)
        XCTAssertNotNil(item.richText?.htmlBlobFilename)
        viewModel.reloadItems()

        let outcome = await viewModel.performPasteWithoutFormatting()
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(harness.writer.payloads.count, 1)
        let plainPayload = try XCTUnwrap(harness.writer.payloads.first)
        XCTAssertEqual(plainPayload.plainText, "Formatted hello")
        XCTAssertNil(plainPayload.rtfData)
        XCTAssertNil(plainPayload.htmlData)
        XCTAssertEqual(harness.poster.postCount, 1)
        XCTAssertEqual(harness.closePanel.count, 1)
        XCTAssertEqual(harness.activator.requestedActivations.count, 1)

        let primaryOutcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(primaryOutcome, .pasted)
        XCTAssertEqual(harness.writer.payloads.count, 2)
        let fullPayload = try XCTUnwrap(harness.writer.payloads.last)
        XCTAssertEqual(fullPayload.plainText, "Formatted hello")
        XCTAssertEqual(fullPayload.rtfData, rtfData)
        XCTAssertEqual(fullPayload.htmlData, htmlData)
        XCTAssertEqual(harness.poster.postCount, 2)
    }

    @MainActor
    func testPasteWithoutFormattingIsContextualAndCopyAvoidsSyntheticPaste() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )

        let link = try recordLink(
            "https://example.com/a",
            source: textEditSource,
            at: date(14, 0),
            in: harness.store
        )
        let image = try recordImage(width: 20, height: 10, source: nil, at: date(13, 0), in: harness.store)
        let file = try recordFile(named: "note.txt", in: directory, at: date(12, 0), store: harness.store)
        let color = try recordColor("rgb(10, 20, 30)", source: nil, at: date(11, 0), in: harness.store)
        _ = (link, image, file, color)
        viewModel.reloadItems()

        viewModel.selectItem(link.id)
        XCTAssertTrue(viewModel.availableActions.contains(where: { $0.kind == .pasteWithoutFormatting }))

        let copyOutcome = await viewModel.performCopy()
        XCTAssertEqual(copyOutcome, .copiedOnly)
        XCTAssertEqual(harness.poster.postCount, 0)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "https://example.com/a")
        XCTAssertEqual(harness.writer.payloads.last?.urlString, "https://example.com/a")
        XCTAssertEqual(harness.closePanel.count, 1)
        XCTAssertEqual(harness.activator.requestedActivations.count, 1)

        viewModel.selectItem(image.id)
        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .pasteWithoutFormatting }))
        let imageOutcome = await viewModel.performPasteWithoutFormatting()
        XCTAssertNil(imageOutcome)
        XCTAssertEqual(harness.writer.payloads.count, 1)

        viewModel.selectItem(file.id)
        let filePlainAction = try XCTUnwrap(
            viewModel.availableActions.first(where: { $0.kind == .pasteWithoutFormatting })
        )
        XCTAssertEqual(
            filePlainAction.title,
            appLocalized("actions.pastePathAsPlainText", fallback: "Paste Path as Plain Text")
        )
        XCTAssertFalse(
            viewModel.supportsPlainTextPaste(
                ClipboardItem(
                    type: .file,
                    contentHash: "empty-file",
                    title: "Empty",
                    files: [],
                    firstCopiedAt: date(12, 0),
                    lastCopiedAt: date(12, 0)
                )
            )
        )

        viewModel.selectItem(color.id)
        XCTAssertTrue(viewModel.availableActions.contains(where: { $0.kind == .pasteWithoutFormatting }))
    }

    @MainActor
    func testUntrustedPrimaryActionFallsBackToSilentCopyOnly() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )
        _ = try recordText("Plain copy", source: textEditSource, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()

        let outcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(outcome, .copiedOnly)
        XCTAssertEqual(harness.writer.payloads.count, 1)
        XCTAssertEqual(harness.writer.payloads.first?.plainText, "Plain copy")
        XCTAssertEqual(harness.poster.postCount, 0)
        XCTAssertEqual(harness.closePanel.count, 1)
        XCTAssertEqual(harness.activator.requestedActivations.count, 1)
    }

    // MARK: - Pin and unpin

    @MainActor
    func testPinAndUnpinMovesItemBetweenSectionsAndPreservesSelection() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        _ = try recordText("Newest", source: nil, at: date(14, 0), in: harness.store)
        let targetItem = try recordText("Target", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(targetItem.id)
        XCTAssertTrue(viewModel.performTogglePin())
        XCTAssertEqual(viewModel.selectedItemID, targetItem.id)
        XCTAssertEqual(viewModel.sections.first?.kind, .pinned)
        XCTAssertEqual(viewModel.sections.first?.items.map(\.id), [targetItem.id])
        XCTAssertTrue(try XCTUnwrap(harness.store.items.first(where: { $0.id == targetItem.id })).isPinned)
        let toggleAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .togglePin }))
        XCTAssertEqual(toggleAction.title, appLocalized("actions.unpin", fallback: "Unpin"))

        XCTAssertTrue(viewModel.performTogglePin())
        XCTAssertEqual(viewModel.selectedItemID, targetItem.id)
        XCTAssertFalse(try XCTUnwrap(harness.store.items.first(where: { $0.id == targetItem.id })).isPinned)
        XCTAssertNotEqual(viewModel.sections.first?.kind, .pinned)
        let pinAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .togglePin }))
        XCTAssertEqual(pinAction.title, appLocalized("actions.pin", fallback: "Pin"))
    }

    // MARK: - Open link / show in Finder

    @MainActor
    func testOpenLinkOnlyForLinksAndShowInFinderOnlyForFiles() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let linkURL = "https://example.com/path?q=1"
        let link = try recordLink(linkURL, source: nil, at: date(14, 0), in: harness.store)
        let file = try recordFile(named: "sample.txt", in: directory, at: date(13, 0), store: harness.store)
        let text = try recordText("Just text", source: nil, at: date(12, 0), in: harness.store)
        let image = try recordImage(width: 16, height: 16, source: nil, at: date(11, 0), in: harness.store)
        let color = try recordColor("#00FF00", source: nil, at: date(10, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(link.id)
        let linkKinds = viewModel.availableActions.map(\.kind)
        XCTAssertTrue(linkKinds.contains(.openLink))
        XCTAssertFalse(linkKinds.contains(.revealInFinder))
        viewModel.performOpenOrReveal()
        XCTAssertEqual(harness.urlOpener.openedURLs, [try XCTUnwrap(URL(string: linkURL))])
        XCTAssertTrue(harness.fileRevealer.revealed.isEmpty)
        viewModel.performRevealInFinder()
        XCTAssertTrue(harness.fileRevealer.revealed.isEmpty)

        viewModel.selectItem(file.id)
        let fileKinds = viewModel.availableActions.map(\.kind)
        XCTAssertTrue(fileKinds.contains(.revealInFinder))
        XCTAssertFalse(fileKinds.contains(.openLink))
        viewModel.performOpenOrReveal()
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)
        XCTAssertEqual(
            harness.fileRevealer.revealed,
            [[URL(fileURLWithPath: try XCTUnwrap(file.files.first).path)]]
        )
        viewModel.performOpenLink()
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)

        for item in [text, image, color] {
            viewModel.selectItem(item.id)
            let kinds = viewModel.availableActions.map(\.kind)
            XCTAssertFalse(kinds.contains(.openLink))
            XCTAssertFalse(kinds.contains(.revealInFinder))
            viewModel.performOpenOrReveal()
        }
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)
        XCTAssertEqual(harness.fileRevealer.revealed.count, 1)

        viewModel.selectItem(link.id)
        let actions = viewModel.availableActions
        XCTAssertEqual(
            actions.map(\.kind),
            [
                .paste, .pasteWithoutFormatting, .pasteAndKeepOpen, .copy, .enableAutoPaste,
                .share, .quickLook, .editContent, .rename, .togglePin, .openLink,
                .delete, .deleteRecent, .clearHistory
            ]
        )
        XCTAssertEqual(
            actions.map(\.shortcutKeys),
            [
                ["↵"], ["⇧", "↵"], ["⌥", "↵"], ["⌘", "C"], [], [],
                ["⌘", "Y"], ["⌘", "E"], ["⇧", "⌘", "R"], ["⇧", "⌘", "P"], ["⌘", "O"],
                ["⌃", "X"], ["⇧", "⌘", "X"], ["⌃", "⇧", "X"]
            ]
        )
        XCTAssertEqual(actions.filter(\.isDestructive).map(\.kind), [.delete, .deleteRecent, .clearHistory])
    }

    // MARK: - Delete

    @MainActor
    func testDeleteAdvancesSelectionAndUpdatesState() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let first = try recordText("First", source: nil, at: date(14, 0), in: harness.store)
        let second = try recordText("Second", source: nil, at: date(13, 0), in: harness.store)
        let third = try recordText("Third", source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, second.id, third.id])

        viewModel.selectItem(second.id)
        viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, third.id])
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(harness.store.itemCount, 2)

        viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id])
        XCTAssertEqual(viewModel.selectedItemID, first.id)

        viewModel.performDeleteSelected()
        XCTAssertTrue(viewModel.sections.isEmpty)
        XCTAssertNil(viewModel.selectedItemID)
        XCTAssertEqual(viewModel.totalItemCount, 0)
        XCTAssertTrue(viewModel.availableActions.isEmpty)
        viewModel.performDeleteSelected()
        XCTAssertNil(viewModel.selectedItemID)
    }

    // MARK: - Clear history

    @MainActor
    func testClearHistoryConfirmationPreservesPinnedEntriesAndBlobs() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let pinnedImage = try recordImage(width: 24, height: 24, source: nil, at: date(14, 0), in: harness.store)
        let unpinnedImage = try recordImage(width: 32, height: 18, source: nil, at: date(13, 0), in: harness.store)
        let unpinnedText = try recordText("Remove me", source: nil, at: date(12, 0), in: harness.store)
        _ = try harness.store.togglePin(id: pinnedImage.id, now: date(14, 30))
        viewModel.reloadItems()
        viewModel.selectItem(unpinnedImage.id)

        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let pinnedBlob = try XCTUnwrap(pinnedImage.image?.blobFilename)
        let pinnedThumb = try XCTUnwrap(pinnedImage.image?.thumbnailFilename)
        let unpinnedBlob = try XCTUnwrap(unpinnedImage.image?.blobFilename)
        let unpinnedThumb = try XCTUnwrap(unpinnedImage.image?.thumbnailFilename)
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(pinnedBlob).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(unpinnedBlob).path))
        XCTAssertNotNil(viewModel.thumbnailImage(for: unpinnedImage))
        XCTAssertNotNil(viewModel.fullImage(for: unpinnedImage))
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)
        XCTAssertEqual(viewModel.cachedImageCount, 1)

        viewModel.requestClearHistory()
        XCTAssertTrue(viewModel.isClearConfirmationPresented)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        viewModel.cancelClearHistory()
        XCTAssertFalse(viewModel.isClearConfirmationPresented)
        XCTAssertEqual(harness.store.itemCount, 3)

        viewModel.requestClearHistory()
        let removed = viewModel.confirmClearHistory()
        XCTAssertEqual(removed, 2)
        XCTAssertFalse(viewModel.isClearConfirmationPresented)
        XCTAssertEqual(harness.store.items.map(\.id), [pinnedImage.id])
        XCTAssertEqual(viewModel.flatItems.map(\.id), [pinnedImage.id])
        XCTAssertEqual(viewModel.selectedItemID, pinnedImage.id)
        XCTAssertEqual(viewModel.totalItemCount, 1)
        XCTAssertFalse(viewModel.sections.contains(where: { $0.items.contains(where: { $0.id == unpinnedText.id }) }))

        XCTAssertTrue(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(pinnedBlob).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(pinnedThumb).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(unpinnedBlob).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(unpinnedThumb).path))
        XCTAssertEqual(viewModel.cachedThumbnailCount, 0)
        XCTAssertEqual(viewModel.cachedImageCount, 0)
    }

    // MARK: - Command-digit triggers

    @MainActor
    func testCommandDigitTriggersNthVisibleEntry() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )

        let first = try recordText("First entry", source: nil, at: date(14, 0), in: harness.store)
        let second = try recordText("Second entry", source: nil, at: date(13, 0), in: harness.store)
        let third = try recordText("Third entry", source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.selectedItemID, first.id)

        let triggered = await viewModel.triggerItemAtOneBasedIndex(2)
        XCTAssertTrue(triggered)
        XCTAssertEqual(viewModel.selectedItemID, second.id)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Second entry")
        XCTAssertEqual(harness.closePanel.count, 1)

        let triggeredThird = await viewModel.triggerItemAtOneBasedIndex(3)
        XCTAssertTrue(triggeredThird)
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Third entry")

        let zeroTrigger = await viewModel.triggerItemAtOneBasedIndex(0)
        XCTAssertFalse(zeroTrigger)
        let tenTrigger = await viewModel.triggerItemAtOneBasedIndex(10)
        XCTAssertFalse(tenTrigger)
        let outOfRangeTrigger = await viewModel.triggerItemAtOneBasedIndex(4)
        XCTAssertFalse(outOfRangeTrigger)
        XCTAssertEqual(harness.writer.payloads.count, 2)

        viewModel.searchQuery = "First"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id])
        let filteredOutTrigger = await viewModel.triggerItemAtOneBasedIndex(2)
        XCTAssertFalse(filteredOutTrigger)
        XCTAssertEqual(harness.writer.payloads.count, 2)
    }

    // MARK: - Actions menu

    @MainActor
    func testActionsMenuKeyboardNavigationAndExecution() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel

        let item = try recordText("Action target", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()

        XCTAssertEqual(
            viewModel.availableActions.map(\.kind),
            [
                .paste, .pasteWithoutFormatting, .pasteAndKeepOpen, .copy, .enableAutoPaste,
                .share, .quickLook, .editContent, .rename, .togglePin,
                .delete, .deleteRecent, .clearHistory
            ]
        )
        let menuActionWhileClosed = await viewModel.performSelectedMenuAction()
        XCTAssertFalse(menuActionWhileClosed)

        viewModel.toggleActionsMenu()
        XCTAssertTrue(viewModel.isActionsMenuOpen)
        XCTAssertEqual(viewModel.selectedActionIndex, 0)
        let scrollTokenBefore = viewModel.actionKeyboardScrollToken
        viewModel.selectedActionIndex = 3
        XCTAssertEqual(viewModel.actionKeyboardScrollToken, scrollTokenBefore)
        viewModel.selectedActionIndex = 0
        viewModel.moveActionSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedActionIndex, 1)
        XCTAssertEqual(viewModel.actionKeyboardScrollToken, scrollTokenBefore + 1)
        viewModel.moveActionSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedActionIndex, 2)
        viewModel.moveActionSelection(delta: -10)
        XCTAssertEqual(viewModel.selectedActionIndex, 0)
        viewModel.moveActionSelection(delta: 20)
        XCTAssertEqual(viewModel.selectedActionIndex, 12)

        viewModel.toggleActionsMenu()
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        viewModel.toggleActionsMenu()
        XCTAssertEqual(viewModel.selectedActionIndex, 0)

        let pinIndex = try XCTUnwrap(viewModel.availableActions.firstIndex(where: { $0.kind == .togglePin }))
        for _ in 0..<pinIndex {
            viewModel.moveActionSelection(delta: 1)
        }
        let executedPin = await viewModel.performSelectedMenuAction()
        XCTAssertTrue(executedPin)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertTrue(try XCTUnwrap(harness.store.items.first(where: { $0.id == item.id })).isPinned)

        viewModel.toggleActionsMenu()
        let clearIndex = try XCTUnwrap(viewModel.availableActions.firstIndex(where: { $0.kind == .clearHistory }))
        for _ in 0..<clearIndex {
            viewModel.moveActionSelection(delta: 1)
        }
        let executedClear = await viewModel.performSelectedMenuAction()
        XCTAssertTrue(executedClear)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertTrue(viewModel.isClearConfirmationPresented)
        viewModel.cancelClearHistory()

        viewModel.toggleActionsMenu()
        let deleteIndex = try XCTUnwrap(viewModel.availableActions.firstIndex(where: { $0.kind == .delete }))
        for _ in 0..<deleteIndex {
            viewModel.moveActionSelection(delta: 1)
        }
        let executedDelete = await viewModel.performSelectedMenuAction()
        XCTAssertTrue(executedDelete)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertEqual(harness.store.itemCount, 0)
        XCTAssertTrue(viewModel.sections.isEmpty)
    }

    // MARK: - Empty and no-match states

    @MainActor
    func testEmptyHistoryAndNoMatchesStates() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )

        XCTAssertTrue(viewModel.sections.isEmpty)
        XCTAssertTrue(viewModel.flatItems.isEmpty)
        XCTAssertNil(viewModel.selectedItem)
        XCTAssertNil(viewModel.selectedItemID)
        XCTAssertEqual(viewModel.totalItemCount, 0)
        XCTAssertTrue(viewModel.availableActions.isEmpty)
        XCTAssertEqual(
            viewModel.primaryActionTitle,
            String(format: appLocalized("history.action.pasteTo", fallback: "Paste to %@"), "TextEdit")
        )

        viewModel.moveSelection(delta: 1)
        XCTAssertNil(viewModel.selectedItemID)
        viewModel.toggleActionsMenu()
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        viewModel.moveActionSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedActionIndex, 0)
        let emptyPrimary = await viewModel.performPrimaryAction()
        XCTAssertNil(emptyPrimary)
        let emptyPlain = await viewModel.performPasteWithoutFormatting()
        XCTAssertNil(emptyPlain)
        let emptyCopy = await viewModel.performCopy()
        XCTAssertNil(emptyCopy)
        XCTAssertFalse(viewModel.performTogglePin())
        let emptyMenuAction = await viewModel.performSelectedMenuAction()
        XCTAssertFalse(emptyMenuAction)
        viewModel.performDeleteSelected()
        viewModel.performOpenOrReveal()
        XCTAssertEqual(viewModel.confirmClearHistory(), 0)
        XCTAssertEqual(harness.writer.payloads.count, 0)

        _ = try recordText("Only entry", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.count, 1)

        viewModel.searchQuery = "no-such-result"
        XCTAssertTrue(viewModel.sections.isEmpty)
        XCTAssertNil(viewModel.selectedItem)
        XCTAssertNil(viewModel.selectedItemID)
        XCTAssertEqual(viewModel.totalItemCount, 1)
        XCTAssertEqual(viewModel.availableActions.map(\.kind), [.deleteRecent, .clearHistory])
        let noMatchPrimary = await viewModel.performPrimaryAction()
        XCTAssertNil(noMatchPrimary)

        viewModel.toggleActionsMenu()
        XCTAssertTrue(viewModel.isActionsMenuOpen)
        XCTAssertEqual(viewModel.availableActions.map(\.kind), [.deleteRecent, .clearHistory])
        viewModel.toggleActionsMenu()
        XCTAssertFalse(viewModel.isActionsMenuOpen)

        viewModel.searchQuery = ""
        XCTAssertEqual(viewModel.flatItems.count, 1)
        XCTAssertNotNil(viewModel.selectedItemID)
    }

    // MARK: - Caches and presentation

    @MainActor
    func testThumbnailAndImageCachesLoadOnDemandAndClearOnDelete() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let item = try recordImage(width: 28, height: 22, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.cachedThumbnailCount, 0)
        XCTAssertEqual(viewModel.cachedImageCount, 0)

        let firstThumbnail = try XCTUnwrap(viewModel.thumbnailImage(for: item))
        let secondThumbnail = try XCTUnwrap(viewModel.thumbnailImage(for: item))
        XCTAssertTrue(firstThumbnail === secondThumbnail)
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)

        let firstFull = try XCTUnwrap(viewModel.fullImage(for: item))
        let secondFull = try XCTUnwrap(viewModel.fullImage(for: item))
        XCTAssertTrue(firstFull === secondFull)
        XCTAssertEqual(viewModel.cachedImageCount, 1)

        viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.cachedThumbnailCount, 0)
        XCTAssertEqual(viewModel.cachedImageCount, 0)
    }

    @MainActor
    func testPrepareForPresentationResetsTransientStateAndSelectsFirst() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel

        let newest = try recordText("Newest", source: nil, at: date(14, 0), in: harness.store)
        let older = try recordText("Older", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(older.id)
        viewModel.searchQuery = "text"
        viewModel.selectedFilter = .text
        viewModel.toggleActionsMenu()
        viewModel.requestClearHistory()
        let focusBefore = viewModel.searchFocusRequestID

        viewModel.prepareForPresentation(
            target: TargetApplication(
                processIdentifier: 99,
                bundleIdentifier: "com.apple.Notes",
                localizedName: "Notes"
            )
        )

        XCTAssertEqual(viewModel.searchQuery, "")
        XCTAssertEqual(viewModel.selectedFilter, .all)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertFalse(viewModel.isClearConfirmationPresented)
        XCTAssertEqual(viewModel.selectedActionIndex, 0)
        XCTAssertEqual(viewModel.selectedItemID, newest.id)
        XCTAssertEqual(viewModel.targetAppName, "Notes")
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)
        XCTAssertTrue(viewModel.isAccessibilityGranted)
    }

    @MainActor
    func testLastCopiedFormattingUsesRelativeDayNames() {
        let calendar = fixedCalendar()
        let now = dayDate(day: 19, hour: 15)
        let todayText = HistoryFormatting.lastCopiedText(
            for: dayDate(day: 19, hour: 12, minute: 28, second: 54),
            now: now,
            calendar: calendar
        )
        XCTAssertTrue(todayText.hasPrefix(appLocalized("history.section.today", fallback: "Today")))
        let yesterdayText = HistoryFormatting.lastCopiedText(
            for: dayDate(day: 18, hour: 9),
            now: now,
            calendar: calendar
        )
        XCTAssertTrue(yesterdayText.hasPrefix(appLocalized("history.section.yesterday", fallback: "Yesterday")))
        XCTAssertEqual(HistoryFormatting.typeTitle(.link), appLocalized("type.link", fallback: "Link"))
    }

    // MARK: - HTML-only entries, cache bounds, previews and panel shortcuts

    @MainActor
    func testHTMLOnlyEntryOmitsAndRejectsPasteWithoutFormatting() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )
        let html = Data("<p>Only HTML</p>".utf8)
        let item = try record(PasteboardSnapshot(htmlData: html), at: date(14, 0), in: harness.store)
        XCTAssertEqual(item.type, .text)
        XCTAssertNil(item.plainText)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .pasteWithoutFormatting }))
        let outcome = await viewModel.performPasteWithoutFormatting()
        XCTAssertNil(outcome)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(harness.poster.postCount, 0)
    }

    @MainActor
    func testUnpinningExpiredItemUsesConfigProviderAndDeletesBlobs() throws {
        let directory = try makeDirectory()
        var sevenDayConfig = BuferConfig.default
        sevenDayConfig.historyLimit = .items100
        sevenDayConfig.retentionPeriod = .sevenDays
        let harness = try makeHarness(
            directory: directory,
            configProvider: { sevenDayConfig }
        )
        let viewModel = harness.viewModel
        let oldDate = dayDate(day: 10, hour: 12)
        let image = try record(
            PasteboardSnapshot(
                imageData: makeTestPNG(width: 24, height: 24),
                imageIsPNG: true,
                pasteboardTypes: ["public.png"]
            ),
            at: oldDate,
            in: harness.store
        )
        _ = try harness.store.togglePin(id: image.id, now: oldDate)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        XCTAssertTrue(viewModel.performTogglePin())

        XCTAssertTrue(harness.store.items.isEmpty)
        XCTAssertNotNil(image.image?.blobFilename)
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
    }

    @MainActor
    func testReloadPrunesStaleThumbnailAndFullImageCacheEntries() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let first = try recordImage(width: 20, height: 20, source: nil, at: date(14, 0), in: harness.store)
        let second = try recordImage(width: 24, height: 24, source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()

        XCTAssertNotNil(viewModel.thumbnailImage(for: first))
        XCTAssertNotNil(viewModel.thumbnailImage(for: second))
        XCTAssertNotNil(viewModel.fullImage(for: first))
        XCTAssertNotNil(viewModel.fullImage(for: second))
        XCTAssertEqual(viewModel.cachedThumbnailCount, 2)
        XCTAssertEqual(viewModel.cachedImageCount, 2)

        _ = try harness.store.delete(id: second.id)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)
        XCTAssertEqual(viewModel.cachedImageCount, 1)

        viewModel.releaseFullImageCache()
        XCTAssertEqual(viewModel.cachedImageCount, 0)
        XCTAssertNotNil(viewModel.fullImage(for: first))
        XCTAssertEqual(viewModel.cachedImageCount, 1)
    }

    @MainActor
    func testPreviewDisplayTextCapsLongTextAndKeepsShortText() {
        let short = "short"
        let shortResult = EntryPreviewView.previewDisplayText(for: short)
        XCTAssertEqual(shortResult.text, short)
        XCTAssertFalse(shortResult.isTruncated)

        let long = String(repeating: "x", count: EntryPreviewView.maxPreviewCharacters + 100)
        let longResult = EntryPreviewView.previewDisplayText(for: long)
        XCTAssertEqual(longResult.text.count, EntryPreviewView.maxPreviewCharacters)
        XCTAssertTrue(longResult.isTruncated)

        let exact = String(repeating: "y", count: EntryPreviewView.maxPreviewCharacters)
        let exactResult = EntryPreviewView.previewDisplayText(for: exact)
        XCTAssertEqual(exactResult.text.count, EntryPreviewView.maxPreviewCharacters)
        XCTAssertFalse(exactResult.isTruncated)
    }

    @MainActor
    func testRTFOnlyItemUsesLocalizedFormattedTextTitle() {
        let localizedTitle = appLocalized("entry.richText.title", fallback: "Formatted text")
        XCTAssertEqual(
            EntryPreviewView.displayText(
                for: makeItem(type: .text, title: "Rich Text", plainText: nil)
            ),
            localizedTitle
        )
        XCTAssertEqual(
            EntryPreviewView.displayText(
                for: makeItem(type: .text, title: "", plainText: nil)
            ),
            localizedTitle
        )
    }

    @MainActor
    func testActionShortcutsExecuteWhileActionsMenuIsOpenAndCloseIt() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.date(15, 0) },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let item = try recordText("Action target", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        viewModel.toggleActionsMenu()
        XCTAssertTrue(viewModel.isActionsMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 35, modifiers: [.command, .shift]))
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        let pinned = try XCTUnwrap(harness.store.items.first(where: { $0.id == item.id }))
        XCTAssertTrue(pinned.isPinned)

        viewModel.toggleActionsMenu()
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 7, modifiers: .control))
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertNil(harness.store.items.first(where: { $0.id == item.id }))

        let link = try recordLink("https://example.com/menu", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(link.id)
        viewModel.toggleActionsMenu()
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 31, modifiers: .command))
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertEqual(
            harness.urlOpener.openedURLs,
            [try XCTUnwrap(URL(string: "https://example.com/menu"))]
        )
    }

    @MainActor
    func testPanelAppliesStretchableCornerMaskForRoundedWindowShadow() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.date(15, 0) },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }

        let radius = ClipboardPanelController.cornerRadius
        XCTAssertEqual(controller.effectCornerRadius, radius)
        XCTAssertEqual(controller.effectCornerCurve, .circular)
        XCTAssertTrue(controller.effectMasksToBounds)

        let mask = try XCTUnwrap(controller.effectMaskImage)
        XCTAssertEqual(mask.resizingMode, .stretch)
        XCTAssertEqual(mask.capInsets.top, radius)
        XCTAssertEqual(mask.capInsets.left, radius)
        XCTAssertEqual(mask.capInsets.bottom, radius)
        XCTAssertEqual(mask.capInsets.right, radius)

        let tiff = try XCTUnwrap(mask.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let outerCornerAlpha = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.alphaComponent)
        let centerAlpha = try XCTUnwrap(
            bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent
        )
        XCTAssertEqual(outerCornerAlpha, 0, accuracy: 0.01)
        XCTAssertEqual(centerAlpha, 1, accuracy: 0.01)
    }

    @MainActor
    func testPanelResolvedFrameRestoresClampsMultiDisplayAndFallsBackWhenDisconnected() {
        let size = ClipboardPanelController.panelSize
        let primary = NSRect(x: 0, y: 0, width: 1512, height: 944)
        let secondary = NSRect(x: 1512, y: 0, width: 1920, height: 1055)

        let centered = ClipboardPanelController.resolvedFrame(
            savedOrigin: nil,
            panelSize: size,
            availableVisibleFrames: [primary],
            preferredVisibleFrame: primary
        )
        XCTAssertEqual(centered.origin.x, ((primary.midX - size.width / 2)).rounded())
        XCTAssertEqual(centered.size, size)

        let saved = PanelOrigin(x: 120, y: 210)
        let restored = ClipboardPanelController.resolvedFrame(
            savedOrigin: saved,
            panelSize: size,
            availableVisibleFrames: [primary],
            preferredVisibleFrame: primary
        )
        XCTAssertEqual(restored.origin, NSPoint(x: 120, y: 210))

        let clamped = ClipboardPanelController.resolvedFrame(
            savedOrigin: PanelOrigin(x: 1200, y: 700),
            panelSize: size,
            availableVisibleFrames: [primary],
            preferredVisibleFrame: primary
        )
        XCTAssertEqual(clamped.origin.x, primary.maxX - size.width - 12)
        XCTAssertEqual(clamped.origin.y, primary.maxY - size.height - 12)

        let onSecondary = ClipboardPanelController.resolvedFrame(
            savedOrigin: PanelOrigin(x: 1800, y: 260),
            panelSize: size,
            availableVisibleFrames: [primary, secondary],
            preferredVisibleFrame: primary
        )
        XCTAssertEqual(onSecondary.origin, NSPoint(x: 1800, y: 260))

        let fallback = ClipboardPanelController.resolvedFrame(
            savedOrigin: PanelOrigin(x: 1800, y: 260),
            panelSize: size,
            availableVisibleFrames: [primary],
            preferredVisibleFrame: primary
        )
        XCTAssertEqual(fallback, centered)
    }

    @MainActor
    func testPanelRecordsMovedOriginAndFlushesOnHide() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        var persistedOrigins: [PanelOrigin?] = []
        let controller = ClipboardPanelController(
            store: harness.store,
            initialPanelOrigin: PanelOrigin(x: 100, y: 150),
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar(),
            onPanelOriginChanged: { origin in
                persistedOrigins.append(origin)
            }
        )

        XCTAssertEqual(controller.savedPanelOrigin, PanelOrigin(x: 100, y: 150))

        controller.recordMovedOrigin(NSPoint(x: 245.4, y: 310.6))
        XCTAssertEqual(controller.savedPanelOrigin, PanelOrigin(x: 245, y: 311))
        XCTAssertTrue(persistedOrigins.isEmpty)

        controller.hide(restoreFocus: false)
        XCTAssertEqual(persistedOrigins, [PanelOrigin(x: 245, y: 311)])

        controller.hide(restoreFocus: false)
        XCTAssertEqual(persistedOrigins, [PanelOrigin(x: 245, y: 311)])
    }

    // MARK: - Actions, overlays, shortcuts & link metadata

    @MainActor
    func testFilterMenuEmailComposeAndPanelShortcuts() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        var settingsOpens = 0
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }
        let viewModel = controller.viewModel
        viewModel.onOpenSettings = { settingsOpens += 1 }

        let email = try recordText("alex@example.com", source: nil, at: date(14, 0), in: harness.store)
        let text = try recordText("Plain note", source: nil, at: date(13, 0), in: harness.store)
        _ = text
        viewModel.reloadItems()
        XCTAssertEqual(email.type, .email)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: .command))
        XCTAssertTrue(viewModel.isFilterMenuOpen)
        let emailFilterIndex = try XCTUnwrap(ClipboardFilterType.allCases.firstIndex(of: .email))
        for _ in 0..<emailFilterIndex {
            XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        }
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertFalse(viewModel.isFilterMenuOpen)
        XCTAssertEqual(viewModel.selectedFilter, .email)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [email.id])
        XCTAssertTrue(viewModel.availableActions.contains(where: { $0.kind == .composeEmail }))

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_O), modifiers: .command))
        XCTAssertEqual(harness.urlOpener.openedURLs, [try XCTUnwrap(URL(string: "mailto:alex@example.com"))])

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command))
        XCTAssertTrue(viewModel.isQuickLookPresented)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(viewModel.isQuickLookPresented)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.control, .shift]))
        XCTAssertTrue(viewModel.isClearConfirmationPresented)
        XCTAssertTrue(viewModel.suppressesAutoDismiss)
        viewModel.cancelClearHistory()

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Comma), modifiers: .command))
        XCTAssertEqual(settingsOpens, 1)
    }

    @MainActor
    func testRenameEditContentSaveImagePastePNGColorFormatsAndOCRQR() async throws {
        let directory = try makeDirectory()
        let imageSaver = FakeImageSaver(succeeds: true)
        let extractor = FakeImageTextExtractor(ocrResult: "Hello OCR", qrResult: "https://qr.example.com")
        let harness = try makeHarness(
            directory: directory,
            trustInitially: true,
            imageSaver: imageSaver,
            imageTextExtractor: extractor
        )
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 42, localizedName: "Notes"))

        let text = try recordText("Initial body", source: nil, at: date(14, 0), in: harness.store)
        let color = try recordColor("#336699", source: nil, at: date(13, 0), in: harness.store)
        let image = try recordImage(width: 40, height: 30, source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(text.id)
        viewModel.beginRename()
        XCTAssertTrue(viewModel.isRenameOverlayPresented)
        XCTAssertTrue(viewModel.suppressesAutoDismiss)
        viewModel.renameDraft = "Deploy Checklist"
        XCTAssertTrue(viewModel.confirmRename())
        XCTAssertFalse(viewModel.isRenameOverlayPresented)
        XCTAssertEqual(viewModel.selectedItem?.customTitle, "Deploy Checklist")
        viewModel.searchQuery = "Checklist"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [text.id])
        viewModel.searchQuery = ""

        viewModel.selectItem(text.id)
        viewModel.beginEditContent()
        XCTAssertTrue(viewModel.isEditOverlayPresented)
        viewModel.editDraft = "Updated body text"
        XCTAssertTrue(viewModel.confirmEditContent())
        XCTAssertEqual(viewModel.selectedItem?.plainText, "Updated body text")
        XCTAssertEqual(viewModel.selectedItem?.customTitle, "Deploy Checklist")

        viewModel.selectItem(color.id)
        let colorKinds = viewModel.availableActions.map(\.kind)
        XCTAssertTrue(colorKinds.contains(.copyColorHEX))
        XCTAssertTrue(colorKinds.contains(.copyColorRGB))
        XCTAssertTrue(colorKinds.contains(.copyColorHSL))
        XCTAssertTrue(colorKinds.contains(.copyColorOKLCH))
        _ = await viewModel.performCopyColorFormat(.hex)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "#336699")
        _ = await viewModel.performCopyColorFormat(.rgb)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "rgb(51, 102, 153)")
        _ = await viewModel.performCopyColorFormat(.hsl)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, color.color?.hslString)
        let closeCountBeforeInline = harness.closePanel.count
        _ = await viewModel.performCopyColorFormat(.oklch, closePanelOnSuccess: false)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, color.color?.oklchString)
        XCTAssertEqual(harness.closePanel.count, closeCountBeforeInline)
        XCTAssertNotNil(viewModel.statusBannerMessage)

        viewModel.selectItem(image.id)
        let imageKinds = viewModel.availableActions.map(\.kind)
        XCTAssertTrue(imageKinds.contains(.pasteAsPNG))
        XCTAssertTrue(imageKinds.contains(.saveImage))
        XCTAssertTrue(imageKinds.contains(.copyTextFromImage))
        XCTAssertTrue(imageKinds.contains(.copyTextFromQRCode))
        XCTAssertFalse(imageKinds.contains(.editContent))

        let pngOutcome = await viewModel.performPasteAsPNG()
        XCTAssertEqual(pngOutcome, .pasted)
        XCTAssertNotNil(harness.writer.payloads.last?.imagePNGData)

        XCTAssertTrue(viewModel.performSaveImage())
        XCTAssertEqual(imageSaver.savedNames, ["Bufer-40x30"])
        XCTAssertNotNil(viewModel.statusBannerMessage)

        let ocrText = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(ocrText, "Hello OCR")
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Hello OCR")
        XCTAssertEqual(viewModel.flatItems.first?.plainText, "Hello OCR")
        XCTAssertEqual(viewModel.selectedItem?.plainText, "Hello OCR")

        viewModel.selectItem(image.id)
        let qrText = await viewModel.performCopyTextFromQRCode()
        XCTAssertEqual(qrText, "https://qr.example.com")
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "https://qr.example.com")
        XCTAssertEqual(viewModel.selectedItem?.urlString, "https://qr.example.com")
        XCTAssertTrue(viewModel.flatItems.contains(where: { $0.urlString == "https://qr.example.com" }))

        viewModel.selectItem(image.id)
        let countBeforeEmpty = harness.writer.payloads.count
        extractor.ocrResult = nil
        extractor.qrResult = nil
        let missingOCR = await viewModel.performCopyTextFromImage()
        XCTAssertNil(missingOCR)
        XCTAssertEqual(harness.writer.payloads.count, countBeforeEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, appLocalized("status.ocr.noText", fallback: "No text found in image"))
        let missingQR = await viewModel.performCopyTextFromQRCode()
        XCTAssertNil(missingQR)
        XCTAssertEqual(viewModel.statusBannerMessage, appLocalized("status.qr.none", fallback: "No QR code found in image"))
    }

    @MainActor
    func testSingleLineSanitizationEnableAutoPasteAndFileTextPreview() async throws {
        let directory = try makeDirectory()
        var currentConfig = BuferConfig.default
        let extractor = FakeImageTextExtractor(ocrResult: "Paused OCR")
        let harness = try makeHarness(
            directory: directory,
            trustInitially: false,
            configProvider: { currentConfig },
            imageTextExtractor: extractor
        )
        let viewModel = harness.viewModel

        viewModel.searchQuery = "Line one\nLine two\r\n\nLine three"
        XCTAssertEqual(viewModel.searchQuery, "Line one Line two Line three")
        viewModel.actionSearchQuery = "Copy\nText"
        XCTAssertEqual(viewModel.actionSearchQuery, "Copy Text")
        viewModel.renameDraft = "Title\nSubtitle"
        XCTAssertEqual(viewModel.renameDraft, "Title Subtitle")
        viewModel.searchQuery = ""
        viewModel.actionSearchQuery = ""

        let mdFile = try recordFile(named: "notes.md", in: directory, at: date(14, 0), store: harness.store)
        let binURL = directory.appendingPathComponent("binary.dat")
        try Data([0x00, 0xFF, 0x10]).write(to: binURL)
        let binFile = try record(
            PasteboardSnapshot(fileURLs: [binURL], pasteboardTypes: ["public.file-url"]),
            at: date(13, 55),
            in: harness.store
        )
        let image = try recordImage(width: 24, height: 24, source: nil, at: date(13, 50), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(mdFile.id)

        XCTAssertEqual(viewModel.fileTextPreview(for: mdFile), "sample file contents")
        XCTAssertNil(viewModel.fileTextPreview(for: binFile))
        XCTAssertTrue(viewModel.availableActions.contains(where: { $0.kind == .enableAutoPaste }))

        await viewModel.performAction(.enableAutoPaste)
        XCTAssertEqual(harness.trust.promptCount, 1)
        XCTAssertEqual(harness.urlOpener.openedURLs, [AccessibilitySettingsLink.url])

        harness.trust.trusted = true
        viewModel.refreshAccessibility()
        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .enableAutoPaste }))

        currentConfig.isTrackingPaused = true
        let countBeforePausedOCR = harness.store.itemCount
        viewModel.selectItem(image.id)
        let extractedWhilePaused = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(extractedWhilePaused, "Paused OCR")
        XCTAssertEqual(harness.store.itemCount, countBeforePausedOCR)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Paused OCR")
    }

    @MainActor
    func testLinkMetadataPrefetchRespectsSettingAndCachesBlobs() async throws {
        let directory = try makeDirectory()
        var currentConfig = BuferConfig.default
        currentConfig.fetchLinkPreviews = false
        let fetcher = FakeLinkMetadataFetcher(
            result: LinkMetadataResult(
                pageTitle: "Example Title",
                previewImageData: makeTestPNG(width: 48, height: 28),
                faviconData: makeTestPNG(width: 16, height: 16)
            )
        )
        let harness = try makeHarness(
            directory: directory,
            configProvider: { currentConfig },
            linkMetadataFetcher: fetcher
        )
        let viewModel = harness.viewModel

        let link = try recordLink("https://example.com/article", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertTrue(fetcher.requestedURLs.isEmpty)
        XCTAssertNil(viewModel.selectedItem?.linkMetadata)

        currentConfig.fetchLinkPreviews = true
        viewModel.handleFetchLinkPreviewsSettingChanged(true)
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(fetcher.requestedURLs, ["https://example.com/article"])
        let updated = try XCTUnwrap(viewModel.selectedItem)
        XCTAssertEqual(updated.id, link.id)
        XCTAssertEqual(updated.linkMetadata?.pageTitle, "Example Title")
        XCTAssertEqual(updated.linkMetadata?.metadataVersion, LinkPreviewMetadata.currentVersion)
        XCTAssertFalse(updated.linkMetadata?.needsRefresh ?? true)
        XCTAssertNotNil(viewModel.linkPreviewImage(for: updated))
        XCTAssertNotNil(viewModel.linkFavicon(for: updated))

        let legacyJSON = Data(#"{"pageTitle":"Old","fetchedAt":0}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(LinkPreviewMetadata.self, from: legacyJSON)
        XCTAssertNil(decodedLegacy.metadataVersion)
        XCTAssertTrue(decodedLegacy.needsRefresh)
    }

    @MainActor
    func testActionsMenuSearchPasteKeepOpenSharePreviewAndDeleteRecent() async throws {
        let directory = try makeDirectory()
        let annotator = FakeImageAnnotator()
        let sharer = FakeItemSharer()
        let reopenRecorder = ClosePanelRecorder()
        let harness = try makeHarness(
            directory: directory,
            trustInitially: true,
            reopenPanel: reopenRecorder,
            imageAnnotator: annotator,
            itemSharer: sharer
        )
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 77, localizedName: "Notes"))

        let older = try recordText("Older item", source: nil, at: defaultNow.addingTimeInterval(-2 * 3600), in: harness.store)
        let recent = try recordText("Recent item", source: nil, at: defaultNow.addingTimeInterval(-3 * 60), in: harness.store)
        let image = try recordImage(width: 64, height: 48, source: nil, at: defaultNow.addingTimeInterval(-2 * 60), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.selectedItemID, image.id)

        XCTAssertEqual(
            viewModel.actionsMenuHeaderTitle,
            String(format: appLocalized("entry.imageTitle", fallback: "Image (%d×%d)"), 64, 48)
        )
        let ocrAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .copyTextFromImage }))
        XCTAssertEqual(ocrAction.shortcutKeys, ["⌥", "⌘", "C"])
        let qrAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .copyTextFromQRCode }))
        XCTAssertEqual(qrAction.shortcutKeys, ["⌥", "⇧", "⌘", "C"])
        let previewAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .annotateInPreview }))
        XCTAssertEqual(previewAction.shortcutKeys, ["⇧", "⌘", "A"])

        viewModel.toggleActionsMenu()
        viewModel.actionSearchQuery = previewAction.title
        XCTAssertEqual(viewModel.filteredActions.map(\.kind), [.annotateInPreview])
        let ranPreview = await viewModel.performSelectedMenuAction()
        XCTAssertTrue(ranPreview)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertEqual(viewModel.actionSearchQuery, "")
        XCTAssertEqual(annotator.openedNames, ["Bufer-64x48"])

        XCTAssertTrue(viewModel.performShare())
        XCTAssertEqual(sharer.sharedBatches.count, 1)
        XCTAssertTrue(sharer.sharedBatches.first?.first is NSImage)

        viewModel.selectItem(recent.id)
        XCTAssertTrue(viewModel.performShare())
        XCTAssertEqual(sharer.sharedBatches.last?.first as? String, "Recent item")

        let keepOutcome = await viewModel.performPasteAndKeepOpen()
        XCTAssertEqual(keepOutcome, .pasted)
        XCTAssertEqual(harness.poster.postCount, 1)
        XCTAssertEqual(reopenRecorder.count, 1)

        XCTAssertEqual(viewModel.countRecentEntries(in: .fiveMinutes), 2)
        viewModel.requestDeleteRecent()
        XCTAssertTrue(viewModel.isDeleteRecentPresented)
        XCTAssertTrue(viewModel.suppressesAutoDismiss)
        let removedRecent = viewModel.confirmSelectedDeleteRecent()
        XCTAssertEqual(removedRecent, 2)
        XCTAssertFalse(viewModel.isDeleteRecentPresented)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [older.id])
    }

    @MainActor
    func testFilePreviewsHandleFIFOsAndMultibyteUTF8Over8KBWithoutBlocking() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let fifoTextURL = directory.appendingPathComponent("stream.log")
        XCTAssertEqual(mkfifo(fifoTextURL.path, 0o600), 0)
        let fifoImageURL = directory.appendingPathComponent("image.png")
        XCTAssertEqual(mkfifo(fifoImageURL.path, 0o600), 0)

        let cyrillicURL = directory.appendingPathComponent("notes.txt")
        // 1 ASCII byte + 5000 2-byte Cyrillic chars ("Ж") -> byte 8192 lands in the middle of a 2-byte UTF-8 sequence
        let cyrillicText = "A" + String(repeating: "Ж", count: 5_000)
        try Data(cyrillicText.utf8).write(to: cyrillicURL)

        let nulURL = directory.appendingPathComponent("binary.txt")
        try Data([0x41, 0x00, 0x42]).write(to: nulURL)

        let makefileURL = directory.appendingPathComponent("Makefile")
        try Data("all:\n\techo hi\n".utf8).write(to: makefileURL)

        let pngURL = directory.appendingPathComponent("valid.png")
        try makeTestPNG(width: 20, height: 12).write(to: pngURL)

        let fifoTextItem = try XCTUnwrap(try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [fifoTextURL]), config: .default, now: date(10, 0)))
        let fifoImgItem = try XCTUnwrap(try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [fifoImageURL]), config: .default, now: date(10, 1)))
        let cyrillicItem = try XCTUnwrap(try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [cyrillicURL]), config: .default, now: date(10, 2)))
        let nulItem = try XCTUnwrap(try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [nulURL]), config: .default, now: date(10, 3)))
        let makefileItem = try XCTUnwrap(try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [makefileURL]), config: .default, now: date(10, 4)))
        let pngItem = try XCTUnwrap(try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [pngURL]), config: .default, now: date(10, 5)))

        XCTAssertNil(viewModel.fileTextPreview(for: fifoTextItem))
        XCTAssertNil(viewModel.filePreviewImage(for: fifoImgItem))
        let preview = try XCTUnwrap(viewModel.fileTextPreview(for: cyrillicItem))
        XCTAssertTrue(preview.hasPrefix("AЖЖЖ"))
        XCTAssertNil(viewModel.fileTextPreview(for: nulItem))
        XCTAssertEqual(viewModel.fileTextPreview(for: makefileItem), "all:\n\techo hi\n")
        XCTAssertNotNil(viewModel.filePreviewImage(for: pngItem))
    }

    @MainActor
    func testOverlayMutualExclusionPinnedRenameEditAndOKLCHSearch() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let first = try recordText("First entry", source: nil, at: date(10, 0), in: harness.store)
        let second = try recordText("Second entry", source: nil, at: date(10, 1), in: harness.store)
        let color = try XCTUnwrap(
            try harness.store.record(snapshot: PasteboardSnapshot(plainText: "#FF5733"), config: .default, now: date(10, 2))
        )
        viewModel.reloadItems()

        // OKLCH search matches color item
        let oklch = try XCTUnwrap(color.color?.oklchString)
        viewModel.searchQuery = oklch
        XCTAssertEqual(viewModel.flatItems.map(\.id), [color.id])
        viewModel.searchQuery = ""

        // Overlay mutual exclusion clears actionSearchQuery when transitioning
        viewModel.selectItem(first.id)
        viewModel.toggleActionsMenu()
        viewModel.actionSearchQuery = "pin"
        viewModel.toggleFilterMenu()
        XCTAssertEqual(viewModel.activeOverlay, .filterMenu)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertEqual(viewModel.actionSearchQuery, "")

        // Rename stays pinned to original item even if selectedItem changes before confirm
        viewModel.selectItem(first.id)
        viewModel.beginRename()
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        viewModel.renameDraft = "Pinned Name"
        viewModel.selectItem(second.id)
        XCTAssertTrue(viewModel.confirmRename())
        XCTAssertEqual(harness.store.items.first(where: { $0.id == first.id })?.customTitle, "Pinned Name")
        XCTAssertNil(harness.store.items.first(where: { $0.id == second.id })?.customTitle)

        // Edit content stays pinned to original item even if selectedItem changes before confirm
        viewModel.selectItem(first.id)
        viewModel.beginEditContent()
        viewModel.editDraft = "Edited First"
        viewModel.selectItem(second.id)
        XCTAssertTrue(viewModel.confirmEditContent())
        XCTAssertEqual(harness.store.items.first(where: { $0.id == first.id })?.plainText, "Edited First")
        XCTAssertEqual(harness.store.items.first(where: { $0.id == second.id })?.plainText, "Second entry")
    }

    @MainActor
    func testEditedLinkCancelsStaleInFlightMetadataFetchAndFetchesNewURL() async throws {
        let directory = try makeDirectory()
        let gatedFetcher = GatedLinkMetadataFetcher()
        let harness = try makeHarness(
            directory: directory,
            linkMetadataFetcher: gatedFetcher
        )
        let viewModel = harness.viewModel

        let link = try recordLink("https://example.com/old", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        await gatedFetcher.waitForStart(url: "https://example.com/old")

        viewModel.selectItem(link.id)
        viewModel.beginEditContent()
        viewModel.editDraft = "https://example.com/new"
        XCTAssertTrue(viewModel.confirmEditContent())

        gatedFetcher.complete(url: "https://example.com/old", title: "Stale Old Title")
        await gatedFetcher.waitForStart(url: "https://example.com/new")
        gatedFetcher.complete(url: "https://example.com/new", title: "Fresh New Title")
        await viewModel.flushPendingLinkMetadataFetches()

        let updated = try XCTUnwrap(harness.store.items.first(where: { $0.id == link.id }))
        XCTAssertEqual(updated.urlString, "https://example.com/new")
        XCTAssertEqual(updated.linkMetadata?.pageTitle, "Fresh New Title")
    }

    @MainActor
    func testCancelledOCRTaskDoesNotOverwriteClipboardOrRecordDerivedText() async throws {
        let directory = try makeDirectory()
        let gatedOCR = GatedImageTextExtractor()
        let harness = try makeHarness(
            directory: directory,
            imageTextExtractor: gatedOCR
        )
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let task = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await gatedOCR.waitForStart()
        viewModel.cancelPendingImageExtraction()
        gatedOCR.complete(with: "Late OCR Result")
        let result = await task.value

        XCTAssertNil(result)
        XCTAssertEqual(harness.store.itemCount, 1)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
    }

    @MainActor
    func testPanelControllerFocusGuardEscPrecedenceAndRepeatSuppression() throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let first = try recordText("Alpha", source: nil, at: date(10, 0), in: store)
        let second = try recordText("Beta", source: nil, at: date(10, 1), in: store)
        _ = (first, second)
        let controller = ClipboardPanelController(store: store, linkMetadataFetcher: nil)
        let vm = controller.viewModel
        vm.reloadItems()

        // windowDidBecomeKey does not steal focus when overlay is active
        let focusBefore = vm.searchFocusRequestID
        vm.beginRename()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(vm.searchFocusRequestID, focusBefore)
        vm.cancelRename()

        // Esc clears searchQuery before hiding
        vm.searchQuery = "Al"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 53, modifiers: []))
        XCTAssertEqual(vm.searchQuery, "")

        // Esc clears actionSearchQuery before closing ActionsMenu
        vm.toggleActionsMenu()
        vm.actionSearchQuery = "pin"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 53, modifiers: []))
        XCTAssertTrue(vm.isActionsMenuOpen)
        XCTAssertEqual(vm.actionSearchQuery, "")
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 53, modifiers: []))
        XCTAssertFalse(vm.isActionsMenuOpen)

        // Repeated delete key does not fire action
        let countBefore = store.itemCount
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 7, modifiers: .control, isRepeat: true))
        XCTAssertEqual(store.itemCount, countBefore)

        // suppressesAutoDismiss prevents resign-key from dismissing Rename overlay
        vm.beginRename()
        XCTAssertTrue(vm.suppressesAutoDismiss)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(vm.isRenameOverlayPresented)
        vm.cancelRename()
    }

    @MainActor
    func testSingleLineSearchFieldBailsDuringIMEMarkedTextAndSelectsAllOnFocus() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 320, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        window.contentView = field
        window.orderFront(nil)
        defer { window.close() }

        var boundText = ""
        let coordinator = SingleLineSearchField.Coordinator(
            text: Binding(get: { boundText }, set: { boundText = $0 })
        )
        field.delegate = coordinator

        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setMarkedText(
            "ni\nhao",
            selectedRange: NSRange(location: 6, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(editor.hasMarkedText())

        coordinator.controlTextDidChange(
            Notification(name: NSControl.textDidChangeNotification, object: field)
        )
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(field.stringValue, "ni\nhao")
        XCTAssertEqual(boundText, "")

        editor.unmarkText()
        XCTAssertFalse(editor.hasMarkedText())
        coordinator.controlTextDidChange(
            Notification(name: NSControl.textDidChangeNotification, object: field)
        )
        XCTAssertEqual(field.stringValue, "ni hao")
        XCTAssertEqual(boundText, "ni hao")

        // Rename focus helper selects existing draft text on open
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        SingleLineSearchField.applyFocus(to: field, in: window, selectAll: true)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 6))
    }

    @MainActor
    func testCommandDigitSupportsAZERTYKeypadAndSuppressesRepeat() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }

        let first = try recordText("Item One", source: nil, at: date(14, 2), in: harness.store)
        let second = try recordText("Item Two", source: nil, at: date(14, 1), in: harness.store)
        let third = try recordText("Item Three", source: nil, at: date(14, 0), in: harness.store)
        controller.viewModel.reloadItems()
        XCTAssertEqual(controller.viewModel.flatItems.map(\.id), [first.id, second.id, third.id])

        // AZERTY top-row unshifted characters: "&" with kVK_ANSI_1, "é" with kVK_ANSI_2
        XCTAssertEqual(
            ClipboardPanelController.commandDigit(keyCode: UInt16(kVK_ANSI_1), charactersIgnoringModifiers: "&"),
            1
        )
        XCTAssertEqual(
            ClipboardPanelController.commandDigit(keyCode: UInt16(kVK_ANSI_2), charactersIgnoringModifiers: "é"),
            2
        )
        XCTAssertEqual(
            ClipboardPanelController.commandDigit(keyCode: UInt16(kVK_ANSI_Keypad3), charactersIgnoringModifiers: nil),
            3
        )
        XCTAssertEqual(
            ClipboardPanelController.commandDigit(keyCode: UInt16(kVK_ANSI_Keypad9), charactersIgnoringModifiers: ""),
            9
        )
        XCTAssertNil(
            ClipboardPanelController.commandDigit(keyCode: UInt16(kVK_ANSI_0), charactersIgnoringModifiers: "à")
        )

        // Key repeat is consumed without triggering
        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_2),
                modifiers: .command,
                charactersIgnoringModifiers: "é",
                isRepeat: true
            )
        )
        await Task.yield()
        XCTAssertTrue(harness.writer.payloads.isEmpty)

        // AZERTY ⌘2 triggers second entry
        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_2),
                modifiers: .command,
                charactersIgnoringModifiers: "é"
            )
        )
        for _ in 0..<5 where harness.writer.payloads.count < 1 {
            await Task.yield()
        }
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Item Two")

        // Keypad ⌘3 triggers third entry
        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_Keypad3),
                modifiers: .command,
                charactersIgnoringModifiers: nil
            )
        )
        for _ in 0..<5 where harness.writer.payloads.count < 2 {
            await Task.yield()
        }
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Item Three")
    }

    @MainActor
    func testCommandCAllowsCopyingSelectedTextInActionsSearchAndCopiesItemWithoutSelection() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }

        _ = try recordText("History item body", source: nil, at: date(14, 0), in: harness.store)
        controller.viewModel.reloadItems()
        controller.viewModel.toggleActionsMenu()
        XCTAssertTrue(controller.viewModel.isActionsMenuOpen)

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        editor.string = "pin"
        controller.panel.contentView?.addSubview(editor)
        defer { editor.removeFromSuperview() }
        XCTAssertTrue(controller.panel.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 0, length: 3))

        // With selected text in Actions search editor, ⌘C is not consumed so AppKit copies selection
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
        XCTAssertTrue(controller.viewModel.isActionsMenuOpen)
        await Task.yield()
        XCTAssertTrue(harness.writer.payloads.isEmpty)

        // With no text selected, ⌘C copies the history item and closes Actions Menu
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
        XCTAssertFalse(controller.viewModel.isActionsMenuOpen)
        for _ in 0..<5 where harness.writer.payloads.isEmpty {
            await Task.yield()
        }
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "History item body")
    }

    @MainActor
    func testFilterMenuConsumesStrayKeysConfirmsOnSpaceAndQuickLookClosesOnSpace() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }
        let vm = controller.viewModel

        _ = try recordText("Plain text", source: nil, at: date(14, 0), in: harness.store)
        _ = try recordLink("https://example.com", source: nil, at: date(13, 0), in: harness.store)
        vm.reloadItems()

        // Filter menu consumes stray keys instead of leaking them to background search field
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: .command))
        XCTAssertTrue(vm.isFilterMenuOpen)
        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_A),
                modifiers: [],
                charactersIgnoringModifiers: "a"
            )
        )
        XCTAssertTrue(vm.isFilterMenuOpen)
        XCTAssertEqual(vm.searchQuery, "")

        // Move down with ⌃N and confirm highlighted filter with bare Space
        let linkFilterIndex = try XCTUnwrap(ClipboardFilterType.allCases.firstIndex(of: .link))
        for _ in 0..<linkFilterIndex {
            XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_N), modifiers: .control))
        }
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: [], isRepeat: true))
        XCTAssertTrue(vm.isFilterMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: []))
        XCTAssertFalse(vm.isFilterMenuOpen)
        XCTAssertEqual(vm.selectedFilter, .link)

        // Quick Look closes on bare Space (not on repeat or modified Space)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command))
        XCTAssertTrue(vm.isQuickLookPresented)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: .shift))
        XCTAssertTrue(vm.isQuickLookPresented)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: [], isRepeat: true))
        XCTAssertTrue(vm.isQuickLookPresented)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: []))
        XCTAssertFalse(vm.isQuickLookPresented)
    }

    @MainActor
    func testFourStepEscapeCascadeAndStandardMacOSNavigationShortcuts() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }
        let vm = controller.viewModel

        var items: [ClipboardItem] = []
        for index in 0..<15 {
            let item = try recordText(
                "Entry \(index)",
                source: nil,
                at: defaultNow.addingTimeInterval(TimeInterval(-index * 60)),
                in: harness.store
            )
            items.append(item)
        }
        vm.reloadItems()
        XCTAssertEqual(vm.flatItems.map(\.id), items.map(\.id))
        XCTAssertEqual(vm.selectedItemID, items[0].id)

        // ⌃N / ⌃P move down / up by 1
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_N), modifiers: .control))
        XCTAssertEqual(vm.selectedItemID, items[1].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: .control))
        XCTAssertEqual(vm.selectedItemID, items[0].id)

        // PageDown / PageUp jump ±10
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_PageDown), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, items[10].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_PageDown), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, items[14].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_PageUp), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, items[4].id)

        // ⌘↓ / ⌘↑ jump to last / first
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: .command))
        XCTAssertEqual(vm.selectedItemID, items[14].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_UpArrow), modifiers: .command))
        XCTAssertEqual(vm.selectedItemID, items[0].id)

        // 4-step Esc cascade: overlay -> search -> filter -> close panel
        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        vm.selectedFilter = .text
        vm.searchQuery = "Entry 1"
        vm.toggleQuickLook()
        XCTAssertEqual(vm.activeOverlay, .quickLook)

        // Step 1: closes overlay
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(vm.searchQuery, "Entry 1")
        XCTAssertEqual(vm.selectedFilter, .text)
        XCTAssertTrue(controller.isVisible)

        // Step 2: clears search
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertEqual(vm.searchQuery, "")
        XCTAssertEqual(vm.selectedFilter, .text)
        XCTAssertTrue(controller.isVisible)

        // Step 3: clears active type filter
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertEqual(vm.selectedFilter, .all)
        XCTAssertTrue(controller.isVisible)

        // Repeated Esc does not hide
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: [], isRepeat: true))
        XCTAssertTrue(controller.isVisible)

        // Step 4: hides panel
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(controller.isVisible)

        // ⌘W closes panel and ignores key-repeat
        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_W), modifiers: .command, isRepeat: true))
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_W), modifiers: .command))
        XCTAssertFalse(controller.isVisible)
    }

    @MainActor
    func testShiftReturnOnFileEntryWritesPOSIXPathsAndUsesLocalizedActionTitles() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }
        let vm = controller.viewModel
        vm.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Terminal"))

        let firstFile = directory.appendingPathComponent("alpha.txt")
        let secondFile = directory.appendingPathComponent("beta.txt")
        try Data("a".utf8).write(to: firstFile)
        try Data("b".utf8).write(to: secondFile)
        let item = try XCTUnwrap(
            try harness.store.record(
                snapshot: PasteboardSnapshot(fileURLs: [firstFile, secondFile], pasteboardTypes: ["public.file-url"]),
                config: .default,
                now: date(14, 0)
            )
        )
        vm.reloadItems()
        vm.selectItem(item.id)

        // Untrusted wording: "Copy Path"
        let untrustedAction = try XCTUnwrap(
            vm.availableActions.first(where: { $0.kind == .pasteWithoutFormatting })
        )
        XCTAssertEqual(untrustedAction.title, appLocalized("actions.copyPath", fallback: "Copy Path"))

        // Trusted wording: "Paste Path as Plain Text"
        harness.trust.trusted = true
        vm.refreshAccessibility()
        let trustedAction = try XCTUnwrap(
            vm.availableActions.first(where: { $0.kind == .pasteWithoutFormatting })
        )
        XCTAssertEqual(
            trustedAction.title,
            appLocalized("actions.pastePathAsPlainText", fallback: "Paste Path as Plain Text")
        )

        // ⇧↵ writes newline-joined POSIX paths as plain text with no fileURLs
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .shift))
        for _ in 0..<5 where harness.writer.payloads.isEmpty {
            await Task.yield()
        }
        let payload = try XCTUnwrap(harness.writer.payloads.last)
        XCTAssertEqual(payload.plainText, "\(firstFile.path)\n\(secondFile.path)")
        XCTAssertTrue(payload.fileURLs.isEmpty)
        XCTAssertEqual(harness.poster.postCount, 1)
    }

    @MainActor
    func testRenameAcceptsCommandReturnAndSuppressesRepeat() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        defer { controller.hide() }
        let vm = controller.viewModel

        let item = try recordText("Original body", source: nil, at: date(14, 0), in: harness.store)
        vm.reloadItems()
        vm.selectItem(item.id)
        vm.beginRename()
        vm.renameDraft = "Shortcut Title"

        // Repeat ⌘↵ is consumed without confirming
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .command, isRepeat: true))
        XCTAssertTrue(vm.isRenameOverlayPresented)

        // Non-repeat ⌘↵ confirms rename
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .command))
        XCTAssertFalse(vm.isRenameOverlayPresented)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == item.id })?.customTitle, "Shortcut Title")
    }

    @MainActor
    func testPanelControllerDeinitRemovesMonitorsObserversAndPendingOriginTask() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let center = NotificationCenter()
        var addedMonitors: [String] = []
        var removedMonitors: [String] = []
        var persistedOrigins: [PanelOrigin?] = []
        weak var weakController: ClipboardPanelController?

        autoreleasepool {
            let controller = ClipboardPanelController(
                store: harness.store,
                accessibilityChecker: harness.trust,
                urlOpener: harness.urlOpener,
                fileRevealer: harness.fileRevealer,
                pasteDispatcher: harness.dispatcher,
                now: { self.defaultNow },
                calendar: fixedCalendar(),
                onPanelOriginChanged: { origin in
                    persistedOrigins.append(origin)
                },
                notificationCenter: center,
                addLocalKeyMonitor: { _ in
                    addedMonitors.append("local-key")
                    return "local-key"
                },
                addGlobalOutsideClickMonitor: { _ in
                    addedMonitors.append("global-click")
                    return "global-click"
                },
                removeEventMonitor: { token in
                    if let name = token as? String {
                        removedMonitors.append(name)
                    }
                }
            )
            weakController = controller
            controller.show(previousApplication: nil)
            controller.recordMovedOrigin(NSPoint(x: 240, y: 300))
            XCTAssertEqual(Set(addedMonitors), ["local-key", "global-click"])
            XCTAssertTrue(removedMonitors.isEmpty)
        }

        XCTAssertNil(weakController)
        XCTAssertEqual(Set(removedMonitors), ["local-key", "global-click"])

        // Observer was removed; posting didResignActiveNotification is a safe no-op
        center.post(name: NSApplication.didResignActiveNotification, object: NSApp)

        // Pending debounced origin save task was cancelled in deinit
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(persistedOrigins.isEmpty)
    }

    // MARK: - Helpers

    private let textEditSource = ClipboardSourceApp(
        bundleIdentifier: "com.apple.TextEdit",
        name: "TextEdit"
    )

    private func makeDirectory() throws -> URL {
        try super.makeDirectory(prefix: "BuferHistoryViewModelTests")
    }

    private func dayDate(day: Int, hour: Int = 12, minute: Int = 0, second: Int = 0) -> Date {
        fixedDate(
            year: 2026,
            month: 12,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
    }

    private var defaultNow: Date {
        date(15, 0)
    }

    private func date(_ hour: Int, _ minute: Int) -> Date {
        dayDate(day: 19, hour: hour, minute: minute)
    }

    @MainActor
    private func makeHarness(
        directory: URL,
        trustInitially: Bool = false,
        configProvider: @escaping () -> BuferConfig = { .default },
        reopenPanel: ClosePanelRecorder = ClosePanelRecorder(),
        imageSaver: any ImageSaving = FakeImageSaver(),
        imageAnnotator: any ImageAnnotating = FakeImageAnnotator(),
        itemSharer: any ItemSharing = FakeItemSharer(),
        imageTextExtractor: any ImageTextExtracting = FakeImageTextExtractor(),
        linkMetadataFetcher: (any LinkMetadataFetching)? = nil
    ) throws -> HistoryViewModelHarness {
        let store = HistoryStore(directoryURL: directory)
        let trust = TestAccessibilityTrustChecker(trusted: trustInitially)
        let writer = RecordingPasteboardWriter()
        let activator = FakeHistoryActivator()
        let modifierChecker = FakeHistoryModifierChecker()
        let poster = FakeHistoryEventPoster()
        let closePanel = ClosePanelRecorder()
        let urlOpener = TestURLOpener()
        let fileRevealer = FakeHistoryFileRevealer()
        let dispatcher = PasteDispatcher(
            trustChecker: trust,
            pasteboard: writer,
            payloadLoader: HistoryStorePastePayloadLoader(store: store),
            activator: activator,
            modifierChecker: modifierChecker,
            eventPoster: poster,
            closePanel: {
                closePanel.count += 1
            },
            reopenPanel: {
                reopenPanel.count += 1
            },
            suppressChangeCount: { _ in },
            sleep: { _ in },
            activationPollAttempts: 1,
            activationPollInterval: .milliseconds(1),
            modifierWaitAttempts: 1,
            modifierPollInterval: .milliseconds(1)
        )
        let now = defaultNow
        let viewModel = HistoryViewModel(
            store: store,
            accessibilityChecker: trust,
            pasteDispatcher: dispatcher,
            urlOpener: urlOpener,
            fileRevealer: fileRevealer,
            imageSaver: imageSaver,
            imageAnnotator: imageAnnotator,
            itemSharer: itemSharer,
            imageTextExtractor: imageTextExtractor,
            linkMetadataFetcher: linkMetadataFetcher,
            now: { now },
            calendar: fixedCalendar(),
            configProvider: configProvider
        )
        return HistoryViewModelHarness(
            store: store,
            viewModel: viewModel,
            dispatcher: dispatcher,
            writer: writer,
            trust: trust,
            activator: activator,
            poster: poster,
            closePanel: closePanel,
            urlOpener: urlOpener,
            fileRevealer: fileRevealer
        )
    }

    @MainActor
    @discardableResult
    private func record(
        _ snapshot: PasteboardSnapshot,
        at date: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        let item = try store.record(snapshot: snapshot, config: .default, now: date)
        return try XCTUnwrap(item)
    }

    @MainActor
    @discardableResult
    private func recordText(
        _ text: String,
        source: ClipboardSourceApp?,
        at date: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try record(
            PasteboardSnapshot(
                plainText: text,
                sourceApp: source,
                pasteboardTypes: ["public.utf8-plain-text"]
            ),
            at: date,
            in: store
        )
    }

    @MainActor
    @discardableResult
    private func recordLink(
        _ urlString: String,
        source: ClipboardSourceApp?,
        at date: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try record(
            PasteboardSnapshot(
                plainText: urlString,
                urlString: urlString,
                sourceApp: source,
                pasteboardTypes: ["public.utf8-plain-text", "public.url"]
            ),
            at: date,
            in: store
        )
    }

    @MainActor
    @discardableResult
    private func recordImage(
        width: Int,
        height: Int,
        source: ClipboardSourceApp?,
        at date: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try record(
            PasteboardSnapshot(
                imageData: makeTestPNG(width: width, height: height),
                imageIsPNG: true,
                sourceApp: source,
                pasteboardTypes: ["public.png"]
            ),
            at: date,
            in: store
        )
    }

    @MainActor
    @discardableResult
    private func recordFile(
        named name: String,
        source: ClipboardSourceApp? = nil,
        in directory: URL,
        at date: Date,
        store: HistoryStore
    ) throws -> ClipboardItem {
        let fileURL = directory.appendingPathComponent(name, isDirectory: false)
        try Data("sample file contents".utf8).write(to: fileURL)
        return try record(
            PasteboardSnapshot(
                fileURLs: [fileURL],
                sourceApp: source,
                pasteboardTypes: ["public.file-url"]
            ),
            at: date,
            in: store
        )
    }

    @MainActor
    @discardableResult
    private func recordColor(
        _ raw: String,
        source: ClipboardSourceApp?,
        at date: Date,
        in store: HistoryStore
    ) throws -> ClipboardItem {
        try record(
            PasteboardSnapshot(
                plainText: raw,
                sourceApp: source,
                pasteboardTypes: ["public.utf8-plain-text"]
            ),
            at: date,
            in: store
        )
    }
}

@MainActor
private struct HistoryViewModelHarness {
    let store: HistoryStore
    let viewModel: HistoryViewModel
    let dispatcher: PasteDispatcher
    let writer: RecordingPasteboardWriter
    let trust: TestAccessibilityTrustChecker
    let activator: FakeHistoryActivator
    let poster: FakeHistoryEventPoster
    let closePanel: ClosePanelRecorder
    let urlOpener: TestURLOpener
    let fileRevealer: FakeHistoryFileRevealer
}

@MainActor
private final class RecordingPasteboardWriter: PasteboardWriting {
    private(set) var payloads: [PasteboardPayload] = []
    private(set) var changeCount: Int = 0

    @discardableResult
    func write(_ payload: PasteboardPayload) -> Int? {
        payloads.append(payload)
        changeCount += 1
        return changeCount
    }
}

@MainActor
private final class FakeHistoryActivator: TargetAppActivating {
    private(set) var yieldedActivations: [TargetApplication] = []
    private(set) var requestedActivations: [TargetApplication] = []
    var frontmost = true
    var terminated = false

    func yieldActivation(to target: TargetApplication) {
        yieldedActivations.append(target)
    }

    func requestActivation(of target: TargetApplication) {
        requestedActivations.append(target)
    }

    func isTargetFrontmost(_ target: TargetApplication) -> Bool {
        frontmost
    }

    func isTargetTerminated(_ target: TargetApplication) -> Bool {
        terminated
    }
}

@MainActor
private final class FakeHistoryModifierChecker: ModifierStateChecking {
    var hasHeldModifiers: Bool = false
}

@MainActor
private final class FakeHistoryEventPoster: SyntheticPastePosting {
    private(set) var postCount: Int = 0

    func postCommandV() {
        postCount += 1
    }
}

@MainActor
private final class ClosePanelRecorder {
    var count: Int = 0
}

@MainActor
private final class FakeHistoryFileRevealer: FileRevealing {
    private(set) var revealed: [[URL]] = []

    func reveal(files: [URL]) {
        revealed.append(files)
    }
}

@MainActor
private final class FakeImageSaver: ImageSaving {
    var succeeds: Bool
    private(set) var savedNames: [String] = []

    init(succeeds: Bool = true) {
        self.succeeds = succeeds
    }

    func savePNG(_ data: Data, suggestedName: String) -> Bool {
        savedNames.append(suggestedName)
        return succeeds && !data.isEmpty
    }
}

@MainActor
private final class FakeImageAnnotator: ImageAnnotating {
    private(set) var openedNames: [String] = []

    func openInPreview(_ data: Data, suggestedName: String) -> Bool {
        openedNames.append(suggestedName)
        return !data.isEmpty
    }
}

@MainActor
private final class FakeItemSharer: ItemSharing {
    private(set) var sharedBatches: [[Any]] = []

    func share(items: [Any]) -> Bool {
        sharedBatches.append(items)
        return !items.isEmpty
    }
}

private final class FakeImageTextExtractor: ImageTextExtracting, @unchecked Sendable {
    var ocrResult: String?
    var qrResult: String?

    init(ocrResult: String? = nil, qrResult: String? = nil) {
        self.ocrResult = ocrResult
        self.qrResult = qrResult
    }

    func extractText(from imageData: Data) async -> String? {
        ocrResult
    }

    func extractQRCode(from imageData: Data) async -> String? {
        qrResult
    }
}

private final class FakeLinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    var result: LinkMetadataResult?

    init(result: LinkMetadataResult? = nil) {
        self.result = result
    }

    var requestedURLs: [String] {
        lock.withLock { urls }
    }

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        lock.withLock {
            urls.append(urlString)
        }
        return result
    }
}

private final class GatedLinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var startedURLs: Set<String> = []
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var pendingFetches: [String: CheckedContinuation<LinkMetadataResult?, Never>] = [:]

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        await withCheckedContinuation { continuation in
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                startedURLs.insert(urlString)
                pendingFetches[urlString] = continuation
                return startWaiters.removeValue(forKey: urlString) ?? []
            }
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    func waitForStart(url: String) async {
        await withCheckedContinuation { continuation in
            let alreadyStarted: Bool = lock.withLock {
                if startedURLs.contains(url) {
                    return true
                }
                startWaiters[url, default: []].append(continuation)
                return false
            }
            if alreadyStarted {
                continuation.resume()
            }
        }
    }

    func complete(url: String, title: String) {
        let cont: CheckedContinuation<LinkMetadataResult?, Never>? = lock.withLock {
            pendingFetches.removeValue(forKey: url)
        }
        cont?.resume(returning: LinkMetadataResult(pageTitle: title, previewImageData: nil, faviconData: nil))
    }
}

private final class GatedImageTextExtractor: ImageTextExtracting, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var extractContinuation: CheckedContinuation<String?, Never>?

    func extractText(from imageData: Data) async -> String? {
        await withCheckedContinuation { continuation in
            let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                started = true
                extractContinuation = continuation
                let current = startWaiter
                startWaiter = nil
                return current
            }
            waiter?.resume()
        }
    }

    func extractQRCode(from imageData: Data) async -> String? { nil }

    func waitForStart() async {
        await withCheckedContinuation { continuation in
            let alreadyStarted: Bool = lock.withLock {
                if started { return true }
                startWaiter = continuation
                return false
            }
            if alreadyStarted {
                continuation.resume()
            }
        }
    }

    func complete(with text: String?) {
        let cont: CheckedContinuation<String?, Never>? = lock.withLock {
            let current = extractContinuation
            extractContinuation = nil
            return current
        }
        cont?.resume(returning: text)
    }
}
