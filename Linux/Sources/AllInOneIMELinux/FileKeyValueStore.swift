import AllInOneIMECore
import Foundation

/// The Linux shell's `KeyValueStore`: the core's small values kept between launches in one JSON file
/// (`LinuxPaths.defaultsFile`), where the Mac's are in UserDefaults and Windows' will be in the registry
/// (`KeyValueStore`'s own note). Values read as another type read as `MemoryKeyValueStore`'s do (a Boolean as "1" or
/// "0", a string as true when it is "true", "yes" or "1", data as neither), so the two shells agree.
///
/// One state per file, shared by every instance over it in this process (the platform's defaults
/// and the autocomplete store are separate instances over the same file, and must not overwrite
/// each other's keys from stale whole-file caches). Across processes, each change takes the
/// file's sidecar lock, re-reads the file, and merges: what another process wrote stands, this
/// process's not-yet-written changes and the new one go on top. A file that doesn't parse is
/// moved aside (`LinuxPrivateFiles.moveAsideCorrupt`) and the store starts empty over a fresh
/// file; when it can't be moved, nothing is written over it. A write that fails is logged and
/// kept as a pending change, retried by the next change — never silently dropped.
public final class FileKeyValueStore: KeyValueStore, @unchecked Sendable {
    private enum Value: Codable, Equatable {
        case data(Data), string(String), bool(Bool)
    }

    /// Everything instances over one file share. `persisted` is the file's content as this
    /// process last read or wrote it; `values` differing from it are changes not yet on disk.
    private final class State: @unchecked Sendable {
        let file: URL
        let lock = NSLock()
        var values: [String: Value]?
        var persisted: [String: Value] = [:]
        var writable = true
        let moveAside: @Sendable (URL) -> URL?
        var lastWriteError: String?

        init(file: URL, moveAside: (@Sendable (URL) -> URL?)?) {
            self.file = file
            self.moveAside = moveAside ?? { LinuxPrivateFiles.moveAsideCorrupt($0) }
        }
    }

    private final class WeakState {
        weak var state: State?
        init(_ state: State) { self.state = state }
    }

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var states: [String: WeakState] = [:]  // under registryLock

    private let state: State
    private var file: URL { state.file }

    public init(file: URL = LinuxPaths.defaultsFile,
                moveAside: (@Sendable (URL) -> URL?)? = nil) {
        let key = file.standardizedFileURL.resolvingSymlinksInPath().path
        Self.registryLock.lock()
        if let existing = Self.states[key]?.state {
            state = existing
        } else {
            let made = State(file: file, moveAside: moveAside)
            Self.states[key] = WeakState(made)
            state = made
        }
        Self.registryLock.unlock()
    }

    /// The last write failure's words, nil when the last write landed (a test reads it; the
    /// failure is also logged where it happens).
    var lastWriteError: String? {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.lastWriteError
    }

    private var lockFile: URL { file.appendingPathExtension("lock") }

    private enum DiskRead {
        case missing
        case values([String: Value])
        /// There but unreadable, or corrupt and unmoved: never read as empty,
        /// never saved over.
        case blocked
    }

    /// The file's values as they stand. No file is `missing` (a file another
    /// process deleted is missing too — its keys must not be resurrected from
    /// this process's cache, `merged` over an empty disk keeps only pending
    /// changes). A file that doesn't parse is moved aside (the caller holds
    /// the locks) and reads as missing, unless the move failed; a read error
    /// (permission, a directory at the name) is `blocked`, not missing.
    private func readDisk() -> DiskRead {
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing:
            state.writable = true
            return .missing
        case .unreadable:
            state.writable = false
            return .blocked
        case let .data(data):
            if let decoded = try? JSONDecoder().decode([String: Value].self, from: data) {
                state.writable = true
                return .values(decoded)
            }
            if state.moveAside(file) == nil,
               FileManager.default.fileExists(atPath: file.path) {
                state.writable = false
                return .blocked
            }
            state.writable = true
            return .missing
        }
    }

    /// The values as they stand, loaded on first use. The state lock is held.
    private func loaded() -> [String: Value] {
        if let values = state.values { return values }
        switch readDisk() {
        case let .values(disk):
            state.values = disk
            state.persisted = disk
            return disk
        case .missing:
            state.values = [:]
            state.persisted = [:]
            return [:]
        case .blocked:
            // Not cached as empty: the next ask retries, and a change made
            // meanwhile is kept pending in memory but never written over it.
            state.values = [:]
            state.persisted = [:]
            return [:]
        }
    }

    /// Another process's writes, taken in before a read: the file re-read under its lock, with
    /// this process's pending changes kept on top. The state lock is held.
    private func refresh() {
        guard state.values != nil else { _ = loaded(); return }
        LinuxPrivateFiles.withFileLock(lockFile) {
            switch readDisk() {
            case let .values(disk):
                state.values = merged(disk: disk)
                state.persisted = disk
            case .missing:
                // Deleted by another process: its keys go, only this process's
                // pending changes stand — a stale cache must not resurrect it.
                state.values = merged(disk: [:])
                state.persisted = [:]
            case .blocked:
                break  // keep memory; writes refuse while blocked
            }
        }
    }

    /// `disk` with this process's pending changes (values that differ from what was last
    /// persisted, deletions included) applied over it. The state lock is held.
    private func merged(disk: [String: Value]) -> [String: Value] {
        guard let values = state.values else { return disk }
        var merged = disk
        for key in Set(values.keys).union(state.persisted.keys) where values[key] != state.persisted[key] {
            merged[key] = values[key]
        }
        return merged
    }

    private func store(_ value: Value?, forKey key: String) {
        state.lock.lock()
        defer { state.lock.unlock() }
        _ = loaded()
        state.values?[key] = value
        LinuxPrivateFiles.withFileLock(lockFile) {
            // Re-read and merge under the lock: a key another process wrote since this one
            // loaded is kept, not overwritten from this process's cache.
            switch readDisk() {
            case let .values(disk):
                state.values = merged(disk: disk)
                state.persisted = disk
            case .missing:
                state.values = merged(disk: [:])
                state.persisted = [:]
            case .blocked:
                break
            }
            guard state.writable, let current = state.values else { return }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try Platform.current.files.writePrivate(JSONEncoder().encode(current), to: file, stagingIn: nil)
                state.persisted = current
                state.lastWriteError = nil
            } catch {
                // Kept pending (values still differ from persisted), retried on the next
                // change, and said out loud: a defaults write must not fail silently.
                state.lastWriteError = error.localizedDescription
                FileHandle.standardError.write(Data(
                    "allinoneime-linux: defaults couldn't be written: \(error.localizedDescription)\n".utf8))
            }
        }
    }

    public func data(forKey key: String) -> Data? {
        state.lock.lock()
        defer { state.lock.unlock() }
        refresh()
        if case let .data(data)? = state.values?[key] { return data }
        return nil
    }

    public func string(forKey key: String) -> String? {
        state.lock.lock()
        defer { state.lock.unlock() }
        refresh()
        switch state.values?[key] {
        case let .string(string)?: return string
        case let .bool(bool)?: return bool ? "1" : "0"
        case .data?, nil: return nil
        }
    }

    public func bool(forKey key: String) -> Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        refresh()
        switch state.values?[key] {
        case let .bool(bool)?: return bool
        case let .string(string)?: return ["true", "yes"].contains(string.lowercased()) || string == "1"
        case .data?, nil: return false
        }
    }

    public func set(_ data: Data, forKey key: String) { store(.data(data), forKey: key) }
    public func set(_ string: String, forKey key: String) { store(.string(string), forKey: key) }
    public func set(_ bool: Bool, forKey key: String) { store(.bool(bool), forKey: key) }
    public func removeValue(forKey key: String) { store(nil, forKey: key) }
}
