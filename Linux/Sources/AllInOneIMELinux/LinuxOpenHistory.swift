import AllInOneIMECore
import Foundation

/// What `@open` opened, kept between launches: the counterpart of the Mac's `OpenHistoryStore` (which
/// keeps it in the input method's defaults). Here it is a file of the data directory's, written through
/// the platform's private write, read back whole — the history is at most `OpenHistory.limit` paths.
public final class LinuxOpenHistory: @unchecked Sendable {
    public static let shared = LinuxOpenHistory()

    private let file: URL
    private let lock = NSLock()
    private var history: OpenHistory?

    public init(file: URL = CorePaths.dataDir.appendingPathComponent("open-history.json")) {
        self.file = file
    }

    /// The history as it stands (loaded once, then kept).
    public func load() -> OpenHistory {
        lock.lock()
        defer { lock.unlock() }
        if let history { return history }
        var loaded = OpenHistory()
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode(OpenHistory.self, from: data) {
            loaded = decoded
        }
        history = loaded
        return loaded
    }

    /// `path` was opened through `@open` just now: it stands first for the next searches.
    public func record(_ path: String) {
        lock.lock()
        var current = history ?? loadLocked()
        current.record(path)
        history = current
        lock.unlock()
        if let data = try? JSONEncoder().encode(current) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        }
    }

    /// `load` without the lock (the caller holds it).
    private func loadLocked() -> OpenHistory {
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode(OpenHistory.self, from: data) {
            return decoded
        }
        return OpenHistory()
    }
}
