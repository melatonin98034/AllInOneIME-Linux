import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Small filesystem guards the shell's stores share (review batch 2): a corrupt file is moved
/// aside rather than overwritten, a temporary file holding something private is created
/// exclusively at 0600 under an unpredictable name, and a sidecar lock file serializes writers
/// across processes. Internal: each store says what it does with these.
public enum LinuxPrivateFiles {
    /// Moves a file that didn't parse aside (`<name>.corrupt-<stamp>-<random>`, beside it) so the
    /// store can start empty without destroying what was there. The moved file is tightened to
    /// 0600 (it may hold clipboard text or reminders). Returns where it went, or nil when the
    /// move failed — the caller then must not overwrite the original.
    @discardableResult
    static func moveAsideCorrupt(_ file: URL) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        let stamp = formatter.string(from: Date())
        for _ in 0..<8 {
            let aside = file.deletingLastPathComponent().appendingPathComponent(
                "\(file.lastPathComponent).corrupt-\(stamp)-\(UUID().uuidString.prefix(8).lowercased())")
            // `link` + `unlink`, never `rename` (batch 7 S5): rename silently
            // overwrites a destination that already stands there, so the
            // EEXIST retry below could never fire and an earlier aside file
            // could be destroyed. link refuses an existing name (EEXIST: a
            // real retry with a fresh name), a directory (EPERM: left whole,
            // the caller must not overwrite it), and on Linux links a symlink
            // itself rather than its target.
            if link(file.path, aside.path) == 0 {
                if unlink(file.path) != 0 {
                    // Couldn't take the original away: undo the link rather
                    // than report a move that didn't happen.
                    unlink(aside.path)
                    break
                }
                // Tighten only a regular file, through a no-follow descriptor:
                // a symlink moved aside must not chmod whatever it points at.
                let fd = open(aside.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                if fd >= 0 {
                    var info = stat()
                    if fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG {
                        fchmod(fd, 0o600)
                    }
                    close(fd)
                }
                FileHandle.standardError.write(Data(
                    "allinoneime-linux: \(file.lastPathComponent) didn't parse; moved aside to \(aside.lastPathComponent)\n".utf8))
                return aside
            }
            if errno == ENOENT { return nil }  // already gone: nothing to preserve
            if errno != EEXIST { break }
        }
        FileHandle.standardError.write(Data(
            "allinoneime-linux: \(file.lastPathComponent) didn't parse and couldn't be moved aside; leaving it alone\n".utf8))
        return nil
    }

    /// A store file as read: no file, its bytes, or a file that is there but
    /// couldn't be read (permission, a directory or FIFO standing at the name,
    /// past the size a store may be). The third is not the first: a store that
    /// read a failure as "empty" and saved over it would destroy what it
    /// couldn't read — every store here refuses to save over `unreadable`, and
    /// over a corrupt file that couldn't be moved aside, alike.
    enum StoreFileRead {
        case missing
        case data(Data)
        case unreadable
    }

    static func readStoreFile(_ file: URL, limit: Int = 64 * 1024 * 1024) -> StoreFileRead {
        let fd = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            return (errno == ENOENT || errno == ENOTDIR) ? .missing : .unreadable
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= limit else { return .unreadable }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return .unreadable
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if data.count > limit { return .unreadable }
        }
        return .data(data)
    }

    /// Where a short-lived private file goes: the session's runtime directory (0700, tmpfs,
    /// cleared at logout) when there is one, else the system temporary directory.
    static var privateDirectory: URL {
        if let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"], !runtime.isEmpty {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: runtime, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return URL(fileURLWithPath: runtime, isDirectory: true)
            }
        }
        return FileManager.default.temporaryDirectory
    }

    /// Creates an empty file only this user can read, under an unpredictable name, refusing to
    /// follow or reuse anything already there (`O_CREAT|O_EXCL`, 0600 from the first moment).
    /// The caller owns the handle and the file (and deleting it).
    static func makePrivateTempFile(prefix: String, suffix: String = "",
                                    in directory: URL = privateDirectory) throws -> (url: URL, handle: FileHandle) {
        for _ in 0..<16 {
            let url = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())\(suffix)")
            let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            if fd >= 0 { return (url, FileHandle(fileDescriptor: fd, closeOnDealloc: true)) }
            if errno != EEXIST { break }
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                      userInfo: [NSLocalizedDescriptionKey: "couldn't create a private temporary file"])
    }

    /// `makePrivateTempFile` with `data` written and the file closed: what a prompt or a script
    /// is handed over in, instead of an argument every local user can read from `/proc`.
    static func writePrivateTempFile(_ data: Data, prefix: String, suffix: String = "",
                                     in directory: URL = privateDirectory) throws -> URL {
        let (url, handle) = try makePrivateTempFile(prefix: prefix, suffix: suffix, in: directory)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }

    /// Writes `data` to a new 0600 file at exactly `url`, refusing anything already there.
    static func writePrivateFile(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "couldn't create \(url.lastPathComponent)"])
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Creates a 0700 directory under an unpredictable name in the runtime directory, for a
    /// private file that must keep a particular name inside it. The caller deletes it.
    static func makePrivateTempDirectory(prefix: String,
                                         in directory: URL = privateDirectory) throws -> URL {
        for _ in 0..<16 {
            let url = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())",
                                                       isDirectory: true)
            if mkdir(url.path, 0o700) == 0 { return url }
            if errno != EEXIST { break }
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                      userInfo: [NSLocalizedDescriptionKey: "couldn't create a private temporary directory"])
    }

    /// A regular file's first `limit` bytes, or nil where it is not a regular file, is a
    /// symlink (never followed: a link planted in a notes/contacts folder must not pull in
    /// whatever it points at), or cannot be read. `O_NONBLOCK` so a FIFO answers at once
    /// instead of holding the reader; the size is checked on the opened file, and at most
    /// `limit` bytes are read whatever it claims.
    static func readBounded(_ url: URL, limit: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < limit {
            let wanted = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, wanted) }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    /// Whether two files hold the same bytes, read in chunks from descriptors
    /// opened once: both regular files (a FIFO or device answers no, without
    /// blocking), the same size, and at most `limit` — a huge file standing
    /// where a dictionary would go is not read whole to find that out. Links
    /// are followed (the caller is comparing a user's link's target with the
    /// pack's file), but what they point at must still be a regular file.
    static func filesHaveSameContent(_ a: URL, _ b: URL, limit: Int = 64 * 1024 * 1024) -> Bool {
        func opened(_ url: URL) -> (fd: Int32, size: Int64)? {
            let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size <= limit else { close(fd); return nil }
            return (fd, Int64(info.st_size))
        }
        guard let left = opened(a), let right = opened(b) else { return false }
        defer { close(left.fd); close(right.fd) }
        guard left.size == right.size else { return false }
        var leftBuffer = [UInt8](repeating: 0, count: 64 * 1024)
        var rightBuffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let leftCount = leftBuffer.withUnsafeMutableBytes { read(left.fd, $0.baseAddress, $0.count) }
            let rightCount = rightBuffer.withUnsafeMutableBytes { read(right.fd, $0.baseAddress, $0.count) }
            if leftCount < 0 || rightCount < 0 {
                if errno == EINTR { continue }
                return false
            }
            if leftCount != rightCount { return false }
            if leftCount == 0 { return true }
            if leftBuffer[..<leftCount] != rightBuffer[..<rightCount] { return false }
        }
    }

    /// Stale private temp files of ours (`prefix`-…`suffix`) in `directory`,
    /// older than `age`, removed: a terminal that never ran its shell, a
    /// dictation whose process died — their 0600 files (a prompt, a voice)
    /// must not linger in the runtime directory for the session. Only plain
    /// regular files with our name shape; a symlink at such a name is left
    /// (never followed, never unlinked through).
    static func sweepStaleTempFiles(prefix: String, suffix: String, olderThan age: TimeInterval,
                                    in directory: URL = privateDirectory, now: Date = Date()) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return }
        for name in names where name.hasPrefix(prefix + "-") && name.hasSuffix(suffix) {
            let url = directory.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  now.timeIntervalSince1970 - TimeInterval(info.st_mtim.tv_sec) > age else { continue }
            unlink(url.path)
        }
    }

    /// Whether `id` is a plain hex digest and nothing else — the only shape a clipboard image's
    /// id (its SHA-256) ever has, so a stored id can never walk out of the images folder.
    static func isHexID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.allSatisfy { $0.isHexDigit }
    }

    /// Runs `body` holding an exclusive advisory lock on `lockFile` (created 0600 beside the
    /// file it guards), so two processes' read-modify-write cycles don't interleave. The lock is
    /// best-effort machinery: when it can't be taken (a filesystem without locks), `body` still
    /// runs — the in-process lock and the re-read-merge remain.
    static func withFileLock<T>(_ lockFile: URL, _ body: () -> T) -> T {
        try? FileManager.default.createDirectory(at: lockFile.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // O_NOFOLLOW (batch 7 S5): a symlink planted at the lock's name is
        // refused, never followed to lock (or create) whatever it points at;
        // the body still runs, unlocked, as it does on any lock failure.
        let fd = open(lockFile.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        _ = flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        return body()
    }
}

extension LinuxPrivateFiles {
    /// A lock held for as long as the returned handle lives, taken without waiting: nil where
    /// another process already holds it (the reminder daemon's singleton). The file stays; the
    /// lock itself is the kernel's, released however the holder ends.
    public static func tryLock(_ lockFile: URL) -> FileHandle? {
        try? FileManager.default.createDirectory(at: lockFile.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(lockFile.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
