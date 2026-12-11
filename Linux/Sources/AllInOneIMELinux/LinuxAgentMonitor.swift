import AllInOneIMECore
import Foundation

/// `@agent` in the background on Linux: the counterpart of the Mac's `AgentMonitor`, with the same
/// semantics over the core's own pieces (`ClaudeAgents` for the protocol, `AgentWatch` for what is
/// watched, `AgentReplyCache` for the transcripts' ends) and Linux's own where the platforms differ:
/// the watch is kept in a JSON file in the data directory (0600, not UserDefaults), the polling is a
/// dispatch timer on a background queue (no main actor here), a finished or waiting task is announced
/// with a desktop notification (`LinuxDesktopNotification`: no notification centre to click
/// back through, so opening a task is `@tasks`' own doing, through the session's
/// `.openAgent`), and a task's process counts as running while its `/proc` entry stands. The
/// tasks being watched survive a restart of the engine, as the Mac's do.
public final class LinuxAgentMonitor: @unchecked Sendable {
    public static let shared = LinuxAgentMonitor()

    /// How often the tasks are looked at while any is running; the Mac's interval.
    public static let interval: TimeInterval = 8
    /// How many sessions `@tasks` lists; the Mac's count.
    public static let listed = 9

    private let file: URL
    private let notify: @Sendable (LinuxDesktopNotification.Content) -> Void
    private let queue = DispatchQueue(label: "AllInOneIME.agents", qos: .utility)
    private let lock = NSLock()
    private var watch: AgentWatch
    /// The newest sessions as last seen (by `@tasks`, or a look every few seconds), and their last
    /// replies as read so far: the end of each transcript only, read again only once it changed.
    private var seen: [AgentSession]?
    private var replies = AgentReplyCache()
    private var polling = false
    private var timer: DispatchSourceTimer?
    /// Looks in a row at which every task only waited for the user: then it looks less often (a
    /// minute, then five), until `@tasks` asks again — the Mac's back-off.
    private var waitingLooks = 0
    /// Polls in a row that failed (the CLI errored or timed out): the next look waits longer
    /// each time, and a failure never counts as a look at which tasks only waited.
    private var consecutiveFailures = 0
    /// Saves, one at a time and snapshot inside: an older save can never land after a newer one
    /// and put the watch back.
    private let saveLock = NSLock()
    /// Corrupt-and-unmoved or unreadable at load: saves refuse to overwrite it.
    private var saveBlocked = false

    public init(file: URL = CorePaths.dataDir.appendingPathComponent("agent-watch.json"),
                notify: @escaping @Sendable (LinuxDesktopNotification.Content) -> Void = {
                    LinuxDesktopNotification.send($0)
                },
                moveAside: (@Sendable (URL) -> URL?)? = nil) {
        self.file = file
        self.notify = notify
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing:
            watch = AgentWatch()
        case .unreadable:
            saveBlocked = true
            watch = AgentWatch()
        case let .data(data):
            if let decoded = try? JSONDecoder().decode(AgentWatch.self, from: data) {
                watch = decoded
            } else {
                // Corrupt is moved aside, not read as an empty watch the next save overwrites:
                // it holds the tasks' prompts. Where it can't be moved, saves refuse.
                if (moveAside ?? { LinuxPrivateFiles.moveAsideCorrupt($0) })(file) == nil, FileManager.default.fileExists(atPath: file.path) {
                    saveBlocked = true
                }
                watch = AgentWatch()
            }
        }
        // Tasks from before a restart are watched again, as the Mac's `setUp` sees to.
        schedule()
    }

    /// Where `claude` is, as the question sessions find it (`ClaudeSessionLinux.program`).
    private var claude: String { ClaudeSessionLinux.program(.claude)?.path ?? "claude" }

    /// The interval the next look is due after, as the Mac's monitor counts it. The lock is held.
    private var currentInterval: TimeInterval {
        Self.pollInterval(allWaiting: !watch.isEmpty && watch.allWaiting,
                          waitingLooks: waitingLooks, consecutiveFailures: consecutiveFailures)
    }

    /// How long until the next poll: the plain interval while tasks run; a minute, then five,
    /// while they only wait; and after failures a doubling wait (capped at five minutes) that a
    /// success resets — a broken CLI is not asked every eight seconds forever.
    static func pollInterval(allWaiting: Bool, waitingLooks: Int, consecutiveFailures: Int) -> TimeInterval {
        if consecutiveFailures > 0 {
            return min(300, interval * pow(2, Double(min(consecutiveFailures, 6))))
        }
        guard allWaiting else { return interval }
        return waitingLooks < 5 ? 60 : 300
    }

    /// Starts `prompt` in the background in the home folder; returns its id.
    public func start(_ prompt: String) async throws -> String {
        let output = try await Self.run(claude, ClaudeAgents.startArguments(prompt))
        guard let id = ClaudeAgents.startedID(in: output) else {
            throw LinuxAgentError.notStarted(String(output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
        }
        track(id: id, prompt: prompt)
        return id
    }

    /// Keeps a started task: on the watch, kept on disk, polling armed. `start` once Claude Code
    /// gave its id; internal so a test can keep one without a `claude` to start it with.
    func track(id: String, prompt: String) {
        lock.lock()
        watch.add(AgentWatch.Task(id: id, prompt: prompt))
        lock.unlock()
        save()
        schedule()
    }

    /// The tasks on the watch, as kept (a test reads a reloaded monitor's back).
    var watchedTasks: [AgentWatch.Task] {
        lock.lock()
        defer { lock.unlock() }
        return watch.tasks
    }

    /// The background sessions, newest first, with their last replies (the transcripts' ends, read
    /// off this monitor's threads).
    public func list() async throws -> [(session: AgentSession, reply: String?)] {
        lookOftenAgain()
        let output = try await Self.run(claude, ClaudeAgents.listArguments)
        let sessions = Self.newest(ClaudeAgents.sessions(from: Data(output.utf8)))
        let known = locked { replies.known }
        let read = await Task.detached(priority: .userInitiated) {
            AgentReplyCache.readChanged(sessions, known: known)
        }.value
        locked {
            replies.store(read)
            replies.keep(only: sessions)
            seen = sessions
        }
        return listed(sessions)
    }

    /// The list as last seen, with the replies read so far, at once (nothing run or read): what
    /// `@tasks` shows while it asks Claude Code again. Nil before the first look.
    public var lastListed: [(session: AgentSession, reply: String?)]? {
        lock.lock()
        defer { lock.unlock() }
        return seen.map(listedLocked)
    }

    private func listed(_ sessions: [AgentSession]) -> [(session: AgentSession, reply: String?)] {
        lock.lock()
        defer { lock.unlock() }
        return listedLocked(sessions)
    }

    /// `listed` with the lock held.
    private func listedLocked(_ sessions: [AgentSession]) -> [(session: AgentSession, reply: String?)] {
        let known = replies.replies
        return sessions.map { ($0, known[$0.sessionId]) }
    }

    /// The newest `listed` of `sessions`, newest first.
    public static func newest(_ sessions: [AgentSession]) -> [AgentSession] {
        Array(sessions.sorted { ($0.startedAt ?? 0) > ($1.startedAt ?? 0) }.prefix(listed))
    }

    /// Opens the session in a terminal, to read all of it and go on: joined while it runs, resumed
    /// once its process has exited (`ClaudeAgents.openArguments`; running here is a `/proc` entry,
    /// where the Mac asks the process table with `kill(pid, 0)`).
    public func open(_ id: String) {
        Task { [weak self] in
            guard let self else { return }
            let listed = try? await Self.run(claude, ClaudeAgents.listArguments)
            let sessions = listed.map { ClaudeAgents.sessions(from: Data($0.utf8)) } ?? []
            // The session named exactly (its short id, or its whole session id): a prefix that
            // happens to match another session must never open that one instead.
            if let session = Self.resolve(id: id, in: sessions) {
                let running = session.pid.map { Self.isClaudeProcess(pid: $0) } ?? false
                let (arguments, directory) = ClaudeAgents.openArguments(session, isRunning: running)
                do {
                    try LinuxTerminalLauncher.shared.launchCommand([claude] + arguments, directory: directory)
                } catch {
                    FileHandle.standardError.write(Data(
                        "allinoneime-linux: the agent session couldn't be opened in a terminal: \(error.localizedDescription)\n".utf8))
                }
            } else if listed == nil {
                // The list itself couldn't be had: the id as picked is handed to attach as it
                // stands, as before — there is no other session it could be mistaken for here.
                do {
                    try LinuxTerminalLauncher.shared.launchCommand([claude, "attach", id], directory: nil)
                } catch {
                    FileHandle.standardError.write(Data(
                        "allinoneime-linux: the agent session couldn't be opened in a terminal: \(error.localizedDescription)\n".utf8))
                }
            } else {
                FileHandle.standardError.write(Data(
                    "allinoneime-linux: the agent session to open is no longer listed; nothing opened\n".utf8))
            }
        }
    }

    /// The session `id` names exactly — its short id or its whole session id — or nil. A prefix
    /// of a session id is not a name: two sessions can share one, and the first of them is not
    /// the one that was picked.
    static func resolve(id: String, in sessions: [AgentSession]) -> AgentSession? {
        sessions.first { $0.shortID == id || $0.sessionId == id }
    }

    /// Whether `pid` is a Claude Code process now, by its `/proc` command line — a pid the
    /// session left behind may have been reused by anything since, and attaching to it (or
    /// counting the task as running) would be acting on a stranger's process.
    static func isClaudeProcess(pid: Int, procRoot: String = "/proc") -> Bool {
        guard pid > 0, let cmdline = try? Data(contentsOf: URL(fileURLWithPath: "\(procRoot)/\(pid)/cmdline"))
        else { return false }
        let arguments = cmdline.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard let program = arguments.first else { return false }
        // The program itself, or an interpreter running it (`node /path/claude …`,
        // how an npm-installed Claude Code starts) — never any later argument:
        // `vim ~/notes/claude` is an editor with a file open, not a session, and
        // a reused pid must not be attached to on that evidence.
        if (program as NSString).lastPathComponent == "claude" { return true }
        let interpreters: Set<String> = ["node", "nodejs", "bun", "deno"]
        guard interpreters.contains((program as NSString).lastPathComponent),
              arguments.count > 1 else { return false }
        return (arguments[1] as NSString).lastPathComponent == "claude"
    }

    /// The state under its lock, in one call: the monitor's async work (`list`, a poll) goes through
    /// here because a lock may not be taken across an await.
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func schedule() {
        lock.lock()
        guard timer == nil, !watch.isEmpty else { lock.unlock(); return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + currentInterval)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            lock.lock()
            let fired = timer
            timer = nil
            lock.unlock()
            fired?.cancel()
            poll()
        }
        timer = source
        lock.unlock()
        source.resume()
    }

    /// Someone looks at the tasks: every few seconds again.
    private func lookOftenAgain() {
        lock.lock()
        guard waitingLooks > 0 || consecutiveFailures > 0 else { lock.unlock(); return }
        waitingLooks = 0
        consecutiveFailures = 0
        let old = timer
        timer = nil
        lock.unlock()
        old?.cancel()
        schedule()
    }

    private func poll() {
        lock.lock()
        guard !polling, !watch.isEmpty else { lock.unlock(); return }
        polling = true
        lock.unlock()
        Task { [weak self] in
            guard let self else { return }
            let output = try? await Self.run(claude, ClaudeAgents.listArguments)
            locked {
                polling = false
                if output == nil {
                    // A failed look is not a look at which tasks only waited: it backs off on
                    // its own count and leaves the waiting count as it was.
                    consecutiveFailures += 1
                } else {
                    consecutiveFailures = 0
                    waitingLooks = watch.allWaiting ? waitingLooks + 1 : 0
                }
            }
            defer { schedule() }
            guard let output else { return }
            let sessions = ClaudeAgents.sessions(from: Data(output.utf8))
            let events = locked { () -> [AgentWatch.Event] in
                seen = Self.newest(sessions)  // what `@tasks` shows at once next
                return watch.update(with: sessions)
            }
            for event in events { await announce(event) }
            save()
        }
    }

    /// A task done, or waiting for the user: a desktop notification, as the Mac's monitor posts its
    /// own — a bubble only (no click comes back on Linux), so where the Mac's body says to click,
    /// this one says where to go on (`@tasks`). A done task's last reply is read off this task's
    /// threads, as the Mac reads it detached, before the bubble is sent.
    private func announce(_ event: AgentWatch.Event) async {
        var reply: String?
        if case let .done(_, session) = event {
            reply = await Task.detached {
                ClaudeAgents.lastReply(sessionId: session.sessionId, cwd: session.cwd)
            }.value
        }
        notify(Self.notification(for: event, reply: reply))
    }

    /// What the bubble says: the Mac's information and no more — the session's name (the prompt
    /// it was started with, where Claude Code hasn't named it) in the title, cut to the Mac's
    /// 120, and a done task's last reply cut to its 240 — carried over D-Bus, where none of it
    /// enters a process's argv. The fallback words are the generic ones this monitor sent
    /// before the D-Bus send existed, for the tool whose argv every local user can read.
    static func notification(for event: AgentWatch.Event, reply: String?) -> LinuxDesktopNotification.Content {
        switch event {
        case let .done(task, session):
            let title = tr("Claude 完成了：", "Claude is done: ") + (session.name ?? task.prompt)
            return .init(title: String(title.prefix(120)),
                         body: reply.map { String($0.prefix(240)) }
                             ?? tr("在 @tasks 里查看", "See it under @tasks"),
                         fallbackTitle: tr("Claude 完成了", "Claude is done"),
                         fallbackBody: tr("在 @tasks 里查看", "See it under @tasks"))
        case let .needsYou(task, session):
            let title = tr("Claude 在等你：", "Claude needs you: ") + (session.name ?? task.prompt)
            let body = tr("在 @tasks 里打开它，在终端里继续", "Open it under @tasks to go on in a terminal")
            return .init(title: String(title.prefix(120)), body: body,
                         fallbackTitle: tr("Claude 在等你", "Claude needs you"), fallbackBody: body)
        }
    }

    private func save() {
        saveLock.lock()
        defer { saveLock.unlock() }
        guard !locked({ saveBlocked }) else {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: agent watch not written: its file is corrupt or unreadable and couldn't be moved aside\n".utf8))
            return
        }
        let current = locked { watch }
        guard let data = try? JSONEncoder().encode(current) else { return }
        LinuxPrivateFiles.ensurePrivateDirectory(file.deletingLastPathComponent())
        do {
            try Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        } catch {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: agent watch couldn't be written: \(error.localizedDescription)\n".utf8))
        }
    }

    /// Why a background start or list didn't happen; the Mac's `AgentMonitor.AgentError`, worded the
    /// same.
    public enum LinuxAgentError: Error, LocalizedError {
        case notStarted(String)
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case let .notStarted(output):
                return tr("Claude Code 没能在后台开始：", "Claude Code didn't start in the background: ") + output
            case let .failed(message): return message
            }
        }
    }

    /// Runs `claude` in the home folder (a folder it trusts) with the login shell's PATH; its output.
    /// Its end is told by its termination handler (`ProcessOutput`), never `waitUntilExit` — the
    /// Mac's monitor's note, and the reason the core runs every program this way.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                guard let url = CommandRunner.resolve(executable, path: LinuxShellEnvironment.path) else {
                    continuation.resume(throwing: LinuxAgentError.failed(tr("找不到 claude 命令", "The claude command isn't installed")))
                    return
                }
                let result: ProcessOutput.Result
                do {
                    // With what Claude Code needs in its environment (its config dir, its
                    // provider variables), as the question sessions are started — a monitor
                    // without them lists another installation's sessions, or none.
                    result = try ProcessOutput.run(
                        url, arguments,
                        environment: LinuxShellEnvironment.current(
                            with: SessionAgent.claude.environmentVariables),
                        directory: CorePaths.home, timeout: timeout)
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let text = String(decoding: result.output, as: UTF8.self)
                guard result.status == 0 else {
                    let message = String(decoding: result.errors.isEmpty ? result.output : result.errors, as: UTF8.self)
                    continuation.resume(throwing: LinuxAgentError.failed(String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))))
                    return
                }
                continuation.resume(returning: text)
            }
        }
    }
}
