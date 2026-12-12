import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif
import Testing

@testable import AllInOneIMELinux

/// PR #1's review, the engine/bridge/voice batch: a candidate click after the panel pages, a reset
/// that keeps the same field's selection (and an untold field untold), Super from XIM clients, the
/// voice key's release stopping the recorder at once with its signals unblocked, and the C side's
/// paging handlers, ghost preedit mode, Wayland app guard, single engine process and librime
/// finalize pinned where a headless test can see them.
@Suite struct Pr1ReviewEngineTests {
    private var linuxDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: linuxDir.appendingPathComponent(relative), encoding: .utf8)
    }

    private func waitFor(_ condition: () -> Bool, seconds: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }

    // MARK: [29] Super from XIM clients (Mod4)

    @Test func superByMod4IsCommandAndItsReleaseClearsIt() {
        #expect(IBusKeyMapping.modifiers(of: IBusKeyMapping.mod4Mask).contains(.command))
        // A Super+key chord as an XIM client reports it: Mod4 in the state, the key itself plain.
        let chord = IBusKeyMapping.keyEvent(keyval: 0x61, keycode: 0,
                                            state: IBusKeyMapping.mod4Mask, characters: "a")
        #expect(chord.modifiers.contains(.command))
        // The Super release, reported with Mod4 still in the state, ends the command modifier.
        let released = IBusKeyMapping.stateAfterModifierEvent(
            keyval: 0xFFEB, state: IBusKeyMapping.mod4Mask | IBusKeyMapping.releaseMask)
        #expect(!IBusKeyMapping.modifiers(of: released).contains(.command))
    }

    // MARK: [1/6] The panel's keys move the core's highlight; a click is absolute

    @Test func clipboardHistoryPastOnePageHighlightsAndClicksTheRowShown() {
        let client = RecordingIBusClient()
        let store = ClipboardHistoryStore(
            file: FileManager.default.temporaryDirectory
                .appendingPathComponent("aioime-pr1-clipboard-\(UUID().uuidString).json"))
        let t0 = Date(timeIntervalSince1970: 3_000)
        for index in 1...19 {
            store.record(text: "history \(index)", at: t0.addingTimeInterval(Double(index) * 10), keeping: 20)
        }
        let recorder = LinuxClipboardRecorder(store: store, read: { .value("current copy") },
                                              readImage: { .empty }, targets: { ["text/plain"] },
                                              canRead: { true }, loadConfig: { .default }, now: { t0 })
        recorder.pollOnce()
        var services = SessionServices.linux(engine: StandInEngine())
        let load = services.loadSettings
        services.loadSettings = {
            var config = load()
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            return config
        }
        services.clipboardHistory = LinuxClipboardHistory.services(store: store, recorder: recorder)
        let bridge = SessionBridge(client: client, services: services)
        bridge.clipboardReader = { answer in answer(.text("current copy")) }
        bridge.focusIn()
        #expect(bridge.key(keyval: 0x76, keycode: 0, state: IBusKeyMapping.controlMask, characters: "v"))
        bridge.pump()
        let rows = client.candidates?.rows.map(\.text) ?? []
        // The core pages its lists itself (ListPage.size rows shown); the bridge hands the
        // panel exactly those shown rows, and a click's index is among them (SessionEvent.pick).
        #expect(rows.count == ListPage.size, "rows: \(rows)")
        #expect(rows.first == "current copy")
        // The panel's cursor and page buttons send these keys (engine.c's handlers): ↓ ten
        // times moves the core's choice ten rows down, so the shown page has turned past the
        // first rows and the highlight sits inside the new page.
        for _ in 0..<10 { _ = bridge.key(keyval: 0xFF54, keycode: 0, state: 0, characters: "") }
        let turned = client.candidates?.rows.map(\.text) ?? []
        #expect(turned.first != "current copy", "page did not turn: \(turned)")
        #expect((client.candidates?.highlighted ?? -1) >= 0)
        #expect((client.candidates?.highlighted ?? 99) < turned.count)
        _ = bridge.key(keyval: 0xFF52, keycode: 0, state: 0, characters: "")  // ↑
        let shown = client.candidates?.rows.map(\.text) ?? []
        // A click picks the shown row it names — here the turned page's third row, not the
        // first page's. (engine.c converts the panel's page-relative click to this shown-row
        // index for lists longer than the lookup table's page; see the C-side pin below.)
        #expect(shown.count > 2, "shown: \(shown)")
        guard shown.count > 2 else { return }
        bridge.candidateClicked(2)
        bridge.flushAfterKey()
        #expect(client.commits == [shown[2]])
    }

    // MARK: [5/6] A reset keeps the same field's telling; an untold field stays untold

    private func makeBridge(client: RecordingIBusClient) -> SessionBridge {
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            return config
        }
        services.unwrittenRemovals = { [] }
        services.removeCandidate = { _ in }
        services.learnEnglishWord = { _ in }
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        return bridge
    }

    @Test func resetKeepsTheSelectionAndPasswordStateOfTheSameField() {
        // Told ordinary, with a selection: after a reset (a click, a caret move that changed
        // nothing — no unchanged telling follows) the selection is still the draft's.
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)
        let bridge = makeBridge(client: client)
        bridge.contentTypeChanged(purpose: 0)
        bridge.focusIn()
        bridge.surroundingTextChanged(client.surrounding)
        bridge.reset()
        _ = bridge.key(keyval: 0x40, keycode: 0, state: 0, characters: "@")
        #expect(bridge.session.composer.selection?.text == "world")

        // Told a password field: the reset keeps that too, and nothing is read.
        let secretClient = RecordingIBusClient()
        secretClient.setField("hello world", cursor: 11, anchor: 6)
        let secret = makeBridge(client: secretClient)
        secret.contentTypeChanged(purpose: 8)
        secret.focusIn()
        secret.surroundingTextChanged(secretClient.surrounding)
        secret.reset()
        _ = secret.key(keyval: 0x40, keycode: 0, state: 0, characters: "@")
        #expect(secret.session.composer.selection == nil)

        // Never told a content type, but the client tells its text: a reset does not
        // invent a type from any cache, and the selection the client told is still
        // the draft's (round 19: the ordinary GTK field).
        let untoldClient = RecordingIBusClient()
        untoldClient.setField("hello world", cursor: 11, anchor: 6)
        let untold = makeBridge(client: untoldClient)
        untold.focusIn()
        untold.surroundingTextChanged(untoldClient.surrounding)
        untold.reset()
        _ = untold.key(keyval: 0x40, keycode: 0, state: 0, characters: "@")
        #expect(untold.session.composer.selection?.text == "world")
    }

    // MARK: [15][16] The voice key's release stops the recorder, whose signals are unblocked

    @Test func stopInterruptsTheRecorderAtOnceAndItsSignalsAreUnblocked() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-pr1-voice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let maskFile = folder.appendingPathComponent("sigblk")
        let stoppedFile = folder.appendingPathComponent("stopped")
        let script = folder.appendingPathComponent("fake-arecord")
        // A recorder that says which signals it was started with blocked, and answers SIGINT as
        // arecord does: started with SIGINT blocked (libdispatch's mask, inherited), the trap
        // never runs and the stop waits out its timeout and SIGKILLs it instead.
        try Data("""
            #!/bin/sh
            grep '^SigBlk:' /proc/self/status > '\(maskFile.path)'
            trap 'echo stopped > \(stoppedFile.path); exit 0' INT TERM
            while :; do sleep 0.05; done
            """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let updates = LockedBox<[VoiceUpdate]>([])
        let session = LinuxDictationSession(
            id: 41, language: .english,
            deliver: { update in updates.withLock { $0.append(update) } },
            recorderPathOverride: script.path, spawnHook: nil)
        session.start()
        #expect(waitFor { FileManager.default.fileExists(atPath: maskFile.path) })
        let maskLine = try String(contentsOf: maskFile, encoding: .utf8)
        let maskHex = maskLine.split(separator: ":").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mask = UInt64(maskHex, radix: 16) ?? .max
        #expect(mask & (UInt64(1) << (2 - 1)) == 0, "SIGINT blocked in the recorder: \(maskLine)")
        #expect(mask & (UInt64(1) << (15 - 1)) == 0, "SIGTERM blocked in the recorder: \(maskLine)")
        session.stop()
        // Interrupted where the key was let go, not after a partial pass or a timeout.
        #expect(waitFor({ FileManager.default.fileExists(atPath: stoppedFile.path) }, seconds: 3))
        #expect(waitFor { updates.withLock { !$0.isEmpty } })
    }

    // MARK: The C side, pinned where a headless test can see it

    @Test func theEngineSideOfTheBatchIsWired() throws {
        let engine = try read("IBus/engine.c")
        // [1/6] The panel's four buttons drive the session, not the table alone.
        for handler in ["page_up = aioime_page_up", "page_down = aioime_page_down",
                        "cursor_up = aioime_cursor_up", "cursor_down = aioime_cursor_down"] {
            #expect(engine.contains(handler), "engine.c does not wire \(handler)")
        }
        // [14] The ghost (and every other preedit: a prompt, a kept draft) goes in as a clearing
        // preedit, so no client commits it into the field on focus-out or reset.
        #expect(engine.contains("IBUS_ENGINE_PREEDIT_CLEAR);"))
        #expect(!engine.contains("IBUS_ENGINE_PREEDIT_COMMIT"))
        #expect(engine.contains("aioime_clear_ghost(engine);"))
        // [27] A Wayland session trusts the active window only with its focused state.
        #expect(engine.contains("WAYLAND_DISPLAY"))
        #expect(engine.contains("_NET_WM_STATE_FOCUSED"))
        // [5/6] The surrounding text is asked for anew at a focus and a reset.
        #expect(engine.components(separatedBy: "ibus_engine_get_surrounding_text").count >= 4)

        let main = try read("IBus/main.c")
        // [28] A second engine process is refused, not queued.
        #expect(main.contains("IBUS_BUS_NAME_FLAG_DO_NOT_QUEUE"))
        #expect(main.contains("aioime_name_reply_is_primary"))
        // [13] librime is finalized on the way out.
        #expect(main.contains("aioime_rime_finalize();"))

        let rime = try read("Sources/AllInOneIMELinux/RimeServiceLinux.swift")
        // [12] Nothing-to-deploy is not retried as a refusal; [13] the finalize itself.
        #expect(!rime.contains("attempt < 40"))
        #expect(rime.contains("join_maintenance_thread()"))
        #expect(rime.contains("api.pointee.finalize()"))

        // [44] Removing the voice package turns dictation off only with no from-source copy.
        let readme = try read("README.md")
        #expect(readme.contains("turns\ndictation back off only where no from-source copy"))
    }
}
