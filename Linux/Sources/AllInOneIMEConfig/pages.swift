import AllInOneIMECore
import AllInOneIMELinux
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The commands behind the settings window's Commands, Week, More and About pages, as `main.swift`'s
/// are the AI and General pages': every read and write through the core's own calls (`Config.change`,
/// `CustomCommand.saving`, `NotionAPI`, `WeekStats`), so the window, this tool and the Mac's Settings
/// all leave the same file and stores behind. Validation that a page shares with the tests lives in
/// the library (`SettingsSupport`); what is only this tool's (argument shapes, printing) lives here.

/// `on` or `off` as a Bool; anything else is a usage error.
func onOff(_ text: String, _ usage: String) -> Bool {
    guard text == "on" || text == "off" else { fail(usage) }
    return text == "on"
}

/// Reads standard input whole (a custom command's JSON, a token): the tool's one place for it besides
/// the API key's (`keyCommand`).
func readStdin() -> String {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The installed plugins' names (the core's own scan of its plugins folder): custom commands may not
/// take one, as the Mac's editor checks.
func pluginNames() -> [String] { PluginStore.load().plugins.map(\.name) }

/// Saves the custom command whose JSON is on standard input, over the one named `original` (nil: a
/// new one). The definition is decoded as the config file holds it, checked by the core's rules
/// (`SettingsSupport.problem`), and saved by the core's editing rule — never by list position.
func commandSet(original: String?) {
    let text = readStdin()
    guard let data = text.data(using: .utf8),
          let command = try? JSONDecoder().decode(CustomCommand.self, from: data) else {
        fail("the command on standard input isn't a command definition (JSON, as config.json holds one)")
    }
    // Checked against the config as it stands inside the change's lock, not a copy read
    // before it: another writer between the check and the save could otherwise take the
    // name (or a plugin appear) and this save would land over it unchecked.
    var problem: String?
    var saved: [CustomCommand]?
    change { config in
        problem = SettingsSupport.problem(of: command, editing: original, in: config,
                                          pluginNames: pluginNames())
        guard problem == nil else { return }
        saved = SettingsSupport.saving(command, as: original, in: config)
        if let saved { config.customCommands = saved }
    }
    if let problem { fail("the command can't be saved: \(problem)") }
    guard saved != nil else { fail("another command has the name \"\(command.name)\" by now") }
    print("command: \(command.name) saved")
}

/// Removes the custom command named `name`, by the core's editing rule.
func commandDelete(_ name: String) {
    let config = load()
    guard config.customCommands.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
        fail("there is no custom command named \"\(name)\"")
    }
    change { $0.customCommands = CustomCommand.removing(name, from: $0.customCommands) }
    print("command: \(name) removed")
}

/// Removes one refused entry (one the file holds that this version can't read), by its
/// stable id (`LinuxConfigValidation.refusedID`, as the dump names it) — never by its
/// place in the list, which another writer can shift between the window showing the row
/// and the click removing whatever slid into its place. The match is re-found inside the
/// change's lock.
func refusedDelete(_ id: String) {
    guard id.count == 16, id.allSatisfy({ $0.isHexDigit }) else {
        fail("usage: refused-delete <refused entry id, from dump>")
    }
    var removed = false
    change { config in
        guard let index = config.refusedCustomCommands
            .firstIndex(where: { LinuxConfigValidation.refusedID($0) == id }) else { return }
        config.refusedCustomCommands.remove(at: index)
        removed = true
    }
    guard removed else { fail("there is no refused entry with id \(id)") }
    print("refused entry \(id): removed")
}

/// The Notion token for `@note`, kept where the core keeps it (`NotionAPI`: the secret store through
/// `APIKeys`, never the config file), as the Mac's Notes section does.
func notionToken(_ action: String?) {
    switch action {
    case "set":
        if isatty(STDIN_FILENO) != 0 {
            FileHandle.standardError.write(Data(
                "Paste the Notion token, then press Ctrl-D (read from standard input):\n".utf8))
        }
        let token = readStdin()
        guard !token.isEmpty else { fail("no token on standard input") }
        do { try NotionAPI.saveToken(token) } catch { fail("the token can't be kept: \(error.localizedDescription)") }
        print("Notion token: kept in the secret store")
    case "clear":
        do { try NotionAPI.removeToken() } catch { fail("the token can't be removed: \(error.localizedDescription)") }
        print("Notion token: removed")
    case "status":
        print("Notion token: \(NotionAPI.loadToken() != nil ? "set (kept in the secret store)" : "not set")")
    default:
        fail("usage: notion-token set | clear | status")
    }
}

/// Sets one app's profile field, or removes the app's profile. The profile is changed through the
/// core's own per-app rule (`Config.changeProfile`, which keeps one key per app and drops a profile
/// left setting nothing where the field's own rule says so).
func appProfile(_ arguments: [String]) {
    guard arguments.count >= 2 else {
        fail("usage: app-profile <app id> no-ai on|off | suggestions-insert <choice|off|default> | delete")
    }
    let app = arguments[0]
    // On Linux the engine is told the window's WM_CLASS, so that is what a profile key
    // must be able to be (a Mac bundle id fits the same shape).
    guard LinuxConfigValidation.isAppID(app) else {
        fail("\"\(app)\" can't be an app's id (on Linux: its WM_CLASS, like firefox or org.gnome.Nautilus)")
    }
    switch arguments[1] {
    case "delete":
        guard arguments.count == 2 else { fail("usage: app-profile <app id> delete") }
        change { $0.removeProfile(for: app) }
        print("app profile: \(app) removed")
    case "no-ai":
        guard arguments.count == 3 else { fail("usage: app-profile <app id> no-ai on|off") }
        let on = onOff(arguments[2], "usage: app-profile <app id> no-ai on|off")
        change { config in config.changeProfile(for: app, dropsEmpty: true) { $0.noAI = on ? true : nil } }
        print("app profile: \(app) no AI \(on ? "on" : "off")")
    case "suggestions-insert":
        guard arguments.count == 3 else { fail("usage: app-profile <app id> suggestions-insert <choice|off|default>") }
        let choice = arguments[2]
        guard choice == "default" || AppInsertChoice(rawValue: choice) != nil else {
            fail("usage: app-profile <app id> suggestions-insert <\(AppInsertChoice.offered.map(\.rawValue).joined(separator: " | ")) | default>")
        }
        change { config in
            config.changeProfile(for: app, dropsEmpty: true) {
                $0.insertChoice = choice == "default" ? nil : AppInsertChoice(rawValue: choice)
            }
        }
        print("app profile: \(app) suggestions insert: \(choice)")
    default:
        fail("usage: app-profile <app id> no-ai on|off | suggestions-insert <choice|off|default> | delete")
    }
}

/// An extension command's or bundle's switch: its id in (off) or out of (on) `disabledExtensions`,
/// the same list the Mac's Commands page writes.
func extensionEnabled(_ id: String, _ on: Bool) {
    change { config in
        config.disabledExtensions.removeAll { $0 == id }
        if !on { config.disabledExtensions.append(id) }
    }
    print("extension \(id): \(on ? "on" : "off")")
}

/// The week's counts as the tool prints them (`week`): the same view the dump carries.
func weekText() -> String {
    let data = try? Data(contentsOf: SettingsSupport.weekFileURL)
    let view: [String: Any] = [
        "current": weekViewJSON(SettingsSupport.weekView(from: data, week: .current)),
        "previous": weekViewJSON(SettingsSupport.weekView(from: data, week: .previous)),
        "file": SettingsSupport.weekFileURL.path,
        "counted": data != nil,
    ]
    guard let encoded = try? JSONSerialization.data(withJSONObject: view, options: [.sortedKeys]),
          let text = String(data: encoded, encoding: .utf8) else {
        fail("the week's counts can't be written as JSON")
    }
    return text
}

/// A `WeekView` as a JSON-ready dictionary (the dump's and `week`'s one shape).
func weekViewJSON(_ view: SettingsSupport.WeekView) -> [String: Any] {
    [
        "days": view.days.map { ["date": $0.date, "count": $0.commandCount, "today": $0.isToday, "future": $0.isFuture] },
        "commandCount": view.commandCount,
        "aiCommandCount": view.aiCommandCount,
        "charactersTyped": view.charactersTyped,
        "clipboardPasteCount": view.clipboardPasteCount,
        "distinctAppCount": view.distinctAppCount,
        "daysUsed": view.daysUsed,
        "topCommands": view.topCommands.map { ["id": $0.id, "source": $0.source, "count": $0.count] },
        "otherCount": view.otherCount,
        "otherTotal": view.otherTotal,
        "comparisonPercent": view.comparisonPercent ?? NSNull(),
        "isFirstWeek": view.isFirstWeek,
        "firstRecordedDay": view.firstRecordedDay ?? NSNull(),
    ]
}
