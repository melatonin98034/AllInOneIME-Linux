import AllInOneIMECore
import Foundation

/// What `@open` opened, kept between launches: the counterpart of the Mac's `OpenHistoryStore` (which
/// keeps it in the input method's defaults). Here it is a file of the data directory's, written through
/// the platform's private write, read back whole — the history is at most `OpenHistory.limit` paths.
public final class LinuxOpenHistory: @unchecked Sendable {
    public static let shared = LinuxOpenHistory()

    private let file: URL
    private let moveAside: @Sendable (URL) -> URL?
    private let lock = NSLock()
    private var history: OpenHistory?
    /// Corrupt-and-unmoved or unreadable: records refuse to save over it.
    private var saveBlocked = false

    public init(file: URL = CorePaths.dataDir.appendingPathComponent("open-history.json"),
                moveAside: (@Sendable (URL) -> URL?)? = nil) {
        self.file = file
        self.moveAside = moveAside ?? { LinuxPrivateFiles.moveAsideCorrupt($0) }
    }

    /// The history as it stands (loaded once, then kept).
    public func load() -> OpenHistory {
        lock.lock()
        defer { lock.unlock() }
        if let history { return history }
        let loaded = loadLocked()
        if !saveBlocked { history = loaded }
        return loaded
    }

    /// `path` was opened through `@open` just now: it stands first for the next searches.
    /// The write stays under the lock: released first, two records could land on
    /// disk out of order and the older snapshot would win the file while memory
    /// held the newer one.
    public func record(_ path: String) {
        lock.lock()
        defer { lock.unlock() }
        var current = history ?? loadLocked()
        guard !saveBlocked else { return }
        current.record(path)
        history = current
        if let data = try? JSONEncoder().encode(current) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            do {
                try Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
            } catch {
                FileHandle.standardError.write(Data(
                    "allinoneime-linux: open history couldn't be written: \(error.localizedDescription)\n".utf8))
            }
        }
    }

    /// `load` without the lock (the caller holds it). A file that doesn't parse is moved
    /// aside, so the next record doesn't overwrite what was there.
    private func loadLocked() -> OpenHistory {
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing:
            saveBlocked = false
            return OpenHistory()
        case .unreadable:
            saveBlocked = true
            return OpenHistory()
        case let .data(data):
            if let decoded = try? JSONDecoder().decode(OpenHistory.self, from: data) {
                saveBlocked = false
                return decoded
            }
            if moveAside(file) == nil, FileManager.default.fileExists(atPath: file.path) {
                saveBlocked = true
            } else {
                saveBlocked = false
            }
            return OpenHistory()
        }
    }
}
