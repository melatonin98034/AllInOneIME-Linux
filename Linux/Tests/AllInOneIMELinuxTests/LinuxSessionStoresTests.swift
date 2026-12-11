import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The kept stores `SessionServices.linux` wires (`LinuxKeptStores`): the jargon list, the command
/// usage, the recent `@question`s and what is learned — each in its file, shared by every field,
/// where the core's defaults kept them in a memory per services. All over temporary files: nothing
/// here touches the user's own config or data directory.
@Suite struct LinuxSessionStoresTests {
    private func tempFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-stores-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: Jargon

    @Test func theJargonListIsReadFromTheConfigsFileAndRereadWhenItChanges() throws {
        let folder = try tempFolder("jargon")
        let file = folder.appendingPathComponent("jargon.txt")
        try "bandwidth：精力\n抓手：着力点\n".write(to: file, atomically: true, encoding: .utf8)
        var config = Config.fresh
        config.jargonFile = file.path
        let cache = LinuxJargonCache()
        #expect(cache.entries(for: config).map(\.term) == ["bandwidth", "抓手"])
        #expect(cache.entries(for: config).first?.meaning == "精力")
        // Edited: the stamp has moved, so the next ask reads it again.
        try "对齐：达成一致\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(cache.entries(for: config).map(\.term) == ["对齐"])
        // Gone: an empty list, as a missing list is on the Mac; back again: read anew.
        try FileManager.default.removeItem(at: file)
        #expect(cache.entries(for: config).isEmpty)
        try "闭环：做完并确认\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(cache.entries(for: config).map(\.term) == ["闭环"])
    }

    // MARK: Command usage

    @Test func commandUsageRoundTripsThroughItsFile() throws {
        let folder = try tempFolder("usage")
        let file = folder.appendingPathComponent("data/command-usage.json")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var usage = CommandUsage()
        usage.record("improve", now: now)
        usage.record("improve", now: now)
        let store = LinuxCommandUsageStore(file: file)
        #expect(store.load().score("improve", now: now) == 0)
        store.save(usage)
        // A store made anew over the same file (a restart, another field's process) has it.
        let reloaded = LinuxCommandUsageStore(file: file)
        #expect(reloaded.load().score("improve", now: now) == 2)
        // The file is the user's own: 0600, as the shell's other stores are kept.
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        // A save from elsewhere is seen where the stamp has moved, not masked by the cache.
        var other = CommandUsage()
        other.record("note", now: now)
        reloaded.save(other)
        #expect(store.load().score("note", now: now) == 1)
    }

    @Test func aCorruptCommandUsageFileIsMovedAsideNotOverwritten() throws {
        let folder = try tempFolder("usage-corrupt")
        let file = folder.appendingPathComponent("command-usage.json")
        try "not json".write(to: file, atomically: true, encoding: .utf8)
        let store = LinuxCommandUsageStore(file: file)
        #expect(store.load() == CommandUsage())
        var usage = CommandUsage()
        usage.record("improve", now: Date(timeIntervalSince1970: 1_700_000_000))
        store.save(usage)
        #expect(LinuxCommandUsageStore(file: file).load() == usage)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains { $0.contains(".corrupt-") })
    }

    // MARK: Recent questions

    @Test func questionHistoryRoundTripsThroughTheCoresFile() throws {
        let folder = try tempFolder("questions")
        let file = folder.appendingPathComponent("recent-questions.json")
        let first = QuestionHistory.Entry(question: "一加一等于几", answer: "二",
                                          date: Date(timeIntervalSince1970: 1_700_000_000))
        let store = LinuxQuestionHistoryStore(file: file)
        #expect(store.load().entries.isEmpty)
        store.record(first)
        // Shown at once, while its write goes on behind it.
        #expect(store.load().entries == [first])
        store.flush()
        // The core's own reader (the Mac's format) and a store made anew both have it.
        #expect(QuestionHistory.load(from: file).entries == [first])
        #expect(LinuxQuestionHistoryStore(file: file).load().entries == [first])
        let second = QuestionHistory.Entry(question: "二加二等于几", answer: "四",
                                           date: Date(timeIntervalSince1970: 1_700_000_100))
        store.record(second)
        store.flush()
        #expect(LinuxQuestionHistoryStore(file: file).load().entries == [second, first])
        // Deleted by hand: as the file says, not as the cache remembers.
        try FileManager.default.removeItem(at: file)
        #expect(store.load().entries.isEmpty)
    }

    // MARK: Learned

    @Test func theLearnedStoreIsFileBackedAndReachesTheSharedStores() throws {
        let folder = try tempFolder("learned")
        let autocomplete = AutocompleteStore()
        let temperature = TemperatureSupport(file: folder.appendingPathComponent("temperature.json"))
        let file = folder.appendingPathComponent("learned.json")
        let learned = LearnedStore(file: file, autocomplete: autocomplete, temperature: temperature)
        #expect(learned.autocomplete === autocomplete)
        #expect(learned.temperature === temperature)
        #expect(!learned.corrected("org.example.Editor", to: .language(.english)))
        #expect(learned.corrected("org.example.Editor", to: .language(.english)))
        #expect(learned.flush())
        let reloaded = LearnedStore(file: file, autocomplete: autocomplete, temperature: temperature)
        #expect(reloaded.startingInput(in: "org.example.Editor") == .language(.english))
    }

    @Test func linuxServicesShareTheFileBackedLearnedStore() {
        // The wiring itself: the default file, the very autocomplete store the services carry, and
        // the shared temperature store, as the Mac's `LearnedShared` has them. Nothing is learned
        // here, so nothing is written.
        let services = SessionServices.linux(engine: StandInEngine())
        #expect(services.learned.file == LearnedStore.defaultURL)
        #expect(services.learned.autocomplete === services.autocomplete)
        #expect(services.learned.temperature === TemperatureSupport.shared)
    }

    // MARK: Config cache stamp and generations

    @Test func aSameSizeConfigRewriteWithItsDatePutBackIsSeen() throws {
        let folder = try tempFolder("config-stamp")
        let url = folder.appendingPathComponent("config.json")
        var config = Config.fresh
        config.typeOutRate = 33
        try config.write(to: url)
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let cache = LinuxConfigCache(url: url)
        let start = ProcessInfo.processInfo.systemUptime
        #expect(cache.load(uptime: start).typeOutRate == 33)
        // The same size, written in place (the same inode), its date put back: size and date say
        // nothing changed, the stamp's ctime and nanoseconds say otherwise.
        config.typeOutRate = 21
        let other = folder.appendingPathComponent("other.json")
        try config.write(to: other)
        let rewritten = try Data(contentsOf: other)
        #expect(rewritten.count == (try Data(contentsOf: url)).count)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: rewritten)
        try handle.close()
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        // Within the recheck interval the cache stands; past it the rewrite is seen.
        #expect(cache.load(uptime: start + 0.1).typeOutRate == 33)
        #expect(cache.load(uptime: start + 1).typeOutRate == 21)
    }

    @Test func aSlowConfigLoadDoesNotPutTheCacheBack() {
        // The first load is held open in its read while a second, later claim lands a newer
        // config; the first finishing afterwards must not store (or answer) its older read.
        final class Gate: @unchecked Sendable {
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let calls = LockedBox(0)
        }
        let gate = Gate()
        let older: Config = { var config = Config.fresh; config.typeOutRate = 33; return config }()
        let newer: Config = { var config = Config.fresh; config.typeOutRate = 21; return config }()
        let cache = LinuxConfigCache(url: URL(fileURLWithPath: "/nonexistent/config.json")) { _ in
            let call = gate.calls.withLock { calls -> Int in calls += 1; return calls }
            if call == 1 {
                gate.entered.signal()
                _ = gate.release.wait(timeout: .now() + 10)
                return older
            }
            return newer
        }
        let start = ProcessInfo.processInfo.systemUptime
        let firstResult = LockedBox<Double?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            firstResult.withLock { $0 = cache.load(uptime: start).typeOutRate }
            done.signal()
        }
        #expect(gate.entered.wait(timeout: .now() + 10) == .success)
        #expect(cache.load(uptime: start + 1).typeOutRate == 21)
        gate.release.signal()
        #expect(done.wait(timeout: .now() + 10) == .success)
        #expect(firstResult.withLock { $0 } == 21)
        #expect(cache.load(uptime: start + 1.1).typeOutRate == 21)
    }
}
