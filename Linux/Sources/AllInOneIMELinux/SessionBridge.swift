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
        get { gate.wake }
        set { gate.wake = newValue }
    }
    /// The bridge is taken down (`close`): the session's work may still answer, and its answers are
    /// dropped where they arrive — nothing is queued, nothing wakes the engine's loop, and no entry
    /// point hands the session another event.
    var isClosed: Bool { gate.isClosed }
    /// Closed, the wake, and the queueing of an answer, as one atomic decision
    /// (`WakeGate`): an earlier shape checked closed, queued, then read the wake
    /// as three steps, so an answer racing `close` could queue into a dead
    /// bridge and call a wake closure the engine had already destroyed. The gate
    /// makes check-queue-wake one claim, and `close` waits out any wake already
    /// claimed before it returns — the wake closure is never called after the
    /// bridge (and the engine behind it) is taken down.
    private let gate = WakeGate()

    /// How a clipboard read is answered: the desktop's clipboard, read on a background queue
    /// (`LinuxClipboard.readContentAsync` — an image where the clipboard holds one, else its text).
    /// A test hands its own, answering from a fixed clipboard at once.
    var clipboardReader: @Sendable (@escaping @Sendable (ClipboardContent) -> Void) -> Void = { answer in
        LinuxClipboard.readContentAsync(answer)
    }

    /// How the settings window is opened (`@settings`, `@stats`): the
    /// shell's own program, started detached (`LinuxSettingsWindow`).
    /// A test hands its own, answering whether it opened.
    var settingsOpener: (SettingsPlace?) -> Bool = { LinuxSettingsWindow.open($0) }

    /// The week's counts this field's session counts into, kept for the
    /// one thing only the shell can settle: a command counted as it was
    /// picked whose doing failed here (`@settings` unopened) is taken
    /// back out of them (`WeekStats.undoCommandRun`).
    private let weekStats: WeekStats

    private let lock = NSRecursiveLock()
    /// What the field last told of itself, as the C side forwards them (the engine's main thread, like the
    /// keys): its surrounding text (nil: the client tells none — an X11 app through the XIM bridge, a client
    /// without the capability), and whether its content type says a password field (nil: never told). Every
    /// read of the field goes by these; a replacement of the field's text drops the surrounding text, which
    /// no longer says what the field holds until the client tells it anew.
    private var surrounding: SurroundingText?
    private var passwordField: Bool?
    /// What the client told of the next field before it took the focus — the GTK order: the content
    /// type (and sometimes the surrounding text) is set, then the field is focused. Held apart from
    /// the focused field's own telling, so `focusIn` can drop everything the last field said and
    /// still take up what this field already told; consumed by that focus, and dropped by a
    /// focus-out that comes instead.
    private var pendingSurrounding: SurroundingText?
    private var pendingPasswordField: Bool?
    /// Which focus generation the pending telling arrived in, and when: a telling
    /// is consumed only by the focus that immediately follows it, in the same
    /// generation, and only while it is fresh. One that arrives and no focus
    /// follows (a field that never took it, a telling gone stale) expires
    /// instead of branding whatever field is focused minutes later; `focusOut`
    /// and `reset` clear it outright (`clearFieldState`).
    /// Each telling keeps its own generation and time (batch 7 S1): shared,
    /// one field's ordinary content-type telling could be refreshed by the
    /// next field's surrounding telling and then consumed at that field's
    /// focus as if it were its own.
    private var pendingSurroundingGeneration = -1
    private var pendingSurroundingAt: Date?
    private var pendingPasswordGeneration = -1
    private var pendingPasswordAt: Date?
    static let pendingLifetime: TimeInterval = 5
    /// The clock the pending telling's freshness is read by (a test moves it).
    var pendingNow: @Sendable () -> Date = { Date() }
    /// The field holds the focus now: a telling that arrives is this field's own, not the next one's.
    private var focused = false
    /// Which focus the bridge is in, counted up at every focus change: work queued for one field
    /// (an after-key commit) is dropped where the field has changed under it.
    private var focusGeneration = 0
    /// What goes in once the key being answered is done (`SessionOutput.commitAfterKey`), run by `flushAfterKey`,
    /// which the C side calls when its key callback returns, as the Mac's controller does its own after-key work.
    /// Each carries the focus it was queued in: a flush after the field changed commits nothing into
    /// the new field.
    private var afterKey: [(generation: Int, commit: () -> Void)] = []
    /// The timers the session started, by id: a newer one of a kind replaces the older (its firing then does
    /// nothing, as the core's timers promise).
    private var timers: [TimerID: DispatchWorkItem] = [:]
    /// The settings as the session reads them, kept for what the shell itself goes by: a type-out's pace
    /// is the config's, read when a result is to be typed out.
    private let loadSettings: () -> Config
    /// Level one and voice as the services answer them, kept for what only
    /// the shell can say: dictionaries still deploying (a pinyin letter is
    /// swallowed with the loading notice, not put in as English), and the
    /// voice key held with no voice package (dictation unavailable, said —
    /// the session never arms the key then, so nothing else would).
    private let levelOneProvider: () -> LevelOne
    private let voiceSupportedProvider: () -> Bool
    /// What a field starts in, as the core decides it (`Config.startingInput`:
    /// what the app learned, else its profile, else the default), kept so
    /// the loading hold goes by this field's actual input — an English
    /// app's letters aren't held just because the default is Chinese.
    private let usableLanguagesProvider: ([Language]) -> [Language]
    private let learnedStartingInputProvider: (String?) -> Input?
    private let codeAvailableProvider: (Config) -> Bool
    /// The app this field is in, and the input it is actually in where
    /// that is known: recorded while level one stands (a Shift tap's
    /// switch included), so a redeploy in the same field holds letters
    /// only where Chinese is what is being typed. Nil on a cold field
    /// still deploying: the starting input decides then.
    private var focusedApp: String?
    private var fieldInput: Input?
    /// Letters held while the dictionaries deploy, when the hold began,
    /// and whether it already timed out for this deployment: held
    /// letters are never eaten forever — at the timeout they go in as
    /// typed and later letters pass through until deployment lands.
    private var loadingHeldLetters = ""
    private var loadingHoldStartedAt: TimeInterval?
    private var loadingHoldWork: DispatchWorkItem?
    private var loadingEscaped = false
    /// The switch key tapped while the dictionaries deployed: the session
    /// has no engine then, so the tap switches nothing and is lost — the
    /// field stays in whatever language it was, with no way back the user
    /// can discover (round 18). The tap is owed instead and replayed as
    /// soon as deployment lands (`applyLoadingSwitchTapOwed`), ahead of
    /// the key that found level one ready. `loadingShiftPressedAt` is a
    /// Shift press seen while deploying, for telling a tap from a hold.
    private var loadingSwitchTapOwed = false
    private var loadingShiftPressedAt: TimeInterval?
    /// The language notice (`showLanguageNoticeIfNeeded`) is the line's
    /// owner now: it comes down when the user types or the ghost shows,
    /// rather than standing over the field's own work.
    private var languageNoticeUp = false
    /// How long deployment may hold letters before they escape as
    /// typed; a test sets its own, with `loadingNow`. A minute: a
    /// cold deployment on a slow machine legitimately takes tens of
    /// seconds, and escaping mid-deployment would dump the pinyin in
    /// as English — the very thing the hold exists to prevent — while
    /// a truly stalled deployment still lets the letters go.
    var loadingHoldTimeout: TimeInterval = 60
    var loadingNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// The dictation-unavailable notice's timers: it appears only once
    /// the voice key has been held as long as dictation itself takes
    /// to start (`Composer.voiceArmDelay`, so a tap or a Ctrl shortcut
    /// never nags), and it dismisses itself after a few seconds.
    private var voiceNoticeWork: DispatchWorkItem?
    private var voiceNoticeDismissWork: DispatchWorkItem?
    /// This field's own sight of the voice key, for the notice's timer:
    /// the shared state's other fields are not this hold's answer.
    private var voiceKeyHeld = false
    var voiceNoticeDelay: TimeInterval = Composer.voiceArmDelay
    var voiceNoticeLifetime: TimeInterval = 4
    /// The config file's problem as the cache found it; a test hands its own.
    var configProblemProvider: () -> String? = { LinuxConfigCache.shared.problemNotice }
    /// A scheme's missing data files; a test hands its own folders' answer.
    var schemeMissingFiles: (PinyinScheme) -> [String] = { LinuxSchemeData.missingFiles(for: $0) }
    /// The Rime settings as last seen in this field, and the notices already
    /// shown in it: a change across keys is followed at once (the characters
    /// and scheme reach the field being typed in), and a standing problem
    /// is said once a focus, not on every key.
    private var lastRimeSettings: LinuxRimeSettingsKey?
    /// The personal dictionaries' manifest as last seen in this field
    /// (`LinuxRimeFollow.manifestStamp`): an entry added while the
    /// field keeps the focus (the settings window beside it, the
    /// config tool) is followed on the next key, as a settings change
    /// is, instead of waiting for the next focus.
    private var lastManifestStamp: String?
    private var shownConfigProblem: String?
    private var shownSchemeNotice: PinyinScheme?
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
    /// The ghost is showing as its own preedit (not on the auxiliary line, not displaced by the
    /// panel's input line).
    private var ghostShown = false
    /// Who holds the auxiliary line now — the one line under the field this shell has. Every
    /// showing and clearing of it goes through this, so a notice displacing the ghost or the hints
    /// (or the ghost displacing the hints) never leaves a flag claiming a line it no longer holds,
    /// and clearing one owner's line never erases another's.
    private enum AuxiliaryOwner { case none, hints, ghost, notice }
    private var auxiliaryOwner = AuxiliaryOwner.none
    /// The notice on the line now and its generation: a timed dismissal
    /// takes down only the notice it was scheduled for, never a newer
    /// one that replaced it.
    private var noticeText: String?
    private var noticeGeneration = 0
    /// The panel's key hints line as last offered (the panel's bottom line, as the Mac draws the
    /// footer's keys there), whether or not it holds the auxiliary line now: displaced by the
    /// ghost, it comes back when the ghost leaves the line.
    private var hintsLine: String?
    private var panelPreeditShown = false
    /// The panel's highlighted row, while it shows rows: what ⌃⌦ deletes (the session's delete, as a
    /// right-click on the row sends it), remembered here because the key itself can't reach the
    /// composer on Linux (see `key`).
    private var panelHighlighted: Int?
    /// A result being typed out: its whole text, what of it is in the field so far, and its generation
    /// (a newer run, or an interruption, makes the older one's queued steps do nothing).
    /// `canDelete`: the client told surrounding text when the run started, so a slip's delete
    /// (`deleteSurroundingText`) will be honoured. Where it told none (an XIM client, one without
    /// the capability) the delete would be silently ignored — the wrong character would stay and
    /// the rest land after it — so such a run is planned without slips and settled without
    /// deleting: slower-looking, never corrupting.
    private var typeOut: (text: String, typed: String, generation: Int, canDelete: Bool)?
    private var typeOutGeneration = 0
    private var typeOutWork: DispatchWorkItem?

    public init(client: any IBusClient, services: SessionServices) {
        self.client = client
        loadSettings = services.loadSettings
        levelOneProvider = services.levelOne
        voiceSupportedProvider = services.voiceSupported
        usableLanguagesProvider = services.usableLanguages
        let learned = services.learned
        learnedStartingInputProvider = { learned.startingInput(in: $0) }
        let codingPacks = services.suggestions.codingPacks
        codeAvailableProvider = { config in
            guard let language = config.codingLanguage else { return false }
            return codingPacks().contains { $0.language == language }
        }
        clipboardHistory = services.clipboardHistory
        weekStats = services.weekStats
        // A field made is the shell awake: the daily update check is asked for (its own queue
        // decides whether one is due; asking costs this thread a lock and a dispatch at most).
        LinuxUpdateCheck.runIfDue()
        // The session's work answers through `deliver`: queued here, never handed in on the work's thread —
        // and the engine's loop is woken, so `pump` hands the answer in without waiting for another key.
        let queue = LockedBox<[SessionEvent]>([])
        let gate = gate
        // The composer's modifier roles are the shell's to set (the wire sets `.windows` for Windows;
        // the Mac's shell leaves the default, which is the Mac's): this shell's are `ModifierRoles.linux`,
        // and without this the session acts on the Mac's — its voice key fn, which no Linux keyboard
        // event can be, among them.
        let composer = Composer()
        composer.modifierRoles = .linux
        session = InputSession(composer: composer, services: services, deliver: { event in
            // An answer that lands after the bridge closed is dropped where it arrives: queued, it
            // would wake a taken-down engine and be handed to a session whose field is gone. The
            // check, the queueing and the wake are one claim on the gate, so an answer racing
            // `close` is either wholly before it (queued, woken, then cleared by the close) or
            // wholly after it (dropped, no wake called).
            gate.deliver { queue.withLock { $0.append(event) } }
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

    /// An answer for the session, queued from wherever it was made (a clipboard read, a dictation, a
    /// timer), and the engine's loop woken for it — dropped whole where the bridge has closed, as
    /// `deliver` drops the session's own work's answers.
    private func enqueue(_ event: SessionEvent) {
        gate.deliver { inboxBox.withLock { $0.append(event) } }
    }

    /// Everything the field told and everything queued for it, dropped: the surrounding text and the
    /// content type (the next field tells its own; what this one said must not be read as the next
    /// one's — a password field's text under an ordinary field's name, or the other way), the
    /// after-key commits, the queued answers and actions, and the ghost and panel state. Called at
    /// every focus change, reset and close, under the lock.
    ///
    /// A reset of the field that still holds the focus is the exception (`keepingField`): it is the
    /// same field, so what it told — the surrounding text, whether it is a password field — stands
    /// (the client and daemon dedup unchanged tellings, so dropping it left the field unread until
    /// the text or caret next moved), and the answers already queued for the session stand too: a
    /// timer that fired or a task's last update is not the composition's to drop, and the session
    /// itself drops what its cancel made stale (a clipboard answer, a cancelled dictation's end).
    private func clearFieldState(keepingField: Bool = false) {
        if !keepingField {
            surrounding = nil
            passwordField = nil
            focusedApp = nil
            fieldInput = nil
            loadingEscaped = false
        }
        loadingHoldWork?.cancel()
        loadingHoldWork = nil
        loadingHeldLetters = ""
        loadingHoldStartedAt = nil
        loadingSwitchTapOwed = false
        loadingShiftPressedAt = nil
        voiceNoticeWork?.cancel()
        voiceNoticeWork = nil
        voiceNoticeDismissWork?.cancel()
        voiceNoticeDismissWork = nil
        voiceKeyHeld = false
        noticeText = nil
        pendingSurrounding = nil
        pendingPasswordField = nil
        pendingSurroundingGeneration = -1
        pendingSurroundingAt = nil
        pendingPasswordGeneration = -1
        pendingPasswordAt = nil
        afterKey = []
        if !keepingField { inboxBox.withLock { $0 = [] } }
        actionsBox.withLock { $0 = [] }
        ghostText = nil
        hintsLine = nil
        if auxiliaryOwner != .none { client.updateAuxiliary("", visible: false) }
        auxiliaryOwner = .none
        if ghostShown { client.updateGhost("", visible: false) }
        ghostShown = false
        panelPreeditShown = false
        panelHighlighted = nil
    }

    private func cancelTimers() {
        for item in timers.values { item.cancel() }
        timers = [:]
    }

    // MARK: Events from IBus

    /// The field's text around the caret, as the client told it anew (`IBusEngine::set-surrounding-text`,
    /// forwarded by the C side; nil: it tells none now). What it says replaces what it said before, whole.
    public func surroundingTextChanged(_ surrounding: SurroundingText?) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        if focused {
            self.surrounding = surrounding
        } else {
            pendingSurrounding = surrounding
            pendingSurroundingGeneration = focusGeneration
            pendingSurroundingAt = pendingNow()
        }
    }

    /// What the field is for, as the C side tells it: only where the client actually set a content
    /// type — `IBusEngine::set-content-type` as it arrives (the GTK client sets the type before it
    /// focuses the field, so the telling is held for the focus that follows), and at a focus or reset
    /// the C side tells again the type the client set for this focus, where it set one. A field whose
    /// client never set a type is never told here at all: it stays untold, and is read as one the
    /// shell couldn't tell (the core's own rule: no command reads it) — the engine's cached default
    /// purpose 0 is not a telling, and is not forwarded as one. A password or a PIN purpose is a
    /// password field; any other purpose the client set is none.
    public func contentTypeChanged(purpose: UInt32, hints: UInt32 = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        let password = Self.isPasswordField(purpose: purpose, hints: hints)
        if focused {
            passwordField = password
        } else {
            pendingPasswordField = password
            pendingPasswordGeneration = focusGeneration
            pendingPasswordAt = pendingNow()
        }
    }

    /// Whether a content type says a private field: a PASSWORD or PIN purpose
    /// (IBusInputPurpose 8/9), or the PRIVATE hint (`IBUS_INPUT_HINT_PRIVATE`,
    /// 1<<11 — "the input method should not update personalized data"), which a
    /// client can set on a field whose purpose is ordinary. Either way the
    /// field's text is not read and nothing is learned from it: the safe side,
    /// as an untold field is treated.
    static func isPasswordField(purpose: UInt32, hints: UInt32) -> Bool {
        purpose == 8 || purpose == 9 || hints & (1 << 11) != 0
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
        guard !isClosed else { return }
        // The last field's telling and queued work go first; what this field already told before
        // the focus (the GTK order) is taken up, and a field that told nothing starts unknown —
        // never as whatever the field before it was.
        // Only this generation's fresh telling is this field's: a stale one
        // (no focus followed it) is dropped, not consumed by this field.
        func fresh(generation: Int, at: Date?) -> Bool {
            generation == focusGeneration
                && at.map { pendingNow().timeIntervalSince($0) <= Self.pendingLifetime } == true
        }
        let toldSurrounding = fresh(generation: pendingSurroundingGeneration,
                                    at: pendingSurroundingAt) ? pendingSurrounding : nil
        let toldPasswordField = fresh(generation: pendingPasswordGeneration,
                                      at: pendingPasswordAt) ? pendingPasswordField : nil
        focusGeneration += 1
        clearFieldState()
        surrounding = toldSurrounding
        passwordField = toldPasswordField
        focusedApp = app
        focused = true
        // Off the engine's thread: following the settings reads the config and the dictionary
        // folder and may write patches — no focus (and no key after it) waits for that. The
        // redeploy it queues drops sessions by generation, so typing meanwhile is safe.
        LinuxRimeFollow.followAsync()
        apply(session.handle(.focus(FieldInfo(app: app, secure: passwordField == true))).outputs)
        recordFieldInputIfReady()
        apply(session.tellBuiltinRenames())
        // What this field starts with, and what it must be told once: a
        // config that couldn't be read, a picked scheme whose data isn't
        // installed — neither silent, as both were.
        lastRimeSettings = LinuxRimeSettingsKey(loadSettings())
        lastManifestStamp = LinuxRimeFollow.manifestStamp()
        shownConfigProblem = nil
        shownSchemeNotice = nil
        // A field starting in English (its app learned it, its profile
        // says so, or it was left there) says so, with the way back:
        // nothing else in this shell shows the field's language, and a
        // field stranded in English read as Chinese being broken
        // (round 18). A standing problem below displaces it where both
        // are owed — the problem is the more important line.
        showLanguageNoticeIfNeeded()
        showStandingNotices()
    }

    /// The field lost the focus: what the session leaves running is ended — a dictation is cancelled
    /// (the Mac cancels its recording as its field deactivates), the ghost goes, and a type-out's rest
    /// has nowhere to go. Everything the field told and everything queued for it is dropped, so
    /// nothing of it is read or committed in the field that takes the focus next.
    public func focusOut() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        focused = false
        focusGeneration += 1
        apply(session.handle(.blur).outputs)
        cancelDictations()
        cancelTimers()
        dropTypeOut()
        clearFieldState()
    }

    /// The engine is being taken down: the field's session ends. Closed first, so an answer the
    /// session's work delivers from here on is dropped where it arrives and nothing wakes the
    /// engine again; idempotent, as a dispose may follow a disconnect's teardown.
    public func close() {
        // The gate first, and without the bridge's lock: closing waits out any
        // wake already claimed, and a wake may pump (the tests' does), which
        // needs that lock — holding it here would deadlock against the very
        // wake being waited for. Once the gate is closed no answer queues and
        // no wake is called again, whatever thread it arrives on.
        guard gate.closeAndWait() else { return }
        lock.lock()
        defer { lock.unlock() }
        focused = false
        focusGeneration += 1
        apply(session.handle(.close).outputs)
        cancelTimers()
        cancelDictations()
        dropTypeOut()
        clearFieldState()
    }

    /// IBus's reset: the composition is dropped, as the session's `cancel` drops it. The field keeps the
    /// focus, so a type-out is settled (its rest in at once), not dropped, and what the field told
    /// stands (`clearFieldState(keepingField:)`): the same field's selection and password state are
    /// not lost to a click or a caret move that changed neither, which no unchanged telling would
    /// restore. The C side also asks for the surrounding text anew and tells again the content type
    /// the client actually set for this focus — never a cached default, so an untold field stays
    /// untold and unread. A reset with no focus held is no field's: everything goes, as before.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        apply(session.handle(.cancel).outputs)
        interruptTypeOut()
        clearFieldState(keepingField: focused)
    }

    /// A key went down (or up) in the field: whether the session took it (false: IBus lets the application have it).
    /// A modifier's own press or release goes to the session as a `ModifierChange` and is never taken, as the Mac
    /// tells it; a key's release is not the session's at all.
    @discardableResult
    public func key(keyval: UInt32, keycode: UInt32, state: UInt32, characters: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return false }
        let modifiers = IBusKeyMapping.modifiers(of: state)
        if let modifier = IBusKeyMapping.modifierKey(of: keyval) {
            // The voice key's own state, which the session asks for when its hold timer fires
            // (`SessionServices.isVoiceKeyHeld`): the right Ctrl (0xFFE4), down or up by this very event.
            if keyval == 0xFFE4 {
                voiceKeyHeld = !IBusKeyMapping.isRelease(state)
                LinuxVoiceKeyState.shared.setHeld(voiceKeyHeld)
            }
            // The state IBus hands over is the one before this key's own event; the core wants the one after
            // (a press carries its modifier, a release does not), or every press reads as a release.
            let after = IBusKeyMapping.modifiers(
                of: IBusKeyMapping.stateAfterModifierEvent(keyval: keyval, state: state))
            let change = ModifierChange(key: modifier, modifiers: after,
                                        timestamp: ProcessInfo.processInfo.systemUptime)
            // A modifier's change is answered like any event (the Mac's controller applies its own):
            // the voice key's arming and stopping, a tap of Shift's switch, all ride on it. What the
            // field says goes with it, read as a key's is (`fieldWants(forModifiers:)`): an empty
            // context would leave the action key's tap reading a field it was never told of.
            let context = LinuxFieldReading.context(forModifiers: change, surrounding: surrounding,
                                                    passwordField: passwordField) {
                session.fieldWants(forModifiers: change, given: $0)
            }
            let inputBefore = session.composer.input
            noteLoadingSwitchTap(keyval: keyval, state: state, after: after)
            apply(session.handle(.modifiers(change, context)).outputs)
            recordFieldInputIfReady()
            // Switched out of Chinese: the core's notice names the mode
            // alone ("English"); the line also says how to get back, the
            // one thing a user stranded there needs (round 18).
            if session.composer.input != inputBefore {
                showLanguageNoticeIfNeeded()
            }
            // The voice key with voice on but no voice package: the session
            // never arms it then, so holding it said nothing at all. The
            // packaging promise is that it reports dictation unavailable —
            // once it has been held as long as dictation takes to start,
            // so a tap or a Ctrl shortcut doesn't nag, and the notice
            // dismisses itself (`scheduleVoiceNotice`).
            if keyval == 0xFFE4, !IBusKeyMapping.isRelease(state),
               after.subtracting([.control, .capsLock]).subtracting(.sides).isEmpty,
               loadSettings().voiceInput, !voiceSupportedProvider() {
                scheduleVoiceNotice()
            } else {
                // Released, or another modifier joined it: no hold, no notice.
                voiceNoticeWork?.cancel()
                voiceNoticeWork = nil
            }
            return false
        }
        // Any other key joining the voice key makes it a shortcut's:
        // the pending dictation-unavailable notice is cancelled. A key
        // joining Shift likewise makes its press no tap.
        if !IBusKeyMapping.isRelease(state) {
            voiceNoticeWork?.cancel()
            voiceNoticeWork = nil
            loadingShiftPressedAt = nil
            dismissLanguageNotice()
        }
        // A dead key or AltGr is the application's: the dead key starts the client's compose
        // sequence, and AltGr levels the next key — neither is a character for the session to
        // swallow, and neither is taken.
        if IBusKeyMapping.isDeadKey(keyval) || IBusKeyMapping.isAltGr(keyval) { return false }
        guard !IBusKeyMapping.isRelease(state) else { return false }
        // A key of the user's settles a type-out first: its rest goes in at once, as the Mac's typist
        // stops inserting the rest, and the key is then the session's as it would have been.
        interruptTypeOut()
        // A settings change reaches this field on its next key, not the
        // next field focused; and while the dictionaries deploy, a pinyin
        // letter is held with the loading notice, never put in as English.
        followRimeSettingsIfChanged()
        if case .starting = levelOneProvider() {
            if handleLoadingKey(keyval: keyval, characters: characters,
                                modifiers: modifiers) {
                return true
            }
        } else {
            loadingEscaped = false
            replayHeldLetters()
            applyLoadingSwitchTapOwed()
            fieldInput = session.composer.input
        }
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
        // A space picking an English word inside a command's draft
        // (`englishWordPickedBySpace`): the word it is about to put in,
        // remembered before the key so the space the pick consumed can
        // be given back after it (below).
        let pickedEnglish = Self.englishWordPickedBySpace(
            keyval: keyval, modifiers: modifiers, composer: session.composer)
        let response = session.handle(.key(event, context))
        apply(response.outputs)
        // The space was the pick, so it never reached the draft: in a
        // Chinese field `@reminder in 1 minute drink water` came out
        // `in1 minutedrinkwater`, stored with no due time because the
        // parser never saw the words apart (round 18, item 13). The
        // core's own separating space (`EnglishWordsEngine.spaceBefore`)
        // is switched off while a draft is written
        // (`InputSession.followBefore`: what is picked goes to the
        // draft, not the field), so the shell gives the space back:
        // one more space key, which the draft takes as the separator
        // it is, where the pick finished the composition and the word
        // stands at the draft's end without one. Not where Space is
        // the action key: there a second space would run the command.
        if let pickedEnglish, loadSettings().actionKey != .space,
           !session.composer.engineState.isComposing,
           session.composer.draft.hasSuffix(pickedEnglish) {
            let space = IBusKeyMapping.keyEvent(keyval: 0x20, keycode: keycode, state: 0, characters: " ")
            let spaceContext = LinuxFieldReading.context(
                for: space, surrounding: surrounding, passwordField: passwordField) {
                session.fieldWants(for: space, given: $0)
            }
            apply(session.handle(.key(space, spaceContext)).outputs)
        }
        recordFieldInputIfReady()
        showStandingNotices()
        return response.handled
    }

    /// The English word a plain space is about to pick inside a
    /// command's draft (a command written, or one @'s text), or nil:
    /// the composition's highlighted candidate, where it is an English
    /// word (ASCII letters, an apostrophe inside one) — a Chinese
    /// candidate takes no separating space, and outside a draft the
    /// core's own `spaceBefore` already separates English words in
    /// the field. What `key` gives the consumed space back for.
    static func englishWordPickedBySpace(keyval: UInt32, modifiers: Modifiers,
                                         composer: Composer) -> String? {
        guard keyval == 0x20, modifiers.subtracting(.capsLock).isEmpty,
              composer.draftCommand != nil || composer.oneAt != nil,
              composer.engineState.isComposing,
              composer.engineState.candidates.indices
                .contains(composer.engineState.highlighted)
        else { return nil }
        let word = composer.engineState
            .candidates[composer.engineState.highlighted].text
        guard !word.isEmpty,
              word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }),
              word.contains(where: \.isLetter)
        else { return nil }
        return word
    }

    /// The settings the Rime data is made from changed since this field
    /// last saw them (the characters, the scheme, fuzzy pinyin, shape
    /// codes — changed in the settings window while this field kept the
    /// focus): followed now, as a focus follows them, and the session
    /// told, so its scheme and characters are the new ones from this key
    /// on. Not mid-composition: the redeploy drops sessions, and a
    /// composition in flight is the user's; the next key with nothing
    /// composed follows instead (the last-seen value stands meanwhile).
    private func followRimeSettingsIfChanged() {
        guard !session.composer.isComposing else { return }
        // A personal-dictionary entry added while this field kept the
        // focus: followed now (its redeploy), as a focus follows it,
        // instead of the entry waiting for the next focus to exist.
        let manifest = LinuxRimeFollow.manifestStamp()
        if let lastManifestStamp, manifest != lastManifestStamp {
            LinuxRimeFollow.followAsync()
        }
        lastManifestStamp = manifest
        let now = LinuxRimeSettingsKey(loadSettings())
        guard let last = lastRimeSettings else {
            lastRimeSettings = now
            return
        }
        guard now != last else { return }
        lastRimeSettings = now
        shownSchemeNotice = nil
        LinuxRimeFollow.followAsync()
        apply(session.handle(.configChanged).outputs)
    }

    /// The input this field is in where level one stands, recorded for
    /// a redeploy in the same field; deployment landing also ends a
    /// loading hold's escape (the next stall holds, and escapes, afresh).
    private func recordFieldInputIfReady() {
        guard case .starting = levelOneProvider() else {
            fieldInput = session.composer.input
            loadingEscaped = false
            if fieldInput != .language(.chinese) {
                loadingHoldWork?.cancel()
                loadingHoldWork = nil
                loadingHeldLetters = ""
                loadingHoldStartedAt = nil
            }
            return
        }
    }

    /// This field's starting input, as the core decides it when level
    /// one stands (`Config.startingInput`: learned, profile, default).
    private func startingInput(_ config: Config) -> Input {
        config.startingInput(in: focusedApp,
                             among: usableLanguagesProvider(config.inputLanguages),
                             code: codeAvailableProvider(config),
                             learned: learnedStartingInputProvider(focusedApp))
    }

    /// A key while level one is still deploying. A plain letter in a
    /// field actually typing Chinese (its recorded input, or its
    /// starting input on a cold field — not merely a Chinese default
    /// over an English app), with no command draft it belongs to, is
    /// held with the loading notice instead of landing as English:
    /// the core's own answer then is the notice with the key passed
    /// through, and full pinyin's first typing on a cold start went in
    /// as Latin where the notice alone was easily missed. Held letters
    /// compose when deployment lands (`replayHeldLetters`), and escape
    /// as typed at `loadingHoldTimeout` if it stalls, after which
    /// letters pass through until it lands — never eaten forever.
    /// The keys that pick what the letters compose — Space, Return, a
    /// digit — are held with them, in order, and replayed with their
    /// meaning: a Space during deployment used to drop the held
    /// letters whole and go into the field alone, so `nihc` and Space
    /// on a scheme switch left a space and nothing else (round 18).
    /// English typing and command drafts are untouched: they don't
    /// wait for the dictionaries. True where the key was taken.
    private func handleLoadingKey(keyval: UInt32, characters: String,
                                  modifiers: Modifiers) -> Bool {
        // Backspace and Escape work on the held letters themselves.
        if !loadingHeldLetters.isEmpty, keyval == 0xFF08 {
            loadingHeldLetters.removeLast()
            if loadingHeldLetters.isEmpty {
                loadingHoldWork?.cancel()
                loadingHoldWork = nil
                loadingHoldStartedAt = nil
            }
            showNotice(LinuxEngineNotices.loadingDictionaries)
            return true
        }
        if !loadingHeldLetters.isEmpty, keyval == 0xFF1B {
            loadingHoldWork?.cancel()
            loadingHoldWork = nil
            loadingHeldLetters = ""
            loadingHoldStartedAt = nil
            return true
        }
        let config = loadSettings()
        let plain = modifiers.subtracting([.shift, .capsLock])
            .subtracting(.sides).isEmpty
        let plainLetter = plain
            && characters.count == 1
            && characters.first.map { $0.isASCII && $0.isLetter } == true
        // A picking key with letters held: Space or Return (the first
        // candidate, the letters as typed), or a digit (that candidate).
        // Held only behind letters — alone it is the field's, as before.
        let picking = plain && !loadingHeldLetters.isEmpty
            && (keyval == 0x20 || keyval == 0xFF0D || keyval == 0xFF8D
                || (0x31...0x39).contains(keyval))
        guard plainLetter || picking, !loadingEscaped,
              config.inputLanguages.contains(.chinese),
              (fieldInput ?? startingInput(config)) == .language(.chinese),
              !session.composer.isLevelTwo, session.composer.draft.isEmpty
        else {
            // The user moved on (a command, English, a shortcut): the
            // held letters are stale and go, never replayed into
            // whatever this key starts.
            if !(plainLetter || picking) || !session.composer.draft.isEmpty {
                loadingHoldWork?.cancel()
                loadingHoldWork = nil
                loadingHeldLetters = ""
                loadingHoldStartedAt = nil
            }
            return false
        }
        // What the held sequence keeps of this key: a letter or digit
        // itself, a space, a return — replayed as that key, and put in
        // as typed if the hold escapes.
        let held = keyval == 0x20 ? " "
            : (keyval == 0xFF0D || keyval == 0xFF8D) ? "\r" : characters
        let now = loadingNow()
        if let started = loadingHoldStartedAt, now - started >= loadingHoldTimeout {
            escapeLoadingHold(extra: held)
            return true
        }
        if loadingHoldStartedAt == nil {
            loadingHoldStartedAt = now
            scheduleLoadingEscape(startedAt: now)
        }
        loadingHeldLetters += held
        showNotice(LinuxEngineNotices.loadingDictionaries)
        return true
    }

    /// The hold's timeout, on the engine's thread through `pump` as a
    /// type-out's steps are: deployment landed meanwhile, the held
    /// letters compose; still stalled, they escape as typed.
    private func scheduleLoadingEscape(startedAt: TimeInterval) {
        loadingHoldWork?.cancel()
        let generation = focusGeneration
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            gate.deliver {
                actionsBox.withLock { actions in
                    actions.append { [weak self] in
                        self?.loadingHoldTimedOut(generation: generation,
                                                  startedAt: startedAt)
                    }
                }
            }
        }
        loadingHoldWork = item
        DispatchQueue.global().asyncAfter(deadline: .now() + loadingHoldTimeout,
                                          execute: item)
    }

    private func loadingHoldTimedOut(generation: Int, startedAt: TimeInterval) {
        guard generation == focusGeneration, focused,
              loadingHoldStartedAt == startedAt, !loadingHeldLetters.isEmpty
        else { return }
        if case .starting = levelOneProvider() {
            escapeLoadingHold(extra: "")
        } else {
            loadingEscaped = false
            replayHeldLetters()
            applyLoadingSwitchTapOwed()
            recordFieldInputIfReady()
        }
    }

    /// The held letters (and `extra`, the letter that crossed the
    /// timeout) go in as typed, said plainly; later letters pass
    /// through until deployment lands (`loadingEscaped`).
    private func escapeLoadingHold(extra: String) {
        let letters = loadingHeldLetters + extra
        loadingHoldWork?.cancel()
        loadingHoldWork = nil
        loadingHeldLetters = ""
        loadingHoldStartedAt = nil
        loadingEscaped = true
        if !letters.isEmpty { client.commitText(letters) }
        showNotice(LinuxEngineNotices.dictionariesStillLoading)
    }

    /// Deployment landed with letters held: they compose as if typed
    /// now, ahead of the key that found level one ready.
    private func replayHeldLetters() {
        guard !loadingHeldLetters.isEmpty else { return }
        let letters = loadingHeldLetters
        loadingHoldWork?.cancel()
        loadingHoldWork = nil
        loadingHeldLetters = ""
        loadingHoldStartedAt = nil
        for letter in letters {
            // A held picking key replays as itself: Space picks the first
            // candidate, Return the letters as typed, a digit its row.
            let keyval: UInt32 = letter == " " ? 0x20
                : letter == "\r" ? 0xFF0D
                : letter.unicodeScalars.first?.value ?? 0
            let event = IBusKeyMapping.keyEvent(
                keyval: keyval,
                keycode: 0, state: 0, characters: String(letter))
            let context = LinuxFieldReading.context(
                for: event, surrounding: surrounding,
                passwordField: passwordField) {
                session.fieldWants(for: event, given: $0)
            }
            apply(session.handle(.key(event, context)).outputs)
        }
    }

    /// A switch-key tap seen while the dictionaries deploy, remembered
    /// for when they land (`loadingSwitchTapOwed`): a tap of Shift where
    /// Shift is the switch key (`Config.switchKey`), a press of Caps
    /// Lock where it is. The session is told of the key as usual too —
    /// with no engine it switches nothing — and where deployment lands
    /// between the press and the release, the session's own tap stands
    /// and nothing is owed.
    private func noteLoadingSwitchTap(keyval: UInt32, state: UInt32, after: Modifiers) {
        guard case .starting = levelOneProvider() else {
            loadingShiftPressedAt = nil
            return
        }
        let switchKey = loadSettings().switchKey
        if keyval == 0xFFE5, !IBusKeyMapping.isRelease(state), switchKey == .capsLock {
            loadingSwitchTapOwed = true
            return
        }
        guard keyval == 0xFFE1 || keyval == 0xFFE2, switchKey == .shift else {
            // Another modifier joining makes a Shift press no tap.
            loadingShiftPressedAt = nil
            return
        }
        if !IBusKeyMapping.isRelease(state) {
            loadingShiftPressedAt = after.subtracting([.shift, .capsLock])
                .subtracting(.sides).isEmpty
                ? ProcessInfo.processInfo.systemUptime : nil
        } else if let pressedAt = loadingShiftPressedAt,
                  // The core's tap window (`Composer.shiftTapWindow`, half a second).
                  ProcessInfo.processInfo.systemUptime - pressedAt <= 0.5,
                  after.subtracting([.capsLock]).subtracting(.sides).isEmpty {
            loadingSwitchTapOwed = true
            loadingShiftPressedAt = nil
        } else {
            loadingShiftPressedAt = nil
        }
    }

    /// The switch tap owed from deployment, replayed now that level one
    /// stands: the switch key pressed and released, as the session
    /// reads a tap, so the field changes language as the user asked
    /// while the dictionaries prepared.
    private func applyLoadingSwitchTapOwed() {
        guard loadingSwitchTapOwed else { return }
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

    /// The field's language said on the auxiliary line where it isn't
    /// Chinese and Chinese is on: the mode, and the switch key that
    /// brings Chinese back. Nothing in this shell otherwise shows which
    /// language a field is in — no panel property, no chip — so a field
    /// in English was indistinguishable from Chinese being broken, and
    /// the way back undiscoverable (round 18). At a focus, and after a
    /// switch out of Chinese; the next panel or ghost rendering takes
    /// the line back, as any notice's.
    private func showLanguageNoticeIfNeeded() {
        let config = loadSettings()
        guard config.inputLanguages.contains(.chinese),
              config.inputLanguages.count > 1 else { return }
        let input = fieldInput ?? startingInput(config)
        guard input != .language(.chinese) else { return }
        showNotice(Self.languageHint(switchKey: config.switchKey))
        languageNoticeUp = true
    }

    /// The language notice down, where it is up: the user is typing, or
    /// the ghost is showing — the line is theirs again. What it displaced
    /// (the hints, the ghost on the line) comes back, as a timed
    /// notice's dismissal restores it.
    private func dismissLanguageNotice() {
        guard languageNoticeUp else { return }
        languageNoticeUp = false
        guard auxiliaryOwner == .notice else { return }
        noticeText = nil
        if let hintsLine {
            client.updateAuxiliary(hintsLine, visible: true)
            auxiliaryOwner = .hints
        } else if ghostText != nil, panelPreeditShown {
            auxiliaryOwner = .none
            renderGhost()
        } else {
            client.updateAuxiliary("", visible: false)
            auxiliaryOwner = .none
        }
    }

    /// The way back to Chinese, named by the switch key in force.
    static func languageHint(switchKey: SwitchKey) -> String {
        switchKey == .capsLock
            ? tr("英文 · 按 Caps Lock 切回中文", "English · press Caps Lock for Chinese")
            : tr("英文 · 单按 Shift 切回中文", "English · tap Shift for Chinese")
    }

    /// The dictation-unavailable notice, once the voice key has been
    /// held alone for `voiceNoticeDelay`: a tap or a shortcut cancels
    /// it (`key`), and it dismisses itself after `voiceNoticeLifetime`
    /// instead of standing on the line forever.
    private func scheduleVoiceNotice() {
        voiceNoticeWork?.cancel()
        let generation = focusGeneration
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            gate.deliver {
                actionsBox.withLock { actions in
                    actions.append { [weak self] in
                        self?.showVoiceNotice(generation: generation)
                    }
                }
            }
        }
        voiceNoticeWork = item
        DispatchQueue.global().asyncAfter(deadline: .now() + voiceNoticeDelay,
                                          execute: item)
    }

    private func showVoiceNotice(generation: Int) {
        guard generation == focusGeneration, focused,
              voiceKeyHeld,
              loadSettings().voiceInput, !voiceSupportedProvider()
        else { return }
        showNotice(LinuxEngineNotices.dictationUnavailable)
        let notice = noticeGeneration
        voiceNoticeDismissWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            gate.deliver {
                actionsBox.withLock { actions in
                    actions.append { [weak self] in
                        self?.dismissNotice(generation: notice)
                    }
                }
            }
        }
        voiceNoticeDismissWork = item
        DispatchQueue.global().asyncAfter(deadline: .now() + voiceNoticeLifetime,
                                          execute: item)
    }

    /// A timed notice's dismissal: only the notice it was scheduled
    /// for, and what it displaced (the hints, the ghost) comes back.
    private func dismissNotice(generation: Int) {
        guard auxiliaryOwner == .notice, noticeGeneration == generation else { return }
        noticeText = nil
        if let hintsLine {
            client.updateAuxiliary(hintsLine, visible: true)
            auxiliaryOwner = .hints
        } else if ghostText != nil, panelPreeditShown {
            auxiliaryOwner = .none
            renderGhost()
        } else {
            client.updateAuxiliary("", visible: false)
            auxiliaryOwner = .none
        }
    }

    /// The standing problems this field is told once: the config file
    /// couldn't be read (its path, and that defaults are in use), else a
    /// picked scheme whose data isn't installed (full pinyin types
    /// meanwhile). After the panel's own line, so it is the line seen;
    /// once a focus, so typing isn't nagged on every key.
    private func showStandingNotices() {
        if let problem = configProblemProvider() {
            guard shownConfigProblem != problem else { return }
            shownConfigProblem = problem
            showNotice(problem)
            return
        }
        shownConfigProblem = nil
        let scheme = loadSettings().typedPinyin
        guard shownSchemeNotice != scheme, !schemeMissingFiles(scheme).isEmpty else { return }
        shownSchemeNotice = scheme
        showNotice(LinuxSchemeData.unavailableNotice(for: scheme))
    }

    /// A row of the candidate table was clicked, by its index in the rows last shown.
    public func candidateClicked(_ index: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        interruptTypeOut()
        apply(session.handle(.pick(index)).outputs)
    }

    /// A row of the candidate table was right-clicked, by its index in the rows last shown: the
    /// session deletes the candidate on it (the Mac's right-click on a row), as ⌃⌦ on the
    /// highlighted row does from the keyboard.
    public func candidateDeleted(_ index: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        interruptTypeOut()
        apply(session.handle(.delete(index)).outputs)
    }

    /// What was to go in once the key being answered was done, done now (the C side calls this as its key callback
    /// returns). Only this focus's: a commit queued for a field the user has left is dropped, never
    /// put into the field that took its place.
    public func flushAfterKey() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { afterKey = []; return }
        let pending = afterKey.filter { $0.generation == focusGeneration }
        afterKey = []
        pending.forEach { $0.commit() }
    }

    /// The session's work's answers, handed in: called on the engine's thread (the C side's idle callback, woken by
    /// `onWake`; a headless caller by hand). The shell's own queued work (a type-out's steps) is run
    /// here too, on the same thread and lock, as it comes due.
    /// How many queued events and actions one `pump` hands in before waking the loop again.
    static let pumpLimit = 64

    public func pump() {
        lock.lock()
        defer { lock.unlock() }
        if isClosed {
            // A wake that was already queued when the bridge closed: what it would hand in is dropped.
            inboxBox.withLock { $0 = [] }
            actionsBox.withLock { $0 = [] }
            return
        }
        // A bounded number a pump, then the loop is woken again for the rest: a session whose
        // work answers in a flood (or answers its own answers) must not hold the engine's main
        // loop — and every key behind it — hostage in one idle callback.
        var budget = Self.pumpLimit
        while budget > 0 {
            if isClosed {
                inboxBox.withLock { $0 = [] }
                actionsBox.withLock { $0 = [] }
                return
            }
            let events = inboxBox.withLock { events -> [SessionEvent] in
                let taken = Array(events.prefix(budget))
                events.removeFirst(taken.count)
                return taken
            }
            budget -= events.count
            let actions = actionsBox.withLock { actions -> [() -> Void] in
                let taken = Array(actions.prefix(budget))
                actions.removeFirst(taken.count)
                return taken
            }
            budget -= actions.count
            if events.isEmpty && actions.isEmpty { return }
            for event in events {
                if case let .voice(update) = event { voiceDelivered(update) }
                apply(session.handle(event).outputs)
            }
            for action in actions { action() }
        }
        // More is queued than one pump may do: wake the loop for another idle turn.
        let more = inboxBox.withLock { !$0.isEmpty } || actionsBox.withLock { !$0.isEmpty }
        if more { gate.wakeOnly() }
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
        // A stack, not recursion: an output that asks the field a question (`readField` and its kin)
        // is answered by handing the session an event, whose own outputs may ask again — answered
        // by pushing them on the stack, in the order recursion would have done them, so a session
        // that asks in a chain cannot grow the engine thread's stack with it.
        var pending = Array(outputs.reversed())
        while let output = pending.popLast() {
            switch output {
            case let .commit(text):
                interruptTypeOut()
                client.commitText(text)
            case let .commitAfterKey(text):
                afterKey.append((generation: focusGeneration, commit: { [client] in client.commitText(text) }))
            case let .checkNextReplace(next):
                check = next
            case let .replace(text, range):
                interruptTypeOut()
                if let check, let range {
                    // The range read back first, in the text the client last told (`ReplacementCheck`, as the
                    // Mac reads it back): the replacement only where it still holds what the session expects
                    // there; where it reads back nothing (no surrounding text told), the plain insertion.
                    _ = check.apply(text, range: range,
                                    read: { passwordField != true ? surrounding?.substring(atUTF16: $0) : nil },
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
                showNotice(text)
            case let .noticeElsewhere(text, _, _):
                showNotice(text)
            case let .open(item):
                if !LinuxOpen.open(item) {
                    log("the picked item couldn't be opened")
                    showNotice(tr("打不开这个项目", "That couldn't be opened"))
                }
            case let .openAgent(id):
                // A background task picked in `@tasks`: opened in a terminal, as the Mac opens it
                // (the monitor's own attach/resume choice).
                LinuxAgentMonitor.shared.open(id)
            case let .openSettings(place):
                if !settingsOpener(place) {
                    // `@settings` (no place) was counted for the week as
                    // it was picked; a window that couldn't be opened
                    // didn't run, so the count comes back out — success
                    // is what counts. `@stats` (the week page) is never
                    // counted, and a failure's fix-it page ran no command
                    // of its own; a field nothing may leave counted
                    // nothing either (`nothingLeavesDevice`, the core's
                    // own gate on the count).
                    if place == nil, !session.nothingLeavesDevice() {
                        weekStats.undoCommandRun(id: Command.settings.name, source: .builtIn)
                    }
                    log("the settings window couldn't be started")
                    showNotice(tr("设置窗口打不开", "The settings window couldn't be opened"))
                }
            case let .copy(text):
                // Off the engine's thread, and a copy that didn't land is logged, not assumed.
                LinuxClipboard.set(text) { [weak self] landed in
                    if !landed { self?.log("a copy couldn't be put on the clipboard") }
                }
            case let .readClipboard(id):
                // The read waits for its tool, so it is answered from a background queue and handed in
                // through the inbox, as the session's own work's answers are — never on the engine's thread.
                clipboardReader { [weak self] content in
                    self?.enqueue(.clipboard(content, id: id))
                }
            case .keyboardLayout:
                break  // IBus switches layouts itself; there is no per-field override to give it.
            case let .startTimer(id, seconds):
                startTimer(id, after: seconds)
            case let .readField(id, focus):
                pending.append(contentsOf: send(.field(
                    LinuxFieldReading.contextAfterPause(id: id, surrounding: surrounding,
                                                        passwordField: passwordField),
                    id: id, focus: focus)).reversed())
            case let .readPasswordField(focus):
                // The content type's word, where it has spoken; nil where it never has (the shell can't tell).
                pending.append(contentsOf: send(.passwordField(passwordField ?? (surrounding != nil ? false : nil), focus: focus)).reversed())
            case let .readSelection(id):
                // The selection, only in a field told to be no password field (`read`'s gate).
                pending.append(contentsOf: send(.selection(
                    passwordField != true ? LinuxFieldReading.selection(surrounding) : nil,
                    id: id)).reversed())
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

    /// A notice on the auxiliary line: it displaces the ghost or the hints there (their flags
    /// say so at once), and the next panel or ghost rendering takes the line back.
    private func showNotice(_ text: String) {
        let line = LinuxPanelLine.linuxWording(text)
        client.updateAuxiliary(line, visible: true)
        auxiliaryOwner = .notice
        noticeText = line
        noticeGeneration += 1
        languageNoticeUp = false
    }

    /// The panel as IBus shows it: the input line as the preedit, the rows as the candidate table. Nothing marked in
    /// the field, as the product has it everywhere. The preedit is shared with the ghost: while the
    /// panel's input holds it, the ghost waits on the auxiliary line; when the input goes, the ghost
    /// comes back to the preedit (`renderGhost`, called on every panel change so the ghost actually
    /// moves, not only when the ghost itself changes).
    private func showPanel(_ model: PanelModel?) {
        guard let model else {
            client.updatePreedit("", cursor: 0, visible: false)
            client.updateCandidates([], highlighted: nil, visible: false, horizontal: false)
            panelPreeditShown = false
            panelHighlighted = nil
            updateKeyHints(nil)
            renderGhost()
            return
        }
        if let input = model.input {
            let text = input.prompt + input.text
            let cursor = Self.preeditCursor(prompt: input.prompt, text: input.text, caret: input.caret)
            client.updatePreedit(text, cursor: cursor, visible: true)
            panelPreeditShown = true
            ghostShown = false  // the preedit is the panel's now; the ghost moves below
            renderGhost()
        } else {
            client.updatePreedit("", cursor: 0, visible: false)
            panelPreeditShown = false
            renderGhost()
        }
        let rows = model.rows.map { (text: $0.text, comment: $0.comment) }
        panelHighlighted = rows.isEmpty ? nil : model.highlighted
        client.updateCandidates(rows, highlighted: model.highlighted, visible: !rows.isEmpty, horizontal: model.horizontal)
        updateKeyHints(model)
    }

    /// The preedit cursor IBus is handed: in Unicode scalars, as IBus counts them, where the
    /// panel's caret counts Characters — a grapheme of several scalars (a combining mark, a
    /// ZWJ sequence) must not leave the cursor inside it. A caret past the text is kept at its end.
    static func preeditCursor(prompt: String, text: String, caret: Int?) -> Int {
        let caret = min(max(0, caret ?? text.count), text.count)
        return prompt.unicodeScalars.count + text.prefix(caret).unicodeScalars.count
    }

    /// The panel's bottom line: IBus has no footer to draw, so the line
    /// goes on the auxiliary text — the one line under the field this
    /// shell has — while the panel shows, and comes down with it. The
    /// line is the panel's status and then its footer (`LinuxPanelLine`:
    /// the status — an AI failure's reason above all — shows whether or
    /// not `Config.keyHints` is on; only the footer is the hints'). The
    /// ghost on that line displaces it (it is kept in `hintsLine` and
    /// comes back when the ghost leaves); a notice it displaces in turn.
    private func updateKeyHints(_ model: PanelModel?) {
        hintsLine = model.flatMap {
            LinuxPanelLine.compose($0, keyHints: loadSettings().keyHints)
        }
        if let hintsLine {
            if auxiliaryOwner != .ghost {
                client.updateAuxiliary(hintsLine, visible: true)
                auxiliaryOwner = .hints
            }
        } else if auxiliaryOwner == .hints {
            client.updateAuxiliary("", visible: false)
            auxiliaryOwner = .none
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
            if auxiliaryOwner == .ghost {
                auxiliaryOwner = .none
                restoreHints()
            }
            if ghostShown {
                ghostShown = false
                if !panelPreeditShown { client.updateGhost("", visible: false) }
            }
            return
        }
        if panelPreeditShown {
            client.updateAuxiliary(ghostText, visible: true)
            auxiliaryOwner = .ghost
            ghostShown = false
        } else {
            // The ghost is the field's work now: a language notice still
            // on the line comes down for it.
            dismissLanguageNotice()
            if auxiliaryOwner == .ghost {
                auxiliaryOwner = .none
                restoreHints()
            }
            client.updateGhost(ghostText, visible: true)
            ghostShown = true
        }
    }

    /// The hints line back on the auxiliary line the ghost just left, where the panel still
    /// offers one; else the line comes down.
    private func restoreHints() {
        if let hintsLine {
            client.updateAuxiliary(hintsLine, visible: true)
            auxiliaryOwner = .hints
        } else {
            client.updateAuxiliary("", visible: false)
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
                self?.enqueue(.voice(update))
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
                LinuxClipboard.setImage(data) { [weak self] landed in
                    if !landed { self?.log("a kept image couldn't be put on the clipboard") }
                }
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
        // Slips need their delete honoured: only a client that told surrounding text can be
        // asked (`typeOut.canDelete`). Without it the plan is the plain one — no wrong character
        // is ever put in that nothing can take back.
        let canDelete = surrounding != nil
        let steps = TypeOut.plan(for: text, rate: settings.typeOutRate, varies: settings.typeOutVaries,
                                 mistakes: settings.typeOutMistakes && canDelete).flatMap(\.steps)
        typeOutGeneration += 1
        typeOut = (text: text, typed: "", generation: typeOutGeneration, canDelete: canDelete)
        scheduleTypeOut(steps, at: 0, generation: typeOutGeneration)
    }

    private func scheduleTypeOut(_ steps: [TypeOut.Step], at index: Int, generation: Int) {
        guard index < steps.count else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            gate.deliver {
                actionsBox.withLock { $0.append { [weak self] in self?.typeOutStep(steps, at: index, generation: generation) } }
            }
        }
        typeOutWork = item
        DispatchQueue.global().asyncAfter(deadline: .now() + steps[index].delay, execute: item)
    }

    /// One step, on the engine's thread (through `pump`): a character in (a slip's wrong one too), a
    /// slip's delete, or its fix (the wrong one out, the right one in); then the next step is timed.
    /// A delete takes out exactly the last character typed, counted in Unicode scalars as IBus
    /// counts them (a grapheme may be several) — and only where this run may delete at all, and
    /// only what it typed: never a character of the user's.
    private func typeOutStep(_ steps: [TypeOut.Step], at index: Int, generation: Int) {
        guard var current = typeOut, current.generation == generation else { return }
        func deleteLastTyped() {
            guard current.canDelete, let last = current.typed.last else { return }
            let scalars = String(last).unicodeScalars.count
            client.deleteSurroundingText(offset: -scalars, count: scalars)
            current.typed.removeLast()
        }
        switch steps[index].stroke {
        case let .type(character):
            client.commitText(character)
            current.typed += character
        case .delete:
            deleteLastTyped()
        case let .correct(character):
            deleteLastTyped()
            client.commitText(character)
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
    /// Where the run may not delete (no surrounding text told), it was planned without slips, so
    /// what is typed is a prefix of the text and the rest simply follows it: nothing is deleted,
    /// and nothing wrong is left behind either.
    private func interruptTypeOut() {
        guard let current = typeOut else { return }
        typeOut = nil
        typeOutWork?.cancel()
        typeOutWork = nil
        let typed = Array(current.typed), whole = Array(current.text)
        var common = 0
        while common < min(typed.count, whole.count), typed[common] == whole[common] { common += 1 }
        if current.canDelete, typed.count > common {
            // Counted in Unicode scalars, as IBus counts the characters it takes out.
            let scalars = typed[common...].reduce(0) { $0 + String($1).unicodeScalars.count }
            client.deleteSurroundingText(offset: -scalars, count: scalars)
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
        // A range is taken out only in a field told to be no password field: in any other the
        // surrounding text is not read, and deleting by it could take out text nobody read.
        guard passwordField != true, let surrounding else {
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

    /// Hands the session an answer it asked for, and gives back what it answers with, for `apply`'s
    /// stack to do in order. Nothing where the bridge has closed: a question asked as it closes is
    /// not answered into a session whose field is gone.
    private func send(_ event: SessionEvent) -> [SessionOutput] {
        guard !isClosed else { return [] }
        return session.handle(event).outputs
    }

    private func startTimer(_ id: TimerID, after seconds: TimeInterval) {
        timers[id]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.enqueue(.timer(id))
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
