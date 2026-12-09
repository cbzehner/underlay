import Darwin
import Foundation

public struct FeedParseError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct FeedFileFingerprint: Equatable, Sendable {
    public var dev: dev_t
    public var ino: ino_t
    public var mtimeSec: Int
    public var mtimeNsec: Int
    public var size: Int64

    public init(stat st: stat) {
        self.dev = st.st_dev
        self.ino = st.st_ino
        self.mtimeSec = st.st_mtimespec.tv_sec
        self.mtimeNsec = st.st_mtimespec.tv_nsec
        self.size = st.st_size
    }
}

public enum FeedReadOutcome: Equatable, Sendable {
    case data(Data, FeedFileFingerprint)
    case unchanged(FeedFileFingerprint)
    case missing
    case permissionDenied(String)
    case tooLarge
    case ioError(Int32)
}

/// Hardened local JSON feed reader enforcing:
/// - `0700` (owner-only) feed directory opened with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC`
/// - Regular file opened via `openat` with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC`
/// - Owner UID match, `st_nlink == 1` (no external hardlinks), non-group/world-writable mode
/// - Hard 64 KiB cap verified both via `fstat` and bounded `read()` loop
public enum HardenedFeedReader {
    public static let maxFeedBytes = 65_536

    public static func defaultFeedsDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let explicit = environment["UNDERLAY_FEEDS_DIR"], !explicit.isEmpty {
            if explicit.hasPrefix("~/") {
                return homeDirectory.appendingPathComponent(String(explicit.dropFirst(2)), isDirectory: true)
            }
            return URL(fileURLWithPath: explicit, isDirectory: true)
        }
        if let cfg = environment["UNDERLAY_CONFIG"], !cfg.isEmpty {
            let cfgURL: URL = cfg.hasPrefix("~/")
                ? homeDirectory.appendingPathComponent(String(cfg.dropFirst(2)))
                : URL(fileURLWithPath: cfg)
            return cfgURL.deletingLastPathComponent().appendingPathComponent("feeds", isDirectory: true)
        }
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? homeDirectory.appendingPathComponent(".config", isDirectory: true)
        return base.appendingPathComponent("underlay/feeds", isDirectory: true)
    }

    public static func isValidFeedFilename(_ filename: String) -> Bool {
        guard !filename.isEmpty,
              filename.count <= 128,
              filename != ".",
              filename != "..",
              !filename.contains("/"),
              !filename.contains("\0") else {
            return false
        }
        return true
    }

    public static func read(
        directoryPath: String,
        filename: String,
        previousFingerprint: FeedFileFingerprint? = nil,
        expectedUID: uid_t = geteuid()
    ) -> FeedReadOutcome {
        guard isValidFeedFilename(filename) else {
            return .permissionDenied("Invalid feed filename")
        }

        let dirFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let dirFd = open(directoryPath, dirFlags)
        if dirFd < 0 {
            let err = errno
            switch err {
            case ENOENT:
                return .missing
            case ELOOP, ENOTDIR, EACCES, EPERM:
                return .permissionDenied("Feeds directory rejected (symlink or permissions)")
            default:
                return .ioError(err)
            }
        }
        defer { close(dirFd) }

        var dirStat = stat()
        guard fstat(dirFd, &dirStat) == 0 else {
            return .ioError(errno)
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return .permissionDenied("Feeds path is not a directory")
        }
        guard dirStat.st_uid == expectedUID else {
            return .permissionDenied("Feeds directory owner mismatch")
        }
        guard (dirStat.st_mode & 0o077) == 0 else {
            return .permissionDenied("Feeds directory must be mode 0700")
        }

        let fileFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let fileFd = openat(dirFd, filename, fileFlags)
        if fileFd < 0 {
            let err = errno
            switch err {
            case ENOENT:
                return .missing
            case ELOOP, EACCES, EPERM, EISDIR:
                return .permissionDenied("Feed file rejected (symlink or permissions)")
            default:
                return .ioError(err)
            }
        }
        defer { close(fileFd) }

        var fileStat = stat()
        guard fstat(fileFd, &fileStat) == 0 else {
            return .ioError(errno)
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFREG else {
            return .permissionDenied("Feed must be a regular file")
        }
        guard fileStat.st_uid == expectedUID else {
            return .permissionDenied("Feed file owner mismatch")
        }
        guard fileStat.st_nlink == 1 else {
            return .permissionDenied("Feed file must not be hardlinked")
        }
        guard (fileStat.st_mode & 0o022) == 0 else {
            return .permissionDenied("Feed file must not be group/world writable")
        }
        guard fileStat.st_size >= 0 && fileStat.st_size <= Int64(maxFeedBytes) else {
            return .tooLarge
        }

        let fingerprint = FeedFileFingerprint(stat: fileStat)
        if let prev = previousFingerprint, prev == fingerprint {
            return .unchanged(fingerprint)
        }

        var buffer = Data()
        buffer.reserveCapacity(min(maxFeedBytes, Int(fileStat.st_size)))
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fileFd, base, raw.count)
            }
            if n > 0 {
                if buffer.count + n > maxFeedBytes {
                    return .tooLarge
                }
                buffer.append(contentsOf: chunk[0..<n])
            } else if n == 0 {
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                return .ioError(err)
            }
        }
        return .data(buffer, fingerprint)
    }
}
