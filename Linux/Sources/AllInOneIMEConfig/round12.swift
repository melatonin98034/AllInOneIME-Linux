import AllInOneIMECore
import AllInOneIMELinux
import Foundation

/// The twelfth round's commands: the settings' interface language, the AI page's Test Connection,
/// the About page's update check and Report Issue, and the language packs Quick's data comes from.
/// Each is the same call the Mac's surface makes (the core's own), printed as one line the settings
/// window can show; the two that wait on the network wait on a semaphore because this tool's whole
/// job is to wait — it is not the input method's thread (the repo's rule 6 is the engine's).

/// Runs an async body to its end and hands its value back (this tool only; see the header).
func awaitResult<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = LockedBox<T?>(nil)
    Task.detached {
        let value = await body()
        box.withLock { $0 = value }
        semaphore.signal()
    }
    semaphore.wait()
    return box.withLock { $0 }!
}

/// `ui-language`: the interface language the settings and panels speak (`Config.uiLanguage`): a
/// setting of "zh" (简体中文）, "en", or the system's, shown when no value is given.
func uiLanguageCommand(_ value: String?) {
    guard let value else {
        let config = load()
        print("interface language: \(config.uiLanguage ?? "system")")
        return
    }
    switch value {
    case "zh", "en":
        change { $0.uiLanguage = value }
        print("interface language: \(value)")
    case "system":
        change { $0.uiLanguage = nil }
        print("interface language: system")
    default:
        fail("usage: ui-language [zh | en | system]")
    }
}

/// `test-connection`: the AI page's Test button — the core's own test of the provider as configured
/// (`SettingsStore.testConnection`), its line printed as the settings window shows it.
func testConnectionCommand() {
    let config = load()
    let status = awaitResult {
        await SettingsStore.testConnection(config) { try await AWSCredentialResolver.shared.resolve(profile: $0) }
    }
    switch status {
    case let .passed(line):
        print("connection test: passed — \(line.replacingOccurrences(of: "\n", with: " · "))")
    case let .failed(line):
        print("connection test: failed — \(line)")
        exit(1)
    case .idle, .running:
        fail("connection test: no answer")
    }
}

/// `update-check`: the About page's check — the signed manifest read through the core's `Updater`
/// (`LinuxUpdateCheck.checkNow`), this build's version against its newest.
func updateCheckCommand() {
    guard let result = awaitResult({ await LinuxUpdateCheck.checkNow() }) else {
        print("update check: the update server couldn't be reached")
        exit(1)
    }
    switch result.availability {
    case .upToDate:
        print("update check: \(result.current) is the newest version")
    case .available:
        print("update check: \(result.latest) is available (this is \(result.current)) — install the new package to update")
    case .needsNewerSystem:
        print("update check: \(result.latest) needs a newer system than this one (this is \(result.current))")
    }
}

/// `report-issue`: the About page's Report Issue — the new-issue address with this machine's
/// diagnostics in it (`LinuxIssueReport`), printed for the window to open.
func reportIssueCommand(_ title: String) {
    print(LinuxIssueReport.url(title: title, config: load()).absoluteString)
}

/// `pack`: the language packs — what the catalog offers and what is installed, and installing one
/// (the Chinese pack carries Quick's data; `LinuxPackRimeData` links it where librime reads it).
func packCommand(_ rest: [String]) {
    switch rest.first {
    case "list", nil:
        let store = LanguagePackStore()
        for pack in LanguagePack.catalog {
            let installed = store.installed(pack).map { "installed \($0.version)" } ?? "not installed"
            print("\(pack.id): \(installed)")
        }
    case "install":
        guard rest.count == 2, let pack = LanguagePack.catalog.first(where: { $0.id == rest[1] }) else {
            fail("usage: pack install <\(LanguagePack.catalog.map(\.id).joined(separator: " | "))>")
        }
        let outcome = awaitResult { () async -> String in
            do {
                let record = try await LanguagePackLibrary().install(pack)
                return "installed \(record.id) \(record.version)"
            } catch {
                return "failed: \(error.localizedDescription)"
            }
        }
        print("pack \(pack.id): \(outcome)")
        if outcome.hasPrefix("failed") { exit(1) }
    default:
        fail("usage: pack [list | install <id>]")
    }
}
