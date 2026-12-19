import AppKit
import BuferCore
import Darwin
import Foundation
import UniformTypeIdentifiers

@MainActor
protocol URLOpening: AnyObject {
    @discardableResult
    func open(_ url: URL) -> Bool
}

@MainActor
final class SystemURLOpener: URLOpening {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        workspace.open(url)
    }
}

@MainActor
protocol FileRevealing: AnyObject {
    func reveal(files: [URL])
}

@MainActor
final class SystemFileRevealer: FileRevealing {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    func reveal(files: [URL]) {
        guard !files.isEmpty else {
            return
        }
        workspace.activateFileViewerSelecting(files)
    }
}

enum ImageSaveResult: Equatable, Sendable {
    case saved
    case cancelled
    case failed
}

@MainActor
protocol ImageSaving: AnyObject {
    func savePNG(_ data: Data, suggestedName: String) -> ImageSaveResult
}

@MainActor
final class SystemImageSaver: ImageSaving {
    static func sanitizedSuggestedName(_ raw: String) -> String {
        let stripped = String(raw.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) {
                return "-"
            }
            return Character(scalar)
        })
        var candidate = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.lowercased().hasSuffix(".png") {
            candidate = String(candidate.dropLast(4))
        }
        let trimSet = CharacterSet(charactersIn: "-. ").union(.whitespacesAndNewlines)
        var base = candidate.trimmingCharacters(in: trimSet)
        if base.isEmpty {
            base = "Bufer-Image"
        } else if base.count > 80 {
            base = String(base.prefix(80)).trimmingCharacters(in: trimSet)
            if base.isEmpty {
                base = "Bufer-Image"
            }
        }
        return "\(base).png"
    }

    func savePNG(_ data: Data, suggestedName: String) -> ImageSaveResult {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = Self.sanitizedSuggestedName(suggestedName)
        guard panel.runModal() == .OK, let destination = panel.url else {
            return .cancelled
        }
        do {
            try data.write(to: destination, options: .atomic)
            return .saved
        } catch {
            return .failed
        }
    }
}

@MainActor
protocol ImageAnnotating: AnyObject {
    @discardableResult
    func openInPreview(_ data: Data, suggestedName: String) -> Bool

    @discardableResult
    func cleanupStalePreviews(maxAge: TimeInterval, now: Date) -> Int

    @discardableResult
    func purgeAllPreviews() -> Int
}

extension ImageAnnotating {
    @discardableResult
    func cleanupStalePreviews(maxAge: TimeInterval, now: Date) -> Int {
        0
    }

    @discardableResult
    func purgeAllPreviews() -> Int {
        0
    }
}

@MainActor
final class SystemImageAnnotator: ImageAnnotating {
    nonisolated static let defaultPreviewMaxAge: TimeInterval = 24 * 60 * 60

    private let workspace: NSWorkspace
    private let fileManager: FileManager
    let previewDirectoryURL: URL
    private let previewMaxAge: TimeInterval
    private let now: () -> Date
    private let openHandler: ((URL) -> Bool)?

    nonisolated static func defaultPreviewDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.temporaryDirectory.appendingPathComponent("bufer-preview", isDirectory: true)
    }

    init(
        workspace: NSWorkspace = .shared,
        fileManager: FileManager = .default,
        previewDirectoryURL: URL? = nil,
        previewMaxAge: TimeInterval = SystemImageAnnotator.defaultPreviewMaxAge,
        now: @escaping () -> Date = { Date() },
        openHandler: ((URL) -> Bool)? = nil
    ) {
        self.workspace = workspace
        self.fileManager = fileManager
        self.previewDirectoryURL = previewDirectoryURL ?? Self.defaultPreviewDirectoryURL(fileManager: fileManager)
        self.previewMaxAge = previewMaxAge
        self.now = now
        self.openHandler = openHandler
    }

    @discardableResult
    func openInPreview(_ data: Data, suggestedName: String) -> Bool {
        guard !data.isEmpty else {
            return false
        }
        _ = Self.cleanupStalePreviews(
            in: previewDirectoryURL,
            maxAge: previewMaxAge,
            now: now()
        )
        do {
            let safeBase = Self.sanitizedFilename(suggestedName)
            let uniqueSuffix = String(UUID().uuidString.prefix(8))
            let fileURL = previewDirectoryURL.appendingPathComponent("\(safeBase)-\(uniqueSuffix).png", isDirectory: false)
            try BuferPrivateStorage.writeAtomically(data, to: fileURL, fileManager: fileManager)

            if let openHandler {
                return openHandler(fileURL)
            }
            if let previewURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
                workspace.open([fileURL], withApplicationAt: previewURL, configuration: NSWorkspace.OpenConfiguration())
                return true
            }
            return workspace.open(fileURL)
        } catch {
            return false
        }
    }

    @discardableResult
    func cleanupStalePreviews(
        maxAge: TimeInterval = SystemImageAnnotator.defaultPreviewMaxAge,
        now: Date = Date()
    ) -> Int {
        Self.cleanupStalePreviews(in: previewDirectoryURL, maxAge: maxAge, now: now)
    }

    @discardableResult
    func purgeAllPreviews() -> Int {
        Self.purgeAllPreviews(in: previewDirectoryURL)
    }

    @discardableResult
    nonisolated static func cleanupStalePreviews(
        in directoryURL: URL,
        maxAge: TimeInterval = defaultPreviewMaxAge,
        now: Date = Date()
    ) -> Int {
        removePreviewFiles(in: directoryURL, maxAge: maxAge, now: now)
    }

    @discardableResult
    nonisolated static func purgeAllPreviews(in directoryURL: URL) -> Int {
        removePreviewFiles(in: directoryURL, maxAge: nil, now: Date())
    }

    private nonisolated static func removePreviewFiles(
        in directoryURL: URL,
        maxAge: TimeInterval?,
        now: Date
    ) -> Int {
        var path = directoryURL.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        guard !path.isEmpty, path != "/" else {
            return 0
        }

        let directoryDescriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryDescriptor >= 0 else {
            return 0
        }

        var directoryStat = stat()
        guard fstat(directoryDescriptor, &directoryStat) == 0,
              (directoryStat.st_mode & S_IFMT) == S_IFDIR,
              directoryStat.st_uid == getuid() else {
            close(directoryDescriptor)
            return 0
        }

        if (directoryStat.st_mode & 0o777) != 0o700 {
            guard fchmod(directoryDescriptor, 0o700) == 0 else {
                close(directoryDescriptor)
                return 0
            }
        }

        guard let directoryStream = fdopendir(directoryDescriptor) else {
            close(directoryDescriptor)
            return 0
        }
        defer { closedir(directoryStream) }

        let streamFD = dirfd(directoryStream)
        guard streamFD >= 0 else {
            return 0
        }

        let currentTimestamp = now.timeIntervalSince1970
        var namesToUnlink: [String] = []

        while let entry = readdir(directoryStream) {
            let nameLength = Int(entry.pointee.d_namlen)
            guard nameLength > 0 else {
                continue
            }
            let name: String = withUnsafeBytes(of: entry.pointee.d_name) { rawBuffer in
                let slice = rawBuffer.prefix(min(nameLength, rawBuffer.count))
                return String(decoding: slice, as: UTF8.self)
            }
            guard !name.isEmpty,
                  name != ".",
                  name != "..",
                  !name.contains("/"),
                  !name.utf8.contains(0) else {
                continue
            }

            var entryStat = stat()
            guard fstatat(streamFD, name, &entryStat, AT_SYMLINK_NOFOLLOW) == 0,
                  (entryStat.st_mode & S_IFMT) == S_IFREG,
                  entryStat.st_uid == getuid() else {
                continue
            }

            if let maxAge {
                let modifiedTimestamp = TimeInterval(entryStat.st_mtimespec.tv_sec)
                    + TimeInterval(entryStat.st_mtimespec.tv_nsec) / 1_000_000_000.0
                guard currentTimestamp - modifiedTimestamp > maxAge else {
                    continue
                }
            }

            namesToUnlink.append(name)
        }

        var removed = 0
        for name in namesToUnlink {
            if unlinkat(streamFD, name, 0) == 0 {
                removed += 1
            }
        }
        return removed
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.map { scalar -> Character in
            let isAllowed = (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_"
            return isAllowed ? Character(scalar) : "-"
        }
        let collapsed = String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "Bufer-Image" : String(collapsed.prefix(48))
    }
}

@MainActor
protocol ItemSharing: AnyObject {
    @discardableResult
    func share(items: [Any]) -> Bool
}

@MainActor
final class NoopItemSharer: ItemSharing {
    func share(items: [Any]) -> Bool {
        false
    }
}
