import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 18's "hard to use" items 8–10, fixed Linux-side: a runtime
/// scheme switch that takes effect without an IBus restart (and the
/// characters it picked going back with it), letters held through a
/// deployment keeping the Space that picks them, and a field in English
/// saying so with the way back to Chinese.
@Suite struct Round20SchemeLanguageTests {
    private func chineseConfig() -> Config {
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.chineseCharacters = .simplified
        return config
    }

    private func makeBridge(
        config: LockedBox<Config>,
        configure: (inout SessionServices) -> Void = { _ in }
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

    // MARK: Item 8 — the characters follow the scheme back

    @Test func leavingQuickPutsItsCharactersBack() {
        var config = Config.default
        SettingsSupport.applyPinyinScheme(.quick, to: &config)
        #expect(config.chineseCharacters == .hongkong)
        // Back to full pinyin: Hong Kong traditional was Quick's pick,
        // not the user's for full pinyin, so it goes back to following
        // the system instead of standing until reset by hand.
        SettingsSupport.applyPinyinScheme(.full, to: &config)
        #expect(config.typedPinyin == .full)
        #expect(config.chineseCharacters == nil)
        // The same leaving Zhuyin for a Shuangpin scheme.
        SettingsSupport.applyPinyinScheme(.zhuyin, to: &config)
        #expect(config.chineseCharacters == .taiwan)
        SettingsSupport.applyPinyinScheme(.xiaohe, to: &config)
        #expect(config.chineseCharacters == nil)
    }

    @Test func charactersPickedByHandStayAcrossSchemeSwitches() {
        var config = Config.default
        config.chineseCharacters = .simplified
        SettingsSupport.applyPinyinScheme(.quick, to: &config)
        #expect(config.chineseCharacters == .simplified)
        SettingsSupport.applyPinyinScheme(.full, to: &config)
        #expect(config.chineseCharacters == .simplified)
        // Between Zhuyin and Quick the characters stand, as before: the
        // first scheme's pick is kept, not replaced by the second's.
        var fresh = Config.default
        SettingsSupport.applyPinyinScheme(.zhuyin, to: &fresh)
        SettingsSupport.applyPinyinScheme(.quick, to: &fresh)
        #expect(fresh.chineseCharacters == .taiwan)
    }

    @Test func aSchemeChangeOwesDeploymentEvenWhereNothingWasWritten() {
        // The list and patch already said what the new scheme wants, so
        // the write queued no deployment: the scheme change itself owes
        // one, or its selection fails on a schema never compiled.
        #expect(LinuxRimeFollow.redeployOwed(
            previousScheme: .full, wantedScheme: .xiaohe,
            writeRedeployed: false, landed: true))
        #expect(LinuxRimeFollow.redeployOwed(
            previousScheme: .quick, wantedScheme: .full,
            writeRedeployed: false, landed: true))
        // The write's own deployment covers it; the first follow after a
        // start owes none (the start's deployment compiles the folder);
        // an unchanged scheme owes none; a write that didn't land is
        // tried again before any deployment is owed.
        #expect(!LinuxRimeFollow.redeployOwed(
            previousScheme: .full, wantedScheme: .xiaohe,
            writeRedeployed: true, landed: true))
        #expect(!LinuxRimeFollow.redeployOwed(
            previousScheme: nil, wantedScheme: .xiaohe,
            writeRedeployed: false, landed: true))
        #expect(!LinuxRimeFollow.redeployOwed(
            previousScheme: .xiaohe, wantedScheme: .xiaohe,
            writeRedeployed: false, landed: true))
        #expect(!LinuxRimeFollow.redeployOwed(
            previousScheme: .full, wantedScheme: .xiaohe,
            writeRedeployed: false, landed: false))
    }

    @Test func aFailedSelectionIsOwedAgainBounded() {
        // Failed, deploying or ready: owed, so the engine invalidates
        // itself and the core asks again — the ask that raced the
        // follow's deployment must not latch for the field's life
        // (round 20: Quick at runtime never engaged).
        var retry = SchemaSelectionRetry()
        var owedNow = retry.record(schema: "quick5", generation: 1, selected: false)
        #expect(owedNow)
        #expect(retry.owed(generation: 1))
        // Bounded: after the retries, a scheme whose data truly isn't
        // there stands until a redeploy (a new generation) owes it again.
        for _ in 0..<SchemaSelectionRetry.retryLimit {
            _ = retry.record(schema: "quick5", generation: 1, selected: false)
        }
        #expect(!retry.owed(generation: 1))
        #expect(retry.owed(generation: 2))
        // Taken: nothing owed, and the failures are forgotten.
        owedNow = retry.record(schema: "quick5", generation: 2, selected: true)
        #expect(!owedNow)
        #expect(!retry.owed(generation: 2))
        #expect(retry.failures == 0)
    }

    // MARK: Item 9 — Space during deployment keeps the held letters

    @Test func heldSpacePicksTheCandidateWhenDeploymentLands() {
        let box = LockedBox(chineseConfig())
        let starting = LockedBox(true)
        let engine = StandInEngine()
        let (bridge, client) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        type(bridge, "nihao")
        // The Space is held with the letters, not dropped with them
        // (round 18: `nihc` and Space on a scheme switch left a space).
        #expect(press(bridge, 0x20, typed: " "))
        #expect(client.commits.isEmpty)
        starting.withLock { $0 = false }
        // The next key finds deployment landed: the held sequence
        // replays with its meaning — 你好 picked — ahead of it.
        #expect(press(bridge, 0x77, typed: "w"))
        #expect(client.commits == ["你好"])
        #expect(engine.input == "w")
    }

    @Test func heldDigitAndReturnReplayWithTheirMeaning() {
        let box = LockedBox(chineseConfig())
        let starting = LockedBox(true)
        let engine = StandInEngine()
        let (bridge, client) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        type(bridge, "nihao")
        #expect(press(bridge, 0x32, typed: "2"))
        starting.withLock { $0 = false }
        press(bridge, 0x77, typed: "w")
        #expect(client.commits == ["拟好"])

        // Return behind held letters: the letters as typed.
        let box2 = LockedBox(chineseConfig())
        let starting2 = LockedBox(true)
        let engine2 = StandInEngine()
        let (bridge2, client2) = makeBridge(config: box2) { services in
            services.levelOne = {
                starting2.withLock { $0 } ? .starting : .engine(engine2)
            }
        }
        bridge2.focusIn()
        type(bridge2, "nihao")
        #expect(press(bridge2, 0xFF0D, typed: "\r"))
        starting2.withLock { $0 = false }
        press(bridge2, 0x77, typed: "w")
        #expect(client2.commits == ["nihao"])
    }

    @Test func spaceAloneWhileDeployingIsTheFields() {
        let box = LockedBox(chineseConfig())
        let (bridge, client) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.focusIn()
        // No letters held: the space is not held either.
        #expect(!press(bridge, 0x20, typed: " "))
        #expect(client.commits.isEmpty)
    }

    @Test func heldSpaceEscapesAsTypedWhenDeploymentStalls() {
        let box = LockedBox(chineseConfig())
        let (bridge, client) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.loadingHoldTimeout = 10
        var now: TimeInterval = 100
        bridge.loadingNow = { now }
        bridge.focusIn()
        type(bridge, "nihao")
        #expect(press(bridge, 0x20, typed: " "))
        now = 111
        // Past the timeout the whole held sequence goes in as typed,
        // its space included — never eaten.
        #expect(press(bridge, 0x77, typed: "w"))
        #expect(client.commits == ["nihao w"])
    }

    // MARK: Item 10 — English says so, and the way back works

    @Test func anEnglishFieldSaysSoAndShiftBringsChineseBack() {
        var config = chineseConfig()
        config.defaultInput = .english
        let box = LockedBox(config)
        let (bridge, client) = makeBridge(config: box)
        bridge.focusIn()
        // The field's language and the way back, on the auxiliary line
        // at the focus: nothing else shows either.
        let line = client.auxiliary?.text ?? ""
        #expect(line.contains("Shift"))
        #expect(line.contains("English") || line.contains("英文"))
        // The existing switch key, truly switching: Chinese types.
        shiftTap(bridge)
        #expect(bridge.session.composer.inputLanguage == .chinese)
        type(bridge, "nihao")
        press(bridge, 0x20, typed: " ")
        #expect(client.commits == ["你好"])
        // And back to English, said again with the way back.
        shiftTap(bridge)
        #expect(bridge.session.composer.inputLanguage == .english)
        #expect((client.auxiliary?.text ?? "").contains("Shift"))
        shiftTap(bridge)
        #expect(bridge.session.composer.inputLanguage == .chinese)
    }

    @Test func aShiftTapDuringDeploymentIsNotLost() {
        let box = LockedBox(chineseConfig())
        let starting = LockedBox(true)
        let engine = StandInEngine()
        let (bridge, client) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        // Tapped while the dictionaries deploy: the session has no
        // engine to switch, so the tap is owed, not lost.
        shiftTap(bridge)
        starting.withLock { $0 = false }
        // The next key replays the tap first: the field is English now,
        // said with the way back, and the letter is the app's.
        #expect(!press(bridge, 0x6E, typed: "n"))
        #expect(bridge.session.composer.inputLanguage == .english)
        #expect((client.auxiliary?.text ?? "").contains("Shift"))
        // And the way back works from there.
        shiftTap(bridge)
        #expect(bridge.session.composer.inputLanguage == .chinese)
        type(bridge, "nihao")
        press(bridge, 0x20, typed: " ")
        #expect(client.commits == ["你好"])
    }

    @Test func theLanguageHintNamesTheSwitchKeyInForce() {
        #expect(SessionBridge.languageHint(input: .language(.english), switchKey: .shift).contains("Shift"))
        #expect(SessionBridge.languageHint(input: .language(.english), switchKey: .capsLock).contains("Caps Lock"))
    }
}
