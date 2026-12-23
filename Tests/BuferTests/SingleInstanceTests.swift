import BuferCore
import Darwin
import Foundation
import XCTest
@testable import Bufer

final class InstanceLockTests: XCTestCase {
    func testSecondClaimIsRefusedWhileFirstIsHeldAndLockPermissionsArePrivate() throws {
        let root = try makeTestDirectory(prefix: "BuferLock")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("Bufer", isDirectory: true)
            .appendingPathComponent("instance.lock", isDirectory: false)

        let first = InstanceLock(url: lockURL)
        let second = InstanceLock(url: lockURL)

        XCTAssertTrue(try first.acquire())
        let lockStat = try lstatItem(at: lockURL)
        XCTAssertEqual(lockStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(lockStat.st_mode & 0o7777, 0o600)
        XCTAssertEqual(posixPermissions(at: lockURL.deletingLastPathComponent()), 0o700)

        XCTAssertFalse(try second.acquire())
        XCTAssertTrue(first.isHeld)
        XCTAssertFalse(second.isHeld)

        first.release()
        XCTAssertTrue(try second.acquire())
        second.release()
    }

    func testFlockFailureIsReportedAsAnErrorRatherThanContention() throws {
        let root = try makeTestDirectory(prefix: "BuferLockError")
        defer { removeTestDirectory(root) }
        let lock = InstanceLock(url: root.appendingPathComponent("instance.lock")) { _, _ in
            errno = EIO
            return -1
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)
    }

    func testFlockRetriesOnEINTR() throws {
        let root = try makeTestDirectory(prefix: "BuferLockEINTR")
        defer { removeTestDirectory(root) }
        let attempts = LockedCounter()
        let lock = InstanceLock(url: root.appendingPathComponent("instance.lock")) { descriptor, operation in
            if attempts.increment() <= 2 {
                errno = EINTR
                return -1
            }
            return flock(descriptor, operation)
        }

        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }
        XCTAssertEqual(attempts.count, 3)
    }

    func testSymlinkLockPathIsRejectedWithoutTouchingTarget() throws {
        let root = try makeTestDirectory(prefix: "BuferLockSymlink")
        defer { removeTestDirectory(root) }
        let target = root.appendingPathComponent("target")
        let lockURL = root.appendingPathComponent("instance.lock")
        try FileManager.default.createSymbolicLink(at: lockURL, withDestinationURL: target)

        let lock = InstanceLock(url: lockURL)
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertFalse(lock.isHeld)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testFIFOLockPathIsRejectedWithoutChangingPermissions() throws {
        let root = try makeTestDirectory(prefix: "BuferLockFIFO")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        XCTAssertEqual(mkfifo(lockURL.path, 0o644), 0)
        XCTAssertEqual(chmod(lockURL.path, 0o644), 0)

        let lock = InstanceLock(url: lockURL) { _, _ in
            XCTFail("flock must not be called on a FIFO")
            return 0
        }
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        let stat = try lstatItem(at: lockURL)
        XCTAssertEqual(stat.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(stat.st_mode & 0o7777, 0o644)
    }

    func testForeignOwnedLockFileIsRejectedWithoutChangingPermissions() throws {
        let root = try makeTestDirectory(prefix: "BuferLockForeign")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        try Data().write(to: lockURL)
        XCTAssertEqual(chmod(lockURL.path, 0o644), 0)

        let lock = InstanceLock(url: lockURL, expectedOwnerUID: getuid() &+ 1) { _, _ in
            XCTFail("flock must not be called on a foreign-owned file")
            return 0
        }
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        let stat = try lstatItem(at: lockURL)
        XCTAssertEqual(stat.st_mode & 0o7777, 0o644)
    }

    func testOwnedLockFileTightensPermissionsTo0600WithoutChangingInode() throws {
        let root = try makeTestDirectory(prefix: "BuferLockTighten")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        try Data().write(to: lockURL)
        XCTAssertEqual(chmod(lockURL.path, 0o644), 0)
        let before = try lstatItem(at: lockURL)

        let lock = InstanceLock(url: lockURL)
        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }
        let after = try lstatItem(at: lockURL)
        XCTAssertEqual(after.st_ino, before.st_ino)
        XCTAssertEqual(after.st_mode & 0o7777, 0o600)
    }

    func testSymlinkSupportDirectoryIsRejectedWithoutTouchingTarget() throws {
        let root = try makeTestDirectory(prefix: "BuferLockDirLink")
        defer { removeTestDirectory(root) }
        let victim = root.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: victim.path)
        let supportLink = root.appendingPathComponent("Bufer", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: supportLink, withDestinationURL: victim)

        let lock = InstanceLock(url: supportLink.appendingPathComponent("instance.lock"))
        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertEqual(posixPermissions(at: victim), 0o755)
        XCTAssertTrue((try? FileManager.default.contentsOfDirectory(atPath: victim.path).isEmpty) ?? false)
    }

    func testAcquireRetriesWhenLockFileIsUnlinkedAndRecreatedDuringFlock() throws {
        let root = try makeTestDirectory(prefix: "BuferLockUnlinkRetry")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        let attempts = LockedCounter()

        let lock = InstanceLock(url: lockURL) { descriptor, operation in
            if attempts.increment() == 1 {
                _ = unlink(lockURL.path)
                try? Data().write(to: lockURL)
            }
            return flock(descriptor, operation)
        }

        XCTAssertTrue(try lock.acquire())
        defer { lock.release() }
        XCTAssertEqual(attempts.count, 2)
        XCTAssertTrue(lock.isHeld)

        let rival = InstanceLock(url: lockURL)
        XCTAssertFalse(
            try rival.acquire(),
            "The first lock must hold the live on-disk inode, not the unlinked orphan"
        )
        XCTAssertFalse(rival.isHeld)
    }

    func testAcquirePreventsSplitBrainWhenRivalReplacesAndLocksFileDuringFlock() throws {
        let root = try makeTestDirectory(prefix: "BuferLockSplitBrain")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        let attempts = LockedCounter()
        let rivalBox = UncheckedBox(InstanceLock(url: lockURL))
        defer { rivalBox.value.release() }

        let first = InstanceLock(url: lockURL) { descriptor, operation in
            if attempts.increment() == 1 {
                _ = unlink(lockURL.path)
                XCTAssertTrue((try? rivalBox.value.acquire()) == true)
            }
            return flock(descriptor, operation)
        }

        XCTAssertFalse(try first.acquire())
        XCTAssertEqual(attempts.count, 2)
        XCTAssertFalse(first.isHeld)
        XCTAssertTrue(rivalBox.value.isHeld)
    }

    func testAcquireThrowsAfterBoundedRetriesOnPersistentUnlinkRace() throws {
        let root = try makeTestDirectory(prefix: "BuferLockPersistentRace")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        let attempts = LockedCounter()

        let lock = InstanceLock(url: lockURL) { descriptor, operation in
            _ = attempts.increment()
            _ = unlink(lockURL.path)
            return flock(descriptor, operation)
        }

        XCTAssertThrowsError(try lock.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .unavailableLockFile)
        }
        XCTAssertEqual(attempts.count, InstanceLock.maxAcquireAttempts)
        XCTAssertFalse(lock.isHeld)
    }

    private func lstatItem(at url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return info
    }
}

final class InstanceIdentityTests: XCTestCase {
    func testLockLocationIsScopedToBundleAndSupportDirectoryOverride() throws {
        let root = try makeTestDirectory(prefix: "BuferIdentity")
        defer { removeTestDirectory(root) }
        let environment = [BuferConstants.dataDirectoryEnvironmentKey: root.path]

        let first = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: environment
        )
        let other = InstanceIdentity.lockURL(
            bundleIdentifier: "dev.gotacat.Other",
            environment: environment
        )
        XCTAssertEqual(first, root.appendingPathComponent("dev.gotacat.Bufer.instance.lock"))
        XCTAssertNotEqual(first, other)
        XCTAssertEqual(InstanceIdentity.fallbackBundleIdentifier, "dev.gotacat.Bufer")
        let notificationName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer"
        )
        let prefix = "dev.gotacat.Bufer.activateRunningInstance."
        XCTAssertTrue(notificationName.rawValue.hasPrefix(prefix))
        let suffix = String(notificationName.rawValue.dropFirst(prefix.count))
        XCTAssertEqual(suffix.count, 16)
        XCTAssertTrue(suffix.allSatisfy { $0.isHexDigit })
    }

    func testActivationNotificationNameIsScopedToDataDirectory() throws {
        let firstRoot = try makeTestDirectory(prefix: "BuferIdentityA")
        let secondRoot = try makeTestDirectory(prefix: "BuferIdentityB")
        defer {
            removeTestDirectory(firstRoot)
            removeTestDirectory(secondRoot)
        }
        let environmentA = [BuferConstants.dataDirectoryEnvironmentKey: firstRoot.path]
        let environmentAEquivalent = [
            BuferConstants.dataDirectoryEnvironmentKey: firstRoot.standardizedFileURL.path
        ]
        let environmentB = [BuferConstants.dataDirectoryEnvironmentKey: secondRoot.path]

        let nameA = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: environmentA
        )
        let nameAEquivalent = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: environmentAEquivalent
        )
        let nameB = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: environmentB
        )

        XCTAssertEqual(nameA, nameAEquivalent)
        XCTAssertNotEqual(nameA, nameB)
    }

    func testActivationNotificationNameCanonicalizesSymlinkedAndRealPaths() throws {
        let root = try makeTestDirectory(prefix: "BuferIdentitySymlink")
        defer { removeTestDirectory(root) }
        let realDirectory = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        let symlinkDirectory = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDirectory, withDestinationURL: realDirectory)

        let realName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: [BuferConstants.dataDirectoryEnvironmentKey: realDirectory.path]
        )
        let symlinkName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: [BuferConstants.dataDirectoryEnvironmentKey: symlinkDirectory.path]
        )
        XCTAssertEqual(realName, symlinkName)

        let realPendingLeaf = realDirectory.appendingPathComponent("pending", isDirectory: true)
        let symlinkPendingLeaf = symlinkDirectory.appendingPathComponent("pending", isDirectory: true)
        let realPendingName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: [BuferConstants.dataDirectoryEnvironmentKey: realPendingLeaf.path]
        )
        let symlinkPendingName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: [BuferConstants.dataDirectoryEnvironmentKey: symlinkPendingLeaf.path]
        )
        XCTAssertEqual(realPendingName, symlinkPendingName)

        let uniqueLeaf = "BuferTmpAlias-\(UUID().uuidString)"
        let tmpName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: [BuferConstants.dataDirectoryEnvironmentKey: "/tmp/\(uniqueLeaf)"]
        )
        let privateTmpName = InstanceIdentity.activationNotificationName(
            bundleIdentifier: "dev.gotacat.Bufer",
            environment: [BuferConstants.dataDirectoryEnvironmentKey: "/private/tmp/\(uniqueLeaf)"]
        )
        XCTAssertEqual(tmpName, privateTmpName)
    }
}

final class DistributedActivationChannelTests: XCTestCase {
    func testChannelPostsPayloadFreeNotificationAndDeliversToObserver() {
        let center = NotificationCenterSpy()
        let name = Notification.Name("dev.gotacat.Bufer.activateRunningInstance")
        let channel = DistributedActivationChannel(name: name, center: center)
        let received = LockedCounter()
        channel.observeActivationRequests { received.increment() }

        channel.postActivationRequest()
        XCTAssertEqual(center.posted.count, 1)
        let posted = center.posted[0]
        XCTAssertEqual(posted.name, name)
        XCTAssertNil(posted.object)
        XCTAssertNil(posted.userInfo)
        XCTAssertTrue(posted.deliverImmediately)
        XCTAssertEqual(received.count, 0)

        center.deliver(name)
        XCTAssertEqual(received.count, 1)
    }

    func testObserveActivationRequestsReplacesPriorObserverWithoutDuplicates() {
        let center = NotificationCenterSpy()
        let name = Notification.Name("dev.gotacat.Bufer.activateRunningInstance.replace")
        let firstReceived = LockedCounter()
        let secondReceived = LockedCounter()

        do {
            let channel = DistributedActivationChannel(name: name, center: center)
            channel.observeActivationRequests { firstReceived.increment() }
            XCTAssertEqual(center.activeObserverCount, 1)

            channel.observeActivationRequests { secondReceived.increment() }
            XCTAssertEqual(center.activeObserverCount, 1)

            center.deliver(name)
            XCTAssertEqual(firstReceived.count, 0)
            XCTAssertEqual(secondReceived.count, 1)
        }

        XCTAssertEqual(center.activeObserverCount, 0)
    }
}

@MainActor
final class SingleInstanceGateTests: XCTestCase {
    func testFirstCopyBecomesPrimaryAndReceivesBufferedActivationOnce() throws {
        let root = try makeTestDirectory(prefix: "BuferGatePrimary")
        defer { removeTestDirectory(root) }
        let channel = ActivationChannelSpy()
        let gate = makeGate(channel: channel, lockURL: root.appendingPathComponent("instance.lock"))

        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(gate.claimSession(), .primary)
        XCTAssertEqual(channel.observerCount, 1)
        XCTAssertEqual(channel.postedRequests, 0)

        channel.deliverActivation()
        channel.deliverActivation()
        channel.deliverActivation()

        var activations = 0
        gate.onActivationRequest = { activations += 1 }
        XCTAssertEqual(activations, 1)

        gate.onActivationRequest = { activations += 1 }
        XCTAssertEqual(activations, 1, "Re-attaching must not replay a buffered request")

        channel.deliverActivation()
        XCTAssertEqual(activations, 2)
    }

    func testSecondCopyRequestsActivationRepeatedlyAndDoesNotObserve() throws {
        let root = try makeTestDirectory(prefix: "BuferGateSecondary")
        defer { removeTestDirectory(root) }
        let lockURL = root.appendingPathComponent("instance.lock")
        let primaryChannel = ActivationChannelSpy()
        let primary = makeGate(channel: primaryChannel, lockURL: lockURL)
        XCTAssertEqual(primary.claimSession(), .primary)

        let secondaryChannel = ActivationChannelSpy()
        let sleeps = TestSleepRecorder()
        let secondary = makeGate(
            channel: secondaryChannel,
            lockURL: lockURL,
            sleep: { sleeps.record($0) }
        )
        XCTAssertEqual(secondary.claimSession(), .secondary)
        XCTAssertEqual(secondaryChannel.postedRequests, SingleInstanceGate.activationAttempts)
        XCTAssertEqual(
            sleeps.durations,
            Array(
                repeating: SingleInstanceGate.activationRetryDelay,
                count: SingleInstanceGate.activationAttempts - 1
            )
        )
        XCTAssertEqual(secondaryChannel.observerCount, 0)
    }

    func testLockFailureReturnsFailedWithoutPostingOrObserving() throws {
        let root = try makeTestDirectory(prefix: "BuferGateFailed")
        defer { removeTestDirectory(root) }
        let blocker = root.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let channel = ActivationChannelSpy()
        let gate = SingleInstanceGate(
            lock: InstanceLock(url: blocker.appendingPathComponent("instance.lock")),
            channel: channel,
            sleep: { _ in }
        )

        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(gate.claimSession(), .failed)
        XCTAssertEqual(channel.postedRequests, 0)
        XCTAssertEqual(channel.observerCount, 0)
    }

    @MainActor
    func testStorageAlertIsSkippedWhenDataDirectoryIsOverridden() {
        for value in ["/tmp/bufer-smoke", "relative-and-invalid"] {
            SingleInstanceGate.presentStorageUnavailableAlertIfInteractive(
                environment: [BuferConstants.dataDirectoryEnvironmentKey: value],
                presenter: { _, _ in XCTFail("Automated runs must not show a modal alert") }
            )
        }
    }

    @MainActor
    func testStorageAlertIsLocalizedAndPathFreeForInteractiveLaunch() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Bufer/Resources", isDirectory: true)
        var titles: Set<String> = []
        for language in ["ru", "en"] {
            let bundle = try XCTUnwrap(
                Bundle(url: resources.appendingPathComponent("\(language).lproj", isDirectory: true))
            )
            for environment in [[:], [BuferConstants.dataDirectoryEnvironmentKey: ""]] {
                var presented: [(title: String, message: String)] = []
                SingleInstanceGate.presentStorageUnavailableAlertIfInteractive(
                    environment: environment,
                    bundle: bundle,
                    presenter: { presented.append(($0, $1)) }
                )
                XCTAssertEqual(presented.count, 1)
                let alert = try XCTUnwrap(presented.first)
                titles.insert(alert.title)
                for text in [alert.title, alert.message] {
                    XCTAssertFalse(text.isEmpty)
                    XCTAssertFalse(text.hasPrefix("launch."), "Unresolved key: \(text)")
                    XCTAssertFalse(text.contains("/"))
                    XCTAssertFalse(text.contains("~"))
                    XCTAssertFalse(text.contains(NSUserName()))
                }
            }
        }
        XCTAssertEqual(titles.count, 2, "Each language must supply its own title")
    }

    func testSleepWithEINTRRetryResumesWithRemainingTime() {
        var recordedRequests: [(Int, Int)] = []
        let remainingPlan: [timespec] = [
            timespec(tv_sec: 0, tv_nsec: 150_000_000),
            timespec(tv_sec: 0, tv_nsec: 40_000_000)
        ]

        SingleInstanceGate.sleepWithEINTRRetry(.milliseconds(250)) { request, remaining in
            recordedRequests.append((request.pointee.tv_sec, request.pointee.tv_nsec))
            let callIndex = recordedRequests.count - 1
            if callIndex < remainingPlan.count {
                remaining?.pointee = remainingPlan[callIndex]
                errno = EINTR
                return -1
            }
            return 0
        }

        XCTAssertEqual(recordedRequests.count, 3)
        XCTAssertEqual(recordedRequests[0].0, 0)
        XCTAssertEqual(recordedRequests[0].1, 250_000_000)
        XCTAssertEqual(recordedRequests[1].0, 0)
        XCTAssertEqual(recordedRequests[1].1, 150_000_000)
        XCTAssertEqual(recordedRequests[2].0, 0)
        XCTAssertEqual(recordedRequests[2].1, 40_000_000)

        var zeroCalls = 0
        SingleInstanceGate.sleepWithEINTRRetry(.zero) { _, _ in
            zeroCalls += 1
            return 0
        }
        XCTAssertEqual(zeroCalls, 0)
    }
}

@MainActor
private func makeGate(
    channel: ActivationChannelSpy,
    lockURL: URL,
    sleep: @escaping @Sendable (Duration) -> Void = { _ in }
) -> SingleInstanceGate {
    SingleInstanceGate(
        lock: InstanceLock(url: lockURL),
        channel: channel,
        sleep: sleep
    )
}

private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) {
        self.value = value
    }
}

private final class ActivationChannelSpy: InstanceActivationChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [@Sendable () -> Void] = []
    private var posted = 0

    var observerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return handlers.count
    }

    var postedRequests: Int {
        lock.lock()
        defer { lock.unlock() }
        return posted
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        handlers.append(handler)
        lock.unlock()
    }

    func postActivationRequest() {
        lock.lock()
        posted += 1
        lock.unlock()
    }

    func deliverActivation() {
        lock.lock()
        let current = handlers
        lock.unlock()
        for handler in current {
            handler()
        }
    }
}

private final class NotificationCenterSpy: InstanceNotificationCenter, @unchecked Sendable {
    struct PostedNotification {
        let name: Notification.Name
        let object: String?
        let userInfo: [AnyHashable: Any]?
        let deliverImmediately: Bool
    }

    private final class Token: NSObject {}

    private let lock = NSLock()
    private var observers: [ObjectIdentifier: (Notification.Name?, @Sendable (Notification) -> Void)] = [:]
    private var postedNotifications: [PostedNotification] = []

    var posted: [PostedNotification] {
        lock.lock()
        defer { lock.unlock() }
        return postedNotifications
    }

    var activeObserverCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return observers.count
    }

    func addObserver(
        forName name: Notification.Name?,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        let token = Token()
        lock.lock()
        observers[ObjectIdentifier(token)] = (name, block)
        lock.unlock()
        return token
    }

    func removeObserver(_ observer: Any) {
        guard let token = observer as? Token else { return }
        lock.lock()
        observers.removeValue(forKey: ObjectIdentifier(token))
        lock.unlock()
    }

    func postNotificationName(
        _ name: Notification.Name,
        object: String?,
        userInfo: [AnyHashable: Any]?,
        deliverImmediately: Bool
    ) {
        lock.lock()
        postedNotifications.append(
            PostedNotification(
                name: name,
                object: object,
                userInfo: userInfo,
                deliverImmediately: deliverImmediately
            )
        )
        lock.unlock()
    }

    func deliver(_ name: Notification.Name) {
        lock.lock()
        let handlers = observers.values
            .filter { $0.0 == nil || $0.0 == name }
            .map { $0.1 }
        lock.unlock()
        let notification = Notification(name: name, object: nil, userInfo: nil)
        for handler in handlers {
            handler(notification)
        }
    }
}
