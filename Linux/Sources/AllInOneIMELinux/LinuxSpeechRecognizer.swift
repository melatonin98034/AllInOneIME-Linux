import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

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
        // The override is kept in the shipped shell, deliberately: it is the engine
        // process's own environment — the user's session, the same trust as $PATH and
        // $SHELL — and it is how a user points at their own whisper build. What it may
        // not be is relative: a relative path would resolve against whatever folder the
        // engine stands in, so only an absolute override is honored.
        if let override = ProcessInfo.processInfo.environment[environmentKey],
           override.hasPrefix("/") {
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
        // The same trust note as the whisper override above: the engine's own
        // environment, and only an absolute path is honored.
        guard let path = ProcessInfo.processInfo.environment["AIOIME_VOICE_FILE"],
              path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }
}
