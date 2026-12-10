import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// `@open`'s Linux search, headless: `.desktop` parsing, and a query over a fixture desktop and home —
/// the desktop acceptance (round 6) drives the same seams through `@open` in mousepad.
@Suite struct OpenSearchTests {
    /// A fixture: an applications folder and a home folder under one temporary root.
    private struct Fixture {
        let apps: URL
        let home: URL
        let search: LinuxOpenSearch

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("aioime-open-test-\(UUID().uuidString)")
            apps = root.appendingPathComponent("applications")
            home = root.appendingPathComponent("home")
            try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            search = LinuxOpenSearch(appDirs: [apps], fileRoots: [home])
        }

        func write(_ text: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @Test func aDesktopEntryParsesItsNamesAndKind() {
        let app = LinuxOpenSearch.parseDesktop("""
            [Desktop Entry]
            Type=Application
            Name=Text Editor
            Name[zh_CN]=文本编辑器
            Exec=mousepad %F
            """, path: "/usr/share/applications/org.xfce.mousepad.desktop")
        #expect(app?.name == "Text Editor")
        #expect(app?.chineseName == "文本编辑器")
        #expect(app?.names.contains("org.xfce.mousepad") == true)
        #expect(LinuxOpenSearch.parseDesktop("""
            [Desktop Entry]
            Type=Application
            Name=Hidden Thing
            NoDisplay=true
            """, path: "/tmp/x.desktop") == nil)
        #expect(LinuxOpenSearch.parseDesktop("""
            [Desktop Entry]
            Type=Link
            Name=A Link
            """, path: "/tmp/y.desktop") == nil)
    }

    @Test func aQueryFindsAppsByAnyNameAndFilesByName() throws {
        let fixture = try Fixture()
        try fixture.write("""
            [Desktop Entry]
            Type=Application
            Name=Text Editor
            Name[zh_CN]=文本编辑器
            Exec=mousepad %F
            """, to: fixture.apps.appendingPathComponent("org.xfce.mousepad.desktop"))
        try fixture.write("pdf", to: fixture.home.appendingPathComponent("quarterly report.pdf"))
        try fixture.write("txt", to: fixture.home.appendingPathComponent("report draft.txt"))
        fixture.search.refreshAppsIfChanged()
        fixture.search.refreshFilesIfStale()

        // The app, by its English name, its Chinese name, and its entry's own name.
        #expect(fixture.search.results(for: "text", history: OpenHistory()).first?.name == "Text Editor")
        let byChinese = fixture.search.results(for: "文本", history: OpenHistory())
        #expect(byChinese.first?.name == "Text Editor")
        #expect(byChinese.first?.chineseName == "文本编辑器")
        #expect(fixture.search.results(for: "mousepad", history: OpenHistory()).first?.name == "Text Editor")

        // The files, both of them; what `@open` opened before stands first.
        let files = fixture.search.results(for: "report", history: OpenHistory())
        #expect(Set(files.map(\.name)) == ["quarterly report.pdf", "report draft.txt"])
        var history = OpenHistory()
        history.record(fixture.home.appendingPathComponent("report draft.txt").path,
                       at: Date(timeIntervalSince1970: 1_000))
        #expect(fixture.search.results(for: "report", history: history).first?.name == "report draft.txt")

        // Nothing named like it: no rows.
        #expect(fixture.search.results(for: "nonexistent", history: OpenHistory()).isEmpty)
    }

    @Test func theOpenHistoryRoundTripsThroughItsFile() {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-open-history-\(UUID().uuidString).json")
        LinuxOpenHistory(file: file).record("/some/where.txt")
        #expect(LinuxOpenHistory(file: file).load().entries.map(\.path) == ["/some/where.txt"])
    }

    @Test func pinyinVariantsSpellAndInitialAChineseName() {
        let table = LinuxOpenSearch.readPinyinTable(at: tableFile())
        #expect(table["设"] == ["she"])
        #expect(LinuxOpenSearch.pinyinVariants(for: "设置", table: table) == ["shezhi", "she zhi", "sz"])
        // A character the table has no reading for: no variants, honestly.
        #expect(LinuxOpenSearch.pinyinVariants(for: "设猫", table: table).isEmpty)
        // No Chinese in the name: no variants.
        #expect(LinuxOpenSearch.pinyinVariants(for: "Settings", table: table).isEmpty)
    }

    @Test func anAppIsFoundByItsNamesPinyinAndInitials() throws {
        let fixture = try PinyinFixture()
        fixture.search.refreshAppsIfChanged()
        fixture.search.refreshFilesIfStale()
        for query in ["shezhi", "sz", "she zhi"] {
            #expect(fixture.search.results(for: query, history: OpenHistory()).first?.name == "Settings",
                    "query: \(query)")
        }
        // And still by its own names.
        #expect(fixture.search.results(for: "设置", history: OpenHistory()).first?.name == "Settings")
        #expect(fixture.search.results(for: "settings", history: OpenHistory()).first?.name == "Settings")
    }

    @Test func theFullSearchFindsWhatAFileContains() throws {
        let fixture = try Fixture()
        try fixture.write("the zebraunicorn sleeps at noon\n", to: fixture.home.appendingPathComponent("field notes.txt"))
        try fixture.write("nothing of note\n", to: fixture.home.appendingPathComponent("shopping list.txt"))
        fixture.search.refreshAppsIfChanged()
        fixture.search.refreshFilesIfStale()

        // By name the word is nowhere; by content it is in one file, marked as a content match.
        #expect(fixture.search.results(for: "zebraunicorn", history: OpenHistory()).isEmpty)
        let full = fixture.search.fullResults(for: "zebraunicorn", history: OpenHistory())
        #expect(full.map(\.name) == ["field notes.txt"])
        #expect(full.first?.matchedContent == true)
        // A word in no file's name or text: nothing.
        #expect(fixture.search.fullResults(for: "giraffecopter", history: OpenHistory()).isEmpty)
        // A name match still leads, unmarked.
        let byName = fixture.search.fullResults(for: "field", history: OpenHistory())
        #expect(byName.first?.name == "field notes.txt")
        #expect(byName.first?.matchedContent == false)
    }

    /// A small character table where the production one (rime-ice's 8105) would sit: two characters.
    private func tableFile() -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-8105-\(UUID().uuidString).dict.yaml")
        try? "---\nname: 8105\nversion: \"1\"\nsort: by_weight\n...\n设\tshe\t10\n置\tzhi\t10\n"
            .write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// An apps folder with one Chinese-named app, an empty home, and the small table above.
    private struct PinyinFixture {
        let search: LinuxOpenSearch

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("aioime-open-pinyin-\(UUID().uuidString)")
            let apps = root.appendingPathComponent("applications")
            let home = root.appendingPathComponent("home")
            try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let table = root.appendingPathComponent("8105.dict.yaml")
            try "---\nname: 8105\nversion: \"1\"\nsort: by_weight\n...\n设\tshe\t10\n置\tzhi\t10\n"
                .write(to: table, atomically: true, encoding: .utf8)
            try """
                [Desktop Entry]
                Type=Application
                Name=Settings
                Name[zh_CN]=设置
                Exec=settings
                """.write(to: apps.appendingPathComponent("settings.desktop"), atomically: true, encoding: .utf8)
            search = LinuxOpenSearch(appDirs: [apps], fileRoots: [home], pinyinTable: table)
        }
    }
}
