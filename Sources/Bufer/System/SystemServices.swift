import AppKit
import BuferCore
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
}

@MainActor
final class SystemImageAnnotator: ImageAnnotating {
    private let workspace: NSWorkspace
    private let fileManager: FileManager

    init(workspace: NSWorkspace = .shared, fileManager: FileManager = .default) {
        self.workspace = workspace
        self.fileManager = fileManager
    }

    @discardableResult
    func openInPreview(_ data: Data, suggestedName: String) -> Bool {
        guard !data.isEmpty else {
            return false
        }
        let tempDir = fileManager.temporaryDirectory.appendingPathComponent("bufer-preview", isDirectory: true)
        do {
            let safeBase = Self.sanitizedFilename(suggestedName)
            let uniqueSuffix = String(UUID().uuidString.prefix(8))
            let fileURL = tempDir.appendingPathComponent("\(safeBase)-\(uniqueSuffix).png", isDirectory: false)
            try BuferPrivateStorage.writeAtomically(data, to: fileURL, fileManager: fileManager)

            if let previewURL = workspace.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
                workspace.open([fileURL], withApplicationAt: previewURL, configuration: NSWorkspace.OpenConfiguration())
                return true
            }
            return workspace.open(fileURL)
        } catch {
            return false
        }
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
