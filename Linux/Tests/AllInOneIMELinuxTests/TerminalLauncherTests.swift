import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// `@agent`'s terminal launcher on Linux, driven headless: which terminal is chosen (the user's
/// `$TERMINAL` first, then the candidate order) and the argv each terminal is handed, with the launch
/// captured instead of started — no terminal is opened by a test.
@Suite struct TerminalLauncherTests {
    /// A launcher over a fake desktop: `installed` names resolve to `/usr/bin/<name>`, everything else
    /// doesn't; what it would start is recorded.
    private final class FakeDesktop: @unchecked Sendable {
        var installed: Set<String>
        var launched: [(url: URL, arguments: [String])] = []

        init(installed: Set<String>) { self.installed = installed }

        func launcher(environment: [String: String] = [:]) -> LinuxTerminalLauncher {
            LinuxTerminalLauncher(
                environment: environment,
                find: { [weak self] name in
                    guard let self, installed.contains(name) || installed.contains((name as NSString).lastPathComponent)
                    else { return nil }
                    return URL(fileURLWithPath: "/usr/bin/\((name as NSString).lastPathComponent)")
                },
                launch: { [weak self] url, arguments in self?.launched.append((url, arguments)) })
        }
    }

    @Test func theUsersTerminalWinsOverTheCandidates() throws {
        let desktop = FakeDesktop(installed: ["gnome-terminal", "myterm"])
        let launcher = desktop.launcher(environment: ["TERMINAL": "myterm"])
        #expect(launcher.terminal()?.name == "myterm")
        try launcher.run(arguments: ["claude", "--"], prompt: "hello")
        #expect(desktop.launched.first?.url.path == "/usr/bin/myterm")
        // An unknown terminal gets the common `-e` style.
        #expect(desktop.launched.first?.arguments.first == "-e")
    }

    @Test func aStaleTerminalSettingIsSkippedNotFatal() {
        let desktop = FakeDesktop(installed: ["xterm"])
        let launcher = desktop.launcher(environment: ["TERMINAL": "gone-terminal"])
        #expect(launcher.terminal()?.name == "xterm")
    }

    @Test func theCandidateOrderIsTheDesktopsOwnFirst() {
        let desktops: [(Set<String>, String)] = [
            (["xdg-terminal", "gnome-terminal", "xterm"], "xdg-terminal"),
            (["gnome-terminal", "konsole", "xterm"], "gnome-terminal"),
            (["konsole", "xfce4-terminal", "xterm"], "konsole"),
            (["xfce4-terminal", "alacritty", "xterm"], "xfce4-terminal"),
            (["kitty", "foot", "xterm"], "kitty"),
            (["foot", "xterm"], "foot"),
            (["xterm"], "xterm"),
        ]
        for (installed, expected) in desktops {
            let desktop = FakeDesktop(installed: installed)  // kept alive: the finder holds it weakly
            #expect(desktop.launcher().terminal()?.name == expected)
        }
    }

    @Test func xfceRunsTheAgentInALoginShellAndHoldsTheWindow() throws {
        let desktop = FakeDesktop(installed: ["xfce4-terminal"])
        try desktop.launcher().run(arguments: ["claude", "--"], prompt: "it's $HOME `whoami`")
        let launched = try #require(desktop.launched.first)
        #expect(launched.url.path == "/usr/bin/xfce4-terminal")
        #expect(Array(launched.arguments.prefix(2)) == ["--hold", "-x"])
        #expect(Array(launched.arguments.dropFirst(2).prefix(2)) == ["bash", "-lc"])
        // The prompt is the last argument, quoted as one inert shell word, and a shell stays afterwards.
        let script = try #require(launched.arguments.last)
        #expect(script == "'claude' '--' 'it'\\''s $HOME `whoami`'; exec bash")
    }

    @Test func eachTerminalGetsItsOwnArgumentStyle() {
        let script = "'claude' '--' 'hi'; exec bash"
        #expect(LinuxTerminalLauncher.argv(for: "gnome-terminal", script: script) == ["--", "bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "kgx", script: script) == ["--", "bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "konsole", script: script) == ["--hold", "-e", "bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "alacritty", script: script) == ["--hold", "-e", "bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "kitty", script: script) == ["--hold", "bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "foot", script: script) == ["bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "xterm", script: script) == ["-hold", "-e", "bash", "-lc", script])
        #expect(LinuxTerminalLauncher.argv(for: "tilix", script: script) == ["-e", "bash", "-lc", script])
    }

    @Test func aCustomTerminalCommandRunsWithoutAPrompt() throws {
        let desktop = FakeDesktop(installed: ["kitty"])
        try desktop.launcher().launchCommand(["htop"])
        let script = try #require(desktop.launched.first?.arguments.last)
        #expect(script == "'htop'; exec bash")
    }

    @Test func withNoTerminalInstalledTheLaunchThrows() {
        let desktop = FakeDesktop(installed: [])
        #expect(throws: LinuxTerminalError.noTerminal) {
            try desktop.launcher().run(arguments: ["claude", "--"], prompt: "hi")
        }
        #expect(desktop.launched.isEmpty)
    }

    @Test func shellQuotingKeepsEveryWordAsGiven() {
        #expect(LinuxTerminalLauncher.shellQuote("plain") == "'plain'")
        #expect(LinuxTerminalLauncher.shellQuote("") == "''")
        #expect(LinuxTerminalLauncher.shellQuote("a'b") == "'a'\\''b'")
        #expect(LinuxTerminalLauncher.script(for: ["gemini", "-i", "two words"])
                == "'gemini' '-i' 'two words'; exec bash")
    }
}
