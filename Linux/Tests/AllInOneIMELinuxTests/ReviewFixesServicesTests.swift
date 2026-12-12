import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// PR #1 review, the services/packaging batch: clipboard polling that must not take
/// focus, `@open`'s background rebuild and localised places, private-directory modes,
/// reminder cleanup/pruning and the daemon's systemd stand-down, the Claude-process
/// judgement, tool resolution on PATH, and the packaging scripts' agreements.
@Suite struct ReviewFixesServicesTests {
    private func tempFolder(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-\(label)-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func mode(of url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }

    // MARK: Clipboard recorder (#9)

    @Test func theRecorderSpawnsNothingWhereItCannotReadWithoutTakingFocus() {
        let folder = tempFolder("clip-noread")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        let looks = LockedBox(0)
        let recorder = LinuxClipboardRecorder(
            store: store,
            read: { looks.withLock { $0 += 1 }; return .value("text") },
            readImage: { looks.withLock { $0 += 1 }; return .empty },
            targets: { looks.withLock { $0 += 1 }; return ["text/plain"] },
            canRead: { false }, loadConfig: { .default }, now: { Date() })
        recorder.pollOnce()
        recorder.pollOnce()
        #expect(looks.withLock { $0 } == 0)
        #expect(recorder.state == .unavailable)
    }

    // MARK: @open index (#17, #35)

    @Test func aStaleIndexRebuildsInTheBackgroundAndAnswersFromTheOldOne() throws {
        let home = tempFolder("open-stale")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "alpha".write(to: home.appendingPathComponent("alpha.txt"), atomically: true, encoding: .utf8)
        let queue = DispatchQueue(label: "aioime-test-rebuild")
        // A lifetime already run out: every refresh finds the index stale.
        let search = LinuxOpenSearch(appDirs: [], fileRoots: [home],
                                     fileIndexLifetime: -1, rebuildQueue: queue)
        search.refreshFilesIfStale()  // the first build: no old index to answer from
        #expect(search.results(for: "alpha", history: OpenHistory()).map(\.name) == ["alpha.txt"])

        try "bravo".write(to: home.appendingPathComponent("bravo.txt"), atomically: true, encoding: .utf8)
        queue.suspend()
        search.refreshFilesIfStale()  // stale: queued behind the suspended queue, not run here
        #expect(search.fileIndexBuilding)
        #expect(search.results(for: "bravo", history: OpenHistory()).isEmpty)  // the old index answers
        #expect(search.results(for: "alpha", history: OpenHistory()).map(\.name) == ["alpha.txt"])
        queue.resume()
        for _ in 0..<100 where search.fileIndexBuilding {
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(!search.fileIndexBuilding)
        #expect(search.results(for: "bravo", history: OpenHistory()).map(\.name) == ["bravo.txt"])
    }

    @Test func theContentIndexStaysWithinItsMemoryBound() {
        #expect(LinuxContentIndex.maxTotalBytes <= 32 * 1024 * 1024)
    }

    @Test func placesFollowUserDirsAndKeepBothNames() throws {
        let home = tempFolder("open-places")
        let downloads = home.appendingPathComponent("下载", isDirectory: true)
        let documents = home.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let userDirs = home.appendingPathComponent("user-dirs.dirs")
        try """
            # written by xdg-user-dirs
            XDG_DOWNLOAD_DIR="$HOME/下载"
            XDG_DOCUMENTS_DIR="$HOME/文档"
            XDG_DESKTOP_DIR="$HOME"
            """.write(to: userDirs, atomically: true, encoding: .utf8)
        let places = LinuxOpenSearch.places(home: home, userDirsFile: userDirs, environment: [:])
        let download = try #require(places.first { $0.names.contains("Downloads") })
        #expect(download.path == downloads.path)
        #expect(download.names.contains("下载"))  // "downloads pdf" and "下载 pdf" both reach it
        // 文档 doesn't exist, Documents does: the English folder stands.
        let docs = try #require(places.first { $0.names.contains("Documents") })
        #expect(docs.path == documents.path)
        // A disabled place ($HOME itself) and missing folders list nothing.
        #expect(!places.contains { $0.names.contains("Desktop") })
    }

    // MARK: Private directories (#36)

    @Test func aPrivateDirectoryIsCreatedAndKeptAt0700() throws {
        let parent = tempFolder("private-dir")
        let existing = parent.appendingPathComponent("allinoneime", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        #expect(mode(of: existing) == 0o755)
        LinuxPrivateFiles.ensurePrivateDirectory(existing)
        #expect(mode(of: existing) == 0o700)  // an existing 0755 folder is tightened, not left

        let fresh = parent.appendingPathComponent("fresh", isDirectory: true)
        LinuxPrivateFiles.ensurePrivateDirectory(fresh)
        #expect(mode(of: fresh) == 0o700)

        // A symlink standing there is never followed to chmod its target.
        let target = parent.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let link = parent.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        LinuxPrivateFiles.ensurePrivateDirectory(link)
        #expect(mode(of: target) == 0o755)
    }

    @Test func recordingOpenHistoryTightensItsFolder() throws {
        let folder = tempFolder("open-history-mode")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        LinuxOpenHistory(file: folder.appendingPathComponent("open-history.json")).record("/tmp/x.txt")
        #expect(mode(of: folder) == 0o700)
    }

    // MARK: Reminders (#20, #37, #38)

    private func timedDraft(_ title: String, due: Date) -> ReminderDraft {
        var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        components.second = 0
        return ReminderDraft(title: title, due: components, hasTime: true, date: due,
                             writtenAsRepeating: false)
    }

    @Test func longSettledRemindersArePrunedAndPendingOnesKept() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        func stored(_ title: String, due: Date, hasTime: Bool, fired: Date?) -> LinuxReminderStore.Stored {
            var entry = LinuxReminderStore.Stored(
                draft: ReminderDraft(title: title,
                                     due: Calendar.current.dateComponents(
                                        [.year, .month, .day, .hour, .minute], from: due),
                                     hasTime: hasTime, date: hasTime ? due : nil,
                                     writtenAsRepeating: false),
                id: UUID().uuidString, created: now)
            entry.fired = fired?.timeIntervalSince1970
            return entry
        }
        let entries = [
            stored("fired long ago", due: now - 40 * day, hasTime: true, fired: now - 40 * day),
            stored("fired recently", due: now - day, hasTime: true, fired: now - day),
            stored("date-only long past", due: now - 40 * day, hasTime: false, fired: nil),
            stored("overdue, never fired", due: now - 40 * day, hasTime: true, fired: nil),
            stored("still to come", due: now + day, hasTime: true, fired: nil),
        ]
        #expect(LinuxReminderStore.pruned(entries, now: now).map(\.title)
                == ["fired recently", "overdue, never fired", "still to come"])
    }

    @Test func theStorePrunesItsFile() {
        let folder = tempFolder("reminders-prune")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let now = Date()
        let old = store.add(timedDraft("old", due: now.addingTimeInterval(-40 * 24 * 3600)))
        #expect(store.markFired(id: old.id, at: now.addingTimeInterval(-40 * 24 * 3600)))
        #expect(store.prune(now: now))
        #expect(store.all().isEmpty)
        #expect(!store.prune(now: now))  // nothing left to take out: no rewrite
    }

    @Test func theOneShotFireCleansItsUnitsUpBeforeReturning() throws {
        let folder = tempFolder("reminders-oneshot")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let systemdDir = folder.appendingPathComponent("systemd", isDirectory: true)
        try FileManager.default.createDirectory(at: systemdDir, withIntermediateDirectories: true)
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: systemdDir,
                                               systemdAvailable: { false }, toolPath: "/bin/true",
                                               notify: { _ in })
        let due = store.add(timedDraft("喝水", due: Date().addingTimeInterval(-60)))
        func writeUnits() throws {
            for (name, text) in scheduler.unitFiles(for: due, due: Date()) {
                try text.write(to: systemdDir.appendingPathComponent(name),
                               atomically: true, encoding: .utf8)
            }
        }
        try writeUnits()
        #expect(scheduler.fireOneShot(id: due.id))
        // Gone by the time the one-shot returns — not queued for a process exit to drop.
        #expect(try FileManager.default.contentsOfDirectory(atPath: systemdDir.path).isEmpty)
        // The stale Persistent timer re-firing at login: nothing fires, and its units
        // are still taken down.
        try writeUnits()
        #expect(!scheduler.fireOneShot(id: due.id))
        #expect(try FileManager.default.contentsOfDirectory(atPath: systemdDir.path).isEmpty)
    }

    @Test func theDaemonArmsPendingRemindersWhereSystemdAnswers() throws {
        let folder = tempFolder("reminders-standdown")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let stored = store.add(timedDraft("开会", due: Date().addingTimeInterval(3600)))
        // No user manager: the watcher must stay, and nothing is written.
        let noneDir = folder.appendingPathComponent("none", isDirectory: true)
        let watcher = LinuxReminderScheduler(store: store, systemdDir: noneDir,
                                             systemdAvailable: { false }, toolPath: "/bin/true",
                                             notify: { _ in })
        #expect(!watcher.armAllPendingAndWait())
        #expect(!FileManager.default.fileExists(atPath: noneDir.path))
        // A user manager answers: pending reminders get their timers (waited for),
        // so the daemon can stand down without stranding them.
        let systemdDir = folder.appendingPathComponent("systemd", isDirectory: true)
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: systemdDir,
                                               systemdAvailable: { true }, toolPath: "/bin/true",
                                               notify: { _ in }, systemctl: { _ in true })
        #expect(scheduler.armAllPendingAndWait())
        #expect(FileManager.default.fileExists(
            atPath: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).timer").path))
    }

    @Test func theDaemonFiresOverdueRemindersBeforeStandingDown() throws {
        let folder = tempFolder("reminders-overdue")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let overdue = store.add(timedDraft("交报告", due: Date().addingTimeInterval(-600)))
        let later = store.add(timedDraft("开会", due: Date().addingTimeInterval(3600)))
        let notified = Locked(initialState: [String]())
        let systemdDir = folder.appendingPathComponent("systemd", isDirectory: true)
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: systemdDir,
                                               systemdAvailable: { true }, toolPath: "/bin/true",
                                               notify: { content in notified.withLock { $0.append(content.title) } },
                                               systemctl: { _ in true })
        #expect(scheduler.armAllPendingAndWait())
        // The overdue one is shown now: a timer set in the past would never elapse.
        #expect(notified.withLock { $0 } == ["交报告"])
        #expect(store.reminder(id: overdue.id)?.fired != nil)
        #expect(!FileManager.default.fileExists(
            atPath: systemdDir.appendingPathComponent("allinoneime-reminder-\(overdue.id).timer").path))
        // The later one gets its timer.
        #expect(FileManager.default.fileExists(
            atPath: systemdDir.appendingPathComponent("allinoneime-reminder-\(later.id).timer").path))
    }

    @Test func theWatcherStaysWhenATimerCannotBeArmed() throws {
        let folder = tempFolder("reminders-armfail")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        _ = store.add(timedDraft("开会", due: Date().addingTimeInterval(3600)))
        // systemctl fails: no timer is enabled, so the daemon must keep watching.
        let scheduler = LinuxReminderScheduler(store: store,
                                               systemdDir: folder.appendingPathComponent("systemd", isDirectory: true),
                                               systemdAvailable: { true }, toolPath: "/bin/true",
                                               notify: { _ in }, systemctl: { _ in false })
        #expect(!scheduler.armAllPendingAndWait())
    }

    // MARK: Agent monitor (#39) and tools (#40)

    @Test func onlyAClaudeProgramOrItsInterpreterCountsAsClaude() throws {
        let root = tempFolder("proc-claude")
        func cmdline(_ pid: Int, _ arguments: [String]) throws {
            let dir = root.appendingPathComponent(String(pid), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(arguments.joined(separator: "\0").appending("\0").utf8)
                .write(to: dir.appendingPathComponent("cmdline"))
        }
        try cmdline(42, ["/usr/local/bin/claude", "--session-id", "x"])
        try cmdline(43, ["/usr/bin/vim", "/home/user/notes/claude"])
        try cmdline(44, ["/usr/bin/node", "/home/user/.npm/bin/claude", "attach", "x"])
        try cmdline(45, ["/usr/bin/node", "/home/user/server.js", "claude"])
        try cmdline(46, ["claude"])
        #expect(LinuxAgentMonitor.isClaudeProcess(pid: 42, procRoot: root.path))
        #expect(!LinuxAgentMonitor.isClaudeProcess(pid: 43, procRoot: root.path))
        #expect(LinuxAgentMonitor.isClaudeProcess(pid: 44, procRoot: root.path))
        #expect(!LinuxAgentMonitor.isClaudeProcess(pid: 45, procRoot: root.path))
        #expect(LinuxAgentMonitor.isClaudeProcess(pid: 46, procRoot: root.path))
    }

    @Test func desktopToolsResolveOnThePath() throws {
        let bin = tempFolder("tool-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appendingPathComponent("xdg-open")
        try "#!/bin/sh\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        // A from-source /usr/local/bin-style install: found on PATH, not only in /usr/bin.
        #expect(LinuxOpen.toolPath("xdg-open", path: bin.path) == tool.path)
        // Nowhere on PATH: the packaged /usr/bin where it stands, else the bare name
        // (`run` then reports it unavailable rather than launching a guess).
        let nowhere = LinuxOpen.toolPath("aioime-no-such-tool", path: bin.path)
        #expect(nowhere == "aioime-no-such-tool")
    }

    // MARK: Packaging (#18, #20, #41, #42, #43, #45)

    private var linuxDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: linuxDir.appendingPathComponent(relative), encoding: .utf8)
    }

    @Test func packagingAgreementsHold() throws {
        let uninstall = try read("packaging/uninstall.sh")
        #expect(uninstall.contains("dpkg-query"))  // a .deb install is dpkg's to remove
        #expect(uninstall.contains("empty-dir"))
        let manifest = try read("packaging/installed-files.txt")
        #expect(manifest.contains("empty-dir /usr/share/allinoneime\n"))
        #expect(manifest.contains("empty-dir /usr/local/share/allinoneime\n"))
        let desktop = try read("IBus/allinoneime-reminders.desktop")
        #expect(desktop.contains("TryExec=/usr/libexec/allinoneime-config"))
        let check = try read("packaging/check-package.sh")
        #expect(!check.contains("grep -qw"))  // ibus must not match inside ibus-gtk3
        let makefile = try read("IBus/Makefile")
        #expect(makefile.contains("\"$(DESTDIR)/usr/libexec/allinoneime-ibus\""))
        #expect(makefile.contains("\"$(DESTDIR)$(VOICE_PREFIX)/share/allinoneime/voice\""))
        let build = try read("packaging/build-deb.sh")
        #expect(build.components(separatedBy: "ibus write-cache --system").count == 3)
        #expect(!build.contains("ibus write-cache >/dev/null"))
    }
}
