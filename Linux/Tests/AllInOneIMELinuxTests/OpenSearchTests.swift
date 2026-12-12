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

    /// A symlinked folder in Documents pointing outside the indexed
    /// roots (as one to `~/.config` would): the walk lists the link
    /// itself and never descends it, and the changed-folder re-read
    /// must hold the same line — the target's file names never enter
    /// the index, however the link arrives (created after the index,
    /// there before it, or replacing a folder that was indexed).
    @Test func aSymlinkedFolderNeverLeaksItsTargetsNames() throws {
        let fm = FileManager.default
        for linkFirst in [false, true] {
            let root = fm.temporaryDirectory
                .appendingPathComponent("aioime-open-link-\(UUID().uuidString)")
            let home = root.appendingPathComponent("home")
            let documents = home.appendingPathComponent("Documents")
            let outside = root.appendingPathComponent("outside")
            try fm.createDirectory(at: documents, withIntermediateDirectories: true)
            try fm.createDirectory(at: outside.appendingPathComponent("inner"),
                                   withIntermediateDirectories: true)
            try "secret".write(to: outside.appendingPathComponent("secret-needle.txt"),
                               atomically: true, encoding: .utf8)
            try "deep".write(to: outside.appendingPathComponent("inner/deep-secret.txt"),
                             atomically: true, encoding: .utf8)
            let link = documents.appendingPathComponent("link")
            if linkFirst { try fm.createSymbolicLink(at: link, withDestinationURL: outside) }
            let search = LinuxOpenSearch(appDirs: [], fileRoots: [home])
            search.refreshFilesIfStale()
            if !linkFirst { try fm.createSymbolicLink(at: link, withDestinationURL: outside) }
            let t0 = Date()
            search.refreshChangedFolders(now: t0.addingTimeInterval(2))
            #expect(search.results(for: "secret", history: OpenHistory()).isEmpty,
                    "linkFirst: \(linkFirst)")
            // The link itself is a row, as the walk lists it; only its
            // target's contents are out of bounds.
            #expect(search.results(for: "link", history: OpenHistory())
                .contains { $0.path == link.path }, "linkFirst: \(linkFirst)")

            // The target changing under the link (its folder's time
            // moves) doesn't open it either.
            try "more".write(to: outside.appendingPathComponent("more-secret.txt"),
                             atomically: true, encoding: .utf8)
            search.refreshChangedFolders(now: t0.addingTimeInterval(4))
            #expect(search.results(for: "secret", history: OpenHistory()).isEmpty,
                    "linkFirst: \(linkFirst)")

            // A real folder replaced by a link to the outside: what it
            // held leaves the index, the target's names stay out.
            let project = documents.appendingPathComponent("project")
            try fm.createDirectory(at: project, withIntermediateDirectories: true)
            try "mine".write(to: project.appendingPathComponent("project-needle.txt"),
                             atomically: true, encoding: .utf8)
            search.refreshChangedFolders(now: t0.addingTimeInterval(6))
            #expect(search.results(for: "project-needle", history: OpenHistory())
                .contains { $0.path == project.appendingPathComponent("project-needle.txt").path })
            try fm.removeItem(at: project)
            try fm.createSymbolicLink(at: project, withDestinationURL: outside)
            search.refreshChangedFolders(now: t0.addingTimeInterval(8))
            #expect(search.results(for: "project-needle", history: OpenHistory()).isEmpty)
            #expect(search.results(for: "secret", history: OpenHistory()).isEmpty)
        }
    }

    /// The escape a plain link doesn't make on this Foundation (a
    /// symlinked folder isn't descended, or even listed as a folder):
    /// a watched folder's ancestor swapped for a link. `Documents`
    /// was real, so `Documents/project` is watched; `Documents`
    /// becomes a link to a folder outside the roots (as `~/.config`
    /// is, hidden from the walk) that also holds a `project`, and
    /// the re-read of the watched path must not list that project's
    /// files under the watched name.
    @Test func aSwappedAncestorCannotEscapeTheRoots() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("aioime-open-swap-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let documents = home.appendingPathComponent("Documents")
        let project = documents.appendingPathComponent("project")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try "mine".write(to: project.appendingPathComponent("project-needle.txt"),
                         atomically: true, encoding: .utf8)
        let search = LinuxOpenSearch(appDirs: [], fileRoots: [home])
        search.refreshFilesIfStale()
        #expect(search.results(for: "project-needle", history: OpenHistory())
            .contains { $0.path == project.appendingPathComponent("project-needle.txt").path })

        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside.appendingPathComponent("project/inner"),
                               withIntermediateDirectories: true)
        try "secret".write(to: outside.appendingPathComponent("project/secret-needle.txt"),
                           atomically: true, encoding: .utf8)
        try "deep".write(to: outside.appendingPathComponent("project/inner/deep-secret.txt"),
                         atomically: true, encoding: .utf8)
        try fm.removeItem(at: documents)
        try fm.createSymbolicLink(at: documents, withDestinationURL: outside)
        search.refreshChangedFolders(now: Date().addingTimeInterval(2))
        #expect(search.results(for: "secret", history: OpenHistory()).isEmpty)
        #expect(search.results(for: "project-needle", history: OpenHistory()).isEmpty)
    }

    /// Tens of thousands of files landing in Documents at once (an
    /// archive unpacked): the changed-folder merge holds the index to
    /// the walk's own limit — a small stand-in here — instead of
    /// growing it past what a search scans, and what fits is found.
    /// Room freed by deletions is reused; the index never passes the
    /// limit however often the folder changes.
    @Test func aFloodOfNewFilesCannotGrowTheIndexPastItsLimit() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("aioime-open-flood-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let documents = home.appendingPathComponent("Documents")
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        try "old".write(to: documents.appendingPathComponent("old.txt"),
                        atomically: true, encoding: .utf8)
        let search = LinuxOpenSearch(appDirs: [], fileRoots: [home], fileIndexLimit: 12)
        search.refreshFilesIfStale()
        #expect(search.fileIndexCount == 2)  // Documents and old.txt

        for index in 0..<30 {
            try "bulk".write(to: documents.appendingPathComponent(
                String(format: "bulk-%02d.txt", index)), atomically: true, encoding: .utf8)
        }
        let bulkDir = documents.appendingPathComponent("bulkdir")
        try fm.createDirectory(at: bulkDir, withIntermediateDirectories: true)
        for index in 0..<30 {
            try "deep".write(to: bulkDir.appendingPathComponent(
                String(format: "deep-%02d.txt", index)), atomically: true, encoding: .utf8)
        }
        let t0 = Date()
        search.refreshChangedFolders(now: t0.addingTimeInterval(2))
        #expect(search.fileIndexCount == 12)
        #expect(!search.results(for: "bulk", history: OpenHistory()).isEmpty)

        // More files, another change: still the limit, and a search
        // still answers from the capped index.
        for index in 30..<60 {
            try "bulk".write(to: documents.appendingPathComponent(
                String(format: "bulk-%02d.txt", index)), atomically: true, encoding: .utf8)
        }
        search.refreshChangedFolders(now: t0.addingTimeInterval(4))
        #expect(search.fileIndexCount == 12)
        #expect(!search.results(for: "bulk", history: OpenHistory()).isEmpty)

        // Deletions free room the next change reuses (a name sorting
        // first, as the walk's own truncation takes them in order).
        for index in 0..<5 {
            try fm.removeItem(at: documents.appendingPathComponent(
                String(format: "bulk-%02d.txt", index)))
        }
        let needle = documents.appendingPathComponent("aaa-needle.txt")
        try "needle".write(to: needle, atomically: true, encoding: .utf8)
        search.refreshChangedFolders(now: t0.addingTimeInterval(6))
        #expect(search.fileIndexCount <= 12)
        #expect(search.results(for: "aaa-needle", history: OpenHistory())
            .contains { $0.path == needle.path })
    }

    /// The same bound where the flood arrives as one new subfolder:
    /// its whole subtree is walked and merged only up to the room the
    /// index has, not a limit of its own per folder.
    @Test func aNewSubfoldersFloodIsCappedToo() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("aioime-open-subflood-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let documents = home.appendingPathComponent("Documents")
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        let search = LinuxOpenSearch(appDirs: [], fileRoots: [home], fileIndexLimit: 12)
        search.refreshFilesIfStale()
        #expect(search.fileIndexCount == 1)  // Documents

        for folder in ["flood-a", "flood-b"] {
            let dir = documents.appendingPathComponent(folder)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for index in 0..<30 {
                try "deep".write(to: dir.appendingPathComponent(
                    String(format: "deep-%02d.txt", index)), atomically: true, encoding: .utf8)
            }
        }
        search.refreshChangedFolders(now: Date().addingTimeInterval(2))
        #expect(search.fileIndexCount == 12)
        #expect(!search.results(for: "deep", history: OpenHistory()).isEmpty)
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
