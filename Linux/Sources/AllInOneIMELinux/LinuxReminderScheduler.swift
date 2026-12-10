import AllInOneIMECore
import Foundation

/// The due-time alarm for `@reminder`'s store (`LinuxReminderStore`): what makes a stored reminder's
/// notification fire when its time comes. There is no system service to hand it to, so the shell keeps
/// two ways, and says which is live:
///
/// - **A systemd user timer per reminder**, where a systemd user manager runs (the usual desktop):
///   `arm` writes the `.timer`/`.service` pair under `~/.config/systemd/user` and enables the timer;
///   at the time, systemd runs the service, which is this shell's own fire command
///   (`allinoneime-config remind-fire <id>`). The files stay if the tool goes: a timer for a reminder
///   that was deleted fires a command that finds nothing and does nothing.
/// - **The shell's watcher**, where no user manager answers (a session without systemd, this round's
///   test VM): `allinoneime-config reminder-daemon`, autostarted with the session (the install's
///   `/etc/xdg/autostart/allinoneime-reminders.desktop`), which reads the store every few seconds and
///   fires what is due (`fireDue`). It is a process of the shell's, started by the session — nothing
///   fires while no session runs, where the timer's would (at the next login, `Persistent`).
///
/// Firing is the same either way (`fire`): the reminder is marked fired in the store first — so it
/// never fires twice, whichever way reaches it second — and then its notification is raised. A
/// reminder with a date but no time arms nothing: it has no moment to fire at.
public final class LinuxReminderScheduler: @unchecked Sendable {
    /// The scheduler over the shared store, as `LinuxReminders.add` arms through it.
    public static let shared = LinuxReminderScheduler()

    private let store: LinuxReminderStore
    private let systemdDir: URL
    private let systemdAvailable: @Sendable () -> Bool
    private let toolPath: String
    private let notify: @Sendable (String, String) -> Void

    /// A scheduler over `store`. The seams (the systemd directory, whether a user manager answers, the
    /// fire command's path, the notification) are a test's to stand in for; the desktop's are the real
    /// ones.
    public init(store: LinuxReminderStore = LinuxReminders.sharedStore,
                systemdDir: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".config/systemd/user", isDirectory: true),
                systemdAvailable: @escaping @Sendable () -> Bool = { LinuxReminderScheduler.userManagerAnswers() },
                toolPath: String = "/usr/libexec/allinoneime-config",
                notify: @escaping @Sendable (String, String) -> Void = { LinuxDesktopNotification.send(title: $0, body: $1) }) {
        self.store = store
        self.systemdDir = systemdDir
        self.systemdAvailable = systemdAvailable
        self.toolPath = toolPath
        self.notify = notify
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

    /// Arms `stored`'s alarm: its systemd timer, where a user manager runs; nothing to arm where the
    /// watcher runs (it reads the store itself). Best-effort, as the creation notification is: a failed
    /// write is logged, and the stored reminder stands either way.
    public func arm(_ stored: LinuxReminderStore.Stored) {
        guard stored.hasTime, let date = stored.date else { return }
        guard systemdAvailable() else { return }
        do {
            try FileManager.default.createDirectory(at: systemdDir, withIntermediateDirectories: true)
            try unitFiles(for: stored, due: Date(timeIntervalSince1970: date))
                .forEach { name, text in
                    try text.write(to: systemdDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
        } catch {
            log("the systemd timer for a reminder couldn't be written: \(error.localizedDescription)")
            return
        }
        runSystemctl(["daemon-reload"])
        runSystemctl(["enable", "--now", timerName(for: stored.id)])
    }

    /// The `.service` and `.timer` for one reminder, by file name: the service is the fire command; the
    /// timer fires it at the due time (the session's local time, as the user said it) and, missed while
    /// logged out, at the next login.
    public func unitFiles(for stored: LinuxReminderStore.Stored, due: Date) -> [(name: String, text: String)] {
        let base = "allinoneime-reminder-\(stored.id)"
        let service = """
            [Unit]
            Description=AllInOneIME reminder \(stored.id)

            [Service]
            Type=oneshot
            ExecStart=\(toolPath) remind-fire \(stored.id)

            """
        let timer = """
            [Unit]
            Description=AllInOneIME reminder \(stored.id)

            [Timer]
            OnCalendar=\(Self.calendarStamp(due))
            Persistent=true
            Unit=\(base).service

            [Install]
            WantedBy=timers.target

            """
        return [(base + ".service", service), (base + ".timer", timer)]
    }

    private func timerName(for id: String) -> String { "allinoneime-reminder-\(id).timer" }

    /// `date` as a systemd `OnCalendar` stamp, in the local time the user said the time in.
    static func calendarStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private func runSystemctl(_ arguments: [String]) {
        guard let tool = CommandRunner.resolve("systemctl", path: LinuxShellEnvironment.path) else { return }
        let launcher = Platform.current.processes
        guard launcher.canLaunch else { return }
        let spec = LaunchSpec(executable: tool, arguments: ["--user"] + arguments,
                              standardInput: .null, standardOutput: .null, standardError: .null)
        _ = try? launcher.launch(spec)
    }

    /// Fires the alarm for `id`: marked fired in the store first (so it never fires twice), then the
    /// notification. False when there is no such reminder, it had no time, or it had fired already —
    /// the fire command's answer, and the watcher's per reminder.
    @discardableResult
    public func fire(id: String, now: Date = Date()) -> Bool {
        guard let stored = store.reminder(id: id), stored.fired == nil, stored.hasTime else { return false }
        guard store.markFired(id: id, at: now) else { return false }
        notify("AllInOneIME", stored.title)
        return true
    }

    /// Every alarm whose time has come, fired: the watcher's pass. What fired, soonest first.
    @discardableResult
    public func fireDue(now: Date = Date()) -> [LinuxReminderStore.Stored] {
        store.dueUnfired(now: now).filter { fire(id: $0.id, now: now) }
    }

    private func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: reminders: \(what)\n".utf8))
    }
}
