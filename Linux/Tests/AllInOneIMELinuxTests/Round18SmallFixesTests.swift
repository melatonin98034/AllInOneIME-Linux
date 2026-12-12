import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 18's small items, headless: a failed `@settings` doesn't count
/// in the week (item 15), and `@open` finds a file created a moment ago
/// in Documents without waiting out the file index's lifetime (item 15).
/// The keyring probe and the settings window's close (items 14, 15) are
/// the settings Python tests'; the desktop paths are the acceptance's.
@Suite struct Round18SmallFixesTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        return calendar
    }

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)) ?? Date()
    }

    // MARK: A failed `@settings` isn't counted

    @Test func undoingACommandRunTakesBackExactlyThatRun() {
        let stats = WeekStats(now: { self.now }, calendar: calendar,
                              salt: Data(repeating: 7, count: 32))
        stats.recordCommand(id: "settings", source: .builtIn, bundleID: nil, usedAI: false)
        stats.recordCommand(id: "settings", source: .builtIn, bundleID: nil, usedAI: false)
        stats.recordCommand(id: "improve", source: .builtIn, bundleID: nil, usedAI: true)
        stats.recordTypedCharacters(5)
        let dayKey = WeekStats.key(now, calendar: calendar)

        // One failed attempt taken back: the other settings run, the AI
        // run and the typed characters all stand.
        #expect(stats.undoCommandRun(id: "settings", source: .builtIn, dayKey: dayKey))
        var snapshot = stats.snapshot(for: .current)
        #expect(snapshot.commandCount == 2)
        #expect(snapshot.aiCommandCount == 1)
        #expect(snapshot.charactersTyped == 5)
        #expect(snapshot.topCommands.first { $0.id == "settings" }?.count == 1)

        // The last one gone, the entry goes with it; a third undo finds
        // nothing and touches nothing.
        #expect(stats.undoCommandRun(id: "settings", source: .builtIn, dayKey: dayKey))
        #expect(!stats.undoCommandRun(id: "settings", source: .builtIn, dayKey: dayKey))
        snapshot = stats.snapshot(for: .current)
        #expect(snapshot.commandCount == 1)
        #expect(snapshot.topCommands.contains { $0.id == "settings" } == false)
    }

    @Test func undoingTheOnlyCountLeavesNoFirstDay() {
        let stats = WeekStats(now: { self.now }, calendar: calendar,
                              salt: Data(repeating: 7, count: 32))
        stats.recordCommand(id: "settings", source: .builtIn, bundleID: nil, usedAI: false)
        #expect(stats.snapshot(for: .current).firstRecordedDay != nil)
        #expect(stats.undoCommandRun(id: "settings", source: .builtIn,
                                     dayKey: WeekStats.key(now, calendar: calendar)))
        let snapshot = stats.snapshot(for: .current)
        #expect(snapshot.commandCount == 0)
        #expect(snapshot.firstRecordedDay == nil)
    }

    /// `@settings` typed and picked through the bridge, with the window's
    /// opening answered by the test: counted where it opened, not where
    /// it couldn't be.
    @Test func aSettingsWindowThatCouldntOpenIsntCounted() {
        for opens in [false, true] {
            let client = RecordingIBusClient()
            var services = SessionServices.linux(engine: StandInEngine())
            services.loadSettings = {
                var config = Config.fresh
                config.inputLanguages = [.chinese, .english]
                config.defaultInput = .chinese
                return config
            }
            services.unwrittenRemovals = { [] }
            services.removeCandidate = { _ in }
            services.learnEnglishWord = { _ in }
            let stats = WeekStats()
            services.weekStats = stats
            let bridge = SessionBridge(client: client, services: services)
            var asked: [SettingsPlace?] = []
            bridge.settingsOpener = { place in
                asked.append(place)
                return opens
            }
            bridge.focusIn()
            for character in "@settings" {
                _ = bridge.key(keyval: UInt32(character.unicodeScalars.first?.value ?? 0),
                               keycode: 0, state: 0, characters: String(character))
            }
            _ = bridge.key(keyval: 0xFF0D, keycode: 0, state: 0, characters: "\r")
            #expect(asked.count == 1)
            #expect(asked.first ?? nil == nil)
            #expect(stats.snapshot(for: .current).commandCount == (opens ? 1 : 0))
        }
    }

    // MARK: `@open` finds a fresh file

    @Test func aFreshDocumentsFileIsFoundWithoutWaitingOutTheIndex() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-open-fresh-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        let documents = home.appendingPathComponent("Documents")
        let project = documents.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "old".write(to: documents.appendingPathComponent("old.txt"),
                        atomically: true, encoding: .utf8)
        let search = LinuxOpenSearch(appDirs: [root.appendingPathComponent("applications")],
                                     fileRoots: [home])
        search.refreshFilesIfStale()
        #expect(search.results(for: "needle", history: OpenHistory()).isEmpty)

        // Created after the index was built, as round 18's was: the
        // changed-folder re-read an async search asks for finds it, by
        // name and by what it says.
        let needle = documents.appendingPathComponent("round18-needle.txt")
        try "zebracontent".write(to: needle, atomically: true, encoding: .utf8)
        let t0 = Date()
        search.refreshChangedFolders(now: t0.addingTimeInterval(2))
        #expect(search.results(for: "needle", history: OpenHistory())
            .contains { $0.path == needle.path })
        #expect(search.contentIndex.paths(matching: ["zebracontent"]) == [needle.path])

        // The check is throttled: a second file inside the interval
        // waits for the next check, then is found — a subfolder's file
        // and a brand-new subfolder's file alike.
        let nested = project.appendingPathComponent("nested-needle.txt")
        try "nested".write(to: nested, atomically: true, encoding: .utf8)
        let freshFolder = documents.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: freshFolder, withIntermediateDirectories: true)
        let deep = freshFolder.appendingPathComponent("deep-needle.txt")
        try "deep".write(to: deep, atomically: true, encoding: .utf8)
        search.refreshChangedFolders(now: t0.addingTimeInterval(2.5))
        #expect(search.results(for: "nested-needle", history: OpenHistory()).isEmpty)
        search.refreshChangedFolders(now: t0.addingTimeInterval(4))
        #expect(search.results(for: "nested-needle", history: OpenHistory())
            .contains { $0.path == nested.path })
        #expect(search.results(for: "deep-needle", history: OpenHistory())
            .contains { $0.path == deep.path })

        // Deleted, it goes again — name and content both.
        try FileManager.default.removeItem(at: needle)
        search.refreshChangedFolders(now: t0.addingTimeInterval(6))
        #expect(search.results(for: "round18-needle", history: OpenHistory()).isEmpty)
        #expect(search.contentIndex.paths(matching: ["zebracontent"]).isEmpty)
    }
}
