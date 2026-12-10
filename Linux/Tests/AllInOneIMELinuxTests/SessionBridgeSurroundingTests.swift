import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The field's own text through the bridge, headless: the client is a field with text and a selection in
/// it (`RecordingIBusClient`'s model), the bridge is told what a real client tells it (the surrounding text
/// as it changes, the content type once), and the session's reads of the field — the selection a draft
/// starts on, the text around the caret — and its replacements of a range are checked against the field as
/// the app would show it. The desktop acceptance (round 5) is this over real IBus in mousepad.
@Suite struct SessionBridgeSurroundingTests {
    /// A model that answers at once, with one polished line (the repo's rule: tests stub the provider).
    private struct StubModel: AppleModelBackend {
        var availability: AppleModelAvailability { .available }
        var contextSize: Int { 128_000 }
        var supportedLanguages: Set<String> { ["zh", "en"] }
        func respond(to request: AppleModelRequest) -> AsyncThrowingStream<AppleModelSnapshot, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(AppleModelSnapshot(text: "你好呀"))
                continuation.finish()
            }
        }
    }

    /// A bridge on a field whose client tells its text, in Chinese mode, with the stub model answering:
    /// `SessionBridgeAITests`' setup, plus the field's telling.
    private func makeBridge(client: RecordingIBusClient) -> SessionBridge {
        let config: Config = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            config.provider = .apple
            return config
        }()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.converter = Converter(loadConfig: { config }, loadJargon: { _ in [] }, appleModel: StubModel())
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        return bridge
    }

    private func press(_ bridge: SessionBridge, _ keyval: UInt32, _ typed: String) {
        _ = bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
    }

    private func type(_ bridge: SessionBridge, _ text: String) {
        for character in text { press(bridge, UInt32(character.unicodeScalars.first?.value ?? 0), String(character)) }
    }

    /// The field as a client tells it: its text as the surrounding text, its kind as the content type
    /// (0: a free-form field), both before the focus, as a GTK client tells them around it.
    private func tellField(_ bridge: SessionBridge, _ client: RecordingIBusClient) {
        bridge.contentTypeChanged(purpose: 0)
        bridge.focusIn()
        bridge.surroundingTextChanged(client.surrounding)
    }

    @Test func theSelectionIsReadAsTheMagicKeyIsPressed() {
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)  // "world" selected
        let bridge = makeBridge(client: client)
        tellField(bridge, client)

        type(bridge, "@")
        // The draft starts on the selection the field told: the command will work on "world".
        #expect(bridge.session.composer.selection?.text == "world")
        #expect(bridge.session.composer.selection?.range == 6..<11)
    }

    @Test func aResultReplacesTheSelectionInTheField() {
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)  // "world" selected
        let bridge = makeBridge(client: client)
        tellField(bridge, client)

        type(bridge, "@")
        type(bridge, "improve")
        press(bridge, 0xFF0D, "\r")  // Return: the command is chosen, on the selection
        press(bridge, 0xFF0D, "\r")  // Return: it runs on the selection (no second press is a harm if it ran)

        // The answer lands when it lands; give it five seconds, as a typist would see it stream in.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, client.candidates?.rows.contains(where: { $0.text.contains("你好呀") }) != true {
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(client.candidates?.rows.contains { $0.text.contains("你好呀") } == true)

        press(bridge, 0xFF0D, "\r")  // Return: the first version takes the selection's place
        bridge.flushAfterKey()
        // The selection's text was taken out at its offset from the caret, and the version put in there:
        // the field as the app shows it, not a commit at the caret with "world" still standing.
        #expect(client.deletes.map { [$0.offset, $0.count] } == [[-5, 5]])
        #expect(client.fieldText == "hello 你好呀")
    }

    @Test func noSurroundingTextToldMeansNoSelectionRead() {
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)
        let bridge = makeBridge(client: client)
        bridge.focusIn()  // the client never tells its text (an X11 app, a client without the capability)

        type(bridge, "@")
        // The list still opens; the draft starts on nothing, as it did before the reading was wired.
        #expect(client.candidates?.visible == true)
        #expect(bridge.session.composer.selection == nil)
    }

    @Test func aPasswordFieldByContentTypeIsToldAndNotRead() {
        let client = RecordingIBusClient()
        client.setField("secret", cursor: 6, anchor: 0)
        let bridge = makeBridge(client: client)
        bridge.contentTypeChanged(purpose: 8)  // IBusInputPurpose PASSWORD
        bridge.focusIn()
        bridge.surroundingTextChanged(client.surrounding)

        type(bridge, "@")
        // Nothing of a password field is read for a command, and no draft starts on its text.
        #expect(bridge.session.composer.selection == nil)
        #expect(client.candidates?.visible != true)
    }

    @Test func surroundingTextConversionsAcrossASurrogatePair() {
        // 👍 is one character (one scalar) but two UTF-16 units: the two countings must not mix.
        let surrounding = SurroundingText(text: "a👍b", cursor: 2, anchor: 1)  // 👍 selected
        let selection = LinuxFieldReading.selection(surrounding)
        #expect(selection?.text == "👍")
        #expect(selection?.range == 1..<3)
        #expect(surrounding.characterRange(atUTF16: 1..<3) == 1..<2)
        #expect(surrounding.substring(atUTF16: 1..<3) == "👍")
        #expect(surrounding.substring(atUTF16: 2..<3) == nil)  // the middle of the pair names nothing
        let field = LinuxFieldReading.fieldText(surrounding, before: 10, after: 10)
        #expect(field?.before == "a")
        #expect(field?.after == "b")
    }
}
