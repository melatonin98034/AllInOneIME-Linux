import AllInOneIMECore
import Foundation

// The C ABI the IBus engine in IBus/ is built against (IBus/aioime_bridge.h declares the same): the C side is an
// IBusEngine GObject subclass — a thing Swift cannot define — and everything past the key event itself is the
// Swift bridge's. The C side registers, per engine, the callbacks that do what the bridge answers (commit, preedit,
// the candidate table, the auxiliary line) and one that wakes its main loop when the session's work has an answer
// (`SessionBridge.onWake`); the bridge calls them on the engine's thread, and the strings it hands over are valid
// only for the call.

public typealias AioimeCommitFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
public typealias AioimePreeditFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Int32, Int32, Int32) -> Void
/// The last two are `visible` and `horizontal` (nonzero: the rows side by side, `PanelModel.horizontal`).
public typealias AioimeCandidatesFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafePointer<CChar>?>?,
                                               UnsafeMutablePointer<UnsafePointer<CChar>?>?, Int32, Int32, Int32, Int32) -> Void
public typealias AioimeAuxiliaryFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Int32) -> Void
public typealias AioimeDeleteSurroundingFn = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Void
public typealias AioimeWakeFn = @convention(c) (UnsafeMutableRawPointer?) -> Void

/// One engine for the C side: the bridge, and the client that answers it through the C callbacks.
final class AioimeEngineBox {
    let bridge: SessionBridge
    let client: CBridgeClient

    init(callbacks: AioimeCallbacks) {
        client = CBridgeClient(callbacks: callbacks)
        bridge = SessionBridge(client: client)
        bridge.onWake = { callbacks.wake(callbacks.wakeUserdata) }
        // The clipboard watch lives in this process (it starts once): ⌃V's history records from here.
        LinuxClipboardHistory.sharedRecorder.start()
        // `@open`'s index is made ready off the key's thread, so its first key already has the apps.
        LinuxOpenSearch.shared.prepare()
    }
}

/// The C side's pointers, held together: raw pointers and C functions, which the compiler can't check — the C
/// side and the bridge are both on the engine's thread, and the userdata is the C engine itself.
struct AioimeCallbacks: @unchecked Sendable {
    var userdata: UnsafeMutableRawPointer?
    /// The wake's own userdata (a token the C side looks up by pointer value): the
    /// wake can arrive after the engine is gone, so it never carries the engine.
    var wakeUserdata: UnsafeMutableRawPointer?
    var commit: AioimeCommitFn
    var preedit: AioimePreeditFn
    var candidates: AioimeCandidatesFn
    var auxiliary: AioimeAuxiliaryFn
    var deleteSurrounding: AioimeDeleteSurroundingFn
    var wake: AioimeWakeFn
}

/// The bridge's client, through the C callbacks: each string is copied into C memory for the call, as the callbacks
/// keep nothing.
final class CBridgeClient: IBusClient {
    private let callbacks: AioimeCallbacks

    init(callbacks: AioimeCallbacks) { self.callbacks = callbacks }

    func commitText(_ text: String) {
        text.withCString { callbacks.commit(callbacks.userdata, $0) }
    }

    func updatePreedit(_ text: String, cursor: Int, visible: Bool) {
        // Clamped, never trapping: a cursor past Int32's range is a bug upstream, not a crash here.
        text.withCString { callbacks.preedit(callbacks.userdata, $0, Int32(clamping: cursor), visible ? 1 : 0, 0) }
    }

    /// The ghost goes through the same callback with its flag set: the C side draws it grey, the caret
    /// left at its start (cursor 0), where the composition's preedit is underlined.
    func updateGhost(_ text: String, visible: Bool) {
        text.withCString { callbacks.preedit(callbacks.userdata, $0, 0, visible ? 1 : 0, 1) }
    }

    /// A C copy of a string, for a callback: the callbacks keep nothing, and the copy is freed once the call is
    /// done (below).
    private func copyForC(_ string: String) -> UnsafePointer<CChar>? {
        string.withCString { cString in
            guard let copy = strdup(cString) else { return nil }
            return UnsafePointer(copy)
        }
    }

    func updateCandidates(_ rows: [(text: String, comment: String)], highlighted: Int?, visible: Bool, horizontal: Bool) {
        // The count the C side is handed is the rows it is handed, clamped to what its Int32 holds:
        // the array is cut to match, so it never reads past what was passed.
        let rows = Array(rows.prefix(Int(Int32.max)))
        var texts: [UnsafePointer<CChar>?] = rows.map { copyForC($0.text) }
        var comments: [UnsafePointer<CChar>?] = rows.map { copyForC($0.comment) }
        defer {
            for pointer in texts + comments { if let pointer { free(UnsafeMutablePointer(mutating: pointer)) } }
        }
        texts.withUnsafeMutableBufferPointer { textBuffer in
            comments.withUnsafeMutableBufferPointer { commentBuffer in
                callbacks.candidates(callbacks.userdata, textBuffer.baseAddress, commentBuffer.baseAddress,
                                     Int32(clamping: rows.count), Int32(clamping: highlighted ?? -1),
                                     visible ? 1 : 0, horizontal ? 1 : 0)
            }
        }
    }

    func updateAuxiliary(_ text: String, visible: Bool) {
        text.withCString { callbacks.auxiliary(callbacks.userdata, $0, visible ? 1 : 0) }
    }

    func deleteSurroundingText(offset: Int, count: Int) {
        callbacks.deleteSurrounding(callbacks.userdata, Int32(clamping: offset), Int32(clamping: count))
    }
}

private func box(_ engine: UnsafeMutableRawPointer?) -> AioimeEngineBox? {
    engine.map { Unmanaged<AioimeEngineBox>.fromOpaque($0).takeUnretainedValue() }
}

/// What the C side's main does first: this shell's platform, installed before anything reads it, as the Mac's
/// `main` installs `Platform.mac`; and the login shell's environment set reading in the background, as the
/// Mac's `main` warms its `ShellEnvironment` — the question sessions' programs are found on it.
@_cdecl("aioime_shell_start")
public func aioimeShellStart() {
    Platform.current = .linux
    LinuxShellEnvironment.warmUp()
    // The week's store (its salt from the Secret Service, its counts from disk) made ready in
    // the background, so the first field's services don't wait for it.
    LinuxWeekStatsStore.warmUp()
}

/// `@js`'s child process (`--run-js`, `InlineCode.definition` runs this same executable with it): the code
/// on standard input, what it prints on standard output, in the platform's JavaScript (QuickJS-ng here, as
/// `Platform.linux` has it) — as the Mac's `main` answers the same option before anything else starts.
/// Without this the engine binary ignored the option, stood up an IBus factory instead, and `@js` never
/// evaluated (round 18).
@_cdecl("aioime_run_js")
public func aioimeRunJS() -> Int32 {
    Platform.current = .linux
    return InlineCode.runJavaScriptHost()
}

/// What the C side's main does as it ends (its bus disconnected): the question sessions' processes end with
/// it, as the Mac's `main` ends them as the input method quits.
@_cdecl("aioime_shell_stop")
public func aioimeShellStop() {
    ClaudeSessionLinux.stopAll()
}

/// Makes an engine: the pointer the C side keeps and hands back to every other call here.
@_cdecl("aioime_engine_create")
public func aioimeEngineCreate(userdata: UnsafeMutableRawPointer?, wakeUserdata: UnsafeMutableRawPointer?,
                               commit: AioimeCommitFn, preedit: AioimePreeditFn,
                               candidates: AioimeCandidatesFn, auxiliary: AioimeAuxiliaryFn,
                               deleteSurrounding: AioimeDeleteSurroundingFn,
                               wake: AioimeWakeFn) -> UnsafeMutableRawPointer? {
    let callbacks = AioimeCallbacks(userdata: userdata, wakeUserdata: wakeUserdata, commit: commit, preedit: preedit, candidates: candidates,
                                    auxiliary: auxiliary, deleteSurrounding: deleteSurrounding, wake: wake)
    return Unmanaged.passRetained(AioimeEngineBox(callbacks: callbacks)).toOpaque()
}

/// Takes an engine down: its session ends, then it is let go.
@_cdecl("aioime_engine_destroy")
public func aioimeEngineDestroy(_ engine: UnsafeMutableRawPointer?) {
    guard let engine else { return }
    let box = Unmanaged<AioimeEngineBox>.fromOpaque(engine).takeRetainedValue()
    box.bridge.close()
}

@_cdecl("aioime_engine_focus_in")
public func aioimeEngineFocusIn(_ engine: UnsafeMutableRawPointer?) {
    box(engine)?.bridge.focusIn()
}

/// Focus, with the app the field is in as the C engine learned it from the window (NULL: not learned).
@_cdecl("aioime_engine_focus_in_app")
public func aioimeEngineFocusInApp(_ engine: UnsafeMutableRawPointer?, app: UnsafePointer<CChar>?) {
    box(engine)?.bridge.focusIn(app: app.map { String(cString: $0) })
}

@_cdecl("aioime_engine_focus_out")
public func aioimeEngineFocusOut(_ engine: UnsafeMutableRawPointer?) {
    box(engine)?.bridge.focusOut()
}

@_cdecl("aioime_engine_reset")
public func aioimeEngineReset(_ engine: UnsafeMutableRawPointer?) {
    box(engine)?.bridge.reset()
}

/// A key in the field: 1 when the session took it (IBus then keeps it from the application), else 0. `characters`
/// is what the key types (the C side's `ibus_keyval_to_unicode`); it may be null, for no character.
@_cdecl("aioime_engine_key")
public func aioimeEngineKey(_ engine: UnsafeMutableRawPointer?, keyval: UInt32, keycode: UInt32, state: UInt32,
                            characters: UnsafePointer<CChar>?) -> Int32 {
    guard let box = box(engine) else { return 0 }
    let text = characters.map { String(cString: $0) } ?? ""
    return box.bridge.key(keyval: keyval, keycode: keycode, state: state, characters: text) ? 1 : 0
}

/// What was to go in once the key being answered was done, done now: the C side calls this as its key callback
/// returns.
@_cdecl("aioime_engine_flush_after_key")
public func aioimeEngineFlushAfterKey(_ engine: UnsafeMutableRawPointer?) {
    box(engine)?.bridge.flushAfterKey()
}

/// A row of the candidate table clicked, by its index.
@_cdecl("aioime_engine_candidate_clicked")
public func aioimeEngineCandidateClicked(_ engine: UnsafeMutableRawPointer?, index: Int32) {
    box(engine)?.bridge.candidateClicked(Int(index))
}

/// A row of the candidate table right-clicked, by its index: delete the candidate on it.
@_cdecl("aioime_engine_candidate_deleted")
public func aioimeEngineCandidateDeleted(_ engine: UnsafeMutableRawPointer?, index: Int32) {
    box(engine)?.bridge.candidateDeleted(Int(index))
}

/// The field's text around the caret, as the client told it: `cursor` and `anchor` are its positions in the
/// text, in characters; a null text: the client tells none now.
@_cdecl("aioime_engine_surrounding_text")
public func aioimeEngineSurroundingText(_ engine: UnsafeMutableRawPointer?, text: UnsafePointer<CChar>?,
                                        cursor: Int32, anchor: Int32) {
    let surrounding = text.map { SurroundingText(text: String(cString: $0), cursor: Int(cursor), anchor: Int(anchor)) }
    box(engine)?.bridge.surroundingTextChanged(surrounding)
}

/// What the field is for, as the client told it: an IBusInputPurpose and its hints, as they came.
@_cdecl("aioime_engine_content_type")
public func aioimeEngineContentType(_ engine: UnsafeMutableRawPointer?, purpose: UInt32, hints: UInt32) {
    box(engine)?.bridge.contentTypeChanged(purpose: purpose, hints: hints)
}

/// The session's work's answers, handed in: the C side calls this from the idle callback `wake` arranged.
@_cdecl("aioime_engine_pump")
public func aioimeEnginePump(_ engine: UnsafeMutableRawPointer?) {
    box(engine)?.bridge.pump()
}
