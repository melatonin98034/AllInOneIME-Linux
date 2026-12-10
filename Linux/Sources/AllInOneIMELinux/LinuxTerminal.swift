import AllInOneIMECore
import Foundation

/// `@agent` (and a custom `terminal` command) on Linux: the agent's arguments
/// (`AgentKind.terminalArguments`) with the prompt as the last argument, run in a terminal window —
/// the counterpart of the Mac's `TerminalLauncher`, differing where the platforms do. There is no one
/// Linux terminal, so the launcher walks the usual candidates in a fixed order (the user's own choice
/// first), and starts the first one installed. Every terminal is handed a login shell running the
/// command, so the agent is found the way the user's own shell finds it; the shell line ends with
/// `exec bash`, so when the agent exits the window stays open on a shell instead of vanishing with
/// what it printed — the terminals that can hold a window open themselves (`--hold` and friends) are
/// told to as well.
///
/// The Mac writes the prompt to a private file its script reads, so the prompt is never part of a
/// shell command; here the prompt is one argument among the agent's, and the whole line is built by
/// quoting every argument as one shell word (`shellQuote`), which keeps any prompt — quotes, `$`,
/// backticks — inert data for the shell, never syntax.
public struct LinuxTerminalLauncher: Sendable {
    /// Finds a program by name (or path) on the search path; injectable, for the tests.
    public typealias Find = @Sendable (String) -> URL?
    /// Starts the chosen terminal with its arguments; injectable, for the tests.
    public typealias Launch = @Sendable (URL, [String]) throws -> Void

    public var environment: [String: String]
    public var find: Find
    public var launch: Launch

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                find: @escaping Find = { CommandRunner.resolve($0, path: LinuxShellEnvironment.path) },
                launch: @escaping Launch = LinuxTerminalLauncher.launchProcess) {
        self.environment = environment
        self.find = find
        self.launch = launch
    }

    public static let shared = LinuxTerminalLauncher()

    /// The candidates after the user's own `$TERMINAL`, in the order they are tried: the desktop
    /// environments' own first, then the common standalone ones, `xterm` last (it is everywhere).
    public static let candidates = ["xdg-terminal", "gnome-terminal", "kgx", "konsole", "xfce4-terminal",
                                    "tilix", "alacritty", "kitty", "foot", "xterm"]

    /// The terminal a launch would use: `$TERMINAL` when it names one that is installed (a value that
    /// doesn't resolve is skipped, not fatal — a stale setting must not break `@agent`), else the
    /// first installed candidate. The name is the program's own (its file name), which is what the
    /// argument style is chosen by.
    public func terminal() -> (name: String, url: URL)? {
        if let own = environment["TERMINAL"]?.trimmingCharacters(in: .whitespaces), !own.isEmpty,
           let url = find(own) {
            return (url.lastPathComponent, url)
        }
        for name in Self.candidates {
            if let url = find(name) { return (name, url) }
        }
        return nil
    }

    /// `@agent`: the agent's `arguments` with `prompt` as the last argument, in a terminal window.
    public func run(arguments: [String], prompt: String) throws {
        guard !arguments.isEmpty else { return }
        try start(arguments + [prompt])
    }

    /// `run` in a working directory (a session handed off, a background task resumed where it ran):
    /// the script changes into it first (`script(for:directory:)`), as the Mac's launcher opens its
    /// Terminal window in the session's folder.
    public func run(arguments: [String], prompt: String, directory: String?) throws {
        guard !arguments.isEmpty else { return }
        try start(arguments + [prompt], directory: directory)
    }

    /// A custom `terminal` command: its arguments as they are, in a terminal window.
    public func launchCommand(_ arguments: [String]) throws {
        guard !arguments.isEmpty else { return }
        try start(arguments)
    }

    /// `launchCommand` in a working directory (`run`'s note).
    public func launchCommand(_ arguments: [String], directory: String?) throws {
        guard !arguments.isEmpty else { return }
        try start(arguments, directory: directory)
    }

    private func start(_ arguments: [String], directory: String? = nil) throws {
        guard let terminal = terminal() else { throw LinuxTerminalError.noTerminal }
        try launch(terminal.url, Self.argv(for: terminal.name, script: Self.script(for: arguments, directory: directory)))
    }

    /// The command line every terminal runs: each argument one quoted shell word, then a shell to
    /// stay in — `exec bash` replaces the login shell once the command ends, so the window (and what
    /// the command printed) stays until the user closes it.
    public static func script(for arguments: [String]) -> String {
        script(for: arguments, directory: nil)
    }

    /// `script(for:)` starting in `directory`: a `cd` first (the directory one quoted shell word, like
    /// every argument), and the command runs only where the `cd` landed — a folder gone meanwhile
    /// leaves the window on a shell in the home folder rather than running the command somewhere
    /// unexpected.
    public static func script(for arguments: [String], directory: String?) -> String {
        let command = arguments.map(shellQuote).joined(separator: " ")
        guard let directory, !directory.isEmpty else { return command + "; exec bash" }
        return "cd \(shellQuote(directory)) && \(command); exec bash"
    }

    /// `arguments`' terminal argv for the terminal named `name`: how that terminal is handed a command
    /// (`-e`/`-x`/`--` styles differ), a login shell (`bash -lc`) running `script` in each, and the
    /// terminal's own hold where it has one, on top of the script's `exec bash`.
    public static func argv(for name: String, script: String) -> [String] {
        let shell = ["bash", "-lc", script]
        switch name {
        case "gnome-terminal", "kgx":
            return ["--"] + shell
        case "konsole", "alacritty":
            return ["--hold", "-e"] + shell
        case "xfce4-terminal":
            return ["--hold", "-x"] + shell
        case "kitty":
            return ["--hold"] + shell
        case "foot":
            return shell
        case "xterm":
            return ["-hold", "-e"] + shell
        default:
            // `xdg-terminal` and a `$TERMINAL` of our own naming: the xterm-style `-e` is the common
            // denominator most terminals accept.
            return ["-e"] + shell
        }
    }

    /// `text` as one single-quoted shell word, as the Mac's launcher quotes (a `'` inside is the
    /// close-escape-reopen sequence): the prompt and the arguments reach the program exactly as given.
    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The default `launch`: the terminal started through the core's process launcher, detached (its
    /// own stdio, never waited for — a shell never blocks the session's thread on a process).
    public static let launchProcess: Launch = { url, arguments in
        let launcher = Platform.current.processes
        guard launcher.canLaunch else { throw ProcessLaunchError.unsupported }
        let spec = LaunchSpec(executable: url, arguments: arguments,
                              standardInput: .null, standardOutput: .null, standardError: .null)
        _ = try launcher.launch(spec)
    }
}

/// Why a terminal launch didn't happen.
public enum LinuxTerminalError: Error, Equatable, Sendable {
    /// No candidate terminal is installed (and `$TERMINAL` names none that is).
    case noTerminal
}
