import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 19 (work B): the four round-18 failures — `@js` evaluating through the
/// shell's own executable, a timed Chinese reminder storing, clipboard tools
/// spawning from any working directory, and a selection in an ordinary GTK
/// field (Mousepad: surrounding text told, no content type ever set) reaching
/// `@improve`. The desktop evidence is in `acceptance/round19-work-b/`; these
/// pin the seams headless.
@Suite struct Round19BTests {
    @Test func javaScriptEvaluatesOnTheLinuxPlatform() {
        let context = Platform.linux.scripts.makeContext()
        #expect(context?.evaluate("6*7+1")?.numberValue == 43)
        #expect(context?.evaluate("Math.max(6,7)")?.numberValue == 7)
        #expect(InlineCode.javaScriptHostOption == "--run-js")
    }

    @Test func aTimedChineseReminderParsesAndStores() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        // 2026-12-12 02:00 UTC: 明天三点 is 2026-12-13 15:00.
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 2)) ?? Date()
        let draft = ReminderParser(calendar: calendar, detect: LinuxDateDetector(now: { now }).dates)
            .parse("明天三点提醒我喝水", now: now)
        #expect(draft.hasTime)
        #expect(draft.due?.year == 2026)
        #expect(draft.due?.month == 12)
        #expect(draft.due?.day == 13)
        #expect(draft.due?.hour == 15)
        #expect(draft.due?.minute == 0)
        #expect(draft.title.contains("喝水"))

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-round19b-reminders-\(UUID().uuidString)/reminders.json")
        let store = LinuxReminderStore(file: file)
        let stored = store.addStored(draft, created: now)
        #expect(stored != nil)
        #expect(store.all().first?.hasTime == true)
        #expect(store.all().first?.date == draft.date?.timeIntervalSince1970)
        // The firing path's claim: due and unfired at its time, fired once.
        #expect(store.dueUnfired(now: draft.date ?? now).count == 1)
        if let id = stored?.id {
            #expect(store.markFired(id: id, at: draft.date ?? now))
            #expect(store.dueUnfired(now: draft.date ?? now).isEmpty)
        }
    }

    @Test func anUntoldFieldThatTellsItsTextGivesItsSelection() {
        // Mousepad's telling: surrounding text with a selection, and no content
        // type ever set (`passwordField` nil). The selection is the user's own,
        // handed to the engine by the client; a password purpose still reads
        // as nothing, and an untold field telling no text stays unknown.
        let surrounding = SurroundingText(text: "今天天气不错", cursor: 0, anchor: 6)
        var context = FieldContext()
        LinuxFieldReading.read([.passwordField, .selectedRange, .selection],
                               surrounding: surrounding, passwordField: nil, into: &context)
        #expect(context.passwordFieldUnknown == false)
        #expect(context.selectedRange == 0..<6)
        #expect(context.selection?.text == "今天天气不错")

        var password = FieldContext()
        LinuxFieldReading.read([.passwordField, .selection],
                               surrounding: surrounding, passwordField: true, into: &password)
        #expect(password.selection == nil)

        var untold = FieldContext()
        LinuxFieldReading.read([.passwordField, .selection],
                               surrounding: nil, passwordField: nil, into: &untold)
        #expect(untold.passwordFieldUnknown == true)
        #expect(untold.selection == nil)
    }

    @Test func theSelectionStartsADraftWithoutAContentType() {
        let client = RecordingIBusClient()
        client.setField("今天天气不错", cursor: 0, anchor: 6)
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        bridge.focusIn(app: "Mousepad")  // no content type told, as GTK tells it
        bridge.surroundingTextChanged(client.surrounding)
        _ = bridge.key(keyval: UInt32("@".unicodeScalars.first?.value ?? 0), keycode: 0, state: 0, characters: "@")
        #expect(bridge.session.composer.selection?.text == "今天天气不错")
    }
}
