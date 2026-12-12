import AllInOneIMECore
import Foundation

/// What a field owes, settled ahead of the key or modifier change that
/// finds it standing, in the order the user asked: a switch tap tapped
/// while the dictionaries deployed, and a failed schema selection's
/// retries. Settled late, each undid something the user had just done —
/// the owed tap replayed after a second tap and flipped the field back
/// under its first letter, and the retries, one engine invalidation per
/// key, put the field back in its starting input under the next few
/// letters after a Shift tap to English.
extension SessionBridge {
    /// The switch tap owed from deployment, replayed once level one
    /// stands: the switch key pressed and released, as the session
    /// reads a tap, so the field changes language as the user asked
    /// while the dictionaries prepared. Ahead of a modifier change
    /// too, not only an ordinary key: deployment landed and nothing
    /// having shown a switch, a second tap must switch from the
    /// language the owed one left, not be undone by its replay ahead
    /// of the first letter (the notice said English, the letter
    /// composed Chinese).
    func applyLoadingSwitchTapOwed() {
        guard loadingSwitchTapOwed else { return }
        if case .starting = levelOneProvider() { return }
        loadingSwitchTapOwed = false
        loadingShiftPressedAt = nil
        let now = ProcessInfo.processInfo.systemUptime
        let changes: [ModifierChange]
        if loadSettings().switchKey == .capsLock {
            changes = [ModifierChange(key: .capsLock, modifiers: [.capsLock], timestamp: now)]
        } else {
            changes = [
                ModifierChange(key: .modifier(.shift, .left), modifiers: [.shift], timestamp: now),
                ModifierChange(key: .modifier(.shift, .left), modifiers: [], timestamp: now + 0.01),
            ]
        }
        let inputBefore = session.composer.input
        for change in changes {
            let context = LinuxFieldReading.context(forModifiers: change, surrounding: surrounding,
                                                    passwordField: passwordField) {
                session.fieldWants(forModifiers: change, given: $0)
            }
            apply(session.handle(.modifiers(change, context)).outputs)
        }
        recordFieldInputIfReady()
        if session.composer.input != inputBefore {
            showLanguageNoticeIfNeeded()
        }
    }

    /// A failed schema selection's retries (`SchemaSelectionRetry`),
    /// settled in one go ahead of the key or modifier change that
    /// found them owed: each `ensureEngine` is the core taking the
    /// invalidated engine afresh and asking again, bounded by the
    /// retry limit, and the field's input is put back after — the
    /// core answers a fresh engine by returning the field to its
    /// starting input, which spread over keys flipped a field
    /// Shifted to English back to Chinese while its scheme's data
    /// was missing. A redeploy owes a fresh ask (a new generation),
    /// settled the same way at the next key; a deployment still
    /// running settles nothing here, its letters and owed tap being
    /// the loading hold's. Not while composing: the core asks only
    /// with nothing composed, so the retries wait for the composition
    /// to end instead of spinning here.
    func settleSchemaSelectionRetry() {
        guard !session.composer.isComposing else { return }
        let input = session.composer.input
        var asks = 0
        while asks <= SchemaSelectionRetry.retryLimit + 1,
              case .engine(let engine) = levelOneProvider(),
              (engine as? SchemaSelectionRetrying)?.selectionOwed == true {
            asks += 1
            apply(session.ensureEngine())
        }
        // The input the field was in stands, where it is still one of
        // its inputs (a settings change to a single language, applied
        // by the settling's own settings pass, is not undone).
        if asks > 0, session.composer.input != input,
           session.composer.inputs.contains(input) {
            session.composer.setInput(input)
            recordFieldInputIfReady()
        }
    }
}
