import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Notes and reminders on Linux, driven headless: `@note`'s destinations over temporary folders (the
/// core's Markdown destination, our own default folder, and Notion refusing cleanly when it isn't set
/// up — no network), and `@reminder`'s store over a temporary file, with the creation notification
/// captured instead of sent.
@Suite struct NotesRemindersTests {
    private func tempFolder(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-\(label)-test-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: Notes

    @Test func theDefaultDestinationSavesAMarkdownFileThatSearchFindsBack() async throws {
        let folder = tempFolder("notes")
        let destination = LinuxMarkdownNotesDestination(folder: folder)
        let saved = try await destination.save(NoteDraft(text: "Buy oat milk\nAnd eggs",
                                                         created: Date(timeIntervalSince1970: 1_700_000_000),
                                                         timeZone: TimeZone(identifier: "UTC") ?? .current))
        let id = try #require(saved.id)
        let file = try #require(URL(string: id))
        #expect(file.pathExtension == "md")
        #expect(FileManager.default.fileExists(atPath: file.path))
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(contents.contains("Buy oat milk"))
        #expect(contents.contains("created:"))  // the core's front matter
        // Saved a second time under the same title: a second file, never over the first.
        _ = try await destination.save(NoteDraft(text: "Buy oat milk"))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files.filter { $0.hasSuffix(".md") }.count == 2)
        // The search finds it back, by a word only in its text and by the title both share.
        #expect(LinuxMarkdownNotesDestination.search("eggs", in: folder).map(\.id) == [id])
        #expect(LinuxMarkdownNotesDestination.search("BUY OAT", in: folder).count == 2)
        #expect(LinuxMarkdownNotesDestination.search("nothing like this", in: folder).isEmpty)
        #expect(try await destination.check() == destination.name)
    }

    @Test func aChosenFolderDestinationSavesIntoThatFolder() async throws {
        let folder = tempFolder("notes-chosen")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var settings = NoteSettings()
        settings.destination = .folder
        settings.folder = folder.path
        let destination = LinuxNoteDestinations.make(settings, defaultFolder: tempFolder("notes-default"))
        let saved = try await destination.save(NoteDraft(text: "In the chosen folder"))
        let file = try #require(saved.id.flatMap(URL.init(string:)))
        #expect(file.deletingLastPathComponent().path == folder.path)
    }

    @Test func theDefaultSettingsMakeOurOwnDestination() async throws {
        // `Config.notes` defaults to Notes: on Linux that is our Markdown folder, not a stand-in that
        // throws (the core's default `noteDestination` does).
        let folder = tempFolder("notes-default")
        let destination = LinuxNoteDestinations.make(NoteSettings(), defaultFolder: folder)
        #expect(destination.leavesDevice == false)
        let saved = try await destination.save(NoteDraft(text: "A default note"))
        #expect(saved.id?.contains(folder.path) == true)
    }

    @Test func notionWithoutATargetRefusesAsNotSetUp() async {
        // No target and (in a test) no token in any keyring: the core's own refusal, no network, and
        // nothing saved anywhere else instead.
        var settings = NoteSettings()
        settings.destination = .notion
        let destination = LinuxNoteDestinations.make(settings, defaultFolder: tempFolder("notes-notion"))
        await #expect(throws: NoteError.notionNotSetUp) {
            _ = try await destination.save(NoteDraft(text: "Nowhere to go"))
        }
    }

    // MARK: Reminders

    private func draft(_ title: String, due: Date?, hasTime: Bool = true) -> ReminderDraft {
        guard let due else { return ReminderDraft(title: title) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let fields: Set<Calendar.Component> = hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
        return ReminderDraft(title: title, due: calendar.dateComponents(fields, from: due),
                             hasTime: hasTime, date: hasTime ? due : nil)
    }

    @Test func theReminderStoreKeepsDraftsAndSortsSoonestFirst() {
        let file = tempFolder("reminders").appendingPathComponent("reminders.json")
        let store = LinuxReminderStore(file: file)
        let later = Date(timeIntervalSince1970: 1_700_100_000)
        let sooner = Date(timeIntervalSince1970: 1_700_000_000)
        store.add(draft("later", due: later), created: sooner)
        store.add(draft("no date", due: nil), created: sooner)
        store.add(draft("sooner", due: sooner), created: sooner)
        #expect(store.all().map(\.title) == ["sooner", "later", "no date"])
        // The fields survive the round trip: title, due components, the exact moment, the time flag.
        let first = store.all().first
        #expect(first?.draft.title == "sooner")
        #expect(first?.draft.hasTime == true)
        #expect(first?.draft.date == sooner)
        #expect(first?.draft.due?.hour == 22)  // 1_700_000_000 is 22:13 UTC
        // And they are really in the file: a fresh store over it reads the same.
        let reread = LinuxReminderStore(file: file)
        #expect(reread.all().map(\.title) == ["sooner", "later", "no date"])
        // The file is the user's alone (the platform's private write).
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes?[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func addingAReminderStoresItAndAnnouncesIt() {
        let file = tempFolder("reminders-add").appendingPathComponent("reminders.json")
        let store = LinuxReminderStore(file: file)
        let box = LockedBox<[LinuxDesktopNotification.Content]>([])
        LinuxReminders.add(draft("Call Alex", due: Date(timeIntervalSince1970: 1_700_000_000)), to: store,
                           notify: { content in box.withLock { $0.append(content) } })
        #expect(store.all().map(\.title) == ["Call Alex"])
        // The saved announcement is generic either way it is sent; the reminder's own words
        // are for when it falls due.
        #expect(box.withLock { $0 } == [.init(title: "AllInOneIME",
                                              body: tr("提醒已保存", "Reminder saved"))])
    }
}
