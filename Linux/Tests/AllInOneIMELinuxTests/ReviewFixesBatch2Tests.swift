import AllInOneIMECore
import Foundation
import Testing
#if canImport(Glibc)
import Glibc
#endif

@testable import AllInOneIMELinux

/// Review batch 2 (storage / secrets / privacy) regressions: multi-instance defaults, corrupt
/// stores moved aside, the content index's exclusions and concurrency, clipboard id traversal,
/// concealed copies, and reminder unit-name sanitizing.
@Suite struct ReviewFixesBatch2Tests {
    private func tempFolder(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-batch2-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func corruptAsides(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.contains(".corrupt-") }
    }

    // MARK: FileKeyValueStore (blocking 13)

    @Test func twoDefaultsInstancesOverOneFileKeepEachOthersKeys() {
        let file = tempFolder("kv").appendingPathComponent("defaults.json")
        let first = FileKeyValueStore(file: file)
        let second = FileKeyValueStore(file: file)
        first.set("one", forKey: "a")
        second.set("two", forKey: "b")
        first.set(true, forKey: "c")
        #expect(first.string(forKey: "b") == "two")
        #expect(second.string(forKey: "a") == "one")
        #expect(second.bool(forKey: "c"))
        // And a fresh instance over the file reads all three back.
        let reread = FileKeyValueStore(file: file)
        #expect(reread.string(forKey: "a") == "one")
        #expect(reread.string(forKey: "b") == "two")
    }

    @Test func defaultsMergeWhatAnotherProcessWrote() throws {
        let folder = tempFolder("kv-merge")
        let file = folder.appendingPathComponent("defaults.json")
        let store = FileKeyValueStore(file: file)
        store.set("mine", forKey: "a")
        // Another process rewrites the file with its own key beside ours.
        let other = FileKeyValueStore(file: folder.appendingPathComponent("other.json"))
        other.set("theirs", forKey: "b")
        let otherData = try Data(contentsOf: folder.appendingPathComponent("other.json"))
        var object = try #require(JSONSerialization.jsonObject(with: otherData) as? [String: Any])
        let mineData = try Data(contentsOf: file)
        let mine = try #require(JSONSerialization.jsonObject(with: mineData) as? [String: Any])
        object.merge(mine) { _, kept in kept }
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        store.set("again", forKey: "c")
        #expect(store.string(forKey: "b") == "theirs")  // not overwritten from a stale cache
        #expect(store.string(forKey: "a") == "mine")
        #expect(store.string(forKey: "c") == "again")
    }

    @Test func corruptDefaultsAreMovedAsideNotOverwritten() throws {
        let folder = tempFolder("kv-corrupt")
        let file = folder.appendingPathComponent("defaults.json")
        try Data("not json".utf8).write(to: file)
        let store = FileKeyValueStore(file: file)
        #expect(store.string(forKey: "a") == nil)
        store.set("fresh", forKey: "a")
        #expect(store.string(forKey: "a") == "fresh")
        let asides = corruptAsides(in: folder)
        #expect(asides.count == 1)
        let kept = try String(contentsOf: folder.appendingPathComponent(asides[0]), encoding: .utf8)
        #expect(kept == "not json")
    }

    // MARK: Corrupt stores (blocking 14)

    @Test func corruptClipboardHistoryIsMovedAsideAndStartsFresh() throws {
        let folder = tempFolder("clip-corrupt")
        let file = folder.appendingPathComponent("clipboard-history.json")
        try Data("{broken".utf8).write(to: file)
        let images = folder.appendingPathComponent("clipboard-images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: images.appendingPathComponent("orphan.png"))
        let store = ClipboardHistoryStore(file: file)
        #expect(store.isEmpty)
        #expect(corruptAsides(in: folder).count == 1)
        #expect(!FileManager.default.fileExists(atPath: images.path))  // orphans don't linger
        store.record(text: "kept", at: Date(timeIntervalSince1970: 1), keeping: 20)
        #expect(ClipboardHistoryStore(file: file).items().map(\.text) == ["kept"])
    }

    @Test func corruptReminderAndOpenHistoryStoresAreMovedAside() throws {
        let folder = tempFolder("stores-corrupt")
        let remindersFile = folder.appendingPathComponent("reminders.json")
        try Data("[{\"id\":".utf8).write(to: remindersFile)
        let reminders = LinuxReminderStore(file: remindersFile)
        #expect(reminders.isEmpty)
        reminders.add(ReminderDraft(title: "x", due: nil, hasTime: false, date: nil,
                                    writtenAsRepeating: false))
        #expect(LinuxReminderStore(file: remindersFile).all().count == 1)

        let openFile = folder.appendingPathComponent("open-history.json")
        try Data("nope".utf8).write(to: openFile)
        let open = LinuxOpenHistory(file: openFile)
        #expect(open.load().entries.isEmpty)
        open.record("/some/where.txt")
        #expect(LinuxOpenHistory(file: openFile).load().entries.map(\.path) == ["/some/where.txt"])
        #expect(corruptAsides(in: folder).count == 2)
    }

    @Test func corruptAgentWatchIsMovedAsideNotOverwritten() throws {
        let folder = tempFolder("agent-corrupt")
        let file = folder.appendingPathComponent("agent-watch.json")
        try Data("{\"tasks\":".utf8).write(to: file)
        let monitor = LinuxAgentMonitor(file: file, notify: { _, _ in })
        #expect(monitor.watchedTasks.isEmpty)
        #expect(corruptAsides(in: folder).count == 1)
        monitor.track(id: "abc", prompt: "do a thing")
        let reloaded = LinuxAgentMonitor(file: file, notify: { _, _ in })
        #expect(reloaded.watchedTasks.map(\.id) == ["abc"])
    }

    // MARK: Content index (blocking 8)

    @Test func contentIndexExcludesHiddenOwnAndSymlinkedFiles() throws {
        let home = tempFolder("index-home")
        let config = home.appendingPathComponent("ownconfig")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws {
            try text.write(to: home.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try write("notes.txt", "findme plain")
        try write(".secret.txt", "findme hidden")
        try write("ownconfig/config.json", "findme own")
        let outside = tempFolder("index-outside")
        try "findme outside".write(to: outside.appendingPathComponent("escaped.txt"),
                                   atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("link.txt"),
            withDestinationURL: home.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent("escape"),
            withDestinationURL: outside)
        // A FIFO with a text name must not hold the build open.
        let fifo = home.appendingPathComponent("pipe.txt")
        #expect(mkfifo(fifo.path, 0o600) == 0)

        let index = LinuxContentIndex(excludedDirectories: [config], homeDirectory: home)
        let found = ["notes.txt", ".secret.txt", "ownconfig/config.json", "link.txt",
                     "escape/escaped.txt", "pipe.txt"]
            .map { FileSearchRanking.Found(path: home.appendingPathComponent($0).path) }
        index.build(from: found)
        #expect(index.count == 1)
        #expect(index.paths(matching: ["findme"]) == [home.appendingPathComponent("notes.txt").path])
    }

    @Test func contentIndexRebuildsAndQueriesConcurrently() throws {
        let home = tempFolder("index-concurrent")
        var found: [FileSearchRanking.Found] = []
        for number in 0..<20 {
            let file = home.appendingPathComponent("file\(number).txt")
            try "shared word\(number)".write(to: file, atomically: true, encoding: .utf8)
            found.append(FileSearchRanking.Found(path: file.path))
        }
        let index = LinuxContentIndex(excludedDirectories: [], homeDirectory: home)
        let snapshot = found
        index.build(from: snapshot)
        DispatchQueue.concurrentPerform(iterations: 200) { iteration in
            if iteration % 10 == 0 {
                index.build(from: snapshot)
            } else {
                _ = index.paths(matching: ["shared"])
                _ = index.count
            }
        }
        #expect(index.paths(matching: ["shared"]).count == 20)
    }

    // MARK: Clipboard (blocking 11, 18, S5)

    @Test func clipboardImageIDsCannotWalkOutOfTheFolder() throws {
        let folder = tempFolder("clip-traversal")
        let file = folder.appendingPathComponent("clipboard-history.json")
        let secret = folder.appendingPathComponent("secret.png")
        try Data("secret".utf8).write(to: secret)
        // A hand-edited history naming the file beside the folder.
        let entry = """
        [{"text":"","copiedAt":1,"imageID":"../secret","imageWidth":1,"imageHeight":1,"imageBytes":6}]
        """
        try Data(entry.utf8).write(to: file)
        let store = ClipboardHistoryStore(file: file)
        #expect(store.imageData(id: "../secret") == nil)
        #expect(store.imageData(id: "..%2fsecret") == nil)
        store.clear()
        #expect(FileManager.default.fileExists(atPath: secret.path))  // not deleted through the id
    }

    @Test func recorderKeepsTextAndImageAndSkipsConcealed() {
        let folder = tempFolder("clip-recorder")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        let clipboard = LockedBox<(text: String?, image: Data?, targets: [String])>((nil, nil, []))
        let image = pngData()
        let recorder = LinuxClipboardRecorder(
            store: store,
            read: { clipboard.withLock { $0.text }.map { ClipboardRead.value($0) } ?? .empty },
            readImage: { clipboard.withLock { $0.image }.map { ClipboardRead.value($0) } ?? .empty },
            targets: { clipboard.withLock { $0.targets } },
            canRead: { true }, loadConfig: { .default }, now: { Date(timeIntervalSince1970: 900) })
        recorder.pollOnce()  // seed
        clipboard.withLock { $0 = ("caption text", image, ["text/plain", "image/png"]) }
        recorder.pollOnce()
        #expect(store.items().count == 2)  // both kept, image first
        #expect(store.items().first?.image != nil)
        #expect(store.items().last?.text == "caption text")
        // A password manager's copy is never kept, and its text is not held as current either.
        clipboard.withLock { $0 = ("hunter2", nil, ["text/plain", "x-kde-passwordManagerHint"]) }
        recorder.pollOnce()
        #expect(store.items().count == 2)
        #expect(recorder.currentClipboardText == nil)
    }

    @Test func recorderSurvivesATransientReadFailure() {
        let folder = tempFolder("clip-transient")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        let reads = LockedBox<[ClipboardRead<String>]>([.empty, .value("kept"), .failed, .value("kept")])
        let recorder = LinuxClipboardRecorder(
            store: store,
            read: { reads.withLock { $0.isEmpty ? .empty : $0.removeFirst() } },
            readImage: { .empty }, targets: { ["text/plain"] }, canRead: { true },
            loadConfig: { .default }, now: { Date(timeIntervalSince1970: 900) })
        recorder.pollOnce()
        recorder.pollOnce()
        #expect(store.items().map(\.text) == ["kept"])
        recorder.pollOnce()  // the tool fails once: not an empty clipboard
        #expect(recorder.currentClipboardText == "kept")
        recorder.pollOnce()  // same text again: not kept twice
        #expect(store.items().count == 1)
    }

    @Test func recorderStateIsHonestAndLimitZeroKeepsNothing() {
        let folder = tempFolder("clip-state")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        let recorder = LinuxClipboardRecorder(
            store: store, read: { .empty }, readImage: { .empty }, targets: { [] },
            canRead: { false }, loadConfig: { .default }, now: { Date() })
        #expect(recorder.state == .unavailable)  // no tool: not recording
        var off = Config.default
        off.clipboardHistory = false
        let offConfig = off
        let offRecorder = LinuxClipboardRecorder(
            store: store, read: { .empty }, readImage: { .empty }, targets: { [] },
            canRead: { true }, loadConfig: { offConfig }, now: { Date() })
        #expect(offRecorder.state == .unavailable)  // off: not recording
        store.record(text: "x", at: Date(), keeping: 0)
        #expect(store.isEmpty)
    }

    @Test func recorderDoesNotReReadAnUnchangedImageEveryLook() {
        let folder = tempFolder("clip-image-cost")
        let store = ClipboardHistoryStore(file: folder.appendingPathComponent("history.json"))
        let imageReads = LockedBox(0)
        let image = pngData()
        let offered = LockedBox<[String]>([])
        let recorder = LinuxClipboardRecorder(
            store: store, read: { .empty },
            readImage: { imageReads.withLock { $0 += 1 }; return .value(image) },
            targets: { offered.withLock { $0 } }, canRead: { true },
            loadConfig: { .default }, now: { Date(timeIntervalSince1970: 900) })
        recorder.pollOnce()  // seed: no image offered
        offered.withLock { $0 = ["image/png"] }
        recorder.pollOnce()  // the copy: read and kept
        recorder.pollOnce()
        recorder.pollOnce()
        // The unchanged offer is not re-read every look (the backstop is slower).
        #expect(imageReads.withLock { $0 } == 1)
        #expect(store.items().count == 1)
    }

    // MARK: Reminder units (blocking 18)

    @Test func reminderUnitNamesAndExecStartAreSanitized() {
        let folder = tempFolder("reminder-units")
        let store = LinuxReminderStore(file: folder.appendingPathComponent("reminders.json"))
        let scheduler = LinuxReminderScheduler(store: store, systemdDir: folder,
                                               systemdAvailable: { true },
                                               toolPath: "/opt/my tools/allinoneime-config",
                                               notify: { _, _ in })
        var stored = store.add(ReminderDraft(title: "x", due: nil, hasTime: true,
                                             date: Date(timeIntervalSince1970: 2_000_000_000),
                                             writtenAsRepeating: false))
        stored.id = "../../evil\nExecStart=/bin/sh"
        let files = scheduler.unitFiles(for: stored, due: Date(timeIntervalSince1970: 2_000_000_000))
        for file in files {
            #expect(!file.name.contains("/"))
            #expect(!file.name.contains(".."))
            #expect(!file.text.split(separator: "\n").contains { $0.hasPrefix("ExecStart=/bin/sh") })
            #expect(file.text.split(separator: "\n").filter { $0.hasPrefix("ExecStart=") }.count <= 1)
        }
        let service = files.first { $0.name.hasSuffix(".service") }?.text ?? ""
        #expect(service.contains("ExecStart=\"/opt/my tools/allinoneime-config\" remind-fire"))
        #expect(!LinuxReminderScheduler.isValidID(stored.id))
        #expect(LinuxReminderScheduler.isValidID(UUID().uuidString))
    }

    /// The smallest PNG the store accepts (signature + IHDR dimensions), as Round12's is.
    private func pngData(width: Int = 4, height: Int = 3) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        data.append(Data([0, 0, 0, 13]))
        data.append(Data("IHDR".utf8))
        for dimension in [width, height] {
            data.append(Data([UInt8(dimension >> 24 & 0xff), UInt8(dimension >> 16 & 0xff),
                              UInt8(dimension >> 8 & 0xff), UInt8(dimension & 0xff)]))
        }
        data.append(Data(repeating: 0, count: 16))
        return data
    }
}
