import AllInOneIMECore
import Foundation

/// The due-time alarm for `@reminder`'s store (`LinuxReminderStore`): what makes a stored reminder's
/// notification fire when its time comes. There is no system service to hand it to, so the shell keeps
/// two ways, and says which is live:
///
/// - **A systemd user timer per reminder**, where a systemd user manager runs (the usual desktop):
///   `arm` writes the `.timer`/`.service` pair under the user's systemd folder
///   (`$XDG_CONFIG_HOME/systemd/user`, default `~/.config/systemd/user`), then — in order, each
///   waited for, on a queue of its own — `daemon-reload` and `enable --now`. At the time, systemd
///   runs the service, which is this shell's own fire command (`allinoneime-config remind-fire
///   <id>`, found beside this process's own executable, not at a fixed prefix). A fired reminder's
///   units are disabled and removed, and a sweep takes down units whose reminder is gone.
/// - **The shell's watcher**, where no user manager answers (a session without systemd, this round's
///   test VM): `allinoneime-config reminder-daemon`, autostarted with the session (the install's
///   `/etc/xdg/autostart/allinoneime-reminders.desktop`), which reads the store every few seconds and
///   fires what is due (`fireDue`). It is a process of the shell's, started by the session — nothing
///   fires while no session runs, where the timer's would (at the next login, `Persistent`).
///
/// Firing is the same either way (`fire`): the reminder is claimed in the store first, under the
/// store's cross-process lock — so the watcher and a timer reaching it together fire it once
/// between them — and then its notification is raised. The watcher itself is a singleton (a lock
/// beside the store), however many autostarts ask for it. A reminder with a date but no time arms
/// nothing: it has no moment to fire at.
public final class LinuxReminderScheduler: @unchecked Sendable {
    /// The scheduler over the shared store, as `LinuxReminders.add` arms through it.
    public static let shared = LinuxReminderScheduler()

    private let store: LinuxReminderStore
    private let systemdDir: URL
    private let systemdAvailable: @Sendable () -> Bool
    private let toolPath: String
    private let notify: @Sendable (LinuxDesktopNotification.Content) -> Void
    /// A test's stand-in for `systemctl --user` (its answer is the exit status's success); nil runs the real one.
    private let systemctl: (@Sendable ([String]) -> Bool)?
    /// The systemctl calls, in order, each waited for: a `daemon-reload` must have landed before
    /// the `enable` that names the new unit, and neither may hold the engine's thread.
    private let systemctlQueue = DispatchQueue(label: "allinoneime.reminder-systemctl", qos: .utility)
    /// When the watcher's pass last pruned the store: pruning re-reads the file, so
    /// the 5-second pass asks at most hourly (adding and firing prune as they go).
    private var lastPrune: Date?
    private let pruneLock = NSLock()

    /// A scheduler over `store`. The seams (the systemd directory, whether a user manager answers, the
    /// fire command's path, the notification, `systemctl` itself) are a test's to stand in for; the
    /// desktop's are the real ones.
    public init(store: LinuxReminderStore = LinuxReminders.sharedStore,
                systemdDir: URL = LinuxReminderScheduler.defaultSystemdDir(),
                systemdAvailable: @escaping @Sendable () -> Bool = { LinuxReminderScheduler.userManagerAnswers() },
                toolPath: String = LinuxReminderScheduler.defaultToolPath(),
                notify: @escaping @Sendable (LinuxDesktopNotification.Content) -> Void = {
                    LinuxDesktopNotification.send($0)
                },
                systemctl: (@Sendable ([String]) -> Bool)? = nil) {
        self.store = store
        self.systemdDir = systemdDir
        self.systemdAvailable = systemdAvailable
        self.toolPath = toolPath
        self.notify = notify
        self.systemctl = systemctl
    }

    /// Arming, as adding a reminder asks (`LinuxReminders.add`): the static way onto `shared`.
    public static func arm(_ stored: LinuxReminderStore.Stored) {
        shared.arm(stored)
    }

    /// Whether a systemd user manager answers on this session: its runtime directory is there. (Asked
    /// of the filesystem, not by starting `systemctl`: arming happens on the engine's thread, and no
    /// key waits for a process.)
    public static func userManagerAnswers(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let runtime = environment["XDG_RUNTIME_DIR"], !runtime.isEmpty else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: (runtime as NSString).appendingPathComponent("systemd"),
                                              isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The user's systemd folder: `$XDG_CONFIG_HOME/systemd/user` where the session names a
    /// config home, else `~/.config/systemd/user`.
    public static func defaultSystemdDir(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        if let config = environment["XDG_CONFIG_HOME"], config.hasPrefix("/") {
            return URL(fileURLWithPath: config, isDirectory: true)
                .appendingPathComponent("systemd/user", isDirectory: true)
        }
        return home.appendingPathComponent(".config/systemd/user", isDirectory: true)
    }

    /// The fire command's path: `allinoneime-config` beside this process's own executable (the
    /// engine and the config tool are installed together, at whatever prefix), falling back to
    /// the usual libexec only where the executable can't be named.
    public static func defaultToolPath(executable: String? = nil) -> String {
        let own = executable
            ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"))
        if let own, own.hasPrefix("/") {
            return (own as NSString).deletingLastPathComponent + "/allinoneime-config"
        }
        return "/usr/libexec/allinoneime-config"
    }

    /// The watcher daemon's singleton lock, beside the store: the handle to hold for the
    /// daemon's life, or nil where another watcher already holds it.
    public func acquireDaemonLock() -> FileHandle? {
        LinuxPrivateFiles.tryLock(store.fileURL.deletingLastPathComponent()
            .appendingPathComponent("reminder-daemon.lock"))
    }

    /// Arms `stored`'s alarm: its systemd timer, where a user manager runs; nothing to arm where the
    /// watcher runs (it reads the store itself). Best-effort, as the creation notification is: a failed
    /// write is logged, and the stored reminder stands either way.
    public func arm(_ stored: LinuxReminderStore.Stored) {
        guard stored.hasTime, let date = stored.date else { return }
        guard Self.isValidID(stored.id) else {
            log("a reminder with an unusable id wasn't armed")
            return
        }
        // Writing the units is file work and arming is asked on the engine's
        // thread: the whole arm — write, reload, enable, cleanup — runs in
        // order on the scheduler's queue, so no key waits for it and two arms
        // cannot interleave their systemctl calls.
        systemctlQueue.async { [self] in _ = armOnQueue(stored, date: date) }
    }

    /// True once the reminder's timer is enabled; false where it isn't (no user manager, a unit
    /// that couldn't be written, a failed reload or enable), which leaves the reminder to the watcher.
    @discardableResult
    private func armOnQueue(_ stored: LinuxReminderStore.Stored, date: Double) -> Bool {
        guard systemdAvailable() else { return false }
        do {
            try FileManager.default.createDirectory(at: systemdDir, withIntermediateDirectories: true)
            try unitFiles(for: stored, due: Date(timeIntervalSince1970: date))
                .forEach { name, text in
                    try text.write(to: systemdDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
        } catch {
            log("the systemd timer for a reminder couldn't be written: \(error.localizedDescription)")
            return false
        }
        let timer = timerName(for: stored.id)
        // In order, each waited for and its answer checked: enabling a unit systemd hasn't
        // reloaded yet fails, and a failure is logged, not assumed away. The watcher still
        // covers a reminder whose timer couldn't be enabled (the claim is atomic either way).
        guard runSystemctlAndWait(["daemon-reload"]) else {
            log("systemctl daemon-reload failed; a reminder's timer wasn't enabled")
            return false
        }
        let enabled = runSystemctlAndWait(["enable", "--now", timer])
        if !enabled {
            log("systemctl couldn't enable a reminder's timer")
        }
        cleanupUnits()
        return enabled
    }

    /// Units whose reminder is gone or already fired, taken down: the timer disabled, the pair
    /// removed, systemd reloaded. A unit this shell didn't write (another name) is left alone.
    public func cleanupUnits() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: systemdDir.path) else { return }
        var removed = false
        for name in names where name.hasPrefix("allinoneime-reminder-") && name.hasSuffix(".timer") {
            let stem = String(name.dropLast(".timer".count))
            let id = String(stem.dropFirst("allinoneime-reminder-".count))
            let stored = store.reminder(id: id)
            guard stored == nil || stored?.fired != nil else { continue }
            if systemdAvailable() { _ = runSystemctlAndWait(["disable", "--now", name]) }
            for suffix in [".timer", ".service"] {
                try? fm.removeItem(at: systemdDir.appendingPathComponent(stem + suffix))
            }
            removed = true
        }
        if removed, systemdAvailable() { _ = runSystemctlAndWait(["daemon-reload"]) }
    }

    /// The `.service` and `.timer` for one reminder, by file name: the service is the fire command; the
    /// timer fires it at the due time (the session's local time, as the user said it) and, missed while
    /// logged out, at the next login.
    /// A reminder id as this shell mints it (a UUID). A stored id of any other shape — a
    /// hand-edited file's `../../x`, a newline, a unit directive — never reaches a file name,
    /// an `ExecStart` line or a `systemctl` argument.
    static func isValidID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    /// The unit-name stem for `id`: the id itself when it is a UUID, else a digest of it, so
    /// even a corrupt store's id names a harmless unit.
    static func unitStem(for id: String) -> String {
        isValidID(id) ? "allinoneime-reminder-\(id)"
            : "allinoneime-reminder-\(LinuxSHA256.hexDigest(of: Data(id.utf8)).prefix(32))"
    }
    /// `text` as one `ExecStart` word, systemd's quoting: double quotes around it, with `\`,
    /// `"`, `%` (the specifier introducer) and every control character escaped inside — a
    /// newline left raw would end the line and start a directive of the id's choosing.
    static func execWord(_ text: String) -> String {
        var word = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": word += "\\\\"
            case "\"": word += "\\\""
            case "%": word += "%%"
            case "\n": word += "\\n"
            case "\r": word += "\\r"
            case "\t": word += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7f {
                    word += String(format: "\\x%02x", scalar.value)
                } else {
                    word.unicodeScalars.append(scalar)
                }
            }
        }
        return word + "\""
    }

    public func unitFiles(for stored: LinuxReminderStore.Stored, due: Date) -> [(name: String, text: String)] {
        let base = Self.unitStem(for: stored.id)
        let service = """
            [Unit]
            Description=AllInOneIME reminder

            [Service]
            Type=oneshot
            ExecStart=\(Self.execWord(toolPath)) remind-fire \(Self.execWord(stored.id))

            """
        let timer = """
            [Unit]
            Description=AllInOneIME reminder

            [Timer]
            OnCalendar=\(Self.calendarStamp(due))
            Persistent=true
            Unit=\(base).service

            [Install]
            WantedBy=timers.target

            """
        return [(base + ".service", service), (base + ".timer", timer)]
    }

    private func timerName(for id: String) -> String { Self.unitStem(for: id) + ".timer" }

    /// `date` as a systemd `OnCalendar` stamp, in the local time the user said the time in.
    /// It is a wall-clock stamp with no offset, deliberately: systemd reads it in
    /// the machine's local timezone at fire time, so a timezone change after
    /// arming moves the absolute moment with the wall clock (the reminder was
    /// said as a local time), and a stamp inside a DST gap or repeated hour is
    /// resolved by systemd's calendar rules rather than naming an instant. The
    /// watcher's path keeps the stored absolute date and fires on that; where
    /// both run, the atomic claim means whichever reaches it first fires it.
    static func calendarStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// One `systemctl --user` call, waited for (bounded) on the caller's thread — the
    /// scheduler's own queue, or a cleanup — with its exit status as the answer.
    @discardableResult
    func runSystemctlAndWait(_ arguments: [String], timeout: TimeInterval = 15) -> Bool {
        if let systemctl { return systemctl(arguments) }
        guard let tool = CommandRunner.resolve("systemctl", path: LinuxShellEnvironment.path) else {
            return false
        }
        do {
            let result = try ProcessOutput.run(tool, ["--user"] + arguments,
                                               environment: LinuxShellEnvironment.current(with: []),
                                               directory: nil, timeout: timeout)
            return result.status == 0
        } catch {
            return false
        }
    }

    /// Fires the alarm for `id`: marked fired in the store first (so it never fires twice), then the
    /// notification. The order is the trade: a crash between the mark and the
    /// notification loses that one notification, where notifying first could
    /// repeat it on every watcher pass until a mark landed. Never-twice wins;
    /// the reminder itself stays in the store either way. False when there is
    /// no such reminder, it had no time, or it had fired already — the fire
    /// command's answer, and the watcher's per reminder.
    @discardableResult
    public func fire(id: String, now: Date = Date()) -> Bool {
        guard let stored = store.reminder(id: id), stored.fired == nil, stored.hasTime else { return false }
        guard store.markFired(id: id, at: now) else { return false }
        notify(Self.dueNotification(for: stored))
        // Its timer has done its work: taken down off this thread, so no unit outlives its
        // reminder (and a Persistent timer can't fire it again at the next login).
        systemctlQueue.async { [self] in cleanupUnits() }
        return true
    }

    /// What a due reminder's notification says: the reminder's own words as the title, over
    /// D-Bus, where they never enter a process's argv — and, where no notification server
    /// answers and the fallback tool's argv is the only way, the generic words it carried
    /// before the D-Bus send existed.
    static func dueNotification(for stored: LinuxReminderStore.Stored) -> LinuxDesktopNotification.Content {
        let due = tr("提醒时间到了", "Reminder due")
        return .init(title: stored.title, body: due, fallbackTitle: "AllInOneIME", fallbackBody: due)
    }

    /// `fire` as the one-shot `remind-fire` command runs it: the units are cleaned up
    /// synchronously before the process exits — the async cleanup `fire` queues would
    /// never run in a process that ends right after, and the stale `Persistent` timer
    /// would re-fire a no-op at every login. Cleanup runs even where nothing fired
    /// (already fired, gone): that stale timer is exactly the one to take down.
    @discardableResult
    public func fireOneShot(id: String, now: Date = Date()) -> Bool {
        let fired = fire(id: id, now: now)
        // Wait out the async cleanup `fire` queued (and any arm still in flight),
        // then sweep on this thread: one-shot, so waiting is the point.
        systemctlQueue.sync {}
        cleanupUnits()
        store.prune(now: now)
        return fired
    }

    /// Every pending timed reminder armed on systemd, waited for: what the watcher
    /// daemon does before standing down where a user manager answers (`reminderDaemon`)
    /// — reminders added in a session without one have no timers yet, and standing
    /// down without arming them would leave them to nobody. A reminder already due is
    /// fired here instead: a new timer whose `OnCalendar` time has passed never elapses,
    /// `Persistent` or not, so arming it would leave it to nobody too. True where a user
    /// manager answers and every pending reminder got its timer (the daemon then exits);
    /// false where the watcher must stay — no user manager, or an arm that failed.
    @discardableResult
    public func armAllPendingAndWait(now: Date = Date()) -> Bool {
        guard systemdAvailable() else { return false }
        fireDue(now: now)
        let pending = store.all().filter { $0.fired == nil && $0.hasTime && $0.date != nil }
        var allArmed = true
        systemctlQueue.sync {
            for stored in pending {
                // An id `arm` would refuse gets no timer here either: it stays the watcher's.
                guard Self.isValidID(stored.id) else { allArmed = false; continue }
                if let date = stored.date, !armOnQueue(stored, date: date) { allArmed = false }
            }
            cleanupUnits()
        }
        // What fell due while the timers were being armed (each arm waits on systemctl) got a
        // timer already past, which never elapses: fired now. The claim is atomic, so a timer
        // that did elapse can't fire it twice.
        fireDue(now: Date())
        store.prune(now: now)
        return allArmed
    }

    /// Every alarm whose time has come, fired: the watcher's pass. What fired, soonest first.
    @discardableResult
    public func fireDue(now: Date = Date()) -> [LinuxReminderStore.Stored] {
        let fired = store.dueUnfired(now: now).filter { fire(id: $0.id, now: now) }
        pruneLock.lock()
        let due = lastPrune.map { now.timeIntervalSince($0) >= 3600 } ?? true
        if due { lastPrune = now }
        pruneLock.unlock()
        if due { store.prune(now: now) }
        return fired
    }

    private func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: reminders: \(what)\n".utf8))
    }
}
