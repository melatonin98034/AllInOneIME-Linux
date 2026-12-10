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
    public static let superMask: UInt32 = 1 << 26
    public static let metaMask: UInt32 = 1 << 28
    public static let releaseMask: UInt32 = 1 << 30

    /// The core's modifiers in a state mask. The mask says nothing of sides; a modifier key's own event does
    /// (`modifierKey`).
    public static func modifiers(of state: UInt32) -> Modifiers {
        var modifiers: Modifiers = []
        if state & shiftMask != 0 { modifiers.insert(.shift) }
        if state & controlMask != 0 { modifiers.insert(.control) }
        if state & mod1Mask != 0 { modifiers.insert(.option) }
        if state & (superMask | metaMask) != 0 { modifiers.insert(.command) }
        if state & lockMask != 0 { modifiers.insert(.capsLock) }
        return modifiers
    }

    /// The key a keyval names, where it isn't one that types text: nil for those (they are `.character`, or `.space`).
    public static func specialKey(of keyval: UInt32) -> Key? {
        switch keyval {
        case 0xFF0D: return .enter
        case 0xFF8D: return .keypadEnter
        case 0xFF09, 0xFE20: return .tab
        case 0xFF08: return .backspace
        case 0xFFFF: return .forwardDelete
        case 0xFF1B: return .escape
        case 0xFF51: return .arrow(.left)
        case 0xFF52: return .arrow(.up)
        case 0xFF53: return .arrow(.right)
        case 0xFF54: return .arrow(.down)
        case 0xFF50: return .home
        case 0xFF57: return .end
        case 0xFF55: return .pageUp
        case 0xFF56: return .pageDown
        case 0xFF63: return .insert
        case 0xFFBE...0xFFD5: return .f(Int(keyval - 0xFFBE) + 1)
        default: return nil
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
        case 0xFFEB: return .modifier(.command, .left)
        case 0xFFEC: return .modifier(.command, .right)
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
        case 0xFFEB: return 227
        case 0xFFE4: return 228
        case 0xFFE2: return 229
        case 0xFFEA: return 230
        case 0xFFEC: return 231
        default: return 0
        }
    }

    /// What a special key types, as the Mac's events have it (Return "\r", Tab "\t", Delete "\u{7F}", Escape
    /// "\u{1B}"); a key that types text types what the C side read for it.
    private static func characters(of keyval: UInt32, typed: String) -> String {
        switch keyval {
        case 0xFF0D, 0xFF8D: return "\r"
        case 0xFF09, 0xFE20: return "\t"
        case 0xFF08: return "\u{7F}"
        case 0xFF1B: return "\u{1B}"
        default: return typed
        }
    }

    /// A key-down as the core takes it. `characters` is what the key types (the C side's
    /// `ibus_keyval_to_unicode`); `keycode` is IBus's hardware code, kept only for the log — the core goes by the
    /// key and the usage, as it does on the Mac.
    public static func keyEvent(keyval: UInt32, keycode: UInt32, state: UInt32, characters typed: String) -> KeyEvent {
        _ = keycode
        let key = modifierKey(of: keyval) ?? specialKey(of: keyval) ?? (keyval == 0x20 ? .space : .character)
        let text = characters(of: keyval, typed: typed)
        return KeyEvent(key: key, usage: usage(of: keyval), characters: text,
                        modifiers: modifiers(of: state))
    }

    /// Whether the event is a key going up (the session is told of key-downs; a modifier's going up is a
    /// `ModifierChange`, as the Mac tells it).
    public static func isRelease(_ state: UInt32) -> Bool { state & releaseMask != 0 }
}
