import AllInOneIMECore
import Foundation

/// The input method's own question sessions on Linux (`ClaudeSessionManager`), one per agent that has one
/// (`SessionAgent`): the counterpart of the Mac's `ClaudeSessionMac` — the same core managers over the same
/// backends (`ClaudeCodeBackend`, `CodexBackend`, `AntigravityBackend`, `ACPBackend.kiro`), differing only
/// where Linux differs. The programs are found on the login shell's PATH (`LinuxShellEnvironment`) and in
/// `~/.local/bin`, where agy's installer puts it (the one fallback the Mac has too); there are no desktop
/// apps carrying a CLI along, so no bundle is ever looked in. Whether each can answer is looked at the same
/// way and at the same times as on the Mac (`ClaudeSessionManager.checkAvailability`, from Settings' Linux
/// counterpart when there is one; the one chosen as the AI is tried as a question comes, whatever was
/// found). Antigravity's sign-in check is the core's own: its keychain half is Apple-only and answers false
/// here, so what can say signed-in on Linux is the file-based half — a Gemini key in the environment, a
/// Google Cloud sign-in on disk (`AntigravitySession.signedIn`).
public enum ClaudeSessionLinux {
    public static let manager = ClaudeSessionManager(
        launcher: launcher(ClaudeCodeBackend(), executable: { program(.claude) }),
        userSettings: { ClaudeSession.userSettingsFile(environment: environment(.claude)) }, mcp: { mcp(.claude) })

    public static let codex = session(CodexBackend())
    public static let antigravity = session(AntigravityBackend())
    public static let kiro = session(ACPBackend.kiro)

    /// The sessions by agent, for the converter.
    public static var managers: [SessionAgent: ClaudeSessionManager] {
        [.claude: manager, .codex: codex, .antigravity: antigravity, .kiro: kiro]
    }

    /// The converter every field's session shares, as the Mac's `sharedConverter` is the Mac's: the keys
    /// as `APIKeys` finds them (the secret store on Linux), with the question sessions above. The config
    /// is the cache's, not the file read raw: the session's settings and the request's must be the same
    /// config, and the cache's is the one Linux can act on (`LinuxConfigAdapt` — a fresh config's hosted
    /// provider, which has no sign-in here, mapped to one whose failure says to add a key; a corrupt
    /// file keeping the last good settings instead of failing every request). (No bundled user guide:
    /// the Mac ships one in its app; the Linux shell has none to ship yet, so a question about
    /// AllInOneIME itself gets none.)
    public static let sharedConverter = Converter(
        loadConfig: { LinuxConfigCache.shared.load() },
        questionSessions: managers)

    private static func session(_ backend: any SessionBackend) -> ClaudeSessionManager {
        ClaudeSessionManager(backend: backend, launcher: launcher(backend, executable: { program(backend.agent) }),
                             mcp: { mcp(backend.agent) })
    }

    /// The MCP servers checked for `agent` in the AI settings (`Config.sessionMCP`), as its own config has
    /// them now (`MCPServers.found`), read as its process starts (on the session's queue, not the engine's
    /// key thread).
    static func mcp(_ agent: SessionAgent) -> SessionMCP {
        guard MCPServers.supports(agent), let checked = (try? Config.load())?.sessionMCP[agent.rawValue],
              !checked.isEmpty else { return .none }
        return SessionMCP.of(agent, checked: checked, found: MCPServers.found(agent, environment: environment(agent)))
    }

    /// Starts the agent with the login shell's environment and what the agent needs in it.
    private static func launcher(_ backend: any SessionBackend,
                                 executable: @escaping @Sendable () -> URL?) -> ProcessClaudeSessionLauncher {
        let (agent, extra) = (backend.agent, backend.environment)
        return ProcessClaudeSessionLauncher(executable: executable,
                                            environment: { environment(agent).merging(extra) { $1 } })
    }

    /// The login shell's environment with what of it `agent` needs (`SessionAgent.environmentVariables`).
    static func environment(_ agent: SessionAgent) -> [String: String] {
        LinuxShellEnvironment.current(with: agent.environmentVariables)
    }

    /// Where `agent`'s program is, nil when it isn't installed: on the login shell's PATH
    /// (`LinuxShellEnvironment.path`), then `~/.local/bin` — where agy's installer puts it, for a login
    /// shell whose PATH doesn't have it, and a common place for the others installed by hand.
    public static func program(_ agent: SessionAgent) -> URL? {
        CommandRunner.resolve(agent.program, path: LinuxShellEnvironment.path) ?? localBin(agent.program)
    }

    private static func localBin(_ program: String) -> URL? {
        let candidate = CorePaths.home.appendingPathComponent(".local/bin", isDirectory: true)
            .appendingPathComponent(program)
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    /// The session of `agent`; nil where this shell has none for it — never another agent's
    /// session standing in (a question handed to Claude Code when Codex was chosen is the wrong
    /// conversation, in the wrong tool).
    public static func manager(_ agent: SessionAgent) -> ClaudeSessionManager? { managers[agent] }

    /// Opens the conversation the questions go to in a terminal window: the counterpart of
    /// `ClaudeSessionMac.handOff` — our process ends first (waited for by `handOffOnceEnded`), then
    /// the agent resumes the conversation in the session's folder under the conversation's lock
    /// (`ClaudeSessionManager.terminalCommand`: its `lockf` is a Mac program, and the command it
    /// builds falls back to running the CLI directly where there is none, as on Linux), the next
    /// question typed (if any) as its first message, interactive after it. Terminal not opened
    /// (`SessionHandOffError`), the conversation stays here.
    public static func handOff(followUp: String) async throws {
        // The agent the config chooses, read as it is: a config that can't be read, or one whose
        // AI is the provider (no CLI session to hand off to), is an error said plainly — never a
        // silent hand-off to Claude Code instead.
        let config: Config
        do {
            config = try Config.load()
        } catch {
            throw LinuxAgentHandOffError.configUnreadable
        }
        guard let agent = config.questionSessionAgent, let session = manager(agent) else {
            throw LinuxAgentHandOffError.noSessionAgent
        }
        guard let program = program(session.backend.agent) else { throw ClaudeSessionError.notInstalled }
        try await session.handOffOnceEnded(program: program.path, followUp: !followUp.isEmpty) { arguments, directory, lock in
            let argv = ClaudeSessionManager.terminalCommand(arguments, lock: lock)
            if followUp.isEmpty {
                try LinuxTerminalLauncher.shared.launchCommand(argv, directory: directory.path)
            } else {
                try LinuxTerminalLauncher.shared.run(arguments: argv, prompt: followUp, directory: directory.path)
            }
        }
    }

    /// Why a hand-off didn't happen, where the config names no session to hand off to.
    public enum LinuxAgentHandOffError: Error, LocalizedError {
        case configUnreadable
        case noSessionAgent

        public var errorDescription: String? {
            switch self {
            case .configUnreadable:
                return tr("配置文件读不了，没能打开会话", "The config file couldn't be read, so the session wasn't opened")
            case .noSessionAgent:
                return tr("现在的 AI 不是命令行会话，没有可打开的会话",
                          "The AI chosen isn't a CLI session, so there's no session to open")
            }
        }
    }

    /// Ends every question session's process and what it started: the engine is going away (its bus
    /// disconnected), as the Mac's `main` ends them as the input method quits.
    public static func stopAll() { sharedConverter.stopQuestionSessions() }
}
