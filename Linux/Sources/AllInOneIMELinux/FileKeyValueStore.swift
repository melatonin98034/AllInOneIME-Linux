import AllInOneIMECore
import Foundation

/// The Linux shell's `KeyValueStore`: the core's small values kept between launches in one JSON file
/// (`LinuxPaths.defaultsFile`), where the Mac's are in UserDefaults and Windows' will be in the registry
/// (`KeyValueStore`'s own note). Values read as another type read as `MemoryKeyValueStore`'s do (a Boolean as "1" or
/// "0", a string as true when it is "true", "yes" or "1", data as neither), so the two shells agree.
///
/// The whole file is read once, at the first value asked for, and written back on each change, atomically, through
/// the platform's file ops. A file that doesn't parse is left alone and the store runs in memory only, until a write
/// replaces it.
public final class FileKeyValueStore: KeyValueStore, @unchecked Sendable {
    private enum Value: Codable {
        case data(Data), string(String), bool(Bool)
    }

    private let file: URL
    private let lock = NSLock()
    private var values: [String: Value]?
    /// False once the file was found not to parse: nothing is written over it from this store.
    private var writable = true

    public init(file: URL = LinuxPaths.defaultsFile) { self.file = file }

    private func loaded() -> [String: Value] {
        if let values { return values }
        var loaded: [String: Value] = [:]
        if let data = try? Data(contentsOf: file) {
            if let decoded = try? JSONDecoder().decode([String: Value].self, from: data) {
                loaded = decoded
            } else {
                writable = false
            }
        }
        values = loaded
        return loaded
    }

    private func store(_ value: Value?, forKey key: String) {
        lock.lock()
        var current = loaded()
        current[key] = value
        values = current
        if writable, let data = try? JSONEncoder().encode(current) {
            try? Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        }
        lock.unlock()
    }

    public func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if case let .data(data)? = loaded()[key] { return data }
        return nil
    }

    public func string(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        switch loaded()[key] {
        case let .string(string)?: return string
        case let .bool(bool)?: return bool ? "1" : "0"
        case .data?, nil: return nil
        }
    }

    public func bool(forKey key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch loaded()[key] {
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
