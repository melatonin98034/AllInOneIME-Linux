import AllInOneIMECore
import CRimeLinux
import Foundation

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
/// Main thread only, as the protocol's engines are. Every operation goes through
/// `RimeServiceLinux.withSession` with the generation the session was made under, so a redeploy or sync
/// landing between two keys (or between an operation's parts) can never make this engine call librime
/// with a dropped — possibly reused — id: the operation answers as no session, a new one is made, and
/// the operation is asked once more on it.
public final class RimeEngine: PinyinEngine {
    private var sessionID: RimeSessionId?
    /// The generation `sessionID` was made under (`RimeServiceLinux.generation`): a redeploy or a sync
    /// drops every session, and this engine makes a new one with its next key rather than use a dead id.
    private var sessionGeneration = -1
    /// The candidates removed, as the property's value wanted (one text per line), and the value, session
    /// and generation it was last set on: a session made anew is given them again (`setRemovedCandidates`)
    /// — the generation is part of it, as an id alone may be a reused one.
    private var removedProperty = ""
    private var removedSetValue = ""
    private var removedSetSession: RimeSessionId = 0
    private var removedSetGeneration = -1
    /// The ASCII mode this field's composer last had the engine in, as
    /// `setAsciiMode` set it or a snapshot read it back. A session made
    /// anew (a redeploy dropped the old) is put in it again: librime
    /// otherwise restores the mode saved in `user.yaml` — the schemas
    /// carry no `reset` for `ascii_mode`, so one field's English (a Shift
    /// tap, a command's letters) came back in another field, and in this
    /// one after a scheme switch's redeploy, typing literal English in a
    /// field the composer believed Chinese, with nothing saying why
    /// (round 18). Nil until the composer first speaks: the first
    /// session is librime's, and the field's starting input corrects it.
    private var desiredAsciiMode: Bool?
    /// A schema selection failed, so the core latched it as asked
    /// (`InputSession.selectPinyinScheme` never asks this engine again)
    /// on a selection that may never have had a chance: attempted
    /// before the follow had written the schema list and deployed it
    /// (the follow is async; the selection on the focus/key that sees
    /// the new settings is not), while librime was deploying, or in
    /// the moment a redeploy dropped the session under it. This
    /// engine then reports itself invalid (`isValid`), the core takes
    /// it afresh, and the selection is asked again — bounded, so a
    /// scheme whose data truly isn't there still stands as the core
    /// intends after a few asks, until a redeploy (a new generation)
    /// gives it another chance (round 20: Quick picked at runtime
    /// never engaged, full pinyin typing on, because the one failed
    /// ask was latched for the field's whole life).
    private var schemaSelectionRetry = SchemaSelectionRetry()

    /// Starts librime (in the background: `RimeServiceLinux.start` — this field types as Latin until the
    /// deployment ends and a session can be made) and makes this field's session, if it can yet.
    public init() {
        RimeServiceLinux.shared.start()
        _ = currentSession()
    }

    deinit {
        if let sessionID {
            RimeServiceLinux.shared.destroySession(id: sessionID, generation: sessionGeneration)
        }
    }

    private var api: UnsafeMutablePointer<RimeApi> { RimeServiceLinux.shared.api }
    private var service: RimeServiceLinux { RimeServiceLinux.shared }

    /// Whether librime can make this field a session now: false while it deploys, which is when the
    /// core is told level one is `.starting` (`SessionServices.linux`) — as the Mac tells it — rather
    /// than handed an engine whose first schema selection would fail and never be asked for again.
    var isReadyForSession: Bool { service.isReady }

    /// Whether the core may keep this engine across keys (`SessionServices.engineIsValid`, the Mac's
    /// generation check): false while librime deploys, and false once a redeploy or sync has dropped
    /// this engine's session. The core then drops the engine and clears the schema it had selected —
    /// including a selection that failed during deployment — so the next engine it takes selects the
    /// settings' schema afresh on the session made after the deployment. Without this a Quick (or
    /// Shuangpin) selection attempted mid-deployment stayed latched off for the field's whole life,
    /// its session typing full pinyin (the packaged build's Quick never engaging).
    var isValid: Bool {
        // A selection still owed a retry invalidates the engine the
        // moment librime is ready, generation moved or not: a redeploy
        // that found no session made since its last drop bumps no
        // generation, and the bridge holding letters through deployment
        // means the session may never have seen the key that would have
        // dropped the engine while it deployed. Without this the failed
        // selection stayed latched and the picked scheme never engaged
        // until IBus restarted (rounds 18 and 20).
        if schemaSelectionRetry.owed(generation: service.generation), service.isReady {
            return false
        }
        return Self.isValid(ready: service.isReady, generation: service.generation,
                            sessionGeneration: sessionGeneration, hasSession: sessionID != nil)
    }

    /// Whether a failed selection is still owed a retry
    /// (`schemaSelectionRetry`), for the tests that pin the contract.
    var selectionOwed: Bool { schemaSelectionRetry.owed(generation: service.generation) }

    static func isValid(ready: Bool, generation: Int, sessionGeneration: Int, hasSession: Bool) -> Bool {
        ready && (!hasSession || sessionGeneration == generation)
    }

    /// This field's session and its generation, made on a later key if librime was still deploying when
    /// the engine was, and made anew when a redeploy or a sync dropped it (the generation moved): the
    /// removed candidates are given to a new session again, as the Mac's new session is given them.
    private func currentSession() -> (id: RimeSessionId, generation: Int)? {
        if sessionID != nil, sessionGeneration != service.generation {
            sessionID = nil  // dropped by librime with the rest; not destroyed here, it is already gone
            sessionGeneration = -1
        }
        if sessionID == nil {
            guard let made = service.makeSession() else { return nil }
            sessionID = made.id
            sessionGeneration = made.generation
            applyDesiredAsciiMode()
            applyRemovedCandidates()
            // The apply re-checked the generation under the service's lock; where it moved in between,
            // the session is gone again and the next key makes another.
            guard sessionID != nil else { return nil }
        }
        guard let sessionID else { return nil }
        return (sessionID, sessionGeneration)
    }

    /// `body` on this field's session (`RimeServiceLinux.withSession`); where the generation moved under
    /// it, a new session is made and `body` asked once more there. Nil: no session yet (deploying).
    private func withCurrentSession<T>(_ body: (RimeSessionId) -> T) -> T? {
        for _ in 0..<2 {
            guard let session = currentSession() else { return nil }
            if let result = service.withSession(id: session.id, generation: session.generation, body) {
                return result
            }
            sessionID = nil
            sessionGeneration = -1
        }
        return nil
    }

    /// Whether `index` names a candidate on the page shown: candidate indices in this engine are
    /// page-local (librime's `select_candidate_on_current_page`), never a place in the whole list —
    /// an index past the page, or below it, selects and deletes nothing.
    static func isValidPageIndex(_ index: Int, pageCount: Int) -> Bool {
        index >= 0 && index < pageCount
    }

    public func processKey(_ keycode: Int32, mask: Int32) -> Bool {
        withCurrentSession { api.pointee.process_key($0, keycode, mask) != 0 } ?? false
    }

    public func takeCommit() -> String? {
        withCurrentSession { id -> String? in
            var commit = RimeCommit()
            commit.data_size = Int32(MemoryLayout<RimeCommit>.size - MemoryLayout<Int32>.size)
            guard api.pointee.get_commit(id, &commit) != 0 else { return nil }
            defer { _ = api.pointee.free_commit(&commit) }
            return commit.text.map { String(cString: $0) }
        } ?? nil
    }

    public func snapshot() -> EngineSnapshot {
        var snap = EngineSnapshot()
        let filled = withCurrentSession { id -> (snap: EngineSnapshot, statusRead: Bool) in
            var snap = EngineSnapshot()
            var status = RimeStatus()
            var statusRead = false
            status.data_size = Int32(MemoryLayout<RimeStatus>.size - MemoryLayout<Int32>.size)
            if api.pointee.get_status(id, &status) != 0 {
                statusRead = true
                snap.isComposing = status.is_composing != 0
                snap.isAsciiMode = status.is_ascii_mode != 0
                _ = api.pointee.free_status(&status)
            }
            var context = RimeContext()
            context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
            guard api.pointee.get_context(id, &context) != 0 else { return (snap, statusRead) }
            defer { _ = api.pointee.free_context(&context) }
            if let preedit = context.composition.preedit {
                let text = String(cString: preedit)
                snap.preedit = text
                // The snapshot's cursor is in Characters (`EngineSnapshot`); the IBus preedit's, in
                // Unicode scalars, is the bridge's conversion where it shows the panel.
                snap.cursor = Self.characterOffset(utf8: Int(context.composition.cursor_pos), in: text)
            }
            let menu = context.menu
            snap.pageNumber = max(0, Int(menu.page_no))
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
            // The highlighted row is a place on this page: kept inside it, whatever librime said.
            snap.highlighted = snap.candidates.isEmpty
                ? 0
                : min(max(0, Int(menu.highlighted_candidate_index)), snap.candidates.count - 1)
            if !snap.preedit.isEmpty { snap.isComposing = true }
            return (snap, statusRead)
        }
        if let filled {
            snap = filled.snap
            // The mode librime is in now is the field's, however it got
            // there (the composer's `setAsciiMode`, librime's own Shift
            // handling in `toggleLatin`): remembered, so a session made
            // anew after a redeploy is put back in it instead of in
            // whatever `user.yaml` last saved (`desiredAsciiMode`).
            if filled.statusRead { desiredAsciiMode = snap.isAsciiMode }
        }
        return snap
    }

    /// `body` on this field's session, once, with no retry on a new session:
    /// for an operation named by a place in a list the user saw (select/delete
    /// by index). Where the generation moved under it, the composition that
    /// list belonged to is gone — retrying the same index on a fresh session
    /// would select or delete whatever now stands there, which is not what
    /// was picked. The operation simply doesn't happen.
    private func withSessionOnce<T>(_ body: (RimeSessionId) -> T) -> T? {
        guard let session = currentSession() else { return nil }
        guard let result = service.withSession(id: session.id, generation: session.generation, body)
        else {
            sessionID = nil
            sessionGeneration = -1
            return nil
        }
        return result
    }

    /// The text of the candidate at `index` on `id`'s page now, or nil.
    private func candidateText(_ id: RimeSessionId, onPage index: Int) -> String? {
        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        guard api.pointee.get_context(id, &context) != 0 else { return nil }
        defer { _ = api.pointee.free_context(&context) }
        let menu = context.menu
        guard let candidates = menu.candidates, index >= 0, index < Int(menu.num_candidates)
        else { return nil }
        return candidates[index].text.map { String(cString: $0) }
    }

    /// Selects the candidate at `index` **on the page shown** (page-local, as librime counts it).
    /// The candidate's text is rechecked in the same session hold that selects:
    /// if the page moved since the snapshot, nothing is selected.
    public func selectCandidate(onPage index: Int) -> Bool {
        let page = snapshot().candidates
        guard Self.isValidPageIndex(index, pageCount: page.count) else { return false }
        let expected = page[index].text
        return withSessionOnce { id in
            candidateText(id, onPage: index) == expected
                && api.pointee.select_candidate_on_current_page(id, index) != 0
        } ?? false
    }

    /// librime's `delete_candidate` (rime-ice's ⌃⌦), as the Mac's session answers it: a word it learned is
    /// forgotten, one of its dictionary's goes back to where the dictionary puts it. Not asked for one a
    /// filter made from a word and put beside it (`isDerived`: rime-ice's emoji, 👏 after 鼓掌）, which
    /// librime's delete takes for that word and would forget it: false, nothing deleted. `index` is
    /// page-local, as `selectCandidate`'s is.
    public func deleteCandidate(onPage index: Int) -> Bool {
        let page = snapshot().candidates
        guard Self.isValidPageIndex(index, pageCount: page.count),
              !isDerived(onPage: index, expected: page[index].text) else { return false }
        let expected = page[index].text
        return withSessionOnce { id in
            candidateText(id, onPage: index) == expected
                && api.pointee.delete_candidate_on_current_page(id, index) != 0
        } ?? false
    }

    /// Whether the candidate at `index` on the page is one a filter made from a word and put beside it.
    /// AllInOneIME's Lua filter tells, where the schema has it, from what librime has of the candidate
    /// (asked on `RemovedCandidates.askedProperty`, it answers on `derivedProperty` at once); where it
    /// can't, the text tells (`RemovedCandidates.mayBeAWord`).
    private func isDerived(onPage index: Int, expected: String) -> Bool {
        let answered = withSessionOnce { id -> Bool? in
            guard candidateText(id, onPage: index) == expected else { return true }
            api.pointee.set_property(id, RemovedCandidates.derivedProperty, "")
            api.pointee.set_property(id, RemovedCandidates.askedProperty, String(index))
            var answer = [CChar](repeating: 0, count: 8)
            if api.pointee.get_property(id, RemovedCandidates.derivedProperty, &answer, answer.count - 1) != 0 {
                return String(decoding: answer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == "1"
            }
            return nil
        } ?? nil
        if let answered { return answered }
        return !RemovedCandidates.mayBeAWord(expected)
    }

    /// The candidates the user removed, as the context property `RemovedCandidates.property`, one text per
    /// line, which AllInOneIME's Lua filter reads where the schema has it: librime leaves them out and lays
    /// its pages out from what is left. A text with a line break or a NUL in it, which the property can't
    /// hold, is left to `EnglishWordsEngine`. Set only when it changes, or the session does.
    public func setRemovedCandidates(_ texts: [String]) {
        removedProperty = texts.filter { !$0.utf8.contains { $0 == 0x0A || $0 == 0 } }.joined(separator: "\n")
        if currentSession() != nil { applyRemovedCandidates() }
    }

    private func applyRemovedCandidates() {
        guard let sessionID else { return }
        guard removedSetSession != sessionID || removedSetGeneration != sessionGeneration
                || removedSetValue != removedProperty else { return }
        let value = removedProperty
        let applied: Void? = service.withSession(id: sessionID, generation: sessionGeneration) { id in
            api.pointee.set_property(id, RemovedCandidates.property, value)
        }
        guard applied != nil else {
            // The generation moved: the session is gone, and the next key makes one and is given these.
            self.sessionID = nil
            sessionGeneration = -1
            return
        }
        removedSetSession = sessionID
        removedSetGeneration = sessionGeneration
        removedSetValue = value
    }

    /// Types with librime's schema `id` from the next key on, as the Mac's session does: only one librime has
    /// compiled (left out of the schema list, a schema types nothing at all), and the schema in use stays when
    /// it can't.
    public func selectSchema(_ id: String) -> Bool {
        if schema == id {
            schemaSelectionRetry.reset()
            return true
        }
        let selected = withCurrentSession { sessionID -> Bool in
            Self.isDeployed(id, api: api) && api.pointee.select_schema(sessionID, id) != 0
        } ?? false
        let took = selected && schema == id
        let owed = schemaSelectionRetry.record(
            schema: id, generation: service.generation, selected: took)
        if took {
            // The schema just taken may restore its own saved ASCII mode
            // (no `reset` in its switches): the field's mode stands.
            applyDesiredAsciiMode()
        } else {
            // Said in the log with its retry state: a scheme that never
            // engages was silent before, and the field typed full
            // pinyin with nothing anywhere saying why (round 20).
            FileHandle.standardError.write(Data(
                "allinoneime-linux: schema \(id) not taken (failure \(schemaSelectionRetry.failures), retry \(owed ? "owed" : "given up until a redeploy"))\n".utf8))
        }
        return took
    }

    /// This field's ASCII mode (`desiredAsciiMode`) put on the session in
    /// hand, where the composer has spoken; a session the generation has
    /// already dropped is let go, as `applyRemovedCandidates` lets it go.
    private func applyDesiredAsciiMode() {
        guard let desiredAsciiMode, let sessionID else { return }
        let applied: Void? = service.withSession(id: sessionID, generation: sessionGeneration) { id in
            api.pointee.set_option(id, "ascii_mode", desiredAsciiMode ? 1 : 0)
        }
        if applied == nil {
            self.sessionID = nil
            sessionGeneration = -1
        }
    }

    /// The schema this session types with ("rime_ice"); nil when librime can't say.
    public var schema: String? {
        withCurrentSession { id -> String? in
            var buffer = [CChar](repeating: 0, count: 256)
            guard api.pointee.get_current_schema(id, &buffer, buffer.count) != 0 else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        } ?? nil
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
        let committed = withCurrentSession { api.pointee.commit_composition($0) != 0 } ?? false
        guard committed else { return nil }
        return takeCommit()
    }

    public var rawInput: String {
        withCurrentSession { api.pointee.get_input($0).map { String(cString: $0) } ?? "" } ?? ""
    }

    public func clearComposition() {
        _ = withCurrentSession { api.pointee.clear_composition($0) }
    }

    public func setAsciiMode(_ on: Bool) {
        desiredAsciiMode = on
        _ = withCurrentSession { api.pointee.set_option($0, "ascii_mode", on ? 1 : 0) }
    }

    /// librime reports positions as UTF-8 byte offsets; the snapshot counts Characters.
    static func characterOffset(utf8 offset: Int, in text: String) -> Int {
        let bytes = Array(text.utf8)
        let clamped = max(0, min(offset, bytes.count))
        return String(decoding: bytes[..<clamped], as: UTF8.self).count
    }
}

/// The retries a failed schema selection is owed (`RimeEngine.selectSchema`):
/// the core asks once and latches the answer, so this engine invalidates
/// itself to be asked again — a few times for the same schema in the same
/// librime generation, which covers an ask that raced the follow's write
/// and deployment or a redeploy dropping the session under it, and no
/// more, so a scheme whose data truly isn't installed stands (typed as
/// before, said in the field) instead of invalidating the engine on every
/// key. A new generation (a redeploy, which is what compiles a scheme
/// picked meanwhile) owes the ask again however often it failed before it.
struct SchemaSelectionRetry: Equatable {
    /// Retries after the first failed ask, per schema per generation.
    static let retryLimit = 3

    private(set) var failedSchema: String?
    private(set) var failedGeneration: Int?
    private(set) var failures = 0

    /// A selection's outcome recorded; whether a retry is owed for it now.
    /// A success (or the schema already in use, `reset`) owes nothing and
    /// forgets the failures; a failure of another schema, or in another
    /// generation, starts its own count.
    @discardableResult
    mutating func record(schema: String, generation: Int, selected: Bool) -> Bool {
        if selected {
            reset()
            return false
        }
        if failedSchema == schema, failedGeneration == generation {
            failures += 1
        } else {
            failedSchema = schema
            failedGeneration = generation
            failures = 1
        }
        return owed(generation: generation)
    }

    /// Whether the failed selection is owed another ask in `generation`:
    /// within the retry limit, or a redeploy has landed since it failed.
    func owed(generation: Int) -> Bool {
        guard failedSchema != nil else { return false }
        return failures <= Self.retryLimit || generation != failedGeneration
    }

    mutating func reset() {
        failedSchema = nil
        failedGeneration = nil
        failures = 0
    }
}
