import Darwin
import Foundation
import ServiceManagement
import XCTest
@testable import Bufer

@MainActor
final class LoginItemControllerTests: XCTestCase {
    private let bundleIdentifier = "dev.gotacat.Bufer.test"

    private func makeService(
        in directory: URL,
        executablePath: String = "/Applications/Bufer.app/Contents/MacOS/Bufer"
    ) -> (service: LaunchAgentLoginItemService, plistURL: URL, executableURL: URL) {
        let plistURL = directory.appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
        let executableURL = URL(fileURLWithPath: executablePath)
        let service = LaunchAgentLoginItemService(
            plistURL: plistURL,
            executableURL: executableURL,
            bundleIdentifier: bundleIdentifier
        )
        return (service, plistURL, executableURL)
    }

    private func encodePlist(_ dictionary: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        )
    }

    private func assertForeignPlistPreserved(data: Data) throws {
        let directory = try makeTestDirectory(prefix: "BuferLoginItemForeign")
        defer { removeTestDirectory(directory) }
        let (service, plistURL, _) = makeService(in: directory)
        try data.write(to: plistURL, options: .atomic)

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        XCTAssertEqual(try Data(contentsOf: plistURL), data)

        try service.unregister()
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
        XCTAssertEqual(try Data(contentsOf: plistURL), data)
    }

    func testRegisterCreatesOwnedPlistWith0600AndUnregisterRemovesIt() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemValid")
        defer { removeTestDirectory(root) }
        let launchAgents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        let (service, plistURL, executableURL) = makeService(in: launchAgents)

        XCTAssertEqual(service.status, .disabled)
        try service.register()
        XCTAssertEqual(service.status, .enabled)

        var fileStat = stat()
        XCTAssertEqual(lstat(plistURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(fileStat.st_uid, getuid())
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600)

        let entries = try FileManager.default.contentsOfDirectory(atPath: launchAgents.path)
        XCTAssertEqual(entries, [plistURL.lastPathComponent])

        let writtenData = try Data(contentsOf: plistURL)
        let parsed = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: writtenData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(Set(parsed.keys), ["Label", "ProgramArguments", "RunAtLoad", "LimitLoadToSessionType"])
        XCTAssertEqual(parsed["Label"] as? String, bundleIdentifier)
        XCTAssertEqual(parsed["ProgramArguments"] as? [String], [executableURL.path])
        XCTAssertEqual(parsed["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(parsed["LimitLoadToSessionType"] as? String, "Aqua")

        try service.register()
        XCTAssertEqual(service.status, .enabled)
        XCTAssertEqual(lstat(plistURL.path, &fileStat), 0)
        XCTAssertEqual(fileStat.st_mode & 0o777, 0o600)

        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
        try service.unregister()
        XCTAssertEqual(service.status, .disabled)
    }

    func testForeignPlistVariantsArePreserved() throws {
        try assertForeignPlistPreserved(data: try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/usr/bin/env", "sh"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]))
        try assertForeignPlistPreserved(data: try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Bufer-Other.app/Contents/MacOS/Bufer"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]))
        try assertForeignPlistPreserved(data: try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Bufer.app/Contents/MacOS/Bufer", "--extra"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]))
        try assertForeignPlistPreserved(data: try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/Applications/Bufer.app/Contents/MacOS/Bufer"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "KeepAlive": true
        ]))
        try assertForeignPlistPreserved(data: Data("not a plist".utf8))
    }

    func testSymlinkDirectoryAndFIFOAtPlistPathAreRejectedAndPreserved() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemPaths")
        defer { removeTestDirectory(root) }

        // Symlink to a valid plist
        let symlinkDir = root.appendingPathComponent("Symlink", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkDir, withIntermediateDirectories: true)
        let (symlinkService, symlinkURL, executableURL) = makeService(in: symlinkDir)
        let targetURL = root.appendingPathComponent("target.plist")
        let targetData = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try targetData.write(to: targetURL, options: .atomic)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)
        XCTAssertEqual(symlinkService.status, .disabled)
        XCTAssertThrowsError(try symlinkService.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        try symlinkService.unregister()
        var linkStat = stat()
        XCTAssertEqual(lstat(symlinkURL.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(try Data(contentsOf: targetURL), targetData)

        // Directory with a nested sentinel
        let directoryCase = root.appendingPathComponent("Directory", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryCase, withIntermediateDirectories: true)
        let (directoryService, directoryURL, _) = makeService(in: directoryCase)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let sentinel = directoryURL.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: sentinel)
        XCTAssertEqual(directoryService.status, .disabled)
        XCTAssertThrowsError(try directoryService.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        try directoryService.unregister()
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))

        // Named pipe
        let fifoCase = root.appendingPathComponent("FIFO", isDirectory: true)
        try FileManager.default.createDirectory(at: fifoCase, withIntermediateDirectories: true)
        let (fifoService, fifoURL, _) = makeService(in: fifoCase)
        XCTAssertEqual(mkfifo(fifoURL.path, 0o600), 0)
        XCTAssertEqual(fifoService.status, .disabled)
        XCTAssertThrowsError(try fifoService.register()) { error in
            XCTAssertEqual(error as? LoginItemError, .foreignLaunchAgent)
        }
        try fifoService.unregister()
        var fifoStat = stat()
        XCTAssertEqual(lstat(fifoURL.path, &fifoStat), 0)
        XCTAssertEqual(fifoStat.st_mode & S_IFMT, S_IFIFO)
    }

    func testMainAppServiceUsesFallbackWhenSystemReportsNotFound() throws {
        let root = try makeTestDirectory(prefix: "BuferMainLoginItem")
        defer { removeTestDirectory(root) }
        let (fallback, plistURL, _) = makeService(in: root)
        let systemService = SystemLoginItemServiceStub(status: .notFound)
        let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)

        XCTAssertEqual(mainService.status, .disabled)
        try mainService.register()
        XCTAssertEqual(systemService.registerCount, 0)
        XCTAssertEqual(fallback.status, .enabled)

        try mainService.unregister()
        XCTAssertEqual(fallback.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testMainAppServicePreservesForeignFallbackWhenUnregisteringSystemService() throws {
        let root = try makeTestDirectory(prefix: "BuferMainLoginItemForeign")
        defer { removeTestDirectory(root) }
        let (fallback, plistURL, _) = makeService(in: root)
        let foreignData = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": ["/bin/echo", "foreign"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try foreignData.write(to: plistURL, options: .atomic)

        let systemService = SystemLoginItemServiceStub(status: .enabled)
        let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)
        try mainService.unregister()

        XCTAssertEqual(systemService.unregisterCount, 1)
        XCTAssertEqual(try Data(contentsOf: plistURL), foreignData)
    }

    func testLoginItemControllerDelegatesAndSkipsRedundantTransitions() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemController")
        defer { removeTestDirectory(root) }
        let (fallback, _, _) = makeService(in: root)
        let systemService = SystemLoginItemServiceStub(status: .notRegistered)
        let backing = LoginItemServiceSpy(status: .disabled)
        let controller = LoginItemController(service: backing)
        XCTAssertEqual(controller.status, .disabled)
        try controller.setEnabled(false)
        XCTAssertEqual(backing.registerCount, 0)
        XCTAssertEqual(backing.unregisterCount, 0)

        try controller.setEnabled(true)
        XCTAssertEqual(backing.registerCount, 1)
        XCTAssertEqual(controller.status, .enabled)
        try controller.setEnabled(true)
        XCTAssertEqual(backing.registerCount, 1)

        try controller.setEnabled(false)
        XCTAssertEqual(backing.unregisterCount, 1)
        XCTAssertEqual(controller.status, .disabled)
        controller.openSystemSettings()
        XCTAssertEqual(backing.openSettingsCount, 1)

        let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)
        let mainController = LoginItemController(service: mainService)
        try mainController.setEnabled(true)
        XCTAssertEqual(systemService.registerCount, 1)
    }

    func testLoginItemErrorDescriptionsAreLocalizedFallbacks() {
        XCTAssertFalse(LoginItemError.applicationMustBeInstalled.errorDescription?.isEmpty ?? true)
        XCTAssertFalse(LoginItemError.foreignLaunchAgent.errorDescription?.isEmpty ?? true)
    }
}

@MainActor
private final class SystemLoginItemServiceStub: SystemLoginItemServicing {
    var status: SMAppService.Status
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        status = .notRegistered
    }
}

@MainActor
private final class LoginItemServiceSpy: LoginItemServicing {
    var status: LoginItemController.Status
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    init(status: LoginItemController.Status) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        status = .disabled
    }

    func openSystemSettings() {
        openSettingsCount += 1
    }
}
