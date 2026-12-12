import AllInOneIMECore
import Foundation
import Glibc

/// What a clipboard read found. `empty` and `failed` are different facts: an empty clipboard is
/// a change to record as such, a tool that timed out or died is not — the history recorder keeps
/// its last-seen state across a failure instead of mistaking it for a cleared clipboard.
public enum ClipboardRead<Value> {
    case value(Value)
    case empty
    /// The clipboard is marked concealed/transient (a password manager's copy): never recorded,
    /// never handed to a session.
    case concealed
    case failed
    /// More than the shell will read: not recorded, and not mistaken for empty.
    case tooLarge
}

extension ClipboardRead: Sendable where Value: Sendable {}

/// The clipboard (`SessionOutput.copy`, and the reads clipboard history answers with), the desktop's way for
/// a process with no window of its own: `wl-copy`/`wl-paste` on Wayland, `xclip`/`xsel` on X11, whichever is
/// installed. Writing feeds the text on the tool's standard input; reading takes its standard output.
///
/// Writes never run on the caller's thread (the engine's): they are queued, fed with `SIGPIPE`
/// ignored (a tool that exits early must not kill the input method), waited out with a timeout,
/// and their exit status is reported to the completion — a copy that didn't land is said, not
/// assumed. Reads are bounded in size and time the same way.
public enum LinuxClipboard {
    /// How long a clipboard tool may take before it is ended and the attempt called failed.
    static let toolTimeout: TimeInterval = 3
    /// The most text read in one look (the history keeps 100k characters; a megabyte of UTF-8 is
    /// past any of it, and reading more only to throw it away is the cost this bounds).
    static let maxTextBytes = 1024 * 1024

    private static let writeQueue = DispatchQueue(label: "allinoneime.clipboard-write", qos: .userInitiated)

    /// `SIGPIPE` ignored once, for the process: writing to a clipboard tool that already exited
    /// is an `EPIPE` to handle, never a signal that ends the engine.
    private static let ignoreSIGPIPE: Void = { signal(SIGPIPE, SIG_IGN) }()

    struct Tool: Equatable {
        var path: String
        var arguments: [String]
    }

    /// The tools for one job, the session's own display first, the other display's as fallback
    /// where that display exists too (a Wayland session's XWayland clipboard, an X11 session
    /// with a Wayland compositor beside it). A display the session doesn't have contributes
    /// no tools: `wl-paste` with no compositor and `xclip` with no X server both fail in a
    /// way that looks like an empty clipboard, and mistaking that for empty would hide the
    /// other display's real content. With neither display named (a headless test), every
    /// installed tool is a candidate, as before.
    ///
    /// GNOME's compositor (Mutter) offers no data-control protocol, so wl-copy and wl-paste
    /// reach its clipboard only by opening a small window of their own to take focus: the
    /// focused field loses focus for a moment, which IBus tells the engine as a focus-out and
    /// focus-in, and the history's poll (every 0.6s) would do it over and over. There the X11
    /// tools go first, through XWayland, whose clipboard Mutter keeps in step with the Wayland
    /// one. The history's poll (`polling`, so `waylandFallback` false) never falls back to
    /// wl-paste there: with no X server it has no tool, and the history says it is unavailable
    /// rather than take focus every 0.6s. A read or a write the user asked for still falls back
    /// to wl-paste or wl-copy: one moment's focus change, rather than no clipboard at all.
    static func tools(wayland: [Tool], waylandFallback: Bool = true, x11: [Tool],
                      environment: [String: String] = ProcessInfo.processInfo.environment) -> [Tool] {
        let hasWayland = environment["WAYLAND_DISPLAY"]?.isEmpty == false
        let hasX11 = environment["DISPLAY"]?.isEmpty == false
        let ordered: [Tool]
        if hasWayland, focusTakingWaylandTools(environment) {
            ordered = (hasX11 ? x11 : []) + (waylandFallback ? wayland : [])
        } else {
            switch (hasWayland, hasX11) {
            case (true, true): ordered = wayland + x11
            case (true, false): ordered = wayland
            case (false, true): ordered = x11
            case (false, false): ordered = wayland + x11
            }
        }
        return ordered.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Whether this desktop's compositor makes wl-copy and wl-paste take focus (no data-control
    /// protocol): GNOME, under any of the names its sessions give (`GNOME`, `ubuntu:GNOME`,
    /// `GNOME-Classic:GNOME`, …).
    static func focusTakingWaylandTools(_ environment: [String: String]) -> Bool {
        (environment["XDG_CURRENT_DESKTOP"] ?? "").split(separator: ":")
            .contains { $0.uppercased().hasPrefix("GNOME") }
    }

    private static var writeTextTools: [Tool] {
        tools(wayland: [Tool(path: LinuxOpen.toolPath("wl-copy"), arguments: [])],
              x11: [Tool(path: LinuxOpen.toolPath("xclip"), arguments: ["-selection", "clipboard"]),
                    Tool(path: LinuxOpen.toolPath("xsel"), arguments: ["--clipboard", "--input"])])
    }

    private static var writeImageTools: [Tool] {
        // No xsel: it cannot name a type, so a PNG fed to it lands as text and the paste is
        // garbage — reported as no tool instead of a false success.
        tools(wayland: [Tool(path: LinuxOpen.toolPath("wl-copy"), arguments: ["--type", "image/png"])],
              x11: [Tool(path: LinuxOpen.toolPath("xclip"), arguments: ["-selection", "clipboard", "-t", "image/png"])])
    }

    private static func readTextTools(polling: Bool = false) -> [Tool] {
        tools(wayland: [Tool(path: LinuxOpen.toolPath("wl-paste"), arguments: ["--no-newline"])], waylandFallback: !polling,
              x11: [Tool(path: LinuxOpen.toolPath("xclip"), arguments: ["-o", "-selection", "clipboard"]),
                    Tool(path: LinuxOpen.toolPath("xsel"), arguments: ["--clipboard", "--output"])])
    }

    private static func readImageTools(polling: Bool = false) -> [Tool] {
        tools(wayland: [Tool(path: LinuxOpen.toolPath("wl-paste"), arguments: ["--type", "image/png"])], waylandFallback: !polling,
              x11: [Tool(path: LinuxOpen.toolPath("xclip"), arguments: ["-o", "-selection", "clipboard", "-t", "image/png"])])
    }

    private static func targetTools(polling: Bool = false) -> [Tool] {
        tools(wayland: [Tool(path: LinuxOpen.toolPath("wl-paste"), arguments: ["--list-types"])], waylandFallback: !polling,
              x11: [Tool(path: LinuxOpen.toolPath("xclip"), arguments: ["-o", "-selection", "clipboard", "-t", "TARGETS"])])
    }

    /// Whether any tool can read the clipboard here (the history's honest state asks).
    public static var canRead: Bool { !readTextTools().isEmpty }

    /// Whether the history's poll has a tool that can read the clipboard without taking focus
    /// (see `tools`): its honest state asks this, not `canRead`.
    public static var canPoll: Bool { !readTextTools(polling: true).isEmpty && !targetTools(polling: true).isEmpty }

    /// Whether a tool can list the offered types — the concealed check's tool.
    /// xsel alone cannot: a history that cannot tell a password manager's copy
    /// from any other does not record at all (the recorder's rule), rather than
    /// record concealed copies it had no way to see.
    public static var canListTargets: Bool { !targetTools().isEmpty }

    /// The offer after a read, checked against the offer before it: the targets
    /// query and the read are not atomic, so a copy that landed between them —
    /// a password manager's, say — must not be handed over under the earlier
    /// offer's clean bill. Concealed now: concealed. Changed at all: failed
    /// (the next look reads the new offer whole). Unchanged: the read stands.
    /// An offer that couldn't be listed at all (nil on either side) is failed
    /// too: unknown is not clean, and a concealed copy must not pass just
    /// because no tool could name its types.
    static func recheck<Value>(_ read: ClipboardRead<Value>, before: [String]?,
                               after: [String]?) -> ClipboardRead<Value> {
        guard let before, let after else { return .failed }
        if isConcealed(after) { return .concealed }
        return Set(after) == Set(before) ? read : .failed
    }

    // MARK: Writing

    /// Puts `text` on the clipboard, off the caller's thread; `completion` hears whether it
    /// landed (a tool ran and exited cleanly) on the write queue.
    public static func set(_ text: String, completion: @escaping @Sendable (Bool) -> Void = { _ in }) {
        write(Data(text.utf8), tools: writeTextTools, completion: completion)
    }

    /// Puts an image on the clipboard (a kept history image's paste, `PlatformAction.pasteImage`):
    /// the same tools, fed the PNG with its type named. The app pastes it with its own ⌃V after —
    /// IBus gives an engine no way to post that key.
    public static func setImage(_ data: Data, completion: @escaping @Sendable (Bool) -> Void = { _ in }) {
        write(data, tools: writeImageTools, completion: completion)
    }

    private static func write(_ data: Data, tools: [Tool], completion: @escaping @Sendable (Bool) -> Void) {
        _ = ignoreSIGPIPE
        writeQueue.async {
            for tool in tools {
                let result = run(tool, input: data, outputLimit: 0)
                if result.status == 0 { completion(true); return }
            }
            FileHandle.standardError.write(Data(
                "allinoneime-linux: no clipboard tool accepted the copy\n".utf8))
            completion(false)
        }
    }

    // MARK: Reading

    /// The clipboard's offered types (`TARGETS` / `--list-types`), or nil when no tool can say
    /// (xsel alone, or the query failed). One spawn answers three questions for the recorder:
    /// is this copy concealed, does it hold an image worth reading, and has the offer changed.
    public static func targets(polling: Bool = false) -> [String]? {
        for tool in targetTools(polling: polling) {
            let result = run(tool, input: nil, outputLimit: 64 * 1024)
            guard result.status == 0, let text = String(data: result.output, encoding: .utf8) else { continue }
            return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return nil
    }

    /// Whether an offered type marks the copy as not for keeping: KDE's password-manager hint,
    /// and the concealed/transient types password managers offer on the other desktops.
    public static func isConcealedTarget(_ target: String) -> Bool {
        let lowered = target.lowercased()
        return lowered.contains("passwordmanagerhint") || lowered.contains("concealed")
            || lowered.contains("transienttype") || lowered == "x-kde-passwordmanagerhint"
    }

    public static func isConcealed(_ targets: [String]) -> Bool {
        targets.contains(where: isConcealedTarget)
    }

    /// The clipboard's text now. Waits for its tool (bounded), so it runs only where waiting is
    /// allowed: the history recorder's own thread, and the background queue the bridge answers a
    /// clipboard read from — never the engine's main thread (the core's rule 6).
    public static func readText() -> ClipboardRead<String> {
        // No targets tool, no read: without the offer the concealed check
        // cannot be made, and handing the text over anyway is how a password
        // manager's copy would reach a session (the recorder's rule, alike).
        guard let before = targets() else { return .failed }
        if isConcealed(before) { return .concealed }
        return recheck(readTextUnchecked(), before: before, after: targets())
    }

    /// `readText` without the concealed check, for a caller that already holds
    /// the targets and has checked them itself — never a session-facing read
    /// on its own.
    public static func readTextUnchecked(polling: Bool = false) -> ClipboardRead<String> {
        var sawEmpty = false
        for tool in readTextTools(polling: polling) {
            let result = run(tool, input: nil, outputLimit: maxTextBytes)
            if result.tooLarge { return .tooLarge }
            if result.failed { continue }
            // A nonzero exit is "no selection / no text target" on this display — the other
            // display's tool still gets its turn before empty is answered.
            guard result.status == 0 else { sawEmpty = true; continue }
            guard let text = String(data: result.output, encoding: .utf8) else { sawEmpty = true; continue }
            if !text.isEmpty { return .value(text) }
            sawEmpty = true
        }
        return sawEmpty ? .empty : .failed
    }

    /// The clipboard's image now (its PNG). Waits for its tool, like `readText`.
    public static func readImage() -> ClipboardRead<Data> {
        guard let before = targets() else { return .failed }
        if isConcealed(before) { return .concealed }
        guard before.contains("image/png") else { return .empty }
        return recheck(readImageUnchecked(), before: before, after: targets())
    }

    /// `readImage` without the targets check, for a caller that already holds
    /// them and has checked them itself — never a session-facing read on its own.
    public static func readImageUnchecked(polling: Bool = false) -> ClipboardRead<Data> {
        var sawEmpty = false
        for tool in readImageTools(polling: polling) {
            let result = run(tool, input: nil, outputLimit: ClipboardHistoryImage.maxBytes)
            if result.tooLarge { return .tooLarge }
            if result.failed { continue }
            guard result.status == 0, LinuxPNG.isPNG(result.output) else { sawEmpty = true; continue }
            return .value(result.output)
        }
        return sawEmpty ? .empty : .failed
    }

    /// `readText` on a background queue, the answer handed back on it: how the bridge answers the
    /// session's clipboard reads without blocking the engine's thread. A concealed copy answers
    /// as nothing — a password on the clipboard is not the session's to read.
    public static func readTextAsync(_ answer: @escaping @Sendable (ClipboardContent) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            if case let .value(text) = readText() { answer(.text(text)) } else { answer(.none) }
        }
    }

    /// The clipboard as the session reads it: an image where it holds one (a screenshot copied is
    /// the image, as the Mac's read answers it), else its text, else nothing. Background queue, as
    /// `readTextAsync` is; a concealed copy is nothing, as above.
    public static func readContentAsync(_ answer: @escaping @Sendable (ClipboardContent) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            answer(contentForSession(before: targets(), targetsAfter: { targets() },
                                     readImage: { readImageUnchecked() },
                                     readText: { readTextUnchecked() }))
        }
    }

    /// What a session is handed for one offer: nothing where the offer is
    /// unknown (nil — the concealed check couldn't be made, so the unchecked
    /// reads are not even run) or concealed; else the image where one is
    /// offered, else the text, each rechecked against the offer after it.
    static func contentForSession(before: [String]?,
                                  targetsAfter: () -> [String]?,
                                  readImage: () -> ClipboardRead<Data>,
                                  readText: () -> ClipboardRead<String>) -> ClipboardContent {
        guard let before, !isConcealed(before) else { return .none }
        // Read, then recheck the offer (see `recheck`): what changed under
        // the read is not handed over.
        if before.contains("image/png"),
           case let .value(image) = recheck(readImage(), before: before, after: targetsAfter()) {
            return .image(image)
        }
        if case let .value(text) = recheck(readText(), before: before, after: targetsAfter()) {
            return .text(text)
        }
        return .none
    }

    // MARK: Running a tool

    struct ToolResult {
        var status: Int32 = -1
        var output = Data()
        /// The tool couldn't be started, died by a signal, or outlived its timeout.
        var failed = false
        var tooLarge = false
    }

    /// One tool, waited out with bounds: `input` fed on a side queue (a full pipe must not hold
    /// the wait), output read up to `outputLimit` (past it the tool is ended and `tooLarge`
    /// said), the whole run ended at `toolTimeout`. The caller is never the engine's thread.
    static func run(_ tool: Tool, input: Data?, outputLimit: Int) -> ToolResult {
        _ = ignoreSIGPIPE
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool.path)
        process.arguments = tool.arguments
        // A clipboard tool needs no working directory of the engine's: Foundation starts it in
        // this process's directory by default, and where that directory is gone or not the
        // user's to enter (a session started from elsewhere), the spawn itself fails with
        // EACCES and every read looks like an empty clipboard. Home is always enterable.
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        // Only the pipes this run uses, and every end closed by hand below: the recorder
        // polls every 0.6s for the life of the engine, and a pipe end left to deinit —
        // which Foundation's process bookkeeping can hold past the child's end — leaks
        // a descriptor a poll until the engine hits its open-file limit and every
        // spawn fails (round 19: 1023 descriptors, "Bad file descriptor" on each poll).
        let inputPipe = input == nil ? nil : Pipe()
        let outputPipe = outputLimit > 0 ? Pipe() : nil
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = outputPipe ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Foundation on Linux lets go of a Process, and of its pipes' descriptors, only once
        // something has waited for it with waitUntilExit (the core's FoundationProcessLauncher
        // measured this). `wait` no longer calls it, since a tool that leaves a server behind
        // would hold it; so it is called here, once Foundation has seen the end and it returns at
        // once. Without it every look of the history's poll kept a Process and its descriptors.
        process.terminationHandler = { process in
            process.terminationHandler = nil
            DispatchQueue.global(qos: .utility).async { process.waitUntilExit() }
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? inputPipe?.fileHandleForReading.close()
            try? inputPipe?.fileHandleForWriting.close()
            try? outputPipe?.fileHandleForReading.close()
            try? outputPipe?.fileHandleForWriting.close()
            FileHandle.standardError.write(Data(
                "allinoneime-linux: clipboard tool \(tool.path) couldn't be started: \(error.localizedDescription)\n".utf8))
            return ToolResult(failed: true)
        }
        // The child's ends are its own now; ours would only hold the pipes open.
        try? inputPipe?.fileHandleForReading.close()
        try? outputPipe?.fileHandleForWriting.close()
        if let input, let inputPipe {
            let handle = inputPipe.fileHandleForWriting
            DispatchQueue.global(qos: .userInitiated).async {
                writeAll(input, to: handle.fileDescriptor)
                try? handle.close()
            }
        }
        var result = ToolResult()
        if let outputPipe {
            let read = readBounded(outputPipe.fileHandleForReading, limit: outputLimit,
                                   process: process)
            try? outputPipe.fileHandleForReading.close()
            result.output = read.data
            result.tooLarge = read.tooLarge
        }
        let end = wait(process, timeout: toolTimeout)
        result.failed = end.failed
        result.status = end.status
        return result
    }

    /// `data` written whole, `EPIPE` and friends simply ending the write (the tool is gone; its
    /// exit status says so). Raw `write`, so no Foundation exception can take the engine down.
    private static func writeAll(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var written = 0
            while written < data.count {
                let count = Glibc.write(fd, base.advanced(by: written), data.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    return
                }
                written += count
            }
        }
    }

    /// Output up to `limit` bytes; past it, the tool is ended and `tooLarge` said. Reading and
    /// the timeout run together: a tool that prints nothing and hangs is ended by `wait`'s
    /// deadline via the read's own poll.
    private static func readBounded(_ handle: FileHandle, limit: Int,
                                    process: Process) -> (data: Data, tooLarge: Bool) {
        var data = Data()
        let fd = handle.fileDescriptor
        let deadline = Date().addingTimeInterval(toolTimeout)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = max(0, Int(deadline.timeIntervalSinceNow * 1000))
            let ready = poll(&pollFD, 1, Int32(min(remaining, 250)))
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                if Date() >= deadline { process.terminate(); break }
                if !process.isRunning { break }
                continue
            }
            let wanted = min(buffer.count, limit + 1 - data.count)
            let count = buffer.withUnsafeMutableBytes { Glibc.read(fd, $0.baseAddress, wanted) }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        if data.count > limit {
            process.terminate()
            return (Data(), true)
        }
        return (data, false)
    }

    /// Waits for the tool, ending it at the timeout (terminate, then kill): a clipboard owner
    /// that never answers must not hold the recorder — or a copy — forever.
    ///
    /// The tool's own end is read with `waitid` (WNOWAIT: Foundation still collects it), not from
    /// `isRunning`. Foundation on Linux learns of an end only once every process that inherited
    /// the tool's descriptors has gone too, and wl-copy, xclip and xsel all leave a process behind
    /// that serves the copy until the next one replaces it. Waited out on `isRunning`, every copy
    /// ran to the timeout, was reported failed, and `waitUntilExit` then held the write queue until
    /// that server ended. `failed`: timed out, or ended by a signal.
    private static func wait(_ process: Process, timeout: TimeInterval) -> (status: Int32, failed: Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            switch end(of: process) {
            case let .exited(status): return (status, false)
            case .signaled: return (-1, true)
            case .running: break
            }
            if Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        process.terminate()
        let grace = Date().addingTimeInterval(0.5)
        while case .running = end(of: process), Date() < grace { Thread.sleep(forTimeInterval: 0.01) }
        if case .running = end(of: process) { kill(process.processIdentifier, SIGKILL) }
        // No `waitUntilExit` here: what the tool left behind may hold Foundation's wait for good.
        return (-1, true)
    }

    private enum ToolEnd {
        case running
        case exited(Int32)
        case signaled
    }

    /// The tool's own end, seen as soon as it comes. Once Foundation has collected it (`waitid`
    /// says ECHILD, or `isRunning` is false), Foundation's word is the one to take: the ID may by
    /// then be another program's.
    private static func end(of process: Process) -> ToolEnd {
        if !process.isRunning {
            return process.terminationReason == .uncaughtSignal ? .signaled : .exited(process.terminationStatus)
        }
        var info = siginfo_t()
        let result = waitid(P_PID, id_t(process.processIdentifier), &info, WEXITED | WNOWAIT | WNOHANG)
        guard result == 0, info._sifields._sigchld.si_pid != 0 else { return .running }
        return Int(info.si_code) == Int(CLD_EXITED) ? .exited(info._sifields._sigchld.si_status) : .signaled
    }
}

/// A PNG's facts, read from its own bytes: the shell keeps clipboard images as PNG (what `xclip`
/// serves for a screenshot), and the history's rows want the size the data itself states.
