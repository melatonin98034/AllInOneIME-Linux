import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 18's "hard to use" items 11–13, fixed Linux-side: `@agent` and
/// `@edit` findable in the Magic Key list, a personal-dictionary entry
/// that wins its code and is deployed when added, and English words in
/// a command's draft keeping their spaces so an English reminder
/// parses with its time.
@Suite struct Round20UsabilityTests {
    // MARK: Item 11 — @agent / @edit in the list

    @Test func agentIsOfferedWhetherItsProgramIsInstalledOrNot() {
        // The list's gate (`SessionServices.programInstalled`): a named
        // program is offered, missing or not; running it says so.
        #expect(LinuxCommandList.programOffered("claude"))
        #expect(LinuxCommandList.programOffered("gemini"))
        #expect(LinuxCommandList.programOffered("kiro-cli"))
        #expect(LinuxCommandList.programOffered("echo"))
        // No sender behind @imessage on Linux: still unoffered.
        #expect(!LinuxCommandList.programOffered("/System/Applications/Messages.app"))
        #expect(!LinuxCommandList.programOffered(""))
        let services = SessionServices.linux(engine: StandInEngine())
        #expect(services.programInstalled("claude"))
        #expect(!services.programInstalled("/System/Applications/Messages.app"))
    }

    @Test func editIsInTheCommandCatalog() {
        let adapted = LinuxConfigAdapt.adapt(.fresh, configFileExists: true)
        let catalog = Command.catalog(adapted.customCommands)
        let edit = catalog.first { $0.name == "edit" }
        #expect(edit != nil)
        #expect(edit?.kind == .generate)
        #expect(catalog.contains { $0.name == "agent" })
        // Adapting an adapted config (the cache re-reads) adds no second one.
        let again = LinuxConfigAdapt.adapt(adapted, configFileExists: true)
        #expect(again.customCommands.filter { $0.name == "edit" }.count == 1)
    }

    @Test func aUsersOwnEditCommandStandsInstead() {
        var config = Config.fresh
        config.customCommands = [CustomCommand(
            name: "edit", type: .snippet, text: "mine")]
        let adapted = LinuxConfigAdapt.adapt(config, configFileExists: true)
        #expect(adapted.customCommands.filter { $0.name == "edit" }.count == 1)
        #expect(adapted.customCommands.first { $0.name == "edit" }?.text == "mine")
    }

    // MARK: Item 12 — personal dictionary

    @Test func aPersonalEntryDefaultsToAWinningWeight() {
        // At the old default of 100 the entry only tied rime-ice's own
        // sentence for its syllables; the default now wins its code.
        #expect(LinuxUserDictionary.Entry(text: "紫葡萄鲸", code: "zi pu tao jing").weight
            == "10000")
    }

    @Test func theManifestStampMovesWhenAnEntryIsAdded() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-manifest-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("allinoneime_personal")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(LinuxRimeFollow.manifestStamp(userDir: root) == "absent")
        try "{}".write(to: folder.appendingPathComponent("manifest.json"),
                       atomically: true, encoding: .utf8)
        let present = LinuxRimeFollow.manifestStamp(userDir: root)
        #expect(present != "absent")
        try "{\"dictionaries\":[]}".write(
            to: folder.appendingPathComponent("manifest.json"),
            atomically: true, encoding: .utf8)
        #expect(LinuxRimeFollow.manifestStamp(userDir: root) != present)
    }

    // MARK: Item 13 — English spaces in a draft, English reminder

    private func makeBridge() -> (bridge: SessionBridge, client: RecordingIBusClient) {
        let client = RecordingIBusClient()
        let engine = StandInEngine()
        engine.dictionary = [
            "nihao": ["你好"], "jintian": ["今天"],
            "in": ["in"], "minute": ["minute"],
            "drink": ["drink"], "water": ["water"],
            "cafe": ["café"], "merci": ["merci"],
            "wellknown": ["well-known"], "done": ["done"],
        ]
        var services = SessionServices.linux(engine: engine)
        services.loadSettings = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            return config
        }
        services.unwrittenRemovals = { [] }
        services.removeCandidate = { _ in }
        services.learnEnglishWord = { _ in }
        return (SessionBridge(client: client, services: services), client)
    }

    private func type(_ bridge: SessionBridge, _ text: String) {
        for character in text {
            let keyval = UInt32(character.unicodeScalars.first?.value ?? 0)
            _ = bridge.key(keyval: keyval, keycode: 0, state: 0,
                           characters: String(character))
        }
    }

    @Test func englishWordsInAReminderDraftKeepTheirSpaces() {
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        // Chinese field, English reminder: each space picks the English
        // candidate and must still separate the words (it came out
        // "in1 minutedrinkwater" in round 18).
        type(bridge, "@reminder in 1 minute drink water")
        bridge.flushAfterKey()
        #expect(client.preedit?.text.contains("in 1 minute drink water") == true)
    }

    @Test func aChineseCandidateTakesNoSeparatingSpace() {
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        type(bridge, "@reminder nihao jintian ")
        bridge.flushAfterKey()
        #expect(client.preedit?.text.contains("你好今天") == true)
        #expect(client.preedit?.text.contains("你好 今天") != true)
    }

    @Test func anAccentedOrHyphenatedWordKeepsItsSeparatingSpace() {
        // The separator the space pick owes back is for a word in a
        // space-separated script, not only plain ASCII letters: a
        // French candidate (café) and a hyphenated one (well-known)
        // glued to the next word in a draft.
        let (bridge, client) = makeBridge()
        bridge.focusIn()
        type(bridge, "@reminder cafe merci")
        bridge.flushAfterKey()
        #expect(client.preedit?.text.contains("café merci") == true)
        let (bridge2, client2) = makeBridge()
        bridge2.focusIn()
        type(bridge2, "@reminder wellknown done")
        bridge2.flushAfterKey()
        #expect(client2.preedit?.text.contains("well-known done") == true)
    }

    @Test func theFreshConfigWrittenOnFirstSaveHasNoSuppliedEdit() {
        // `freshConfig` is what the config tool dumps for Settings and
        // writes whole on a first save: the supplied `@edit` is the
        // engine's, never the user's, so it must not stand in it —
        // while the engine's adapted config still offers it.
        #expect(!LinuxConfigAdapt.freshConfig().customCommands
            .contains { $0.name == "edit" })
        #expect(LinuxConfigAdapt.adapt(.fresh, configFileExists: true)
            .customCommands.contains { $0.name == "edit" })
    }

    @Test func aSuppliedEditWrittenDownIsNotTheUsersOwn() {
        // A config a first save already wrote the supplied `@edit`
        // into: Settings' reading drops exactly that copy, a user's
        // own `edit` stands, and the engine still offers one.
        let adapted = LinuxConfigAdapt.adapt(.fresh, configFileExists: true)
        let cleaned = LinuxConfigAdapt.withoutSuppliedEdit(adapted)
        #expect(!cleaned.customCommands.contains { $0.name == "edit" })
        var own = Config.fresh
        own.customCommands = [CustomCommand(
            name: "edit", type: .prompt, summary: "mine", prompt: "mine")]
        #expect(LinuxConfigAdapt.withoutSuppliedEdit(own)
            .customCommands.count == 1)
        // The supplied row speaks the interface language, as the
        // built-in rows do.
        let supplied = adapted.customCommands.first { $0.name == "edit" }
        #expect(supplied?.summary
            == tr("改写你输入的文字", "Rewrite the text you type"))
    }

    @Test func theLanguageHintNamesTheInputTheFieldIsIn() {
        // A French or Korean field was told it was in English.
        for language in [Language.french, .korean, .hindi] {
            let hint = SessionBridge.languageHint(
                input: .language(language), switchKey: .shift)
            #expect(hint.contains(language.name(in: UIText.language)))
            #expect(!hint.contains(Language.english.name(in: UIText.language)))
        }
        let english = SessionBridge.languageHint(
            input: .language(.english), switchKey: .shift)
        #expect(english.contains(Language.english.name(in: UIText.language)))
        let code = SessionBridge.languageHint(input: .code, switchKey: .capsLock)
        #expect(code.contains(tr("代码", "Code")))
        #expect(code.contains("Caps Lock"))
    }

    @Test func theEnglishReminderParsesWithItsTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let draft = ReminderParser().parse("in 1 minute drink water", now: now)
        #expect(draft.due != nil)
        #expect(draft.hasTime)
        #expect(draft.title.contains("drink water"))
        // The round-18 garbling, for contrast: no time is read from it.
        let garbled = ReminderParser().parse("in1 minutedrinkwater", now: now)
        #expect(garbled.due == nil)
    }
}
