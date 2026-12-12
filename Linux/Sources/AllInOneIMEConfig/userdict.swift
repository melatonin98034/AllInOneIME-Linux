import AllInOneIMECore
import AllInOneIMELinux
import Foundation

/// The Dictionary page's commands (`main.swift`'s switch): the personal dictionary the page edits,
/// entry by entry, through the core's store (`LinuxUserDictionary`) — the same storage path the
/// Mac's Settings → Input → Chinese writes through. A change is saved at once; the engine deploys
/// it as typing goes on (`LinuxRimeFollow`'s manifest stamp), as it deploys a settings change.

/// `userdict`: the page's entries, one a line as `text ␉ code ␉ weight` (the settings window reads
/// them from the dump instead; this is the terminal's view, and a script's).
func userdictList() {
    do {
        for entry in try LinuxUserDictionary.entries() {
            print("\(entry.text)\t\(entry.code)\t\(entry.weight)")
        }
    } catch { fail("the personal dictionary can't be read: \(error.localizedDescription)") }
}

/// `userdict-add <text> <code> [weight]`: adds the entry, or replaces the one with the same text
/// and code.
func userdictAdd(_ arguments: [String]) {
    guard arguments.count == 2 || arguments.count == 3 else {
        fail("usage: userdict-add <text> <pinyin code> [weight]")
    }
    let entry = LinuxUserDictionary.Entry(
        text: arguments[0], code: arguments[1],
        weight: arguments.count == 3 ? arguments[2] : LinuxUserDictionary.Entry.defaultWeight)
    do { try LinuxUserDictionary.add(entry, config: load()) }
    catch { fail("the entry can't be saved: \(error.localizedDescription)") }
    print("entry: \(entry.text) (\(entry.code)) saved — the input method redeploys it as you go on typing")
}

/// `userdict-remove <text> <code>`: removes the entry; the last one's removal removes the
/// dictionary, as the store's removal does.
func userdictRemove(_ arguments: [String]) {
    guard arguments.count == 2 else { fail("usage: userdict-remove <text> <pinyin code>") }
    do {
        let before = try LinuxUserDictionary.entries().count
        try LinuxUserDictionary.remove(text: arguments[0], code: arguments[1], config: load())
        let after = try LinuxUserDictionary.entries().count
        guard after != before else { fail("there is no entry \"\(arguments[0])\" (\(arguments[1]))") }
    } catch { fail("the entry can't be removed: \(error.localizedDescription)") }
    print("entry: \(arguments[0]) (\(arguments[1])) removed")
}
