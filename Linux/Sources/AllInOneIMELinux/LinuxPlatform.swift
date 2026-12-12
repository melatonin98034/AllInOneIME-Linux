import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

extension Platform {
    /// Linux's: the core's neutral defaults where they already fit (QuickJS for scripts, Foundation's process
    /// launcher, the system file ops, the heuristic language identifier, the date rules alone), and this shell's own
    /// where they don't: the small values in a file (`FileKeyValueStore`), the keys named as Linux names them
    /// (Ctrl, not ⌘), the user's languages from the locale, and the secret store on the desktop's Secret Service
    /// (`APIKeys.Keychain.secretService`: gnome-keyring or another keyring keeps the API keys, as the login
    /// keychain keeps them on the Mac; with no keyring answering it degrades to the core's unavailable behaviour,
    /// and a key can still come from the login environment).
    ///
    /// What stays a stand-in, said plainly: the on-device model and the text recognizer (the core's
    /// "not supported" ones: no Linux counterpart is wired). The IBus engine installs this at launch, before
    /// anything reads it, as the Mac's installs `Platform.mac`.
    public static var linux: Platform {
        var platform = Platform()
        platform.defaults = FileKeyValueStore()
        platform.secrets = .secretService
        platform.dates = LinuxDateDetector()
        platform.terms = .linux
        platform.userLanguages = LocaleUserLanguages()
        return platform
    }
}

extension PlatformTerms {
    /// Linux's names: the shortcuts' modifier is Ctrl (as Windows'), words move by Ctrl, lines by Home and End, a
    /// paste that works everywhere is Ctrl+V itself, and there is no fn key to hold for dictation — the voice key is
    /// the right Ctrl, as Windows has it (`ModifierRoles.windows` says all of this; only the device and its apps'
    /// files differ).
    public static let linux = PlatformTerms(keyStyle: .names, roles: .windows, device: .pc, terminal: .window,
                                            appExtensions: ["desktop"])
}

extension ModifierRoles {
    /// The roles the Linux session's composer acts on (`SessionBridge` sets them, as the wire sets
    /// `.windows` for Windows): the terms' own, with one restoration. The windows roles leave
    /// `pasteAnywhere` out (Ctrl+V there is the app's own paste), but the session opens clipboard
    /// history's panel on that key alone (`InputSession.isPasteAnywhere` answers false without one),
    /// and ⌃V is the key this shell's history was built and accepted on (round 6) — so here it stays
    /// Ctrl, as the Mac's roles have it. Everything else is the windows habit the terms declare.
    public static let linux = ModifierRoles(primary: .control, word: .control, lineEdge: nil, pasteAnywhere: .control,
                                            voiceHold: .modifier(.control, .right), actionTap: .control,
                                            shapeCodeTap: ModifierKey(.control, .right))
}

/// The user's languages from the locale (`LANGUAGE`, `LANG`), in their order: what the core's
/// `FoundationUserLanguages` reads from `Locale.preferredLanguages`, which a Linux Foundation gives from the same
/// variables — kept here so the shell says where its languages come from, and so a desktop that sets them another
/// way (GNOME's region settings) has one place to be read instead.
public struct LocaleUserLanguages: UserLanguages {
    public init() {}

    public var preferred: [String] {
        let languages = Locale.preferredLanguages
        return languages.isEmpty ? ["en"] : languages
    }
}

/// Opens a file, a folder, an app or a web address (`SessionOutput.open`) the desktop's way, as the Mac's
/// shell opens with the workspace: an app (its `.desktop` entry) is launched (`gio launch` — `xdg-open`
/// would hand the entry itself to a text editor), a program or a script is shown in its folder instead of
/// run (the core's `FileOpenPolicy`, at this shell's seam), and everything else goes to `xdg-open`.
/// False when the tool for the job is missing.
public enum LinuxOpen {
    /// The folders an installed app's `.desktop` entry lives in (XDG applications dirs, plus
    /// Flatpak's and snap's exports): the only `.desktop` files `gio launch` may run. An entry
    /// found anywhere else — a download, a document folder the content search walked — is a
    /// program a file asks to run, and launching it from `@open` would run whatever it names
    /// without the user ever installing it; those are shown in their folder instead.
    public static func desktopDirectories(environment: [String: String] = ProcessInfo.processInfo.environment,
                                          home: String = CorePaths.home.path) -> [String] {
        let dataHome = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? home + "/.local/share"
        let dataDirs = (environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 }
                        ?? "/usr/local/share:/usr/share")
            .split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        return [dataHome + "/applications"]
            + dataDirs.map { $0 + "/applications" }
            + ["/var/lib/flatpak/exports/share/applications",
               home + "/.local/share/flatpak/exports/share/applications",
               "/var/lib/snapd/desktop/applications"]
    }

    /// Whether `item` is a `.desktop` entry in one of `desktopDirectories` — launchable.
    /// The path as named must stand in one, and so must the path it resolves to:
    /// a symlink planted in an applications folder pointing at a downloaded
    /// `.desktop` elsewhere is that elsewhere file, not an installed entry,
    /// and launching it would run whatever it names. Flatpak's exports are the
    /// one legitimate shape of that link (the exports folder's entries link
    /// into each app's own export folder), and snap's likewise, so a resolved
    /// path inside those export trees counts as installed.
    public static func isLaunchableDesktop(_ item: String,
                                           environment: [String: String] = ProcessInfo.processInfo.environment,
                                           home: String = CorePaths.home.path) -> Bool {
        guard item.hasSuffix(".desktop") else { return false }
        let directories = desktopDirectories(environment: environment, home: home)
        func inside(_ path: String) -> Bool {
            directories.contains { path.hasPrefix(($0 as NSString).standardizingPath + "/") }
        }
        let path = (item as NSString).standardizingPath
        guard inside(path) else { return false }
        let resolved = URL(fileURLWithPath: item).resolvingSymlinksInPath().path
        if resolved == path || inside(resolved) { return true }
        return isExportedDesktop(resolved, home: home)
    }

    /// A flatpak/snap export tree's `.desktop`: `…/flatpak/app/<id>/…/export/share/applications/…`
    /// under the system or user flatpak root, or snap's desktop folder.
    static func isExportedDesktop(_ resolved: String, home: String) -> Bool {
        let flatpakRoots = ["/var/lib/flatpak/app/", home + "/.local/share/flatpak/app/"]
        if flatpakRoots.contains(where: { resolved.hasPrefix($0) }),
           resolved.contains("/export/share/applications/") {
            return true
        }
        return resolved.hasPrefix("/var/lib/snapd/desktop/applications/")
            || resolved.hasPrefix(home + "/snap/")
                && resolved.contains("/desktop/applications/")
    }

    /// `item` as `xdg-open` may take it: it has no `--` separator (it refuses one), so a
    /// relative name starting with `-` would be read as its option — `./` makes it a path.
    static func xdgOpenArgument(_ item: String) -> String {
        item.hasPrefix("-") ? "./" + item : item
    }

    @discardableResult
    public static func open(_ item: String) -> Bool {
        if item.hasSuffix(".desktop") {
            guard isLaunchableDesktop(item) else {
                log("refused to launch a .desktop file outside the applications folders; showing its folder")
                return run(toolPath("xdg-open"), [xdgOpenArgument((item as NSString).deletingLastPathComponent)])
            }
            // `--`: a path starting with `-` is the file, never an option of gio's.
            return run(toolPath("gio"), ["launch", "--", item])
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: item, isDirectory: &isDirectory), !isDirectory.boolValue,
           FileManager.default.isExecutableFile(atPath: item) {
            return run(toolPath("xdg-open"), [xdgOpenArgument((item as NSString).deletingLastPathComponent)])
        }
        return run(toolPath("xdg-open"), [xdgOpenArgument(item)])
    }

    /// A desktop tool's path, resolved on the login shell's PATH as notify-send and
    /// systemctl already are (`CommandRunner.resolve`) — a from-source install may
    /// keep xdg-utils/glib in /usr/local/bin, where a hard-coded /usr/bin misses
    /// them — with the packaged route's /usr/bin as the fallback where PATH names
    /// nothing. The name itself where neither has it: `run` then says unavailable.
    static func toolPath(_ name: String, path: String = LinuxShellEnvironment.path) -> String {
        if let resolved = CommandRunner.resolve(name, path: path) { return resolved.path }
        let packaged = "/usr/bin/" + name
        return FileManager.default.isExecutableFile(atPath: packaged) ? packaged : name
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let launcher = Platform.current.processes
        guard launcher.canLaunch, FileManager.default.isExecutableFile(atPath: tool) else {
            log("\((tool as NSString).lastPathComponent) isn't available to open with")
            return false
        }
        let spec = LaunchSpec(executable: URL(fileURLWithPath: tool), arguments: arguments,
                              standardInput: .null, standardOutput: .null, standardError: .null)
        do {
            _ = try launcher.launch(spec)
            return true
        } catch {
            // The item itself is never logged (it can be a private path or address).
            log("\((tool as NSString).lastPathComponent) couldn't be started: \(error.localizedDescription)")
            return false
        }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: \(message)\n".utf8))
    }
}

public enum LinuxPNG {
    /// The 8-byte signature every PNG starts with.
    public static func isPNG(_ data: Data) -> Bool {
        data.count >= 8 && data.prefix(8).elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    /// Its width and height (the IHDR's, big-endian after the signature and the chunk's head), or
    /// nil when the data is not a PNG long enough to say.
    public static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard isPNG(data), data.count >= 24 else { return nil }
        func dimension(at offset: Int) -> Int {
            data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        return (dimension(at: 16), dimension(at: 20))
    }
}

/// The relative days a reminder names, read here: Linux has no NSDataDetector, and the
/// core's own rules read the clock time, the weekday and the duration but leave
/// 今天/明天/后天 (today/tomorrow) to the detector — without one, 「明天三点提醒我喝水」
/// parsed as today at 15:00 with 明天 left in the title, and in round 18 was never
/// stored at all. A day word, with the part of the day written after it where there
/// is one (明天下午, tomorrow evening): the moment is that day at the part's usual
/// hour, which the core's parser then reads as the day and, where no clock time is
/// written, the part. Everything else stays the core rules' to read.
public struct LinuxDateDetector: DateDetector {
    var now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    public func dates(in text: String) -> [ReminderParser.Match] {
        let calendar = ReminderParser.localCalendar
        let today = calendar.startOfDay(for: now())
        // Longest first, so 大后天 is not read as 后天 and 明天晚上 keeps its evening.
        let days: [(word: String, offset: Int, hour: Int?)] = [
            ("大后天", 3, nil), ("day after tomorrow", 2, nil),
            ("后天", 2, nil), ("明天", 1, nil), ("明日", 1, nil), ("tomorrow", 1, nil),
            ("今天", 0, nil), ("今日", 0, nil), ("today", 0, nil), ("tonight", 0, 19),
        ]
        let parts: [(word: String, hour: Int)] = [
            ("凌晨", 0), ("早上", 8), ("早晨", 8), ("上午", 9), ("中午", 12),
            ("下午", 15), ("傍晚", 18), ("晚上", 19), ("夜里", 21),
            ("morning", 9), ("afternoon", 15), ("evening", 19), ("night", 21),
        ]
        var matches: [ReminderParser.Match] = []
        var search = text.startIndex
        while search < text.endIndex {
            var found: (range: Range<String.Index>, offset: Int, hour: Int?)?
            for day in days {
                guard let range = text.range(of: day.word, options: .caseInsensitive,
                                             range: search..<text.endIndex) else { continue }
                if found == nil || range.lowerBound < found!.range.lowerBound
                    || range.lowerBound == found!.range.lowerBound && range.upperBound > found!.range.upperBound {
                    found = (range, day.offset, day.hour)
                }
            }
            guard var match = found else { break }
            // The part of the day written right after the day word (明天下午3点: the
            // clock is the core's to read; 明天晚上: the evening is the time).
            let rest = text[match.range.upperBound...]
            for part in parts where rest.lowercased().hasPrefix(part.word)
                || rest.hasPrefix(" " + part.word) {
                let length = part.word.count + (rest.hasPrefix(" ") ? 1 : 0)
                match.range = match.range.lowerBound
                    ..< text.index(match.range.upperBound, offsetBy: length)
                match.hour = part.hour
                break
            }
            if let day = calendar.date(byAdding: .day, value: match.offset, to: today),
               let date = calendar.date(bySettingHour: match.hour ?? 0, minute: 0, second: 0, of: day) {
                matches.append(ReminderParser.Match(range: match.range, date: date))
            }
            search = match.range.upperBound
        }
        return matches
    }
}
