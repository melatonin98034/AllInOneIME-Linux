import AllInOneIMECore
import CSecretService
import Foundation

/// The Linux shell's secret store: the desktop's Secret Service (gnome-keyring, KWallet, KeePassXC — whatever
/// answers `org.freedesktop.secrets` on the session bus), through libsecret (`CSecretService` wraps its
/// synchronous calls for Swift), behind the core's `SecretStore` closures (`APIKeys.Keychain`). It is what
/// `Platform.linux` installs for `Platform.secrets`, in the place the core leaves `.unavailable` off Apple
/// platforms and Windows: with it, API keys are kept by the desktop's keyring, never in `config.json` and
/// never in a file of this shell's.
///
/// Items live under the core's own service name (`APIKeys.service`) with the provider as the account, as the
/// Mac's keychain items do; the comment a key is bound to (its host, the core's own rule), its ending, its
/// save time and its created/modified stamps ride as attributes. The core asks for
/// attributes often and reads a secret once per process (its `KeyCache`), so the keyring's round trips stay
/// off the keystroke path: these closures are called from the core's request work, never per key.
///
/// When no keyring answers (a session with none, a locked one), every call degrades as the core's
/// `.unavailable` does — nothing is kept, a save fails with the keyring's reason — and a key can still come
/// from the login environment (`APIKeys`' own fallback). Nothing falls back to a plaintext file: a key that
/// can't be kept by the keyring is not kept at all.
extension APIKeys.Keychain {
    public static var secretService: APIKeys.Keychain {
        APIKeys.Keychain(
            kind: .legacy,
            accounts: { SecretService.accounts() },
            attributes: { SecretService.attributes($0) },
            read: { SecretService.read($0) },
            write: { account, key, label, comment, ending, saved in
                SecretService.write(account: account, key: key, label: label, comment: comment,
                                    ending: ending, saved: saved)
            },
            setComment: { account, comment in SecretService.setComment(account, comment) },
            delete: { SecretService.delete($0) },
            message: { SecretService.message(for: $0) },
            listing: { try SecretService.accountsOrThrow() })
    }
}

/// The calls themselves, over `CSecretService`'s fixed signatures. A failure's words are kept for the
/// store's `message` (the core asks for them by the status code, not at the failure) — on the
/// thread that failed, so two providers' saves racing on different threads never report each
/// other's reason.
enum SecretService {
    /// The code every failure here reports; the calling thread's last error holds its words.
    private static let failureCode: Int32 = -2
    private static let lastErrorKey = "allinoneime.secretService.lastError"
    /// Accounts whose latest read found the item there but the keyring
    /// locked. The core's `read` closure can only answer nil, so without
    /// this a locked key reads exactly like no key and the panel says
    /// "add one in the settings" about a key that is saved. The panel
    /// line asks here (`LinuxPanelLine`) and says locked instead.
    /// Cleared by a successful read/write/delete or a missing item:
    /// only the latest word stands.
    private static let lockedAccounts = LockedBox<Set<String>>([])

    static func lockedProviders() -> Set<Provider> {
        lockedAccounts.withLock { accounts in
            Set(accounts.compactMap(Provider.init(rawValue:)))
        }
    }

    private static func markLocked(_ account: String) {
        lockedAccounts.withLock { $0.insert(account) }
    }

    private static func clearLocked(_ account: String) {
        lockedAccounts.withLock { $0.remove(account) }
    }

    static func message(for code: Int32) -> String? {
        guard code == failureCode else { return nil }
        return Thread.current.threadDictionary[lastErrorKey] as? String ?? "The Secret Service failed"
    }

    // MARK: Queries

    static func accounts() -> [String] {
        (try? accountsOrThrow()) ?? []
    }

    /// `accounts`, throwing: a caller that would move keys between stores (`KeySync`, through the core's
    /// `listedAccounts`) must not take a keyring that couldn't be listed for an empty one.
    static func accountsOrThrow() throws -> [String] {
        var joined: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        guard aioime_secret_accounts(APIKeys.service, &joined, &error) == 0, let joined else {
            note(error)
            throw APIKeys.KeychainError(status: failureCode, message: message(for: failureCode))
        }
        defer { aioime_secret_string_free(joined) }
        let text = String(cString: joined)
        // One entry per account, however many items it has (the C side dedupes too; a provider
        // listed twice would be synced and shown twice).
        return text.isEmpty ? [] : Array(Set(text.split(separator: "\n").map(String.init))).sorted()
    }

    static func attributes(_ account: String) -> APIKeys.ItemAttributes? {
        attributesResult(account).attributes
    }

    /// `attributes` with the reason kept: no such item, or the keyring failed. `setComment`
    /// must tell them apart — a failure read as "not there" would report the key gone.
    private static func attributesResult(_ account: String)
        -> (attributes: APIKeys.ItemAttributes?, missing: Bool) {
        var label: UnsafeMutablePointer<CChar>?
        var comment: UnsafeMutablePointer<CChar>?
        var ending: UnsafeMutablePointer<CChar>?
        var saved: UnsafeMutablePointer<CChar>?
        var created: Int64 = -1
        var modified: Int64 = -1
        var error: UnsafeMutablePointer<CChar>?
        let status = aioime_secret_attributes(APIKeys.service, account, &label, &comment, &ending, &saved,
                                              &created, &modified, &error)
        guard status == 0 else {
            note(error)
            return (nil, status == 1)
        }
        note(nil)
        defer {
            aioime_secret_string_free(label)
            aioime_secret_string_free(comment)
            aioime_secret_string_free(ending)
            aioime_secret_string_free(saved)
        }
        return (APIKeys.ItemAttributes(
            created: stamp(created), modified: stamp(modified),
            comment: string(comment), ending: string(ending), label: string(label),
            saved: string(saved).flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) }), false)
    }

    static func read(_ account: String) -> String? {
        readResult(account).secret
    }

    /// `read` with the reason kept, as `attributesResult` keeps it.
    /// Status 2 is the C layer's "there, but locked": remembered in
    /// `lockedAccounts` so the panel can say so instead of "no key".
    private static func readResult(_ account: String)
        -> (secret: String?, missing: Bool, locked: Bool) {
        var secret: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        let status = aioime_secret_read(APIKeys.service, account, &secret, &error)
        guard status == 0, let secret else {
            note(error)
            if status == 2 {
                markLocked(account)
            } else {
                clearLocked(account)
            }
            return (nil, status == 1, status == 2)
        }
        note(nil)
        clearLocked(account)
        defer { aioime_secret_string_free(secret) }
        return (String(cString: secret), false, false)
    }

    // MARK: Changes

    static func write(account: String, key: String, label: String, comment: String, ending: String?,
                      saved: Date?) -> APIKeys.KeychainStatus {
        var error: UnsafeMutablePointer<CChar>?
        // A nil ending/saved is passed as nil, not "": the attribute stays off the item rather
        // than being written empty over what a previous save knew.
        let status = ending.withCStringOrNil { endingPointer in
            saved.map { String(Int($0.timeIntervalSince1970)) }.withCStringOrNil { savedPointer in
                aioime_secret_write(APIKeys.service, account, key, label, comment,
                                    endingPointer, savedPointer, &error)
            }
        }
        note(status == 0 ? nil : error)
        if status == 0 {
            clearLocked(account)
        } else if status == 2 {
            markLocked(account)
        }
        return status == 0 ? .ok : .failed(failureCode)
    }

    static func setComment(_ account: String, _ comment: String) -> APIKeys.KeychainStatus {
        // The whole item is rewritten with the new comment (the write itself stores the
        // replacement before deleting the old item, so a failure keeps the key). Every other
        // field rides across as read — nil stays nil — and a keyring failure is reported as
        // one, never as the key being gone.
        let found = attributesResult(account)
        guard let attributes = found.attributes else {
            return found.missing ? .notFound : .failed(failureCode)
        }
        let read = readResult(account)
        guard let key = read.secret else {
            return read.missing ? .notFound : .failed(failureCode)
        }
        return write(account: account, key: key, label: attributes.label ?? APIKeys.service, comment: comment,
                     ending: attributes.ending, saved: attributes.saved)
    }

    static func delete(_ account: String) -> APIKeys.KeychainStatus {
        var error: UnsafeMutablePointer<CChar>?
        switch aioime_secret_clear(APIKeys.service, account, &error) {
        case 0:
            note(nil)
            clearLocked(account)
            return .ok
        case 1:
            clearLocked(account)
            return .notFound
        default:
            note(error)
            return .failed(failureCode)
        }
    }

    // MARK: Small pieces

    private static func stamp(_ unix: Int64) -> Date? {
        unix >= 0 ? Date(timeIntervalSince1970: TimeInterval(unix)) : nil
    }

    private static func string(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        pointer.map { String(cString: $0) }
    }

    /// Keeps a failure's words for `message(for:)` on this thread, and releases the string;
    /// nil clears them, so a success never leaves an earlier failure's words to be reported.
    private static func note(_ error: UnsafeMutablePointer<CChar>?) {
        guard let error else {
            Thread.current.threadDictionary.removeObject(forKey: lastErrorKey)
            return
        }
        Thread.current.threadDictionary[lastErrorKey] = String(cString: error)
        aioime_secret_string_free(error)
    }
}

extension Optional where Wrapped == String {
    /// The string as a C string for the call, or nil: how an absent attribute is passed.
    fileprivate func withCStringOrNil<T>(_ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let self else { return body(nil) }
        return self.withCString { body($0) }
    }
}
