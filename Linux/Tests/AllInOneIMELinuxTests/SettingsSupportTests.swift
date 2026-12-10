import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The settings pages' shared logic (`SettingsSupport`): the custom-command editor's validation and
/// saving (the core's rules, as the config tool and the window apply them), the rewrite-style list's
/// parsing, and the week's counts read back from their file. All offline, all on throwaway values:
/// no config file, keyring or week file of the user's is touched.
@Suite struct SettingsSupportTests {
    private func config(_ commands: [CustomCommand]) -> Config {
        var config = Config.default
        config.customCommands = commands
        return config
    }

    @Test func aValidCommandHasNoProblem() {
        let command = CustomCommand(name: "py", type: .prompt, prompt: "Reply politely.")
        #expect(SettingsSupport.problem(of: command, editing: nil, in: config([]), pluginNames: []) == nil)
    }

    @Test func aBuiltInNameIsTaken() {
        let command = CustomCommand(name: "improve", type: .prompt, prompt: "Reply politely.")
        #expect(SettingsSupport.problem(of: command, editing: nil, in: config([]), pluginNames: [])
            == "another command already has this name")
    }

    @Test func aPluginNameAndAnotherCustomNameAreTaken() {
        let mine = CustomCommand(name: "mine", type: .snippet, text: "hello")
        let byPlugin = CustomCommand(name: "stock", type: .prompt, prompt: "Quote it.")
        #expect(SettingsSupport.problem(of: byPlugin, editing: nil, in: config([mine]), pluginNames: ["stock"]) != nil)
        let sameName = CustomCommand(name: "Mine", type: .snippet, text: "hi")
        #expect(SettingsSupport.problem(of: sameName, editing: nil, in: config([mine]), pluginNames: []) != nil)
        // Editing the one named "mine" under its own name is no clash with itself.
        #expect(SettingsSupport.problem(of: mine, editing: "mine", in: config([mine]), pluginNames: []) == nil)
    }

    @Test func anEmptyPromptAndABadLinkAreProblems() {
        let empty = CustomCommand(name: "py", type: .prompt, prompt: "  ")
        #expect(SettingsSupport.problem(of: empty, editing: nil, in: config([]), pluginNames: [])
            == "write the instruction for the AI")
        let badLink = CustomCommand(name: "web", type: .link, url: "http://example.com/?q={input}")
        #expect(SettingsSupport.problem(of: badLink, editing: nil, in: config([]), pluginNames: []) != nil)
    }

    @Test func savingAddsEditsAndRefusesAClash() {
        let first = CustomCommand(name: "py", type: .prompt, prompt: "One.")
        var config = self.config([])
        let added = SettingsSupport.saving(first, as: nil, in: config)
        #expect(added?.map(\.name) == ["py"])
        config.customCommands = added ?? []
        let edited = CustomCommand(name: "py", type: .prompt, prompt: "Two.")
        #expect(SettingsSupport.saving(edited, as: "py", in: config)?.first?.prompt == "Two.")
        let renamed = CustomCommand(name: "rb", type: .prompt, prompt: "Two.")
        #expect(SettingsSupport.saving(renamed, as: "py", in: config)?.map(\.name) == ["rb"])
        let other = CustomCommand(name: "go", type: .prompt, prompt: "Go.")
        config.customCommands.append(other)
        let clash = CustomCommand(name: "go", type: .prompt, prompt: "Again.")
        #expect(SettingsSupport.saving(clash, as: "py", in: config) == nil)
    }

    @Test func styleNamesParsesTheCatalogOnly() {
        #expect(SettingsSupport.styleNames(fromList: "润色, 简洁") == ["润色", "简洁"])
        #expect(SettingsSupport.styleNames(fromList: "") == [])
        #expect(SettingsSupport.styleNames(fromList: "polish") == ["润色"])
        #expect(SettingsSupport.styleNames(fromList: "不存在的风格") == nil)
        #expect(SettingsSupport.styleNames(fromList: "润色,润色") == nil)
    }

    @Test func weekViewReadsBackWhatWasCounted() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        // Wednesday 2026-12-09 12:00 UTC, a fixed week (Mon 2026-12-07 … Sun 2026-12-13).
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
        let stats = WeekStats(now: { now }, calendar: calendar, salt: Data(repeating: 7, count: 32))
        stats.recordCommand(id: "improve", source: .builtIn, bundleID: "com.example.app", usedAI: true)
        stats.recordCommand(id: "improve", source: .builtIn, bundleID: "com.example.app", usedAI: true)
        stats.recordCommand(id: "mine", source: .own, bundleID: nil, usedAI: false)
        stats.recordClipboardPaste()
        stats.recordTypedCharacters(42)
        let data = try stats.serializedData()

        // The same counts as the page's view of them, from the snapshot itself.
        #expect(SettingsSupport.WeekView(stats.snapshot(for: .current)).distinctAppCount == 1)

        let view = SettingsSupport.weekView(from: data, week: .current)
        #expect(view.commandCount == 3)
        #expect(view.aiCommandCount == 2)
        #expect(view.charactersTyped == 42)
        #expect(view.clipboardPasteCount == 1)
        // The apps are hashes made with a salt this read doesn't hold (the shell keeps it apart, in
        // the secret store): the core drops them rather than miscount, so the count reads 0 here.
        #expect(view.distinctAppCount == 0)
        #expect(view.daysUsed == 1)
        #expect(view.days.count == 7)
        #expect(view.days.first?.date == "2026-12-07")
        #expect(view.topCommands.first?.id == "improve")
        #expect(view.topCommands.first?.count == 2)
        #expect(view.isFirstWeek)

        let previous = SettingsSupport.weekView(from: data, week: .previous)
        #expect(previous.commandCount == 0)
        #expect(previous.days.first?.date == "2026-11-30")
    }

    @Test func weekViewOfNothingIsAnEmptyWeek() {
        let view = SettingsSupport.weekView(from: nil, week: .current)
        #expect(view.commandCount == 0)
        #expect(view.days.count == 7)
        #expect(view.topCommands.isEmpty)
        #expect(view.firstRecordedDay == nil)
    }

    @Test func theAboutVersionIsTheCoresOne() {
        #expect(SettingsSupport.version == AppVersion.string)
        #expect(!SettingsSupport.version.isEmpty)
    }
}
