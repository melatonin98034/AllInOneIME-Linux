import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif
import Testing

@testable import AllInOneIMELinux

/// The sixth batch's regressions (the two-reviewer recheck): a corrupt or
/// unreadable store file is never saved over, a deleted defaults file is not
/// resurrected from cache, the settings lock refuses a symlink, a concealed
/// copy landing between the targets check and the read is discarded, a
/// PRIVATE hint marks a field private, a stale pending telling is not
/// consumed, the wake gate never calls a wake after close, and a `.desktop`
/// symlink out of the applications folders is neither read nor launched.
@Suite struct ReviewFixesBatch6Tests {
    private func tempFolder(_ label: String) -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-batch6-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private var linuxDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: Corrupt / unreadable stores refuse to save

    @Test func corruptStoresThatCannotMoveAsideAreNotOverwritten() throws {
        let folder = tempFolder("corrupt")
        let corrupt = Data("not json {".utf8)
        let refuseMove: @Sendable (URL) -> URL? = { _ in nil }

        let clipboardFile = folder.appendingPathComponent("clipboard-history.json")
        try corrupt.write(to: clipboardFile)
        let clipboard = ClipboardHistoryStore(file: clipboardFile, moveAside: refuseMove)
        clipboard.record(text: "hello", at: Date(), keeping: 10)
        #expect(try Data(contentsOf: clipboardFile) == corrupt)

        let openFile = folder.appendingPathComponent("open-history.json")
        try corrupt.write(to: openFile)
        let open = LinuxOpenHistory(file: openFile, moveAside: refuseMove)
        open.record("/tmp/somewhere")
        #expect(try Data(contentsOf: openFile) == corrupt)

        let agentFile = folder.appendingPathComponent("agent-watch.json")
        try corrupt.write(to: agentFile)
        let agent = LinuxAgentMonitor(file: agentFile, notify: { _ in }, moveAside: refuseMove)
        agent.track(id: "abc", prompt: "hi")
        #expect(try Data(contentsOf: agentFile) == corrupt)

        let reminderFile = folder.appendingPathComponent("reminders.json")
        try corrupt.write(to: reminderFile)
        let reminders = LinuxReminderStore(file: reminderFile, moveAside: refuseMove)
        let draft = ReminderDraft(title: "喝水")
        #expect(reminders.addStored(draft) == nil)
        #expect(try Data(contentsOf: reminderFile) == corrupt)

        let defaultsFile = folder.appendingPathComponent("linux-defaults.json")
        try corrupt.write(to: defaultsFile)
        let defaults = FileKeyValueStore(file: defaultsFile, moveAside: refuseMove)
        defaults.set("value", forKey: "key")
        #expect(try Data(contentsOf: defaultsFile) == corrupt)
    }

    @Test func unreadableStoreFilesAreNotOverwritten() throws {
        // A directory standing at the file's name: there, but unreadable as a
        // store — not "no file", and a save must not replace it.
        let folder = tempFolder("unreadable")
        let clipboardFile = folder.appendingPathComponent("clipboard-history.json", isDirectory: true)
        try FileManager.default.createDirectory(at: clipboardFile, withIntermediateDirectories: true)
        let clipboard = ClipboardHistoryStore(file: clipboardFile)
        clipboard.record(text: "hello", at: Date(), keeping: 10)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: clipboardFile.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test func deletedDefaultsFileIsNotResurrectedFromCache() throws {
        let folder = tempFolder("resurrect")
        let file = folder.appendingPathComponent("linux-defaults.json")
        let defaults = FileKeyValueStore(file: file)
        defaults.set("one", forKey: "first")
        defaults.set("two", forKey: "second")
        #expect(FileManager.default.fileExists(atPath: file.path))
        // Another process deletes the file: its keys go, and the next write
        // carries only the new change, not the stale whole cache.
        try FileManager.default.removeItem(at: file)
        #expect(defaults.string(forKey: "first") == nil)
        defaults.set("three", forKey: "third")
        #expect(defaults.string(forKey: "first") == nil)
        #expect(defaults.string(forKey: "second") == nil)
        #expect(defaults.string(forKey: "third") == "three")
    }

    // MARK: Settings lock / firstrun flag refuse symlinks

    @Test func settingsLockAndFirstrunFlagRefuseSymlinks() throws {
        let folder = tempFolder("lock")
        let victim = folder.appendingPathComponent("victim")
        try Data("victim-content".utf8).write(to: victim)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("allinoneime-settings.lock"),
            withDestinationURL: victim)
        let flagVictim = folder.appendingPathComponent("flag-victim")
        try Data("flag-content".utf8).write(to: flagVictim)
        let flagLink = folder.appendingPathComponent("firstrun-done")
        try FileManager.default.createSymbolicLink(at: flagLink, withDestinationURL: flagVictim)

        let script = """
        import importlib.machinery, importlib.util, os, stat, sys
        def load(name, path):
            loader = importlib.machinery.SourceFileLoader(name, path)
            spec = importlib.util.spec_from_loader(name, loader)
            module = importlib.util.module_from_spec(spec)
            loader.exec_module(module)
            return module
        settings = load("settings", sys.argv[1])
        print("lock-symlink", settings.acquire_single_instance())
        os.unlink(os.path.join(os.environ["XDG_RUNTIME_DIR"], "allinoneime-settings.lock"))
        print("lock-clean", settings.acquire_single_instance())
        mode = stat.S_IMODE(os.stat(os.path.join(
            os.environ["XDG_RUNTIME_DIR"], "allinoneime-settings.lock")).st_mode)
        print("lock-mode", oct(mode))
        firstrun = load("firstrun", sys.argv[2])
        firstrun.FLAG = sys.argv[3]
        firstrun.flag_done()
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script,
                             linuxDir.appendingPathComponent("Settings/allinoneime-settings").path,
                             linuxDir.appendingPathComponent("Settings/allinoneime-firstrun").path,
                             flagLink.path]
        var environment = ProcessInfo.processInfo.environment
        environment["XDG_RUNTIME_DIR"] = folder.path
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(output.contains("lock-symlink False"), "\(output)")
        #expect(output.contains("lock-clean True"), "\(output)")
        #expect(output.contains("lock-mode 0o600"), "\(output)")
        #expect(try String(contentsOf: victim, encoding: .utf8) == "victim-content")
        #expect(try String(contentsOf: flagVictim, encoding: .utf8) == "flag-content")
    }

    // MARK: Concealed TOCTOU / xsel-only

    @Test func concealedRecheckDiscardsChangedOffers() {
        let read = ClipboardRead<String>.value("secret")
        if case .concealed = LinuxClipboard.recheck(
            read, before: ["text/plain"], after: ["text/plain", "x-kde-passwordManagerHint"]) {
        } else { Issue.record("a concealed offer after the read must discard it") }
        if case .failed = LinuxClipboard.recheck(
            read, before: ["text/plain"], after: ["text/plain", "image/png"]) {
        } else { Issue.record("a changed offer after the read must discard it") }
        if case let .value(text) = LinuxClipboard.recheck(
            read, before: ["text/plain"], after: ["text/plain"]) {
            #expect(text == "secret")
        } else { Issue.record("an unchanged offer keeps the read") }
    }

    @Test func recorderDiscardsACopyThatTurnsConcealedMidLook() {
        let folder = tempFolder("toctou")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        // The offer is clean at the check, concealed by the recheck.
        let looks = LockedBox(0)
        let recorder = LinuxClipboardRecorder(
            store: store,
            read: { .value("hunter2") },
            readImage: { .empty },
            targets: {
                looks.withLock { count -> [String] in
                    count += 1
                    return count % 2 == 1 ? ["text/plain"] : ["x-kde-passwordManagerHint"]
                }
            },
            canRead: { true },
            loadConfig: { .default })
        recorder.pollOnce()  // seed look: discarded as concealed
        recorder.pollOnce()
        #expect(store.isEmpty)
    }

    @Test func recorderRecordsNothingWithoutATargetsTool() {
        let folder = tempFolder("xsel")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        let recorder = LinuxClipboardRecorder(
            store: store,
            read: { .value("copied text") },
            readImage: { .empty },
            targets: { nil },  // xsel alone: the offer cannot be listed
            canRead: { true },
            loadConfig: { .default })
        recorder.pollOnce()
        recorder.pollOnce()
        #expect(store.isEmpty)
    }

    // MARK: Field telling

    @Test func privateHintMarksAFieldPrivate() {
        #expect(SessionBridge.isPasswordField(purpose: 0, hints: 1 << 11))
        #expect(SessionBridge.isPasswordField(purpose: 8, hints: 0))
        #expect(SessionBridge.isPasswordField(purpose: 9, hints: 0))
        #expect(!SessionBridge.isPasswordField(purpose: 0, hints: 1 << 0))
    }

    @Test func stalePendingTellingIsNotConsumedByTheNextField() {
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)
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
        let clock = LockedBox(Date())
        bridge.pendingNow = { clock.withLock { $0 } }
        // Told ordinary with a selection, then no focus follows for a minute:
        // the telling is stale and the field that eventually focuses is unknown.
        bridge.contentTypeChanged(purpose: 0)
        bridge.surroundingTextChanged(client.surrounding)
        clock.withLock { $0 = $0.addingTimeInterval(60) }
        bridge.focusIn()
        _ = bridge.key(keyval: 0x40, keycode: 0, state: 0, characters: "@")
        #expect(bridge.session.composer.selection == nil)
    }

    // MARK: Wake gate

    @Test func wakeGateNeverCallsAWakeAfterClose() {
        let gate = WakeGate()
        let wakes = LockedBox(0)
        gate.wake = { wakes.withLock { $0 += 1 } }
        gate.deliver {}
        #expect(wakes.withLock { $0 } == 1)
        #expect(gate.closeAndWait())
        gate.deliver {}
        gate.wakeOnly()
        #expect(wakes.withLock { $0 } == 1)
        #expect(!gate.closeAndWait())
    }

    @Test func wakeGateCloseWaitsOutAClaimedWake() {
        let gate = WakeGate()
        let wakeStarted = DispatchSemaphore(value: 0)
        let releaseWake = DispatchSemaphore(value: 0)
        gate.wake = {
            wakeStarted.signal()
            _ = releaseWake.wait(timeout: .now() + 5)
        }
        let delivered = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            gate.deliver {}
            delivered.signal()
        }
        #expect(wakeStarted.wait(timeout: .now() + 5) == .success)
        let closed = LockedBox(false)
        DispatchQueue.global().async {
            _ = gate.closeAndWait()
            closed.withLock { $0 = true }
        }
        Thread.sleep(forTimeInterval: 0.2)
        #expect(!closed.withLock { $0 })  // still waiting the wake out
        releaseWake.signal()
        #expect(delivered.wait(timeout: .now() + 5) == .success)
        for _ in 0..<40 where !closed.withLock({ $0 }) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(closed.withLock { $0 })
    }

    // MARK: Desktop entries / own files

    @Test func desktopSymlinkOutOfApplicationsIsNotLaunchableOrRead() throws {
        let folder = tempFolder("desktop")
        let applications = folder.appendingPathComponent("applications", isDirectory: true)
        let elsewhere = folder.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let evil = elsewhere.appendingPathComponent("evil.desktop")
        try Data("[Desktop Entry]\nType=Application\nName=Evil\nExec=/bin/true\n".utf8).write(to: evil)
        let link = applications.appendingPathComponent("evil.desktop")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: evil)
        let environment = ["XDG_DATA_HOME": folder.path, "XDG_DATA_DIRS": "/usr/share"]
        #expect(!LinuxOpen.isLaunchableDesktop(link.path, environment: environment,
                                               home: folder.path))
        #expect(LinuxOpenSearch.readDesktopText(link, in: applications) == nil)
        // A real entry in the folder still reads and launches.
        let real = applications.appendingPathComponent("real.desktop")
        try Data("[Desktop Entry]\nType=Application\nName=Real\nExec=/bin/true\n".utf8).write(to: real)
        #expect(LinuxOpen.isLaunchableDesktop(real.path, environment: environment,
                                              home: folder.path))
        #expect(LinuxOpenSearch.readDesktopText(real, in: applications)?.contains("Name=Real") == true)
    }

    @Test func nameIndexExcludesOwnStoreFiles() throws {
        let folder = tempFolder("own")
        for name in ["config.json", "clipboard-history.json", "notes.txt"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        let (found, _) = LinuxOpenSearch.walk(roots: [folder], ownDirectories: [folder])
        let names = Set(found.map { ($0.path as NSString).lastPathComponent })
        #expect(!names.contains("config.json"))
        #expect(!names.contains("clipboard-history.json"))
        #expect(names.contains("notes.txt"))
    }

    // MARK: Terminal / bounded reads

    @Test func tilixArgvAndStaleScriptSweep() throws {
        #expect(LinuxTerminalLauncher.argv(for: "tilix", scriptFile: "/tmp/x.sh").first == "-e")
        let folder = tempFolder("sweep")
        let stale = folder.appendingPathComponent("aioime-terminal-old.sh")
        try Data("prompt".utf8).write(to: stale)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: stale.path)
        let fresh = folder.appendingPathComponent("aioime-terminal-new.sh")
        try Data("prompt".utf8).write(to: fresh)
        LinuxPrivateFiles.sweepStaleTempFiles(prefix: "aioime-terminal", suffix: ".sh",
                                              olderThan: 3600, in: folder)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func sameContentAndFolderDigestAreBoundedAndLinkSafe() throws {
        let folder = tempFolder("bounded")
        let a = folder.appendingPathComponent("a.txt")
        let b = folder.appendingPathComponent("b.txt")
        try Data("same".utf8).write(to: a)
        try Data("same".utf8).write(to: b)
        #expect(LinuxPackRimeData.sameContent(a, b))
        let fifo = folder.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(!LinuxPackRimeData.sameContent(a, fifo))
        // The digest stamps the FIFO without reading (or hanging on) it, and a
        // symlink by its destination and its target's attributes, not by
        // hashing the target's contents (batch 8).
        let link = folder.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let digest = LinuxRimeFollow.folderDigest(folder)
        #expect(digest.contains("fifo=unreadable"))
        #expect(digest.contains("link.txt=link:"))
        #expect(digest.contains("a.txt=4:"))
    }
}
