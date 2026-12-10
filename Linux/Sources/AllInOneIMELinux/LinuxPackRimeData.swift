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
        + ["aux_code/cangjie5_quick_code.txt"]

    /// Links what the installed Chinese pack has into `userDir`; returns the names now in place there.
    /// Only links are made or replaced: a real file of the user's at a name is left as it is (theirs wins).
    @discardableResult
    public static func link(into userDir: URL, store: LanguagePackStore = LanguagePackStore()) -> [String] {
        let pack = LanguagePack.chinesePinyin
        guard store.installed(pack) != nil else { return [] }
        let source = store.folder(pack)
        let fm = FileManager.default
        var placed: [String] = []
        for name in names {
            let from = source.appendingPathComponent(name)
            let at = userDir.appendingPathComponent(name)
            let exists = fm.fileExists(atPath: from.path)
            if let destination = try? fm.destinationOfSymbolicLink(atPath: at.path) {
                if exists, destination == from.path { placed.append(name); continue }
                try? fm.removeItem(at: at)  // stale or the pack's file is gone: the link goes
            } else if fm.fileExists(atPath: at.path) {
                placed.append(name)  // a real file there (the pack's own copy, or the user's): stands
                continue
            }
            guard exists else { continue }
            try? fm.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try fm.createSymbolicLink(at: at, withDestinationURL: from)
                placed.append(name)
            } catch {
                // A link that can't be made (a read-only folder): the scheme stays unlisted, as
                // `applySchemaList` leaves an unlisted scheme's typing as it was.
            }
        }
        return placed
    }

    /// Whether Quick's schema is where librime or the schema list can see it: in the shared folder
    /// (a build that carries it) or linked into the user folder from the pack.
    public static func quickAvailable(shared: URL, userDir: URL) -> Bool {
        FileManager.default.fileExists(atPath: shared.appendingPathComponent("quick5.schema.yaml").path)
            || FileManager.default.fileExists(atPath: userDir.appendingPathComponent("quick5.schema.yaml").path)
    }
}
