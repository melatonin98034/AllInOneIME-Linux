import AllInOneIMECore
import AllInOneIMELinux
import Foundation

/// The settings window's view of the config, as JSON: everything its pages show, read through the same
/// calls the window's writes go through (`Config.load` here, `Config.change` and `APIKeys` for the
/// writes), so the window never parses `config.json` itself and can never disagree with the engine about
/// what is set. Raw values are what's written (an empty string where a field is unset and the provider's
/// default stands in); the defaults ride along for the fields' placeholders.
func dumpJSON(_ config: Config) -> String {
    func keyState(_ provider: Provider) -> String {
        guard keyedProviders.contains(provider) else { return "not-applicable" }
        switch APIKeys.source(provider).sent(by: provider, in: config) {
        case .keychain: return "keychain"
        case .environment: return "environment"
        case .none: return "none"
        }
    }

    func providerEntry(_ provider: Provider) -> [String: Any] {
        let raw: ProviderSettings?
        switch provider {
        case .bedrock: raw = ProviderSettings(model: config.modelId)
        case .anthropic: raw = config.anthropic
        case .gemini: raw = config.gemini
        case .openai: raw = config.openai
        case .hosted, .apple: raw = nil
        }
        return [
            "name": provider.rawValue,
            "displayName": provider.displayName,
            "keyed": keyedProviders.contains(provider),
            "model": raw?.model ?? config.settings(for: provider).model ?? "",
            "modelIsSet": raw?.model != nil,
            "defaultModel": ProviderSettings.defaults(for: provider).model ?? "",
            // Redacted: the dump is read by the window, but also lands in logs and bug
            // reports, and a base URL's path can carry a gateway token. The window shows
            // this and sends a base-url step only where the field was actually edited
            // (or emptied, to clear) — an untouched redacted value is never written back.
            "baseURL": raw?.baseURL.map { LinuxConfigValidation.redactedBaseURL($0) } ?? "",
            "baseURLIsSet": raw?.baseURL != nil,
            "defaultBaseURL": ProviderSettings.defaults(for: provider).baseURL ?? "",
            "keyState": keyState(provider),
        ]
    }

    let view: [String: Any] = [
        "configPath": Config.defaultURL.path,
        "provider": config.provider.rawValue,
        "providers": Provider.allCases.map(providerEntry),
        "backend": config.questionSessionAgent?.rawValue ?? "provider",
        "backends": ["provider"] + QuestionBackend.sessionAgents.map(\.rawValue),
        "autocomplete": config.autocomplete,
        "uiLanguage": config.uiLanguage ?? "system",
        "trigger": config.commandTrigger,
        "triggers": Config.commandTriggers,
        "defaultInput": config.defaultInput.rawValue,
        "inputLanguages": config.inputLanguages.map(\.rawValue),
        // Both names, as the output languages carry theirs: the window
        // picks by the interface language in force (Chinese/English
        // only on Linux). `name` stays for older windows.
        "languages": Language.allCases.map {
            ["code": $0.rawValue, "name": $0.displayName,
             "nameZh": $0.displayName, "nameEn": $0.englishName]
        },
        "clipboardHistory": [
            "on": config.clipboardHistoryOn,
            "limit": config.clipboardHistoryKept,
            "minLimit": Config.clipboardHistoryLimits.lowerBound,
            "maxLimit": Config.clipboardHistoryLimits.upperBound,
        ],
    ].merging(pagesDump(config)) { _, new in new }
        .merging(SettingsSupport.inputFieldsDump(
            config, awsProfileNames: AIConfig.awsProfiles().map(\.name),
            rimeFolder: LinuxPaths.rimeUserDir.path)) { _, new in new }
    // A dump that can't be encoded is an error the window must hear (its exit code and
    // stderr), never a silent "{}" it would render as every setting at its default.
    guard let data = try? JSONSerialization.data(withJSONObject: view, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
        fail("the settings can't be written as JSON")
    }
    return text
}
