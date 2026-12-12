import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Review batch 4 (settings window / CLI / terminal / voice): the validation and
/// classification rules the tool and window share, the terminal's command-line splitting,
/// the login shell's PATH hygiene, contacts decoding, notes search bounds, WAV validation,
/// and the pack fallback's trigger — each held where it can be, headless.
@Suite struct ReviewFixesBatch4Tests {
    // MARK: CLI validation (S14)

    @Test func modelValidationClearsOnEmptyAndRefusesWordsWithSpaces() {
        #expect(LinuxConfigValidation.normalizedModel("") == .value(nil))
        #expect(LinuxConfigValidation.normalizedModel("  gpt-x  ") == .value("gpt-x"))
        if case .value = LinuxConfigValidation.normalizedModel("two words") {
            Issue.record("a model with a space was accepted")
        }
        if case .value = LinuxConfigValidation.normalizedModel(String(repeating: "a", count: 300)) {
            Issue.record("an absurdly long model was accepted")
        }
    }

    @Test func baseURLValidationRefusesCredentialsQueryAndPlainHTTP() {
        #expect(LinuxConfigValidation.normalizedBaseURL("") == .value(nil))
        #expect(LinuxConfigValidation.normalizedBaseURL("https://api.example.com/v1")
                == .value("https://api.example.com/v1"))
        #expect(LinuxConfigValidation.normalizedBaseURL("http://localhost:11434/v1")
                == .value("http://localhost:11434/v1"))
        for bad in ["https://user:secret@api.example.com/v1",
                    "https://api.example.com/v1?token=abc",
                    "https://api.example.com/v1#frag",
                    "http://api.example.com/v1",
                    "ftp://api.example.com",
                    "not a url",
                    "https://"] {
            if case .value = LinuxConfigValidation.normalizedBaseURL(bad) {
                Issue.record("base URL accepted: \(bad)")
            }
        }
    }

    @Test func baseURLRedactionKeepsOnlySchemeHostAndPort() {
        #expect(LinuxConfigValidation.redactedBaseURL("https://api.example.com:8443/v1/token-abc")
                == "https://api.example.com:8443/…")
        #expect(LinuxConfigValidation.redactedBaseURL("https://api.example.com")
                == "https://api.example.com")
        #expect(LinuxConfigValidation.redactedBaseURL(nil) == "—")
        #expect(LinuxConfigValidation.redactedBaseURL("") == "—")
    }

    @Test func typeOutRateRefusesInfinityAndAbsurdRates() {
        #expect(LinuxConfigValidation.typeOutRateProblem(16) == nil)
        #expect(LinuxConfigValidation.typeOutRateProblem(.infinity) != nil)
        #expect(LinuxConfigValidation.typeOutRateProblem(.nan) != nil)
        #expect(LinuxConfigValidation.typeOutRateProblem(1e308) != nil)
        #expect(LinuxConfigValidation.typeOutRateProblem(0) != nil)
        #expect(LinuxConfigValidation.typeOutRateProblem(-5) != nil)
    }

    @Test func appIDsAreWMClassesOrBundleIDs() {
        #expect(LinuxConfigValidation.isAppID("firefox"))
        #expect(LinuxConfigValidation.isAppID("org.gnome.Nautilus"))
        #expect(LinuxConfigValidation.isAppID("com.apple.mail"))
        #expect(LinuxConfigValidation.isAppID("jetbrains-idea"))
        #expect(!LinuxConfigValidation.isAppID(""))
        #expect(!LinuxConfigValidation.isAppID("has space"))
        #expect(!LinuxConfigValidation.isAppID("/usr/bin/firefox"))
        #expect(!LinuxConfigValidation.isAppID("a..b"))
        #expect(!LinuxConfigValidation.isAppID(".hidden"))
    }

    // MARK: Pack fallback (Blocking 15)

    @Test func packFallbackOnlyForGNUtarFlagFailures() {
        #expect(LinuxConfigValidation.isGNUtarFlagFailure(
            LanguagePackError.unpack("tar: unrecognized option '--no-mac-metadata'")))
        #expect(LinuxConfigValidation.isGNUtarFlagFailure(
            LanguagePackError.unpack("/usr/bin/tar: unknown option --no-fflags")))
        // Integrity and availability failures never fall back.
        #expect(!LinuxConfigValidation.isGNUtarFlagFailure(LanguagePackError.hashMismatch))
        #expect(!LinuxConfigValidation.isGNUtarFlagFailure(LanguagePackError.notOffered("zh")))
        #expect(!LinuxConfigValidation.isGNUtarFlagFailure(
            LanguagePackError.unpack("tar: Child returned status 1")))
        #expect(!LinuxConfigValidation.isGNUtarFlagFailure(
            LanguagePackError.unpack("unrecognized option '--something-else'")))
        #expect(!LinuxConfigValidation.isGNUtarFlagFailure(
            LanguagePackError.invalidEntry("sha256")))
    }

    @Test func packDownloadURLIsHTTPSWithoutCredentials() throws {
        let https = try #require(URL(string: "https://example.com/pack.tar.xz"))
        #expect(LinuxConfigValidation.packDownloadProblem(
            url: https, size: 100, allowsLocalHTTP: false) == nil)
        let http = try #require(URL(string: "http://example.com/pack.tar.xz"))
        #expect(LinuxConfigValidation.packDownloadProblem(
            url: http, size: 100, allowsLocalHTTP: false) != nil)
        let credentialed = try #require(URL(string: "https://user:pass@example.com/pack.tar.xz"))
        #expect(LinuxConfigValidation.packDownloadProblem(
            url: credentialed, size: 100, allowsLocalHTTP: false) != nil)
        let file = try #require(URL(string: "file:///etc/passwd"))
        #expect(LinuxConfigValidation.packDownloadProblem(
            url: file, size: 100, allowsLocalHTTP: false) != nil)
        #expect(LinuxConfigValidation.packDownloadProblem(
            url: https, size: 0, allowsLocalHTTP: false) != nil)
        #expect(LinuxConfigValidation.packDownloadProblem(
            url: https, size: LanguagePackLibrary.maxInstalledBytes + 1,
            allowsLocalHTTP: false) != nil)
    }

    @Test func tarEntriesRefuseLinksDevicesAndEscapes() {
        #expect(LinuxConfigValidation.tarEntryProblem(type: "-", name: "data/file.txt") == nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "d", name: "data/") == nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "l", name: "data/link") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "h", name: "data/link") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "b", name: "data/dev") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "c", name: "data/dev") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "p", name: "data/fifo") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "-", name: "/etc/passwd") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "-", name: "../escape") != nil)
        #expect(LinuxConfigValidation.tarEntryProblem(type: "-", name: "data/../../escape") != nil)
        let arguments = LinuxConfigValidation.tarExtractArguments(archive: "a.tar.xz", into: "/tmp/x")
        #expect(arguments.contains("--no-same-permissions"))
        #expect(arguments.contains("--no-same-owner"))
    }

    @Test func incrementalSHA256MatchesWholeData() {
        var hasher = LinuxSHA256.Hasher()
        let data = Data((0..<200_000).map { UInt8($0 % 251) })
        for chunk in stride(from: 0, to: data.count, by: 7_777) {
            hasher.update(data[chunk..<min(chunk + 7_777, data.count)])
        }
        #expect(hasher.hexDigest() == LinuxSHA256.hexDigest(of: data))
    }

    // MARK: Open / clipboard fallback (S4)

    @Test func onlyInstalledDesktopEntriesAreLaunchable() {
        let environment = ["XDG_DATA_HOME": "/home/u/.local/share",
                           "XDG_DATA_DIRS": "/usr/local/share:/usr/share"]
        #expect(LinuxOpen.isLaunchableDesktop(
            "/usr/share/applications/firefox.desktop", environment: environment, home: "/home/u"))
        #expect(LinuxOpen.isLaunchableDesktop(
            "/home/u/.local/share/applications/mine.desktop", environment: environment, home: "/home/u"))
        #expect(!LinuxOpen.isLaunchableDesktop(
            "/home/u/Downloads/evil.desktop", environment: environment, home: "/home/u"))
        #expect(!LinuxOpen.isLaunchableDesktop(
            "/usr/share/applications-evil/x.desktop", environment: environment, home: "/home/u"))
        #expect(!LinuxOpen.isLaunchableDesktop(
            "/usr/share/applications/not-a-desktop.txt", environment: environment, home: "/home/u"))
        #expect(LinuxOpen.xdgOpenArgument("-rf") == "./-rf")
        #expect(LinuxOpen.xdgOpenArgument("/tmp/-rf") == "/tmp/-rf")
    }

    @Test func clipboardToolsFollowTheDisplaysThatExist() {
        // /bin/true stands in for an installed tool; a missing path is filtered out.
        let wayland = [LinuxClipboard.Tool(path: "/bin/true", arguments: ["wl"])]
        let x11 = [LinuxClipboard.Tool(path: "/bin/true", arguments: ["x11"])]
        #expect(LinuxClipboard.tools(wayland: wayland, x11: x11,
                                     environment: ["WAYLAND_DISPLAY": "wayland-1"])
                .map(\.arguments) == [["wl"]])
        #expect(LinuxClipboard.tools(wayland: wayland, x11: x11,
                                     environment: ["DISPLAY": ":0"])
                .map(\.arguments) == [["x11"]])
        // Both displays (XWayland): Wayland first, X11 as the fallback.
        #expect(LinuxClipboard.tools(wayland: wayland, x11: x11,
                                     environment: ["WAYLAND_DISPLAY": "wayland-1",
                                                   "DISPLAY": ":0"])
                .map(\.arguments) == [["wl"], ["x11"]])
    }

    // MARK: Contacts / notes (S9)

    @Test func contactsDecodeQuotedPrintableCharsetAndBase64() {
        // 张三 in UTF-8 quoted-printable, a soft break in the middle; ORG with a unit;
        // a base64 nickname.
        let text = """
            BEGIN:VCARD
            VERSION:2.1
            FN;ENCODING=QUOTED-PRINTABLE;CHARSET=UTF-8:=E5=BC=A0=
            =E4=B8=89
            NICKNAME;ENCODING=B:U2Fu
            ORG:Acme\\; Inc;Engineering
            TEL:+1 555 0100
            TEL:+1-555-0100
            EMAIL:San@Example.com
            EMAIL:san@example.com
            END:VCARD
            """
        let contacts = LinuxContacts.parse(text)
        #expect(contacts.count == 1)
        #expect(contacts[0].name == "张三")
        #expect(contacts[0].otherNames.contains("San"))
        #expect(contacts[0].otherNames.contains("Acme; Inc"))
        #expect(contacts[0].otherNames.contains("Engineering"))
        #expect(!contacts[0].otherNames.contains(""))
        // The same number and address twice, in different dress, are one handle each.
        #expect(contacts[0].handles.count == 2)
    }

    @Test func duplicateCardsMergeIntoOneContact() {
        let card = """
            BEGIN:VCARD
            VERSION:3.0
            FN:Zhang San
            EMAIL:san@example.com
            END:VCARD
            BEGIN:VCARD
            VERSION:3.0
            FN:San Zhang
            NICKNAME:San
            EMAIL:san@example.com
            TEL:+1 555 0100
            END:VCARD
            """
        let contacts = LinuxContacts.parse(card)
        #expect(contacts.count == 1)
        #expect(contacts[0].handles.count == 2)
        #expect(contacts[0].otherNames.contains("San"))
    }

    @Test func notesSearchDoesNotFollowSymlinks() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "the zebraunicorn sleeps".write(
            to: folder.appendingPathComponent("real.md"), atomically: true, encoding: .utf8)
        let outside = folder.appendingPathComponent("outside.txt")
        try "the zebraunicorn hides".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("linked.md"), withDestinationURL: outside)
        let found = LinuxMarkdownNotesDestination.search("zebraunicorn", in: folder)
        #expect(found.map(\.title) == ["real"])
    }

    // MARK: Terminal / shell environment (S10)

    @Test func terminalCommandLineSplitsLikeAShell() {
        #expect(LinuxTerminalLauncher.splitCommandLine("kitty --single-instance")
                == ["kitty", "--single-instance"])
        #expect(LinuxTerminalLauncher.splitCommandLine("alacritty --working-directory '/my dir'")
                == ["alacritty", "--working-directory", "/my dir"])
        #expect(LinuxTerminalLauncher.splitCommandLine(#"foot --title="a b" x\ y"#)
                == ["foot", "--title=a b", "x y"])
        #expect(LinuxTerminalLauncher.splitCommandLine("kitty 'unclosed") == nil)
        #expect(LinuxTerminalLauncher.splitCommandLine("") == [])
    }

    @Test func terminalWithArgumentsAndEmptyCommand() throws {
        let launched = LockedBox<[(URL, [String])]>([])
        let launcher = LinuxTerminalLauncher(
            environment: ["TERMINAL": "kitty --single-instance"],
            find: { name in name == "kitty" ? URL(fileURLWithPath: "/usr/bin/kitty") : nil },
            launch: { url, arguments in launched.withLock { $0.append((url, arguments)) } })
        try launcher.launchCommand(["htop"])
        let first = try #require(launched.withLock { $0.first })
        #expect(first.0.path == "/usr/bin/kitty")
        #expect(first.1.first == "--single-instance")
        #expect(throws: LinuxTerminalError.emptyCommand) { try launcher.launchCommand([]) }
        #expect(throws: LinuxTerminalError.emptyCommand) { try launcher.run(arguments: [], prompt: "x") }
        #expect(throws: LinuxTerminalError.commandNotFound("/no/such/program")) {
            try launcher.launchCommand(["/no/such/program"])
        }
        // xdg-terminal-exec is a candidate, with the `--` command style.
        #expect(LinuxTerminalLauncher.candidates.first == "xdg-terminal-exec")
        #expect(LinuxTerminalLauncher.argv(for: "xdg-terminal-exec", scriptFile: "/tmp/s.sh").first == "--")
        // The script says a missing command and stays in a login shell.
        let script = LinuxTerminalLauncher.script(for: ["claude"])
        #expect(script.contains("command was not found"))
        #expect(script.contains("exec \"$SHELL\" -l"))
    }

    @Test func pathSanitizingDropsRelativeAndDotEntries() {
        #expect(LinuxShellEnvironment.sanitizedPATH("/usr/bin:.:relative:/bin::/usr/bin")
                == "/usr/bin:/bin")
        #expect(LinuxShellEnvironment.sanitizedPATH("") == "")
        #expect(LinuxShellEnvironment.sanitizedPATH(".:..") == "")
    }

    @Test func loginShellFamiliesAndParsing() {
        #expect(LinuxShellEnvironment.shellFamily("/usr/bin/fish") == .fish)
        #expect(LinuxShellEnvironment.shellFamily("/bin/tcsh") == .csh)
        #expect(LinuxShellEnvironment.shellFamily("/bin/zsh") == .posix)
        let marker = "__M__"
        let posix = "noise\(marker)PATH=/usr/bin\(marker)HOME=/home/u\(marker)tail"
        #expect(LinuxShellEnvironment.parseLoginOutput(
            posix, names: ["PATH"], marker: marker, family: .posix) == ["PATH": "/usr/bin"])
        let env = "noise\n\(marker)\nPATH=/opt/bin:/usr/bin\nSECRET=not-wanted\n\(marker)\n"
        #expect(LinuxShellEnvironment.parseLoginOutput(
            env, names: ["PATH"], marker: marker, family: .fish) == ["PATH": "/opt/bin:/usr/bin"])
        #expect(LinuxShellEnvironment.loginScript(names: ["PATH"], marker: marker, family: .csh)
                .contains("env"))
    }

    // MARK: Voice / WAV (S12)

    @Test func wavValidationRefusesBadFormatsAndRates() {
        func wav(format: Int = 1, channels: Int = 1, rate: Int = 16000, bits: Int = 16,
                 pcm: Data = Data([0, 0, 0, 0])) -> Data {
            var data = Data()
            func tag(_ s: String) { data.append(contentsOf: s.utf8) }
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            tag("RIFF"); u32(UInt32(36 + pcm.count)); tag("WAVE")
            tag("fmt "); u32(16); u16(UInt16(format)); u16(UInt16(channels))
            u32(UInt32(rate)); u32(UInt32(rate * channels * bits / 8))
            u16(UInt16(channels * bits / 8)); u16(UInt16(bits))
            tag("data"); u32(UInt32(pcm.count)); data.append(pcm)
            return data
        }
        #expect(LinuxWAV.pcm(of: wav()) != nil)
        #expect(LinuxWAV.pcm(of: wav(rate: 0)) == nil)
        #expect(LinuxWAV.pcm(of: wav(channels: 0)) == nil)
        #expect(LinuxWAV.pcm(of: wav(channels: 64)) == nil)
        #expect(LinuxWAV.pcm(of: wav(bits: 12)) == nil)
        #expect(LinuxWAV.pcm(of: wav(format: 6)) == nil)  // mu-law: not converted
        // Stereo is downmixed to mono, not mislabeled.
        let stereo = wav(channels: 2, pcm: Data([0xFF, 0x7F, 0x01, 0x80]))  // +max, -max
        let mono = LinuxWAV.pcm(of: stereo)
        #expect(mono?.pcm.count == 2)
        #expect(LinuxWAV.prefix(of: Data([1, 2, 3, 4]), fraction: .nan).isEmpty)
        #expect(LinuxWAV.prefix(of: Data([1, 2, 3, 4]), fraction: .infinity).count == 4)
        #expect(LinuxWAV.prefix(of: Data([1, 2, 3, 4]), fraction: -1).isEmpty)
    }

    @Test func settingsWindowPathResolvesBesideTheExecutable() {
        // The beside-the-engine candidate comes first, from the resolved path.
        let path = LinuxSettingsWindow.programPath(
            "true", executablePath: "/bin/engine", environment: ["PATH": "/usr/bin"])
        #expect(path == "/bin/true")
        #expect(LinuxSettingsWindow.programPath(
            "no-such-program-xyz", executablePath: "/no/such/engine",
            environment: ["PATH": "relative:/also-relative"]) == nil)
    }
}
