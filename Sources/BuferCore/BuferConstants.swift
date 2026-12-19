import CryptoKit
import Darwin
import Foundation

public enum BuferHashing {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return String(unsafeUninitializedCapacity: SHA256.Digest.byteCount * 2) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = hexDigits[Int(byte >> 4)]
                buffer[index + 1] = hexDigits[Int(byte & 0x0F)]
                index += 2
            }
            return index
        }
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }
}

public enum BuferPrivateDirectoryError: Error, Equatable, Sendable {
    case creationFailed(Int32)
    case invalidDirectory
}

public enum BuferPrivateStorageError: Error, Equatable, Sendable {
    case writeFailed(Int32)
    case atomicReplaceFailed(Int32)
}

public enum BuferConstants {
    public static let appBundleIdentifier = "dev.gotacat.Bufer"
    public static let appName = "Bufer"
    public static let dataDirectoryEnvironmentKey = "BUFER_DATA_DIR"
    public static let maxImagePayloadBytes = 25 * 1024 * 1024
    public static let maxImageDimension = 16_384
    public static let maxImagePixels = 64_000_000
    public static let maxTextPayloadBytes = 2 * 1024 * 1024
    public static let maxThumbnailDimension = 128
    public static let maxLinkHTMLBytes = 2 * 1024 * 1024
    public static let maxLinkPreviewImageBytes = 5 * 1024 * 1024
    public static let maxFaviconBytes = 512 * 1024
    public static let maxConfigBytes = 256 * 1024
    public static let maxHistoryManifestBytes = 64 * 1024 * 1024
    public static let maxBlobBytes = maxImagePayloadBytes + 1024 * 1024

    public static func realHomeDirectoryURL() -> URL {
        if let passwd = getpwuid(getuid()), let directory = passwd.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Resolves the default support directory under `~/Library/Application Support/Bufer/`.
    public static func defaultSupportDirectoryURL() -> URL {
        realHomeDirectoryURL()
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(appName, isDirectory: true)
    }

    /// Validates a `BUFER_DATA_DIR` override: it must be an absolute, non-root path.
    public static func validatedOverrideDirectoryURL(from rawValue: String?) -> URL? {
        guard let rawValue, !rawValue.isEmpty, rawValue.hasPrefix("/") else {
            return nil
        }
        guard !rawValue.unicodeScalars.contains("\0") else {
            return nil
        }
        let standardized = URL(fileURLWithPath: rawValue, isDirectory: true).standardizedFileURL
        guard standardized.path != "/", standardized.path.hasPrefix("/") else {
            return nil
        }
        return standardized
    }

    public static func supportDirectoryURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = validatedOverrideDirectoryURL(from: environment[dataDirectoryEnvironmentKey]) {
            return override
        }
        return defaultSupportDirectoryURL()
    }

    public static func configFileURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("config.json", isDirectory: false)
    }

    public static func historyFileURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("history.json", isDirectory: false)
    }

    public static func blobsDirectoryURL(in directory: URL? = nil) -> URL {
        (directory ?? supportDirectoryURL()).appendingPathComponent("blobs", isDirectory: true)
    }

    /// Creates (if missing) and opens only the leaf directory with `0o700` permissions,
    /// validating via `O_NOFOLLOW` + `fstat` that it is a real directory owned by `getuid()`.
    /// Intermediate parent directories are created with default permissions and never chmodded.
    public static func openOrCreatePrivateDirectory(
        at directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> Int32 {
        var path = directoryURL.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        guard !path.isEmpty, path != "/" else {
            throw BuferPrivateDirectoryError.invalidDirectory
        }

        if mkdir(path, 0o700) != 0 {
            let createError = errno
            if createError == ENOENT {
                let parentURL = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
                do {
                    try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
                } catch {
                    let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
                    let code = cause?.domain == NSPOSIXErrorDomain ? Int32(exactly: cause?.code ?? 0) : nil
                    throw BuferPrivateDirectoryError.creationFailed(code ?? EIO)
                }
                if mkdir(path, 0o700) != 0 {
                    let retryError = errno
                    if retryError != EEXIST {
                        throw BuferPrivateDirectoryError.creationFailed(retryError)
                    }
                }
            } else if createError != EEXIST {
                throw BuferPrivateDirectoryError.creationFailed(createError)
            }
        }

        let descriptor = retryOnEINTR {
            open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            throw BuferPrivateDirectoryError.invalidDirectory
        }

        var directoryStat = stat()
        guard fstat(descriptor, &directoryStat) == 0,
              (directoryStat.st_mode & S_IFMT) == S_IFDIR,
              directoryStat.st_uid == getuid() else {
            close(descriptor)
            throw BuferPrivateDirectoryError.invalidDirectory
        }

        if (directoryStat.st_mode & 0o7777) != 0o700 {
            guard retryOnEINTR({ fchmod(descriptor, 0o700) }) == 0 else {
                let chmodError = errno
                close(descriptor)
                throw BuferPrivateDirectoryError.creationFailed(chmodError)
            }
        }

        return descriptor
    }

    public static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        guard !data.isEmpty else {
            return true
        }
        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                errno = EINVAL
                return false
            }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    if written == 0 {
                        errno = EIO
                    }
                    return false
                }
            }
            return true
        }
    }
}

private func retryOnEINTR(_ operation: () -> Int32) -> Int32 {
    while true {
        let result = operation()
        if result == -1 && errno == EINTR {
            continue
        }
        return result
    }
}

public enum BuferPrivateStorage {
    private static func isOwnedDirectory(_ descriptor: Int32) -> Bool {
        var dirStat = stat()
        return fstat(descriptor, &dirStat) == 0
            && (dirStat.st_mode & S_IFMT) == S_IFDIR
            && dirStat.st_uid == getuid()
    }

    private static func normalizedDirectoryPath(for directoryURL: URL) -> String? {
        var path = directoryURL.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path.isEmpty ? nil : path
    }

    /// Writes `data` atomically with `0o600` permissions inside a private `0o700` directory.
    /// The record is created with `openat(O_CREAT | O_EXCL | O_NOFOLLOW)`, chmodded with
    /// `fchmod(0o600)`, synced with `fsync`, and moved into place with `renameat`.
    public static func writeAtomically(
        _ data: Data,
        to fileURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw BuferPrivateStorageError.writeFailed(EINVAL)
        }

        let directoryDescriptor: Int32
        do {
            directoryDescriptor = try BuferConstants.openOrCreatePrivateDirectory(
                at: directoryURL,
                fileManager: fileManager
            )
        } catch let error as BuferPrivateDirectoryError {
            switch error {
            case let .creationFailed(code):
                throw BuferPrivateStorageError.writeFailed(code)
            case .invalidDirectory:
                throw BuferPrivateStorageError.writeFailed(EACCES)
            }
        }
        defer { close(directoryDescriptor) }

        let tempName = ".\(fileName).\(UUID().uuidString).tmp"
        let descriptor = retryOnEINTR {
            openat(
                directoryDescriptor,
                tempName,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                0o600
            )
        }
        guard descriptor >= 0 else {
            throw BuferPrivateStorageError.writeFailed(errno)
        }

        var shouldRemoveTemp = true
        defer {
            if shouldRemoveTemp {
                unlinkat(directoryDescriptor, tempName, 0)
            }
        }

        var writeError: Int32?
        if retryOnEINTR({ fchmod(descriptor, 0o600) }) != 0 {
            writeError = errno
        } else if !BuferConstants.writeAll(data, to: descriptor) {
            writeError = errno
        } else if retryOnEINTR({ fsync(descriptor) }) != 0 {
            let syncError = errno
            if syncError != EINVAL && syncError != ENOTSUP {
                writeError = syncError
            }
        }
        if close(descriptor) != 0, writeError == nil {
            writeError = errno
        }
        if let writeError {
            throw BuferPrivateStorageError.writeFailed(writeError)
        }

        guard renameat(directoryDescriptor, tempName, directoryDescriptor, fileName) == 0 else {
            throw BuferPrivateStorageError.atomicReplaceFailed(errno)
        }
        shouldRemoveTemp = false
    }

    /// Reads a bounded regular file that lives directly in a private directory.
    /// Returns `nil` for missing, symlinked, non-regular, oversized, or unreadable files.
    public static func readRegularFileIfExists(
        at fileURL: URL,
        maxBytes: Int,
        requirePrivatePermissions: Bool = false
    ) -> Data? {
        let directoryURL = fileURL.deletingLastPathComponent()
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            return nil
        }

        let directoryDescriptor = retryOnEINTR {
            open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            return nil
        }
        defer { close(directoryDescriptor) }

        guard isOwnedDirectory(directoryDescriptor) else {
            return nil
        }

        let descriptor = retryOnEINTR {
            openat(directoryDescriptor, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            return nil
        }
        defer { close(descriptor) }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid() else {
            return nil
        }
        if requirePrivatePermissions, (fileStat.st_mode & 0o7777) != 0o600 {
            return nil
        }
        guard fileStat.st_size >= 0, fileStat.st_size <= Int64(maxBytes) else {
            return nil
        }

        var data = Data()
        data.reserveCapacity(Int(fileStat.st_size))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let bytesRead = read(descriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0..<bytesRead])
                if data.count > maxBytes {
                    return nil
                }
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return data
    }

    /// Moves a corrupt or unreadable file directly inside a verified private directory
    /// to `<backupPrefix>.corrupt-<timestamp>.json` atomically without following symlinks
    /// or overwriting an existing backup (`RENAME_EXCL`).
    /// Returns `true` when the rename succeeded.
    @discardableResult
    public static func preserveCorruptFile(
        at fileURL: URL,
        backupPrefix: String
    ) -> Bool {
        preserveCorruptFileImpl(
            at: fileURL,
            backupPrefix: backupPrefix,
            timestamp: Int(Date().timeIntervalSince1970),
            maxSequentialAttempts: 1_000
        )
    }

    @discardableResult
    internal static func preserveCorruptFileImpl(
        at fileURL: URL,
        backupPrefix: String,
        timestamp: Int,
        maxSequentialAttempts: Int
    ) -> Bool {
        let directoryURL = fileURL.deletingLastPathComponent()
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/"),
              !backupPrefix.isEmpty, !backupPrefix.contains("/") else {
            return false
        }

        let directoryDescriptor = retryOnEINTR {
            open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            return false
        }
        defer { close(directoryDescriptor) }

        guard isOwnedDirectory(directoryDescriptor) else {
            return false
        }

        var sourceStat = stat()
        guard fstatat(directoryDescriptor, fileName, &sourceStat, AT_SYMLINK_NOFOLLOW) == 0 else {
            return false
        }

        var preservedName: String?
        let sequentialLimit = max(1, maxSequentialAttempts)
        for attempt in 0..<sequentialLimit {
            let candidate = attempt == 0
                ? "\(backupPrefix).corrupt-\(timestamp).json"
                : "\(backupPrefix).corrupt-\(timestamp)-\(attempt).json"
            if renameatx_np(
                directoryDescriptor,
                fileName,
                directoryDescriptor,
                candidate,
                UInt32(RENAME_EXCL)
            ) == 0 {
                preservedName = candidate
                break
            }
            if errno != EEXIST {
                return false
            }
        }

        if preservedName == nil {
            let fallbackCandidate = "\(backupPrefix).corrupt-\(timestamp)-\(UUID().uuidString).json"
            if renameatx_np(
                directoryDescriptor,
                fileName,
                directoryDescriptor,
                fallbackCandidate,
                UInt32(RENAME_EXCL)
            ) == 0 {
                preservedName = fallbackCandidate
            } else {
                return false
            }
        }

        guard let backupName = preservedName else {
            return false
        }

        let backupDescriptor = retryOnEINTR {
            openat(
                directoryDescriptor,
                backupName,
                O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            )
        }
        if backupDescriptor >= 0 {
            defer { close(backupDescriptor) }
            var backupStat = stat()
            if fstat(backupDescriptor, &backupStat) == 0,
               (backupStat.st_mode & S_IFMT) == S_IFREG {
                _ = retryOnEINTR { fchmod(backupDescriptor, 0o600) }
            }
        }
        return true
    }

    /// Lists entry names directly inside a verified private directory without following symlinks.
    /// Returns `nil` when the path is missing, a symlink, not owned by `getuid()`, or unreadable.
    public static func listDirectoryEntriesWithoutFollowingSymlinks(at directoryURL: URL) -> [String]? {
        guard let path = normalizedDirectoryPath(for: directoryURL) else {
            return nil
        }
        let directoryDescriptor = retryOnEINTR {
            open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            return nil
        }
        guard isOwnedDirectory(directoryDescriptor) else {
            close(directoryDescriptor)
            return nil
        }
        guard let dirStream = fdopendir(directoryDescriptor) else {
            close(directoryDescriptor)
            return nil
        }
        defer { closedir(dirStream) }

        var entries: [String] = []
        while true {
            errno = 0
            guard let entryPointer = readdir(dirStream) else {
                if errno != 0 {
                    return nil
                }
                break
            }
            let nameLength = Int(entryPointer.pointee.d_namlen)
            let name = withUnsafePointer(to: &entryPointer.pointee.d_name) { namePointer in
                namePointer.withMemoryRebound(to: CChar.self, capacity: nameLength + 1) { cChars in
                    String(cString: cChars)
                }
            }
            if name == "." || name == ".." {
                continue
            }
            entries.append(name)
        }
        return entries
    }

    /// Checks whether a file entry exists directly inside a verified private directory
    /// without following symlinks on either the directory or the entry.
    public static func entryExistsWithoutFollowingSymlinks(at fileURL: URL) -> (exists: Bool, directoryValid: Bool) {
        let directoryURL = fileURL.deletingLastPathComponent()
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            return (false, false)
        }

        let directoryDescriptor = retryOnEINTR {
            open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            let code = errno
            if code == ENOENT {
                return (false, true)
            }
            return (false, false)
        }
        defer { close(directoryDescriptor) }

        guard isOwnedDirectory(directoryDescriptor) else {
            return (false, false)
        }

        var entryStat = stat()
        if fstatat(directoryDescriptor, fileName, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 {
            return (true, true)
        }
        let code = errno
        if code == ENOENT {
            return (false, true)
        }
        return (true, true)
    }

    /// Removes a regular file directly inside the blobs directory, ignoring a missing file.
    @discardableResult
    public static func removeBlob(named fileName: String, in blobsDirectoryURL: URL) -> Bool {
        guard !fileName.isEmpty, !fileName.contains("/"), fileName != ".", fileName != ".." else {
            return false
        }
        let directoryDescriptor = retryOnEINTR {
            open(blobsDirectoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            return false
        }
        defer { close(directoryDescriptor) }

        guard isOwnedDirectory(directoryDescriptor) else {
            return false
        }

        let result = unlinkat(directoryDescriptor, fileName, 0)
        if result == 0 {
            return true
        }
        return errno == ENOENT
    }
}
