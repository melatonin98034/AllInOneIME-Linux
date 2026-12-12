import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Opening the settings window from the engine (`SessionOutput.openSettings`, `@settings`): the
/// window is its own program (`allinoneime-settings`, installed beside the engine), started
/// detached — the engine never waits for it. The place the session names maps to the window's
/// page: the week's stats to its Week page, `@translate`'s languages to its AI page; no place
/// opens it where it last was, as the Mac's does.
///
/// One window at a time: a second ask while one is running brings no second window (the window
/// holds no state worth two of, and two saves racing one config file is how a setting is
/// lost) — the second launch asks the open one to present itself, on the page named. The
/// running child is remembered and reaped by a watcher thread; asking again after
/// it closed starts a fresh one. A start that fails is reported (the return, and the log),
/// never swallowed.
public enum LinuxSettingsWindow {
    private static let runningBox = LockedBox<[String: Process]>([:])

    @discardableResult
    public static func open(_ place: SettingsPlace?) -> Bool {
        let page: String?
        switch place {
        case .weekStats: page = "week"
        case .translationLanguages: page = "ai"
        case nil: page = nil
        }
        var arguments: [String] = []
        if let page { arguments = ["--page", page] }
        return spawn(arguments: arguments)
    }

    /// The first-run window (`allinoneime-firstrun`, beside the settings program): the Mac's four
    /// steps — add the input source, permissions, connect an AI, try typing. Shown by the settings
    /// window the first time it opens, and from its About page after.
    @discardableResult
    public static func openFirstRun() -> Bool {
        spawn(program: "allinoneime-firstrun", arguments: [])
    }

    @discardableResult
    private static func spawn(program: String = "allinoneime-settings", arguments: [String]) -> Bool {
        // Already running: for the settings window the ask still goes
        // through a second launch, which finds the window open, asks
        // it to present itself on the page named (its single-instance
        // request), and exits — answering true here instead left
        // `@stats` looking at whatever page the open window stood on,
        // unraised. The second launch isn't recorded: the window
        // tracked is still the first. The first-run window has no
        // such channel; already open is its answer.
        if let running = runningBox.withLock({ $0[program] }), running.isRunning {
            guard program == "allinoneime-settings" else { return true }
            return launch(program: program, arguments: arguments, record: false)
        }
        return launch(program: program, arguments: arguments, record: true)
    }

    private static func launch(program: String, arguments: [String], record: Bool) -> Bool {
        guard let path = programPath(program) else {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: \(program) wasn't found beside the engine or in /usr/libexec\n".utf8))
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        // The window starts from the user's home, never from this process's
        // working directory: the engine inherits the IBus daemon's, which
        // can be a folder the user cannot enter (wherever the daemon was
        // launched from, or one since deleted), and Foundation's
        // `Process.run` then refuses the start outright — "Permission
        // denied" for a program that launches fine by hand, which is how
        // `@settings` and stats failed in round 18 while the manual
        // launch worked. The window needs no particular folder.
        process.currentDirectoryURL = Self.spawnDirectory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: \(program) couldn't be started: \(error.localizedDescription)\n".utf8))
            return false
        }
        if record { runningBox.withLock { $0[program] = process } }
        // Reaped off the caller's thread, so the child never lingers as a zombie and the
        // next ask can tell a closed window from an open one.
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            runningBox.withLock { if $0[program] === process { $0[program] = nil } }
        }
        return true
    }

    /// The folder the window starts in: the user's home where it can be
    /// entered, else the root folder, which always can.
    static var spawnDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return FileManager.default.isExecutableFile(atPath: home.path)
            ? home : URL(fileURLWithPath: "/")
    }

    /// Where `program` is: beside this process first — `/proc/self/exe` resolved through its
    /// symlinks (the engine is commonly reached through one, and the unresolved path's folder
    /// is the link's, not the install's, which is how this used to fall through to
    /// `/usr/libexec` always) — then `/usr/libexec`, then the PATH. Nil where none holds an
    /// executable of that name.
    static func programPath(_ program: String,
                            executablePath: String? = resolvedSelfPath(),
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        var candidates: [String] = []
        if let executablePath {
            candidates.append((executablePath as NSString).deletingLastPathComponent + "/" + program)
        }
        candidates.append("/usr/libexec/" + program)
        candidates.append("/usr/local/libexec/" + program)
        for folder in (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        where folder.hasPrefix("/") {
            candidates.append(folder + "/" + program)
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// This process's executable with symlinks resolved (`/proc/self/exe` read as a link,
    /// then canonicalized), or nil where it can't be read.
    static func resolvedSelfPath() -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = readlink("/proc/self/exe", &buffer, buffer.count - 1)
        guard count > 0 else { return nil }
        let path = String(cString: buffer)
        // A deleted-but-running binary reads back with " (deleted)" appended; its folder is
        // still where its siblings were installed.
        let cleaned = path.hasSuffix(" (deleted)") ? String(path.dropLast(" (deleted)".count)) : path
        return (cleaned as NSString).resolvingSymlinksInPath
    }
}
