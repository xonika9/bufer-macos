import AppKit
@testable import BuferCore
import Carbon.HIToolbox
import CoreGraphics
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

    @MainActor
    func testSelectionKeyboardScrollTokenTracksKeyboardAndPresentationOnly() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let initialToken = viewModel.selectionKeyboardScrollToken
        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken)

        let first = try recordText("First entry", source: nil, at: dayDate(day: 19, hour: 12), in: harness.store)
        let second = try recordText("Second entry", source: nil, at: dayDate(day: 19, hour: 11), in: harness.store)
        let third = try recordText("Third entry", source: nil, at: dayDate(day: 19, hour: 10), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.selectedItemID, first.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken)

        viewModel.selectItem(third.id)
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken)

        viewModel.selectItem(second.id)
        XCTAssertEqual(viewModel.selectedItemID, second.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken)

        viewModel.selectItem(UUID())
        XCTAssertEqual(viewModel.selectedItemID, second.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken)

        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 1)

        viewModel.moveSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 2)

        viewModel.selectedItemID = nil
        viewModel.moveSelection(delta: -1)
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 3)

        viewModel.prepareForPresentation(target: nil)
        XCTAssertEqual(viewModel.selectedItemID, first.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 4)

        viewModel.selectLastItem()
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 5)

        viewModel.selectFirstItem()
        XCTAssertEqual(viewModel.selectedItemID, first.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 6)

        viewModel.selectItem(third.id)
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, initialToken + 6)
    }

    @MainActor
    func testSectionsAndFlatIndicesStayConsistentAcrossMutationsAndFilters() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        func assertIndexConsistency(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(
                viewModel.flatItemIndexByID.count,
                viewModel.flatItems.count,
                file: file,
                line: line
            )
            var runningOffset = 0
            for section in viewModel.sections {
                for (localIndex, item) in section.items.enumerated() {
                    let expectedFlatIndex = runningOffset + localIndex
                    XCTAssertEqual(viewModel.flatItemIndexByID[item.id], expectedFlatIndex, file: file, line: line)
                    XCTAssertEqual(viewModel.flatItems[expectedFlatIndex].id, item.id, file: file, line: line)
                }
                runningOffset += section.items.count
            }
            XCTAssertEqual(runningOffset, viewModel.flatItems.count, file: file, line: line)
        }

        let older = try recordText("Older alpha", source: nil, at: dayDate(day: 15, hour: 9), in: harness.store)
        let yesterday = try recordLink("https://example.com/yesterday", source: nil, at: dayDate(day: 18, hour: 10), in: harness.store)
        let today = try recordText("Today alpha", source: nil, at: dayDate(day: 19, hour: 10), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [today.id, yesterday.id, older.id])
        assertIndexConsistency()

        let inserted = try recordText("Today newest", source: nil, at: dayDate(day: 19, hour: 12), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [inserted.id, today.id, yesterday.id, older.id])
        assertIndexConsistency()

        viewModel.selectItem(older.id)
        let pinnedForFilter = await viewModel.performTogglePin()
        XCTAssertTrue(pinnedForFilter)
        XCTAssertEqual(viewModel.sections.first?.kind, .pinned)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [older.id, inserted.id, today.id, yesterday.id])
        assertIndexConsistency()

        viewModel.selectedFilter = .link
        XCTAssertEqual(viewModel.flatItems.map(\.id), [yesterday.id])
        assertIndexConsistency()

        viewModel.selectedFilter = .all
        viewModel.searchQuery = "alpha"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [older.id, today.id])
        assertIndexConsistency()

        viewModel.searchQuery = "no-such-match"
        XCTAssertTrue(viewModel.flatItems.isEmpty)
        assertIndexConsistency()

        viewModel.searchQuery = ""
        assertIndexConsistency()

        viewModel.selectItem(today.id)
        await viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [older.id, inserted.id, yesterday.id])
        assertIndexConsistency()

        viewModel.selectItem(older.id)
        let repinned = await viewModel.performTogglePin()
        XCTAssertTrue(repinned)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [inserted.id, yesterday.id, older.id])
        assertIndexConsistency()
    }

    // MARK: - Primary action label

    @MainActor
    func testPrimaryActionTitleReflectsAccessibilityAndTargetApp() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel
        let textItem = try recordText("Sample text", source: textEditSource, at: date(14, 0), in: harness.store)
        let imageItem = try recordImage(width: 24, height: 24, source: textEditSource, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(textItem.id)

        let target = TargetApplication(
            processIdentifier: 4242,
            bundleIdentifier: "com.apple.TextEdit",
            localizedName: "TextEdit"
        )

        XCTAssertFalse(viewModel.isAccessibilityGranted)
        XCTAssertFalse(viewModel.canAutoPaste)
        XCTAssertEqual(viewModel.primaryActionTitle, appLocalized("history.action.copy", fallback: "Copy"))
        XCTAssertEqual(
            viewModel.primaryActionHelp,
            appLocalized("history.action.copyHint", fallback: "Grant Accessibility in Settings so Return pastes directly.")
        )
        let untrustedNoTargetActions = viewModel.availableActions
        XCTAssertFalse(untrustedNoTargetActions.contains(where: { $0.kind == .copy }))
        XCTAssertTrue(untrustedNoTargetActions.contains(where: { $0.kind == .enableAutoPaste }))
        XCTAssertEqual(
            untrustedNoTargetActions.first(where: { $0.kind == .paste })?.title,
            appLocalized("actions.copy", fallback: "Copy")
        )
        XCTAssertEqual(untrustedNoTargetActions.first(where: { $0.kind == .paste })?.usesTargetAppIcon, false)
        XCTAssertEqual(
            untrustedNoTargetActions.first(where: { $0.kind == .pasteWithoutFormatting })?.title,
            appLocalized("actions.copyPlainText", fallback: "Copy Without Formatting")
        )
        XCTAssertEqual(
            untrustedNoTargetActions.first(where: { $0.kind == .pasteAndKeepOpen })?.title,
            appLocalized("actions.copyKeepOpen", fallback: "Copy and Keep Window Open")
        )
        XCTAssertEqual(untrustedNoTargetActions.first(where: { $0.kind == .pasteAndKeepOpen })?.usesTargetAppIcon, false)

        viewModel.setTargetApplication(target)
        XCTAssertFalse(viewModel.isAccessibilityGranted)
        XCTAssertFalse(viewModel.canAutoPaste)
        XCTAssertEqual(viewModel.targetAppName, "TextEdit")
        XCTAssertEqual(viewModel.primaryActionTitle, appLocalized("history.action.copy", fallback: "Copy"))
        XCTAssertEqual(
            viewModel.primaryActionHelp,
            appLocalized("history.action.copyHint", fallback: "Grant Accessibility in Settings so Return pastes directly.")
        )
        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .copy }))
        XCTAssertEqual(viewModel.availableActions.first(where: { $0.kind == .paste })?.usesTargetAppIcon, false)

        harness.trust.trusted = true
        viewModel.refreshAccessibility()
        XCTAssertTrue(viewModel.isAccessibilityGranted)
        XCTAssertTrue(viewModel.canAutoPaste)
        let pasteToTextEdit = String(format: appLocalized("history.action.pasteTo", fallback: "Paste to %@"), "TextEdit")
        XCTAssertEqual(viewModel.primaryActionTitle, pasteToTextEdit)
        XCTAssertEqual(viewModel.primaryActionHelp, pasteToTextEdit)
        let trustedWithTargetActions = viewModel.availableActions
        XCTAssertTrue(trustedWithTargetActions.contains(where: { $0.kind == .copy }))
        XCTAssertFalse(trustedWithTargetActions.contains(where: { $0.kind == .enableAutoPaste }))
        XCTAssertEqual(trustedWithTargetActions.first(where: { $0.kind == .paste })?.title, pasteToTextEdit)
        XCTAssertEqual(trustedWithTargetActions.first(where: { $0.kind == .paste })?.usesTargetAppIcon, true)
        XCTAssertEqual(
            trustedWithTargetActions.first(where: { $0.kind == .pasteWithoutFormatting })?.title,
            appLocalized("actions.pastePlainText", fallback: "Paste Without Formatting")
        )
        XCTAssertEqual(
            trustedWithTargetActions.first(where: { $0.kind == .pasteAndKeepOpen })?.title,
            appLocalized("actions.pasteKeepOpen", fallback: "Paste and Keep Window Open")
        )
        XCTAssertEqual(trustedWithTargetActions.first(where: { $0.kind == .pasteAndKeepOpen })?.usesTargetAppIcon, true)

        viewModel.selectItem(imageItem.id)
        XCTAssertEqual(
            viewModel.availableActions.first(where: { $0.kind == .pasteAsPNG })?.title,
            appLocalized("actions.pasteAsPNG", fallback: "Paste as PNG")
        )

        viewModel.setTargetApplication(nil)
        XCTAssertNil(viewModel.targetAppName)
        XCTAssertTrue(viewModel.isAccessibilityGranted)
        XCTAssertFalse(viewModel.canAutoPaste)
        XCTAssertEqual(viewModel.primaryActionTitle, appLocalized("history.action.copy", fallback: "Copy"))
        XCTAssertEqual(
            viewModel.primaryActionHelp,
            appLocalized("history.action.noTarget", fallback: "No active app to paste into")
        )
        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .copy }))
        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .enableAutoPaste }))
        XCTAssertEqual(
            viewModel.availableActions.first(where: { $0.kind == .pasteAsPNG })?.title,
            appLocalized("actions.copyAsPNG", fallback: "Copy as PNG")
        )

        viewModel.selectItem(textItem.id)
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 77, localizedName: "   "))
        XCTAssertTrue(viewModel.canAutoPaste)
        XCTAssertEqual(viewModel.primaryActionTitle, appLocalized("actions.paste", fallback: "Paste"))
        XCTAssertEqual(viewModel.primaryActionHelp, appLocalized("actions.paste", fallback: "Paste"))

        harness.trust.trusted = false
        viewModel.refreshAccessibility()
        viewModel.setTargetApplication(target)
        XCTAssertFalse(viewModel.canAutoPaste)
        XCTAssertEqual(viewModel.primaryActionTitle, appLocalized("history.action.copy", fallback: "Copy"))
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
    func testPinAndUnpinMovesItemBetweenSectionsAndPreservesSelection() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        _ = try recordText("Newest", source: nil, at: date(14, 0), in: harness.store)
        let targetItem = try recordText("Target", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(targetItem.id)
        let pinned = await viewModel.performTogglePin()
        XCTAssertTrue(pinned)
        XCTAssertEqual(viewModel.selectedItemID, targetItem.id)
        XCTAssertEqual(viewModel.sections.first?.kind, .pinned)
        XCTAssertEqual(viewModel.sections.first?.items.map(\.id), [targetItem.id])
        XCTAssertTrue(try XCTUnwrap(harness.store.items.first(where: { $0.id == targetItem.id })).isPinned)
        let toggleAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .togglePin }))
        XCTAssertEqual(toggleAction.title, appLocalized("actions.unpin", fallback: "Unpin"))

        let unpinned = await viewModel.performTogglePin()
        XCTAssertTrue(unpinned)
        XCTAssertEqual(viewModel.selectedItemID, targetItem.id)
        XCTAssertFalse(try XCTUnwrap(harness.store.items.first(where: { $0.id == targetItem.id })).isPinned)
        XCTAssertNotEqual(viewModel.sections.first?.kind, .pinned)
        let pinAction = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .togglePin }))
        XCTAssertEqual(pinAction.title, appLocalized("actions.pin", fallback: "Pin"))
    }

    @MainActor
    func testSelectionKeyboardScrollTokenAdvancesOnPinAndSelectionReplacement() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let text = try recordText("Alpha note", source: nil, at: date(14, 0), in: harness.store)
        let link = try recordLink("https://example.com/pin-scroll", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(text.id)
        let pinToken = viewModel.selectionKeyboardScrollToken
        let toggled = await viewModel.performTogglePin()
        XCTAssertTrue(toggled)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, pinToken + 1)

        viewModel.selectedFilter = .all
        viewModel.selectItem(link.id)
        let filterToken = viewModel.selectionKeyboardScrollToken
        viewModel.selectedFilter = .text
        XCTAssertEqual(viewModel.selectedItemID, text.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, filterToken + 1)

        viewModel.selectedFilter = .all
        viewModel.selectItem(link.id)
        let searchToken = viewModel.selectionKeyboardScrollToken
        viewModel.searchQuery = "Alpha"
        XCTAssertEqual(viewModel.selectedItemID, text.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, searchToken + 1)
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
                .paste, .pasteWithoutFormatting, .pasteAndKeepOpen, .enableAutoPaste,
                .share, .quickLook, .editContent, .rename, .togglePin, .openLink,
                .delete, .deleteRecent, .clearHistory
            ]
        )
        XCTAssertEqual(
            actions.map(\.shortcutKeys),
            [
                ["↵"], ["⇧", "↵"], ["⌥", "↵"], [], [],
                ["⌘", "Y"], ["⌘", "E"], ["⇧", "⌘", "R"], ["⇧", "⌘", "P"], ["⌘", "O"],
                ["⌃", "X"], ["⇧", "⌘", "X"], ["⌃", "⇧", "X"]
            ]
        )
        XCTAssertEqual(actions.filter(\.isDestructive).map(\.kind), [.delete, .deleteRecent, .clearHistory])
    }

    // MARK: - Delete

    @MainActor
    func testDeleteAdvancesSelectionAndUpdatesState() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let first = try recordText("First", source: nil, at: date(14, 0), in: harness.store)
        let second = try recordText("Second", source: nil, at: date(13, 0), in: harness.store)
        let third = try recordText("Third", source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, second.id, third.id])

        viewModel.selectItem(second.id)
        await viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, third.id])
        XCTAssertEqual(viewModel.selectedItemID, third.id)
        XCTAssertEqual(harness.store.itemCount, 2)

        await viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id])
        XCTAssertEqual(viewModel.selectedItemID, first.id)

        await viewModel.performDeleteSelected()
        XCTAssertTrue(viewModel.sections.isEmpty)
        XCTAssertNil(viewModel.selectedItemID)
        XCTAssertEqual(viewModel.totalItemCount, 0)
        XCTAssertTrue(viewModel.availableActions.isEmpty)
        await viewModel.performDeleteSelected()
        XCTAssertNil(viewModel.selectedItemID)
    }

    // MARK: - Clear history

    @MainActor
    func testClearHistoryConfirmationPreservesPinnedEntriesAndBlobs() async throws {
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
        checkNotNil(await loadThumbnail(for: unpinnedImage, in: viewModel))
        try await loadImagePreview(for: unpinnedImage, in: viewModel)
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)
        XCTAssertEqual(viewModel.cachedImageCount, 1)

        viewModel.requestClearHistory()
        XCTAssertTrue(viewModel.isClearConfirmationPresented)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        viewModel.cancelClearHistory()
        XCTAssertFalse(viewModel.isClearConfirmationPresented)
        XCTAssertEqual(harness.store.itemCount, 3)

        viewModel.requestClearHistory()
        let removed = await viewModel.confirmClearHistory()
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
                .paste, .pasteWithoutFormatting, .pasteAndKeepOpen, .enableAutoPaste,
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
        XCTAssertEqual(viewModel.selectedActionIndex, 11)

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
        let emptyToggle = await viewModel.performTogglePin()
        XCTAssertFalse(emptyToggle)
        let emptyMenuAction = await viewModel.performSelectedMenuAction()
        XCTAssertFalse(emptyMenuAction)
        await viewModel.performDeleteSelected()
        viewModel.performOpenOrReveal()
        let emptyClear = await viewModel.confirmClearHistory()
        XCTAssertEqual(emptyClear, 0)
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
    func testThumbnailAndImageCachesLoadOnDemandAndClearOnDelete() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let item = try recordImage(width: 28, height: 22, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.cachedThumbnailCount, 0)
        XCTAssertEqual(viewModel.cachedImageCount, 0)

        XCTAssertNil(viewModel.thumbnailImage(for: item))
        let firstThumbnail = try unwrapped(await loadThumbnail(for: item, in: viewModel))
        let secondThumbnail = try XCTUnwrap(viewModel.thumbnailImage(for: item))
        XCTAssertTrue(firstThumbnail === secondThumbnail)
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)

        let firstFull = try await loadImagePreview(for: item, in: viewModel)
        let secondFull = try XCTUnwrap(viewModel.imagePreview(for: item)?.image)
        XCTAssertTrue(firstFull === secondFull)
        XCTAssertEqual(viewModel.cachedImageCount, 1)

        await viewModel.performDeleteSelected()
        XCTAssertEqual(viewModel.cachedThumbnailCount, 0)
        XCTAssertEqual(viewModel.cachedImageCount, 0)
    }

    @MainActor
    func testThumbnailGetterIsCacheOnlyAndReleaseCancelsAndRestartsInFlightLoad() async throws {
        let store = HistoryStore(directoryURL: try makeDirectory())
        let item = try recordImage(width: 320, height: 240, source: nil, at: date(14, 0), in: store)
        let cache = HistoryMediaCache(store: store)

        XCTAssertNil(cache.thumbnailImage(for: item))
        XCTAssertTrue(cache.isLoadingThumbnail(for: item.id))
        let firstTask = try XCTUnwrap(cache.thumbnailTask(for: item.id))
        await firstTask.value
        XCTAssertFalse(cache.isLoadingThumbnail(for: item.id))
        let cached = try XCTUnwrap(cache.thumbnailImage(for: item))
        XCTAssertNil(cache.thumbnailTask(for: item.id))
        XCTAssertTrue(cache.thumbnailImage(for: item) === cached)

        cache.clearAll()
        XCTAssertNil(cache.thumbnailImage(for: item))
        let cancelledTask = try XCTUnwrap(cache.thumbnailTask(for: item.id))
        cache.releaseLargeImages()
        XCTAssertFalse(cache.isLoadingThumbnail(for: item.id))
        await cancelledTask.value
        XCTAssertNil(cache.thumbnailImage(for: item))

        XCTAssertNil(cache.thumbnailImage(for: item))
        let resumedTask = try XCTUnwrap(cache.thumbnailTask(for: item.id))
        await resumedTask.value
        XCTAssertNotNil(cache.thumbnailImage(for: item))
        XCTAssertFalse(cache.isLoadingThumbnail(for: item.id))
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

    @MainActor
    func testHistoryFormattingUsesLocaleCountsSafeInt32DimensionsAndLocalizedTemplates() {
        XCTAssertEqual(HistoryFormatting.count(20_000), 20_000.formatted())
        XCTAssertEqual(
            HistoryFormatting.truncatedPreviewNotice(shown: 20_000, total: 25_123),
            String(
                format: appLocalized("entry.preview.truncated", fallback: "Showing first %@ of %@ characters"),
                20_000.formatted(),
                25_123.formatted()
            )
        )
        XCTAssertEqual(
            HistoryFormatting.multiFileCount(1_250),
            String(
                format: appLocalized("entry.multiFileCount", fallback: "%@ files"),
                1_250.formatted()
            )
        )
        XCTAssertEqual(
            HistoryFormatting.multiFileMore(1_244),
            String(
                format: appLocalized("entry.multiFileMore", fallback: "+%@ more"),
                1_244.formatted()
            )
        )
        XCTAssertEqual(
            HistoryFormatting.dimensions(width: 1920, height: 1080),
            String(
                format: appLocalized("entry.dimensionsValue", fallback: "%d × %d"),
                Int32(1920),
                Int32(1080)
            )
        )
        XCTAssertEqual(
            HistoryFormatting.imageTitle(width: Int.max, height: 48),
            String(
                format: appLocalized("entry.imageTitle", fallback: "Image (%d×%d)"),
                Int32.max,
                Int32(48)
            )
        )
        XCTAssertEqual(
            HistoryFormatting.copyColorFormatHelp("HEX"),
            String(
                format: appLocalized("entry.color.copyFormat", fallback: "Copy %@"),
                "HEX"
            )
        )
        XCTAssertEqual(
            HistoryFormatting.copiedValueBanner("#336699"),
            String(
                format: appLocalized("history.action.copyDoneValue", fallback: "Copied: %@"),
                "#336699"
            )
        )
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
        let html = Data("<div><!-- markup only --></div>".utf8)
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
    func testUnpinningExpiredItemUsesConfigProviderAndDeletesBlobs() async throws {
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

        let unpinnedExpired = await viewModel.performTogglePin()
        XCTAssertTrue(unpinnedExpired)

        XCTAssertTrue(harness.store.items.isEmpty)
        XCTAssertNotNil(image.image?.blobFilename)
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
    }

    @MainActor
    func testReloadPrunesStaleThumbnailAndFullImageCacheEntries() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let first = try recordImage(width: 20, height: 20, source: nil, at: date(14, 0), in: harness.store)
        let second = try recordImage(width: 24, height: 24, source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()

        checkNotNil(await loadThumbnail(for: first, in: viewModel))
        checkNotNil(await loadThumbnail(for: second, in: viewModel))
        try await loadImagePreview(for: first, in: viewModel)
        try await loadImagePreview(for: second, in: viewModel)
        XCTAssertEqual(viewModel.cachedThumbnailCount, 2)
        XCTAssertEqual(viewModel.cachedImageCount, 2)

        _ = try harness.store.delete(id: second.id)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)
        XCTAssertEqual(viewModel.cachedImageCount, 1)

        viewModel.releaseFullImageCache()
        XCTAssertEqual(viewModel.cachedImageCount, 0)
        try await loadImagePreview(for: first, in: viewModel)
        XCTAssertEqual(viewModel.cachedImageCount, 1)
    }

    // MARK: - Background image previews

    func testImagePreviewDecodeBoundsPixelsAndKeepsLogicalSize() throws {
        let large = try XCTUnwrap(
            HistoryMediaCache.decodeImagePreview(from: makeTestPNG(width: 3200, height: 800))
        )
        XCTAssertEqual(large.cgImage.width, 1600)
        XCTAssertEqual(large.cgImage.height, 400)
        XCTAssertEqual(large.logicalSize, CGSize(width: 3200, height: 800))

        let small = try XCTUnwrap(
            HistoryMediaCache.decodeImagePreview(from: makeTestPNG(width: 48, height: 20))
        )
        XCTAssertEqual(small.cgImage.width, 48)
        XCTAssertEqual(small.cgImage.height, 20)
        XCTAssertEqual(small.logicalSize, CGSize(width: 48, height: 20))

        let retinaPNG = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(retinaPNG, "public.png" as CFString, 1, nil)
        )
        CGImageDestinationAddImage(
            destination,
            small.cgImage,
            [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let retina = try XCTUnwrap(HistoryMediaCache.decodeImagePreview(from: retinaPNG as Data))
        XCTAssertEqual(retina.cgImage.width, 48)
        XCTAssertEqual(retina.logicalSize.width, 24, accuracy: 0.05)
        XCTAssertEqual(retina.logicalSize.height, 10, accuracy: 0.05)

        XCTAssertNil(HistoryMediaCache.decodeImagePreview(from: Data("not an image".utf8)))
    }

    @MainActor
    func testImagePreviewMissReturnsThumbnailThenPublishesOffMainDecode() async throws {
        let store = HistoryStore(directoryURL: try makeDirectory())
        let item = try recordImage(width: 2000, height: 1000, source: nil, at: date(14, 0), in: store)
        let decoder = GatedPreviewDecoder()
        let cache = HistoryMediaCache(store: store, previewDecoder: decoder.decode)
        var publishedCount = 0
        cache.onImagePreviewLoaded = { publishedCount += 1 }

        XCTAssertNil(cache.thumbnailImage(for: item))
        let thumbnailTask = try XCTUnwrap(cache.thumbnailTask(for: item.id))
        XCTAssertNil(cache.imagePreview(for: item))
        let task = try XCTUnwrap(cache.imagePreviewTask(for: item.id))
        await thumbnailTask.value
        XCTAssertEqual(publishedCount, 1)
        XCTAssertEqual(cache.cachedThumbnailCount, 1)

        let fallback = try XCTUnwrap(cache.imagePreview(for: item))
        XCTAssertTrue(fallback.isThumbnailFallback)
        XCTAssertTrue(fallback.image === cache.thumbnailImage(for: item))
        XCTAssertEqual(fallback.displaySize, CGSize(width: 2000, height: 1000))
        XCTAssertEqual(cache.cachedImageCount, 0)
        XCTAssertEqual(publishedCount, 1)

        XCTAssertTrue(try XCTUnwrap(cache.imagePreview(for: item)).isThumbnailFallback)
        decoder.open()
        await task.value

        XCTAssertEqual(decoder.ranOnMainThread, [false])
        XCTAssertEqual(publishedCount, 2)
        XCTAssertNil(cache.imagePreviewTask(for: item.id))
        let loaded = try XCTUnwrap(cache.imagePreview(for: item))
        XCTAssertFalse(loaded.isThumbnailFallback)
        XCTAssertEqual(loaded.displaySize, CGSize(width: 2000, height: 1000))
        XCTAssertEqual(loaded.image.representations.first?.pixelsWide, 1600)
        XCTAssertTrue(cache.imagePreview(for: item)?.image === loaded.image)
        XCTAssertEqual(decoder.ranOnMainThread.count, 1)
    }

    @MainActor
    func testImagePreviewWithoutThumbnailDoesNotDecodeOriginalSynchronouslyAndRemembersRetinaLogicalSize() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)

        // 1. Missing thumbnail blob: imagePreview returns nil while background decode runs
        // instead of synchronously reading and downsampling the full original on MainActor.
        let noThumbItem = try recordImage(width: 64, height: 40, source: nil, at: date(14, 0), in: store)
        let thumbURL = directory.appendingPathComponent("blobs", isDirectory: true)
            .appendingPathComponent(try XCTUnwrap(noThumbItem.image?.thumbnailFilename))
        try FileManager.default.removeItem(at: thumbURL)

        let decoder = GatedPreviewDecoder()
        let cache = HistoryMediaCache(store: store, previewDecoder: decoder.decode)
        XCTAssertNil(cache.imagePreview(for: noThumbItem))
        XCTAssertTrue(cache.isLoadingImagePreview(for: noThumbItem.id))
        XCTAssertEqual(cache.cachedThumbnailCount, 0)
        let task = try XCTUnwrap(cache.imagePreviewTask(for: noThumbItem.id))
        decoder.open()
        await task.value
        XCTAssertFalse(cache.isLoadingImagePreview(for: noThumbItem.id))
        XCTAssertEqual(decoder.ranOnMainThread, [false])
        XCTAssertEqual(cache.imagePreview(for: noThumbItem)?.isThumbnailFallback, false)

        // 2. Retina (144 DPI) image: logical displaySize is remembered across releaseLargeImages().
        let baseCG = try XCTUnwrap(
            HistoryMediaCache.decodeImagePreview(from: makeTestPNG(width: 48, height: 20))?.cgImage
        )
        let retinaPNG = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(retinaPNG, "public.png" as CFString, 1, nil)
        )
        CGImageDestinationAddImage(
            destination,
            baseCG,
            [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let retinaItem = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: retinaPNG as Data, imageIsPNG: true),
                config: .default,
                now: date(14, 1)
            )
        )

        let liveCache = HistoryMediaCache(store: store)
        _ = liveCache.imagePreview(for: retinaItem)
        await liveCache.imagePreviewTask(for: retinaItem.id)?.value
        let loadedRetina = try XCTUnwrap(liveCache.imagePreview(for: retinaItem))
        XCTAssertEqual(loadedRetina.displaySize.width, 24, accuracy: 0.05)
        XCTAssertEqual(loadedRetina.displaySize.height, 10, accuracy: 0.05)
        checkNotNil(await loadThumbnail(liveCache, for: retinaItem))

        liveCache.releaseLargeImages()
        let fallbackRetina = try XCTUnwrap(liveCache.imagePreview(for: retinaItem))
        XCTAssertTrue(fallbackRetina.isThumbnailFallback)
        XCTAssertEqual(fallbackRetina.displaySize.width, 24, accuracy: 0.05)
        XCTAssertEqual(fallbackRetina.displaySize.height, 10, accuracy: 0.05)
        await liveCache.imagePreviewTask(for: retinaItem.id)?.value
    }

    @MainActor
    func testCancelledImagePreviewDecodesNeverReachCacheOrObservers() async throws {
        let store = HistoryStore(directoryURL: try makeDirectory())
        let item = try recordImage(width: 40, height: 30, source: nil, at: date(14, 0), in: store)

        let interruptions: [(name: String, run: @MainActor (HistoryMediaCache) throws -> Void)] = [
            ("selection moved", { $0.cancelImagePreviewLoads { _ in true } }),
            ("panel hidden", { $0.releaseLargeImages() }),
            ("history cleared", { $0.clearAll() }),
            ("entry pruned", { $0.prune(keeping: []) }),
            ("entry deleted from store", { _ in _ = try store.delete(id: item.id) })
        ]
        for interruption in interruptions {
            let decoder = GatedPreviewDecoder()
            let cache = HistoryMediaCache(store: store, previewDecoder: decoder.decode)
            checkNotNil(await loadThumbnail(cache, for: item), interruption.name)
            var publishedCount = 0
            cache.onImagePreviewLoaded = { publishedCount += 1 }
            XCTAssertNotNil(cache.imagePreview(for: item), interruption.name)
            let task = try XCTUnwrap(cache.imagePreviewTask(for: item.id), interruption.name)
            await decoder.waitUntilStarted()

            try interruption.run(cache)
            decoder.open()
            await task.value

            XCTAssertEqual(cache.cachedImageCount, 0, interruption.name)
            XCTAssertEqual(publishedCount, 0, interruption.name)
            XCTAssertNil(cache.imagePreviewTask(for: item.id), interruption.name)
        }
    }

    @MainActor
    func testFailedImagePreviewIsReportedOnceAndRetriedAfterRelease() async throws {
        let directory = try makeDirectory()
        let viewModel = try makeHarness(directory: directory).viewModel
        let item = try recordImage(width: 40, height: 30, source: nil, at: date(14, 0), in: viewModel.store)
        viewModel.reloadItems()
        let blobURL = directory.appendingPathComponent("blobs", isDirectory: true)
            .appendingPathComponent(try XCTUnwrap(item.image?.blobFilename))
        let blob = try Data(contentsOf: blobURL)
        try FileManager.default.removeItem(at: blobURL)

        checkNotNil(await loadThumbnail(for: item, in: viewModel))
        XCTAssertNotNil(viewModel.imagePreview(for: item))
        await viewModel.imagePreviewTask(for: item.id)?.value
        XCTAssertNil(viewModel.imagePreview(for: item))
        XCTAssertNil(viewModel.imagePreviewTask(for: item.id))

        try blob.write(to: blobURL)
        viewModel.releaseFullImageCache()
        try await loadImagePreview(for: item, in: viewModel)
    }

    @MainActor
    func testImagePreviewFollowsSelectionAndResumesAfterPanelHide() async throws {
        let viewModel = try makeHarness(directory: try makeDirectory()).viewModel
        let first = try recordImage(width: 40, height: 30, source: nil, at: date(14, 0), in: viewModel.store)
        let second = try recordImage(width: 44, height: 30, source: nil, at: date(13, 0), in: viewModel.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.selectedItemID, first.id)

        // Selection moves away: the stale decode is dropped and views are told to ask again.
        checkNotNil(await loadThumbnail(for: first, in: viewModel))
        XCTAssertNotNil(viewModel.imagePreview(for: first))
        let staleTask = try XCTUnwrap(viewModel.imagePreviewTask(for: first.id))
        let revisionBeforeMove = viewModel.imagePreviewRevision
        viewModel.selectItem(second.id)
        XCTAssertNil(viewModel.imagePreviewTask(for: first.id))
        XCTAssertGreaterThan(viewModel.imagePreviewRevision, revisionBeforeMove)
        await staleTask.value
        XCTAssertEqual(viewModel.cachedImageCount, 0)

        // The finished decode invalidates a SwiftUI-style observer.
        let changed = expectation(description: "preview observers are notified")
        withObservationTracking {
            _ = viewModel.imagePreview(for: second)
        } onChange: {
            changed.fulfill()
        }
        await viewModel.imagePreviewTask(for: second.id)?.value
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(viewModel.imagePreview(for: second)?.isThumbnailFallback, false)

        // Hiding stays silent; showing the panel again requests the interrupted preview once.
        checkNotNil(await loadThumbnail(for: second, in: viewModel))
        viewModel.releaseFullImageCache()
        viewModel.resumeInterruptedImagePreview()
        XCTAssertNotNil(viewModel.imagePreview(for: second))
        let hiddenTask = try XCTUnwrap(viewModel.imagePreviewTask(for: second.id))
        let revisionBeforeHide = viewModel.imagePreviewRevision
        viewModel.releaseFullImageCache()
        await hiddenTask.value
        XCTAssertEqual(viewModel.cachedImageCount, 0)
        XCTAssertEqual(viewModel.imagePreviewRevision, revisionBeforeHide)
        viewModel.resumeInterruptedImagePreview()
        viewModel.resumeInterruptedImagePreview()
        XCTAssertEqual(viewModel.imagePreviewRevision, revisionBeforeHide + 1)
        try await loadImagePreview(for: second, in: viewModel)
    }

    @MainActor
    func testThumbnailAndFaviconCachesRespectCountCostBoundsAndPrune() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)

        var images: [ClipboardItem] = []
        var links: [ClipboardItem] = []
        let faviconPNG = makeTestPNG(width: 64, height: 64)
        for index in 0..<5 {
            let image = try recordImage(
                width: 64,
                height: 64 - index * 2,
                source: nil,
                at: date(14, index),
                in: store
            )
            images.append(image)

            let link = try recordLink(
                "https://example.com/item-\(index)",
                source: nil,
                at: date(13, index),
                in: store
            )
            let updatedLink = try XCTUnwrap(
                try store.updateLinkMetadata(
                    id: link.id,
                    pageTitle: "Page \(index)",
                    previewImageData: nil,
                    faviconData: faviconPNG,
                    fetchedAt: date(13, index)
                )
            )
            links.append(updatedLink)
        }

        let countBounded = HistoryMediaCache(
            store: store,
            thumbnailCountLimit: 3,
            thumbnailTotalCostLimit: 8 * 1024 * 1024,
            linkFaviconCountLimit: 2,
            linkFaviconTotalCostLimit: 2 * 1024 * 1024
        )
        for image in images {
            checkNotNil(await loadThumbnail(countBounded, for: image))
        }
        XCTAssertGreaterThan(countBounded.cachedThumbnailCount, 0)
        XCTAssertLessThanOrEqual(countBounded.cachedThumbnailCount, 3)

        for link in links {
            checkNotNil(await loadLinkFavicon(countBounded, for: link))
        }
        XCTAssertGreaterThan(countBounded.cachedFaviconCount, 0)
        XCTAssertLessThanOrEqual(countBounded.cachedFaviconCount, 2)

        // Cost limits bound both caches (each 64x56..64x64 image costs 14_336..16_384 bytes).
        let costBounded = HistoryMediaCache(
            store: store,
            thumbnailCountLimit: 100,
            thumbnailTotalCostLimit: 20_000,
            linkFaviconCountLimit: 100,
            linkFaviconTotalCostLimit: 36_000
        )
        for image in images {
            checkNotNil(await loadThumbnail(costBounded, for: image))
        }
        XCTAssertGreaterThan(costBounded.cachedThumbnailCount, 0)
        XCTAssertLessThanOrEqual(costBounded.cachedThumbnailCount, 1)

        for link in links {
            checkNotNil(await loadLinkFavicon(costBounded, for: link))
        }
        XCTAssertGreaterThan(costBounded.cachedFaviconCount, 0)
        XCTAssertLessThanOrEqual(costBounded.cachedFaviconCount, 2)

        let cache = HistoryMediaCache(store: store)
        let keptThumb = try unwrapped(await loadThumbnail(cache, for: images[0]))
        checkNotNil(await loadThumbnail(cache, for: images[1]))
        let keptFavicon = try unwrapped(await loadLinkFavicon(cache, for: links[0]))
        checkNotNil(await loadLinkFavicon(cache, for: links[1]))
        XCTAssertEqual(cache.cachedThumbnailCount, 2)
        XCTAssertEqual(cache.cachedFaviconCount, 2)

        cache.invalidateLinkMetadata(for: links[1].id)
        XCTAssertEqual(cache.cachedFaviconCount, 1)
        checkNotNil(await loadLinkFavicon(cache, for: links[1]))
        XCTAssertEqual(cache.cachedFaviconCount, 2)

        cache.prune(keeping: [images[0], links[0]])
        XCTAssertEqual(cache.cachedThumbnailCount, 1)
        XCTAssertEqual(cache.cachedFaviconCount, 1)
        XCTAssertTrue(cache.thumbnailImage(for: images[0]) === keptThumb)
        XCTAssertTrue(cache.linkFavicon(for: links[0]) === keptFavicon)

        cache.clearAll()
        XCTAssertEqual(cache.cachedThumbnailCount, 0)
        XCTAssertEqual(cache.cachedFaviconCount, 0)
    }

    @MainActor
    func testMissingThumbnailFallsBackToDownsampledImageAndRejectsPixelBombs() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)

        let largePNG = makeTestPNG(width: 400, height: 200)
        XCTAssertEqual(HistoryMediaCache.decodedByteCost(from: largePNG), 400 * 200 * 4)

        let largeItem = try record(
            PasteboardSnapshot(
                imageData: largePNG,
                imageIsPNG: true,
                pasteboardTypes: ["public.png"]
            ),
            at: date(14, 0),
            in: harness.store
        )
        let smallItem = try recordImage(width: 24, height: 16, source: nil, at: date(13, 55), in: harness.store)
        let bombItem = try recordImage(width: 30, height: 30, source: nil, at: date(13, 50), in: harness.store)
        viewModel.reloadItems()

        // Remove .thumb.png for all three items so thumbnailImage(for:) exercises the full-blob fallback.
        for item in [largeItem, smallItem, bombItem] {
            let thumbName = try XCTUnwrap(item.image?.thumbnailFilename)
            try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(thumbName))
            XCTAssertNil(harness.store.readThumbnailData(for: item))
        }

        let downsampled = try unwrapped(await loadThumbnail(for: largeItem, in: viewModel))
        XCTAssertLessThanOrEqual(downsampled.size.width, CGFloat(HistoryMediaCache.fallbackThumbnailMaxPixelSize))
        XCTAssertLessThanOrEqual(downsampled.size.height, CGFloat(HistoryMediaCache.fallbackThumbnailMaxPixelSize))
        XCTAssertEqual(downsampled.size.width, 64)
        XCTAssertEqual(downsampled.size.height, 32)
        if let rep = downsampled.representations.first {
            XCTAssertLessThanOrEqual(rep.pixelsWide, HistoryMediaCache.fallbackThumbnailMaxPixelSize)
            XCTAssertLessThanOrEqual(rep.pixelsHigh, HistoryMediaCache.fallbackThumbnailMaxPixelSize)
        }
        XCTAssertTrue(viewModel.thumbnailImage(for: largeItem) === downsampled)
        XCTAssertEqual(viewModel.cachedThumbnailCount, 1)

        let smallFallback = try unwrapped(await loadThumbnail(for: smallItem, in: viewModel))
        XCTAssertEqual(smallFallback.size.width, 24)
        XCTAssertEqual(smallFallback.size.height, 16)

        let bombBlobName = try XCTUnwrap(bombItem.image?.blobFilename)
        let bombPNG = makePixelBombHeaderPNG(width: 20_000, height: 20_000)
        try BuferPrivateStorage.writeAtomically(
            bombPNG,
            to: blobsDirectory.appendingPathComponent(bombBlobName)
        )
        checkNil(await loadThumbnail(for: bombItem, in: viewModel))
    }

    private func makePixelBombHeaderPNG(width: UInt32, height: UInt32) -> Data {
        var bytes = [UInt8](makeTestPNG(width: 1, height: 1))
        // PNG signature (8) + IHDR length (4) + "IHDR" (4) = offset 16 for width, 20 for height, 29 for CRC.
        var bigWidth = width.bigEndian
        var bigHeight = height.bigEndian
        withUnsafeBytes(of: &bigWidth) { bytes.replaceSubrange(16..<20, with: $0) }
        withUnsafeBytes(of: &bigHeight) { bytes.replaceSubrange(20..<24, with: $0) }
        var crc = pngCRC32(bytes[12..<29]).bigEndian
        withUnsafeBytes(of: &crc) { bytes.replaceSubrange(29..<33, with: $0) }
        return Data(bytes)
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
    func testActionShortcutsExecuteWhileActionsMenuIsOpenAndCloseIt() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let item = try recordText("Action target", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        viewModel.toggleActionsMenu()
        XCTAssertTrue(viewModel.isActionsMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 35, modifiers: [.command, .shift]))
        await controller.waitForPendingHistoryAction()
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        let pinned = try XCTUnwrap(harness.store.items.first(where: { $0.id == item.id }))
        XCTAssertTrue(pinned.isPinned)

        viewModel.toggleActionsMenu()
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 7, modifiers: .control))
        await controller.waitForPendingHistoryAction()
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
        let controller = makeController(harness: harness)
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
    func testKeyboardSelectionScrollsFullyClearOfFloatingPills() async throws {
        let harness = try makeHarness(directory: makeDirectory())
        let viewModel = harness.viewModel
        for index in 0..<30 {
            try recordText("Entry \(index)", source: textEditSource, at: date(14, index), in: harness.store)
        }
        viewModel.reloadItems()
        viewModel.selectFirstItem()

        let size = ClipboardPanelController.panelSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: ClipboardHistoryView(model: viewModel))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let list = try XCTUnwrap(scrollViews(in: hosting).first { $0.frame.width == 290 })
        func settledOffset() async throws -> CGFloat {
            var previous = CGFloat.nan
            var stableSamples = 0
            for _ in 0..<60 where stableSamples < 5 {
                try await Task.sleep(for: .milliseconds(50))
                hosting.layoutSubtreeIfNeeded()
                let current = list.contentView.bounds.minY
                stableSamples = current == previous ? stableSamples + 1 : 0
                previous = current
            }
            return previous
        }

        _ = try await settledOffset()
        viewModel.moveSelection(delta: 14)
        let middleOffset = try await settledOffset()
        viewModel.moveSelection(delta: 1)
        let rowPitch = try await settledOffset() - middleOffset
        viewModel.selectLastItem()
        let lastOffset = try await settledOffset()

        // Pills are 36 pt high and float 12 pt above the panel edge.
        let pillsTop = list.frame.height - 48
        let contentHeight = try XCTUnwrap(list.documentView).frame.height
        let middleRowBottom = contentHeight - rowPitch * 15
        XCTAssertEqual(rowPitch, 40, accuracy: 1)
        XCTAssertGreaterThan(middleOffset, 0)
        XCTAssertLessThanOrEqual(middleRowBottom - middleOffset, pillsTop)
        XCTAssertLessThanOrEqual(contentHeight - lastOffset, pillsTop)

        let visibleRowsHeight = list.frame.height - list.contentInsets.top - list.contentInsets.bottom
        XCTAssertEqual(visibleRowsHeight, rowPitch * 9 - 2, accuracy: 1)
    }

    @MainActor
    func testKeyboardScrollAnimationRequiresAwakeInteractiveDisplayAndRespectsReduceMotion() {
        XCTAssertEqual(
            ClipboardHistoryView.keyboardScrollAnimation(
                reduceMotion: false,
                hasActiveDisplay: true,
                isInteractiveSession: true
            ),
            .easeInOut(duration: 0.12)
        )
        XCTAssertNil(
            ClipboardHistoryView.keyboardScrollAnimation(
                reduceMotion: true,
                hasActiveDisplay: true,
                isInteractiveSession: true
            )
        )
        XCTAssertNil(
            ClipboardHistoryView.keyboardScrollAnimation(
                reduceMotion: false,
                hasActiveDisplay: false,
                isInteractiveSession: true
            )
        )
        XCTAssertNil(
            ClipboardHistoryView.keyboardScrollAnimation(
                reduceMotion: false,
                hasActiveDisplay: true,
                isInteractiveSession: false
            )
        )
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
        let controller = makeController(
            harness: harness,
            initialPanelOrigin: PanelOrigin(x: 100, y: 150),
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
        let controller = makeController(harness: harness)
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
        var currentTime = defaultNow
        let imageSaver = FakeImageSaver(result: .saved)
        let extractor = FakeImageTextExtractor(ocrResult: "Hello OCR", qrResult: "https://qr.example.com")
        let harness = try makeHarness(
            directory: directory,
            trustInitially: true,
            imageSaver: imageSaver,
            imageTextExtractor: extractor,
            nowProvider: { currentTime }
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
        let renamed = await viewModel.confirmRename()
        XCTAssertTrue(renamed)
        XCTAssertFalse(viewModel.isRenameOverlayPresented)
        XCTAssertEqual(viewModel.selectedItem?.customTitle, "Deploy Checklist")
        viewModel.searchQuery = "Checklist"
        XCTAssertEqual(viewModel.flatItems.map(\.id), [text.id])
        viewModel.searchQuery = ""

        viewModel.selectItem(text.id)
        viewModel.beginEditContent()
        XCTAssertTrue(viewModel.isEditOverlayPresented)
        viewModel.editDraft = "Updated body text"
        let edited = await viewModel.confirmEditContent()
        XCTAssertTrue(edited)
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
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            HistoryFormatting.copiedValueBanner(try XCTUnwrap(color.color?.oklchString))
        )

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
        XCTAssertEqual(viewModel.flatItems.first?.id, image.id)

        XCTAssertTrue(viewModel.performSaveImage())
        XCTAssertEqual(imageSaver.savedNames, ["Bufer-40x30"])
        XCTAssertNotNil(viewModel.statusBannerMessage)

        currentTime = currentTime.addingTimeInterval(1)
        let ocrText = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(ocrText, "Hello OCR")
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Hello OCR")
        XCTAssertEqual(viewModel.flatItems.first?.plainText, "Hello OCR")
        XCTAssertEqual(viewModel.selectedItem?.plainText, "Hello OCR")

        currentTime = currentTime.addingTimeInterval(1)
        viewModel.selectItem(image.id)
        let qrText = await viewModel.performCopyTextFromQRCode()
        XCTAssertEqual(qrText, "https://qr.example.com")
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "https://qr.example.com")
        XCTAssertEqual(viewModel.selectedItem?.urlString, "https://qr.example.com")
        XCTAssertTrue(viewModel.flatItems.contains(where: { $0.urlString == "https://qr.example.com" }))

        viewModel.selectItem(image.id)
        viewModel.clearCaches()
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

        let mdPreview = await loadFileTextPreview(for: mdFile, in: viewModel)
        XCTAssertEqual(mdPreview, "sample file contents")
        XCTAssertNil(viewModel.fileTextPreview(for: binFile))
        XCTAssertNil(viewModel.fileTextPreviewTask(for: binFile.id))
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
        checkNotNil(await loadLinkPreviewImage(for: updated, in: viewModel))
        checkNotNil(await loadLinkFavicon(for: updated, in: viewModel))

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
            String(format: appLocalized("entry.imageTitle", fallback: "Image (%d×%d)"), Int32(64), Int32(48))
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
        let removedRecent = await viewModel.confirmSelectedDeleteRecent()
        XCTAssertEqual(removedRecent, 2)
        XCTAssertFalse(viewModel.isDeleteRecentPresented)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [older.id])
    }

    @MainActor
    func testFilePreviewsHandleFIFOsAndMultibyteUTF8Over8KBWithoutBlocking() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let fifoTextURL = directory.appendingPathComponent("stream.log")
        XCTAssertEqual(mkfifo(fifoTextURL.path, 0o600), 0)
        let fifoImageURL = directory.appendingPathComponent("image.png")
        XCTAssertEqual(mkfifo(fifoImageURL.path, 0o600), 0)

        let cyrillicURL = directory.appendingPathComponent("notes.txt")
        let cyrillicText = "A" + String(repeating: "Ж", count: 5_000)
        XCTAssertNil(String(data: Data(cyrillicText.utf8).prefix(8_192), encoding: .utf8))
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

        let fifoText = await loadFileTextPreview(for: fifoTextItem, in: viewModel)
        XCTAssertNil(fifoText)
        let fifoImage = await loadFilePreviewImage(for: fifoImgItem, in: viewModel)
        XCTAssertNil(fifoImage)
        let loadedCyrillic = await loadFileTextPreview(for: cyrillicItem, in: viewModel)
        let preview = try XCTUnwrap(loadedCyrillic)
        XCTAssertTrue(preview.hasPrefix("AЖЖЖ"))
        let nulText = await loadFileTextPreview(for: nulItem, in: viewModel)
        XCTAssertNil(nulText)
        let makefileText = await loadFileTextPreview(for: makefileItem, in: viewModel)
        XCTAssertEqual(makefileText, "all:\n\techo hi\n")
        let pngPreview = await loadFilePreviewImage(for: pngItem, in: viewModel)
        XCTAssertNotNil(pngPreview)
    }

    @MainActor
    func testFilePreviewRejectsPixelBombAndDownscalesEXIFRotatedJPEG() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let bombURL = directory.appendingPathComponent("pixel-bomb.png")
        let bombPNG = makeCraftedHeaderPNG(width: 20_000, height: 20_000)
        XCTAssertLessThan(bombPNG.count, 1024)
        try bombPNG.write(to: bombURL)
        let bombItem = try XCTUnwrap(
            try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [bombURL]), config: .default, now: date(11, 0))
        )
        let bombPreview = await loadFilePreviewImage(for: bombItem, in: viewModel)
        XCTAssertNil(bombPreview)

        let rotatedURL = directory.appendingPathComponent("rotated-photo.jpg")
        let rotatedJPEG = makeEXIFRotatedSplitJPEG(rawWidth: 2400, rawHeight: 1200, orientation: 6, quality: 0.9)
        try rotatedJPEG.write(to: rotatedURL)
        let rotatedItem = try XCTUnwrap(
            try harness.store.record(snapshot: PasteboardSnapshot(fileURLs: [rotatedURL]), config: .default, now: date(11, 1))
        )
        let loadedRotated = await loadFilePreviewImage(for: rotatedItem, in: viewModel)
        let preview = try XCTUnwrap(loadedRotated)
        let cgImage = try XCTUnwrap(preview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cgImage.width, 800)
        XCTAssertEqual(cgImage.height, 1600)
        XCTAssertLessThanOrEqual(max(cgImage.width, cgImage.height), 1600)
        XCTAssertEqual(Int(preview.size.width), 800)
        XCTAssertEqual(Int(preview.size.height), 1600)

        let topPixel = try XCTUnwrap(sampleRGBPixel(in: cgImage, xFromLeft: 400, yFromTop: 200))
        let bottomPixel = try XCTUnwrap(sampleRGBPixel(in: cgImage, xFromLeft: 400, yFromTop: 1400))
        XCTAssertGreaterThan(topPixel.r, 200)
        XCTAssertLessThan(topPixel.b, 60)
        XCTAssertGreaterThan(bottomPixel.b, 200)
        XCTAssertLessThan(bottomPixel.r, 60)
    }

    @MainActor
    func testOverlayMutualExclusionPinnedRenameEditAndOKLCHSearch() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let first = try recordText("First entry", source: nil, at: date(10, 0), in: harness.store)
        let second = try recordText("Second entry", source: nil, at: date(10, 1), in: harness.store)
        let color = try XCTUnwrap(
            try harness.store.record(snapshot: PasteboardSnapshot(plainText: "#FF5733"), config: .default, now: date(10, 2))
        )
        viewModel.reloadItems()

        let oklch = try XCTUnwrap(color.color?.oklchString)
        viewModel.searchQuery = oklch
        XCTAssertEqual(viewModel.flatItems.map(\.id), [color.id])
        viewModel.searchQuery = ""

        viewModel.selectItem(first.id)
        viewModel.toggleActionsMenu()
        viewModel.actionSearchQuery = "pin"
        viewModel.toggleFilterMenu()
        XCTAssertEqual(viewModel.activeOverlay, .filterMenu)
        XCTAssertFalse(viewModel.isActionsMenuOpen)
        XCTAssertEqual(viewModel.actionSearchQuery, "")

        viewModel.selectItem(first.id)
        viewModel.beginRename()
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        viewModel.renameDraft = "Pinned Name"
        viewModel.selectItem(second.id)
        let overlayRenamed = await viewModel.confirmRename()
        XCTAssertTrue(overlayRenamed)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == first.id })?.customTitle, "Pinned Name")
        XCTAssertNil(harness.store.items.first(where: { $0.id == second.id })?.customTitle)

        viewModel.selectItem(first.id)
        viewModel.beginEditContent()
        viewModel.editDraft = "Edited First"
        viewModel.selectItem(second.id)
        let overlayEdited = await viewModel.confirmEditContent()
        XCTAssertTrue(overlayEdited)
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
        let editedLink = await viewModel.confirmEditContent()
        XCTAssertTrue(editedLink)

        gatedFetcher.complete(url: "https://example.com/old", title: "Stale Old Title")
        await gatedFetcher.waitForStart(url: "https://example.com/new")
        gatedFetcher.complete(url: "https://example.com/new", title: "Fresh New Title")
        await viewModel.flushPendingLinkMetadataFetches()

        let updated = try XCTUnwrap(harness.store.items.first(where: { $0.id == link.id }))
        XCTAssertEqual(updated.urlString, "https://example.com/new")
        XCTAssertEqual(updated.linkMetadata?.pageTitle, "Fresh New Title")
    }

    @MainActor
    func testEditContentDeduplicationKeepsSurvivingEntrySelected() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let sharedURL = "https://example.com/shared"

        let canonical = try recordLink(sharedURL, source: nil, at: date(14, 0), in: harness.store)
        _ = try harness.store.togglePin(id: canonical.id, now: date(14, 1))
        let edited = try recordText(
            "draft text",
            source: ClipboardSourceApp(bundleIdentifier: "com.example.edited", name: "Edited"),
            at: date(14, 2),
            in: harness.store
        )
        _ = try harness.store.togglePin(id: edited.id, now: date(14, 3))
        _ = try harness.store.rename(id: edited.id, customTitle: "Edited Title")

        viewModel.reloadItems()
        viewModel.selectItem(edited.id)
        viewModel.beginEditContent()
        viewModel.editDraft = sharedURL
        let saved = await viewModel.confirmEditContent()
        XCTAssertTrue(saved)
        XCTAssertFalse(viewModel.isEditOverlayPresented)
        XCTAssertEqual(viewModel.flatItems.map(\.id), [canonical.id])
        XCTAssertEqual(viewModel.selectedItem?.id, canonical.id)
        XCTAssertEqual(viewModel.selectedItem?.customTitle, "Edited Title")
        XCTAssertTrue(viewModel.selectedItem?.isPinned ?? false)
        XCTAssertNil(harness.store.items.first(where: { $0.id == edited.id }))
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
        XCTAssertNil(viewModel.statusBannerMessage)
    }

    @MainActor
    func testImageExtractionShowsScanningBannerAndClearsOnCompleteAndCancel() async throws {
        let directory = try makeDirectory()
        let gated = GatedImageTextExtractor()
        let harness = try makeHarness(
            directory: directory,
            imageTextExtractor: gated
        )
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let ocrTask = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await gated.waitForStart()
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.ocr.scanning", fallback: "Recognizing text…")
        )
        gated.complete(with: "Banner OCR Result")
        let ocrResult = await ocrTask.value
        XCTAssertEqual(ocrResult, "Banner OCR Result")
        XCTAssertNil(viewModel.statusBannerMessage)

        viewModel.selectItem(image.id)
        viewModel.startCopyTextFromQRCodeTask()
        await gated.waitForQRStart()
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.qr.scanning", fallback: "Scanning QR code…")
        )
        viewModel.cancelPendingImageExtraction()
        XCTAssertNil(viewModel.statusBannerMessage)
        gated.completeQR(with: "Late QR")
        await Task.yield()
        XCTAssertNil(viewModel.statusBannerMessage)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Banner OCR Result")
    }

    @MainActor
    func testMissingImageBlobShowsDistinctUnavailableBanner() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Should not run", qrResult: "Should not run")
        let harness = try makeHarness(
            directory: directory,
            imageTextExtractor: extractor
        )
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        let blobFilename = try XCTUnwrap(image.image?.blobFilename)
        try FileManager.default.removeItem(
            at: directory.appendingPathComponent("blobs", isDirectory: true).appendingPathComponent(blobFilename)
        )
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let unavailableMessage = appLocalized("status.image.unavailable", fallback: "Image unavailable")
        let noTextMessage = appLocalized("status.ocr.noText", fallback: "No text found in image")
        let noQRMessage = appLocalized("status.qr.none", fallback: "No QR code found in image")
        XCTAssertNotEqual(unavailableMessage, noTextMessage)
        XCTAssertNotEqual(unavailableMessage, noQRMessage)

        let ocrResult = await viewModel.performCopyTextFromImage()
        XCTAssertNil(ocrResult)
        XCTAssertEqual(viewModel.statusBannerMessage, unavailableMessage)
        XCTAssertEqual(extractor.ocrCallCount, 0)

        let qrResult = await viewModel.performCopyTextFromQRCode()
        XCTAssertNil(qrResult)
        XCTAssertEqual(viewModel.statusBannerMessage, unavailableMessage)
        XCTAssertEqual(extractor.qrCallCount, 0)
    }

    @MainActor
    func testImageExtractionCachesResultsByContentHashAndModeAndClearsOnClearCaches() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Cached OCR", qrResult: "https://cached.qr")
        let harness = try makeHarness(
            directory: directory,
            imageTextExtractor: extractor
        )
        let viewModel = harness.viewModel
        let image = try recordImage(width: 36, height: 28, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let firstOCR = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(firstOCR, "Cached OCR")
        XCTAssertEqual(extractor.ocrCallCount, 1)

        viewModel.selectItem(image.id)
        let secondOCR = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(secondOCR, "Cached OCR")
        XCTAssertEqual(extractor.ocrCallCount, 1)

        viewModel.selectItem(image.id)
        let firstQR = await viewModel.performCopyTextFromQRCode()
        XCTAssertEqual(firstQR, "https://cached.qr")
        XCTAssertEqual(extractor.qrCallCount, 1)

        viewModel.selectItem(image.id)
        let secondQR = await viewModel.performCopyTextFromQRCode()
        XCTAssertEqual(secondQR, "https://cached.qr")
        XCTAssertEqual(extractor.qrCallCount, 1)

        viewModel.clearCaches()
        viewModel.selectItem(image.id)
        let thirdOCR = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(thirdOCR, "Cached OCR")
        XCTAssertEqual(extractor.ocrCallCount, 2)
    }

    @MainActor
    func testDeletingOrClearingImageEvictsImageExtractionCacheAndBlocksStaleCacheWrites() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Sensitive OCR", qrResult: "https://sensitive.qr")
        let harness = try makeHarness(
            directory: directory,
            imageTextExtractor: extractor
        )
        let viewModel = harness.viewModel
        let first = try recordImage(width: 40, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        let firstResult = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(firstResult, "Sensitive OCR")
        XCTAssertEqual(extractor.ocrCallCount, 1)

        viewModel.selectItem(first.id)
        await viewModel.performDeleteSelected()
        let reRecorded = try recordImage(width: 40, height: 24, source: nil, at: date(14, 1), in: harness.store)
        XCTAssertEqual(reRecorded.contentHash, first.contentHash)
        viewModel.reloadItems()
        viewModel.selectItem(reRecorded.id)

        let secondResult = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(secondResult, "Sensitive OCR")
        XCTAssertEqual(extractor.ocrCallCount, 2)

        _ = try harness.store.clearUnpinned()
        viewModel.reloadItems()
        let afterClear = try recordImage(width: 40, height: 24, source: nil, at: date(14, 2), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(afterClear.id)

        let thirdResult = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(thirdResult, "Sensitive OCR")
        XCTAssertEqual(extractor.ocrCallCount, 3)

        final class TwoShotExtractor: ImageTextExtracting, @unchecked Sendable {
            private let lock = NSLock()
            private var callCount = 0
            private var firstStarted = false
            private var firstStartWaiter: CheckedContinuation<Void, Never>?
            private var firstContinuation: CheckedContinuation<String?, Never>?

            var ocrCalls: Int {
                lock.withLock { callCount }
            }

            func extractText(from imageData: Data) async -> String? {
                _ = imageData
                let currentCall: Int = lock.withLock {
                    callCount += 1
                    return callCount
                }
                if currentCall == 1 {
                    return await withCheckedContinuation { continuation in
                        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                            firstStarted = true
                            firstContinuation = continuation
                            let current = firstStartWaiter
                            firstStartWaiter = nil
                            return current
                        }
                        waiter?.resume()
                    }
                }
                return "Fresh OCR"
            }

            func extractQRCode(from imageData: Data) async -> String? {
                _ = imageData
                return nil
            }

            func waitForFirstStart() async {
                await withCheckedContinuation { continuation in
                    let alreadyStarted: Bool = lock.withLock {
                        if firstStarted { return true }
                        firstStartWaiter = continuation
                        return false
                    }
                    if alreadyStarted {
                        continuation.resume()
                    }
                }
            }

            func completeFirst(with value: String?) {
                let continuation: CheckedContinuation<String?, Never>? = lock.withLock {
                    let current = firstContinuation
                    firstContinuation = nil
                    return current
                }
                continuation?.resume(returning: value)
            }
        }

        let twoShot = TwoShotExtractor()
        let gatedHarness = try makeHarness(
            directory: try makeDirectory(),
            imageTextExtractor: twoShot
        )
        let gatedVM = gatedHarness.viewModel
        let target = try recordImage(width: 44, height: 28, source: nil, at: date(14, 3), in: gatedHarness.store)
        gatedVM.reloadItems()
        gatedVM.selectItem(target.id)

        let pendingTask = Task { @MainActor in
            await gatedVM.performCopyTextFromImage()
        }
        await twoShot.waitForFirstStart()
        _ = try gatedHarness.store.delete(id: target.id)
        twoShot.completeFirst(with: "Should Not Be Cached")
        let staleResult = await pendingTask.value
        XCTAssertNil(staleResult)
        XCTAssertEqual(twoShot.ocrCalls, 1)

        let replacement = try recordImage(width: 44, height: 28, source: nil, at: date(14, 4), in: gatedHarness.store)
        XCTAssertEqual(replacement.contentHash, target.contentHash)
        gatedVM.reloadItems()
        gatedVM.selectItem(replacement.id)

        let freshResult = await gatedVM.performCopyTextFromImage()
        XCTAssertEqual(freshResult, "Fresh OCR")
        XCTAssertEqual(twoShot.ocrCalls, 2)
    }

    @MainActor
    func testPreStartCancelledImageExtractionDoesNotRecordOrCopyCachedText() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Cached OCR", qrResult: nil)
        let harness = try makeHarness(directory: directory, imageTextExtractor: extractor)
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let initial = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(initial, "Cached OCR")
        let payloadCount = harness.writer.payloads.count
        let itemsBefore = harness.store.items
        viewModel.selectItem(image.id)
        viewModel.clearStatusBanner()

        let cancelledTask = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        cancelledTask.cancel()
        let result = await cancelledTask.value

        XCTAssertNil(result)
        XCTAssertEqual(harness.writer.payloads.count, payloadCount)
        XCTAssertEqual(harness.store.items, itemsBefore)
        XCTAssertEqual(extractor.ocrCallCount, 1)
        XCTAssertNil(viewModel.statusBannerMessage)
    }

    @MainActor
    func testPreStartCancelledImageExtractionDoesNotHijackInFlightGeneration() async throws {
        let directory = try makeDirectory()
        let gated = GatedImageTextExtractor()
        let harness = try makeHarness(directory: directory, imageTextExtractor: gated)
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let inFlight = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await gated.waitForStart()
        let cancelledTask = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        XCTAssertNil(cancelledResult)

        gated.complete(with: "In-flight OCR")
        let inFlightResult = await inFlight.value
        XCTAssertEqual(inFlightResult, "In-flight OCR")
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "In-flight OCR")
    }

    @MainActor
    func testCachedImageExtractionPasteboardFailureShowsPasteFailedBanner() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Cached OCR", qrResult: nil)
        let harness = try makeHarness(directory: directory, imageTextExtractor: extractor)
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let initial = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(initial, "Cached OCR")
        viewModel.selectItem(image.id)
        viewModel.clearStatusBanner()
        harness.writer.shouldFailWrite = true

        let result = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(result, "Cached OCR")
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.paste.failed", fallback: "Couldn't copy to clipboard")
        )
        XCTAssertEqual(extractor.ocrCallCount, 1)
    }

    @MainActor
    func testActionsMenuImageExtractionIsCancelledByCancelPendingImageExtraction() async throws {
        let directory = try makeDirectory()
        let gated = GatedImageTextExtractor()
        let harness = try makeHarness(
            directory: directory,
            imageTextExtractor: gated
        )
        let viewModel = harness.viewModel
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        viewModel.toggleActionsMenu()
        let ocrIndex = try XCTUnwrap(
            viewModel.filteredActions.firstIndex(where: { $0.kind == .copyTextFromImage })
        )
        viewModel.selectedActionIndex = ocrIndex
        let started = await viewModel.performSelectedMenuAction()
        XCTAssertTrue(started)
        XCTAssertFalse(viewModel.isActionsMenuOpen)

        await gated.waitForStart()
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.ocr.scanning", fallback: "Recognizing text…")
        )

        viewModel.cancelPendingImageExtraction()
        await gated.waitForCancellation()

        XCTAssertGreaterThanOrEqual(gated.cancellationCount, 1)
        XCTAssertNil(viewModel.statusBannerMessage)
        XCTAssertEqual(harness.store.itemCount, 1)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
    }

    @MainActor
    func testDeletingImageDuringOCRPreventsRecordingAndCopyingDerivedText() async throws {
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

        // Direct store deletion does not increment clearGeneration; post-OCR item check must still abort.
        let generationBefore = harness.store.currentClearGeneration()
        XCTAssertNotNil(try harness.store.delete(id: image.id))
        XCTAssertEqual(harness.store.currentClearGeneration(), generationBefore)

        gatedOCR.complete(with: "Sensitive Secret Text")
        let result = await task.value

        XCTAssertNil(result)
        XCTAssertEqual(harness.store.itemCount, 0)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertNil(viewModel.statusBannerMessage)
    }

    @MainActor
    func testClearHistoryDuringFreshImageExtractionRecordDerivedTextSkipsClipboardAndPanelClose() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Fresh Secret OCR", qrResult: nil)
        let harness = try makeHarness(directory: directory, imageTextExtractor: extractor)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer {
            harness.store.onBeforeAsyncOperationForTesting = nil
            gate.release()
        }

        let task = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)
        XCTAssertTrue(viewModel.hasPendingMutations)

        _ = try harness.store.clearUnpinned()
        gate.release()
        let result = await task.value

        XCTAssertNil(result)
        XCTAssertEqual(extractor.ocrCallCount, 1)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(harness.closePanel.count, 0)
        XCTAssertEqual(harness.activator.requestedActivations.count, 0)
        XCTAssertEqual(harness.store.itemCount, 0)
        XCTAssertFalse(viewModel.hasPendingMutations)

        // Fresh extraction must not have populated the cache after Clear History.
        harness.store.onBeforeAsyncOperationForTesting = nil
        let reRecorded = try recordImage(width: 32, height: 24, source: nil, at: date(14, 1), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(reRecorded.id)
        let followUp = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(followUp, "Fresh Secret OCR")
        XCTAssertEqual(extractor.ocrCallCount, 2)
    }

    @MainActor
    func testClearHistoryDuringCachedImageExtractionRecordDerivedTextSkipsClipboardAndPanelClose() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Cached Secret OCR", qrResult: nil)
        let harness = try makeHarness(directory: directory, imageTextExtractor: extractor)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )
        let image = try recordImage(width: 36, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let initial = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(initial, "Cached Secret OCR")
        XCTAssertEqual(extractor.ocrCallCount, 1)
        let writesBefore = harness.writer.payloads.count
        let closesBefore = harness.closePanel.count
        let activationsBefore = harness.activator.requestedActivations.count

        viewModel.selectItem(image.id)
        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer {
            harness.store.onBeforeAsyncOperationForTesting = nil
            gate.release()
        }

        let task = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)
        XCTAssertTrue(viewModel.hasPendingMutations)

        _ = try harness.store.clearUnpinned()
        gate.release()
        let result = await task.value

        XCTAssertNil(result)
        XCTAssertEqual(extractor.ocrCallCount, 1)
        XCTAssertEqual(harness.writer.payloads.count, writesBefore)
        XCTAssertEqual(harness.closePanel.count, closesBefore)
        XCTAssertEqual(harness.activator.requestedActivations.count, activationsBefore)
        XCTAssertEqual(harness.store.itemCount, 0)
        XCTAssertFalse(viewModel.hasPendingMutations)
    }

    @MainActor
    func testCancelPendingImageExtractionDuringRecordDerivedTextDoesNotCopyOrOverwriteSelection() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "Stale Cancelled OCR", qrResult: nil)
        let harness = try makeHarness(directory: directory, imageTextExtractor: extractor)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        let other = try recordText("Keep Selected", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        // Fresh-extraction branch cancelled while recordDerivedText is paused.
        let freshGate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { freshGate.enter() }
        defer {
            harness.store.onBeforeAsyncOperationForTesting = nil
            freshGate.release()
        }

        let freshTask = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await freshGate.waitUntilEntered()
        XCTAssertTrue(freshGate.hasEntered)
        XCTAssertTrue(viewModel.hasPendingMutations)

        viewModel.selectItem(other.id)
        viewModel.cancelPendingImageExtraction()
        freshGate.release()
        let freshResult = await freshTask.value

        XCTAssertNil(freshResult)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(harness.closePanel.count, 0)
        XCTAssertEqual(harness.activator.requestedActivations.count, 0)
        XCTAssertEqual(viewModel.totalItemCount, harness.store.itemCount)
        XCTAssertEqual(Set(viewModel.flatItems.map(\.id)), Set(harness.store.items.map(\.id)))
        XCTAssertTrue(viewModel.flatItems.contains(where: { $0.plainText == "Stale Cancelled OCR" }))
        XCTAssertEqual(viewModel.selectedItemID, other.id)
        XCTAssertFalse(viewModel.hasPendingMutations)

        // Populate cache normally, then cancel cache-hit branch while recordDerivedText is paused.
        harness.store.onBeforeAsyncOperationForTesting = nil
        viewModel.selectItem(image.id)
        let seeded = await viewModel.performCopyTextFromImage()
        XCTAssertEqual(seeded, "Stale Cancelled OCR")
        let writesBefore = harness.writer.payloads.count
        let closesBefore = harness.closePanel.count
        let activationsBefore = harness.activator.requestedActivations.count

        viewModel.selectItem(image.id)
        let cachedGate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { cachedGate.enter() }
        defer { cachedGate.release() }

        let cachedTask = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await cachedGate.waitUntilEntered()
        XCTAssertTrue(cachedGate.hasEntered)
        XCTAssertTrue(viewModel.hasPendingMutations)

        viewModel.selectItem(other.id)
        viewModel.cancelPendingImageExtraction()
        cachedGate.release()
        let cachedResult = await cachedTask.value

        XCTAssertNil(cachedResult)
        XCTAssertEqual(harness.writer.payloads.count, writesBefore)
        XCTAssertEqual(harness.closePanel.count, closesBefore)
        XCTAssertEqual(harness.activator.requestedActivations.count, activationsBefore)
        XCTAssertEqual(viewModel.totalItemCount, harness.store.itemCount)
        XCTAssertEqual(Set(viewModel.flatItems.map(\.id)), Set(harness.store.items.map(\.id)))
        XCTAssertTrue(viewModel.flatItems.contains(where: { $0.plainText == "Stale Cancelled OCR" }))
        XCTAssertEqual(viewModel.selectedItemID, other.id)
        XCTAssertFalse(viewModel.hasPendingMutations)
    }

    @MainActor
    func testSupersedingImageExtractionDuringRecordDerivedTextDoesNotCopyOrOverwriteSelection() async throws {
        let directory = try makeDirectory()
        let extractor = FakeImageTextExtractor(ocrResult: "First OCR", qrResult: "https://second.qr")
        let harness = try makeHarness(directory: directory, imageTextExtractor: extractor)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "TextEdit")
        )
        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(image.id)

        let gate = MutationHookGate(blockCount: 1)
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        defer {
            harness.store.onBeforeAsyncOperationForTesting = nil
            gate.release()
        }

        let firstTask = Task { @MainActor in
            await viewModel.performCopyTextFromImage()
        }
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)
        XCTAssertTrue(viewModel.hasPendingMutations)

        let secondTask = Task { @MainActor in
            await viewModel.performCopyTextFromQRCode()
        }
        for _ in 0..<200 where extractor.qrCallCount == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(extractor.qrCallCount, 1)

        gate.release()
        let firstResult = await firstTask.value
        let secondResult = await secondTask.value

        XCTAssertNil(firstResult)
        XCTAssertEqual(secondResult, "https://second.qr")
        XCTAssertEqual(harness.writer.payloads.map(\.plainText), ["https://second.qr"])
        XCTAssertEqual(harness.closePanel.count, 1)
        XCTAssertEqual(harness.activator.requestedActivations.count, 1)
        let qrItem = try XCTUnwrap(harness.store.items.first(where: { $0.plainText == "https://second.qr" }))
        XCTAssertEqual(viewModel.selectedItemID, qrItem.id)
        XCTAssertFalse(viewModel.hasPendingMutations)
    }

    @MainActor
    func testOpenLinkAndComposeEmailEnforceURLSchemeAllowlists() throws {
        let directory = try makeDirectory()
        let now = date(14, 0)
        let disallowedLinks: [ClipboardItem] = [
            makeManifestItem(type: .link, urlString: "file:///etc/passwd", plainText: "file:///etc/passwd", at: now),
            makeManifestItem(type: .link, urlString: "javascript:alert(1)", plainText: "javascript:alert(1)", at: now.addingTimeInterval(-1)),
            makeManifestItem(type: .link, urlString: "smb://server.local/share", plainText: "smb://server.local/share", at: now.addingTimeInterval(-2)),
            makeManifestItem(type: .link, urlString: "customapp://launch?arg=1", plainText: "customapp://launch?arg=1", at: now.addingTimeInterval(-3))
        ]
        let allowedLinks: [ClipboardItem] = [
            makeManifestItem(type: .link, urlString: "http://example.com/a", plainText: "http://example.com/a", at: now.addingTimeInterval(-4)),
            makeManifestItem(type: .link, urlString: "HTTPS://example.com/b", plainText: "HTTPS://example.com/b", at: now.addingTimeInterval(-5)),
            makeManifestItem(type: .link, urlString: "ftp://files.example.com/c", plainText: "ftp://files.example.com/c", at: now.addingTimeInterval(-6)),
            makeManifestItem(type: .link, urlString: "ftps://files.example.com/d", plainText: "ftps://files.example.com/d", at: now.addingTimeInterval(-7)),
            makeManifestItem(type: .link, urlString: "mailto:info@example.com", plainText: "mailto:info@example.com", at: now.addingTimeInterval(-8)),
            makeManifestItem(type: .link, urlString: "tel:+15551234567", plainText: "tel:+15551234567", at: now.addingTimeInterval(-9)),
            makeManifestItem(type: .link, urlString: "sms:+15551234567", plainText: "sms:+15551234567", at: now.addingTimeInterval(-10))
        ]
        let disallowedEmails: [ClipboardItem] = [
            makeManifestItem(type: .email, urlString: "file:///etc/passwd", plainText: "alex@example.com", at: now.addingTimeInterval(-11)),
            makeManifestItem(type: .email, urlString: "https://evil.example/phish", plainText: "alex@example.com", at: now.addingTimeInterval(-12)),
            makeManifestItem(type: .email, urlString: "javascript:alert(1)", plainText: "alex@example.com", at: now.addingTimeInterval(-13))
        ]
        let allowedEmail = makeManifestItem(
            type: .email,
            urlString: "MAILTO:alex@example.com",
            plainText: "alex@example.com",
            at: now.addingTimeInterval(-14)
        )

        let allItems = disallowedLinks + allowedLinks + disallowedEmails + [allowedEmail]
        let manifestData = try JSONEncoder().encode(allItems)
        try BuferPrivateStorage.writeAtomically(
            manifestData,
            to: directory.appendingPathComponent("history.json", isDirectory: false)
        )

        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        viewModel.reloadItems()

        for item in disallowedLinks {
            viewModel.selectItem(item.id)
            viewModel.performOpenLink()
        }
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty)

        for item in disallowedEmails {
            viewModel.selectItem(item.id)
            viewModel.performComposeEmail()
        }
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty)

        for item in allowedLinks {
            viewModel.selectItem(item.id)
            viewModel.performOpenLink()
        }
        XCTAssertEqual(harness.urlOpener.openedURLs.count, allowedLinks.count)

        viewModel.selectItem(allowedEmail.id)
        viewModel.performComposeEmail()
        XCTAssertEqual(harness.urlOpener.openedURLs.last?.absoluteString, "MAILTO:alex@example.com")
    }

    @MainActor
    func testConfirmClearHistoryPurgesPreviewDirectoryFiles() async throws {
        let directory = try makeDirectory()
        let previewDirectory = directory.appendingPathComponent("bufer-preview", isDirectory: true)
        try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
        let recentPreview = previewDirectory.appendingPathComponent("recent.png")
        let stalePreview = previewDirectory.appendingPathComponent("stale.png")
        try Data("recent".utf8).write(to: recentPreview)
        try Data("stale".utf8).write(to: stalePreview)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-36 * 60 * 60)],
            ofItemAtPath: stalePreview.path
        )

        let annotator = SystemImageAnnotator(previewDirectoryURL: previewDirectory)
        let harness = try makeHarness(directory: directory, imageAnnotator: annotator)
        let viewModel = harness.viewModel
        _ = try recordText("Clear me", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()

        let clearedConfirm = await viewModel.confirmClearHistory()
        XCTAssertEqual(clearedConfirm, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentPreview.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stalePreview.path))
    }

    @MainActor
    func testPanelControllerFocusGuardEscPrecedenceAndRepeatSuppression() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let first = try recordText("Alpha", source: nil, at: date(10, 0), in: harness.store)
        let second = try recordText("Beta", source: nil, at: date(10, 1), in: harness.store)
        _ = (first, second)
        let controller = makeController(harness: harness)
        let vm = controller.viewModel
        vm.reloadItems()

        let focusBefore = vm.searchFocusRequestID
        vm.beginRename()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(vm.searchFocusRequestID, focusBefore)
        vm.cancelRename()

        vm.searchQuery = "Al"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 53, modifiers: []))
        XCTAssertEqual(vm.searchQuery, "")

        vm.toggleActionsMenu()
        vm.actionSearchQuery = "pin"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 53, modifiers: []))
        XCTAssertTrue(vm.isActionsMenuOpen)
        XCTAssertEqual(vm.actionSearchQuery, "")
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 53, modifiers: []))
        XCTAssertFalse(vm.isActionsMenuOpen)

        let countBefore = harness.store.itemCount
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: 7, modifiers: .control, isRepeat: true))
        XCTAssertEqual(harness.store.itemCount, countBefore)

        controller.show(previousApplication: nil)
        defer { controller.hide() }
        vm.beginRename()
        XCTAssertTrue(vm.suppressesAutoDismiss)
        let otherWindow = requestKeyStatusForAnotherWindow()
        defer { otherWindow.close() }
        XCTAssertFalse(controller.panel.isKeyWindow)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        try await waitForDeferredResignKeyDismissal()
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(vm.isRenameOverlayPresented)
        vm.cancelRename()
    }

    @MainActor
    func testTypingInSearchQueryTriggersZeroLinkPrefetchesAndZeroMediaCachePrunes() async throws {
        let directory = try makeDirectory()
        let fetcher = FakeLinkMetadataFetcher(
            result: LinkMetadataResult(pageTitle: "Fetched Title", previewImageData: nil, faviconData: nil)
        )
        let harness = try makeHarness(directory: directory, linkMetadataFetcher: fetcher)
        let viewModel = harness.viewModel

        for index in 1...10 {
            _ = try recordLink(
                "https://example.com/item-\(index)",
                source: textEditSource,
                at: date(14, index),
                in: harness.store
            )
        }
        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()

        let requestsAfterReload = fetcher.requestedURLs.count
        XCTAssertEqual(requestsAfterReload, HistoryViewModel.maxLinkMetadataPrefetchBatch)
        let pruneCountAfterReload = viewModel.mediaCachePruneCount
        XCTAssertGreaterThan(pruneCountAfterReload, 0)

        viewModel.searchQuery = "item"
        viewModel.searchQuery = "item-1"
        viewModel.searchQuery = "item-2"
        viewModel.searchQuery = "no-match-xyz"
        viewModel.searchQuery = ""
        viewModel.selectedFilter = .link
        viewModel.selectedFilter = .text
        viewModel.selectedFilter = .all
        await viewModel.flushPendingLinkMetadataFetches()

        XCTAssertEqual(fetcher.requestedURLs.count, requestsAfterReload)
        XCTAssertEqual(viewModel.mediaCachePruneCount, pruneCountAfterReload)
    }

    @MainActor
    func testEightFailedLinksDoNotStarveNinthLink() async throws {
        let directory = try makeDirectory()
        let fetcher = ConditionalLinkMetadataFetcher { urlString in
            if urlString.hasSuffix("/good-9") {
                return LinkMetadataResult(pageTitle: "Ninth Link Title", previewImageData: nil, faviconData: nil)
            }
            return nil
        }
        let harness = try makeHarness(directory: directory, linkMetadataFetcher: fetcher)
        let viewModel = harness.viewModel

        // Ninth link is older so the 8 failing links appear above it in newest-first order.
        let ninthLink = try recordLink("https://example.com/good-9", source: nil, at: date(13, 0), in: harness.store)
        for index in 1...8 {
            _ = try recordLink("https://example.com/fail-\(index)", source: nil, at: date(13, index), in: harness.store)
        }

        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(fetcher.requestedURLs.count, 8)
        XCTAssertNil(harness.store.items.first(where: { $0.id == ninthLink.id })?.linkMetadata)

        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()

        XCTAssertTrue(fetcher.requestedURLs.contains("https://example.com/good-9"))
        let updatedNinth = try XCTUnwrap(harness.store.items.first(where: { $0.id == ninthLink.id }))
        XCTAssertEqual(updatedNinth.linkMetadata?.pageTitle, "Ninth Link Title")
    }

    @MainActor
    func testLinkMetadataRetriesAfterFiveMinuteCooldownViaInjectedNow() async throws {
        let directory = try makeDirectory()
        var currentNow = dayDate(day: 19, hour: 15, minute: 0)
        let fetcher = ConditionalLinkMetadataFetcher(enabled: false) { urlString in
            LinkMetadataResult(pageTitle: "Online: \(urlString)", previewImageData: nil, faviconData: nil)
        }
        let harness = try makeHarness(
            directory: directory,
            linkMetadataFetcher: fetcher,
            nowProvider: { currentNow }
        )
        let viewModel = harness.viewModel

        let firstLink = try recordLink("https://example.com/offline-1", source: nil, at: date(14, 1), in: harness.store)
        let secondLink = try recordLink("https://example.com/offline-2", source: nil, at: date(14, 0), in: harness.store)

        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(fetcher.requestedURLs.count, 2)
        XCTAssertNil(viewModel.selectedItem?.linkMetadata)

        fetcher.isEnabled = true
        currentNow = currentNow.addingTimeInterval(HistoryViewModel.linkMetadataRetryCooldown - 1)
        viewModel.selectItem(secondLink.id)
        viewModel.prepareForPresentation(target: nil)
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(fetcher.requestedURLs.count, 2)

        currentNow = currentNow.addingTimeInterval(1)
        viewModel.selectItem(secondLink.id)
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(
            harness.store.items.first(where: { $0.id == secondLink.id })?.linkMetadata?.pageTitle,
            "Online: https://example.com/offline-2"
        )

        viewModel.prepareForPresentation(target: nil)
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(
            harness.store.items.first(where: { $0.id == firstLink.id })?.linkMetadata?.pageTitle,
            "Online: https://example.com/offline-1"
        )
    }

    @MainActor
    func testPartialLinkMetadataRetriesOnlyAfterCooldownAndStopsAtLimit() async throws {
        let directory = try makeDirectory()
        var currentNow = dayDate(day: 19, hour: 15, minute: 0)
        let fetcher = FakeLinkMetadataFetcher(
            result: LinkMetadataResult(
                pageTitle: "Partial",
                previewImageData: nil,
                faviconData: nil,
                hasTransientAssetFailure: true
            )
        )
        let viewModel = try makeHarness(
            directory: directory,
            linkMetadataFetcher: fetcher,
            nowProvider: { currentNow }
        ).viewModel
        _ = try recordLink("https://example.com/partial", source: nil, at: date(14, 0), in: viewModel.store)

        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(viewModel.selectedItem?.linkMetadata?.partialRetryCount, 1)

        currentNow = currentNow.addingTimeInterval(HistoryViewModel.linkMetadataRetryCooldown - 1)
        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(fetcher.requestedURLs.count, 1)

        // A relaunch forgets in-memory attempts but still honors the stored fetch date.
        let relaunched = try makeHarness(
            directory: directory,
            linkMetadataFetcher: fetcher,
            nowProvider: { currentNow }
        ).viewModel
        await relaunched.flushPendingLinkMetadataFetches()
        XCTAssertEqual(fetcher.requestedURLs.count, 1)

        for expectedCount in [2, 3, 3, 3] {
            currentNow = currentNow.addingTimeInterval(HistoryViewModel.linkMetadataRetryCooldown)
            viewModel.reloadItems()
            await viewModel.flushPendingLinkMetadataFetches()
            XCTAssertEqual(fetcher.requestedURLs.count, expectedCount)
            XCTAssertEqual(viewModel.selectedItem?.linkMetadata?.partialRetryCount, expectedCount)
        }
    }

    @MainActor
    func testPartialLinkMetadataRetryStillCapsWhenEmptyOrPageGoesOffline() async throws {
        let directory = try makeDirectory()
        var currentNow = dayDate(day: 19, hour: 16, minute: 0)
        let fetcher = ConditionalLinkMetadataFetcher(enabled: true) { _ in
            LinkMetadataResult(
                pageTitle: nil,
                previewImageData: nil,
                faviconData: nil,
                hasTransientAssetFailure: true
            )
        }
        let viewModel = try makeHarness(
            directory: directory,
            linkMetadataFetcher: fetcher,
            nowProvider: { currentNow }
        ).viewModel
        let link = try recordLink("https://example.com/empty-partial", source: nil, at: date(14, 0), in: viewModel.store)

        // First attempt: empty metadata + transient asset failure must still record partialRetryCount = 1.
        viewModel.reloadItems()
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(viewModel.selectedItem?.linkMetadata?.partialRetryCount, 1)

        // Subsequent attempts: page itself fails (returns nil). Retries must still advance to cap and stop.
        fetcher.isEnabled = false
        for expectedCount in [2, 3, 3] {
            currentNow = currentNow.addingTimeInterval(HistoryViewModel.linkMetadataRetryCooldown)
            viewModel.reloadItems()
            await viewModel.flushPendingLinkMetadataFetches()
            XCTAssertEqual(fetcher.requestedURLs.count, expectedCount)
            XCTAssertEqual(
                viewModel.store.items.first(where: { $0.id == link.id })?.linkMetadata?.partialRetryCount,
                expectedCount
            )
        }
    }

    @MainActor
    func testLinkMetadataConcurrencyStaysWithinCap() async throws {
        let directory = try makeDirectory()
        let gatedFetcher = ConcurrencyTrackingLinkMetadataFetcher()
        let harness = try makeHarness(directory: directory, linkMetadataFetcher: gatedFetcher)
        let viewModel = harness.viewModel

        var links: [ClipboardItem] = []
        for index in 1...10 {
            links.append(
                try recordLink("https://example.com/concurrent-\(index)", source: nil, at: date(13, index), in: harness.store)
            )
        }

        viewModel.reloadItems()
        await gatedFetcher.waitForActiveCount(HistoryViewModel.maxConcurrentLinkMetadataFetches)

        for link in links {
            viewModel.selectItem(link.id)
        }
        XCTAssertEqual(gatedFetcher.activeCount, HistoryViewModel.maxConcurrentLinkMetadataFetches)
        XCTAssertEqual(gatedFetcher.maxObservedConcurrency, HistoryViewModel.maxConcurrentLinkMetadataFetches)

        let firstBatch = gatedFetcher.inFlightURLs
        XCTAssertEqual(firstBatch.count, HistoryViewModel.maxConcurrentLinkMetadataFetches)
        for url in firstBatch {
            gatedFetcher.complete(url: url, title: "Title for \(url)")
        }
        await gatedFetcher.waitForTotalStarted(HistoryViewModel.maxLinkMetadataPrefetchBatch)
        XCTAssertLessThanOrEqual(gatedFetcher.maxObservedConcurrency, HistoryViewModel.maxConcurrentLinkMetadataFetches)

        for url in gatedFetcher.inFlightURLs {
            gatedFetcher.complete(url: url, title: "Title for \(url)")
        }
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertLessThanOrEqual(gatedFetcher.maxObservedConcurrency, HistoryViewModel.maxConcurrentLinkMetadataFetches)

        // Links 9 and 10 (oldest, indices 0 and 1 in `links`) were throttled earlier, not marked attempted, so selecting them now fetches them.
        viewModel.selectItem(links[0].id)
        await gatedFetcher.waitForStart(url: "https://example.com/concurrent-1")
        gatedFetcher.complete(url: "https://example.com/concurrent-1", title: "Recovered 1")
        await viewModel.flushPendingLinkMetadataFetches()
        XCTAssertEqual(
            harness.store.items.first(where: { $0.id == links[0].id })?.linkMetadata?.pageTitle,
            "Recovered 1"
        )
    }

    @MainActor
    func testDeleteRecentSnapshotsCountsOnOpenAndActionsMenuCachesWhileOpen() throws {
        let directory = try makeDirectory()
        let fixedNow = dayDate(day: 19, hour: 15, minute: 0)
        let harness = try makeHarness(directory: directory, trustInitially: false, nowProvider: { fixedNow })
        let viewModel = harness.viewModel

        XCTAssertEqual(viewModel.currentDate, fixedNow)
        XCTAssertEqual(viewModel.calendar, fixedCalendar())

        let within5m = try recordText("2 min ago", source: nil, at: fixedNow.addingTimeInterval(-2 * 60), in: harness.store)
        _ = try recordText("10 min ago", source: nil, at: fixedNow.addingTimeInterval(-10 * 60), in: harness.store)
        _ = try recordText("30 min ago", source: nil, at: fixedNow.addingTimeInterval(-30 * 60), in: harness.store)
        _ = try recordText("5 hours ago", source: nil, at: fixedNow.addingTimeInterval(-5 * 3600), in: harness.store)
        _ = try recordText("2 days ago", source: nil, at: fixedNow.addingTimeInterval(-48 * 3600), in: harness.store)
        let pinnedRecent = try recordText("Pinned recent", source: nil, at: fixedNow.addingTimeInterval(-60), in: harness.store)
        _ = try harness.store.togglePin(id: pinnedRecent.id, now: fixedNow)
        viewModel.reloadItems()

        viewModel.requestDeleteRecent()
        XCTAssertTrue(viewModel.isDeleteRecentPresented)
        for window in RecentDeleteWindow.allCases {
            XCTAssertEqual(
                viewModel.deleteRecentCount(for: window),
                viewModel.countRecentEntries(in: window)
            )
        }
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 1)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fifteenMinutes), 2)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .oneHour), 3)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .twentyFourHours), 4)

        _ = try recordText("Just arrived", source: nil, at: fixedNow, in: harness.store)
        viewModel.selectedDeleteRecentIndex = 1
        viewModel.selectedDeleteRecentIndex = 2
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 1)
        viewModel.cancelDeleteRecent()
        XCTAssertTrue(viewModel.deleteRecentCounts.isEmpty)

        viewModel.reloadItems()
        viewModel.selectItem(within5m.id)
        viewModel.toggleActionsMenu()
        XCTAssertTrue(viewModel.isActionsMenuOpen)

        let initialActions = viewModel.filteredActions
        XCTAssertFalse(initialActions.isEmpty)
        let buildsAfterFirstRead = viewModel.availableActionsBuildCount

        viewModel.selectedActionIndex = 1
        _ = viewModel.filteredActions
        viewModel.selectedActionIndex = 2
        _ = viewModel.availableActions
        viewModel.selectedActionIndex = 3
        _ = viewModel.filteredActions
        XCTAssertEqual(viewModel.availableActionsBuildCount, buildsAfterFirstRead)

        viewModel.actionSearchQuery = "pin"
        XCTAssertEqual(viewModel.filteredActions.map(\.kind), [.togglePin])
        XCTAssertEqual(viewModel.availableActionsBuildCount, buildsAfterFirstRead)

        viewModel.actionSearchQuery = ""
        harness.trust.trusted = true
        viewModel.refreshAccessibility()
        XCTAssertFalse(viewModel.availableActions.contains(where: { $0.kind == .enableAutoPaste }))
        XCTAssertEqual(viewModel.availableActionsBuildCount, buildsAfterFirstRead + 1)

        viewModel.selectItem(pinnedRecent.id)
        let togglePin = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == .togglePin }))
        XCTAssertEqual(togglePin.title, appLocalized("actions.unpin", fallback: "Unpin"))
        XCTAssertEqual(viewModel.availableActionsBuildCount, buildsAfterFirstRead + 2)
    }

    @MainActor
    func testDismissingEveryOverlayRestoresSearchFocus() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        _ = try recordText("Overlay focus target", source: nil, at: defaultNow.addingTimeInterval(-60), in: harness.store)
        viewModel.reloadItems()

        viewModel.toggleActionsMenu()
        XCTAssertEqual(viewModel.activeOverlay, .actionsMenu)
        var focusBefore = viewModel.searchFocusRequestID
        viewModel.toggleActionsMenu()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.toggleFilterMenu()
        XCTAssertEqual(viewModel.activeOverlay, .filterMenu)
        focusBefore = viewModel.searchFocusRequestID
        viewModel.toggleFilterMenu()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.toggleFilterMenu()
        focusBefore = viewModel.searchFocusRequestID
        viewModel.confirmFilterSelection()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.toggleFilterMenu()
        focusBefore = viewModel.searchFocusRequestID
        viewModel.selectFilter(.all)
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.toggleQuickLook()
        XCTAssertEqual(viewModel.activeOverlay, .quickLook)
        focusBefore = viewModel.searchFocusRequestID
        viewModel.toggleQuickLook()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.beginRename()
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        focusBefore = viewModel.searchFocusRequestID
        viewModel.cancelRename()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.beginEditContent()
        XCTAssertEqual(viewModel.activeOverlay, .editContent)
        focusBefore = viewModel.searchFocusRequestID
        viewModel.cancelEditContent()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        focusBefore = viewModel.searchFocusRequestID
        viewModel.cancelDeleteRecent()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.requestClearHistory()
        XCTAssertEqual(viewModel.activeOverlay, .clearConfirmation)
        focusBefore = viewModel.searchFocusRequestID
        viewModel.cancelClearHistory()
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)

        viewModel.toggleActionsMenu()
        let renameIndex = try XCTUnwrap(viewModel.filteredActions.firstIndex(where: { $0.kind == .rename }))
        viewModel.selectedActionIndex = renameIndex
        focusBefore = viewModel.searchFocusRequestID
        let ranRename = await viewModel.performSelectedMenuAction()
        XCTAssertTrue(ranRename)
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore)
        viewModel.cancelRename()
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)
    }

    @MainActor
    func testQuickLookAndActionsMenuResetWhenItemsDisappearOnReload() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let onlyItem = try recordText("Ephemeral entry", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(onlyItem.id)

        viewModel.toggleQuickLook()
        XCTAssertEqual(viewModel.activeOverlay, .quickLook)
        let focusBeforeQuickLookEvict = viewModel.searchFocusRequestID

        _ = try harness.store.delete(id: onlyItem.id)
        viewModel.reloadItems()

        XCTAssertNil(viewModel.selectedItem)
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertFalse(viewModel.isQuickLookPresented)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeQuickLookEvict + 1)

        let secondItem = try recordText("Another ephemeral", source: nil, at: date(14, 5), in: harness.store)
        viewModel.reloadItems()
        viewModel.toggleActionsMenu()
        XCTAssertEqual(viewModel.activeOverlay, .actionsMenu)
        let focusBeforeActionsEvict = viewModel.searchFocusRequestID

        _ = try harness.store.delete(id: secondItem.id)
        viewModel.reloadItems()

        XCTAssertFalse(viewModel.hasAvailableActions)
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeActionsEvict + 1)
    }

    private func replaceHistoryFileWithDirectoryToFailWrites(at historyURL: URL) throws {
        try FileManager.default.removeItem(at: historyURL)
        try FileManager.default.createDirectory(at: historyURL, withIntermediateDirectories: false)
    }

    @MainActor
    func testConfirmRenameAndEditPreserveOverlayAndDraftOnStorageErrorAndOversizedText() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let richItem = try record(
            PasteboardSnapshot(
                plainText: "Original rich text",
                rtfData: Data("{\\rtf1\\ansi Original rich text}".utf8),
                pasteboardTypes: ["public.utf8-plain-text", "public.rtf"]
            ),
            at: date(14, 0),
            in: harness.store
        )
        viewModel.reloadItems()
        viewModel.selectItem(richItem.id)

        viewModel.beginEditContent()
        XCTAssertEqual(viewModel.activeOverlay, .editContent)
        XCTAssertNotNil(viewModel.editingItem?.richText)
        let oversizedDraft = String(repeating: "x", count: BuferConstants.maxTextPayloadBytes + 1)
        viewModel.editDraft = oversizedDraft
        let focusBeforeOversized = viewModel.searchFocusRequestID

        let editRejected1 = await viewModel.confirmEditContent()
        XCTAssertFalse(editRejected1)
        XCTAssertEqual(viewModel.activeOverlay, .editContent)
        XCTAssertEqual(viewModel.editDraft, oversizedDraft)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeOversized)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.edit.tooLarge", fallback: "Text is too large: 2 MB max")
        )

        let historyURL = BuferConstants.historyFileURL(in: directory)
        try replaceHistoryFileWithDirectoryToFailWrites(at: historyURL)

        viewModel.editDraft = "Edited draft awaiting disk"
        let editRejected2 = await viewModel.confirmEditContent()
        XCTAssertFalse(editRejected2)
        XCTAssertEqual(viewModel.activeOverlay, .editContent)
        XCTAssertEqual(viewModel.editDraft, "Edited draft awaiting disk")
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.storageError", fallback: "Couldn't update history on disk")
        )

        try FileManager.default.removeItem(at: historyURL)
        let editAccepted = await viewModel.confirmEditContent()
        XCTAssertTrue(editAccepted)
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.selectedItem?.plainText, "Edited draft awaiting disk")

        viewModel.beginRename()
        viewModel.renameDraft = "Unsaved Title Draft"
        try replaceHistoryFileWithDirectoryToFailWrites(at: historyURL)
        let focusBeforeFailedRename = viewModel.searchFocusRequestID

        let renameRejected = await viewModel.confirmRename()
        XCTAssertFalse(renameRejected)
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        XCTAssertEqual(viewModel.renameDraft, "Unsaved Title Draft")
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeFailedRename)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.storageError", fallback: "Couldn't update history on disk")
        )

        try FileManager.default.removeItem(at: historyURL)
        let renameAccepted = await viewModel.confirmRename()
        XCTAssertTrue(renameAccepted)
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.selectedItem?.customTitle, "Unsaved Title Draft")
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeFailedRename + 1)
    }

    @MainActor
    func testEvictedRenameAndEditTargetsDismissOverlayWithBannerOnReload() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        let first = try recordText("First target", source: nil, at: date(14, 0), in: harness.store)
        let second = try recordText("Second target", source: nil, at: date(13, 0), in: harness.store)
        let keeper = try recordText("Keeper", source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(first.id)
        viewModel.beginRename()
        viewModel.renameDraft = "Draft for evicted item"
        let focusBeforeRenameEvict = viewModel.searchFocusRequestID
        _ = try harness.store.delete(id: first.id)
        viewModel.reloadItems()

        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeRenameEvict + 1)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.entryRemoved", fallback: "Entry is no longer in history")
        )

        viewModel.clearStatusBanner()
        viewModel.selectItem(second.id)
        viewModel.beginEditContent()
        viewModel.editDraft = "Draft edit for evicted item"
        let focusBeforeEditEvict = viewModel.searchFocusRequestID
        _ = try harness.store.delete(id: second.id)
        viewModel.reloadItems()

        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBeforeEditEvict + 1)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.entryRemoved", fallback: "Entry is no longer in history")
        )
        XCTAssertEqual(viewModel.flatItems.map(\.id), [keeper.id])
    }

    @MainActor
    func testDeleteRecentKeyboardTokenDisabledWindowsAndCountBanner() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        // One item 20 minutes ago (0 in 5m/15m, 1 in 1h/24h), one item 2 hours ago (in 24h), one pinned 1 minute ago
        let pinnedRecent = try recordText("Pinned recent", source: nil, at: defaultNow.addingTimeInterval(-60), in: harness.store)
        _ = try harness.store.togglePin(id: pinnedRecent.id, now: defaultNow)
        let twentyMinsAgo = try recordText("Twenty mins ago", source: nil, at: defaultNow.addingTimeInterval(-20 * 60), in: harness.store)
        let twoHoursAgo = try recordText("Two hours ago", source: nil, at: defaultNow.addingTimeInterval(-2 * 3600), in: harness.store)
        viewModel.reloadItems()

        XCTAssertEqual(viewModel.countRecentEntries(in: .fiveMinutes), 0)
        XCTAssertEqual(viewModel.countRecentEntries(in: .fifteenMinutes), 0)
        XCTAssertEqual(viewModel.countRecentEntries(in: .oneHour), 1)
        XCTAssertEqual(viewModel.countRecentEntries(in: .twentyFourHours), 2)

        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 2)

        let tokenBefore = viewModel.deleteRecentKeyboardScrollToken
        viewModel.moveDeleteRecentSelection(delta: -1)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 2)
        XCTAssertEqual(viewModel.deleteRecentKeyboardScrollToken, tokenBefore + 1)

        viewModel.moveDeleteRecentSelection(delta: 1)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 3)
        XCTAssertEqual(viewModel.deleteRecentKeyboardScrollToken, tokenBefore + 2)

        viewModel.moveDeleteRecentSelection(delta: -1)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 2)
        XCTAssertEqual(viewModel.deleteRecentKeyboardScrollToken, tokenBefore + 3)

        let removedOne = await viewModel.confirmSelectedDeleteRecent()
        XCTAssertEqual(removedOne, 1)
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.deleteRecent.removedOne", fallback: "Removed 1 entry")
        )
        XCTAssertEqual(viewModel.flatItems.map(\.id), [pinnedRecent.id, twoHoursAgo.id])
        _ = twentyMinsAgo

        _ = try recordText("Fresh entry", source: nil, at: defaultNow.addingTimeInterval(-30), in: harness.store)
        viewModel.reloadItems()
        viewModel.clearStatusBanner()
        viewModel.requestDeleteRecent()
        let removedTwo = await viewModel.confirmDeleteRecent(.twentyFourHours)
        XCTAssertEqual(removedTwo, 2)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            String(format: appLocalized("status.deleteRecent.removedCount", fallback: "Removed %d entries"), 2)
        )
        XCTAssertEqual(viewModel.flatItems.map(\.id), [pinnedRecent.id])

        viewModel.clearStatusBanner()
        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        let removedNone = await viewModel.confirmSelectedDeleteRecent()
        XCTAssertEqual(removedNone, 0)
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        XCTAssertNil(viewModel.statusBannerMessage)
        viewModel.cancelDeleteRecent()
        XCTAssertNil(viewModel.activeOverlay)
    }

    @MainActor
    func testActionsMenuMatchesEnglishKeywordsRegardlessOfLocale() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel

        let textItem = try recordText("Sample text", source: nil, at: date(14, 0), in: harness.store)
        let imageItem = try recordImage(width: 32, height: 24, source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(textItem.id)
        viewModel.toggleActionsMenu()

        let textQueries: [(query: String, expectedKind: HistoryActionKind)] = [
            ("plain", .pasteWithoutFormatting),
            ("pin", .togglePin),
            ("rename", .rename),
            ("edit", .editContent),
            ("delete", .delete)
        ]
        for (query, expectedKind) in textQueries {
            viewModel.actionSearchQuery = query
            let matchedKinds = viewModel.filteredActions.map(\.kind)
            XCTAssertTrue(
                matchedKinds.contains(expectedKind),
                "Expected query '\(query)' to match \(expectedKind), got \(matchedKinds)"
            )
            let action = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == expectedKind }))
            XCTAssertTrue(
                action.searchKeywords.contains { $0.localizedStandardContains(query) },
                "Expected \(expectedKind) searchKeywords to include English alias '\(query)'"
            )
        }

        viewModel.selectItem(imageItem.id)
        let imageQueries: [(query: String, expectedKind: HistoryActionKind)] = [
            ("ocr", .copyTextFromImage),
            ("qr", .copyTextFromQRCode),
            ("png", .pasteAsPNG)
        ]
        for (query, expectedKind) in imageQueries {
            viewModel.actionSearchQuery = query
            let matchedKinds = viewModel.filteredActions.map(\.kind)
            XCTAssertTrue(
                matchedKinds.contains(expectedKind),
                "Expected query '\(query)' to match \(expectedKind), got \(matchedKinds)"
            )
            let action = try XCTUnwrap(viewModel.availableActions.first(where: { $0.kind == expectedKind }))
            XCTAssertTrue(
                action.searchKeywords.contains { $0.localizedStandardContains(query) },
                "Expected \(expectedKind) searchKeywords to include English alias '\(query)'"
            )
        }
    }

    @MainActor
    func testStatusBannersOnPasteFailureAndModifierTimeoutCancel() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))

        let textItem = try recordText("Hello", source: nil, at: date(14, 0), in: harness.store)
        let imageItem = try recordImage(width: 20, height: 20, source: nil, at: date(13, 0), in: harness.store)
        let colorItem = try recordColor("#112233", source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()

        let expectedFailed = appLocalized("status.paste.failed", fallback: "Couldn't copy to clipboard")
        harness.writer.shouldFailWrite = true

        viewModel.selectItem(textItem.id)
        let primaryFailed = await viewModel.performPrimaryAction()
        XCTAssertEqual(primaryFailed, .failed)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedFailed)

        viewModel.clearStatusBanner()
        let plainFailed = await viewModel.performPasteWithoutFormatting()
        XCTAssertEqual(plainFailed, .failed)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedFailed)

        viewModel.clearStatusBanner()
        let copyFailed = await viewModel.performCopy()
        XCTAssertEqual(copyFailed, .failed)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedFailed)

        viewModel.clearStatusBanner()
        let keepOpenFailed = await viewModel.performPasteAndKeepOpen()
        XCTAssertEqual(keepOpenFailed, .failed)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedFailed)

        viewModel.selectItem(imageItem.id)
        viewModel.clearStatusBanner()
        let pngFailed = await viewModel.performPasteAsPNG()
        XCTAssertEqual(pngFailed, .failed)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedFailed)

        viewModel.selectItem(colorItem.id)
        viewModel.clearStatusBanner()
        let colorFailed = await viewModel.performCopyColorFormat(.hex)
        XCTAssertEqual(colorFailed, .failed)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedFailed)

        harness.writer.shouldFailWrite = false
        harness.modifierChecker.hasHeldModifiers = true
        viewModel.selectItem(textItem.id)
        viewModel.clearStatusBanner()
        let cancelledOutcome = await viewModel.performPasteAndKeepOpen()
        XCTAssertEqual(cancelledOutcome, .cancelled)
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.paste.copiedManual", fallback: "Copied — paste with ⌘V")
        )
    }

    @MainActor
    func testCopyAndPasteKeepOpenSurfaceStorageErrorWhenMarkCopiedFails() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Notes"))
        let item = try recordText("Storage failure item", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)
        try replaceHistoryFileWithDirectoryToFailWrites(
            at: BuferConstants.historyFileURL(in: directory)
        )
        let expectedStorageError = appLocalized(
            "status.storageError",
            fallback: "Couldn't update history on disk"
        )

        let copyOutcome = await viewModel.performCopy()
        XCTAssertEqual(copyOutcome, .copiedOnly)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Storage failure item")
        XCTAssertEqual(viewModel.statusBannerMessage, expectedStorageError)

        viewModel.clearStatusBanner()
        let keepOpenOutcome = await viewModel.performPasteAndKeepOpen()
        XCTAssertEqual(keepOpenOutcome, .copiedOnly)
        XCTAssertEqual(harness.writer.payloads.count, 2)
        XCTAssertEqual(harness.writer.payloads.last?.plainText, "Storage failure item")
        XCTAssertEqual(viewModel.statusBannerMessage, expectedStorageError)
    }

    @MainActor
    func testHiddenPanelStorageErrorResurfacesOnNextPresentationOnce() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let viewModel = harness.viewModel
        let item = try recordText("Hidden storage error item", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)
        try replaceHistoryFileWithDirectoryToFailWrites(
            at: BuferConstants.historyFileURL(in: directory)
        )
        let expectedStorageError = appLocalized(
            "status.storageError",
            fallback: "Couldn't update history on disk"
        )

        let copyOutcome = await viewModel.performCopy()
        XCTAssertEqual(copyOutcome, .copiedOnly)
        viewModel.prepareForPresentation(target: nil)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedStorageError)
        viewModel.prepareForPresentation(target: nil)
        XCTAssertNil(viewModel.statusBannerMessage)

        viewModel.selectItem(item.id)
        let primaryOutcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(primaryOutcome, .copiedOnly)
        viewModel.prepareForPresentation(target: nil)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedStorageError)
        viewModel.prepareForPresentation(target: nil)
        XCTAssertNil(viewModel.statusBannerMessage)
    }

    @MainActor
    func testDeletedFileItemBlocksPasteCopyRevealAndShareWithMissingFileBanner() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(TargetApplication(processIdentifier: 4242, localizedName: "Finder"))

        let missingItem = try recordFile(named: "vanished.txt", in: directory, at: date(14, 0), store: harness.store)
        let missingPath = try XCTUnwrap(missingItem.files.first?.path)
        try FileManager.default.removeItem(atPath: missingPath)

        let survivingURL = directory.appendingPathComponent("kept.txt")
        let removedURL = directory.appendingPathComponent("gone.txt")
        try Data("kept".utf8).write(to: survivingURL)
        try Data("gone".utf8).write(to: removedURL)
        let partialItem = try record(
            PasteboardSnapshot(fileURLs: [removedURL, survivingURL], pasteboardTypes: ["public.file-url"]),
            at: date(13, 0),
            in: harness.store
        )
        try FileManager.default.removeItem(at: removedURL)

        viewModel.reloadItems()
        viewModel.selectItem(missingItem.id)
        let expectedMissing = appLocalized("status.file.missing", fallback: "File no longer exists")

        let primaryOutcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(primaryOutcome, .failed)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedMissing)

        viewModel.clearStatusBanner()
        let keepOpenOutcome = await viewModel.performPasteAndKeepOpen()
        XCTAssertEqual(keepOpenOutcome, .failed)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedMissing)

        viewModel.clearStatusBanner()
        let copyOutcome = await viewModel.performCopy()
        XCTAssertEqual(copyOutcome, .failed)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedMissing)

        viewModel.clearStatusBanner()
        let plainOutcome = await viewModel.performPasteWithoutFormatting()
        XCTAssertEqual(plainOutcome, .failed)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedMissing)

        viewModel.clearStatusBanner()
        viewModel.performRevealInFinder()
        XCTAssertTrue(harness.fileRevealer.revealed.isEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedMissing)

        viewModel.clearStatusBanner()
        XCTAssertFalse(viewModel.performShare())
        XCTAssertTrue(harness.itemSharer.sharedBatches.isEmpty)
        XCTAssertEqual(viewModel.statusBannerMessage, expectedMissing)

        viewModel.selectItem(partialItem.id)
        viewModel.clearStatusBanner()
        viewModel.performRevealInFinder()
        XCTAssertEqual(harness.fileRevealer.revealed, [[survivingURL]])
        XCTAssertNil(viewModel.statusBannerMessage)
    }

    @MainActor
    func testActionFailureBannersForLinkEmailShareAnnotateAndImageSave() throws {
        let directory = try makeDirectory()
        let failingURLOpener = TestURLOpener(shouldSucceed: false)
        let imageSaver = FakeImageSaver(result: .cancelled)
        let imageAnnotator = FakeImageAnnotator(shouldSucceed: false)
        let itemSharer = FakeItemSharer(shouldSucceed: false)
        let harness = try makeHarness(
            directory: directory,
            urlOpener: failingURLOpener,
            imageSaver: imageSaver,
            imageAnnotator: imageAnnotator,
            itemSharer: itemSharer
        )
        let viewModel = harness.viewModel

        let link = try recordLink("https://example.com/fail", source: nil, at: date(14, 0), in: harness.store)
        let email = try recordText("fail@example.com", source: nil, at: date(13, 50), in: harness.store)
        let image = try recordImage(width: 24, height: 24, source: nil, at: date(13, 40), in: harness.store)
        let text = try recordText("Share failure", source: nil, at: date(13, 30), in: harness.store)
        viewModel.reloadItems()

        viewModel.selectItem(link.id)
        viewModel.performOpenLink()
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.openLink.failed", fallback: "Couldn't open link")
        )

        viewModel.selectItem(email.id)
        viewModel.clearStatusBanner()
        viewModel.performComposeEmail()
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.composeEmail.failed", fallback: "Couldn't open mail app")
        )

        viewModel.selectItem(text.id)
        viewModel.clearStatusBanner()
        XCTAssertFalse(viewModel.performShare())
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.share.failed", fallback: "Couldn't share item")
        )

        viewModel.selectItem(image.id)
        viewModel.clearStatusBanner()
        XCTAssertFalse(viewModel.performAnnotateInPreview())
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.annotate.failed", fallback: "Couldn't open image in Preview")
        )

        viewModel.clearStatusBanner()
        imageSaver.result = .cancelled
        XCTAssertFalse(viewModel.performSaveImage())
        XCTAssertNil(viewModel.statusBannerMessage)

        imageSaver.result = .failed
        XCTAssertFalse(viewModel.performSaveImage())
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.image.saveFailed", fallback: "Couldn't save image")
        )

        imageSaver.result = .saved
        XCTAssertTrue(viewModel.performSaveImage())
        XCTAssertEqual(
            viewModel.statusBannerMessage,
            appLocalized("status.image.saved", fallback: "Image saved")
        )
    }

    @MainActor
    func testSystemImageSaverSanitizesSuggestedName() {
        let sanitized = SystemImageSaver.sanitizedSuggestedName("Q4/2026: Report/Final")
        XCTAssertFalse(sanitized.contains("/"))
        XCTAssertFalse(sanitized.contains(":"))
        XCTAssertEqual(sanitized, "Q4-2026- Report-Final.png")

        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName("shot/1:2.png"), "shot-1-2.png")
        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName("shot/1:2.PNG"), "shot-1-2.png")
        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName("Скрин 12:30/вечер"), "Скрин 12-30-вечер.png")
        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName("///:::"), "Bufer-Image.png")
        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName("   "), "Bufer-Image.png")
        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName(".png"), "Bufer-Image.png")
        XCTAssertEqual(SystemImageSaver.sanitizedSuggestedName("..hidden/name:1"), "hidden-name-1.png")
    }

    @MainActor
    func testSharePickerAndSavePanelDismissReconcileFocusAndVisibility() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        _ = try recordImage(width: 24, height: 24, source: nil, at: date(14, 0), in: harness.store)

        var appIsActive = false
        var sawSavePanelPresentedDuringSave = false
        var sawSuppressesAutoDismissDuringSave = false
        var controllerRef: ClipboardPanelController?
        let observerSaver = ClosureImageSaver {
            sawSavePanelPresentedDuringSave = controllerRef?.viewModel.isSavePanelPresented ?? false
            sawSuppressesAutoDismissDuringSave = controllerRef?.viewModel.suppressesAutoDismiss ?? false
            return .cancelled
        }

        let controller = makeController(
            harness: harness,
            imageSaver: observerSaver,
            isAppActive: { appIsActive }
        )
        controllerRef = controller
        defer { controller.hide() }

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        controller.viewModel.isSharePickerPresented = true
        appIsActive = false
        controller.handleSharePickerDismissed(choseService: false)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.viewModel.isSharePickerPresented)

        controller.show(previousApplication: nil)
        controller.viewModel.isSharePickerPresented = true
        appIsActive = true
        let shareFocusBefore = controller.viewModel.searchFocusRequestID
        let shareGenBefore = controller.presentationGeneration
        controller.handleSharePickerDismissed(choseService: false)
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.viewModel.isSharePickerPresented)
        XCTAssertGreaterThan(controller.viewModel.searchFocusRequestID, shareFocusBefore)
        XCTAssertGreaterThan(controller.presentationGeneration, shareGenBefore)

        controller.viewModel.isSharePickerPresented = true
        controller.handleSharePickerDismissed(choseService: true)
        XCTAssertFalse(controller.isVisible)

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        appIsActive = false
        XCTAssertFalse(controller.viewModel.performSaveImage())
        XCTAssertTrue(sawSavePanelPresentedDuringSave)
        XCTAssertTrue(sawSuppressesAutoDismissDuringSave)
        XCTAssertFalse(controller.viewModel.isSavePanelPresented)
        XCTAssertFalse(controller.isVisible)

        controller.show(previousApplication: nil)
        appIsActive = true
        let saveFocusBefore = controller.viewModel.searchFocusRequestID
        let saveGenBefore = controller.presentationGeneration
        XCTAssertFalse(controller.viewModel.performSaveImage())
        XCTAssertFalse(controller.viewModel.isSavePanelPresented)
        XCTAssertTrue(controller.isVisible)
        XCTAssertGreaterThan(controller.viewModel.searchFocusRequestID, saveFocusBefore)
        XCTAssertGreaterThan(controller.presentationGeneration, saveGenBefore)
    }

    @MainActor
    func testReappearPreservingStateDropsTerminatedTargetAndRefreshesAccessibilityAndFocus() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        _ = try recordText("Keep me", source: nil, at: date(14, 0), in: harness.store)

        let controller = makeController(harness: harness)
        defer { controller.hide() }

        let targetApp = StubRunningApplication(
            pid: 4242,
            bundleID: "com.apple.Notes",
            name: "Notes",
            terminated: false
        )

        controller.show(previousApplication: targetApp)
        controller.viewModel.searchQuery = "Keep"
        XCTAssertEqual(controller.viewModel.targetAppName, "Notes")
        XCTAssertFalse(controller.viewModel.isAccessibilityGranted)

        controller.hide(restoreFocus: false)
        harness.trust.trusted = true
        let focusBeforeAlive = controller.viewModel.searchFocusRequestID
        controller.reappearPreservingState()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.viewModel.searchQuery, "Keep")
        XCTAssertEqual(controller.viewModel.targetAppName, "Notes")
        XCTAssertTrue(controller.viewModel.isAccessibilityGranted)
        XCTAssertGreaterThan(controller.viewModel.searchFocusRequestID, focusBeforeAlive)

        controller.hide(restoreFocus: false)
        targetApp.stubIsTerminated = true
        harness.trust.trusted = false
        let focusBeforeTerminated = controller.viewModel.searchFocusRequestID
        controller.reappearPreservingState()
        XCTAssertTrue(controller.isVisible)
        XCTAssertNil(controller.viewModel.targetApplication)
        XCTAssertNil(controller.viewModel.targetAppName)
        XCTAssertFalse(controller.viewModel.isAccessibilityGranted)
        XCTAssertGreaterThan(controller.viewModel.searchFocusRequestID, focusBeforeTerminated)
    }

    @MainActor
    func testStaleResignKeyTaskDoesNotHideFreshShow() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let controller = makeController(harness: harness)
        defer { controller.hide() }

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        let firstGeneration = controller.presentationGeneration

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(controller.isVisible, "Resign-key dismissal must be deferred")
        controller.show(previousApplication: nil)
        XCTAssertGreaterThan(controller.presentationGeneration, firstGeneration)

        await Task.yield()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(controller.isVisible)
    }

    @MainActor
    func testNonDragMovePreservesSavedOriginAndDoubleClickResetsToCenter() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        var persistedOrigins: [PanelOrigin?] = []
        let disconnectedOrigin = PanelOrigin(x: 18_000, y: 18_000)

        let controller = makeController(
            harness: harness,
            initialPanelOrigin: disconnectedOrigin,
            onPanelOriginChanged: { origin in
                persistedOrigins.append(origin)
            }
        )
        defer { controller.hide() }

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.savedPanelOrigin, disconnectedOrigin)
        XCTAssertNotEqual(
            PanelOrigin(
                x: Double(controller.panelFrame.origin.x.rounded()),
                y: Double(controller.panelFrame.origin.y.rounded())
            ),
            disconnectedOrigin
        )

        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification))
        XCTAssertEqual(controller.savedPanelOrigin, disconnectedOrigin)
        XCTAssertTrue(persistedOrigins.isEmpty)

        controller.recordMovedOrigin(NSPoint(x: 245, y: 310))
        XCTAssertEqual(controller.savedPanelOrigin, PanelOrigin(x: 245, y: 310))
        controller.resetPanelOriginToCenter()
        XCTAssertNil(controller.savedPanelOrigin)
        XCTAssertEqual(persistedOrigins, [nil])

        controller.hide(restoreFocus: false)
        XCTAssertEqual(persistedOrigins, [nil])

        let panel = ClipboardHistoryPanel(size: ClipboardPanelController.panelSize)
        var resetRequests = 0
        panel.onResetOriginRequested = {
            resetRequests += 1
        }
        let dragView = WindowDragArea.DragNSView(frame: NSRect(origin: .zero, size: NSSize(width: 200, height: 40)))
        panel.contentView?.addSubview(dragView)
        let doubleClick = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 2,
                pressure: 1
            )
        )
        dragView.mouseDown(with: doubleClick)
        XCTAssertEqual(resetRequests, 1)
    }

    @MainActor
    func testWindowServerDragRecordsMovedOriginDuringDragAndPostReleaseGraceThenIgnoresStaleMoves() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        var persistedOrigins: [PanelOrigin?] = []
        var pressedButtons = 0
        var uptime: TimeInterval = 100.0

        let controller = makeController(
            harness: harness,
            onPanelOriginChanged: { origin in
                persistedOrigins.append(origin)
            }
        )
        defer { controller.hide() }

        controller.panel.pressedMouseButtonsProvider = { pressedButtons }
        controller.panel.uptimeProvider = { uptime }

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        XCTAssertNil(controller.savedPanelOrigin)

        pressedButtons = 1
        controller.panel.noteWindowServerDragStarted()

        let duringDragOrigin = NSPoint(x: 320, y: 240)
        controller.panel.setFrameOrigin(duringDragOrigin)
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification))
        XCTAssertEqual(controller.savedPanelOrigin, PanelOrigin(x: 320, y: 240))

        pressedButtons = 0
        uptime += 0.05
        let finalDragOrigin = NSPoint(x: 365, y: 275)
        controller.panel.setFrameOrigin(finalDragOrigin)
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification))
        XCTAssertEqual(controller.savedPanelOrigin, PanelOrigin(x: 365, y: 275))

        uptime += ClipboardHistoryPanel.postDragMoveGraceInterval + 0.5
        controller.panel.setFrameOrigin(NSPoint(x: 10, y: 10))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification))
        XCTAssertEqual(controller.savedPanelOrigin, PanelOrigin(x: 365, y: 275))

        controller.hide(restoreFocus: false)
        XCTAssertEqual(persistedOrigins, [PanelOrigin(x: 365, y: 275)])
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

        editor.setSelectedRange(NSRange(location: 2, length: 0))
        SingleLineSearchField.applyFocus(to: field, in: window, selectAll: true)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 6))
    }

    @MainActor
    func testCommandDigitSupportsAZERTYKeypadAndSuppressesRepeat() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = makeController(harness: harness)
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
        let controller = makeController(harness: harness)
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

        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
        XCTAssertTrue(controller.viewModel.isActionsMenuOpen)
        await Task.yield()
        XCTAssertTrue(harness.writer.payloads.isEmpty)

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
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let vm = controller.viewModel

        _ = try recordText("Plain text", source: nil, at: date(14, 0), in: harness.store)
        _ = try recordLink("https://example.com", source: nil, at: date(13, 0), in: harness.store)
        vm.reloadItems()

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

        let linkFilterIndex = try XCTUnwrap(ClipboardFilterType.allCases.firstIndex(of: .link))
        for _ in 0..<linkFilterIndex {
            XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_N), modifiers: .control))
        }
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: [], isRepeat: true))
        XCTAssertTrue(vm.isFilterMenuOpen)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Space), modifiers: []))
        XCTAssertFalse(vm.isFilterMenuOpen)
        XCTAssertEqual(vm.selectedFilter, .link)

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
    func testOverlayKeyHandlersPassThroughMenuShortcutsAndQuickLookNavigation() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let vm = controller.viewModel
        _ = try recordText("Overlay item", source: nil, at: date(14, 0), in: harness.store)
        vm.reloadItems()

        let menuShortcuts: [(UInt16, NSEvent.ModifierFlags)] = [
            (UInt16(kVK_ANSI_Q), .command),
            (UInt16(kVK_ANSI_Comma), .command)
        ]
        for overlay: HistoryOverlay in [.clearConfirmation, .deleteRecent, .filterMenu, .quickLook] {
            vm.activeOverlay = overlay
            for (keyCode, modifiers) in menuShortcuts {
                XCTAssertFalse(
                    controller.handlePanelKeyDown(keyCode: keyCode, modifiers: modifiers),
                    "Expected menu shortcut to pass through in \(overlay)"
                )
            }
        }

        vm.activeOverlay = .quickLook
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_UpArrow), modifiers: []))
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))

        vm.activeOverlay = .filterMenu
        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_A),
                modifiers: [],
                charactersIgnoringModifiers: "a"
            )
        )
        XCTAssertTrue(vm.isFilterMenuOpen)
    }

    @MainActor
    func testQuickLookDoesNotPassEditShortcutsThroughToSearchField() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let vm = controller.viewModel
        let item = try recordText("Quick look item", source: nil, at: date(14, 0), in: harness.store)
        vm.reloadItems()
        vm.selectItem(item.id)
        vm.activeOverlay = .quickLook

        let searchField = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        searchField.setAccessibilityIdentifier("history.searchField")
        controller.panel.contentView?.addSubview(searchField)
        defer { searchField.removeFromSuperview() }
        XCTAssertTrue(controller.panel.makeFirstResponder(searchField))
        XCTAssertTrue(controller.panel.firstResponder is NSTextView)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: .command))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command))
    }

    @MainActor
    func testCommandWClosesPanelAcrossOverlaysWhileMenuShortcutsPassThrough() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let vm = controller.viewModel
        _ = try recordText("Overlay item", source: nil, at: date(14, 0), in: harness.store)
        vm.reloadItems()

        func makeEvent(
            _ keyCode: UInt16,
            _ character: String,
            modifiers: NSEvent.ModifierFlags,
            isRepeat: Bool = false
        ) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: controller.panel.windowNumber,
                    context: nil,
                    characters: character,
                    charactersIgnoringModifiers: character,
                    isARepeat: isRepeat,
                    keyCode: keyCode
                )
            )
        }

        for overlay: HistoryOverlay in [.clearConfirmation, .deleteRecent, .filterMenu, .quickLook] {
            controller.show(previousApplication: nil)
            XCTAssertTrue(controller.isVisible)
            vm.activeOverlay = overlay

            let commandQ = try makeEvent(UInt16(kVK_ANSI_Q), "q", modifiers: .command)
            XCTAssertTrue(controller.handleKeyDown(commandQ) === commandQ, "⌘Q should pass through in \(overlay)")
            XCTAssertTrue(controller.isVisible)

            let commandComma = try makeEvent(UInt16(kVK_ANSI_Comma), ",", modifiers: .command)
            XCTAssertTrue(
                controller.handleKeyDown(commandComma) === commandComma,
                "⌘, should pass through in \(overlay)"
            )
            XCTAssertTrue(controller.isVisible)

            let repeatW = try makeEvent(UInt16(kVK_ANSI_W), "w", modifiers: .command, isRepeat: true)
            XCTAssertNil(controller.handleKeyDown(repeatW))
            XCTAssertTrue(controller.isVisible)

            let commandW = try makeEvent(UInt16(kVK_ANSI_W), "w", modifiers: .command)
            XCTAssertNil(controller.handleKeyDown(commandW))
            XCTAssertFalse(controller.isVisible, "⌘W should close the panel in \(overlay)")
        }
    }

    @MainActor
    func testFourStepEscapeCascadeAndStandardMacOSNavigationShortcuts() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = makeController(harness: harness)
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

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_N), modifiers: .control))
        XCTAssertEqual(vm.selectedItemID, items[1].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: .control))
        XCTAssertEqual(vm.selectedItemID, items[0].id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_PageDown), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, items[10].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_PageDown), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, items[14].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_PageUp), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, items[4].id)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: .command))
        XCTAssertEqual(vm.selectedItemID, items[14].id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_UpArrow), modifiers: .command))
        XCTAssertEqual(vm.selectedItemID, items[0].id)

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        vm.selectedFilter = .text
        vm.searchQuery = "Entry 1"
        vm.toggleQuickLook()
        XCTAssertEqual(vm.activeOverlay, .quickLook)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(vm.searchQuery, "Entry 1")
        XCTAssertEqual(vm.selectedFilter, .text)
        XCTAssertTrue(controller.isVisible)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertEqual(vm.searchQuery, "")
        XCTAssertEqual(vm.selectedFilter, .text)
        XCTAssertTrue(controller.isVisible)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertEqual(vm.selectedFilter, .all)
        XCTAssertTrue(controller.isVisible)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: [], isRepeat: true))
        XCTAssertTrue(controller.isVisible)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(controller.isVisible)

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
        let controller = makeController(harness: harness)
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

        let untrustedAction = try XCTUnwrap(
            vm.availableActions.first(where: { $0.kind == .pasteWithoutFormatting })
        )
        XCTAssertEqual(untrustedAction.title, appLocalized("actions.copyPath", fallback: "Copy Path"))

        harness.trust.trusted = true
        vm.refreshAccessibility()
        let trustedAction = try XCTUnwrap(
            vm.availableActions.first(where: { $0.kind == .pasteWithoutFormatting })
        )
        XCTAssertEqual(
            trustedAction.title,
            appLocalized("actions.pastePathAsPlainText", fallback: "Paste Path as Plain Text")
        )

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
    func testRenameAcceptsCommandReturnAndSuppressesRepeat() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let vm = controller.viewModel

        let item = try recordText("Original body", source: nil, at: date(14, 0), in: harness.store)
        vm.reloadItems()
        vm.selectItem(item.id)
        vm.beginRename()
        vm.renameDraft = "Shortcut Title"

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .command, isRepeat: true))
        XCTAssertTrue(vm.isRenameOverlayPresented)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .command))
        await controller.waitForPendingHistoryAction()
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
            let controller = makeController(
                harness: harness,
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

    // MARK: - ClipboardPanelController keyboard, IME, and overlay state machine regression tests

    @MainActor
    func testPanelControllerKeyboardOverlaysIMEMarkedTextAndShareDismissal() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: false)
        let controller = makeController(harness: harness, isAppActive: { true })
        defer { controller.hide() }
        let vm = controller.viewModel

        let pinned = try recordText("Pinned note", source: nil, at: defaultNow.addingTimeInterval(-3600), in: harness.store)
        _ = try harness.store.togglePin(id: pinned.id, now: defaultNow.addingTimeInterval(-3500))
        let older = try recordText("Older note", source: nil, at: defaultNow.addingTimeInterval(-3600), in: harness.store)
        let recent = try recordText("Recent note", source: nil, at: defaultNow.addingTimeInterval(-60), in: harness.store)
        vm.reloadItems()
        XCTAssertEqual(vm.flatItems.map(\.id), [pinned.id, recent.id, older.id])

        XCTAssertEqual(vm.selectedItemID, pinned.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, recent.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_UpArrow), modifiers: []))
        XCTAssertEqual(vm.selectedItemID, pinned.id)

        vm.selectItem(recent.id)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_R), modifiers: [.command, .shift]))
        XCTAssertEqual(vm.activeOverlay, .rename)
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
        vm.renameDraft = "Custom Recent"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: [], isRepeat: true))
        XCTAssertEqual(vm.activeOverlay, .rename)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        await controller.waitForPendingHistoryAction()
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == recent.id })?.customTitle, "Custom Recent")

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_E), modifiers: .command))
        XCTAssertEqual(vm.activeOverlay, .editContent)
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertFalse(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
        vm.editDraft = "Edited Recent\nLine 2"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .command, isRepeat: true))
        XCTAssertEqual(vm.activeOverlay, .editContent)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: .command))
        await controller.waitForPendingHistoryAction()
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == recent.id })?.plainText, "Edited Recent\nLine 2")

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_E), modifiers: .command))
        vm.editDraft = "Discarded"
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == recent.id })?.plainText, "Edited Recent\nLine 2")

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command))
        XCTAssertEqual(vm.activeOverlay, .quickLook)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
        XCTAssertEqual(vm.activeOverlay, .quickLook)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command))
        XCTAssertNil(vm.activeOverlay)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.shift, .command]))
        XCTAssertEqual(vm.activeOverlay, .deleteRecent)
        XCTAssertEqual(vm.selectedDeleteRecentIndex, 0)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_DownArrow), modifiers: []))
        XCTAssertEqual(vm.selectedDeleteRecentIndex, 1)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_UpArrow), modifiers: []))
        XCTAssertEqual(vm.selectedDeleteRecentIndex, 0)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: [], isRepeat: true))
        XCTAssertEqual(vm.activeOverlay, .deleteRecent)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        await controller.waitForPendingHistoryAction()
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(Set(harness.store.items.map(\.id)), Set([pinned.id, older.id]))

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.control, .shift]))
        XCTAssertEqual(vm.activeOverlay, .clearConfirmation)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: [], isRepeat: true))
        XCTAssertEqual(vm.activeOverlay, .clearConfirmation)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        await controller.waitForPendingHistoryAction()
        XCTAssertNil(vm.activeOverlay)
        XCTAssertEqual(harness.store.items.map(\.id), [pinned.id])

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: .command))
        XCTAssertEqual(vm.activeOverlay, .filterMenu)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: .command))
        XCTAssertNil(vm.activeOverlay)

        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        XCTAssertEqual(vm.activeOverlay, .actionsMenu)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command))
        XCTAssertNil(vm.activeOverlay)

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ClipboardHistoryPanel }.last(where: \.isVisible)
        )
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
        panel.contentView?.addSubview(editor)
        defer { editor.removeFromSuperview() }
        XCTAssertTrue(panel.makeFirstResponder(editor))
        editor.setMarkedText(
            "あ",
            selectedRange: NSRange(location: 0, length: 1),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(editor.hasMarkedText())

        let imeEscape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: UInt16(kVK_Escape)
            )
        )
        XCTAssertTrue(controller.handleKeyDown(imeEscape) === imeEscape)
        XCTAssertTrue(controller.isVisible)

        editor.unmarkText()
        editor.string = "search"
        editor.setSelectedRange(NSRange(location: 0, length: 6))
        let cmdC = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "c",
                charactersIgnoringModifiers: "c",
                isARepeat: false,
                keyCode: UInt16(kVK_ANSI_C)
            )
        )
        XCTAssertTrue(controller.handleKeyDown(cmdC) === cmdC)

        vm.isSharePickerPresented = true
        controller.handleSharePickerDismissed(choseService: false)
        XCTAssertFalse(vm.isSharePickerPresented)
        XCTAssertTrue(controller.isVisible)

        vm.isSharePickerPresented = true
        controller.handleSharePickerDismissed(choseService: true)
        XCTAssertFalse(vm.isSharePickerPresented)
        XCTAssertFalse(controller.isVisible)

        controller.show(previousApplication: nil)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertFalse(controller.isVisible)
    }

    @MainActor
    func testQueuedDeleteTargetsItemSelectedAtKeyPressAndIgnoresAlreadyDeletedTarget() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let first = try recordText("First target", source: nil, at: date(14, 0), in: harness.store)
        let second = try recordText("Second target", source: nil, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.map(\.id), [first.id, second.id])
        viewModel.selectItem(first.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift])
        )
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: .control)
        )
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: .control)
        )
        viewModel.selectItem(second.id)
        gate.release()
        await controller.waitForPendingHistoryAction()
        harness.store.onBeforeAsyncOperationForTesting = nil

        XCTAssertNil(harness.store.items.first(where: { $0.id == first.id }))
        XCTAssertNotNil(harness.store.items.first(where: { $0.id == second.id }))
        XCTAssertEqual(viewModel.selectedItemID, second.id)
    }

    @MainActor
    func testQueuedTogglePinTargetsItemSelectedAtKeyPress() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let first = try recordText("First item", source: nil, at: date(14, 0), in: harness.store)
        let second = try recordText("Pin target", source: nil, at: date(13, 0), in: harness.store)
        let third = try recordText("Later selection", source: nil, at: date(12, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(first.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: .control)
        )
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        viewModel.selectItem(second.id)
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift])
        )
        viewModel.selectItem(third.id)
        gate.release()
        await controller.waitForPendingHistoryAction()
        harness.store.onBeforeAsyncOperationForTesting = nil

        XCTAssertNil(harness.store.items.first(where: { $0.id == first.id }))
        XCTAssertEqual(harness.store.items.first(where: { $0.id == second.id })?.isPinned, true)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == third.id })?.isPinned, false)
    }

    @MainActor
    func testCompletedRenameAndEditDoNotDismissNewerOverlayOpenedWhileSaving() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let item = try recordText("Original body", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        viewModel.selectItem(item.id)

        let renameGate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { renameGate.enter() }
        viewModel.beginRename()
        viewModel.renameDraft = "Saved rename"
        let renameTask = Task { @MainActor in await viewModel.confirmRename() }
        await renameGate.waitUntilEntered()
        XCTAssertTrue(renameGate.hasEntered)

        viewModel.cancelRename()
        viewModel.beginEditContent()
        XCTAssertEqual(viewModel.activeOverlay, .editContent)
        renameGate.release()
        let renamed = await renameTask.value
        XCTAssertTrue(renamed)
        XCTAssertEqual(
            harness.store.items.first(where: { $0.id == item.id })?.customTitle,
            "Saved rename"
        )
        XCTAssertEqual(viewModel.activeOverlay, .editContent)

        let editGate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { editGate.enter() }
        viewModel.editDraft = "Saved edit body"
        let editTask = Task { @MainActor in await viewModel.confirmEditContent() }
        await editGate.waitUntilEntered()
        XCTAssertTrue(editGate.hasEntered)

        viewModel.cancelEditContent()
        viewModel.beginRename()
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        editGate.release()
        let edited = await editTask.value
        harness.store.onBeforeAsyncOperationForTesting = nil
        XCTAssertTrue(edited)
        XCTAssertEqual(
            harness.store.items.first(where: { $0.id == item.id })?.plainText,
            "Saved edit body"
        )
        XCTAssertEqual(viewModel.activeOverlay, .rename)
    }

    @MainActor
    func testQueuedClearConfirmationIgnoredAfterEscapeCancellation() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let pinTarget = try recordText(
            "Pin target",
            source: nil,
            at: defaultNow.addingTimeInterval(-3600),
            in: harness.store
        )
        let victim = try recordText(
            "Victim",
            source: nil,
            at: defaultNow.addingTimeInterval(-60),
            in: harness.store
        )
        viewModel.reloadItems()
        viewModel.selectItem(pinTarget.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift])
        )
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.control, .shift])
        )
        XCTAssertEqual(viewModel.activeOverlay, .clearConfirmation)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(viewModel.activeOverlay)

        gate.release()
        await controller.waitForPendingHistoryAction()
        harness.store.onBeforeAsyncOperationForTesting = nil

        XCTAssertEqual(Set(harness.store.items.map(\.id)), Set([pinTarget.id, victim.id]))
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == pinTarget.id })?.isPinned, true)
    }

    @MainActor
    func testQueuedClearConfirmationIgnoredAfterOverlayReplacement() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let pinTarget = try recordText(
            "Pin target",
            source: nil,
            at: defaultNow.addingTimeInterval(-3600),
            in: harness.store
        )
        let victim = try recordText(
            "Victim",
            source: nil,
            at: defaultNow.addingTimeInterval(-60),
            in: harness.store
        )
        viewModel.reloadItems()
        viewModel.selectItem(pinTarget.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift])
        )
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.control, .shift])
        )
        XCTAssertEqual(viewModel.activeOverlay, .clearConfirmation)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        viewModel.beginRename()
        XCTAssertEqual(viewModel.activeOverlay, .rename)

        gate.release()
        await controller.waitForPendingHistoryAction()
        harness.store.onBeforeAsyncOperationForTesting = nil

        XCTAssertEqual(Set(harness.store.items.map(\.id)), Set([pinTarget.id, victim.id]))
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == pinTarget.id })?.isPinned, true)
    }

    @MainActor
    func testQueuedDeleteRecentIgnoredAfterEscapeCancellation() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let pinTarget = try recordText(
            "Pin target",
            source: nil,
            at: defaultNow.addingTimeInterval(-3600),
            in: harness.store
        )
        let victim = try recordText(
            "Victim",
            source: nil,
            at: defaultNow.addingTimeInterval(-60),
            in: harness.store
        )
        viewModel.reloadItems()
        viewModel.selectItem(pinTarget.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift])
        )
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.shift, .command])
        )
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 0)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Escape), modifiers: []))
        XCTAssertNil(viewModel.activeOverlay)

        gate.release()
        await controller.waitForPendingHistoryAction()
        harness.store.onBeforeAsyncOperationForTesting = nil

        XCTAssertEqual(Set(harness.store.items.map(\.id)), Set([pinTarget.id, victim.id]))
        XCTAssertNil(viewModel.activeOverlay)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == pinTarget.id })?.isPinned, true)
    }

    @MainActor
    func testQueuedDeleteRecentIgnoredAfterOverlayReplacement() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory, trustInitially: true)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        let pinTarget = try recordText(
            "Pin target",
            source: nil,
            at: defaultNow.addingTimeInterval(-3600),
            in: harness.store
        )
        let victim = try recordText(
            "Victim",
            source: nil,
            at: defaultNow.addingTimeInterval(-60),
            in: harness.store
        )
        viewModel.reloadItems()
        viewModel.selectItem(pinTarget.id)

        let gate = MutationHookGate()
        harness.store.onBeforeAsyncOperationForTesting = { gate.enter() }
        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .shift])
        )
        await gate.waitUntilEntered()
        XCTAssertTrue(gate.hasEntered)

        XCTAssertTrue(
            controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_X), modifiers: [.shift, .command])
        )
        XCTAssertEqual(viewModel.activeOverlay, .deleteRecent)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 0)
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_Return), modifiers: []))
        viewModel.beginRename()
        XCTAssertEqual(viewModel.activeOverlay, .rename)

        gate.release()
        await controller.waitForPendingHistoryAction()
        harness.store.onBeforeAsyncOperationForTesting = nil

        XCTAssertEqual(Set(harness.store.items.map(\.id)), Set([pinTarget.id, victim.id]))
        XCTAssertEqual(viewModel.activeOverlay, .rename)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == pinTarget.id })?.isPinned, true)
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

    // MARK: - Code preview, filter reset, and accessibility announcements

    func testEntryPreviewLooksLikeCodeHeuristic() {
        let proseSamples = [
            "",
            "   \n  ",
            "Hello, world! This is a quick note about tomorrow's release.",
            "Let me know when you have time to review the pull request.",
            "Return the books before Friday; otherwise there is a small late fee.",
            "Привет! Давай созвонимся завтра в 15:00 и обсудим релиз.",
            "Список задач:\n- Проверить контрастность\n- Обновить локализацию\n- Запустить тесты",
            "В разделе 3.2 (требования) указано: проверить VoiceOver и тёмную тему."
        ]
        for sample in proseSamples {
            XCTAssertFalse(
                CodeDetector.looksLikeCode(sample),
                "Expected prose, got code for: \(sample)"
            )
        }

        let codeSamples = [
            #"{"name": "Bufer", "version": "26.12.19.1", "pinned": true}"#,
            #"[{"id": 1, "label": "one"}, {"id": 2, "label": "two"}]"#,
            """
            func greet(name: String) -> String {
                return "Hello, \\(name)"
            }
            """,
            """
            @MainActor
            struct HistoryPanel: View {
                var body: some View { EmptyView() }
            }
            """,
            "import SwiftUI",
            "const sum = (a: number, b: number) => a + b;",
            """
            export async function fetchItems(url: string) {
              const res = await fetch(url);
              return res.json();
            }
            """,
            "#!/usr/bin/env zsh\nset -euo pipefail\necho ok",
            "git commit -m \"Fix dark mode contrast\"",
            "swift test --filter HistoryViewModelTests",
            "curl -fsSL https://example.com/install.sh | sh",
            "$ npm run build && npm test",
            "export BUFER_DATA_DIR=/tmp/bufer-smoke",
            "SELECT id, title FROM entries WHERE pinned = 1;",
            "<div class=\"card\"><span>Hello</span></div>"
        ]
        for sample in codeSamples {
            XCTAssertTrue(
                CodeDetector.looksLikeCode(sample),
                "Expected code, got prose for: \(sample)"
            )
        }
    }

    @MainActor
    func testResetSearchAndFilterClearsQueryFilterAndRequestsSearchFocus() throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel

        _ = try recordText("Alpha note", source: textEditSource, at: date(14, 0), in: harness.store)
        _ = try recordColor("#28715A", source: textEditSource, at: date(13, 0), in: harness.store)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.flatItems.count, 2)

        viewModel.selectedFilter = .image
        viewModel.searchQuery = "missing"
        XCTAssertTrue(viewModel.sections.isEmpty)
        XCTAssertNil(viewModel.selectedItemID)

        let focusBefore = viewModel.searchFocusRequestID
        viewModel.resetSearchAndFilter()

        XCTAssertEqual(viewModel.searchQuery, "")
        XCTAssertEqual(viewModel.selectedFilter, .all)
        XCTAssertEqual(viewModel.flatItems.count, 2)
        XCTAssertNotNil(viewModel.selectedItemID)
        XCTAssertEqual(viewModel.searchFocusRequestID, focusBefore + 1)
    }

    @MainActor
    func testShowStatusBannerTriggersAccessibilityAnnouncement() throws {
        let directory = try makeDirectory()
        var announced: [String] = []
        let harness = try makeHarness(
            directory: directory,
            accessibilityAnnouncer: { message in
                announced.append(message)
            }
        )
        let viewModel = harness.viewModel

        viewModel.showStatusBanner("Image saved")
        XCTAssertEqual(viewModel.statusBannerMessage, "Image saved")
        XCTAssertEqual(announced, ["Image saved"])

        viewModel.showStatusBanner("   ")
        XCTAssertEqual(announced, ["Image saved"])

        viewModel.showStatusBanner("Copied: #28715A")
        XCTAssertEqual(announced, ["Image saved", "Copied: #28715A"])
        viewModel.clearStatusBanner()
    }

    @MainActor
    func testPasteAndCopyActionsPromoteEntryToTopAndPreservePinnedSectionOrder() async throws {
        let directory = try makeDirectory()
        var currentTime = dayDate(day: 19, hour: 15, minute: 0)
        let harness = try makeHarness(
            directory: directory,
            trustInitially: true,
            nowProvider: { currentTime }
        )
        let viewModel = harness.viewModel
        viewModel.setTargetApplication(
            TargetApplication(processIdentifier: 4242, localizedName: "Notes")
        )

        let pinnedTop = try recordText("Pinned top", source: nil, at: dayDate(day: 19, hour: 9), in: harness.store)
        let pinnedSecond = try recordText("Pinned second", source: nil, at: dayDate(day: 19, hour: 8), in: harness.store)
        _ = try harness.store.togglePin(id: pinnedSecond.id, now: dayDate(day: 19, hour: 10))
        _ = try harness.store.togglePin(id: pinnedTop.id, now: dayDate(day: 19, hour: 11))

        let newestToday = try recordText("Newest today", source: nil, at: dayDate(day: 19, hour: 14), in: harness.store)
        let secondImage = try recordImage(width: 40, height: 30, source: nil, at: dayDate(day: 19, hour: 13), in: harness.store)
        let yesterdayImage = try recordImage(width: 60, height: 50, source: nil, at: dayDate(day: 18, hour: 18), in: harness.store)
        let olderFormatted = try record(
            PasteboardSnapshot(
                plainText: "Older formatted",
                rtfData: Data("{\\rtf1\\ansi Older formatted}".utf8),
                pasteboardTypes: ["public.utf8-plain-text", "public.rtf"]
            ),
            at: dayDate(day: 18, hour: 12),
            in: harness.store
        )
        viewModel.reloadItems()

        XCTAssertEqual(
            viewModel.sections.map(\.kind),
            [.pinned, .today, .yesterday]
        )
        XCTAssertEqual(
            viewModel.flatItems.map(\.id),
            [pinnedTop.id, pinnedSecond.id, newestToday.id, secondImage.id, yesterdayImage.id, olderFormatted.id]
        )

        currentTime = dayDate(day: 19, hour: 15, minute: 1)
        viewModel.selectItem(yesterdayImage.id)
        let primaryOutcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(primaryOutcome, .pasted)
        XCTAssertEqual(
            viewModel.sections.first(where: { $0.kind == .today })?.items.map(\.id),
            [yesterdayImage.id, newestToday.id, secondImage.id]
        )
        let promotedYesterday = try XCTUnwrap(harness.store.items.first(where: { $0.id == yesterdayImage.id }))
        XCTAssertEqual(promotedYesterday.lastCopiedAt, currentTime)
        XCTAssertEqual(promotedYesterday.timesCopied, 2)

        currentTime = dayDate(day: 19, hour: 15, minute: 2)
        viewModel.selectItem(secondImage.id)
        let scrollTokenBeforeKeepOpen = viewModel.selectionKeyboardScrollToken
        let keepOpenOutcome = await viewModel.performPasteAndKeepOpen()
        XCTAssertEqual(keepOpenOutcome, .pasted)
        XCTAssertEqual(
            viewModel.sections.first(where: { $0.kind == .today })?.items.map(\.id),
            [secondImage.id, yesterdayImage.id, newestToday.id]
        )
        XCTAssertEqual(viewModel.selectedItemID, secondImage.id)
        XCTAssertEqual(viewModel.selectionKeyboardScrollToken, scrollTokenBeforeKeepOpen + 1)

        currentTime = dayDate(day: 19, hour: 15, minute: 3)
        viewModel.selectItem(olderFormatted.id)
        let plainOutcome = await viewModel.performPasteWithoutFormatting()
        XCTAssertEqual(plainOutcome, .pasted)
        XCTAssertEqual(
            viewModel.sections.map(\.kind),
            [.pinned, .today]
        )
        XCTAssertEqual(
            viewModel.sections[1].items.map(\.id),
            [olderFormatted.id, secondImage.id, yesterdayImage.id, newestToday.id]
        )

        currentTime = dayDate(day: 19, hour: 15, minute: 4)
        viewModel.selectItem(yesterdayImage.id)
        let pngOutcome = await viewModel.performPasteAsPNG()
        XCTAssertEqual(pngOutcome, .pasted)
        XCTAssertEqual(
            viewModel.sections[1].items.first?.id,
            yesterdayImage.id
        )

        currentTime = dayDate(day: 19, hour: 15, minute: 5)
        viewModel.selectItem(newestToday.id)
        let copyOutcome = await viewModel.performCopy()
        XCTAssertEqual(copyOutcome, .copiedOnly)
        XCTAssertEqual(
            viewModel.sections[1].items.first?.id,
            newestToday.id
        )

        currentTime = dayDate(day: 19, hour: 15, minute: 6)
        viewModel.selectItem(pinnedSecond.id)
        let pinnedOutcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(pinnedOutcome, .pasted)
        XCTAssertEqual(
            viewModel.sections[0].items.map(\.id),
            [pinnedTop.id, pinnedSecond.id]
        )
        let updatedPinned = try XCTUnwrap(harness.store.items.first(where: { $0.id == pinnedSecond.id }))
        XCTAssertEqual(updatedPinned.lastCopiedAt, currentTime)
        XCTAssertEqual(updatedPinned.timesCopied, 2)
        XCTAssertEqual(updatedPinned.pinnedAt, dayDate(day: 19, hour: 10))

        let orderBeforeFailure = viewModel.flatItems.map(\.id)
        let timestampBeforeFailure = try XCTUnwrap(harness.store.items.first(where: { $0.id == secondImage.id })).lastCopiedAt
        let countBeforeFailure = try XCTUnwrap(harness.store.items.first(where: { $0.id == secondImage.id })).timesCopied
        harness.writer.shouldFailWrite = true
        currentTime = dayDate(day: 19, hour: 15, minute: 7)
        viewModel.selectItem(secondImage.id)
        let failedOutcome = await viewModel.performPrimaryAction()
        XCTAssertEqual(failedOutcome, .failed)
        XCTAssertEqual(viewModel.flatItems.map(\.id), orderBeforeFailure)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == secondImage.id })?.lastCopiedAt, timestampBeforeFailure)
        XCTAssertEqual(harness.store.items.first(where: { $0.id == secondImage.id })?.timesCopied, countBeforeFailure)
    }

    private var defaultNow: Date {
        date(15, 0)
    }

    private func date(_ hour: Int, _ minute: Int) -> Date {
        dayDate(day: 19, hour: hour, minute: minute)
    }

    @MainActor
    func testUnpinUnderDegradedConfigKeepsOldUnpinnedHistory() async throws {
        let harness = try makeHarness(
            directory: try makeDirectory(),
            configProvider: { BuferConfigStore.degradedDefault }
        )
        var unlimited = BuferConfig.default
        unlimited.retentionPeriod = .forever
        let oldDate = defaultNow.addingTimeInterval(-60 * 24 * 60 * 60)
        for index in 0..<3 {
            _ = try harness.store.record(
                snapshot: PasteboardSnapshot(plainText: "old \(index)"),
                config: unlimited,
                now: oldDate.addingTimeInterval(TimeInterval(index))
            )
        }
        let pinned = try XCTUnwrap(harness.store.items.first)
        _ = try harness.store.togglePin(id: pinned.id, now: oldDate)
        let viewModel = harness.viewModel
        viewModel.reloadItems()
        viewModel.selectItem(pinned.id)

        let degradedToggle = await viewModel.performTogglePin()
        XCTAssertTrue(degradedToggle)
        XCTAssertEqual(harness.store.items.count, 3)
        XCTAssertEqual(harness.store.unpinnedItemCount, 3)
    }

    @MainActor
    func testBoundedTextForPreviewAndQuickLookCapsTextAndReportsTotal() {
        let limit = EntryPreviewView.maxPreviewCharacters
        let long = makeItem(title: "Long", plainText: String(repeating: "я", count: limit + 5_000))
        let bounded = EntryPreviewView.boundedText(for: long)
        XCTAssertEqual(bounded.text.count, limit)
        XCTAssertEqual(
            bounded.truncationNotice,
            HistoryFormatting.truncatedPreviewNotice(shown: limit, total: limit + 5_000)
        )

        let short = EntryPreviewView.boundedText(for: makeItem(type: .email, title: "a@b.co", plainText: "a@b.co"))
        XCTAssertEqual(short.text, "a@b.co")
        XCTAssertNil(short.truncationNotice)
    }

    @MainActor
    func testFileTextPreviewRefreshesAfterRecopyAndAfterPanelHides() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let fileURL = directory.appendingPathComponent("notes.md")
        let item = try recordFile(named: "notes.md", in: directory, at: date(14, 0), store: harness.store)
        let initialText = await loadFileTextPreview(for: item, in: viewModel)
        XCTAssertEqual(initialText, "sample file contents")

        try Data("edited".utf8).write(to: fileURL)
        let recopied = try record(
            PasteboardSnapshot(fileURLs: [fileURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 5),
            in: harness.store
        )
        XCTAssertEqual(recopied.id, item.id)
        let editedText = await loadFileTextPreview(for: recopied, in: viewModel)
        XCTAssertEqual(editedText, "edited")

        try FileManager.default.removeItem(at: fileURL)
        viewModel.releaseFullImageCache()
        let removedText = await loadFileTextPreview(for: recopied, in: viewModel)
        XCTAssertNil(removedText)
        checkNil(await loadFileIcon(for: recopied, in: viewModel))

        try Data("restored".utf8).write(to: fileURL)
        viewModel.releaseFullImageCache()
        let restoredText = await loadFileTextPreview(for: recopied, in: viewModel)
        XCTAssertEqual(restoredText, "restored")
        checkNotNil(await loadFileIcon(for: recopied, in: viewModel))
    }

    @MainActor
    func testReleaseFullImageCacheDropsCachedFileIcons() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let viewModel = harness.viewModel
        let fileURL = directory.appendingPathComponent("cached-icon.txt")
        let item = try recordFile(named: "cached-icon.txt", in: directory, at: date(14, 0), store: harness.store)

        checkNotNil(await loadFileIcon(for: item, in: viewModel))
        try FileManager.default.removeItem(at: fileURL)
        viewModel.releaseFullImageCache()

        checkNil(await loadFileIcon(for: item, in: viewModel))
    }

    @MainActor
    func testFileTextPreviewSupportsKnownDotfilesOnly() async throws {
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        for (name, expected) in [
            (".gitignore", "sample file contents"),
            (".env", "sample file contents"),
            (".DS_Store", nil)
        ] {
            let item = try recordFile(named: name, in: directory, at: date(14, 0), store: harness.store)
            let actual = await loadFileTextPreview(for: item, in: harness.viewModel)
            XCTAssertEqual(actual, expected, name)
        }
    }

    @MainActor
    func testFileImagePreviewLoadsOffMainActorCachesAndRejectsCancelledOrStaleLoads() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let imageURL = directory.appendingPathComponent("photo.png")
        try makeTestPNG(width: 120, height: 80).write(to: imageURL)
        let item = try record(
            PasteboardSnapshot(fileURLs: [imageURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 0),
            in: store
        )

        let loader = GatedFileImageLoader()
        let cache = HistoryMediaCache(store: store, fileImageLoader: loader.load)
        var publishedCount = 0
        cache.onImagePreviewLoaded = { publishedCount += 1 }

        XCTAssertNil(cache.filePreviewImage(for: item))
        XCTAssertTrue(cache.isLoadingFileImagePreview(for: item.id))
        let task = try XCTUnwrap(cache.fileImagePreviewTask(for: item.id))
        XCTAssertNil(cache.filePreviewImage(for: item))
        await loader.waitUntilStarted()
        loader.open()
        await task.value

        XCTAssertEqual(loader.ranOnMainThread, [false])
        XCTAssertEqual(publishedCount, 1)
        XCTAssertFalse(cache.isLoadingFileImagePreview(for: item.id))
        let loaded = try XCTUnwrap(cache.filePreviewImage(for: item))
        XCTAssertEqual(Int(loaded.size.width), 120)
        XCTAssertEqual(Int(loaded.size.height), 80)
        XCTAssertTrue(cache.filePreviewImage(for: item) === loaded)
        XCTAssertEqual(loader.ranOnMainThread.count, 1)

        // Cancelled and stale loads never reach the cache or notify observers.
        let interruptions: [(name: String, run: @MainActor (HistoryMediaCache) throws -> Void)] = [
            ("selection moved", { $0.cancelImagePreviewLoads { _ in true } }),
            ("panel hidden", { $0.releaseLargeImages() }),
            ("history cleared", { $0.clearAll() }),
            ("entry pruned", { $0.prune(keeping: []) }),
            ("entry recopied", { _ in
                _ = try store.record(
                    snapshot: PasteboardSnapshot(fileURLs: [imageURL], pasteboardTypes: ["public.file-url"]),
                    config: .default,
                    now: self.date(14, 5)
                )
            }),
            ("entry deleted from store", { _ in _ = try store.delete(id: item.id) })
        ]
        for interruption in interruptions {
            let currentItem = try record(
                PasteboardSnapshot(fileURLs: [imageURL], pasteboardTypes: ["public.file-url"]),
                at: date(14, 0),
                in: store
            )
            let gated = GatedFileImageLoader()
            let freshCache = HistoryMediaCache(store: store, fileImageLoader: gated.load)
            var count = 0
            freshCache.onImagePreviewLoaded = { count += 1 }
            XCTAssertNil(freshCache.filePreviewImage(for: currentItem), interruption.name)
            let inFlight = try XCTUnwrap(freshCache.fileImagePreviewTask(for: currentItem.id), interruption.name)
            await gated.waitUntilStarted()

            try interruption.run(freshCache)
            gated.open()
            await inFlight.value

            XCTAssertEqual(freshCache.cachedFileImageCount, 0, interruption.name)
            XCTAssertEqual(count, 0, interruption.name)
            XCTAssertNil(freshCache.fileImagePreviewTask(for: currentItem.id), interruption.name)
        }

        // Deallocating the cache cancels any in-flight file image load cleanly.
        let deinitItem = try record(
            PasteboardSnapshot(fileURLs: [imageURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 10),
            in: store
        )
        let deinitLoader = GatedFileImageLoader()
        var deinitTask: Task<Void, Never>?
        do {
            let ephemeralCache = HistoryMediaCache(store: store, fileImageLoader: deinitLoader.load)
            XCTAssertNil(ephemeralCache.filePreviewImage(for: deinitItem))
            deinitTask = try XCTUnwrap(ephemeralCache.fileImagePreviewTask(for: deinitItem.id))
            await deinitLoader.waitUntilStarted()
        }
        XCTAssertTrue(try XCTUnwrap(deinitTask).isCancelled)
        deinitLoader.open()
        await deinitTask?.value
    }

    @MainActor
    func testFileTextPreviewLoadsOffMainActorCachesSkipsNonTextAndRejectsStaleLoads() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let textURL = directory.appendingPathComponent("notes.md")
        try Data("hello async".utf8).write(to: textURL)
        let binURL = directory.appendingPathComponent("archive.bin")
        try Data([0x00, 0x01, 0x02]).write(to: binURL)

        let textItem = try record(
            PasteboardSnapshot(fileURLs: [textURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 0),
            in: store
        )
        let binItem = try record(
            PasteboardSnapshot(fileURLs: [binURL], pasteboardTypes: ["public.file-url"]),
            at: date(13, 59),
            in: store
        )

        let loader = GatedFileTextLoader()
        let cache = HistoryMediaCache(store: store, fileTextLoader: loader.load)
        var publishedCount = 0
        cache.onImagePreviewLoaded = { publishedCount += 1 }

        // Non-previewable files never spawn a background task.
        XCTAssertNil(cache.fileTextPreview(for: binItem))
        XCTAssertNil(cache.fileTextPreviewTask(for: binItem.id))
        XCTAssertTrue(loader.ranOnMainThread.isEmpty)

        // Previewable text files load off MainActor, notify observers, and cache hits.
        XCTAssertNil(cache.fileTextPreview(for: textItem))
        XCTAssertTrue(cache.isLoadingFileTextPreview(for: textItem.id))
        let task = try XCTUnwrap(cache.fileTextPreviewTask(for: textItem.id))
        XCTAssertNil(cache.fileTextPreview(for: textItem))
        await loader.waitUntilStarted()
        loader.open()
        await task.value

        XCTAssertEqual(loader.ranOnMainThread, [false])
        XCTAssertEqual(publishedCount, 1)
        XCTAssertFalse(cache.isLoadingFileTextPreview(for: textItem.id))
        XCTAssertEqual(cache.fileTextPreview(for: textItem), "hello async")
        XCTAssertEqual(loader.ranOnMainThread.count, 1)

        // Interruption before completion discards stale results.
        let recopyLoader = GatedFileTextLoader()
        let recopyCache = HistoryMediaCache(store: store, fileTextLoader: recopyLoader.load)
        var recopyPublished = 0
        recopyCache.onImagePreviewLoaded = { recopyPublished += 1 }
        XCTAssertNil(recopyCache.fileTextPreview(for: textItem))
        let staleTask = try XCTUnwrap(recopyCache.fileTextPreviewTask(for: textItem.id))
        await recopyLoader.waitUntilStarted()

        let recopied = try record(
            PasteboardSnapshot(fileURLs: [textURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 5),
            in: store
        )
        recopyLoader.open()
        await staleTask.value
        XCTAssertEqual(recopyPublished, 0)

        // Requesting the recopied version starts a fresh load and publishes once.
        let freshLoader = GatedFileTextLoader()
        let freshCache = HistoryMediaCache(store: store, fileTextLoader: freshLoader.load)
        var freshPublished = 0
        freshCache.onImagePreviewLoaded = { freshPublished += 1 }
        XCTAssertNil(freshCache.fileTextPreview(for: recopied))
        let freshTask = try XCTUnwrap(freshCache.fileTextPreviewTask(for: recopied.id))
        await freshLoader.waitUntilStarted()
        freshCache.releaseLargeImages()
        XCTAssertTrue(freshTask.isCancelled)
        freshLoader.open()
        await freshTask.value
        XCTAssertEqual(freshPublished, 0)
    }

    @MainActor
    func testFilePreviewObserversRefreshAndResumeAfterPanelHide() async throws {
        let directory = try makeDirectory()
        let viewModel = try makeHarness(directory: directory).viewModel
        let firstURL = directory.appendingPathComponent("first.png")
        let secondURL = directory.appendingPathComponent("second.md")
        try makeTestPNG(width: 40, height: 30).write(to: firstURL)
        try Data("markdown body".utf8).write(to: secondURL)

        let first = try record(
            PasteboardSnapshot(fileURLs: [firstURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 0),
            in: viewModel.store
        )
        let second = try record(
            PasteboardSnapshot(fileURLs: [secondURL], pasteboardTypes: ["public.file-url"]),
            at: date(13, 0),
            in: viewModel.store
        )
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.selectedItemID, first.id)

        // Selection moves away: stale file image load is cancelled and revision bumps.
        XCTAssertNil(viewModel.filePreviewImage(for: first))
        let staleTask = try XCTUnwrap(viewModel.fileImagePreviewTask(for: first.id))
        let revisionBeforeMove = viewModel.imagePreviewRevision
        viewModel.selectItem(second.id)
        XCTAssertNil(viewModel.fileImagePreviewTask(for: first.id))
        XCTAssertGreaterThan(viewModel.imagePreviewRevision, revisionBeforeMove)
        await staleTask.value

        // Finished file text load invalidates a SwiftUI-style observer.
        let changed = expectation(description: "file preview observers are notified")
        withObservationTracking {
            _ = viewModel.fileTextPreview(for: second)
        } onChange: {
            changed.fulfill()
        }
        await viewModel.fileTextPreviewTask(for: second.id)?.value
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(viewModel.fileTextPreview(for: second), "markdown body")

        // Hiding while a file text load is in flight stays silent and resumes once on reopen.
        viewModel.releaseFullImageCache()
        viewModel.resumeInterruptedImagePreview()
        XCTAssertNil(viewModel.fileTextPreview(for: second))
        let hiddenTask = try XCTUnwrap(viewModel.fileTextPreviewTask(for: second.id))
        let revisionBeforeHide = viewModel.imagePreviewRevision
        viewModel.releaseFullImageCache()
        await hiddenTask.value
        XCTAssertEqual(viewModel.imagePreviewRevision, revisionBeforeHide)
        viewModel.resumeInterruptedImagePreview()
        viewModel.resumeInterruptedImagePreview()
        XCTAssertEqual(viewModel.imagePreviewRevision, revisionBeforeHide + 1)
        let resumedText = await loadFileTextPreview(for: second, in: viewModel)
        XCTAssertEqual(resumedText, "markdown body")
    }

    @MainActor
    func testFileIconAndAppIconCachesEnforceBoundsNegativeCachingAndLifecycle() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let iconA = try makeSolidCGImage()
        let iconB = try makeSolidCGImage()
        let iconC = try makeSolidCGImage()
        let iconD = try makeSolidCGImage()

        let fileLoader = RecordingIconLoader(images: [
            "/tmp/icon-a.txt": iconA,
            "/tmp/icon-b.txt": iconB,
            "/tmp/icon-c.txt": iconC,
            "/tmp/icon-d.txt": iconD
        ])
        let appLoader = RecordingIconLoader(images: [
            "dev.test.one": iconA,
            "dev.test.two": iconB,
            "dev.test.three": iconC
        ])
        let cache = HistoryMediaCache(
            store: store,
            fileIconCountLimit: 3,
            appIconCountLimit: 2,
            fileIconLoader: fileLoader.load,
            appIconLoader: appLoader.load
        )

        func loadFileIcon(_ path: String) async -> NSImage? {
            if let cached = cache.fileIcon(forPath: path) { return cached }
            await cache.fileIconTask(forPath: path)?.value
            return cache.fileIcon(forPath: path)
        }

        func loadAppIcon(_ bundleID: String) async -> NSImage? {
            let source = ClipboardSourceApp(bundleIdentifier: bundleID, name: bundleID)
            if let cached = cache.appIcon(for: source) { return cached }
            await cache.appIconTask(for: bundleID)?.value
            return cache.appIcon(for: source)
        }

        // File icons: LRU eviction keeps the most recently accessed entry and enforces countLimit.
        checkNotNil(await loadFileIcon("/tmp/icon-a.txt"))
        checkNotNil(await loadFileIcon("/tmp/icon-b.txt"))
        checkNotNil(await loadFileIcon("/tmp/icon-c.txt"))
        XCTAssertEqual(cache.cachedFileIconCount, 3)

        checkNotNil(cache.fileIcon(forPath: "/tmp/icon-a.txt")) // touch a so b is oldest
        checkNotNil(await loadFileIcon("/tmp/icon-d.txt"))
        XCTAssertEqual(cache.cachedFileIconCount, 3)
        XCTAssertEqual(fileLoader.callCount(for: "/tmp/icon-a.txt"), 1)
        XCTAssertEqual(fileLoader.callCount(for: "/tmp/icon-c.txt"), 1)
        XCTAssertEqual(fileLoader.callCount(for: "/tmp/icon-d.txt"), 1)
        checkNotNil(cache.fileIcon(forPath: "/tmp/icon-a.txt"))
        checkNotNil(cache.fileIcon(forPath: "/tmp/icon-c.txt"))
        checkNotNil(await loadFileIcon("/tmp/icon-b.txt"))
        XCTAssertEqual(fileLoader.callCount(for: "/tmp/icon-b.txt"), 2)

        // Negative file icon lookups are cached (no repeat loader call) and bounded by countLimit.
        for index in 1...4 {
            checkNil(await loadFileIcon("/tmp/missing-\(index).txt"))
        }
        XCTAssertEqual(cache.cachedFileIconCount, 3)
        checkNil(cache.fileIcon(forPath: "/tmp/missing-4.txt"))
        XCTAssertNil(cache.fileIconTask(forPath: "/tmp/missing-4.txt"))
        XCTAssertEqual(fileLoader.callCount(for: "/tmp/missing-4.txt"), 1)

        // releaseLargeImages clears fileIconCache.
        cache.releaseLargeImages()
        XCTAssertEqual(cache.cachedFileIconCount, 0)

        // App icons: LRU eviction enforces countLimit.
        checkNotNil(await loadAppIcon("dev.test.one"))
        checkNotNil(await loadAppIcon("dev.test.two"))
        XCTAssertEqual(cache.cachedAppIconCount, 2)
        checkNotNil(cache.appIcon(for: ClipboardSourceApp(bundleIdentifier: "dev.test.one", name: "One")))
        checkNotNil(await loadAppIcon("dev.test.three"))
        XCTAssertEqual(cache.cachedAppIconCount, 2)
        XCTAssertEqual(appLoader.callCount(for: "dev.test.one"), 1)
        XCTAssertEqual(appLoader.callCount(for: "dev.test.three"), 1)
        checkNotNil(await loadAppIcon("dev.test.two"))
        XCTAssertEqual(appLoader.callCount(for: "dev.test.two"), 2)

        // Negative app icon lookups are cached and count toward countLimit.
        checkNil(await loadAppIcon("dev.test.missing-1"))
        XCTAssertEqual(cache.cachedAppIconCount, 2)
        checkNil(cache.appIcon(for: ClipboardSourceApp(bundleIdentifier: "dev.test.missing-1", name: "Missing")))
        XCTAssertNil(cache.appIconTask(for: "dev.test.missing-1"))
        XCTAssertEqual(appLoader.callCount(for: "dev.test.missing-1"), 1)

        // releaseLargeImages keeps positive app icons while clearing missing ones so they can retry.
        cache.releaseLargeImages()
        XCTAssertEqual(cache.cachedAppIconCount, 1)
        checkNotNil(cache.appIcon(for: ClipboardSourceApp(bundleIdentifier: "dev.test.two", name: "Two")))
        XCTAssertEqual(appLoader.callCount(for: "dev.test.two"), 2)
        checkNil(await loadAppIcon("dev.test.missing-1"))
        XCTAssertEqual(appLoader.callCount(for: "dev.test.missing-1"), 2)

        // prune retains referenced file/app icons (including activeTargetBundleID).
        let keptFileURL = directory.appendingPathComponent("kept.txt")
        let keptFileItem = try record(
            PasteboardSnapshot(
                fileURLs: [keptFileURL],
                sourceApp: ClipboardSourceApp(bundleIdentifier: "dev.test.two", name: "Two"),
                pasteboardTypes: ["public.file-url"]
            ),
            at: date(14, 0),
            in: store
        )
        fileLoader.setImage(iconA, for: keptFileURL.path)
        checkNotNil(await loadFileIcon(keptFileURL.path))
        checkNotNil(await loadFileIcon("/tmp/icon-a.txt"))
        cache.prune(keeping: [keptFileItem], activeTargetBundleID: "dev.test.missing-1")
        XCTAssertEqual(cache.cachedFileIconCount, 1)
        XCTAssertEqual(cache.cachedAppIconCount, 2)
        XCTAssertEqual(fileLoader.callCount(for: keptFileURL.path), 1)
        checkNotNil(cache.fileIcon(forPath: keptFileURL.path))

        // clearAll empties both icon caches.
        cache.clearAll()
        XCTAssertEqual(cache.cachedFileIconCount, 0)
        XCTAssertEqual(cache.cachedAppIconCount, 0)
    }

    @MainActor
    func testFilePreviewSkipsImageDecodeForPreviewableTextFiles() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let txtURL = directory.appendingPathComponent("empty.txt")
        let plistURL = directory.appendingPathComponent("binary.plist")
        let logURL = directory.appendingPathComponent("invalid.log")
        let pngURL = directory.appendingPathComponent("photo.png")
        try Data().write(to: txtURL)
        try Data([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x00, 0xFF]).write(to: plistURL)
        try Data([0xFF, 0xFE, 0xFD]).write(to: logURL)
        try makeTestPNG(width: 48, height: 32).write(to: pngURL)

        let txtItem = try record(
            PasteboardSnapshot(fileURLs: [txtURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 3),
            in: store
        )
        let plistItem = try record(
            PasteboardSnapshot(fileURLs: [plistURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 2),
            in: store
        )
        let logItem = try record(
            PasteboardSnapshot(fileURLs: [logURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 1),
            in: store
        )
        let pngItem = try record(
            PasteboardSnapshot(fileURLs: [pngURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 0),
            in: store
        )

        let textLoader = RecordingPathLoader<String> { _ in nil }
        let sampleImage = try makeSolidCGImage(width: 48, height: 32)
        let imageLoader = RecordingPathLoader<CGImage> { path in
            path == pngURL.path ? sampleImage : nil
        }
        let cache = HistoryMediaCache(
            store: store,
            fileImageLoader: imageLoader.load,
            fileTextLoader: textLoader.load
        )

        for item in [txtItem, plistItem, logItem] {
            XCTAssertNil(cache.fileTextPreview(for: item))
            await cache.fileTextPreviewTask(for: item.id)?.value
            XCTAssertNil(cache.fileTextPreview(for: item))
            XCTAssertFalse(cache.isLoadingFileTextPreview(for: item.id))
            XCTAssertNil(cache.filePreviewImage(for: item))
            XCTAssertNil(cache.fileImagePreviewTask(for: item.id))
        }
        XCTAssertEqual(textLoader.paths, [txtURL.path, plistURL.path, logURL.path])
        XCTAssertTrue(imageLoader.paths.isEmpty)

        // Real image files skip text loading and still invoke fileImageLoader.
        XCTAssertNil(cache.fileTextPreview(for: pngItem))
        XCTAssertNil(cache.fileTextPreviewTask(for: pngItem.id))
        XCTAssertNil(cache.filePreviewImage(for: pngItem))
        await cache.fileImagePreviewTask(for: pngItem.id)?.value
        checkNotNil(cache.filePreviewImage(for: pngItem))
        XCTAssertEqual(imageLoader.paths, [pngURL.path])

        // EntryPreviewView fallback guard skips filePreviewImage for previewable text files
        // and still loads previews for real image files.
        let vmDirectory = try makeDirectory()
        let viewModel = try makeHarness(directory: vmDirectory).viewModel
        let vmTxtURL = vmDirectory.appendingPathComponent("empty.txt")
        let vmPngURL = vmDirectory.appendingPathComponent("photo.png")
        try Data().write(to: vmTxtURL)
        try makeTestPNG(width: 32, height: 24).write(to: vmPngURL)
        let vmTxtItem = try record(
            PasteboardSnapshot(fileURLs: [vmTxtURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 1),
            in: viewModel.store
        )
        let vmPngItem = try record(
            PasteboardSnapshot(fileURLs: [vmPngURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 0),
            in: viewModel.store
        )
        XCTAssertNil(viewModel.fileTextPreview(for: vmTxtItem))
        let vmTxtTask = try XCTUnwrap(viewModel.fileTextPreviewTask(for: vmTxtItem.id))
        await vmTxtTask.value
        XCTAssertNil(EntryPreviewView.fileImagePreviewFallback(for: vmTxtItem, model: viewModel))
        XCTAssertNil(viewModel.fileImagePreviewTask(for: vmTxtItem.id))

        XCTAssertNil(EntryPreviewView.fileImagePreviewFallback(for: vmPngItem, model: viewModel))
        let vmPngTask = try XCTUnwrap(viewModel.fileImagePreviewTask(for: vmPngItem.id))
        await vmPngTask.value
        checkNotNil(EntryPreviewView.fileImagePreviewFallback(for: vmPngItem, model: viewModel))
    }

    @MainActor
    func testShowSettingsWhileHiddenStartsFreshPresentationForNewTarget() throws {
        _ = NSApplication.shared
        let harness = try makeHarness(directory: try makeDirectory())
        _ = try recordText("Keep me", source: nil, at: date(14, 0), in: harness.store)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let notes = StubRunningApplication(pid: 4242, bundleID: "com.apple.Notes", name: "Notes", terminated: false)
        let mail = StubRunningApplication(pid: 4343, bundleID: "com.apple.mail", name: "Mail", terminated: false)

        controller.show(previousApplication: notes)
        controller.viewModel.searchQuery = "stale"
        controller.hide()
        controller.showSettings(previousApplication: mail)
        XCTAssertEqual(controller.mode, .settings)
        controller.showHistory()
        XCTAssertEqual(controller.mode, .history)
        XCTAssertEqual(controller.viewModel.targetAppName, "Mail")
        XCTAssertEqual(controller.viewModel.searchQuery, "")
        XCTAssertNotNil(controller.viewModel.selectedItem)

        controller.viewModel.searchQuery = "Keep"
        controller.showSettings(previousApplication: notes)
        controller.showHistory()
        XCTAssertEqual(controller.viewModel.targetAppName, "Mail", "A visible panel keeps its paste target")
        XCTAssertEqual(controller.viewModel.searchQuery, "Keep")
    }

    @MainActor
    func testLetterShortcutsFollowTypedCharacterAcrossKeyboardLayouts() throws {
        _ = NSApplication.shared
        let harness = try makeHarness(directory: try makeDirectory())
        _ = try recordText("Entry", source: nil, at: date(14, 0), in: harness.store)
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        var openSettingsCount = 0
        viewModel.onOpenSettings = { openSettingsCount += 1 }
        controller.show(previousApplication: nil)

        func press(_ keyCode: Int, _ characters: String) throws -> Bool {
            let event = try makeKeyEvent(
                keyCode: UInt16(keyCode),
                modifiers: .command,
                characters: characters,
                windowNumber: controller.panel.windowNumber
            )
            return controller.handleKeyDown(event) == nil
        }

        // QWERTZ swaps Y and Z.
        XCTAssertFalse(try press(kVK_ANSI_Y, "z"))
        XCTAssertFalse(viewModel.isQuickLookPresented)
        XCTAssertTrue(try press(kVK_ANSI_Z, "y"))
        XCTAssertTrue(viewModel.isQuickLookPresented)
        XCTAssertTrue(try press(kVK_ANSI_Z, "y"))
        XCTAssertFalse(viewModel.isQuickLookPresented)

        // Cyrillic letters fall back to the physical key.
        XCTAssertTrue(try press(kVK_ANSI_Y, "н"))
        XCTAssertTrue(viewModel.isQuickLookPresented)
        viewModel.dismissOverlays()

        // AZERTY swaps W and Z and types a comma with the M key.
        XCTAssertFalse(try press(kVK_ANSI_W, "z"))
        XCTAssertFalse(try press(kVK_ANSI_Comma, ";"))
        XCTAssertEqual(openSettingsCount, 0)
        XCTAssertTrue(try press(kVK_ANSI_M, ","))
        XCTAssertEqual(openSettingsCount, 1)

        controller.showSettings()
        XCTAssertFalse(try press(kVK_ANSI_W, "z"))
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(try press(kVK_ANSI_M, ","))
        XCTAssertEqual(controller.mode, .history)
        XCTAssertTrue(try press(kVK_ANSI_Z, "w"))
        XCTAssertFalse(controller.isVisible)

        controller.showSettings()
        XCTAssertTrue(try press(kVK_ANSI_W, "ц"))
        XCTAssertFalse(controller.isVisible)

        // Dvorak - QWERTY ⌘ emits QWERTY on the Command layer (`characters`) while base layer stays Dvorak.
        controller.show(previousApplication: nil)
        let dvorakCmdW = try makeKeyEvent(
            keyCode: UInt16(kVK_ANSI_W),
            modifiers: .command,
            characters: "w",
            charactersIgnoringModifiers: ",",
            windowNumber: controller.panel.windowNumber
        )
        XCTAssertNil(controller.handleKeyDown(dvorakCmdW))
        XCTAssertEqual(openSettingsCount, 1)
        XCTAssertFalse(controller.isVisible)
    }

    @MainActor
    func testShortcutKeyMatchingUsesLayoutCharacterInsteadOfRawKeyCode() throws {
        _ = NSApplication.shared
        let harness = try makeHarness(directory: try makeDirectory())
        let controller = makeController(harness: harness)
        defer { controller.hide() }
        let viewModel = controller.viewModel
        _ = try recordText("Entry", source: nil, at: date(14, 0), in: harness.store)
        viewModel.reloadItems()
        controller.show(previousApplication: nil)
        viewModel.activeOverlay = .quickLook

        XCTAssertFalse(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_W),
                modifiers: .command,
                charactersIgnoringModifiers: ","
            ),
            "Dvorak ⌘, should pass through as a menu shortcut"
        )
        XCTAssertTrue(controller.isVisible)

        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_W),
                modifiers: .command,
                charactersIgnoringModifiers: "z"
            ),
            "AZERTY ⌘Z should not be treated as ⌘W"
        )
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(viewModel.activeOverlay, .quickLook)

        let searchField = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        searchField.setAccessibilityIdentifier("history.searchField")
        controller.panel.contentView?.addSubview(searchField)
        defer { searchField.removeFromSuperview() }
        XCTAssertTrue(controller.panel.makeFirstResponder(searchField))

        XCTAssertTrue(
            controller.handlePanelKeyDown(
                keyCode: UInt16(kVK_ANSI_Q),
                modifiers: .command,
                charactersIgnoringModifiers: "a"
            ),
            "AZERTY ⌘A should reach the focused search field rather than pass through as ⌘Q"
        )
    }

    @MainActor
    func testOutsideClickAndAppDeactivationDismissPanelUnlessSuppressed() throws {
        _ = NSApplication.shared
        let center = NotificationCenter()
        var mouseLocation = NSPoint.zero
        var clickHandler: ((NSEvent) -> Void)?
        let harness = try makeHarness(directory: try makeDirectory())
        let controller = makeController(
            harness: harness,
            mouseLocation: { mouseLocation },
            notificationCenter: center,
            addGlobalOutsideClickMonitor: { handler in
                clickHandler = handler
                return "click"
            },
            removeEventMonitor: { monitor in
                if !(monitor is String) {
                    NSEvent.removeMonitor(monitor)
                }
            }
        )
        defer { controller.hide() }
        let click = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        let dismissals: [(name: String, trigger: () -> Void)] = [
            ("outside click", { clickHandler?(click) }),
            ("app deactivation", { center.post(name: NSApplication.didResignActiveNotification, object: NSApp) })
        ]

        for (name, trigger) in dismissals {
            controller.isClickInsideStatusItem = nil
            controller.show(previousApplication: nil)
            mouseLocation = NSPoint(x: controller.panelFrame.maxX + 50, y: controller.panelFrame.midY)

            controller.withExternalModalPresented(trigger)
            XCTAssertTrue(controller.isVisible, "\(name) during an external modal")

            controller.isClickInsideStatusItem = { $0 == mouseLocation }
            trigger()
            XCTAssertTrue(controller.isVisible, "\(name) over the status item")

            controller.isClickInsideStatusItem = { _ in false }
            trigger()
            XCTAssertFalse(controller.isVisible, name)
        }

        controller.show(previousApplication: nil)
        mouseLocation = NSPoint(x: controller.panelFrame.midX, y: controller.panelFrame.midY)
        clickHandler?(click)
        XCTAssertTrue(controller.isVisible, "Click inside the panel")
    }

    @MainActor
    func testSwitchingToSettingsCancelsInFlightOCRAndQR() async throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let gated = GatedImageTextExtractor()
        let harness = try makeHarness(directory: directory, imageTextExtractor: gated)
        let controller = ClipboardPanelController(
            store: harness.store,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            imageTextExtractor: gated,
            pasteDispatcher: harness.dispatcher,
            now: { self.defaultNow },
            calendar: fixedCalendar()
        )
        controller.viewModel.onOpenSettings = { [weak controller] in
            controller?.showSettings()
        }
        defer { controller.hide() }

        let image = try recordImage(width: 32, height: 24, source: nil, at: date(14, 0), in: harness.store)
        controller.show(previousApplication: nil)
        controller.viewModel.selectItem(image.id)

        // Direct showSettings() cancels in-flight OCR.
        controller.viewModel.startCopyTextFromImageTask()
        await gated.waitForStart()
        controller.showSettings()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.mode, .settings)
        gated.complete(with: "Late OCR Result")
        await Task.yield()
        await controller.viewModel.waitForPendingMutations()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.mode, .settings)
        XCTAssertEqual(harness.store.itemCount, 1)
        XCTAssertTrue(harness.writer.payloads.isEmpty)

        // ⌘, (via viewModel.openSettings) cancels in-flight QR.
        controller.showHistory()
        XCTAssertEqual(controller.mode, .history)
        controller.viewModel.selectItem(image.id)
        controller.viewModel.startCopyTextFromQRCodeTask()
        await gated.waitForQRStart()
        XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_Comma), modifiers: .command))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.mode, .settings)
        gated.completeQR(with: "Late QR Result")
        await Task.yield()
        await controller.viewModel.waitForPendingMutations()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.mode, .settings)
        XCTAssertEqual(harness.store.itemCount, 1)
        XCTAssertTrue(harness.writer.payloads.isEmpty)
    }

    @MainActor
    func testReplacingActionsMenuWithOverlayOrSettingsDoesNotBumpSearchFocusAndCanFocusGuards() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        let item = try recordText("Hello world", source: nil, at: date(14, 0), in: harness.store)
        let controller = makeController(harness: harness)
        controller.viewModel.onOpenSettings = { [weak controller] in
            controller?.showSettings()
        }
        defer { controller.hide() }

        let shortcuts: [(String, UInt16, NSEvent.ModifierFlags, HistoryOverlay?, PanelMode)] = [
            ("⌘E", UInt16(kVK_ANSI_E), .command, .editContent, .history),
            ("⇧⌘R", UInt16(kVK_ANSI_R), [.command, .shift], .rename, .history),
            ("⌘Y", UInt16(kVK_ANSI_Y), .command, .quickLook, .history),
            ("⇧⌘X", UInt16(kVK_ANSI_X), [.command, .shift], .deleteRecent, .history),
            ("⌃⇧X", UInt16(kVK_ANSI_X), [.control, .shift], .clearConfirmation, .history),
            ("⌘,", UInt16(kVK_ANSI_Comma), .command, nil, .settings)
        ]

        for (label, keyCode, modifiers, expectedOverlay, expectedMode) in shortcuts {
            controller.show(previousApplication: nil)
            controller.viewModel.selectItem(item.id)
            XCTAssertTrue(controller.handlePanelKeyDown(keyCode: UInt16(kVK_ANSI_K), modifiers: .command), label)
            XCTAssertEqual(controller.viewModel.activeOverlay, .actionsMenu, label)

            let focusBefore = controller.viewModel.searchFocusRequestID
            XCTAssertTrue(controller.handlePanelKeyDown(keyCode: keyCode, modifiers: modifiers), label)
            XCTAssertEqual(controller.viewModel.searchFocusRequestID, focusBefore, "\(label) should not request search focus")
            XCTAssertEqual(controller.viewModel.activeOverlay, expectedOverlay, label)
            XCTAssertEqual(controller.mode, expectedMode, label)
        }

        // SingleLineSearchField.applyFocus honors canFocus guard.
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

        window.makeFirstResponder(nil)
        SingleLineSearchField.applyFocus(to: field, in: window, selectAll: false, canFocus: { false })
        XCTAssertTrue(window.firstResponder !== field.currentEditor())

        SingleLineSearchField.applyFocus(to: field, in: window, selectAll: false, canFocus: { true })
        XCTAssertTrue(window.firstResponder === field.currentEditor())
    }

    @MainActor
    func testMultiFileItemSkipsFilePreviewImageLoadWhileSingleFileStillLoads() async throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let imageURL = directory.appendingPathComponent("testImage.png")
        let notesURL = directory.appendingPathComponent("notes.txt")
        try makeTestPNG(width: 64, height: 48).write(to: imageURL)
        try Data("hello".utf8).write(to: notesURL)

        let multiFileItem = try record(
            PasteboardSnapshot(fileURLs: [imageURL, notesURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 0),
            in: store
        )
        let singleFileItem = try record(
            PasteboardSnapshot(fileURLs: [imageURL], pasteboardTypes: ["public.file-url"]),
            at: date(14, 1),
            in: store
        )

        let loader = GatedFileImageLoader()
        let cache = HistoryMediaCache(store: store, fileImageLoader: loader.load)

        XCTAssertNil(cache.filePreviewImage(for: multiFileItem))
        XCTAssertFalse(cache.isLoadingFileImagePreview(for: multiFileItem.id))
        XCTAssertNil(cache.fileImagePreviewTask(for: multiFileItem.id))
        XCTAssertTrue(loader.ranOnMainThread.isEmpty)

        XCTAssertNil(cache.filePreviewImage(for: singleFileItem))
        XCTAssertTrue(cache.isLoadingFileImagePreview(for: singleFileItem.id))
        let task = try XCTUnwrap(cache.fileImagePreviewTask(for: singleFileItem.id))
        await loader.waitUntilStarted()
        loader.open()
        await task.value
        let loaded = try XCTUnwrap(cache.filePreviewImage(for: singleFileItem))
        XCTAssertEqual(Int(loaded.size.width), 64)
        XCTAssertEqual(Int(loaded.size.height), 48)
    }

    @MainActor
    func testDeleteRecentReclampsSelectionAndRefreshesStaleCounts() async throws {
        let directory = try makeDirectory()
        var currentNow = defaultNow
        let harness = try makeHarness(directory: directory, nowProvider: { currentNow })
        let viewModel = harness.viewModel

        let recent = try recordText("Recent", source: nil, at: currentNow.addingTimeInterval(-2 * 60), in: harness.store)
        _ = try recordText("Older", source: nil, at: currentNow.addingTimeInterval(-30 * 60), in: harness.store)
        viewModel.reloadItems()

        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 0)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 1)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .oneHour), 2)

        _ = try harness.store.delete(id: recent.id)
        viewModel.reloadItems()
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 0)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fifteenMinutes), 0)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .oneHour), 1)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 2)
        viewModel.cancelDeleteRecent()

        // Advance now so a fresh item ages out of .fiveMinutes while overlay stays open.
        _ = try recordText("Aging", source: nil, at: currentNow.addingTimeInterval(-2 * 60), in: harness.store)
        viewModel.reloadItems()
        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 0)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 1)

        currentNow = currentNow.addingTimeInterval(4 * 60)
        let removed = await viewModel.confirmSelectedDeleteRecent()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 0)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fifteenMinutes), 1)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 1)

        viewModel.cancelDeleteRecent()
        currentNow = defaultNow
        _ = try recordText("Aging again", source: nil, at: currentNow.addingTimeInterval(-2 * 60), in: harness.store)
        viewModel.reloadItems()
        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 0)
        currentNow = currentNow.addingTimeInterval(4 * 60)
        viewModel.moveDeleteRecentSelection(delta: -1)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 0)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 1)

        // Pressing Down (+1) after row 0 ages out must also land on index 1 (.fifteenMinutes), not skip to .oneHour.
        viewModel.cancelDeleteRecent()
        currentNow = defaultNow
        _ = try recordText("Aging down", source: nil, at: currentNow.addingTimeInterval(-2 * 60), in: harness.store)
        viewModel.reloadItems()
        viewModel.requestDeleteRecent()
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 0)
        currentNow = currentNow.addingTimeInterval(4 * 60)
        viewModel.moveDeleteRecentSelection(delta: 1)
        XCTAssertEqual(viewModel.deleteRecentCount(for: .fiveMinutes), 0)
        XCTAssertEqual(viewModel.selectedDeleteRecentIndex, 1)
    }

    @MainActor
    func testDoubleHideWithoutRestoreFocusPreservesSuspendedPreviousApplication() throws {
        _ = NSApplication.shared
        let directory = try makeDirectory()
        let harness = try makeHarness(directory: directory)
        _ = try recordText("Keep target", source: nil, at: date(14, 0), in: harness.store)
        let controller = makeController(harness: harness)
        defer { controller.hide(restoreFocus: true) }

        let targetApp = StubRunningApplication(
            pid: 5150,
            bundleID: "com.apple.Notes",
            name: "Notes",
            terminated: false
        )

        controller.show(previousApplication: targetApp)
        controller.hide(restoreFocus: false)
        controller.hide(restoreFocus: false)

        controller.reappearPreservingState()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.viewModel.targetAppName, "Notes")
        XCTAssertEqual(controller.viewModel.targetApplication?.processIdentifier, 5150)
    }

    @MainActor
    @discardableResult
    private func loadImagePreview(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async throws -> NSImage {
        if viewModel.imagePreview(for: item)?.isThumbnailFallback != false {
            await viewModel.imagePreviewTask(for: item.id)?.value
        }
        let loaded = try XCTUnwrap(viewModel.imagePreview(for: item))
        XCTAssertFalse(loaded.isThumbnailFallback)
        return loaded.image
    }

    private func unwrapped<T>(
        _ value: T?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    private func checkNotNil<T>(
        _ value: T?,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertNotNil(value, message, file: file, line: line)
    }

    private func checkNil<T>(
        _ value: T?,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertNil(value, message, file: file, line: line)
    }

    @MainActor
    private func loadThumbnail(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async -> NSImage? {
        if let cached = viewModel.thumbnailImage(for: item) { return cached }
        await viewModel.thumbnailTask(for: item.id)?.value
        return viewModel.thumbnailImage(for: item)
    }

    @MainActor
    private func loadLinkPreviewImage(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async -> NSImage? {
        if let cached = viewModel.linkPreviewImage(for: item) { return cached }
        await viewModel.linkPreviewImageTask(for: item.id)?.value
        return viewModel.linkPreviewImage(for: item)
    }

    @MainActor
    private func loadLinkFavicon(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async -> NSImage? {
        if let cached = viewModel.linkFavicon(for: item) { return cached }
        await viewModel.linkFaviconTask(for: item.id)?.value
        return viewModel.linkFavicon(for: item)
    }

    @MainActor
    private func loadFileIcon(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async -> NSImage? {
        if let cached = viewModel.fileIcon(for: item) { return cached }
        guard let path = item.files.first?.path else { return nil }
        await viewModel.fileIconTask(forPath: path)?.value
        return viewModel.fileIcon(for: item)
    }

    @MainActor
    private func loadThumbnail(
        _ cache: HistoryMediaCache,
        for item: ClipboardItem
    ) async -> NSImage? {
        if let cached = cache.thumbnailImage(for: item) { return cached }
        await cache.thumbnailTask(for: item.id)?.value
        return cache.thumbnailImage(for: item)
    }

    @MainActor
    private func loadLinkPreviewImage(
        _ cache: HistoryMediaCache,
        for item: ClipboardItem
    ) async -> NSImage? {
        if let cached = cache.linkPreviewImage(for: item) { return cached }
        await cache.linkPreviewImageTask(for: item.id)?.value
        return cache.linkPreviewImage(for: item)
    }

    @MainActor
    private func loadLinkFavicon(
        _ cache: HistoryMediaCache,
        for item: ClipboardItem
    ) async -> NSImage? {
        if let cached = cache.linkFavicon(for: item) { return cached }
        await cache.linkFaviconTask(for: item.id)?.value
        return cache.linkFavicon(for: item)
    }

    @MainActor
    private func loadFilePreviewImage(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async -> NSImage? {
        if let cached = viewModel.filePreviewImage(for: item) {
            return cached
        }
        await viewModel.fileImagePreviewTask(for: item.id)?.value
        return viewModel.filePreviewImage(for: item)
    }

    @MainActor
    private func loadFileTextPreview(
        for item: ClipboardItem,
        in viewModel: HistoryViewModel
    ) async -> String? {
        if let cached = viewModel.fileTextPreview(for: item) {
            return cached
        }
        await viewModel.fileTextPreviewTask(for: item.id)?.value
        return viewModel.fileTextPreview(for: item)
    }

    @MainActor
    private func makeController(
        harness: HistoryViewModelHarness,
        initialPanelOrigin: PanelOrigin? = nil,
        imageSaver: any ImageSaving = FakeImageSaver(),
        now: @escaping () -> Date = { fixedDate(year: 2026, month: 12, day: 19, hour: 15) },
        isAppActive: @escaping () -> Bool = { NSApp?.isActive ?? false },
        mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
        onPanelOriginChanged: ((PanelOrigin?) -> Void)? = nil,
        notificationCenter: NotificationCenter = .default,
        addLocalKeyMonitor: @escaping (@escaping (NSEvent) -> NSEvent?) -> Any? = { handler in
            NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
        },
        addGlobalOutsideClickMonitor: @escaping (@escaping @Sendable (NSEvent) -> Void) -> Any? = { handler in
            NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                handler: handler
            )
        },
        removeEventMonitor: @escaping (Any) -> Void = { monitor in
            NSEvent.removeMonitor(monitor)
        }
    ) -> ClipboardPanelController {
        ClipboardPanelController(
            store: harness.store,
            initialPanelOrigin: initialPanelOrigin,
            accessibilityChecker: harness.trust,
            urlOpener: harness.urlOpener,
            fileRevealer: harness.fileRevealer,
            imageSaver: imageSaver,
            pasteDispatcher: harness.dispatcher,
            now: now,
            calendar: fixedCalendar(),
            isAppActive: isAppActive,
            mouseLocation: mouseLocation,
            onPanelOriginChanged: onPanelOriginChanged,
            notificationCenter: notificationCenter,
            addLocalKeyMonitor: addLocalKeyMonitor,
            addGlobalOutsideClickMonitor: addGlobalOutsideClickMonitor,
            removeEventMonitor: removeEventMonitor
        )
    }

    @MainActor
    private func makeHarness(
        directory: URL,
        trustInitially: Bool = false,
        configProvider: @escaping () -> BuferConfig = { .default },
        reopenPanel: ClosePanelRecorder = ClosePanelRecorder(),
        urlOpener: TestURLOpener = TestURLOpener(),
        imageSaver: any ImageSaving = FakeImageSaver(),
        imageAnnotator: any ImageAnnotating = FakeImageAnnotator(),
        itemSharer: FakeItemSharer = FakeItemSharer(),
        imageTextExtractor: any ImageTextExtracting = FakeImageTextExtractor(),
        linkMetadataFetcher: (any LinkMetadataFetching)? = nil,
        nowProvider: (() -> Date)? = nil,
        accessibilityAnnouncer: @escaping @MainActor (String) -> Void = { _ in }
    ) throws -> HistoryViewModelHarness {
        let store = HistoryStore(directoryURL: directory)
        let trust = TestAccessibilityTrustChecker(trusted: trustInitially)
        let writer = RecordingPasteboardWriter()
        let activator = FakeHistoryActivator()
        let modifierChecker = FakeHistoryModifierChecker()
        let poster = FakeHistoryEventPoster()
        let closePanel = ClosePanelRecorder()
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
        let resolvedNow = nowProvider ?? { now }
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
            now: resolvedNow,
            calendar: fixedCalendar(),
            configProvider: configProvider,
            accessibilityAnnouncer: accessibilityAnnouncer
        )
        return HistoryViewModelHarness(
            store: store,
            viewModel: viewModel,
            dispatcher: dispatcher,
            writer: writer,
            trust: trust,
            activator: activator,
            modifierChecker: modifierChecker,
            poster: poster,
            closePanel: closePanel,
            urlOpener: urlOpener,
            fileRevealer: fileRevealer,
            itemSharer: itemSharer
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

    private func makeManifestItem(
        type: ClipboardItemType,
        urlString: String?,
        plainText: String?,
        at date: Date
    ) -> ClipboardItem {
        ClipboardItem(
            id: UUID(),
            type: type,
            contentHash: UUID().uuidString,
            title: urlString ?? plainText ?? "",
            plainText: plainText,
            urlString: urlString,
            firstCopiedAt: date,
            lastCopiedAt: date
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
    let modifierChecker: FakeHistoryModifierChecker
    let poster: FakeHistoryEventPoster
    let closePanel: ClosePanelRecorder
    let urlOpener: TestURLOpener
    let fileRevealer: FakeHistoryFileRevealer
    let itemSharer: FakeItemSharer
}

@MainActor
private final class RecordingPasteboardWriter: PasteboardWriting {
    private(set) var payloads: [PasteboardPayload] = []
    private(set) var changeCount: Int = 0
    var shouldFailWrite: Bool = false

    @discardableResult
    func write(_ payload: PasteboardPayload) -> Int? {
        if shouldFailWrite {
            return nil
        }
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
    var result: ImageSaveResult
    private(set) var savedNames: [String] = []

    init(result: ImageSaveResult = .saved) {
        self.result = result
    }

    func savePNG(_ data: Data, suggestedName: String) -> ImageSaveResult {
        savedNames.append(suggestedName)
        guard !data.isEmpty else {
            return .failed
        }
        return result
    }
}

@MainActor
private final class ClosureImageSaver: ImageSaving {
    private let handler: @MainActor () -> ImageSaveResult

    init(handler: @escaping @MainActor () -> ImageSaveResult) {
        self.handler = handler
    }

    func savePNG(_ data: Data, suggestedName: String) -> ImageSaveResult {
        _ = (data, suggestedName)
        return handler()
    }
}

private final class StubRunningApplication: NSRunningApplication, @unchecked Sendable {
    private let stubPID: pid_t
    private let stubBundleID: String?
    private let stubLocalizedName: String?
    var stubIsTerminated: Bool

    init(pid: pid_t, bundleID: String?, name: String?, terminated: Bool) {
        self.stubPID = pid
        self.stubBundleID = bundleID
        self.stubLocalizedName = name
        self.stubIsTerminated = terminated
        super.init()
    }

    override var processIdentifier: pid_t { stubPID }
    override var bundleIdentifier: String? { stubBundleID }
    override var localizedName: String? { stubLocalizedName }
    override var isTerminated: Bool { stubIsTerminated }
}

@MainActor
private final class FakeImageAnnotator: ImageAnnotating {
    var shouldSucceed: Bool
    private(set) var openedNames: [String] = []

    init(shouldSucceed: Bool = true) {
        self.shouldSucceed = shouldSucceed
    }

    func openInPreview(_ data: Data, suggestedName: String) -> Bool {
        openedNames.append(suggestedName)
        return shouldSucceed && !data.isEmpty
    }
}

@MainActor
private final class FakeItemSharer: ItemSharing {
    var shouldSucceed: Bool
    private(set) var sharedBatches: [[Any]] = []

    init(shouldSucceed: Bool = true) {
        self.shouldSucceed = shouldSucceed
    }

    func share(items: [Any]) -> Bool {
        sharedBatches.append(items)
        return shouldSucceed && !items.isEmpty
    }
}

private final class FakeImageTextExtractor: ImageTextExtracting, @unchecked Sendable {
    private let lock = NSLock()
    var ocrResult: String?
    var qrResult: String?
    private var _ocrCallCount = 0
    private var _qrCallCount = 0

    var ocrCallCount: Int {
        lock.withLock { _ocrCallCount }
    }

    var qrCallCount: Int {
        lock.withLock { _qrCallCount }
    }

    init(ocrResult: String? = nil, qrResult: String? = nil) {
        self.ocrResult = ocrResult
        self.qrResult = qrResult
    }

    func extractText(from imageData: Data) async -> String? {
        lock.withLock { _ocrCallCount += 1 }
        return ocrResult
    }

    func extractQRCode(from imageData: Data) async -> String? {
        lock.withLock { _qrCallCount += 1 }
        return qrResult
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
    private var qrStarted = false
    private var cancelledOCR = false
    private var cancelledQR = false
    private var _cancellationCount = 0
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var qrStartWaiter: CheckedContinuation<Void, Never>?
    private var cancelWaiter: CheckedContinuation<Void, Never>?
    private var extractContinuation: CheckedContinuation<String?, Never>?
    private var qrContinuation: CheckedContinuation<String?, Never>?

    var cancellationCount: Int {
        lock.withLock { _cancellationCount }
    }

    func extractText(from imageData: Data) async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let (waiter, alreadyCancelled): (CheckedContinuation<Void, Never>?, Bool) = lock.withLock {
                    started = true
                    let current = startWaiter
                    startWaiter = nil
                    if cancelledOCR || Task.isCancelled {
                        return (current, true)
                    }
                    extractContinuation = continuation
                    return (current, false)
                }
                waiter?.resume()
                if alreadyCancelled {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            let (cont, cancelCont): (CheckedContinuation<String?, Never>?, CheckedContinuation<Void, Never>?) = lock.withLock {
                cancelledOCR = true
                _cancellationCount += 1
                let current = extractContinuation
                extractContinuation = nil
                let waiter = cancelWaiter
                cancelWaiter = nil
                return (current, waiter)
            }
            cont?.resume(returning: nil)
            cancelCont?.resume()
        }
    }

    func extractQRCode(from imageData: Data) async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let (waiter, alreadyCancelled): (CheckedContinuation<Void, Never>?, Bool) = lock.withLock {
                    qrStarted = true
                    let current = qrStartWaiter
                    qrStartWaiter = nil
                    if cancelledQR || Task.isCancelled {
                        return (current, true)
                    }
                    qrContinuation = continuation
                    return (current, false)
                }
                waiter?.resume()
                if alreadyCancelled {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            let (cont, cancelCont): (CheckedContinuation<String?, Never>?, CheckedContinuation<Void, Never>?) = lock.withLock {
                cancelledQR = true
                _cancellationCount += 1
                let current = qrContinuation
                qrContinuation = nil
                let waiter = cancelWaiter
                cancelWaiter = nil
                return (current, waiter)
            }
            cont?.resume(returning: nil)
            cancelCont?.resume()
        }
    }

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

    func waitForQRStart() async {
        await withCheckedContinuation { continuation in
            let alreadyStarted: Bool = lock.withLock {
                if qrStarted { return true }
                qrStartWaiter = continuation
                return false
            }
            if alreadyStarted {
                continuation.resume()
            }
        }
    }

    func waitForCancellation() async {
        await withCheckedContinuation { continuation in
            let alreadyCancelled: Bool = lock.withLock {
                if _cancellationCount > 0 { return true }
                cancelWaiter = continuation
                return false
            }
            if alreadyCancelled {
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

    func completeQR(with text: String?) {
        let cont: CheckedContinuation<String?, Never>? = lock.withLock {
            let current = qrContinuation
            qrContinuation = nil
            return current
        }
        cont?.resume(returning: text)
    }
}

/// Holds every decode until `open()`, so tests can interrupt a load that is already running.
private final class GatedPreviewDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var mainThreadFlags: [Bool] = []

    var ranOnMainThread: [Bool] {
        lock.withLock { mainThreadFlags }
    }

    @Sendable
    func decode(_ data: Data) -> DecodedImagePreview? {
        lock.withLock { mainThreadFlags.append(Thread.isMainThread) }
        guard gate.wait(timeout: .now() + 5) == .success else {
            return nil
        }
        return HistoryMediaCache.decodeImagePreview(from: data)
    }

    func open() {
        gate.signal()
    }

    func waitUntilStarted() async {
        for _ in 0..<500 where ranOnMainThread.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(ranOnMainThread.isEmpty, "Decode did not start")
    }
}

private final class GatedFileImageLoader: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var mainThreadFlags: [Bool] = []

    var ranOnMainThread: [Bool] {
        lock.withLock { mainThreadFlags }
    }

    @Sendable
    func load(_ path: String) -> CGImage? {
        lock.withLock { mainThreadFlags.append(Thread.isMainThread) }
        guard gate.wait(timeout: .now() + 5) == .success else {
            return nil
        }
        return HistoryMediaCache.readBoundedImageFile(atPath: path)
    }

    func open() {
        gate.signal()
    }

    func waitUntilStarted() async {
        for _ in 0..<500 where ranOnMainThread.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(ranOnMainThread.isEmpty, "File image load did not start")
    }
}

private final class GatedFileTextLoader: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var mainThreadFlags: [Bool] = []

    var ranOnMainThread: [Bool] {
        lock.withLock { mainThreadFlags }
    }

    @Sendable
    func load(_ path: String) -> String? {
        lock.withLock { mainThreadFlags.append(Thread.isMainThread) }
        guard gate.wait(timeout: .now() + 5) == .success else {
            return nil
        }
        return HistoryMediaCache.readTextFilePreview(atPath: path)
    }

    func open() {
        gate.signal()
    }

    func waitUntilStarted() async {
        for _ in 0..<500 where ranOnMainThread.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(ranOnMainThread.isEmpty, "File text load did not start")
    }
}

private func makeSolidCGImage(width: Int = 16, height: Int = 16) throws -> CGImage {
    let context = try XCTUnwrap(
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    )
    return try XCTUnwrap(context.makeImage())
}

private final class RecordingIconLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [String: CGImage]
    private var counts: [String: Int] = [:]

    init(images: [String: CGImage]) {
        self.images = images
    }

    func setImage(_ image: CGImage?, for key: String) {
        lock.withLock { images[key] = image }
    }

    func callCount(for key: String) -> Int {
        lock.withLock { counts[key, default: 0] }
    }

    @Sendable
    func load(_ key: String) -> CGImage? {
        lock.withLock {
            counts[key, default: 0] += 1
            return images[key]
        }
    }
}

private final class RecordingPathLoader<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedPaths: [String] = []
    private let handler: @Sendable (String) -> Value?

    init(handler: @escaping @Sendable (String) -> Value?) {
        self.handler = handler
    }

    var paths: [String] {
        lock.withLock { recordedPaths }
    }

    @Sendable
    func load(_ path: String) -> Value? {
        lock.withLock { recordedPaths.append(path) }
        return handler(path)
    }
}

private final class ConditionalLinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    private var enabled: Bool
    private let handler: @Sendable (String) -> LinkMetadataResult?

    init(enabled: Bool = true, handler: @escaping @Sendable (String) -> LinkMetadataResult?) {
        self.enabled = enabled
        self.handler = handler
    }

    var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }

    var requestedURLs: [String] {
        lock.withLock { urls }
    }

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        let shouldReturn: Bool = lock.withLock {
            urls.append(urlString)
            return enabled
        }
        guard shouldReturn else {
            return nil
        }
        return handler(urlString)
    }
}

private final class ConcurrencyTrackingLinkMetadataFetcher: LinkMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var startedURLs: [String] = []
    private var pendingFetches: [String: CheckedContinuation<LinkMetadataResult?, Never>] = [:]
    private var currentActive = 0
    private var maxActive = 0
    private var activeWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var totalStartedWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var urlStartWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    var activeCount: Int {
        lock.withLock { currentActive }
    }

    var maxObservedConcurrency: Int {
        lock.withLock { maxActive }
    }

    var inFlightURLs: [String] {
        lock.withLock { Array(pendingFetches.keys) }
    }

    func fetchMetadata(for urlString: String) async -> LinkMetadataResult? {
        await withCheckedContinuation { continuation in
            let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
                startedURLs.append(urlString)
                pendingFetches[urlString] = continuation
                currentActive += 1
                if currentActive > maxActive {
                    maxActive = currentActive
                }
                var ready: [CheckedContinuation<Void, Never>] = urlStartWaiters.removeValue(forKey: urlString) ?? []
                activeWaiters.removeAll { waiter in
                    if currentActive >= waiter.target {
                        ready.append(waiter.continuation)
                        return true
                    }
                    return false
                }
                totalStartedWaiters.removeAll { waiter in
                    if startedURLs.count >= waiter.target {
                        ready.append(waiter.continuation)
                        return true
                    }
                    return false
                }
                return ready
            }
            for waiter in waitersToResume {
                waiter.resume()
            }
        }
    }

    func waitForActiveCount(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let satisfied: Bool = lock.withLock {
                if currentActive >= target {
                    return true
                }
                activeWaiters.append((target: target, continuation: continuation))
                return false
            }
            if satisfied {
                continuation.resume()
            }
        }
    }

    func waitForTotalStarted(_ target: Int) async {
        await withCheckedContinuation { continuation in
            let satisfied: Bool = lock.withLock {
                if startedURLs.count >= target {
                    return true
                }
                totalStartedWaiters.append((target: target, continuation: continuation))
                return false
            }
            if satisfied {
                continuation.resume()
            }
        }
    }

    func waitForStart(url: String) async {
        await withCheckedContinuation { continuation in
            let alreadyStarted: Bool = lock.withLock {
                if startedURLs.contains(url) {
                    return true
                }
                urlStartWaiters[url, default: []].append(continuation)
                return false
            }
            if alreadyStarted {
                continuation.resume()
            }
        }
    }

    func complete(url: String, title: String) {
        let cont: CheckedContinuation<LinkMetadataResult?, Never>? = lock.withLock {
            guard let continuation = pendingFetches.removeValue(forKey: url) else {
                return nil
            }
            currentActive -= 1
            return continuation
        }
        cont?.resume(returning: LinkMetadataResult(pageTitle: title, previewImageData: nil, faviconData: nil))
    }
}
