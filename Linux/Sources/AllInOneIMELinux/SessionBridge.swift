import AllInOneIMECore
import Foundation

/// One field's bridge between IBus and the core: the counterpart of the Mac's `AllInOneIMEInputController`. It
/// adapts IBus's events to the session's (`SessionEvent`: a key with what the field says around it, read from
/// what IBus tells of the field — its surrounding text and its content type, `LinuxFieldReading`, as the Mac
/// reads through IMK) and does what the session answers (`SessionOutput`) through the `IBusClient`. What the
/// session's work answers later comes back through the session's `deliver`, is queued, and is handed in by
/// `pump` on the engine's thread (the C side calls it from an idle callback it is woken for, `onWake`).
///
/// One bridge per engine instance (IBus makes an engine per field). All its entry points are called on the engine's
/// main thread; the lock is for the work's answers arriving from other threads, which only queue.
public final class SessionBridge: @unchecked Sendable {
    public let session: InputSession
    private let client: any IBusClient
    /// Called (from any thread) when the session's work has queued an answer: the C side turns it into an idle
    /// callback that calls `pump`. A headless caller pumps by hand.
    public var onWake: (@Sendable () -> Void)? {
        get { wakeBox.withLock { $0 } }
        set { wakeBox.withLock { $0 = newValue } }
    }
    /// `onWake` behind a box, so the session's `deliver` (set in `init`, before a caller can set `onWake`)
    /// can already reach it: an answer queued by the session's work wakes the engine's loop at once — without
    /// the wake it would sit in the inbox until the next key, and a conversion's results would never show.
    private let wakeBox = LockedBox<(@Sendable () -> Void)?>(nil)

    /// How a clipboard read is answered: the desktop's clipboard, read on a background queue
    /// (`LinuxClipboard.readContentAsync` — an image where the clipboard holds one, else its text).
    /// A test hands its own, answering from a fixed clipboard at once.
    var clipboardReader: @Sendable (@escaping @Sendable (ClipboardContent) -> Void) -> Void = { answer in
        LinuxClipboard.readContentAsync(answer)
    }

    private let lock = NSRecursiveLock()
    /// What the field last told of itself, as the C side forwards them (the engine's main thread, like the
    /// keys): its surrounding text (nil: the client tells none — an X11 app through the XIM bridge, a client
    /// without the capability), and whether its content type says a password field (nil: never told). Every
    /// read of the field goes by these; a replacement of the field's text drops the surrounding text, which
    /// no longer says what the field holds until the client tells it anew.
    private var surrounding: SurroundingText?
    private var passwordField: Bool?
    private var inbox: [SessionEvent] = []
    /// What goes in once the key being answered is done (`SessionOutput.commitAfterKey`), run by `flushAfterKey`,
    /// which the C side calls when its key callback returns, as the Mac's controller does its own after-key work.
    private var afterKey: [() -> Void] = []
    /// The timers the session started, by id: a newer one of a kind replaces the older (its firing then does
    /// nothing, as the core's timers promise).
    private var timers: [TimerID: DispatchWorkItem] = [:]
    /// The settings as the session reads them, kept for what the shell itself goes by: a type-out's pace
    /// is the config's, read when a result is to be typed out.
    private let loadSettings: () -> Config
    /// The clipboard history's services, kept for what only the shell can do with them: a kept image's
    /// data, when the session asks the platform to paste it (`PlatformAction.pasteImage`).
    private let clipboardHistory: ClipboardHistoryServices
    /// Dictations running, by their id (`PlatformAction.startVoice`): stopped and cancelled through the
    /// same outputs, and one that has delivered its end is let go as `pump` hands the update in.
    private var dictations: [Int: any LinuxDictation] = [:]
    /// How a dictation is made: the real one (`LinuxDictationSession`); a test hands its own.
    var dictationFactory: @Sendable (Int, Language, @escaping @Sendable (VoiceUpdate) -> Void) -> any LinuxDictation = { id, language, deliver in
        LinuxDictationSession(id: id, language: language, deliver: deliver)
    }
    /// Work for the engine's thread that is not a session event (a type-out's next character), queued by
    /// its timers and run by `pump` under the bridge's lock, as the inbox is.
    private let actionsBox = LockedBox<[() -> Void]>([])
    /// Autocomplete's ghost, as last told (`SessionOutput.ghost`): where it is showing — its own preedit,
    /// grey — and whether it waits on the auxiliary line while the panel's input holds the preedit, and
    /// whether the panel's input line is the preedit now.
    private var ghostText: String?
    private var ghostShown = false
    private var ghostOnAuxiliary = false
    /// The panel's key hints are on the auxiliary line (the panel's bottom line, as the Mac draws the
    /// footer's keys there): displaced while a notice or the ghost holds that line.
    private var hintsOnAuxiliary = false
    private var panelPreeditShown = false
    /// The panel's highlighted row, while it shows rows: what ⌃⌦ deletes (the session's delete, as a
    /// right-click on the row sends it), remembered here because the key itself can't reach the
    /// composer on Linux (see `key`).
    private var panelHighlighted: Int?
    /// A result being typed out: its whole text, what of it is in the field so far, and its generation
    /// (a newer run, or an interruption, makes the older one's queued steps do nothing).
    private var typeOut: (text: String, typed: String, generation: Int)?
    private var typeOutGeneration = 0
    private var typeOutWork: DispatchWorkItem?

    public init(client: any IBusClient, services: SessionServices) {
        self.client = client
        loadSettings = services.loadSettings
        clipboardHistory = services.clipboardHistory
        // A field made is the shell awake: the daily update check runs when one is due (its own
        // schedule decides; not due costs two reads).
        LinuxUpdateCheck.runIfDue()
        // The session's work answers through `deliver`: queued here, never handed in on the work's thread —
        // and the engine's loop is woken, so `pump` hands the answer in without waiting for another key.
        let queue = LockedBox<[SessionEvent]>([])
        let wake = wakeBox
        // The composer's modifier roles are the shell's to set (the wire sets `.windows` for Windows;
        // the Mac's shell leaves the default, which is the Mac's): this shell's are `ModifierRoles.linux`,
        // and without this the session acts on the Mac's — its voice key fn, which no Linux keyboard
        // event can be, among them.
        let composer = Composer()
        composer.modifierRoles = .linux
        session = InputSession(composer: composer, services: services, deliver: { event in
            queue.withLock { $0.append(event) }
            wake.withLock { $0 }?()
        })
        // `deliver`'s queue is this bridge's inbox: `pump` drains the same box. (Kept as one box so an answer queued
        // before `onWake` is set is still handed in.)
        inboxBox = queue
    }

    /// The shell's own: a field whose level one is `engine` (`SessionServices.linux`) — librime's
    /// (`RimeEngine`) unless a caller hands another, as the tests hand the `StandInEngine`.
    public convenience init(client: any IBusClient, engine: any PinyinEngine = RimeEngine()) {
        self.init(client: client, services: .linux(engine: engine))
    }

    private let inboxBox: LockedBox<[SessionEvent]>

    // MARK: Events from IBus

    /// The field's text around the caret, as the client told it anew (`IBusEngine::set-surrounding-text`,
    /// forwarded by the C side; nil: it tells none now). What it says replaces what it said before, whole.
    public func surroundingTextChanged(_ surrounding: SurroundingText?) {
        lock.lock()
        defer { lock.unlock() }
        self.surrounding = surrounding
    }

    /// What the field is for, as the C side tells it: at every focus it reads the engine's own copy of the
    /// content type (`ibus_engine_get_content_type` — the client sets the type before it focuses the
    /// field, and the daemon keeps the copy current), and `IBusEngine::set-content-type` forwards a type
    /// that changes while the field holds the focus. A password or a PIN purpose is a password field; any
    /// other purpose is none. A field the engine has no copy for at all (a client that never speaks to
    /// IBus) stays untold, and it is read as one the shell couldn't tell (the core's own rule: no command
    /// reads it).
    public func contentTypeChanged(purpose: UInt32) {
        lock.lock()
        defer { lock.unlock() }
        // IBusInputPurpose: PASSWORD 8, PIN 9 (ibustypes.h); every other purpose is a field of another kind.
        passwordField = purpose == 8 || purpose == 9
    }

    /// The field took the focus, in the app the C side named from its window (`app`; nil: not learned —
    /// IBus itself tells an engine nothing of its client, so without the window's class the field is an
    /// unnamed one, a password field where the content type has said so). A rename to tell is said then,
    /// as on the Mac; and the Rime data follows the settings here, as the Mac's does at a focus
    /// (`LinuxRimeFollow`: a changed fuzzy pinyin, scheme, characters or shape code is written and
    /// deployed again before the field types).
    public func focusIn(app: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        LinuxRimeFollow.follow()
        apply(session.handle(.focus(FieldInfo(app: app, secure: passwordField == true))).outputs)
        apply(session.tellBuiltinRenames())
    }

    /// The field lost the focus: what the session leaves running is ended — a dictation is cancelled
    /// (the Mac cancels its recording as its field deactivates), the ghost goes, and a type-out's rest
    /// has nowhere to go.
    public func focusOut() {
        lock.lock()
        defer { lock.unlock() }
        apply(session.handle(.blur).outputs)
        cancelDictations()
        ghostText = nil
        renderGhost()
        dropTypeOut()
    }

    /// The engine is being taken down: the field's session ends.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        apply(session.handle(.close).outputs)
        for item in timers.values { item.cancel() }
        timers = [:]
        cancelDictations()
        dropTypeOut()
    }

    /// IBus's reset: the composition is dropped, as the session's `cancel` drops it. The field keeps the
    /// focus, so a type-out is settled (its rest in at once), not dropped.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        apply(session.handle(.cancel).outputs)
        interruptTypeOut()
        ghostText = nil
        renderGhost()
    }

    /// A key went down (or up) in the field: whether the session took it (false: IBus lets the application have it).
    /// A modifier's own press or release goes to the session as a `ModifierChange` and is never taken, as the Mac
    /// tells it; a key's release is not the session's at all.
    @discardableResult
    public func key(keyval: UInt32, keycode: UInt32, state: UInt32, characters: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let modifiers = IBusKeyMapping.modifiers(of: state)
        if let modifier = IBusKeyMapping.modifierKey(of: keyval) {
            // The voice key's own state, which the session asks for when its hold timer fires
            // (`SessionServices.isVoiceKeyHeld`): the right Ctrl (0xFFE4), down or up by this very event.
            if keyval == 0xFFE4 { LinuxVoiceKeyState.shared.setHeld(!IBusKeyMapping.isRelease(state)) }
            let change = ModifierChange(key: modifier, modifiers: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime)
            // A modifier's change is answered like any event (the Mac's controller applies its own):
            // the voice key's arming and stopping, a tap of Shift's switch, all ride on it.
            apply(session.handle(.modifiers(change, FieldContext())).outputs)
            return false
        }
        if keyval == 0xFFE5 {  // Caps_Lock: a modifier change too, not a key the session takes.
            let change = ModifierChange(key: .capsLock, modifiers: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime)
            apply(session.handle(.modifiers(change, FieldContext())).outputs)
            return false
        }
        guard !IBusKeyMapping.isRelease(state) else { return false }
        // A key of the user's settles a type-out first: its rest goes in at once, as the Mac's typist
        // stops inserting the rest, and the key is then the session's as it would have been.
        interruptTypeOut()
        // ⌃⌦ deletes the highlighted candidate, as it does on the Mac. There the key reaches the
        // composer, whose level one takes it; here it never would: Linux's primary modifier is
        // Control, and the composer's dispatch hands a key carrying the primary modifier to the
        // application as a shortcut before level one sees it. While the panel shows a highlighted
        // row the key is the panel's instead — the session's delete, the one a right-click on the
        // row sends, which itself refuses what isn't a candidate (a command list's rows, the
        // clipboard history's). With nothing highlighted the key stays the application's, as it is
        // on the Mac with nothing composed.
        if keyval == 0xFFFF, modifiers.subtracting(.capsLock) == .control, let highlighted = panelHighlighted {
            apply(session.handle(.delete(highlighted)).outputs)
            return true
        }
        let event = IBusKeyMapping.keyEvent(keyval: keyval, keycode: keycode, state: state, characters: characters)
        // What the field says around the caret, read before the key is handed on, as the Mac's controller
        // reads it: only the parts the session wants (`fieldWants`), from what IBus has told of the field.
        let context = LinuxFieldReading.context(for: event, surrounding: surrounding, passwordField: passwordField) {
            session.fieldWants(for: event, given: $0)
        }
        let response = session.handle(.key(event, context))
        apply(response.outputs)
        return response.handled
    }

    /// A row of the candidate table was clicked, by its index in the rows last shown.
    public func candidateClicked(_ index: Int) {
        lock.lock()
        defer { lock.unlock() }
        interruptTypeOut()
        apply(session.handle(.pick(index)).outputs)
    }

    /// A row of the candidate table was right-clicked, by its index in the rows last shown: the
    /// session deletes the candidate on it (the Mac's right-click on a row), as ⌃⌦ on the
    /// highlighted row does from the keyboard.
    public func candidateDeleted(_ index: Int) {
        lock.lock()
        defer { lock.unlock() }
        interruptTypeOut()
        apply(session.handle(.delete(index)).outputs)
    }

    /// What was to go in once the key being answered was done, done now (the C side calls this as its key callback
    /// returns).
    public func flushAfterKey() {
        lock.lock()
        defer { lock.unlock() }
        let pending = afterKey
        afterKey = []
        pending.forEach { $0() }
    }

    /// The session's work's answers, handed in: called on the engine's thread (the C side's idle callback, woken by
    /// `onWake`; a headless caller by hand). The shell's own queued work (a type-out's steps) is run
    /// here too, on the same thread and lock, as it comes due.
    public func pump() {
        lock.lock()
        defer { lock.unlock() }
        while true {
            let events = inboxBox.withLock { events -> [SessionEvent] in
                defer { events = [] }
                return events
            }
            let actions = actionsBox.withLock { actions -> [() -> Void] in
                defer { actions = [] }
                return actions
            }
            if events.isEmpty && actions.isEmpty { return }
            for event in events {
                if case let .voice(update) = event { voiceDelivered(update) }
                apply(session.handle(event).outputs)
            }
            for action in actions { action() }
        }
    }

    /// A dictation's end, handed in: its session is let go (a later stop or cancel for its id finds
    /// nothing, as it should).
    private func voiceDelivered(_ update: VoiceUpdate) {
        switch update {
        case let .finished(_, id), let .failed(_, id): dictations[id] = nil
        case .text: break
        }
    }

    /// Every dictation still running, cancelled (the field gone): what was heard is dropped, as the
    /// Mac's `cancelVoiceSession` drops it.
    private func cancelDictations() {
        for dictation in dictations.values { dictation.cancel() }
        dictations = [:]
    }

    // MARK: Outputs to IBus

    /// Does what the session answered, in order, as the Mac's `apply` does — for the outputs IBus has a way to do.
    /// The rest are answered as a shell that can't do them (the session's own notes allow each): a ranged
    /// replacement takes the range out of the field's text and puts its text in (`replaceInField`), where the
    /// client told surrounding text — where it told none, the text goes in at the caret as a plain insertion;
    /// the caret is not moved, and the platform actions IBus gives no way to do are logged, never the
    /// text. A text going in settles a type-out in flight first, as a key does.
    private func apply(_ outputs: [SessionOutput]) {
        var check: ReplacementCheck?
        for output in outputs {
            switch output {
            case let .commit(text):
                interruptTypeOut()
                client.commitText(text)
            case let .commitAfterKey(text):
                afterKey.append { [client] in client.commitText(text) }
            case let .checkNextReplace(next):
                check = next
            case let .replace(text, range):
                interruptTypeOut()
                if let check, let range {
                    // The range read back first, in the text the client last told (`ReplacementCheck`, as the
                    // Mac reads it back): the replacement only where it still holds what the session expects
                    // there; where it reads back nothing (no surrounding text told), the plain insertion.
                    _ = check.apply(text, range: range,
                                    read: { surrounding?.substring(atUTF16: $0) },
                                    replace: { replaceInField($0, at: $1) },
                                    insert: { client.commitText($0) })
                } else {
                    replaceInField(text, at: range)
                }
                check = nil
            case let .typeOut(text):
                startTypeOut(text)
            case .moveCaret:
                break  // IBus gives an engine no way to place the caret in the app's text.
            case let .panel(model):
                showPanel(model)
            case let .notice(text):
                client.updateAuxiliary(text, visible: true)
            case let .noticeElsewhere(text, _, _):
                client.updateAuxiliary(text, visible: true)
            case let .open(item):
                _ = LinuxOpen.open(item)
            case let .openAgent(id):
                // A background task picked in `@tasks`: opened in a terminal, as the Mac opens it
                // (the monitor's own attach/resume choice).
                LinuxAgentMonitor.shared.open(id)
            case let .openSettings(place):
                LinuxSettingsWindow.open(place)
            case let .copy(text):
                _ = LinuxClipboard.set(text)
            case let .readClipboard(id):
                // The read waits for its tool, so it is answered from a background queue and handed in
                // through the inbox, as the session's own work's answers are — never on the engine's thread.
                clipboardReader { [weak self] content in
                    guard let self else { return }
                    inboxBox.withLock { $0.append(.clipboard(content, id: id)) }
                    onWake?()
                }
            case .keyboardLayout:
                break  // IBus switches layouts itself; there is no per-field override to give it.
            case let .startTimer(id, seconds):
                startTimer(id, after: seconds)
            case let .readField(id, focus):
                send(.field(LinuxFieldReading.contextAfterPause(id: id, surrounding: surrounding,
                                                                passwordField: passwordField),
                            id: id, focus: focus))
            case let .readPasswordField(focus):
                // The content type's word, where it has spoken; nil where it never has (the shell can't tell).
                send(.passwordField(passwordField, focus: focus))
            case let .readSelection(id):
                send(.selection(LinuxFieldReading.selection(surrounding), id: id))
            case .readConversation:
                break  // a shell that can read none of a conversation answers nothing (the session's own note).
            case let .ghost(text):
                ghostText = text
                renderGhost()
            case let .platform(action):
                platform(action)
            case .rowByKey, .rowsTookKey:
                break  // what they guard (the app acting on the key too) IBus settles by the key's being taken.
            }
        }
    }

    /// The panel as IBus shows it: the input line as the preedit, the rows as the candidate table. Nothing marked in
    /// the field, as the product has it everywhere. The preedit is shared with the ghost: while the
    /// panel's input holds it, the ghost waits on the auxiliary line; when the input goes, the ghost
    /// comes back to the preedit (`renderGhost`).
    private func showPanel(_ model: PanelModel?) {
        guard let model else {
            client.updatePreedit("", cursor: 0, visible: false)
            client.updateCandidates([], highlighted: nil, visible: false)
            panelPreeditShown = false
            panelHighlighted = nil
            updateKeyHints(nil)
            renderGhost()
            return
        }
        if let input = model.input {
            let text = input.prompt + input.text
            let cursor = input.prompt.count + (input.caret ?? input.text.count)
            client.updatePreedit(text, cursor: cursor, visible: true)
            panelPreeditShown = true
        } else {
            client.updatePreedit("", cursor: 0, visible: false)
            panelPreeditShown = false
            renderGhost()
        }
        let rows = model.rows.map { (text: $0.text, comment: $0.comment) }
        panelHighlighted = rows.isEmpty ? nil : model.highlighted
        client.updateCandidates(rows, highlighted: model.highlighted, visible: !rows.isEmpty)
        updateKeyHints(model)
    }

    /// The panel's bottom line (`Config.keyHints`, the Mac's footer of keycaps): IBus has no footer to
    /// draw, so the line goes on the auxiliary text — the one line under the field this shell has —
    /// while the panel shows, and comes down with it. A notice or the ghost on that line displaces it
    /// (the ghost takes it back in `renderGhost`); with the setting off, nothing is shown.
    private func updateKeyHints(_ model: PanelModel?) {
        let line = model.flatMap { model -> String? in
            guard loadSettings().keyHints, !model.footer.isEmpty else { return nil }
            return model.detail.map { "\(model.footer) · \($0)" } ?? model.footer
        }
        if let line {
            if !ghostOnAuxiliary {
                client.updateAuxiliary(line, visible: true)
                hintsOnAuxiliary = true
            }
        } else if hintsOnAuxiliary {
            client.updateAuxiliary("", visible: false)
            hintsOnAuxiliary = false
        }
    }

    /// Shows the ghost where it can be seen now, or takes it down (`ghostText` nil): its own preedit,
    /// grey after the caret — the Mac draws the same words greyed in the field — or, while the panel's
    /// input line holds the one preedit IBus gives, the auxiliary line, as it was shown before this
    /// round. What IBus cannot say is whether the field had room for it after the caret, so
    /// `ghostNotShown` is never answered: a ghost at the field's edge may be clipped by the client,
    /// where the Mac is told and ends it unseen.
    private func renderGhost() {
        guard let ghostText else {
            if ghostOnAuxiliary { client.updateAuxiliary("", visible: false); ghostOnAuxiliary = false }
            if ghostShown {
                ghostShown = false
                if !panelPreeditShown { client.updateGhost("", visible: false) }
            }
            return
        }
        if panelPreeditShown {
            client.updateAuxiliary(ghostText, visible: true)
            ghostOnAuxiliary = true
            hintsOnAuxiliary = false  // displaced; the next panel update offers the hints again
        } else {
            if ghostOnAuxiliary { client.updateAuxiliary("", visible: false); ghostOnAuxiliary = false }
            client.updateGhost(ghostText, visible: true)
            ghostShown = true
        }
    }

    /// What the session asks of the platform (`PlatformAction`): dictation is this shell's to run
    /// (`LinuxVoice`), and a kept image's paste is the clipboard taking the image (IBus gives an
    /// engine no way to post the app's paste key, so the image waits on the clipboard for the user's
    /// own ⌃V — the core's own answer where the key can't be passed). The rest — the app's paste
    /// key, the week's stats as a picture, Caps Lock's light — IBus gives an engine no way to do,
    /// and each is logged, as before.
    private func platform(_ action: PlatformAction) {
        switch action {
        case let .startVoice(id, language):
            dictations[id]?.cancel()
            let deliver: @Sendable (VoiceUpdate) -> Void = { [weak self] update in
                guard let self else { return }
                inboxBox.withLock { $0.append(.voice(update)) }
                onWake?()
            }
            let dictation = dictationFactory(id, language, deliver)
            dictations[id] = dictation
            dictation.start()
        case let .stopVoice(id):
            dictations[id]?.stop()
        case let .cancelVoice(id):
            dictations[id]?.cancel()
            dictations[id] = nil
        case let .pasteImage(id):
            if let data = clipboardHistory.imageData(id) {
                _ = LinuxClipboard.setImage(data)
            } else {
                log("a kept image to paste is gone (\(id))")
            }
        default:
            log("a platform action the Linux shell can't do yet")
        }
    }

    // MARK: Type-out

    /// `SessionOutput.typeOut`: the result goes in a character at a time, at the config's pace
    /// (`TypeOut.plan` — its rate, its varying, its slips and their fixes), each step a timer that
    /// queues the character for `pump`, as the session's own timers queue their events: never a wait
    /// on the engine's thread. The Mac's typist reads the field back as it types and stops if what it
    /// read changed; IBus gives no such read mid-typing, so this one is settled by the next thing that
    /// happens instead (`interruptTypeOut`, `dropTypeOut`).
    private func startTypeOut(_ text: String) {
        interruptTypeOut()
        guard !text.isEmpty else { return }
        let settings = loadSettings()
        let steps = TypeOut.plan(for: text, rate: settings.typeOutRate, varies: settings.typeOutVaries,
                                 mistakes: settings.typeOutMistakes).flatMap(\.steps)
        typeOutGeneration += 1
        typeOut = (text: text, typed: "", generation: typeOutGeneration)
        scheduleTypeOut(steps, at: 0, generation: typeOutGeneration)
    }

    private func scheduleTypeOut(_ steps: [TypeOut.Step], at index: Int, generation: Int) {
        guard index < steps.count else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            actionsBox.withLock { $0.append { [weak self] in self?.typeOutStep(steps, at: index, generation: generation) } }
            onWake?()
        }
        typeOutWork = item
        DispatchQueue.global().asyncAfter(deadline: .now() + steps[index].delay, execute: item)
    }

    /// One step, on the engine's thread (through `pump`): a character in (a slip's wrong one too), a
    /// slip's delete, or its fix (the wrong one out, the right one in); then the next step is timed.
    private func typeOutStep(_ steps: [TypeOut.Step], at index: Int, generation: Int) {
        guard var current = typeOut, current.generation == generation else { return }
        switch steps[index].stroke {
        case let .type(character):
            client.commitText(character)
            current.typed += character
        case .delete:
            client.deleteSurroundingText(offset: -1, count: 1)
            if !current.typed.isEmpty { current.typed.removeLast() }
        case let .correct(character):
            client.deleteSurroundingText(offset: -1, count: 1)
            client.commitText(character)
            if !current.typed.isEmpty { current.typed.removeLast() }
            current.typed += character
        }
        if index + 1 < steps.count {
            typeOut = current
            scheduleTypeOut(steps, at: index + 1, generation: generation)
        } else {
            typeOut = nil
            typeOutWork = nil
        }
    }

    /// Settles a type-out in flight, if any: what a slip left wrong is taken back to the text, and the
    /// rest goes in at once — as the Mac's typist stops, inserting the rest. Nothing when none runs.
    private func interruptTypeOut() {
        guard let current = typeOut else { return }
        typeOut = nil
        typeOutWork?.cancel()
        typeOutWork = nil
        let typed = Array(current.typed), whole = Array(current.text)
        var common = 0
        while common < min(typed.count, whole.count), typed[common] == whole[common] { common += 1 }
        if typed.count > common {
            client.deleteSurroundingText(offset: -(typed.count - common), count: typed.count - common)
        }
        let rest = String(whole.dropFirst(common))
        if !rest.isEmpty { client.commitText(rest) }
    }

    /// A type-out in flight when its field is gone: the rest has nowhere to go and is dropped, said in
    /// the log (never the text itself).
    private func dropTypeOut() {
        guard typeOut != nil else { return }
        typeOut = nil
        typeOutWork?.cancel()
        typeOutWork = nil
        log("a type-out's rest dropped: its field is gone")
    }

    /// `text` in place of `range` of the field's own text (UTF-16 offsets in the surrounding text last told;
    /// nil: what is selected), as the Mac's `replaceRange` puts a result over the selection a command worked
    /// on: the range's text out (`IBusClient.deleteSurroundingText`, its offset from the caret), the text in
    /// at the caret. Where the client told no surrounding text, or the range isn't in what it told, the text
    /// goes in at the caret as a plain insertion — as this shell did before the reading was wired.
    private func replaceInField(_ text: String, at range: Range<Int>?) {
        guard let surrounding else {
            client.commitText(text)
            return
        }
        let characters: Range<Int>?
        if let range {
            characters = surrounding.characterRange(atUTF16: range)
            if characters == nil { log("a replacement's range is outside the text the field told: put in at the caret") }
        } else {
            characters = surrounding.selectionRange
        }
        guard let characters else {
            client.commitText(text)
            return
        }
        if !characters.isEmpty {
            client.deleteSurroundingText(offset: characters.lowerBound - surrounding.cursor, count: characters.count)
            self.surrounding = nil  // the field changed under what it told: what it tells next replaces it
        }
        if !text.isEmpty { client.commitText(text) }
    }

    /// Hands the session an answer it asked for, and does what it answers with.
    private func send(_ event: SessionEvent) {
        apply(session.handle(event).outputs)
    }

    private func startTimer(_ id: TimerID, after seconds: TimeInterval) {
        timers[id]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            inboxBox.withLock { $0.append(.timer(id)) }
            onWake?()
        }
        timers[id] = item
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: \(what)\n".utf8))
    }
}

/// A value behind a lock, for the session's answers arriving from its work's threads (the core's own `Locked` is
/// not public, so the shell keeps this small one).
final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
