import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The desktop notification's two ways out, as pure logic: what the D-Bus call is handed
/// (the words as they stand), what the `notify-send` fallback may carry in argv (the generic
/// words only), and which of the two runs. The D-Bus call itself needs a session bus and a
/// notification server, so it is accepted against a fake server, not here.
@Suite struct DesktopNotificationTests {
    private var content: LinuxDesktopNotification.Content {
        .init(title: "Call Alex about <the thing>", body: "Bring <b>notes</b> & pens",
              fallbackTitle: "AllInOneIME", fallbackBody: "Reminder due")
    }

    @Test func dbusParametersCarryTheWordsAsTheyStand() {
        let parameters = LinuxDesktopNotification.dbusParameters(for: content)
        #expect(parameters.appName == "AllInOneIME")
        // The summary is plain text: the title itself, markup and all, not escaped words.
        #expect(parameters.summary == "Call Alex about <the thing>")
        // The body is escaped: a reply's markup is text, never the bubble's own.
        #expect(parameters.body == "Bring &lt;b&gt;notes&lt;/b&gt; &amp; pens")
        #expect(parameters.timeoutMsec == 2000)
    }

    @Test func dbusSummaryIsOneLineWithoutNul() {
        let messy = LinuxDesktopNotification.Content(
            title: "-first\nsecond\r\nthird\0fourth", body: "line one\nline two\0")
        let parameters = LinuxDesktopNotification.dbusParameters(for: messy)
        #expect(parameters.summary == "-first second thirdfourth")
        // The body keeps its lines; only the NUL no D-Bus string may carry is dropped.
        #expect(parameters.body == "line one\nline two")
    }

    @Test func fallbackArgumentsCarryOnlyTheGenericWords() {
        let arguments = LinuxDesktopNotification.fallbackArguments(for: content)
        #expect(arguments == ["--", "AllInOneIME", "Reminder due"])
        // The original words are nowhere in the tool's argv.
        #expect(!arguments.joined(separator: " ").contains("Alex"))
        #expect(!arguments.joined(separator: " ").contains("notes"))
    }

    @Test func fallbackArgumentsEscapeAndKeepADashTitleATitle() {
        let generic = LinuxDesktopNotification.Content(title: "ignored", body: "ignored",
                                                       fallbackTitle: "-<b>hi</b>",
                                                       fallbackBody: "a & b")
        #expect(LinuxDesktopNotification.fallbackArguments(for: generic)
            == ["--", "-&lt;b&gt;hi&lt;/b&gt;", "a &amp; b"])
    }

    @Test func theFallbackRunsOnlyWhereDbusDidNotLand() {
        let calls = LockedBox<[String]>([])
        LinuxDesktopNotification.send(content,
                                      dbus: { _ in calls.withLock { $0.append("dbus") }; return true },
                                      fallback: { _ in calls.withLock { $0.append("fallback") } })
        #expect(calls.withLock { $0 } == ["dbus"])

        let failed = LockedBox<[LinuxDesktopNotification.Content]>([])
        LinuxDesktopNotification.send(content, dbus: { _ in false },
                                      fallback: { sent in failed.withLock { $0.append(sent) } })
        #expect(failed.withLock { $0 } == [content])
    }

    @Test func aDueReminderShowsItsOwnWordsAndFallsBackGeneric() {
        let stored = LinuxReminderStore.Stored(
            draft: ReminderDraft(title: "给 Alex 打电话", due: nil, hasTime: true,
                                 date: Date(timeIntervalSince1970: 1_700_000_000),
                                 writtenAsRepeating: false),
            id: "id", created: Date(timeIntervalSince1970: 1_699_000_000))
        let due = LinuxReminderScheduler.dueNotification(for: stored)
        #expect(due.title == "给 Alex 打电话")
        #expect(due.body == tr("提醒时间到了", "Reminder due"))
        #expect(due.fallbackTitle == "AllInOneIME")
        #expect(due.fallbackBody == tr("提醒时间到了", "Reminder due"))
    }

    @Test func aDoneAgentShowsTheMacsInformationAndFallsBackGeneric() {
        let task = AgentWatch.Task(id: "abc123", prompt: "the prompt as typed")
        let named = AgentSession(sessionId: "abc123-session", name: "Fix the parser")
        let reply = String(repeating: "r", count: 300)
        let done = LinuxAgentMonitor.notification(for: .done(task, named), reply: reply)
        #expect(done.title == tr("Claude 完成了：", "Claude is done: ") + "Fix the parser")
        #expect(done.body == String(repeating: "r", count: 240))  // the Mac's cut
        #expect(done.fallbackTitle == tr("Claude 完成了", "Claude is done"))
        #expect(done.fallbackBody == tr("在 @tasks 里查看", "See it under @tasks"))
        #expect(!done.fallbackTitle.contains("parser"))
        #expect(!done.fallbackBody.contains("rrr"))
    }

    @Test func anUnnamedAgentIsAnnouncedByItsPrompt() {
        let task = AgentWatch.Task(id: "abc123", prompt: String(repeating: "p", count: 200))
        let unnamed = AgentSession(sessionId: "abc123-session", name: nil)
        let done = LinuxAgentMonitor.notification(for: .done(task, unnamed), reply: nil)
        // The prompt stands in for the name, the whole title cut to the Mac's 120.
        #expect(done.title.count == 120)
        #expect(done.title.hasPrefix(tr("Claude 完成了：", "Claude is done: ")))
        // No reply read: where to see it, as the generic bubble already said.
        #expect(done.body == tr("在 @tasks 里查看", "See it under @tasks"))
    }

    @Test func aWaitingAgentSaysWhereToGoOnAndShowsNoReply() {
        let task = AgentWatch.Task(id: "abc123", prompt: "the prompt as typed")
        let session = AgentSession(sessionId: "abc123-session", name: nil)
        let waiting = LinuxAgentMonitor.notification(for: .needsYou(task, session),
                                                     reply: "a reply the Mac doesn't show here")
        #expect(waiting.title == tr("Claude 在等你：", "Claude needs you: ") + "the prompt as typed")
        #expect(waiting.body == tr("在 @tasks 里打开它，在终端里继续",
                                   "Open it under @tasks to go on in a terminal"))
        #expect(waiting.fallbackTitle == tr("Claude 在等你", "Claude needs you"))
        #expect(waiting.fallbackBody == waiting.body)
    }
}
