import AllInOneIMECore
import CRimeLinux
import Foundation

/// Level one on Linux as it is on the Mac: librime (the official 1.16.1, built from its source release with the
/// release's three plugins — lua, octagram, predict), with rime-ice's data as the shared data and the schemas
/// the settings pick deployed beside full pinyin (`PinyinScheme.applySchemaList`, as the Mac writes them).
/// Around the library this service does what the Mac's `RimeService` does, in this shell's terms: it deploys
/// in the background (the first engine is handed no session until the deployment ends, as the Mac hands out
/// `.starting`), it deploys again when the settings the data is made from change (`LinuxRimeFollow` asks, at
/// a focus), it forgets a candidate and leaves out the ones removed (the app's Lua filter, in the schema by
/// the same patch the Mac's fuzzy pinyin writes), and it syncs the learned words on request. What the Mac
/// adds that has no counterpart here is said in `PARITY.md` (the personal dictionaries' settings page).
///
/// The library is process-wide (`RimeServiceLinux.shared`, as the Mac's `RimeService.shared`): one setup, one
/// deployment at a time, a session per field's engine (`RimeEngine`, as the Mac's `RimeSession`), and a
/// generation that marks every session made before a redeploy or a sync as gone — librime drops them all, and
/// an engine makes its own anew with its next key.
public final class RimeServiceLinux: @unchecked Sendable {  // its mutable state is behind `lock`, or set once in `start`
    public static let shared = RimeServiceLinux()

    let api: UnsafeMutablePointer<RimeApi>
    private let lock = NSLock()
    private var started = false
    private var generationValue = 0
    /// When the deployment now running (or last run) was asked for: what this app wrote in the second it
    /// recorded is dated on, before the next (`PersonalDictionaryStore.datePatches`).
    private var deployedSince: Date?
    private var redeployWanted = false
    private var redeployStarting = false
    private var syncing = false
    /// The traits' strings, kept for the process: librime reads them as it sets up, and nothing here can promise
    /// it is done with them sooner.
    private var traitStrings: [UnsafeMutablePointer<CChar>] = []

    private init() {
        api = rime_get_api()
    }

    public var version: String {
        api.pointee.get_version().map { String(cString: $0) } ?? "?"
    }

    public var isStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    /// The sessions' generation: an engine whose session was made under an older one makes a new session
    /// (librime dropped the old with the redeploy or sync that raised it).
    public var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return generationValue
    }

    /// False while librime is deploying (compiling schemas) or syncing; sessions made then would type nothing.
    public var isReady: Bool {
        lock.lock()
        let running = started && !syncing
        lock.unlock()
        return running && api.pointee.is_maintenance_mode() == 0
    }

    /// Sets librime up and starts its deployment, once — and returns: the deployment runs on librime's own
    /// thread, as the Mac's does, and no key waits for it (an engine asks for its session with each key and
    /// is given none until the deployment ends, so the field types as Latin meanwhile, as a Mac field does
    /// while its level one is `.starting`). Called again it does nothing. A first run that has to compile
    /// rime-ice's dictionaries takes the deployment's time in the background; `rime_deployer --build`
    /// beforehand, as the install does, leaves it little to compile.
    public func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        do {
            try Self.prepareUserFolder()
        } catch {
            log("the Rime user folder could not be prepared: \(error.localizedDescription)")
        }
        var traits = RimeTraits()
        traits.data_size = Int32(MemoryLayout<RimeTraits>.size - MemoryLayout<Int32>.size)
        traits.shared_data_dir = keep(LinuxPaths.rimeSharedDir.path)
        traits.user_data_dir = keep(LinuxPaths.rimeUserDir.path)
        traits.distribution_name = keep("AllInOneIME")
        traits.distribution_code_name = keep("AllInOneIME")
        traits.distribution_version = keep("0")
        traits.app_name = keep("rime.allinoneime")
        traits.min_log_level = 1  // warnings and errors only
        traits.log_dir = keep(LinuxPaths.rimeUserDir.appendingPathComponent("logs").path)
        api.pointee.setup(&traits)
        api.pointee.initialize(nil)
        lock.lock()
        deployedSince = Date()
        lock.unlock()
        _ = api.pointee.start_maintenance(0)
        log("librime \(version) started, deploying in the background")
        LinuxEnglishLoad.shared.begin()
    }

    /// Blocks until the deployment finishes or the timeout passes. Returns `isReady`. (A caller that can
    /// wait — a test, the sync command; the typing path never does.)
    @discardableResult
    public func waitUntilReady(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isReady && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if !isReady { log("librime still deploying after \(Int(timeout))s") }
        return isReady
    }

    /// Deploys everything again (the settings the data is made from changed: `LinuxRimeFollow`), as the
    /// Mac's `redeploy` does: sessions are dropped first so none is used while data is rebuilt, engines
    /// make new ones when it is ready (the generation tells them), and what this app wrote since the last
    /// deployment is compiled anew. Asked for while a deployment runs, it waits for that one to end.
    public func redeploy() {
        lock.lock()
        guard started, !syncing else { lock.unlock(); return }
        redeployWanted = true
        lock.unlock()
        startRequestedRedeploy()
    }

    private func startRequestedRedeploy() {
        lock.lock()
        guard redeployWanted, !redeployStarting else { lock.unlock(); return }
        // start_maintenance refuses a second request while deploying: keep this one until the current
        // deployment is over (polled, on a queue of the service's own — never a key's thread).
        guard api.pointee.is_maintenance_mode() == 0 else {
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.startRequestedRedeploy()
            }
            return
        }
        redeployWanted = false
        redeployStarting = true
        lock.unlock()
        defer {
            lock.lock()
            redeployStarting = false
            let again = redeployWanted
            lock.unlock()
            if again { startRequestedRedeploy() }
        }
        Self.supplyLunarDatabase()
        // Only now, librime not deploying, are the patches made to look changed to it.
        let asked = Date()
        do {
            lock.lock()
            let since = deployedSince
            lock.unlock()
            try PersonalDictionaryStore.datePatches(userDirectory: LinuxPaths.rimeUserDir, since: since)
        } catch {
            log("the Rime patches couldn't be dated for the redeploy: \(error.localizedDescription)")
        }
        lock.lock()
        deployedSince = asked
        generationValue += 1
        lock.unlock()
        api.pointee.cleanup_all_sessions()
        if api.pointee.start_maintenance(1) == 0 {
            log("librime refused the redeploy's maintenance")
        }
    }

    /// The learned words synced with the other installations that share the sync folder
    /// (`installation.yaml`'s `sync_dir`), as the Mac's `syncUserData` does — librime's own tasks, on a
    /// thread of their own, the sessions dropped first. What drives it differs: the Mac's is its iCloud
    /// controller, which has no counterpart here; here it is asked for (the config tool's `rime-sync`),
    /// and nothing syncs unasked. False when Rime isn't ready (deploying, or syncing already).
    @discardableResult
    public func syncUserData(done: (@Sendable (Bool) -> Void)? = nil) -> Bool {
        lock.lock()
        guard started, !syncing, api.pointee.is_maintenance_mode() == 0 else { lock.unlock(); return false }
        syncing = true
        generationValue += 1
        lock.unlock()
        api.pointee.cleanup_all_sessions()
        DispatchQueue.global(qos: .utility).async {
            let ok = self.api.pointee.run_task("installation_update") != 0 && self.api.pointee.run_task("user_dict_sync") != 0
            self.lock.lock()
            self.syncing = false
            self.lock.unlock()
            // A redeploy asked for meanwhile starts now.
            self.startRequestedRedeploy()
            done?(ok)
        }
        return true
    }

    /// The sync folder of this installation (`sync_dir`/`installation_id`), as librime last read it.
    public var userDataSyncDir: URL? {
        guard isStarted else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        api.pointee.get_user_data_sync_dir(&buffer, buffer.count)
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// A session for one field, once librime is ready; nil while it is not (the caller asks again with its
    /// next key).
    func makeSession() -> RimeSessionId? {
        guard isReady else { return nil }
        let id = api.pointee.create_session()
        return id != 0 ? id : nil
    }

    private func keep(_ string: String) -> UnsafePointer<CChar>? {
        guard let copy = strdup(string) else { return nil }
        traitStrings.append(copy)
        return UnsafePointer(copy)
    }

    /// The user folder as the Mac's `prepareUserFolder` leaves it: there, with the lunar database supplied
    /// (`supplyLunarDatabase`), and the schema list the app's own — written by the core's
    /// `PinyinScheme.applySchemaList`, as the Mac writes it, so the settings' way of typing deploys beside
    /// full pinyin and the list is this app's to rewrite as they change. A list the shell's first builds
    /// wrote by hand (its first line is known, below) is migrated to the app's; a user's own is left, as
    /// the core leaves it, and the settings then type only what it lists.
    static func prepareUserFolder() throws {
        let folder = LinuxPaths.rimeUserDir
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("logs"), withIntermediateDirectories: true)
        // The pack's `default.custom.yaml`, copied from the shared folder unless the user folder has
        // one (the Mac's `prepareUserFolder` does the same): it is an app-owned list (the core's
        // `earlierSchemaLists` has its words), so `applySchemaList` manages it from there. Without it
        // librime would deploy every schema in rime-ice's own default list, not the app's one.
        let custom = folder.appendingPathComponent("default.custom.yaml")
        let sharedCustom = LinuxPaths.rimeSharedDir.appendingPathComponent("default.custom.yaml")
        if !FileManager.default.fileExists(atPath: custom.path),
           FileManager.default.fileExists(atPath: sharedCustom.path) {
            do {
                try FileManager.default.copyItem(at: sharedCustom, to: custom)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // Copied meanwhile by another process starting librime on this new folder: the same file.
            }
        }
        do {
            let outcome = try PinyinScheme.applySchemaList(.full, userDir: folder, sharedData: LinuxPaths.rimeSharedDir)
            if outcome == .userFile {
                RimeServiceLinux.shared.log("the schemas deployed are the user's own default.custom.yaml's: full pinyin types only if it lists it")
            }
        } catch {
            RimeServiceLinux.shared.log("the schema list couldn't be written: \(error.localizedDescription)")
        }
        supplyLunarDatabase()
    }

    /// rime-ice's lunar translator opens `lua/lunar.db` relative to the user folder, unlike its scripts,
    /// which librime also finds in the shared folder: a copy goes there, before librime starts and before
    /// each deployment, as the Mac supplies it. The copy is this shell's while the record beside it
    /// (`lunarCopyRecord`) says it was made from the shared one as it then was; a changed shared one is
    /// copied again, and one the user put there (no record, other bytes) is left as it is. Never what stops
    /// pinyin: a failure is logged, and only the lunar dates are missing.
    static func supplyLunarDatabase() {
        let fm = FileManager.default
        let shared = LinuxPaths.rimeSharedDir.appendingPathComponent("lua/lunar.db")
        let folder = LinuxPaths.rimeUserDir.appendingPathComponent("lua")
        let destination = folder.appendingPathComponent("lunar.db")
        let recordURL = folder.appendingPathComponent(lunarCopyRecord)
        guard let source = try? Data(contentsOf: shared) else { return }  // no lunar database in this data
        let stamp = Stamp(size: source.count, hash: Self.hash(source))
        let recorded = (try? Data(contentsOf: recordURL)).flatMap { try? JSONDecoder().decode(Stamp.self, from: $0) }
        if let present = try? Data(contentsOf: destination) {
            if present == source { if recorded != stamp { writeLunarRecord(stamp, at: recordURL) }; return }
            guard recorded != nil else { return }  // the user's own: left as it is
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try source.write(to: destination, options: .atomic)
            writeLunarRecord(stamp, at: recordURL)
        } catch {
            RimeServiceLinux.shared.log("the lunar date database couldn't be copied into the Rime user folder: \(error.localizedDescription)")
        }
    }

    private static func writeLunarRecord(_ stamp: Stamp, at url: URL) {
        try? JSONEncoder().encode(stamp).write(to: url, options: .atomic)
    }

    /// A small stand-in for a hash (the shell has no crypto of its own at hand): FNV-1a over the bytes,
    /// enough to tell two copies of one database apart.
    private static func hash(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }

    private struct Stamp: Codable, Equatable {
        var size: Int
        var hash: UInt64
    }

    private static let lunarCopyRecord = ".allinoneime-lunar-copy.json"

    func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: \(what)\n".utf8))
    }
}

/// rime-ice's English dictionary, read on a thread of its own once Rime starts (it deploys meanwhile),
/// never waited for — the Mac's `RimeService.EnglishLoad` in this shell's terms. Nil until it is read:
/// a session asks again with its next key (`SessionServices.englishDictionary`).
public final class LinuxEnglishLoad: @unchecked Sendable {
    public static let shared = LinuxEnglishLoad()

    private let lock = NSLock()
    private var loaded: EnglishDictionary?
    private var loading = false

    /// Starts the read, once; later calls do nothing.
    public func begin() {
        lock.lock()
        guard !loading else { lock.unlock(); return }
        loading = true
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            let dictionary = EnglishDictionary.load(rimeData: LinuxPaths.rimeSharedDir)
            self.lock.lock()
            self.loaded = dictionary
            self.lock.unlock()
        }
    }

    /// The dictionary, once read; nil before, or without one in the shared data.
    public var dictionary: EnglishDictionary? {
        begin()
        lock.lock()
        defer { lock.unlock() }
        return loaded
    }
}

/// One librime session for one field: the `PinyinEngine` the session is handed (`SessionServices.linux`).
/// Main thread only, as the protocol's engines are.
public final class RimeEngine: PinyinEngine {
    private var sessionID: RimeSessionId?
    /// The generation `sessionID` was made under (`RimeServiceLinux.generation`): a redeploy or a sync
    /// drops every session, and this engine makes a new one with its next key rather than use a dead id.
    private var sessionGeneration = -1
    /// The candidates removed, as the property's value wanted (one text per line), and the value and
    /// session it was last set on: a session made anew is given them again (`setRemovedCandidates`).
    private var removedProperty = ""
    private var removedSetValue = ""
    private var removedSetSession: RimeSessionId = 0

    /// Starts librime (in the background: `RimeServiceLinux.start` — this field types as Latin until the
    /// deployment ends and a session can be made) and makes this field's session, if it can yet.
    public init() {
        RimeServiceLinux.shared.start()
        _ = session()
    }

    deinit {
        if let sessionID { _ = api.pointee.destroy_session(sessionID) }
    }

    private var api: UnsafeMutablePointer<RimeApi> { RimeServiceLinux.shared.api }

    /// This field's session, made on a later key if librime was still deploying when the engine was, and
    /// made anew when a redeploy or a sync dropped it (the generation moved): the removed candidates are
    /// given to a new session again, as the Mac's new session is given them.
    private func session() -> RimeSessionId? {
        let service = RimeServiceLinux.shared
        if sessionID != nil, sessionGeneration != service.generation {
            sessionID = nil  // dropped by librime with the rest; not destroyed here, it is already gone
        }
        if sessionID == nil {
            sessionID = service.makeSession()
            if sessionID != nil {
                sessionGeneration = service.generation
                if let sessionID { applyRemovedCandidates(to: sessionID) }
            }
        }
        return sessionID
    }

    public func processKey(_ keycode: Int32, mask: Int32) -> Bool {
        guard let id = session() else { return false }
        return api.pointee.process_key(id, keycode, mask) != 0
    }

    public func takeCommit() -> String? {
        guard let id = session() else { return nil }
        var commit = RimeCommit()
        commit.data_size = Int32(MemoryLayout<RimeCommit>.size - MemoryLayout<Int32>.size)
        guard api.pointee.get_commit(id, &commit) != 0 else { return nil }
        defer { _ = api.pointee.free_commit(&commit) }
        return commit.text.map { String(cString: $0) }
    }

    public func snapshot() -> EngineSnapshot {
        var snap = EngineSnapshot()
        guard let id = session() else { return snap }
        var status = RimeStatus()
        status.data_size = Int32(MemoryLayout<RimeStatus>.size - MemoryLayout<Int32>.size)
        if api.pointee.get_status(id, &status) != 0 {
            snap.isComposing = status.is_composing != 0
            snap.isAsciiMode = status.is_ascii_mode != 0
            _ = api.pointee.free_status(&status)
        }
        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        guard api.pointee.get_context(id, &context) != 0 else { return snap }
        defer { _ = api.pointee.free_context(&context) }
        if let preedit = context.composition.preedit {
            let text = String(cString: preedit)
            snap.preedit = text
            snap.cursor = Self.characterOffset(utf8: Int(context.composition.cursor_pos), in: text)
        }
        let menu = context.menu
        snap.highlighted = Int(menu.highlighted_candidate_index)
        snap.pageNumber = Int(menu.page_no)
        snap.isLastPage = menu.is_last_page != 0
        let selectKeys = menu.select_keys.map { Array(String(cString: $0)) } ?? []
        if let candidates = menu.candidates {
            for i in 0..<Int(max(menu.num_candidates, 0)) {
                let candidate = candidates[i]
                let label: String
                if let labels = context.select_labels, let l = labels[i] {
                    label = String(cString: l)
                } else if i < selectKeys.count {
                    label = String(selectKeys[i])
                } else {
                    label = String((i + 1) % 10)
                }
                snap.candidates.append(EngineCandidate(
                    label: label,
                    text: candidate.text.map { String(cString: $0) } ?? "",
                    comment: candidate.comment.map { String(cString: $0) } ?? ""))
            }
        }
        if !snap.preedit.isEmpty { snap.isComposing = true }
        return snap
    }

    public func selectCandidate(onPage index: Int) -> Bool {
        guard let id = session() else { return false }
        return api.pointee.select_candidate_on_current_page(id, index) != 0
    }

    /// librime's `delete_candidate` (rime-ice's ⌃⌦), as the Mac's session answers it: a word it learned is
    /// forgotten, one of its dictionary's goes back to where the dictionary puts it. Not asked for one a
    /// filter made from a word and put beside it (`isDerived`: rime-ice's emoji, 👏 after 鼓掌）, which
    /// librime's delete takes for that word and would forget it: false, nothing deleted.
    public func deleteCandidate(onPage index: Int) -> Bool {
        guard let id = session(), index >= 0, !isDerived(onPage: index) else { return false }
        return api.pointee.delete_candidate_on_current_page(id, index) != 0
    }

    /// Whether the candidate at `index` on the page is one a filter made from a word and put beside it.
    /// AllInOneIME's Lua filter tells, where the schema has it, from what librime has of the candidate
    /// (asked on `RemovedCandidates.askedProperty`, it answers on `derivedProperty` at once); where it
    /// can't, the text tells (`RemovedCandidates.mayBeAWord`).
    private func isDerived(onPage index: Int) -> Bool {
        guard let id = session() else { return false }
        api.pointee.set_property(id, RemovedCandidates.derivedProperty, "")
        api.pointee.set_property(id, RemovedCandidates.askedProperty, String(index))
        var answer = [CChar](repeating: 0, count: 8)
        if api.pointee.get_property(id, RemovedCandidates.derivedProperty, &answer, answer.count - 1) != 0 {
            return String(decoding: answer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == "1"
        }
        let page = snapshot().candidates
        return page.indices.contains(index) && !RemovedCandidates.mayBeAWord(page[index].text)
    }

    /// The candidates the user removed, as the context property `RemovedCandidates.property`, one text per
    /// line, which AllInOneIME's Lua filter reads where the schema has it: librime leaves them out and lays
    /// its pages out from what is left. A text with a line break or a NUL in it, which the property can't
    /// hold, is left to `EnglishWordsEngine`. Set only when it changes, or the session does.
    public func setRemovedCandidates(_ texts: [String]) {
        removedProperty = texts.filter { !$0.utf8.contains { $0 == 0x0A || $0 == 0 } }.joined(separator: "\n")
        if let id = session() { applyRemovedCandidates(to: id) }
    }

    private func applyRemovedCandidates(to id: RimeSessionId) {
        guard removedSetSession != id || removedSetValue != removedProperty else { return }
        removedSetSession = id
        removedSetValue = removedProperty
        api.pointee.set_property(id, RemovedCandidates.property, removedProperty)
    }

    /// Types with librime's schema `id` from the next key on, as the Mac's session does: only one librime has
    /// compiled (left out of the schema list, a schema types nothing at all), and the schema in use stays when
    /// it can't.
    public func selectSchema(_ id: String) -> Bool {
        guard let sessionID = session() else { return false }
        if schema == id { return true }
        guard Self.isDeployed(id, api: api), api.pointee.select_schema(sessionID, id) != 0 else { return false }
        return schema == id
    }

    /// The schema this session types with ("rime_ice"); nil when librime can't say.
    public var schema: String? {
        guard let id = session() else { return nil }
        var buffer = [CChar](repeating: 0, count: 256)
        guard api.pointee.get_current_schema(id, &buffer, buffer.count) != 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether librime has compiled the schema `id` (`build/<id>.schema.yaml`, which the schema list deploys):
    /// what it opens of it names it.
    static func isDeployed(_ id: String, api: UnsafeMutablePointer<RimeApi>) -> Bool {
        var config = RimeConfig()
        guard api.pointee.schema_open(id, &config) != 0 else { return false }
        defer { _ = api.pointee.config_close(&config) }
        return api.pointee.config_get_cstring(&config, "schema/schema_id").map { String(cString: $0) } == id
    }

    public func commitComposition() -> String? {
        guard let id = session() else { return nil }
        guard api.pointee.commit_composition(id) != 0 else { return nil }
        return takeCommit()
    }

    public var rawInput: String {
        guard let id = session() else { return "" }
        return api.pointee.get_input(id).map { String(cString: $0) } ?? ""
    }

    public func clearComposition() {
        guard let id = session() else { return }
        api.pointee.clear_composition(id)
    }

    public func setAsciiMode(_ on: Bool) {
        guard let id = session() else { return }
        api.pointee.set_option(id, "ascii_mode", on ? 1 : 0)
    }

    /// librime reports positions as UTF-8 byte offsets.
    static func characterOffset(utf8 offset: Int, in text: String) -> Int {
        let bytes = Array(text.utf8)
        let clamped = max(0, min(offset, bytes.count))
        return String(decoding: bytes[..<clamped], as: UTF8.self).count
    }
}
