import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 8's three, driven headless through the bridge as the earlier rounds': voice input (the right
/// Ctrl held, a dictation behind the session's own outputs), autocomplete's ghost (shown as the
/// preedit, Tab puts it in, Esc waves it away), and type-out (a result paced into the field, settled
/// by the next key). The provider is stubbed (the repo's rule: tests are offline and free) — here the
/// core's on-device seam carries a stub model, as round 4's test's does.
/// Serialized: these tests wait on the session's real timers (the voice key's hold, autocomplete's
/// pause, a type-out's pace), which the whole suite's parallel run would starve.
@Suite(.serialized) struct SessionBridgeRound8Tests {
    /// A model that answers at once with a fixed text, whatever it is asked.
    private struct FixedModel: AppleModelBackend {
        let reply: String
        var availability: AppleModelAvailability { .available }
        var contextSize: Int { 128_000 }
        var supportedLanguages: Set<String> { ["zh", "en"] }
        func respond(to request: AppleModelRequest) -> AsyncThrowingStream<AppleModelSnapshot, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(AppleModelSnapshot(text: reply))
                continuation.finish()
            }
        }
    }

    /// A dictation the test drives: it records its start and stop, and on stop it delivers its transcript
    /// as a real one delivers whisper.cpp's.
    private final class FakeDictation: LinuxDictation, @unchecked Sendable {
        let id: Int
        private let deliver: @Sendable (VoiceUpdate) -> Void
        private let lock = NSLock()
        private var state = (started: false, stopped: false, cancelled: false)

        init(id: Int, deliver: @escaping @Sendable (VoiceUpdate) -> Void) {
            self.id = id
            self.deliver = deliver
        }

        var started: Bool { lock.withLock { state.started } }
        var stopped: Bool { lock.withLock { state.stopped } }
        var cancelled: Bool { lock.withLock { state.cancelled } }

        func start() { lock.withLock { state.started = true } }
        func stop() {
            lock.withLock { state.stopped = true }
            deliver(.finished("今天天气不错", id: id))
        }
        func cancel() { lock.withLock { state.cancelled = true } }
    }

    private func press(_ bridge: SessionBridge, _ keyval: UInt32, _ typed: String, state: UInt32 = 0) {
        _ = bridge.key(keyval: keyval, keycode: 0, state: state, characters: typed)
    }

    private func type(_ bridge: SessionBridge, _ text: String) {
        for character in text { press(bridge, UInt32(character.unicodeScalars.first?.value ?? 0), String(character)) }
    }

    /// Pumps the bridge (its wake, as the C engine's idle callback does) until `done` or the deadline.
    private func pump(_ bridge: SessionBridge, until done: () -> Bool, timeout: TimeInterval = 8) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !done() {
            bridge.pump()
            Thread.sleep(forTimeInterval: 0.02)
        }
        bridge.pump()
    }

    // MARK: Voice

    @Test func holdingTheRightCtrlDictatesAndTheTranscriptGoesIn() {
        let client = RecordingIBusClient()
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.voiceInput = true
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.voiceSupported = { true }
        let bridge = SessionBridge(client: client, services: services)
        let fake = LockedBox<FakeDictation?>(nil)
        bridge.dictationFactory = { id, _, deliver in
            let dictation = FakeDictation(id: id, deliver: deliver)
            fake.withLock { $0 = dictation }
            return dictation
        }
        bridge.focusIn()

        // The right Ctrl down, alone: the key's state is the bridge's to keep, and the session arms.
        press(bridge, 0xFFE4, "", state: IBusKeyMapping.controlMask)
        #expect(LinuxVoiceKeyState.shared.isHeld)
        // The hold timer (0.45 s) fires through the bridge's own timers: dictation starts.
        pump(bridge, until: { fake.withLock { $0 }?.started == true }, timeout: 5)
        #expect(fake.withLock { $0 }?.started == true)

        // The key let go: the session stops the dictation, whose transcript goes into the field.
        press(bridge, 0xFFE4, "", state: IBusKeyMapping.releaseMask)
        #expect(!LinuxVoiceKeyState.shared.isHeld)
        #expect(fake.withLock { $0 }?.stopped == true)
        #expect(fake.withLock { $0 }?.cancelled == false)
        bridge.pump()
        #expect(client.fieldText.contains("今天天气不错"))
    }

    /// The same hold, with the state as X11 and IBus really send it: the press without ControlMask (the state
    /// before the key went down) and the release with it. Before the bridge corrected for the key's own bit,
    /// this press read as a release and the dictation never armed.
    @Test func holdingTheRightCtrlWithX11StateDictates() {
        let client = RecordingIBusClient()
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.voiceInput = true
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.voiceSupported = { true }
        let bridge = SessionBridge(client: client, services: services)
        let fake = LockedBox<FakeDictation?>(nil)
        bridge.dictationFactory = { id, _, deliver in
            let dictation = FakeDictation(id: id, deliver: deliver)
            fake.withLock { $0 = dictation }
            return dictation
        }
        bridge.focusIn()

        press(bridge, 0xFFE4, "", state: 0)
        pump(bridge, until: { fake.withLock { $0 }?.started == true }, timeout: 5)
        #expect(fake.withLock { $0 }?.started == true)

        press(bridge, 0xFFE4, "", state: IBusKeyMapping.controlMask | IBusKeyMapping.releaseMask)
        #expect(fake.withLock { $0 }?.stopped == true)
        bridge.pump()
        #expect(client.fieldText.contains("今天天气不错"))
    }

    @Test func voiceStaysOffWhenTheSettingsSaySo() {
        let client = RecordingIBusClient()
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.voiceInput = false  // the trial's switch, off: the hold starts nothing
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.voiceSupported = { true }
        let bridge = SessionBridge(client: client, services: services)
        let made = LockedBox(0)
        bridge.dictationFactory = { id, _, deliver in
            made.withLock { $0 += 1 }
            return FakeDictation(id: id, deliver: deliver)
        }
        bridge.focusIn()
        press(bridge, 0xFFE4, "", state: IBusKeyMapping.controlMask)
        pump(bridge, until: { false }, timeout: 1.2)
        press(bridge, 0xFFE4, "", state: IBusKeyMapping.releaseMask)
        bridge.pump()
        #expect(made.withLock { $0 } == 0)
        #expect(client.fieldText.isEmpty)
    }

    // MARK: Autocomplete's ghost

    /// A bridge in English, autocomplete on, the stub model answering `reply` to whatever it is asked.
    private func ghostBridge(reply: String) -> (bridge: SessionBridge, client: RecordingIBusClient) {
        let client = RecordingIBusClient()
        let config: Config = {
            var config = Config.fresh
            config.inputLanguages = [.english, .chinese]
            config.defaultInput = .english
            config.provider = .apple
            config.autocomplete = true
            return config
        }()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.converter = Converter(loadConfig: { config }, loadJargon: { _ in [] }, appleModel: FixedModel(reply: reply))
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        // The field's client set its content type (an ordinary field) before the focus, as a GTK
        // client's does: told, so the field may be read for a suggestion. An untold field is not.
        bridge.contentTypeChanged(purpose: 0)
        return (bridge, client)
    }

    /// Types into the field as the app would show it: the key to the bridge, then the field's own text
    /// (and what it tells of itself) caught up, as a real client's would be.
    private func typeIntoField(_ bridge: SessionBridge, _ client: RecordingIBusClient, _ text: String) {
        for character in text {
            press(bridge, UInt32(character.unicodeScalars.first?.value ?? 0), String(character))
            let grown = client.fieldText + String(character)
            client.setField(grown, cursor: grown.count, anchor: grown.count)
            bridge.surroundingTextChanged(client.surrounding)
        }
    }

    @Test func theGhostShowsAsThePreeditAndTabPutsItIn() {
        let (bridge, client) = ghostBridge(reply: " and sunny outside")
        bridge.focusIn()
        typeIntoField(bridge, client, "The weather today is nice")
        // The pause, the field read, the model's answer, the ghost: up as the preedit, grey in the C
        // side's rendering — here, recorded as the ghost, apart from the panel's preedit and the
        // auxiliary line it used to ride on.
        pump(bridge, until: { client.ghost?.visible == true })
        #expect(client.ghost?.visible == true)
        #expect(client.ghost?.text.contains("sunny") == true)
        #expect(client.auxiliary?.visible != true)

        // A Tab in the first 0.12 s is the app's (the core's grace, lest a fast typist's Tab be
        // stolen): let the suggestion settle, as a reader's pause would.
        pump(bridge, until: { false }, timeout: 0.4)
        press(bridge, 0xFF09, "\t")  // Tab: the suggestion goes in
        bridge.flushAfterKey()
        #expect(client.fieldText.hasPrefix("The weather today is nice"))
        #expect(client.fieldText.contains("sunny"))
        #expect(client.ghost?.visible != true)
    }

    @Test func escapeWavesTheGhostAwayAndNothingGoesIn() {
        let (bridge, client) = ghostBridge(reply: " and sunny outside")
        bridge.focusIn()
        typeIntoField(bridge, client, "The weather today is nice")
        pump(bridge, until: { client.ghost?.visible == true })
        #expect(client.ghost?.visible == true)

        press(bridge, 0xFF1B, "")  // Esc: waved away
        bridge.pump()
        #expect(client.ghost?.visible != true)
        #expect(!client.fieldText.contains("sunny"))
    }

    // MARK: Type-out

    /// A bridge whose `@improve` is answered by the stub model with `reply`, type-out on at `rate`.
    private func typeOutBridge(reply: String, rate: Double, mistakes: Bool) -> (bridge: SessionBridge, client: RecordingIBusClient) {
        let client = RecordingIBusClient()
        let config: Config = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            config.provider = .apple
            config.typeOut = true
            config.typeOutRate = rate
            config.typeOutMistakes = mistakes
            return config
        }()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.converter = Converter(loadConfig: { config }, loadJargon: { _ in [] }, appleModel: FixedModel(reply: reply))
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        return (bridge, client)
    }

    /// Runs `@improve` over 你好 (typed as pinyin into the command's line) and picks the first version:
    /// the answer is in the field, typed out or at once by the settings.
    private func runImprove(_ bridge: SessionBridge) {
        bridge.focusIn()
        type(bridge, "@")
        type(bridge, "improve")
        press(bridge, 0xFF0D, "\r")
        type(bridge, "nihao")
        press(bridge, 0x20, " ")
        press(bridge, 0xFF0D, "\r")
    }

    @Test func aResultIsTypedOutACharacterAtATime() {
        let reply = "今天天气晴朗，我们出去走走吧"
        let (bridge, client) = typeOutBridge(reply: reply, rate: 40, mistakes: false)
        runImprove(bridge)
        // The versions panel first; picking the first starts the typing out.
        pump(bridge, until: { client.candidates?.rows.contains { $0.text.contains("今天天气晴朗") } == true }, timeout: 5)
        press(bridge, 0xFF0D, "\r")
        bridge.flushAfterKey()
        // Paced: a proper part of the reply is in the field before the whole of it is.
        var sawPart = false
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, client.fieldText != reply {
            bridge.pump()
            if !client.fieldText.isEmpty, reply.hasPrefix(client.fieldText) { sawPart = true }
            Thread.sleep(forTimeInterval: 0.005)
        }
        #expect(sawPart)
        #expect(client.fieldText == reply)
        // It went in as characters, not as one commit.
        #expect(client.commits.count > 1)
        #expect(client.commits.allSatisfy { $0.count <= 2 })
    }

    @Test func typeOutWithSlipsStillLeavesExactlyTheText() {
        let reply = "今天天气晴朗，我们出去走走吧"
        let (bridge, client) = typeOutBridge(reply: reply, rate: 40, mistakes: true)
        runImprove(bridge)
        pump(bridge, until: { client.candidates?.rows.contains { $0.text.contains("今天天气晴朗") } == true }, timeout: 5)
        press(bridge, 0xFF0D, "\r")
        bridge.flushAfterKey()
        pump(bridge, until: { client.fieldText == reply }, timeout: 15)
        #expect(client.fieldText == reply)
    }

    @Test func aKeyDuringTypeOutPutsTheRestInAtOnce() {
        let reply = "今天天气晴朗，我们出去走走吧"
        let (bridge, client) = typeOutBridge(reply: reply, rate: 2, mistakes: false)
        runImprove(bridge)
        pump(bridge, until: { client.candidates?.rows.contains { $0.text.contains("今天天气晴朗") } == true }, timeout: 5)
        press(bridge, 0xFF0D, "\r")
        bridge.flushAfterKey()
        // Slowly typed (2 a second): wait for the first character, then a key settles the rest at once.
        pump(bridge, until: { !client.fieldText.isEmpty }, timeout: 5)
        #expect(!client.fieldText.isEmpty)
        #expect(client.fieldText != reply)
        press(bridge, 0x61, "a")
        #expect(client.fieldText == reply)
    }
}
