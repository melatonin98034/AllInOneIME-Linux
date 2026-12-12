import AllInOneIMECore
import Foundation

/// The input fields the settings window was missing — how Chinese is typed, the output
/// languages, the candidate lists, the AWS profile, the candidate layout, the action key —
/// as logic the config tool and its tests share (`SettingsSupport`'s other half): the dump's
/// section for them, and each CLI command's parse-and-apply on a `Config` in hand. Every
/// choice list is the core's own (`PinyinScheme.allCases`, `FuzzyPinyin.pairs`,
/// `OutputLanguage.catalog`, …), never a copy typed here, and every apply is the same write
/// the Mac's Settings makes (`SettingsStore.setPinyinScheme`'s characters side effect,
/// `EnglishWords.add`, `RemovedCandidates.restoring`, `Config.setOrder`).
extension SettingsSupport {
    // MARK: The dump's section

    /// These fields as the settings window reads them (`dump`): the value set, and the
    /// choices on offer with their names in Chinese and English (the window picks by its
    /// interface language). `awsProfileNames` is `AIConfig.awsProfiles()`'s names only —
    /// a profile's region and whatever else its file holds never reach the dump — and
    /// `rimeFolder` is `LinuxPaths.rimeUserDir`, shown and opened, never written.
    public static func inputFieldsDump(
        _ config: Config, awsProfileNames: [String], rimeFolder: String,
        schemeAvailable: (PinyinScheme) -> Bool = {
            LinuxSchemeData.missingFiles(for: $0).isEmpty
        }
    ) -> [String: Any] {
        [
            "pinyinScheme": config.typedPinyin.rawValue,
            // `available` is the engine's own answer (`LinuxSchemeData`:
            // the scheme's data files in the shared or user folder), so
            // the window blocks exactly what the engine can't type and
            // stops blocking Wubi/Zhuyin the moment their data arrives.
            "pinyinSchemes": PinyinScheme.allCases.map {
                ["id": $0.rawValue, "nameZh": $0.name(in: "zh"),
                 "nameEn": $0.name(in: "en"), "available": schemeAvailable($0)]
                    as [String: Any]
            },
            // "system" where none is picked (`Config.chineseCharacters` nil: the system's
            // languages say, `typedChinese` the ones in force now), so the window can offer
            // following the system again, which the Mac's picker can't go back to.
            "chineseCharacters": config.chineseCharacters?.rawValue ?? "system",
            "chineseCharactersEffective": config.typedChinese.rawValue,
            "chineseCharactersChoices": [["id": "system", "nameZh": "跟随系统", "nameEn": "Follow the system"]]
                + ChineseCharacters.allCases.map {
                    ["id": $0.rawValue, "nameZh": $0.name(in: "zh-Hans"), "nameEn": $0.name(in: "en")]
                },
            "fuzzyPinyin": [
                "enabled": config.fuzzyPinyin,
                "pairs": FuzzyPinyin.pairs.map { ["id": $0.id, "label": $0.label] },
            ],
            "outputLanguages": [
                "enabled": config.outputLanguages.map(\.code),
                // The catalog, and after it any language the file names that the catalog
                // doesn't (added by hand or synced): kept and shown under its own name, as
                // the Mac's list keeps it, never dropped by a save that didn't touch it.
                "catalog": (OutputLanguage.catalog
                    + config.outputLanguages.filter { language in
                        !OutputLanguage.catalog.contains { $0.code == language.code }
                    }).map {
                        ["code": $0.code, "nameZh": $0.name(chinese: true),
                         "nameEn": $0.name(chinese: false)]
                    },
            ],
            "removedCandidates": config.removedCandidates,
            "englishWords": config.englishWords,
            "addedEnglishWords": config.addedEnglishWords,
            "awsProfile": config.awsProfile,
            "awsProfiles": awsProfileNames,
            "rimeFolder": rimeFolder,
            "candidateLayout": config.candidateLayout.rawValue,
            "candidateLayouts": CandidateArrangement.allCases.map {
                ["id": $0.rawValue,
                 "nameZh": $0 == .horizontal ? "横排" : "竖排",
                 "nameEn": $0 == .horizontal ? "Horizontal" : "Vertical"]
            },
            "useSelection": config.useSelection,
            "actionKey": actionKeyName(config.actionKey),
            "actionKeyLabel": config.actionKey.displayName,
            "actionKeys": ActionKey.allCases.map {
                ["id": actionKeyName($0), "nameZh": actionKeyLabel($0, chinese: true),
                 "nameEn": actionKeyLabel($0, chinese: false)]
            },
        ]
    }

    /// An action key as the config and the CLI name it: a preset's name, or "shortcut" for
    /// a recorded one (the Mac's recorder is its own; here it is shown and kept, and only a
    /// preset can be picked over it).
    public static func actionKeyName(_ key: ActionKey) -> String {
        switch key {
        case .enter: return "enter"
        case .optionTap: return "optionTap"
        case .optionSpace: return "optionSpace"
        case .space: return "space"
        case .shortcut: return "shortcut"
        }
    }

    /// The preset a name picks (`actionKeyName`'s other way); nil for "shortcut" and
    /// anything else — a recorded key is never made from a name.
    public static func actionKey(named name: String) -> ActionKey? {
        ActionKey.allCases.first { actionKeyName($0) == name }
    }

    private static func actionKeyLabel(_ key: ActionKey, chinese: Bool) -> String {
        switch key {
        case .enter: return chinese ? "⏎ 回车" : "⏎ Return"
        case .optionTap: return chinese ? "单按 ⌥" : "Tap ⌥ (Option)"
        case .optionSpace: return chinese ? "⌥空格" : "⌥Space"
        case .space: return chinese ? "空格" : "Space"
        case .shortcut: return key.displayName
        }
    }

    // MARK: Applying a choice (the CLI commands' writes)

    /// The characters a scheme picks with it where none was picked before
    /// (Zhuyin's Taiwan, Quick's Hong Kong); nil for the schemes that pick
    /// none. The settings window's scheme picker follows the same rule.
    public static func automaticCharacters(for scheme: PinyinScheme) -> ChineseCharacters? {
        switch scheme {
        case .zhuyin: return .taiwan
        case .quick: return .hongkong
        default: return nil
        }
    }

    /// How Chinese is typed, picked: `SettingsStore.setPinyinScheme`'s write, Zhuyin's and
    /// Quick's characters picked with them where none was picked before.
    /// Leaving Zhuyin or Quick for a scheme that picks no characters of its
    /// own also puts back the characters that scheme had picked with it
    /// (Hong Kong's after Quick, Taiwan's after Zhuyin): they were the
    /// scheme's, not a choice the user made for full pinyin, and leaving
    /// them standing typed Hong Kong traditional until Characters was
    /// reset by hand (round 18). Characters other than the leaving
    /// scheme's own — picked by hand, Simplified above all — stay, and so
    /// do they between Zhuyin and Quick, as before.
    public static func applyPinyinScheme(_ scheme: PinyinScheme, to config: inout Config) {
        let leaving = config.typedPinyin
        if automaticCharacters(for: scheme) == nil,
           let automatic = automaticCharacters(for: leaving),
           config.chineseCharacters == automatic {
            config.chineseCharacters = nil
        }
        config.pinyinScheme = scheme.setting
        if config.chineseCharacters == nil {
            config.chineseCharacters = automaticCharacters(for: scheme)
        }
    }

    /// The characters picked, or "system" back to following the system's languages;
    /// false where `text` names neither (nothing changed).
    @discardableResult
    public static func applyChineseCharacters(_ text: String, to config: inout Config) -> Bool {
        if text == "system" {
            config.chineseCharacters = nil
            return true
        }
        guard let characters = ChineseCharacters(rawValue: text) else { return false }
        config.chineseCharacters = characters
        return true
    }

    /// Fuzzy pinyin from a comma-separated list of pair ids (empty: none), in the
    /// catalog's order (`FuzzyPinyin.known`, as `SettingsStore.setFuzzyPinyin` saves it);
    /// false where an id isn't a pair, or is listed twice (nothing changed).
    @discardableResult
    public static func applyFuzzyPinyin(_ list: String, to config: inout Config) -> Bool {
        let ids = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard ids.allSatisfy({ id in FuzzyPinyin.pairs.contains { $0.id == id } }),
              Set(ids).count == ids.count else { return false }
        config.fuzzyPinyin = FuzzyPinyin.known(ids)
        return true
    }

    /// The output languages from a comma-separated list of codes, in that order — the
    /// first the one in use (`Config.setOrder`). A code must be the catalog's, or one the
    /// config already names (kept, as the dump shows it); at least one, none twice.
    /// False, nothing changed, where the list isn't that.
    @discardableResult
    public static func applyOutputLanguages(_ list: String, to config: inout Config) -> Bool {
        let codes = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let kept = Set(config.outputLanguages.map(\.code))
        guard !codes.isEmpty, Set(codes).count == codes.count,
              codes.allSatisfy({ code in
                  kept.contains(code) || OutputLanguage.catalog.contains { $0.code == code }
              }) else { return false }
        config.setOrder(codes.map(OutputLanguage.init))
        return true
    }

    /// The candidate layout picked; false where `text` names neither.
    @discardableResult
    public static func applyCandidateLayout(_ text: String, to config: inout Config) -> Bool {
        guard let layout = CandidateArrangement(rawValue: text) else { return false }
        config.candidateLayout = layout
        return true
    }

    /// The action-key preset picked; false for "shortcut" and anything else, so a recorded
    /// key is only ever replaced by a preset the user actually picked.
    @discardableResult
    public static func applyActionKey(_ text: String, to config: inout Config) -> Bool {
        guard let key = actionKey(named: text) else { return false }
        config.actionKey = key
        return true
    }

    /// The AWS profile Bedrock reads: a name as `~/.aws` holds one. It need not be in the
    /// files yet (the picker offers what is, and a name typed ahead of its profile is the
    /// user's to type), but it is one name — no whitespace or control characters in it.
    @discardableResult
    public static func applyAWSProfile(_ name: String, to config: inout Config) -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 128,
              name.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0)
                  && !CharacterSet.controlCharacters.contains($0) }) else { return false }
        config.awsProfile = name
        return true
    }

    /// A removed candidate restored (Settings' ✕, `RemovedCandidates.restoring`): back
    /// among the candidates. False where it wasn't in the list.
    @discardableResult
    public static func restoreRemovedCandidate(_ text: String, to config: inout Config) -> Bool {
        let list = RemovedCandidates.restoring(text, from: config.removedCandidates)
        guard list != config.removedCandidates else { return false }
        config.removedCandidates = list
        return true
    }

    /// English words added as Settings' Add adds them (`EnglishWords.add`: the user's,
    /// sensitive-looking ones refused, each taken off the removed list too).
    @discardableResult
    public static func addEnglishWords(_ text: String, to config: inout Config) -> EnglishWords.Added {
        EnglishWords.add(text, to: &config)
    }

    /// An English word removed, by its letters as it is matched (`EnglishWords.remove`);
    /// false where no word with those letters was in the list.
    @discardableResult
    public static func removeEnglishWord(_ word: String, to config: inout Config) -> Bool {
        let before = config.englishWords
        EnglishWords.remove(word, from: &config)
        return config.englishWords != before
    }

    /// What the Notion link's Test found (`SettingsStore.useNotion`'s write): `@note`
    /// saves there from now on.
    public static func applyNotionTarget(_ target: NotionTarget, to config: inout Config) {
        config.notes.notion = target
        config.notes.destination = .notion
    }
}
