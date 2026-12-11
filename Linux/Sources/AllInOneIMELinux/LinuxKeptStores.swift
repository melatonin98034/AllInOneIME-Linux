import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// A file's identity for "has it changed since it was read": inode, size, and the modification and
/// status-change times to the nanosecond, from one `stat` (following a link, so a linked file edited
/// in place is seen). Size and a seconds-granularity date alone miss the rewrite that matters here —
/// the same size, within the same second, or with its date put back: an atomic save is a new inode,
/// and ctime moves on every write and cannot be set back. Nil: no such file (or it cannot be stat'ed).
struct LinuxFileStamp: Equatable, Sendable {
    var inode: UInt64
    /// A regular file, not a FIFO or device standing at its name (which a read could wait on).
    var isRegular: Bool
    var size: Int64
    var modifiedSeconds: Int64
    var modifiedNanoseconds: Int64
    var changedSeconds: Int64
    var changedNanoseconds: Int64

    static func of(_ url: URL) -> LinuxFileStamp? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return LinuxFileStamp(inode: UInt64(info.st_ino), isRegular: (info.st_mode & S_IFMT) == S_IFREG,
                              size: Int64(info.st_size),
                              modifiedSeconds: Int64(info.st_mtim.tv_sec),
                              modifiedNanoseconds: Int64(info.st_mtim.tv_nsec),
                              changedSeconds: Int64(info.st_ctim.tv_sec),
                              changedNanoseconds: Int64(info.st_ctim.tv_nsec))
    }
}

/// The user's jargon list, re-read only when its file changes: the counterpart of the Mac's
/// `LiveJargon`. Asked for on panel updates, so the common case is one `stat` against the stamp the
/// entries were read at; a missing file is an empty list, as `JargonLibrary.load` has it.
public final class LinuxJargonCache: @unchecked Sendable {
    public static let shared = LinuxJargonCache()

    private let lock = NSLock()
    private var cached: (url: URL, stamp: LinuxFileStamp?, entries: [JargonEntry])?

    public init() {}

    public func entries(for config: Config) -> [JargonEntry] { entries(at: config.jargonURL) }

    public func entries(at url: URL) -> [JargonEntry] {
        let stamp = LinuxFileStamp.of(url)
        lock.lock()
        if let cached, cached.url == url, cached.stamp == stamp {
            lock.unlock()
            return cached.entries
        }
        lock.unlock()
        // Read outside the lock (a field's key must not wait behind another's read). A slower read
        // landing after a newer one stores its older stamp with it, so the next ask sees the stamp
        // move and reads again — the cache can be a step behind, never stuck behind.
        let entries = stamp?.isRegular == true ? JargonLibrary.load(from: url) : []
        lock.lock()
        cached = (url, stamp, entries)
        lock.unlock()
        return entries
    }
}

/// How much each @ command is used (the order of the command list), shared by every field and kept
/// across launches: the counterpart of the Mac's `CommandUsageStore`, which keeps the same JSON
/// (`CommandUsage`'s own coding) in UserDefaults; here it is a file of the data directory's, as
/// `@open`'s history is (`LinuxOpenHistory`). Re-read where its stamp has moved, so a save from
/// another process is seen; a file that doesn't parse is moved aside rather than overwritten, and
/// one that cannot be moved (or read) is never saved over.
public final class LinuxCommandUsageStore: @unchecked Sendable {
    public static let shared = LinuxCommandUsageStore()

    private let file: URL
    private let lock = NSLock()
    private var cached: (stamp: LinuxFileStamp?, usage: CommandUsage)?
    /// The file is there but unreadable, or corrupt and unmoved: saves refuse to go over it.
    private var saveBlocked = false

    public init(file: URL = CorePaths.dataDir.appendingPathComponent("command-usage.json")) {
        self.file = file
    }

    public func load() -> CommandUsage {
        lock.lock()
        defer { lock.unlock() }
        let stamp = LinuxFileStamp.of(file)
        if let cached, cached.stamp == stamp { return cached.usage }
        let usage = readLocked()
        cached = (LinuxFileStamp.of(file), usage)
        return usage
    }

    public func save(_ usage: CommandUsage) {
        lock.lock()
        defer { lock.unlock() }
        // Another process may have left a corrupt file since the last load: look before writing
        // over whatever stands there now, not only over what was there when this store last read.
        if cached?.stamp != LinuxFileStamp.of(file) { _ = readLocked() }
        guard !saveBlocked else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Platform.current.files.writePrivate(JSONEncoder().encode(usage), to: file, stagingIn: nil)
            cached = (LinuxFileStamp.of(file), usage)
        } catch {
            // Kept in memory for this process (the next save tries the file again), and said.
            cached = (cached?.stamp, usage)
            FileHandle.standardError.write(Data(
                "allinoneime-linux: command usage couldn't be written: \(error.localizedDescription)\n".utf8))
        }
    }

    /// The file as it stands; the caller holds the lock. Sets `saveBlocked` as it finds it.
    private func readLocked() -> CommandUsage {
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing:
            saveBlocked = false
            return CommandUsage()
        case .unreadable:
            saveBlocked = true
            return CommandUsage()
        case let .data(data):
            if let usage = try? JSONDecoder().decode(CommandUsage.self, from: data) {
                saveBlocked = false
                return usage
            }
            saveBlocked = LinuxPrivateFiles.moveAsideCorrupt(file) == nil
                && FileManager.default.fileExists(atPath: file.path)
            return CommandUsage()
        }
    }
}

/// The recent `@question`s, shared by every field and kept across launches: the counterpart of the
/// Mac's `QuestionHistoryStore`, over the core's own file (`QuestionHistory.defaultURL`, its format
/// and its locked `updateLater` write — a file that can't be read is set aside there, never written
/// over). Read again only where its stamp has moved (deleted or put back by hand, it is as the file
/// says); a question recorded is shown at once while its write goes on behind it, as on the Mac.
public final class LinuxQuestionHistoryStore: @unchecked Sendable {
    public static let shared = LinuxQuestionHistoryStore()

    private let file: URL
    private let lock = NSLock()
    private var cached: (stamp: LinuxFileStamp?, history: QuestionHistory)?
    /// Writes handed to the core's queue and not landed yet: the list as shown stands meanwhile.
    private var pending = 0
    private let writes = DispatchGroup()

    public init(file: URL = QuestionHistory.defaultURL) {
        self.file = file
    }

    public func load() -> QuestionHistory {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    /// `load` with the lock held, so `record` can take the list shown and put its entry on it as
    /// one step: two fields recording at once each show both questions, not each only its own.
    private func loadLocked() -> QuestionHistory {
        if pending > 0, let cached { return cached.history }
        let stamp = LinuxFileStamp.of(file)
        if let cached, cached.stamp == stamp { return cached.history }
        let history = stamp == nil ? QuestionHistory() : Self.read(file)
        cached = (stamp, history)
        return history
    }

    /// `entry` was answered just now.
    public func record(_ entry: QuestionHistory.Entry) {
        lock.lock()
        var shown = loadLocked()
        shown.record(entry)
        cached = (cached?.stamp, shown)
        pending += 1
        lock.unlock()
        writes.enter()
        QuestionHistory.updateLater(at: file, { $0.record(entry) }) { [self] outcome in
            lock.lock()
            pending -= 1
            // Once all are written the file is read again (with whatever else landed in it).
            if pending == 0 { cached = nil }
            lock.unlock()
            if case let .failure(error) = outcome {
                FileHandle.standardError.write(Data(
                    "allinoneime-linux: recent questions couldn't be saved: \(error.localizedDescription)\n".utf8))
            }
            writes.leave()
        }
    }

    /// Waits for the writes `record` handed off (a test's round trip, a shutdown's last chance).
    public func flush() { writes.wait() }

    /// The file's questions, read bounded: the core's `QuestionHistory.load` reads it whole, and a
    /// hand-edited file of any size standing at its name must not be read whole on a key. The
    /// decoder is the core's own (ISO-8601 dates), so the format is the Mac's. Anything unreadable
    /// or unparseable is an empty list here; the next write sets such a file aside (`updateLater`).
    private static func read(_ file: URL) -> QuestionHistory {
        guard case let .data(data) = LinuxPrivateFiles.readStoreFile(file, limit: 4 * 1024 * 1024) else {
            return QuestionHistory()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let history = try? decoder.decode(QuestionHistory.self, from: data) else {
            return QuestionHistory()
        }
        return QuestionHistory(entries: history.entries)
    }
}
