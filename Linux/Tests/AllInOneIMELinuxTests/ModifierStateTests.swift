import AllInOneIMECore
import Testing

@testable import AllInOneIMELinux

/// A modifier key's own event, as X11 and IBus send it (the state before the event), read as the core reads a
/// `ModifierChange` (the modifiers down after it).
struct ModifierStateTests {
    @Test func aPressCarriesItsOwnModifier() {
        let state = IBusKeyMapping.stateAfterModifierEvent(keyval: 0xFFE1, state: 0)
        #expect(IBusKeyMapping.modifiers(of: state).contains(.shift))
    }

    @Test func aReleaseDropsItsOwnModifier() {
        let pressed = IBusKeyMapping.shiftMask | IBusKeyMapping.releaseMask
        let state = IBusKeyMapping.stateAfterModifierEvent(keyval: 0xFFE2, state: pressed)
        #expect(!IBusKeyMapping.modifiers(of: state).contains(.shift))
        #expect(IBusKeyMapping.isRelease(state))
    }

    @Test func otherHeldModifiersStay() {
        let state = IBusKeyMapping.stateAfterModifierEvent(keyval: 0xFFE3, state: IBusKeyMapping.shiftMask)
        let modifiers = IBusKeyMapping.modifiers(of: state)
        #expect(modifiers.contains(.shift))
        #expect(modifiers.contains(.control))
    }

    @Test func eachModifierKeyMapsToItsBit() {
        #expect(IBusKeyMapping.modifiers(of: IBusKeyMapping.stateAfterModifierEvent(keyval: 0xFFE9, state: 0))
            .contains(.option))
        #expect(IBusKeyMapping.modifiers(of: IBusKeyMapping.stateAfterModifierEvent(keyval: 0xFFEB, state: 0))
            .contains(.command))
    }

    @Test func capsLockAndOtherKeysAreLeftAlone() {
        #expect(IBusKeyMapping.stateAfterModifierEvent(keyval: 0xFFE5, state: 0) == 0)
        #expect(IBusKeyMapping.stateAfterModifierEvent(keyval: 0x61, state: IBusKeyMapping.shiftMask)
            == IBusKeyMapping.shiftMask)
    }
}
