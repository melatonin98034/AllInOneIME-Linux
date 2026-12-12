import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// `@open`'s content search on Linux: what the Mac's full search reads through Spotlight, kept here as
/// a bounded in-memory index of the home folder's text files, rebuilt with the name index (the same
/// walk, the same lifetime) and never on a key's thread.
///
/// The bounds, said plainly (they are the index's whole size):
/// - only files whose extension names text (the list below) — no binaries, no documents' internals;
/// - at most `maxFileBytes` a file, at most `maxFiles` files, at most `maxTotalBytes` of text in all;
/// - the name index's own exclusions hold (`FileSearchRanking.isNoise`: caches, packages, build
///   output), and a file that isn't UTF-8 text is left out;
/// - nothing hidden, and nothing of this shell's own (its config and data directories: the config,
///   the clipboard history, the reminders and the notes are the user's private store, never
///   `@open` content) — by the path as walked and by the path it resolves to;
/// - no symlink is followed and only a regular file is read, opened once and read up to the bound
///   from that descriptor: a FIFO can't hold the build open, and a file growing between a size
///   check and the read can't grow the index past its bound.
///
/// A match is every keyword a word in the file's text, case and accents folded — the semantics of the
/// core's `FileSearchRanking.contentPredicate`, answered from memory instead of a predicate.
final class LinuxContentIndex: @unchecked Sendable {
    static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "org", "tex", "log", "csv", "tsv",
        "swift", "c", "h", "m", "cc", "cpp", "cxx", "hpp", "py", "js", "ts", "jsx", "tsx",
        "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "sh", "bash", "zsh",
        "rs", "go", "java", "rb", "php", "sql", "ini", "conf", "cfg", "plist",
    ]
    static let maxFileBytes = 256 * 1024
    static let maxFiles = 5_000
    /// The whole index's text, resident in the engine process for its life (about double
    /// while a rebuild's fresh copy stands beside the old): kept small enough that an
    /// input method holding it is not a memory story of its own.
    static let maxTotalBytes = 32 * 1024 * 1024

    /// Path → its text, folded once at build time (a query then folds only its keywords). Built
    /// into a fresh dictionary and swapped in under the lock; a query copies the reference under
    /// the lock and filters its snapshot, so a rebuild never races a search.
    private var texts: [String: String] = [:]
    /// The folded texts' whole size, for `maxTotalBytes` as entries come
    /// and go between builds (`add`, `remove`).
    private var totalBytes = 0
    private let lock = NSLock()
    /// The directories never indexed, standardized: this shell's own config and data.
    private let excludedDirectories: [String]
    /// Where content may live, resolved: a path that resolves outside it (a symlinked folder
    /// escaping the home folder) is not indexed, however plain its walked name looks.
    private let homeDirectory: String

    init(excludedDirectories: [URL] = [CorePaths.configDir, CorePaths.dataDir, LinuxPaths.dataDir],
         homeDirectory: URL = CorePaths.home) {
        self.excludedDirectories = excludedDirectories.map {
            $0.standardizedFileURL.resolvingSymlinksInPath().path
        }
        self.homeDirectory = homeDirectory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return texts.count
    }

    /// Reads the eligible files of the name index's walk. Files are read in the walk's order until a
    /// bound is met; what is left out by a bound stays findable by name, as before this index existed.
    func build(from found: [FileSearchRanking.Found]) {
        var built: [String: String] = [:]
        var total = 0
        for file in found {
            guard built.count < Self.maxFiles, total < Self.maxTotalBytes else { break }
            guard let text = eligibleText(file.path),
                  total + text.utf8.count <= Self.maxTotalBytes
            else { continue }
            built[file.path] = text
            total += text.utf8.count
        }
        lock.lock()
        texts = built
        totalBytes = total
        lock.unlock()
    }

    /// One file's text, folded, where it may be indexed at all (a text
    /// extension, no noise, nothing hidden or the shell's own, a regular
    /// file within the size bound, UTF-8): the build's and `add`'s one
    /// judgement. Nil where it may not.
    private func eligibleText(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard Self.textExtensions.contains(url.pathExtension.lowercased()),
              !FileSearchRanking.isNoise(path),
              !isExcluded(path),
              let data = Self.readBounded(path, limit: Self.maxFileBytes),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return Self.folded(text)
    }

    /// A file the name index just gained (`LinuxOpenSearch`'s changed
    /// folder re-read), indexed by content too where it is eligible and
    /// the bounds have room: a note created a moment ago is findable by
    /// what it says, not only by its name, without waiting for a rebuild.
    func add(_ path: String) {
        guard let text = eligibleText(path) else { return }
        lock.lock()
        defer { lock.unlock() }
        let replaced = texts[path]?.utf8.count ?? 0
        guard texts[path] != nil || texts.count < Self.maxFiles,
              totalBytes - replaced + text.utf8.count <= Self.maxTotalBytes
        else { return }
        texts[path] = text
        totalBytes += text.utf8.count - replaced
    }

    /// Files the name index lost (deleted, or their folder was): their
    /// text goes with them, so a content search never names a file that
    /// is gone.
    func remove(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock()
        for path in paths {
            if let old = texts.removeValue(forKey: path) {
                totalBytes -= old.utf8.count
            }
        }
        lock.unlock()
    }

    /// The paths whose text holds every keyword (folded), in no order — the core ranks them.
    func paths(matching keywords: [String]) -> [String] {
        let folded = keywords.map { Self.folded($0) }.filter { !$0.isEmpty }
        guard !folded.isEmpty else { return [] }
        lock.lock()
        let snapshot = texts
        lock.unlock()
        return snapshot.filter { _, text in folded.allSatisfy { text.contains($0) } }.map(\.key)
    }

    /// Whether `path` is hidden (any component) or inside one of this shell's own directories —
    /// checked on the path as walked and on where it resolves, so a symlinked folder can't smuggle
    /// the config or the clipboard history in under a plain name.
    private func isExcluded(_ path: String) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        for candidate in [standardized, resolved]
        where candidate.split(separator: "/").contains(where: { $0.hasPrefix(".") && $0 != "." }) {
            return true
        }
        if excludedDirectories.contains(where: { directory in
            standardized == directory || standardized.hasPrefix(directory + "/")
                || resolved == directory || resolved.hasPrefix(directory + "/")
        }) { return true }
        // A symlink somewhere in the path moved the file: it stays indexable only where it still
        // resolves inside the home folder (the home folder itself may be a symlink).
        return resolved != standardized
            && resolved != homeDirectory && !resolved.hasPrefix(homeDirectory + "/")
    }

    /// A regular file's bytes, at most `limit`, from one descriptor: `O_NOFOLLOW` refuses a
    /// symlink, the `fstat` refuses anything that isn't a regular file (a FIFO, a device), and
    /// the read stops one byte past the limit — a file over it, or grown over it since the walk,
    /// is left out whole rather than indexed in part.
    static func readBounded(_ path: String, limit: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= limit else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let wanted = min(buffer.count, limit + 1 - data.count)
            let read = buffer.withUnsafeMutableBytes { Glibc.read(fd, $0.baseAddress, wanted) }
            if read < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if read == 0 { break }
            data.append(buffer, count: read)
        }
        return data.count <= limit ? data : nil
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
