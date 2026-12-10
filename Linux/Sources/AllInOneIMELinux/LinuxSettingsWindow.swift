import AllInOneIMECore
import Foundation

/// Opening the settings window from the engine (`SessionOutput.openSettings`, `@settings`): the
/// window is its own program (`allinoneime-settings`, installed beside the engine), started
/// detached — the engine never waits for it. The place the session names maps to the window's
/// page: the week's stats to its Week page, `@translate`'s languages to its AI page; no place
/// opens it where it last was, as the Mac's does.
public enum LinuxSettingsWindow {
    public static func open(_ place: SettingsPlace?) {
        let page: String?
        switch place {
        case .weekStats: page = "week"
        case .translationLanguages: page = "ai"
        case nil: page = nil
        }
        var arguments: [String] = []
        if let page { arguments = ["--page", page] }
        spawn(arguments: arguments)
    }

    /// The first-run window (`allinoneime-firstrun`, beside the settings program): the Mac's four
    /// steps — add the input source, permissions, connect an AI, try typing. Shown by the settings
    /// window the first time it opens, and from its About page after.
    public static func openFirstRun() {
        spawn(program: "allinoneime-firstrun", arguments: [])
    }

    private static func spawn(program: String = "allinoneime-settings", arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: programPath(program))
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        // Not waited for: the window lives its own life, and a shell never blocks the session's
        // thread on a process (the core's rule for shells too).
    }

    /// Beside this process (the install puts the three programs together in /usr/libexec), else
    /// the installed place by name.
    private static func programPath(_ program: String) -> String {
        let beside = URL(fileURLWithPath: "/proc/self/exe").deletingLastPathComponent()
            .appendingPathComponent(program)
        if FileManager.default.isExecutableFile(atPath: beside.path) { return beside.path }
        return "/usr/libexec/\(program)"
    }
}
