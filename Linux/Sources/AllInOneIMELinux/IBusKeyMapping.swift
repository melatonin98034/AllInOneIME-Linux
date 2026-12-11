import AllInOneIMECore
import Foundation

/// IBus's key events as the core's (`KeyEvent`, `ModifierChange`): the counterpart of the Mac's `MacKeyCodes` and the
/// `NSEvent` reading in `AllInOneIMEInputController`.
///
/// IBus hands an engine a keyval (an X11 keysym, the same numbers `RimeKey` uses), a hardware keycode and a state
/// mask (the X11/GDK modifier masks, the same bits as `RimeKey`'s masks). What a key types comes with it from the C
/// side (`ibus_keyval_to_unicode`), as `NSEvent.characters` does on the Mac. The usage is the key's USB HID usage
/// where the table below knows it, else 0 (unknown, which the core allows): IBus's keycode is an X11 code, not a
/// usage, and no table from one to the other is complete — the keys the core tells apart by usage (the modifiers by
/// side, the arrows, the function keys) are the ones listed.
public enum IBusKeyMapping {
    // The state mask's bits (IBus's, which are GDK's, which are X11's).
    public static let shiftMask: UInt32 = 1 << 0
    public static let lockMask: UInt32 = 1 << 1
    public static let controlMask: UInt32 = 1 << 2
    public static let mod1Mask: UInt32 = 1 << 3
    /// X11 Mod4, where Super sits in the modifier map: XIM clients report Super+key with this bit
    /// and never the GDK super bit below, so without it a Super chord in those apps reached the
    /// session as a plain character.
    public static let mod4Mask: UInt32 = 1 << 6
    public static let superMask: UInt32 = 1 << 26
    public static let metaMask: UInt32 = 1 << 28
    public static let releaseMask: UInt32 = 1 << 30
    /// AltGr's level (X11 Mod5): not a core modifier — the key it levels types its third-level
    /// character, which the C side already read, and mapping the level to Option would make every
    /// AltGr chord an Option shortcut and a tap of AltGr the action key.
    public static let mod5Mask: UInt32 = 1 << 7

    /// The core's modifiers in a state mask. The mask says nothing of sides; a modifier key's own event does
    /// (`modifierKey`).
    public static func modifiers(of state: UInt32) -> Modifiers {
        var modifiers: Modifiers = []
        if state & shiftMask != 0 { modifiers.insert(.shift) }
        if state & controlMask != 0 { modifiers.insert(.control) }
        if state & mod1Mask != 0 { modifiers.insert(.option) }
        if state & (superMask | metaMask | mod4Mask) != 0 { modifiers.insert(.command) }
        if state & lockMask != 0 { modifiers.insert(.capsLock) }
        return modifiers
    }

    /// The state mask as it stands *after* a modifier key's own event. X11, GDK and IBus hand an event the
    /// modifiers held before it: a Shift press arrives without ShiftMask and its release with it. The core reads a
    /// `ModifierChange`'s modifiers as those down now (the Mac's flagsChanged meaning: a Shift press carries
    /// `.shift`, its release does not), so the key's own bit is set on its press and cleared on its release here.
    /// Caps Lock is left as the state says: its bit is a lock, not a key held. Any other keyval: the state as is.
    public static func stateAfterModifierEvent(keyval: UInt32, state: UInt32) -> UInt32 {
        let bit: UInt32
        switch keyval {
        case 0xFFE1, 0xFFE2: bit = shiftMask
        case 0xFFE3, 0xFFE4: bit = controlMask
        case 0xFFE9, 0xFFEA: bit = mod1Mask
        case 0xFFE7, 0xFFE8: bit = metaMask
        case 0xFFEB, 0xFFEC, 0xFFED, 0xFFEE: bit = superMask
        default: return state
        }
        if isRelease(state) {
            // A Super release clears every bit Super can arrive by (the GDK super/meta bits and
            // XIM's Mod4): clearing only its own left `.command` standing in the change where the
            // client had reported the chord by Mod4.
            let cleared = (keyval == 0xFFEB || keyval == 0xFFEC || keyval == 0xFFED || keyval == 0xFFEE)
                ? bit | metaMask | mod4Mask : bit
            return state & ~cleared
        }
        return state | bit
    }

    /// The key a keyval names, where it isn't one that types text: nil for those (they are `.character`, or `.space`).
    /// The keypad's navigation keys (NumLock off) are the keys they sit on, as the Mac's keypad keys are
    /// told apart by usage and act as their navigation names.
    public static func specialKey(of keyval: UInt32) -> Key? {
        switch keyval {
        case 0xFF0D: return .enter
        case 0xFF8D: return .keypadEnter
        case 0xFF09, 0xFE20, 0xFF89: return .tab          // Tab, ISO_Left_Tab, KP_Tab
        case 0xFF08: return .backspace
        case 0xFFFF, 0xFF9F: return .forwardDelete        // Delete, KP_Delete
        case 0xFF1B: return .escape
        case 0xFF51, 0xFF96: return .arrow(.left)         // Left, KP_Left
        case 0xFF52, 0xFF97: return .arrow(.up)           // Up, KP_Up
        case 0xFF53, 0xFF98: return .arrow(.right)        // Right, KP_Right
        case 0xFF54, 0xFF99: return .arrow(.down)         // Down, KP_Down
        case 0xFF50, 0xFF95: return .home                 // Home, KP_Home
        case 0xFF57, 0xFF9C: return .end                  // End, KP_End
        case 0xFF55, 0xFF9A: return .pageUp               // Prior, KP_Prior
        case 0xFF56, 0xFF9B: return .pageDown             // Next, KP_Next
        case 0xFF63, 0xFF9E: return .insert               // Insert, KP_Insert
        case 0xFF91...0xFF94: return .f(Int(keyval - 0xFF91) + 1)  // KP_F1–KP_F4
        case 0xFFBE...0xFFD5: return .f(Int(keyval - 0xFFBE) + 1)
        default: return nil
        }
    }

    /// Whether a keyval is a dead key (`dead_acute` and its kin, and the compose key `Multi_key`):
    /// it types nothing itself and starts the client's compose sequence, which is the client's to
    /// finish — the bridge leaves it to the application instead of swallowing it as an empty
    /// character, so `dead_acute` then `e` still makes `é` where the client composes.
    public static func isDeadKey(_ keyval: UInt32) -> Bool {
        (0xFE50...0xFE6F).contains(keyval) || (0xFE80...0xFE8C).contains(keyval) || keyval == 0xFF20
    }

    /// Whether a keyval is AltGr (`ISO_Level3_Shift` and its latch/lock, `Mode_switch`, the level-5
    /// shifts): a level shift, not a core modifier (see `mod5Mask`). The bridge leaves it to the
    /// application; the character it levels arrives with its own key, already levelled.
    public static func isAltGr(_ keyval: UInt32) -> Bool {
        switch keyval {
        case 0xFE03, 0xFE04, 0xFE05, 0xFE11, 0xFE12, 0xFE13, 0xFF7E: return true
        default: return false
        }
    }

    /// The key of a modifier key's own keyval, with its side; nil for any other key.
    public static func modifierKey(of keyval: UInt32) -> Key? {
        switch keyval {
        case 0xFFE1: return .modifier(.shift, .left)
        case 0xFFE2: return .modifier(.shift, .right)
        case 0xFFE3: return .modifier(.control, .left)
        case 0xFFE4: return .modifier(.control, .right)
        case 0xFFE9: return .modifier(.option, .left)
        case 0xFFEA: return .modifier(.option, .right)
        case 0xFFEB, 0xFFE7, 0xFFED: return .modifier(.command, .left)   // Super, Meta, Hyper
        case 0xFFEC, 0xFFE8, 0xFFEE: return .modifier(.command, .right)
        case 0xFFE5: return .capsLock
        default: return nil
        }
    }

    /// The USB HID usage (page 7) of a keyval, where the table knows it; 0 where it doesn't.
    public static func usage(of keyval: UInt32) -> UInt16 {
        switch keyval {
        case 0x61...0x7A: return UInt16(4 + keyval - 0x61)          // a–z
        case 0x41...0x5A: return UInt16(4 + keyval - 0x41)          // A–Z, the same keys
        case 0x31...0x39: return UInt16(30 + keyval - 0x31)         // 1–9
        case 0x30: return 39                                        // 0
        case 0xFFBE...0xFFC9: return UInt16(58 + keyval - 0xFFBE)   // F1–F12
        case 0x20: return 44
        case 0xFF0D: return 40
        case 0xFF8D: return 88
        case 0xFF1B: return 41
        case 0xFF08: return 42
        case 0xFF09, 0xFE20: return 43
        case 0x2D: return 45
        case 0x3D: return 46
        case 0x5B: return 47
        case 0x5D: return 48
        case 0x5C: return 49
        case 0x3B: return 51
        case 0x27: return 52
        case 0x60: return 53
        case 0x2C: return 54
        case 0x2E: return 55
        case 0x2F: return 56
        case 0xFFE5: return 57
        case 0xFF63: return 73
        case 0xFF50: return 74
        case 0xFF55: return 75
        case 0xFFFF: return 76
        case 0xFF57: return 77
        case 0xFF56: return 78
        case 0xFF53: return 79
        case 0xFF51: return 80
        case 0xFF54: return 81
        case 0xFF52: return 82
        case 0xFFE3: return 224
        case 0xFFE1: return 225
        case 0xFFE9: return 226
        case 0xFFEB, 0xFFE7, 0xFFED: return 227
        case 0xFFE4: return 228
        case 0xFFE2: return 229
        case 0xFFEA: return 230
        case 0xFFEC, 0xFFE8, 0xFFEE: return 231
        // The keypad (HID page 7, 84–99): a navigation name and the digit on the same key share
        // the usage, as they share the key.
        case 0xFFAF: return 84                                      // KP_Divide
        case 0xFFAA: return 85                                      // KP_Multiply
        case 0xFFAD: return 86                                      // KP_Subtract
        case 0xFFAB: return 87                                      // KP_Add
        case 0xFFB1, 0xFF9C: return 89                              // KP_1, KP_End
        case 0xFFB2, 0xFF99: return 90                              // KP_2, KP_Down
        case 0xFFB3, 0xFF9B: return 91                              // KP_3, KP_Next
        case 0xFFB4, 0xFF96: return 92                              // KP_4, KP_Left
        case 0xFFB5, 0xFF9D: return 93                              // KP_5, KP_Begin
        case 0xFFB6, 0xFF98: return 94                              // KP_6, KP_Right
        case 0xFFB7, 0xFF95: return 95                              // KP_7, KP_Home
        case 0xFFB8, 0xFF97: return 96                              // KP_8, KP_Up
        case 0xFFB9, 0xFF9A: return 97                              // KP_9, KP_Prior
        case 0xFFB0, 0xFF9E: return 98                              // KP_0, KP_Insert
        case 0xFFAE, 0xFF9F: return 99                              // KP_Decimal, KP_Delete
        case 0xFFBD: return 103                                     // KP_Equal
        case 0xFF80: return 44                                      // KP_Space, the space bar's usage
        case 0xFF89: return 43                                      // KP_Tab
        default: return 0
        }
    }

    /// What a special key types, as the Mac's events have it (Return "\r", Tab "\t", Delete "\u{7F}", Escape
    /// "\u{1B}"); a key that types text types what the C side read for it.
    private static func characters(of keyval: UInt32, typed: String) -> String {
        switch keyval {
        case 0xFF0D, 0xFF8D: return "\r"
        case 0xFF09, 0xFE20, 0xFF89: return "\t"
        case 0xFF08: return "\u{7F}"
        case 0xFF1B: return "\u{1B}"
        case 0xFF80: return " "                                     // KP_Space
        // The keypad's digits and operators type themselves. The C side's reading is taken where
        // it has one (a layout's decimal separator is its own); where it has none — not every
        // stack's `ibus_keyval_to_unicode` knows the keypad — the key's own character stands, so
        // a keypad digit is never an empty character the session swallows.
        case 0xFFB0...0xFFB9: return typed.isEmpty ? String(keyval - 0xFFB0) : typed
        case 0xFFAA: return typed.isEmpty ? "*" : typed             // KP_Multiply
        case 0xFFAB: return typed.isEmpty ? "+" : typed             // KP_Add
        case 0xFFAC: return typed.isEmpty ? "," : typed             // KP_Separator
        case 0xFFAD: return typed.isEmpty ? "-" : typed             // KP_Subtract
        case 0xFFAE: return typed.isEmpty ? "." : typed             // KP_Decimal
        case 0xFFAF: return typed.isEmpty ? "/" : typed             // KP_Divide
        case 0xFFBD: return typed.isEmpty ? "=" : typed             // KP_Equal
        default: return typed
        }
    }

    /// A key-down as the core takes it. `characters` is what the key types (the C side's
    /// `ibus_keyval_to_unicode`); `keycode` is IBus's hardware code, kept only for the log — the core goes by the
    /// key and the usage, as it does on the Mac.
    public static func keyEvent(keyval: UInt32, keycode: UInt32, state: UInt32, characters typed: String) -> KeyEvent {
        _ = keycode
        let key = modifierKey(of: keyval) ?? specialKey(of: keyval)
            ?? (keyval == 0x20 || keyval == 0xFF80 ? .space : .character)
        let text = characters(of: keyval, typed: typed)
        return KeyEvent(key: key, usage: usage(of: keyval), characters: text,
                        modifiers: modifiers(of: state))
    }

    /// Whether the event is a key going up (the session is told of key-downs; a modifier's going up is a
    /// `ModifierChange`, as the Mac tells it).
    public static func isRelease(_ state: UInt32) -> Bool { state & releaseMask != 0 }
}
