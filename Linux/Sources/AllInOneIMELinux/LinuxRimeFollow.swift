import AllInOneIMECore
import Foundation

/// Rime's data follows the settings on Linux, as `RimeFuzzy.follow` does on the Mac: the patch for the
/// fuzzy pinyin pairs the config turns on, for the characters Chinese is typed in and the shape codes
/// picked, written by the core's own `FuzzyPinyin.apply` into the Rime user folder — with it, the filter
/// of the candidates removed (`RemovedCandidates.luaFilter`), so written with no pairs too — and the
/// schema list for the way of typing picked (`PinyinScheme.applySchemaList`); Rime deployed again when
/// either changed. The personal dictionaries are followed the same way: an import or removal (the
/// Dictionary page's, through the store) rewrites the patch itself, so only the deployment is owed,
/// and it is made when the store's list is seen changed. Asked at every focus
/// (`SessionBridge.focusIn`), with the config as it then is: a change made in the settings (or by
/// another shell, in the same file) is written and deployed before the field types, as a Mac field's
/// focus follows it. Nothing while the config file doesn't parse (nil): its defaults aren't the
/// user's fuzzy pinyin.
public enum LinuxRimeFollow {
    /// What the patch and the schema list were last written for (`follow`); nil: not written yet.
    private struct Written: Equatable {
        var ids: [String]
        var characters: ChineseCharacters
        var scheme: PinyinScheme
        var shapeCode: ShapeCode?
    }

    /// What was last written, and whether its schema list was written anew, behind the core's lock (the
    /// Mac's `RimeFuzzy` statics are main-actor's; a focus here is the engine's one thread, and a test's
    /// another).
    private struct State {
        var written: Written?
        /// The last `write` wrote the schema list anew (another scheme picked): librime deploys it.
        var schemaListWritten = false
        /// The personal dictionaries the store held at the last focus (their names and counts, one
        /// string): an import or removal made elsewhere (the settings window, the config tool) changes
        /// it, and the deployment follows, as a settings change does. Nil: not seen yet — the start's
        /// own deployment already holds what the folder then had, so the first sighting only records.
        var dictionaries: String?
    }

    private static let state = Locked(initialState: State())

    /// The settings read again (a field focused): written again and deployed again when the fuzzy pairs,
    /// the characters, the way of typing or the shape codes differ from the patch's. A test resets the
    /// memory (`reset`); the engine's own start is no part of it — before Rime starts there is nothing
    /// to deploy, and its first deployment compiles the folder as it finds it.
    public static func follow() {
        guard RimeServiceLinux.shared.isStarted, let config = try? Config.load() else { return }
        // The store's list first: a change there deploys again even when the settings are as they
        // were (the patch on disk is already the import's own; only the deployment is missing).
        let stamp = dictionariesStamp()
        let dictionariesChanged = state.withLock { state -> Bool in
            defer { state.dictionaries = stamp }
            return state.dictionaries != nil && state.dictionaries != stamp
        }
        let wanted = Written(ids: config.fuzzyPinyin, characters: config.typedChinese,
                             scheme: config.typedPinyin, shapeCode: config.typedShapeCode)
        if state.withLock({ $0.written }) != wanted {
            write(wanted)
        } else if dictionariesChanged {
            RimeServiceLinux.shared.redeploy()
        }
    }

    /// The personal dictionaries as one string (name and entry count each): the store read at a
    /// focus, small files only. A store that can't be read says the same thing every time, so a
    /// broken folder redeploys once at most, not at every focus.
    private static func dictionariesStamp() -> String {
        let store = PersonalDictionaryStore(
            userDirectory: LinuxPaths.rimeUserDir,
            schema: LinuxPaths.rimeSharedDir.appendingPathComponent("rime_ice.schema.yaml"))
        guard let dictionaries = try? store.list() else { return "unreadable" }
        return dictionaries.map { "\($0.name)=\($0.entryCount)" }.joined(separator: ",")
    }

    /// Forgets what was written (`follow` writes it anew at the next focus): a test's, and a caller that
    /// changed the user folder under the service (an acceptance restoring one).
    public static func reset() {
        state.withLock { $0.written = nil; $0.dictionaries = nil }
    }

    /// Writes (or removes) the patch, and the schema list; deploys Rime again when either changed.
    /// Whatever came of it: tried once for these settings, not again at every focus (`written` is set
    /// either way, as the Mac's `follow` sets its own).
    private static func write(_ wanted: Written) {
        state.withLock { $0.schemaListWritten = false }
        defer { state.withLock { $0.written = wanted } }
        let userDir = LinuxPaths.rimeUserDir, shared = LinuxPaths.rimeSharedDir
        // The pack's scheme data first (Quick's, Zhuyin's, Wubi's): linked into the user folder,
        // where librime reads it too — the schema list for one of those schemes is then written
        // against the user folder, whose files the list's check can see.
        LinuxPackRimeData.link(into: userDir)
        let packSchemes: [PinyinScheme] = [.quick, .zhuyin, .wubi]
        let listedAgainst = packSchemes.contains(wanted.scheme)
            && FileManager.default.fileExists(atPath: userDir.appendingPathComponent("\(wanted.scheme.schema).schema.yaml").path)
            ? userDir : shared
        do {
            let wrote = try PinyinScheme.applySchemaList(wanted.scheme, userDir: userDir, sharedData: listedAgainst) == .written
            state.withLock { $0.schemaListWritten = wrote }
        } catch {
            log("the schema list couldn't be written: \(error.localizedDescription)")
        }
        let outcome: FuzzyPinyin.Outcome?
        do {
            outcome = try FuzzyPinyin.apply(wanted.ids, characters: wanted.characters, scheme: wanted.scheme,
                                            shapeCode: wanted.shapeCode,
                                            schema: shared.appendingPathComponent("rime_ice.schema.yaml"),
                                            userDir: userDir)
        } catch {
            log("the fuzzy pinyin patch couldn't be written: \(error.localizedDescription)")
            outcome = nil
        }
        if outcome == .userFile {
            log("fuzzy pinyin not applied: the Rime folder has the user's own \(FuzzyPinyin.fileName)")
        }
        if outcome == .written || outcome == .removed || state.withLock({ $0.schemaListWritten }) {
            RimeServiceLinux.shared.redeploy()
        }
    }

    private static func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: \(what)\n".utf8))
    }
}
