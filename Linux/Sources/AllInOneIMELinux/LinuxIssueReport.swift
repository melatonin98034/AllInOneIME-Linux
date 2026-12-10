import AllInOneIMECore
import Foundation

/// The new-issue address for a report made outside a session (the config tool's `report-issue`, the
/// settings window's About page): the same report `@reportissue` files — the core's `IssueReport`
/// over this shell's diagnostics (`LinuxIssueDiagnostics`), the plugin and extension counts taken
/// the session's own way (`InputSession` asks the services for them the same way).
public enum LinuxIssueReport {
    public static func url(title: String, config: Config) -> URL {
        let services = SessionServices.linux(engine: StandInEngine())
        let diagnostics = services.issueDiagnostics(config, services.plugins(false).count,
                                                    services.loadExtensions(config, false).commands.count)
        return IssueReport(title: title, diagnostics: diagnostics).url
    }
}
