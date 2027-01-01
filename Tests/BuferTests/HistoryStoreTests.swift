import CoreGraphics
import Darwin
import Foundation
import ImageIO
import XCTest
import zlib
@testable import BuferCore

final class HistoryStoreTests: TemporaryDirectoryTestCase {
    private func makeStore(directory: URL? = nil) throws -> (store: HistoryStore, directory: URL) {
        let dir: URL
        if let directory {
            dir = directory
        } else {
            dir = try makeDirectory()
        }
        return (HistoryStore(directoryURL: dir), dir)
    }

    private func writeManifest(
        _ items: [ClipboardItem],
        schemaVersion: Int = 1,
        into directory: URL
    ) throws {
        struct Manifest: Codable {
            let schemaVersion: Int
            let items: [ClipboardItem]
        }
        let data = try JSONEncoder().encode(Manifest(schemaVersion: schemaVersion, items: items))
        let url = directory.appendingPathComponent("history.json")
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let blobs = directory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(
            at: blobs,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    // MARK: - Persistence & dedup

    func testRecordPersistsAcrossReloadWithPrivatePermissions() throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let now = fixedDate()
        let snapshot = PasteboardSnapshot(
            plainText: "Hello Bufer",
            sourceApp: ClipboardSourceApp(bundleIdentifier: "com.apple.Notes", name: "Notes")
        )

        let item = try XCTUnwrap(try store.record(snapshot: snapshot, config: .default, now: now))
        XCTAssertEqual(item.type, .text)
        XCTAssertEqual(item.plainText, "Hello Bufer")
        XCTAssertEqual(item.title, "Hello Bufer")
        XCTAssertEqual(item.timesCopied, 1)
        XCTAssertEqual(item.firstCopiedAt, now)
        XCTAssertEqual(item.lastCopiedAt, now)
        XCTAssertFalse(item.isPinned)
        XCTAssertNil(item.pinnedAt)
        XCTAssertEqual(item.sourceApp?.name, "Notes")
        XCTAssertEqual(store.items, [item])

        XCTAssertEqual(posixPermissions(at: directory), 0o700)
        XCTAssertEqual(posixPermissions(at: directory.appendingPathComponent("blobs")), 0o700)
        let historyURL = directory.appendingPathComponent("history.json")
        XCTAssertEqual(posixPermissions(at: historyURL), 0o600)
        XCTAssertEqual(directoryEntryNames(at: directory).sorted(), ["blobs", "history.json"])

        let reloaded = HistoryStore(directoryURL: directory)
        XCTAssertEqual(reloaded.items, [item])
        XCTAssertEqual(try reloaded.flush(), 1)
    }

    func testDeduplicationIncrementsCopiesUpdatesTimestampPreservesPinAndMovesToTop() throws {
        let (store, directory) = try makeStore()
        let t0 = fixedDate(hour: 10, minute: 0, second: 0)
        let t1 = t0.addingTimeInterval(10)
        let t2 = t0.addingTimeInterval(20)
        let t3 = t0.addingTimeInterval(30)
        let t4 = t0.addingTimeInterval(40)
        let t5 = t0.addingTimeInterval(50)

        let first = try XCTUnwrap(try store.record(snapshot: PasteboardSnapshot(plainText: "first"), config: .default, now: t0))
        let second = try XCTUnwrap(try store.record(snapshot: PasteboardSnapshot(plainText: "second"), config: .default, now: t1))
        let third = try XCTUnwrap(try store.record(snapshot: PasteboardSnapshot(plainText: "third"), config: .default, now: t2))
        XCTAssertEqual(store.items.map(\.id), [third.id, second.id, first.id])

        let pinnedFirst = try XCTUnwrap(try store.togglePin(id: first.id, now: t3))
        XCTAssertTrue(pinnedFirst.isPinned)
        XCTAssertEqual(pinnedFirst.pinnedAt, t3)

        let recopiedFirst = try XCTUnwrap(try store.record(snapshot: PasteboardSnapshot(plainText: "first"), config: .default, now: t4))
        XCTAssertEqual(store.items.count, 3)
        XCTAssertEqual(recopiedFirst.id, first.id)
        XCTAssertEqual(recopiedFirst.timesCopied, 2)
        XCTAssertEqual(recopiedFirst.firstCopiedAt, t0)
        XCTAssertEqual(recopiedFirst.lastCopiedAt, t4)
        XCTAssertTrue(recopiedFirst.isPinned)
        XCTAssertEqual(recopiedFirst.pinnedAt, t3)
        XCTAssertEqual(store.items.first?.id, first.id)

        let recopiedSecond = try XCTUnwrap(try store.record(snapshot: PasteboardSnapshot(plainText: "second"), config: .default, now: t5))
        XCTAssertEqual(recopiedSecond.id, second.id)
        XCTAssertEqual(recopiedSecond.timesCopied, 2)
        XCTAssertEqual(recopiedSecond.lastCopiedAt, t5)
        XCTAssertFalse(recopiedSecond.isPinned)
        XCTAssertEqual(store.items.first?.id, second.id)
        XCTAssertEqual(store.items.count, 3)

        let reloaded = HistoryStore(directoryURL: directory)
        XCTAssertEqual(reloaded.items.count, 3)
        let persistedFirst = reloaded.items.first { $0.id == first.id }
        XCTAssertEqual(persistedFirst?.timesCopied, 2)
        XCTAssertEqual(persistedFirst?.isPinned, true)
        XCTAssertEqual(persistedFirst?.pinnedAt, t3)
        XCTAssertEqual(persistedFirst?.lastCopiedAt, t4)
    }

    func testTogglePinPersistsAndUnknownIDReturnsNil() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate()
        let item = try XCTUnwrap(try store.record(snapshot: PasteboardSnapshot(plainText: "pin me"), config: .default, now: now))

        let pinned = try XCTUnwrap(try store.togglePin(id: item.id, now: now.addingTimeInterval(5)))
        XCTAssertTrue(pinned.isPinned)
        XCTAssertEqual(pinned.pinnedAt, now.addingTimeInterval(5))
        XCTAssertEqual(HistoryStore(directoryURL: directory).items.first?.isPinned, true)

        let unpinned = try XCTUnwrap(try store.togglePin(id: item.id, now: now.addingTimeInterval(10)))
        XCTAssertFalse(unpinned.isPinned)
        XCTAssertNil(unpinned.pinnedAt)
        XCTAssertEqual(HistoryStore(directoryURL: directory).items.first?.isPinned, false)

        XCTAssertNil(try store.togglePin(id: UUID(), now: now))
        XCTAssertEqual(store.items.count, 1)
    }

    func testSingleItemLookupHelpersReflectMutationsAndRemoval() throws {
        let (store, _) = try makeStore()
        let t0 = fixedDate(hour: 12)
        let missingID = UUID()

        XCTAssertNil(store.item(id: missingID))
        XCTAssertFalse(store.contains(id: missingID))
        XCTAssertFalse(store.contains(type: .text, contentHash: "missing"))

        let first = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "alpha"), config: .default, now: t0)
        )
        let second = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "beta"), config: .default, now: t0.addingTimeInterval(5))
        )

        XCTAssertEqual(store.item(id: first.id), first)
        XCTAssertEqual(store.item(id: second.id), second)
        XCTAssertTrue(store.contains(id: first.id))
        XCTAssertFalse(store.contains(id: missingID))
        XCTAssertTrue(store.contains(type: .text, contentHash: first.contentHash))
        XCTAssertFalse(store.contains(type: .image, contentHash: first.contentHash))
        XCTAssertFalse(store.contains(type: .text, contentHash: "missing"))

        // Re-copying updates the stored entry in place (deduplicated).
        let recopied = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "alpha"), config: .default, now: t0.addingTimeInterval(15))
        )
        XCTAssertEqual(recopied.id, first.id)
        XCTAssertEqual(store.item(id: first.id)?.timesCopied, 2)
        XCTAssertEqual(store.item(id: first.id)?.lastCopiedAt, t0.addingTimeInterval(15))

        // Pinning keeps an entry across clearUnpinned.
        _ = try store.togglePin(id: second.id, now: t0.addingTimeInterval(20))
        XCTAssertEqual(store.item(id: second.id)?.isPinned, true)

        _ = try store.delete(id: first.id)
        XCTAssertNil(store.item(id: first.id))
        XCTAssertFalse(store.contains(id: first.id))
        XCTAssertFalse(store.contains(type: .text, contentHash: first.contentHash))
        XCTAssertTrue(store.contains(id: second.id))

        _ = try store.togglePin(id: second.id, now: t0.addingTimeInterval(25))
        _ = try store.clearUnpinned()
        XCTAssertNil(store.item(id: second.id))
        XCTAssertFalse(store.contains(id: second.id))
        XCTAssertFalse(store.contains(type: .text, contentHash: second.contentHash))
    }

    // MARK: - Blobs

    func testImageBlobsAreWrittenReadAndDeleted() throws {
        let (store, directory) = try makeStore()
        let png = makeTestPNG(width: 320, height: 160)
        let item = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: fixedDate()
            )
        )
        XCTAssertEqual(item.type, .image)
        let metadata = try XCTUnwrap(item.image)
        XCTAssertEqual(metadata.width, 320)
        XCTAssertEqual(metadata.height, 160)
        XCTAssertEqual(metadata.byteSize, png.count)
        XCTAssertTrue(metadata.blobFilename.hasSuffix(".png"))
        XCTAssertTrue(metadata.thumbnailFilename.contains(".thumb.png"))
        XCTAssertEqual(store.readImageData(for: item), png)
        let thumbnail = try XCTUnwrap(store.readThumbnailData(for: item))
        XCTAssertFalse(thumbnail.isEmpty)
        XCTAssertNotEqual(thumbnail, png)

        let blobsDirectory = directory.appendingPathComponent("blobs")
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory).sorted(), [metadata.blobFilename, metadata.thumbnailFilename].sorted())
        XCTAssertEqual(posixPermissions(at: blobsDirectory.appendingPathComponent(metadata.blobFilename)), 0o600)
        XCTAssertEqual(posixPermissions(at: blobsDirectory.appendingPathComponent(metadata.thumbnailFilename)), 0o600)

        XCTAssertEqual(try store.delete(id: item.id)?.id, item.id)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
        XCTAssertNil(store.readImageData(for: item))
        XCTAssertNil(store.readThumbnailData(for: item))
        XCTAssertNil(try store.delete(id: item.id))
        XCTAssertEqual(HistoryStore(directoryURL: directory).items, [])
    }

    func testRichTextBlobsSurviveDeduplicationAndUnpinnedClearRemovesUnpinnedBlobsOnly() throws {
        let (store, directory) = try makeStore()
        let t0 = fixedDate(hour: 9)
        let rtf = Data("{\\rtf1 rich}".utf8)
        let html = Data("<p>rich</p>".utf8)
        let richItem = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "rich text", rtfData: rtf, htmlData: html),
                config: .default,
                now: t0
            )
        )
        let richText = try XCTUnwrap(richItem.richText)
        XCTAssertEqual(store.readRTFData(for: richItem), rtf)
        XCTAssertEqual(store.readHTMLData(for: richItem), html)
        XCTAssertNotNil(richText.rtfBlobFilename)
        XCTAssertNotNil(richText.htmlBlobFilename)

        let deduped = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "rich text"),
                config: .default,
                now: t0.addingTimeInterval(10)
            )
        )
        XCTAssertEqual(deduped.id, richItem.id)
        XCTAssertEqual(deduped.timesCopied, 2)
        XCTAssertEqual(deduped.richText, richText)
        XCTAssertEqual(store.readRTFData(for: deduped), rtf)
        XCTAssertEqual(store.readHTMLData(for: deduped), html)

        let imageUnpinned = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(width: 16, height: 16), imageIsPNG: true),
                config: .default,
                now: t0.addingTimeInterval(20)
            )
        )
        let imagePinned = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: makeTestJPEG(width: 24, height: 24), imageIsPNG: false),
                config: .default,
                now: t0.addingTimeInterval(30)
            )
        )
        _ = try store.togglePin(id: imagePinned.id, now: t0.addingTimeInterval(35))

        let blobsDirectory = directory.appendingPathComponent("blobs")
        let unpinnedBlobNames = Set([
            richText.rtfBlobFilename!,
            richText.htmlBlobFilename!,
            imageUnpinned.image!.blobFilename,
            imageUnpinned.image!.thumbnailFilename
        ])
        let pinnedBlobNames = Set([
            imagePinned.image!.blobFilename,
            imagePinned.image!.thumbnailFilename
        ])
        XCTAssertTrue(unpinnedBlobNames.isSubset(of: Set(directoryEntryNames(at: blobsDirectory))))

        let removedCount = try store.clearUnpinned()
        XCTAssertEqual(removedCount, 2)
        XCTAssertEqual(store.items.map(\.id), [imagePinned.id])
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), pinnedBlobNames)
        XCTAssertNotNil(store.readImageData(for: imagePinned))
        XCTAssertNotNil(store.readThumbnailData(for: imagePinned))
        XCTAssertNil(store.readRTFData(for: richItem))
        XCTAssertNil(store.readHTMLData(for: richItem))
        XCTAssertNil(store.readImageData(for: imageUnpinned))
        XCTAssertEqual(HistoryStore(directoryURL: directory).items.map(\.id), [imagePinned.id])
    }

    func testOversizedImageIsNotRecordedAndLeavesNoFiles() throws {
        let (store, directory) = try makeStore()
        let oversized = makeOversizedDecodablePNG()
        let result = try store.record(
            snapshot: PasteboardSnapshot(imageData: oversized, imageIsPNG: true),
            config: .default,
            now: fixedDate()
        )
        XCTAssertNil(result)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(directoryEntryNames(at: directory.appendingPathComponent("blobs")), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.json").path))
        XCTAssertNil(try store.record(snapshot: PasteboardSnapshot(plainText: "   "), config: .default, now: fixedDate()))
    }

    // MARK: - Retention

    func testRetentionEnforcesCountAndAgeOnlyOnUnpinnedItems() throws {
        let directory = try makeDirectory()
        let now = fixedDate()
        let base = now.addingTimeInterval(-20 * 24 * 60 * 60)

        var items: [ClipboardItem] = []
        let pinnedOld = makeItem(title: "pinned-old", plainText: "pinned-old", lastCopiedAt: base.addingTimeInterval(-1000), pinned: true, pinnedAt: base)
        items.append(pinnedOld)
        for index in 0..<101 {
            items.append(
                makeItem(
                    title: "item-\(index)",
                    plainText: "item-\(index)",
                    lastCopiedAt: base.addingTimeInterval(Double(index) * 60)
                )
            )
        }
        let oldestUnpinnedID = items[1].id
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
        let evictedBlob = "\(oldestUnpinnedID.uuidString).png"
        let evictedThumb = "\(oldestUnpinnedID.uuidString).thumb.png"
        try Data([1, 2, 3]).write(to: blobsDirectory.appendingPathComponent(evictedBlob))
        try Data([4, 5, 6]).write(to: blobsDirectory.appendingPathComponent(evictedThumb))
        items[1].type = .image
        items[1].image = ImageMetadata(width: 1, height: 1, byteSize: 3, blobFilename: evictedBlob, thumbnailFilename: evictedThumb)

        let pinnedBlob = "\(pinnedOld.id.uuidString).png"
        try Data([7, 8]).write(to: blobsDirectory.appendingPathComponent(pinnedBlob))
        items[0].type = .image
        items[0].image = ImageMetadata(
            width: 1,
            height: 1,
            byteSize: 2,
            blobFilename: pinnedBlob,
            thumbnailFilename: "\(pinnedOld.id.uuidString).thumb.png"
        )
        try writeManifest(items, into: directory)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.itemCount, 102)

        var config = BuferConfig.default
        config.historyLimit = .items100
        config.retentionPeriod = .thirtyDays
        config.isTrackingPaused = false

        let removedCount = try store.applyRetention(config: config, now: now)
        XCTAssertEqual(removedCount, 1)
        XCTAssertEqual(store.itemCount, 101)
        XCTAssertNil(store.items.first { $0.id == oldestUnpinnedID })
        XCTAssertNotNil(store.items.first { $0.id == pinnedOld.id })
        XCTAssertEqual(store.items.filter { !$0.isPinned }.count, 100)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(evictedBlob).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(evictedThumb).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(pinnedBlob).path))

        let ageNow = fixedDate(year: 2027, month: 2, day: 1, hour: 12)
        let fresh = makeItem(title: "fresh", lastCopiedAt: ageNow.addingTimeInterval(-1 * 24 * 60 * 60))
        let atCutoff = makeItem(title: "at-cutoff", lastCopiedAt: ageNow.addingTimeInterval(-7 * 24 * 60 * 60))
        let tooOld = makeItem(title: "too-old", lastCopiedAt: ageNow.addingTimeInterval(-7 * 24 * 60 * 60 - 1))
        let oldPinned = makeItem(
            title: "old-pinned",
            lastCopiedAt: ageNow.addingTimeInterval(-90 * 24 * 60 * 60),
            pinned: true,
            pinnedAt: ageNow.addingTimeInterval(-90 * 24 * 60 * 60)
        )
        let ageDirectory = try makeDirectory()
        try writeManifest([fresh, atCutoff, tooOld, oldPinned], into: ageDirectory)
        let ageStore = HistoryStore(directoryURL: ageDirectory)
        var sevenDayConfig = BuferConfig.default
        sevenDayConfig.historyLimit = .items100
        sevenDayConfig.retentionPeriod = .sevenDays

        XCTAssertEqual(try ageStore.applyRetention(config: sevenDayConfig, now: ageNow), 1)
        XCTAssertEqual(Set(ageStore.items.map(\.id)), Set([fresh.id, atCutoff.id, oldPinned.id]))

        var foreverConfig = sevenDayConfig
        foreverConfig.retentionPeriod = .forever
        foreverConfig.historyLimit = .items1000
        XCTAssertEqual(try ageStore.applyRetention(config: foreverConfig, now: ageNow), 0)
        XCTAssertEqual(ageStore.itemCount, 3)
    }

    // MARK: - Recovery, orphans, concurrency

    func testOrphanCleanupAndSymlinkedManifestRejection() throws {
        let (store, directory) = try makeStore()
        let image = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(), imageIsPNG: true),
                config: .default,
                now: fixedDate()
            )
        )
        let blobsDirectory = directory.appendingPathComponent("blobs")
        let orphan = blobsDirectory.appendingPathComponent("orphan.png")
        try Data("orphan".utf8).write(to: orphan)

        XCTAssertEqual(store.cleanupOrphanBlobs(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([image.image!.blobFilename, image.image!.thumbnailFilename])
        )
        XCTAssertEqual(store.readImageData(for: image), try Data(contentsOf: blobsDirectory.appendingPathComponent(image.image!.blobFilename)))

        let separate = try makeDirectory()
        let outsideDirectory = try makeDirectory()
        try writeManifest([makeItem(title: "outside", plainText: "outside")], into: outsideDirectory)
        XCTAssertEqual(HistoryStore(directoryURL: outsideDirectory).itemCount, 1)
        let outside = outsideDirectory.appendingPathComponent("history.json")
        let outsideData = try Data(contentsOf: outside)
        try FileManager.default.createSymbolicLink(
            at: separate.appendingPathComponent("history.json"),
            withDestinationURL: outside
        )
        let symlinkedStore = HistoryStore(directoryURL: separate)
        XCTAssertTrue(symlinkedStore.items.isEmpty)
        XCTAssertTrue(symlinkedStore.didPreserveCorruptManifest)
        XCTAssertEqual(try symlinkedStore.flush(), 0)
        XCTAssertEqual(try Data(contentsOf: outside), outsideData)

        let missing = try makeDirectory()
        let missingStore = HistoryStore(directoryURL: missing)
        XCTAssertTrue(missingStore.items.isEmpty)
        XCTAssertEqual(posixPermissions(at: missing), 0o700)
    }

    func testConcurrentRecordsAreThreadSafe() throws {
        let (store, directory) = try makeStore()
        let base = fixedDate()
        let config = BuferConfig.default
        DispatchQueue.concurrentPerform(iterations: 20) { index in
            _ = try? store.record(
                snapshot: PasteboardSnapshot(plainText: "concurrent-\(index)"),
                config: config,
                now: base.addingTimeInterval(Double(index))
            )
        }
        XCTAssertEqual(store.itemCount, 20)
        XCTAssertEqual(Set(store.items.compactMap(\.plainText)).count, 20)
        XCTAssertEqual(HistoryStore(directoryURL: directory).itemCount, 20)
    }

    // MARK: - Manifest size and unreadable manifest preservation

    func testManifestBudgetEvictsOldestUnpinnedPreservesPinnedCleansBlobsAndAllowsSubsequentCopies() throws {
        let directory = try makeDirectory()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let historyURL = directory.appendingPathComponent("history.json")
        let t0 = fixedDate(hour: 10)

        let seedStore = HistoryStore(directoryURL: directory)
        let pinnedItem = try XCTUnwrap(
            try seedStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "pinned-" + String(repeating: "p", count: 900),
                    rtfData: Data("{\\rtf1 pinned}".utf8)
                ),
                config: .default,
                now: t0
            )
        )
        _ = try seedStore.togglePin(id: pinnedItem.id, now: t0.addingTimeInterval(1))
        let oldestUnpinned = try XCTUnwrap(
            try seedStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "oldest-" + String(repeating: "o", count: 900),
                    rtfData: Data("{\\rtf1 oldest}".utf8)
                ),
                config: .default,
                now: t0.addingTimeInterval(10)
            )
        )
        let middleUnpinned = try XCTUnwrap(
            try seedStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "middle-" + String(repeating: "m", count: 900),
                    rtfData: Data("{\\rtf1 middle}".utf8)
                ),
                config: .default,
                now: t0.addingTimeInterval(20)
            )
        )

        let threeItemManifestSize = try Data(contentsOf: historyURL).count
        let budget = threeItemManifestSize + 64
        let store = HistoryStore(directoryURL: directory, maxManifestBytes: budget)
        XCTAssertEqual(store.itemCount, 3)

        let newest = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "newest-" + String(repeating: "n", count: 900),
                    rtfData: Data("{\\rtf1 newest}".utf8)
                ),
                config: .default,
                now: t0.addingTimeInterval(30)
            )
        )

        XCTAssertNil(store.items.first { $0.id == oldestUnpinned.id })
        XCTAssertNotNil(store.items.first { $0.id == pinnedItem.id })
        XCTAssertNotNil(store.items.first { $0.id == middleUnpinned.id })
        XCTAssertNotNil(store.items.first { $0.id == newest.id })
        XCTAssertLessThanOrEqual(try Data(contentsOf: historyURL).count, budget)

        let evictedBlob = try XCTUnwrap(oldestUnpinned.richText?.rtfBlobFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(evictedBlob).path))
        XCTAssertNotNil(store.readRTFData(for: pinnedItem))
        XCTAssertNotNil(store.readRTFData(for: newest))

        let reloaded = HistoryStore(directoryURL: directory, maxManifestBytes: budget)
        XCTAssertEqual(Set(reloaded.items.map(\.id)), Set([pinnedItem.id, middleUnpinned.id, newest.id]))

        let beforeOversizedData = try Data(contentsOf: historyURL)
        let beforeOversizedBlobs = Set(directoryEntryNames(at: blobsDirectory))
        XCTAssertThrowsError(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "huge-" + String(repeating: "h", count: budget),
                    rtfData: Data("{\\rtf1 huge}".utf8)
                ),
                config: .default,
                now: t0.addingTimeInterval(40)
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(try Data(contentsOf: historyURL), beforeOversizedData)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), beforeOversizedBlobs)

        let tinyFollowUp = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "tiny"),
                config: .default,
                now: t0.addingTimeInterval(50)
            )
        )
        XCTAssertEqual(store.items.first?.id, tinyFollowUp.id)
        XCTAssertNotNil(store.items.first { $0.id == pinnedItem.id })
        XCTAssertLessThanOrEqual(try Data(contentsOf: historyURL).count, budget)
    }

    func testApplyRetentionEvictsOldestUnpinnedWhenManifestExceedsBudget() throws {
        let directory = try makeDirectory()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let historyURL = directory.appendingPathComponent("history.json")
        let t0 = fixedDate(hour: 11)

        let seedStore = HistoryStore(directoryURL: directory)
        let pinnedItem = try XCTUnwrap(
            try seedStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "pin-" + String(repeating: "a", count: 800),
                    rtfData: Data("{\\rtf1 pin}".utf8)
                ),
                config: .default,
                now: t0
            )
        )
        _ = try seedStore.togglePin(id: pinnedItem.id, now: t0.addingTimeInterval(1))
        let olderUnpinned = try XCTUnwrap(
            try seedStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "old-" + String(repeating: "b", count: 800),
                    rtfData: Data("{\\rtf1 old}".utf8)
                ),
                config: .default,
                now: t0.addingTimeInterval(10)
            )
        )
        let twoItemSize = try Data(contentsOf: historyURL).count
        let newerUnpinned = try XCTUnwrap(
            try seedStore.record(
                snapshot: PasteboardSnapshot(
                    plainText: "new-" + String(repeating: "c", count: 800),
                    rtfData: Data("{\\rtf1 new}".utf8)
                ),
                config: .default,
                now: t0.addingTimeInterval(20)
            )
        )

        var foreverConfig = BuferConfig.default
        foreverConfig.historyLimit = .items1000
        foreverConfig.retentionPeriod = .forever

        let store = HistoryStore(directoryURL: directory, maxManifestBytes: twoItemSize + 64)
        let removedCount = try store.applyRetention(config: foreverConfig, now: t0.addingTimeInterval(30))
        XCTAssertEqual(removedCount, 1)
        XCTAssertEqual(Set(store.items.map(\.id)), Set([pinnedItem.id, newerUnpinned.id]))
        let evictedBlob = try XCTUnwrap(olderUnpinned.richText?.rtfBlobFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(evictedBlob).path))
        XCTAssertNotNil(store.readRTFData(for: pinnedItem))
        XCTAssertLessThanOrEqual(try Data(contentsOf: historyURL).count, twoItemSize + 64)

        let tinyCapStore = HistoryStore(directoryURL: directory, maxManifestBytes: 256)
        let countBefore = tinyCapStore.itemCount
        XCTAssertThrowsError(try tinyCapStore.applyRetention(config: foreverConfig, now: t0.addingTimeInterval(40))) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(tinyCapStore.itemCount, countBefore)
    }

    func testInvalidBlobsEntryFailsClosedMarksStorageDegradedAndRejectsWrites() throws {
        let symlinkParent = try makeDirectory()
        let symlinkSupport = symlinkParent.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkSupport, withIntermediateDirectories: true)
        let outsideTarget = symlinkParent.appendingPathComponent("outside-blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideTarget, withIntermediateDirectories: true)
        let sentinel = Data("untouched".utf8)
        let historyURL = symlinkSupport.appendingPathComponent("history.json")
        try sentinel.write(to: historyURL)
        try FileManager.default.createSymbolicLink(
            at: symlinkSupport.appendingPathComponent("blobs"),
            withDestinationURL: outsideTarget
        )

        let symlinkStore = HistoryStore(directoryURL: symlinkSupport)
        XCTAssertTrue(symlinkStore.isStorageDegraded)
        XCTAssertFalse(symlinkStore.didPreserveCorruptManifest)
        XCTAssertTrue(symlinkStore.items.isEmpty)
        XCTAssertThrowsError(
            try symlinkStore.record(snapshot: PasteboardSnapshot(plainText: "blocked"), config: .default, now: fixedDate())
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertThrowsError(
            try symlinkStore.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(width: 8, height: 8), imageIsPNG: true),
                config: .default,
                now: fixedDate()
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertThrowsError(try symlinkStore.flush()) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertEqual(symlinkStore.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(directoryEntryNames(at: outsideTarget), [])
        XCTAssertEqual(try Data(contentsOf: historyURL), sentinel)

        let fileSupport = try makeDirectory()
        let blobsFile = fileSupport.appendingPathComponent("blobs")
        try Data("not-a-directory".utf8).write(to: blobsFile)

        let fileStore = HistoryStore(directoryURL: fileSupport)
        XCTAssertTrue(fileStore.isStorageDegraded)
        XCTAssertFalse(fileStore.didPreserveCorruptManifest)
        XCTAssertTrue(fileStore.items.isEmpty)
        XCTAssertThrowsError(
            try fileStore.record(snapshot: PasteboardSnapshot(plainText: "blocked"), config: .default, now: fixedDate())
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertThrowsError(try fileStore.flush()) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertEqual(try Data(contentsOf: blobsFile), Data("not-a-directory".utf8))
    }

    func testUnsupportedSchemaVersionManifestIsPreservedAsCorrupt() throws {
        let futureDir = try makeDirectory()
        let item = makeItem(title: "future-item", plainText: "future-item")
        try writeManifest([item], schemaVersion: 99, into: futureDir)
        let futureHistoryURL = futureDir.appendingPathComponent("history.json")
        let futureRaw = try Data(contentsOf: futureHistoryURL)

        let futureStore = HistoryStore(directoryURL: futureDir)
        XCTAssertTrue(futureStore.didPreserveCorruptManifest)
        XCTAssertFalse(futureStore.isStorageDegraded)
        XCTAssertTrue(futureStore.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: futureHistoryURL.path))
        let backups = directoryEntryNames(at: futureDir).filter {
            $0.hasPrefix("history.corrupt-") && $0.hasSuffix(".json")
        }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: futureDir.appendingPathComponent(backups[0])), futureRaw)
        XCTAssertNotNil(try futureStore.record(snapshot: PasteboardSnapshot(plainText: "fresh"), config: .default, now: fixedDate()))

        let zeroDir = try makeDirectory()
        try writeManifest([item], schemaVersion: 0, into: zeroDir)
        let zeroStore = HistoryStore(directoryURL: zeroDir)
        XCTAssertTrue(zeroStore.didPreserveCorruptManifest)
        XCTAssertFalse(zeroStore.isStorageDegraded)
        XCTAssertTrue(zeroStore.items.isEmpty)

        let refusedDir = try makeDirectory()
        try writeManifest([item], schemaVersion: 99, into: refusedDir)
        let refusedStore = HistoryStore(directoryURL: refusedDir, preserveCorruptFile: { _, _ in false })
        XCTAssertTrue(refusedStore.isStorageDegraded)
        XCTAssertFalse(refusedStore.didPreserveCorruptManifest)
        XCTAssertTrue(refusedStore.items.isEmpty)
        XCTAssertThrowsError(try refusedStore.flush()) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
    }

    func testDuplicateItemIDsInManifestDeduplicateKeepingFirstOccurrence() throws {
        let directory = try makeDirectory()
        let duplicateID = UUID()
        let first = makeItem(id: duplicateID, title: "first", plainText: "first")
        let second = makeItem(id: duplicateID, title: "second", plainText: "second")
        let third = makeItem(title: "third", plainText: "third")
        try writeManifest([first, second, third], into: directory)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertFalse(store.isStorageDegraded)
        XCTAssertFalse(store.didPreserveCorruptManifest)
        XCTAssertEqual(store.items.map(\.id), [duplicateID, third.id])
        XCTAssertEqual(store.items.map(\.title), ["first", "third"])
    }

    func testPerBlobKindReadCapsEnforceLimitsAndInvalidWriteFilenameThrows() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let now = fixedDate()

        let oversizedFaviconName = "oversized.favicon.png"
        let validFaviconName = "valid.favicon.png"
        let oversizedPreviewName = "oversized.linkpreview.png"
        let validPreviewName = "valid.linkpreview.png"
        let oversizedThumbName = "oversized.thumb.png"
        let validThumbName = "valid.thumb.png"

        try Data(repeating: 0x41, count: 1024 * 1024).write(to: blobsDirectory.appendingPathComponent(oversizedFaviconName))
        let validFaviconData = Data(repeating: 0x42, count: BuferConstants.maxFaviconBytes)
        try validFaviconData.write(to: blobsDirectory.appendingPathComponent(validFaviconName))

        try Data(repeating: 0x43, count: 6 * 1024 * 1024).write(to: blobsDirectory.appendingPathComponent(oversizedPreviewName))
        let validPreviewData = Data(repeating: 0x44, count: BuferConstants.maxLinkPreviewImageBytes)
        try validPreviewData.write(to: blobsDirectory.appendingPathComponent(validPreviewName))

        try Data(repeating: 0x45, count: HistoryStore.maxThumbnailBlobBytes + 1).write(to: blobsDirectory.appendingPathComponent(oversizedThumbName))
        let validThumbData = Data(repeating: 0x46, count: HistoryStore.maxThumbnailBlobBytes)
        try validThumbData.write(to: blobsDirectory.appendingPathComponent(validThumbName))

        let oversizedLinkItem = ClipboardItem(
            type: .link,
            contentHash: testSHA256Hex("https://example.com/big"),
            title: "Big",
            plainText: "https://example.com/big",
            urlString: "https://example.com/big",
            linkMetadata: LinkPreviewMetadata(
                pageTitle: "Big",
                previewImageFilename: oversizedPreviewName,
                faviconFilename: oversizedFaviconName,
                fetchedAt: now
            ),
            firstCopiedAt: now,
            lastCopiedAt: now
        )
        let validLinkItem = ClipboardItem(
            type: .link,
            contentHash: testSHA256Hex("https://example.com/ok"),
            title: "OK",
            plainText: "https://example.com/ok",
            urlString: "https://example.com/ok",
            linkMetadata: LinkPreviewMetadata(
                pageTitle: "OK",
                previewImageFilename: validPreviewName,
                faviconFilename: validFaviconName,
                fetchedAt: now
            ),
            firstCopiedAt: now,
            lastCopiedAt: now
        )
        let oversizedThumbItem = ClipboardItem(
            type: .image,
            contentHash: testSHA256Hex("img-big-thumb"),
            title: "Image",
            image: ImageMetadata(
                width: 10,
                height: 10,
                byteSize: 10,
                blobFilename: validPreviewName,
                thumbnailFilename: oversizedThumbName
            ),
            firstCopiedAt: now,
            lastCopiedAt: now
        )
        let validThumbItem = ClipboardItem(
            type: .image,
            contentHash: testSHA256Hex("img-ok-thumb"),
            title: "Image",
            image: ImageMetadata(
                width: 10,
                height: 10,
                byteSize: 10,
                blobFilename: validPreviewName,
                thumbnailFilename: validThumbName
            ),
            firstCopiedAt: now,
            lastCopiedAt: now
        )

        XCTAssertNil(store.readLinkFaviconData(for: oversizedLinkItem))
        XCTAssertEqual(store.readLinkFaviconData(for: validLinkItem), validFaviconData)
        XCTAssertNil(store.readLinkPreviewImageData(for: oversizedLinkItem))
        XCTAssertEqual(store.readLinkPreviewImageData(for: validLinkItem), validPreviewData)
        XCTAssertNil(store.readThumbnailData(for: oversizedThumbItem))
        XCTAssertEqual(store.readThumbnailData(for: validThumbItem), validThumbData)
        // Image reader still allows blobs up to maxBlobBytes (6 MB > preview cap, <= maxBlobBytes).
        let imageUsingSixMB = ClipboardItem(
            type: .image,
            contentHash: testSHA256Hex("img-6mb"),
            title: "Image 6MB",
            image: ImageMetadata(
                width: 10,
                height: 10,
                byteSize: 6 * 1024 * 1024,
                blobFilename: oversizedPreviewName,
                thumbnailFilename: validThumbName
            ),
            firstCopiedAt: now,
            lastCopiedAt: now
        )
        XCTAssertEqual(store.readImageData(for: imageUsingSixMB)?.count, 6 * 1024 * 1024)

        for badName in ["", ".", "..", ".hidden.png", "../escape.png", "sub/file.png", "bad name.png"] {
            XCTAssertThrowsError(try store.writeBlob(Data([1, 2, 3]), named: badName)) { error in
                XCTAssertEqual(error as? BuferPrivateStorageError, .writeFailed(EINVAL))
            }
        }
    }

    func testCorruptAndOversizedManifestsArePreservedOnLaunch() throws {
        let corruptDirectory = try makeDirectory()
        let corruptHistoryURL = corruptDirectory.appendingPathComponent("history.json")
        let corruptData = Data("{broken".utf8)
        try corruptData.write(to: corruptHistoryURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: corruptHistoryURL.path
        )

        let corruptStore = HistoryStore(directoryURL: corruptDirectory)
        XCTAssertTrue(corruptStore.items.isEmpty)
        XCTAssertTrue(corruptStore.didPreserveCorruptManifest)
        XCTAssertFalse(corruptStore.isStorageDegraded)
        let corruptBackups = directoryEntryNames(at: corruptDirectory).filter {
            $0.hasPrefix("history.corrupt-") && $0.hasSuffix(".json")
        }
        XCTAssertEqual(corruptBackups.count, 1)
        let corruptBackupURL = corruptDirectory.appendingPathComponent(corruptBackups[0])
        XCTAssertEqual(try Data(contentsOf: corruptBackupURL), corruptData)
        XCTAssertEqual(posixPermissions(at: corruptBackupURL), 0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptHistoryURL.path))
        XCTAssertEqual(try corruptStore.flush(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: corruptHistoryURL.path))

        let oversizedDirectory = try makeDirectory()
        let oversizedHistoryURL = oversizedDirectory.appendingPathComponent("history.json")
        let oversizedData = Data(repeating: 0x7B, count: BuferConstants.maxHistoryManifestBytes + 1)
        try oversizedData.write(to: oversizedHistoryURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: oversizedHistoryURL.path
        )

        let oversizedStore = HistoryStore(directoryURL: oversizedDirectory)
        XCTAssertTrue(oversizedStore.items.isEmpty)
        let oversizedBackups = directoryEntryNames(at: oversizedDirectory).filter {
            $0.hasPrefix("history.corrupt-") && $0.hasSuffix(".json")
        }
        XCTAssertEqual(oversizedBackups.count, 1)
        let oversizedBackupURL = oversizedDirectory.appendingPathComponent(oversizedBackups[0])
        let preservedAttributes = try FileManager.default.attributesOfItem(atPath: oversizedBackupURL.path)
        XCTAssertEqual((preservedAttributes[.size] as? NSNumber)?.intValue, oversizedData.count)
        XCTAssertEqual(posixPermissions(at: oversizedBackupURL), 0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oversizedHistoryURL.path))
    }

    func testUnreadableManifestBackupRefusalDoesNotOverwriteExistingHistory() throws {
        let directory = try makeDirectory()
        let historyURL = directory.appendingPathComponent("history.json")
        let corruptData = Data("{broken".utf8)
        try corruptData.write(to: historyURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: historyURL.path
        )

        let store = HistoryStore(
            directoryURL: directory,
            preserveCorruptFile: { _, _ in false }
        )
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.isStorageDegraded)
        XCTAssertFalse(store.didPreserveCorruptManifest)
        XCTAssertThrowsError(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "new entry"),
                config: .default,
                now: fixedDate()
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertThrowsError(try store.flush()) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertEqual(try Data(contentsOf: historyURL), corruptData)
        XCTAssertEqual(posixPermissions(at: historyURL), 0o600)
        XCTAssertEqual(store.cleanupOrphanBlobs(), 0)
    }

    func testCleanupOrphanBlobsPreservesBlobsWhenCorruptOrUnreadableManifestExists() throws {
        let (initialStore, directory) = try makeStore()
        let imageItem = try XCTUnwrap(
            try initialStore.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(), imageIsPNG: true),
                config: .default,
                now: fixedDate()
            )
        )
        let blobsDirectory = directory.appendingPathComponent("blobs")
        let savedBlobs = Set(directoryEntryNames(at: blobsDirectory))
        XCTAssertEqual(savedBlobs.count, 2)
        XCTAssertNotNil(imageItem.image)

        let historyURL = directory.appendingPathComponent("history.json")
        try Data("{corrupt".utf8).write(to: historyURL)

        let recoveredStore = HistoryStore(directoryURL: directory)
        XCTAssertTrue(recoveredStore.items.isEmpty)
        XCTAssertEqual(recoveredStore.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), savedBlobs)

        let nextLaunchStore = HistoryStore(directoryURL: directory)
        XCTAssertEqual(nextLaunchStore.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), savedBlobs)

        let blockedDirectory = try makeDirectory()
        let blockedInitial = HistoryStore(directoryURL: blockedDirectory)
        _ = try blockedInitial.record(
            snapshot: PasteboardSnapshot(imageData: makeTestPNG(), imageIsPNG: true),
            config: .default,
            now: fixedDate()
        )
        let blockedBlobsDir = blockedDirectory.appendingPathComponent("blobs")
        let blockedBlobs = Set(directoryEntryNames(at: blockedBlobsDir))
        XCTAssertEqual(blockedBlobs.count, 2)
        try Data("{corrupt".utf8).write(to: blockedDirectory.appendingPathComponent("history.json"))
        let blockedStore = HistoryStore(
            directoryURL: blockedDirectory,
            preserveCorruptFile: { _, _ in false }
        )
        XCTAssertEqual(blockedStore.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(Set(directoryEntryNames(at: blockedBlobsDir)), blockedBlobs)
    }

    // MARK: - Clear generation

    func testRecordWithStaleClearGenerationIsDroppedWithoutWritingBlobs() throws {
        let (store, directory) = try makeStore()
        let item = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "keep pinned"),
                config: .default,
                now: fixedDate()
            )
        )
        _ = try store.togglePin(id: item.id, now: fixedDate())
        let generation = store.currentClearGeneration()
        XCTAssertEqual(generation, 0)
        XCTAssertEqual(try store.clearUnpinned(), 0)
        XCTAssertEqual(store.currentClearGeneration(), 1)

        let staleCapture = try store.record(
            snapshot: PasteboardSnapshot(imageData: makeTestPNG(), imageIsPNG: true),
            config: .default,
            now: fixedDate(),
            expectedClearGeneration: generation
        )
        XCTAssertNil(staleCapture)
        XCTAssertEqual(store.items.map(\.id), [item.id])
        let blobsDirectory = directory.appendingPathComponent("blobs")
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        let freshCapture = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(), imageIsPNG: true),
                config: .default,
                now: fixedDate(),
                expectedClearGeneration: store.currentClearGeneration()
            )
        )
        XCTAssertEqual(store.items.first?.id, freshCapture.id)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory).count, 2)
    }

    // MARK: - Rich text deduplication and unpinning retention

    func testDeduplicationUpgradesReplacesAndPreservesRichTextFormatting() throws {
        let (store, directory) = try makeStore()
        let t0 = fixedDate(hour: 9)
        let blobsDirectory = directory.appendingPathComponent("blobs")
        let plain = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "formatted text"),
                config: .default,
                now: t0
            )
        )
        XCTAssertNil(plain.richText)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        let rtfV1 = Data("{\\rtf1\\ansi Version one}".utf8)
        let upgraded = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "formatted text", rtfData: rtfV1),
                config: .default,
                now: t0.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(upgraded.id, plain.id)
        let rtfV1Filename = try XCTUnwrap(upgraded.richText?.rtfBlobFilename)
        XCTAssertNil(upgraded.richText?.htmlBlobFilename)
        XCTAssertEqual(store.readRTFData(for: upgraded), rtfV1)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [rtfV1Filename])

        let rtfV2 = Data("{\\rtf1\\ansi Version two}".utf8)
        let replaced = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "formatted text", rtfData: rtfV2),
                config: .default,
                now: t0.addingTimeInterval(2)
            )
        )
        XCTAssertEqual(replaced.id, plain.id)
        let rtfV2Filename = try XCTUnwrap(replaced.richText?.rtfBlobFilename)
        XCTAssertNotEqual(rtfV1Filename, rtfV2Filename)
        XCTAssertEqual(store.readRTFData(for: replaced), rtfV2)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [rtfV2Filename])
        XCTAssertEqual(
            HistoryStore(directoryURL: directory).items.first?.richText?.rtfBlobFilename,
            rtfV2Filename
        )

        let plainAgain = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "formatted text"),
                config: .default,
                now: t0.addingTimeInterval(3)
            )
        )
        XCTAssertEqual(plainAgain.id, plain.id)
        XCTAssertEqual(plainAgain.richText?.rtfBlobFilename, rtfV2Filename)
        XCTAssertEqual(store.readRTFData(for: plainAgain), rtfV2)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [rtfV2Filename])
    }

    func testUnpinningExpiredItemAppliesRetentionAndDeletesBlobs() throws {
        let directory = try makeDirectory()
        let now = fixedDate(year: 2027, month: 2, day: 1, hour: 12)
        let old = now.addingTimeInterval(-10 * 24 * 60 * 60)
        var item = makeItem(
            title: "old-pinned",
            lastCopiedAt: old,
            pinned: true,
            pinnedAt: old
        )
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
        let blob = "\(item.id.uuidString).png"
        let thumb = "\(item.id.uuidString).thumb.png"
        try Data([1, 2, 3]).write(to: blobsDirectory.appendingPathComponent(blob))
        try Data([4, 5]).write(to: blobsDirectory.appendingPathComponent(thumb))
        item.type = .image
        item.image = ImageMetadata(
            width: 1,
            height: 1,
            byteSize: 3,
            blobFilename: blob,
            thumbnailFilename: thumb
        )
        try writeManifest([item], into: directory)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.itemCount, 1)
        var config = BuferConfig.default
        config.historyLimit = .items100
        config.retentionPeriod = .sevenDays

        let unpinned = try store.togglePin(id: item.id, config: config, now: now)

        XCTAssertEqual(unpinned?.isPinned, false)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
        XCTAssertTrue(HistoryStore(directoryURL: directory).items.isEmpty)
    }

    // MARK: - Rename, edit content, and link preview metadata

    func testRenamePersistsCustomTitleAndBlankClearsIt() throws {
        let (store, directory) = try makeStore()
        let item = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "SELECT * FROM users"), config: .default, now: fixedDate())
        )
        XCTAssertEqual(item.displayTitle, "SELECT * FROM users")
        XCTAssertFalse(item.hasCustomTitle)

        let renamed = try XCTUnwrap(try store.rename(id: item.id, customTitle: "  Users query  "))
        XCTAssertEqual(renamed.customTitle, "Users query")
        XCTAssertEqual(renamed.displayTitle, "Users query")
        XCTAssertTrue(renamed.hasCustomTitle)
        XCTAssertEqual(HistoryStore(directoryURL: directory).items.first?.customTitle, "Users query")

        let cleared = try XCTUnwrap(try store.rename(id: item.id, customTitle: "   "))
        XCTAssertNil(cleared.customTitle)
        XCTAssertEqual(cleared.displayTitle, "SELECT * FROM users")
        XCTAssertFalse(cleared.hasCustomTitle)

        XCTAssertNil(try store.rename(id: UUID(), customTitle: "Ghost"))
    }

    func testUpdateContentReclassifiesRemovesOldBlobsAndPreservesPinAndCustomTitle() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate()
        let rtf = Data("{\\rtf1\\ansi Styled}".utf8)
        let original = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "Original text", rtfData: rtf),
                config: .default,
                now: now
            )
        )
        _ = try store.togglePin(id: original.id, now: now)
        _ = try store.rename(id: original.id, customTitle: "Important note")

        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory).count, 1)

        let asLink = try XCTUnwrap(try store.updateContent(id: original.id, newText: "https://example.com/docs"))
        XCTAssertEqual(asLink.type, .link)
        XCTAssertEqual(asLink.urlString, "https://example.com/docs")
        XCTAssertNil(asLink.richText)
        XCTAssertTrue(asLink.isPinned)
        XCTAssertEqual(asLink.customTitle, "Important note")
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        let asColor = try XCTUnwrap(try store.updateContent(id: original.id, newText: "#22AAFF"))
        XCTAssertEqual(asColor.type, .color)
        XCTAssertEqual(asColor.color?.hexString, "#22AAFF")
        XCTAssertNil(asColor.urlString)

        let asEmail = try XCTUnwrap(try store.updateContent(id: original.id, newText: "hello@example.com"))
        XCTAssertEqual(asEmail.type, .email)
        XCTAssertEqual(asEmail.urlString, "mailto:hello@example.com")

        XCTAssertNil(try store.updateContent(id: original.id, newText: "   "))
        let image = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(imageData: makeTestPNG(width: 16, height: 16), imageIsPNG: true), config: .default, now: now.addingTimeInterval(1))
        )
        XCTAssertNil(try store.updateContent(id: image.id, newText: "Cannot replace image"))
    }

    func testUpdateLinkMetadataPersistsBlobsSurvivesOrphanCleanupAndDeletesWithItem() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate()
        let link = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "https://example.com/post",
                    urlString: "https://example.com/post"
                ),
                config: .default,
                now: now
            )
        )
        let previewPNG = makeTestPNG(width: 40, height: 24)
        let faviconPNG = makeTestPNG(width: 16, height: 16)
        let updated = try XCTUnwrap(
            try store.updateLinkMetadata(
                id: link.id,
                pageTitle: "  Example Post  ",
                previewImageData: previewPNG,
                faviconData: faviconPNG,
                fetchedAt: now
            )
        )
        XCTAssertEqual(updated.linkMetadata?.pageTitle, "Example Post")
        let previewName = try XCTUnwrap(updated.linkMetadata?.previewImageFilename)
        let faviconName = try XCTUnwrap(updated.linkMetadata?.faviconFilename)
        XCTAssertEqual(store.readLinkPreviewImageData(for: updated), previewPNG)
        XCTAssertEqual(store.readLinkFaviconData(for: updated), faviconPNG)

        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), Set([previewName, faviconName]))
        XCTAssertEqual(store.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), Set([previewName, faviconName]))

        let reloaded = HistoryStore(directoryURL: directory)
        let reloadedLink = try XCTUnwrap(reloaded.items.first)
        XCTAssertEqual(reloadedLink.linkMetadata?.pageTitle, "Example Post")
        XCTAssertEqual(reloaded.readLinkPreviewImageData(for: reloadedLink), previewPNG)
        XCTAssertEqual(reloaded.readLinkFaviconData(for: reloadedLink), faviconPNG)

        _ = try store.delete(id: link.id)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
    }

    func testDeleteRecentUnpinnedRemovesMatchingWindowAndPreservesOlderAndPinned() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate(hour: 15, minute: 0)
        let old = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "old"), config: .default, now: now.addingTimeInterval(-3600))
        )
        let recentPinned = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "recent-pinned"), config: .default, now: now.addingTimeInterval(-120))
        )
        _ = try store.togglePin(id: recentPinned.id, now: now.addingTimeInterval(-100))
        let recentImage = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(imageData: makeTestPNG(width: 16, height: 16), imageIsPNG: true), config: .default, now: now.addingTimeInterval(-60))
        )
        XCTAssertNotNil(recentImage.image)

        let cutoff = now.addingTimeInterval(-5 * 60)
        XCTAssertEqual(store.countRecentUnpinned(since: cutoff), 1)
        let removed = try store.deleteRecentUnpinned(since: cutoff)
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(Set(store.items.map(\.id)), Set([old.id, recentPinned.id]))
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])
        XCTAssertEqual(Set(HistoryStore(directoryURL: directory).items.map(\.id)), Set([old.id, recentPinned.id]))
    }

    func testSymlinkedSupportDirectoryFailsClosedWithoutMovingTargetFiles() throws {
        let parent = try makeDirectory()
        let realTarget = parent.appendingPathComponent("real-target", isDirectory: true)
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        let targetHistory = realTarget.appendingPathComponent("history.json")
        let sentinel = Data("untouched target".utf8)
        try sentinel.write(to: targetHistory)

        let symlinkDir = parent.appendingPathComponent("symlink-support", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realTarget)

        let store = HistoryStore(directoryURL: symlinkDir)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.isStorageDegraded)
        XCTAssertFalse(store.didPreserveCorruptManifest)
        XCTAssertThrowsError(
            try store.record(snapshot: PasteboardSnapshot(plainText: "blocked"), config: .default, now: fixedDate())
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertEqual(try Data(contentsOf: targetHistory), sentinel)
        XCTAssertEqual(directoryEntryNames(at: realTarget), ["history.json"])
    }

    func testUpdateLinkMetadataRejectsStaleExpectedURLString() throws {
        let (store, _) = try makeStore()
        let now = fixedDate()
        let link = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "https://example.com/old", urlString: "https://example.com/old"),
                config: .default,
                now: now
            )
        )
        _ = try store.updateContent(id: link.id, newText: "https://example.com/new")

        let staleResult = try store.updateLinkMetadata(
            id: link.id,
            expectedURLString: "https://example.com/old",
            pageTitle: "Old Title",
            previewImageData: nil,
            faviconData: nil,
            fetchedAt: now
        )
        XCTAssertNil(staleResult)
        XCTAssertNil(store.items.first?.linkMetadata)

        let freshResult = try XCTUnwrap(
            try store.updateLinkMetadata(
                id: link.id,
                expectedURLString: "https://example.com/new",
                pageTitle: "New Title",
                previewImageData: nil,
                faviconData: nil,
                fetchedAt: now
            )
        )
        XCTAssertEqual(freshResult.linkMetadata?.pageTitle, "New Title")
    }

    func testSymlinkedBlobsAndSupportDirectoriesPreventOrphanCleanupAndFailClosed() throws {
        let parent = try makeDirectory()

        let supportWithSymlinkBlobs = parent.appendingPathComponent("support-symlink-blobs", isDirectory: true)
        let blobsStore = HistoryStore(directoryURL: supportWithSymlinkBlobs)
        let blobsURL = supportWithSymlinkBlobs.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.removeItem(at: blobsURL)

        let outsideTarget = parent.appendingPathComponent("outside-blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideTarget, withIntermediateDirectories: true)
        let outsideFile = outsideTarget.appendingPathComponent("victim.png")
        let outsideSentinel = Data("do-not-delete".utf8)
        try outsideSentinel.write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: blobsURL, withDestinationURL: outsideTarget)

        XCTAssertNil(BuferPrivateStorage.listDirectoryEntriesWithoutFollowingSymlinks(at: blobsURL))
        XCTAssertEqual(blobsStore.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(try Data(contentsOf: outsideFile), outsideSentinel)
        XCTAssertEqual(directoryEntryNames(at: outsideTarget), ["victim.png"])

        // Support directory replaced by a symlink after init must make hasPreservedCorruptManifestLocked()
        // fail closed so cleanupOrphanBlobs() returns 0 even when target blobs/ is a real directory.
        let supportPath = parent.appendingPathComponent("support-swapped", isDirectory: true)
        let swappedStore = HistoryStore(directoryURL: supportPath)
        let orphanName = "orphan-inside-target.png"
        let orphanSentinel = Data("keep-me".utf8)
        try orphanSentinel.write(
            to: supportPath.appendingPathComponent("blobs", isDirectory: true).appendingPathComponent(orphanName)
        )

        let relocatedSupport = parent.appendingPathComponent("relocated-support", isDirectory: true)
        try FileManager.default.moveItem(at: supportPath, to: relocatedSupport)
        try FileManager.default.createSymbolicLink(at: supportPath, withDestinationURL: relocatedSupport)

        XCTAssertNil(BuferPrivateStorage.listDirectoryEntriesWithoutFollowingSymlinks(at: supportPath))
        XCTAssertEqual(swappedStore.cleanupOrphanBlobs(), 0)
        let relocatedOrphan = relocatedSupport
            .appendingPathComponent("blobs", isDirectory: true)
            .appendingPathComponent(orphanName)
        XCTAssertEqual(try Data(contentsOf: relocatedOrphan), orphanSentinel)
    }

    // MARK: - Out-of-lock blob staging, self-healing, dedup, and prune overlap

    private func assertStoreLockIsAvailable(_ store: HistoryStore) {
        _ = store.items
        _ = store.currentClearGeneration()
    }

    func testStagedBlobsAreWrittenOutsideLockAndProtectedFromOrphanCleanup() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let staleOrphan = blobsDirectory.appendingPathComponent("stale-orphan.png")
        try Data("orphan".utf8).write(to: staleOrphan)

        let png = makeTestPNG(width: 48, height: 32)
        var hookCallCount = 0
        var orphansRemovedDuringStage = -1
        var itemCountDuringStage = -1

        store.onAfterStageBlobsForTesting = {
            hookCallCount += 1
            itemCountDuringStage = store.itemCount
            self.assertStoreLockIsAvailable(store)
            orphansRemovedDuringStage = store.cleanupOrphanBlobs()
        }

        let recorded = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: fixedDate()
            )
        )
        store.onAfterStageBlobsForTesting = nil

        XCTAssertEqual(hookCallCount, 1)
        XCTAssertEqual(itemCountDuringStage, 0)
        XCTAssertEqual(orphansRemovedDuringStage, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleOrphan.path))
        XCTAssertEqual(store.itemCount, 1)
        XCTAssertEqual(store.readImageData(for: recorded), png)
        XCTAssertNotNil(store.readThumbnailData(for: recorded))
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([recorded.image!.blobFilename, recorded.image!.thumbnailFilename])
        )

        let link = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "https://example.com/staged",
                    urlString: "https://example.com/staged"
                ),
                config: .default,
                now: fixedDate().addingTimeInterval(10)
            )
        )
        let secondOrphan = blobsDirectory.appendingPathComponent("stale-orphan-2.png")
        try Data("orphan2".utf8).write(to: secondOrphan)

        var linkHookCalls = 0
        var linkOrphansRemoved = -1
        store.onAfterStageBlobsForTesting = {
            linkHookCalls += 1
            linkOrphansRemoved = store.cleanupOrphanBlobs()
            // Delete the link before commit to exercise staged blob rollback cleanup.
            _ = try? store.delete(id: link.id)
        }

        let updatedLink = try store.updateLinkMetadata(
            id: link.id,
            expectedURLString: "https://example.com/staged",
            pageTitle: "Deleted Mid-Stage",
            previewImageData: makeTestPNG(width: 24, height: 24),
            faviconData: makeTestPNG(width: 16, height: 16),
            fetchedAt: fixedDate().addingTimeInterval(11)
        )
        store.onAfterStageBlobsForTesting = nil

        XCTAssertNil(updatedLink)
        XCTAssertEqual(linkHookCalls, 1)
        XCTAssertEqual(linkOrphansRemoved, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondOrphan.path))
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([recorded.image!.blobFilename, recorded.image!.thumbnailFilename])
        )
    }

    func testTransientLinkAssetFailuresKeepCachedAssetsAndStopAfterBoundedRetries() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let link = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "https://example.com/partial",
                    urlString: "https://example.com/partial"
                ),
                config: .default,
                now: fixedDate()
            )
        )
        func update(preview: Data?, favicon: Data?, transient: Bool) throws -> LinkPreviewMetadata {
            let item = try store.updateLinkMetadata(
                id: link.id,
                pageTitle: "Page",
                previewImageData: preview,
                faviconData: favicon,
                hasTransientAssetFailure: transient,
                fetchedAt: fixedDate()
            )
            return try XCTUnwrap(item?.linkMetadata)
        }

        let complete = try update(
            preview: makeTestPNG(width: 40, height: 24),
            favicon: makeTestPNG(width: 16, height: 16),
            transient: false
        )
        XCTAssertNil(complete.partialRetryCount)
        XCTAssertFalse(complete.needsRefresh)

        for attempt in 1...LinkPreviewMetadata.maxPartialRetries + 1 {
            let partial = try update(preview: nil, favicon: nil, transient: true)
            XCTAssertEqual(partial.previewImageFilename, complete.previewImageFilename)
            XCTAssertEqual(partial.faviconFilename, complete.faviconFilename)
            XCTAssertEqual(partial.metadataVersion, LinkPreviewMetadata.currentVersion)
            XCTAssertEqual(partial.partialRetryCount, min(attempt, LinkPreviewMetadata.maxPartialRetries))
            XCTAssertEqual(partial.needsRefresh, attempt < LinkPreviewMetadata.maxPartialRetries)
        }
        XCTAssertEqual(store.cleanupOrphanBlobs(), 0)
        let reloaded = try XCTUnwrap(HistoryStore(directoryURL: directory).items.first?.linkMetadata)
        XCTAssertEqual(reloaded.partialRetryCount, LinkPreviewMetadata.maxPartialRetries)

        // A new preview replaces the old blob while the failed favicon is still kept.
        let mixed = try update(preview: makeTestPNG(width: 50, height: 24), favicon: nil, transient: true)
        XCTAssertNotEqual(mixed.previewImageFilename, complete.previewImageFilename)
        XCTAssertEqual(mixed.faviconFilename, complete.faviconFilename)
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([mixed.previewImageFilename, mixed.faviconFilename].compactMap { $0 })
        )

        // A cached name whose blob is gone is not worth keeping.
        let faviconName = try XCTUnwrap(mixed.faviconFilename)
        try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(faviconName))
        XCTAssertNil(try update(preview: nil, favicon: nil, transient: true).faviconFilename)

        // A complete answer without assets clears both the retry state and the stale assets.
        let settled = try update(preview: nil, favicon: nil, transient: false)
        XCTAssertNil(settled.partialRetryCount)
        XCTAssertFalse(settled.needsRefresh)
        XCTAssertNil(settled.previewImageFilename)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        // During an active partial retry, completing the missing asset without re-sending
        // the already-saved asset or title preserves the existing cached asset and title.
        let savedPreview = try update(preview: makeTestPNG(width: 36, height: 20), favicon: nil, transient: true)
        XCTAssertEqual(savedPreview.partialRetryCount, 1)
        XCTAssertTrue(savedPreview.isAwaitingPartialRetry)
        let savedPreviewFilename = try XCTUnwrap(savedPreview.previewImageFilename)

        let completedPartial = try XCTUnwrap(
            try store.updateLinkMetadata(
                id: link.id,
                pageTitle: nil,
                previewImageData: nil,
                faviconData: makeTestPNG(width: 16, height: 16),
                hasTransientAssetFailure: false,
                fetchedAt: fixedDate().addingTimeInterval(60)
            )?.linkMetadata
        )
        XCTAssertNil(completedPartial.partialRetryCount)
        XCTAssertFalse(completedPartial.needsRefresh)
        XCTAssertEqual(completedPartial.pageTitle, "Page")
        XCTAssertEqual(completedPartial.previewImageFilename, savedPreviewFilename)
        XCTAssertNotNil(completedPartial.faviconFilename)
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([savedPreviewFilename, completedPartial.faviconFilename].compactMap { $0 })
        )
    }

    func testLinkPreviewMetadataDecodesWithoutPartialRetryCount() throws {
        let json = Data(#"{"pageTitle":"Old","fetchedAt":0,"metadataVersion":2}"#.utf8)
        let decoded = try JSONDecoder().decode(LinkPreviewMetadata.self, from: json)
        XCTAssertNil(decoded.partialRetryCount)
        XCTAssertFalse(decoded.needsRefresh)
    }

    func testConcurrentRecordItemsOrphanCleanupAndClearUnpinnedLeaveZeroLeakedBlobs() throws {
        let (store, directory) = try makeStore()
        let base = fixedDate()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)

        let pinnedPNG = makeTestImageData(width: 20, height: 20, type: "public.png" as CFString, red: 0.1, green: 0.2, blue: 0.9)
        let pinnedItem = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: pinnedPNG, imageIsPNG: true),
                config: .default,
                now: base
            )
        )
        _ = try store.togglePin(id: pinnedItem.id, now: base.addingTimeInterval(1))

        let pngVariants: [Data] = (0..<6).map { idx in
            makeTestImageData(
                width: 16 + idx * 2,
                height: 16,
                type: "public.png" as CFString,
                red: CGFloat(idx + 1) / 8.0,
                green: 0.3,
                blue: 0.4
            )
        }

        DispatchQueue.concurrentPerform(iterations: 48) { index in
            let timestamp = base.addingTimeInterval(Double(index + 10))
            switch index % 6 {
            case 0, 1:
                let png = pngVariants[index % pngVariants.count]
                _ = try? store.record(
                    snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                    config: .default,
                    now: timestamp
                )
            case 2:
                let rtf = Data("{\\rtf1\\ansi concurrent-\(index % 4)}".utf8)
                let html = Data("<p>concurrent-\(index % 4)</p>".utf8)
                _ = try? store.record(
                    snapshot: PasteboardSnapshot(
                        plainText: "rich-\(index % 4)",
                        rtfData: rtf,
                        htmlData: html
                    ),
                    config: .default,
                    now: timestamp
                )
            case 3:
                _ = store.items
                _ = store.itemCount
                _ = store.currentClearGeneration()
            case 4:
                _ = store.cleanupOrphanBlobs()
            default:
                if index % 12 == 5 {
                    _ = try? store.clearUnpinned()
                } else {
                    _ = store.cleanupOrphanBlobs()
                    _ = store.items
                }
            }
        }

        let finalItems = store.items
        XCTAssertTrue(finalItems.contains(where: { $0.id == pinnedItem.id }))
        XCTAssertEqual(store.readImageData(for: pinnedItem), pinnedPNG)

        var expectedBlobs: Set<String> = []
        for item in finalItems {
            if let image = item.image {
                expectedBlobs.insert(image.blobFilename)
                expectedBlobs.insert(image.thumbnailFilename)
                XCTAssertNotNil(store.readImageData(for: item))
                XCTAssertNotNil(store.readThumbnailData(for: item))
            }
            if let richText = item.richText {
                if let rtf = richText.rtfBlobFilename {
                    expectedBlobs.insert(rtf)
                    XCTAssertNotNil(store.readRTFData(for: item))
                }
                if let html = richText.htmlBlobFilename {
                    expectedBlobs.insert(html)
                    XCTAssertNotNil(store.readHTMLData(for: item))
                }
            }
            if let linkMetadata = item.linkMetadata {
                if let preview = linkMetadata.previewImageFilename {
                    expectedBlobs.insert(preview)
                    XCTAssertNotNil(store.readLinkPreviewImageData(for: item))
                }
                if let favicon = linkMetadata.faviconFilename {
                    expectedBlobs.insert(favicon)
                    XCTAssertNotNil(store.readLinkFaviconData(for: item))
                }
            }
        }

        let diskBlobs = Set(directoryEntryNames(at: blobsDirectory))
        XCTAssertEqual(diskBlobs, expectedBlobs)
        XCTAssertEqual(store.cleanupOrphanBlobs(), 0)
        XCTAssertEqual(HistoryStore(directoryURL: directory).items, finalItems)
    }

    func testImageDeduplicationSelfHealsMissingMainAndThumbnailBlobs() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let png = makeTestPNG(width: 64, height: 48)
        let t0 = fixedDate(hour: 10)

        let original = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: t0
            )
        )
        let originalImage = try XCTUnwrap(original.image)
        XCTAssertEqual(store.readImageData(for: original), png)
        XCTAssertNotNil(store.readThumbnailData(for: original))

        var healthyStageCalls = 0
        store.onAfterStageBlobsForTesting = { healthyStageCalls += 1 }
        let healthyRecopy = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: t0.addingTimeInterval(5)
            )
        )
        store.onAfterStageBlobsForTesting = nil
        XCTAssertEqual(healthyStageCalls, 0)
        XCTAssertEqual(healthyRecopy.id, original.id)
        XCTAssertEqual(healthyRecopy.timesCopied, 2)
        XCTAssertEqual(healthyRecopy.image, originalImage)

        try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(originalImage.blobFilename))
        XCTAssertNil(store.readImageData(for: healthyRecopy))

        let healedMain = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: t0.addingTimeInterval(10)
            )
        )
        let healedMainMeta = try XCTUnwrap(healedMain.image)
        XCTAssertEqual(healedMain.id, original.id)
        XCTAssertEqual(healedMain.timesCopied, 3)
        XCTAssertEqual(healedMainMeta.thumbnailFilename, originalImage.thumbnailFilename)
        XCTAssertEqual(store.readImageData(for: healedMain), png)
        XCTAssertNotNil(store.readThumbnailData(for: healedMain))
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([healedMainMeta.blobFilename, healedMainMeta.thumbnailFilename])
        )

        try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(healedMainMeta.thumbnailFilename))
        XCTAssertNil(store.readThumbnailData(for: healedMain))

        let healedThumb = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: t0.addingTimeInterval(20)
            )
        )
        let healedThumbMeta = try XCTUnwrap(healedThumb.image)
        XCTAssertEqual(healedThumb.id, original.id)
        XCTAssertEqual(healedThumb.timesCopied, 4)
        XCTAssertEqual(healedThumbMeta.blobFilename, healedMainMeta.blobFilename)
        XCTAssertEqual(store.readImageData(for: healedThumb), png)
        XCTAssertNotNil(store.readThumbnailData(for: healedThumb))
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([healedThumbMeta.blobFilename, healedThumbMeta.thumbnailFilename])
        )

        try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(healedThumbMeta.blobFilename))
        try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(healedThumbMeta.thumbnailFilename))
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        let healedBoth = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: png, imageIsPNG: true),
                config: .default,
                now: t0.addingTimeInterval(30)
            )
        )
        let healedBothMeta = try XCTUnwrap(healedBoth.image)
        XCTAssertEqual(healedBoth.id, original.id)
        XCTAssertEqual(healedBoth.timesCopied, 5)
        XCTAssertEqual(store.readImageData(for: healedBoth), png)
        XCTAssertNotNil(store.readThumbnailData(for: healedBoth))
        XCTAssertEqual(
            Set(directoryEntryNames(at: blobsDirectory)),
            Set([healedBothMeta.blobFilename, healedBothMeta.thumbnailFilename])
        )

        let reloaded = HistoryStore(directoryURL: directory)
        let reloadedItem = try XCTUnwrap(reloaded.items.first)
        XCTAssertEqual(reloadedItem.image, healedBothMeta)
        XCTAssertEqual(reloaded.readImageData(for: reloadedItem), png)
        XCTAssertNotNil(reloaded.readThumbnailData(for: reloadedItem))
    }

    func testIdenticalRTFAndHTMLDeduplicationPreservesFilenamesWithoutDiskChurn() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let t0 = fixedDate(hour: 11)
        let rtf = Data("{\\rtf1\\ansi Identical Styled}".utf8)
        let html = Data("<p><strong>Identical</strong> Styled</p>".utf8)

        let first = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "Identical Styled", rtfData: rtf, htmlData: html),
                config: .default,
                now: t0
            )
        )
        let initialRTFName = try XCTUnwrap(first.richText?.rtfBlobFilename)
        let initialHTMLName = try XCTUnwrap(first.richText?.htmlBlobFilename)
        let rtfInodeBefore = (try FileManager.default.attributesOfItem(
            atPath: blobsDirectory.appendingPathComponent(initialRTFName).path
        )[.systemFileNumber] as? NSNumber)?.uint64Value
        let htmlInodeBefore = (try FileManager.default.attributesOfItem(
            atPath: blobsDirectory.appendingPathComponent(initialHTMLName).path
        )[.systemFileNumber] as? NSNumber)?.uint64Value

        var stageCalls = 0
        store.onAfterStageBlobsForTesting = { stageCalls += 1 }
        let recopied = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "Identical Styled", rtfData: rtf, htmlData: html),
                config: .default,
                now: t0.addingTimeInterval(10)
            )
        )
        store.onAfterStageBlobsForTesting = nil

        XCTAssertEqual(stageCalls, 0)
        XCTAssertEqual(recopied.id, first.id)
        XCTAssertEqual(recopied.timesCopied, 2)
        XCTAssertEqual(recopied.richText?.rtfBlobFilename, initialRTFName)
        XCTAssertEqual(recopied.richText?.htmlBlobFilename, initialHTMLName)
        let rtfInodeAfter = (try FileManager.default.attributesOfItem(
            atPath: blobsDirectory.appendingPathComponent(initialRTFName).path
        )[.systemFileNumber] as? NSNumber)?.uint64Value
        let htmlInodeAfter = (try FileManager.default.attributesOfItem(
            atPath: blobsDirectory.appendingPathComponent(initialHTMLName).path
        )[.systemFileNumber] as? NSNumber)?.uint64Value
        XCTAssertEqual(rtfInodeAfter, rtfInodeBefore)
        XCTAssertEqual(htmlInodeAfter, htmlInodeBefore)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), Set([initialRTFName, initialHTMLName]))

        let rtfUpdated = Data("{\\rtf1\\ansi Updated Styled}".utf8)
        let partialUpdate = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "Identical Styled", rtfData: rtfUpdated, htmlData: html),
                config: .default,
                now: t0.addingTimeInterval(20)
            )
        )
        let updatedRTFName = try XCTUnwrap(partialUpdate.richText?.rtfBlobFilename)
        XCTAssertNotEqual(updatedRTFName, initialRTFName)
        XCTAssertEqual(partialUpdate.richText?.htmlBlobFilename, initialHTMLName)
        let htmlInodeAfterPartial = (try FileManager.default.attributesOfItem(
            atPath: blobsDirectory.appendingPathComponent(initialHTMLName).path
        )[.systemFileNumber] as? NSNumber)?.uint64Value
        XCTAssertEqual(htmlInodeAfterPartial, htmlInodeBefore)
        XCTAssertEqual(store.readRTFData(for: partialUpdate), rtfUpdated)
        XCTAssertEqual(store.readHTMLData(for: partialUpdate), html)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), Set([updatedRTFName, initialHTMLName]))

        try FileManager.default.removeItem(at: blobsDirectory.appendingPathComponent(updatedRTFName))
        XCTAssertNil(store.readRTFData(for: partialUpdate))

        let healedRTF = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "Identical Styled", rtfData: rtfUpdated, htmlData: html),
                config: .default,
                now: t0.addingTimeInterval(30)
            )
        )
        let healedRTFName = try XCTUnwrap(healedRTF.richText?.rtfBlobFilename)
        XCTAssertEqual(healedRTF.richText?.htmlBlobFilename, initialHTMLName)
        XCTAssertEqual(store.readRTFData(for: healedRTF), rtfUpdated)
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), Set([healedRTFName, initialHTMLName]))
    }

    func testRetentionAgeExpiredAndCountPrunedOverlapRetainsExpectedItems() throws {
        let now = fixedDate(year: 2027, month: 3, day: 1, hour: 12)
        var config = BuferConfig.default
        config.historyLimit = .items100
        config.retentionPeriod = .sevenDays

        // Case A: Total unpinned exceeds limit (110 > 100), but after filtering 15 age-expired items
        // only 95 remain (<= 100), so all 95 fresh items + pinned items are kept without over-pruning.
        do {
            let directory = try makeDirectory()
            var items: [ClipboardItem] = []
            let pinnedOld1 = makeItem(title: "pinned-1", lastCopiedAt: now.addingTimeInterval(-30 * 86_400), pinned: true, pinnedAt: now)
            let pinnedOld2 = makeItem(title: "pinned-2", lastCopiedAt: now.addingTimeInterval(-60 * 86_400), pinned: true, pinnedAt: now)
            items.append(contentsOf: [pinnedOld1, pinnedOld2])

            var expectedFreshIDs: Set<UUID> = []
            for idx in 0..<95 {
                let item = makeItem(
                    title: "fresh-\(idx)",
                    lastCopiedAt: now.addingTimeInterval(-Double(idx + 1) * 3600)
                )
                items.append(item)
                expectedFreshIDs.insert(item.id)
            }
            for idx in 0..<15 {
                items.append(
                    makeItem(
                        title: "expired-\(idx)",
                        lastCopiedAt: now.addingTimeInterval(-(7 * 86_400 + Double(idx + 1) * 60))
                    )
                )
            }
            try writeManifest(items, into: directory)

            let store = HistoryStore(directoryURL: directory)
            XCTAssertEqual(try store.applyRetention(config: config, now: now), 15)
            let expectedIDs = expectedFreshIDs.union([pinnedOld1.id, pinnedOld2.id])
            XCTAssertEqual(Set(store.items.map(\.id)), expectedIDs)
        }

        // Case B: Both age-expired (10 items) and surviving unpinned count excess (105 > 100, with tied
        // timestamps at the cutoff boundary to exercise UUID tie-breaking).
        do {
            let directory = try makeDirectory()
            let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
            try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)

            var items: [ClipboardItem] = []
            let pinnedOld = makeItem(title: "pinned-old", lastCopiedAt: now.addingTimeInterval(-45 * 86_400), pinned: true, pinnedAt: now)
            items.append(pinnedOld)

            var freshItems: [ClipboardItem] = []
            for idx in 0..<95 {
                let item = makeItem(
                    title: "newer-\(idx)",
                    lastCopiedAt: now.addingTimeInterval(-Double(idx + 1) * 60)
                )
                freshItems.append(item)
            }

            // 10 fresh items with identical timestamps so UUID ascending order decides the 5 kept vs 5 evicted.
            let tiedTimestamp = now.addingTimeInterval(-3 * 86_400)
            var tiedItems: [ClipboardItem] = []
            for idx in 0..<10 {
                var item = makeItem(title: "tied-\(idx)", lastCopiedAt: tiedTimestamp)
                let blobName = "\(item.id.uuidString).png"
                let thumbName = "\(item.id.uuidString).thumb.png"
                try Data([UInt8(idx + 1)]).write(to: blobsDirectory.appendingPathComponent(blobName))
                try Data([UInt8(idx + 20)]).write(to: blobsDirectory.appendingPathComponent(thumbName))
                item.type = .image
                item.image = ImageMetadata(
                    width: 1,
                    height: 1,
                    byteSize: 1,
                    blobFilename: blobName,
                    thumbnailFilename: thumbName
                )
                tiedItems.append(item)
            }
            freshItems.append(contentsOf: tiedItems)

            var expiredItems: [ClipboardItem] = []
            for idx in 0..<10 {
                expiredItems.append(
                    makeItem(
                        title: "expired-\(idx)",
                        lastCopiedAt: now.addingTimeInterval(-(8 * 86_400 + Double(idx) * 60))
                    )
                )
            }

            items.append(contentsOf: expiredItems)
            items.append(contentsOf: freshItems)
            try writeManifest(items, into: directory)

            let expectedKeptTied = tiedItems.sorted { $0.id.uuidString < $1.id.uuidString }.prefix(5)
            let expectedKeptFreshIDs = Set(freshItems.prefix(95).map(\.id)).union(expectedKeptTied.map(\.id))
            let expectedRetainedIDs = expectedKeptFreshIDs.union([pinnedOld.id])
            let expectedKeptBlobs = Set(expectedKeptTied.flatMap { [$0.image!.blobFilename, $0.image!.thumbnailFilename] })

            let store = HistoryStore(directoryURL: directory)
            XCTAssertEqual(try store.applyRetention(config: config, now: now), 15)
            XCTAssertEqual(Set(store.items.map(\.id)), expectedRetainedIDs)
            XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), expectedKeptBlobs)
        }
    }

    // MARK: - Scale and edge-case regression tests

    func testScale1000ItemStorePersistReloadAndPruneLimit() throws {
        let directory = try makeDirectory()
        let now = fixedDate(year: 2026, month: 12, day: 19, hour: 12)
        let base = now.addingTimeInterval(-10_000)

        var seeded: [ClipboardItem] = []
        seeded.reserveCapacity(1_035)
        var pinnedIDs: Set<UUID> = []
        for index in 0..<10 {
            let item = makeItem(
                title: "pinned-\(index)",
                plainText: "pinned-\(index)",
                lastCopiedAt: base.addingTimeInterval(-Double(100 - index)),
                pinned: true,
                pinnedAt: base.addingTimeInterval(Double(index))
            )
            pinnedIDs.insert(item.id)
            seeded.append(item)
        }
        for index in 0..<1_025 {
            seeded.append(
                makeItem(
                    title: "scale-\(index)",
                    plainText: "scale-\(index)",
                    lastCopiedAt: base.addingTimeInterval(Double(index))
                )
            )
        }
        try writeManifest(seeded, into: directory)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.itemCount, 1_035)

        let limit1000Config = BuferConfig(
            historyLimit: .items1000,
            retentionPeriod: .forever
        )
        let pruned = try store.applyRetention(config: limit1000Config, now: now)
        XCTAssertEqual(pruned, 25)
        XCTAssertEqual(store.itemCount, 1_010)
        XCTAssertEqual(store.items.filter { !$0.isPinned }.count, 1_000)
        XCTAssertEqual(Set(store.items.filter(\.isPinned).map(\.id)), pinnedIDs)
        XCTAssertNil(store.items.first(where: { $0.plainText == "scale-0" }))
        XCTAssertNil(store.items.first(where: { $0.plainText == "scale-24" }))
        XCTAssertNotNil(store.items.first(where: { $0.plainText == "scale-25" }))
        XCTAssertNotNil(store.items.first(where: { $0.plainText == "scale-1024" }))

        let newest = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "scale-1025"),
                config: limit1000Config,
                now: now
            )
        )
        XCTAssertEqual(store.items.first?.id, newest.id)
        XCTAssertEqual(store.itemCount, 1_010)
        XCTAssertEqual(store.items.filter { !$0.isPinned }.count, 1_000)
        XCTAssertNil(store.items.first(where: { $0.plainText == "scale-25" }))
        XCTAssertNotNil(store.items.first(where: { $0.plainText == "scale-26" }))

        let reloaded = HistoryStore(directoryURL: directory)
        XCTAssertEqual(reloaded.itemCount, 1_010)
        XCTAssertEqual(reloaded.items.first?.id, newest.id)
        XCTAssertEqual(Set(reloaded.items.filter(\.isPinned).map(\.id)), pinnedIDs)
    }

    func testDeleteRecentUnpinnedBoundaryConditionsAndEmptyClearGenerationBump() throws {
        let (store, directory) = try makeStore()
        let cutoff = fixedDate(hour: 15, minute: 0, second: 0)

        let justBefore = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "just-before"),
                config: .default,
                now: cutoff.addingTimeInterval(-1)
            )
        )
        let exactAtCutoff = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "exact-at-cutoff"),
                config: .default,
                now: cutoff
            )
        )
        let pinnedAtCutoff = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "pinned-at-cutoff"),
                config: .default,
                now: cutoff
            )
        )
        _ = try store.togglePin(id: pinnedAtCutoff.id, now: cutoff)
        let justAfter = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "just-after"),
                config: .default,
                now: cutoff.addingTimeInterval(1)
            )
        )
        _ = (exactAtCutoff, justAfter)

        XCTAssertEqual(store.countRecentUnpinned(since: cutoff), 2)
        let genBefore = store.currentClearGeneration()
        let removed = try store.deleteRecentUnpinned(since: cutoff)
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(store.currentClearGeneration(), genBefore + 1)
        XCTAssertEqual(Set(store.items.map(\.id)), Set([justBefore.id, pinnedAtCutoff.id]))

        // Calling deleteRecentUnpinned with zero matches still advances clearGeneration so stale captures drop
        let genBeforeEmpty = store.currentClearGeneration()
        XCTAssertEqual(store.countRecentUnpinned(since: cutoff), 0)
        XCTAssertEqual(try store.deleteRecentUnpinned(since: cutoff), 0)
        XCTAssertEqual(store.currentClearGeneration(), genBeforeEmpty + 1)
        let staleAfterEmptyDelete = try store.record(
            snapshot: PasteboardSnapshot(plainText: "stale-in-flight"),
            config: .default,
            now: cutoff.addingTimeInterval(5),
            expectedClearGeneration: genBeforeEmpty
        )
        XCTAssertNil(staleAfterEmptyDelete)
        XCTAssertEqual(Set(HistoryStore(directoryURL: directory).items.map(\.id)), Set([justBefore.id, pinnedAtCutoff.id]))
    }

    func testFailedClearAndDeleteRecentRollBackClearGeneration() throws {
        let directory = try makeDirectory()
        let store = HistoryStore(directoryURL: directory)
        let now = fixedDate()
        let pinned = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "pinned"), config: .default, now: now)
        )
        _ = try store.togglePin(id: pinned.id, now: now)
        _ = try store.record(
            snapshot: PasteboardSnapshot(plainText: "unpinned-1"),
            config: .default,
            now: now.addingTimeInterval(1)
        )
        _ = try store.record(
            snapshot: PasteboardSnapshot(plainText: "unpinned-2"),
            config: .default,
            now: now.addingTimeInterval(2)
        )
        let historyURL = directory.appendingPathComponent("history.json")
        let generation = store.currentClearGeneration()

        try FileManager.default.removeItem(at: historyURL)
        try FileManager.default.createDirectory(at: historyURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.clearUnpinned())
        XCTAssertEqual(store.currentClearGeneration(), generation)

        try? FileManager.default.removeItem(at: historyURL)
        XCTAssertNotNil(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "after-clear"),
                config: .default,
                now: now.addingTimeInterval(3),
                expectedClearGeneration: generation
            )
        )

        let generationBeforeDelete = store.currentClearGeneration()
        try? FileManager.default.removeItem(at: historyURL)
        try FileManager.default.createDirectory(at: historyURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.deleteRecentUnpinned(since: now.addingTimeInterval(1.5)))
        XCTAssertEqual(store.currentClearGeneration(), generationBeforeDelete)

        try? FileManager.default.removeItem(at: historyURL)
        XCTAssertNotNil(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "after-delete"),
                config: .default,
                now: now.addingTimeInterval(4),
                expectedClearGeneration: generationBeforeDelete
            )
        )
    }

    func testLegacyArrayManifestLoadsCleanlyAndUpgradesOnFlush() throws {
        let directory = try makeDirectory()
        let now = fixedDate()
        let legacyItems = [
            makeItem(title: "legacy-first", plainText: "legacy-first", lastCopiedAt: now),
            makeItem(title: "legacy-second", plainText: "legacy-second", lastCopiedAt: now.addingTimeInterval(-60), pinned: true, pinnedAt: now)
        ]
        let rawArrayData = try JSONEncoder().encode(legacyItems)
        let historyURL = directory.appendingPathComponent("history.json")
        try rawArrayData.write(to: historyURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyURL.path)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.items, legacyItems)
        let corruptBackups = directoryEntryNames(at: directory).filter { $0.hasPrefix("history.corrupt-") }
        XCTAssertTrue(corruptBackups.isEmpty)

        XCTAssertEqual(try store.flush(), 2)
        let upgradedJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any]
        XCTAssertEqual(upgradedJSON?["schemaVersion"] as? Int, HistoryStore.currentSchemaVersion)
        XCTAssertEqual(HistoryStore(directoryURL: directory).items, legacyItems)
    }

    func testPathTraversalAndInvalidBlobFilenamesAreRejectedOnReadAndDelete() throws {
        let directory = try makeDirectory()
        let outsideSentinel = directory.appendingPathComponent("outside-secret.txt")
        let sentinelBytes = Data("must-not-be-read-or-deleted".utf8)
        try sentinelBytes.write(to: outsideSentinel)

        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(
            at: blobsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let hiddenBlob = blobsDirectory.appendingPathComponent(".hidden.png")
        try Data("hidden".utf8).write(to: hiddenBlob)
        let nestedDir = blobsDirectory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedBlob = nestedDir.appendingPathComponent("nested.png")
        try Data("nested".utf8).write(to: nestedBlob)

        var badImage = makeItem(type: .image, title: "traversal-image")
        badImage.image = ImageMetadata(
            width: 10,
            height: 10,
            byteSize: 10,
            blobFilename: "../outside-secret.txt",
            thumbnailFilename: ".hidden.png"
        )
        var badRich = makeItem(type: .text, title: "traversal-rich", plainText: "traversal-rich")
        badRich.richText = RichTextPayloadReference(
            rtfBlobFilename: "sub/nested.png",
            htmlBlobFilename: ".."
        )
        var badLink = makeItem(type: .link, title: "https://example.com", plainText: "https://example.com", urlString: "https://example.com")
        badLink.linkMetadata = LinkPreviewMetadata(
            pageTitle: "Traversal",
            previewImageFilename: ".",
            faviconFilename: ""
        )

        try writeManifest([badImage, badRich, badLink], into: directory)
        let store = HistoryStore(directoryURL: directory)

        XCTAssertNil(store.readImageData(for: badImage))
        XCTAssertNil(store.readThumbnailData(for: badImage))
        XCTAssertNil(store.readRTFData(for: badRich))
        XCTAssertNil(store.readHTMLData(for: badRich))
        XCTAssertNil(store.readLinkPreviewImageData(for: badLink))
        XCTAssertNil(store.readLinkFaviconData(for: badLink))

        _ = try store.delete(id: badImage.id)
        _ = try store.delete(id: badRich.id)
        _ = try store.delete(id: badLink.id)

        XCTAssertEqual(try Data(contentsOf: outsideSentinel), sentinelBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedBlob.path))
    }

    func testPersistFailureRollsBackInMemoryStateAndCleansUpNewlyWrittenBlobs() throws {
        XCTAssertEqual(BuferConstants.maxHistoryManifestBytes, 64 * 1024 * 1024)

        let directory = try makeDirectory()
        let now = fixedDate()
        let targetLink = makeItem(
            type: .link,
            title: "https://example.com/rollback",
            plainText: "https://example.com/rollback",
            urlString: "https://example.com/rollback",
            lastCopiedAt: now.addingTimeInterval(50),
            pinned: true,
            pinnedAt: now.addingTimeInterval(50)
        )
        let targetText = makeItem(
            type: .text,
            contentHash: testSHA256Hex("dedup-target"),
            title: "dedup-target",
            plainText: "dedup-target",
            lastCopiedAt: now.addingTimeInterval(60),
            pinned: true,
            pinnedAt: now.addingTimeInterval(60)
        )
        let seeded = [targetLink, targetText]
        try writeManifest(seeded, into: directory)

        let historyURL = directory.appendingPathComponent("history.json")
        let baselineDiskData = try Data(contentsOf: historyURL)
        let headroomTooSmallForAnyMutation = 100
        let manifestBudget = baselineDiskData.count + headroomTooSmallForAnyMutation
        XCTAssertLessThanOrEqual(baselineDiskData.count, manifestBudget)

        let store = HistoryStore(directoryURL: directory, maxManifestBytes: manifestBudget)
        XCTAssertEqual(store.itemCount, seeded.count)
        let baselineItems = store.items
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        XCTAssertThrowsError(
            try store.record(
                snapshot: PasteboardSnapshot(imageData: makeTestPNG(width: 24, height: 24), imageIsPNG: true),
                config: .default,
                now: now.addingTimeInterval(100)
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(store.items, baselineItems)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        XCTAssertThrowsError(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "dedup-target",
                    rtfData: Data("{\\rtf1\\ansi rollback}".utf8),
                    htmlData: Data("<p>rollback</p>".utf8)
                ),
                config: .default,
                now: now.addingTimeInterval(101)
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(store.items, baselineItems)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        XCTAssertThrowsError(
            try store.updateLinkMetadata(
                id: targetLink.id,
                pageTitle: String(repeating: "T", count: 240),
                previewImageData: makeTestPNG(width: 32, height: 20),
                faviconData: makeTestPNG(width: 16, height: 16),
                fetchedAt: now.addingTimeInterval(102)
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(store.items, baselineItems)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        XCTAssertThrowsError(
            try store.rename(id: targetText.id, customTitle: String(repeating: "R", count: 200))
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(store.items, baselineItems)
        XCTAssertEqual(try Data(contentsOf: historyURL), baselineDiskData)
    }

    func testMarkCopiedUpdatesTimestampIncrementsCountMovesToTopPreservesPinAndPersists() throws {
        let (store, directory) = try makeStore()
        let t0 = fixedDate(hour: 10, minute: 0, second: 0)
        let t1 = t0.addingTimeInterval(10)
        let t2 = t0.addingTimeInterval(20)
        let t3 = t0.addingTimeInterval(30)
        let t4 = t0.addingTimeInterval(40)
        let t5 = t0.addingTimeInterval(50)

        let source = ClipboardSourceApp(bundleIdentifier: "com.apple.Notes", name: "Notes")
        let first = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "first", sourceApp: source), config: .default, now: t0)
        )
        let second = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "second", sourceApp: source), config: .default, now: t1)
        )
        let third = try XCTUnwrap(
            try store.record(snapshot: PasteboardSnapshot(plainText: "third", sourceApp: source), config: .default, now: t2)
        )
        _ = try store.rename(id: first.id, customTitle: "Pinned label")
        _ = try store.togglePin(id: first.id, now: t3)

        XCTAssertEqual(store.items.map(\.id), [third.id, second.id, first.id])

        let promotedSecond = try XCTUnwrap(try store.markCopied(id: second.id, now: t4))
        XCTAssertEqual(promotedSecond.id, second.id)
        XCTAssertEqual(promotedSecond.timesCopied, 2)
        XCTAssertEqual(promotedSecond.firstCopiedAt, t1)
        XCTAssertEqual(promotedSecond.lastCopiedAt, t4)
        XCTAssertEqual(promotedSecond.sourceApp, source)
        XCTAssertFalse(promotedSecond.isPinned)
        XCTAssertNil(promotedSecond.pinnedAt)
        XCTAssertEqual(store.items.map(\.id), [second.id, third.id, first.id])

        let promotedPinned = try XCTUnwrap(try store.markCopied(id: first.id, now: t5))
        XCTAssertEqual(promotedPinned.id, first.id)
        XCTAssertEqual(promotedPinned.timesCopied, 2)
        XCTAssertEqual(promotedPinned.firstCopiedAt, t0)
        XCTAssertEqual(promotedPinned.lastCopiedAt, t5)
        XCTAssertTrue(promotedPinned.isPinned)
        XCTAssertEqual(promotedPinned.pinnedAt, t3)
        XCTAssertEqual(promotedPinned.customTitle, "Pinned label")
        XCTAssertEqual(store.items.map(\.id), [first.id, second.id, third.id])

        XCTAssertNil(try store.markCopied(id: UUID(), now: t5))

        let reloaded = HistoryStore(directoryURL: directory)
        XCTAssertEqual(reloaded.items.map(\.id), [first.id, second.id, third.id])
        XCTAssertEqual(reloaded.items.first(where: { $0.id == second.id })?.lastCopiedAt, t4)
        XCTAssertEqual(reloaded.items.first(where: { $0.id == second.id })?.timesCopied, 2)
        XCTAssertEqual(reloaded.items.first(where: { $0.id == first.id })?.pinnedAt, t3)
        XCTAssertEqual(reloaded.items.first(where: { $0.id == first.id })?.lastCopiedAt, t5)

        let brokenDirectory = try makeDirectory()
        try Data("not-a-directory".utf8).write(to: brokenDirectory.appendingPathComponent("blobs"))
        let degradedStore = HistoryStore(directoryURL: brokenDirectory)
        XCTAssertTrue(degradedStore.isStorageDegraded)
        XCTAssertThrowsError(try degradedStore.markCopied(id: first.id, now: t5)) { error in
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
    }

    func testRecopyingImageLargerThanThumbnailLimitKeepsExistingBlob() throws {
        let (store, _) = try makeStore()
        let png = makeUncompressedPNG(side: 728)
        XCTAssertGreaterThan(png.count, HistoryStore.maxThumbnailBlobBytes)
        let snapshot = PasteboardSnapshot(imageData: png, imageIsPNG: true)

        let first = try XCTUnwrap(try store.record(snapshot: snapshot, now: fixedDate()))
        let second = try XCTUnwrap(try store.record(snapshot: snapshot, now: fixedDate(minute: 1)))

        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.timesCopied, 2)
        XCTAssertEqual(second.image?.blobFilename, first.image?.blobFilename)
        XCTAssertGreaterThan(store.readImageData(for: second)?.count ?? 0, HistoryStore.maxThumbnailBlobBytes)
    }

    // MARK: - Async mutation APIs, dedup policy, and corrupt backup retention

    func testAsyncMutationsPersistAndHonorClearGeneration() async throws {
        let (store, directory) = try makeStore()
        let t0 = fixedDate(hour: 10)
        let sourceOne = ClipboardSourceApp(bundleIdentifier: "com.example.one", name: "One")

        let first = try unwrapped(
            try await store.recordAsync(
                snapshot: PasteboardSnapshot(plainText: "first entry", sourceApp: sourceOne),
                config: .default,
                now: t0
            )
        )
        let second = try unwrapped(
            try await store.recordAsync(
                snapshot: PasteboardSnapshot(plainText: "second entry"),
                config: .default,
                now: t0.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(Set(store.items.map(\.id)), Set([first.id, second.id]))

        let copied = try await store.markCopiedAsync(id: first.id, now: t0.addingTimeInterval(2))
        XCTAssertEqual(copied?.timesCopied, 2)
        XCTAssertEqual(store.items.first?.id, first.id)

        let renamed = try await store.renameAsync(id: first.id, customTitle: "Renamed")
        XCTAssertEqual(renamed?.customTitle, "Renamed")

        let toggled = try await store.togglePinAsync(id: first.id, now: t0.addingTimeInterval(3))
        XCTAssertEqual(toggled?.isPinned, true)

        let edited = try await store.updateContentAsync(id: first.id, newText: "edited entry")
        XCTAssertEqual(edited?.plainText, "edited entry")
        XCTAssertEqual(edited?.customTitle, "Renamed")
        XCTAssertEqual(edited?.isPinned, true)

        let removedRecent = try await store.deleteRecentUnpinnedAsync(since: t0.addingTimeInterval(1))
        XCTAssertEqual(removedRecent, 1)
        XCTAssertNil(store.items.first(where: { $0.id == second.id }))

        let third = try unwrapped(
            try await store.recordAsync(
                snapshot: PasteboardSnapshot(plainText: "third entry"),
                config: .default,
                now: t0.addingTimeInterval(4)
            )
        )
        let deleted = try await store.deleteAsync(id: third.id)
        XCTAssertEqual(deleted?.id, third.id)
        XCTAssertNil(store.items.first(where: { $0.id == third.id }))

        _ = try unwrapped(
            try await store.recordAsync(
                snapshot: PasteboardSnapshot(plainText: "fourth entry"),
                config: .default,
                now: t0.addingTimeInterval(5)
            )
        )
        let generationBeforeClear = store.currentClearGeneration()
        let cleared = try await store.clearUnpinnedAsync()
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(store.currentClearGeneration(), generationBeforeClear + 1)
        XCTAssertEqual(store.items.map(\.id), [first.id])

        let stale = try await store.recordAsync(
            snapshot: PasteboardSnapshot(plainText: "late arrival"),
            config: .default,
            now: t0.addingTimeInterval(6),
            expectedClearGeneration: generationBeforeClear
        )
        XCTAssertNil(stale)
        XCTAssertNil(store.items.first(where: { $0.plainText == "late arrival" }))

        _ = try unwrapped(
            try await store.recordAsync(
                snapshot: PasteboardSnapshot(plainText: "fifth entry"),
                config: .default,
                now: t0.addingTimeInterval(7)
            )
        )
        var shortRetention = BuferConfig.default
        shortRetention.retentionPeriod = .sevenDays
        let expired = try await store.applyRetentionAsync(
            config: shortRetention,
            now: t0.addingTimeInterval(8 * 24 * 60 * 60)
        )
        XCTAssertEqual(expired, 1)
        XCTAssertEqual(store.items.map(\.id), [first.id])

        let reloaded = HistoryStore(directoryURL: directory)
        let persisted = try XCTUnwrap(reloaded.items.first(where: { $0.id == first.id }))
        XCTAssertEqual(persisted.plainText, "edited entry")
        XCTAssertEqual(persisted.customTitle, "Renamed")
        XCTAssertEqual(persisted.sourceApp, sourceOne)
        XCTAssertTrue(persisted.isPinned)
        XCTAssertEqual(persisted.timesCopied, 2)
    }

    func testAsyncMutationPropagatesStorageErrorWithoutMutatingState() async throws {
        let directory = try makeDirectory()
        let blobsFile = directory.appendingPathComponent("blobs")
        try Data("not-a-directory".utf8).write(to: blobsFile)
        let store = HistoryStore(directoryURL: directory)
        XCTAssertTrue(store.isStorageDegraded)

        do {
            _ = try await store.recordAsync(
                snapshot: PasteboardSnapshot(plainText: "blocked"),
                config: .default,
                now: fixedDate()
            )
            XCTFail("Expected async record to throw")
        } catch {
            XCTAssertEqual(error as? HistoryStoreError, .unreadableHistoryPreserved)
        }
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: blobsFile), Data("not-a-directory".utf8))
    }

    func testUpdateContentDeduplicatesIntoExistingEntryAndMergesFields() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate(hour: 10)
        let canonicalSource = ClipboardSourceApp(bundleIdentifier: "com.example.canonical", name: "Canonical")
        let editedSource = ClipboardSourceApp(bundleIdentifier: "com.example.edited", name: "Edited")
        let sharedURL = "https://example.com/shared"

        let canonical = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: sharedURL,
                    urlString: sharedURL,
                    sourceApp: canonicalSource,
                    pasteboardTypes: ["public.utf8-plain-text", "public.url"]
                ),
                config: .default,
                now: now
            )
        )
        _ = try store.markCopied(id: canonical.id, now: now.addingTimeInterval(20))
        _ = try store.rename(id: canonical.id, customTitle: "Canonical Title")
        let canonicalWithMetadata = try XCTUnwrap(
            try store.updateLinkMetadata(
                id: canonical.id,
                pageTitle: "Old canonical",
                previewImageData: makeTestPNG(width: 40, height: 24),
                faviconData: makeTestPNG(width: 16, height: 16),
                fetchedAt: now.addingTimeInterval(1)
            )
        )
        let previewName = try XCTUnwrap(canonicalWithMetadata.linkMetadata?.previewImageFilename)
        let faviconName = try XCTUnwrap(canonicalWithMetadata.linkMetadata?.faviconFilename)

        let edited = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(
                    plainText: "draft text",
                    rtfData: Data("{\\rtf1\\ansi draft}".utf8),
                    sourceApp: editedSource,
                    pasteboardTypes: ["public.utf8-plain-text", "public.rtf"]
                ),
                config: .default,
                now: now.addingTimeInterval(30)
            )
        )
        _ = try store.togglePin(id: edited.id, now: now.addingTimeInterval(40))
        _ = try store.rename(id: edited.id, customTitle: "Edited Title")

        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertGreaterThan(directoryEntryNames(at: blobsDirectory).count, 2)

        let updated = try XCTUnwrap(try store.updateContent(id: edited.id, newText: sharedURL))
        XCTAssertEqual(updated.id, canonical.id)
        XCTAssertNil(store.items.first(where: { $0.id == edited.id }))
        XCTAssertEqual(store.items.count, 1)

        let merged = try XCTUnwrap(store.items.first)
        XCTAssertEqual(merged.id, canonical.id)
        XCTAssertEqual(merged.type, .link)
        XCTAssertEqual(merged.contentHash, canonical.contentHash)
        XCTAssertEqual(merged.plainText, sharedURL)
        XCTAssertEqual(merged.urlString, sharedURL)
        XCTAssertEqual(merged.customTitle, "Edited Title")
        XCTAssertTrue(merged.isPinned)
        XCTAssertEqual(merged.pinnedAt, now.addingTimeInterval(40))
        XCTAssertEqual(merged.timesCopied, 3)
        XCTAssertEqual(merged.firstCopiedAt, now)
        XCTAssertEqual(merged.lastCopiedAt, now.addingTimeInterval(30))
        XCTAssertEqual(merged.sourceApp, editedSource)
        XCTAssertEqual(merged.linkMetadata?.pageTitle, "Old canonical")
        XCTAssertEqual(Set(directoryEntryNames(at: blobsDirectory)), Set([previewName, faviconName]))

        let reloadedStore = HistoryStore(directoryURL: directory)
        let reloaded = try XCTUnwrap(reloadedStore.items.first)
        XCTAssertEqual(reloaded.id, canonical.id)
        XCTAssertEqual(reloaded.customTitle, "Edited Title")
        XCTAssertTrue(reloaded.isPinned)
        XCTAssertEqual(reloaded.pinnedAt, now.addingTimeInterval(40))
        XCTAssertEqual(reloaded.timesCopied, 3)
        XCTAssertEqual(reloaded.firstCopiedAt, now)
        XCTAssertEqual(reloaded.lastCopiedAt, now.addingTimeInterval(30))
        XCTAssertEqual(reloaded.sourceApp, editedSource)
        XCTAssertEqual(reloaded.linkMetadata?.pageTitle, "Old canonical")
    }

    func testUpdateContentDedupKeepsPinnedCanonicalMetadataAndTitle() throws {
        let (store, _) = try makeStore()
        let t0 = fixedDate(hour: 11)
        let canonicalSource = ClipboardSourceApp(bundleIdentifier: "com.example.canonical", name: "Canonical")
        let editedSource = ClipboardSourceApp(bundleIdentifier: "com.example.edited", name: "Edited")
        let sharedText = "shared body"

        let canonical = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: sharedText, sourceApp: canonicalSource),
                config: .default,
                now: t0
            )
        )
        _ = try store.markCopied(id: canonical.id, now: t0.addingTimeInterval(10))
        _ = try store.togglePin(id: canonical.id, now: t0.addingTimeInterval(11))
        _ = try store.rename(id: canonical.id, customTitle: "Canonical Title")

        let edited = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "draft", sourceApp: editedSource),
                config: .default,
                now: t0.addingTimeInterval(5)
            )
        )

        let updated = try XCTUnwrap(try store.updateContent(id: edited.id, newText: sharedText))
        XCTAssertEqual(updated.id, canonical.id)
        XCTAssertEqual(store.items.count, 1)
        let merged = try XCTUnwrap(store.items.first)
        XCTAssertEqual(merged.id, canonical.id)
        XCTAssertEqual(merged.customTitle, "Canonical Title")
        XCTAssertTrue(merged.isPinned)
        XCTAssertEqual(merged.pinnedAt, t0.addingTimeInterval(11))
        XCTAssertEqual(merged.timesCopied, 3)
        XCTAssertEqual(merged.firstCopiedAt, t0)
        XCTAssertEqual(merged.lastCopiedAt, t0.addingTimeInterval(10))
        XCTAssertEqual(merged.sourceApp, canonicalSource)
    }

    func testExpiredCorruptBackupsArePrunedAndOrphanCleanupResumes() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let orphanURL = blobsDirectory.appendingPathComponent("orphan.bin")
        try Data("orphan".utf8).write(to: orphanURL)

        let now = fixedDate()
        let expiredTimestamp = Int(now.timeIntervalSince1970) - Int(HistoryStore.corruptBackupRetentionInterval) - 60
        let expiredName = "history.corrupt-\(expiredTimestamp).json"
        try writeCorruptBackup(named: expiredName, in: directory)
        let backupURL = directory.appendingPathComponent(expiredName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        XCTAssertEqual(store.cleanupOrphanBlobs(now: now), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertFalse(store.hasPreservedCorruptManifest(now: now))
    }

    func testLaunchPrunesExpiredCorruptBackups() throws {
        let directory = try makeDirectory()
        _ = HistoryStore(directoryURL: directory)
        let expiredTimestamp = Int(Date().timeIntervalSince1970)
            - Int(HistoryStore.corruptBackupRetentionInterval) - 60
        let expiredName = "history.corrupt-\(expiredTimestamp).json"
        try writeCorruptBackup(named: expiredName, in: directory)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(expiredName).path))
        XCTAssertFalse(store.hasPreservedCorruptManifest)
    }

    func testRecentCorruptBackupsBlockOrphanCleanupUntilExpired() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let orphanURL = blobsDirectory.appendingPathComponent("orphan.bin")
        try Data("orphan".utf8).write(to: orphanURL)

        let now = fixedDate()
        let recentTimestamp = Int(now.timeIntervalSince1970) - 60
        let recentName = "history.corrupt-\(recentTimestamp).json"
        try writeCorruptBackup(named: recentName, in: directory)
        let backupURL = directory.appendingPathComponent(recentName)

        XCTAssertTrue(store.hasPreservedCorruptManifest(now: now))
        XCTAssertEqual(store.cleanupOrphanBlobs(now: now), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        let afterExpiry = now.addingTimeInterval(HistoryStore.corruptBackupRetentionInterval + 120)
        XCTAssertFalse(store.hasPreservedCorruptManifest(now: afterExpiry))
        XCTAssertEqual(store.cleanupOrphanBlobs(now: afterExpiry), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    func testCorruptBackupRetentionBoundsCountAndKeepsMalformedNamesConservatively() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate()
        let baseTimestamp = Int(now.timeIntervalSince1970)
        var names: [String] = []
        for offset in 1...8 {
            let name = "history.corrupt-\(baseTimestamp - offset * 60).json"
            names.append(name)
            try writeCorruptBackup(named: name, in: directory)
        }
        let malformedName = "history.corrupt-not-a-timestamp.json"
        try writeCorruptBackup(named: malformedName, in: directory)

        _ = store.cleanupOrphanBlobs(now: now)
        let remaining = Set(directoryEntryNames(at: directory).filter { $0.hasPrefix("history.corrupt-") })
        XCTAssertEqual(remaining, Set(names.prefix(5) + [malformedName]))
        XCTAssertTrue(store.hasPreservedCorruptManifest(now: now))

        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let orphanURL = blobsDirectory.appendingPathComponent("orphan.bin")
        try Data("orphan".utf8).write(to: orphanURL)
        let muchLater = now.addingTimeInterval(HistoryStore.corruptBackupRetentionInterval * 2)
        XCTAssertTrue(store.hasPreservedCorruptManifest(now: muchLater))
        XCTAssertEqual(store.cleanupOrphanBlobs(now: muchLater), 0)
        XCTAssertEqual(
            Set(directoryEntryNames(at: directory).filter { $0.hasPrefix("history.corrupt-") }),
            [malformedName]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    func testCorruptBackupSymlinkIsNeverRemovedByRetention() throws {
        let (store, directory) = try makeStore()
        let now = fixedDate()
        let outside = try makeDirectory()
        defer { removeTestDirectory(outside) }
        let sentinelURL = outside.appendingPathComponent("sentinel.txt")
        try Data("sentinel".utf8).write(to: sentinelURL)
        let expiredTimestamp = Int(now.timeIntervalSince1970)
            - Int(HistoryStore.corruptBackupRetentionInterval) - 60
        let linkName = "history.corrupt-\(expiredTimestamp).json"
        let linkURL = directory.appendingPathComponent(linkName)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: sentinelURL)

        _ = store.cleanupOrphanBlobs(now: now)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path),
            sentinelURL.path
        )
        XCTAssertEqual(try Data(contentsOf: sentinelURL), Data("sentinel".utf8))
    }

    func testItemsAndCountsDoNotBlockWhilePersistenceWriteIsInProgress() async throws {
        let parent = try makeDirectory()
        let fileManager = BlockingDirectoryFileManager()
        defer { fileManager.release() }
        let storeRoot = parent.appendingPathComponent("root", isDirectory: true)
        let store = HistoryStore(
            directoryURL: storeRoot.appendingPathComponent("history", isDirectory: true),
            fileManager: fileManager
        )
        let item = try XCTUnwrap(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: "slow write item"),
                config: .default,
                now: fixedDate()
            )
        )
        try FileManager.default.removeItem(at: storeRoot)
        fileManager.blockNextCreation()
        let writeTask = Task.detached {
            try store.rename(id: item.id, customTitle: "Renamed while slow")
        }
        XCTAssertEqual(fileManager.waitUntilBlocked(), .success)

        let readResult = LockedBox<(items: [ClipboardItem], itemCount: Int, unpinnedCount: Int, generation: UInt64)>(
            ([], 0, 0, 0)
        )
        let readDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let items = store.items
            let count = store.itemCount
            let unpinned = store.unpinnedItemCount
            let generation = store.currentClearGeneration()
            readResult.value = (items, count, unpinned, generation)
            readDone.signal()
        }
        let readFinished = waitForTestSemaphore(readDone, timeout: .now() + 2)
        XCTAssertEqual(
            readFinished,
            .success,
            "Reading committed state must not wait for an in-progress persistence write"
        )
        if readFinished == .success {
            let snapshot = readResult.value
            XCTAssertEqual(snapshot.itemCount, 1)
            XCTAssertEqual(snapshot.unpinnedCount, 1)
            XCTAssertNil(snapshot.items.first?.customTitle)
        }

        fileManager.release()
        let renamed = try await writeTask.value
        XCTAssertEqual(renamed?.customTitle, "Renamed while slow")
        XCTAssertEqual(store.items.first?.customTitle, "Renamed while slow")
    }

    func testCorruptBackupTimestampRejectsMalformedNames() {
        let prefix = "history"
        let timestamp = 1_777_000_000
        XCTAssertEqual(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-\(timestamp).json",
                backupPrefix: prefix
            ),
            timestamp
        )
        XCTAssertEqual(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-\(timestamp)-42.json",
                backupPrefix: prefix
            ),
            timestamp
        )
        XCTAssertEqual(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-\(timestamp)-\(UUID().uuidString).json",
                backupPrefix: prefix
            ),
            timestamp
        )
        XCTAssertNil(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt--1.json",
                backupPrefix: prefix
            )
        )
        XCTAssertNil(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-1-abc.json",
                backupPrefix: prefix
            )
        )
        XCTAssertNil(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-1-.json",
                backupPrefix: prefix
            )
        )
        XCTAssertNil(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-1-2-3.json",
                backupPrefix: prefix
            )
        )
        XCTAssertNil(
            BuferPrivateStorage.corruptBackupTimestamp(
                fromFileName: "history.corrupt-.json",
                backupPrefix: prefix
            )
        )
    }

    func testMalformedCorruptBackupNamesAreKeptConservativelyAndBlockOrphanCleanup() throws {
        let (store, directory) = try makeStore()
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        let orphanURL = blobsDirectory.appendingPathComponent("orphan.bin")
        try Data("orphan".utf8).write(to: orphanURL)
        let malformedNames = [
            "history.corrupt--1.json",
            "history.corrupt-1-abc.json"
        ]
        for name in malformedNames {
            try writeCorruptBackup(named: name, in: directory)
        }

        let now = fixedDate()
        XCTAssertEqual(store.cleanupOrphanBlobs(now: now), 0)
        for name in malformedNames {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
            )
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertTrue(store.hasPreservedCorruptManifest(now: now))

        let muchLater = now.addingTimeInterval(HistoryStore.corruptBackupRetentionInterval * 4)
        XCTAssertTrue(store.hasPreservedCorruptManifest(now: muchLater))
        XCTAssertEqual(store.cleanupOrphanBlobs(now: muchLater), 0)
        for name in malformedNames {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
            )
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    func testDirectoryEntryNameBoundsDecodingAndRejectsInvalidSlices() throws {
        var normal = dirent()
        let expected = "preview.png"
        let bufferSize = MemoryLayout.size(ofValue: normal.d_name)
        withUnsafeMutableBytes(of: &normal.d_name) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: UInt8(ascii: "X"))
            for (index, byte) in expected.utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        normal.d_namlen = UInt16(expected.utf8.count)
        XCTAssertEqual(withUnsafePointer(to: &normal) { BuferPrivateStorage.directoryEntryName($0) }, expected)

        var utf8Entry = dirent()
        let utf8Name = "файл-1.png"
        withUnsafeMutableBytes(of: &utf8Entry.d_name) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8Name.utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        utf8Entry.d_namlen = UInt16(utf8Name.utf8.count)
        XCTAssertEqual(withUnsafePointer(to: &utf8Entry) { BuferPrivateStorage.directoryEntryName($0) }, utf8Name)

        var zeroLength = normal
        zeroLength.d_namlen = 0
        XCTAssertNil(withUnsafePointer(to: &zeroLength) { BuferPrivateStorage.directoryEntryName($0) })

        var embeddedNul = dirent()
        withUnsafeMutableBytes(of: &embeddedNul.d_name) { rawBuffer in
            rawBuffer[0] = UInt8(ascii: "a")
            rawBuffer[1] = 0
            rawBuffer[2] = UInt8(ascii: "b")
        }
        embeddedNul.d_namlen = 3
        XCTAssertNil(withUnsafePointer(to: &embeddedNul) { BuferPrivateStorage.directoryEntryName($0) })

        var oversizedLength = dirent()
        _ = withUnsafeMutableBytes(of: &oversizedLength.d_name) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: UInt8(ascii: "a"))
        }
        oversizedLength.d_namlen = UInt16(bufferSize + 10)
        let clamped = withUnsafePointer(to: &oversizedLength) { BuferPrivateStorage.directoryEntryName($0) }
        XCTAssertEqual(clamped?.utf8.count, bufferSize)
        XCTAssertEqual(clamped, String(repeating: "a", count: bufferSize))

        // Variable-length heap allocation matching readdir(3)'s packed record layout (d_reclen << sizeof(dirent)).
        let nameOffset = try XCTUnwrap(MemoryLayout<dirent>.offset(of: \.d_name))
        let reclenOffset = try XCTUnwrap(MemoryLayout<dirent>.offset(of: \.d_reclen))
        let namlenOffset = try XCTUnwrap(MemoryLayout<dirent>.offset(of: \.d_namlen))
        let tightName = "short.bin"
        let tightNameBytes = Array(tightName.utf8)
        let tightRecLen = nameOffset + tightNameBytes.count + 1
        XCTAssertLessThan(tightRecLen, MemoryLayout<dirent>.size)

        let tightBuffer = UnsafeMutableRawPointer.allocate(byteCount: tightRecLen, alignment: MemoryLayout<dirent>.alignment)
        defer { tightBuffer.deallocate() }
        tightBuffer.initializeMemory(as: UInt8.self, repeating: 0, count: tightRecLen)
        tightBuffer.storeBytes(of: UInt16(tightRecLen), toByteOffset: reclenOffset, as: UInt16.self)
        tightBuffer.storeBytes(of: UInt16(tightNameBytes.count), toByteOffset: namlenOffset, as: UInt16.self)
        tightBuffer.advanced(by: nameOffset).copyMemory(from: tightNameBytes, byteCount: tightNameBytes.count)

        let tightPointer = tightBuffer.assumingMemoryBound(to: dirent.self)
        XCTAssertEqual(BuferPrivateStorage.directoryEntryName(tightPointer), tightName)

        // When d_namlen exceeds d_reclen - nameOffset, decoding must stop at d_reclen.
        let truncatedRecLen = nameOffset + 5
        tightBuffer.storeBytes(of: UInt16(truncatedRecLen), toByteOffset: reclenOffset, as: UInt16.self)
        XCTAssertEqual(BuferPrivateStorage.directoryEntryName(tightPointer), "short")

        // When d_reclen leaves no room for d_name, return nil.
        tightBuffer.storeBytes(of: UInt16(nameOffset), toByteOffset: reclenOffset, as: UInt16.self)
        XCTAssertNil(BuferPrivateStorage.directoryEntryName(tightPointer))

        // isPlainFileName rejects embedded NUL bytes.
        XCTAssertTrue(BuferPrivateStorage.isPlainFileName("valid.json"))
        XCTAssertFalse(BuferPrivateStorage.isPlainFileName("bad\0name.json"))
    }

    func testPrivateStorageMaxBytesBoundaryAndDescriptorHelpersPreserveDirectoryMode() throws {
        let directory = try makeDirectory()
        XCTAssertEqual(chmod(directory.path, 0o755), 0)

        let directoryDescriptor = BuferPrivateStorage.openDirectoryNoFollow(directory.path)
        XCTAssertGreaterThanOrEqual(directoryDescriptor, 0)
        defer { close(directoryDescriptor) }

        let payload = Data(repeating: 0x5A, count: 65_536 + 17)
        try BuferPrivateStorage.writeAtomically(
            payload,
            named: "exact.bin",
            inDirectoryDescriptor: directoryDescriptor
        )

        var dirStat = stat()
        XCTAssertEqual(fstat(directoryDescriptor, &dirStat), 0)
        XCTAssertEqual(dirStat.st_mode & 0o7777, 0o755)

        let fileURL = directory.appendingPathComponent("exact.bin")
        XCTAssertEqual(posixPermissions(at: fileURL), 0o600)

        XCTAssertEqual(
            BuferPrivateStorage.readRegularFile(
                named: "exact.bin",
                inDirectoryDescriptor: directoryDescriptor,
                maxBytes: payload.count
            ),
            .read(payload)
        )
        XCTAssertEqual(
            BuferPrivateStorage.readRegularFile(
                named: "exact.bin",
                inDirectoryDescriptor: directoryDescriptor,
                maxBytes: payload.count - 1
            ),
            .rejected
        )
        XCTAssertEqual(
            BuferPrivateStorage.readRegularFile(
                named: "missing.bin",
                inDirectoryDescriptor: directoryDescriptor,
                maxBytes: payload.count
            ),
            .missing
        )
        XCTAssertEqual(
            BuferPrivateStorage.readRegularFile(
                named: "exact.bin",
                inDirectoryDescriptor: directoryDescriptor,
                maxBytes: -1
            ),
            .rejected
        )

        XCTAssertEqual(
            BuferPrivateStorage.readRegularFileIfExists(at: fileURL, maxBytes: payload.count),
            payload
        )
        XCTAssertNil(
            BuferPrivateStorage.readRegularFileIfExists(at: fileURL, maxBytes: payload.count - 1)
        )

        try BuferPrivateStorage.writeAtomically(
            Data(),
            named: "empty.bin",
            inDirectoryDescriptor: directoryDescriptor
        )
        XCTAssertEqual(
            BuferPrivateStorage.readRegularFile(
                named: "empty.bin",
                inDirectoryDescriptor: directoryDescriptor,
                maxBytes: 0
            ),
            .read(Data())
        )

        XCTAssertThrowsError(
            try BuferPrivateStorage.writeAtomically(
                payload,
                named: "../escape.bin",
                inDirectoryDescriptor: directoryDescriptor
            )
        ) { error in
            XCTAssertEqual(error as? BuferPrivateStorageError, .writeFailed(EINVAL))
        }
    }

    private func unwrapped<T>(
        _ value: T?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> T {
        try XCTUnwrap(value, file: file, line: line)
    }

    private func writeCorruptBackup(
        named name: String,
        in directory: URL,
        contents: Data = Data("{broken".utf8)
    ) throws {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Produces a valid RGBA PNG using uncompressed (stored) DEFLATE blocks so callers can
    /// exceed byte-size thresholds deterministically without spending time generating noise or
    /// running zlib compression.
    private func makeUncompressedPNG(side: Int) -> Data {
        let rowBytes = side * 4
        let rawRowCount = 1 + rowBytes
        let rawLength = side * rawRowCount
        var raw = Data(count: rawLength)
        raw.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<side {
                let row = base + y * rawRowCount
                row[0] = 0
                memset(row + 1, 0xFF, rowBytes)
            }
        }

        func appendBigEndianUInt32(_ value: UInt32, to data: inout Data) {
            var bigEndian = value.bigEndian
            withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        }

        func appendChunk(type: StaticString, payload: Data, to data: inout Data) {
            appendBigEndianUInt32(UInt32(payload.count), to: &data)
            let typeStart = data.count
            data.append(type.utf8Start, count: type.utf8CodeUnitCount)
            data.append(payload)
            let crc = data[typeStart..<data.count].withUnsafeBytes { ptr -> UInt32 in
                let initial = zlib.crc32(0, nil, 0)
                let bytes = ptr.baseAddress?.assumingMemoryBound(to: Bytef.self)
                return UInt32(truncatingIfNeeded: zlib.crc32(initial, bytes, uInt(ptr.count)))
            }
            appendBigEndianUInt32(crc, to: &data)
        }

        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        var ihdr = Data(capacity: 13)
        appendBigEndianUInt32(UInt32(side), to: &ihdr)
        appendBigEndianUInt32(UInt32(side), to: &ihdr)
        ihdr.append(contentsOf: [8, 6, 0, 0, 0])
        appendChunk(type: "IHDR", payload: ihdr, to: &png)

        let maxBlockSize = 65_535
        var idat = Data(capacity: rawLength + (rawLength / maxBlockSize + 1) * 5 + 6)
        idat.append(contentsOf: [0x78, 0x01])
        var offset = 0
        raw.withUnsafeBytes { ptr in
            let bytes = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self)
            repeat {
                let len = min(rawLength - offset, maxBlockSize)
                let isFinal = (offset + len) == rawLength
                idat.append(isFinal ? 0x01 : 0x00)
                let nlen = ~UInt16(len)
                idat.append(UInt8(len & 0xFF))
                idat.append(UInt8((len >> 8) & 0xFF))
                idat.append(UInt8(nlen & 0xFF))
                idat.append(UInt8((nlen >> 8) & 0xFF))
                idat.append(bytes + offset, count: len)
                offset += len
            } while offset < rawLength
        }
        let adler = raw.withUnsafeBytes { ptr -> UInt32 in
            let initial = zlib.adler32(0, nil, 0)
            let bytes = ptr.baseAddress?.assumingMemoryBound(to: Bytef.self)
            return UInt32(truncatingIfNeeded: zlib.adler32(initial, bytes, uInt(ptr.count)))
        }
        appendBigEndianUInt32(adler, to: &idat)
        appendChunk(type: "IDAT", payload: idat, to: &png)
        appendChunk(type: "IEND", payload: Data(), to: &png)
        return png
    }
}
