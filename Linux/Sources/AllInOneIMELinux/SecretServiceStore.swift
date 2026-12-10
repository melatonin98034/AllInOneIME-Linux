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
/// store's `message` (the core asks for them by the status code, not at the failure).
enum SecretService {
    /// The code every failure here reports; `lastError` holds its words.
    private static let failureCode: Int32 = -2
    private static let lastError = LockedBox<String?>(nil)

    static func message(for code: Int32) -> String? {
        code == failureCode ? (lastError.withLock { $0 } ?? "The Secret Service failed") : nil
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
        return text.isEmpty ? [] : text.split(separator: "\n").map(String.init).sorted()
    }

    static func attributes(_ account: String) -> APIKeys.ItemAttributes? {
        var label: UnsafeMutablePointer<CChar>?
        var comment: UnsafeMutablePointer<CChar>?
        var ending: UnsafeMutablePointer<CChar>?
        var saved: UnsafeMutablePointer<CChar>?
        var created: Int64 = -1
        var modified: Int64 = -1
        var error: UnsafeMutablePointer<CChar>?
        guard aioime_secret_attributes(APIKeys.service, account, &label, &comment, &ending, &saved,
                                       &created, &modified, &error) == 0 else {
            note(error)
            return nil
        }
        defer {
            aioime_secret_string_free(label)
            aioime_secret_string_free(comment)
            aioime_secret_string_free(ending)
            aioime_secret_string_free(saved)
        }
        return APIKeys.ItemAttributes(
            created: stamp(created), modified: stamp(modified),
            comment: string(comment), ending: string(ending), label: string(label),
            saved: string(saved).flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) })
    }

    static func read(_ account: String) -> String? {
        var secret: UnsafeMutablePointer<CChar>?
        var error: UnsafeMutablePointer<CChar>?
        guard aioime_secret_read(APIKeys.service, account, &secret, &error) == 0, let secret else {
            note(error)
            return nil
        }
        defer { aioime_secret_string_free(secret) }
        return String(cString: secret)
    }

    // MARK: Changes

    static func write(account: String, key: String, label: String, comment: String, ending: String?,
                      saved: Date?) -> APIKeys.KeychainStatus {
        var error: UnsafeMutablePointer<CChar>?
        let status = aioime_secret_write(APIKeys.service, account, key, label, comment, ending ?? "",
                                         saved.map { String(Int($0.timeIntervalSince1970)) } ?? "", &error)
        if status != 0 { note(error) }
        return status == 0 ? .ok : .failed(failureCode)
    }

    static func setComment(_ account: String, _ comment: String) -> APIKeys.KeychainStatus {
        guard let attributes = attributes(account), let key = read(account) else { return .notFound }
        return write(account: account, key: key, label: attributes.label ?? APIKeys.service, comment: comment,
                     ending: attributes.ending, saved: attributes.saved)
    }

    static func delete(_ account: String) -> APIKeys.KeychainStatus {
        var error: UnsafeMutablePointer<CChar>?
        switch aioime_secret_clear(APIKeys.service, account, &error) {
        case 0: return .ok
        case 1: return .notFound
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

    /// Keeps a failure's words for `message(for:)`, and releases the string.
    private static func note(_ error: UnsafeMutablePointer<CChar>?) {
        guard let error else { return }
        lastError.withLock { $0 = String(cString: error) }
        aioime_secret_string_free(error)
    }
}
