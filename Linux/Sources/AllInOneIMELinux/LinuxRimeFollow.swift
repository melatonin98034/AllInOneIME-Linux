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
    /// One follow at a time, whole: two foci (or a focus and a test) must not interleave their writes
    /// and redeploys, or mark written what the other is still writing.
    private static let followLock = NSLock()
    /// The async follow's coalescing: one running, at most one more owed.
    private static let asyncState = Locked(initialState: (running: false, owed: false))

    /// The settings read again (a field focused): written again and deployed again when the fuzzy pairs,
    /// the characters, the way of typing or the shape codes differ from the patch's. A test resets the
    /// memory (`reset`); the engine's own start is no part of it — before Rime starts there is nothing
    /// to deploy, and its first deployment compiles the folder as it finds it.
    public static func follow() {
        followLock.lock()
        defer { followLock.unlock() }
        guard RimeServiceLinux.shared.isStarted, let config = try? Config.load() else { return }
        // The store's list first: a change there deploys again even when the settings are as they
        // were (the patch on disk is already the import's own; only the deployment is missing). The
        // stamp is only taken as seen once the change has been acted on (a redeploy queued, or a
        // write that landed): a failed write leaves it unseen, so the next focus tries again.
        let stamp = dictionariesStamp()
        let dictionariesChanged = state.withLock {
            $0.dictionaries != nil && $0.dictionaries != stamp
        }
        let wanted = Written(ids: config.fuzzyPinyin, characters: config.typedChinese,
                             scheme: config.typedPinyin, shapeCode: config.typedShapeCode)
        var acted = false
        if state.withLock({ $0.written }) != wanted {
            // Both changes at once are both acted on: the write's own redeploy covers the
            // dictionaries too, and where the write needed none, the dictionaries' is still owed —
            // never swallowed by the settings branch.
            let outcome = write(wanted)
            acted = outcome.landed
            if dictionariesChanged, !outcome.redeployed, outcome.landed {
                RimeServiceLinux.shared.redeploy()
            }
        } else if dictionariesChanged {
            RimeServiceLinux.shared.redeploy()
            acted = true
        } else {
            acted = true
        }
        if acted { state.withLock { $0.dictionaries = stamp } }
    }

    /// `follow` off the caller's thread, coalesced: what a focus asks for, so no key waits for the
    /// config read, the dictionary stamp, or the patch writes (review blocking 19). A follow asked
    /// for while one runs is owed once more, so the last settings are the ones that land; the
    /// redeploy it queues drops sessions by generation, so typing meanwhile is safe.
    public static func followAsync() {
        let start = asyncState.withLock { state -> Bool in
            if state.running { state.owed = true; return false }
            state.running = true
            return true
        }
        guard start else { return }
        DispatchQueue.global(qos: .utility).async {
            while true {
                follow()
                let again = asyncState.withLock { state -> Bool in
                    if state.owed { state.owed = false; return true }
                    state.running = false
                    return false
                }
                if !again { return }
            }
        }
    }

    /// The personal dictionaries as one stamp: the store's list (name and entry count each) and the
    /// content of the files they are kept in (the manifest and every table in the store's folder,
    /// hashed) — a dictionary replaced by another of the same name and count is a change too, which
    /// name-and-count alone would miss. A store that can't be read says the same thing every time, so
    /// a broken folder redeploys once at most, not at every focus.
    static func dictionariesStamp(userDir: URL = LinuxPaths.rimeUserDir,
                                  sharedDir: URL = LinuxPaths.rimeSharedDir) -> String {
        let store = PersonalDictionaryStore(
            userDirectory: userDir,
            schema: sharedDir.appendingPathComponent("rime_ice.schema.yaml"))
        guard let dictionaries = try? store.list() else { return "unreadable" }
        let listed = dictionaries.map { "\($0.name)=\($0.entryCount)" }.joined(separator: ",")
        return listed + "|" + folderDigest(userDir.appendingPathComponent("allinoneime_personal",
                                                                             isDirectory: true))
    }

    /// A digest of a folder's files (name, size and content hash each, sorted): what tells two
    /// states of the personal-dictionary folder apart. Missing folder: its own word.
    /// The most one file's digest reads, and the most entries a digest lists:
    /// the personal-dictionary folder is small; a huge file or a flood of
    /// entries there must not make every focus read it whole. What is past a
    /// bound still stamps by name, size and mtime, so a change is seen.
    static let maxDigestFileBytes = 16 * 1024 * 1024
    static let maxDigestEntries = 1000
    /// The most bytes one digest reads across all its files (batch 7 S5):
    /// per-file bounds alone still let a thousand 16 MB files make every
    /// focus read gigabytes. Past the total, files stamp by attributes.
    static let maxDigestTotalBytes = 32 * 1024 * 1024

    static func folderDigest(_ folder: URL) -> String {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return "absent" }
        let sorted = names.sorted()
        var budget = maxDigestTotalBytes
        var parts: [String] = []
        for name in sorted.prefix(maxDigestEntries) {
            let url = folder.appendingPathComponent(name)
            // Bounded and never following a link (a FIFO answers at once):
            // what can't be read — or what the total budget no longer
            // covers — stamps by its attributes instead.
            if budget > 0,
               let data = LinuxPrivateFiles.readBounded(
                   url, limit: min(maxDigestFileBytes, budget) + 1),
               data.count <= maxDigestFileBytes, data.count <= budget {
                budget -= data.count
                parts.append("\(name)=\(data.count):\(LinuxSHA256.hexDigest(of: data).prefix(16))")
                continue
            }
            let attributes = try? fm.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            let kind = (attributes?[.type] as? FileAttributeType)?.rawValue ?? "?"
            parts.append("\(name)=unreadable:\(kind):\(size):\(modified)")
        }
        if sorted.count > maxDigestEntries {
            parts.append("+\(sorted.count - maxDigestEntries) more")
        }
        return parts.joined(separator: ",")
    }

    /// Forgets what was written (`follow` writes it anew at the next focus): a test's, and a caller that
    /// changed the user folder under the service (an acceptance restoring one).
    public static func reset() {
        state.withLock { $0.written = nil; $0.dictionaries = nil }
    }

    /// Writes (or removes) the patch, and the schema list; deploys Rime again when either changed.
    /// `written` is marked only where the writes landed (or the user's own file stands in their
    /// place, which retrying would not change): a failed write is tried again at the next focus,
    /// not remembered as done. What came of it: whether it landed, and whether a redeploy was queued.
    @discardableResult
    private static func write(_ wanted: Written) -> (landed: Bool, redeployed: Bool) {
        state.withLock { $0.schemaListWritten = false }
        var landed = true
        let userDir = LinuxPaths.rimeUserDir, shared = LinuxPaths.rimeSharedDir
        // The pack's scheme data first (Quick's, Zhuyin's, Wubi's): linked into the user folder,
        // where librime reads it too — the schema list for one of those schemes is then written
        // against the user folder, whose files the list's check can see.
        let packSchemes: [PinyinScheme] = [.quick, .zhuyin, .wubi]
        let linkReport = LinuxPackRimeData.linkReport(into: userDir)
        if !linkReport.failures.isEmpty {
            log("the pack's Rime data couldn't all be linked: \(linkReport.failures.joined(separator: ", "))")
            // A scheme whose data couldn't be linked isn't written for: the next focus tries again.
            if packSchemes.contains(wanted.scheme),
               !linkReport.placed.contains("\(wanted.scheme.schema).schema.yaml") {
                landed = false
            }
        }
        let listedAgainst = packSchemes.contains(wanted.scheme)
            && FileManager.default.fileExists(atPath: userDir.appendingPathComponent("\(wanted.scheme.schema).schema.yaml").path)
            ? userDir : shared
        do {
            let wrote = try PinyinScheme.applySchemaList(wanted.scheme, userDir: userDir, sharedData: listedAgainst) == .written
            state.withLock { $0.schemaListWritten = wrote }
        } catch {
            log("the schema list couldn't be written: \(error.localizedDescription)")
            landed = false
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
            landed = false
        }
        if outcome == .userFile {
            log("fuzzy pinyin not applied: the Rime folder has the user's own \(FuzzyPinyin.fileName)")
        }
        var redeployed = false
        if outcome == .written || outcome == .removed || state.withLock({ $0.schemaListWritten }) {
            RimeServiceLinux.shared.redeploy()
            redeployed = true
        }
        if landed { state.withLock { $0.written = wanted } }
        return (landed, redeployed)
    }

    private static func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: \(what)\n".utf8))
    }
}
