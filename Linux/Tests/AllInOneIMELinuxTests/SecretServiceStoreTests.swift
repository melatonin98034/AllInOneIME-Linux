import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The Secret Service store against the desktop's real keyring. These tests keep nothing and read nothing of
/// the user's: a throwaway account, an obviously fake key, removed at the end. With no `secret-tool`, or no
/// keyring answering on the session bus (a headless CI box), they stand down — the desktop acceptance is where
/// the store is exercised for real, and it says so there.
@Suite(.serialized) struct SecretServiceStoreTests {  // one shared keyring: no parallel probes
    private static let account = "allinoneime-test-only"
    private static let apiAccount = "allinoneime-test-only-api"
    private static let fakeKey = "sk-EXAMPLE-not-a-real-key"

    /// A keyring that answers: the tool is installed and a write goes through. (Probing with a write of the
    /// caller's own throwaway account, removed at once: a search alone also answers on a locked keyring.
    /// Each test probes and works under its own account — the suite's tests run in parallel, and one test's
    /// cleanup must never remove another's item.)
    private func keyringAnswers(account: String) -> Bool {
        let store = APIKeys.Keychain.secretService
        let status = store.write(account, Self.fakeKey, "AllInOneIME test", "", nil, nil)
        if status == .ok { _ = store.delete(account) }
        return status == .ok
    }

    @Test func aKeyRoundTripsWithItsHostBinding() {
        guard keyringAnswers(account: Self.account) else { return }
        let store = APIKeys.Keychain.secretService
        defer { _ = store.delete(Self.account) }
        #expect(store.write(Self.account, Self.fakeKey, "AllInOneIME test", "127.0.0.1", nil, nil) == .ok)
        #expect(store.read(Self.account) == Self.fakeKey)
        #expect(store.accounts().contains(Self.account))
        let attributes = store.attributes(Self.account)
        #expect(attributes?.comment == "127.0.0.1")  // the host the key is bound to rides along
        #expect(attributes?.created != nil && attributes?.modified != nil)
        // A comment set on its own (the core binding a key to the first host it goes to) keeps the key.
        #expect(store.setComment(Self.account, "example.com") == .ok)
        #expect(store.attributes(Self.account)?.comment == "example.com")
        #expect(store.read(Self.account) == Self.fakeKey)
        #expect(store.delete(Self.account) == .ok)
        #expect(store.read(Self.account) == nil)
        #expect(store.delete(Self.account) == .notFound)
    }

    @Test func overwritingKeepsOneItemAndAbsentAttributesStayAbsent() {
        let account = "allinoneime-test-only-overwrite"
        guard keyringAnswers(account: account) else { return }
        let store = APIKeys.Keychain.secretService
        defer { _ = store.delete(account) }
        #expect(store.write(account, Self.fakeKey, "AllInOneIME test", "127.0.0.1", nil, nil) == .ok)
        // Absent is not empty: no ending/saved was written, so none is read back.
        #expect(store.attributes(account)?.ending == nil)
        #expect(store.attributes(account)?.saved == nil)
        // The replacement is stored before the old item is deleted; either way the account
        // ends with the new key, listed once.
        #expect(store.write(account, Self.fakeKey + "2", "AllInOneIME test", "example.com",
                            "…2", Date(timeIntervalSince1970: 1_700_000_000)) == .ok)
        #expect(store.read(account) == Self.fakeKey + "2")
        #expect(store.accounts().filter { $0 == account }.count == 1)
        // setComment rewrites the item: the key, ending and saved ride across.
        #expect(store.setComment(account, "other.example") == .ok)
        #expect(store.read(account) == Self.fakeKey + "2")
        #expect(store.attributes(account)?.comment == "other.example")
        #expect(store.attributes(account)?.ending == "…2")
        #expect(store.attributes(account)?.saved == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func sameSecondRewritesKeepTheKey() {
        // The regression: `modified` is second-granular, so a rewrite inside one
        // second with every attribute identical used to replace the old item in
        // place and then delete it as "the old item" — success reported, key gone.
        // Rapid identical rewrites (and setComment to the same comment, which
        // rewrites the whole item) must keep the key every time.
        let account = "allinoneime-test-only-same-second"
        guard keyringAnswers(account: account) else { return }
        let store = APIKeys.Keychain.secretService
        defer { _ = store.delete(account) }
        for round in 0..<8 {
            #expect(store.write(account, Self.fakeKey, "AllInOneIME test", "example.com",
                                nil, nil) == .ok, "round \(round)")
            #expect(store.read(account) == Self.fakeKey, "round \(round)")
            #expect(store.setComment(account, "example.com") == .ok, "round \(round)")
            #expect(store.read(account) == Self.fakeKey, "round \(round)")
            #expect(store.accounts().filter { $0 == account }.count == 1, "round \(round)")
        }
    }

    @Test func apiKeysKeepsAndLoadsThroughTheStore() {
        guard keyringAnswers(account: Self.apiAccount) else { return }
        Platform.$override.withValue(.linux) {
            defer { try? APIKeys.remove(account: Self.apiAccount) }
            // Saved under a test account, not a provider's: the user's real keys are never in a test's reach.
            try? APIKeys.save(Self.fakeKey, account: Self.apiAccount, label: "AllInOneIME test", host: "127.0.0.1")
            #expect(APIKeys.load(account: Self.apiAccount, variables: []) == Self.fakeKey)
            #expect(APIKeys.source(account: Self.apiAccount, variables: []) == .keychain)
        }
    }
}
