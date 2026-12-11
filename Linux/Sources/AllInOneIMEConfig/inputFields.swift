import AllInOneIMECore
import AllInOneIMELinux
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The input fields' commands (how Chinese is typed, the output languages, the candidate
/// lists, the AWS profile, the candidate layout, the action key, the Notion link's Test):
/// each parses its argument, applies it through `SettingsSupport`'s write — the same one
/// the Mac's Settings makes — inside `Config.change`, and prints one line. The settings
/// window's controls for them are steps of these commands, as every other page's are.

/// What the Notion link's Test found, handed back from the waiting task.
private enum NotionResolveOutcome: Sendable {
    case resolved(NotionTarget)
    case failed(String)
}

/// Applies `body` inside the change and fails with `usage` where it says the argument
/// named nothing it can apply (the check is inside the lock, on the config as it stands,
/// as `commandSet` checks there; a refused apply changes nothing).
private func applyOrFail(_ usage: String, _ body: @escaping (inout Config) -> Bool) {
    var applied = false
    change { applied = body(&$0) }
    guard applied else { fail(usage) }
}

func chineseCharactersCommand(_ value: String) {
    applyOrFail("usage: chinese-characters <simplified | taiwan | hongkong | system>") {
        SettingsSupport.applyChineseCharacters(value, to: &$0)
    }
    print("chinese characters: \(value)")
}

func fuzzyPinyinCommand(_ list: String) {
    let ids = FuzzyPinyin.pairs.map(\.id).joined(separator: ",")
    applyOrFail("usage: fuzzy-pinyin <\(ids)> (comma-separated, empty for none)") {
        SettingsSupport.applyFuzzyPinyin(list, to: &$0)
    }
    let enabled = load().fuzzyPinyin
    print("fuzzy pinyin: \(enabled.isEmpty ? "none" : enabled.joined(separator: ", "))")
}

func outputLanguagesCommand(_ list: String) {
    let codes = OutputLanguage.catalog.map(\.code).joined(separator: ",")
    applyOrFail("usage: output-languages <\(codes)> (comma-separated, in order; the first is in use)") {
        SettingsSupport.applyOutputLanguages(list, to: &$0)
    }
    print("output languages: \(load().outputLanguages.map(\.code).joined(separator: ", "))")
}

func candidateLayoutCommand(_ value: String) {
    applyOrFail("usage: candidate-layout <horizontal | vertical>") {
        SettingsSupport.applyCandidateLayout(value, to: &$0)
    }
    print("candidate layout: \(value)")
}

func useSelectionCommand(_ value: String) {
    let on = onOff(value, "usage: use-selection on | off")
    change { $0.useSelection = on }
    print("use the selected text: \(on ? "on" : "off")")
}

func actionKeyCommand(_ value: String) {
    let names = ActionKey.allCases.map(SettingsSupport.actionKeyName).joined(separator: " | ")
    applyOrFail("usage: action-key <\(names)> (a recorded shortcut is kept until a preset is picked)") {
        SettingsSupport.applyActionKey(value, to: &$0)
    }
    print("action key: \(value)")
}

func awsProfileCommand(_ name: String) {
    applyOrFail("usage: aws-profile <profile name in ~/.aws>") {
        SettingsSupport.applyAWSProfile(name, to: &$0)
    }
    print("aws profile: \(load().awsProfile)")
}

/// A removed candidate back among the candidates (the Dictionary page's Restore).
func removedCandidateRestoreCommand(_ text: String) {
    applyOrFail("there is no removed candidate \"\(text)\"") {
        SettingsSupport.restoreRemovedCandidate(text, to: &$0)
    }
    print("candidate restored: \(text)")
}

/// English words added as Settings' Add adds them. The words themselves are the user's
/// own list, shown among the candidates, so the ones added are named; a refused one
/// (what hiding sensitive information hides) is only counted, never echoed.
func englishWordAddCommand(_ text: String) {
    var added = EnglishWords.Added()
    change { added = SettingsSupport.addEnglishWords(text, to: &$0) }
    guard !added.words.isEmpty else {
        fail(added.refused.isEmpty
            ? "not added: already there, or not an English word"
            : "not added: \(added.refused.count) refused as what hiding sensitive information hides")
    }
    var line = "english words added: \(added.words.joined(separator: ", "))"
    if !added.refused.isEmpty { line += " (\(added.refused.count) refused)" }
    print(line)
}

func englishWordRemoveCommand(_ word: String) {
    applyOrFail("there is no English word \"\(word)\"") {
        SettingsSupport.removeEnglishWord(word, to: &$0)
    }
    print("english word removed: \(word)")
}

/// `notion-resolve`: the Commands page's Notion Test — the link's page or database
/// resolved with the token kept in the Secret Service (`NotionAPI.loadToken`, the core's
/// read of it), and on success kept as where `@note` saves (`notes.notion`, destination
/// notion), as the Mac's Test keeps it. The link is an argument (it is an address the
/// user pastes, not a secret); the token never is.
func notionResolveCommand(_ link: String) {
    guard let id = NotionLink.id(from: link) else {
        fail("not a Notion link: paste the page's or database's notion.so address")
    }
    let token = NotionAPI.loadToken()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !token.isEmpty else {
        fail("no Notion token is set: save the integration token first, then test the link")
    }
    // Three requests at most, each within the core's check timeout; the bound here is
    // for a network that never answers, as test-connection's is.
    guard let outcome = awaitResult(timeout: 60, { () async -> NotionResolveOutcome in
        do {
            return .resolved(try await NotionAPI.resolve(id, token: token))
        } catch {
            return .failed(UIText.describe(error))
        }
    }) else {
        fail("notion test: no answer within a minute")
    }
    switch outcome {
    case let .resolved(target):
        change { SettingsSupport.applyNotionTarget(target, to: &$0) }
        print("notion: saves under \(target.label(language: "en"))")
    case let .failed(line):
        print("notion test: failed — \(line)")
        exit(1)
    }
}
