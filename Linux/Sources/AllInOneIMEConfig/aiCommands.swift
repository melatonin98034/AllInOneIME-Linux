import AllInOneIMECore
import AllInOneIMELinux
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The AI page's commands' helpers (`main.swift` dispatches to them): provider/model/base-URL/key
/// writes through the same core calls the Mac's Settings makes.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("allinoneime-config: \(message)\n".utf8))
    exit(1)
}

/// The settings as they stand. With no config file yet this is a new
/// user's (`LinuxConfigAdapt.freshConfig`: Chinese and English on,
/// fields starting in Chinese), so the window's first dump already
/// shows Chinese checked and Start input = Chinese — what the engine
/// types meanwhile — instead of the core's English-only fresh config,
/// which a first save would then have written down as the user's word.
func load() -> Config {
    guard FileManager.default.fileExists(atPath: Config.defaultURL.path) else {
        return LinuxConfigAdapt.freshConfig()
    }
    // Without the engine's supplied `@edit` where an older first save
    // wrote it down: Settings must not list it as the user's own
    // (`LinuxConfigAdapt.withoutSuppliedEdit`).
    do { return LinuxConfigAdapt.withoutSuppliedEdit(try Config.load()) }
    catch { fail("the config can't be read: \(error.localizedDescription)") }
}

func change(_ body: (inout Config) throws -> Void) {
    do {
        // The first save writes the new user's config whole before the
        // change, for the same reason `load` reads it that way: without
        // this, `Config.change` on a missing file writes the core's
        // English-only fresh config, and Chinese — on in the engine and
        // shown checked in the window — would silently turn off.
        if !FileManager.default.fileExists(atPath: Config.defaultURL.path) {
            try LinuxConfigAdapt.freshConfig().writeIfMissing()
        }
        // The supplied `@edit` an older first save wrote down leaves
        // the file at the next save, whatever the save is for: it is
        // the engine's, and Settings deleting it only had it supplied
        // again. A user's own `edit` stands (`withoutSuppliedEdit`).
        _ = try Config.change { config in
            try body(&config)
            config = LinuxConfigAdapt.withoutSuppliedEdit(config)
        }
    } catch { fail("the config can't be written: \(error.localizedDescription)") }
}

/// The providers an API key is kept for (Bedrock reads `~/.aws`, the cloud its sign-in, Apple's model none).
let keyedProviders: [Provider] = [.anthropic, .gemini, .openai]

func keyStatus(_ provider: Provider, in config: Config) -> String {
    guard keyedProviders.contains(provider) else { return "no key (not an API-key provider)" }
    switch APIKeys.source(provider).sent(by: provider, in: config) {
    case .keychain: return "set (kept in the secret store)"
    case let .environment(name): return "set (from $\(name))"
    case .none: return "not set"
    }
}

func keyStatus(_ provider: Provider) -> String { keyStatus(provider, in: load()) }

/// Sets one provider's model, whichever provider is current (the settings window edits them all from one
/// page; the one-provider `model` below is the terminal's shorthand). An empty value clears it
/// (the provider's default stands in), as the window's empty field does — except Bedrock,
/// whose model has no default to clear to. Validation happens before `Config.change`, never
/// by `fail` inside its closure (which would exit mid-write with the lock held).
func setModel(_ model: String, for provider: Provider) {
    guard provider != .hosted, provider != .apple else {
        fail("the \(provider.rawValue) provider's model is not chosen on Linux (unavailable on this platform)")
    }
    let normalized: String?
    switch LinuxConfigValidation.normalizedModel(model) {
    case let .value(value): normalized = value
    case let .problem(problem): fail(problem)
    }
    if provider == .bedrock, normalized == nil {
        fail("the bedrock model can't be cleared; give a model id")
    }
    change { config in
        switch provider {
        case .bedrock: config.modelId = normalized ?? config.modelId
        case .anthropic: config.anthropic.model = normalized
        case .gemini: config.gemini.model = normalized
        case .openai: config.openai.model = normalized
        case .hosted, .apple: break  // refused above, before the change
        }
    }
    print("model for \(provider.rawValue): \(normalized ?? "(cleared; the default stands in)")")
}

/// Sets one API-key provider's base URL, whichever provider is current. An empty value
/// clears it; a value with credentials, a query, or plain http off this machine is refused
/// (`LinuxConfigValidation.normalizedBaseURL`).
func setBaseURL(_ url: String, for provider: Provider) {
    guard keyedProviders.contains(provider) else {
        fail("the \(provider.rawValue) provider has no base URL to set")
    }
    let normalized: String?
    switch LinuxConfigValidation.normalizedBaseURL(url) {
    case let .value(value): normalized = value
    case let .problem(problem): fail(problem)
    }
    change { config in
        switch provider {
        case .anthropic: config.anthropic.baseURL = normalized
        case .gemini: config.gemini.baseURL = normalized
        case .openai: config.openai.baseURL = normalized
        case .bedrock, .hosted, .apple: break  // refused above, before the change
        }
    }
    print("base URL for \(provider.rawValue): \(LinuxConfigValidation.redactedBaseURL(normalized))")
}

/// Keeps, removes or reports one provider's API key, whichever provider is current.
func keyCommand(_ action: String?, for provider: Provider) {
    guard keyedProviders.contains(provider) else { fail("the \(provider.rawValue) provider keeps no API key") }
    switch action {
    case "set":
        if isatty(STDIN_FILENO) != 0 {
            FileHandle.standardError.write(Data(
                "Paste the API key, then press Ctrl-D (it is read from standard input, never an argument):\n".utf8))
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let key = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { fail("no key on standard input") }
        do { try APIKeys.save(key, for: provider) } catch { fail("the key can't be kept: \(error.localizedDescription)") }
        print("API key for \(provider.rawValue): kept in the secret store")
    case "clear":
        do { try APIKeys.remove(provider) } catch { fail("the key can't be removed: \(error.localizedDescription)") }
        print("API key for \(provider.rawValue): removed")
    case "status":
        print("API key: \(keyStatus(provider))")
    default:
        fail("usage: key set | clear | status")
    }
}

func show(_ config: Config) {
    let provider = config.provider
    let settings = config.settings(for: provider)
    print("provider: \(provider.rawValue)")
    print("model: \(settings.model ?? "—")")
    if keyedProviders.contains(provider) { print("base URL: \(LinuxConfigValidation.redactedBaseURL(settings.baseURL))") }
    print("API key: \(keyStatus(provider))")
    print("Magic Key: \(config.commandTrigger)")
    print("questions: \(config.questionSessionAgent.map { "\($0.rawValue) (its CLI session)" } ?? "the provider")")
    print("config: \(Config.defaultURL.path)")
}
