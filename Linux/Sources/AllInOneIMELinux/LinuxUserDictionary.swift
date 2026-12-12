import AllInOneIMECore
import Foundation

/// The personal dictionary the settings window's Dictionary page edits, entry by entry: one
/// dictionary of the core's `PersonalDictionaryStore`, under the name `userdict`, in the Rime user
/// folder the store keeps — the same storage path the Mac's Settings → Input → Chinese writes
/// through, and no format of this shell's own:
///
/// - the entries live in the store's table (`allinoneime_personal/<token>.dict.yaml`), and are read
///   back from it — the manifest names the token, the table's rows are the entries;
/// - a change writes the entries out as a Rime `.dict.yaml` (the store's import format) and imports
///   it under the same name, which replaces the saved copy; removing the last entry removes the
///   dictionary through the store;
/// - deployment is the engine's, as every Rime change's is here: the store rewrites the schema patch
///   with the dictionary in it, and `LinuxRimeFollow` deploys again when the store's list changes
///   (the settings tool and window never start librime themselves).
public enum LinuxUserDictionary {
    /// One entry of the dictionary: its text, its pinyin code (syllables apart, as a Rime table's
    /// rows hold them) and its weight, as the table writes it. The default weight is 10000, not
    /// the 100 this page first shipped: rime-ice's own weights run to hundreds of thousands
    /// （葡萄 is 235060, 紫葡萄 1420), and at 100 a personal entry only tied the sentence the
    /// dictionary already made of its syllables — 紫葡萄鲸 at 100 measured quality 1.83636
    /// against 紫葡萄's 1.83638 in librime, first by exactness alone and one learned word
    /// away from not first at all (round 18, item 12). A word the user bothered to add
    /// should simply win its own code.
    public struct Entry: Equatable, Sendable {
        public var text: String
        public var code: String
        public var weight: String

        public static let defaultWeight = "10000"

        public init(text: String, code: String, weight: String = Entry.defaultWeight) {
            self.text = text
            self.code = code
            self.weight = weight
        }
    }

    /// The dictionary's name — its identity in the store (importing the name again replaces it).
    public static let dictionaryName = "userdict"
    /// The file name the imports are made from (the store records it; it is a label, not a path).
    static let sourceFileName = "userdict.dict.yaml"

    /// The store over this shell's Rime folders, as the engine's and the follow's are made. A var,
    /// set once at the start (a test points it at its fixture folders) and only read afterwards —
    /// hence `nonisolated(unsafe)`: the store itself is `Sendable` and serializes its writes.
    nonisolated(unsafe) static var store = PersonalDictionaryStore(
        userDirectory: LinuxPaths.rimeUserDir,
        schema: LinuxPaths.rimeSharedDir.appendingPathComponent("rime_ice.schema.yaml"))

    /// Every dictionary the store holds (the page's are one of them; the Mac's imports would be the
    /// others, listed by the CLI so nothing the store holds is invisible here).
    public static func dictionaries() throws -> [PersonalDictionary] { try store.list() }

    /// The page's dictionary's entries, in the order its table holds them; none, when it isn't
    /// there. A dictionary the store lists whose table can't be found or read throws instead of
    /// reading as empty: `add` rewrites the whole set from what this returns, so an unreadable
    /// dictionary read as empty would be replaced by the one new entry.
    public static func entries() throws -> [Entry] {
        let store = store
        if let table = tableURL(in: store.userDirectory) {
            return try readEntries(from: table)
        }
        // No table found. That is an empty dictionary only when nothing says one exists: the
        // store listing it, or the manifest naming it (the store's own list drops a listed
        // dictionary whose table is gone, so the manifest is checked directly), or a manifest
        // that can't be read at all.
        let listed = try store.list().contains(where: { $0.name == dictionaryName })
        if listed || manifestState(in: store.userDirectory) != .absent {
            throw PersonalDictionaryError.invalid(
                "the personal dictionary is listed but its table can't be found; not touching it")
        }
        return []
    }

    private enum ManifestState { case absent, present }

    /// Whether a manifest stands in the folder naming this dictionary, or standing unreadable:
    /// either way a missing table is a loss to report, not an empty dictionary.
    private static func manifestState(in userDirectory: URL) -> ManifestState {
        let manifest = userDirectory.appendingPathComponent("allinoneime_personal/manifest.json")
        guard let data = try? Data(contentsOf: manifest) else {
            return FileManager.default.fileExists(atPath: manifest.path) ? .present : .absent
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let listed = object["dictionaries"] as? [[String: Any]] else { return .present }
        return listed.contains(where: { $0["name"] as? String == dictionaryName }) ? .present : .absent
    }

    /// Adds an entry, or replaces the one with the same text and code (its weight is the new one's).
    public static func add(_ entry: Entry, config: Config) throws {
        try validate(entry)
        var entries = try entries()
        entries.removeAll { $0.text == entry.text && $0.code == entry.code }
        entries.append(entry)
        try rewrite(entries, config: config)
    }

    /// Removes the entry with this text and code; removing the last one removes the dictionary.
    public static func remove(text: String, code: String, config: Config) throws {
        var entries = try entries()
        let before = entries.count
        entries.removeAll { $0.text == text && $0.code == code }
        guard entries.count != before else { return }
        try rewrite(entries, config: config)
    }

    /// The entries as the store's source for them: an import of the whole set, or the dictionary's
    /// removal when none is left. The fuzzy pairs, characters and scheme are the config's, as an
    /// import made from Settings carries them.
    private static func rewrite(_ entries: [Entry], config: Config) throws {
        let store = store
        if entries.isEmpty {
            try store.removeDictionary(named: dictionaryName, fuzzyPinyin: config.fuzzyPinyin,
                                       characters: config.typedChinese, scheme: config.typedPinyin,
                                       shapeCode: config.typedShapeCode)
            return
        }
        let text = "---\nname: \(dictionaryName)\nversion: \"1\"\nsort: by_weight\n...\n"
            + entries.map { "\($0.text)\t\($0.code)\t\($0.weight)\n" }.joined()
        // The entries are the user's own words: an exclusively created 0600 file in a private
        // 0700 directory under an unpredictable name (the file keeps its label name inside it,
        // which the store records), deleted after the import — never a fixed /tmp path another
        // local user could plant a symlink on or read.
        let folder = try LinuxPrivateFiles.makePrivateTempDirectory(prefix: "aioime-userdict")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent(sourceFileName)
        try LinuxPrivateFiles.writePrivateFile(Data(text.utf8), to: source)
        _ = try store.importDictionary(from: source, fuzzyPinyin: config.fuzzyPinyin,
                                       characters: config.typedChinese, scheme: config.typedPinyin,
                                       shapeCode: config.typedShapeCode)
    }

    /// An entry the store would refuse, refused here first with the same shape of reason: a text with
    /// no tab or line break in it (a table row is one line, tab-separated), a code of lowercase
    /// pinyin syllables, a plain non-negative weight. The store validates again on import regardless.
    static func validate(_ entry: Entry) throws {
        guard !entry.text.isEmpty, !entry.text.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" })
        else { throw PersonalDictionaryError.invalid("an entry's text can't be empty, or hold a tab or a line break") }
        let syllables = entry.code.split(separator: " ", omittingEmptySubsequences: false)
        guard !syllables.isEmpty, syllables.allSatisfy({ syllable in
            !syllable.isEmpty && syllable.unicodeScalars.allSatisfy { (97...122).contains($0.value) }
        }) else { throw PersonalDictionaryError.invalid("an entry's code is lowercase pinyin, syllables apart (v for ü)") }
        guard let weight = Double(entry.weight), weight.isFinite, weight >= 0
        else { throw PersonalDictionaryError.invalid("an entry's weight is a non-negative number") }
    }

    /// The table the store wrote for the page's dictionary: the manifest names its token; without a
    /// readable manifest, the folder's tables are read by what they say (the store's own recovery
    /// reads them the same way), the newest of the name.
    static func tableURL(in userDirectory: URL) -> URL? {
        let folder = userDirectory.appendingPathComponent("allinoneime_personal", isDirectory: true)
        let manifest = folder.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifest),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let listed = object["dictionaries"] as? [[String: Any]],
           let ours = listed.first(where: { $0["name"] as? String == dictionaryName }),
           let token = ours["token"] as? String, isValidToken(token) {
            let table = folder.appendingPathComponent(token + ".dict.yaml")
            if isRegularFile(table) { return table }
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var newest: (url: URL, written: Date)?
        for name in names where name.hasSuffix(".dict.yaml") {
            let table = folder.appendingPathComponent(name)
            guard isRegularFile(table), saysName(table) == dictionaryName else { continue }
            let written = (try? FileManager.default.attributesOfItem(atPath: table.path))?[.modificationDate] as? Date ?? .distantPast
            if newest.map({ $0.written < written }) ?? true { newest = (table, written) }
        }
        return newest?.url
    }

    /// A manifest token as the store mints it: one plain file-name word. Anything with a slash,
    /// a dot or a `..` in it is not followed out of the folder.
    static func isValidToken(_ token: String) -> Bool {
        !token.isEmpty && token.count <= 128
            && token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// A regular file, not a symlink to one: the table read back is the store's own file.
    private static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    /// What a table's second line says it is (the store writes it there as JSON): its dictionary's name.
    static func saysName(_ table: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: table) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        let lines = head.split(separator: "\n", omittingEmptySubsequences: false)
        let marker = "# AllInOneIME personal dictionary: "
        guard lines.count > 1, lines[1].hasPrefix(marker),
              let object = try? JSONSerialization.jsonObject(with: Data(lines[1].dropFirst(marker.count).utf8)) as? [String: Any]
        else { return nil }
        return object["name"] as? String
    }

    /// A table's entries: its rows after the header's `...`, each `text ␉ code ␉ weight` (the weight
    /// the store's default when a row has none).
    static func readEntries(from table: URL) throws -> [Entry] {
        let text = try String(contentsOf: table, encoding: .utf8)
        var entries: [Entry] = []
        var inRows = false
        for line in text.components(separatedBy: "\n") {
            if !inRows {
                if line.trimmingCharacters(in: .whitespaces) == "..." { inRows = true }
                continue
            }
            let fields = line.components(separatedBy: "\t")
            guard fields.count >= 2, !fields[0].isEmpty else { continue }
            entries.append(Entry(text: fields[0], code: fields[1],
                                 weight: fields.count >= 3 && !fields[2].isEmpty ? fields[2] : Entry.defaultWeight))
        }
        return entries
    }
}
