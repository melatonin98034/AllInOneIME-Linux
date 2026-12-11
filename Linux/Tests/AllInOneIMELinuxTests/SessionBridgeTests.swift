import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The bridge driven headless, as the core's tests drive a session through `FakeHost`: IBus's key events in (a
/// keyval, a hardware code, a state mask, what the key types), the `IBusClient`'s record out. The field the bridge
/// types into says nothing of itself (`FieldContext()`), as an IBus field is.
@Suite struct SessionBridgeTests {
    /// A bridge on a field that starts in Chinese, as a user who added Chinese has it: the core's own config, with
    /// Chinese first.
    private func makeBridge(layout: CandidateArrangement = .horizontal) -> (bridge: SessionBridge, client: RecordingIBusClient) {
        let client = RecordingIBusClient()
        var services = SessionServices.linux(engine: StandInEngine())
        // A fixed config, and no shared removal state: the shell's services read the real config
        // file and the shared writer's unwritten removals, and a parallel test that deletes a
        // candidate (Round9's ⌃⌦, which writes the real file) would filter 你好 out of this
        // suite's candidates mid-run — the parallel flake this isolation ends.
        services.loadSettings = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            config.candidateLayout = layout
            return config
        }
        services.unwrittenRemovals = { [] }
        services.removeCandidate = { _ in }
        services.learnEnglishWord = { _ in }
        return (SessionBridge(client: client, services: services), client)
    }

    /// A key as IBus hands it over: a letter types itself, the space bar a space, Return nothing.
    private func press(_ bridge: SessionBridge, _ keyval: UInt32, typed: String) -> Bool {
        bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
    }

    private func type(_ bridge: SessionBridge, _ text: String) {
        for character in text {
            let keyval = UInt32(character.unicodeScalars.first?.value ?? 0)
            _ = press(bridge, keyval, typed: String(character))
        }
    }

    @Test func pinyinComposesInThePreeditAndSpaceCommitsTheCandidate() {
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        type(bridge, "nihao")
        // Nothing is in the field yet: the letters are the preedit, the words the candidate table.
        #expect(client.commits.isEmpty)
        #expect(client.preedit?.visible == true)
        #expect(client.preedit?.text.contains("nihao") == true)
        #expect(client.candidates?.rows.map(\.text).contains("你好") == true)
        // The space bar picks the highlighted candidate: it goes into the field, the composition is done.
        #expect(press(bridge, 0x20, typed: " "))
        bridge.flushAfterKey()
        #expect(client.commits == ["你好"])
        #expect(client.preedit?.visible != true || client.preedit?.text.isEmpty == true)
    }

    @Test func theCandidateLayoutReachesTheClient() {
        // The core decides (`PanelModel.horizontal` from `Config.candidateLayout`); the bridge
        // hands it on rather than dropping it, so the lookup table can lay the rows out so.
        let (row, rowClient) = makeBridge(layout: .horizontal)
        row.focusIn()
        type(row, "nihao")
        #expect(rowClient.candidates?.horizontal == true)
        let (column, columnClient) = makeBridge(layout: .vertical)
        column.focusIn()
        type(column, "nihao")
        #expect(columnClient.candidates?.horizontal == false)
    }

    @Test func aKeyTheSessionDoesNotTakeIsLeftToTheApplication() {
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        // F5 with nothing composed: not the session's.
        #expect(!press(bridge, 0xFFC2, typed: ""))
        #expect(client.commits.isEmpty)
        // A key's release is never the session's.
        #expect(!bridge.key(keyval: 0x61, keycode: 0, state: IBusKeyMapping.releaseMask, characters: "a"))
    }

    @Test func backspaceTakesALetterBackAndEscapeDropsTheComposition() {
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        type(bridge, "wo")
        #expect(client.preedit?.text.contains("wo") == true)
        _ = press(bridge, 0xFF08, typed: "")  // BackSpace
        #expect(client.preedit?.text.contains("w") == true)
        #expect(client.preedit?.text.contains("wo") != true)
        _ = press(bridge, 0xFF1B, typed: "")  // Escape
        #expect(client.commits.isEmpty)
        #expect(client.preedit?.visible != true || client.preedit?.text.isEmpty == true)
    }

    @Test func clickingACandidateCommitsIt() {
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        type(bridge, "jintian")
        let rows = client.candidates?.rows ?? []
        let index = rows.firstIndex { $0.text == "今天" }
        #expect(index != nil)
        if let index { bridge.candidateClicked(index) }
        bridge.flushAfterKey()
        #expect(client.commits == ["今天"])
    }
}
