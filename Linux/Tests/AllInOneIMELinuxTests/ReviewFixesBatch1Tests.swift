import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The first review batch's regressions (C glue and field state): a field's telling never crosses
/// into the next field, a password or untold field's text is never read, a closed bridge answers
/// nothing, and the keypad, AltGr and dead keys map as the keys they are. The C side's halves
/// (the wake's reference, the X11 checks) have no headless harness; they are compile-checked and
/// their Swift counterparts are what is pinned here.
@Suite struct ReviewFixesBatch1Tests {
    private func makeBridge(client: RecordingIBusClient) -> SessionBridge {
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            return config
        }
        services.unwrittenRemovals = { [] }
        services.removeCandidate = { _ in }
        services.learnEnglishWord = { _ in }
        let bridge = SessionBridge(client: client, services: services)
        bridge.onWake = { bridge.pump() }
        return bridge
    }

    private func press(_ bridge: SessionBridge, _ keyval: UInt32, _ typed: String) -> Bool {
        bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
    }

    private func type(_ bridge: SessionBridge, _ text: String) {
        for character in text {
            _ = press(bridge, UInt32(character.unicodeScalars.first?.value ?? 0), String(character))
        }
    }

    // MARK: Stale field state

    @Test func aFieldsTellingDoesNotCrossIntoTheNextField() {
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)  // "world" selected
        let bridge = makeBridge(client: client)
        bridge.contentTypeChanged(purpose: 0)
        bridge.focusIn()
        bridge.surroundingTextChanged(client.surrounding)
        bridge.focusOut()

        // The next field tells nothing of itself: no selection is read from the last field's
        // telling, and the field is unknown, not the ordinary field before it.
        bridge.focusIn()
        type(bridge, "@")
        #expect(bridge.session.composer.selection == nil)
    }

    @Test func aPasswordFieldsTellingDoesNotMakeTheNextFieldOrdinaryOrRead() {
        let client = RecordingIBusClient()
        client.setField("secret", cursor: 6, anchor: 0)
        let bridge = makeBridge(client: client)
        bridge.contentTypeChanged(purpose: 8)  // PASSWORD, set before the focus as GTK sets it
        bridge.focusIn()
        bridge.surroundingTextChanged(client.surrounding)
        bridge.focusOut()

        // A new field, told ordinary before its focus, with no surrounding text told: the password
        // field's text is not sitting there to be read as its selection.
        bridge.contentTypeChanged(purpose: 0)
        bridge.focusIn()
        type(bridge, "@")
        #expect(bridge.session.composer.selection == nil)
    }

    @Test func resetKeepsTheSameFieldsTelling() {
        let client = RecordingIBusClient()
        client.setField("hello world", cursor: 11, anchor: 6)
        let bridge = makeBridge(client: client)
        bridge.contentTypeChanged(purpose: 0)
        bridge.focusIn()
        bridge.surroundingTextChanged(client.surrounding)
        bridge.reset()
        // PR #1 [5/6]: a reset in the same focused field keeps its telling — IBus only
        // re-sends surrounding text/content type when they change, so dropping them here
        // lost the selection until the next edit. The selection is still read.
        bridge.contentTypeChanged(purpose: 0)
        type(bridge, "@")
        #expect(bridge.session.composer.selection?.text == "world")
    }

    @Test func anAfterKeyCommitDoesNotLandInTheNextField() {
        // `commitAfterKey` is the terminal path: leaving the "@" list with an arrow puts the "@"
        // in once the key is done. Queued for one field, it must not land in the next.
        let client = RecordingIBusClient()
        let bridge = makeBridge(client: client)
        bridge.focusIn()
        bridge.session.composer.appTakesKeysAfterInsert = false
        type(bridge, "@")
        _ = press(bridge, 0xFF53, "")  // Right: leaves the list, "@" queued after the key
        #expect(client.commits.isEmpty)
        bridge.focusOut()
        bridge.focusIn()
        bridge.flushAfterKey()
        #expect(client.commits.isEmpty)

        // The same queue, flushed in its own field, goes in.
        let sameClient = RecordingIBusClient()
        let sameBridge = makeBridge(client: sameClient)
        sameBridge.focusIn()
        sameBridge.session.composer.appTakesKeysAfterInsert = false
        type(sameBridge, "@")
        _ = press(sameBridge, 0xFF53, "")
        sameBridge.flushAfterKey()
        #expect(sameClient.commits == ["@"])
    }

    // MARK: The password gate

    @Test func aPasswordOrUntoldFieldsTextIsNeverRead() {
        let surrounding = SurroundingText(text: "hello world", cursor: 11, anchor: 6)
        // Told a password field: nothing is read, whatever the client told.
        var password = FieldContext()
        LinuxFieldReading.read([.secure, .passwordField, .selectedRange, .selection, .beforeCaret, .text],
                               surrounding: surrounding, passwordField: true, into: &password)
        #expect(password.selection == nil)
        #expect(password.selectedRange == nil)
        #expect(password.text == nil)
        #expect(password.passwordFieldUnknown == false)
        // Never told a content type, but the client tells its text (the ordinary
        // GTK field): the selection the user made is read, the text around the
        // caret is not — that still needs a field told ordinary (round 19).
        var untold = FieldContext()
        LinuxFieldReading.read([.secure, .passwordField, .selectedRange, .selection, .beforeCaret, .text],
                               surrounding: surrounding, passwordField: nil, into: &untold)
        #expect(untold.selection?.text == "world")
        #expect(untold.selectedRange == 6..<11)
        #expect(untold.text == nil)
        #expect(untold.passwordFieldUnknown == false)
        for passwordField: Bool? in [true, nil] {
            let afterPause = LinuxFieldReading.contextAfterPause(id: 1, surrounding: surrounding,
                                                                 passwordField: passwordField)
            #expect(afterPause.text == nil)
            #expect(afterPause.selectedRange == nil)
        }
        // A field told ordinary reads as before.
        var context = FieldContext()
        LinuxFieldReading.read([.selection, .text], surrounding: surrounding, passwordField: false,
                               into: &context)
        #expect(context.selection?.text == "world")
        #expect(context.text != nil)
    }

    // MARK: Closed bridge

    @Test func aClosedBridgeAnswersNothingAndDropsItsWake() {
        let client = RecordingIBusClient()
        let bridge = makeBridge(client: client)
        bridge.focusIn()
        type(bridge, "nihao")
        bridge.close()
        bridge.close()  // idempotent
        #expect(bridge.onWake == nil)
        #expect(!press(bridge, 0x20, " "))
        bridge.flushAfterKey()
        bridge.pump()
        bridge.focusIn()
        #expect(!press(bridge, 0x61, "a"))
        #expect(client.commits.isEmpty)
    }

    // MARK: Surrounding bounds and limits

    @Test func surroundingPositionsAreClampedToTheText() {
        let surrounding = SurroundingText(text: "abc", cursor: 99, anchor: -5)
        #expect(surrounding.cursor == 3)
        #expect(surrounding.anchor == 0)
        #expect(surrounding.selectionRange == 0..<3)
        var edited = surrounding
        edited.cursor = -1
        #expect(edited.cursor == 0)
        edited.text = "a"
        #expect(edited.anchor == 0)
    }

    @Test func fieldTextLimitsCountUTF16Units() {
        // Each 👍 is two UTF-16 units: a limit of 4 takes two of them, not four graphemes.
        let surrounding = SurroundingText(text: "👍👍👍👍x👍👍👍👍", cursor: 4, anchor: 4)
        let field = LinuxFieldReading.fieldText(surrounding, before: 4, after: 4)
        #expect(field?.before == "👍👍")
        #expect(field?.after == "x👍")  // x (1) + 👍 (2) = 3 units; the next 👍 would cross 4
        let none = LinuxFieldReading.fieldText(surrounding, before: -1, after: 0)
        #expect(none?.before == "")
        #expect(none?.after == "")
    }

    // MARK: Key mapping

    @Test func keypadDigitsAndOperatorsTypeThemselves() {
        let one = IBusKeyMapping.keyEvent(keyval: 0xFFB1, keycode: 0, state: 0, characters: "")
        #expect(one.key == .character)
        #expect(one.characters == "1")
        #expect(one.usage == 89)
        let plus = IBusKeyMapping.keyEvent(keyval: 0xFFAB, keycode: 0, state: 0, characters: "")
        #expect(plus.characters == "+")
        // What the C side read wins where it has a reading (a layout's decimal separator).
        let decimal = IBusKeyMapping.keyEvent(keyval: 0xFFAE, keycode: 0, state: 0, characters: ",")
        #expect(decimal.characters == ",")
        #expect(IBusKeyMapping.specialKey(of: 0xFF96) == .arrow(.left))   // KP_Left
        #expect(IBusKeyMapping.specialKey(of: 0xFF9F) == .forwardDelete)  // KP_Delete
        #expect(IBusKeyMapping.keyEvent(keyval: 0xFF80, keycode: 0, state: 0, characters: "").key == .space)
    }

    @Test func altGrDeadKeysAndMetaMapAsThemselves() {
        #expect(IBusKeyMapping.isAltGr(0xFE03))        // ISO_Level3_Shift
        #expect(IBusKeyMapping.modifierKey(of: 0xFE03) == nil)
        #expect(IBusKeyMapping.modifiers(of: IBusKeyMapping.mod5Mask).isEmpty)
        #expect(IBusKeyMapping.isDeadKey(0xFE51))      // dead_acute
        #expect(IBusKeyMapping.isDeadKey(0xFF20))      // Multi_key
        #expect(!IBusKeyMapping.isDeadKey(0x61))
        #expect(IBusKeyMapping.modifierKey(of: 0xFFE7) == .modifier(.command, .left))   // Meta_L
        #expect(IBusKeyMapping.modifierKey(of: 0xFFE5) == .capsLock)
    }

    @Test func deadKeysAndAltGrAreLeftToTheApplication() {
        let client = RecordingIBusClient()
        let bridge = makeBridge(client: client)
        bridge.focusIn()
        #expect(!press(bridge, 0xFE51, ""))   // dead_acute: the client's compose starts
        #expect(!press(bridge, 0xFE03, ""))   // AltGr: levels the next key
        #expect(client.commits.isEmpty)
        #expect(client.preedit?.visible != true)
    }

    // MARK: Int32 clamping at the C boundary

    @Test func cBoundaryValuesClampInsteadOfTrapping() {
        // C function pointers capture nothing, so what they were handed is kept in statics.
        enum Captured {
            nonisolated(unsafe) static var cursor: Int32 = 0
            nonisolated(unsafe) static var offset: Int32 = 0
            nonisolated(unsafe) static var count: Int32 = 0
            nonisolated(unsafe) static var highlighted: Int32 = 0
            nonisolated(unsafe) static var horizontal: Int32 = 0
        }
        let callbacks = AioimeCallbacks(
            userdata: nil,
            commit: { _, _ in },
            preedit: { _, _, value, _, _ in Captured.cursor = value },
            candidates: { _, _, _, _, value, _, horizontal in Captured.highlighted = value; Captured.horizontal = horizontal },
            auxiliary: { _, _, _ in },
            deleteSurrounding: { _, value, amount in Captured.offset = value; Captured.count = amount },
            wake: { _ in })
        let client = CBridgeClient(callbacks: callbacks)
        client.updatePreedit("x", cursor: Int.max, visible: true)
        #expect(Captured.cursor == Int32.max)
        client.deleteSurroundingText(offset: Int.min, count: Int.max)
        #expect(Captured.offset == Int32.min)
        #expect(Captured.count == Int32.max)
        client.updateCandidates([(text: "a", comment: "")], highlighted: Int.max, visible: true, horizontal: true)
        #expect(Captured.highlighted == Int32.max)
        #expect(Captured.horizontal == 1)
    }
}
