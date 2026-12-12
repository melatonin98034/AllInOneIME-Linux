import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

extension SessionServices {
    /// Linux's, as `SessionServices.mac` is the Mac's: the core's defaults where they already do what a shell needs
    /// (nothing kept, nothing searched, no terminal, no notes or reminders or messages), and this shell's own where
    /// Linux has an answer now:
    ///
    /// - the converter every field shares (`ClaudeSessionLinux.sharedConverter`), with the core's own loaders
    ///   and the CLI question sessions wired (`ClaudeSessionLinux.managers`), as the Mac's services carry its
    ///   `sharedConverter`: `@question` goes to the CLI the config chooses (`Config.ai`), or to the provider;
    /// - the settings, from the core's config file through a cache (`LinuxConfigCache`: the file's stamp
    ///   decides a re-read, a file that stops parsing keeps the last good settings and says so in the
    ///   log — never a silent fall back to defaults on a key);
    /// - level one: the field's engine, given by the caller — the shell's own is the `RimeEngine` (librime;
    ///   `SessionBridge`'s convenience init), the tests' a `StandInEngine` (in the test target — no production fallback ships):
    ///   hand one to `SessionBridge` instead and level one is the stand-in again, no other change.
    ///   While librime deploys level one is `.starting`, and `engineIsValid` is the Mac's generation
    ///   check (`RimeEngine.isValid`): a redeploy drops the engine in the core, which clears the
    ///   schema it had selected, so a selection that failed mid-deployment is asked for again on the
    ///   session made after it instead of staying latched off for the field's life;
    /// - `@open`'s search: the desktop's apps (its `.desktop` entries, Chinese names and their pinyin
    ///   spellings included) and the home folder's files by name (`LinuxOpenSearch`), ranked by the
    ///   core's rules with what `@open` opened before (`LinuxOpenHistory`) — the counterpart of the
    ///   Mac's app index plus Spotlight; the full search adds what the home folder's text files
    ///   contain, from the shell's own bounded index (`LinuxContentIndex`), where Spotlight is the
    ///   Mac's;
    /// - `@note`: the core's destinations, with a Markdown folder of our own for Notes (`LinuxNotes`:
    ///   the data directory's `notes` folder); Notion through the core, its token from the secret store;
    /// - `@reminder`: our own store (`LinuxReminders`: a JSON file in the data directory, a desktop
    ///   notification when one is added) — there is no system reminders service; its due-time alarm is
    ///   the shell's own scheduler (`LinuxReminderScheduler`: a systemd user timer where a user
    ///   manager runs, the autostarted watcher where none does);
    /// - `@agent` and custom `terminal` commands: the first installed terminal of the usual candidates
    ///   (`LinuxTerminal`), the agent's arguments with the prompt last, in a window that stays open;
    /// - background agents (`@tasks`): `LinuxAgentMonitor`, the Mac monitor's semantics over the
    ///   core's `ClaudeAgents`/`AgentWatch`, its watch kept in a JSON file in the data directory and
    ///   its news announced with a desktop notification;
    /// - the Claude session hand-off (`continueClaudeSession`): `ClaudeSessionLinux.handOff`, the
    ///   chosen session's manager ending our process first, the conversation resumed in a terminal;
    /// - contacts for `@imessage`: the vCard files the desktop keeps (`LinuxContacts`) — read only:
    ///   there is still no sender, so `messageSender` stays the default's "unsupported";
    /// - `@reportissue`'s diagnostics (`LinuxIssueDiagnostics`): this machine's own system string,
    ///   architecture and installed language packs, as the Mac's report carries its own.
    ///
    /// - voice input (`LinuxVoice`): the right Ctrl held dictates into whisper.cpp on this machine —
    ///   `voiceSupported` is exactly "its program and model are installed", and `isVoiceKeyHeld` reads
    ///   the bridge's own tracking of the key (`LinuxVoiceKeyState.shared`, which the bridge keeps);
    /// - autocomplete's store: one for every field, as the core's note asks the shell to give, kept in
    ///   the shell's defaults file (`FileKeyValueStore`) so what it learns and counts outlives the
    ///   engine's process, where the core's default is a memory of its own per services;
    /// - what is learned on this device (`LearnedStore`): the one file-backed store every field shares
    ///   (`LearnedStore.defaultURL`, reaching the same autocomplete store and `TemperatureSupport.shared`,
    ///   as the Mac's `LearnedShared` does), where the core's default keeps it in a memory per services;
    /// - the jargon list (`LinuxJargonCache`: `config.jargonURL`, re-read where its stamp has moved, as
    ///   the Mac's `LiveJargon` reads it), the command usage and the recent `@question`s
    ///   (`LinuxCommandUsageStore`, `LinuxQuestionHistoryStore`: files of the data directory's, in the
    ///   core's own formats, shared by every field) — none of them a memory of each field's own.
    ///
    /// What is knowingly left at the defaults, and wants a desktop to do properly: file search beyond the two folders
    /// above, Messages sending (the address book is read, `LinuxContacts`; no Linux sender is wired,
    /// so sending stays unsupported), and the pointer watches (false: no global watch is wired, so a
    /// Shift-click is never told apart — the session's own notes say a shell that can't tell leaves
    /// them false).
    public static func linux(engine: any PinyinEngine) -> SessionServices {
        var services = SessionServices(converter: ClaudeSessionLinux.sharedConverter,
                                       loadSettings: { LinuxConfigCache.shared.load() })
        // The week's counts, kept on disk by the one store every field shares (`LinuxWeekStatsStore`): the
        // core's own is a memory per services, which would forget the week as each field's engine went.
        services.weekStats = LinuxWeekStatsStore.shared.stats
        // rime-ice's English dictionary, read in the background once Rime starts (`LinuxEnglishLoad`):
        // with it the session wraps level one in `EnglishWordsEngine`, as the Mac's does — English words
        // among the candidates, and the candidates removed given to librime (its filter) and left out.
        services.englishDictionary = { LinuxEnglishLoad.shared.dictionary }
        // English words learned and candidates removed go into the config file a moment later, off
        // the key's thread, through the one writer this process shares (the Mac's shell wires the
        // same three to its writer): without them a removal lives only in the engine's memory, is
        // gone at the next start, and the settings' list never sees it.
        services.learnEnglishWord = { LinuxEnglishWords.writer.learn($0, at: Config.defaultURL) }
        services.removeCandidate = { LinuxEnglishWords.writer.remove($0, at: Config.defaultURL) }
        services.unwrittenRemovals = { LinuxEnglishWords.writer.unwrittenRemovals(at: Config.defaultURL) }
        services.englishTypedOnce = LinuxEnglishWords.typedOnce
        services.englishWordsHeld = LinuxEnglishWords.held
        services.voiceSupported = { LinuxSpeechRecognizer.isAvailable }
        services.isVoiceKeyHeld = { LinuxVoiceKeyState.shared.isHeld }
        services.autocomplete = sharedAutocompleteStore
        // What this device learned, in its file, reaching the same autocomplete store and the shared
        // temperature store (the Mac's `LearnedShared`): a starting input one field teaches is the
        // next field's, and a later launch's.
        services.learned = sharedLearnedStore
        services.jargon = { LinuxJargonCache.shared.entries(for: $0) }
        services.loadCommandUsage = { LinuxCommandUsageStore.shared.load() }
        services.saveCommandUsage = { LinuxCommandUsageStore.shared.save($0) }
        services.loadQuestionHistory = { LinuxQuestionHistoryStore.shared.load() }
        services.recordQuestion = { LinuxQuestionHistoryStore.shared.record($0) }
        services.levelOne = {
            if let rime = engine as? RimeEngine, !rime.isReadyForSession { return .starting }
            return .engine(engine)
        }
        services.engineIsValid = { ($0 as? RimeEngine)?.isValid ?? true }
        services.loadOpenHistory = { LinuxOpenHistory.shared.load() }
        services.recordOpen = { LinuxOpenHistory.shared.record($0) }
        services.instantResults = { query, history in
            // From the index's memory only — nothing is enumerated or stat'ed on a key. Until the
            // first build lands (queued as the first engine is made) the answer is what the index
            // holds so far, and the async search behind it fills the rest in.
            LinuxOpenSearch.shared.results(for: query, history: history)
        }
        services.searchFileNames = { query, history in
            LinuxOpenSearch.shared.refreshAppsIfChanged()
            LinuxOpenSearch.shared.refreshFilesIfStale()
            // A file created a moment ago (Documents above all) is merged
            // in before answering, not after the index's lifetime.
            LinuxOpenSearch.shared.refreshChangedFolders()
            return LinuxOpenSearch.shared.results(for: query, history: history)
        }
        // The full search: names first, then the text files' contents, composed by the core's own
        // search (`LinuxOpenSearch.fullResults`) — the Mac's is Spotlight's, this is the shell's index.
        services.searchFiles = { query, history in
            LinuxOpenSearch.shared.refreshAppsIfChanged()
            LinuxOpenSearch.shared.refreshFilesIfStale()
            LinuxOpenSearch.shared.refreshChangedFolders()
            return LinuxOpenSearch.shared.fullResults(for: query, history: history)
        }
        // ⌃V's history: the engine process records what is copied (`LinuxClipboardHistory`); the recorder
        // itself is started as the first engine is made (`AioimeEngineBox`), so a headless session that
        // only reads the services starts no watch.
        services.clipboardHistory = LinuxClipboardHistory.shared
        // `@note`, made for each save as the Mac's is (`LinuxNotes`).
        services.noteDestination = { settings in LinuxNoteDestinations.make(settings) }
        // `@reminder`: kept in our own store, announced as it is added (`LinuxReminders`).
        services.addReminder = { draft in LinuxReminders.add(draft) }
        // `@agent` in a terminal window, and a custom `terminal` command the same way (`LinuxTerminal`);
        // an `@question` hand-off to an agent goes through the same window, as the Mac's does.
        services.runInTerminal = { arguments, prompt in
            try LinuxTerminalLauncher.shared.run(arguments: arguments, prompt: prompt)
        }
        services.continueInAgent = { arguments, prompt in
            try LinuxTerminalLauncher.shared.run(arguments: arguments, prompt: prompt)
        }
        services.launchInTerminal = { arguments in
            try LinuxTerminalLauncher.shared.launchCommand(arguments)
        }
        // What the command list offers (`InputSession.setCommandList` hides a command whose
        // program this answers false for): every command with a program is offered, installed
        // or not (round 18, item 11). Hiding `@agent` while its agent CLI was missing made
        // typing `@agent` filter the list to Translate/Improve/Ask AI with no hint the
        // command exists or why it won't run; offered, picking it runs it, and a missing
        // program is said where it runs (the terminal's shell, or `LinuxTerminalError`).
        // The one exception is `@imessage`'s program, Messages.app: there is no sender on
        // Linux at all, so that command stays unoffered rather than offered and broken.
        // Whether an agent is actually installed is `agentInstalled` below, still truthful
        // for the hand-off choices that ask it.
        services.programInstalled = { program in
            LinuxCommandList.programOffered(program)
        }
        services.agentInstalled = { kind, custom in
            guard let program = kind.program(custom: custom) else { return false }
            return CommandRunner.isInstalled(program, path: LinuxShellEnvironment.path)
        }
        // `@agent` in the background and `@tasks` (`LinuxAgentMonitor`): started with Claude Code's
        // own background sessions, listed from its last look at once while a fresh one is asked for.
        services.startAgent = { try await LinuxAgentMonitor.shared.start($0) }
        services.listAgents = { try await LinuxAgentMonitor.shared.list() }
        services.lastAgents = { LinuxAgentMonitor.shared.lastListed }
        // The `@question` conversation handed to a terminal (⌘⏎'s counterpart): our session's
        // process ends first, the agent resumes it there (`ClaudeSessionLinux.handOff`).
        services.continueClaudeSession = { try await ClaudeSessionLinux.handOff(followUp: $0) }
        // `@imessage`'s address book: the desktop's vCard files (`LinuxContacts`); the last read at
        // once for the key, a fresh read when the session asks.
        services.loadContacts = { await LinuxContacts.load() }
        services.cachedContacts = { LinuxContacts.cached() }
        // `@reportissue`: this machine's diagnostics (`LinuxIssueDiagnostics`).
        services.issueDiagnostics = { config, plugins, extensions in
            LinuxIssueDiagnostics.diagnostics(config: config, plugins: plugins, extensions: extensions)
        }
        return services
    }
}

/// What `@reportissue` says about this machine and the settings (`IssueReport.Diagnostics`), the
/// counterpart of the Mac's `IssueReporting.diagnostics`: the same fields taken the same way, with
/// Linux's own where the platforms differ — the diagnostics' system field (the core calls it
/// `macOS`, and its lines print it under that name: the core's text, not this shell's to change)
/// carries the distribution's name and the kernel's version, as the Mac's carries the macOS
/// version; the architecture is the kernel's machine name; the language packs are the core store's
/// installed ones, as the Mac's manager reports its own.
enum LinuxIssueDiagnostics {
    static func diagnostics(config: Config, plugins: Int, extensions: Int,
                            packs: [String] = installedPacks()) -> IssueReport.Diagnostics {
        // The interface language picked, or the system's (which it follows) with "system", as the Mac's.
        IssueReport.Diagnostics(config: config, macOS: systemDescription, architecture: machine,
                                interfaceLanguage: config.uiLanguage ?? "system (\(UIText.language))",
                                languagePacks: packs, plugins: plugins, extensions: extensions)
    }

    /// The installed language packs with their versions ("zh-pinyin 1.0.0"), from the core's store.
    static func installedPacks(store: LanguagePackStore = LanguagePackStore()) -> [String] {
        LanguagePack.catalog.compactMap { pack in
            store.installed(pack).map { "\($0.id) \($0.version)" }
        }
    }

    /// This system's string: the distribution's `PRETTY_NAME` (`/etc/os-release`) and the kernel's
    /// release, "Ubuntu 24.04.1 LTS (kernel 6.8.0-49-generic)"; the distribution alone where no
    /// kernel name is to be had, "Linux (kernel …)" where no distribution name is.
    static var systemDescription: String {
        let pretty = (try? String(contentsOfFile: "/etc/os-release", encoding: .utf8))
            .flatMap { prettyName(osRelease: $0) }
        let kernel = utsField(index: 2)
        switch (pretty, kernel) {
        case let (pretty?, kernel?): return "\(pretty) (kernel \(kernel))"
        case let (pretty?, nil): return pretty
        case let (nil, kernel?): return "Linux (kernel \(kernel))"
        case (nil, nil): return "Linux"
        }
    }

    /// The `PRETTY_NAME` in an os-release text ("Ubuntu 24.04.1 LTS"), quotes around it undone;
    /// nil where the file names none.
    static func prettyName(osRelease: String) -> String? {
        for line in osRelease.components(separatedBy: .newlines) where line.hasPrefix("PRETTY_NAME=") {
            var value = String(line.dropFirst("PRETTY_NAME=".count)).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count > 1 { value = String(value.dropFirst().dropLast()) }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// The kernel's machine name ("x86_64", "aarch64"): `uname`'s, as the Mac's is the build's.
    static var machine: String { utsField(index: 4) ?? "-" }

    /// One string field of the running kernel's `utsname` (glibc's fields are fixed 65-byte
    /// strings, in order: system, node, release, version, machine), read as the bytes up to its
    /// NUL; nil where `uname` itself fails.
    private static func utsField(index: Int) -> String? {
        var uts = utsname()
        guard uname(&uts) == 0 else { return nil }
        return withUnsafeBytes(of: &uts) { bytes in
            let field = bytes.dropFirst(index * 65).prefix(65).prefix { $0 != 0 }
            return field.isEmpty ? nil : String(decoding: field, as: UTF8.self)
        }
    }
}

/// Autocomplete's one store for every field on Linux (`SessionServices.linux`): the core's default is a
/// fresh in-memory store per services, which would forget what a field learned the moment its engine
/// went; this one is shared by every field's services and kept in the shell's defaults file.
private let sharedAutocompleteStore = AutocompleteStore(defaults: FileKeyValueStore())

/// What is learned on this device, one store for every field (`SessionServices.linux`), kept in
/// `LearnedStore.defaultURL` and reaching the shared autocomplete store and `TemperatureSupport.shared`
/// — the Mac's `LearnedShared.store`, with the shell's own autocomplete store in place of its defaults'.
private let sharedLearnedStore = LearnedStore(file: LearnedStore.defaultURL,
                                              autocomplete: sharedAutocompleteStore,
                                              temperature: .shared)

/// The English words' writer and the letters-typed-once / words-held state, shared by every field
/// of this process as the Mac shares its own: a word learned in one field is offered in the next,
/// and a candidate removed in one stays out in all of them until the file lists it.
private enum LinuxEnglishWords {
    static let writer = EnglishWords.Writer()
    static let typedOnce = EnglishWords.TypedOnce()
    static let held = EnglishWords.Held()
}

/// The config file, cached for the key's thread: `loadSettings` is asked on panel updates and
/// type-outs, and reading and parsing the file each time is disk work on the engine's thread
/// (review blocking 19). The cache re-reads only where the file's stamp has moved
/// (`LinuxFileStamp`: inode, size, nanosecond mtime and ctime — a same-size rewrite, one within
/// the same second, or one with its date put back is still seen), and not more often than
/// `recheckInterval` by the monotonic clock (a wall clock set back must not stretch the interval,
/// nor one set forward end it early) — a settings change lands within that of the next ask. A file
/// that stops parsing keeps the last good settings (the defaults only where none was ever read) and
/// logs it once per stamp: a corrupt config must not silently become the defaults mid-typing, with
/// the user's provider, commands and switches gone. Loads racing each other are generationed: only
/// the latest claim may store its result, so a slow read of an older file never puts the cache (or
/// its caller, where a newer result is already in) back to what it read.
public final class LinuxConfigCache: @unchecked Sendable {
    public static let shared = LinuxConfigCache()

    static let recheckInterval: TimeInterval = 0.25

    private let fixedURL: URL?
    private let loadFile: @Sendable (URL) throws -> Config
    private let lock = NSLock()
    private var cachedURL: URL?
    private var cached: Config?
    private var stamp: LinuxFileStamp?
    /// When the last recheck was claimed, on the monotonic clock (`load`'s `uptime`).
    private var checkedAt: TimeInterval?
    private var loggedStamp: LinuxFileStamp?
    /// The config file that last failed to read, where one did and none has
    /// read since: the bridge says so in the field (`problemNotice`), where
    /// before a corrupt config was only a log line and typing silently went
    /// English on the defaults. Nil where the file reads (or is absent).
    private var problemPath: String?
    /// The latest recheck claimed; a load stores only while its claim is still this one.
    private var generation = 0

    /// What the user is told where the config file couldn't be read, with
    /// its path; nil where it reads. Read after a `load`, which is what
    /// finds the problem.
    public var problemNotice: String? {
        lock.lock()
        defer { lock.unlock() }
        return problemPath.map { LinuxEngineNotices.configUnreadable(path: $0) }
    }

    /// `url` nil: the config file as `Config.defaultURL` names it at each recheck. `loadFile` is
    /// the bounded read; a test hands its own to hold a load open while another lands.
    public init(url: URL? = nil,
                loadFile: (@Sendable (URL) throws -> Config)? = nil) {
        fixedURL = url
        self.loadFile = loadFile ?? { try LinuxConfigCache.loadBounded($0) }
    }

    /// The settings now; `uptime` is the monotonic clock the recheck interval is measured by
    /// (seconds from any fixed point, never backwards), a test's own where it moves time by hand.
    public func load(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Config {
        // The stamp and the file are read outside the lock (disk work must not
        // hold every other field's ask behind it); the lock is taken to claim
        // the recheck and to swap the result in. A caller that arrives during
        // the read answers from the cache as it stands, where there is one.
        lock.lock()
        if let cached, let checkedAt, uptime - checkedAt < Self.recheckInterval {
            lock.unlock()
            return cached
        }
        checkedAt = uptime
        generation += 1
        let claim = generation
        let url = fixedURL ?? Config.defaultURL
        if url != cachedURL {
            cachedURL = url
            cached = nil
            stamp = nil
            loggedStamp = nil
            problemPath = nil
        }
        let knownStamp = stamp
        let knownCached = cached
        lock.unlock()
        let current = LinuxFileStamp.of(url)
        if let knownCached, current == knownStamp { return knownCached }
        do {
            // As Linux can act on it (`LinuxConfigAdapt`): a fresh or shared
            // config's hosted/apple provider and Apple Notes default are
            // mapped here, once, so every reader of the settings — the
            // session and, through this cache, the converter — agrees.
            let loaded = LinuxConfigAdapt.adapt(try loadFile(url))
            lock.lock()
            defer { lock.unlock() }
            guard claim == generation, cachedURL == url else {
                // A newer claim has landed (or is landing): its result stands, not this older read.
                return cached ?? loaded
            }
            cached = loaded
            stamp = current
            loggedStamp = nil
            problemPath = nil
            return loaded
        } catch {
            lock.lock()
            defer { lock.unlock() }
            let fallback = cached ?? knownCached ?? LinuxConfigAdapt.adapt(.default)
            guard claim == generation, cachedURL == url else { return fallback }
            problemPath = url.path
            if loggedStamp != current {
                loggedStamp = current
                FileHandle.standardError.write(Data(
                    "allinoneime-linux: the config file couldn't be read (\(error.localizedDescription)); keeping the last good settings\n".utf8))
            }
            // The stamp is not taken as read: a repaired file is picked up at the next recheck.
            return fallback
        }
    }

    /// The config read bounded (batch 7 S5): `Config.load` is the core's
    /// unbounded `Data(contentsOf:)` — a FIFO standing at the config's name
    /// would hold the read (and a huge file would be read whole) on a thread
    /// a key waits behind. Through `readStoreFile` instead: missing is a
    /// fresh config (the core's own answer), unreadable/past the bound
    /// throws into the keep-the-last-good path above, and the bytes decode
    /// as the core decodes them.
    static let maxConfigBytes = 16 * 1024 * 1024

    static func loadBounded(_ url: URL) throws -> Config {
        switch LinuxPrivateFiles.readStoreFile(url, limit: maxConfigBytes) {
        case .missing:
            return .fresh
        case .unreadable:
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO),
                          userInfo: [NSLocalizedDescriptionKey:
                                        "the config file couldn't be read as a bounded regular file"])
        case let .data(data):
            return try JSONDecoder().decode(Config.self, from: data)
        }
    }

}
