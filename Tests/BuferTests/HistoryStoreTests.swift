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

        try Data("{broken".utf8).write(to: directory.appendingPathComponent("history.json"))
        let recovered = HistoryStore(directoryURL: directory)
        XCTAssertTrue(recovered.items.isEmpty)
        XCTAssertEqual(try recovered.flush(), 0)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory).count, 2)

        let separate = try makeDirectory()
        let outside = separate.appendingPathComponent("outside-history.json")
        try Data(#"{"schemaVersion":1,"items":[]}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: separate.appendingPathComponent("history.json"),
            withDestinationURL: outside
        )
        XCTAssertTrue(HistoryStore(directoryURL: separate).items.isEmpty)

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

    func testManifestExceedingLimitIsRejectedAndRolledBackWithoutOverwritingDisk() throws {
        let directory = try makeDirectory()
        let now = fixedDate()
        let chunk = String(repeating: "a", count: BuferConstants.maxTextPayloadBytes)
        var items: [ClipboardItem] = []
        for index in 0..<31 {
            items.append(
                makeItem(
                    title: "item-\(index)",
                    plainText: chunk,
                    lastCopiedAt: now.addingTimeInterval(Double(index))
                )
            )
        }
        try writeManifest(items, into: directory)
        let historyURL = directory.appendingPathComponent("history.json")
        let originalData = try Data(contentsOf: historyURL)
        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.itemCount, 31)

        XCTAssertThrowsError(
            try store.record(
                snapshot: PasteboardSnapshot(plainText: chunk),
                config: .default,
                now: now.addingTimeInterval(100)
            )
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(store.itemCount, 31)
        XCTAssertEqual(try Data(contentsOf: historyURL), originalData)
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

        // Exact cutoff is inclusive (>= cutoff); unpinned at cutoff and after are counted & removed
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
        let directory = try makeDirectory()
        let now = fixedDate()
        let chunk = String(repeating: "z", count: BuferConstants.maxTextPayloadBytes)
        var seeded: [ClipboardItem] = []
        for index in 0..<31 {
            seeded.append(
                makeItem(
                    title: "filler-\(index)",
                    plainText: chunk,
                    lastCopiedAt: now.addingTimeInterval(Double(index))
                )
            )
        }
        let targetLink = makeItem(
            type: .link,
            title: "https://example.com/rollback",
            plainText: "https://example.com/rollback",
            urlString: "https://example.com/rollback",
            lastCopiedAt: now.addingTimeInterval(50)
        )
        let targetText = makeItem(
            type: .text,
            contentHash: testSHA256Hex("dedup-target"),
            title: "dedup-target",
            plainText: "dedup-target",
            lastCopiedAt: now.addingTimeInterval(60)
        )
        seeded.append(targetLink)
        seeded.append(targetText)

        // Pad one final item just under the 64 MB manifest limit (~100 bytes headroom)
        // so adding blobs/metadata/customTitle pushes past maxHistoryManifestBytes.
        let padPlaceholder = makeItem(
            title: "pad",
            plainText: "",
            lastCopiedAt: now.addingTimeInterval(70)
        )
        seeded.append(padPlaceholder)
        try writeManifest(seeded, into: directory)
        let historyURL = directory.appendingPathComponent("history.json")
        let baseSize = try Data(contentsOf: historyURL).count
        let desiredHeadroom = 100
        let padLength = BuferConstants.maxHistoryManifestBytes - baseSize - desiredHeadroom
        XCTAssertGreaterThan(padLength, 0)
        XCTAssertLessThanOrEqual(padLength, BuferConstants.maxTextPayloadBytes)
        seeded[seeded.count - 1].plainText = String(repeating: "p", count: padLength)
        try writeManifest(seeded, into: directory)

        let baselineDiskData = try Data(contentsOf: historyURL)
        XCTAssertLessThanOrEqual(baselineDiskData.count, BuferConstants.maxHistoryManifestBytes)
        let store = HistoryStore(directoryURL: directory)
        XCTAssertEqual(store.itemCount, seeded.count)
        let baselineItems = store.items
        let blobsDirectory = directory.appendingPathComponent("blobs", isDirectory: true)
        XCTAssertEqual(directoryEntryNames(at: blobsDirectory), [])

        // 1. New image record exceeding manifest limit rolls back state and removes newly written PNG + thumb blobs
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

        // 2. Deduplicating an existing entry with new RTF/HTML rolls back state and removes newly written RTF/HTML blobs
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

        // 3. updateLinkMetadata exceeding manifest limit rolls back linkMetadata and removes newly written preview + favicon blobs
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

        // 4. rename exceeding manifest limit rolls back customTitle without modifying disk
        XCTAssertThrowsError(
            try store.rename(id: targetText.id, customTitle: String(repeating: "R", count: 200))
        ) { error in
            XCTAssertEqual(error as? HistoryStoreError, .manifestTooLarge)
        }
        XCTAssertEqual(store.items, baselineItems)
        XCTAssertEqual(try Data(contentsOf: historyURL), baselineDiskData)
    }
}
