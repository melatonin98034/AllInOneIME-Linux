import AllInOneIMECore
import Foundation

/// The new-issue address for a report made outside a session (the config tool's `report-issue`, the
/// settings window's About page): the same report `@reportissue` files — the core's `IssueReport`
/// over this shell's diagnostics (`LinuxIssueDiagnostics`). Built directly, not through a whole
/// `SessionServices`: making one starts the week's store, the clipboard history and the converter
/// for the sake of two counts. The counts are the same plugin/extension scans
/// the settings dump makes — counted, never hardcoded as none.
/// What goes in the URL is the core's diagnostics as it sanitizes them — the provider's kind, a
/// public model's id or "custom", counts, switches — never a base URL, a key, a command's text or
/// a path; the title is the user's own, as a report's title is.
public enum LinuxIssueReport {
    public static func url(title: String, config: Config,
                           plugins: Int? = nil, extensions: Int? = nil) -> URL {
        let pluginCount = plugins ?? PluginStore.load().plugins.count
        let extensionCount = extensions
            ?? ExtensionStore.load(ExtensionStore.folders(config, found: [])).commands.count
        let diagnostics = LinuxIssueDiagnostics.diagnostics(config: config, plugins: pluginCount,
                                                            extensions: extensionCount)
        return IssueReport(title: title, diagnostics: diagnostics).url
    }
}
