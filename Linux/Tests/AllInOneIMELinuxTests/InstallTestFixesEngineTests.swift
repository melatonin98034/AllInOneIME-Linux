import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The install-test round, engine side: what a fresh install showed —
/// a hosted provider with no sign-in here failing silently, a corrupt
/// config typing English with no word, the voice key doing nothing
/// without the voice package, the characters switch waiting for a new
/// field, Wubi/Zhuyin falling back to full pinyin silently, cold-start
/// pinyin landing as English, `@note` naming Apple Notes while saving
/// locally, and the clipboard history's Mac wording. (The keyring
/// prompt behind typing is the C layer's no-prompt write/read; it needs
/// a real keyring to exercise and is covered by the desktop acceptance,
/// as `SecretServiceStoreTests` stands down headless.)
@Suite struct InstallTestFixesEngineTests {
    private func tempFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-install-fixes-\(name)-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func chineseConfig() -> Config {
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.chineseCharacters = .simplified
        return config
    }

    /// A bridge over a config the test can change under it, as the
    /// settings window changes the file under a focused field.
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

    // MARK: 1. The fresh provider, and a failure that says why

    @Test func hostedAndAppleProvidersMapToOneThisPlatformCanUse() {
        for provider in [Provider.hosted, .apple] {
            var config = Config.fresh
            config.provider = provider
            #expect(LinuxConfigAdapt.adapt(config).provider == .anthropic)
        }
        var config = Config.fresh
        config.provider = .openai
        #expect(LinuxConfigAdapt.adapt(config).provider == .openai)
    }

    @Test func aFreshConfigThroughTheCacheNamesNoUnavailableProvider() throws {
        let folder = try tempFolder("fresh")
        let cache = LinuxConfigCache(url: folder.appendingPathComponent("config.json"))
        let config = cache.load()
        #expect(config.provider != .hosted && config.provider != .apple)
        #expect(cache.problemNotice == nil)
    }

    @Test func aFailedPanelShowsItsReasonWithOrWithoutKeyHints() {
        let model = PanelModel(
            rows: [PanelModel.Row(label: "0", text: "hello", comment: "", kind: .original)],
            status: .error("No API key for the Claude API: add one in the settings"),
            footer: "Space / Enter retry · 0 original · Esc back")
        let withHints = LinuxPanelLine.compose(model, keyHints: true)
        #expect(withHints?.contains("No API key") == true)
        #expect(withHints?.contains("retry") == true)
        // Hints off must not silence the failure.
        #expect(LinuxPanelLine.compose(model, keyHints: false)?.contains("No API key") == true)
    }

    @Test func aLockedKeyringIsNotReportedAsNoKey() {
        let english = PanelModel(
            status: .error("No API key for the Claude API: add one in the settings"))
        let line = LinuxPanelLine.compose(english, keyHints: false,
                                          lockedProviders: [.anthropic]) ?? ""
        #expect(line.contains("keyring is locked"))
        #expect(line.contains("unlock"))
        #expect(!line.contains("No API key"))

        let chinese = PanelModel(
            status: .error("兼容 OpenAI 的服务 还没有 API key：在设置里添上"))
        let chineseLine = LinuxPanelLine.compose(chinese, keyHints: false,
                                                 lockedProviders: [.openai]) ?? ""
        #expect(chineseLine.contains("钥匙串被锁定"))
        #expect(chineseLine.contains("解锁"))
        #expect(!chineseLine.contains("还没有 API key"))

        // Another provider's locked key doesn't rewrite this provider's
        // genuinely missing key.
        #expect(LinuxPanelLine.compose(english, keyHints: false,
                                       lockedProviders: [.gemini])?
            .contains("No API key") == true)
    }

    // MARK: 2. A corrupt config is said, with its path

    @Test func aCorruptConfigIsReportedAndRecoversWhenFixed() throws {
        let folder = try tempFolder("corrupt")
        let url = folder.appendingPathComponent("config.json")
        try Data("{ not json".utf8).write(to: url)
        let cache = LinuxConfigCache(url: url)
        let start = ProcessInfo.processInfo.systemUptime
        _ = cache.load(uptime: start)
        #expect(cache.problemNotice?.contains(url.path) == true)
        // Fixed: the next recheck reads it and the problem clears.
        try chineseConfig().write(to: url)
        _ = cache.load(uptime: start + 1)
        #expect(cache.problemNotice == nil)
    }

    @Test func aConfigProblemIsShownInTheFieldAtFocus() {
        let config = LockedBox(chineseConfig())
        let (bridge, client) = makeBridge(config: config)
        bridge.configProblemProvider = { "config broken: /tmp/config.json" }
        bridge.focusIn()
        #expect(client.auxiliary?.text.contains("/tmp/config.json") == true)
        #expect(client.auxiliary?.visible == true)
    }

    // MARK: 3. Voice on, no voice package

    @Test func theVoiceKeyReportsDictationUnavailableWithoutThePackage() {
        var config = chineseConfig()
        config.voiceInput = true
        let box = LockedBox(config)
        let (bridge, client) = makeBridge(config: box) { $0.voiceSupported = { false } }
        bridge.voiceNoticeDelay = 0.01
        bridge.voiceNoticeLifetime = 0.03
        bridge.focusIn()
        press(bridge, 0xFFE4, typed: "")  // right Ctrl down
        // A tap / shortcut modifier doesn't nag at once: the notice is
        // for a hold, as dictation itself would start.
        #expect(!(client.auxiliary?.text.contains("Dictation unavailable") ?? false))
        // Poll rather than sleep once: the timers run on a global queue
        // beside the suite's other tests.
        for _ in 0..<100 where client.auxiliary?.visible != true
            || !(client.auxiliary?.text.contains("Dictation unavailable") == true
                 || client.auxiliary?.text.contains("语音输入不可用") == true) {
            Thread.sleep(forTimeInterval: 0.01)
            bridge.pump()
        }
        let line = client.auxiliary?.text ?? ""
        #expect(line.contains("Dictation unavailable") || line.contains("语音输入不可用"))
        #expect(client.auxiliary?.visible == true)
        // And it doesn't stay forever.
        for _ in 0..<100 where client.auxiliary?.visible == true {
            Thread.sleep(forTimeInterval: 0.01)
            bridge.pump()
        }
        #expect(client.auxiliary?.visible == false)
    }

    @Test func aRightCtrlTapOrShortcutDoesNotShowTheVoiceNotice() {
        var config = chineseConfig()
        config.voiceInput = true
        let box = LockedBox(config)
        let (bridge, client) = makeBridge(config: box) { $0.voiceSupported = { false } }
        bridge.voiceNoticeDelay = 0.01
        bridge.focusIn()
        press(bridge, 0xFFE4, typed: "")
        bridge.key(keyval: 0xFFE4, keycode: 0,
                   state: IBusKeyMapping.controlMask | IBusKeyMapping.releaseMask,
                   characters: "")
        Thread.sleep(forTimeInterval: 0.03)
        bridge.pump()
        #expect(!(client.auxiliary?.text.contains("Dictation unavailable") ?? false))

        // Ctrl joined by another key is a shortcut, not a dictation hold.
        press(bridge, 0xFFE4, typed: "")
        bridge.key(keyval: 0x63, keycode: 0, state: IBusKeyMapping.controlMask,
                   characters: "c")
        Thread.sleep(forTimeInterval: 0.03)
        bridge.pump()
        #expect(!(client.auxiliary?.text.contains("Dictation unavailable") ?? false))
    }

    @Test func theVoiceKeySaysNothingWhereVoiceIsOff() {
        let box = LockedBox(chineseConfig())  // voiceInput off
        let (bridge, client) = makeBridge(config: box) { $0.voiceSupported = { false } }
        bridge.focusIn()
        press(bridge, 0xFFE4, typed: "")
        let line = client.auxiliary?.text ?? ""
        #expect(!line.contains("Dictation unavailable") && !line.contains("语音输入不可用"))
    }

    // MARK: 5. The characters switch reaches the current field

    @Test func aCharactersChangeAppliesOnTheNextKeyInTheSameField() {
        let box = LockedBox(chineseConfig())
        let (bridge, _) = makeBridge(config: box)
        bridge.focusIn()
        #expect(bridge.session.composer.chineseCharacters == .simplified)
        // The settings window changes the file; no new focus.
        box.withLock { $0.chineseCharacters = .taiwan }
        press(bridge, 0x6E, typed: "n")
        #expect(bridge.session.composer.chineseCharacters == .taiwan)
    }

    // MARK: 6. Wubi/Zhuyin without their data

    @Test func missingSchemeDataIsNamedAndPresentDataIsNot() throws {
        let folder = try tempFolder("scheme")
        let shared = folder.appendingPathComponent("shared", isDirectory: true)
        let user = folder.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        #expect(LinuxSchemeData.missingFiles(for: .wubi, sharedDir: shared, userDir: user)
            == PinyinScheme.wubiData)
        #expect(LinuxSchemeData.missingFiles(for: .full, sharedDir: shared, userDir: user).isEmpty)
        for name in PinyinScheme.wubiData {
            try Data().write(to: user.appendingPathComponent(name))
        }
        #expect(LinuxSchemeData.missingFiles(for: .wubi, sharedDir: shared, userDir: user).isEmpty)
    }

    @Test func aPickedSchemeWithoutDataSaysFullPinyinTypesMeanwhile() {
        var config = chineseConfig()
        config.pinyinScheme = PinyinScheme.wubi.setting
        let box = LockedBox(config)
        let (bridge, client) = makeBridge(config: box)
        bridge.schemeMissingFiles = { _ in PinyinScheme.wubiData }
        bridge.focusIn()
        let line = client.auxiliary?.text ?? ""
        #expect(line.contains("full pinyin") || line.contains("全拼"))
    }

    // MARK: 7. Cold-start deployment

    @Test func pinyinWhileDeployingIsHeldWithTheLoadingNotice() {
        let box = LockedBox(chineseConfig())
        let (bridge, client) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.focusIn()
        #expect(press(bridge, 0x6E, typed: "n"))
        #expect(client.commits.isEmpty)
        let line = client.auxiliary?.text ?? ""
        #expect(line.contains("Loading the dictionaries") || line.contains("词库准备中"))
    }

    @Test func englishWhileDeployingStillTypes() {
        var config = chineseConfig()
        config.defaultInput = .english
        let box = LockedBox(config)
        let (bridge, client) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.focusIn()
        // Not taken by the shell's loading hold: the letter is the app's,
        // as English typing during deployment always was.
        #expect(!press(bridge, 0x6E, typed: "n"))
    }

    @Test func anEnglishAppIsNotHeldByTheChineseDefaultWhileDeploying() {
        var config = chineseConfig()  // default Chinese everywhere else
        config.appProfiles["com.example.editor"] = AppProfile(inputLanguage: .english)
        let box = LockedBox(config)
        let (bridge, _) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.focusIn(app: "com.example.editor")
        #expect(!press(bridge, 0x6E, typed: "n"))
    }

    @Test func aFieldSwitchedToEnglishIsNotHeldWhenRedeploying() {
        let box = LockedBox(chineseConfig())
        let starting = LockedBox(false)
        let engine = StandInEngine()
        let (bridge, _) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        // Shift tap: this field is English now, whatever the default is.
        bridge.key(keyval: 0xFFE1, keycode: 0, state: 0, characters: "")
        bridge.key(keyval: 0xFFE1, keycode: 0,
                   state: IBusKeyMapping.shiftMask | IBusKeyMapping.releaseMask,
                   characters: "")
        #expect(bridge.session.composer.inputLanguage == .english)
        starting.withLock { $0 = true }
        #expect(!press(bridge, 0x6E, typed: "n"))
    }

    @Test func heldLettersEscapeWhenDeploymentStalls() {
        let box = LockedBox(chineseConfig())
        let (bridge, client) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.loadingHoldTimeout = 10
        var now: TimeInterval = 100
        bridge.loadingNow = { now }
        bridge.focusIn()
        #expect(press(bridge, 0x6E, typed: "n"))
        #expect(client.commits.isEmpty)
        now = 111
        // The next letter after the timeout puts the held letters in as
        // typed instead of eating them forever, and later letters pass
        // through while this deployment is still stalled.
        #expect(press(bridge, 0x69, typed: "i"))
        #expect(client.commits == ["ni"])
        #expect(!press(bridge, 0x68, typed: "h"))
        #expect(client.commits == ["ni"])
    }

    @Test func heldLettersEscapeOnTheTimerWithoutAnotherKey() {
        let box = LockedBox(chineseConfig())
        let (bridge, client) = makeBridge(config: box) { $0.levelOne = { .starting } }
        bridge.loadingHoldTimeout = 0.02
        bridge.focusIn()
        #expect(press(bridge, 0x6E, typed: "n"))
        for _ in 0..<100 where client.commits.isEmpty {
            Thread.sleep(forTimeInterval: 0.01)
            bridge.pump()
        }
        #expect(client.commits == ["n"])
        #expect(!press(bridge, 0x69, typed: "i"))
    }

    @Test func heldLettersComposeWhenDeploymentLands() {
        let box = LockedBox(chineseConfig())
        let starting = LockedBox(true)
        let engine = StandInEngine()
        let (bridge, client) = makeBridge(config: box) { services in
            services.levelOne = {
                starting.withLock { $0 } ? .starting : .engine(engine)
            }
        }
        bridge.focusIn()
        #expect(press(bridge, 0x6E, typed: "n"))
        starting.withLock { $0 = false }
        #expect(press(bridge, 0x69, typed: "i"))
        #expect(engine.input == "ni")
        #expect(client.commits.isEmpty)
    }

    // MARK: 8. `@note`'s default is the local folder, in name and in fact

    @Test func theNotesDefaultMapsToTheLocalFolder() {
        var config = Config.fresh
        config.notes = NoteSettings()  // .notes: Apple Notes on the Mac
        let adapted = LinuxConfigAdapt.adapt(config)
        #expect(adapted.notes.destination == .folder)
        #expect(adapted.notes.folderURL?.standardizedFileURL.path
            == LinuxPaths.notesDir.standardizedFileURL.path)
        // A chosen destination is left alone.
        config.notes = NoteSettings(destination: .notion)
        #expect(LinuxConfigAdapt.adapt(config).notes.destination == .notion)
    }

    @Test func aNoteToTheDefaultFolderIsSavedThere() async throws {
        let folder = try tempFolder("notes")
        let notes = folder.appendingPathComponent("notes", isDirectory: true)
        let settings = NoteSettings(destination: .folder, folder: notes.path)
        let destination = LinuxNoteDestinations.make(settings, defaultFolder: notes)
        _ = try await destination.save(NoteDraft(text: "first note"))
        let files = try FileManager.default.contentsOfDirectory(atPath: notes.path)
        #expect(files.contains { $0.hasSuffix(".md") })
    }

    // MARK: 10. The clipboard history's line, in Linux's words

    @Test func theClipboardLineNamesThisDeviceAndGeneral() {
        let english = LinuxPanelLine.linuxWording(
            "Kept on this Mac only; turn it off in Settings → Common → Clipboard history")
        #expect(!english.contains("this Mac") && !english.contains("Common"))
        #expect(english.contains("General") || english.contains("通用"))
        let chinese = LinuxPanelLine.linuxWording(
            "只存在这台 Mac 上；在设置 →「常用」→「剪贴板历史」里可以关掉")
        #expect(!chinese.contains("Mac") && !chinese.contains("常用"))
        // And through the panel line, where the footer carries it.
        let model = PanelModel(footer: "Kept on this Mac only; turn it off in Settings → Common → Clipboard history")
        #expect(LinuxPanelLine.compose(model, keyHints: true)?.contains("this Mac") == false)
    }
}
