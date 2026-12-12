import AllInOneIMECore
import CNotify
import Foundation

/// A desktop notification, the desktop's way: straight to the session's notification server
/// over D-Bus (`org.freedesktop.Notifications.Notify`, through `CNotify`), so the title and
/// body travel as D-Bus parameters and a reminder's own text (or an agent's prompt and reply)
/// can be shown as it stands. Where no server answers — no session bus, none running, the
/// call refused or timed out — the fallback is `notify-send` (libnotify), started through the
/// core's process launcher and never waited for, carrying the content's generic words only:
/// the tool's argv is readable in `/proc` by every local user, so the original text never
/// goes in it. Where neither works the notification is simply not shown — a silent
/// degradation, by design: a reminder (or any caller) must never fail, or lose what it
/// stored, because the desktop can't pop a bubble.
///
/// The D-Bus call is synchronous and bounded (`timeoutMsec`, the whole send), so callers keep
/// it off the key thread — as the call sites already are: a reminder added runs in the core's
/// task work, the agent monitor announces from its poll task, an update check from its own
/// detached task, and a reminder falling due fires in the scheduler's own processes (the
/// `remind-fire` command and the watcher daemon), where waiting is also what keeps a
/// short-lived process from exiting before its notification lands.
public enum LinuxDesktopNotification {
    /// What a notification says, both ways it can be sent: `title`/`body` as they stand, for
    /// the D-Bus call, and the generic words the `notify-send` fallback may carry in argv.
    /// Content that is already generic (a version number, "Reminder saved") names itself as
    /// its own fallback through the two-argument form.
    public struct Content: Equatable, Sendable {
        public var title: String
        public var body: String
        public var fallbackTitle: String
        public var fallbackBody: String

        public init(title: String, body: String, fallbackTitle: String, fallbackBody: String) {
            self.title = title
            self.body = body
            self.fallbackTitle = fallbackTitle
            self.fallbackBody = fallbackBody
        }

        public init(title: String, body: String) {
            self.init(title: title, body: body, fallbackTitle: title, fallbackBody: body)
        }
    }

    /// How long the whole D-Bus send may block its caller: long enough for a notification
    /// server the bus has to start first, short enough that a hung one costs its caller —
    /// never a keystroke — two seconds before the generic fallback.
    static let timeoutMsec: Int32 = 2000

    /// The app name the notification server is told, whichever way the bubble is sent.
    static let appName = "AllInOneIME"

    /// `text` with the markup a notification body would otherwise interpret (`<b>`, links)
    /// escaped to plain words: a body is text, never markup of its own choosing.
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// The D-Bus call's parameters for `content`: the title as the summary (the specification
    /// keeps it plain text, on one line — a prompt's newlines become spaces, and no NUL may
    /// ride a D-Bus string or a C one), the body escaped to plain words, and the bound.
    static func dbusParameters(for content: Content)
        -> (appName: String, summary: String, body: String, timeoutMsec: Int32) {
        let summary = content.title
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let body = escaped(content.body.replacingOccurrences(of: "\0", with: ""))
        return (appName, summary, body, timeoutMsec)
    }

    /// The fallback tool's arguments for `content`: the generic words only, escaped as they
    /// always were, behind `--` — a title starting with `-` is a title, not an option of
    /// notify-send's. The original title and body are nowhere in them.
    static func fallbackArguments(for content: Content) -> [String] {
        ["--", escaped(content.fallbackTitle.replacingOccurrences(of: "\0", with: "")),
         escaped(content.fallbackBody.replacingOccurrences(of: "\0", with: ""))]
    }

    /// Sends `content`: D-Bus with the words as they stand, and only where that fails, the
    /// generic fallback.
    public static func send(_ content: Content) {
        send(content, dbus: { sendOverDBus($0) }, fallback: { sendViaNotifySend($0) })
    }

    /// Content that is already generic, sent as itself either way.
    public static func send(title: String, body: String) {
        send(Content(title: title, body: body))
    }

    /// The choice itself, with the two ways in as seams a test stands in for: the fallback
    /// runs only where the D-Bus send says it didn't land.
    static func send(_ content: Content, dbus: (Content) -> Bool, fallback: (Content) -> Void) {
        if !dbus(content) { fallback(content) }
    }

    /// The D-Bus send (`CNotify`): whether the server took it. The failure's words are the
    /// server's or the bus's, never the content's, and are dropped rather than logged — a
    /// desktop with no notification server would otherwise write a line per reminder into
    /// the journal, and the generic bubble is the answer either way.
    private static func sendOverDBus(_ content: Content) -> Bool {
        let parameters = dbusParameters(for: content)
        var error: UnsafeMutablePointer<CChar>?
        let result = aioime_notify_send(parameters.appName, parameters.summary, parameters.body,
                                        parameters.timeoutMsec, &error)
        if let error { aioime_notify_string_free(error) }
        return result == 0
    }

    /// The `notify-send` fallback, as it always ran: resolved on the shell's path, launched
    /// through the core's launcher, never waited for. When the tool isn't installed the
    /// notification is simply not shown.
    private static func sendViaNotifySend(_ content: Content) {
        guard let tool = CommandRunner.resolve("notify-send", path: LinuxShellEnvironment.path) else { return }
        let launcher = Platform.current.processes
        guard launcher.canLaunch else { return }
        let spec = LaunchSpec(executable: tool, arguments: fallbackArguments(for: content),
                              standardInput: .null, standardOutput: .null, standardError: .null)
        _ = try? launcher.launch(spec)
    }
}
