import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif
import Testing

@testable import AllInOneIMELinux

/// The seventh batch's regressions (the two-reviewer recheck): a voice quick
/// tap / stop mid-spawn delivers its end exactly once and kills the recorder,
/// pending tellings keep separate freshness, WeekStats reads bounded, the
/// secret write's failure words say which key is in effect, the settings
/// lock's fd is closed once, the name index excludes the shell's remaining
/// store files, the folder digest has a total budget, the config cache reads
/// bounded, lock files refuse symlinks, a corrupt file moved aside never
/// overwrites or chmods through a symlink, and a second wake-gate close
/// still waits.
@Suite struct ReviewFixesBatch7Tests {
    private func tempFolder(_ label: String) -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-batch7-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private var linuxDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func waitFor(_ condition: () -> Bool, seconds: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }

    // MARK: Voice quick tap / stop mid-spawn (blocking)

    /// A recorder stand-in: writes its pid where the test can see it, then
    /// sleeps like arecord recording silence.
    private func fakeRecorder(in folder: URL) throws -> (path: String, pidFile: URL) {
        let pidFile = folder.appendingPathComponent("recorder.pid")
        let script = folder.appendingPathComponent("fake-arecord")
        try Data("#!/bin/sh\necho $$ > '\(pidFile.path)'\nexec sleep 60\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script.path, pidFile)
    }

    private func recorderAlive(_ pidFile: URL) -> Bool {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return kill(pid, 0) == 0
    }

    @Test func voiceQuickTapDeliversItsEndExactlyOnce() throws {
        let folder = tempFolder("voice-tap")
        let recorder = try fakeRecorder(in: folder)
        let updates = LockedBox<[VoiceUpdate]>([])
        let session = LinuxDictationSession(
            id: 7, language: .english,
            deliver: { update in updates.withLock { $0.append(update) } },
            recorderPathOverride: recorder.path, spawnHook: nil)
        // The quick tap: stop lands before (or while) the start block runs.
        session.start()
        session.stop()
        #expect(waitFor { updates.withLock { !$0.isEmpty } })
        // A second stop delivers nothing more, and no partial ever arrives.
        session.stop()
        Thread.sleep(forTimeInterval: 0.4)
        let delivered = updates.withLock { $0 }
        #expect(delivered.count == 1)
        if case .text = delivered.first { Issue.record("a quick tap delivered a partial, not its end") }
        #expect(!recorderAlive(recorder.pidFile))
    }

    @Test func voiceStopMidSpawnStandsTheRecorderDown() throws {
        let folder = tempFolder("voice-spawn")
        let recorder = try fakeRecorder(in: folder)
        let updates = LockedBox<[VoiceUpdate]>([])
        let box = LockedBox<LinuxDictationSession?>(nil)
        // The hook runs after the recorder spawned, before it is registered:
        // the stop lands exactly mid-spawn.
        let session = LinuxDictationSession(
            id: 8, language: .english,
            deliver: { update in updates.withLock { $0.append(update) } },
            recorderPathOverride: recorder.path,
            spawnHook: { box.withLock { $0 }?.stop() })
        box.withLock { $0 = session }
        session.start()
        #expect(waitFor { updates.withLock { !$0.isEmpty } })
        Thread.sleep(forTimeInterval: 0.4)
        let delivered = updates.withLock { $0 }
        #expect(delivered.count == 1)
        if case .text = delivered.first { Issue.record("a mid-spawn stop delivered a partial") }
        // The recorder was stood down, not left recording to its cap.
        #expect(waitFor { !recorderAlive(recorder.pidFile) })
    }

    // MARK: S1 pending tellings keep separate freshness

    @Test func aFreshSurroundingTellingDoesNotRefreshAStaleContentType() {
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
        // Field A told "password" a minute ago and never took the focus;
        // field B's surrounding telling is fresh. The fresh telling must not
        // refresh A's stale one into being consumed at B's focus: B is not
        // branded a password field by A's telling, and its selection — told
        // by B's own client — is read.
        bridge.contentTypeChanged(purpose: 8)
        clock.withLock { $0 = $0.addingTimeInterval(60) }
        bridge.surroundingTextChanged(client.surrounding)
        bridge.focusIn()
        _ = bridge.key(keyval: 0x40, keycode: 0, state: 0, characters: "@")
        #expect(bridge.session.composer.selection?.text == "world")
    }

    // MARK: S2 WeekStats bounded read

    private var memorySalt: LinuxWeekSalt.Backend {
        LinuxWeekSalt.Backend(read: { .missing }, write: { _ in true }, delete: { true })
    }

    @Test func weekStatsLeavesADirectoryAtUsageJsonAlone() throws {
        let folder = tempFolder("week-dir")
        let file = folder.appendingPathComponent("usage.json", isDirectory: true)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = LinuxWeekStatsStore(fileURL: file, backend: memorySalt)
        store.stats.recordTypedCharacters(3)
        store.flushAndWait()
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)  // not moved aside whole, not written over
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!names.contains { $0.hasPrefix("usage.json.unreadable-") })
        // Forget All does not delete the directory whole either.
        try Data("keep".utf8).write(to: file.appendingPathComponent("inside.txt"))
        store.forgetAll()
        #expect(FileManager.default.fileExists(
            atPath: file.appendingPathComponent("inside.txt").path))
    }

    @Test func weekStatsDoesNotHangOnAFifoAtUsageJson() throws {
        let folder = tempFolder("week-fifo")
        let file = folder.appendingPathComponent("usage.json")
        #expect(mkfifo(file.path, 0o600) == 0)
        // Completing at all is the assertion: the old unbounded read hung here.
        let store = LinuxWeekStatsStore(fileURL: file, backend: memorySalt)
        store.stats.recordTypedCharacters(3)
        store.flushAndWait()
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        #expect((info.st_mode & S_IFMT) == S_IFIFO)  // left as it stands
    }

    // MARK: S3/S4 source-level contracts (the keyring and GTK are not in the suite)

    @Test func secretWriteFailureWordsSayWhichKeyIsInEffect() throws {
        let source = try String(
            contentsOf: linuxDir.appendingPathComponent("Sources/CSecretService/aioime_secret.c"),
            encoding: .utf8)
        #expect(source.contains("the new key was stored and is already in effect"))
        #expect(source.contains("the final verification failed"))
        #expect(source.contains("restoring the old key failed too"))
        #expect(source.contains("restore_snapshot"))
        #expect(!source.contains("(void)restored"))
    }

    @Test func settingsLockClosesItsFdOnceAndStepAsyncNamesOnlyTheCommand() throws {
        let folder = tempFolder("settings-lock")
        let script = """
        import fcntl, gc, importlib.machinery, importlib.util, os, sys
        def load(name, path):
            loader = importlib.machinery.SourceFileLoader(name, path)
            spec = importlib.util.spec_from_loader(name, loader)
            module = importlib.util.module_from_spec(spec)
            loader.exec_module(module)
            return module
        os.environ["XDG_RUNTIME_DIR"] = sys.argv[2]
        settings = load("settings", sys.argv[1])
        # Hold the lock first, so acquire's flock fails with a handle made.
        held = open(os.path.join(sys.argv[2], "allinoneime-settings.lock"), "w+")
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        assert settings.acquire_single_instance() is False
        # Whatever fd number the failed acquire used may now be this file's:
        # a double-close (or a leaked handle collected later) would close it.
        victim = open(os.path.join(sys.argv[2], "victim"), "w+")
        gc.collect()
        victim.write("still open")
        victim.flush()
        assert not victim.closed
        source = open(sys.argv[1]).read()
        assert "self.step_label(args)" in source
        assert '" ".join(str(a) for a in args)' not in source
        print("ok")
        """
        let scriptURL = folder.appendingPathComponent("check.py")
        try Data(script.utf8).write(to: scriptURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [scriptURL.path,
                             linuxDir.appendingPathComponent("Settings/allinoneime-settings").path,
                             folder.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(process.terminationStatus == 0, "\(output)")
    }

    // MARK: S5 packaging / bounds / locks

    @Test func nameIndexExcludesContactsNotesAndSetAsideUsage() throws {
        let folder = tempFolder("own-stores")
        let notes = folder.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data("secret note".utf8).write(to: notes.appendingPathComponent("diary.md"))
        try Data("vcard".utf8).write(to: folder.appendingPathComponent("contacts.vcf"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("usage.json.unreadable-2026-12-10"))
        try Data("keep".utf8).write(to: folder.appendingPathComponent("keep.txt"))
        let (found, _) = LinuxOpenSearch.walk(roots: [folder], ownDirectories: [folder])
        #expect(found.map(\.path) == [folder.appendingPathComponent("keep.txt").path])
    }

    @Test func folderDigestStopsReadingPastItsTotalBudget() throws {
        let folder = tempFolder("digest")
        // Three sparse 12 MB files: the 32 MB total budget hashes two and
        // stamps the third by attributes instead of reading it.
        for name in ["a.bin", "b.bin", "c.bin"] {
            let url = folder.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 12 * 1024 * 1024)
            try handle.close()
        }
        let digest = LinuxRimeFollow.folderDigest(folder)
        #expect(digest.contains("a.bin=12582912:"))
        #expect(digest.contains("b.bin=12582912:"))
        #expect(digest.contains("c.bin=unreadable:"))
    }

    @Test func configCacheReadsBoundedAndRefusesAFifo() throws {
        let folder = tempFolder("config")
        let fifo = folder.appendingPathComponent("config.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        // Completing is the assertion (no hang); the last-good path answers.
        let cache = LinuxConfigCache(url: fifo)
        _ = cache.load()
        #expect(throws: (any Error).self) { try LinuxConfigCache.loadBounded(fifo) }
        let huge = folder.appendingPathComponent("huge.json")
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(LinuxConfigCache.maxConfigBytes + 1))
        try handle.close()
        #expect(throws: (any Error).self) { try LinuxConfigCache.loadBounded(huge) }
        // A missing config is still a fresh one, as the core answers.
        let missing = folder.appendingPathComponent("missing.json")
        #expect(try LinuxConfigCache.loadBounded(missing) == Config.fresh)
    }

    @Test func swiftLockFilesRefuseSymlinks() throws {
        let folder = tempFolder("swift-lock")
        let victim = folder.appendingPathComponent("victim")
        try Data("victim".utf8).write(to: victim)
        let lock = folder.appendingPathComponent("store.lock")
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: victim)
        #expect(LinuxPrivateFiles.tryLock(lock) == nil)
        let ran = LockedBox(false)
        LinuxPrivateFiles.withFileLock(lock) { ran.withLock { $0 = true } }
        #expect(ran.withLock { $0 })  // best-effort: the body still runs
        #expect(try String(contentsOf: victim, encoding: .utf8) == "victim")
    }

    @Test func moveAsideCorruptNeverChmodsThroughASymlinkNorMovesADirectory() throws {
        let folder = tempFolder("move-aside")
        let victim = folder.appendingPathComponent("victim")
        try Data("victim".utf8).write(to: victim)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: victim.path)
        let link = folder.appendingPathComponent("store.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: victim)
        let aside = LinuxPrivateFiles.moveAsideCorrupt(link)
        #expect(aside != nil)
        #expect(!FileManager.default.fileExists(atPath: link.path))
        var info = stat()
        #expect(lstat(victim.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o644)  // the target was not tightened
        if let aside {
            #expect(lstat(aside.path, &info) == 0)
            #expect((info.st_mode & S_IFMT) == S_IFLNK)  // the link itself moved
        }

        let directory = folder.appendingPathComponent("dir.json", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(LinuxPrivateFiles.moveAsideCorrupt(directory) == nil)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)

        let regular = folder.appendingPathComponent("regular.json")
        try Data("not json".utf8).write(to: regular)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: regular.path)
        let moved = LinuxPrivateFiles.moveAsideCorrupt(regular)
        #expect(moved != nil)
        if let moved {
            #expect(lstat(moved.path, &info) == 0)
            #expect(info.st_mode & 0o777 == 0o600)
        }
    }

    // MARK: Wake gate second close / engine dispose

    @Test func secondWakeGateCloseStillWaitsOutTheWake() {
        let gate = WakeGate()
        let wakeStarted = DispatchSemaphore(value: 0)
        let releaseWake = DispatchSemaphore(value: 0)
        gate.wake = {
            wakeStarted.signal()
            _ = releaseWake.wait(timeout: .now() + 5)
        }
        DispatchQueue.global().async { gate.deliver {} }
        #expect(wakeStarted.wait(timeout: .now() + 5) == .success)
        let firstClosed = LockedBox(false)
        let secondClosed = LockedBox(false)
        DispatchQueue.global().async {
            _ = gate.closeAndWait()
            firstClosed.withLock { $0 = true }
        }
        Thread.sleep(forTimeInterval: 0.2)
        DispatchQueue.global().async {
            _ = gate.closeAndWait()
            secondClosed.withLock { $0 = true }
        }
        Thread.sleep(forTimeInterval: 0.2)
        #expect(!firstClosed.withLock { $0 })
        #expect(!secondClosed.withLock { $0 })  // the second close waits too
        releaseWake.signal()
        #expect(waitFor { firstClosed.withLock { $0 } && secondClosed.withLock { $0 } })
    }

    @Test func engineDisposeRetiresItsTokenOnlyOnce() throws {
        let source = try String(contentsOf: linuxDir.appendingPathComponent("IBus/engine.c"),
                                encoding: .utf8)
        #expect(source.contains("g_list_find(aioime_live_tokens, engine->wake_token)"))
    }
}
