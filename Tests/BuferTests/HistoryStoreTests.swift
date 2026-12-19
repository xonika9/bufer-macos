import Foundation
import XCTest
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

    private func writeManifest(_ items: [ClipboardItem], into directory: URL) throws {
        struct Manifest: Codable {
            let schemaVersion: Int
            let items: [ClipboardItem]
        }
        let data = try JSONEncoder().encode(Manifest(schemaVersion: 1, items: items))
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
        let oversized = Data(count: BuferConstants.maxImagePayloadBytes + 1)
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
        // Oldest unpinned item gets a referenced image blob pair.
        let oldestUnpinnedID = items[1].id
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
        let evictedBlob = "\(oldestUnpinnedID.uuidString).png"
        let evictedThumb = "\(oldestUnpinnedID.uuidString).thumb.png"
        try Data([1, 2, 3]).write(to: blobsDirectory.appendingPathComponent(evictedBlob))
        try Data([4, 5, 6]).write(to: blobsDirectory.appendingPathComponent(evictedThumb))
        items[1].type = .image
        items[1].image = ImageMetadata(width: 1, height: 1, byteSize: 3, blobFilename: evictedBlob, thumbnailFilename: evictedThumb)

        // Pinned item with an old image blob must survive both count and age pruning.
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
        // Pinned thumbnail missing on disk is tolerated.
        try writeManifest(items, into: directory)

        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.itemCount, 102)

        var config = BuferConfig.default
        config.historyLimit = .items100
        config.retentionPeriod = .thirtyDays
        config.isTrackingPaused = false

        // All 101 unpinned entries are within 30 days; count limit keeps the newest 100.
        let removedCount = try store.applyRetention(config: config, now: now)
        XCTAssertEqual(removedCount, 1)
        XCTAssertEqual(store.itemCount, 101)
        XCTAssertNil(store.items.first { $0.id == oldestUnpinnedID })
        XCTAssertNotNil(store.items.first { $0.id == pinnedOld.id })
        XCTAssertEqual(store.items.filter { !$0.isPinned }.count, 100)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(evictedBlob).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(evictedThumb).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobsDirectory.appendingPathComponent(pinnedBlob).path))

        // Age retention removes only unpinned entries older than the cutoff.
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

        // Forever never evicts by age; large count limit keeps everything.
        var foreverConfig = sevenDayConfig
        foreverConfig.retentionPeriod = .forever
        foreverConfig.historyLimit = .items1000
        XCTAssertEqual(try ageStore.applyRetention(config: foreverConfig, now: ageNow), 0)
        XCTAssertEqual(ageStore.itemCount, 3)
    }

    // MARK: - Recovery, orphans, concurrency

    func testOrphanCleanupCorruptManifestRecoveryAndSymlinkRejection() throws {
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

        // Corrupt manifest recovers to an empty store instead of crashing.
        try Data("{broken".utf8).write(to: directory.appendingPathComponent("history.json"))
        let recovered = HistoryStore(directoryURL: directory)
        XCTAssertTrue(recovered.items.isEmpty)
        XCTAssertEqual(try recovered.flush(), 0)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory).count, 2)

        // A symlinked manifest is rejected on load.
        let separate = try makeDirectory()
        let outside = separate.appendingPathComponent("outside-history.json")
        try Data(#"{"schemaVersion":1,"items":[]}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: separate.appendingPathComponent("history.json"),
            withDestinationURL: outside
        )
        XCTAssertTrue(HistoryStore(directoryURL: separate).items.isEmpty)

        // Missing history file recovers to an empty store.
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
}
