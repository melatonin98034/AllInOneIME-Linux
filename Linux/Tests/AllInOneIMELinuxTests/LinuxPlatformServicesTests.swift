import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The platform services the Linux shell wires into `SessionServices.linux`: the vCard address
/// book (`LinuxContacts`), the background agents' watch (`LinuxAgentMonitor`, over the core's
/// `AgentWatch`), the terminal's scripts with a working directory, and `@reportissue`'s
/// diagnostics (`LinuxIssueDiagnostics`). All headless: files in a temporary folder, no `claude`,
/// no terminal, no desktop.
@Suite struct LinuxPlatformServicesTests {
    // MARK: vCard contacts

    @Test func vCardCardsBecomeContacts() {
        let text = """
            BEGIN:VCARD
            VERSION:3.0
            FN:Zhang San
            NICKNAME:San
            ORG:Acme
            TEL;TYPE=CELL:+1 555 0100
            EMAIL:san@example.com
            END:VCARD
            BEGIN:VCARD
            VERSION:4.0
            N:Appleseed;John;;;
            TEL:tel:+1-555-0101
            END:VCARD
            BEGIN:VCARD
            VERSION:3.0
            FN:No Handles
            END:VCARD
            """
        let contacts = LinuxContacts.parse(text)
        // The card with nothing to send to is left out, as the Mac's book leaves it out.
        #expect(contacts.count == 2)
        #expect(contacts[0].name == "Zhang San")
        #expect(contacts[0].otherNames == ["San", "Acme"])
        #expect(contacts[0].handles == ["+1 555 0100", "san@example.com"])
        // No FN: the name is made of the N parts, and a `tel:` URI is the number itself.
        #expect(contacts[1].name == "John Appleseed")
        #expect(contacts[1].handles == ["+1-555-0101"])
    }

    @Test func vCardFoldingEscapesAndChineseNames() {
        let text = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Alexan\r\n der\r\nEMAIL:a@example.com\r\nEND:VCARD\r\n"
            + "BEGIN:VCARD\nVERSION:3.0\nN:张;三;;;\nTEL:12345\nEND:VCARD\n"
        let contacts = LinuxContacts.parse(text)
        #expect(contacts.count == 2)
        #expect(contacts[0].name == "Alexander")  // the folded line belongs to the one before it
        #expect(contacts[1].name == "张三")  // family name first, no space, for a Chinese name
    }

    @Test func contactsAreReadFromTheDesktopsFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".local/share/contacts"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Contacts"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let card = { (name: String, email: String) in
            "BEGIN:VCARD\nVERSION:3.0\nFN:\(name)\nEMAIL:\(email)\nEND:VCARD\n"
        }
        try card("One", "one@example.com").write(to: home.appendingPathComponent(".local/share/contacts/a.vcf"),
                                                 atomically: true, encoding: .utf8)
        try card("Two", "two@example.com").write(to: home.appendingPathComponent("Contacts/b.vcf"),
                                                 atomically: true, encoding: .utf8)
        try card("Three", "three@example.com").write(to: data.appendingPathComponent("contacts.vcf"),
                                                     atomically: true, encoding: .utf8)
        #expect(LinuxContacts.read(home: home, dataDir: data).map(\.name) == ["One", "Two", "Three"])
        // No files at all: an empty book, not nil — nothing was denied (see `LinuxContacts`).
        #expect(LinuxContacts.read(home: root.appendingPathComponent("elsewhere"),
                                   dataDir: root.appendingPathComponent("nodata")).isEmpty)
    }

    @Test func charsetOnlyValuesDecodeFromTheirRawBytes() throws {
        // vCard 2.1 with a bare CHARSET= and no ENCODING=: the raw bytes after the colon are in
        // that charset. The file as a whole isn't UTF-8 (the GB2312 names), so it is read
        // byte-preserving and each value decoded by its own charset.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let folder = home.appendingPathComponent(".local/share/contacts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var data = Data()
        func card(_ head: String, _ nameBytes: [UInt8], _ email: String) {
            data.append(Data("BEGIN:VCARD\nVERSION:2.1\n\(head):".utf8))
            data.append(Data(nameBytes))
            data.append(Data("\nEMAIL:\(email)\nEND:VCARD\n".utf8))
        }
        card("FN;CHARSET=GB2312", [0xD5, 0xC5, 0xC8, 0xFD], "zhangsan@example.com")  // 张三
        card("FN;CHARSET=UTF-8", Array("李四".utf8), "lisi@example.com")
        card("FN;CHARSET=\"GB2312\";ENCODING=8BIT", [0xCD, 0xF5, 0xCE, 0xE5], "wangwu@example.com")  // 王五
        try data.write(to: folder.appendingPathComponent("book.vcf"))
        let contacts = LinuxContacts.read(home: home, dataDir: root.appendingPathComponent("data"))
        #expect(contacts.map(\.name) == ["张三", "李四", "王五"])
        // Quoted-printable in a charset Foundation has no encoding for decodes the same way.
        let quoted = "BEGIN:VCARD\nVERSION:2.1\n"
            + "FN;ENCODING=QUOTED-PRINTABLE;CHARSET=GB2312:=D5=C5=C8=FD\n"
            + "EMAIL:zhangsan@example.com\nEND:VCARD\n"
        #expect(LinuxContacts.parse(quoted).map(\.name) == ["张三"])
    }

    @Test func evolutionAndGnomeContactsAreWalkedRecursively() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let card = { (name: String, email: String) in
            "BEGIN:VCARD\nVERSION:3.0\nFN:\(name)\nEMAIL:\(email)\nEND:VCARD\n"
        }
        // A folder per address book, nested: only a recursive walk finds these.
        let evolution = home.appendingPathComponent(".local/share/evolution/addressbook/book1/sub")
        let gnome = home.appendingPathComponent(".local/share/gnome-contacts/book2")
        try FileManager.default.createDirectory(at: evolution, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gnome, withIntermediateDirectories: true)
        try card("Evo", "evo@example.com").write(to: evolution.appendingPathComponent("a.vcf"),
                                                 atomically: true, encoding: .utf8)
        try card("Gnome", "gnome@example.com").write(to: gnome.appendingPathComponent("b.vcf"),
                                                     atomically: true, encoding: .utf8)
        try card("NotACard", "no@example.com").write(to: gnome.appendingPathComponent("notes.txt"),
                                                     atomically: true, encoding: .utf8)
        // A symlinked folder is not entered: what it points at is not the address book's.
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try card("Outside", "outside@example.com").write(to: outside.appendingPathComponent("c.vcf"),
                                                         atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".local/share/gnome-contacts/linked"),
            withDestinationURL: outside)
        let contacts = LinuxContacts.read(home: home, dataDir: root.appendingPathComponent("data"))
        #expect(contacts.map(\.name) == ["Evo", "Gnome"])
    }

    @Test func duplicateCardsMergeThroughTheHandlesTheyGain() {
        // Each card shares a handle only with the merged contact before it (the second brings the
        // number the third shares, the third the address the fourth shares): the index must hold
        // the handles a merge gains, not only the first card's.
        let text = """
            BEGIN:VCARD
            VERSION:3.0
            FN:Zhang San
            EMAIL:san@example.com
            END:VCARD
            BEGIN:VCARD
            VERSION:3.0
            FN:San Zhang
            EMAIL:san@example.com
            TEL:+1 555 0100
            END:VCARD
            BEGIN:VCARD
            VERSION:3.0
            FN:Z. San
            TEL:+1-555-0100
            EMAIL:zsan@example.com
            END:VCARD
            BEGIN:VCARD
            VERSION:3.0
            FN:San Z
            EMAIL:zsan@example.com
            END:VCARD
            """
        let contacts = LinuxContacts.parse(text)
        #expect(contacts.count == 1)
        #expect(contacts[0].handles.count == 3)
        #expect(contacts[0].otherNames.contains("San Zhang"))
        #expect(contacts[0].otherNames.contains("Z. San"))
        #expect(contacts[0].otherNames.contains("San Z"))
    }

    // MARK: Background agents

    @Test func agentWatchSurvivesAJSONRoundTrip() throws {
        var watch = AgentWatch()
        watch.add(AgentWatch.Task(id: "abc123", prompt: "first", started: Date(timeIntervalSince1970: 100)))
        watch.add(AgentWatch.Task(id: "def456", prompt: "second", started: Date(timeIntervalSince1970: 200)))
        let decoded = try JSONDecoder().decode(AgentWatch.self, from: JSONEncoder().encode(watch))
        #expect(decoded == watch)
    }

    @Test func theMonitorKeepsItsWatchOnDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("agent-watch.json")
        let monitor = LinuxAgentMonitor(file: file, notify: { _ in })
        monitor.track(id: "abc123", prompt: "do it")
        // A monitor made anew over the same file (a restart) watches the task again.
        let reloaded = LinuxAgentMonitor(file: file, notify: { _ in })
        #expect(reloaded.watchedTasks.map(\.id) == ["abc123"])
        #expect(reloaded.watchedTasks.first?.prompt == "do it")
        // The file is the user's own: 0600, as the shell's other stores are kept.
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func newestSessionsComeFirstAndTheListIsCapped() {
        func session(_ id: String, started: Double?) -> AgentSession {
            AgentSession(sessionId: id, startedAt: started)
        }
        let sessions = [session("a", started: 3), session("b", started: 1), session("c", started: 2),
                        session("d", started: nil)]
        #expect(LinuxAgentMonitor.newest(sessions).map(\.sessionId) == ["a", "c", "b", "d"])
        let many = (0..<12).map { session("s\($0)", started: Double($0)) }
        #expect(LinuxAgentMonitor.newest(many).count == LinuxAgentMonitor.listed)
        #expect(LinuxAgentMonitor.newest(many).first?.sessionId == "s11")
    }

    // MARK: Terminal scripts

    @Test func aTerminalScriptChangesIntoItsDirectoryFirst() {
        #expect(LinuxTerminalLauncher.script(for: ["claude", "attach", "x"], directory: "/tmp/some dir")
            .hasPrefix("cd '/tmp/some dir' && 'claude' 'attach' 'x'; __aioime_status=$?"))
        #expect(LinuxTerminalLauncher.script(for: ["claude"], directory: nil)
            == LinuxTerminalLauncher.script(for: ["claude"]))
        #expect(LinuxTerminalLauncher.script(for: ["claude"], directory: "")
            == LinuxTerminalLauncher.script(for: ["claude"]))
    }

    // MARK: Diagnostics

    @Test func diagnosticsCarryTheConfigAndThisMachine() {
        var config = Config.default
        config.uiLanguage = "en"
        let diagnostics = LinuxIssueDiagnostics.diagnostics(config: config, plugins: 2, extensions: 3,
                                                            packs: ["zh-pinyin 1.0.0"])
        #expect(diagnostics.appVersion == AppVersion.string)
        #expect(diagnostics.interfaceLanguage == "en")
        #expect(diagnostics.inputLanguages == config.inputLanguages.map(\.rawValue))
        #expect(diagnostics.languagePacks == ["zh-pinyin 1.0.0"])
        #expect(diagnostics.customCommands == config.customCommands.count)
        #expect(diagnostics.plugins == 2)
        #expect(diagnostics.extensions == 3)
        #expect(!diagnostics.architecture.isEmpty && diagnostics.architecture != "-")
        #expect(!diagnostics.macOS.isEmpty && diagnostics.macOS != "-")
    }

    @Test func diagnosticsFollowTheSystemLanguageWhenNoneIsPicked() {
        var config = Config.default
        config.uiLanguage = nil
        let diagnostics = LinuxIssueDiagnostics.diagnostics(config: config, plugins: 0, extensions: 0, packs: [])
        #expect(diagnostics.interfaceLanguage.hasPrefix("system ("))
    }

    @Test func thePrettyNameComesOutOfAnOSReleaseText() {
        #expect(LinuxIssueDiagnostics.prettyName(osRelease: "NAME=\"Debian\"\nPRETTY_NAME=\"Debian GNU/Linux 12\"\n")
            == "Debian GNU/Linux 12")
        #expect(LinuxIssueDiagnostics.prettyName(osRelease: "PRETTY_NAME=Fedora Linux 41\n") == "Fedora Linux 41")
        #expect(LinuxIssueDiagnostics.prettyName(osRelease: "NAME=Only\n") == nil)
    }
}
