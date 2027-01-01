import BuferCore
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

    func testMainAppServiceUnregistersSystemServiceWhenFallbackDirectoryIsSymlink() throws {
        let root = try makeTestDirectory(prefix: "BuferMainLoginItemSymlinkFallback")
        defer { removeTestDirectory(root) }

        let targetDir = root.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let launchAgentsLink = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: launchAgentsLink, withDestinationURL: targetDir)

        let (fallback, plistURL, executableURL) = makeService(in: launchAgentsLink)
        let targetPlistURL = targetDir.appendingPathComponent(plistURL.lastPathComponent, isDirectory: false)
        let ownedData = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try ownedData.write(to: targetPlistURL, options: .atomic)

        for initialStatus in [SMAppService.Status.enabled, .requiresApproval] {
            let systemService = SystemLoginItemServiceStub(status: initialStatus)
            let mainService = MainAppLoginItemService(service: systemService, fallback: fallback)

            XCTAssertThrowsError(try mainService.unregister()) { error in
                assertSymlinkDirectoryRejected(error)
            }
            XCTAssertEqual(systemService.unregisterCount, 1)
            XCTAssertEqual(systemService.status, .notRegistered)
            XCTAssertEqual(try Data(contentsOf: targetPlistURL), ownedData)
        }

        let expectedSystemError = POSIXError(.EPERM)
        let failingSystemService = SystemLoginItemServiceStub(status: .enabled)
        failingSystemService.unregisterError = expectedSystemError
        let failingMainService = MainAppLoginItemService(service: failingSystemService, fallback: fallback)
        XCTAssertThrowsError(try failingMainService.unregister()) { error in
            XCTAssertEqual((error as? POSIXError)?.code, expectedSystemError.code)
        }
        XCTAssertEqual(failingSystemService.unregisterCount, 1)
        XCTAssertEqual(failingSystemService.status, .enabled)
        XCTAssertEqual(try Data(contentsOf: targetPlistURL), ownedData)
    }

    func testLoginItemControllerDelegatesAndSkipsRedundantTransitions() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemController")
        defer { removeTestDirectory(root) }
        let (fallback, _, _) = makeService(in: root)
        let systemService = SystemLoginItemServiceStub(status: .notRegistered)
        let backing = TestLoginItemService(status: .disabled)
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

    private func assertSymlinkDirectoryRejected(
        _ error: Error,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let code = (error as? POSIXError)?.code
        XCTAssertTrue(
            code == .ELOOP || code == .ENOTDIR,
            "Expected ELOOP or ENOTDIR for symlinked directory, got \(error)",
            file: file,
            line: line
        )
    }

    func testSymlinkedLaunchAgentsDirectoryWithOwnedPlistIsRejectedWithoutReadingWritingOrUnlinkingTarget() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemSymlinkDirOwned")
        defer { removeTestDirectory(root) }

        let targetDir = root.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetDir.path)

        let launchAgentsLink = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: launchAgentsLink, withDestinationURL: targetDir)

        let (service, plistURL, executableURL) = makeService(in: launchAgentsLink)
        let targetPlistURL = targetDir.appendingPathComponent(plistURL.lastPathComponent, isDirectory: false)
        let ownedData = try encodePlist([
            "Label": bundleIdentifier,
            "ProgramArguments": [executableURL.path],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ])
        try ownedData.write(to: targetPlistURL, options: .atomic)

        var beforeStat = stat()
        XCTAssertEqual(lstat(targetPlistURL.path, &beforeStat), 0)

        XCTAssertEqual(service.status, .disabled)

        XCTAssertThrowsError(try service.register()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertEqual(directoryEntryNames(at: targetDir), [plistURL.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: targetPlistURL), ownedData)
        XCTAssertEqual(posixPermissions(at: targetDir), 0o755)

        XCTAssertThrowsError(try service.unregister()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetPlistURL.path))
        XCTAssertEqual(try Data(contentsOf: targetPlistURL), ownedData)

        var afterStat = stat()
        XCTAssertEqual(lstat(targetPlistURL.path, &afterStat), 0)
        XCTAssertEqual(afterStat.st_ino, beforeStat.st_ino)

        var linkStat = stat()
        XCTAssertEqual(lstat(launchAgentsLink.path, &linkStat), 0)
        XCTAssertEqual(linkStat.st_mode & S_IFMT, S_IFLNK)
    }

    func testSymlinkedEmptyAndDanglingLaunchAgentsDirectoryIsRejectedWithoutWritingTarget() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemSymlinkDirEmpty")
        defer { removeTestDirectory(root) }

        let emptyTarget = root.appendingPathComponent("EmptyTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyTarget, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: emptyTarget.path)
        let emptyLink = root.appendingPathComponent("LaunchAgentsEmpty", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: emptyLink, withDestinationURL: emptyTarget)

        let (emptyService, _, _) = makeService(in: emptyLink)
        XCTAssertEqual(emptyService.status, .disabled)
        XCTAssertThrowsError(try emptyService.register()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertThrowsError(try emptyService.unregister()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertTrue(directoryEntryNames(at: emptyTarget).isEmpty)
        XCTAssertEqual(posixPermissions(at: emptyTarget), 0o755)

        let missingTarget = root.appendingPathComponent("MissingTarget", isDirectory: true)
        let danglingLink = root.appendingPathComponent("LaunchAgentsDangling", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: danglingLink, withDestinationURL: missingTarget)

        let (danglingService, _, _) = makeService(in: danglingLink)
        XCTAssertEqual(danglingService.status, .disabled)
        XCTAssertThrowsError(try danglingService.register()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertThrowsError(try danglingService.unregister()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))
    }

    func testSymlinkedParentDirectoryRefusesCreatingLaunchAgentsInsideTarget() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemSymlinkParent")
        defer { removeTestDirectory(root) }

        let victimDir = root.appendingPathComponent("Victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victimDir, withIntermediateDirectories: true)
        let libraryLink = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: libraryLink, withDestinationURL: victimDir)

        let launchAgents = libraryLink.appendingPathComponent("LaunchAgents", isDirectory: true)
        let (service, _, _) = makeService(in: launchAgents)

        XCTAssertEqual(service.status, .disabled)
        XCTAssertThrowsError(try service.register()) { error in
            assertSymlinkDirectoryRejected(error)
        }
        XCTAssertTrue(directoryEntryNames(at: victimDir).isEmpty)
    }

    func testRegisterCreatesMissingIntermediateParentsAndPreservesExistingDirectoryMode() throws {
        let root = try makeTestDirectory(prefix: "BuferLoginItemParents")
        defer { removeTestDirectory(root) }

        let nestedLaunchAgents = root
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
        let (nestedService, nestedPlistURL, _) = makeService(in: nestedLaunchAgents)

        XCTAssertEqual(nestedService.status, .disabled)
        try nestedService.register()
        XCTAssertEqual(nestedService.status, .enabled)
        XCTAssertEqual(posixPermissions(at: nestedLaunchAgents), 0o700)
        XCTAssertEqual(posixPermissions(at: nestedPlistURL), 0o600)

        try nestedService.unregister()
        XCTAssertEqual(nestedService.status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: nestedPlistURL.path))

        let existingLaunchAgents = root.appendingPathComponent("ExistingLaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: existingLaunchAgents, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: existingLaunchAgents.path)
        let (existingService, existingPlistURL, _) = makeService(in: existingLaunchAgents)

        try existingService.register()
        XCTAssertEqual(existingService.status, .enabled)
        XCTAssertEqual(posixPermissions(at: existingLaunchAgents), 0o755)
        XCTAssertEqual(posixPermissions(at: existingPlistURL), 0o600)

        try existingService.unregister()
        XCTAssertEqual(existingService.status, .disabled)
    }

    func testDefaultLaunchAgentPlistURLUsesRealHomeDirectory() {
        let expected = BuferConstants.realHomeDirectoryURL()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
        XCTAssertEqual(
            MainAppLoginItemService.defaultLaunchAgentPlistURL(bundleIdentifier: bundleIdentifier),
            expected
        )
    }

    func testLoginItemErrorDescriptionsAreLocalizedFallbacks() {
        XCTAssertFalse(LoginItemError.applicationMustBeInstalled.errorDescription?.isEmpty ?? true)
        XCTAssertFalse(LoginItemError.foreignLaunchAgent.errorDescription?.isEmpty ?? true)
    }

    func testPurgeAllPreviewsStripsSpecialModeBitsWhileRemovingFiles() throws {
        let root = try makeTestDirectory(prefix: "BuferPreviewSpecialMode")
        defer { removeTestDirectory(root) }

        let previewDirectory = root.appendingPathComponent("bufer-preview", isDirectory: true)
        try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
        let previewFile = previewDirectory.appendingPathComponent("sample.png", isDirectory: false)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: previewFile)

        XCTAssertEqual(chmod(previewDirectory.path, 0o2700), 0)
        var beforeStat = stat()
        XCTAssertEqual(lstat(previewDirectory.path, &beforeStat), 0)
        XCTAssertEqual(beforeStat.st_mode & 0o7777, 0o2700)

        let removed = SystemImageAnnotator.purgeAllPreviews(in: previewDirectory)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previewFile.path))

        var afterStat = stat()
        XCTAssertEqual(lstat(previewDirectory.path, &afterStat), 0)
        XCTAssertEqual(afterStat.st_mode & 0o7777, 0o700)
    }
}

@MainActor
private final class SystemLoginItemServiceStub: SystemLoginItemServicing {
    var status: SMAppService.Status
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    var unregisterError: (any Error)?

    init(status: SMAppService.Status) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError {
            throw unregisterError
        }
        status = .notRegistered
    }
}
