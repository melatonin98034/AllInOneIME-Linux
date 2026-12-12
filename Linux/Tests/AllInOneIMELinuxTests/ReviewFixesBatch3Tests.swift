import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Review batch 3 (Rime/Open/reminders/stats): the regressions its fixes are held by.
/// Serialized where a bridge's real timers are waited on, as round 8's are.
@Suite(.serialized) struct ReviewFixesBatch3Tests {
    private func tempFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-batch3-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Rime session lifetime (blocking 7)

    @Test func aSessionIsDestroyedOnlyWhileItsGenerationStands() {
        #expect(RimeServiceLinux.shouldDestroy(sessionGeneration: 3, currentGeneration: 3))
        // After a redeploy/sync the id is gone and may be another field's: never destroyed.
        #expect(!RimeServiceLinux.shouldDestroy(sessionGeneration: 3, currentGeneration: 4))
        #expect(!RimeServiceLinux.shouldDestroy(sessionGeneration: 4, currentGeneration: 3))
    }

    @Test func candidateIndicesArePageLocal() {
        #expect(RimeEngine.isValidPageIndex(0, pageCount: 5))
        #expect(RimeEngine.isValidPageIndex(4, pageCount: 5))
        #expect(!RimeEngine.isValidPageIndex(5, pageCount: 5))  // the next page's first is not this page's
        #expect(!RimeEngine.isValidPageIndex(-1, pageCount: 5))
        #expect(!RimeEngine.isValidPageIndex(0, pageCount: 0))
    }

    // MARK: @open duplicates and precedence (blocking 17, S8)

    @Test func duplicateAppPathsAndIDsNeverTrapAndUserShadowsSystem() throws {
        let root = try tempFolder("open-dup")
        let user = root.appendingPathComponent("user/applications")
        let system = root.appendingPathComponent("system/applications")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try write("""
            [Desktop Entry]
            Type=Application
            Name=User Editor
            Exec=user-editor
            """, to: user.appendingPathComponent("editor.desktop"))
        try write("""
            [Desktop Entry]
            Type=Application
            Name=System Editor
            Exec=system-editor
            """, to: system.appendingPathComponent("editor.desktop"))
        // The same folder listed twice (a repeated XDG entry) and the user's copy shadowing
        // the system's by id: one row, the user's, and no Dictionary trap.
        let search = LinuxOpenSearch(appDirs: [user, user, system], fileRoots: [home])
        search.refreshAppsIfChanged()
        search.refreshFilesIfStale()
        let rows = search.results(for: "editor", history: OpenHistory())
        #expect(rows.map(\.name) == ["User Editor"])
        #expect(search.fullResults(for: "editor", history: OpenHistory()).map(\.name) == ["User Editor"])
    }

    @Test func aHiddenUserCopyShadowsTheSystemApp() throws {
        let root = try tempFolder("open-hidden")
        let user = root.appendingPathComponent("user")
        let system = root.appendingPathComponent("system")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try write("""
            [Desktop Entry]
            Type=Application
            Name=Editor
            Hidden=true
            Exec=editor
            """, to: user.appendingPathComponent("editor.desktop"))
        try write("""
            [Desktop Entry]
            Type=Application
            Name=Editor
            Exec=editor
            """, to: system.appendingPathComponent("editor.desktop"))
        let search = LinuxOpenSearch(appDirs: [user, system], fileRoots: [home])
        search.refreshAppsIfChanged()
        #expect(search.results(for: "editor", history: OpenHistory()).isEmpty)
    }

    @Test func desktopEntriesFollowShowInTryExecExecAndNames() throws {
        let bin = try tempFolder("open-bin")
        let tool = bin.appendingPathComponent("realtool")
        try write("#!/bin/sh\n", to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let environment = ["XDG_CURRENT_DESKTOP": "GNOME", "PATH": bin.path]
        func parse(_ text: String) -> LinuxOpenSearch.App? {
            LinuxOpenSearch.parseDesktop(text, path: "/tmp/x.desktop", environment: environment)
        }
        let base = "[Desktop Entry]\nType=Application\nName=Thing\nExec=thing\n"
        #expect(parse(base) != nil)
        #expect(parse(base + "OnlyShowIn=KDE;\n") == nil)
        #expect(parse(base + "OnlyShowIn=GNOME;KDE;\n") != nil)
        #expect(parse(base + "NotShowIn=GNOME;\n") == nil)
        #expect(parse(base + "TryExec=realtool\n") != nil)
        #expect(parse(base + "TryExec=nosuchtool-xyz\n") == nil)
        #expect(parse("[Desktop Entry]\nType=Application\nName=Thing\n") == nil)  // nothing to run
        #expect(parse("[Desktop Entry]\nType=Application\nName=Thing\nDBusActivatable=true\n") != nil)

        let named = parse("""
            [Desktop Entry]
            Type=Application
            Name=Settings
            Name[zh_TW]=設定
            Name[zh_CN]=设置
            GenericName=System Settings
            Keywords=preferences;config;
            Exec=settings
            """)
        // Deterministic Chinese name (zh_CN before zh_TW), generic name and keywords searchable.
        #expect(named?.chineseName == "设置")
        #expect(named?.names.contains("System Settings") == true)
        #expect(named?.names.contains("preferences") == true)
        #expect(named?.names.contains("config") == true)
    }

    @Test func appDirsFollowXDGPrecedence() {
        let home = URL(fileURLWithPath: "/home/tester")
        let dirs = LinuxOpenSearch.appDirs(
            environment: ["XDG_DATA_HOME": "/home/tester/.local/share",
                          "XDG_DATA_DIRS": "/opt/share:/usr/share:/usr/share"],
            home: home).map(\.path)
        #expect(dirs.first == "/home/tester/.local/share/applications")
        #expect(dirs.contains("/opt/share/applications"))
        #expect(dirs.filter { $0 == "/usr/share/applications" }.count == 1)
        #expect(dirs.contains("/var/lib/snapd/desktop/applications"))
        #expect(dirs.contains("/var/lib/flatpak/exports/share/applications"))
        // The user's folder outranks every system one.
        #expect((dirs.firstIndex(of: "/home/tester/.local/share/applications") ?? .max)
                < (dirs.firstIndex(of: "/usr/share/applications") ?? .min))
    }

    @Test func theWalkIsBreadthFirstAndNeverFollowsSymlinkedFolders() throws {
        let root = try tempFolder("walk")
        let home = root.appendingPathComponent("home")
        try write("x", to: home.appendingPathComponent("a/deep/deeper/report.txt"))
        try write("x", to: home.appendingPathComponent("b/report.txt"))
        try write("x", to: home.appendingPathComponent(".hidden/secret.txt"))
        try write("x", to: home.appendingPathComponent("node_modules/pkg/index.js"))
        // A symlinked folder pointing back at its parent: a cycle if descended.
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("loop"), withDestinationURL: home)
        let (found, kinds) = LinuxOpenSearch.walk(roots: [home])
        let paths = found.map(\.path)
        #expect(paths.contains(home.appendingPathComponent("b/report.txt").path))
        #expect(paths.contains(home.appendingPathComponent("a/deep/deeper/report.txt").path))
        #expect(!paths.contains { $0.contains(".hidden") })
        #expect(!paths.contains { $0.contains("node_modules") })
        #expect(!paths.contains { $0.contains("/loop/") })
        #expect(kinds[home.appendingPathComponent("b").path]?.isFolder == true)
        // Breadth-first: the shallow report is found before the deep one.
        let shallow = try #require(paths.firstIndex(of: home.appendingPathComponent("b/report.txt").path))
        let deep = try #require(paths.firstIndex(
            of: home.appendingPathComponent("a/deep/deeper/report.txt").path))
        #expect(shallow < deep)
    }

    @Test func contentPredicateKeywordsAreParsedFromThePredicate() throws {
        let predicate = try #require(FileSearchRanking.contentPredicate(["zebra", "what?"]))
        #expect(LinuxOpenSearch.predicateKeywords(predicate) == ["zebra", "what?"])
        #expect(LinuxOpenSearch.predicateKeywords("").isEmpty)
    }

    // MARK: Type-out without surrounding text (blocking 16) and the ghost (S1)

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

    private func press(_ bridge: SessionBridge, _ keyval: UInt32, _ typed: String) {
        _ = bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
    }

    private func pump(_ bridge: SessionBridge, until done: () -> Bool, timeout: TimeInterval = 8) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !done() {
            bridge.pump()
            Thread.sleep(forTimeInterval: 0.02)
        }
        bridge.pump()
    }

    @Test func typeOutWithoutSurroundingTextNeverDeletes() {
        // An XIM-like field: surrounding text is never told, so a slip's delete would be
        // ignored and corrupt the text. With mistakes on, the run must still land exactly,
        // with no delete ever asked for.
        let client = RecordingIBusClient()
        let reply = "the quick brown fox jumps over the lazy dog again and again"
        let config: Config = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            config.provider = .apple
            config.typeOut = true
            config.typeOutRate = 40
            config.typeOutMistakes = true
            return config
        }()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.converter = Converter(loadConfig: { config }, loadJargon: { _ in [] },
                                       appleModel: FixedModel(reply: reply))
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        bridge.focusIn()
        for character in "@improve" { press(bridge, character.unicodeScalars.first?.value ?? 0, String(character)) }
        press(bridge, 0xFF0D, "\r")
        for character in "nihao" { press(bridge, character.unicodeScalars.first?.value ?? 0, String(character)) }
        press(bridge, 0x20, " ")
        press(bridge, 0xFF0D, "\r")
        pump(bridge, until: { client.candidates?.rows.contains { $0.text.contains("quick brown") } == true },
             timeout: 5)
        press(bridge, 0xFF0D, "\r")
        bridge.flushAfterKey()
        pump(bridge, until: { client.fieldText == reply }, timeout: 15)
        #expect(client.fieldText == reply)
        #expect(client.deletes.isEmpty)
    }

    @Test func thePreeditCursorCountsUnicodeScalars() {
        // "e" + combining acute is one Character, two scalars; the cursor after it is 2.
        #expect(SessionBridge.preeditCursor(prompt: "@", text: "e\u{301}x", caret: 1) == 3)
        #expect(SessionBridge.preeditCursor(prompt: "", text: "ab", caret: 99) == 2)
        #expect(SessionBridge.preeditCursor(prompt: "👨‍👩‍👧", text: "", caret: 0)
                == "👨‍👩‍👧".unicodeScalars.count)
    }


    // MARK: Config cache (blocking 19)

    @Test func aCorruptConfigKeepsTheLastGoodSettings() throws {
        let folder = try tempFolder("config-cache")
        let url = folder.appendingPathComponent("config.json")
        var config = Config.fresh
        config.typeOutRate = 33
        try config.write(to: url)
        let cache = LinuxConfigCache(url: url)
        // The recheck interval is measured on the monotonic clock; the test moves it by hand.
        let start = ProcessInfo.processInfo.systemUptime
        #expect(cache.load(uptime: start).typeOutRate == 33)
        // Corrupted in place (same size class, newer stamp): the last good settings stand,
        // not the defaults.
        try write("{ not json, and longer than before, padding padding padding", to: url)
        #expect(cache.load(uptime: start + 1).typeOutRate == 33)
        // Repaired: picked up again.
        config.typeOutRate = 21
        try config.write(to: url)
        #expect(cache.load(uptime: start + 2).typeOutRate == 21)
    }

    // MARK: Reminders (S3)

    private func timedDraft(due: Date) -> ReminderDraft {
        var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        components.second = 0
        return ReminderDraft(title: "喝水", due: components, hasTime: true, date: due,
                             writtenAsRepeating: false)
    }

    @Test func aReminderThatCannotBeSavedIsNotAnnouncedOrArmed() throws {
        let folder = try tempFolder("reminder-save-fail")
        // The store's parent is a file: nothing can be written under it.
        let blocker = folder.appendingPathComponent("blocker")
        try write("x", to: blocker)
        let store = LinuxReminderStore(file: blocker.appendingPathComponent("reminders.json"))
        #expect(store.addStored(timedDraft(due: Date().addingTimeInterval(3600))) == nil)
        let notified = LockedBox<[String]>([])
        let armed = LockedBox(0)
        LinuxReminders.add(timedDraft(due: Date().addingTimeInterval(3600)), to: store,
                           notify: { content in notified.withLock { $0.append(content.body) } },
                           arm: { _ in armed.withLock { $0 += 1 } })
        #expect(armed.withLock { $0 } == 0)
        #expect(notified.withLock { $0 } == [tr("提醒没能保存", "The reminder couldn't be saved")])
    }

    @Test func theStoreSeesAnotherProcessSameSizeRewriteAndClaimsOnce() throws {
        let folder = try tempFolder("reminder-claim")
        let file = folder.appendingPathComponent("reminders.json")
        let one = LinuxReminderStore(file: file)
        let stored = try #require(one.addStored(timedDraft(due: Date().addingTimeInterval(-60))))
        // A second store over the same file (the fire command's process) claims it; the first
        // store's stale memory must not claim it again.
        let two = LinuxReminderStore(file: file)
        #expect(two.markFired(id: stored.id, at: Date()))
        #expect(!one.markFired(id: stored.id, at: Date()))
        #expect(one.reminder(id: stored.id)?.fired != nil)
    }

    @Test func reminderPathsRespectXDGAndTheExecutable() {
        let home = URL(fileURLWithPath: "/home/tester")
        #expect(LinuxReminderScheduler.defaultSystemdDir(
            environment: ["XDG_CONFIG_HOME": "/home/tester/xdg-config"], home: home).path
            == "/home/tester/xdg-config/systemd/user")
        #expect(LinuxReminderScheduler.defaultSystemdDir(environment: [:], home: home).path
            == "/home/tester/.config/systemd/user")
        #expect(LinuxReminderScheduler.defaultToolPath(executable: "/opt/aioime/libexec/allinoneime-ibus")
            == "/opt/aioime/libexec/allinoneime-config")
    }

    @Test func firedReminderUnitsAreCleanedUpAndTheDaemonIsASingleton() throws {
        let folder = try tempFolder("reminder-cleanup")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let stored = try #require(store.addStored(timedDraft(due: Date().addingTimeInterval(-60))))
        let systemdDir = folder.appendingPathComponent("systemd", isDirectory: true)
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: systemdDir,
                                               systemdAvailable: { false }, toolPath: "/bin/true",
                                               notify: { _ in })
        scheduler.arm(stored)  // no user manager: writes nothing
        // Units as a systemd session would have left them, plus another program's unit.
        try write("x", to: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).timer"))
        try write("x", to: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).service"))
        try write("x", to: systemdDir.appendingPathComponent("other.timer"))
        #expect(scheduler.fire(id: stored.id))
        // The cleanup runs on the scheduler's queue; wait for it.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline,
              FileManager.default.fileExists(
                atPath: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).timer").path) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(!FileManager.default.fileExists(
            atPath: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).service").path))
        #expect(FileManager.default.fileExists(atPath: systemdDir.appendingPathComponent("other.timer").path))

        let first = scheduler.acquireDaemonLock()
        #expect(first != nil)
        #expect(scheduler.acquireDaemonLock() == nil)
        _ = first
    }

    // MARK: Agent monitor (S11)

    @Test func agentSessionsResolveExactlyAndPollsBackOff() throws {
        let sessions = [
            AgentSession(id: "aaaa1111", pid: 10, sessionId: "aaaa1111-2222", name: nil),
            AgentSession(id: "aaaa1112", pid: 11, sessionId: "aaaa1112-3333", name: nil),
        ]
        #expect(LinuxAgentMonitor.resolve(id: "aaaa1111", in: sessions)?.pid == 10)
        #expect(LinuxAgentMonitor.resolve(id: "aaaa1112-3333", in: sessions)?.pid == 11)
        #expect(LinuxAgentMonitor.resolve(id: "aaaa111", in: sessions) == nil)  // a shared prefix names neither
        #expect(LinuxAgentMonitor.pollInterval(allWaiting: false, waitingLooks: 0,
                                               consecutiveFailures: 0) == LinuxAgentMonitor.interval)
        #expect(LinuxAgentMonitor.pollInterval(allWaiting: false, waitingLooks: 0,
                                               consecutiveFailures: 1) == LinuxAgentMonitor.interval * 2)
        #expect(LinuxAgentMonitor.pollInterval(allWaiting: true, waitingLooks: 9,
                                               consecutiveFailures: 0) == 300)
        #expect(LinuxAgentMonitor.pollInterval(allWaiting: false, waitingLooks: 0,
                                               consecutiveFailures: 99) == 300)
        // Notification text is escaped, never markup.
        #expect(LinuxDesktopNotification.escaped("<b>a & b</b>") == "&lt;b&gt;a &amp; b&lt;/b&gt;")
        // Each agent has its own session; none stands in for another.
        #expect(ClaudeSessionLinux.manager(.claude) != nil)
        #expect(ClaudeSessionLinux.manager(.codex) != nil)
        #expect(ClaudeSessionLinux.manager(.claude) !== ClaudeSessionLinux.manager(.codex))
    }

    @Test func aReusedPidIsNotAClaudeProcess() throws {
        let root = try tempFolder("proc")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("42"),
                                                withIntermediateDirectories: true)
        try Data("/usr/bin/claude\0--session-id\0x\0".utf8)
            .write(to: root.appendingPathComponent("42/cmdline"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("43"),
                                                withIntermediateDirectories: true)
        try Data("/usr/bin/sleep\01000\0".utf8).write(to: root.appendingPathComponent("43/cmdline"))
        #expect(LinuxAgentMonitor.isClaudeProcess(pid: 42, procRoot: root.path))
        #expect(!LinuxAgentMonitor.isClaudeProcess(pid: 43, procRoot: root.path))
        #expect(!LinuxAgentMonitor.isClaudeProcess(pid: 44, procRoot: root.path))
    }

    // MARK: Week stats / update / issue (S13)

    @Test func aRefusedSaltWriteKeepsTheOldSaltAndForgetAllCompletes() throws {
        let folder = try tempFolder("week-keep")
        let file = folder.appendingPathComponent("usage.json")
        let oldSalt = Data(repeating: 5, count: 32)
        let state = LockedBox<(value: String?, deleted: Bool)>((oldSalt.base64EncodedString(), false))
        let backend = LinuxWeekSalt.Backend(
            read: { state.withLock { $0.value }.map(LinuxWeekSalt.RawRead.value) ?? .missing },
            write: { _ in false },  // the keyring refuses the new salt
            delete: { state.withLock { $0.deleted = true; $0.value = nil }; return true })
        let store = LinuxWeekStatsStore(fileURL: file, backend: backend)
        // A new salt (as after Forget All in memory) that the keyring refuses: the old item stands.
        store.stats.clearHistory()
        store.stats.recordTypedCharacters(3)
        store.flushAndWait()
        #expect(state.withLock { $0.value } == oldSalt.base64EncodedString())
        #expect(state.withLock { $0.deleted } == false)
        #expect(FileManager.default.fileExists(atPath: file.path))
        // Forget All is complete when it returns: no file left for a later process to read.
        store.forgetAll()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func theManifestURLIsBuiltSafelyAndIssueURLsCarryNoSecrets() {
        #expect(LinuxUpdateCheck.manifestURL?.absoluteString == "https://allinoneime.com/update-v2.json")
        var config = Config.fresh
        config.provider = .openai
        config.openai = ProviderSettings(model: "my-private-model-xyz",
                                         baseURL: "https://secret.example.internal/v1")
        let url = LinuxIssueReport.url(title: "something broke", config: config).absoluteString
        #expect(!url.contains("secret.example"))
        #expect(!url.contains("my-private-model-xyz"))
    }

    // MARK: Pack data links (S2)

    @Test func packLinksNeverReplaceTheUsersOwnFilesOrLinks() throws {
        let root = try tempFolder("pack-link")
        let userDir = root.appendingPathComponent("rime", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        // The user's own symlink at a pack name, pointing at their own file.
        let mine = root.appendingPathComponent("mine.yaml")
        try write("mine", to: mine)
        let quick = userDir.appendingPathComponent("quick5.schema.yaml")
        try FileManager.default.createSymbolicLink(at: quick, withDestinationURL: mine)
        // And a real file of theirs at another pack name.
        let essay = userDir.appendingPathComponent("essay.txt")
        try write("my essay", to: essay)
        // A pack source holding both names, with other content than the user's.
        let pack = root.appendingPathComponent("pack", isDirectory: true)
        try write("pack quick", to: pack.appendingPathComponent("quick5.schema.yaml"))
        try write("pack essay", to: pack.appendingPathComponent("essay.txt"))
        let report = LinuxPackRimeData.linkReport(into: userDir, sources: [pack])
        #expect(report.failures.contains("quick5.schema.yaml"))
        #expect(report.failures.contains("essay.txt"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: quick.path) == mine.path)
        #expect(try String(contentsOf: essay, encoding: .utf8) == "my essay")
        #expect(!LinuxPackRimeData.isOurs(mine.path, sources: [pack]))
        #expect(LinuxPackRimeData.isOurs("/pack/quick5.schema.yaml",
                                         sources: [URL(fileURLWithPath: "/pack")]))
    }

    @Test func theDictionaryStampSeesContentNotJustNameAndCount() throws {
        let folder = try tempFolder("dict-stamp")
        try write("word one", to: folder.appendingPathComponent("dict_a.dict.yaml"))
        let first = LinuxRimeFollow.folderDigest(folder)
        try write("word two", to: folder.appendingPathComponent("dict_a.dict.yaml"))
        #expect(LinuxRimeFollow.folderDigest(folder) != first)
        #expect(LinuxRimeFollow.folderDigest(folder.appendingPathComponent("absent")) == "absent")
    }
}
