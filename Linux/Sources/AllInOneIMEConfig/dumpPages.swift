import AllInOneIMECore
import AllInOneIMELinux
import Foundation

/// The dump's sections for the Commands, Week, More and About pages (`pages.swift` has their write
/// commands): read through the same core calls those commands write through — the config for most,
/// the core's own scans for the plugins and extensions (`PluginStore.load`, `ExtensionStore.load`,
/// over the folders the config names; nothing is "found" here, as there is no Spotlight to find
/// Raycast scripts with), and the week's file for the stats. Kept apart from `dump.swift` so each
/// stays within the size the repository allows a file.
func pagesDump(_ config: Config) -> [String: Any] {
    func jsonObject(_ data: Data) -> Any {
        (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()
    }

    func commandEntry(_ command: CustomCommand) -> Any {
        guard let data = try? JSONEncoder().encode(command) else { return NSNull() }
        return jsonObject(data)
    }

    let plugins = PluginStore.load()
    let folders = ExtensionStore.folders(config, found: [])
    let index = ExtensionStore.load(folders)
    let weekData = try? Data(contentsOf: SettingsSupport.weekFileURL)

    return [
        "customCommands": config.customCommands.map(commandEntry),
        "refusedCommands": config.refusedCustomCommands.map {
            ["id": LinuxConfigValidation.refusedID($0), "name": $0.name ?? NSNull(),
             "reason": $0.reason.description] as [String: Any]
        },
        "unreadCommandNames": config.unreadCustomCommandNames,
        "commandTypes": ["prompt", "run", "terminal", "link", "snippet", "suggestions"],
        "agent": [
            "kind": config.agent.rawValue,
            "kinds": AgentKind.allCases.map(\.rawValue),
            "command": CustomCommand.commandLine(config.agentCommand),
            "claudeInBackground": config.claudeInBackground,
            "pageContext": config.agentPageContext,
        ],
        "notes": [
            "destination": config.notes.destination.rawValue,
            "folder": config.notes.folder ?? "",
            "notionLabel": config.notes.notion?.label(language: "en") ?? NSNull(),
            "notionTokenSet": NotionAPI.loadToken() != nil,
        ],
        "plugins": plugins.plugins.map {
            ["name": $0.name, "version": $0.manifest.version, "type": $0.manifest.type.rawValue,
             "summary": $0.manifest.summary?.en ?? "", "local": $0.isLocal]
        },
        "skippedPlugins": plugins.skipped.map { ["folder": $0.folder, "reason": $0.reason] },
        "extensions": index.commands.map {
            ["id": $0.id, "name": $0.name, "title": $0.title, "bundle": $0.source.bundleName ?? NSNull(),
             "enabled": !config.disabledExtensions.contains($0.id)] as [String: Any]
        },
        "extensionBundles": index.bundles.map {
            ["name": $0.name, "title": $0.title, "version": $0.version ?? "", "author": $0.author ?? "",
             "enabled": !config.disabledExtensions.contains($0.name)]
        },
        "skippedExtensions": index.skipped.map {
            ["file": $0.file.lastPathComponent, "problem": "\($0.problem)"]
        },
        "extensionFolders": config.extensionFolders,
        "voice": [
            "on": config.voiceInput,
            "limitMinutes": Config.clampedVoiceLimit(config.voiceLimitMinutes),
            "limitChoices": config.voiceLimitChoices,
        ],
        "rewriteStyles": [
            "catalog": RewriteStyle.catalog.map { ["name": $0.name, "summary": $0.summary] },
            "enabled": RewriteStyle.resolve(config.rewriteStyles).map(\.name),
            "improveTranslates": config.improveTranslates,
        ],
        "redaction": [
            "enabled": config.redaction.enabled,
            "emails": config.redaction.emails,
            "phones": config.redaction.phones,
            "cards": config.redaction.cards,
            "keys": config.redaction.keys,
            "ips": config.redaction.ips,
            "words": config.redaction.customWords,
        ],
        "privacy": [
            "learnsEnglishWords": config.learnsEnglishWords,
            "sendsInstallID": config.sendsInstallID,
            "rememberQuestions": config.rememberQuestions,
        ],
        "suggestions": [
            "on": config.suggestions != false,
            "insert": config.suggestionsInsert?.rawValue ?? NSNull(),
            "insertChoices": SuggestionsInsert.offered.map(\.rawValue),
        ],
        "typeOut": [
            "on": config.typeOut,
            "rate": config.typeOutRate,
            "varies": config.typeOutVaries,
            "mistakes": config.typeOutMistakes,
        ],
        "updates": [
            "check": config.checkForUpdates,
            "notify": config.notifiesUpdates,
        ],
        "appProfiles": config.appProfiles.keys.sorted().map { app in
            let profile = config.appProfiles[app] ?? AppProfile()
            return ["app": app, "noAI": profile.noAI ?? false,
                    "insert": profile.insertChoice?.rawValue ?? NSNull()] as [String: Any]
        },
        "week": [
            "current": weekViewJSON(SettingsSupport.weekView(from: weekData, week: .current)),
            "previous": weekViewJSON(SettingsSupport.weekView(from: weekData, week: .previous)),
            "file": SettingsSupport.weekFileURL.path,
            "counted": weekData != nil,
        ],
        // The Dictionary page's table: the entries of the one dictionary it edits, read from the
        // store's table (`LinuxUserDictionary`), and the names of any others the store holds (the
        // Mac's imports), which this window lists but doesn't edit.
        "userdict": userdictJSON(),
        "about": [
            "name": "AllInOneIME",
            "version": SettingsSupport.version,
            "configPath": Config.defaultURL.path,
            "dataPath": CorePaths.dataDir.path,
            "pluginsPath": PluginStore.directory.path,
        ],
    ]
}

/// The Dictionary page's entries, or the reason they can't be read: an unreadable dictionary
/// shown as an empty one invites the page to replace it, so the error is said, not swallowed.
private func userdictJSON() -> [String: Any] {
    do {
        return [
            "entries": try LinuxUserDictionary.entries().map {
                ["text": $0.text, "code": $0.code, "weight": $0.weight]
            },
            "others": (try? LinuxUserDictionary.dictionaries())?
                .filter { $0.name != LinuxUserDictionary.dictionaryName }
                .map { ["name": $0.name, "count": $0.entryCount] } ?? [],
        ]
    } catch {
        return ["entries": [], "others": [], "error": error.localizedDescription]
    }
}
