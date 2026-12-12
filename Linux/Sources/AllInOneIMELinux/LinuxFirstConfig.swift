import AllInOneIMECore
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The first config a Linux install writes: Chinese and English, starting in Chinese (Shift switches).
///
/// The core's fresh config offers English alone (a new Mac user adds Chinese in its onboarding). On Linux
/// someone adds AllInOneIME under "Chinese" in their input sources, and the welcome window's last step is
/// "type nihao — the candidates appear"; with English alone every key went through as a letter until Chinese
/// was added in Settings. So when there is no config file yet, this one is written: only then, so a choice
/// the user made (English alone included) is never changed.
public enum LinuxFirstConfig {
    public static let inputLanguages: [Language] = [.chinese, .english]
    public static let defaultInput: Language = .chinese

    /// Writes the first config at `url` when nothing is there yet (not even a dangling link). True when it wrote.
    @discardableResult
    public static func ensure(at url: URL = Config.defaultURL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) != 0, errno == ENOENT else { return false }
        do {
            _ = try Config.change(at: url) { config in
                config.inputLanguages = inputLanguages
                config.defaultInput = defaultInput
            }
            return true
        } catch {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: the first config couldn't be written (\(error.localizedDescription)); English only until Chinese is added in Settings\n".utf8))
            return false
        }
    }

    /// `ensure` once per process, for the engine (its first engine) and the settings' tool.
    public static func ensureOnce() { _ = once }
    private static let once: Bool = ensure()
}
