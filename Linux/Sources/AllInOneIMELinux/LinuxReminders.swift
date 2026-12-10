import AllInOneIMECore
import Foundation

/// `@reminder` on Linux. There is no system reminders service to add to (the Mac's is Apple Reminders
/// through EventKit), so the honest equivalent is this shell's own store: the confirmed drafts kept in
/// one JSON file in the data directory, written through the platform's private write (0600) in a 0700
/// directory, as the clipboard history is kept (`LinuxClipboardHistory`). Adding one also raises a
/// desktop notification (`LinuxDesktopNotification`), so the user sees it land, and arms its due-time
/// alarm (`LinuxReminderScheduler`): a systemd user timer where a user manager runs, and the shell's
/// own watcher (an autostarted `allinoneime-config reminder-daemon`) where none does — the alarm is
/// machinery of this shell's, not a port of a system service, and which of the two fired is the
/// scheduler's to say (`LinuxReminderScheduler`).
public final class LinuxReminderStore: @unchecked Sendable {
    /// A reminder as the file keeps it: the draft's own fields, so it reads back as the draft it was
    /// (`ReminderDraft`), plus when it was added and its id.
    public struct Stored: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var year: Int?
        public var month: Int?
        public var day: Int?
        public var hour: Int?
        public var minute: Int?
        public var hasTime: Bool
        /// The exact moment it is due, when it has a time (seconds since 1970): the components alone
        /// can't always say it (the hour that comes twice when summer time ends).
        public var date: Double?
        public var writtenAsRepeating: Bool
        public var created: Double
        /// When the due-time alarm fired for this one (seconds since 1970); nil: not yet — every file
        /// written before alarms existed reads as not yet, as an optional does.
        public var fired: Double?

        public init(draft: ReminderDraft, id: String, created: Date) {
            self.id = id
            title = draft.title
            year = draft.due?.year
            month = draft.due?.month
            day = draft.due?.day
            hour = draft.due?.hour
            minute = draft.due?.minute
            hasTime = draft.hasTime
            date = draft.date?.timeIntervalSince1970
            writtenAsRepeating = draft.writtenAsRepeating
            self.created = created.timeIntervalSince1970
        }

        /// The draft this was stored from.
        public var draft: ReminderDraft {
            var due: DateComponents?
            if let year, let month, let day {
                due = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
            }
            return ReminderDraft(title: title, due: due, hasTime: hasTime,
                                 date: date.map { Date(timeIntervalSince1970: $0) },
                                 writtenAsRepeating: writtenAsRepeating)
        }

        /// When it falls due, for sorting: its moment with a time, its day without one, and a reminder
        /// with no date last — the order the Mac's panel lists them in (`RemindersBridge.incomplete`).
        var dueDate: Date {
            if hasTime, let date { return Date(timeIntervalSince1970: date) }
            guard let due = draft.due else { return .distantFuture }
            return ReminderParser.localCalendar.date(from: due) ?? .distantFuture
        }
    }

    private let file: URL
    private let lock = NSLock()
    private var stored: [Stored]?
    /// The file as this process last read or wrote it (its time and size): another process writing the
    /// file (the engine adds, the scheduler's fire command marks) is seen by `refreshLocked`, so a save
    /// from a stale memory never drops what the other kept.
    private var loadedStamp: Stamp?

    private struct Stamp: Equatable {
        var modified: Date
        var size: Int
    }

    public init(file: URL = LinuxPaths.remindersFile) {
        self.file = file
    }

    private func stamp(of file: URL) -> Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.intValue else { return nil }
        return Stamp(modified: modified, size: size)
    }

    private func loaded() -> [Stored] {
        if let stored { return stored }
        var loaded: [Stored] = []
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([Stored].self, from: data) {
            loaded = decoded
        }
        stored = loaded
        loadedStamp = stamp(of: file)
        return loaded
    }

    /// The file as it is now, when it changed on disk since this process loaded it: the list is the
    /// file's again. With `lock` held, before a change is saved (`add`, `markFired`).
    private func refreshLocked() {
        guard stored != nil, let current = stamp(of: file), current != loadedStamp else { return }
        _ = loadedDiscarding()
    }

    private func loadedDiscarding() -> [Stored] {
        stored = nil
        loadedStamp = nil
        return loaded()
    }

    private func save(_ entries: [Stored]) {
        stored = entries
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        loadedStamp = stamp(of: file)
    }

    /// Keeps a confirmed draft; the stored reminder (with its new id) is returned.
    @discardableResult
    public func add(_ draft: ReminderDraft, created: Date = Date()) -> Stored {
        lock.lock()
        defer { lock.unlock() }
        refreshLocked()
        let entry = Stored(draft: draft, id: UUID().uuidString, created: created)
        save(loaded() + [entry])
        return entry
    }

    /// Every reminder kept, the soonest due first and those without a date last (then by title):
    /// the order the Mac's list of incomplete reminders is shown in.
    public func all() -> [Stored] {
        lock.lock()
        defer { lock.unlock() }
        return loaded().sorted { ($0.dueDate, $0.title) < ($1.dueDate, $1.title) }
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loaded().isEmpty
    }

    /// The one kept under `id`, as it stands.
    public func reminder(id: String) -> Stored? {
        lock.lock()
        defer { lock.unlock() }
        return loaded().first { $0.id == id }
    }

    /// Those whose time has come by `now` and whose alarm hasn't fired: only ones with a time (a
    /// date-only reminder has no moment to fire at, as the Mac's has none it can name either), soonest
    /// first. What the scheduler fires (`LinuxReminderScheduler.fireDue`). The file is refreshed first:
    /// a watcher asking every few seconds sees what the engine added meanwhile.
    public func dueUnfired(now: Date = Date()) -> [Stored] {
        lock.lock()
        defer { lock.unlock() }
        refreshLocked()
        return loaded()
            .filter { $0.fired == nil && $0.hasTime && $0.date != nil && $0.dueDate <= now }
            .sorted { ($0.dueDate, $0.title) < ($1.dueDate, $1.title) }
    }

    /// The alarm for `id` fired at `when`: kept, so it never fires twice. False when there is no such
    /// reminder, or it had fired already.
    @discardableResult
    public func markFired(id: String, at when: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        refreshLocked()
        var entries = loaded()
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].fired == nil else { return false }
        entries[index].fired = when.timeIntervalSince1970
        save(entries)
        return true
    }
}

/// A desktop notification, the desktop's way: `notify-send` (libnotify), started through the core's
/// process launcher and never waited for. When the tool isn't installed the notification is simply
/// not shown — a silent degradation, by design: a reminder (or any caller) must never fail, or lose
/// what it stored, because the desktop can't pop a bubble.
public enum LinuxDesktopNotification {
    public static func send(title: String, body: String) {
        guard let tool = CommandRunner.resolve("notify-send", path: LinuxShellEnvironment.path) else { return }
        let launcher = Platform.current.processes
        guard launcher.canLaunch else { return }
        let spec = LaunchSpec(executable: tool, arguments: [title, body],
                              standardInput: .null, standardOutput: .null, standardError: .null)
        _ = try? launcher.launch(spec)
    }
}

/// Adding a reminder, as `SessionServices.addReminder` asks: stored first (that is what `@reminder`
/// promised), then announced, then its alarm armed. The notification and the arming are best-effort
/// and never turn a stored reminder into a failed one.
public enum LinuxReminders {
    public static let sharedStore = LinuxReminderStore()

    public static func add(_ draft: ReminderDraft, to store: LinuxReminderStore = sharedStore,
                           notify: @Sendable (String, String) -> Void = { LinuxDesktopNotification.send(title: $0, body: $1) },
                           arm: @Sendable (LinuxReminderStore.Stored) -> Void = { LinuxReminderScheduler.arm($0) }) {
        let stored = store.add(draft)
        notify("AllInOneIME", stored.title)
        arm(stored)
    }
}
