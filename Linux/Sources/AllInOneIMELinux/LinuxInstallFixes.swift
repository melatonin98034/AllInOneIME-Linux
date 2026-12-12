import AllInOneIMECore
import Foundation

/// The engine-side answers to what a fresh install showed (the install-test
/// round): a shared/fresh config names things this platform hasn't got —
/// the hosted service (its sign-in is the Mac's), Apple's model, Apple
/// Notes — and several failures reached the user as silence because the
/// one line IBus gives this shell (the auxiliary text) never carried the
/// panel's status. The pieces here are the pure halves, so the bridge and
/// the config cache stay thin and the tests can drive them headless.

/// A config as Linux can act on it. The file itself is never rewritten:
/// a config shared with a Mac keeps naming what the Mac has, and this
/// mapping is applied where the engine reads it (`LinuxConfigCache`,
/// and through it the converter), the same policy the config tool's
/// dump already follows for hosted/apple.
public enum LinuxConfigAdapt {
    /// A new user's settings on Linux: the core's fresh config, with
    /// Chinese and English on and fields starting in Chinese. The core's
    /// fresh config is English-only (the Mac app is listed under English
    /// and its first run adds the languages), but here the engine is
    /// registered as a Chinese input source (`allinoneime.xml`), so a
    /// user who picked it and types `nihao` is asking for Chinese —
    /// English-only made that come out literal, with nothing anywhere
    /// saying Chinese first had to be switched on (round 18). English
    /// stays on beside it (Shift switches, as the settings say), and a
    /// saved config is never touched: unchecking Chinese in Settings →
    /// General, or setting Start input to English, stands.
    public static func freshConfig() -> Config {
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        // No supplied `@edit`: this config is what Settings dumps and
        // a first save writes whole, and the supplied command is the
        // engine's, never the user's — written down, it stood in
        // Settings as theirs, and deleting it only had the engine
        // supply it again.
        return adapt(config, configFileExists: true, supplyEdit: false)
    }

    /// The `@edit` the engine supplies (`adapt`), as one value: what
    /// a config written before `freshConfig` stopped carrying it may
    /// hold, told apart from a user's own `edit` by its exact words
    /// (the summary in either interface language — it was English
    /// only when it could be written down).
    static var suppliedEdit: CustomCommand {
        CustomCommand(
            name: "edit", type: .prompt,
            summary: tr("改写你输入的文字", "Rewrite the text you type"),
            prompt: "Rewrite the user's text, keeping its language, meaning and tone, "
                + "and fixing wording, grammar and clarity. "
                + "Answer with the rewritten text only, nothing else.")
    }

    static func isSuppliedEdit(_ command: CustomCommand) -> Bool {
        let supplied = suppliedEdit
        return command.name.lowercased() == supplied.name
            && command.type == supplied.type
            && command.prompt == supplied.prompt
            && (command.summary == supplied.summary
                || command.summary == "Rewrite the text you type"
                || command.summary == "改写你输入的文字")
    }

    /// `config` without the supplied `@edit` where a first save wrote
    /// it down (`freshConfig`): Settings neither lists it as the
    /// user's own nor writes it back, and the engine supplies it
    /// where it reads the config either way. A user's own `edit` —
    /// edited, or written themselves — stands.
    public static func withoutSuppliedEdit(_ config: Config) -> Config {
        var config = config
        config.customCommands.removeAll(where: isSuppliedEdit)
        return config
    }

    /// `config` with the providers this platform can't use mapped to one
    /// it can, and `@note`'s default destination made the local notes
    /// folder it already saved to. Hosted/apple become the Claude API:
    /// with no key saved the request then fails as "no API key … add one
    /// in the settings" — a reason the user can act on — instead of a
    /// sign-in this platform has no way to offer. Notes becomes the
    /// shell's own Markdown folder explicitly, so what the settings and
    /// the command list name is where the note actually goes.
    ///
    /// With no config file yet (`configFileExists` false; nil asks the
    /// file itself) the config in hand is a new user's, whatever reader
    /// made it, and it gets `freshConfig`'s languages: the engine types
    /// Chinese from the first field, before any settings window has
    /// been opened to save them. A file that exists is the user's word
    /// and is respected exactly, English-only included.
    /// `supplyEdit` is the engine's reading only: a config on its way
    /// to Settings or to the file (`freshConfig`) leaves the supplied
    /// `@edit` out, so it is never listed as the user's or written.
    public static func adapt(_ config: Config,
                             notesFolder: URL = LinuxPaths.notesDir,
                             configFileExists: Bool? = nil,
                             supplyEdit: Bool = true) -> Config {
        var config = config
        if config.provider == .hosted || config.provider == .apple {
            config.provider = .anthropic
        }
        if config.notes.destination == .notes {
            config.notes = NoteSettings(destination: .folder,
                                        folder: notesFolder.path)
        }
        let saved = configFileExists
            ?? FileManager.default.fileExists(atPath: Config.defaultURL.path)
        if !saved {
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
        }
        // `@edit` in the command list (round 18, item 11): the core's
        // `Command.edit` is never offered there — the composer starts it
        // itself on a selection — so typing `@edit` filtered the list to
        // unrelated rows (Open Mousepad, Translate, …) and the name a user
        // reasonably expects did nothing. The list is the core's catalog
        // of the config's custom commands, so Linux's equivalent is one
        // such command, supplied here where the engine reads the config
        // (the file is never rewritten, and Settings never lists it as
        // the user's own): a prompt command that rewrites the text typed
        // after it. A user's own `edit` command, defined in Settings,
        // is theirs and stands instead. With a selection the core's own
        // edit row still comes first as before; this only makes the
        // typed name find a command that does the same kind of work.
        if supplyEdit {
            // A supplied copy a first save wrote down is replaced by
            // this reading's own (its summary in the interface
            // language now), never left standing as the user's.
            config.customCommands.removeAll(where: isSuppliedEdit)
            if !config.customCommands.contains(where: { $0.name.lowercased() == "edit" }) {
                config.customCommands.append(suppliedEdit)
            }
        }
        return config
    }
}

/// What the Magic Key list offers on Linux, where the core's catalog
/// alone left two names unfindable (round 18, item 11): `@agent` hidden
/// while its agent CLI isn't installed, and `@edit` never in the list
/// (`LinuxConfigAdapt` supplies it). The pure half of the first: a
/// command whose program is named is offered whether the program is
/// installed or not — running it says so where it runs — except
/// `@imessage`'s Messages.app, which has no Linux sender behind it.
public enum LinuxCommandList {
    public static func programOffered(_ program: String) -> Bool {
        !program.isEmpty && program != "/System/Applications/Messages.app"
    }
}

/// The auxiliary line for a panel: the status first — an error, what is
/// loading, a hint — because that is the line that says why, and the key
/// hints after it where they are on. Before this the bridge showed only
/// the footer, so a failed AI request was the original text and
/// "Space retry" with no reason anywhere. The status shows whether or
/// not key hints are on: turning hints off must not silence failures.
public enum LinuxPanelLine {
    public static func compose(_ model: PanelModel, keyHints: Bool,
                               lockedProviders: Set<Provider>? = nil)
        -> String? {
        var parts: [String] = []
        if let status = statusText(model.status,
                                   lockedProviders: lockedProviders
                                       ?? SecretService.lockedProviders()) {
            parts.append(status)
        }
        if keyHints, !model.footer.isEmpty {
            let footer = linuxWording(model.footer)
            parts.append(model.detail.map { "\(footer) · \($0)" } ?? footer)
        } else if let detail = model.detail, model.status == .none {
            // The detail alone (a page count, a notice) where no footer
            // is shown: it was part of the hints line before, and losing
            // it with hints off would hide notices the panel carries.
            parts.append(detail)
        }
        let line = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    /// The status as words, an error marked as the Mac marks it.
    static func statusText(_ status: PanelModel.Status,
                           lockedProviders: Set<Provider> = []) -> String? {
        switch status {
        case .none: return nil
        case let .loading(text), let .hint(text): return text
        case let .list(text, items):
            return ([text] + items).filter { !$0.isEmpty }.joined(separator: " · ")
        case let .error(text):
            // A multi-line server message on one auxiliary line: its
            // lines joined, never dropped past the first.
            let joined = text.split(whereSeparator: \.isNewline)
                .joined(separator: " ")
            return "⚠︎ " + linuxWording(lockedKeyringWording(joined,
                                                             lockedProviders: lockedProviders))
        }
    }

    /// The core's missing-key error, said truthfully where the key is
    /// saved but the keyring is locked (`SecretService.lockedProviders`:
    /// the read behind the request found it there and couldn't read
    /// it). Only that provider's exact missing-key words, in either
    /// interface language, are rewritten; a genuinely missing key and
    /// every other error stand as they are.
    static func lockedKeyringWording(_ text: String,
                                     lockedProviders: Set<Provider>) -> String {
        for provider in lockedProviders {
            let englishName = provider == .hosted
                ? "AllInOneIME Cloud (sign in)" : provider.displayName
            if text == "No API key for the \(englishName): add one in the settings" {
                return "The keyring is locked, so the \(englishName) API key can't be read: "
                    + "unlock the keyring in Settings or your keyring app, then retry"
            }
            let chineseName = provider == .openai ? "兼容 OpenAI 的服务" : englishName
            if text == "\(chineseName) 还没有 API key：在设置里添上" {
                return "钥匙串被锁定，读不到\(chineseName) 的 API key："
                    + "请在设置或钥匙串应用里解锁后重试"
            }
        }
        return text
    }

    /// Core text that names the Mac, said for this platform instead. The
    /// clipboard history's first-showing line is the known one (it lives
    /// in the core's session, which this shell doesn't change): where
    /// the history is kept and where its switch is, in Linux's words —
    /// the switch is under Settings → General here.
    public static func linuxWording(_ text: String) -> String {
        text
            .replacingOccurrences(
                of: "Kept on this Mac only; turn it off in Settings → Common → Clipboard history",
                with: tr("只存在这台设备上；在设置 →「通用」→「剪贴板历史」里可以关掉",
                         "Kept on this device only; turn it off in Settings → General → Clipboard history"))
            .replacingOccurrences(
                of: "只存在这台 Mac 上；在设置 →「常用」→「剪贴板历史」里可以关掉",
                with: tr("只存在这台设备上；在设置 →「通用」→「剪贴板历史」里可以关掉",
                         "Kept on this device only; turn it off in Settings → General → Clipboard history"))
    }
}

/// Whether a scheme's data is in the package at all. Wubi 86 and Zhuyin
/// can be picked in the settings while their data isn't installed; the
/// session then types full pinyin (its select fails and is only logged),
/// which read as the setting being ignored. The bridge asks this and
/// says so where the user types.
public enum LinuxSchemeData {
    /// The schemes whose data the package may not carry, and the files
    /// each needs (`PinyinScheme.wubiData`/`zhuyinData`).
    public static func missingFiles(for scheme: PinyinScheme,
                                    sharedDir: URL = LinuxPaths.rimeSharedDir,
                                    userDir: URL = LinuxPaths.rimeUserDir) -> [String] {
        let needed: [String]
        switch scheme {
        case .wubi: needed = PinyinScheme.wubiData
        case .zhuyin: needed = PinyinScheme.zhuyinData
        default: return []
        }
        // The pack's data is linked into the user folder where librime
        // reads it (`LinuxPackRimeData`), and Quick's ships in the shared
        // folder: either place counts.
        return needed.filter { name in
            !FileManager.default.fileExists(
                atPath: sharedDir.appendingPathComponent(name).path)
                && !FileManager.default.fileExists(
                    atPath: userDir.appendingPathComponent(name).path)
        }
    }

    /// What the user is told where the picked scheme's data is missing:
    /// it isn't available, and full pinyin is what types meanwhile.
    public static func unavailableNotice(for scheme: PinyinScheme) -> String {
        let name = scheme.name(in: UIText.language)
        return tr("\(name)的数据没有安装，暂时用全拼（在设置里换一种输入方式）",
                  "\(name) data isn't installed, so full pinyin is used for now (pick another typing method in Settings)")
    }
}

/// The notices this shell owes the user where the core stays silent:
/// each names what is wrong and what to do, in the interface language.
public enum LinuxEngineNotices {
    /// Voice is on but the voice package (whisper.cpp and its model)
    /// isn't installed: the packaging README promises the voice key
    /// reports dictation unavailable, where before it did nothing at
    /// all (the session never arms the key without a recognizer).
    public static var dictationUnavailable: String {
        tr("语音输入不可用：没有安装语音包（allinoneime-voice）",
           "Dictation unavailable: the voice package (allinoneime-voice) isn't installed")
    }

    /// The dictionaries are still deploying and a pinyin letter was
    /// swallowed rather than put in as English (the core's own words).
    public static var loadingDictionaries: String {
        tr("词库准备中，稍候可用", "Loading the dictionaries, one moment")
    }

    /// Deployment stalled past the hold's timeout: the held letters
    /// went in as typed rather than being eaten, and later letters
    /// pass through until the dictionaries land.
    public static var dictionariesStillLoading: String {
        tr("词库还在准备中，刚才的字母已按原样输入；之后打的字母会直接进字段",
           "The dictionaries are still loading, so those letters were entered as typed; further letters go straight into the field")
    }

    /// The config file couldn't be read: where it is, so it can be
    /// fixed, and that the settings in use aren't the user's meanwhile.
    public static func configUnreadable(path: String) -> String {
        tr("配置文件读不了（\(path)），暂时用默认设置：修好或删掉它后恢复",
           "The config file couldn't be read (\(path)); default settings are in use until it's fixed or removed")
    }
}

/// Whether a candidate picked by Space inside a command's draft is a
/// word of a space-separated script, owed the separating space the
/// pick consumed (`SessionBridge.wordPickedBySpace`): letters —
/// accented ones too, as in café — digits, an apostrophe or hyphen
/// inside one (well-known). A Chinese or Japanese candidate takes
/// no separating space; plain ASCII letters alone left café and
/// well-known glued to the next word.
public enum LinuxDraftWord {
    public static func isSpaceSeparated(_ word: String) -> Bool {
        !word.isEmpty
            && word.allSatisfy { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" }
            && word.contains(where: \.isLetter)
            && !word.unicodeScalars.contains { scalar in
                (0x3400...0x4DBF).contains(scalar.value)
                    || (0x4E00...0x9FFF).contains(scalar.value)
                    || (0x3040...0x30FF).contains(scalar.value)
                    || (0x31F0...0x31FF).contains(scalar.value)
            }
    }
}

/// What of the settings the Rime data is made from, as one comparable
/// value: the bridge watches it across keys so a change made in the
/// settings (the characters, the scheme, fuzzy pinyin, shape codes)
/// reaches the field being typed in, not only the next field focused —
/// `LinuxRimeFollow` itself only runs at a focus.
public struct LinuxRimeSettingsKey: Equatable, Sendable {
    public var characters: ChineseCharacters
    public var scheme: PinyinScheme
    public var fuzzyPinyin: [String]
    public var shapeCode: ShapeCode?

    public init(_ config: Config) {
        characters = config.typedChinese
        scheme = config.typedPinyin
        fuzzyPinyin = config.fuzzyPinyin
        shapeCode = config.typedShapeCode
    }
}
