import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Clipboard history on Linux, driven headless: the store and the recorder over a fake clipboard, and the
/// bridge's ⌃V panel over a seeded store — the desktop acceptance (round 6) drives the same path through
/// real copies in mousepad.
@Suite struct ClipboardHistoryTests {
    private func tempStore() -> ClipboardHistoryStore {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-clipboard-test-\(UUID().uuidString).json")
        return ClipboardHistoryStore(file: file)
    }

    @Test func theStoreKeepsNewestFirstAndACopyAgainStandsFirst() {
        let store = tempStore()
        let t0 = Date(timeIntervalSince1970: 1_000)
        store.record(text: "first", at: t0, keeping: 20)
        store.record(text: "second", at: t0.addingTimeInterval(10), keeping: 20)
        #expect(store.items().map(\.text) == ["second", "first"])
        #expect(store.newestText == "second")
        store.record(text: "first", at: t0.addingTimeInterval(20), keeping: 20)
        #expect(store.items().map(\.text) == ["first", "second"])  // each text once, the copy again first
        store.record(text: "third", at: t0.addingTimeInterval(30), keeping: 2)
        #expect(store.items().map(\.text) == ["third", "first"])  // trimmed to what it keeps
        store.clear()
        #expect(store.isEmpty)
    }

    @Test func theStoreSurvivesBeingReadBackFromItsFile() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-clipboard-test-\(UUID().uuidString).json")
        ClipboardHistoryStore(file: file).record(text: "kept", at: Date(timeIntervalSince1970: 42), keeping: 20)
        let reread = ClipboardHistoryStore(file: file)
        #expect(reread.items().map(\.text) == ["kept"])
        #expect(reread.items().first?.copiedAt == Date(timeIntervalSince1970: 42))
    }

    /// A recorder over a clipboard the test sets, and a config it sets: one `pollOnce` per look.
    private final class FakeWatch: @unchecked Sendable {
        var clipboard: String?
        var config = Config.default
        let store: ClipboardHistoryStore
        lazy var recorder = LinuxClipboardRecorder(
            store: store,
            read: { [weak self] in self?.clipboard.map { ClipboardRead.value($0) } ?? .empty },
            readImage: { .empty }, targets: { ["text/plain"] }, canRead: { true },
            loadConfig: { [weak self] in self?.config ?? .default }, now: { Date(timeIntervalSince1970: 500) })

        init() { store = ClipboardHistoryStore(
            file: FileManager.default.temporaryDirectory
                .appendingPathComponent("aioime-clipboard-test-\(UUID().uuidString).json")) }
    }

    @Test func theRecorderSeedsOnItsFirstLookThenKeepsChanges() {
        let watch = FakeWatch()
        watch.clipboard = "already there"
        watch.recorder.pollOnce()
        #expect(watch.store.isEmpty)  // what the clipboard held before the watch is not a copy it saw
        watch.clipboard = "fresh copy"
        watch.recorder.pollOnce()
        #expect(watch.store.items().map(\.text) == ["fresh copy"])
        watch.recorder.pollOnce()  // unchanged: nothing kept twice
        #expect(watch.store.items().count == 1)
        watch.clipboard = "   "
        watch.recorder.pollOnce()  // a blank copy is not kept, and does not displace the last
        #expect(watch.store.items().map(\.text) == ["fresh copy"])
    }

    @Test func withTheSettingOffTheRecorderEmptiesTheStoreAndKeepsNothing() {
        let watch = FakeWatch()
        watch.clipboard = "one"
        watch.recorder.pollOnce()
        watch.clipboard = "two"
        watch.recorder.pollOnce()
        #expect(watch.store.items().count == 1)
        watch.config.clipboardHistory = false
        watch.clipboard = "three"
        watch.recorder.pollOnce()
        #expect(watch.store.isEmpty)  // off deletes the history, as the Mac's does
        watch.recorder.pollOnce()
        #expect(watch.store.isEmpty)
    }

    @Test func controlVOpensTheHistoryPanelAndReturnPutsTheChosenTextIn() {
        let client = RecordingIBusClient()
        let store = tempStore()
        let t0 = Date(timeIntervalSince1970: 2_000)
        store.record(text: "beta text", at: t0, keeping: 20)
        store.record(text: "gamma text", at: t0.addingTimeInterval(10), keeping: 20)
        let recorder = LinuxClipboardRecorder(store: store, read: { .value("alpha text") },
                                              readImage: { .empty }, targets: { ["text/plain"] },
                                              canRead: { true },
                                              loadConfig: { .default }, now: { t0 })
        recorder.pollOnce()  // the watch's current clipboard: "alpha text", not the history's newest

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
        bridge.clipboardReader = { answer in answer(.text("alpha text")) }
        bridge.focusIn()

        // ⌃V: the key is taken, the read is answered, the panel lists the clipboard then the history.
        #expect(bridge.key(keyval: 0x76, keycode: 0, state: IBusKeyMapping.controlMask, characters: "v"))
        bridge.pump()
        let rows = client.candidates?.rows.map(\.text) ?? []
        #expect(rows == ["alpha text", "gamma text", "beta text"])
        // ↓ moves to the history's newest; ⏎ puts it in.
        _ = bridge.key(keyval: 0xFF54, keycode: 0, state: 0, characters: "")
        _ = bridge.key(keyval: 0xFF0D, keycode: 0, state: 0, characters: "")
        bridge.flushAfterKey()
        #expect(client.commits == ["gamma text"])
    }
}
