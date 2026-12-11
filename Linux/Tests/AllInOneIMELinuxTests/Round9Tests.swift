import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 9's pieces, driven headless: the week's counts kept on disk with their salt in a stand-in
/// secret store (the store, the salt's three readings, the page's view of them), the reminder
/// alarm (what is due, firing once, the systemd units arming writes), and a candidate's removal
/// told by the keyboard (⌃⌦) reaching the config file through the shell's writer. Rime's own
/// behaviours — learning, a redeploy — need librime and a desktop; they are the acceptance's, as before.
@Suite struct Round9Tests {
    private func tempFolder(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-\(label)-test-\(UUID().uuidString)", isDirectory: true)
    }

    /// A fixed week, as the settings tests use: Wednesday 2026-12-09 12:00 UTC, the week Mon 2026-12-07 …
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        return calendar
    }

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)) ?? Date()
    }

    /// The secret store's stand-in: a value in memory, a read that can fail, a write that can refuse.
    private final class MemorySalt: @unchecked Sendable {
        var value: String?
        var readFails = false
        var writeFails = false
        var deleted = false

        var backend: LinuxWeekSalt.Backend {
            LinuxWeekSalt.Backend(
                read: { self.readFails ? .error : (self.value.map(LinuxWeekSalt.RawRead.value) ?? .missing) },
                write: { text in
                    if self.writeFails { return false }
                    self.value = text
                    return true
                },
                delete: { self.deleted = true; self.value = nil; return true })
        }
    }

    // MARK: The week's counts on disk

    @Test func weekCountsAreKeptOnDiskWithTheSaltApart() throws {
        let folder = tempFolder("week")
        let file = folder.appendingPathComponent("usage.json")
        let salt = MemorySalt()
        let store = LinuxWeekStatsStore(fileURL: file, backend: salt.backend, now: { self.now }, calendar: calendar)
        store.stats.recordTypedCharacters(42)
        store.stats.recordCommand(id: "improve", source: .builtIn, bundleID: "org.example.Mousepad", usedAI: true)
        store.flushAndWait()

        // The file is there, private, and carries no salt — only which salt (`saltCheck`).
        #expect(FileManager.default.fileExists(atPath: file.path))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("saltCheck"))
        #expect(!text.contains("\"salt\":"))
        // The salt itself is the keyring's, base64, and it is the stats' own.
        #expect(salt.value == store.stats.salt.base64EncodedString())

        // A new store over the same file and keyring reads the week back whole, apps included.
        let again = LinuxWeekStatsStore(fileURL: file, backend: salt.backend, now: { self.now }, calendar: calendar)
        let snapshot = again.stats.snapshot(for: .current)
        #expect(snapshot.charactersTyped == 42)
        #expect(snapshot.commandCount == 1)
        #expect(snapshot.distinctAppCount == 1)
    }

    @Test func weekCountsReadWithAnotherSaltDropTheAppsAndKeepTheCounts() throws {
        let folder = tempFolder("week-other")
        let file = folder.appendingPathComponent("usage.json")
        let salt = MemorySalt()
        let store = LinuxWeekStatsStore(fileURL: file, backend: salt.backend, now: { self.now }, calendar: calendar)
        store.stats.recordTypedCharacters(7)
        store.stats.recordCommand(id: "improve", source: .builtIn, bundleID: "org.example.Mousepad", usedAI: false)
        store.flushAndWait()

        // The keyring now holds another salt (this one's lost): the apps counted with the old one are
        // dropped, as the core's rule is, and the counts stand.
        salt.value = Data(repeating: 9, count: 32).base64EncodedString()
        let other = LinuxWeekStatsStore(fileURL: file, backend: salt.backend, now: { self.now }, calendar: calendar)
        let snapshot = other.stats.snapshot(for: .current)
        #expect(snapshot.charactersTyped == 7)
        #expect(snapshot.commandCount == 1)
        #expect(snapshot.distinctAppCount == 0)
    }

    @Test func weekCountsWithAnUnreadSaltKeepTheAppsAndCountNone() throws {
        let folder = tempFolder("week-unread")
        let file = folder.appendingPathComponent("usage.json")
        let salt = MemorySalt()
        let store = LinuxWeekStatsStore(fileURL: file, backend: salt.backend, now: { self.now }, calendar: calendar)
        store.stats.recordCommand(id: "improve", source: .builtIn, bundleID: "org.example.Mousepad", usedAI: false)
        store.flushAndWait()

        // The keyring can't be read (locked): the apps kept are kept as they are, and none is counted
        // this run — a second app doesn't join them.
        salt.readFails = true
        let unread = LinuxWeekStatsStore(fileURL: file, backend: salt.backend, now: { self.now }, calendar: calendar)
        unread.stats.recordCommand(id: "improve", source: .builtIn, bundleID: "org.example.Other", usedAI: false)
        let snapshot = unread.stats.snapshot(for: .current)
        #expect(snapshot.commandCount == 2)
        #expect(snapshot.distinctAppCount == 1)
    }

    @Test func weekViewCountsTheAppsWithTheHeldSalt() throws {
        let stats = WeekStats(now: { self.now }, calendar: calendar, salt: Data(repeating: 7, count: 32))
        stats.recordCommand(id: "improve", source: .builtIn, bundleID: "com.example.app", usedAI: true)
        stats.recordTypedCharacters(42)
        let data = try stats.serializedData()

        // The page with the salt the engine keeps: the apps count. Without one: dropped, not miscounted.
        let held = SettingsSupport.weekView(from: data, week: .current, salt: .held(Data(repeating: 7, count: 32)))
        #expect(held.distinctAppCount == 1)
        #expect(held.charactersTyped == 42)
        #expect(SettingsSupport.weekView(from: data, week: .current, salt: .none).distinctAppCount == 0)
        // An unread salt keeps the file's apps as they are.
        #expect(SettingsSupport.weekView(from: data, week: .current, salt: .unread).distinctAppCount == 1)
    }

    @Test func theSaltReadsAsHeldNoneOrUnread() {
        let salt = MemorySalt()
        #expect(LinuxWeekSalt.read(backend: salt.backend) == .none)
        salt.value = Data(repeating: 3, count: 32).base64EncodedString()
        #expect(LinuxWeekSalt.read(backend: salt.backend) == .held(Data(repeating: 3, count: 32)))
        salt.value = "not a salt"
        // An item that isn't a salt is invalid, not none: it must not be overwritten as if absent.
        #expect(LinuxWeekSalt.read(backend: salt.backend) == .invalid)
        salt.readFails = true
        #expect(LinuxWeekSalt.read(backend: salt.backend) == .unread)
    }

    /// Scope note (batch 7): this one test — and any test constructing
    /// `SessionServices.linux` — touches the process's shared store by
    /// design: making it reads the real `usage.json` and the real salt from
    /// the Secret Service (where a session bus answers). It asserts identity
    /// only and records nothing, so it writes nothing; the store's behaviour
    /// itself is tested above over temp files and a memory backend. It is
    /// not isolated from the developer's data directory, and a corrupt real
    /// `usage.json` would be moved aside by the shared store's making, as it
    /// would at the engine's start.
    @Test func theServicesWeekStatsIsTheSharedStore() {
        #expect(SessionServices.linux(engine: StandInEngine()).weekStats === LinuxWeekStatsStore.shared.stats)
    }

    // MARK: The reminder alarm

    /// A draft due at `date`, with a time.
    private func timedDraft(_ title: String, due: Date) -> ReminderDraft {
        var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        components.second = 0
        return ReminderDraft(title: title, due: components, hasTime: true, date: due, writtenAsRepeating: false)
    }

    @Test func dueRemindersFireOnceAndAreMarked() {
        let folder = tempFolder("reminders")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let past = Date().addingTimeInterval(-60)
        let due = store.add(timedDraft("喝水", due: past))
        let later = store.add(timedDraft("开会", due: Date().addingTimeInterval(3600)))
        // A date-only one never fires: it has no moment.
        let dayOnly = store.add(ReminderDraft(title: "生日", due: Calendar.current.dateComponents([.year, .month, .day], from: past),
                                              hasTime: false, date: nil, writtenAsRepeating: false))
        #expect(store.dueUnfired().map(\.id) == [due.id])

        let notified = Locked(initialState: [LinuxDesktopNotification.Content]())
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: folder.appendingPathComponent("systemd"),
                                               systemdAvailable: { false }, toolPath: "/bin/true",
                                               notify: { content in notified.withLock { $0.append(content) } })
        #expect(scheduler.fireDue().map(\.id) == [due.id])
        // The reminder's own words over D-Bus; the generic words for the argv fallback.
        #expect(notified.withLock { $0 } == [.init(title: "喝水", body: tr("提醒时间到了", "Reminder due"),
                                                   fallbackTitle: "AllInOneIME",
                                                   fallbackBody: tr("提醒时间到了", "Reminder due"))])
        #expect(store.reminder(id: due.id)?.fired != nil)
        // Never twice, and the others stand unfired.
        #expect(scheduler.fireDue().isEmpty)
        #expect(!scheduler.fire(id: due.id))
        #expect(store.reminder(id: later.id)?.fired == nil)
        #expect(store.reminder(id: dayOnly.id)?.fired == nil)
    }

    @Test func armingWritesTheSystemdUnitsWhereAUserManagerRuns() throws {
        let folder = tempFolder("reminders-arm")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let due = Date().addingTimeInterval(3600)
        let stored = store.add(timedDraft("喝水", due: due))
        let systemdDir = folder.appendingPathComponent("systemd/user", isDirectory: true)
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: systemdDir,
                                               systemdAvailable: { true }, toolPath: "/usr/libexec/allinoneime-config",
                                               notify: { _ in }, systemctl: { _ in true })
        scheduler.arm(stored)
        // Arming writes off the caller's thread: wait for the units to land.
        for _ in 0..<40 where !FileManager.default.fileExists(
            atPath: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).timer").path) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let service = try String(contentsOf: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).service"), encoding: .utf8)
        let timer = try String(contentsOf: systemdDir.appendingPathComponent("allinoneime-reminder-\(stored.id).timer"), encoding: .utf8)
        #expect(service.contains("ExecStart=\"/usr/libexec/allinoneime-config\" remind-fire \"\(stored.id)\""))
        #expect(timer.contains("OnCalendar=\(LinuxReminderScheduler.calendarStamp(due))"))
        #expect(timer.contains("Persistent=true"))

        // Where none runs, arming writes nothing (the watcher reads the store itself).
        let otherDir = folder.appendingPathComponent("none", isDirectory: true)
        LinuxReminderScheduler(store: store, systemdDir: otherDir, systemdAvailable: { false },
                               toolPath: "/usr/libexec/allinoneime-config", notify: { _ in }).arm(stored)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!FileManager.default.fileExists(atPath: otherDir.path))
    }

    @Test func controlForwardDeleteRemovesTheHighlightedCandidateAndKeepsIt() throws {
        // The writer writes a config file in a temporary folder, injected here:
        // this test never touches the real config (it once kept it aside, slept,
        // and restored it — and left a test config behind where none had been).
        let folder = tempFolder("ctrl-del")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let configURL = folder.appendingPathComponent("config.json")
        let writer = EnglishWords.Writer()
        let client = RecordingIBusClient()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            return config
        }
        services.removeCandidate = { writer.remove($0, at: configURL) }
        services.learnEnglishWord = { writer.learn($0, at: configURL) }
        services.unwrittenRemovals = { writer.unwrittenRemovals(at: configURL) }
        let bridge = SessionBridge(client: client, services: services)
        bridge.focusIn()
        for character in "nihao" {
            _ = bridge.key(keyval: UInt32(character.unicodeScalars.first?.value ?? 0), keycode: 0,
                           state: 0, characters: String(character))
        }
        #expect(client.candidates?.rows.map(\.text).contains("你好") == true)
        // ⌃⌦, as IBus hands it over: the Delete keyval with the control bit in the state mask.
        let handled = bridge.key(keyval: 0xFFFF, keycode: 0, state: IBusKeyMapping.controlMask, characters: "")
        #expect(handled)
        #expect(client.candidates?.rows.map(\.text).contains("你好") == false)
        // And it is kept: the writer puts it on the (temporary) config file's list.
        writer.flush()
        #expect(((try? Config.load(from: configURL)) ?? .default).removedCandidates.contains("你好"))
    }

    @Test func theStoreSeesWhatAnotherProcessWrote() {
        // Two stores over one file (the engine's and the watcher's): the second's save must not drop
        // what the first added after the second loaded.
        let folder = tempFolder("reminders-shared")
        let file = folder.appendingPathComponent("reminders.json")
        let first = LinuxReminderStore(file: file)
        let second = LinuxReminderStore(file: file)
        _ = second.all()  // loaded (empty) before the first writes
        let kept = first.add(timedDraft("先写的", due: Date().addingTimeInterval(60)))
        let added = second.add(timedDraft("后写的", due: Date().addingTimeInterval(120)))
        let all = LinuxReminderStore(file: file).all().map(\.id)
        #expect(all.contains(kept.id))
        #expect(all.contains(added.id))
    }
}
