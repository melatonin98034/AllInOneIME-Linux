import AllInOneIMECore
import Foundation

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
    public static func open(_ item: String) -> Bool {
        if item.hasSuffix(".desktop") {
            return run("/usr/bin/gio", ["launch", item])
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: item, isDirectory: &isDirectory), !isDirectory.boolValue,
           FileManager.default.isExecutableFile(atPath: item) {
            return run("/usr/bin/xdg-open", [(item as NSString).deletingLastPathComponent])
        }
        return run("/usr/bin/xdg-open", [item])
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let launcher = Platform.current.processes
        guard launcher.canLaunch, FileManager.default.isExecutableFile(atPath: tool) else { return false }
        let spec = LaunchSpec(executable: URL(fileURLWithPath: tool), arguments: arguments,
                              standardInput: .null, standardOutput: .null, standardError: .null)
        return (try? launcher.launch(spec)) != nil
    }
}

/// The clipboard (`SessionOutput.copy`, and the reads clipboard history answers with), the desktop's way for
/// a process with no window of its own: `wl-copy`/`wl-paste` on Wayland, `xclip`/`xsel` on X11, whichever is
/// installed. Writing feeds the text on the tool's standard input; reading takes its standard output.
public enum LinuxClipboard {
    public static func set(_ text: String) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let tools = environment["WAYLAND_DISPLAY"] != nil
            ? ["/usr/bin/wl-copy"] : ["/usr/bin/xclip", "/usr/bin/xsel"]
        let arguments: (String) -> [String] = { path in
            path.hasSuffix("xclip") ? ["-selection", "clipboard"] : path.hasSuffix("xsel") ? ["--clipboard", "--input"] : []
        }
        for path in tools where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments(path)
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continue
            }
            pipe.fileHandleForWriting.write(Data(text.utf8))
            try? pipe.fileHandleForWriting.close()
            // Not waited for: both tools fork and hold the selection themselves, and a shell never blocks the
            // session's thread on a process (the core's rule for shells too).
            return true
        }
        return false
    }

    /// The clipboard's text now, or nil when it holds none (or no tool can read it). This waits for the tool,
    /// so it runs only where waiting is allowed: the history recorder's own thread, and the background queue
    /// the bridge answers a clipboard read from — never the engine's main thread (the core's rule 6).
    public static func readText() -> String? {
        let environment = ProcessInfo.processInfo.environment
        let tools: [(path: String, arguments: [String])] = environment["WAYLAND_DISPLAY"] != nil
            ? [("/usr/bin/wl-paste", ["--no-newline"])]
            : [("/usr/bin/xclip", ["-o", "-selection", "clipboard"]), ("/usr/bin/xsel", ["--clipboard", "--output"])]
        for tool in tools where FileManager.default.isExecutableFile(atPath: tool.path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool.path)
            process.arguments = tool.arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { continue }
            // Read before waiting: a full pipe would otherwise hold the tool open.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { continue }
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    /// `readText` on a background queue, the answer handed back on it: how the bridge answers the session's
    /// clipboard reads without blocking the engine's thread.
    public static func readTextAsync(_ answer: @escaping @Sendable (ClipboardContent) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let text = readText(), !text.isEmpty else { answer(.none); return }
            answer(.text(text))
        }
    }

    /// Puts an image on the clipboard (a kept history image's paste, `PlatformAction.pasteImage`):
    /// the same tools, fed the PNG with its type named. The app pastes it with its own ⌃V after —
    /// IBus gives an engine no way to post that key.
    public static func setImage(_ data: Data) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let tools: [(path: String, arguments: [String])] = environment["WAYLAND_DISPLAY"] != nil
            ? [("/usr/bin/wl-copy", ["--type", "image/png"])]
            : [("/usr/bin/xclip", ["-selection", "clipboard", "-t", "image/png"]),
               ("/usr/bin/xsel", ["--clipboard", "--input"])]
        for tool in tools where FileManager.default.isExecutableFile(atPath: tool.path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool.path)
            process.arguments = tool.arguments
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { continue }
            pipe.fileHandleForWriting.write(data)
            try? pipe.fileHandleForWriting.close()
            return true
        }
        return false
    }

    /// The clipboard's image now (its PNG), or nil when it holds none. Waits for its tool, like
    /// `readText`: the recorder's thread and the bridge's background queue only.
    public static func readImage() -> Data? {
        let environment = ProcessInfo.processInfo.environment
        let tools: [(path: String, arguments: [String])] = environment["WAYLAND_DISPLAY"] != nil
            ? [("/usr/bin/wl-paste", ["--type", "image/png"])]
            : [("/usr/bin/xclip", ["-o", "-selection", "clipboard", "-t", "image/png"])]
        for tool in tools where FileManager.default.isExecutableFile(atPath: tool.path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool.path)
            process.arguments = tool.arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { continue }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, LinuxPNG.isPNG(data) else { continue }
            return data
        }
        return nil
    }

    /// The clipboard as the session reads it: an image where it holds one (a screenshot copied is
    /// the image, as the Mac's read answers it), else its text, else nothing. Background queue, as
    /// `readTextAsync` is.
    public static func readContentAsync(_ answer: @escaping @Sendable (ClipboardContent) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            if let image = readImage() { answer(.image(image)); return }
            guard let text = readText(), !text.isEmpty else { answer(.none); return }
            answer(.text(text))
        }
    }
}

/// A PNG's facts, read from its own bytes: the shell keeps clipboard images as PNG (what `xclip`
/// serves for a screenshot), and the history's rows want the size the data itself states.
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
