import AllInOneIMECore
import Foundation

/// `@open`'s content search on Linux: what the Mac's full search reads through Spotlight, kept here as
/// a bounded in-memory index of the home folder's text files, rebuilt with the name index (the same
/// walk, the same lifetime) and never on a key's thread.
///
/// The bounds, said plainly (they are the index's whole size):
/// - only files whose extension names text (the list below) — no binaries, no documents' internals;
/// - at most `maxFileBytes` a file, at most `maxFiles` files, at most `maxTotalBytes` of text in all;
/// - the name index's own exclusions hold (`FileSearchRanking.isNoise`: caches, packages, build
///   output), and a file that isn't UTF-8 text is left out.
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
    static let maxFiles = 20_000
    static let maxTotalBytes = 128 * 1024 * 1024

    /// Path → its text, folded once at build time (a query then folds only its keywords).
    private var texts: [String: String] = [:]

    var count: Int { texts.count }

    /// Reads the eligible files of the name index's walk. Files are read in the walk's order until a
    /// bound is met; what is left out by a bound stays findable by name, as before this index existed.
    func build(from found: [FileSearchRanking.Found]) {
        var built: [String: String] = [:]
        var total = 0
        for file in found {
            guard built.count < Self.maxFiles, total < Self.maxTotalBytes else { break }
            let url = URL(fileURLWithPath: file.path)
            guard Self.textExtensions.contains(url.pathExtension.lowercased()),
                  !FileSearchRanking.isNoise(file.path),
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                  values.isDirectory != true, let size = values.fileSize, size <= Self.maxFileBytes,
                  let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8)
            else { continue }
            built[file.path] = Self.folded(text)
            total += data.count
        }
        texts = built
    }

    /// The paths whose text holds every keyword (folded), in no order — the core ranks them.
    func paths(matching keywords: [String]) -> [String] {
        let folded = keywords.map { Self.folded($0) }.filter { !$0.isEmpty }
        guard !folded.isEmpty else { return [] }
        return texts.filter { _, text in folded.allSatisfy { text.contains($0) } }.map(\.key)
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
