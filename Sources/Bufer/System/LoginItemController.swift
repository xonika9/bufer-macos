import BuferCore
import Darwin
import Foundation
import ServiceManagement

@MainActor
protocol LoginItemServicing: AnyObject {
    var status: LoginItemController.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

@MainActor
final class LoginItemController {
    enum Status: Equatable {
        case disabled
        case enabled
        case requiresApproval
        case unavailable
    }

    private let service: any LoginItemServicing

    init(service: any LoginItemServicing = MainAppLoginItemService()) {
        self.service = service
    }

    var status: Status {
        service.status
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard status != .enabled else { return }
            try service.register()
        } else {
            guard status != .disabled else { return }
            try service.unregister()
        }
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}

@MainActor
protocol SystemLoginItemServicing: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

@MainActor
private final class SystemLoginItemService: SystemLoginItemServicing {
    private let service = SMAppService.mainApp

    var status: SMAppService.Status {
        service.status
    }

    func register() throws {
        try service.register()
    }

    func unregister() throws {
        try service.unregister()
    }
}

@MainActor
final class MainAppLoginItemService: LoginItemServicing {
    private let service: any SystemLoginItemServicing
    private let fallback: LaunchAgentLoginItemService?

    static func defaultLaunchAgentPlistURL(bundleIdentifier: String) -> URL {
        BuferConstants.realHomeDirectoryURL()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
    }

    convenience init(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) {
        let fallback: LaunchAgentLoginItemService?
        if let executableURL = bundle.executableURL,
           bundle.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/") {
            let identifier = bundle.bundleIdentifier ?? BuferConstants.appBundleIdentifier
            let plistURL = Self.defaultLaunchAgentPlistURL(bundleIdentifier: identifier)
            fallback = LaunchAgentLoginItemService(
                plistURL: plistURL,
                executableURL: executableURL,
                bundleIdentifier: identifier,
                fileManager: fileManager
            )
        } else {
            fallback = nil
        }
        self.init(service: SystemLoginItemService(), fallback: fallback)
    }

    init(
        service: any SystemLoginItemServicing,
        fallback: LaunchAgentLoginItemService?
    ) {
        self.service = service
        self.fallback = fallback
    }

    var status: LoginItemController.Status {
        switch service.status {
        case .notRegistered:
            fallback?.status == .enabled ? .enabled : .disabled
        case .enabled:
            .enabled
        case .requiresApproval:
            .requiresApproval
        case .notFound:
            fallback?.status ?? .unavailable
        @unknown default:
            .unavailable
        }
    }

    func register() throws {
        if service.status == .notFound {
            guard let fallback else {
                throw LoginItemError.applicationMustBeInstalled
            }
            try fallback.register()
        } else {
            try service.register()
        }
    }

    func unregister() throws {
        switch service.status {
        case .notFound, .notRegistered:
            try fallback?.unregister()
        case .enabled, .requiresApproval:
            try fallback?.unregister()
            try service.unregister()
        @unknown default:
            try fallback?.unregister()
            try service.unregister()
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
final class LaunchAgentLoginItemService: LoginItemServicing {
    private static let maxPlistByteCount = 65_536
    private static let expectedPlistKeys: Set<String> = [
        "Label",
        "ProgramArguments",
        "RunAtLoad",
        "LimitLoadToSessionType"
    ]

    private enum ExistingPlistState {
        case missing
        case owned
        case foreign
    }

    private enum DirectoryLookup {
        case opened(Int32)
        case missing
        case invalid(Int32)
    }

    private let plistURL: URL
    private let executableURL: URL
    private let bundleIdentifier: String

    init(
        plistURL: URL,
        executableURL: URL,
        bundleIdentifier: String,
        fileManager _: FileManager = .default
    ) {
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
    }

    var status: LoginItemController.Status {
        guard case .owned = inspectExistingPlist() else {
            return .disabled
        }
        return .enabled
    }

    private var directoryURL: URL {
        plistURL.deletingLastPathComponent()
    }

    private var plistFileName: String? {
        let name = plistURL.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            return nil
        }
        return name
    }

    private static func normalizedDirectoryPath(for directoryURL: URL) -> String? {
        var path = directoryURL.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        guard !path.isEmpty, path != "/" else {
            return nil
        }
        return path
    }

    private static func openDirectoryNoFollow(_ path: String) -> Int32 {
        var descriptor: Int32
        repeat {
            descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        return descriptor
    }

    private static func openDirectoryAtNoFollow(_ parentDescriptor: Int32, name: String) -> Int32 {
        var descriptor: Int32
        repeat {
            descriptor = openat(parentDescriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        return descriptor
    }

    private static func verifyDirectoryDescriptor(
        _ descriptor: Int32,
        requireCurrentUserOwnership: Bool
    ) -> Int32? {
        var directoryStat = stat()
        guard fstat(descriptor, &directoryStat) == 0 else {
            return errno
        }
        guard (directoryStat.st_mode & S_IFMT) == S_IFDIR else {
            return ENOTDIR
        }
        if requireCurrentUserOwnership, directoryStat.st_uid != getuid() {
            return EACCES
        }
        return nil
    }

    private func openVerifiedExistingDirectory() -> DirectoryLookup {
        guard let path = Self.normalizedDirectoryPath(for: directoryURL) else {
            return .invalid(EINVAL)
        }

        let descriptor = Self.openDirectoryNoFollow(path)
        guard descriptor >= 0 else {
            let code = errno
            return code == ENOENT ? .missing : .invalid(code)
        }

        if let errorCode = Self.verifyDirectoryDescriptor(descriptor, requireCurrentUserOwnership: true) {
            close(descriptor)
            return .invalid(errorCode)
        }

        return .opened(descriptor)
    }

    private func openOrCreateVerifiedDirectory() throws -> Int32 {
        guard let targetPath = Self.normalizedDirectoryPath(for: directoryURL) else {
            throw POSIXError(.EINVAL)
        }

        let directDescriptor = Self.openDirectoryNoFollow(targetPath)
        if directDescriptor >= 0 {
            if let errorCode = Self.verifyDirectoryDescriptor(
                directDescriptor,
                requireCurrentUserOwnership: true
            ) {
                close(directDescriptor)
                throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EACCES)
            }
            return directDescriptor
        }

        let initialError = errno
        guard initialError == ENOENT else {
            throw POSIXError(POSIXErrorCode(rawValue: initialError) ?? .EACCES)
        }

        // Walk upward with O_NOFOLLOW to anchor on the deepest existing real directory,
        // then create missing components via mkdirat/openat without following symlinks.
        var missingComponents: [String] = []
        var ancestorURL = URL(fileURLWithPath: targetPath, isDirectory: true)
        var currentDescriptor: Int32 = -1

        while true {
            let component = ancestorURL.lastPathComponent
            let parentURL = ancestorURL.deletingLastPathComponent()
            guard !component.isEmpty, component != "/", parentURL.path != ancestorURL.path else {
                throw POSIXError(.ENOENT)
            }
            missingComponents.append(component)
            ancestorURL = parentURL

            let candidatePath = Self.normalizedDirectoryPath(for: ancestorURL) ?? "/"
            let descriptor = Self.openDirectoryNoFollow(candidatePath)
            if descriptor >= 0 {
                if let errorCode = Self.verifyDirectoryDescriptor(
                    descriptor,
                    requireCurrentUserOwnership: false
                ) {
                    close(descriptor)
                    throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EACCES)
                }
                currentDescriptor = descriptor
                break
            }

            let errorCode = errno
            if errorCode != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EACCES)
            }
            if candidatePath == "/" {
                throw POSIXError(.ENOENT)
            }
        }

        for (index, component) in missingComponents.reversed().enumerated() {
            let isLeaf = index == missingComponents.count - 1
            let mode: mode_t = isLeaf ? 0o700 : 0o755
            if mkdirat(currentDescriptor, component, mode) != 0 {
                let createError = errno
                if createError != EEXIST {
                    close(currentDescriptor)
                    throw POSIXError(POSIXErrorCode(rawValue: createError) ?? .EIO)
                }
            }

            let nextDescriptor = Self.openDirectoryAtNoFollow(currentDescriptor, name: component)
            let openError = errno
            close(currentDescriptor)
            guard nextDescriptor >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: openError) ?? .EACCES)
            }

            if let verifyError = Self.verifyDirectoryDescriptor(
                nextDescriptor,
                requireCurrentUserOwnership: isLeaf
            ) {
                close(nextDescriptor)
                throw POSIXError(POSIXErrorCode(rawValue: verifyError) ?? .EACCES)
            }
            currentDescriptor = nextDescriptor
        }

        return currentDescriptor
    }

    private func inspectExistingPlist() -> ExistingPlistState {
        guard let fileName = plistFileName else {
            return .foreign
        }
        switch openVerifiedExistingDirectory() {
        case .missing:
            return .missing
        case .invalid:
            return .foreign
        case let .opened(directoryDescriptor):
            defer { close(directoryDescriptor) }
            return inspectExistingPlist(in: directoryDescriptor, fileName: fileName)
        }
    }

    private func inspectExistingPlist(
        in directoryDescriptor: Int32,
        fileName: String
    ) -> ExistingPlistState {
        var descriptor: Int32
        repeat {
            descriptor = openat(
                directoryDescriptor,
                fileName,
                O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            )
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else {
            return errno == ENOENT ? .missing : .foreign
        }
        defer {
            close(descriptor)
        }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid(),
              fileStat.st_size > 0,
              fileStat.st_size <= Self.maxPlistByteCount else {
            return .foreign
        }

        var data = Data()
        data.reserveCapacity(Int(fileStat.st_size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = read(descriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                if data.count + bytesRead > Self.maxPlistByteCount {
                    return .foreign
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .foreign
            }
        }

        return isOwnedPlistData(data) ? .owned : .foreign
    }

    private func isOwnedPlistData(_ data: Data) -> Bool {
        guard let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  format: nil
              ) as? [String: Any],
              Set(plist.keys) == Self.expectedPlistKeys,
              plist["Label"] as? String == bundleIdentifier,
              plist["ProgramArguments"] as? [String] == [executableURL.path],
              Self.isBooleanTrue(plist["RunAtLoad"]),
              plist["LimitLoadToSessionType"] as? String == "Aqua" else {
            return false
        }
        return true
    }

    private static func isBooleanTrue(_ value: Any?) -> Bool {
        guard let value else { return false }
        let cfValue = value as CFTypeRef
        return CFGetTypeID(cfValue) == CFBooleanGetTypeID() && (value as? Bool) == true
    }

    func register() throws {
        guard let fileName = plistFileName else {
            throw POSIXError(.EINVAL)
        }

        let definition: [String: Any] = [
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: definition,
            format: .xml,
            options: 0
        )

        let directoryDescriptor = try openOrCreateVerifiedDirectory()
        defer { close(directoryDescriptor) }

        switch inspectExistingPlist(in: directoryDescriptor, fileName: fileName) {
        case .missing, .owned:
            break
        case .foreign:
            throw LoginItemError.foreignLaunchAgent
        }

        let tempName = ".\(fileName).\(UUID().uuidString).tmp"
        var descriptor: Int32
        repeat {
            descriptor = openat(
                directoryDescriptor,
                tempName,
                O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                0o600
            )
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var shouldRemoveTemp = true
        defer {
            if shouldRemoveTemp {
                unlinkat(directoryDescriptor, tempName, 0)
            }
        }

        var writeError: Int32?
        if fchmod(descriptor, 0o600) != 0 {
            writeError = errno
        } else if !BuferConstants.writeAll(data, to: descriptor) {
            writeError = errno
        }
        if close(descriptor) != 0, writeError == nil {
            writeError = errno
        }
        if let writeError {
            throw POSIXError(POSIXErrorCode(rawValue: writeError) ?? .EIO)
        }

        guard renameat(directoryDescriptor, tempName, directoryDescriptor, fileName) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        shouldRemoveTemp = false
    }

    func unregister() throws {
        guard let fileName = plistFileName else {
            throw POSIXError(.EINVAL)
        }

        switch openVerifiedExistingDirectory() {
        case .missing:
            return
        case let .invalid(code):
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EACCES)
        case let .opened(directoryDescriptor):
            defer { close(directoryDescriptor) }
            guard case .owned = inspectExistingPlist(in: directoryDescriptor, fileName: fileName) else {
                return
            }
            if unlinkat(directoryDescriptor, fileName, 0) != 0 && errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

enum LoginItemError: Error, Equatable, Sendable, LocalizedError {
    case applicationMustBeInstalled
    case foreignLaunchAgent

    var errorDescription: String? {
        switch self {
        case .applicationMustBeInstalled:
            appLocalized(
                "loginItem.error.applicationMustBeInstalled",
                fallback: "Move Bufer to the Applications folder and open it from there."
            )
        case .foreignLaunchAgent:
            appLocalized(
                "loginItem.error.foreignLaunchAgent",
                fallback: "The login item file is already owned by another application."
            )
        }
    }
}
