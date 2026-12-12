import AllInOneIMECore
import CRimeLinux
import Foundation
#if canImport(Glibc)
import Glibc  // atexit, for librime ended before its static destructors
#endif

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
///
/// Session lifetime (review blocking 7): a session id is only ever used together with the generation it was
/// made under, and every librime session operation — creating, using, destroying, and the
/// generation-bump-plus-`cleanup_all_sessions` of a redeploy or sync — is serialized on `sessionLock`, with
/// the generation re-checked under that lock. So a cleanup can never land between an engine's generation
/// check and its API call (no use of a dropped id, which librime may already have handed to another field),
/// a session made in the window before a cleanup is impossible (creation and cleanup hold the same lock),
/// and a `deinit` after a redeploy destroys nothing (the id it held is gone, and may be another field's
/// now). The lock is recursive because one operation may ask another (`commitComposition` taking its
/// commit); it is only ever held for the API calls themselves, never across a deployment or a sync's tasks,
/// so no key waits for those — a stale generation answers at once instead.
public final class RimeServiceLinux: @unchecked Sendable {  // its mutable state is behind `lock`
    public static let shared = RimeServiceLinux()

    let api: UnsafeMutablePointer<RimeApi>
    private let lock = NSLock()
    /// Serializes librime session operations against each other and against cleanup (see above).
    private let sessionLock = NSRecursiveLock()
    /// `start` is between claiming the start and launching the first deployment: not yet started, and
    /// nothing may sync or take a session meanwhile.
    private var starting = false
    /// `initialize` has returned. Only then is the service started, as far as any other caller can see.
    private var started = false
    private var generationValue = 0
    /// When the deployment now running (or last run) was asked for: what this app wrote in the second it
    /// recorded is dated on, before the next (`PersonalDictionaryStore.datePatches`).
    private var deployedSince: Date?
    /// A redeploy asked for and not yet launched — asked while deploying, while syncing, or while the
    /// service was still starting: it is remembered, never dropped, and launched when the way is clear.
    private var redeployWanted = false
    /// A redeploy is being launched (its files written, its sessions dropped, its maintenance started):
    /// a sync may not start in that window, and no session is made in it.
    private var redeployStarting = false
    private var redeployPollScheduled = false
    private var redeployAttempts = 0
    private var syncing = false
    /// `finalize` has run (or is running): librime is ended, nothing may start or take a session.
    private var finalized = false
    /// Serializes librime's maintenance-shaped work against itself: a sync's
    /// `run_task`s and a deployment's launch never overlap, whatever order the
    /// flags above were claimed in. Held only for launches and the sync's own
    /// tasks (its thread), never across a deployment's compile, so no key
    /// waits on it.
    private let maintenanceLock = NSLock()
    /// Sessions made since the process started, and the count at the last
    /// generation bump's cleanup: a redeploy retry that finds no session made
    /// since its drop does not bump the generation (and drop sessions) again —
    /// repeated refusals used to churn every field's session on each retry.
    private var sessionsMade = 0
    private var sessionsMadeAtLastDrop: Int?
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

    /// Whether a session of `sessionGeneration` may still be destroyed by its owner: only while the
    /// generation stands — once it has moved, librime has dropped the session (and may have reused its
    /// id for another field), so destroying it would kill that field's session.
    static func shouldDestroy(sessionGeneration: Int, currentGeneration: Int) -> Bool {
        sessionGeneration == currentGeneration
    }

    /// False while librime is starting, deploying (compiling schemas), launching a redeploy, or syncing;
    /// sessions made then would type nothing.
    public var isReady: Bool {
        lock.lock()
        let running = started && !starting && !syncing && !redeployStarting
        lock.unlock()
        guard running else { return false }
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return api.pointee.is_maintenance_mode() == 0
    }

    /// Sets librime up and starts its deployment, once — and returns: the deployment runs on librime's own
    /// thread, as the Mac's does, and no key waits for it (an engine asks for its session with each key and
    /// is given none until the deployment ends, so the field types as Latin meanwhile, as a Mac field does
    /// while its level one is `.starting`). Called again it does nothing. A first run that has to compile
    /// rime-ice's dictionaries takes the deployment's time in the background; `rime_deployer --build`
    /// beforehand, as the install does, leaves it little to compile.
    ///
    /// The start is claimed under the lock (`starting`) but `started` is only set once `initialize` has
    /// returned, and `starting` only clears once the first deployment is launched: no caller can see a
    /// half-initialized service, take a session from it, or sync against it in between. A redeploy asked
    /// for meanwhile is remembered and launched after.
    public func start() {
        lock.lock()
        guard !started, !starting, !finalized else { lock.unlock(); return }
        starting = true
        lock.unlock()
        // The setup itself — preparing the user folder, librime's initialize —
        // is file work, and the first caller is an engine being made on the
        // engine's thread: it runs on a queue of its own, and this returns at
        // once. `starting` is already claimed, so no caller can take a session
        // or sync against a half-initialized service meanwhile; a caller that
        // can wait (`waitUntilReady`) waits as before.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            startClaimed()
        }
    }

    private func startClaimed() {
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
        // Ended before the process's static destructors run, as the Mac's `RimeExit` registers:
        // an `exit()` that never came back through main still joins the deployment and finalizes.
        _ = Self.endsAtExit
        // What the personal dictionaries hold as this deployment starts
        // (`LinuxRimeFollow.noteDictionariesAtStart`): an entry added
        // while it compiles, or after it, is then a change the next
        // focus redeploys for — before, the first focus only recorded
        // the stamp and an entry added since the start was never
        // deployed until the next change or restart (round 18, item 12).
        LinuxRimeFollow.noteDictionariesAtStart()
        // A patch this app wrote in the second librime recorded for it
        // is dated the next one, so this deployment compiles it anew
        // instead of taking it for unchanged (`datePatches`, as the
        // Mac's start does before its maintenance; only the redeploy
        // path did it here, so a dictionary added and the engine
        // restarted inside that second stayed uncompiled).
        do {
            try PersonalDictionaryStore.datePatches(
                userDirectory: LinuxPaths.rimeUserDir, since: nil)
        } catch {
            log("the Rime patches couldn't be dated for the first deployment: \(error.localizedDescription)")
        }
        lock.lock()
        started = true
        deployedSince = Date()
        lock.unlock()
        log("librime \(version) started, deploying in the background")
        LinuxEnglishLoad.shared.begin()
        launchInitialDeployment()
    }

    /// The first deployment, launched — and starting finished either way, at once. Without a full
    /// check, `start_maintenance` answering false with no deployment running is librime saying
    /// nothing changed since the last build (the core's own note, `Rime.swift`), which is the
    /// normal start now that no schema is rewritten on it: read as a refusal and retried, it left
    /// every engine start with about ten seconds of Latin typing, then a log line that was untrue.
    /// A deployment actually running is waited for by `isReady`, as before.
    private func launchInitialDeployment() {
        let deploying = startMaintenance(fullCheck: false)
        log(deploying ? "librime deploying in the background"
                      : "librime up to date; no deployment needed")
        finishStarting()
    }

    private func finishStarting() {
        lock.lock()
        starting = false
        let wanted = redeployWanted
        lock.unlock()
        if wanted { startRequestedRedeploy() }
    }

    /// `start_maintenance`, serialized with session operations; true where a deployment is running after
    /// it — launched by this call, or already running (which is what was asked for either way).
    private func startMaintenance(fullCheck: Bool) -> Bool {
        // Finalized (the process on its way out, a start still in flight on another thread):
        // librime is ended, and nothing may ask it for maintenance again.
        if lock.withLock({ finalized }) { return false }
        maintenanceLock.lock()
        defer { maintenanceLock.unlock() }
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if api.pointee.is_maintenance_mode() != 0 { return true }
        return api.pointee.start_maintenance(fullCheck ? 1 : 0) != 0
            || api.pointee.is_maintenance_mode() != 0
    }

    /// Registered once librime is initialized, so it runs before librime's own static destructors
    /// (handlers run in reverse registration order), as the Mac's `RimeExit` does.
    private static let endsAtExit: Void = { _ = atexit { RimeServiceLinux.shared.shutdown() } }()

    /// librime ended, once: a sync waited out, the deployment joined, sessions dropped, then
    /// `finalize` — never left to the static destructors, which take librime apart while its
    /// deployment thread may still compile and its sessions live (the Mac recorded a SIGABRT from
    /// a destroyed librime mutex that way; the user dictionary also closes cleanly only here).
    /// Main calls it after the engines are down (`aioime_rime_finalize`); `atexit` covers an
    /// exit that never returns through main. A no-op where librime never started. Takes no lock
    /// across the join: the deployment thread needs none of this service's to finish.
    public func shutdown() {
        lock.lock()
        guard started, !finalized else { lock.unlock(); return }
        finalized = true
        lock.unlock()
        while lock.withLock({ syncing }) { Thread.sleep(forTimeInterval: 0.01) }
        api.pointee.join_maintenance_thread()
        sessionLock.lock()
        lock.lock()
        generationValue += 1
        sessionsMadeAtLastDrop = sessionsMade
        started = false
        lock.unlock()
        api.pointee.cleanup_all_sessions()
        sessionLock.unlock()
        api.pointee.finalize()
        log("librime finalized")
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
    /// deployment is compiled anew. Asked for while a deployment runs, while a sync runs, or while the
    /// service is still starting, it is remembered (`redeployWanted`) and launched when that ends — never
    /// dropped. Asked for before any start, there is nothing to redeploy and nothing is remembered.
    public func redeploy() {
        lock.lock()
        guard started || starting else { lock.unlock(); return }
        if !redeployWanted { redeployAttempts = 0 }
        redeployWanted = true
        lock.unlock()
        startRequestedRedeploy()
    }

    private func startRequestedRedeploy() {
        lock.lock()
        guard redeployWanted, !redeployStarting, started, !starting, !syncing, !finalized else {
            lock.unlock()
            return
        }
        // start_maintenance refuses a second request while deploying: keep this one until the current
        // deployment is over (polled, on a queue of the service's own — never a key's thread). The
        // maintenance check and the claim are one hold of the lock, so a sync cannot slip between them:
        // it either set `syncing` first (and this waits) or sees `redeployStarting` and refuses.
        guard api.pointee.is_maintenance_mode() == 0 else {
            lock.unlock()
            scheduleRedeployPoll(after: 0.1)
            return
        }
        redeployWanted = false
        redeployStarting = true
        lock.unlock()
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
        // The generation bump, the cleanup and the maintenance launch are one serialized stretch: no
        // session is created in it (creation holds the same lock), and none is used across it (use
        // re-checks the generation under the same lock).
        maintenanceLock.lock()
        sessionLock.lock()
        lock.lock()
        deployedSince = asked
        // Bump and drop only where a session has been made since the last
        // drop: on a retry after a refused launch, with none made meanwhile,
        // the generation already stands past every session there was, and
        // bumping again would only churn fields for nothing.
        let dropSessions = sessionsMadeAtLastDrop != sessionsMade
        if dropSessions {
            generationValue += 1
            sessionsMadeAtLastDrop = sessionsMade
        }
        lock.unlock()
        if dropSessions { api.pointee.cleanup_all_sessions() }
        let launched = api.pointee.start_maintenance(1) != 0 || api.pointee.is_maintenance_mode() != 0
        sessionLock.unlock()
        maintenanceLock.unlock()
        lock.lock()
        redeployStarting = false
        var again = false
        var retry = false
        if launched {
            redeployAttempts = 0
            again = redeployWanted
        } else {
            // Refused, and not deploying: the request is kept and retried (bounded), not lost.
            redeployAttempts += 1
            if redeployAttempts <= 40 {
                redeployWanted = true
                retry = true
            } else {
                log("librime refused the redeploy's maintenance repeatedly; the redeploy is given up until asked again")
            }
        }
        lock.unlock()
        if !launched, retry { scheduleRedeployPoll(after: 0.25) }
        if again { startRequestedRedeploy() }
    }

    /// One poll chain at a time, however many redeploys are asked for meanwhile.
    private func scheduleRedeployPoll(after delay: TimeInterval) {
        lock.lock()
        guard !redeployPollScheduled else { lock.unlock(); return }
        redeployPollScheduled = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            lock.lock()
            redeployPollScheduled = false
            lock.unlock()
            startRequestedRedeploy()
        }
    }

    /// The learned words synced with the other installations that share the sync folder
    /// (`installation.yaml`'s `sync_dir`), as the Mac's `syncUserData` does — librime's own tasks, on a
    /// thread of their own, the sessions dropped first. What drives it differs: the Mac's is its iCloud
    /// controller, which has no counterpart here; here it is asked for (the config tool's `rime-sync`),
    /// and nothing syncs unasked. False when Rime isn't ready (starting, deploying, launching a
    /// redeploy, or syncing already) — the flags and the maintenance check are read in one hold of the
    /// locks, so a redeploy cannot launch between the check and the claim either. A redeploy asked for
    /// while the sync runs is remembered and launched when it ends.
    @discardableResult
    public func syncUserData(done: (@Sendable (Bool) -> Void)? = nil) -> Bool {
        sessionLock.lock()
        lock.lock()
        guard started, !starting, !syncing, !redeployStarting,
              api.pointee.is_maintenance_mode() == 0 else {
            lock.unlock()
            sessionLock.unlock()
            return false
        }
        syncing = true
        generationValue += 1
        sessionsMadeAtLastDrop = sessionsMade
        lock.unlock()
        api.pointee.cleanup_all_sessions()
        sessionLock.unlock()
        DispatchQueue.global(qos: .utility).async {
            // Serialized with any deployment launch (`maintenanceLock`): the
            // sync's tasks and a maintenance launch never run at once.
            self.maintenanceLock.lock()
            let ok = self.api.pointee.run_task("installation_update") != 0 && self.api.pointee.run_task("user_dict_sync") != 0
            self.maintenanceLock.unlock()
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
        sessionLock.lock()
        defer { sessionLock.unlock() }
        var buffer = [CChar](repeating: 0, count: 4096)
        api.pointee.get_user_data_sync_dir(&buffer, buffer.count)
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// A session for one field, with the generation it was made under, once librime is ready; nil while
    /// it is not (the caller asks again with its next key). Creation and the generation it captures are
    /// atomic against a redeploy's or sync's cleanup (the same lock), so the pair always belongs together.
    func makeSession() -> (id: RimeSessionId, generation: Int)? {
        lock.lock()
        let mayTry = started && !starting && !syncing && !redeployStarting
        lock.unlock()
        guard mayTry else { return nil }
        sessionLock.lock()
        defer { sessionLock.unlock() }
        lock.lock()
        let ready = started && !starting && !syncing && !redeployStarting
        let generation = generationValue
        lock.unlock()
        guard ready, api.pointee.is_maintenance_mode() == 0 else { return nil }
        let id = api.pointee.create_session()
        if id != 0 {
            lock.lock()
            sessionsMade += 1
            lock.unlock()
        }
        return id != 0 ? (id, generation) : nil
    }

    /// `body` run with session `id`, serialized against cleanup and every other session operation, where
    /// the session's generation still stands; nil where it has moved (the session is gone — the caller
    /// makes a new one and asks again). A stale generation answers without waiting for the lock, so a key
    /// during a sync is Latin at once, not a wait.
    func withSession<T>(id: RimeSessionId, generation: Int, _ body: (RimeSessionId) -> T) -> T? {
        lock.lock()
        let current = started && generation == generationValue
        lock.unlock()
        guard current else { return nil }
        sessionLock.lock()
        defer { sessionLock.unlock() }
        lock.lock()
        let stillCurrent = started && Self.shouldDestroy(sessionGeneration: generation,
                                                          currentGeneration: generationValue)
        lock.unlock()
        guard stillCurrent else { return nil }
        return body(id)
    }

    /// A session let go by its engine: destroyed only where its generation still stands
    /// (`shouldDestroy`) — after a redeploy or sync the id is already gone and may be another field's.
    func destroySession(id: RimeSessionId, generation: Int) {
        _ = withSession(id: id, generation: generation) { _ = api.pointee.destroy_session($0) }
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
            // The settings' own scheme, not full pinyin forced: forcing `.full` here rewrote an
            // app-owned `[rime_ice, quick5]` list back to rime_ice alone at every cold start, so the
            // first deployment compiled no Quick and the field's first selection failed (and stayed
            // failed) while the focus follow redeployed. A config that doesn't parse keeps full
            // pinyin, as the follow leaves the patch alone then.
            let config = try? Config.load()
            let scheme = config?.typedPinyin ?? .full
            let applied = try LinuxRimeFollow.applySchemaList(
                scheme, userDir: folder, shared: LinuxPaths.rimeSharedDir)
            if applied.outcome == .userFile {
                RimeServiceLinux.shared.log("the schemas deployed are the user's own default.custom.yaml's: the settings' scheme types only if it lists it")
            }
            // The scheme's own patch too, before the first deployment: Wubi's schema takes its
            // punctuation and reverse lookup from data the app hasn't (`PinyinScheme.ownPatch`
            // points both at rime-ice's), so a cold start with Wubi picked and no patch yet —
            // the data newly packaged, or the patch removed — failed to build wubi86 at all
            // and typed full pinyin until a focus follow wrote the patch and redeployed.
            // The same write the follow makes at a focus, for the same settings; a config
            // that doesn't parse leaves the patch alone, as the follow does.
            if let config {
                _ = try FuzzyPinyin.apply(config.fuzzyPinyin, characters: config.typedChinese,
                                          scheme: scheme, shapeCode: config.typedShapeCode,
                                          schema: LinuxPaths.rimeSharedDir
                                              .appendingPathComponent("rime_ice.schema.yaml"),
                                          userDir: folder)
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


/// Main's way out (`aioime_bridge.h`): librime finalized once the engines are down.
@_cdecl("aioime_rime_finalize")
public func aioimeRimeFinalize() {
    RimeServiceLinux.shared.shutdown()
}
