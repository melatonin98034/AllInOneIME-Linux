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
            "baseURL": raw?.baseURL ?? "",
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
        "trigger": config.commandTrigger,
        "triggers": Config.commandTriggers,
        "defaultInput": config.defaultInput.rawValue,
        "inputLanguages": config.inputLanguages.map(\.rawValue),
        "languages": Language.allCases.map { ["code": $0.rawValue, "name": $0.displayName] },
        "clipboardHistory": [
            "on": config.clipboardHistoryOn,
            "limit": config.clipboardHistoryKept,
            "minLimit": Config.clipboardHistoryLimits.lowerBound,
            "maxLimit": Config.clipboardHistoryLimits.upperBound,
        ],
    ].merging(pagesDump(config)) { _, new in new }
    guard let data = try? JSONSerialization.data(withJSONObject: view, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else { return "{}" }
    return text
}
