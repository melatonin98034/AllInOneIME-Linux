import AllInOneIMECore
import Foundation

/// `@agent` (and a custom `terminal` command) on Linux: the agent's arguments
/// (`AgentKind.terminalArguments`) with the prompt as the last argument, run in a terminal window —
/// the counterpart of the Mac's `TerminalLauncher`, differing where the platforms do. There is no one
/// Linux terminal, so the launcher walks the usual candidates in a fixed order (the user's own choice
/// first), and starts the first one installed. Every terminal is handed a login shell running the
/// command, so the agent is found the way the user's own shell finds it; the shell line ends by exec-ing the user's login shell, so when the agent exits the window stays open on a shell instead of vanishing with
/// what it printed — the terminals that can hold a window open themselves (`--hold` and friends) are
/// told to as well.
///
/// The prompt (and every other argument) reaches the terminal the Mac's way: the shell line —
/// built by quoting every argument as one shell word (`shellQuote`), which keeps any prompt —
/// quotes, `$`, backticks — inert data for the shell, never syntax — is written to a private
/// 0600 file in the session's runtime directory, and the terminal's argv carries only that
/// file's path. A `bash -lc '<script>'` argv would leave the prompt readable in `/proc` by every
/// local user for the whole life of the window; the file is deleted by the shell that reads it.
/// (The agent program itself still receives the prompt as its own argument — that is its
/// interface, and no launcher can change it.)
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
    public static let candidates = ["xdg-terminal-exec", "xdg-terminal", "gnome-terminal", "kgx", "konsole",
                                    "xfce4-terminal", "tilix", "alacritty", "kitty", "foot", "xterm"]

    /// The terminal a launch would use: `$TERMINAL` when it names one that is installed (a value that
    /// doesn't resolve is skipped, not fatal — a stale setting must not break `@agent`), else the
    /// first installed candidate. The name is the program's own (its file name), which is what the
    /// argument style is chosen by.
    public func terminal() -> (name: String, url: URL)? {
        terminalWithArguments().map { ($0.name, $0.url) }
    }

    /// `terminal()` with the arguments `$TERMINAL` itself carries: it is commonly a command
    /// line ("kitty --single-instance", "alacritty --working-directory ~"), split the way a
    /// shell splits it (`splitCommandLine`) — the first word is the program, the rest are
    /// handed to it before the command style's own arguments. A value that doesn't split
    /// (an unclosed quote) or doesn't resolve is skipped, not fatal.
    func terminalWithArguments() -> (name: String, url: URL, arguments: [String])? {
        if let own = environment["TERMINAL"]?.trimmingCharacters(in: .whitespaces), !own.isEmpty,
           let words = Self.splitCommandLine(own), let program = words.first,
           let url = find(program) {
            return (url.lastPathComponent, url, Array(words.dropFirst()))
        }
        for name in Self.candidates {
            if let url = find(name) { return (name, url, []) }
        }
        return nil
    }

    /// A command line split into words, shell-style: whitespace separates, single quotes
    /// are literal, double quotes group (with `\\` escaping the next character), a
    /// backslash outside quotes escapes the next character. Nil where a quote never closes.
    public static func splitCommandLine(_ line: String) -> [String]? {
        var words: [String] = []
        var current = ""
        var hasCurrent = false
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                current.append(character)
                hasCurrent = true
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
                hasCurrent = true
            } else if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                hasCurrent = true
            } else if character.isWhitespace {
                if hasCurrent { words.append(current); current = ""; hasCurrent = false }
            } else {
                current.append(character)
                hasCurrent = true
            }
        }
        if escaped { current.append("\\") }
        guard quote == nil else { return nil }
        if hasCurrent { words.append(current) }
        return words
    }

    /// `@agent`: the agent's `arguments` with `prompt` as the last argument, in a terminal window.
    public func run(arguments: [String], prompt: String) throws {
        guard !arguments.isEmpty, !arguments[0].isEmpty else { throw LinuxTerminalError.emptyCommand }
        try start(arguments + [prompt])
    }

    /// `run` in a working directory (a session handed off, a background task resumed where it ran):
    /// the script changes into it first (`script(for:directory:)`), as the Mac's launcher opens its
    /// Terminal window in the session's folder.
    public func run(arguments: [String], prompt: String, directory: String?) throws {
        guard !arguments.isEmpty, !arguments[0].isEmpty else { throw LinuxTerminalError.emptyCommand }
        try start(arguments + [prompt], directory: directory)
    }

    /// A custom `terminal` command: its arguments as they are, in a terminal window.
    public func launchCommand(_ arguments: [String]) throws {
        guard !arguments.isEmpty, !arguments[0].isEmpty else { throw LinuxTerminalError.emptyCommand }
        try start(arguments)
    }

    /// `launchCommand` in a working directory (`run`'s note).
    public func launchCommand(_ arguments: [String], directory: String?) throws {
        guard !arguments.isEmpty, !arguments[0].isEmpty else { throw LinuxTerminalError.emptyCommand }
        try start(arguments, directory: directory)
    }

    private func start(_ arguments: [String], directory: String? = nil) throws {
        guard let terminal = terminalWithArguments() else { throw LinuxTerminalError.noTerminal }
        // A program named by path that isn't there (or isn't executable) can be said now,
        // before a window opens on a shell that only reports it; a bare name is the login
        // shell's to resolve (aliases, functions, its PATH), and the script says so there
        // if it can't (`script(for:directory:)`).
        if let program = arguments.first, program.contains("/"),
           !FileManager.default.isExecutableFile(atPath: program) {
            throw LinuxTerminalError.commandNotFound(program)
        }
        // A script file whose terminal never ran its shell is swept once it is
        // stale: the prompt in it must not linger in the runtime directory.
        LinuxPrivateFiles.sweepStaleTempFiles(prefix: "aioime-terminal", suffix: ".sh",
                                              olderThan: 3600)
        let script = Self.script(for: arguments, directory: directory)
        let file = try LinuxPrivateFiles.writePrivateTempFile(Data(script.utf8), prefix: "aioime-terminal",
                                                              suffix: ".sh")
        do {
            try launch(terminal.url, terminal.arguments + Self.argv(for: terminal.name, scriptFile: file.path))
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    /// How the terminal's shell is handed the script file: read it, delete it, run it — the
    /// path is the only thing in argv, and the file is gone before the command starts.
    static func scriptFileCommand(_ path: String) -> String {
        "f=\(shellQuote(path)); s=$(cat -- \"$f\"); rm -f -- \"$f\"; eval \"$s\""
    }

    /// The command line every terminal runs: each argument one quoted shell word, its exit
    /// status said, then a login shell to stay in — so the window (and what the command
    /// printed) stays until the user closes it.
    public static func script(for arguments: [String]) -> String {
        script(for: arguments, directory: nil)
    }

    /// `script(for:)` starting in `directory`: a `cd` first (the directory one quoted shell word, like
    /// every argument), and the command runs only where the `cd` landed — a folder gone meanwhile
    /// leaves the window on a shell in the home folder rather than running the command somewhere
    /// unexpected.
    public static func script(for arguments: [String], directory: String?) -> String {
        let command = arguments.map(shellQuote).joined(separator: " ")
        let core: String
        if let directory, !directory.isEmpty {
            core = "cd \(shellQuote(directory)) && \(command)"
        } else {
            core = command
        }
        // The command's end is said in the window, not assumed: 127 is the shell's "not
        // found" (the launch itself only opened a terminal — reporting success for a
        // program that never ran would be a lie), any other failure names its status.
        // Then a login shell of the user's own (`$SHELL -l`, bash where there is none)
        // replaces this one, so the window stays open with the login environment —
        // exported values and whatever the profile sets up — not a bare `exec bash`.
        return core
            + "; __aioime_status=$?"
            + "; if [ \"$__aioime_status\" -eq 127 ]; then"
            + " printf '%s\\n' 'AllInOneIME: that command was not found — check it is installed and on your login shell PATH.';"
            + " elif [ \"$__aioime_status\" -ne 0 ]; then"
            + " printf 'AllInOneIME: the command exited with status %s.\\n' \"$__aioime_status\"; fi"
            + "; if [ -x \"${SHELL:-}\" ]; then exec \"$SHELL\" -l; else exec bash -l; fi"
    }

    /// The terminal argv for the terminal named `name` running the script in `scriptFile`: how
    /// that terminal is handed a command (`-e`/`-x`/`--` styles differ), a login shell
    /// (`bash -lc`) reading the file in each, and the terminal's own hold where it has one, on
    /// top of the script's own login shell.
    public static func argv(for name: String, scriptFile path: String) -> [String] {
        let shell = ["bash", "-lc", scriptFileCommand(path)]
        switch name {
        case "xdg-terminal-exec":
            // The freedesktop launcher: everything after `--` is the command to run.
            return ["--"] + shell
        case "gnome-terminal", "kgx":
            return ["--"] + shell
        case "konsole", "alacritty":
            return ["--hold", "-e"] + shell
        case "xfce4-terminal":
            return ["--hold", "-x"] + shell
        case "tilix":
            // Tilix's `-e` takes the remainder of the command line as the
            // command (its `--command` is the one-string form); it has no
            // hold flag, and the script's own login shell holds the window.
            return ["-e"] + shell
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
public enum LinuxTerminalError: Error, Equatable, Sendable, LocalizedError {
    /// No candidate terminal is installed (and `$TERMINAL` names none that is).
    case noTerminal
    /// Nothing to run: an empty command is an error, never a silent success.
    case emptyCommand
    /// A program named by path that isn't an executable file there.
    case commandNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .noTerminal: return "no terminal program was found to open"
        case .emptyCommand: return "there is no command to run in a terminal"
        case let .commandNotFound(program): return "\(program) isn't an executable file"
        }
    }
}
