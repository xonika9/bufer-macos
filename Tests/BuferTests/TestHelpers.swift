import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import XCTest
@testable import Bufer
@testable import BuferCore

func makeTestDirectory(prefix: String = "BuferTests") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func removeTestDirectory(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
}

func posixPermissions(at url: URL) -> Int? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let value = attributes[.posixPermissions] as? NSNumber else {
        return nil
    }
    return value.intValue & 0o777
}

func directoryEntryNames(at url: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
}

func testSHA256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func testSHA256Hex(_ string: String) -> String {
    testSHA256Hex(Data(string.utf8))
}

func makeTestImageData(
    width: Int,
    height: Int,
    type: CFString,
    red: CGFloat = 0.9,
    green: CGFloat = 0.45,
    blue: CGFloat = 0.05
) -> Data {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let output = CFDataCreateMutable(nil, 0)!
    let destination = CGImageDestinationCreateWithData(output, type, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return output as Data
}

func makeTestPNG(width: Int = 32, height: Int = 24) -> Data {
    makeTestImageData(width: width, height: height, type: "public.png" as CFString)
}

func makeTestJPEG(width: Int = 40, height: Int = 30) -> Data {
    makeTestImageData(width: width, height: height, type: "public.jpeg" as CFString)
}

func makeOversizedDecodablePNG() -> Data {
    var data = makeTestPNG(width: 16, height: 16)
    let padding = BuferConstants.maxImagePayloadBytes - data.count + 1
    data.append(Data(count: padding))
    let source = CGImageSourceCreateWithData(data as CFData, nil)
    XCTAssertNotNil(source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    return data
}

func fixedCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

func fixedDate(
    year: Int = 2026,
    month: Int = 12,
    day: Int = 19,
    hour: Int = 12,
    minute: Int = 0,
    second: Int = 0
) -> Date {
    let components = DateComponents(
        calendar: fixedCalendar(),
        timeZone: TimeZone(secondsFromGMT: 0),
        year: year,
        month: month,
        day: day,
        hour: hour,
        minute: minute,
        second: second
    )
    return components.date!
}

func makeItem(
    id: UUID = UUID(),
    type: ClipboardItemType = .text,
    contentHash: String? = nil,
    title: String = "Item",
    plainText: String? = nil,
    urlString: String? = nil,
    color: ColorPayload? = nil,
    files: [FileEntryMetadata] = [],
    sourceApp: ClipboardSourceApp? = nil,
    lastCopiedAt: Date = fixedDate(),
    pinned: Bool = false,
    pinnedAt: Date? = nil,
    timesCopied: Int = 1
) -> ClipboardItem {
    ClipboardItem(
        id: id,
        type: type,
        contentHash: contentHash ?? testSHA256Hex("\(title)-\(id.uuidString)"),
        title: title,
        plainText: plainText,
        urlString: urlString,
        color: color,
        files: files,
        sourceApp: sourceApp,
        characterCount: plainText?.count ?? 0,
        wordCount: plainText.map { ContentClassifier.wordCount(of: $0) } ?? 0,
        timesCopied: timesCopied,
        firstCopiedAt: lastCopiedAt,
        lastCopiedAt: lastCopiedAt,
        isPinned: pinned,
        pinnedAt: pinnedAt
    )
}

class TemporaryDirectoryTestCase: XCTestCase {
    private var createdDirectories: [URL] = []

    func makeDirectory(prefix: String = "BuferTests") throws -> URL {
        let url = try makeTestDirectory(prefix: prefix)
        createdDirectories.append(url)
        return url
    }

    override func tearDown() {
        for directory in createdDirectories {
            removeTestDirectory(directory)
        }
        createdDirectories.removeAll()
        super.tearDown()
    }
}

@MainActor
final class TestPasteboardReader: PasteboardReading {
    var changeCount = 0
    var accessBehavior: NSPasteboard.AccessBehavior = .alwaysAllow
    var snapshot = PasteboardSnapshot()
    var itemTypesValue: [[String]] = [["public.utf8-plain-text"]]

    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool
    ) -> PasteboardReadOutcome {
        guard changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        let flattenedTypes = itemTypesValue.flatMap { $0 }
        if shouldIgnore(flattenedTypes) {
            return changeCount == expectedChangeCount ? .ignored : .changeCountMismatch
        }
        var result = snapshot
        if result.sourceApp == nil {
            result.sourceApp = sourceApp
        }
        guard changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        return .snapshot(result)
    }
}

@MainActor
final class TestFrontmostAppProvider: FrontmostAppProviding {
    var frontmostApp: ClipboardSourceApp?
}

@MainActor
final class TestAccessibilityTrustChecker: AccessibilityTrustChecking {
    var trusted: Bool
    private(set) var checkCount = 0
    private(set) var promptCount = 0

    init(trusted: Bool = true) {
        self.trusted = trusted
    }

    var isTrusted: Bool {
        checkCount += 1
        return trusted
    }

    func requestTrustPrompt() {
        promptCount += 1
    }
}

@MainActor
final class TestURLOpener: URLOpening {
    private(set) var openedURLs: [URL] = []

    @discardableResult
    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return true
    }
}

final class TestSleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []

    func record(_ duration: Duration) {
        lock.lock()
        recorded.append(duration)
        lock.unlock()
    }

    var durations: [Duration] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}
