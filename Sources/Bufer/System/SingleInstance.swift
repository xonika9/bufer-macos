import Darwin
import BuferCore
import Foundation

/// Whole-file advisory lock used to claim the right to be the running copy of
/// the application. The kernel drops the lock when the owning process dies, so
/// a crash never leaves a stale claim that has to be cleaned up by hand.
final class InstanceLock {
    enum Failure: Error, Equatable {
        case unavailableLockFile
    }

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

    /// Returns `true` when this lock now owns the file, `false` when another
    /// live owner already holds it.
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
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw Failure.unavailableLockFile
        }

        var opened: Int32
        repeat {
            opened = openat(
                directoryDescriptor,
                fileName,
                O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
                0o600
            )
        } while opened < 0 && errno == EINTR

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
            guard fchmod(opened, 0o600) == 0 else {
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

        descriptor = opened
        return true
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
        let supportPath = BuferConstants.supportDirectoryURL(environment: environment)
            .standardizedFileURL.path
        let digest = ContentClassifier.hashString(supportPath)
        let suffix = String(digest.prefix(16))
        return Notification.Name("\(bundleIdentifier).activateRunningInstance.\(suffix)")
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

/// Message channel between a copy that is starting up and the copy that is
/// already running. Extracted as a protocol so the decision logic can be
/// exercised without touching the real per-session notification bus.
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

/// Decides whether this copy of the application may continue starting up.
@MainActor
final class SingleInstanceGate {
    enum Claim: Equatable {
        /// This copy owns the session and must finish starting up.
        case primary
        /// Another copy owns the session; this one has asked it to come
        /// forward and must exit before it creates any working components.
        case secondary
        /// The lock could not be used at all; this copy must exit with an
        /// error without touching the notification channel or another path.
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

    /// Called on the running copy when another copy asks it to come forward.
    /// A request that arrives before a handler is attached is remembered and
    /// delivered once, so a secondary copy starting during launch is not lost.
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

    init(
        lock: InstanceLock,
        channel: any InstanceActivationChannel,
        sleep: @escaping @Sendable (Duration) -> Void = { duration in
            let nanoseconds = duration.components.seconds * 1_000_000_000
                + duration.components.attoseconds / 1_000_000_000
            var request = timespec(
                tv_sec: Int(nanoseconds / 1_000_000_000),
                tv_nsec: Int(nanoseconds % 1_000_000_000)
            )
            nanosleep(&request, nil)
        }
    ) {
        self.lock = lock
        self.channel = channel
        self.sleep = sleep
    }

    /// Claims the session. On `.secondary` the caller must terminate without
    /// creating a status item, observers or network clients.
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
