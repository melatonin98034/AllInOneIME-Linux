import AllInOneIMECore
import Foundation

/// The config tool's and settings window's shared validation (review batch 4): what a value
/// written through either surface must look like before it reaches `config.json`, and the
/// classifications the pack fallback is allowed to act on. Pure functions over the value, so
/// the tests can hold them; the tool and the window only say the problem and stop.
public enum LinuxConfigValidation {
    /// A normalized optional value, or why the raw one can't be stored.
    public enum Normalized: Equatable {
        case value(String?)
        case problem(String)
    }

    /// A model id as it will be stored: trimmed, or nil for an empty value (the clear the
    /// settings window's empty field means — the provider's default stands in, as the Mac's
    /// empty field clears rather than storing ""). A problem string instead when it can't be
    /// a model id: whitespace or control characters inside it, or absurdly long.
    public static func normalizedModel(_ raw: String) -> Normalized {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return .value(nil) }
        guard value.count <= 256,
              !value.contains(where: { $0.isWhitespace || $0.isNewline }),
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return .problem("a model id is one word, at most 256 characters") }
        return .value(value)
    }

    /// A base URL as it will be stored: trimmed, or nil for an empty value (clear, as the
    /// model). Only http(s) with a host, no credentials in it (a key in the URL would be
    /// written to the config file and printed back), no query or fragment, and plain http
    /// only to this machine — the key and the typed text would otherwise go unencrypted,
    /// which the core refuses at request time (`ProviderError.insecureBaseURL`); refusing
    /// at write time says so where the value is typed.
    public static func normalizedBaseURL(_ raw: String) -> Normalized {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return .value(nil) }
        guard value.count <= 2048, !value.contains(where: { $0.isWhitespace || $0.isNewline }),
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty
        else { return .problem("a base URL is an https address, like https://api.example.com/v1") }
        guard components.user == nil, components.password == nil else {
            return .problem("a base URL must not carry credentials; the key is kept in the keyring")
        }
        guard components.query == nil, components.fragment == nil else {
            return .problem("a base URL has no query or fragment")
        }
        if scheme == "http", !isLoopback(host) {
            return .problem("plain http would send the key and your text unencrypted; use https "
                            + "(http is allowed only to this machine)")
        }
        return .value(value)
    }

    static func isLoopback(_ host: String) -> Bool {
        let lowered = host.lowercased()
        return lowered == "localhost" || lowered.hasSuffix(".localhost")
            || lowered == "::1" || lowered.hasPrefix("127.")
    }

    /// A base URL as `show`/`dump` may print it: scheme and host (and port), never the path
    /// or anything after it — a path can carry a token a gateway put there, and a terminal
    /// scrollback or a settings dump is no place for it. The window edits the real value
    /// through its own field, which reads the dump's separate `baseURL` only for the
    /// provider being edited… see `dump.swift`: the dump is the window's own channel, so it
    /// carries the value; `show` (a terminal, a log) carries this.
    public static func redactedBaseURL(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "—" }
        guard let components = URLComponents(string: raw), let scheme = components.scheme,
              let host = components.host else { return "(set)" }
        var shown = "\(scheme)://\(host)"
        if let port = components.port { shown += ":\(port)" }
        if !components.path.isEmpty, components.path != "/" { shown += "/…" }
        return shown
    }

    /// A type-out rate the config may hold: finite and within the core's own range
    /// (`TypeOut.slowestRate…fastestRate`) — `inf` and 1e308 parse as Doubles and would
    /// otherwise be stored, to be clamped silently at typing time.
    public static func typeOutRateProblem(_ rate: Double) -> String? {
        guard rate.isFinite else { return "the rate must be a finite number" }
        guard rate >= TypeOut.slowestRate, rate <= TypeOut.fastestRate else {
            return "the rate is \(TypeOut.slowestRate)…\(TypeOut.fastestRate) characters a second"
        }
        return nil
    }

    /// Whether `app` can name an app here: on Linux the engine is told the focused window's
    /// WM_CLASS (engine.c), so a profile key is a WM_CLASS — letters, digits and `. _ -`,
    /// no spaces or path separators. A Mac bundle id ("com.apple.mail") fits the same shape,
    /// so a shared config's profiles keep working; a value with a slash or a space could
    /// never match a window and is refused instead of stored dead.
    public static func isAppID(_ app: String) -> Bool {
        !app.isEmpty && app.count <= 255
            && app.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }
            && !app.hasPrefix(".") && !app.hasSuffix(".") && !app.contains("..")
    }

    /// A refused custom command's stable id: a digest of its JSON as the file holds it, so
    /// deleting by id removes the entry the window showed even when the list moved since
    /// (an index would remove whatever slid into its place). Identical duplicates share an
    /// id; deleting removes one of them, which is the same entry either way.
    public static func refusedID(_ refused: CustomCommand.Refused) -> String {
        String(LinuxSHA256.hexDigest(of: Data(refused.json.json.utf8)).prefix(16))
    }

    // MARK: Language pack fallback

    /// The bsdtar-only flags the core's unpack passes (`LanguagePackLibrary.unpack`) that
    /// GNU tar refuses. The shell's system-tar fallback is allowed only for exactly this
    /// failure: an unpack error naming one of these as an unknown option. A hash mismatch,
    /// a pack not offered, a corrupt archive — none of those may fall back, or the fallback
    /// would re-download and unpack what the core already refused on integrity grounds.
    public static let bsdtarOnlyFlags = ["--no-mac-metadata", "--no-fflags", "--no-acls", "--no-xattrs"]

    public static func isGNUtarFlagFailure(_ error: Error) -> Bool {
        guard let packError = error as? LanguagePackError, case let .unpack(detail) = packError
        else { return false }
        let lowered = detail.lowercased()
        let unknownOption = lowered.contains("unrecognized option") || lowered.contains("unknown option")
            || lowered.contains("invalid option") || lowered.contains("unrecognized flag")
        return unknownOption && bsdtarOnlyFlags.contains { lowered.contains($0) }
    }

    /// A pack archive address the fallback may download: https anywhere (the signed index's
    /// hash vouches for the bytes, as the core's `SignedIndex.isAllowed` has it), http only
    /// to this machine and only where the library allows it, never credentials in the URL,
    /// and a size the index states within the installed cap.
    public static func packDownloadProblem(url: URL, size: Int64, allowsLocalHTTP: Bool) -> String? {
        guard size > 0, size <= LanguagePackLibrary.maxInstalledBytes else {
            return "the pack's size in the index is out of range"
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.host?.isEmpty == false
        else { return "the pack's address in the index can't be used" }
        switch url.scheme?.lowercased() {
        case "https": return nil
        case "http":
            return allowsLocalHTTP && isLoopback(url.host ?? "")
                ? nil : "the pack's address is not https"
        default:
            return "the pack's address is not https"
        }
    }

    /// One entry of a pack archive as `tar -tv` lists it, judged before anything is
    /// extracted: only regular files and directories, no absolute path, no `..` component,
    /// no link of any kind (a symlink or hardlink in a data pack is how an archive writes
    /// outside its folder), no device/fifo/socket, and a name with no newline (the listing
    /// itself would be ambiguous). Returns the problem, or nil where the entry may extract.
    public static func tarEntryProblem(type: Character, name: String) -> String? {
        guard type == "-" || type == "d" else {
            return "the pack holds a \(type == "l" || type == "h" ? "link" : "special file") (\(name)), which a data pack must not"
        }
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\n"), !name.contains("\0") else {
            return "the pack holds an entry with an unsafe name"
        }
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains("..") else {
            return "the pack holds an entry that climbs out of its folder (\(name))"
        }
        return nil
    }

    /// The GNU tar arguments the fallback extracts with: no owners, no stored permissions
    /// (a setuid bit or a world-writable mode in the archive must not land), no xattrs/ACLs/
    /// SELinux labels, existing directories not overwritten in place. Entry kinds and paths
    /// are judged from the listing first (`tarEntryProblem`); these flags are the second wall.
    public static func tarExtractArguments(archive: String, into folder: String) -> [String] {
        ["-x", "-J", "-f", archive, "-C", folder,
         "--no-same-owner", "--no-same-permissions", "--no-xattrs", "--no-acls", "--no-selinux",
         "--no-overwrite-dir", "--delay-directory-restore"]
    }
}
