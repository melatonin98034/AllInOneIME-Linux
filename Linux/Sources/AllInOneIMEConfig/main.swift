import AllInOneIMECore
import AllInOneIMELinux
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// `allinoneime-config`: the Linux shell's settings entry point — the Mac's Settings writes the same
/// `config.json` through the same core calls, and keeps keys where this does (the platform's secret store,
/// never the file). The settings window (`Linux/Settings/`) is a front end over this tool: it reads through
/// `dump` and writes through these commands, so a value is set the same way from either surface.
///
///   allinoneime-config show                 provider, model, base URL, key status, Magic Key, question backend
///   allinoneime-config dump                 the settings window's view, as JSON (dump.swift)
///   allinoneime-config provider <name>      openai | anthropic | gemini | bedrock
///                                           (hosted/apple exist in a shared config but can't be
///                                           chosen on Linux — the window shows them the same way:
///                                           kept as they are, marked unavailable on this platform)
///   allinoneime-config backend <name>       provider | claude | codex | antigravity | kiro — where
///                                           `@question` goes: the AI provider, or that CLI's own session
///                                           (the Mac's Settings → AI choice, `Config.ai`)
///   allinoneime-config model <id>           the current provider's model
///   allinoneime-config base-url <url>|-     the current provider's base URL (an API-key provider's);
///                                           `-` reads it from standard input (the window's way:
///                                           the path can carry a gateway token, and argv is
///                                           readable by other local users in /proc)
///   allinoneime-config model-for <provider> <id>      that provider's model, whichever is current
///   allinoneime-config base-url-for <provider> <url>|-  that provider's base URL
///   allinoneime-config trigger <symbol>     the Magic Key (one of Config.commandTriggers)
///   allinoneime-config key set              reads the current provider's key from standard input, keeps it
///                                           in the Secret Service (the desktop's keyring)
///   allinoneime-config key clear            removes it
///   allinoneime-config key-for <provider> set|clear|status   that provider's key
///   allinoneime-config default-input <lang> the input a field starts in (a Language: zh | en | fr | ko | hi)
///   allinoneime-config languages <zh,en,…>  the input languages offered, in order
///   allinoneime-config clipboard-history on|off          ⌃V's history (Settings → General's switch)
///   allinoneime-config clipboard-history-limit <5…100>   how many texts it keeps
///   … and the Commands / Week / More / About pages' commands (pages.swift): command-set,
///   command-delete, refused-delete, week, voice, autocomplete, rewrite-styles, redaction…, agent-kind,
///   notes-folder, notion-token, extension-enabled, suggestions, type-out…, check-updates,
///   app-profile — each through the same core calls the Mac's Settings makes.
///   allinoneime-config ui-language [zh|en|system]   the settings' interface language
///   allinoneime-config test-connection  the AI page's Test button, as one line
///   allinoneime-config update-check     the signed manifest's newest version against this build's
///   allinoneime-config report-issue [title…]   the new-issue address, diagnostics in it
///   allinoneime-config pack [list|install <id>]   the language packs (the Chinese one carries Quick)
///   … and the input fields' commands (inputFields.swift): chinese-characters, fuzzy-pinyin,
///   output-languages, candidate-layout, use-selection, action-key, aws-profile,
///   removed-candidate-restore, english-word-add, english-word-remove, notion-resolve.
Platform.current = .linux
// The settings window may be opened before the first key is typed: the same first config as the engine's.
LinuxFirstConfig.ensureOnce()

let arguments = Array(CommandLine.arguments.dropFirst())

guard let command = arguments.first else {
    show(load())
    exit(0)
}

switch command {
case "show":
    guard arguments.count == 1 else { fail("usage: show") }
    show(load())
case "dump":
    guard arguments.count == 1 else { fail("usage: dump") }
    print(dumpJSON(load()))
case "provider":
    guard arguments.count == 2, let provider = Provider(rawValue: arguments[1]) else {
        fail("usage: provider <\(Provider.allCases.map(\.rawValue).joined(separator: " | "))>")
    }
    // The window's policy, the same here: hosted/apple in a shared config are kept and
    // shown as unavailable on this platform, never chosen anew from Linux.
    guard provider != .hosted, provider != .apple else {
        fail("the \(provider.rawValue) provider is unavailable on this platform; "
             + "a config that names it keeps it until another provider is chosen")
    }
    change { $0.provider = provider }
    print("provider: \(provider.rawValue)")
case "backend":
    let names = ["provider"] + QuestionBackend.sessionAgents.map(\.rawValue)
    guard arguments.count == 2, names.contains(arguments[1]) else {
        fail("usage: backend <\(names.joined(separator: " | "))>")
    }
    let name = arguments[1]
    change { config in
        // `Config.ai` is the one choice, as in Settings: a CLI, or the provider (which keeps its own
        // settings and key either way).
        if let agent = SessionAgent(rawValue: name) { config.ai = .cli(agent) } else { config.ai = .provider(config.provider) }
    }
    print("questions: \(name == "provider" ? "the provider" : "\(name) (its CLI session)")")
case "model":
    guard arguments.count == 2 else { fail("usage: model <id> (empty clears it)") }
    setModel(arguments[1], for: load().provider)
case "base-url":
    guard arguments.count == 2 else { fail("usage: base-url <url> | - (empty clears it; - reads stdin)") }
    setBaseURL(arguments[1] == "-" ? readStdin() : arguments[1], for: load().provider)
case "model-for":
    guard arguments.count == 3, let provider = Provider(rawValue: arguments[1]) else {
        fail("usage: model-for <provider> <id> (empty clears it)")
    }
    setModel(arguments[2], for: provider)
case "base-url-for":
    guard arguments.count == 3, let provider = Provider(rawValue: arguments[1]) else {
        fail("usage: base-url-for <provider> <url> | - (empty clears it; - reads stdin)")
    }
    setBaseURL(arguments[2] == "-" ? readStdin() : arguments[2], for: provider)
case "trigger":
    guard arguments.count == 2 else { fail("usage: trigger <symbol>") }
    let symbol = arguments[1]
    if let problem = Config.commandTriggerProblem(symbol) { fail("\(symbol) can't be the Magic Key: \(problem)") }
    change { $0.commandTrigger = symbol }
    print("Magic Key: \(symbol)")
case "key":
    guard arguments.count == 2 else { fail("usage: key set | clear | status") }
    keyCommand(arguments[1], for: load().provider)
case "key-for":
    guard arguments.count == 3, let provider = Provider(rawValue: arguments[1]) else {
        fail("usage: key-for <provider> set | clear | status")
    }
    keyCommand(arguments[2], for: provider)
case "default-input":
    guard arguments.count == 2, let language = Language(rawValue: arguments[1]) else {
        fail("usage: default-input <\(Language.allCases.map(\.rawValue).joined(separator: " | "))>")
    }
    change { $0.defaultInput = language }
    print("default input: \(language.rawValue)")
case "languages":
    guard arguments.count == 2 else { fail("usage: languages <zh,en,…>") }
    let codes = arguments[1].split(separator: ",").map(String.init)
    var languages: [Language] = []
    for code in codes {
        guard let language = Language(rawValue: code), !languages.contains(language) else {
            fail("\"\(code)\" is not a language, or is listed twice")
        }
        languages.append(language)
    }
    guard !languages.isEmpty else { fail("no languages given") }
    change { config in
        config.inputLanguages = languages
        // The start input is one of the offered ones, as the Mac's list keeps it: the first stands in.
        if !languages.contains(config.defaultInput) { config.defaultInput = languages[0] }
    }
    print("input languages: \(codes.joined(separator: ", "))")
case "clipboard-history":
    guard arguments.count == 2, arguments[1] == "on" || arguments[1] == "off" else {
        fail("usage: clipboard-history on | off")
    }
    let on = arguments[1] == "on"
    change { $0.clipboardHistory = on }
    print("clipboard history: \(on ? "on" : "off")")
case "clipboard-history-limit":
    guard arguments.count == 2, let limit = Int(arguments[1]),
          Config.clipboardHistoryLimits.contains(limit) else {
        fail("usage: clipboard-history-limit <\(Config.clipboardHistoryLimits.lowerBound)…\(Config.clipboardHistoryLimits.upperBound)>")
    }
    change { $0.clipboardHistoryLimit = limit }
    print("clipboard history keeps: \(limit)")
case "command-set":
    // A new command, or (with the name it had) the one being edited: its JSON definition on stdin.
    guard arguments.count <= 2 else { fail("usage: command-set [original name] < definition on stdin") }
    commandSet(original: arguments.count == 2 ? arguments[1] : nil)
case "command-delete":
    guard arguments.count == 2 else { fail("usage: command-delete <name>") }
    commandDelete(arguments[1])
case "refused-delete":
    guard arguments.count == 2 else { fail("usage: refused-delete <refused entry id, from dump>") }
    refusedDelete(arguments[1])
case "week":
    guard arguments.count == 1 else { fail("usage: week") }
    print(weekText())
case "voice":
    guard arguments.count == 2 else { fail("usage: voice on | off") }
    let on = onOff(arguments[1], "usage: voice on | off")
    change { $0.voiceInput = on }
    print("voice input: \(on ? "on" : "off")")
case "autocomplete":
    guard arguments.count == 2 else { fail("usage: autocomplete on | off") }
    let on = onOff(arguments[1], "usage: autocomplete on | off")
    change { $0.autocomplete = on }
    print("autocomplete: \(on ? "on" : "off")")
case "voice-limit":
    guard arguments.count == 2, let minutes = Int(arguments[1]),
          Config.voiceLimitMinutesRange.contains(minutes) else {
        fail("usage: voice-limit <\(Config.voiceLimitMinutesRange.lowerBound)…\(Config.voiceLimitMinutesRange.upperBound)>")
    }
    change { $0.voiceLimitMinutes = minutes }
    print("voice limit: \(minutes) minutes")
case "rewrite-styles":
    guard arguments.count == 2, let names = SettingsSupport.styleNames(fromList: arguments[1]) else {
        fail("usage: rewrite-styles <\(SettingsSupport.styleCatalogNames.joined(separator: ","))> (comma-separated, empty for none)")
    }
    change { $0.rewriteStyles = names }
    print("rewrite styles: \(names.isEmpty ? "none" : names.joined(separator: ", "))")
case "improve-translates":
    guard arguments.count == 2 else { fail("usage: improve-translates on | off") }
    let on = onOff(arguments[1], "usage: improve-translates on | off")
    change { $0.improveTranslates = on }
    print("@improve also translates: \(on ? "on" : "off")")
case "redaction":
    guard arguments.count == 2 else { fail("usage: redaction on | off") }
    let on = onOff(arguments[1], "usage: redaction on | off")
    change { $0.redaction.enabled = on }
    print("hide sensitive information: \(on ? "on" : "off")")
case "redaction-detector":
    guard arguments.count == 3 else { fail("usage: redaction-detector emails|phones|cards|keys|ips on|off") }
    let on = onOff(arguments[2], "usage: redaction-detector emails|phones|cards|keys|ips on|off")
    guard ["emails", "phones", "cards", "keys", "ips"].contains(arguments[1]) else {
        fail("usage: redaction-detector emails|phones|cards|keys|ips on|off")
    }
    change { config in
        switch arguments[1] {
        case "emails": config.redaction.emails = on
        case "phones": config.redaction.phones = on
        case "cards": config.redaction.cards = on
        case "keys": config.redaction.keys = on
        default: config.redaction.ips = on
        }
    }
    print("redaction detector \(arguments[1]): \(on ? "on" : "off")")
case "redaction-words":
    // The words are the sensitive values themselves: they arrive on stdin, never in argv where
    // every local user could read them from /proc.
    guard arguments.count == 1 || (arguments.count == 2 && arguments[1] == "-") else {
        fail("usage: redaction-words - < words (comma- or line-separated, on stdin)")
    }
    let words = RedactionSettings.words(
        from: String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self))
    change { $0.redaction.customWords = words }
    print("words to hide: \(words.count)")
case "learn-english":
    guard arguments.count == 2 else { fail("usage: learn-english on | off") }
    let on = onOff(arguments[1], "usage: learn-english on | off")
    change { $0.learnsEnglishWords = on }
    print("learn English words: \(on ? "on" : "off")")
case "install-id":
    guard arguments.count == 2 else { fail("usage: install-id on | off") }
    let on = onOff(arguments[1], "usage: install-id on | off")
    change { $0.sendsInstallID = on }
    print("update check sends the install ID: \(on ? "on" : "off")")
case "remember-questions":
    guard arguments.count == 2 else { fail("usage: remember-questions on | off") }
    let on = onOff(arguments[1], "usage: remember-questions on | off")
    change { $0.rememberQuestions = on }
    print("remember questions: \(on ? "on" : "off")")
case "agent-kind":
    guard arguments.count == 2, let kind = AgentKind(rawValue: arguments[1]) else {
        fail("usage: agent-kind <\(AgentKind.allCases.map(\.rawValue).joined(separator: " | "))>")
    }
    change { $0.agent = kind }
    print("@agent hands it to: \(kind.rawValue)")
case "agent-command":
    // `-` reads the command line from standard input (the window's way:
    // a command line can carry a token, and argv is readable by other
    // local users in /proc); the argument form stays for the terminal.
    guard arguments.count == 2 else {
        fail("usage: agent-command <command line> | - (a quote in it isn't closed, or it's empty)")
    }
    let line = arguments[1] == "-" ? readStdin() : arguments[1]
    guard let argv = CustomCommand.arguments(fromCommandLine: line) else {
        fail("usage: agent-command <command line> | - (a quote in it isn't closed, or it's empty)")
    }
    change { $0.agentCommand = argv }
    // The stdin form's value is not echoed back: not printing it is the
    // point of keeping it off argv.
    print(arguments[1] == "-" ? "custom agent command: set" : "custom agent command: \(line)")
case "claude-background":
    guard arguments.count == 2 else { fail("usage: claude-background on | off") }
    let on = onOff(arguments[1], "usage: claude-background on | off")
    change { $0.claudeInBackground = on }
    print("Claude Code in the background: \(on ? "on" : "off")")
case "agent-page-context":
    guard arguments.count == 2 else { fail("usage: agent-page-context on | off") }
    let on = onOff(arguments[1], "usage: agent-page-context on | off")
    change { $0.agentPageContext = on }
    print("@agent takes the page along: \(on ? "on" : "off")")
case "notes-destination":
    guard arguments.count == 2, let destination = NoteSettings.Destination(rawValue: arguments[1]) else {
        fail("usage: notes-destination <\(NoteSettings.Destination.allCases.map(\.rawValue).joined(separator: " | "))>")
    }
    guard destination != .notes else {
        fail("Apple Notes is unavailable on this platform; a config that names it keeps it "
             + "until folder or notion is chosen")
    }
    change { $0.notes.destination = destination }
    print("notes save to: \(destination.rawValue)")
case "notes-folder":
    guard arguments.count == 2, !arguments[1].trimmingCharacters(in: .whitespaces).isEmpty else {
        fail("usage: notes-folder <path>")
    }
    change { config in
        config.notes.folder = arguments[1]
        config.notes.destination = .folder
    }
    print("notes folder: \(arguments[1])")
case "notion-token":
    guard arguments.count == 2 else { fail("usage: notion-token set | clear | status") }
    notionToken(arguments[1])
case "extension-enabled":
    guard arguments.count == 3 else { fail("usage: extension-enabled <id> on|off") }
    extensionEnabled(arguments[1], onOff(arguments[2], "usage: extension-enabled <id> on|off"))
case "extension-folder-add":
    guard arguments.count == 2 else { fail("usage: extension-folder-add <path>") }
    change { config in
        if !config.extensionFolders.contains(arguments[1]) { config.extensionFolders.append(arguments[1]) }
    }
    print("extension folder: \(arguments[1])")
case "extension-folder-remove":
    guard arguments.count == 2 else { fail("usage: extension-folder-remove <path>") }
    change { $0.extensionFolders.removeAll { $0 == arguments[1] } }
    print("extension folder removed: \(arguments[1])")
case "suggestions":
    guard arguments.count == 2 else { fail("usage: suggestions on | off") }
    let on = onOff(arguments[1], "usage: suggestions on | off")
    change { $0.suggestions = on }
    print("suggestions: \(on ? "on" : "off")")
case "suggestions-insert":
    guard arguments.count == 2, arguments[1] == "default" || SuggestionsInsert(rawValue: arguments[1]) != nil else {
        fail("usage: suggestions-insert <\(SuggestionsInsert.allCases.map(\.rawValue).joined(separator: " | ")) | default>")
    }
    change { $0.suggestionsInsert = arguments[1] == "default" ? nil : SuggestionsInsert(rawValue: arguments[1]) }
    print("suggestion rows insert: \(arguments[1])")
case "type-out":
    guard arguments.count == 2 else { fail("usage: type-out on | off") }
    let on = onOff(arguments[1], "usage: type-out on | off")
    change { $0.typeOut = on }
    print("type out results: \(on ? "on" : "off")")
case "type-out-rate":
    guard arguments.count == 2, let rate = Double(arguments[1]) else {
        fail("usage: type-out-rate <characters a second>")
    }
    if let problem = LinuxConfigValidation.typeOutRateProblem(rate) { fail(problem) }
    change { $0.typeOutRate = rate }
    print("type-out rate: \(rate)")
case "type-out-varies":
    guard arguments.count == 2 else { fail("usage: type-out-varies on | off") }
    let on = onOff(arguments[1], "usage: type-out-varies on | off")
    change { $0.typeOutVaries = on }
    print("type-out pace varies: \(on ? "on" : "off")")
case "type-out-mistakes":
    guard arguments.count == 2 else { fail("usage: type-out-mistakes on | off") }
    let on = onOff(arguments[1], "usage: type-out-mistakes on | off")
    change { $0.typeOutMistakes = on }
    print("type-out makes typos: \(on ? "on" : "off")")
case "check-updates":
    guard arguments.count == 2 else { fail("usage: check-updates on | off") }
    let on = onOff(arguments[1], "usage: check-updates on | off")
    change { $0.checkForUpdates = on }
    print("check for updates: \(on ? "on" : "off")")
case "notify-updates":
    guard arguments.count == 2 else { fail("usage: notify-updates on | off") }
    let on = onOff(arguments[1], "usage: notify-updates on | off")
    change { $0.notifiesUpdates = on }
    print("notify about updates: \(on ? "on" : "off")")
case "app-profile":
    appProfile(Array(arguments.dropFirst()))
case "remind-fire":
    guard arguments.count == 2 else { fail("usage: remind-fire <reminder id>") }
    remindFire(arguments[1])
case "reminder-daemon":
    guard arguments.count == 1 else { fail("usage: reminder-daemon") }
    reminderDaemon()
case "ui-language":
    guard arguments.count <= 2 else { fail("usage: ui-language [zh | en | system]") }
    uiLanguageCommand(arguments.dropFirst().first)
case "test-connection":
    guard arguments.count == 1 else { fail("usage: test-connection") }
    testConnectionCommand()
case "update-check":
    guard arguments.count == 1 else { fail("usage: update-check") }
    updateCheckCommand()
case "report-issue":
    reportIssueCommand(arguments.dropFirst().joined(separator: " "))
case "pack":
    packCommand(Array(arguments.dropFirst()))
case "scheme":
    guard arguments.count <= 2 else { fail("usage: scheme [<scheme>]") }
    schemeCommand(arguments.dropFirst().first)
case "rime-sync":
    guard arguments.count == 1 else { fail("usage: rime-sync") }
    rimeSync()
case "userdict":
    guard arguments.count == 1 else { fail("usage: userdict") }
    userdictList()
case "userdict-add":
    userdictAdd(Array(arguments.dropFirst()))
case "userdict-remove":
    userdictRemove(Array(arguments.dropFirst()))
case "chinese-characters":
    guard arguments.count == 2 else { fail("usage: chinese-characters <simplified | taiwan | hongkong | system>") }
    chineseCharactersCommand(arguments[1])
case "fuzzy-pinyin":
    guard arguments.count == 2 else { fail("usage: fuzzy-pinyin <z-zh,c-ch,…> (comma-separated, empty for none)") }
    fuzzyPinyinCommand(arguments[1])
case "output-languages":
    guard arguments.count == 2 else { fail("usage: output-languages <en,zh,…> (comma-separated, in order)") }
    outputLanguagesCommand(arguments[1])
case "candidate-layout":
    guard arguments.count == 2 else { fail("usage: candidate-layout <horizontal | vertical>") }
    candidateLayoutCommand(arguments[1])
case "use-selection":
    guard arguments.count == 2 else { fail("usage: use-selection on | off") }
    useSelectionCommand(arguments[1])
case "action-key":
    guard arguments.count == 2 else { fail("usage: action-key <enter | optionTap | optionSpace | space>") }
    actionKeyCommand(arguments[1])
case "aws-profile":
    guard arguments.count == 2 else { fail("usage: aws-profile <profile name in ~/.aws>") }
    awsProfileCommand(arguments[1])
case "removed-candidate-restore":
    guard arguments.count == 2 else { fail("usage: removed-candidate-restore <candidate text>") }
    removedCandidateRestoreCommand(arguments[1])
case "english-word-add":
    guard arguments.count >= 2 else { fail("usage: english-word-add <word[, word…]> | - < words on stdin") }
    // The window sends the words on stdin, as redaction-words does: a word pasted by
    // mistake that looks like a key is refused by the add, and never sat in argv.
    englishWordAddCommand(arguments[1] == "-" && arguments.count == 2
        ? readStdin() : arguments.dropFirst().joined(separator: " "))
case "english-word-remove":
    guard arguments.count == 2 else { fail("usage: english-word-remove <word>") }
    englishWordRemoveCommand(arguments[1])
case "notion-resolve":
    guard arguments.count == 2 else { fail("usage: notion-resolve <Notion page or database link>") }
    notionResolveCommand(arguments[1])
default:
    fail("unknown command \"\(command)\" — show | dump | week | provider | backend | model | base-url | model-for | base-url-for | trigger | key | key-for | default-input | languages | clipboard-history | clipboard-history-limit | command-set | command-delete | refused-delete | voice | voice-limit | rewrite-styles | improve-translates | redaction | redaction-detector | redaction-words | learn-english | install-id | remember-questions | agent-kind | agent-command | claude-background | agent-page-context | notes-destination | notes-folder | notion-token | extension-enabled | extension-folder-add | extension-folder-remove | suggestions | suggestions-insert | type-out | type-out-rate | type-out-varies | type-out-mistakes | check-updates | notify-updates | app-profile | remind-fire | reminder-daemon | ui-language | test-connection | update-check | report-issue | pack | scheme | rime-sync | userdict | userdict-add | userdict-remove | chinese-characters | fuzzy-pinyin | output-languages | candidate-layout | use-selection | action-key | aws-profile | removed-candidate-restore | english-word-add | english-word-remove | notion-resolve")
}
