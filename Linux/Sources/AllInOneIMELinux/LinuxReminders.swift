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
    private let moveAside: @Sendable (URL) -> URL?
    private let lock = NSLock()
    private var stored: [Stored]?
    /// The file's content hash as this process last read or wrote it: another process writing the
    /// file (the engine adds, the scheduler's fire command marks) is seen by `refreshLocked` —
    /// by content, so a same-size rewrite inside one modification-time tick is seen too — and a
    /// save from a stale memory never drops what the other kept.
    private var loadedHash: String?

    /// Where the reminders are kept (the daemon's lock lives beside it).
    public var fileURL: URL { file }

    private var lockFile: URL {
        file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".lock")
    }

    public init(file: URL = LinuxPaths.remindersFile,
                moveAside: (@Sendable (URL) -> URL?)? = nil) {
        self.file = file
        self.moveAside = moveAside ?? { LinuxPrivateFiles.moveAsideCorrupt($0) }
    }

    private func hash(of data: Data?) -> String? {
        data.map { LinuxSHA256.hexDigest(of: $0) }
    }

    /// The reminders as loaded, loading on first ask. A corrupt file is moved aside (never read
    /// as empty and then overwritten by the next add); one that can't be moved aside is left
    /// alone and this process keeps nothing rather than overwrite it (`save` refuses then).
    private func loaded() -> [Stored] {
        if let stored { return stored }
        var loaded: [Stored] = []
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing:
            loadedHash = nil
        case .unreadable:
            // There but unreadable is not empty: saves refuse (below), and the
            // empty answer is not cached, so a repaired file is read next time.
            corruptUnmoved = true
            return []
        case let .data(data):
            if let decoded = try? JSONDecoder().decode([Stored].self, from: data) {
                loaded = decoded
                loadedHash = hash(of: data)
            } else if moveAside(file) == nil,
                      FileManager.default.fileExists(atPath: file.path) {
                corruptUnmoved = true
                return []
            } else {
                loadedHash = nil
            }
        }
        corruptUnmoved = false
        stored = loaded
        return loaded
    }

    /// The file is corrupt-and-unmoved or unreadable: saves refuse, so it is never overwritten.
    private var corruptUnmoved = false

    /// The file as it is now, where another process changed it since this one loaded it: the
    /// list is the file's again. With `lock` held, before a change is saved and before a read
    /// that must be current (`add`, `markFired`, `dueUnfired`, `all`).
    private func refreshLocked() {
        guard stored != nil else { return }
        let data: Data?
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing: data = nil
        case let .data(bytes): data = bytes
        case .unreadable:
            // Became unreadable under us: drop the cache so `loaded` re-reads
            // and blocks saves, rather than saving over what can't be read.
            stored = nil
            loadedHash = nil
            return
        }
        guard hash(of: data) != loadedHash else { return }
        stored = nil
        loadedHash = nil
        corruptUnmoved = false
        _ = loaded()
    }

    /// `entries` written, and only then kept in memory: false where the write failed (or a
    /// corrupt file stands unmoved), with memory and the file both as they were — so a caller
    /// never reports saved what isn't, and a later try starts from the truth.
    @discardableResult
    private func save(_ entries: [Stored]) -> Bool {
        guard !corruptUnmoved else {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: reminders not written: the store file is corrupt and couldn't be moved aside\n".utf8))
            return false
        }
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        do {
            LinuxPrivateFiles.ensurePrivateDirectory(file.deletingLastPathComponent())
            try Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        } catch {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: reminders couldn't be written: \(error.localizedDescription)\n".utf8))
            return false
        }
        stored = entries
        loadedHash = hash(of: data)
        return true
    }

    /// Keeps a confirmed draft; the stored reminder (with its new id) is returned, or nil where
    /// it couldn't be written — then nothing was kept, in memory or on disk. The whole
    /// read-modify-write holds the store's file lock, so the engine adding and the fire command
    /// marking in another process cannot interleave and drop each other's change.
    /// How long a fired (or long-past date-only) reminder is kept before `pruned` takes it
    /// out of the file: long enough that its record outlives any "did it fire?" question,
    /// bounded so the file the watcher re-reads and hashes every few seconds cannot grow
    /// for the life of the install.
    static let retention: TimeInterval = 30 * 24 * 60 * 60

    /// `entries` without the long-settled ones: fired more than `retention` ago, and
    /// date-only reminders whose day is more than `retention` past (they arm nothing, so
    /// nothing will ever fire or clear them). An unfired timed reminder is never pruned,
    /// however overdue: firing late is the watcher's job, not deletion's.
    static func pruned(_ entries: [Stored], now: Date) -> [Stored] {
        let cutoff = now.timeIntervalSince1970 - retention
        return entries.filter { entry in
            if let fired = entry.fired { return fired >= cutoff }
            if !entry.hasTime, entry.dueDate != .distantFuture {
                return entry.dueDate.timeIntervalSince1970 >= cutoff
            }
            return true
        }
    }

    /// The long-settled reminders taken out of the file (`pruned`), saved only where
    /// something actually went: the watcher's pass asks, so a store nobody adds to
    /// still shrinks. True where the file changed.
    @discardableResult
    public func prune(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return LinuxPrivateFiles.withFileLock(lockFile) {
            refreshLocked()
            let entries = loaded()
            let kept = Self.pruned(entries, now: now)
            guard kept.count != entries.count else { return false }
            return save(kept)
        }
    }

    @discardableResult
    public func addStored(_ draft: ReminderDraft, created: Date = Date()) -> Stored? {
        lock.lock()
        defer { lock.unlock() }
        return LinuxPrivateFiles.withFileLock(lockFile) {
            refreshLocked()
            let entry = Stored(draft: draft, id: UUID().uuidString, created: created)
            return save(Self.pruned(loaded(), now: created) + [entry]) ? entry : nil
        }
    }

    /// `addStored` for a caller that cannot act on failure: the reminder as it would be stored.
    /// Prefer `addStored` — this one cannot say whether it was kept.
    @discardableResult
    public func add(_ draft: ReminderDraft, created: Date = Date()) -> Stored {
        addStored(draft, created: created)
            ?? Stored(draft: draft, id: UUID().uuidString, created: created)
    }

    /// Every reminder kept, the soonest due first and those without a date last (then by title):
    /// the order the Mac's list of incomplete reminders is shown in.
    public func all() -> [Stored] {
        lock.lock()
        defer { lock.unlock() }
        refreshLocked()
        return loaded().sorted { ($0.dueDate, $0.title) < ($1.dueDate, $1.title) }
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        refreshLocked()
        return loaded().isEmpty
    }

    /// The one kept under `id`, as it stands.
    public func reminder(id: String) -> Stored? {
        lock.lock()
        defer { lock.unlock() }
        refreshLocked()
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

    /// The alarm for `id` fired at `when`: kept, so it never fires twice — claimed under the
    /// store's file lock, so the watcher and a systemd timer reaching it together fire it once
    /// between them. False when there is no such reminder, it had fired already, or the claim
    /// couldn't be written (then it has not fired, and a later pass may still fire it).
    @discardableResult
    public func markFired(id: String, at when: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return LinuxPrivateFiles.withFileLock(lockFile) {
            refreshLocked()
            var entries = loaded()
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].fired == nil else { return false }
            entries[index].fired = when.timeIntervalSince1970
            return save(entries)
        }
    }
}

/// Adding a reminder, as `SessionServices.addReminder` asks: stored first (that is what `@reminder`
/// promised), then announced, then its alarm armed. The notification and the arming are best-effort
/// and never turn a stored reminder into a failed one. The announcement stays generic either way
/// it is sent (`LinuxDesktopNotification`): the user has just seen the reminder confirmed in the
/// field, so the bubble only says it landed — the reminder's own words are for when it falls due
/// (`LinuxReminderScheduler.fire`).
public enum LinuxReminders {
    public static let sharedStore = LinuxReminderStore()

    public static func add(_ draft: ReminderDraft, to store: LinuxReminderStore = sharedStore,
                           notify: @Sendable (LinuxDesktopNotification.Content) -> Void = {
                               LinuxDesktopNotification.send($0)
                           },
                           arm: @Sendable (LinuxReminderStore.Stored) -> Void = { LinuxReminderScheduler.arm($0) }) {
        guard let stored = store.addStored(draft) else {
            // Not kept: no "saved" notification and no alarm for a reminder that isn't there.
            FileHandle.standardError.write(Data(
                "allinoneime-linux: a reminder couldn't be stored; not announced, not armed\n".utf8))
            notify(.init(title: "AllInOneIME", body: tr("提醒没能保存", "The reminder couldn't be saved")))
            return
        }
        notify(.init(title: "AllInOneIME", body: tr("提醒已保存", "Reminder saved")))
        arm(stored)
    }
}
