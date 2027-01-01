import AppKit
import BuferCore
import Darwin
import Foundation

/// Whole-file advisory lock used to claim the right to be the running copy of
/// the application. The kernel drops the lock when the owning process dies, so
/// a crash never leaves a stale claim that has to be cleaned up by hand.
final class InstanceLock {
    enum Failure: Error, Equatable {
        case unavailableLockFile
    }

    static let maxAcquireAttempts = 8

    private let url: URL
    private let fileManager: FileManager
    private let expectedOwnerUID: uid_t
    private let flockOperation: @Sendable (Int32, Int32) -> Int32
    private var descriptor: Int32 = -1

    init(
        url: URL,
        fileManager: FileManager = .default,
        expectedOwnerUID: uid_t = getuid(),
        flockOperation: @escaping @Sendable (Int32, Int32) -> Int32 = { descriptor, operation in
            flock(descriptor, operation)
        }
    ) {
        self.url = url
        self.fileManager = fileManager
        self.expectedOwnerUID = expectedOwnerUID
        self.flockOperation = flockOperation
    }

    deinit {
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    var isHeld: Bool {
        descriptor >= 0
    }

    func acquire() throws -> Bool {
        guard descriptor < 0 else {
            return true
        }

        let directoryDescriptor: Int32
        do {
            directoryDescriptor = try BuferConstants.openOrCreatePrivateDirectory(
                at: url.deletingLastPathComponent(),
                fileManager: fileManager
            )
        } catch {
            throw Failure.unavailableLockFile
        }
        defer { close(directoryDescriptor) }

        let fileName = url.lastPathComponent
        guard BuferPrivateStorage.isPlainFileName(fileName) else {
            throw Failure.unavailableLockFile
        }

        for _ in 0..<Self.maxAcquireAttempts {
            let opened = BuferPrivateStorage.retryOnEINTR {
                openat(
                    directoryDescriptor,
                    fileName,
                    O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
                    0o600
                )
            }

            guard opened >= 0 else {
                throw Failure.unavailableLockFile
            }

            var fileStat = stat()
            guard fstat(opened, &fileStat) == 0,
                  (fileStat.st_mode & S_IFMT) == S_IFREG,
                  fileStat.st_uid == expectedOwnerUID else {
                close(opened)
                throw Failure.unavailableLockFile
            }

            if (fileStat.st_mode & 0o7777) != 0o600 {
                guard BuferPrivateStorage.retryOnEINTR({ fchmod(opened, 0o600) }) == 0 else {
                    close(opened)
                    throw Failure.unavailableLockFile
                }
            }

            var locked: Int32
            repeat {
                locked = flockOperation(opened, LOCK_EX | LOCK_NB)
            } while locked != 0 && errno == EINTR

            if locked != 0 {
                let error = errno
                close(opened)
                guard error == EWOULDBLOCK else {
                    throw Failure.unavailableLockFile
                }
                return false
            }

            // Re-verify the path still resolves to the locked inode so an unlink/replace
            // between `openat` and `flock` cannot leave two instances holding distinct inodes.
            var pathStat = stat()
            let statResult = BuferPrivateStorage.retryOnEINTR {
                fstatat(directoryDescriptor, fileName, &pathStat, AT_SYMLINK_NOFOLLOW)
            }

            if statResult == 0 {
                if (pathStat.st_mode & S_IFMT) == S_IFREG,
                   pathStat.st_dev == fileStat.st_dev,
                   pathStat.st_ino == fileStat.st_ino {
                    descriptor = opened
                    return true
                }
                close(opened)
                continue
            }

            let statError = errno
            close(opened)
            if statError == ENOENT {
                continue
            }
            throw Failure.unavailableLockFile
        }

        throw Failure.unavailableLockFile
    }

    func release() {
        guard descriptor >= 0 else {
            return
        }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}

enum InstanceIdentity {
    static let fallbackBundleIdentifier = BuferConstants.appBundleIdentifier

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? fallbackBundleIdentifier
    }

    static func lockURL(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        BuferConstants.supportDirectoryURL(environment: environment)
            .appendingPathComponent("\(bundleIdentifier).instance.lock", isDirectory: false)
    }

    static func activationNotificationName(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Notification.Name {
        let supportPath = canonicalSupportPath(
            for: BuferConstants.supportDirectoryURL(environment: environment)
        )
        let digest = BuferHashing.sha256Hex(supportPath)
        let suffix = String(digest.prefix(16))
        return Notification.Name("\(bundleIdentifier).activateRunningInstance.\(suffix)")
    }

    private static func canonicalSupportPath(for url: URL) -> String {
        let fileManager = FileManager.default
        var current = url.standardizedFileURL
        var missingComponents: [String] = []
        while current.path != "/" && !fileManager.fileExists(atPath: current.path) {
            missingComponents.append(current.lastPathComponent)
            current.deleteLastPathComponent()
        }
        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for component in missingComponents.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }
}

protocol InstanceNotificationCenter: AnyObject {
    func addObserver(
        forName name: Notification.Name?,
        object: Any?,
        queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol
    func removeObserver(_ observer: Any)
    func postNotificationName(
        _ name: Notification.Name,
        object: String?,
        userInfo: [AnyHashable: Any]?,
        deliverImmediately: Bool
    )
}

extension DistributedNotificationCenter: InstanceNotificationCenter {}

protocol InstanceActivationChannel: AnyObject {
    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void)
    func postActivationRequest()
}

final class DistributedActivationChannel: InstanceActivationChannel {
    private let name: Notification.Name
    private let center: any InstanceNotificationCenter
    private var observer: (any NSObjectProtocol)?

    init(
        name: Notification.Name,
        center: any InstanceNotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.name = name
        self.center = center
    }

    deinit {
        if let observer {
            center.removeObserver(observer)
        }
    }

    func observeActivationRequests(_ handler: @escaping @Sendable () -> Void) {
        if let existingObserver = observer {
            center.removeObserver(existingObserver)
            observer = nil
        }
        observer = center.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { _ in
            handler()
        }
    }

    func postActivationRequest() {
        center.postNotificationName(
            name,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

@MainActor
final class SingleInstanceGate {
    enum Claim: Equatable {
        case primary
        case secondary
        case failed
    }

    /// A copy that loses the race may reach the notification bus before the
    /// winner has finished subscribing, so the request is repeated over a short
    /// window. Showing the window twice is harmless; missing it is not.
    static let activationAttempts = 4
    static let activationRetryDelay: Duration = .milliseconds(120)

    static let shared = SingleInstanceGate(
        bundleIdentifier: InstanceIdentity.bundleIdentifier
    )

    private let lock: InstanceLock
    private let channel: any InstanceActivationChannel
    private let sleep: @Sendable (Duration) -> Void

    private(set) var claim: Claim?
    private var pendingActivationRequest = false

    var onActivationRequest: (() -> Void)? {
        didSet {
            guard let handler = onActivationRequest,
                  pendingActivationRequest else {
                return
            }
            pendingActivationRequest = false
            handler()
        }
    }

    convenience init(
        bundleIdentifier: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let name = InstanceIdentity.activationNotificationName(
            bundleIdentifier: bundleIdentifier,
            environment: environment
        )
        self.init(
            lock: InstanceLock(
                url: InstanceIdentity.lockURL(
                    bundleIdentifier: bundleIdentifier,
                    environment: environment
                )
            ),
            channel: DistributedActivationChannel(name: name)
        )
    }

    nonisolated static func sleepWithEINTRRetry(
        _ duration: Duration,
        nanosleepOperation: (UnsafePointer<timespec>, UnsafeMutablePointer<timespec>?) -> Int32 = Darwin.nanosleep
    ) {
        guard duration > .zero else {
            return
        }
        let (seconds, attoseconds) = duration.components
        var request = timespec(
            tv_sec: Int(seconds),
            tv_nsec: Int(attoseconds / 1_000_000_000)
        )
        guard request.tv_sec > 0 || request.tv_nsec > 0 else {
            return
        }
        var remaining = timespec()
        while nanosleepOperation(&request, &remaining) == -1 && errno == EINTR {
            request = remaining
            remaining = timespec()
        }
    }

    init(
        lock: InstanceLock,
        channel: any InstanceActivationChannel,
        sleep: @escaping @Sendable (Duration) -> Void = { duration in
            SingleInstanceGate.sleepWithEINTRRetry(duration)
        }
    ) {
        self.lock = lock
        self.channel = channel
        self.sleep = sleep
    }

    @discardableResult
    func claimSession() -> Claim {
        if let claim {
            return claim
        }

        let acquired: Bool
        do {
            acquired = try lock.acquire()
        } catch {
            claim = .failed
            return .failed
        }

        guard acquired else {
            requestActivationOfRunningInstance()
            claim = .secondary
            return .secondary
        }

        channel.observeActivationRequests { [weak self] in
            MainActor.assumeIsolated {
                self?.handleActivationRequest()
            }
        }
        claim = .primary
        return .primary
    }

    /// Explains a fatal `.failed` claim before the process exits. An explicit data directory
    /// means an automated run, where a modal alert would hang the process.
    static func presentStorageUnavailableAlertIfInteractive(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        presenter: @MainActor (_ title: String, _ message: String) -> Void = runStorageUnavailableAlert
    ) {
        guard (environment[BuferConstants.dataDirectoryEnvironmentKey] ?? "").isEmpty else {
            return
        }
        presenter(
            BuferLocalization.localized(
                "launch.storageUnavailable.title",
                bundle: bundle,
                value: "Couldn't launch Bufer"
            ),
            BuferLocalization.localized(
                "launch.storageUnavailable.message",
                bundle: bundle,
                value: "The data folder isn't accessible. Check its permissions and free disk space, then open Bufer again."
            )
        )
    }

    private static func runStorageUnavailableAlert(title: String, message: String) {
        let application = NSApplication.shared
        _ = application.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = message
        application.activate(ignoringOtherApps: true)
        alert.window.level = .modalPanel
        alert.runModal()
    }

    private func handleActivationRequest() {
        guard let onActivationRequest else {
            pendingActivationRequest = true
            return
        }
        onActivationRequest()
    }

    private func requestActivationOfRunningInstance() {
        for attempt in 0..<Self.activationAttempts {
            if attempt > 0 {
                sleep(Self.activationRetryDelay)
            }
            channel.postActivationRequest()
        }
    }
}
