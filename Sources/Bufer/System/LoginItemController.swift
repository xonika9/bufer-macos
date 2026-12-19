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

    convenience init(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) {
        let fallback: LaunchAgentLoginItemService?
        if let executableURL = bundle.executableURL,
           bundle.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/") {
            let identifier = bundle.bundleIdentifier ?? BuferConstants.appBundleIdentifier
            let plistURL = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
                .appendingPathComponent("\(identifier).plist")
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

    private let plistURL: URL
    private let executableURL: URL
    private let bundleIdentifier: String
    private let fileManager: FileManager

    init(
        plistURL: URL,
        executableURL: URL,
        bundleIdentifier: String,
        fileManager: FileManager = .default
    ) {
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.bundleIdentifier = bundleIdentifier
        self.fileManager = fileManager
    }

    var status: LoginItemController.Status {
        guard case .owned = inspectExistingPlist() else {
            return .disabled
        }
        return .enabled
    }

    private func inspectExistingPlist() -> ExistingPlistState {
        let descriptor = open(plistURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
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
        switch inspectExistingPlist() {
        case .missing, .owned:
            break
        case .foreign:
            throw LoginItemError.foreignLaunchAgent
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
        let directory = plistURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let tempURL = directory.appendingPathComponent(
            ".\(plistURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        let descriptor = open(
            tempURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            0o600
        )
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var shouldRemoveTemp = true
        defer {
            if shouldRemoveTemp {
                unlink(tempURL.path)
            }
        }

        let writeSucceeded = fchmod(descriptor, 0o600) == 0 && Self.writeAll(data, to: descriptor)
        let writeErrno = errno
        let closeResult = close(descriptor)
        let closeErrno = errno
        guard writeSucceeded else {
            throw POSIXError(POSIXErrorCode(rawValue: writeErrno) ?? .EIO)
        }
        guard closeResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: closeErrno) ?? .EIO)
        }

        guard rename(tempURL.path, plistURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        shouldRemoveTemp = false
    }

    func unregister() throws {
        guard case .owned = inspectExistingPlist() else {
            return
        }
        if unlink(plistURL.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return rawBuffer.isEmpty
            }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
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
