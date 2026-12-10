import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The Secret Service store against the desktop's real keyring. These tests keep nothing and read nothing of
/// the user's: a throwaway account, an obviously fake key, removed at the end. With no `secret-tool`, or no
/// keyring answering on the session bus (a headless CI box), they stand down — the desktop acceptance is where
/// the store is exercised for real, and it says so there.
@Suite struct SecretServiceStoreTests {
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
