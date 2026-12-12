import AllInOneIMECore
import Foundation

/// The field's own text around the caret, as IBus tells it (`IBusEngine::set-surrounding-text`): the text
/// the client gives (a window around the caret — for an entry, usually all of it), and where the caret and
/// the selection's anchor are in it. Positions are in characters as IBus counts them (Unicode scalars);
/// what the core's `FieldContext` and `SessionOutput.replace` speak is UTF-16 offsets in the same text, and
/// the conversions live here, so the two never mix. A client that gives no surrounding text (an X11 app
/// through the XIM bridge, a client without the capability) tells none: every read below then answers as
/// the Mac's does for a field that reads nothing back — the part counts as read, and says nothing.
public struct SurroundingText: Equatable, Sendable {
    public var text: String {
        didSet {
            cursor = Self.clamped(cursor, in: text)
            anchor = Self.clamped(anchor, in: text)
        }
    }
    /// The caret's position in `text`, in characters (Unicode scalars), kept inside the text.
    public var cursor: Int { didSet { cursor = Self.clamped(cursor, in: text) } }
    /// The selection anchor's position in `text`, in characters: the selection is between it and the caret
    /// (the two are equal when nothing is selected). Kept inside the text, as the caret is.
    public var anchor: Int { didSet { anchor = Self.clamped(anchor, in: text) } }

    private static func clamped(_ position: Int, in text: String) -> Int {
        min(max(position, 0), text.unicodeScalars.count)
    }

    public init(text: String, cursor: Int, anchor: Int) {
        self.text = text
        // The client's word, clamped to the text it came with: a cursor or anchor outside it (a buggy
        // client, a telling that raced an edit) names no position, and every reader below goes by
        // these — left unclamped, a selection range could run past the text or below zero.
        self.cursor = Self.clamped(cursor, in: text)
        self.anchor = Self.clamped(anchor, in: text)
    }

    /// The selection's range in characters (empty at the caret).
    public var selectionRange: Range<Int> { min(anchor, cursor)..<max(anchor, cursor) }

    /// The index at a character offset (nil: past either end).
    func index(atCharacterOffset offset: Int) -> String.Index? { text.index(atCharacterOffset: offset) }

    /// The index at a UTF-16 offset (nil: past either end, or in the middle of a surrogate pair, which
    /// names no character).
    func index(atUTF16Offset offset: Int) -> String.Index? {
        let units = text.utf16
        guard offset >= 0, offset <= units.count else { return nil }
        if offset < units.count {
            let unit = units[units.index(units.startIndex, offsetBy: offset)]
            guard !(0xDC00...0xDFFF).contains(unit) else { return nil }
        }
        return units.index(units.startIndex, offsetBy: offset)
    }

    /// A position's character offset.
    func characterOffset(of index: String.Index) -> Int {
        text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: index)
    }

    /// A position's UTF-16 offset.
    func utf16Offset(of index: String.Index) -> Int {
        text.utf16.distance(from: text.utf16.startIndex, to: index)
    }

    /// A range the session names (UTF-16 offsets in this text), in characters; nil when it isn't in here.
    public func characterRange(atUTF16 range: Range<Int>) -> Range<Int>? {
        guard let lower = index(atUTF16Offset: range.lowerBound),
              let upper = index(atUTF16Offset: range.upperBound) else { return nil }
        return characterOffset(of: lower)..<characterOffset(of: upper)
    }

    /// The text in a range the session names (UTF-16), as `ReplacementCheck`'s read-back asks; nil when the
    /// range isn't in the text the client told.
    public func substring(atUTF16 range: Range<Int>) -> String? {
        guard let lower = index(atUTF16Offset: range.lowerBound),
              let upper = index(atUTF16Offset: range.upperBound) else { return nil }
        return String(text[lower..<upper])
    }
}

extension String {
    /// The index at a character offset (Unicode scalars, as IBus counts them); nil past either end.
    func index(atCharacterOffset offset: Int) -> String.Index? {
        let scalars = unicodeScalars
        guard offset >= 0, let index = scalars.index(scalars.startIndex, offsetBy: offset,
                                                     limitedBy: scalars.endIndex) else { return nil }
        return index
    }
}

/// What the field a key goes down in says around the caret, read through IBus's surrounding text and
/// content type: the Linux counterpart of the Mac's `FieldReading`, the same parts read the same way
/// (`FieldContext.Parts`, the session's `fieldWants` given what was read so far), from what IBus gives —
/// which differs in two places, said plainly. There is no secure input to be on (a password field is told
/// by the content type instead, as `FieldInfo.secure`), and the content type is told with the field, not
/// after the key: where the client has said what the field is for, a password or PIN field is one, and any
/// other purpose is none; where it has said nothing, the field counts as untold (`passwordFieldUnknown`),
/// as a field the Mac's Accessibility can't tell does.
public enum LinuxFieldReading {
    /// The longest selection read, in UTF-16 units: the Mac's `FieldReading.maxSelection`, the same limit
    /// for the same reason (a longer one isn't read; the command is then marked as without one).
    public static let maxSelection = 50_000

    /// What the field says as a key goes down: what the session wants of it (`wants`, its `fieldWants`
    /// given what was read so far), asked again until it wants nothing more — the Mac's loop, over what
    /// IBus has told (`surrounding`, `passwordField`: whether the content type says a password field;
    /// nil: never told).
    public static func context(for key: KeyEvent, surrounding: SurroundingText?, passwordField: Bool?,
                               wants: (FieldContext) -> FieldContext.Parts) -> FieldContext {
        var context = FieldContext(field: FieldInfo(secure: passwordField == true))
        // Whether this is a password field is told with every key, not only where the
        // session asks: it asks once a field (at the focus, before the client has told
        // its surrounding text), and an untold field's "unknown" then sticks for the
        // field's life, so the selection is never even asked for at the Magic Key
        // (round 19, Mousepad). Told here, a field that tells its text is known to be
        // no password field by the time `fieldWants` decides what else to read.
        read([.secure, .passwordField], surrounding: surrounding, passwordField: passwordField, into: &context)
        while true {
            let missing = wants(context).subtracting(context.read)
            if missing.isEmpty { return context }
            read(missing, surrounding: surrounding, passwordField: passwordField, into: &context)
        }
    }

    /// Reads `parts` of what the field says into `context`. Every part asked for counts as read, what
    /// wasn't told counting as unknown, as the Mac's read does.
    ///
    /// The password gate is hard here, not only the session's asking: a field told to be a
    /// password field (`passwordField == true`: a password/PIN purpose or the private hint)
    /// reads as nothing, whatever was asked for. A field whose client never set a content
    /// type but does tell its surrounding text — the ordinary GTK text view, whose purpose
    /// is the client's starting value and so is never forwarded — is read from that telling:
    /// the client itself hands the text and the selection to the engine, and a command the
    /// user starts on a selection they made is theirs to run (round 19: Mousepad's selection
    /// was shown prefilled yet never sent, because untold was read as password). An untold
    /// field that tells no surrounding text stays unknown and unread. The text around the
    /// caret (`.text`, `@reply`'s context) still needs a field told to be no password field:
    /// a selection the user picked is one thing, the page around it another.
    public static func read(_ parts: FieldContext.Parts, surrounding: SurroundingText?, passwordField: Bool?,
                            into context: inout FieldContext) {
        if parts.contains(.secure) { context.secure = false }  // no secure input to be on (see above)
        if parts.contains(.passwordField) {
            context.passwordFieldUnknown = passwordField == nil && surrounding == nil
        }
        if passwordField != true, surrounding != nil {
            if parts.contains(.selectedRange) { context.selectedRange = selectedRange(surrounding) }
            if parts.contains(.selection) { context.selection = selection(surrounding) }
            if parts.contains(.beforeCaret) { context.beforeCaret = beforeCaret(surrounding) }
            if passwordField == false, parts.contains(.text) {
                context.text = fieldText(surrounding, before: ReplyContext.Limits.fieldBefore,
                                         after: ReplyContext.Limits.fieldAfter)
            }
        } else if parts.contains(.beforeCaret) {
            context.beforeCaret = .unknown
        }
        context.read.formUnion(parts)
    }

    /// What a modifier change's field says, as `context(for:)` for a key: the session's
    /// `fieldWants(forModifiers:)` asked again until it wants nothing more (the action key's tap reads
    /// the field where `@reply` is open). The same password gate as every read here.
    public static func context(forModifiers change: ModifierChange, surrounding: SurroundingText?,
                               passwordField: Bool?,
                               wants: (FieldContext) -> FieldContext.Parts) -> FieldContext {
        var context = FieldContext(field: FieldInfo(secure: passwordField == true))
        read([.secure, .passwordField], surrounding: surrounding, passwordField: passwordField, into: &context)
        while true {
            let missing = wants(context).subtracting(context.read)
            if missing.isEmpty { return context }
            read(missing, surrounding: surrounding, passwordField: passwordField, into: &context)
        }
    }

    /// What the field says once typing pauses (`SessionOutput.readField`: autocomplete's read, and Code's
    /// words for an `id` below 0): the Mac's `contextAfterPause` over IBus's telling — the content type's
    /// word on a password field, and, in a field that isn't one, where the selection is and the text around
    /// the caret (up to `Autocomplete`'s limits, or `ReplyContext`'s for Code's words).
    public static func contextAfterPause(id: Int, surrounding: SurroundingText?,
                                         passwordField: Bool?) -> FieldContext {
        var context = FieldContext(read: [.secure, .passwordField],
                                   field: FieldInfo(secure: passwordField == true))
        context.passwordFieldUnknown = passwordField == nil && surrounding == nil
        // Only a field told to be no password field is read after a pause, as at a key (`read`'s
        // gate): an untold field's text goes to no model either.
        if passwordField == false, let surrounding {
            context.selectedRange = selectedRange(surrounding)
            let before = id < 0 ? ReplyContext.Limits.fieldBefore : Autocomplete.beforeLimit
            let after = id < 0 ? ReplyContext.Limits.fieldAfter : Autocomplete.afterLimit
            context.text = fieldText(surrounding, before: before, after: after)
            context.read.formUnion([.selectedRange, .text])
        }
        return context
    }

    /// Where the selection is (UTF-16 offsets in the surrounding text), as the client tells it; nil: it
    /// tells no surrounding text. An empty range at the caret when nothing is selected.
    public static func selectedRange(_ surrounding: SurroundingText?) -> Range<Int>? {
        guard let surrounding, let lower = surrounding.index(atCharacterOffset: surrounding.selectionRange.lowerBound),
              let upper = surrounding.index(atCharacterOffset: surrounding.selectionRange.upperBound) else { return nil }
        return surrounding.utf16Offset(of: lower)..<surrounding.utf16Offset(of: upper)
    }

    /// The selected text and where it is, as the client tells it: nil when there is none (nothing but
    /// blanks is none, `Composer.Selection.isNone`), it can't be read, or it is longer than `maxSelection`
    /// — the Mac's `selection(in:)`, over the surrounding text.
    public static func selection(_ surrounding: SurroundingText?) -> Composer.Selection? {
        guard let surrounding, !surrounding.selectionRange.isEmpty,
              let lower = surrounding.index(atCharacterOffset: surrounding.selectionRange.lowerBound),
              let upper = surrounding.index(atCharacterOffset: surrounding.selectionRange.upperBound)
        else { return nil }
        let range = surrounding.utf16Offset(of: lower)..<surrounding.utf16Offset(of: upper)
        guard range.count <= maxSelection else { return nil }
        let text = String(surrounding.text[lower..<upper])
        guard !text.isEmpty, !Composer.Selection.isNone(text) else { return nil }
        return Composer.Selection(text: text, range: range)
    }

    /// What is right before the caret, as the client tells it: nothing at a selection or at the start, the
    /// character there otherwise, unknown when no surrounding text was told.
    public static func beforeCaret(_ surrounding: SurroundingText?) -> FieldContext.BeforeCaret {
        guard let surrounding else { return .unknown }
        guard surrounding.selectionRange.isEmpty, surrounding.cursor > 0,
              let caret = surrounding.index(atCharacterOffset: surrounding.cursor) else { return .nothing }
        return .text(String(surrounding.text[surrounding.text.index(before: caret)]))
    }

    /// The text around the caret (`FieldText`: `@reply`'s context, autocomplete's, Code's words), up to
    /// `before` UTF-16 units before the selection's start and `after` after its end, without the
    /// selection itself; nil when no surrounding text was told. The limits count UTF-16 units, as the
    /// Mac's read counts them (its spans are `NSRange` lengths, `FieldTextReading`): counted in
    /// graphemes here, a field of emoji would hand over twice the text the same limit allows there.
    /// A grapheme that would cross the limit is left out whole, never cut.
    public static func fieldText(_ surrounding: SurroundingText?, before beforeLimit: Int,
                                 after afterLimit: Int) -> FieldText? {
        guard let surrounding, let start = surrounding.index(atCharacterOffset: surrounding.selectionRange.lowerBound),
              let end = surrounding.index(atCharacterOffset: surrounding.selectionRange.upperBound) else { return nil }
        let before = suffix(of: surrounding.text[..<start], utf16Limit: beforeLimit)
        let after = prefix(of: surrounding.text[end...], utf16Limit: afterLimit)
        return FieldText(before: before, after: after)
    }

    /// The last whole graphemes of `text` that fit in `limit` UTF-16 units (none where the limit is
    /// none or below).
    private static func suffix(of text: Substring, utf16Limit limit: Int) -> String {
        guard limit > 0 else { return "" }
        var units = 0
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            let width = text[previous].utf16.count
            if units + width > limit { break }
            units += width
            start = previous
        }
        return String(text[start...])
    }

    /// The first whole graphemes of `text` that fit in `limit` UTF-16 units.
    private static func prefix(of text: Substring, utf16Limit limit: Int) -> String {
        guard limit > 0 else { return "" }
        var units = 0
        var end = text.startIndex
        while end < text.endIndex {
            let width = text[end].utf16.count
            if units + width > limit { break }
            units += width
            end = text.index(after: end)
        }
        return String(text[..<end])
    }
}
