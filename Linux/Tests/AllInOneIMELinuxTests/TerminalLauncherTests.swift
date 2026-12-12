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
        // The prompt is nowhere in argv: the script (the prompt one inert shell word, a shell
        // staying afterwards) is in a private 0600 file argv only names.
        #expect(!launched.arguments.joined(separator: " ").contains("whoami"))
        let command = try #require(launched.arguments.last)
        let path = try #require(command.split(separator: "'").dropFirst().first.map(String.init))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let script = try String(contentsOfFile: path, encoding: .utf8)
        #expect(script.hasPrefix("'claude' '--' 'it'\\''s $HOME `whoami`'; __aioime_status=$?"))
        let mode = (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    @Test func eachTerminalGetsItsOwnArgumentStyle() {
        let path = "/run/user/1000/aioime-terminal-x.sh"
        let command = LinuxTerminalLauncher.scriptFileCommand(path)
        #expect(command.contains(path))
        #expect(LinuxTerminalLauncher.argv(for: "gnome-terminal", scriptFile: path) == ["--", "bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "kgx", scriptFile: path) == ["--", "bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "konsole", scriptFile: path) == ["--hold", "-e", "bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "alacritty", scriptFile: path) == ["--hold", "-e", "bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "kitty", scriptFile: path) == ["--hold", "bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "foot", scriptFile: path) == ["bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "xterm", scriptFile: path) == ["-hold", "-e", "bash", "-lc", command])
        #expect(LinuxTerminalLauncher.argv(for: "tilix", scriptFile: path) == ["-e", "bash", "-lc", command])
    }

    @Test func aCustomTerminalCommandRunsWithoutAPrompt() throws {
        let desktop = FakeDesktop(installed: ["kitty"])
        try desktop.launcher().launchCommand(["htop"])
        let command = try #require(desktop.launched.first?.arguments.last)
        let path = try #require(command.split(separator: "'").dropFirst().first.map(String.init))
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasPrefix("'htop'; __aioime_status=$?"))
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
                .hasPrefix("'gemini' '-i' 'two words'; __aioime_status=$?"))
    }
}
