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

    /// The book: every card in every file (`files`), in order.
    public static func read(home: URL = CorePaths.home, dataDir: URL = CorePaths.dataDir) -> [Contact] {
        files(home: home, dataDir: dataDir).flatMap { file in
            (try? String(contentsOf: file, encoding: .utf8)).map(parse) ?? []
        }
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
                if inCard, let contact = contact(from: card) { contacts.append(contact) }
                inCard = false
            default:
                if inCard, !name.isEmpty { card[name, default: []].append(value) }
            }
        }
        return contacts
    }

    /// One card as a contact; nil where it has no phone number or email address to send to.
    private static func contact(from card: [String: [String]]) -> Contact? {
        let handles = (card["TEL"] ?? []).map(handle) + (card["EMAIL"] ?? []).map(handle)
        let kept = handles.filter { !$0.isEmpty }
        guard !kept.isEmpty else { return nil }
        let nickname = first(card, "NICKNAME"), organization = first(card, "ORG")
        var name = first(card, "FN")
        if name.isEmpty, let structured = card["N"]?.first {
            // N is "family;given;…": the core's rule makes the name of the parts.
            let parts = structured.components(separatedBy: ";")
            name = Contact.displayName(given: parts.count > 1 ? unescaped(parts[1]) : "",
                                       family: parts.first.map { unescaped($0) } ?? "",
                                       nickname: nickname, organization: organization)
        }
        if name.isEmpty { name = nickname.isEmpty ? organization : nickname }
        return Contact(name: name, otherNames: [nickname, organization], handles: kept)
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

    /// A property line as its name and value: the name is what stands before the first ";" or ":"
    /// (parameters between them are the card's own business), a group prefix ("item1.EMAIL") is the
    /// writer's, not the property's.
    private static func property(_ line: String) -> (name: String, value: String) {
        guard let colon = line.firstIndex(of: ":") else { return ("", "") }
        let head = line[..<colon].split(separator: ";").first ?? ""
        let name = head.split(separator: ".").last.map(String.init) ?? ""
        return (name.uppercased(), String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
    }

    /// The text's lines with vCard folding undone: a line starting with a space or a tab belongs to
    /// the one before it (that first character is the fold, not the value's).
    private static func unfolded(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            if (raw.hasPrefix(" ") || raw.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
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
