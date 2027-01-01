import AppKit
import BuferCore
import Foundation
import XCTest
@testable import Bufer

@MainActor
final class ClipboardMonitorTests: XCTestCase {
    private func makeStore(in directory: URL) -> HistoryStore {
        HistoryStore(directoryURL: directory)
    }

    private func makeMonitor(
        reader: FakePasteboardReader,
        appProvider: TestFrontmostAppProvider,
        store: HistoryStore
    ) -> ClipboardMonitor {
        ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: appProvider,
            store: store
        )
    }

    func testStartSeedsChangeCountAndNeverScrapesPreexistingClipboard() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorStart")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        reader.changeCount = 5
        reader.snapshot = PasteboardSnapshot(plainText: "pre-existing")
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }

        var changes = 0
        monitor.onItemsChanged = { changes += 1 }
        monitor.start()
        XCTAssertTrue(monitor.isRunning)
        XCTAssertEqual(monitor.lastChangeCount, 5)
        XCTAssertEqual(monitor.pollingTimer?.timeInterval, ClipboardMonitor.pollInterval)
        XCTAssertEqual(monitor.pollingTimer?.tolerance, ClipboardMonitor.pollTolerance)
        XCTAssertEqual(ClipboardMonitor.pollInterval, 0.35)
        XCTAssertEqual(ClipboardMonitor.pollTolerance, 0.1)

        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(changes, 0)

        reader.changeCount = 6
        reader.snapshot = PasteboardSnapshot(plainText: "new copy")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.plainText, "new copy")
        XCTAssertEqual(changes, 1)
    }

    func testPollingTimerCapturesNewCopyWithoutManualPoll() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorTimer")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
        defer { monitor.stop() }
        let captured = expectation(description: "Timer poll recorded the copy")
        monitor.onItemsChanged = { captured.fulfill() }

        monitor.start()
        reader.snapshot = PasteboardSnapshot(plainText: "timer copy")
        reader.changeCount = 1

        await fulfillment(of: [captured], timeout: 5)
        XCTAssertEqual(store.items.map(\.plainText), ["timer copy"])
    }

    func testSystemPasteboardReaderCapturesHTMLDataAndURLString() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let html = Data("<b>Bold</b>".utf8)
        let item = NSPasteboardItem()
        item.setData(html, forType: .html)
        item.setString("https://example.com/page", forType: .URL)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let outcome = SystemPasteboardReader(pasteboard: pasteboard).readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(snapshot) = outcome else {
            return XCTFail("Expected a snapshot, got \(outcome)")
        }
        XCTAssertEqual(snapshot.htmlData, html)
        XCTAssertEqual(snapshot.urlString, "https://example.com/page")
        XCTAssertNil(snapshot.plainText)
    }

    func testResumeSeedsChangeCountAndSkipsCopiesDuringPause() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorResume")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        reader.changeCount = 1
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        monitor.pause()
        XCTAssertTrue(monitor.isPaused)
        XCTAssertFalse(monitor.isRunning)
        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "while paused")

        monitor.resume()
        XCTAssertFalse(monitor.isPaused)
        XCTAssertTrue(monitor.isRunning)
        XCTAssertEqual(monitor.lastChangeCount, 2)
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)

        reader.changeCount = 3
        reader.snapshot = PasteboardSnapshot(plainText: "after resume")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(store.items.map(\.plainText), ["after resume"])
    }

    func testSelfWriteSuppressionNeverReadsOrCapturesOwnCopy() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorSelfWrite")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "written by Bufer")
        monitor.suppressChangeCount(1)
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(monitor.lastChangeCount, 1)

        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "external copy")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(store.items.map(\.plainText), ["external copy"])
    }

    func testBlockedPasteboardTypesAreRejectedBeforeReadingPayloads() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorPrivacy")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
        defer { monitor.stop() }

        monitor.start()
        reader.changeCount = 1
        reader.itemTypesValue = [["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]]
        reader.snapshot = PasteboardSnapshot(plainText: "secret")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(monitor.lastChangeCount, 1)
    }

    func testExcludedFrontmostApplicationIsRejectedBeforeReadingPayloads() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorExcluded")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.config = BuferConfig(
            excludedApps: BuferConfig.defaultExcludedApps + [
                ExcludedApp(bundleIdentifier: "com.example.Bank", displayName: "Bank")
            ]
        )
        monitor.start()

        app.frontmostApp = ClipboardSourceApp(bundleIdentifier: "com.apple.Passwords", name: "Passwords")
        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "password")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(monitor.lastChangeCount, 1)

        app.frontmostApp = ClipboardSourceApp(bundleIdentifier: "com.example.Bank", name: "Bank")
        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "balance")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)

        app.frontmostApp = ClipboardSourceApp(bundleIdentifier: "com.apple.TextEdit", name: "TextEdit")
        reader.changeCount = 3
        reader.snapshot = PasteboardSnapshot(plainText: "normal text")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertEqual(store.items.map(\.plainText), ["normal text"])
        XCTAssertEqual(store.items.first?.sourceApp?.bundleIdentifier, "com.apple.TextEdit")
    }

    func testRepeatedExternalCopiesDeduplicateViaHistoryStore() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDedup")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "same text")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        let firstCopiedAt = try XCTUnwrap(store.items.first?.lastCopiedAt)

        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "same text")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.timesCopied, 2)
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(store.items.first?.lastCopiedAt),
            firstCopiedAt
        )
    }

    func testAlwaysAllowRecoversFromDeniedAndCapturesNormally() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorAllow")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .alwaysDeny
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        monitor.pollOnce()
        XCTAssertEqual(monitor.accessState, .denied)
        XCTAssertEqual(reader.readCallCount, 0)

        reader.accessBehavior = .alwaysAllow
        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "allowed")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.accessState, .allowed)
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertEqual(store.items.map(\.plainText), ["allowed"])
    }

    func testAskNeverReadsPayloadsOrPayloadTypesAndAdvancesChangeCount() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorAsk")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .ask
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }

        var states: [PasteboardAccessState] = []
        monitor.onAccessStateChanged = { states.append($0) }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "would prompt")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(monitor.accessState, .requiresApproval)
        XCTAssertEqual(monitor.lastChangeCount, 1)
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertEqual(reader.itemTypesCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(states, [.requiresApproval])

        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertEqual(reader.itemTypesCallCount, 0)

        reader.changeCount = 2
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(monitor.lastChangeCount, 2)
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertEqual(reader.itemTypesCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testAlwaysDenyNeverReadsPayloadsAndReportsDenied() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDeny")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .alwaysDeny
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "denied")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.accessState, .denied)
        XCTAssertEqual(monitor.lastChangeCount, 1)
        XCTAssertEqual(reader.readCallCount, 0)
        XCTAssertEqual(reader.itemTypesCallCount, 0)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDefaultBehaviorReadsNormallyWhenAccessStaysAvailable() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultOK")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .default
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "default allowed")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.accessState, .allowed)
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertEqual(store.items.map(\.plainText), ["default allowed"])
    }

    func testDefaultBehaviorTransitionsToRequiresApprovalWithoutHotLooping() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultAsk")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .default
        reader.behaviorAfterRead = .ask
        reader.readResultOverride = PasteboardSnapshot()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.itemTypesValue = [["public.utf8-plain-text"]]
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.accessState, .requiresApproval)
        XCTAssertEqual(monitor.lastChangeCount, 1)
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertTrue(store.items.isEmpty)

        monitor.pollOnce()
        XCTAssertEqual(reader.readCallCount, 1)

        reader.changeCount = 2
        monitor.pollOnce()
        XCTAssertEqual(monitor.lastChangeCount, 2)
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDefaultBehaviorTransitionsToDeniedWhenReadFailsAndBehaviorFlips() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultDeny")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .default
        reader.behaviorAfterRead = .alwaysDeny
        reader.readResultOverride = PasteboardSnapshot()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.itemTypesValue = [["public.utf8-plain-text"]]
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.accessState, .denied)
        XCTAssertEqual(monitor.lastChangeCount, 1)
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDefaultBehaviorEmptyReadWithoutBehaviorFlipStillAdvancesChangeCount() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultEmpty")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .default
        reader.readResultOverride = PasteboardSnapshot()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.itemTypesValue = [["public.utf8-plain-text"]]
        monitor.pollOnce()
        await monitor.flushPendingCaptures()
        XCTAssertEqual(monitor.lastChangeCount, 1)
        XCTAssertEqual(reader.readCallCount, 1)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDefaultBehaviorTransitionsOnNoItemsIgnoredAndMismatchWhenBehaviorFlips() async throws {
        let cases: [(PasteboardReadOutcome, NSPasteboard.AccessBehavior, PasteboardAccessState, Int)] = [
            (.noItems, .ask, .requiresApproval, 1),
            (.noItems, .alwaysDeny, .denied, 1),
            (.ignored, .ask, .requiresApproval, 1),
            (.ignored, .alwaysDeny, .denied, 1),
            (.changeCountMismatch, .ask, .requiresApproval, 0),
            (.changeCountMismatch, .alwaysDeny, .denied, 0)
        ]

        for (outcome, behaviorAfterRead, expectedState, expectedChangeCountAfterFirstPoll) in cases {
            let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultOutcomeFlip")
            defer { removeTestDirectory(directory) }
            let store = makeStore(in: directory)
            let reader = FakePasteboardReader()
            reader.accessBehavior = .default
            reader.behaviorAfterRead = behaviorAfterRead
            reader.readOutcomeOverride = outcome
            let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
            defer { monitor.stop() }

            var transitions: [PasteboardAccessState] = []
            monitor.onAccessStateChanged = { transitions.append($0) }
            monitor.start()

            reader.changeCount = 1
            monitor.pollOnce()
            await monitor.flushPendingCaptures()

            XCTAssertEqual(monitor.accessState, expectedState, "Unexpected state for \(outcome) -> \(behaviorAfterRead)")
            XCTAssertEqual(transitions, [expectedState], "Unexpected transitions for \(outcome) -> \(behaviorAfterRead)")
            XCTAssertEqual(monitor.lastChangeCount, expectedChangeCountAfterFirstPoll, "Unexpected lastChangeCount for \(outcome)")
            XCTAssertEqual(reader.readCallCount, 1)
            XCTAssertEqual(reader.itemTypesCallCount, 1)
            XCTAssertTrue(store.items.isEmpty)

            monitor.pollOnce()
            await monitor.flushPendingCaptures()
            XCTAssertEqual(monitor.lastChangeCount, 1)
            XCTAssertEqual(reader.readCallCount, 1, "Must not re-read after flipping to \(behaviorAfterRead) on \(outcome)")
            XCTAssertEqual(reader.itemTypesCallCount, 1)
            XCTAssertEqual(transitions, [expectedState])

            reader.changeCount = 2
            monitor.pollOnce()
            await monitor.flushPendingCaptures()
            XCTAssertEqual(monitor.lastChangeCount, 2)
            XCTAssertEqual(reader.readCallCount, 1)
            XCTAssertEqual(reader.itemTypesCallCount, 1)
            XCTAssertTrue(store.items.isEmpty)
            XCTAssertEqual(transitions, [expectedState])
        }
    }

    func testDefaultBehaviorNoItemsAndIgnoredWithoutBehaviorFlipStayAllowedAndAdvanceChangeCount() async throws {
        for outcome in [PasteboardReadOutcome.noItems, .ignored] {
            let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultOutcomeStay")
            defer { removeTestDirectory(directory) }
            let store = makeStore(in: directory)
            let reader = FakePasteboardReader()
            reader.accessBehavior = .default
            reader.readOutcomeOverride = outcome
            let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
            defer { monitor.stop() }

            var transitions: [PasteboardAccessState] = []
            monitor.onAccessStateChanged = { transitions.append($0) }
            monitor.start()

            reader.changeCount = 1
            monitor.pollOnce()
            await monitor.flushPendingCaptures()

            XCTAssertEqual(monitor.accessState, .allowed)
            XCTAssertTrue(transitions.isEmpty)
            XCTAssertEqual(monitor.lastChangeCount, 1)
            XCTAssertEqual(reader.readCallCount, 1)
            XCTAssertTrue(store.items.isEmpty)

            monitor.pollOnce()
            await monitor.flushPendingCaptures()
            XCTAssertEqual(reader.readCallCount, 1)
        }
    }

    func testDefaultBehaviorRecoversFromRestrictedStateAcrossNonPayloadAndAlwaysAllowReads() async throws {
        let initialStates: [(NSPasteboard.AccessBehavior, PasteboardAccessState)] = [
            (.ask, .requiresApproval),
            (.alwaysDeny, .denied)
        ]
        let outcomes: [(PasteboardReadOutcome, Int)] = [
            (.noItems, 2),
            (.ignored, 2),
            (.changeCountMismatch, 1),
            (.snapshot(PasteboardSnapshot()), 2)
        ]
        let behaviorsAfterRead: [NSPasteboard.AccessBehavior?] = [nil, .alwaysAllow]

        for (initialBehavior, expectedInitialState) in initialStates {
            for (outcome, expectedChangeCount) in outcomes {
                for behaviorAfterRead in behaviorsAfterRead {
                    let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultRecover")
                    defer { removeTestDirectory(directory) }
                    let store = makeStore(in: directory)
                    let reader = FakePasteboardReader()
                    reader.accessBehavior = initialBehavior
                    let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
                    defer { monitor.stop() }

                    var transitions: [PasteboardAccessState] = []
                    monitor.onAccessStateChanged = { transitions.append($0) }
                    monitor.start()

                    reader.changeCount = 1
                    monitor.pollOnce()
                    XCTAssertEqual(monitor.accessState, expectedInitialState)
                    XCTAssertEqual(monitor.lastChangeCount, 1)
                    XCTAssertEqual(transitions, [expectedInitialState])
                    XCTAssertEqual(reader.readCallCount, 0)

                    reader.accessBehavior = .default
                    reader.behaviorAfterRead = behaviorAfterRead
                    reader.readOutcomeOverride = outcome
                    reader.changeCount = 2
                    monitor.pollOnce()
                    await monitor.flushPendingCaptures()

                    XCTAssertEqual(
                        monitor.accessState,
                        .allowed,
                        "Expected recovery from \(expectedInitialState) on \(outcome) with behaviorAfterRead=\(String(describing: behaviorAfterRead))"
                    )
                    XCTAssertEqual(transitions, [expectedInitialState, .allowed])
                    XCTAssertEqual(monitor.lastChangeCount, expectedChangeCount)
                    XCTAssertEqual(reader.readCallCount, 1)
                    XCTAssertTrue(store.items.isEmpty)
                }
            }
        }
    }

    func testDefaultBehaviorRecoversFromRestrictedStateOnReadableSnapshot() async throws {
        for (initialBehavior, expectedInitialState) in [
            (NSPasteboard.AccessBehavior.ask, PasteboardAccessState.requiresApproval),
            (.alwaysDeny, .denied)
        ] {
            let directory = try makeTestDirectory(prefix: "BuferMonitorDefaultRecoverPayload")
            defer { removeTestDirectory(directory) }
            let store = makeStore(in: directory)
            let reader = FakePasteboardReader()
            reader.accessBehavior = initialBehavior
            let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
            defer { monitor.stop() }

            var transitions: [PasteboardAccessState] = []
            monitor.onAccessStateChanged = { transitions.append($0) }
            monitor.start()

            reader.changeCount = 1
            monitor.pollOnce()
            XCTAssertEqual(monitor.accessState, expectedInitialState)
            XCTAssertEqual(transitions, [expectedInitialState])

            reader.accessBehavior = .default
            reader.snapshot = PasteboardSnapshot(plainText: "recovered")
            reader.changeCount = 2
            monitor.pollOnce()
            await monitor.flushPendingCaptures()

            XCTAssertEqual(monitor.accessState, .allowed)
            XCTAssertEqual(transitions, [expectedInitialState, .allowed])
            XCTAssertEqual(monitor.lastChangeCount, 2)
            XCTAssertEqual(store.items.map(\.plainText), ["recovered"])
        }
    }

    func testImageCaptureRunsOffMainAndNotifiesObserverOnMainActor() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorImage")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: TestFrontmostAppProvider(),
            store: store,
            recordCapture: { snapshot, config, capturedAt, generation in
                XCTAssertFalse(Thread.isMainThread)
                return try store.record(
                    snapshot: snapshot,
                    config: config,
                    now: capturedAt,
                    expectedClearGeneration: generation
                ) != nil
            }
        )
        defer { monitor.stop() }

        let imageData = makeTestPNG(width: 40, height: 30)
        var observerRanOnMain = false
        var changedCount = 0
        monitor.onItemsChanged = {
            observerRanOnMain = Thread.isMainThread
            changedCount += 1
        }
        monitor.start()
        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(
            imageData: imageData,
            imageIsPNG: true,
            pasteboardTypes: ["public.png"]
        )
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertTrue(observerRanOnMain)
        XCTAssertEqual(changedCount, 1)
        XCTAssertEqual(store.items.count, 1)
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.type, .image)
        XCTAssertEqual(item.image?.width, 40)
        XCTAssertEqual(item.image?.height, 30)
        XCTAssertEqual(store.readImageData(for: item), imageData)
        XCTAssertNotNil(store.readThumbnailData(for: item))
    }

    func testPasteboardReplacementWithConcealedEntryBetweenTypeInspectionAndPayloadReadDiscardsCapture() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorTOCTOU")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.itemTypesValue = [["public.utf8-plain-text"]]
        reader.snapshot = PasteboardSnapshot(plainText: "innocent")
        reader.afterTypeInspection = {
            reader.changeCount = 2
            reader.itemTypesValue = [["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]]
            reader.snapshot = PasteboardSnapshot(plainText: "password")
        }

        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.lastChangeCount, 0)
        XCTAssertTrue(store.items.isEmpty)

        let readsBefore = reader.readCallCount
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(monitor.lastChangeCount, 2)
        XCTAssertEqual(reader.readCallCount, readsBefore)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testInFlightCaptureStartedBeforeClearIsDroppedAfterClear() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorClearGeneration")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let barrier = AsyncCaptureBarrier()
        defer { barrier.release() }
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: app,
            store: store,
            recordCapture: { snapshot, config, capturedAt, generation in
                _ = barrier.markStartedAndWaitForRelease()
                return try store.record(
                    snapshot: snapshot,
                    config: config,
                    now: capturedAt,
                    expectedClearGeneration: generation
                ) != nil
            }
        )
        defer { monitor.stop() }
        var changedCount = 0
        monitor.onItemsChanged = { changedCount += 1 }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(
            imageData: makeTestPNG(width: 24, height: 24),
            imageIsPNG: true
        )
        monitor.pollOnce()
        await barrier.waitUntilStarted()
        XCTAssertEqual(store.currentClearGeneration(), 0)
        XCTAssertEqual(try store.clearUnpinned(), 0)
        XCTAssertEqual(store.currentClearGeneration(), 1)

        barrier.release()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(changedCount, 0)
        XCTAssertTrue(store.items.isEmpty)
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
    }

    func testConsecutiveCapturesPreserveCopyOrderEvenWhenFirstIsDelayed() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorFIFO")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()

        let rtfFirst = Data("{\\rtf1\\ansi first-style}".utf8)
        let rtfSecond = Data("{\\rtf1\\ansi second-style}".utf8)
        let barrier = AsyncCaptureBarrier()
        defer { barrier.release() }

        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: app,
            store: store,
            recordCapture: { snapshot, config, capturedAt, generation in
                if snapshot.rtfData == rtfFirst {
                    _ = barrier.markStartedAndWaitForRelease()
                }
                return try store.record(
                    snapshot: snapshot,
                    config: config,
                    now: capturedAt,
                    expectedClearGeneration: generation
                ) != nil
            }
        )
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "same text", rtfData: rtfFirst)
        monitor.pollOnce()
        await barrier.waitUntilStarted()

        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "same text", rtfData: rtfSecond)
        monitor.pollOnce()

        barrier.release()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(store.items.count, 1)
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.timesCopied, 2)
        XCTAssertEqual(store.readRTFData(for: item), rtfSecond)
    }

    func testSystemPasteboardReaderCoversEmptyMismatchPrivacyTOCTOUPNGAndMultiItem() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)

        pasteboard.clearContents()
        let emptyCount = pasteboard.changeCount
        XCTAssertEqual(
            reader.readOutcome(expectedChangeCount: emptyCount + 1, sourceApp: nil, shouldIgnore: { _ in false }, shouldIgnoreSourceBundleID: { _ in false }),
            .changeCountMismatch
        )
        XCTAssertEqual(
            reader.readOutcome(expectedChangeCount: emptyCount, sourceApp: nil, shouldIgnore: { _ in false }, shouldIgnoreSourceBundleID: { _ in false }),
            .noItems
        )

        pasteboard.clearContents()
        let concealedItem = NSPasteboardItem()
        concealedItem.setString("top-secret", forType: .string)
        concealedItem.setData(Data([1]), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.writeObjects([concealedItem])
        let concealedCount = pasteboard.changeCount
        XCTAssertEqual(
            reader.readOutcome(
                expectedChangeCount: concealedCount,
                sourceApp: nil,
                shouldIgnore: { types in types.contains("org.nspasteboard.ConcealedType") },
                shouldIgnoreSourceBundleID: { _ in false }
            ),
            .ignored
        )

        pasteboard.clearContents()
        pasteboard.setString("first", forType: .string)
        let beforeRace = pasteboard.changeCount
        let raceOutcome = reader.readOutcome(
            expectedChangeCount: beforeRace,
            sourceApp: nil,
            shouldIgnore: { _ in
                pasteboard.clearContents()
                pasteboard.setString("second", forType: .string)
                return false
            },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        XCTAssertEqual(raceOutcome, .changeCountMismatch)

        let png = makeTestPNG(width: 8, height: 8)
        let tiff = Data("fake-tiff".utf8)
        pasteboard.clearContents()
        let imgItem = NSPasteboardItem()
        imgItem.setData(tiff, forType: .tiff)
        imgItem.setData(png, forType: .png)
        pasteboard.writeObjects([imgItem])
        let imgOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(imgSnap) = imgOutcome else {
            return XCTFail("Expected image snapshot, got \(imgOutcome)")
        }
        XCTAssertEqual(imgSnap.imageData, png)
        XCTAssertTrue(imgSnap.imageIsPNG)

        let rtfData = Data("{\\rtf1\\ansi Hello RTF}".utf8)
        let fileURL = URL(fileURLWithPath: "/tmp/bufer-sample.txt")
        pasteboard.clearContents()
        let firstItem = NSPasteboardItem()
        firstItem.setData(rtfData, forType: .rtf)
        let secondItem = NSPasteboardItem()
        secondItem.setString(fileURL.absoluteString, forType: .fileURL)
        pasteboard.writeObjects([firstItem, secondItem])
        let multiOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(multiSnap) = multiOutcome else {
            return XCTFail("Expected multi-item snapshot, got \(multiOutcome)")
        }
        XCTAssertEqual(multiSnap.rtfData, rtfData)
        XCTAssertEqual(
            (multiSnap.plainText ?? multiSnap.rtfPlainTextFallback)?.trimmingCharacters(in: .whitespacesAndNewlines),
            "Hello RTF"
        )
        XCTAssertEqual(multiSnap.fileURLs, [fileURL])
    }

    func testRefreshAccessStateUpdatesFromReaderWithoutChangeCountIncrement() throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorRefreshAccess")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let monitor = ClipboardMonitor(reader: reader, frontmostAppProvider: TestFrontmostAppProvider(), store: store)
        defer { monitor.stop() }
        monitor.start()

        reader.accessBehavior = .ask
        monitor.refreshAccessState()
        XCTAssertEqual(monitor.accessState, .requiresApproval)

        reader.accessBehavior = .alwaysDeny
        monitor.refreshAccessState()
        XCTAssertEqual(monitor.accessState, .denied)

        reader.accessBehavior = .alwaysAllow
        monitor.refreshAccessState()
        XCTAssertEqual(monitor.accessState, .allowed)
    }

    func testDeactivateNotificationPollsImmediatelyWithDeactivatingSourceApp() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDeactivate")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let provider = TestFrontmostAppProvider()
        provider.frontmostApp = ClipboardSourceApp(bundleIdentifier: "com.apple.Notes", name: "Notes")
        let center = NotificationCenter()
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: provider,
            store: store,
            workspaceNotificationCenter: center
        )
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "secret-from-password-manager")
        monitor.pollOnce(
            sourceAppOverride: ClipboardSourceApp(bundleIdentifier: "com.1password.1password", name: "1Password")
        )
        await monitor.flushPendingCaptures()
        XCTAssertTrue(store.items.isEmpty)

        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "normal-text")
        let deactivatedApp = NSRunningApplication.current
        let expectedSource = ClipboardSourceApp(runningApplication: deactivatedApp)
        XCTAssertNotEqual(expectedSource, provider.frontmostApp)
        center.post(
            name: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: deactivatedApp]
        )
        await monitor.flushPendingCaptures()
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.plainText, "normal-text")
        XCTAssertEqual(store.items.first?.sourceApp, expectedSource)
    }

    func testExcludedPasteboardSourceBundleIsIgnoredBeforeReadingPayloadsEvenWhenFrontmostIsSafari() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)
        let safari = ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari")
        let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
        let png = makeTestPNG(width: 4, height: 4)
        let rtf = Data("{\\rtf1\\ansi secret}".utf8)

        let directProvider = RecordingPasteboardDataProvider(
            strings: [
                sourceType: "com.1password.1password",
                .string: "top-secret-password"
            ],
            data: [
                .rtf: rtf,
                .png: png
            ]
        )
        pasteboard.clearContents()
        let directItem = NSPasteboardItem()
        directItem.setDataProvider(directProvider, forTypes: [sourceType, .string, .rtf, .png])
        XCTAssertTrue(pasteboard.writeObjects([directItem]))

        let directOutcome = withExtendedLifetime(directProvider) {
            reader.readOutcome(
                expectedChangeCount: pasteboard.changeCount,
                sourceApp: safari,
                shouldIgnore: { types in
                    PrivacyFilter.shouldIgnore(pasteboardTypes: types, sourceApp: safari, config: .default)
                },
                shouldIgnoreSourceBundleID: { bundleID in
                    PrivacyFilter.isExcludedApp(bundleIdentifier: bundleID, config: .default)
                }
            )
        }
        XCTAssertEqual(directOutcome, .ignored)
        XCTAssertEqual(directProvider.requestedTypes, [sourceType])

        let directory = try makeTestDirectory(prefix: "BuferMonitorPasteboardSource")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let appProvider = TestFrontmostAppProvider()
        appProvider.frontmostApp = safari
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: appProvider,
            store: store
        )
        defer { monitor.stop() }
        monitor.start()

        let monitorProvider = RecordingPasteboardDataProvider(
            strings: [
                NSPasteboard.PasteboardType("ORG.NSPASTEBOARD.SOURCE"): "COM.1PASSWORD.1PASSWORD",
                .string: "another-secret"
            ],
            data: [
                .rtf: rtf,
                .png: png
            ]
        )
        pasteboard.clearContents()
        let monitorItem = NSPasteboardItem()
        let mixedCaseSourceType = NSPasteboard.PasteboardType("ORG.NSPASTEBOARD.SOURCE")
        monitorItem.setDataProvider(monitorProvider, forTypes: [mixedCaseSourceType, .string, .rtf, .png])
        XCTAssertTrue(pasteboard.writeObjects([monitorItem]))

        withExtendedLifetime(monitorProvider) {
            monitor.pollOnce()
        }
        await monitor.flushPendingCaptures()

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(monitor.lastChangeCount, pasteboard.changeCount)
        XCTAssertEqual(monitorProvider.requestedTypes, [mixedCaseSourceType])
    }

    func testAskAndAlwaysDenyNeverReadPasteboardSourceType() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
        let safari = ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari")

        for (behavior, expectedState) in [
            (NSPasteboard.AccessBehavior.ask, PasteboardAccessState.requiresApproval),
            (NSPasteboard.AccessBehavior.alwaysDeny, PasteboardAccessState.denied)
        ] {
            let directory = try makeTestDirectory(prefix: "BuferMonitorSourceAccessGuard")
            defer { removeTestDirectory(directory) }
            let store = makeStore(in: directory)
            let guardedReader = AccessBehaviorOverridingPasteboardReader(
                wrapped: SystemPasteboardReader(pasteboard: pasteboard),
                accessBehavior: behavior
            )
            let appProvider = TestFrontmostAppProvider()
            appProvider.frontmostApp = safari
            let monitor = ClipboardMonitor(
                reader: guardedReader,
                frontmostAppProvider: appProvider,
                store: store
            )
            defer { monitor.stop() }
            monitor.start()

            let provider = RecordingPasteboardDataProvider(
                strings: [
                    sourceType: "com.1password.1password",
                    .string: "secret-under-guard"
                ]
            )
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: [sourceType, .string])
            XCTAssertTrue(pasteboard.writeObjects([item]))

            withExtendedLifetime(provider) {
                monitor.pollOnce()
            }
            await monitor.flushPendingCaptures()

            XCTAssertEqual(monitor.accessState, expectedState)
            XCTAssertEqual(monitor.lastChangeCount, pasteboard.changeCount)
            XCTAssertTrue(store.items.isEmpty)
            XCTAssertTrue(provider.requestedTypes.isEmpty, "Must not read org.nspasteboard.source under \(behavior)")
        }
    }

    func testPasteboardSourceEnrichesMissingSourceAppAndPreservesExistingSourceApp() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)
        let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString("com.example.HelperTool", forType: sourceType)
        item.setString("copied from accessory", forType: .string)
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let missingSourceOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { bundleID in
                PrivacyFilter.isExcludedApp(bundleIdentifier: bundleID, config: .default)
            }
        )
        guard case let .snapshot(enrichedSnapshot) = missingSourceOutcome else {
            return XCTFail("Expected enriched snapshot, got \(missingSourceOutcome)")
        }
        XCTAssertEqual(enrichedSnapshot.plainText, "copied from accessory")
        XCTAssertEqual(enrichedSnapshot.sourceApp?.bundleIdentifier, "com.example.HelperTool")
        XCTAssertEqual(enrichedSnapshot.sourceApp?.name, "com.example.HelperTool")

        let safari = ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari")
        let existingSourceOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: safari,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { bundleID in
                PrivacyFilter.isExcludedApp(bundleIdentifier: bundleID, config: .default)
            }
        )
        guard case let .snapshot(preservedSnapshot) = existingSourceOutcome else {
            return XCTFail("Expected preserved-source snapshot, got \(existingSourceOutcome)")
        }
        XCTAssertEqual(preservedSnapshot.sourceApp, safari)
    }

    func testSystemPasteboardReaderResolvesFinderFileReferenceURLs() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorFileRef")
        defer { removeTestDirectory(directory) }
        let filePayload = Data("hello finder file".utf8)
        let tempFileURL = directory.appendingPathComponent("finder report.txt")
        try filePayload.write(to: tempFileURL)

        let cfFileReferenceURL = try XCTUnwrap(
            CFURLCreateFileReferenceURL(nil, tempFileURL as CFURL, nil)?.takeRetainedValue()
        )
        let nsFileReferenceURL = cfFileReferenceURL as NSURL
        XCTAssertTrue(nsFileReferenceURL.isFileReferenceURL())
        let fileReferenceString = try XCTUnwrap(nsFileReferenceURL.absoluteString)
        XCTAssertTrue(fileReferenceString.hasPrefix("file:///.file/id="))

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(fileReferenceString, forType: .fileURL)
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let outcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.finder", name: "Finder"),
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(snapshot) = outcome else {
            return XCTFail("Expected file snapshot, got \(outcome)")
        }
        let resolvedURL = try XCTUnwrap(snapshot.fileURLs.first)
        XCTAssertEqual(snapshot.fileURLs.count, 1)
        XCTAssertFalse((resolvedURL as NSURL).isFileReferenceURL())
        XCTAssertFalse(resolvedURL.path.hasPrefix("/.file/"))
        XCTAssertEqual(resolvedURL.lastPathComponent, "finder report.txt")
        XCTAssertEqual(
            resolvedURL.resolvingSymlinksInPath().path,
            tempFileURL.resolvingSymlinksInPath().path
        )

        let storeDirectory = try makeTestDirectory(prefix: "BuferMonitorFileRefStore")
        defer { removeTestDirectory(storeDirectory) }
        let store = makeStore(in: storeDirectory)
        let appProvider = TestFrontmostAppProvider()
        appProvider.frontmostApp = ClipboardSourceApp(bundleIdentifier: "com.apple.finder", name: "Finder")
        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: appProvider,
            store: store
        )
        defer { monitor.stop() }
        monitor.start()

        pasteboard.clearContents()
        let monitorItem = NSPasteboardItem()
        monitorItem.setString(fileReferenceString, forType: .fileURL)
        XCTAssertTrue(pasteboard.writeObjects([monitorItem]))

        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(store.items.count, 1)
        let storedItem = try XCTUnwrap(store.items.first)
        XCTAssertEqual(storedItem.type, .file)
        XCTAssertEqual(storedItem.title, "finder report.txt")
        let fileMeta = try XCTUnwrap(storedItem.files.first)
        XCTAssertEqual(fileMeta.name, "finder report.txt")
        XCTAssertEqual(fileMeta.path, resolvedURL.path)
        XCTAssertEqual(fileMeta.byteSize, filePayload.count)
    }

    func testMultiItemPasteboardSourceExclusionAndTOCTOUChangeCountMismatch() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)
        let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

        let payloadProvider = RecordingPasteboardDataProvider(strings: [.string: "sensitive"])
        pasteboard.clearContents()
        let payloadItem = NSPasteboardItem()
        payloadItem.setDataProvider(payloadProvider, forTypes: [.string])
        let sourceItem = NSPasteboardItem()
        sourceItem.setString("com.1password.1password", forType: sourceType)
        XCTAssertTrue(pasteboard.writeObjects([payloadItem, sourceItem]))

        let multiOutcome = withExtendedLifetime(payloadProvider) {
            reader.readOutcome(
                expectedChangeCount: pasteboard.changeCount,
                sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Safari", name: "Safari"),
                shouldIgnore: { _ in false },
                shouldIgnoreSourceBundleID: { bundleID in
                    PrivacyFilter.isExcludedApp(bundleIdentifier: bundleID, config: .default)
                }
            )
        }
        XCTAssertEqual(multiOutcome, .ignored)
        XCTAssertTrue(payloadProvider.requestedTypes.isEmpty)

        pasteboard.clearContents()
        let raceItem = NSPasteboardItem()
        raceItem.setString("com.example.Helper", forType: sourceType)
        raceItem.setString("before-race", forType: .string)
        XCTAssertTrue(pasteboard.writeObjects([raceItem]))
        let beforeRace = pasteboard.changeCount

        let raceOutcome = reader.readOutcome(
            expectedChangeCount: beforeRace,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in
                pasteboard.clearContents()
                pasteboard.setString("after-race", forType: .string)
                return false
            }
        )
        XCTAssertEqual(raceOutcome, .changeCountMismatch)
    }

    func testDeallocatingRunningMonitorInvalidatesPollingTimer() throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorDeinitTimer")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()

        let timer: Timer
        do {
            let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
            monitor.start()
            timer = try XCTUnwrap(monitor.pollingTimer)
            XCTAssertTrue(timer.isValid)
        }

        XCTAssertFalse(timer.isValid)
    }

    func testOversizedImageDoesNotFireOnItemsChanged() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorOversized")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }

        var changedCount = 0
        monitor.onItemsChanged = { changedCount += 1 }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(
            imageData: makeOversizedDecodablePNG(),
            imageIsPNG: true,
            pasteboardTypes: ["public.png"]
        )
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(changedCount, 0)
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDelayedCapturePreservesPollTimeTimestamp() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorTimestamp")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(5)
        var currentNow = t0
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)

        let monitor = ClipboardMonitor(
            reader: reader,
            frontmostAppProvider: app,
            store: store,
            now: { currentNow },
            recordCapture: { snapshot, config, capturedAt, generation in
                if snapshot.plainText == "first" {
                    firstStarted.signal()
                    releaseFirst.wait()
                }
                return try store.record(
                    snapshot: snapshot,
                    config: config,
                    now: capturedAt,
                    expectedClearGeneration: generation
                ) != nil
            }
        )
        defer { monitor.stop() }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "first")
        monitor.pollOnce()
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 2), .success)

        currentNow = t1
        reader.changeCount = 2
        reader.snapshot = PasteboardSnapshot(plainText: "second")
        monitor.pollOnce()

        currentNow = t0.addingTimeInterval(60)
        releaseFirst.signal()
        await monitor.flushPendingCaptures()

        let byText = Dictionary(uniqueKeysWithValues: store.items.compactMap { item in
            item.plainText.map { ($0, item) }
        })
        XCTAssertEqual(byText["first"]?.firstCopiedAt, t0)
        XCTAssertEqual(byText["first"]?.lastCopiedAt, t0)
        XCTAssertEqual(byText["second"]?.firstCopiedAt, t1)
        XCTAssertEqual(byText["second"]?.lastCopiedAt, t1)
    }

    func testRecordErrorFiresOnRecordErrorWithoutFiringOnItemsChanged() async throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorRecordError")
        defer { removeTestDirectory(directory) }
        let blockingFile = directory.appendingPathComponent("not-a-directory", isDirectory: false)
        try Data("block".utf8).write(to: blockingFile)
        let store = HistoryStore(directoryURL: blockingFile)
        let reader = FakePasteboardReader()
        let app = TestFrontmostAppProvider()
        let monitor = makeMonitor(reader: reader, appProvider: app, store: store)
        defer { monitor.stop() }

        var changedCount = 0
        var recordedErrors: [any Error] = []
        var errorRanOnMain = false
        monitor.onItemsChanged = { changedCount += 1 }
        monitor.onRecordError = { error in
            errorRanOnMain = Thread.isMainThread
            recordedErrors.append(error)
        }
        monitor.start()

        reader.changeCount = 1
        reader.snapshot = PasteboardSnapshot(plainText: "will fail to persist")
        monitor.pollOnce()
        await monitor.flushPendingCaptures()

        XCTAssertEqual(changedCount, 0)
        XCTAssertEqual(recordedErrors.count, 1)
        XCTAssertTrue(errorRanOnMain)
        XCTAssertEqual(recordedErrors.first as? HistoryStoreError, .unreadableHistoryPreserved)
    }

    func testLargeRTFSkipsMainActorFallbackWhileContentClassifierStillExtractsText() throws {
        let smallRTF = Data("{\\rtf1\\ansi Hello Small RTF}".utf8)
        let smallItem = NSPasteboardItem()
        smallItem.setData(smallRTF, forType: .rtf)
        let smallSnapshot = SystemPasteboardReader.extractSnapshot(from: [smallItem], sourceApp: nil)
        XCTAssertNil(smallSnapshot.plainText)
        XCTAssertEqual(smallSnapshot.rtfPlainTextFallback?.trimmingCharacters(in: .whitespacesAndNewlines), "Hello Small RTF")

        let padding = String(repeating: "00", count: (SystemPasteboardReader.maxMainActorRTFFallbackBytes / 2) + 1024)
        let largeRTF = Data("{\\rtf1\\ansi {\\*\\pict \(padding)}Hello Large RTF}".utf8)
        XCTAssertGreaterThan(largeRTF.count, SystemPasteboardReader.maxMainActorRTFFallbackBytes)

        let largeItem = NSPasteboardItem()
        largeItem.setData(largeRTF, forType: .rtf)
        let snapshot = SystemPasteboardReader.extractSnapshot(from: [largeItem], sourceApp: nil)
        XCTAssertEqual(snapshot.rtfData, largeRTF)
        XCTAssertNil(snapshot.plainText)
        XCTAssertNil(snapshot.rtfPlainTextFallback)

        let classified = try XCTUnwrap(ContentClassifier.classify(snapshot))
        XCTAssertEqual(classified.type, .text)
        XCTAssertEqual(classified.plainText?.trimmingCharacters(in: .whitespacesAndNewlines), "Hello Large RTF")
    }

    func testFileURLItemSkipsTIFFIconBlobWhileStandaloneTIFFIsStillRead() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)

        let fileURL = URL(fileURLWithPath: "/tmp/bufer-icon-skip.txt")
        let tiffIcon = Data("fake-finder-icon-tiff".utf8)
        pasteboard.clearContents()
        let fileItem = NSPasteboardItem()
        fileItem.setString(fileURL.absoluteString, forType: .fileURL)
        fileItem.setData(tiffIcon, forType: .tiff)
        pasteboard.writeObjects([fileItem])

        let fileOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(fileSnapshot) = fileOutcome else {
            return XCTFail("Expected file snapshot, got \(fileOutcome)")
        }
        XCTAssertEqual(fileSnapshot.fileURLs, [fileURL])
        XCTAssertNil(fileSnapshot.imageData)

        pasteboard.clearContents()
        let tiffOnlyItem = NSPasteboardItem()
        tiffOnlyItem.setData(tiffIcon, forType: .tiff)
        pasteboard.writeObjects([tiffOnlyItem])

        let tiffOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(tiffSnapshot) = tiffOutcome else {
            return XCTFail("Expected TIFF snapshot, got \(tiffOutcome)")
        }
        XCTAssertEqual(tiffSnapshot.imageData, tiffIcon)
        XCTAssertFalse(tiffSnapshot.imageIsPNG)
    }

    func testStartReflectsInitialAlwaysDenyAndDefaultResetRestoresAllowed() throws {
        let directory = try makeTestDirectory(prefix: "BuferMonitorInitialDenyReset")
        defer { removeTestDirectory(directory) }
        let store = makeStore(in: directory)
        let reader = FakePasteboardReader()
        reader.accessBehavior = .alwaysDeny
        let monitor = makeMonitor(reader: reader, appProvider: TestFrontmostAppProvider(), store: store)
        defer { monitor.stop() }

        var transitions: [PasteboardAccessState] = []
        monitor.onAccessStateChanged = { transitions.append($0) }

        monitor.start()
        XCTAssertEqual(monitor.accessState, .denied)
        XCTAssertEqual(transitions, [.denied])

        reader.accessBehavior = .default
        monitor.refreshAccessState()
        XCTAssertEqual(monitor.accessState, .allowed)
        XCTAssertEqual(transitions, [.denied, .allowed])

        monitor.pause()
        reader.accessBehavior = .ask
        monitor.resume()
        XCTAssertEqual(monitor.accessState, .requiresApproval)
        XCTAssertEqual(transitions, [.denied, .allowed, .requiresApproval])

        monitor.pause()
        reader.accessBehavior = .default
        monitor.resume()
        XCTAssertEqual(monitor.accessState, .allowed)
        XCTAssertEqual(transitions, [.denied, .allowed, .requiresApproval, .allowed])
    }

    func testNonFileURLInFileURLTypeIsIgnoredAndDoesNotSubmitCapture() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let systemReader = SystemPasteboardReader(pasteboard: pasteboard)

        pasteboard.clearContents()
        let nonFileItem = NSPasteboardItem()
        nonFileItem.setString("https://example.com/not-a-file", forType: .fileURL)
        XCTAssertTrue(pasteboard.writeObjects([nonFileItem]))

        let outcome = systemReader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(snapshot) = outcome else {
            return XCTFail("Expected a snapshot, got \(outcome)")
        }
        XCTAssertTrue(snapshot.fileURLs.isEmpty)
        XCTAssertNil(snapshot.plainText)
        XCTAssertNil(snapshot.rtfData)
        XCTAssertNil(snapshot.htmlData)
        XCTAssertNil(snapshot.urlString)
        XCTAssertNil(snapshot.imageData)

        let directSnapshot = SystemPasteboardReader.extractSnapshot(from: [nonFileItem], sourceApp: nil)
        XCTAssertTrue(directSnapshot.fileURLs.isEmpty)

        for behavior in [NSPasteboard.AccessBehavior.default, .alwaysAllow] {
            let directory = try makeTestDirectory(prefix: "BuferMonitorNonFileURL")
            defer { removeTestDirectory(directory) }
            let store = makeStore(in: directory)
            let reader = AccessBehaviorOverridingPasteboardReader(
                wrapped: systemReader,
                accessBehavior: behavior
            )
            let captureCounter = CaptureCounter()
            let monitor = ClipboardMonitor(
                reader: reader,
                frontmostAppProvider: TestFrontmostAppProvider(),
                store: store,
                recordCapture: { snapshot, config, capturedAt, generation in
                    captureCounter.increment()
                    return try store.record(
                        snapshot: snapshot,
                        config: config,
                        now: capturedAt,
                        expectedClearGeneration: generation
                    ) != nil
                }
            )
            defer { monitor.stop() }
            monitor.start()

            pasteboard.clearContents()
            let monitorItem = NSPasteboardItem()
            monitorItem.setString("https://example.com/not-a-file", forType: .fileURL)
            XCTAssertTrue(pasteboard.writeObjects([monitorItem]))

            monitor.pollOnce()
            await monitor.flushPendingCaptures()

            XCTAssertEqual(captureCounter.value, 0, "Must not submit capture for non-file URL under \(behavior)")
            XCTAssertTrue(store.items.isEmpty)
            XCTAssertEqual(monitor.lastChangeCount, pasteboard.changeCount)
        }
    }

    func testFileURLFilteringKeepsValidFileURLsInSingleAndMultiItemPasteboards() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = SystemPasteboardReader(pasteboard: pasteboard)
        let validFileURL = URL(fileURLWithPath: "/tmp/bufer-valid-file.txt").standardizedFileURL

        pasteboard.clearContents()
        let singleValidItem = NSPasteboardItem()
        singleValidItem.setString(validFileURL.absoluteString, forType: .fileURL)
        XCTAssertTrue(pasteboard.writeObjects([singleValidItem]))

        let singleOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(singleSnapshot) = singleOutcome else {
            return XCTFail("Expected single-item snapshot, got \(singleOutcome)")
        }
        XCTAssertEqual(singleSnapshot.fileURLs, [validFileURL])

        let secondValidFileURL = URL(fileURLWithPath: "/tmp/bufer-second-valid-file.txt").standardizedFileURL
        pasteboard.clearContents()
        let nonFileItem = NSPasteboardItem()
        nonFileItem.setString("https://example.com/not-a-file", forType: .fileURL)
        let validItemOne = NSPasteboardItem()
        validItemOne.setString(validFileURL.absoluteString, forType: .fileURL)
        let validItemTwo = NSPasteboardItem()
        validItemTwo.setString(secondValidFileURL.absoluteString, forType: .fileURL)
        XCTAssertTrue(pasteboard.writeObjects([nonFileItem, validItemOne, validItemTwo]))

        let multiOutcome = reader.readOutcome(
            expectedChangeCount: pasteboard.changeCount,
            sourceApp: nil,
            shouldIgnore: { _ in false },
            shouldIgnoreSourceBundleID: { _ in false }
        )
        guard case let .snapshot(multiSnapshot) = multiOutcome else {
            return XCTFail("Expected multi-item snapshot, got \(multiOutcome)")
        }
        XCTAssertEqual(multiSnapshot.fileURLs, [validFileURL, secondValidFileURL])
    }
}

private final class CaptureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class RecordingPasteboardDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let strings: [NSPasteboard.PasteboardType: String]
    private let data: [NSPasteboard.PasteboardType: Data]
    private(set) var requestedTypes: [NSPasteboard.PasteboardType] = []

    init(
        strings: [NSPasteboard.PasteboardType: String] = [:],
        data: [NSPasteboard.PasteboardType: Data] = [:]
    ) {
        self.strings = strings
        self.data = data
    }

    func pasteboard(
        _ pasteboard: NSPasteboard?,
        item: NSPasteboardItem,
        provideDataForType type: NSPasteboard.PasteboardType
    ) {
        requestedTypes.append(type)
        if let value = strings[type] {
            item.setString(value, forType: type)
        } else if let payload = data[type] {
            item.setData(payload, forType: type)
        }
    }
}

@MainActor
private final class AccessBehaviorOverridingPasteboardReader: PasteboardReading {
    private let wrapped: SystemPasteboardReader
    var accessBehavior: NSPasteboard.AccessBehavior

    init(wrapped: SystemPasteboardReader, accessBehavior: NSPasteboard.AccessBehavior) {
        self.wrapped = wrapped
        self.accessBehavior = accessBehavior
    }

    var changeCount: Int {
        wrapped.changeCount
    }

    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool,
        shouldIgnoreSourceBundleID: (String) -> Bool
    ) -> PasteboardReadOutcome {
        wrapped.readOutcome(
            expectedChangeCount: expectedChangeCount,
            sourceApp: sourceApp,
            shouldIgnore: shouldIgnore,
            shouldIgnoreSourceBundleID: shouldIgnoreSourceBundleID
        )
    }
}

@MainActor
private final class FakePasteboardReader: PasteboardReading {
    var changeCount = 0
    var accessBehavior: NSPasteboard.AccessBehavior = .alwaysAllow
    var itemTypesValue: [[String]] = [["public.utf8-plain-text"]]
    var snapshot = PasteboardSnapshot()
    var readResultOverride: PasteboardSnapshot?
    var readOutcomeOverride: PasteboardReadOutcome?
    var behaviorAfterRead: NSPasteboard.AccessBehavior?
    var afterTypeInspection: (() -> Void)?
    private(set) var itemTypesCallCount = 0
    private(set) var readCallCount = 0

    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool,
        shouldIgnoreSourceBundleID: (String) -> Bool
    ) -> PasteboardReadOutcome {
        itemTypesCallCount += 1
        guard changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        if let readOutcomeOverride {
            readCallCount += 1
            if let behaviorAfterRead {
                accessBehavior = behaviorAfterRead
                self.behaviorAfterRead = nil
            }
            return readOutcomeOverride
        }
        let flattenedTypes = itemTypesValue.flatMap { $0 }
        if shouldIgnore(flattenedTypes) {
            return changeCount == expectedChangeCount ? .ignored : .changeCountMismatch
        }
        readCallCount += 1
        afterTypeInspection?()
        if let behaviorAfterRead {
            accessBehavior = behaviorAfterRead
            self.behaviorAfterRead = nil
        }
        guard changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        var result = readResultOverride ?? snapshot
        if result.sourceApp == nil {
            result.sourceApp = sourceApp
        }
        return .snapshot(result)
    }
}

private final class AsyncCaptureBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            condition.lock()
            if started {
                condition.unlock()
                continuation.resume()
            } else {
                startWaiters.append(continuation)
                condition.unlock()
            }
        }
    }

    @discardableResult
    func markStartedAndWaitForRelease(timeout: TimeInterval = 5) -> Bool {
        condition.lock()
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        condition.unlock()

        for waiter in waiters {
            waiter.resume()
        }

        let deadline = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        defer { condition.unlock() }
        while !released {
            if !condition.wait(until: deadline) {
                return released
            }
        }
        return true
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }
}
