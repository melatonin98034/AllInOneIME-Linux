import AllInOneIMECore
import Foundation

/// Clipboard history on Linux (⌃V): the core owns the panel and its keys (`ClipboardHistory.swift`); this
/// shell owns what the core's seam asks of it — recording what is copied, the history's file, and the
/// answers (`ClipboardHistoryServices`). The Mac records from its shell process with a pasteboard watch;
/// here the engine process polls the clipboard (`LinuxClipboardRecorder`), because X11 gives a client no
/// change notice to subscribe to (XFixes could, through a C watch of our own; polling is the honest first
/// shape, at the interval below). Texts and images both: a kept image's PNG lives in its own file beside
/// the history's (named by the data's SHA-256, as the Mac names it), and the history's entry carries
/// only its facts (id, size in pixels and bytes), as the core's `ClipboardHistoryImage` asks.
///
/// The file is the device's own, as the Mac's is: one JSON file in the data directory, written through the
/// platform's private write (0600), in a 0700 directory.
public final class ClipboardHistoryStore: @unchecked Sendable {
    private struct Entry: Codable {
        var text: String
        var copiedAt: Double  // seconds since 1970, as the file keeps it
        // A kept image's facts (its `text` is empty then); absent in files written before images were kept.
        var imageID: String?
        var imageWidth: Int?
        var imageHeight: Int?
        var imageBytes: Int?
    }

    private let file: URL
    private let lock = NSLock()
    private var entries: [Entry]?

    public init(file: URL = CorePaths.dataDir.appendingPathComponent("clipboard-history.json")) {
        self.file = file
    }

    /// Where a kept image's PNG lives: a folder beside the history's file, the image named by its id.
    private var imagesDirectory: URL { file.deletingLastPathComponent().appendingPathComponent("clipboard-images") }

    private func imageFile(_ id: String) -> URL { imagesDirectory.appendingPathComponent("\(id).png") }

    private func loaded() -> [Entry] {
        if let entries { return entries }
        var loaded: [Entry] = []
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            loaded = decoded
        }
        entries = loaded
        return loaded
    }

    private func save(_ entries: [Entry]) {
        self.entries = entries
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
    }

    /// What is kept, newest first — what the session lists: texts as texts, images as the core's
    /// image rows (their data read back only when one goes in, through `imageData`).
    public func items() -> [ClipboardHistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return loaded().map { entry in
            let at = Date(timeIntervalSince1970: entry.copiedAt)
            guard let id = entry.imageID, let width = entry.imageWidth,
                  let height = entry.imageHeight, let bytes = entry.imageBytes else {
                return ClipboardHistoryItem(text: entry.text, copiedAt: at)
            }
            return ClipboardHistoryItem(image: ClipboardHistoryImage(id: id, width: width, height: height, bytes: bytes),
                                        copiedAt: at)
        }
    }

    /// The newest text kept, if the newest entry is a text.
    public var newestText: String? {
        lock.lock()
        defer { lock.unlock() }
        guard let first = loaded().first, first.imageID == nil else { return nil }
        return first.text
    }

    /// The newest kept image's id, if the newest entry is an image.
    public var newestImageID: String? {
        lock.lock()
        defer { lock.unlock() }
        return loaded().first?.imageID
    }

    /// A kept image's PNG data, by the id the history gave it; nil when its file is gone.
    public func imageData(id: String) -> Data? {
        try? Data(contentsOf: imageFile(id))
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loaded().isEmpty
    }

    /// Keeps a copy: the same text copied again stands first again (the panel shows each text once), and
    /// the list is trimmed to `limit`.
    public func record(text: String, at date: Date, keeping limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        var entries = loaded().filter { $0.imageID != nil || $0.text != text }
        entries.insert(Entry(text: text, copiedAt: date.timeIntervalSince1970), at: 0)
        saveTrimmed(entries, keeping: limit)
    }

    /// Keeps a copied image: its PNG written beside the history (0600, in the 0700 folder), the same
    /// image copied again standing first again. Over the core's largest kept image it is not kept.
    public func record(image data: Data, at date: Date, keeping limit: Int) {
        guard data.count <= ClipboardHistoryImage.maxBytes, let size = LinuxPNG.dimensions(data) else { return }
        let id = LinuxSHA256.hexDigest(of: data)
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? Platform.current.files.writePrivate(data, to: imageFile(id), stagingIn: nil)
        var entries = loaded().filter { $0.imageID != id }
        entries.insert(Entry(text: "", copiedAt: date.timeIntervalSince1970,
                             imageID: id, imageWidth: size.width, imageHeight: size.height, imageBytes: data.count), at: 0)
        saveTrimmed(entries, keeping: limit)
    }

    /// Saves at most `limit` entries, and takes the image files of any that fell off (an image no
    /// entry names is deleted, so the folder keeps only what the history does).
    private func saveTrimmed(_ entries: [Entry], keeping limit: Int) {
        let kept = Array(entries.prefix(max(1, limit)))
        let keptIDs = Set(kept.compactMap(\.imageID))
        for entry in entries.dropFirst(kept.count) {
            if let id = entry.imageID, !keptIDs.contains(id) { try? FileManager.default.removeItem(at: imageFile(id)) }
        }
        save(kept)
    }

    /// Empties the history (the setting turned off: the Mac deletes it then too), images with it.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        for entry in loaded() {
            if let id = entry.imageID { try? FileManager.default.removeItem(at: imageFile(id)) }
        }
        save([])
    }
}

/// Watches the clipboard from the engine process and keeps the store: a poll on its own queue (never the
/// engine's main thread — a read waits for its tool, the core's rule 6). What the clipboard held when the
/// watch starts is not recorded (it was copied before the engine ran; the panel still shows it, from the
/// read the session asks for), and while the setting is off the store is emptied and nothing is kept.
public final class LinuxClipboardRecorder: @unchecked Sendable {
    /// How often the clipboard is looked at: a copy is in the history within this of being made.
    public static let pollInterval: TimeInterval = 0.6

    private let store: ClipboardHistoryStore
    private let read: @Sendable () -> String?
    private let readImage: @Sendable () -> Data?
    private let loadConfig: @Sendable () -> Config
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var lastSeen: String?
    private var lastImageID: String?
    private var seeded = false
    private var running = false

    public init(store: ClipboardHistoryStore,
                read: @escaping @Sendable () -> String? = { LinuxClipboard.readText() },
                readImage: @escaping @Sendable () -> Data? = { LinuxClipboard.readImage() },
                loadConfig: @escaping @Sendable () -> Config = { (try? Config.load()) ?? .default },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.read = read
        self.readImage = readImage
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

    /// One look, as the poll takes it (a test drives it by hand). An image on the clipboard is the
    /// look's copy when it holds one (a screenshot copy carries no text worth keeping beside it);
    /// else its text, as before.
    public func pollOnce() {
        let config = loadConfig()
        let text = read()
        let image = readImage()
        let imageID = image.map { LinuxSHA256.hexDigest(of: $0) }
        lock.lock()
        let first = !seeded
        seeded = true
        let changed = text != lastSeen
        let imageChanged = imageID != lastImageID
        lastSeen = text
        lastImageID = imageID
        lock.unlock()
        guard config.clipboardHistoryOn else {
            if !store.isEmpty { store.clear() }
            return
        }
        guard !first else { return }
        if imageChanged, let image {
            store.record(image: image, at: now(), keeping: config.clipboardHistoryKept)
            return
        }
        guard changed, let text, Self.isRecordable(text) else { return }
        store.record(text: text, at: now(), keeping: config.clipboardHistoryKept)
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
            state: { .recording },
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
