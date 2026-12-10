import AllInOneIMECore
import Foundation

/// The address book for `@imessage` on Linux: the counterpart of the Mac's `ContactBook`, differing
/// where the platforms do. There is no system address book to ask access to (and no access to deny),
/// so the book is the vCard files the desktop's own tools keep: the `.vcf` files under
/// `~/.local/share/contacts/` (KAddressBook's store), those under `~/Contacts/`, and a
/// `contacts.vcf` of the user's own in the data directory. Names, nicknames, companies, phone
/// numbers and email addresses only, as the Mac's reads; a card with no number or address is left
/// out, as the Mac's leaves it out.
///
/// `loadContacts` never answers nil here. Nil is the core's "no address book to be had" (the Mac's
/// denied access), and the panel then tells the user to grant Contacts access in the macOS System
/// Settings — there is no such switch on Linux, and nothing was denied: a machine with no vCard
/// files has an empty book, not an inaccessible one, so the answer is the empty list (typed phone
/// numbers and addresses are still offered, `RecipientSearch`). `cachedContacts` is nil only until
/// the first load lands, which is the core's own meaning for it (not read yet).
public enum LinuxContacts {
    /// The book as last read; nil until the first `load` lands.
    private static let cache = LockedBox<[Contact]?>(nil)

    /// The contacts as last read, at once (nil: not read yet).
    public static func cached() -> [Contact]? { cache.withLock { $0 } }

    /// Reads the book again (the files, off the caller's thread) and keeps it for `cached`.
    public static func load() async -> [Contact]? {
        let contacts = await Task.detached(priority: .userInitiated) { read() }.value
        cache.withLock { $0 = contacts }
        return contacts
    }

    /// Every vCard file the book is read from, in the order they are read: the two folders' `.vcf`
    /// files by name, then the data directory's own file.
    public static func files(home: URL = CorePaths.home, dataDir: URL = CorePaths.dataDir) -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        for folder in [home.appendingPathComponent(".local/share/contacts", isDirectory: true),
                       home.appendingPathComponent("Contacts", isDirectory: true)] {
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            files += entries.filter { $0.pathExtension.lowercased() == "vcf" }.sorted { $0.path < $1.path }
        }
        let own = dataDir.appendingPathComponent("contacts.vcf")
        if fm.fileExists(atPath: own.path) { files.append(own) }
        return files
    }

    /// The most of one vCard file read (a book is names and numbers; past this it is not a
    /// book but a dump, and reading it whole on the contacts thread helps no one), and the
    /// most contacts kept.
    static let maxFileBytes = 8 * 1024 * 1024
    static let maxContacts = 10_000

    /// The book: every card in every file (`files`), in order, duplicates merged (the same
    /// card kept by two tools is one contact, its names and handles unioned). Files are read
    /// bounded and never through a symlink (`LinuxPrivateFiles.readBounded`); a file that
    /// isn't UTF-8 is read byte-preserving (Latin-1) so its quoted-printable values, which
    /// are ASCII, still decode with their declared charset.
    public static func read(home: URL = CorePaths.home, dataDir: URL = CorePaths.dataDir) -> [Contact] {
        var contacts: [Contact] = []
        for file in files(home: home, dataDir: dataDir) {
            guard let data = LinuxPrivateFiles.readBounded(file, limit: maxFileBytes) else { continue }
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) ?? ""
            for contact in parse(text) {
                if let index = contacts.firstIndex(where: { sharesHandle($0, contact) }) {
                    contacts[index] = merged(contacts[index], contact)
                } else if contacts.count < maxContacts {
                    contacts.append(contact)
                }
            }
        }
        return contacts
    }

    /// What makes two cards the same contact: exactly the same handles, under any name
    /// (one tool's "Zhang San" is another's "San Zhang" for the same number).
    private static func sharesHandle(_ first: Contact, _ second: Contact) -> Bool {
        let mine = Set(first.handles.map(normalizedHandle))
        return second.handles.contains { mine.contains(normalizedHandle($0)) }
    }

    private static func normalizedHandle(_ handle: String) -> String {
        if handle.contains("@") { return handle.lowercased() }
        return handle.filter { $0.isNumber || $0 == "+" }
    }

    private static func merged(_ first: Contact, _ second: Contact) -> Contact {
        var handles = first.handles
        for handle in second.handles
        where !handles.contains(where: { normalizedHandle($0) == normalizedHandle(handle) }) {
            handles.append(handle)
        }
        var otherNames = first.otherNames
        for name in second.otherNames + [second.name]
        where !name.isEmpty && name != first.name && !otherNames.contains(name) {
            otherNames.append(name)
        }
        return Contact(name: first.name, otherNames: otherNames, handles: handles)
    }

    /// The contacts in one vCard text (2.1, 3.0 and 4.0 cards alike): FN is the name (the card's N
    /// parts where it has none, by the core's own rule, `Contact.displayName`), NICKNAME and ORG
    /// are also found by, TEL and EMAIL are the handles, in the card's order.
    public static func parse(_ text: String) -> [Contact] {
        var contacts: [Contact] = []
        var card: [String: [String]] = [:]
        var inCard = false
        for line in unfolded(text) {
            let (name, value) = property(line)
            switch name {
            case "BEGIN" where value.uppercased() == "VCARD":
                card = [:]
                inCard = true
            case "END" where value.uppercased() == "VCARD":
                if inCard, let contact = contact(from: card) {
                    if let index = contacts.firstIndex(where: { sharesHandle($0, contact) }) {
                        contacts[index] = merged(contacts[index], contact)
                    } else {
                        contacts.append(contact)
                    }
                }
                inCard = false
            default:
                if inCard, !name.isEmpty, card.values.reduce(0, { $0 + $1.count }) < 200 {
                    card[name, default: []].append(value)
                }
            }
        }
        return contacts
    }

    /// One card as a contact; nil where it has no phone number or email address to send to.
    private static func contact(from card: [String: [String]]) -> Contact? {
        var handles: [String] = []
        for handle in (card["TEL"] ?? []).map(handle) + (card["EMAIL"] ?? []).map(handle)
        where !handle.isEmpty
            && !handles.contains(where: { normalizedHandle($0) == normalizedHandle(handle) }) {
            handles.append(handle)
        }
        guard !handles.isEmpty else { return nil }
        // NICKNAME may name several, comma-separated; ORG is "organization;unit;…" — the
        // organization is the name, its units are also found by, none of them the raw
        // semicolon-joined string.
        let nicknames = (card["NICKNAME"] ?? []).flatMap { splitList($0) }
        let organizationParts = (card["ORG"] ?? []).flatMap { splitStructured($0) }
        let nickname = nicknames.first ?? ""
        let organization = organizationParts.first ?? ""
        var name = first(card, "FN")
        if name.isEmpty, let structured = card["N"]?.first {
            // N is "family;given;…": the core's rule makes the name of the parts.
            let parts = structured.components(separatedBy: ";")
            name = Contact.displayName(given: parts.count > 1 ? unescaped(parts[1]) : "",
                                       family: parts.first.map { unescaped($0) } ?? "",
                                       nickname: nickname, organization: organization)
        }
        if name.isEmpty { name = nickname.isEmpty ? organization : nickname }
        var otherNames: [String] = []
        for candidate in nicknames + organizationParts
        where !candidate.isEmpty && candidate != name && !otherNames.contains(candidate) {
            otherNames.append(candidate)
        }
        return Contact(name: name, otherNames: otherNames, handles: handles)
    }

    /// A comma-separated list value, escapes undone per item, empties dropped.
    private static func splitList(_ value: String) -> [String] {
        splitEscaped(value, separator: ",").map(unescaped).filter { !$0.isEmpty }
    }

    /// A semicolon-structured value (ORG), escapes undone per part, empties dropped.
    private static func splitStructured(_ value: String) -> [String] {
        splitEscaped(value, separator: ";").map(unescaped).filter { !$0.isEmpty }
    }

    private static func splitEscaped(_ value: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var escaped = false
        for character in value {
            if escaped {
                current.append("\\")
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == separator {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        parts.append(current)
        return parts
    }

    private static func first(_ card: [String: [String]], _ name: String) -> String {
        card[name]?.first.map(unescaped) ?? ""
    }

    /// A TEL or EMAIL value as the handle it is sent to: a vCard 4.0 `tel:` URI is the number
    /// itself, and the value's escapes are the card's, not the handle's.
    private static func handle(_ value: String) -> String {
        let plain = unescaped(value)
        return plain.lowercased().hasPrefix("tel:") ? String(plain.dropFirst(4)) : plain
    }

    /// A property line as its name and decoded value: the name is what stands before the
    /// first ";" or ":" (a group prefix, "item1.EMAIL", is the writer's, not the
    /// property's), and the parameters between them say how the value is encoded — vCard
    /// 2.1's `ENCODING=QUOTED-PRINTABLE;CHARSET=UTF-8` (and `ENCODING=B` for base64) is
    /// decoded here, so a Chinese name a Windows address book exported arrives as itself,
    /// not as `=E5=BC=A0`. A parameter without "=" (2.1's bare `TEL;CELL:`) is a type.
    private static func property(_ line: String) -> (name: String, value: String) {
        guard let colon = line.firstIndex(of: ":") else { return ("", "") }
        let head = line[..<colon].split(separator: ";").map(String.init)
        let name = (head.first ?? "").split(separator: ".").last.map(String.init) ?? ""
        var parameters: [String: String] = [:]
        for part in head.dropFirst() {
            if let equals = part.firstIndex(of: "=") {
                parameters[String(part[..<equals]).uppercased()] =
                    String(part[part.index(after: equals)...]).uppercased()
            }
        }
        let raw = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        return (name.uppercased(), decoded(raw, parameters: parameters))
    }

    /// `raw` with its declared encoding undone and its charset applied.
    private static func decoded(_ raw: String, parameters: [String: String]) -> String {
        let bytes: [UInt8]?
        switch parameters["ENCODING"] {
        case "QUOTED-PRINTABLE":
            bytes = quotedPrintableBytes(raw)
        case "B", "BASE64":
            bytes = Data(base64Encoded: raw.filter { !$0.isWhitespace }).map { [UInt8]($0) }
        default:
            bytes = nil
        }
        guard let bytes else { return raw }
        return String(bytes: bytes, encoding: encoding(named: parameters["CHARSET"])) ?? raw
    }

    private static func encoding(named name: String?) -> String.Encoding {
        switch name?.uppercased() {
        case "ISO-8859-1", "LATIN1": return .isoLatin1
        case "ISO-8859-2": return .isoLatin2
        case "WINDOWS-1252", "CP1252": return .windowsCP1252
        case "UTF-16", "UTF-16LE", "UTF-16BE": return .utf16
        case "SHIFT_JIS", "SHIFT-JIS", "SJIS": return .shiftJIS
        case "EUC-JP": return .japaneseEUC
        case "ISO-2022-JP": return .iso2022JP
        case "US-ASCII", "ASCII": return .ascii
        default: return .utf8  // UTF-8, and anything unheard of: the modern default
        }
    }

    /// Quoted-printable bytes: `=XX` is a byte, a trailing `=` a soft break (the unfolding
    /// has usually joined those lines already; one left is simply dropped), `_` is a space
    /// only in headers, not vCards, so it stays.
    static func quotedPrintableBytes(_ raw: String) -> [UInt8] {
        let characters = Array(raw)
        var bytes: [UInt8] = []
        var index = 0
        while index < characters.count {
            if characters[index] == "=", index + 2 < characters.count,
               let byte = UInt8(String(characters[index + 1...index + 2]), radix: 16) {
                bytes.append(byte)
                index += 3
            } else if characters[index] == "=", index == characters.count - 1 {
                index += 1  // a soft break with nothing after it
            } else {
                bytes.append(contentsOf: String(characters[index]).utf8)
                index += 1
            }
        }
        return bytes
    }

    /// The text's lines with vCard folding undone: a line starting with a space or a tab belongs to
    /// the one before it (that first character is the fold, not the value's).
    private static func unfolded(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            if (raw.hasPrefix(" ") || raw.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else if !lines.isEmpty, lines[lines.count - 1].hasSuffix("="),
                      lines[lines.count - 1].uppercased().contains("QUOTED-PRINTABLE") {
                // A quoted-printable soft break: the line continues, its trailing "=" gone.
                lines[lines.count - 1] = String(lines[lines.count - 1].dropLast()) + raw
            } else if !raw.isEmpty {
                lines.append(raw)
            }
        }
        return lines
    }

    /// A vCard value with its escapes undone (`\,`, `\;`, `\\`, `\n`): what the card means, as the
    /// panel shows it and a message is sent to it.
    private static func unescaped(_ value: String) -> String {
        var out = ""
        var escaped = false
        for character in value.trimmingCharacters(in: .whitespaces) {
            if escaped {
                out.append(character == "n" || character == "N" ? "\n" : character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                out.append(character)
            }
        }
        if escaped { out.append("\\") }
        return out
    }
}
