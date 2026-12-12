import AllInOneIMECore
import Foundation

/// Watches the clipboard from the engine process and keeps the store: a poll on its own queue (never the
/// engine's main thread — a read waits for its tool, the core's rule 6). What the clipboard held when the
/// watch starts is not recorded (it was copied before the engine ran; the panel still shows it, from the
/// read the session asks for), and while the setting is off the store is emptied and the clipboard
/// isn't even read.
///
/// One look costs one targets query where a tool can answer it: that says whether the copy is
/// concealed (never recorded, and its content never read), whether an image is offered at all,
/// and whether the offer changed. The image itself — the expensive read, and its SHA — is taken
/// only when the offer or the text changed, with a slow backstop look for a same-offer image
/// copy; a re-read image is compared by size and bytes before it is hashed. A failed read is not
/// an empty clipboard: the last-seen state stands and the next look retries.
public final class LinuxClipboardRecorder: @unchecked Sendable {
    /// How often the clipboard is looked at: a copy is in the history within this of being made.
    public static let pollInterval: TimeInterval = 0.6
    /// Every this many looks the image is re-read even when nothing else changed, so copying a
    /// second screenshot over a first (same targets, no text) is still caught, within seconds.
    static let imageBackstopPolls = 10

    private let store: ClipboardHistoryStore
    private let read: @Sendable () -> ClipboardRead<String>
    private let readImage: @Sendable () -> ClipboardRead<Data>
    private let targets: @Sendable () -> [String]?
    private let canRead: @Sendable () -> Bool
    private let loadConfig: @Sendable () -> Config
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var lastSeen: String?
    private var lastImageID: String?
    private var lastImageBytes: Data?
    private var lastTargets: [String]?
    private var pollsSinceImageRead = 0
    private var seeded = false
    private var running = false

    public init(store: ClipboardHistoryStore,
                read: @escaping @Sendable () -> ClipboardRead<String> = { LinuxClipboard.readTextUnchecked(polling: true) },
                readImage: @escaping @Sendable () -> ClipboardRead<Data> = { LinuxClipboard.readImageUnchecked(polling: true) },
                targets: @escaping @Sendable () -> [String]? = { LinuxClipboard.targets(polling: true) },
                canRead: @escaping @Sendable () -> Bool = {
                    LinuxClipboard.canPoll
                },
                loadConfig: @escaping @Sendable () -> Config = { LinuxConfigCache.shared.load() },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.read = read
        self.readImage = readImage
        self.targets = targets
        self.canRead = canRead
        self.loadConfig = loadConfig
        self.now = now
    }

    /// What the clipboard held at the last look, if it held text.
    public var currentClipboardText: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastSeen
    }

    /// The id (its data's digest) of the image the clipboard held at the last look, if it held one.
    public var currentClipboardImageID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastImageID
    }

    /// Whether a history is being kept, said honestly: off in the settings, or no tool to read
    /// the clipboard with, is not `recording`.
    public var state: ClipboardHistoryState {
        guard loadConfig().clipboardHistoryOn, canRead() else { return .unavailable }
        return .recording
    }

    /// Starts the poll (once; later calls do nothing). Called as the first engine is made, so the watch
    /// lives exactly as long as the engine process does.
    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        schedule()
    }

    private func schedule() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.pollInterval) { [weak self] in
            guard let self else { return }
            pollOnce()
            schedule()
        }
    }

    /// One look, as the poll takes it (a test drives it by hand). Text and image are both kept
    /// when a copy carries both (a screenshot with its caption, a browser's image copy): the
    /// image stands first, the text beside it.
    public func pollOnce() {
        let config = loadConfig()
        guard config.clipboardHistoryOn else {
            lock.lock()
            seeded = false
            lastSeen = nil
            lastImageID = nil
            lastImageBytes = nil
            lastTargets = nil
            lock.unlock()
            if !store.isEmpty { store.clear() }
            return
        }
        // No focus-safe way to read (GNOME without XWayland tools: `wl-paste`
        // would take keyboard focus several times a second — the tool choice
        // in `LinuxClipboard` already withholds it): don't spawn anything at
        // all this look. The state already says unavailable.
        guard canRead() else { return }
        let offered = targets()
        guard let offered else {
            // No tool can list the offer (xsel alone): a concealed copy cannot
            // be told from any other, so nothing is recorded — recording blind
            // would keep password managers' copies. The state says unavailable
            // for the same reason (`canRead`).
            return
        }
        if LinuxClipboard.isConcealed(offered) {
            // A password manager's copy: its content is not read, not kept, and not held as
            // the current clipboard either.
            lock.lock()
            seeded = true
            lastSeen = nil
            lastImageID = nil
            lastImageBytes = nil
            lastTargets = offered
            lock.unlock()
            return
        }
        let textRead = read()
        if case .failed = textRead { return }  // transient: keep the last-seen state, retry next look
        let text: String?
        switch textRead {
        case let .value(value): text = value
        case .empty, .tooLarge: text = nil
        case .concealed:
            lock.lock()
            seeded = true
            lastSeen = nil
            lock.unlock()
            return
        case .failed: return
        }
        // A failed image read keeps the last image state and doesn't hold the text hostage.
        let image = imageForThisLook(offered: offered, text: text)
        // The offer rechecked after the reads: a copy that landed between the
        // targets query and the read (concealed, or anything else) is not this
        // look's to record under the earlier offer's clean bill. Discarded
        // whole; the next look reads the new offer.
        let after = targets()
        if let after, LinuxClipboard.isConcealed(after) {
            lock.lock()
            seeded = true
            lastSeen = nil
            lastImageID = nil
            lastImageBytes = nil
            lastTargets = after
            lock.unlock()
            return
        }
        guard let after, Set(after) == Set(offered) else { return }
        lock.lock()
        let first = !seeded
        seeded = true
        let changed = text != lastSeen
        lastSeen = text
        lastTargets = offered
        var imageChanged = false
        var newImage: Data?
        switch image {
        case let .value(data):
            // Size, then bytes, then — only for a genuinely new image — the hash.
            if data != lastImageBytes {
                newImage = data
                lastImageBytes = data
                lastImageID = LinuxSHA256.hexDigest(of: data)
                imageChanged = true
            }
        case .empty, .tooLarge, .concealed:
            imageChanged = lastImageID != nil
            lastImageID = nil
            lastImageBytes = nil
        case .failed:
            break
        }
        lock.unlock()
        guard !first else { return }
        if changed, let text, Self.isRecordable(text) {
            store.record(text: text, at: now(), keeping: config.clipboardHistoryKept)
        }
        if imageChanged, let newImage {
            store.record(image: newImage, at: now(), keeping: config.clipboardHistoryKept)
        }
    }

    /// The image for this look, or `.empty` when none is offered, or the last image re-said as
    /// unchanged (`.value` of the same bytes, which the caller compares away) when reading it
    /// again would only repeat the last look: the offer and the text both unchanged and the
    /// backstop not due. With no targets tool the offer is unknown, so the image is read.
    private func imageForThisLook(offered: [String]?, text: String?) -> ClipboardRead<Data> {
        guard let offered else { return readImage() }
        guard offered.contains("image/png") else { return .empty }
        lock.lock()
        pollsSinceImageRead += 1
        let due = offered != lastTargets || text != lastSeen
            || pollsSinceImageRead >= Self.imageBackstopPolls
        let known = lastImageBytes
        if due { pollsSinceImageRead = 0 }
        lock.unlock()
        if due { return readImage() }
        return known.map { .value($0) } ?? readImage()
    }

    /// A copy worth keeping: not blank, and no longer than the core keeps (`ClipboardHistoryItem.maxLength`).
    static func isRecordable(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= ClipboardHistoryItem.maxLength
    }
}

/// The shared history the engine's services hand every session, and the builder a test hands a session of
/// its own (a store in a temporary directory, a recorder over a fake clipboard).
public enum LinuxClipboardHistory {
    public static let sharedStore = ClipboardHistoryStore()
    public static let sharedRecorder = LinuxClipboardRecorder(store: sharedStore)

    public static var shared: ClipboardHistoryServices { services(store: sharedStore, recorder: sharedRecorder) }

    public static func services(store: ClipboardHistoryStore, recorder: LinuxClipboardRecorder) -> ClipboardHistoryServices {
        ClipboardHistoryServices(
            state: { recorder.state },
            items: { store.items() },
            // IBus gives an engine no way to post the app's own paste key, so an image row's ⏎ puts
            // the image on the clipboard for the user's own ⌃V (`PlatformAction.pasteImage`); text
            // rows go in by commit, which needs no key.
            canPassPasteKey: { false },
            firstShowing: {
                let defaults = Platform.current.defaults
                guard !defaults.bool(forKey: "clipboardHistoryPanelShown") else { return false }
                defaults.set(true, forKey: "clipboardHistoryPanelShown")
                return true
            },
            // No permission stands in the way on Linux (there is no Paste-from-Other-Apps gate), so the
            // state is never `.notAllowed` and there is nothing to open.
            openPermission: {},
            now: { Date() },
            imageData: { store.imageData(id: $0) },
            clipboardIsNewest: {
                if let imageID = recorder.currentClipboardImageID { return imageID == store.newestImageID }
                guard let current = recorder.currentClipboardText else { return false }
                return current == store.newestText
            })
    }
}
