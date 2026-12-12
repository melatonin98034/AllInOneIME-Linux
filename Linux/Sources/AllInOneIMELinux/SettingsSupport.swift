import AllInOneIMECore
import Foundation

/// The pieces of the settings surfaces beyond the AI and General pages (Commands, This Week, More,
/// About) that are logic rather than wiring: the custom-command editor's validation (the core's own
/// rules, as the Mac's editor applies them), the rewrite-style list's parsing, the week's counts read
/// back from their file, and the version the About page shows. The config tool
/// (`Sources/AllInOneIMEConfig`) and its tests both use these, so a rule lives once, here, over the
/// core's calls — never re-derived in the tool or the window.
public enum SettingsSupport {
    // MARK: Custom commands

    /// Why `command` can't be saved over the one named `original` (nil: one being added) in `config`,
    /// in words for the person editing it; nil when it can. The check is the core's
    /// (`CustomCommand.problem(among:plugins:unread:trigger:)`, against the other commands, the
    /// installed plugins' names and the names this version keeps unread), as the Mac's editor runs it.
    public static func problem(of command: CustomCommand, editing original: String?, in config: Config,
                               pluginNames: [String]) -> String? {
        let others = CustomCommand.others(than: original, in: config.customCommands)
        guard let problem = command.problem(among: others, plugins: pluginNames,
                                            unread: config.unreadCustomCommandNames,
                                            trigger: config.commandTrigger) else { return nil }
        return describe(problem)
    }

    /// A `CustomCommand.Problem` in words (the Mac's editor words its own through `UIText`; the kinds
    /// and the order are the core's).
    public static func describe(_ problem: CustomCommand.Problem) -> String {
        switch problem {
        case .emptyName: return "give the command a name"
        case .nameNotLetters: return "the name may only be letters (at most 24)"
        case .nameTaken: return "another command already has this name"
        case .emptyPrompt: return "write the instruction for the AI"
        case .emptyCommand: return "write the program to run"
        case .unbalancedQuote: return "a quote in the command line isn't closed"
        case let .link(linkProblem): return "the web address can't be used: \(linkProblem)"
        case .emptyText: return "write the text to insert"
        case .twoCursors: return "the text may have {cursor} only once"
        case .badPrefix: return "the prefix must be 1–16 letters, digits or . _ - #, not starting with the Magic Key"
        case let .prefixIsMagicKey(trigger): return "the prefix may not start with the Magic Key (\(trigger))"
        case .badTemplate: return "an insert template has a { that isn't closed"
        case .timeoutTooLong: return "the time limit is longer than a suggestion source may take"
        case let .suggestions(reason): return reason
        }
    }

    /// `config`'s custom commands with `command` saved over the one named `original`, by the core's
    /// own editing rule (`CustomCommand.saving`); nil when another command has its name by now.
    public static func saving(_ command: CustomCommand, as original: String?, in config: Config) -> [CustomCommand]? {
        CustomCommand.saving(command, as: original, in: config.customCommands)
    }

    // MARK: Rewrite styles

    /// The rewrite styles a comma-separated list names, as `Config.rewriteStyles` holds them (the
    /// catalog's own names, in the order given, each once); nil when a name isn't a preset. An empty
    /// list is the main versions only, as on the Mac.
    public static func styleNames(fromList text: String) -> [String]? {
        var names: [String] = []
        for part in text.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let style = RewriteStyle.named(trimmed), !names.contains(style.name) else { return nil }
            names.append(style.name)
        }
        return names
    }

    /// The preset names on offer, in the catalog's order.
    public static var styleCatalogNames: [String] { RewriteStyle.catalog.map(\.name) }

    // MARK: This week

    /// Where the week's counts are kept on Linux: the core's data directory's `usage.json`, the
    /// counterpart of the Mac's `WeekStatsStore.defaultURL` (its own file, 0600 there; the shell
    /// there keeps the salt apart, in the keychain — a file that carries its salt, or none, reads the
    /// same way here, `WeekStats.restore`).
    public static var weekFileURL: URL { CorePaths.dataDir.appendingPathComponent("usage.json") }

    /// One week's counts as the settings page shows them: plain values, no rendering (the Mac's page
    /// draws a card and a shareable picture; the counts are the same `WeekStats.Snapshot`).
    public struct WeekView: Equatable, Sendable {
        public var days: [Day] = []
        public var commandCount = 0
        public var aiCommandCount = 0
        public var charactersTyped = 0
        public var clipboardPasteCount = 0
        public var distinctAppCount = 0
        public var daysUsed = 0
        public var topCommands: [CommandCount] = []
        public var otherCount = 0
        public var otherTotal = 0
        public var comparisonPercent: Int?
        public var isFirstWeek = true
        public var firstRecordedDay: String?

        public struct Day: Equatable, Sendable {
            public var date: String
            public var commandCount: Int
            public var isToday: Bool
            public var isFuture: Bool
        }

        public struct CommandCount: Equatable, Sendable {
            public var id: String
            public var source: String
            public var count: Int
        }

        public init() {}

        public init(_ snapshot: WeekStats.Snapshot) {
            days = snapshot.days.map {
                Day(date: WeekStats.key($0.date, calendar: snapshot.calendar), commandCount: $0.commandCount,
                    isToday: $0.isToday, isFuture: $0.isFuture)
            }
            commandCount = snapshot.commandCount
            aiCommandCount = snapshot.aiCommandCount
            charactersTyped = snapshot.charactersTyped
            clipboardPasteCount = snapshot.clipboardPasteCount
            distinctAppCount = snapshot.distinctAppCount
            daysUsed = snapshot.daysUsed
            topCommands = snapshot.topCommands.map { CommandCount(id: $0.id, source: $0.source.rawValue, count: $0.count) }
            otherCount = snapshot.otherCommands.count
            otherTotal = snapshot.otherCommands.total
            comparisonPercent = snapshot.comparison?.percent
            isFirstWeek = snapshot.isFirstWeek
            firstRecordedDay = snapshot.firstRecordedDay.map { WeekStats.key($0, calendar: snapshot.calendar) }
        }
    }

    /// The week `week` from the counts in `data` (the week's file as read; nil or unreadable: an
    /// empty week, as a first run shows). A file of a later version is left alone and also reads
    /// empty here — the page says nothing was counted, never a wrong number. The counts are read
    /// with the salt the engine keeps in the Secret Service (`LinuxWeekSalt.readForSettings`): with
    /// it, the file's apps count; without one read, the core drops them rather than miscount.
    public static func weekView(from data: Data?, week: WeekStats.Week) -> WeekView {
        weekView(from: data, week: week, salt: LinuxWeekSalt.readForSettings())
    }

    /// `weekView(from:week:)` with the salt's state given (a test's): a held salt counts the apps it
    /// hashed; an unread one keeps the file's apps as they are and counts none (`WeekStats.saltUnread`);
    /// none held reads with a salt of this page's own, and the apps are dropped, as the core's rule is.
    static func weekView(from data: Data?, week: WeekStats.Week, salt: LinuxWeekSalt.Read) -> WeekView {
        let stats: WeekStats
        switch salt {
        case let .held(data): stats = WeekStats(salt: data)
        case .unread, .invalid:
            stats = WeekStats()
            stats.saltUnread()
        case .none: stats = WeekStats()
        }
        if let data { try? stats.restore(from: data) }
        return WeekView(stats.snapshot(for: week))
    }

    // MARK: About

    /// The version every surface shows: the core's one definition (`AppVersion`, which the bundles'
    /// plists are checked against), never a copy typed here.
    public static var version: String { AppVersion.string }
}
