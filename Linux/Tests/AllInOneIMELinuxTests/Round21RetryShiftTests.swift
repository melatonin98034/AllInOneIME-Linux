import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Two medium defects the round-20 fixes left behind. The schema
/// selection retry worked by invalidating the engine, and the core
/// answers a fresh engine by putting the field back in its starting
/// input — so with a picked scheme's data missing, a Shift tap to
/// English was undone by the next few keys, each retry flipping the
/// field back to Chinese. And a switch tap owed from deployment was
/// settled only ahead of the next ordinary key: tapped again once
/// deployment had landed, the field showed English, then the owed tap
/// replayed ahead of the first letter and flipped it back to Chinese —
/// the language shown was not the language that typed.
@Suite struct Round21RetryShiftTests {
    private func chineseConfig() -> Config {
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.chineseCharacters = .simplified
        return config
    }

    @discardableResult
    private func press(_ bridge: SessionBridge, _ keyval: UInt32, typed: String) -> Bool {
        bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
    }

    private func type(_ bridge: SessionBridge, _ text: String) {
        for character in text {
            press(bridge, character.unicodeScalars.first?.value ?? 0,
                  typed: String(character))
        }
    }

    private func shiftTap(_ bridge: SessionBridge) {
        bridge.key(keyval: 0xFFE1, keycode: 0, state: 0, characters: "")
        bridge.key(keyval: 0xFFE1, keycode: 0,
                   state: IBusKeyMapping.shiftMask | IBusKeyMapping.releaseMask,
                   characters: "")
    }

    private func makeBridge(
        config: LockedBox<Config>,
        configure: (inout SessionServices) -> Void
    ) -> (bridge: SessionBridge, client: RecordingIBusClient) {
        let client = RecordingIBusClient()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config.withLock { $0 } }
        services.unwrittenRemovals = { [] }
        services.removeCandidate = { _ in }
        services.learnEnglishWord = { _ in }
        configure(&services)
        let bridge = SessionBridge(client: client, services: services)
        bridge.configProblemProvider = { nil }
        bridge.schemeMissingFiles = { _ in [] }
        return (bridge, client)
    }

    // MARK: The selection retry must not reset the field's language

    /// Level one whose Quick selection fails its first `failures` asks
    /// (the scheme's data missing, or its deployment not landed), then
    /// takes, with the production retry state deciding its validity, as
    /// `RimeEngine` wires it.
    private final class MissingSchemeEngine: PinyinEngine, SchemaSelectionRetrying {
        var failuresLeft: Int
        private(set) var schema = "rime_ice"
        private(set) var attempts: [String] = []
        private(set) var input = ""
        private var retry = SchemaSelectionRetry()
        private var ascii = false
        private var pending: String?
        private let dictionary: [String: [String: [String]]] = [
            "rime_ice": ["nihao": ["你好"]],
            "quick5": ["ab": ["明"]],
        ]

        init(failures: Int) { failuresLeft = failures }

        var selectionOwed: Bool { retry.owed(generation: 1) }
        var isValid: Bool { !selectionOwed }

        func selectSchema(_ id: String) -> Bool {
            attempts.append(id)
            if id == schema {
                retry.reset()
                return true
            }
            if failuresLeft > 0 {
                failuresLeft -= 1
                retry.record(schema: id, generation: 1, selected: false)
                return false
            }
            schema = id
            input = ""
            retry.record(schema: id, generation: 1, selected: true)
            return true
        }

        private func candidates() -> [String] {
            dictionary[schema]?[input] ?? (input.isEmpty ? [] : [input])
        }

        func processKey(_ keycode: Int32, mask: Int32) -> Bool {
            if ascii { return false }
            switch keycode {
            case 0x61...0x7A:
                input.append(Character(Unicode.Scalar(UInt8(keycode))))
                return true
            case RimeKey.space where !input.isEmpty:
                pending = (pending ?? "") + candidates()[0]
                input = ""
                return true
            default:
                return !input.isEmpty
            }
        }

        func takeCommit() -> String? { defer { pending = nil }; return pending }
        func snapshot() -> EngineSnapshot {
            EngineSnapshot(
                isComposing: !input.isEmpty, preedit: input, cursor: input.count,
                candidates: candidates().enumerated().map {
                    EngineCandidate(label: String($0.offset + 1), text: $0.element)
                },
                highlighted: 0, isAsciiMode: ascii)
        }
        func selectCandidate(onPage index: Int) -> Bool {
            guard candidates().indices.contains(index) else { return false }
            pending = (pending ?? "") + candidates()[index]
            input = ""
            return true
        }
        func commitComposition() -> String? {
            guard !input.isEmpty else { return nil }
            pending = (pending ?? "") + candidates()[0]
            input = ""
            return takeCommit()
        }
        var rawInput: String { input }
        func clearComposition() { input = "" }
        func setAsciiMode(_ on: Bool) { ascii = on }
    }

    private func quickBridge(
        engine: MissingSchemeEngine
    ) -> (bridge: SessionBridge, client: RecordingIBusClient) {
        var config = chineseConfig()
        SettingsSupport.applyPinyinScheme(.quick, to: &config)
        let box = LockedBox(config)
        return makeBridge(config: box) { services in
            services.levelOne = { .engine(engine) }
            services.engineIsValid = { _ in engine.isValid }
        }
    }

    @Test func aMissingSchemesRetryDoesNotFlipEnglishBackToChinese() {
        // Quick's data isn't installed: every selection ask fails.
        let engine = MissingSchemeEngine(failures: .max)
        let (bridge, client) = quickBridge(engine: engine)
        bridge.focusIn()
        // The user gives up on Chinese for now and taps Shift: English,
        // and the letters after it are the app's, key after key — no
        // retry flipping the field back under them.
        shiftTap(bridge)
        let language = bridge.session.composer.inputLanguage
        #expect(language == .english)
        for letter in "hello" {
            let handled = press(bridge, letter.unicodeScalars.first?.value ?? 0,
                                typed: String(letter))
            #expect(!handled)
            let languageAfter = bridge.session.composer.inputLanguage
            #expect(languageAfter == .english)
        }
        let composed = engine.input
        #expect(composed.isEmpty)
        let commits = client.commits
        #expect(commits.isEmpty)
        // The retry stayed bounded and the scheme that types is still
        // full pinyin, as the composer believes.
        let attempts = engine.attempts.filter { $0 == "quick5" }.count
        #expect(attempts == SchemaSelectionRetry.retryLimit + 1)
        let schema = engine.schema
        #expect(schema == "rime_ice")
        let scheme = bridge.session.composer.pinyinScheme
        #expect(scheme == .full)
        // Back to Chinese, full pinyin types as before.
        shiftTap(bridge)
        let languageAfter = bridge.session.composer.inputLanguage
        #expect(languageAfter == .chinese)
        type(bridge, "nihao")
        press(bridge, 0x20, typed: " ")
        let commitsAfter = client.commits
        #expect(commitsAfter == ["你好"])
    }

    @Test func aRetryThatLandsWhileSwitchingStillKeepsEnglish() {
        // The selection fails three asks — the deployment not landed
        // yet — then takes. The tap to English must stand either way,
        // and Quick is what types when Chinese comes back.
        let engine = MissingSchemeEngine(failures: 3)
        let (bridge, client) = quickBridge(engine: engine)
        bridge.focusIn()
        shiftTap(bridge)
        let language = bridge.session.composer.inputLanguage
        #expect(language == .english)
        for letter in "hello" {
            let handled = press(bridge, letter.unicodeScalars.first?.value ?? 0,
                                typed: String(letter))
            #expect(!handled)
            let languageAfter = bridge.session.composer.inputLanguage
            #expect(languageAfter == .english)
        }
        let schema = engine.schema
        #expect(schema == "quick5")
        let scheme = bridge.session.composer.pinyinScheme
        #expect(scheme == .quick)
        shiftTap(bridge)
        type(bridge, "ab")
        press(bridge, 0x20, typed: " ")
        let commits = client.commits
        #expect(commits == ["明"])
    }

    // MARK: An owed switch tap settles before the next tap is read

    @Test func aSecondTapAfterDeploymentIsNotUndoneByTheOwedOne() {
        let box = LockedBox(chineseConfig())
        let starting = LockedBox(true)
        let engine = StandInEngine()
        let (bridge, client) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        // Tapped while the dictionaries deploy: owed. Deployment lands
        // and, nothing having shown a switch, the user taps again.
        shiftTap(bridge)
        starting.withLock { $0 = false }
        shiftTap(bridge)
        // Two taps are back in Chinese, and that is what the field
        // shows at once — not English until the first letter flips it.
        let language = bridge.session.composer.inputLanguage
        #expect(language == .chinese)
        let line = client.auxiliary?.text ?? ""
        #expect(!line.contains("English"))
        type(bridge, "nihao")
        let languageAfter = bridge.session.composer.inputLanguage
        #expect(languageAfter == .chinese)
        press(bridge, 0x20, typed: " ")
        let commits = client.commits
        #expect(commits == ["你好"])
    }

    @Test func aSecondCapsLockPressAfterDeploymentIsNotUndone() {
        var config = chineseConfig()
        config.switchKey = .capsLock
        let box = LockedBox(config)
        let starting = LockedBox(true)
        let engine = StandInEngine()
        let (bridge, client) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        bridge.key(keyval: 0xFFE5, keycode: 0, state: IBusKeyMapping.lockMask, characters: "")
        starting.withLock { $0 = false }
        bridge.key(keyval: 0xFFE5, keycode: 0, state: IBusKeyMapping.lockMask, characters: "")
        let language = bridge.session.composer.inputLanguage
        #expect(language == .chinese)
        type(bridge, "nihao")
        press(bridge, 0x20, typed: " ")
        let commits = client.commits
        #expect(commits == ["你好"])
    }
}
