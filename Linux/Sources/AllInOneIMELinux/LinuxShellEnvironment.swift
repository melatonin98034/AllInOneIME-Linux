import AllInOneIMECore
import Foundation

/// The environment a program started from the input method gets on Linux: the input method's own, with the
/// PATH of the user's login shell merged over it — the counterpart of the Mac's `ShellEnvironment`, differing
/// where the platforms do. An input method on the Mac is started by launchd with only the system folders, so
/// the login shell's PATH replaces its own; the engine here is started by the desktop session, whose PATH is
/// the user's already, so the login shell's entries go first and the process's own follow (a CLI set up in a
/// shell startup file — nvm, pyenv — is only on the login shell's). The shell is asked once, in the
/// background (`warmUp`); the main thread never waits for it: until it has answered, `path` and `current`
/// are the process's own environment alone.
public enum LinuxShellEnvironment {
    /// How long the login shell has to start and print (`loginValues`). What it gave is kept for the process's
    /// life, so a shell cut off leaves the process's own environment until the engine restarts: generous, as
    /// the Mac's is, since only a shell that hangs waits it out.
    static let loginTimeout: TimeInterval = 10

    private static let loginBox = LockedBox<[String: String]?>(nil)
    private static let startedBox = LockedBox(false)

    /// The login shell's values, once it has answered; nil until then (and when it never did).
    static var login: [String: String]? { loginBox.withLock { $0 } }

    /// Asks the login shell for its environment, once, off the caller's thread (the engine's start, as the
    /// Mac's `main` warms its own).
    public static func warmUp() {
        let starts = startedBox.withLock { started -> Bool in
            defer { started = true }
            return !started
        }
        guard starts else { return }
        DispatchQueue.global(qos: .utility).async { _ = readLoginShell() }
    }

    /// The PATH programs are looked for on: the login shell's entries first, then the process's own that
    /// aren't already there; the process's own alone until the shell has answered.
    public static var path: String {
        let own = ProcessInfo.processInfo.environment["PATH"] ?? ""
        guard let loginPath = login?["PATH"] else { return own }
        var seen = Set<String>()
        return (loginPath.split(separator: ":") + own.split(separator: ":"))
            .map(String.init)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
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

    /// Reads the login shell's environment (the variables the sessions and the providers' keys may live in:
    /// the Mac's `ShellEnvironment.login` list), once; what it gave is kept.
    @discardableResult
    static func readLoginShell() -> [String: String]? {
        if let login { return login }
        let names = ["PATH"] + Provider.allCases.flatMap(\.keyVariables)
            + ["SSH_AUTH_SOCK", "GIT_SSH_COMMAND"] + AWSEnvironment.variables + SessionAgent.environmentVariables
        let values = loginValues(names, timeout: loginTimeout)
        loginBox.withLock { if $0 == nil { $0 = values } }
        return login
    }

    /// `names` as the user's interactive login shell sets them up (unset ones are left out): those it printed
    /// in `timeout` seconds, none if it printed nothing by then. The Mac's `ShellEnvironment.loginValues`,
    /// the same way: interactive too (pyenv, nvm and the like are usually set up in the interactive file),
    /// each value printed between markers so whatever the startup files print is skipped, and the read
    /// gathered with a timeout (`ProcessOutput`), so a shell that hangs is given up on and a job its startup
    /// files leave behind never blocks the read.
    static func loginValues(_ names: [String], timeout: TimeInterval) -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/bash"
        let marker = "__AllInOneIME_\(UUID().uuidString)__"
        let script = names.map { "printf '\(marker)\($0)=%s' \"${\($0)}\"" }.joined(separator: "; ")
            + "; printf '\(marker)'"
        guard let gathered = try? ProcessOutput.gather(URL(fileURLWithPath: shell), ["-ilc", script],
                                                       directory: CorePaths.home, timeout: timeout,
                                                       processes: FoundationProcessLauncher()) else { return [:] }
        var values: [String: String] = [:]
        // The part after the last marker is what came after the values, or a value cut off at the timeout.
        let output = String(decoding: gathered.result.output, as: UTF8.self)
        for part in output.components(separatedBy: marker).dropFirst().dropLast() {
            guard let equals = part.firstIndex(of: "="), names.contains(String(part[..<equals])) else { continue }
            let value = String(part[part.index(after: equals)...])
            if !value.isEmpty { values[String(part[..<equals])] = value }
        }
        return values
    }
}
