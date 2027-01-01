import Darwin
import Foundation

public enum BuferPrivateStorageError: Error, Equatable, Sendable {
    case writeFailed(Int32)
    case atomicReplaceFailed(Int32)
}

public enum BuferRegularFileReadResult: Equatable, Sendable {
    case read(Data)
    case missing
    case rejected
}

public enum BuferPrivateStorage {
    // MARK: - POSIX helpers

    /// Repeats `operation` while it fails with `EINTR`, leaving the final `errno` intact for the caller.
    public static func retryOnEINTR(_ operation: () -> Int32) -> Int32 {
        while true {
            let result = operation()
            if result == -1 && errno == EINTR {
                continue
            }
            return result
        }
    }

    public static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    /// Decodes `dirent.d_name` in place without copying the full `dirent` struct, because
    /// `readdir(3)` returns variable-length records sized by `d_reclen` inside `DIR.__dd_buf`.
    /// Bounds the slice by `d_namlen`, `MAXPATHLEN`, the struct capacity, and `d_reclen` when positive.
    /// Returns `nil` for empty names, invalid record lengths, or embedded NUL bytes.
    public static func directoryEntryName(_ entryPointer: UnsafePointer<dirent>) -> String? {
        guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name),
              let nameLengthPointer = entryPointer.pointer(to: \.d_namlen),
              let recordLengthPointer = entryPointer.pointer(to: \.d_reclen) else {
            return nil
        }
        let nameLength = Int(nameLengthPointer.pointee)
        guard nameLength > 0 else {
            return nil
        }
        var availableNameBytes = min(Int(MAXPATHLEN), MemoryLayout<dirent>.size - nameOffset)
        let recordLength = Int(recordLengthPointer.pointee)
        if recordLength > 0 {
            guard recordLength > nameOffset else {
                return nil
            }
            availableNameBytes = min(availableNameBytes, recordLength - nameOffset)
        }
        let boundedLength = min(nameLength, availableNameBytes)
        guard boundedLength > 0 else {
            return nil
        }
        let rawName = UnsafeRawPointer(entryPointer).advanced(by: nameOffset)
        let slice = UnsafeRawBufferPointer(start: rawName, count: boundedLength)
        guard !slice.contains(0) else {
            return nil
        }
        return String(decoding: slice, as: UTF8.self)
    }

    /// Strips trailing slashes from the standardized path. May return `/`; callers that must
    /// never operate on the root directory reject it themselves.
    public static func normalizedDirectoryPath(for directoryURL: URL) -> String? {
        var path = directoryURL.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path.isEmpty ? nil : path
    }

    /// Opens a directory without following a leaf symlink. Returns a negative descriptor with
    /// `errno` set on failure. Ownership is not checked here.
    public static func openDirectoryNoFollow(_ path: String) -> Int32 {
        retryOnEINTR {
            open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
    }

    private static func isOwnedDirectory(_ descriptor: Int32) -> Bool {
        var dirStat = stat()
        return fstat(descriptor, &dirStat) == 0
            && (dirStat.st_mode & S_IFMT) == S_IFDIR
            && dirStat.st_uid == getuid()
    }

    /// Opens a directory without following symlinks and verifies that `getuid()` owns it.
    static func openOwnedDirectory(_ path: String) -> Int32? {
        let descriptor = openDirectoryNoFollow(path)
        guard descriptor >= 0 else {
            return nil
        }
        guard isOwnedDirectory(descriptor) else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    // MARK: - Temporary file names

    public static func temporaryFileName(for targetFileName: String) -> String {
        ".\(targetFileName).\(UUID().uuidString).tmp"
    }

    static func targetFileName(fromTemporary name: String) -> String? {
        guard name.count > 5, name.hasPrefix("."), name.hasSuffix(".tmp") else {
            return nil
        }
        let withoutPrefixAndSuffix = name.dropFirst().dropLast(4)
        guard let separatorIndex = withoutPrefixAndSuffix.lastIndex(of: ".") else {
            return nil
        }
        return String(withoutPrefixAndSuffix[..<separatorIndex])
    }

    // MARK: - File operations

    /// Writes `data` atomically with `0o600` permissions inside an already-opened directory
    /// descriptor without modifying the directory's own permissions.
    /// The record is created with `openat(O_CREAT | O_EXCL | O_NOFOLLOW)`, chmodded with
    /// `fchmod(0o600)`, synced with `fsync`, and moved into place with `renameat`.
    public static func writeAtomically(
        _ data: Data,
        named fileName: String,
        inDirectoryDescriptor directoryDescriptor: Int32
    ) throws {
        guard isPlainFileName(fileName) else {
            throw BuferPrivateStorageError.writeFailed(EINVAL)
        }

        let tempName = temporaryFileName(for: fileName)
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

        guard retryOnEINTR({ renameat(directoryDescriptor, tempName, directoryDescriptor, fileName) }) == 0 else {
            throw BuferPrivateStorageError.atomicReplaceFailed(errno)
        }
        shouldRemoveTemp = false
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
        guard isPlainFileName(fileName) else {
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

        try writeAtomically(data, named: fileName, inDirectoryDescriptor: directoryDescriptor)
    }

    /// Reads a bounded regular file directly inside an already-opened directory descriptor.
    /// Distinguishes `.missing` (`ENOENT`) from `.rejected` (symlinks, non-regular, wrong owner,
    /// wrong permissions when required, oversized, or unreadable files).
    public static func readRegularFile(
        named fileName: String,
        inDirectoryDescriptor directoryDescriptor: Int32,
        maxBytes: Int,
        requirePrivatePermissions: Bool = false
    ) -> BuferRegularFileReadResult {
        guard isPlainFileName(fileName), maxBytes >= 0 else {
            return .rejected
        }

        let descriptor = retryOnEINTR {
            openat(directoryDescriptor, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            return errno == ENOENT ? .missing : .rejected
        }
        defer { close(descriptor) }

        var fileStat = stat()
        guard fstat(descriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid() else {
            return .rejected
        }
        if requirePrivatePermissions, (fileStat.st_mode & 0o7777) != 0o600 {
            return .rejected
        }
        guard fileStat.st_size >= 0, fileStat.st_size <= Int64(maxBytes) else {
            return .rejected
        }

        var data = Data()
        data.reserveCapacity(Int(fileStat.st_size))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let bytesRead = read(descriptor, &buffer, buffer.count)
            if bytesRead > 0 {
                if bytesRead > maxBytes - data.count {
                    return .rejected
                }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .rejected
            }
        }
        return .read(data)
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
        guard isPlainFileName(fileName) else {
            return nil
        }

        guard let directoryDescriptor = openOwnedDirectory(directoryURL.path) else {
            return nil
        }
        defer { close(directoryDescriptor) }

        guard case let .read(data) = readRegularFile(
            named: fileName,
            inDirectoryDescriptor: directoryDescriptor,
            maxBytes: maxBytes,
            requirePrivatePermissions: requirePrivatePermissions
        ) else {
            return nil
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
        guard isPlainFileName(fileName),
              !backupPrefix.isEmpty, !backupPrefix.contains("/") else {
            return false
        }

        guard let directoryDescriptor = openOwnedDirectory(directoryURL.path) else {
            return false
        }
        defer { close(directoryDescriptor) }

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

    enum PreservedCorruptFileState: Equatable {
        case present
        case absent
        case directoryMissing
        case unreadable
    }

    /// Inspects only entry names in `directoryURL` for backups created by `preserveCorruptFile`.
    /// Distinguishes a missing directory (first launch) from an existing directory that cannot be
    /// opened or listed safely so callers can fail closed without treating unreadable storage as new.
    static func preservedCorruptFileState(
        in directoryURL: URL,
        backupPrefix: String
    ) -> PreservedCorruptFileState {
        guard let path = normalizedDirectoryPath(for: directoryURL) else {
            return .unreadable
        }
        let directoryDescriptor = openDirectoryNoFollow(path)
        guard directoryDescriptor >= 0 else {
            return errno == ENOENT ? .directoryMissing : .unreadable
        }
        guard isOwnedDirectory(directoryDescriptor) else {
            close(directoryDescriptor)
            return .unreadable
        }
        guard let dirStream = fdopendir(directoryDescriptor) else {
            close(directoryDescriptor)
            return .unreadable
        }
        defer { closedir(dirStream) }

        let prefix = "\(backupPrefix).corrupt-"
        while true {
            errno = 0
            guard let entryPointer = readdir(dirStream) else {
                if errno != 0 {
                    return .unreadable
                }
                return .absent
            }
            guard let name = directoryEntryName(entryPointer) else {
                continue
            }
            if name.hasPrefix(prefix) && name.hasSuffix(".json") {
                return .present
            }
        }
    }

    /// Whether `preserveCorruptFile` left a backup with `backupPrefix` in the directory. Only entry
    /// names are inspected; backups are never opened. Returns `nil` when the directory can't be listed.
    static func containsPreservedCorruptFile(in directoryURL: URL, backupPrefix: String) -> Bool? {
        switch preservedCorruptFileState(in: directoryURL, backupPrefix: backupPrefix) {
        case .present:
            return true
        case .absent:
            return false
        case .directoryMissing, .unreadable:
            return nil
        }
    }

    struct PreservedCorruptFileInfo: Equatable {
        let name: String
        let timestamp: Int?
    }

    /// Extracts the Unix timestamp from `<backupPrefix>.corrupt-<timestamp>[-<suffix>].json`.
    /// Returns `nil` for names that do not follow the format written by `preserveCorruptFile`.
    static func corruptBackupTimestamp(fromFileName name: String, backupPrefix: String) -> Int? {
        let prefix = "\(backupPrefix).corrupt-"
        let suffix = ".json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else {
            return nil
        }
        let start = name.index(name.startIndex, offsetBy: prefix.count)
        let end = name.index(name.endIndex, offsetBy: -suffix.count)
        guard start < end else {
            return nil
        }
        let middle = name[start..<end]
        let parts = middle.split(
            separator: "-",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        guard parts.count == 1 || parts.count == 2 else {
            return nil
        }
        let timestampPart = parts[0]
        guard !timestampPart.isEmpty,
              timestampPart.unicodeScalars.allSatisfy(Self.isASCIIDigit),
              let timestamp = Int(timestampPart) else {
            return nil
        }
        if parts.count == 2 {
            let suffix = parts[1]
            guard Self.isSequentialAttemptSuffix(suffix) || Self.isUUIDv4StyleSuffix(suffix) else {
                return nil
            }
        }
        return timestamp
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar >= "0" && scalar <= "9"
    }

    private static func isSequentialAttemptSuffix(_ suffix: Substring) -> Bool {
        !suffix.isEmpty && suffix.unicodeScalars.allSatisfy(Self.isASCIIDigit)
    }

    private static func isUUIDv4StyleSuffix(_ suffix: Substring) -> Bool {
        let scalars = Array(suffix.unicodeScalars)
        guard scalars.count == 36 else {
            return false
        }
        for (index, scalar) in scalars.enumerated() {
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard scalar == "-" else {
                    return false
                }
            } else {
                let isHexDigit = (scalar >= "0" && scalar <= "9")
                    || (scalar >= "a" && scalar <= "f")
                    || (scalar >= "A" && scalar <= "F")
                guard isHexDigit else {
                    return false
                }
            }
        }
        return true
    }

    /// Lists preserved corrupt backups directly inside a verified private directory.
    /// Returns `nil` when the directory is missing, a symlink, not owned by `getuid()`, or unreadable.
    static func listPreservedCorruptFiles(
        in directoryURL: URL,
        backupPrefix: String
    ) -> [PreservedCorruptFileInfo]? {
        guard let entries = listDirectoryEntriesWithoutFollowingSymlinks(at: directoryURL) else {
            return nil
        }
        let prefix = "\(backupPrefix).corrupt-"
        return entries.compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(".json") else {
                return nil
            }
            return PreservedCorruptFileInfo(
                name: name,
                timestamp: corruptBackupTimestamp(fromFileName: name, backupPrefix: backupPrefix)
            )
        }
    }

    /// Unlinks a regular file owned by `getuid()` inside a verified private directory without
    /// following symlinks. Rejects missing directories, symlinks, and non-regular entries.
    @discardableResult
    static func removeRegularFile(named fileName: String, in directoryURL: URL) -> Bool {
        guard isPlainFileName(fileName),
              let path = normalizedDirectoryPath(for: directoryURL),
              let directoryDescriptor = openOwnedDirectory(path) else {
            return false
        }
        defer { close(directoryDescriptor) }

        var fileStat = stat()
        guard fstatat(directoryDescriptor, fileName, &fileStat, AT_SYMLINK_NOFOLLOW) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG,
              fileStat.st_uid == getuid() else {
            return false
        }
        if unlinkat(directoryDescriptor, fileName, 0) == 0 {
            return true
        }
        return errno == ENOENT
    }

    /// Lists entry names directly inside a verified private directory without following symlinks.
    /// Returns `nil` when the path is missing, a symlink, not owned by `getuid()`, or unreadable.
    public static func listDirectoryEntriesWithoutFollowingSymlinks(at directoryURL: URL) -> [String]? {
        guard let path = normalizedDirectoryPath(for: directoryURL),
              let directoryDescriptor = openOwnedDirectory(path) else {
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
            guard let name = directoryEntryName(entryPointer) else {
                continue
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
        guard isPlainFileName(fileName) else {
            return (false, false)
        }

        let directoryDescriptor = openDirectoryNoFollow(directoryURL.path)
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

    @discardableResult
    public static func removeBlob(named fileName: String, in blobsDirectoryURL: URL) -> Bool {
        guard isPlainFileName(fileName) else {
            return false
        }
        guard let directoryDescriptor = openOwnedDirectory(blobsDirectoryURL.path) else {
            return false
        }
        defer { close(directoryDescriptor) }

        let result = unlinkat(directoryDescriptor, fileName, 0)
        if result == 0 {
            return true
        }
        return errno == ENOENT
    }
}
