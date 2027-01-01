import AppKit
import BuferCore
import Foundation
import XCTest
@testable import Bufer

@MainActor
final class PasteDispatcherTests: XCTestCase {
    private func makeTextItem(
        plainText: String = "hello",
        urlString: String? = nil,
        files: [FileEntryMetadata] = []
    ) -> ClipboardItem {
        makeItem(
            type: .text,
            title: "hello",
            plainText: plainText,
            urlString: urlString,
            files: files
        )
    }

    func testTrustedPasteWritesPayloadSuppressesEchoAndPostsCommandV() async {
        let system = DispatcherSystem()
        system.loader.payload = PasteboardPayload(
            plainText: "hello",
            rtfData: Data("{\\rtf1 hello}".utf8),
            htmlData: Data("<b>hello</b>".utf8)
        )
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(system.writer.writtenPayloads.count, 1)
        XCTAssertEqual(system.writer.writtenPayloads[0].plainText, "hello")
        XCTAssertEqual(system.writer.writtenPayloads[0].rtfData, Data("{\\rtf1 hello}".utf8))
        XCTAssertEqual(system.writer.writtenPayloads[0].htmlData, Data("<b>hello</b>".utf8))
        XCTAssertEqual(system.recorder.suppressedCounts, [11])
        XCTAssertEqual(system.recorder.closedCount, 1)
        XCTAssertEqual(system.poster.postCount, 1)
        XCTAssertEqual(system.activator.yieldedTargets.count, 1)
        XCTAssertEqual(system.activator.activationRequests.count, 1)
        XCTAssertEqual(system.activator.yieldedTargets.first === system.target, true)
        XCTAssertEqual(system.activator.activationRequests.first === system.target, true)
        XCTAssertEqual(
            system.recorder.events,
            ["write", "close", "yield", "activate", "post"]
        )
        XCTAssertTrue(system.sleeps.durations.isEmpty)
    }

    func testUntrustedPasteFallsBackToCopyOnlyWithoutSyntheticEvent() async {
        let system = DispatcherSystem()
        system.trust.trusted = false
        system.activator.defaultFrontmost = false
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .copiedOnly)
        XCTAssertEqual(system.writer.writtenPayloads.count, 1)
        XCTAssertEqual(system.recorder.suppressedCounts, [11])
        XCTAssertEqual(system.recorder.closedCount, 1)
        XCTAssertEqual(system.activator.activationRequests.count, 1)
        XCTAssertEqual(system.activator.frontmostCallCount, 0)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.sleeps.durations, [])
    }

    func testCopyOnlyModeRestoresFocusWithoutPostingEvenWhenTrusted() async {
        let system = DispatcherSystem()
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .copyOnly,
            target: system.target
        )

        XCTAssertEqual(outcome, .copiedOnly)
        XCTAssertEqual(system.writer.writtenPayloads.count, 1)
        XCTAssertEqual(system.recorder.suppressedCounts, [11])
        XCTAssertEqual(system.recorder.closedCount, 1)
        XCTAssertEqual(system.activator.yieldedTargets.count, 1)
        XCTAssertEqual(system.activator.activationRequests.count, 1)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.recorder.events, ["write", "close", "yield", "activate"])
    }

    func testPasteWithoutFormattingStripsRichTextURLImageAndFiles() async {
        let system = DispatcherSystem()
        let png = makeTestPNG()
        let fileURL = URL(fileURLWithPath: "/tmp/example.txt")
        system.loader.payload = PasteboardPayload(
            plainText: "hello",
            rtfData: Data("{\\rtf1 hello}".utf8),
            htmlData: Data("<b>hello</b>".utf8),
            urlString: "https://example.com",
            imagePNGData: png,
            fileURLs: [fileURL]
        )
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: true,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(system.writer.writtenPayloads.count, 1)
        XCTAssertEqual(system.writer.writtenPayloads[0], PasteboardPayload(plainText: "hello"))
        XCTAssertNil(system.writer.writtenPayloads[0].rtfData)
        XCTAssertNil(system.writer.writtenPayloads[0].htmlData)
        XCTAssertNil(system.writer.writtenPayloads[0].urlString)
        XCTAssertNil(system.writer.writtenPayloads[0].imagePNGData)
        XCTAssertEqual(system.writer.writtenPayloads[0].fileURLs, [])
        XCTAssertEqual(system.poster.postCount, 1)
    }

    func testPlainTextOnlyFallsBackToURLStringWhenPlainTextIsMissing() {
        let payload = PasteboardPayload(urlString: "https://example.com")
        XCTAssertEqual(payload.plainTextOnlyVariant(), PasteboardPayload(plainText: "https://example.com"))

        let filePayload = PasteboardPayload(fileURLs: [URL(fileURLWithPath: "/tmp/a.txt")])
        XCTAssertEqual(filePayload.plainTextOnlyVariant(), PasteboardPayload(plainText: "/tmp/a.txt"))
    }

    func testTrustedPasteCancelsWhenTargetTerminatesBeforeActivation() async {
        let system = DispatcherSystem()
        system.activator.terminated = true
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.recorder.closedCount, 1)
        XCTAssertEqual(system.activator.yieldedTargets.count, 0)
        XCTAssertEqual(system.activator.activationRequests.count, 0)
        XCTAssertEqual(system.poster.postCount, 0)
    }

    func testTrustedPasteCancelsWhenFrontmostTimeoutExpires() async {
        let system = DispatcherSystem(activationPollAttempts: 3)
        system.activator.defaultFrontmost = false
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.activator.frontmostCallCount, 3)
        XCTAssertEqual(
            system.sleeps.durations,
            Array(repeating: PasteDispatcher.activationPollInterval, count: 2)
        )
    }

    func testTrustedPasteCancelsWhenTargetTerminatesDuringActivationPolling() async {
        let system = DispatcherSystem(activationPollAttempts: 4)
        system.activator.defaultFrontmost = false
        system.activator.terminationResponses = [false, false, true]
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertLessThanOrEqual(system.activator.frontmostCallCount, 1)
    }

    func testTrustedPasteCancelsWhenFocusShiftsBeforePosting() async {
        let system = DispatcherSystem()
        system.activator.frontmostResponses = [true, false]
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.activator.frontmostCallCount, 2)
    }

    func testTrustedPasteCancelsWhenPasteboardChangesExternallyBeforePosting() async {
        let system = DispatcherSystem()
        system.activator.onRequestActivation = { [writer = system.writer] in
            writer.changeCount += 1
        }
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.writer.changeCount, 12)
    }

    func testModifierWaitTimeoutCancelsSyntheticPaste() async {
        let system = DispatcherSystem(modifierWaitAttempts: 3)
        system.modifiers.alwaysHeld = true
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(
            system.sleeps.durations,
            Array(repeating: PasteDispatcher.modifierPollInterval, count: 2)
        )
    }

    func testTrustedPasteWithoutTargetFallsBackToCopyOnly() async {
        let system = DispatcherSystem()
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: nil
        )

        XCTAssertEqual(outcome, .copiedOnly)
        XCTAssertEqual(system.recorder.closedCount, 1)
        XCTAssertEqual(system.recorder.suppressedCounts, [11])
        XCTAssertEqual(system.activator.activationRequests.count, 0)
        XCTAssertEqual(system.poster.postCount, 0)
    }

    func testSystemPasteboardWriterWritesAllTypesAndPlainTextOnly() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let writer = SystemPasteboardWriter(pasteboard: pasteboard)
        let png = makeTestPNG()
        let fileURL = URL(fileURLWithPath: "/tmp/example.txt")
        let payload = PasteboardPayload(
            plainText: "Hello",
            rtfData: Data("{\\rtf1 Hello}".utf8),
            htmlData: Data("<b>Hello</b>".utf8),
            urlString: "https://example.com",
            imagePNGData: png,
            fileURLs: [fileURL]
        )

        let changeCount = writer.write(payload)
        XCTAssertEqual(changeCount, pasteboard.changeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello")
        XCTAssertEqual(pasteboard.data(forType: .rtf), payload.rtfData)
        XCTAssertEqual(pasteboard.data(forType: .html), payload.htmlData)
        XCTAssertEqual(pasteboard.string(forType: .URL), "https://example.com")
        XCTAssertEqual(pasteboard.data(forType: .png), png)
        let fileItem = try XCTUnwrap(
            pasteboard.pasteboardItems?.first { $0.types.contains(.fileURL) }
        )
        XCTAssertEqual(fileItem.string(forType: .fileURL), fileURL.absoluteString)

        let plainOnly = PasteboardPayload(plainText: "plain only")
        let plainChangeCount = writer.write(plainOnly)
        XCTAssertEqual(plainChangeCount, pasteboard.changeCount)
        let plainTypes = Set((pasteboard.types ?? []).map(\.rawValue))
        XCTAssertEqual(plainTypes.subtracting(["NSStringPboardType"]), ["public.utf8-plain-text"])
        XCTAssertFalse(plainTypes.contains("public.rtf"))
        XCTAssertFalse(plainTypes.contains("public.html"))
        XCTAssertFalse(plainTypes.contains("public.png"))
        XCTAssertFalse(plainTypes.contains("public.url"))
        XCTAssertFalse(plainTypes.contains("public.file-url"))
        XCTAssertEqual(pasteboard.string(forType: .string), "plain only")
        XCTAssertNil(pasteboard.data(forType: .rtf))
        XCTAssertNil(pasteboard.data(forType: .png))
    }

    func testHistoryStorePayloadLoaderReadsRichTextBlobs() throws {
        let directory = try makeTestDirectory(prefix: "BuferPayloadLoader")
        defer { removeTestDirectory(directory) }
        let store = HistoryStore(directoryURL: directory)
        let rtf = Data("{\\rtf1 hello}".utf8)
        let html = Data("<b>hello</b>".utf8)
        let recorded = try XCTUnwrap(
            store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "hello",
                    rtfData: rtf,
                    htmlData: html
                )
            )
        )
        let loader = HistoryStorePastePayloadLoader(store: store)
        let payload = loader.loadPayload(for: recorded)
        XCTAssertEqual(payload.plainText, "hello")
        XCTAssertEqual(payload.rtfData, rtf)
        XCTAssertEqual(payload.htmlData, html)
    }

    func testSystemPasteboardWriterEmptyPayloadLeavesClipboardUntouched() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("keep me", forType: .string)
        let changeCountBefore = pasteboard.changeCount
        let writer = SystemPasteboardWriter(pasteboard: pasteboard)

        XCTAssertNil(writer.write(PasteboardPayload()))
        XCTAssertEqual(pasteboard.string(forType: .string), "keep me")
        XCTAssertEqual(pasteboard.changeCount, changeCountBefore)
    }

    func testSystemPasteboardWriterMergesRichTypesAndWritesFileURLsAsSeparateItems() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("bufer.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("seed", forType: .string)
        let changeCountBefore = pasteboard.changeCount

        let writer = SystemPasteboardWriter(pasteboard: pasteboard)
        let png = makeTestPNG(width: 4, height: 4)
        let rtf = Data("{\\rtf1 Merged}".utf8)
        let html = Data("<b>Merged</b>".utf8)
        let fileURL1 = URL(fileURLWithPath: "/tmp/first.txt")
        let fileURL2 = URL(fileURLWithPath: "/tmp/second.png")
        let nonFileHTTPS = try XCTUnwrap(URL(string: "https://example.com/not-a-file"))
        let nonFileCustom = try XCTUnwrap(URL(string: "custom://resource"))
        let payload = PasteboardPayload(
            plainText: "Merged",
            rtfData: rtf,
            htmlData: html,
            urlString: "https://example.com",
            imagePNGData: png,
            fileURLs: [fileURL1, nonFileHTTPS, nonFileCustom, fileURL2]
        )

        let returnedChangeCount = try XCTUnwrap(writer.write(payload))
        XCTAssertGreaterThan(returnedChangeCount, changeCountBefore)
        XCTAssertEqual(returnedChangeCount, pasteboard.changeCount)
        XCTAssertEqual(writer.changeCount, pasteboard.changeCount)

        let items = try XCTUnwrap(pasteboard.pasteboardItems)
        XCTAssertEqual(items.count, 3, "Expected 1 merged main item plus 2 valid file URL items")

        let mainItem = items[0]
        XCTAssertEqual(mainItem.string(forType: .string), "Merged")
        XCTAssertEqual(mainItem.data(forType: .rtf), rtf)
        XCTAssertEqual(mainItem.data(forType: .html), html)
        XCTAssertEqual(mainItem.string(forType: .URL), "https://example.com")
        XCTAssertEqual(mainItem.data(forType: .png), png)
        XCTAssertNil(mainItem.string(forType: .fileURL))

        XCTAssertEqual(items[1].string(forType: .fileURL), fileURL1.absoluteString)
        XCTAssertNil(items[1].string(forType: .string))
        XCTAssertNil(items[1].data(forType: .rtf))
        XCTAssertNil(items[1].data(forType: .html))
        XCTAssertNil(items[1].string(forType: .URL))
        XCTAssertNil(items[1].data(forType: .png))

        XCTAssertEqual(items[2].string(forType: .fileURL), fileURL2.absoluteString)
        XCTAssertNil(items[2].string(forType: .string))
    }

    func testSystemPasteboardWriterSkipsNonFileURLsAndHandlesFileOnlyPayload() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("bufer.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("preserve me", forType: .string)
        let changeCountBefore = pasteboard.changeCount
        let writer = SystemPasteboardWriter(pasteboard: pasteboard)

        let nonFileURL = try XCTUnwrap(URL(string: "https://example.com/file"))
        let onlyUnwritable = PasteboardPayload(
            plainText: "",
            rtfData: Data(),
            htmlData: Data(),
            urlString: "",
            imagePNGData: Data(),
            fileURLs: [nonFileURL]
        )
        XCTAssertNil(writer.write(onlyUnwritable))
        XCTAssertEqual(pasteboard.string(forType: .string), "preserve me")
        XCTAssertEqual(pasteboard.changeCount, changeCountBefore)

        let fileA = URL(fileURLWithPath: "/tmp/a.txt")
        let fileB = URL(fileURLWithPath: "/tmp/b.txt")
        let returnedChangeCount = try XCTUnwrap(
            writer.write(PasteboardPayload(fileURLs: [fileA, nonFileURL, fileB]))
        )
        XCTAssertGreaterThan(returnedChangeCount, changeCountBefore)
        XCTAssertEqual(returnedChangeCount, pasteboard.changeCount)
        let items = try XCTUnwrap(pasteboard.pasteboardItems)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map { $0.string(forType: .fileURL) }, [fileA.absoluteString, fileB.absoluteString])
    }

    func testWriterRejectionReturnsFailedWithoutSuppressingChangeCountOrPosting() async {
        let system = DispatcherSystem()
        system.writer.returnsNil = true
        let item = makeTextItem()

        let outcome = await system.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: system.target
        )

        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(system.writer.writtenPayloads.count, 1)
        XCTAssertEqual(system.recorder.suppressedCounts, [])
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.activator.activationRequests.count, 0)
    }

    func testMissingBlobPayloadReturnsFailedAndKeepsExistingClipboard() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("existing clipboard", forType: .string)
        let changeCountBefore = pasteboard.changeCount

        let directory = try makeTestDirectory(prefix: "BuferMissingBlob")
        defer { removeTestDirectory(directory) }
        let store = HistoryStore(directoryURL: directory)
        let item = try XCTUnwrap(
            store.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(width: 16, height: 16), imageIsPNG: true),
                config: .default
            )
        )
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.removeItem(at: blobsDirectory)

        let recorder = DispatchRecorder()
        let trust = TestAccessibilityTrustChecker()
        let activator = ActivatorStub()
        let poster = EventPosterStub()
        let dispatcher = PasteDispatcher(
            trustChecker: trust,
            pasteboard: SystemPasteboardWriter(pasteboard: pasteboard),
            payloadLoader: HistoryStorePastePayloadLoader(store: store),
            activator: activator,
            modifierChecker: ModifierStateStub(),
            eventPoster: poster,
            closePanel: { recorder.closedCount += 1 },
            suppressChangeCount: { recorder.suppressedCounts.append($0) },
            sleep: { _ in },
            activationPollAttempts: 1,
            modifierWaitAttempts: 1
        )
        let target = TargetApplication(
            processIdentifier: 4_242,
            bundleIdentifier: "com.example.App",
            localizedName: "Example"
        )

        let outcome = await dispatcher.paste(item: item, target: target)

        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(pasteboard.string(forType: .string), "existing clipboard")
        XCTAssertEqual(pasteboard.changeCount, changeCountBefore)
        XCTAssertEqual(recorder.suppressedCounts, [])
        XCTAssertEqual(poster.postCount, 0)
        XCTAssertEqual(recorder.closedCount, 0)
    }

    func testKeepPanelOpenHappyPathReopenBranchesAndOverlapGuard() async {
        let system = DispatcherSystem(activationPollAttempts: 2, modifierWaitAttempts: 2)
        let item = makeTextItem()

        let outcome = await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(system.poster.postCount, 1)
        XCTAssertEqual(system.recorder.reopenedCount, 1)
        XCTAssertTrue(system.sleeps.durations.contains(.milliseconds(120)))

        system.activator.terminated = true
        let terminatedOutcome = await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        XCTAssertEqual(terminatedOutcome, .cancelled)
        XCTAssertEqual(system.recorder.reopenedCount, 2)

        system.activator.terminated = false
        system.activator.defaultFrontmost = false
        let activationTimeout = await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        XCTAssertEqual(activationTimeout, .cancelled)
        XCTAssertEqual(system.recorder.reopenedCount, 3)

        system.activator.defaultFrontmost = true
        system.modifiers.alwaysHeld = true
        let modifierTimeout = await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        XCTAssertEqual(modifierTimeout, .cancelled)
        XCTAssertEqual(system.recorder.reopenedCount, 4)

        system.modifiers.alwaysHeld = false
        system.trust.trusted = false
        let closedBeforeUntrusted = system.recorder.closedCount
        let reopenedBeforeUntrusted = system.recorder.reopenedCount
        let untrusted = await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        XCTAssertEqual(untrusted, .copiedOnly)
        XCTAssertEqual(system.recorder.closedCount, closedBeforeUntrusted)
        XCTAssertEqual(system.recorder.reopenedCount, reopenedBeforeUntrusted)

        system.trust.trusted = true
        system.activator.frontmostResponses = [false, true, true]
        let reopenedBeforeOverlap = system.recorder.reopenedCount
        let firstTask = Task { @MainActor in
            await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        }
        await Task.yield()
        let secondOutcome = await system.dispatcher.pasteAndKeepOpen(item: item, target: system.target)
        let firstOutcome = await firstTask.value
        XCTAssertEqual(firstOutcome, .cancelled)
        XCTAssertEqual(secondOutcome, .pasted)
        XCTAssertEqual(system.recorder.reopenedCount, reopenedBeforeOverlap + 1)
    }

    func testPastePNGFailureAndPlainTextPayloadLoader() async throws {
        let system = DispatcherSystem()
        system.loader.payload = PasteboardPayload(plainText: "not an image")
        let outcome = await system.dispatcher.pastePNG(item: makeTextItem(), target: system.target)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(system.poster.postCount, 0)

        let png = makeTestPNG(width: 8, height: 8)
        system.loader.payload = PasteboardPayload(plainText: "ignored", imagePNGData: png)
        let ok = await system.dispatcher.pastePNG(item: makeTextItem(), target: system.target)
        XCTAssertEqual(ok, .pasted)
        XCTAssertEqual(system.writer.writtenPayloads.last, PasteboardPayload(imagePNGData: png))

        let directory = try makeTestDirectory(prefix: "BuferPlainLoader")
        defer { removeTestDirectory(directory) }
        let store = HistoryStore(directoryURL: directory)
        let rtf = Data("{\\rtf1 hello}".utf8)
        let recorded = try XCTUnwrap(
            store.record(snapshot: PasteboardSnapshot(plainText: "hello", rtfData: rtf))
        )
        let loader = HistoryStorePastePayloadLoader(store: store)
        let plain = loader.loadPlainTextPayload(for: recorded)
        XCTAssertEqual(plain, PasteboardPayload(plainText: "hello"))
    }

    func testPasteKeyCodeResolverResolvesValidKeyCodeAndFallsBackToANSIV() {
        let resolved = PasteKeyCodeResolver.resolveCurrentPasteKeyCode()
        XCTAssertTrue((0...127).contains(resolved))

        let fallback = CGKeyCode(HotkeyDescriptor.kVK_ANSI_V)
        XCTAssertEqual(PasteKeyCodeResolver.resolveVirtualKeyCode(in: nil), fallback)
        XCTAssertEqual(PasteKeyCodeResolver.resolveVirtualKeyCode(in: Data()), fallback)
        XCTAssertEqual(
            PasteKeyCodeResolver.resolveVirtualKeyCode(in: Data(repeating: 0, count: 64)),
            fallback
        )
        XCTAssertEqual(
            PasteKeyCodeResolver.resolveVirtualKeyCode(
                for: "\u{FFFF}",
                in: PasteKeyCodeResolver.currentASCIICapableLayoutData()
            ),
            fallback
        )
    }

    func testPasteKeyCodeResolverCachesAndInvalidatesOnInputSourceChange() {
        let notificationCenter = NotificationCenter()
        var resolveCount = 0
        var resolvedSequence: [CGKeyCode] = [0x2F, CGKeyCode(HotkeyDescriptor.kVK_ANSI_V)]
        let resolver = PasteKeyCodeResolver(
            notificationCenter: notificationCenter,
            resolveKeyCode: {
                resolveCount += 1
                return resolvedSequence.removeFirst()
            }
        )

        XCTAssertEqual(resolver.resolvedPasteKeyCode(), 0x2F)
        XCTAssertEqual(resolver.resolvedPasteKeyCode(), 0x2F)
        XCTAssertEqual(resolveCount, 1)

        notificationCenter.post(
            name: PasteKeyCodeResolver.inputSourceChangedNotificationName,
            object: nil
        )

        XCTAssertEqual(resolver.resolvedPasteKeyCode(), CGKeyCode(HotkeyDescriptor.kVK_ANSI_V))
        XCTAssertEqual(resolver.resolvedPasteKeyCode(), CGKeyCode(HotkeyDescriptor.kVK_ANSI_V))
        XCTAssertEqual(resolveCount, 2)
    }

    func testSupersedingDispatchImmediatelyShortCircuitsActivationAndModifierWaitLoops() async {
        let item = makeTextItem()

        let activationSystem = DispatcherSystem(activationPollAttempts: 20, modifierWaitAttempts: 20)
        activationSystem.activator.defaultFrontmost = false
        let firstActivationTask = Task { @MainActor in
            await activationSystem.dispatcher.dispatch(
                item: item,
                plainTextOnly: false,
                mode: .paste,
                target: activationSystem.target
            )
        }
        await Task.yield()
        activationSystem.activator.defaultFrontmost = true
        let secondActivationOutcome = await activationSystem.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: activationSystem.target
        )
        let firstActivationOutcome = await firstActivationTask.value

        XCTAssertEqual(firstActivationOutcome, .cancelled)
        XCTAssertEqual(secondActivationOutcome, .pasted)
        XCTAssertEqual(activationSystem.poster.postCount, 1)
        XCTAssertEqual(
            activationSystem.activator.frontmostCallCount,
            3,
            "Expected 1 poll from the superseded dispatch and 2 checks from the second"
        )
        XCTAssertEqual(activationSystem.sleeps.durations, [PasteDispatcher.activationPollInterval])

        let modifierSystem = DispatcherSystem(activationPollAttempts: 20, modifierWaitAttempts: 40)
        modifierSystem.modifiers.alwaysHeld = true
        let firstModifierTask = Task { @MainActor in
            await modifierSystem.dispatcher.dispatch(
                item: item,
                plainTextOnly: false,
                mode: .paste,
                target: modifierSystem.target
            )
        }
        await Task.yield()
        modifierSystem.modifiers.alwaysHeld = false
        let secondModifierOutcome = await modifierSystem.dispatcher.dispatch(
            item: item,
            plainTextOnly: false,
            mode: .paste,
            target: modifierSystem.target
        )
        let firstModifierOutcome = await firstModifierTask.value

        XCTAssertEqual(firstModifierOutcome, .cancelled)
        XCTAssertEqual(secondModifierOutcome, .pasted)
        XCTAssertEqual(modifierSystem.poster.postCount, 1)
        XCTAssertEqual(
            modifierSystem.modifiers.checkCount,
            2,
            "Expected 1 check from the superseded dispatch and 1 from the second"
        )
        XCTAssertEqual(modifierSystem.sleeps.durations, [PasteDispatcher.modifierPollInterval])
    }

    func testCancelledTaskShortCircuitsWaitLoopsAndSkipsPosting() async {
        let system = DispatcherSystem(activationPollAttempts: 20, modifierWaitAttempts: 40)
        system.activator.defaultFrontmost = false
        let item = makeTextItem()

        let task = Task { @MainActor in
            await system.dispatcher.dispatch(
                item: item,
                plainTextOnly: false,
                mode: .paste,
                target: system.target
            )
        }
        await Task.yield()
        task.cancel()
        let outcome = await task.value

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(system.poster.postCount, 0)
        XCTAssertEqual(system.activator.frontmostCallCount, 1)
        XCTAssertEqual(system.sleeps.durations, [PasteDispatcher.activationPollInterval])
    }

    func testSupersedingDispatchDuringAsyncLoadPreventsStalePasteboardWrite() async {
        let loader = TrackingAsyncPayloadLoaderStub()
        let system = DispatcherSystem(payloadLoader: loader)
        let firstItem = makeTextItem(plainText: "first")
        let secondItem = makeTextItem(plainText: "second")

        loader.suspendNextPayloadLoad = true
        let firstTask = Task { @MainActor in
            await system.dispatcher.paste(item: firstItem, target: system.target)
        }
        await Task.yield()

        loader.payload = PasteboardPayload(plainText: "second")
        let secondOutcome = await system.dispatcher.paste(item: secondItem, target: system.target)
        loader.resumeSuspendedPayloadLoad(with: PasteboardPayload(plainText: "first"))
        let firstOutcome = await firstTask.value

        XCTAssertEqual(firstOutcome, .cancelled)
        XCTAssertEqual(secondOutcome, .pasted)
        XCTAssertEqual(system.writer.writtenPayloads, [PasteboardPayload(plainText: "second")])
        XCTAssertEqual(system.poster.postCount, 1)
    }

    func testPastePNGLoadsOnlyPNGDataWithoutReadingRichText() async throws {
        let png = makeTestPNG(width: 8, height: 8)
        let trackingLoader = TrackingAsyncPayloadLoaderStub()
        trackingLoader.payload = PasteboardPayload(
            plainText: "should not be read",
            rtfData: Data("{\\rtf1 unused}".utf8),
            htmlData: Data("<b>unused</b>".utf8),
            imagePNGData: png
        )
        trackingLoader.imagePNGData = png
        let system = DispatcherSystem(payloadLoader: trackingLoader)

        let outcome = await system.dispatcher.pastePNG(item: makeTextItem(), target: system.target)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(trackingLoader.loadImagePNGDataAsyncCount, 1)
        XCTAssertEqual(trackingLoader.loadPayloadCount, 0)
        XCTAssertEqual(trackingLoader.loadPayloadAsyncCount, 0)
        XCTAssertEqual(trackingLoader.loadPlainTextPayloadCount, 0)
        XCTAssertEqual(system.writer.writtenPayloads, [PasteboardPayload(imagePNGData: png)])

        let directory = try makeTestDirectory(prefix: "BuferAsyncPayloadLoader")
        defer { removeTestDirectory(directory) }
        let store = HistoryStore(directoryURL: directory)
        let rtf = Data("{\\rtf1 rich}".utf8)
        let html = Data("<b>rich</b>".utf8)
        let richItem = try XCTUnwrap(
            store.record(
                snapshot: PasteboardSnapshot(plainText: "rich", rtfData: rtf, htmlData: html)
            )
        )
        let imageItem = try XCTUnwrap(
            store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true)
            )
        )
        let storeLoader = HistoryStorePastePayloadLoader(store: store)

        let asyncRichPayload = await storeLoader.loadPayloadAsync(for: richItem)
        XCTAssertEqual(asyncRichPayload.plainText, "rich")
        XCTAssertEqual(asyncRichPayload.rtfData, rtf)
        XCTAssertEqual(asyncRichPayload.htmlData, html)
        XCTAssertNil(asyncRichPayload.imagePNGData)

        let richItemPNG = await storeLoader.loadImagePNGDataAsync(for: richItem)
        XCTAssertNil(richItemPNG)

        let loadedPNG = await storeLoader.loadImagePNGDataAsync(for: imageItem)
        XCTAssertEqual(loadedPNG, png)

        let asyncImagePayload = await storeLoader.loadPayloadAsync(for: imageItem)
        XCTAssertEqual(asyncImagePayload.imagePNGData, png)
        XCTAssertNil(asyncImagePayload.rtfData)
        XCTAssertNil(asyncImagePayload.htmlData)
    }

    func testPostActivationSettleDelayRunsOnNonFrontmostTransitionAndGuardsBeforePosting() async {
        XCTAssertEqual(PasteDispatcher.postActivationSettleDelay, .milliseconds(25))
        let item = makeTextItem()

        let happySystem = DispatcherSystem(
            activationPollAttempts: 4,
            postActivationSettleDelay: .milliseconds(30)
        )
        happySystem.activator.frontmostResponses = [false, true, true]
        let happyOutcome = await happySystem.dispatcher.paste(item: item, target: happySystem.target)

        XCTAssertEqual(happyOutcome, .pasted)
        XCTAssertEqual(happySystem.poster.postCount, 1)
        XCTAssertEqual(happySystem.activator.frontmostCallCount, 3)
        XCTAssertEqual(
            happySystem.sleeps.durations,
            [PasteDispatcher.activationPollInterval, .milliseconds(30)]
        )

        let focusLostSystem = DispatcherSystem(
            activationPollAttempts: 4,
            postActivationSettleDelay: .milliseconds(30)
        )
        focusLostSystem.activator.frontmostResponses = [false, true, false]
        let focusLostOutcome = await focusLostSystem.dispatcher.paste(
            item: item,
            target: focusLostSystem.target
        )

        XCTAssertEqual(focusLostOutcome, .cancelled)
        XCTAssertEqual(focusLostSystem.poster.postCount, 0)
        XCTAssertEqual(
            focusLostSystem.sleeps.durations,
            [PasteDispatcher.activationPollInterval, .milliseconds(30)]
        )

        let pasteboardChangedSystem = DispatcherSystem(
            activationPollAttempts: 4,
            postActivationSettleDelay: .milliseconds(30)
        )
        pasteboardChangedSystem.activator.frontmostResponses = [false, true, true]
        pasteboardChangedSystem.onSleep = { [writer = pasteboardChangedSystem.writer] duration in
            if duration == .milliseconds(30) {
                writer.changeCount += 1
            }
        }
        let pasteboardChangedOutcome = await pasteboardChangedSystem.dispatcher.paste(
            item: item,
            target: pasteboardChangedSystem.target
        )

        XCTAssertEqual(pasteboardChangedOutcome, .cancelled)
        XCTAssertEqual(pasteboardChangedSystem.poster.postCount, 0)
        XCTAssertEqual(
            pasteboardChangedSystem.sleeps.durations,
            [PasteDispatcher.activationPollInterval, .milliseconds(30)]
        )

        let trustRevokedSystem = DispatcherSystem(
            activationPollAttempts: 4,
            postActivationSettleDelay: .milliseconds(30)
        )
        trustRevokedSystem.activator.frontmostResponses = [false, true, true]
        trustRevokedSystem.onSleep = { [trust = trustRevokedSystem.trust] duration in
            if duration == .milliseconds(30) {
                trust.trusted = false
            }
        }
        let trustRevokedOutcome = await trustRevokedSystem.dispatcher.paste(
            item: item,
            target: trustRevokedSystem.target
        )

        XCTAssertEqual(trustRevokedOutcome, .cancelled)
        XCTAssertEqual(trustRevokedSystem.poster.postCount, 0)
    }

    func testDefaultModifierWaitAttemptsSucceedsAfterTwentyFivePolls() async {
        XCTAssertEqual(PasteDispatcher.modifierWaitAttempts, 40)

        let system = DispatcherSystem(modifierWaitAttempts: PasteDispatcher.modifierWaitAttempts)
        system.modifiers.heldChecksRemaining = 25
        let item = makeTextItem()

        let outcome = await system.dispatcher.paste(item: item, target: system.target)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(system.poster.postCount, 1)
        XCTAssertEqual(system.modifiers.checkCount, 26)
        XCTAssertEqual(
            system.sleeps.durations,
            Array(repeating: PasteDispatcher.modifierPollInterval, count: 25)
        )
    }

    func testOnDidWriteToPasteboardFiresOnWriteAndSkipsPreWriteCancellationAndFailure() async {
        let system = DispatcherSystem()
        let item = makeTextItem()

        var writeCallbacks = 0
        let pasted = await system.dispatcher.paste(
            item: item,
            target: system.target,
            onDidWriteToPasteboard: { writeCallbacks += 1 }
        )
        XCTAssertEqual(pasted, .pasted)
        XCTAssertEqual(writeCallbacks, 1)

        let copied = await system.dispatcher.copy(
            item: item,
            target: system.target,
            onDidWriteToPasteboard: { writeCallbacks += 1 }
        )
        XCTAssertEqual(copied, .copiedOnly)
        XCTAssertEqual(writeCallbacks, 2)

        system.modifiers.alwaysHeld = true
        let postWriteCancelled = await system.dispatcher.paste(
            item: item,
            target: system.target,
            onDidWriteToPasteboard: { writeCallbacks += 1 }
        )
        XCTAssertEqual(postWriteCancelled, .cancelled)
        XCTAssertEqual(writeCallbacks, 3)

        system.modifiers.alwaysHeld = false
        system.writer.returnsNil = true
        let failed = await system.dispatcher.paste(
            item: item,
            target: system.target,
            onDidWriteToPasteboard: { writeCallbacks += 1 }
        )
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(writeCallbacks, 3)

        system.writer.returnsNil = false
        let cancelledTask = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await system.dispatcher.paste(
                item: item,
                target: system.target,
                onDidWriteToPasteboard: { writeCallbacks += 1 }
            )
        }
        let preWriteCancelled = await cancelledTask.value
        XCTAssertEqual(preWriteCancelled, .cancelled)
        XCTAssertEqual(writeCallbacks, 3)
    }

    func testCancelPendingDispatchDuringActivationModifierSettleAndPostPasteWaits() async {
        let item = makeTextItem()

        // 1. Activation wait
        let activationSystem = DispatcherSystem(activationPollAttempts: 20, modifierWaitAttempts: 20)
        activationSystem.activator.defaultFrontmost = false
        activationSystem.onSleep = { [dispatcher = activationSystem.dispatcher] _ in
            dispatcher.cancelPendingDispatch()
        }
        let activationOutcome = await activationSystem.dispatcher.pasteAndKeepOpen(
            item: item,
            target: activationSystem.target
        )
        XCTAssertEqual(activationOutcome, .cancelled)
        XCTAssertEqual(activationSystem.poster.postCount, 0)
        XCTAssertEqual(activationSystem.recorder.reopenedCount, 0)
        XCTAssertEqual(activationSystem.activator.frontmostCallCount, 1)
        XCTAssertEqual(activationSystem.sleeps.durations, [PasteDispatcher.activationPollInterval])

        // 2. Post-activation settle wait
        let settleSystem = DispatcherSystem(
            activationPollAttempts: 4,
            postActivationSettleDelay: .milliseconds(30)
        )
        settleSystem.activator.frontmostResponses = [false, true, true]
        settleSystem.onSleep = { [dispatcher = settleSystem.dispatcher] duration in
            if duration == .milliseconds(30) {
                dispatcher.cancelPendingDispatch()
            }
        }
        let settleOutcome = await settleSystem.dispatcher.pasteAndKeepOpen(
            item: item,
            target: settleSystem.target
        )
        XCTAssertEqual(settleOutcome, .cancelled)
        XCTAssertEqual(settleSystem.poster.postCount, 0)
        XCTAssertEqual(settleSystem.recorder.reopenedCount, 0)
        XCTAssertEqual(
            settleSystem.sleeps.durations,
            [PasteDispatcher.activationPollInterval, .milliseconds(30)]
        )

        // 3. Modifier wait
        let modifierSystem = DispatcherSystem(activationPollAttempts: 20, modifierWaitAttempts: 40)
        modifierSystem.activator.defaultFrontmost = true
        modifierSystem.modifiers.alwaysHeld = true
        modifierSystem.onSleep = { [dispatcher = modifierSystem.dispatcher] _ in
            dispatcher.cancelPendingDispatch()
        }
        let modifierOutcome = await modifierSystem.dispatcher.pasteAndKeepOpen(
            item: item,
            target: modifierSystem.target
        )
        XCTAssertEqual(modifierOutcome, .cancelled)
        XCTAssertEqual(modifierSystem.poster.postCount, 0)
        XCTAssertEqual(modifierSystem.recorder.reopenedCount, 0)
        XCTAssertEqual(modifierSystem.modifiers.checkCount, 1)
        XCTAssertEqual(modifierSystem.sleeps.durations, [PasteDispatcher.modifierPollInterval])

        // 4. Post-paste wait (after synthetic ⌘V was posted, before reopenPanel)
        let postPasteSystem = DispatcherSystem()
        postPasteSystem.onSleep = { [dispatcher = postPasteSystem.dispatcher] duration in
            if duration == .milliseconds(120) {
                dispatcher.cancelPendingDispatch()
            }
        }
        let postPasteOutcome = await postPasteSystem.dispatcher.pasteAndKeepOpen(
            item: item,
            target: postPasteSystem.target
        )
        XCTAssertEqual(postPasteOutcome, .cancelled)
        XCTAssertEqual(postPasteSystem.poster.postCount, 1)
        XCTAssertEqual(postPasteSystem.recorder.reopenedCount, 0)
        XCTAssertEqual(postPasteSystem.sleeps.durations, [.milliseconds(120)])

        // Cancellation is one-shot: a subsequent pasteAndKeepOpen completes and reopens normally.
        postPasteSystem.onSleep = nil
        let followUpOutcome = await postPasteSystem.dispatcher.pasteAndKeepOpen(
            item: item,
            target: postPasteSystem.target
        )
        XCTAssertEqual(followUpOutcome, .pasted)
        XCTAssertEqual(postPasteSystem.poster.postCount, 2)
        XCTAssertEqual(postPasteSystem.recorder.reopenedCount, 1)
    }

    func testCancelPendingDispatchWakesDefaultProductionSleepPromptly() async {
        let recorder = DispatchRecorder()
        let activator = ActivatorStub()
        activator.defaultFrontmost = false
        let poster = EventPosterStub()
        let dispatcher = PasteDispatcher(
            trustChecker: TestAccessibilityTrustChecker(),
            pasteboard: PasteboardWriterStub(),
            payloadLoader: PayloadLoaderStub(),
            activator: activator,
            modifierChecker: ModifierStateStub(),
            eventPoster: poster,
            closePanel: { recorder.closedCount += 1 },
            reopenPanel: { recorder.reopenedCount += 1 },
            activationPollAttempts: 2,
            activationPollInterval: .seconds(10)
        )
        let target = TargetApplication(
            processIdentifier: 4_242,
            bundleIdentifier: "com.example.App",
            localizedName: "Example"
        )

        let task = Task { @MainActor in
            await dispatcher.pasteAndKeepOpen(item: makeTextItem(), target: target)
        }
        while recorder.closedCount == 0 {
            await Task.yield()
        }
        await Task.yield()

        let start = ContinuousClock.now
        dispatcher.cancelPendingDispatch()
        let outcome = await task.value
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(poster.postCount, 0)
        XCTAssertEqual(recorder.reopenedCount, 0)
        XCTAssertLessThan(elapsed, .seconds(2))
    }
}

@MainActor
private final class DispatcherSystem {
    let recorder = DispatchRecorder()
    let trust = TestAccessibilityTrustChecker()
    let writer = PasteboardWriterStub()
    let loader = PayloadLoaderStub()
    let activator = ActivatorStub()
    let modifiers = ModifierStateStub()
    let poster = EventPosterStub()
    let sleeps = TestSleepRecorder()
    let target = TargetApplication(
        processIdentifier: 4_242,
        bundleIdentifier: "com.example.App",
        localizedName: "Example"
    )
    var onSleep: (@MainActor (Duration) -> Void)? {
        get { recorder.onSleep }
        set { recorder.onSleep = newValue }
    }
    let dispatcher: PasteDispatcher

    init(
        payloadLoader: (any PastePayloadLoading)? = nil,
        activationPollAttempts: Int = 3,
        postActivationSettleDelay: Duration = PasteDispatcher.postActivationSettleDelay,
        modifierWaitAttempts: Int = 3
    ) {
        let recorder = self.recorder
        let trust = self.trust
        let writer = self.writer
        let resolvedLoader = payloadLoader ?? self.loader
        let activator = self.activator
        let modifiers = self.modifiers
        let poster = self.poster
        let sleeps = self.sleeps
        writer.onEvent = { recorder.events.append($0) }
        activator.onEvent = { recorder.events.append($0) }
        poster.onEvent = { recorder.events.append($0) }

        dispatcher = PasteDispatcher(
            trustChecker: trust,
            pasteboard: writer,
            payloadLoader: resolvedLoader,
            activator: activator,
            modifierChecker: modifiers,
            eventPoster: poster,
            closePanel: {
                recorder.closedCount += 1
                recorder.events.append("close")
            },
            reopenPanel: {
                recorder.reopenedCount += 1
                recorder.events.append("reopen")
            },
            suppressChangeCount: { count in
                recorder.suppressedCounts.append(count)
            },
            sleep: { duration in
                sleeps.record(duration)
                await MainActor.run {
                    recorder.onSleep?(duration)
                }
                await Task.yield()
            },
            activationPollAttempts: activationPollAttempts,
            postActivationSettleDelay: postActivationSettleDelay,
            modifierWaitAttempts: modifierWaitAttempts
        )
    }
}

@MainActor
private final class DispatchRecorder {
    var events: [String] = []
    var closedCount = 0
    var reopenedCount = 0
    var suppressedCounts: [Int] = []
    var onSleep: (@MainActor (Duration) -> Void)?
}

@MainActor
private final class PasteboardWriterStub: PasteboardWriting {
    var changeCount = 10
    var returnsNil = false
    private(set) var writtenPayloads: [PasteboardPayload] = []
    var onEvent: ((String) -> Void)?

    func write(_ payload: PasteboardPayload) -> Int? {
        writtenPayloads.append(payload)
        onEvent?("write")
        if returnsNil {
            return nil
        }
        changeCount += 1
        return changeCount
    }
}

@MainActor
private final class PayloadLoaderStub: PastePayloadLoading {
    var payload = PasteboardPayload(plainText: "hello")

    func loadPayload(for item: ClipboardItem) -> PasteboardPayload {
        payload
    }
}

@MainActor
private final class TrackingAsyncPayloadLoaderStub: PastePayloadLoading {
    var payload = PasteboardPayload(plainText: "hello")
    var imagePNGData: Data?
    var suspendNextPayloadLoad = false
    private var payloadContinuation: CheckedContinuation<PasteboardPayload, Never>?

    private(set) var loadPayloadCount = 0
    private(set) var loadPlainTextPayloadCount = 0
    private(set) var loadPayloadAsyncCount = 0
    private(set) var loadImagePNGDataAsyncCount = 0

    func loadPayload(for item: ClipboardItem) -> PasteboardPayload {
        loadPayloadCount += 1
        return payload
    }

    func loadPlainTextPayload(for item: ClipboardItem) -> PasteboardPayload {
        loadPlainTextPayloadCount += 1
        return payload.plainTextOnlyVariant()
    }

    func loadPayloadAsync(for item: ClipboardItem) async -> PasteboardPayload {
        loadPayloadAsyncCount += 1
        if suspendNextPayloadLoad {
            suspendNextPayloadLoad = false
            return await withCheckedContinuation { continuation in
                payloadContinuation = continuation
            }
        }
        return payload
    }

    func loadImagePNGDataAsync(for item: ClipboardItem) async -> Data? {
        loadImagePNGDataAsyncCount += 1
        return imagePNGData
    }

    func resumeSuspendedPayloadLoad(with payload: PasteboardPayload) {
        let continuation = payloadContinuation
        payloadContinuation = nil
        continuation?.resume(returning: payload)
    }
}

@MainActor
private final class ActivatorStub: TargetAppActivating {
    var terminated = false
    var terminationResponses: [Bool] = []
    var frontmostResponses: [Bool] = []
    var defaultFrontmost = true
    var onEvent: ((String) -> Void)?
    var onRequestActivation: (() -> Void)?
    private(set) var yieldedTargets: [TargetApplication] = []
    private(set) var activationRequests: [TargetApplication] = []
    private(set) var frontmostCallCount = 0

    func yieldActivation(to target: TargetApplication) {
        yieldedTargets.append(target)
        onEvent?("yield")
    }

    func requestActivation(of target: TargetApplication) {
        activationRequests.append(target)
        onEvent?("activate")
        onRequestActivation?()
    }

    func isTargetFrontmost(_ target: TargetApplication) -> Bool {
        frontmostCallCount += 1
        if !frontmostResponses.isEmpty {
            return frontmostResponses.removeFirst()
        }
        return defaultFrontmost
    }

    func isTargetTerminated(_ target: TargetApplication) -> Bool {
        if !terminationResponses.isEmpty {
            return terminationResponses.removeFirst()
        }
        return terminated
    }
}

@MainActor
private final class ModifierStateStub: ModifierStateChecking {
    var heldChecksRemaining = 0
    var alwaysHeld = false
    private(set) var checkCount = 0

    var hasHeldModifiers: Bool {
        checkCount += 1
        if alwaysHeld {
            return true
        }
        if heldChecksRemaining > 0 {
            heldChecksRemaining -= 1
            return true
        }
        return false
    }
}

@MainActor
private final class EventPosterStub: SyntheticPastePosting {
    private(set) var postCount = 0
    var onEvent: ((String) -> Void)?

    func postCommandV() {
        postCount += 1
        onEvent?("post")
    }
}
