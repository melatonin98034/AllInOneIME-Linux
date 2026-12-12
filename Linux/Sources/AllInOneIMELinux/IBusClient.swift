import Foundation

/// What the bridge does to the field and on the screen, in IBus's terms: the counterpart of the Mac's
/// `IMKTextInput` plus its candidate panel, narrowed to what IBus gives an engine. The C engine in IBus/ is the real
/// one (each call an `ibus_engine_*` call); the tests use a recording one (in the test target, not shipped).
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
    /// not visible: the table goes. `horizontal` is the panel's own decision (`PanelModel.horizontal`: the
    /// engine's candidates side by side where `Config.candidateLayout` says so, every other list in a column),
    /// handed to the lookup table's orientation as it is. A click on a row comes back as the bridge's
    /// `candidateClicked` with the row's index here.
    func updateCandidates(_ rows: [(text: String, comment: String)], highlighted: Int?, visible: Bool, horizontal: Bool)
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
