import AllInOneIMECore
import Foundation

/// The scheme data the language pack carries and rime-ice hasn't — Quick's above all (`PinyinScheme.quickData`,
/// and Zhuyin's and Wubi's lists with it, and the Cangjie shape table): on the Mac the app carries Zhuyin's
/// and Wubi's itself and links them into the pack; the pack is the one place all of them live for this shell.
/// librime reads schemas and dictionaries from the user folder as well as the shared one, so what the pack
/// has is linked into the user folder (`LinuxRimeFollow` calls this before it writes the schema list), and
/// the list is then written against the user folder for those schemes. A link whose pack file is gone is
/// taken down again, so a removed pack doesn't leave a dangling schema behind.
public enum LinuxPackRimeData {
    /// Every file linked, by scheme: Quick's, Zhuyin's, Wubi's, and the shape-code table Quick's
    /// dictionary and the Cangjie shape codes read (`aux_code/…`, linked with its folder).
    public static let names: [String] = PinyinScheme.quickData + PinyinScheme.zhuyinData + PinyinScheme.wubiData
        + ["aux_code/cangjie5_quick_code.txt", "essay.txt"]

    /// Where the data can also live when the published pack hasn't it yet: a folder in the shell's
    /// data directory (`rime-pack-data`), filled from the same upstream repositories the pack is
    /// made from (rime-quick, rime-cangjie — the published zh-pinyin 1.0.0 predates the pack's
    /// 1.1.0, the first with Quick's data, so a machine that can only have 1.0.0 stages the data
    /// here; the pack, once installed with it, takes precedence again).
    public static var stagedDataDir: URL {
        CorePaths.dataDir.appendingPathComponent("rime-pack-data", isDirectory: true)
    }

    /// What a link pass did: the names now in place, and the names that couldn't be put there (a
    /// user's own file or link standing at the name with other content, a folder that refused) —
    /// reported, never silently counted as placed.
    public struct LinkReport: Equatable, Sendable {
        public var placed: [String] = []
        public var failures: [String] = []
    }

    /// Links what the Chinese pack's data offers into `userDir`; returns the names now in place
    /// there. Each name is taken from the first of the two sources that has it — the installed pack
    /// first, the staged data behind it (an installed 1.0.0 pack hasn't Quick's files at all, so
    /// the staged ones stand in for exactly those names, and a later pack with them takes over).
    ///
    /// Only this shell's own links are made, replaced or taken down: a link is ours where it points
    /// into one of the two sources. A user's own symlink at a name (pointing anywhere else) is left
    /// exactly as it is, and a real file there stands only where its content is the source's own —
    /// a different file is the user's, left alone and reported, never counted as the pack's data.
    @discardableResult
    public static func link(into userDir: URL, store: LanguagePackStore = LanguagePackStore()) -> [String] {
        linkReport(into: userDir, store: store).placed
    }

    @discardableResult
    public static func linkReport(into userDir: URL,
                                  store: LanguagePackStore = LanguagePackStore()) -> LinkReport {
        let pack = LanguagePack.chinesePinyin
        let sources = (store.installed(pack) != nil ? [store.folder(pack)] : []) + [stagedDataDir]
        return linkReport(into: userDir, sources: sources)
    }

    static func linkReport(into userDir: URL, sources: [URL]) -> LinkReport {
        let fm = FileManager.default
        var report = LinkReport()
        for name in names {
            // The first source holding this name (the pack, then the staged data).
            let from = sources.lazy.map { $0.appendingPathComponent(name) }
                .first { fm.fileExists(atPath: $0.path) } ?? sources[0].appendingPathComponent(name)
            let at = userDir.appendingPathComponent(name)
            let exists = fm.fileExists(atPath: from.path)
            if let destination = try? fm.destinationOfSymbolicLink(atPath: at.path) {
                if exists, destination == from.path { report.placed.append(name); continue }
                guard isOurs(destination, sources: sources) else {
                    // The user's own link: left as it is. It counts as placed only where what it
                    // points at is the source's content (they linked the same data themselves).
                    if exists, sameContent(at, from) { report.placed.append(name) }
                    else { report.failures.append(name) }
                    continue
                }
                do {
                    try fm.removeItem(at: at)  // ours, stale or the pack's file gone: the link goes
                } catch {
                    report.failures.append(name)
                    log("the stale link for \(name) couldn't be removed: \(error.localizedDescription)")
                    continue
                }
            } else if fm.fileExists(atPath: at.path) {
                // A real file there: the pack's own copy stands, the user's own (other content) is
                // left as it is and said so, not silently taken for the pack's data.
                if exists, sameContent(at, from) { report.placed.append(name) }
                else if exists {
                    report.failures.append(name)
                    log("\(name) in the Rime user folder is a different file from the pack's; left as it is")
                }
                continue
            }
            guard exists else { continue }
            do {
                try fm.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(at: at, withDestinationURL: from)
                report.placed.append(name)
            } catch {
                // A link that can't be made (a read-only folder): reported, so the caller can
                // retry at the next focus instead of believing the scheme's data is there.
                report.failures.append(name)
                log("the pack's \(name) couldn't be linked into the Rime user folder: \(error.localizedDescription)")
            }
        }
        return report
    }

    /// Whether a link's destination is one this shell made: inside one of the sources it links from.
    static func isOurs(_ destination: String, sources: [URL]) -> Bool {
        let path = (destination as NSString).standardizingPath
        return sources.contains { source in
            let root = (source.path as NSString).standardizingPath
            return path == root || path.hasPrefix(root + "/")
        }
    }

    /// Whether two files hold the same bytes (a real file standing where a link would go):
    /// chunked and bounded (`LinuxPrivateFiles.filesHaveSameContent`) — a huge
    /// file or a FIFO at either name is answered no, never read whole.
    static func sameContent(_ a: URL, _ b: URL) -> Bool {
        LinuxPrivateFiles.filesHaveSameContent(a, b)
    }

    private static func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: \(what)\n".utf8))
    }

    /// Whether Quick's schema is where librime or the schema list can see it: in the shared folder
    /// (a build that carries it) or linked into the user folder from the pack.
    public static func quickAvailable(shared: URL, userDir: URL) -> Bool {
        FileManager.default.fileExists(atPath: shared.appendingPathComponent("quick5.schema.yaml").path)
            || FileManager.default.fileExists(atPath: userDir.appendingPathComponent("quick5.schema.yaml").path)
    }
}
