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

func pngCRC32<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
        }
    }
    return crc ^ 0xFFFF_FFFF
}

func pngChunk(type: String, payload: Data) -> Data {
    let typeAndPayload = Data(type.utf8) + payload
    var lengthBE = UInt32(payload.count).bigEndian
    var crcBE = pngCRC32(typeAndPayload).bigEndian
    var chunk = Data(bytes: &lengthBE, count: 4)
    chunk.append(typeAndPayload)
    chunk.append(Data(bytes: &crcBE, count: 4))
    return chunk
}

func makeCraftedHeaderPNG(width: UInt32, height: UInt32, includeIDAT: Bool = true) -> Data {
    var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    var ihdr = Data()
    var w = width.bigEndian
    var h = height.bigEndian
    ihdr.append(Data(bytes: &w, count: 4))
    ihdr.append(Data(bytes: &h, count: 4))
    ihdr.append(contentsOf: [8, 2, 0, 0, 0])
    data.append(pngChunk(type: "IHDR", payload: ihdr))
    if includeIDAT {
        data.append(pngChunk(type: "IDAT", payload: Data([0x78, 0x01, 0x01, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01])))
    }
    data.append(pngChunk(type: "IEND", payload: Data()))
    return data
}

/// Creates a JPEG whose left half is red and right half is blue in raw storage,
/// tagged with `orientation` (e.g., 6 = 90° CW, placing red at top and blue at bottom).
func makeEXIFRotatedSplitJPEG(
    rawWidth: Int,
    rawHeight: Int,
    orientation: UInt32,
    quality: Double
) -> Data {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil,
        width: rawWidth,
        height: rawHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: rawWidth / 2, height: rawHeight))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: rawWidth / 2, y: 0, width: rawWidth - rawWidth / 2, height: rawHeight))
    let cgImage = context.makeImage()!

    let output = CFDataCreateMutable(nil, 0)!
    let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
    let properties: [CFString: Any] = [
        kCGImagePropertyOrientation: orientation,
        kCGImageDestinationLossyCompressionQuality: quality
    ]
    CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return output as Data
}

func sampleRGBPixel(
    in image: CGImage,
    xFromLeft: Int,
    yFromTop: Int
) -> (r: UInt8, g: UInt8, b: UInt8)? {
    guard (0..<image.width).contains(xFromLeft), (0..<image.height).contains(yFromTop),
          let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
        return nil
    }
    var rgba = [UInt8](repeating: 0, count: 4)
    guard let context = CGContext(
        data: &rgba,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }
    let yFromBottom = image.height - 1 - yFromTop
    context.draw(
        image,
        in: CGRect(x: -xFromLeft, y: -yFromBottom, width: image.width, height: image.height)
    )
    return (rgba[0], rgba[1], rgba[2])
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
    private(set) var payloadReadCount = 0

    func readOutcome(
        expectedChangeCount: Int,
        sourceApp: ClipboardSourceApp?,
        shouldIgnore: ([String]) -> Bool,
        shouldIgnoreSourceBundleID: (String) -> Bool
    ) -> PasteboardReadOutcome {
        guard changeCount == expectedChangeCount else {
            return .changeCountMismatch
        }
        let flattenedTypes = itemTypesValue.flatMap { $0 }
        if shouldIgnore(flattenedTypes) {
            return .ignored
        }
        payloadReadCount += 1
        var result = snapshot
        if result.sourceApp == nil {
            result.sourceApp = sourceApp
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
    var shouldSucceed: Bool
    private(set) var openedURLs: [URL] = []

    init(shouldSucceed: Bool = true) {
        self.shouldSucceed = shouldSucceed
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return shouldSucceed
    }
}

@MainActor
final class TestHotkeyRegistrar: HotkeyRegistrar {
    var registerStatuses: [OSStatus] = []
    var installStatus: OSStatus = noErr
    private(set) var registerRequests: [HotkeyDescriptor] = []
    private(set) var activeIDs: [UInt32] = []

    func installEventHandler(onPress: @escaping @Sendable (UInt32) -> Void) -> OSStatus {
        installStatus
    }

    func registerHotKey(descriptor: HotkeyDescriptor, id: UInt32) -> OSStatus {
        registerRequests.append(descriptor)
        let status = registerStatuses.isEmpty ? noErr : registerStatuses.removeFirst()
        if status == noErr {
            activeIDs.append(id)
        }
        return status
    }

    func unregisterHotKey(id: UInt32) {
        activeIDs.removeAll { $0 == id }
    }

    func removeEventHandler() {
        activeIDs.removeAll()
    }
}

@MainActor
final class TestLoginItemService: LoginItemServicing {
    var status: LoginItemController.Status
    var registerError: Error?
    var unregisterError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    init(status: LoginItemController.Status = .disabled) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        if let registerError {
            throw registerError
        }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError {
            throw unregisterError
        }
        status = .disabled
    }

    func openSystemSettings() {
        openSettingsCount += 1
    }
}

@MainActor
final class TestUpdateChecker: UpdateChecking {
    var canCheckForUpdates = true
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}

@MainActor
func makeKeyEvent(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags,
    characters: String = "",
    charactersIgnoringModifiers: String? = nil,
    windowNumber: Int = 0,
    isARepeat: Bool = false
) throws -> NSEvent {
    try XCTUnwrap(
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
            isARepeat: isARepeat,
            keyCode: keyCode
        )
    )
}

@MainActor
func requestKeyStatusForAnotherWindow() -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    return window
}

@MainActor
func waitForDeferredResignKeyDismissal() async throws {
    await Task.yield()
    try await Task.sleep(for: .milliseconds(25))
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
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


/// Blocks inside directory creation, which `HistoryStore` performs while holding its write lock.
final class BlockingDirectoryFileManager: FileManager {
    private let lock = NSLock()
    private let blocked = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)
    private var shouldBlock = false

    func blockNextCreation() {
        lock.withLock { shouldBlock = true }
    }

    func waitUntilBlocked() -> DispatchTimeoutResult {
        blocked.wait(timeout: .now() + 2)
    }

    func release() {
        released.signal()
    }

    override func createDirectory(
        at url: URL,
        withIntermediateDirectories createIntermediates: Bool,
        attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        let blocks = lock.withLock {
            defer { shouldBlock = false }
            return shouldBlock
        }
        if blocks {
            blocked.signal()
            _ = released.wait(timeout: .now() + 5)
        }
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }
}

/// Holds a HistoryStore hook until the test releases it, so async mutation ordering is deterministic.
final class MutationHookGate: @unchecked Sendable {
    private let lock = NSLock()
    private let releaseGate = DispatchSemaphore(value: 0)
    private var remainingBlocks: Int
    private var enteredCount = 0

    init(blockCount: Int = 1) {
        remainingBlocks = blockCount
    }

    var hasEntered: Bool {
        lock.withLock { enteredCount > 0 }
    }

    func enter() {
        let shouldBlock = lock.withLock { () -> Bool in
            enteredCount += 1
            if remainingBlocks > 0 {
                remainingBlocks -= 1
                return true
            }
            return false
        }
        if shouldBlock {
            _ = releaseGate.wait(timeout: .now() + 5)
        }
    }

    func waitUntilEntered() async {
        for _ in 0..<500 where !hasEntered {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func release() {
        releaseGate.signal()
    }
}

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
    }

    var value: Value {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }
}

func waitForTestSemaphore(_ semaphore: DispatchSemaphore, timeout: DispatchTime) -> DispatchTimeoutResult {
    semaphore.wait(timeout: timeout)
}
