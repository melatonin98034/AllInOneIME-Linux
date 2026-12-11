import AllInOneIMECore
import Foundation
import Glibc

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
    /// The longest dictation recorded: ten minutes of 16 kHz mono (about 19 MB). The
    /// recorder is told the same limit (`arecord -d`), and a partial pass that finds the
    /// file past it stops the dictation into its final pass — a held key, a stuck
    /// recorder or a forgotten session must not fill the disk.
    static let maxRecordingSeconds = 600
    static let maxRecordingBytes = 16000 * 2 * maxRecordingSeconds
    /// The most recognizer output one pass gathers (see `transcribe`).
    static let maxTranscriptBytes = 1024 * 1024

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
    /// Set by `stop`, before anything is queued: a start still queued or still
    /// spawning its recorder stands down on seeing it, and the stop queued
    /// behind it delivers the end exactly once (batch 7 blocking: a quick tap
    /// used to leave the panel listening forever, and a stop landing mid-spawn
    /// left the recorder running to its 600 s cap with partials delivering).
    private var stopped = false
    /// Test seams: a recorder program standing in for arecord, and a hook run
    /// after the recorder is spawned but before it is registered — where a
    /// stop landing mid-spawn is reproduced deterministically.
    private let recorderPathOverride: String?
    private let spawnHook: (@Sendable () -> Void)?
    private var delivered = false
    /// `start` has run: a second one is a no-op, never a second recorder leaking the first.
    private var started = false
    /// The recording's size at the last partial pass, so an unchanged file (a paused or
    /// dead recorder) is not re-recognized whole every interval.
    private var lastPartialBytes = 0
    /// Every recognition runs here, one at a time: a partial never races the final pass.
    private let workQueue = DispatchQueue(label: "allinoneime.voice")

    public convenience init(id: Int, language: Language, deliver: @escaping @Sendable (VoiceUpdate) -> Void) {
        self.init(id: id, language: language, deliver: deliver,
                  recorderPathOverride: nil, spawnHook: nil)
    }

    init(id: Int, language: Language, deliver: @escaping @Sendable (VoiceUpdate) -> Void,
         recorderPathOverride: String?, spawnHook: (@Sendable () -> Void)?) {
        self.id = id
        self.language = language
        self.deliver = deliver
        self.recorderPathOverride = recorderPathOverride
        self.spawnHook = spawnHook
    }

    public func start() {
        let first: Bool = lock.withLock {
            defer { started = true }
            return !started && !cancelled && !delivered && !stopped
        }
        guard first else { return }
        // Spawning arecord and reading a file source are process/file work, and
        // `start` is called on the engine's thread: both run on the work queue.
        // A stop/cancel that lands meanwhile bumps the generation and sets its
        // flags, and the claimed start below stands down instead of recording
        // into a dictation already ended.
        let claimed = currentGeneration()
        workQueue.async { [weak self] in
            // Standing down here is safe only because a stop that caused it
            // has its own block queued behind this one on the same serial
            // queue, and that block delivers the end (`stop`).
            guard let self, currentGeneration() == claimed,
                  !lock.withLock({ cancelled || delivered || stopped }) else { return }
            startClaimed()
        }
    }

    private func startClaimed() {
        LinuxPrivateFiles.sweepStaleTempFiles(prefix: "aioime-voice", suffix: ".pcm",
                                              olderThan: 3600)
        LinuxPrivateFiles.sweepStaleTempFiles(prefix: "aioime-voice-pass", suffix: ".wav",
                                              olderThan: 3600)
        if let file = LinuxSpeechRecognizer.fileSource {
            // The test's file: its audio is played through the same passes a growing recording gets —
            // growing prefixes as partials, the whole of it at `stop` (the key let go says "deliver",
            // as the Mac's session finalizes what it heard when its key is released).
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber
            guard let size, size.int64Value <= 100 * 1024 * 1024,
                  let wav = try? Data(contentsOf: file), let parts = LinuxWAV.pcm(of: wav) else {
                finish(.failed(tr("语音测试文件读不了", "The voice test file could not be read")))
                return
            }
            let standDown: Bool = lock.withLock {
                if cancelled || delivered || stopped { return true }
                sourcePCM = parts.pcm
                sourceRate = parts.sampleRate
                return false
            }
            // Stood down: the stop queued behind this delivers the end.
            guard !standDown else { return }
            scheduleFilePartials(generation: currentGeneration())
            return
        }
        guard let arecord = recorderPathOverride ?? Self.arecordPath else {
            // No recorder on this machine: said now, as a failure the session shows — starting
            // silently and never answering would leave the panel listening forever.
            finish(.failed(tr("没有装录音工具（arecord）", "No microphone recorder (arecord) is installed")))
            return
        }
        // The recording is the user's voice: an exclusively created 0600 file under an
        // unpredictable name in the runtime directory, never a guessable /tmp path a symlink
        // could be planted on.
        let url: URL
        do {
            let made = try LinuxPrivateFiles.makePrivateTempFile(prefix: "aioime-voice", suffix: ".pcm")
            url = made.url
            try? made.handle.close()
        } catch {
            finish(.failed(tr("麦克风打不开：", "The microphone could not be opened: ") + error.localizedDescription))
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arecord)
        // 16 kHz mono raw PCM is what whisper.cpp reads best, and all a voice needs; raw, so the
        // file can be read while it grows (a WAV's header would only be finished at the end).
        process.arguments = ["-q", "-f", "S16_LE", "-r", "16000", "-c", "1", "-t", "raw",
                             "-d", String(Self.maxRecordingSeconds), url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try Self.runUnblocked(process)
            spawnHook?()
            let standDown: Bool = lock.withLock {
                if cancelled || delivered || stopped { return true }
                recorder = process
                recordingURL = url
                return false
            }
            if standDown {
                process.terminate()
                Self.wait(process, timeout: 2)
                try? FileManager.default.removeItem(at: url)
                return
            }
            scheduleMicrophonePartials(generation: currentGeneration())
        } catch {
            try? FileManager.default.removeItem(at: url)
            finish(.failed(tr("麦克风打不开：", "The microphone could not be opened: ") + error.localizedDescription))
        }
    }

    /// Ends the dictation. Called on the engine's thread, so nothing here waits: the recorder is
    /// interrupted at once (below), then waited out with a timeout, killed if it hangs, and the
    /// final pass run — that on the work queue, behind any partial pass still finishing.
    public func stop() {
        // `stopped` first, under the lock, before anything is queued: a start
        // block still queued or a recorder still spawning sees it and stands
        // down. What is stopped is taken where this block runs, not where
        // `stop` was called — capturing the recorder at call time is what
        // missed a recorder registered a moment later (mid-spawn), leaving it
        // recording and this block with nothing to end. On the serial work
        // queue the start block has either registered its recorder/source
        // (taken here), stood down on `stopped` (nothing to take), or already
        // delivered its failure; the last two end in the fallback `finish`,
        // so a stopped dictation delivers finished/failed exactly once
        // (`finish` itself is once-only, and a cancel suppresses it).
        // The recorder is interrupted now, on the caller's thread, not in the block queued below:
        // a partial whisper pass may hold the serial work queue for tens of seconds, and the key
        // being let go must stop the recording when it is let go — speech after it is not the
        // dictation's. A partial recognizer running meanwhile is ended too: its answer would be
        // dropped as stopped, and the final pass queues behind it. Only the first stop does this
        // (a second finds no recorder of its own to end — the queued block has taken it, or a
        // final pass is the recognizer then). A recorder still spawning is not registered yet:
        // `stopped` stands it down where it registers, as before.
        let ending: (Process?, Process?) = lock.withLock {
            let first = !stopped && !cancelled && !delivered
            stopped = true
            return first ? (recorder, recognizer) : (nil, nil)
        }
        if let recorder = ending.0, recorder.isRunning { recorder.interrupt() }
        if let recognizer = ending.1, recognizer.isRunning { recognizer.terminate() }
        _ = bumpGeneration()
        workQueue.async { [weak self] in
            guard let self, !lock.withLock({ cancelled }) else { return }
            let taken = lock.withLock { () -> (Process?, URL?, Data?, Int) in
                defer {
                    recorder = nil
                    recordingURL = nil
                    sourcePCM = nil
                }
                return (recorder, recordingURL, sourcePCM, sourceRate)
            }
            let (recorder, url, source, rate) = taken
            if let recorder {
                // SIGINT is arecord's clean stop; the raw file holds everything up to it. Sent
                // already where `stop` could (above); sent here for one registered since, and
                // waited out either way so it is reaped before its file is read.
                if recorder.isRunning { recorder.interrupt() }
                Self.wait(recorder, timeout: 2)
            }
            if let source {
                runPass(source, rate: rate, final: true)
                return
            }
            if let url {
                let pcm = LinuxPrivateFiles.readBounded(url, limit: Self.maxRecordingBytes) ?? Data()
                try? FileManager.default.removeItem(at: url)
                // A recording with nothing in it is a microphone that never opened — a machine with no
                // sound device, as this VM is: said as such.
                guard pcm.count >= 2 else {
                    finish(.failed(tr("麦克风打不开", "The microphone could not be opened")))
                    return
                }
                runPass(pcm, rate: 16000, final: true)
                return
            }
            // Nothing was ever registered: the start stood down on this stop
            // (a quick tap, a stop mid-spawn), or its failure was already
            // delivered. Either way the end is delivered here, once.
            finish(.failed(tr("麦克风打不开", "The microphone could not be opened")))
        }
    }

    public func cancel() {
        _ = bumpGeneration()
        let (recorder, recognizer, url) = lock.withLock { () -> (Process?, Process?, URL?) in
            cancelled = true
            defer {
                self.recorder = nil
                self.recognizer = nil
                self.recordingURL = nil
            }
            return (recorder, recognizer, recordingURL)
        }
        // Ending the processes waits, so it happens off the caller's thread too; the cancelled
        // flag above is what stops any delivery in the meantime.
        DispatchQueue.global(qos: .utility).async {
            if let recognizer, recognizer.isRunning {
                recognizer.terminate()
                Self.wait(recognizer, timeout: 2)
            }
            if let recorder, recorder.isRunning {
                recorder.terminate()
                Self.wait(recorder, timeout: 2)
            }
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// A process started with no signal blocked on this thread, its mask as it was after — the
    /// core launcher's own guard (`FoundationProcessLauncher.unblocked`), for the processes this
    /// shell starts itself. A child inherits the starting thread's mask, and libdispatch's threads
    /// block SIGINT/SIGTERM among nearly every signal: started from the work queue as they were,
    /// `arecord` could not be interrupted (every dictation waited out the 2 s and was SIGKILLed,
    /// recording meanwhile) and a recognizer could not be terminated. Only while it starts,
    /// never across a wait.
    private static func runUnblocked(_ process: Process) throws {
        var none = sigset_t(), mask = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &mask)
        defer { pthread_sigmask(SIG_SETMASK, &mask, nil) }
        try process.run()
    }

    /// Waits for a process, killing it at the timeout: a hung recorder or recognizer must not
    /// hold the work queue (or the dictation) forever. Never called on the engine's thread.
    private static func wait(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }

    // MARK: Partials

    private func currentGeneration() -> Int { lock.withLock { generation } }

    private func bumpGeneration() -> Int { lock.withLock { generation += 1; return generation } }

    private func scheduleMicrophonePartials(generation: Int) {
        // Re-recognizing the whole recording each pass costs O(n²) over a dictation, so
        // the interval grows with the recording (a quarter of its length, at most 15 s):
        // partials stay live early, when they change most, and cheap later. The final
        // pass always hears everything.
        let recordedSeconds = Double(lock.withLock { lastPartialBytes }) / 32_000
        let interval = min(max(Self.partialInterval, recordedSeconds / 4), 15)
        workQueue.asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self, currentGeneration() == generation,
                  !lock.withLock({ stopped || cancelled || delivered }) else { return }
            partialPass()
            if currentGeneration() == generation, !lock.withLock({ stopped }) {
                scheduleMicrophonePartials(generation: generation)
            }
        }
    }

    /// The file source's passes: two growing prefixes, spaced so the panel shows the words arriving.
    private func scheduleFilePartials(generation: Int) {
        for (delay, fraction) in [(0.5, 0.4), (1.2, 0.7)] {
            workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, currentGeneration() == generation,
                      !lock.withLock({ stopped }),
                      let pcm = lock.withLock({ sourcePCM }) else { return }
                runPass(LinuxWAV.prefix(of: pcm, fraction: fraction), rate: sourceRate, final: false)
            }
        }
    }

    /// One partial pass over the recording so far (the microphone's file, read while it grows).
    private func partialPass() {
        guard !lock.withLock({ stopped || cancelled || delivered }) else { return }
        let alreadyRunning: Bool = lock.withLock {
            defer { if !passInFlight { passInFlight = true } }
            return passInFlight
        }
        guard !alreadyRunning, let url = lock.withLock({ recordingURL }) else {
            if !alreadyRunning { lock.withLock { passInFlight = false } }
            return
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?
            .intValue ?? 0
        if size >= Self.maxRecordingBytes {
            lock.withLock { passInFlight = false }
            stop()  // the cap: into the final pass with what was heard
            return
        }
        guard size >= Self.minimumPartialBytes,
              size != lock.withLock({ lastPartialBytes }),
              let pcm = LinuxPrivateFiles.readBounded(url, limit: Self.maxRecordingBytes),
              pcm.count >= Self.minimumPartialBytes else {
            lock.withLock { passInFlight = false }
            return
        }
        lock.withLock { lastPartialBytes = pcm.count }
        runPass(pcm, rate: 16000, final: false)
        lock.withLock { passInFlight = false }
    }

    // MARK: Recognition

    private static var arecordPath: String? {
        [LinuxOpen.toolPath("arecord"), "/bin/arecord"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// One recognition (on the work queue): wraps the PCM, runs whisper.cpp over it, and delivers —
    /// a volatile `.text` for a partial pass (only when the words changed), the end for the final.
    private func runPass(_ pcm: Data, rate: Int, final: Bool) {
        guard !lock.withLock({ cancelled || delivered }) else { return }
        // A fresh exclusively created 0600 file per pass, and a write that fails is the pass's
        // failure — never a transcription of whatever an earlier pass left at a reused path.
        let url: URL
        do {
            url = try LinuxPrivateFiles.writePrivateTempFile(
                LinuxWAV.wrap(pcm: pcm, sampleRate: rate), prefix: "aioime-voice-pass", suffix: ".wav")
        } catch {
            if final { finish(.failed(tr("录音写不下来：", "The recording could not be written: ") + error.localizedDescription)) }
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        switch transcribe(url, audioSeconds: Double(pcm.count) / Double(max(rate, 1) * 2)) {
        case let .heard(text):
            if final {
                finish(.heard(text))
            } else if !text.isEmpty {
                let changed: Bool = lock.withLock {
                    defer { lastPartial = text }
                    return text != lastPartial
                }
                if changed, !lock.withLock({ cancelled || delivered || stopped }) {
                    deliver(.text(text, id: id))
                }
            }
        case let .failed(message):
            if final { finish(.failed(message)) }  // a failed partial is silent; the final pass says it
        }
    }

    /// whisper.cpp over one WAV, waited out with a timeout scaled to the audio (a
    /// recognizer that hangs must not hold the dictation — or the work queue — forever):
    /// its transcript, or why it could not be heard. A cancel that lands while it runs
    /// ends it (`cancel` terminates the process this registers, and the registration
    /// itself checks the flag, so the race has no window).
    private func transcribe(_ url: URL, audioSeconds: Double) -> Outcome {
        guard let binary = LinuxSpeechRecognizer.binaryPath, let model = LinuxSpeechRecognizer.modelPath else {
            return .failed(tr("语音识别还没装", "The speech recognizer is not installed"))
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
            let characters = LinuxConfigCache.shared.load().typedChinese
            arguments += ["--prompt", characters == .simplified ? "简体中文" : "繁體中文"]
        }
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try Self.runUnblocked(process)
        } catch {
            return .failed(tr("语音识别启动不了：", "The speech recognizer could not start: ")
                           + error.localizedDescription)
        }
        let cancelledAlready: Bool = lock.withLock {
            recognizer = process
            return cancelled
        }
        if cancelledAlready {
            process.terminate()
            Self.wait(process, timeout: 2)
            lock.withLock { if recognizer === process { recognizer = nil } }
            return .failed(tr("已取消", "Cancelled"))
        }
        // The output is gathered beside the wait: reading it to the end on this thread
        // would block past any timeout if the recognizer hung with the pipe open.
        // Bounded gathering: a transcript is at most a few hundred kilobytes;
        // past the cap the output is drained and discarded (the pipe must not
        // block the recognizer) and the pass fails, rather than a runaway
        // recognizer filling memory with its stdout.
        let gathered = LockedBox(Data())
        let overflowed = LockedBox(false)
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            let handle = pipe.fileHandleForReading
            while true {
                let chunk = handle.readData(ofLength: 64 * 1024)
                if chunk.isEmpty { break }
                gathered.withLock { data in
                    if data.count + chunk.count <= Self.maxTranscriptBytes {
                        data.append(chunk)
                    } else {
                        overflowed.withLock { $0 = true }
                    }
                }
            }
            reader.leave()
        }
        let timeout = min(max(30, audioSeconds * 2 + 30), 900)
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            Self.wait(process, timeout: 2)
            _ = reader.wait(timeout: .now() + 2)
            lock.withLock { if recognizer === process { recognizer = nil } }
            return .failed(tr("语音识别超时了", "Speech recognition timed out"))
        }
        process.waitUntilExit()
        _ = reader.wait(timeout: .now() + 5)
        lock.withLock { if recognizer === process { recognizer = nil } }
        guard process.terminationStatus == 0, !overflowed.withLock({ $0 }) else {
            return .failed(tr("语音识别失败了", "Speech recognition failed"))
        }
        let raw = String(data: gathered.withLock { $0 }, encoding: .utf8) ?? ""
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
