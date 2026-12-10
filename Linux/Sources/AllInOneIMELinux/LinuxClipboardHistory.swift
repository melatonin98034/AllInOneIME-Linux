import AllInOneIMECore
import Foundation

/// Clipboard history on Linux (⌃V): the core owns the panel and its keys (`ClipboardHistory.swift`); this
/// shell owns what the core's seam asks of it — recording what is copied, the history's file, and the
/// answers (`ClipboardHistoryServices`). The Mac records from its shell process with a pasteboard watch;
/// here the engine process polls the clipboard (`LinuxClipboardRecorder`), because X11 gives a client no
/// change notice to subscribe to (XFixes could, through a C watch of our own; polling is the honest first
/// shape, at the interval below). Texts and images both: a kept image's PNG lives in its own file beside
/// the history's (named by the data's SHA-256, as the Mac names it), and the history's entry carries
/// only its facts (id, size in pixels and bytes), as the core's `ClipboardHistoryImage` asks. A copy
/// marked concealed or transient (a password manager's) is never recorded.
///
/// The file is the device's own, as the Mac's is: one JSON file in the data directory, written through the
/// platform's private write (0600), in a 0700 directory. A file that doesn't parse is moved aside,
/// never overwritten, and its image files go with it — an unreadable history's images must not
/// linger as orphans nobody can list or clear.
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
    private let moveAside: @Sendable (URL) -> URL?
    private let lock = NSLock()
    private var entries: [Entry]?
    /// The file is corrupt-and-unmoved or unreadable: saves refuse, so it is
    /// never overwritten (`LinuxReminderStore`'s pattern). Not cached as an
    /// empty history either — a later look retries, and a repaired file is read.
    private var saveBlocked = false

    public init(file: URL = CorePaths.dataDir.appendingPathComponent("clipboard-history.json"),
                moveAside: (@Sendable (URL) -> URL?)? = nil) {
        self.file = file
        self.moveAside = moveAside ?? { LinuxPrivateFiles.moveAsideCorrupt($0) }
    }

    /// Where a kept image's PNG lives: a folder beside the history's file, the image named by its
    /// id. Only a plain hex id (the digest the store itself minted) names a file: a stored id
    /// with a slash or a `..` in it — a hand-edited or corrupt history — reads and deletes
    /// nothing, instead of walking out of the folder.
    private func imageFile(_ id: String) -> URL? {
        guard LinuxPrivateFiles.isHexID(id) else { return nil }
        return file.deletingLastPathComponent()
            .appendingPathComponent("clipboard-images", isDirectory: true)
            .appendingPathComponent("\(id).png")
    }

    private var imagesDirectory: URL {
        file.deletingLastPathComponent().appendingPathComponent("clipboard-images", isDirectory: true)
    }

    private func loaded() -> [Entry] {
        if let entries { return entries }
        var loaded: [Entry] = []
        switch LinuxPrivateFiles.readStoreFile(file) {
        case .missing:
            break
        case .unreadable:
            saveBlocked = true
            return []
        case let .data(data):
            if let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
                loaded = decoded
            } else if moveAside(file) != nil {
                // The entries are preserved in the moved-aside file; their images are copies
                // nothing can list any more, so they don't stay behind.
                try? FileManager.default.removeItem(at: imagesDirectory)
            } else if FileManager.default.fileExists(atPath: file.path) {
                saveBlocked = true
                return []
            }
        }
        saveBlocked = false
        entries = loaded
        return loaded
    }

    private func save(_ entries: [Entry]) {
        guard !saveBlocked else {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: clipboard history not written: its file is corrupt or unreadable and couldn't be moved aside\n".utf8))
            return
        }
        self.entries = entries
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        do {
            try Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        } catch {
            FileHandle.standardError.write(Data(
                "allinoneime-linux: clipboard history couldn't be written: \(error.localizedDescription)\n".utf8))
        }
    }

    /// What is kept, newest first — what the session lists: texts as texts, images as the core's
    /// image rows (their data read back only when one goes in, through `imageData`).
    public func items() -> [ClipboardHistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return loaded().map { entry in
            let at = Date(timeIntervalSince1970: entry.copiedAt)
            guard let id = entry.imageID, LinuxPrivateFiles.isHexID(id),
                  let width = entry.imageWidth,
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

    /// A kept image's PNG data, by the id the history gave it; nil when its file is gone — and
    /// nil for any id that isn't a plain hex digest (`imageFile`).
    public func imageData(id: String) -> Data? {
        guard let file = imageFile(id) else { return nil }
        return try? Data(contentsOf: file)
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loaded().isEmpty
    }

    /// Keeps a copy: the same text copied again stands first again (the panel shows each text once), and
    /// the list is trimmed to `limit` (0 keeps nothing).
    public func record(text: String, at date: Date, keeping limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        _ = loaded()
        guard !saveBlocked else { return }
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
        _ = loaded()
        guard !saveBlocked else { return }
        if limit > 0, let file = imageFile(id) {
            try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try? Platform.current.files.writePrivate(data, to: file, stagingIn: nil)
        }
        var entries = loaded().filter { $0.imageID != id }
        entries.insert(Entry(text: "", copiedAt: date.timeIntervalSince1970,
                             imageID: id, imageWidth: size.width, imageHeight: size.height, imageBytes: data.count), at: 0)
        saveTrimmed(entries, keeping: limit)
    }

    /// Saves at most `limit` entries, and takes the image files of any that fell off (an image no
    /// entry names is deleted, so the folder keeps only what the history does).
    private func saveTrimmed(_ entries: [Entry], keeping limit: Int) {
        let kept = Array(entries.prefix(max(0, limit)))
        let keptIDs = Set(kept.compactMap(\.imageID))
        for entry in entries.dropFirst(kept.count) {
            if let id = entry.imageID, !keptIDs.contains(id), let file = imageFile(id) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        save(kept)
    }

    /// Empties the history (the setting turned off: the Mac deletes it then too), images with it.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        _ = loaded()
        guard !saveBlocked else { return }
        for entry in loaded() {
            if let id = entry.imageID, let file = imageFile(id) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        save([])
    }
}
