import AllInOneIMECore
import Foundation

/// `@note` on Linux. The destinations the core already has are the whole story here — a folder of Markdown
/// files (`MarkdownFolderDestination`) and Notion (`NotionDestination`, its token read from the secret
/// store when a note is saved, as on the Mac) — because there is no Linux counterpart to Apple Notes, the
/// shell's own destination (`NoteDestinations.make`'s `system`) is a Markdown folder of its own: the
/// data directory's `notes` folder (`LinuxPaths.notesDir`). It differs from a folder the user chose in
/// Settings in one way only: this one is made when missing (it is ours, in our own data directory, where
/// the core's rule that a chosen folder is never made — a moved vault must error, not silently restart —
/// does not apply), and then the core's destination does the saving, so a note here is a file like any
/// other Markdown note: front matter, the text as typed, a name never written over another.
public struct LinuxMarkdownNotesDestination: NoteDestination {
    public let folder: URL

    public init(folder: URL = LinuxPaths.notesDir) {
        self.folder = folder
    }

    private var markdown: MarkdownFolderDestination { MarkdownFolderDestination(folder: folder) }

    public var name: String { markdown.name }
    public var leavesDevice: Bool { false }

    public func save(_ draft: NoteDraft) async throws -> SavedNoteRef {
        try makeFolder()
        return try await markdown.save(draft)
    }

    public func check() async throws -> String {
        try makeFolder()
        return try await markdown.check()
    }

    /// Our own folder, made as our data directories are (0700: the notes are the user's alone).
    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    /// The notes in `folder` whose title or text contains `query` (any case), newest first: what a search
    /// over the saved Markdown files finds. The session has no note-search seam (`SessionServices` asks a
    /// destination only to save and to check), so this is the shell's own answer, kept beside the
    /// destination for whoever lists notes here — and what the tests read a save back with.
    /// The most of one note read while searching, the most files looked at, and the most
    /// matches returned: a search is a look through notes, not a whole-disk scan, and a
    /// planted multi-gigabyte `.md` (or a symlink to one) must not hold it.
    static let maxSearchFileBytes = 1024 * 1024
    static let maxSearchFiles = 2_000
    static let maxSearchResults = 100

    public static func search(_ query: String, in folder: URL) -> [SavedNoteRef] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "md" }
            .prefix(maxSearchFiles)
            .compactMap { file -> (ref: SavedNoteRef, modified: Date)? in
                // Bounded, regular files only, symlinks never followed.
                guard let data = LinuxPrivateFiles.readBounded(file, limit: maxSearchFileBytes),
                      let text = String(data: data, encoding: .utf8),
                      text.lowercased().contains(needle) else { return nil }
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                // The file's name is the note's title as saved (`MarkdownFolderDestination.fileName`);
                // the file's first line is its front matter, not the title.
                let title = file.deletingPathExtension().lastPathComponent
                return (SavedNoteRef(id: file.absoluteString, title: title), modified)
            }
            .sorted { $0.modified > $1.modified }
            .prefix(maxSearchResults)
            .map(\.ref)
    }
}

/// Makes the destination `Config.notes` names on Linux, as `NoteSaving.destination` does on the Mac:
/// the core's `NoteDestinations.make` with this shell's own destination for Notes (and for a folder
/// destination with no folder chosen). Notion goes through the core unchanged: its token is
/// `NotionAPI.loadToken`, read from the platform's secret store (`Platform.linux`'s Secret Service)
/// only when a note is saved. Notion still needs its target resolved in Settings (the Linux settings
/// window has no Notes page yet), so a config that names Notion without a target answers
/// `NoteError.notionNotSetUp` at save time — nothing is silently saved elsewhere instead.
public enum LinuxNoteDestinations {
    public static func make(_ settings: NoteSettings,
                            defaultFolder: URL = LinuxPaths.notesDir) -> any NoteDestination {
        // The adapted config names the local folder explicitly
        // (`LinuxConfigAdapt`: `.notes` becomes this folder), so the
        // folder case must still be ours where it names it — made when
        // missing, as the system destination is — or a first `@note`
        // would fail on a folder nothing created. A folder the user
        // chose elsewhere keeps the core's rule (never made).
        if settings.destination == .folder, let folder = settings.folderURL,
           folder.standardizedFileURL.path == defaultFolder.standardizedFileURL.path {
            return LinuxMarkdownNotesDestination(folder: defaultFolder)
        }
        return NoteDestinations.make(settings,
                                     system: LinuxMarkdownNotesDestination(folder: defaultFolder))
    }
}
