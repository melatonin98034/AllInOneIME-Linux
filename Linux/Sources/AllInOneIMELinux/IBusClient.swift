import Foundation

/// What the bridge does to the field and on the screen, in IBus's terms: the counterpart of the Mac's
/// `IMKTextInput` plus its candidate panel, narrowed to what IBus gives an engine. The C engine in IBus/ is the real
/// one (each call an `ibus_engine_*` call); the tests use a recording one.
///
/// The product marks nothing in the field (the core's design, `InputSession+Preedit.swift`): what is being typed
/// shows as the preedit here and in the candidate table, exactly as it shows in the Mac's panel input line, and a
/// text only ever goes into the field as a commit.
public protocol IBusClient: AnyObject {
    /// Text in at the caret (`ibus_engine_commit_text`).
    func commitText(_ text: String)
    /// The composition as the field shows it (`ibus_engine_update_preedit_text`): `cursor` in characters, the whole
    /// text underlined; not visible: the preedit goes.
    func updatePreedit(_ text: String, cursor: Int, visible: Bool)
    /// The candidate table (`ibus_engine_update_lookup_table`): the rows in order, `highlighted` the row chosen;
    /// not visible: the table goes. A click on a row comes back as the bridge's `candidateClicked` with the row's
    /// index here.
    func updateCandidates(_ rows: [(text: String, comment: String)], highlighted: Int?, visible: Bool)
    /// The line under the field IBus shows beside the preedit (`ibus_engine_update_auxiliary_text`): a notice;
    /// not visible: it goes.
    func updateAuxiliary(_ text: String, visible: Bool)
    /// Autocomplete's suggestion as the field shows it: a preedit of its own kind — the ghost's text after
    /// the caret, grey, no underline, the caret left where it is (cursor 0) — where the Mac draws the same
    /// words greyed in the field itself. Not visible: it goes. It shares the one preedit IBus gives an
    /// engine with the panel's input line; the bridge keeps the two from showing at once.
    func updateGhost(_ text: String, visible: Bool)
    /// Takes `count` characters of the field's own text out at `offset` from the caret (a negative offset:
    /// before it) (`ibus_engine_delete_surrounding_text`): how a result takes the place of a range of the
    /// field's text, or of its selection. Only a client that tells surrounding text can be asked; the
    /// bridge asks only when it has been told some.
    func deleteSurroundingText(offset: Int, count: Int)
}

/// An `IBusClient` that records what it was told, for the tests (and a headless run): the field it types into is the
/// commits in order, and the screen is the last preedit, table and auxiliary line. It also keeps the field
/// itself, as a real client would — its text, and the caret and the selection's anchor in it (in characters,
/// as IBus counts) — a commit going in at the caret (over the selection, as typing over one does) and a
/// delete of surrounding text taking text out, so a test can read the field as the app would show it and
/// hand the bridge the surrounding text the client would tell it (`surrounding`).
public final class RecordingIBusClient: IBusClient, @unchecked Sendable {
    public private(set) var commits: [String] = []
    public private(set) var deletes: [(offset: Int, count: Int)] = []
    public private(set) var preedit: (text: String, cursor: Int, visible: Bool)?
    public private(set) var candidates: (rows: [(text: String, comment: String)], highlighted: Int?, visible: Bool)?
    public private(set) var auxiliary: (text: String, visible: Bool)?
    public private(set) var ghost: (text: String, visible: Bool)?

    /// The field's own text, and where the caret and the selection's anchor are in it (characters).
    public private(set) var fieldText = ""
    public private(set) var fieldCursor = 0
    public private(set) var fieldAnchor = 0

    public init() {}

    /// The field as a test sets it up: its text, with a selection from `anchor` to `cursor` (characters).
    public func setField(_ text: String, cursor: Int, anchor: Int) {
        (fieldText, fieldCursor, fieldAnchor) = (text, cursor, anchor)
    }

    /// The surrounding text this client would tell the bridge now.
    public var surrounding: SurroundingText {
        SurroundingText(text: fieldText, cursor: fieldCursor, anchor: fieldAnchor)
    }

    public func commitText(_ text: String) {
        commits.append(text)
        let selection = min(fieldAnchor, fieldCursor)..<max(fieldAnchor, fieldCursor)
        guard let lower = fieldText.index(atCharacterOffset: selection.lowerBound),
              let upper = fieldText.index(atCharacterOffset: selection.upperBound) else { return }
        fieldText.replaceSubrange(lower..<upper, with: text)
        fieldCursor = selection.lowerBound + text.unicodeScalars.count
        fieldAnchor = fieldCursor
    }

    public func deleteSurroundingText(offset: Int, count: Int) {
        deletes.append((offset, count))
        let start = fieldCursor + offset
        guard count > 0, let lower = fieldText.index(atCharacterOffset: start),
              let upper = fieldText.index(atCharacterOffset: start + count) else { return }
        fieldText.removeSubrange(lower..<upper)
        if fieldCursor > start { fieldCursor = max(start, fieldCursor - count) }
        if fieldAnchor > start { fieldAnchor = max(start, fieldAnchor - count) }
    }

    public func updatePreedit(_ text: String, cursor: Int, visible: Bool) { preedit = (text, cursor, visible) }
    public func updateCandidates(_ rows: [(text: String, comment: String)], highlighted: Int?, visible: Bool) {
        candidates = (rows, highlighted, visible)
    }
    public func updateAuxiliary(_ text: String, visible: Bool) { auxiliary = (text, visible) }
    public func updateGhost(_ text: String, visible: Bool) { ghost = (text, visible) }
}
