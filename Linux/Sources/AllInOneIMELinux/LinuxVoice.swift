import AllInOneIMECore
import Foundation

/// Voice input on Linux (gap 5): the counterpart of the Mac's `VoiceInput`/`DictationSession`, behind the
/// same seams — the session asks `SessionServices.voiceSupported` and `isVoiceKeyHeld`, starts and stops a
/// dictation through `PlatformAction.startVoice`/`stopVoice`/`cancelVoice`, and hears it back as
/// `SessionEvent.voice` updates.
///
/// The recognizer is whisper.cpp (`whisper-cli`) with its `small` model: local and offline, like the Mac's
/// on-device SpeechAnalyzer — audio is recorded to a private temp file, recognized on this machine, and the
/// file deleted; nothing is uploaded anywhere. (`small`, not `base`: on the acceptance's spoken sentence
/// `base` returned broken Chinese where `small` returned the sentence — the model choice is recorded in
/// the acceptance.) Live partials, in the shape the tool allows: whisper.cpp recognizes a finished file,
/// not a stream, so while listening the recording so far is re-recognized every few seconds and shown as
/// the volatile text (`VoiceUpdate.text`) — the words can shift as more audio lands, exactly what a
/// volatile partial means — and `stop` runs the final pass over the whole recording. One honest
/// difference from the Mac remains: the terms here have no hands-free pair (the right Ctrl is held, as on
/// Windows — `ModifierRoles.windows`), so dictation is hold-to-talk only.
///
/// Where the pieces live: the environment (`AIOIME_WHISPER_BIN` / `AIOIME_WHISPER_MODEL`) first — the
/// acceptance points them at the workspace build — then the install the IBus Makefile makes
/// (`/usr/local/share/allinoneime/voice/`: `whisper-cli` and `ggml-small.bin`), then the voice package's
/// (`/usr/share/allinoneime/voice/`, the `allinoneime-voice` .deb), then a `voice` folder in the data
/// directory, where a user can put their own build and model. `voiceSupported` is exactly "both
/// found": with neither, the session never arms the voice key, as on a Mac without the speech model.

/// Whether the voice key (the right Ctrl, the terms' voice key here) is down, as the bridge last saw it:
/// the session asks when the hold timer fires (`SessionServices.isVoiceKeyHeld`). One for the process —
/// the key is a physical fact, and every field's services read the same one, as the Mac reads the system.
public final class LinuxVoiceKeyState: @unchecked Sendable {
    public static let shared = LinuxVoiceKeyState()

    private let box = LockedBox(false)

    public init() {}

    public var isHeld: Bool { box.withLock { $0 } }

    public func setHeld(_ held: Bool) { box.withLock { $0 = held } }
}

/// Finding whisper.cpp and its model, and the language code each is asked for.
public enum LinuxSpeechRecognizer {
    /// The recognizer's program: the first executable found, in the order the header comment gives.
    public static var binaryPath: String? { firstExecutable(candidates(for: "AIOIME_WHISPER_BIN", name: "whisper-cli")) }

    /// Its model: the first file found, the same order (`AIOIME_WHISPER_MODEL`, then `ggml-small.bin`).
    public static var modelPath: String? { firstFile(candidates(for: "AIOIME_WHISPER_MODEL", name: "ggml-small.bin")) }

    /// Both halves found: voice input can work here.
    public static var isAvailable: Bool { binaryPath != nil && modelPath != nil }

    private static func candidates(for environmentKey: String, name: String) -> [String] {
        var paths: [String] = []
        if let override = ProcessInfo.processInfo.environment[environmentKey], !override.isEmpty {
            paths.append(override)
        }
        paths.append("/usr/local/share/allinoneime/voice/\(name)")
        paths.append("/usr/share/allinoneime/voice/\(name)")
        paths.append(CorePaths.dataDir.appendingPathComponent("voice/\(name)").path)
        return paths
    }

    private static func firstExecutable(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func firstFile(_ paths: [String]) -> String? {
        paths.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Whisper's code for the session's language (its Chinese is Mandarin, as the Mac's zh_CN is).
    public static func languageCode(for language: Language) -> String {
        switch language {
        case .chinese: return "zh"
        case .english: return "en"
        case .french: return "fr"
        case .korean: return "ko"
        case .hindi: return "hi"
        }
    }

    /// The recording a file source reads instead of the microphone, when the shell is being tested
    /// (`AIOIME_VOICE_FILE`): the counterpart of the Mac `DictationSession`'s file source, which its
    /// self-test plays into the recognizer. Never set outside a test.
    public static var fileSource: URL? {
        guard let path = ProcessInfo.processInfo.environment["AIOIME_VOICE_FILE"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// One dictation, as the bridge drives it: `start` begins the hearing, `stop` ends it and the final
/// transcript follows through the delivery, `cancel` drops it (nothing is delivered). A protocol so the
/// bridge's tests can hand a fake (`SessionBridge.dictationFactory`).
public protocol LinuxDictation: AnyObject {
    func start()
    func stop()
    func cancel()
}

/// The real one: records with `arecord` (ALSA's tool — a desktop with a microphone has it; this VM has
/// no sound device at all, where the honest answer at `stop` is that no microphone could be read), or
/// reads the file source, and recognizes with whisper.cpp on its own serial queue — never on the
/// engine's thread (the repo's rule 6: no process wait where keys are answered). The recording is raw
/// PCM, so what has been heard so far can be wrapped and re-recognized while it still grows: those
/// passes are the live partials.
public final class LinuxDictationSession: LinuxDictation, @unchecked Sendable {
    public let id: Int
    public let language: Language
    private let deliver: @Sendable (VoiceUpdate) -> Void

    /// How often a partial pass runs while listening, and how much audio one needs before the first.
    static let partialInterval: TimeInterval = 2.5
    static let minimumPartialBytes = 16000  // half a second of 16 kHz mono samples

    private let lock = NSLock()
    private var recorder: Process?
    private var recognizer: Process?
    private var recordingURL: URL?
    /// The file source's audio, taken apart at `start`: its PCM and its rate.
    private var sourcePCM: Data?
    private var sourceRate = 16000
    /// Bumped when the passes should stop (stop/cancel): a scheduled pass with an older number is dead.
    private var generation = 0
    private var passInFlight = false
    private var lastPartial = ""
    /// Set by `cancel`: nothing is delivered, and a running recognizer is ended.
    private var cancelled = false
    private var delivered = false
    /// Every recognition runs here, one at a time: a partial never races the final pass.
    private let workQueue = DispatchQueue(label: "allinoneime.voice")

    public init(id: Int, language: Language, deliver: @escaping @Sendable (VoiceUpdate) -> Void) {
        self.id = id
        self.language = language
        self.deliver = deliver
    }

    public func start() {
        if let file = LinuxSpeechRecognizer.fileSource {
            // The test's file: its audio is played through the same passes a growing recording gets —
            // growing prefixes as partials, the whole of it at `stop` (the key let go says "deliver",
            // as the Mac's session finalizes what it heard when its key is released).
            guard let wav = try? Data(contentsOf: file), let parts = LinuxWAV.pcm(of: wav) else {
                finish(.failed("The voice test file could not be read"))
                return
            }
            lock.withLock {
                sourcePCM = parts.pcm
                sourceRate = parts.sampleRate
            }
            scheduleFilePartials(generation: currentGeneration())
            return
        }
        guard let arecord = Self.arecordPath else {
            // No recorder on this machine: said now, as a failure the session shows — starting
            // silently and never answering would leave the panel listening forever.
            finish(.failed("No microphone recorder (arecord) is installed"))
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-voice-\(id)-\(ProcessInfo.processInfo.processIdentifier).pcm")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arecord)
        // 16 kHz mono raw PCM is what whisper.cpp reads best, and all a voice needs; raw, so the
        // file can be read while it grows (a WAV's header would only be finished at the end).
        process.arguments = ["-q", "-f", "S16_LE", "-r", "16000", "-c", "1", "-t", "raw", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            lock.withLock {
                recorder = process
                recordingURL = url
            }
            scheduleMicrophonePartials(generation: currentGeneration())
        } catch {
            finish(.failed("The microphone could not be opened: \(error.localizedDescription)"))
        }
    }

    public func stop() {
        _ = bumpGeneration()
        let (recorder, url) = lock.withLock { () -> (Process?, URL?) in
            defer { self.recorder = nil }
            return (recorder, recordingURL)
        }
        if let recorder, recorder.isRunning {
            // SIGINT is arecord's clean stop; the raw file holds everything up to it.
            recorder.interrupt()
            recorder.waitUntilExit()
        }
        if let pcm = lock.withLock({ sourcePCM }) {
            finishFromPCM(pcm, rate: sourceRate)
            return
        }
        if let url {
            let pcm = (try? Data(contentsOf: url)) ?? Data()
            try? FileManager.default.removeItem(at: url)
            // A recording with nothing in it is a microphone that never opened — a machine with no
            // sound device, as this VM is: said as such.
            guard pcm.count >= 2 else {
                finish(.failed("The microphone could not be opened"))
                return
            }
            finishFromPCM(pcm, rate: 16000)
        }
        // No recorder, no file, no source: the no-arecord failure, already delivered in `start`.
    }

    public func cancel() {
        _ = bumpGeneration()
        let (recorder, recognizer, url) = lock.withLock { () -> (Process?, Process?, URL?) in
            cancelled = true
            defer {
                self.recorder = nil
                self.recognizer = nil
            }
            return (recorder, recognizer, recordingURL)
        }
        if let recognizer, recognizer.isRunning { recognizer.terminate() }
        if let recorder, recorder.isRunning { recorder.terminate() }
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Partials

    private func currentGeneration() -> Int { lock.withLock { generation } }

    private func bumpGeneration() -> Int { lock.withLock { generation += 1; return generation } }

    private func scheduleMicrophonePartials(generation: Int) {
        workQueue.asyncAfter(deadline: .now() + Self.partialInterval) { [weak self] in
            guard let self, currentGeneration() == generation else { return }
            partialPass()
            scheduleMicrophonePartials(generation: generation)
        }
    }

    /// The file source's passes: two growing prefixes, spaced so the panel shows the words arriving.
    private func scheduleFilePartials(generation: Int) {
        for (delay, fraction) in [(0.5, 0.4), (1.2, 0.7)] {
            workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, currentGeneration() == generation,
                      let pcm = lock.withLock({ sourcePCM }) else { return }
                runPass(LinuxWAV.prefix(of: pcm, fraction: fraction), rate: sourceRate, final: false)
            }
        }
    }

    /// One partial pass over the recording so far (the microphone's file, read while it grows).
    private func partialPass() {
        let alreadyRunning: Bool = lock.withLock {
            defer { if !passInFlight { passInFlight = true } }
            return passInFlight
        }
        guard !alreadyRunning, let url = lock.withLock({ recordingURL }),
              let pcm = try? Data(contentsOf: url), pcm.count >= Self.minimumPartialBytes else {
            if !alreadyRunning { lock.withLock { passInFlight = false } }
            return
        }
        runPass(pcm, rate: 16000, final: false)
        lock.withLock { passInFlight = false }
    }

    // MARK: Recognition

    private static var arecordPath: String? {
        ["/usr/bin/arecord", "/bin/arecord"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func finishFromPCM(_ pcm: Data, rate: Int) {
        workQueue.async { [weak self] in
            self?.runPass(pcm, rate: rate, final: true)
        }
    }

    /// One recognition (on the work queue): wraps the PCM, runs whisper.cpp over it, and delivers —
    /// a volatile `.text` for a partial pass (only when the words changed), the end for the final.
    private func runPass(_ pcm: Data, rate: Int, final: Bool) {
        guard !lock.withLock({ cancelled || delivered }) else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-voice-pass-\(id)-\(ProcessInfo.processInfo.processIdentifier).wav")
        try? LinuxWAV.wrap(pcm: pcm, sampleRate: rate).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        switch transcribe(url) {
        case let .heard(text):
            if final {
                finish(.heard(text))
            } else if !text.isEmpty {
                let changed: Bool = lock.withLock {
                    defer { lastPartial = text }
                    return text != lastPartial
                }
                if changed, !lock.withLock({ cancelled || delivered }) { deliver(.text(text, id: id)) }
            }
        case let .failed(message):
            if final { finish(.failed(message)) }  // a failed partial is silent; the final pass says it
        }
    }

    /// whisper.cpp over one WAV, waited out: its transcript, or why it could not be heard.
    private func transcribe(_ url: URL) -> Outcome {
        guard let binary = LinuxSpeechRecognizer.binaryPath, let model = LinuxSpeechRecognizer.modelPath else {
            return .failed("The speech recognizer is not installed")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        // -nt: no timestamps in the output; -np: none of the program's own printing; the transcript
        // is the standard output, one line a segment. For Chinese, a prompt in the characters the
        // user types (`Config.typedChinese`, as the Mac picks its zh_CN/zh_TW locale by the same
        // setting): whisper follows it, Simplified out for Simplified in.
        var arguments = ["-m", model, "-f", url.path, "-l", LinuxSpeechRecognizer.languageCode(for: language),
                         "-nt", "-np"]
        if language == .chinese {
            let characters = (try? Config.load())?.typedChinese ?? .simplified
            arguments += ["--prompt", characters == .simplified ? "简体中文" : "繁體中文"]
        }
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failed("The speech recognizer could not start: \(error.localizedDescription)")
        }
        lock.withLock { recognizer = process }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return .failed("Speech recognition failed") }
        let raw = String(data: data, encoding: .utf8) ?? ""
        let segments = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let text = segments.filter { !$0.isEmpty }
            .joined(separator: language == .chinese ? "" : " ")
            .trimmingCharacters(in: .whitespaces)
        return .heard(text)
    }

    /// How a dictation ends: its transcript, or why it could not be heard.
    private enum Outcome {
        case heard(String)
        case failed(String)
    }

    /// Delivers a finished/failed update at once (the paths that never reach the recognizer), once only.
    private func finish(_ outcome: Outcome) {
        let deliverNow: Bool = lock.withLock {
            defer { delivered = true }
            return !delivered && !cancelled
        }
        guard deliverNow else { return }
        switch outcome {
        case let .heard(text): deliver(.finished(text, id: id))
        case let .failed(message): deliver(.failed(message, id: id))
        }
    }
}
