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
        guard let path = BuferPrivateStorage.normalizedDirectoryPath(for: directoryURL), path != "/" else {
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

        let descriptor = BuferPrivateStorage.openDirectoryNoFollow(path)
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
            guard BuferPrivateStorage.retryOnEINTR({ fchmod(descriptor, 0o700) }) == 0 else {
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
