import AllInOneIMECore
import Foundation

/// The environment a program started from the input method gets on Linux: the input method's own, with the
/// PATH of the user's login shell merged over it — the counterpart of the Mac's `ShellEnvironment`, differing
/// where the platforms do. An input method on the Mac is started by launchd with only the system folders, so
/// the login shell's PATH replaces its own; the engine here is started by the desktop session, whose PATH is
/// the user's already, so the login shell's entries go first and the process's own follow (a CLI set up in a
/// shell startup file — nvm, pyenv — is only on the login shell's). The shell is asked in the background
/// (`warmUp`); the main thread never waits for it: until it has answered, `path` and `current`
/// are the process's own environment alone.
///
/// A failed ask is not cached for the process's life: a shell that timed out or printed
/// nothing (a startup file waiting on a keyring prompt, a slow NFS home) is asked again —
/// `warmUp` schedules a few retries with a pause — and concurrent asks share one shell, never
/// a stampede of them. PATH entries that are relative or `.` are dropped from both sources:
/// a program looked up on such a PATH would be found in whatever folder the engine happens
/// to stand in, which is a hijack waiting for a planted executable.
public enum LinuxShellEnvironment {
    /// How long the login shell has to start and print (`loginValues`): generous, as the
    /// Mac's is, since only a shell that hangs waits it out — and a hang is retried, not
    /// remembered forever.
    static let loginTimeout: TimeInterval = 10
    /// Retries after a failed ask, and the pause before each.
    static let maxAttempts = 3
    static let retryPause: TimeInterval = 30

    private struct State {
        var values: [String: String]?
        var inFlight = false
        var attempts = 0
    }

    private static let stateBox = LockedBox(State())

    /// The login shell's values, once it has answered; nil until then (and while a retry
    /// is still owed).
    static var login: [String: String]? { stateBox.withLock { $0.values } }

    /// Asks the login shell for its environment, off the caller's thread (the engine's start, as the
    /// Mac's `main` warms its own). One ask at a time; a failure schedules its own retry.
    public static func warmUp() {
        let starts = stateBox.withLock { state -> Bool in
            guard state.values == nil, !state.inFlight, state.attempts < maxAttempts else { return false }
            state.inFlight = true
            state.attempts += 1
            return true
        }
        guard starts else { return }
        DispatchQueue.global(qos: .utility).async {
            let values = readLoginShellValues()
            let retry = stateBox.withLock { state -> Bool in
                state.inFlight = false
                if !values.isEmpty {
                    state.values = values
                    return false
                }
                return state.attempts < maxAttempts
            }
            if retry {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryPause) { warmUp() }
            }
        }
    }

    /// The PATH programs are looked for on: the login shell's entries first, then the process's own that
    /// aren't already there; the process's own alone until the shell has answered. Relative
    /// and `.` entries never appear (`sanitizedPATH`).
    public static var path: String {
        let own = ProcessInfo.processInfo.environment["PATH"] ?? ""
        guard let loginPath = login?["PATH"] else { return sanitizedPATH(own) }
        return sanitizedPATH(loginPath + ":" + own)
    }

    /// A PATH with only its absolute entries, each once, in order: `.`, an empty entry
    /// (which means the current folder to `execvp`), and relative entries are dropped —
    /// where a program is found must never depend on the folder the engine stands in.
    public static func sanitizedPATH(_ path: String) -> String {
        var seen = Set<String>()
        return path.split(separator: ":", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { entry in
                entry.hasPrefix("/") && entry.count > 1
                    && !entry.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                    && seen.insert(entry).inserted
            }
            .joined(separator: ":")
    }

    /// The environment a program starts with: the process's own, its PATH `path`, and the login shell's
    /// values of `names` the process's own doesn't set (or sets empty) — what a question session's agent
    /// needs of the user's setup (`SessionAgent.environmentVariables`: its settings folder, its key, its
    /// provider). The values are passed on, never logged.
    public static func current(with names: [String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        if let login {
            for name in names where environment[name]?.isEmpty != false {
                if let value = login[name] { environment[name] = value }
            }
        }
        return environment
    }

    /// Reads the login shell's environment now (the variables the sessions and the providers' keys may live in:
    /// the Mac's `ShellEnvironment.login` list), keeping what it gave. A second caller while
    /// one read is in flight gets what is held (nil, until it lands) rather than starting
    /// another shell; an empty answer is not kept, so a later call asks again.
    @discardableResult
    static func readLoginShell() -> [String: String]? {
        if let login { return login }
        let starts = stateBox.withLock { state -> Bool in
            guard state.values == nil, !state.inFlight else { return false }
            state.inFlight = true
            state.attempts += 1
            return true
        }
        guard starts else { return login }
        let values = readLoginShellValues()
        stateBox.withLock { state in
            state.inFlight = false
            if !values.isEmpty { state.values = values }
        }
        return login
    }

    private static func readLoginShellValues() -> [String: String] {
        let names = ["PATH"] + Provider.allCases.flatMap(\.keyVariables)
            + ["SSH_AUTH_SOCK", "GIT_SSH_COMMAND"] + AWSEnvironment.variables + SessionAgent.environmentVariables
        return loginValues(names, timeout: loginTimeout)
    }

    /// Which shell family `$SHELL` names, for the script it is asked with: the POSIX
    /// shells take the marker script; fish and csh/tcsh don't speak `${VAR}` the same way
    /// (csh errors on an unset variable), so they are asked for `env` between markers and
    /// the wanted names are picked out here. An unheard-of shell is asked the POSIX way —
    /// if it can't answer, the retry and the process's own environment are the degradation,
    /// said here rather than silently assumed.
    enum ShellFamily: Equatable {
        case posix, fish, csh
    }

    static func shellFamily(_ shell: String) -> ShellFamily {
        switch (shell as NSString).lastPathComponent {
        case "fish": return .fish
        case "csh", "tcsh": return .csh
        default: return .posix
        }
    }

    /// The script one family is asked with, and how its answer is read (`parseLoginOutput`).
    static func loginScript(names: [String], marker: String, family: ShellFamily) -> String {
        switch family {
        case .posix:
            return names.map { "printf '\(marker)\($0)=%s' \"${\($0)}\"" }.joined(separator: "; ")
                + "; printf '\(marker)'"
        case .fish, .csh:
            return "echo \(marker); env; echo \(marker)"
        }
    }

    /// The wanted `names` from a login shell's answer between markers; whatever the
    /// startup files printed outside them is skipped, and a value cut off at the timeout
    /// (after the last marker) is not taken.
    static func parseLoginOutput(_ output: String, names: [String], marker: String,
                                 family: ShellFamily) -> [String: String] {
        var values: [String: String] = [:]
        let parts = output.components(separatedBy: marker)
        guard parts.count >= 3 else { return values }
        switch family {
        case .posix:
            for part in parts.dropFirst().dropLast() {
                guard let equals = part.firstIndex(of: "="),
                      names.contains(String(part[..<equals])) else { continue }
                let value = String(part[part.index(after: equals)...])
                if !value.isEmpty { values[String(part[..<equals])] = value }
            }
        case .fish, .csh:
            // The env dump between the first two markers, one NAME=value a line; only the
            // wanted names are kept, the rest of the environment is not retained or logged.
            for line in parts[1].split(whereSeparator: \.isNewline) {
                guard let equals = line.firstIndex(of: "=") else { continue }
                let name = String(line[..<equals])
                guard names.contains(name) else { continue }
                let value = String(line[line.index(after: equals)...])
                if !value.isEmpty { values[name] = value }
            }
        }
        return values
    }

    /// `names` as the user's interactive login shell sets them up (unset ones are left out): those it printed
    /// in `timeout` seconds, none if it printed nothing by then. Interactive too (pyenv, nvm and the like are
    /// usually set up in the interactive file), each value between markers so whatever the startup files print
    /// is skipped, and the read gathered with a timeout (`ProcessOutput`), so a shell that hangs is given up
    /// on and a job its startup files leave behind never blocks the read.
    static func loginValues(_ names: [String], timeout: TimeInterval) -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/bash"
        let family = shellFamily(shell)
        let marker = "__AllInOneIME_\(UUID().uuidString)__"
        let script = loginScript(names: names, marker: marker, family: family)
        guard let gathered = try? ProcessOutput.gather(URL(fileURLWithPath: shell), ["-ilc", script],
                                                       directory: CorePaths.home, timeout: timeout,
                                                       processes: FoundationProcessLauncher()) else { return [:] }
        let output = String(decoding: gathered.result.output, as: UTF8.self)
        return parseLoginOutput(output, names: names, marker: marker, family: family)
    }
}
