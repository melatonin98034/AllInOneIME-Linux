import AllInOneIMECore
import Foundation

/// `@open`'s search on Linux: the desktop's apps and the home folder's files, where the Mac's is its app
/// index and Spotlight. The shape follows the core's seams exactly as the Mac's does:
///
/// - `instantResults` answers on the key, from memory only (the apps and files the index has ready, and
///   what `@open` opened before) — nothing is read from the disk on the key;
/// - `searchFileNames` builds or refreshes the index off the key's thread, then answers with the same
///   ranking; `searchFiles` is the full search over the same index plus the content index
///   (`LinuxContentIndex`), composed by the core's own `FileSearchRanking.search`, so its gating (a
///   content search only follows a name search that found little, and no app) is the Mac's;
/// - the ranking and the matching are the core's (`FileSearchRanking`), the rows the core's
///   `SearchResult`s, so the panel is the Mac's panel.
///
/// The app index is the XDG application folders' `.desktop` files, in XDG precedence order (the
/// user's own first, shadowing the system's by desktop-file id, as the desktop itself resolves them;
/// flatpak's and snap's exports among them), with their generic, localised and keyword names — a
/// Chinese name rides as the row's `chineseName`, as an app's does on the Mac, and its pinyin
/// spelling and initials ride as further names, from rime-ice's character table, so `shezhi` and `sz`
/// find 设置）. An entry the desktop wouldn't show (hidden, `NoDisplay`, another desktop's
/// `OnlyShowIn`, a `TryExec` that isn't there, no `Exec`) isn't listed, and a user's hidden copy
/// shadows the system's shown one, as it does in the menus. The file index walks the home folder
/// (and the core's own config and data folders) breadth-first across all its roots, to a bounded
/// depth and count, skipping hidden and build folders and never descending a symlinked folder; it
/// is memory, refreshed when it is older than `fileIndexLifetime` and an async search asks. A file
/// just created doesn't wait that out: an async search first re-reads the folders a new file
/// plausibly lands in (the roots, the user's own folders, their subfolders — bounded,
/// `refreshChangedFolders`) where their modification time moved since the index was made, and
/// merges what changed, so `~/Documents/needle.txt` is findable at once (round 18: it wasn't,
/// until the lifetime ran out). A query — instant or full — reads memory only: no folder is
/// enumerated and no file is stat'ed on a key; the re-read is the async search's, off that thread.
public final class LinuxOpenSearch: @unchecked Sendable {
    public static let shared = LinuxOpenSearch()

    /// An app of the desktop's: its entry file, its desktop-file id (its name relative to the
    /// applications folder, subfolders joined with `-`, as the XDG spec names it — what shadowing
    /// is by), its names, and when the file last changed.
    struct App: Equatable {
        var path: String
        var id: String = ""
        var name: String
        var chineseName: String?
        var names: [String]
        var modified: Date?
    }

    /// What a found path is, as the walk saw it: a query answers from this, never by stat'ing.
    struct PathKind: Equatable {
        var isFolder = false
        var reveals = false
    }

    private let appDirs: [URL]
    private let fileRoots: [URL]
    private let pinyinTableURL: URL
    private let lifetime: TimeInterval
    private let rebuildQueue: DispatchQueue
    private let lock = NSLock()
    private var apps: [App] = []
    private var appsStamp = ""
    /// One app refresh at a time: a second caller waits, then re-reads the stamp — it never
    /// answers from a half-refreshed index or marks a stamp read that it didn't read.
    private let refreshLock = NSLock()
    private var preparing = false
    private var files: [FileSearchRanking.Found] = []
    private var fileKinds: [String: PathKind] = [:]
    private var placesCache: [FileSearchRanking.Found] = []
    private var filesBuilt: Date?
    private var building = false
    /// The folders a new file plausibly lands in, with the modification
    /// time each had when the index last read it (`refreshChangedFolders`):
    /// a folder whose time moved has gained or lost a direct entry.
    private var folderStamps: [String: Date] = [:]
    /// When the watched folders were last checked: at most once a
    /// `folderCheckInterval`, however often an async search asks.
    private var lastFolderCheck: Date?
    /// Folders re-read while a rebuild was walking: the rebuild's older
    /// walk landing over them would lose what the re-read found, so they
    /// are re-read again once it lands.
    private var pendingFolderRescans: Set<String> = []
    /// One changed-folder check at a time: a second async search waits,
    /// then finds the stamps current and does nothing.
    private let folderRefreshLock = NSLock()
    /// Which rebuild is the latest claimed: a rebuild that finishes after a
    /// newer one claimed the index drops its results instead of overwriting
    /// the newer index with its older walk (batch 7).
    private var buildGeneration = 0
    private var pinyin: [Character: [String]]?
    /// What the indexed text files contain (`searchFiles`' second half), rebuilt with the file index.
    let contentIndex = LinuxContentIndex()

    @usableFromInline static let fileIndexLifetime: TimeInterval = 120
    static let fileIndexLimit = 30_000
    static let fileIndexDepth = 8
    /// How often the watched folders' times are checked, at most: a
    /// search as typed asks per key, and stat'ing the set is the async
    /// search's work, never a key's — a second is soon enough for a file
    /// created a moment ago to be found by the next keystroke's search.
    static let folderCheckInterval: TimeInterval = 1
    /// The most folders watched for a change: the roots and the user's
    /// own folders first, then the shallowest subfolders — a home with
    /// more than this keeps its deep corners on the lifetime's refresh.
    static let watchedFolderLimit = 512
    /// How deep a watched folder may stand under a root: the root, the
    /// user's folders in it (Documents), and theirs (Documents/project).
    static let watchedFolderDepth = 2
    /// Folders the walk never enters: hidden ones (any name starting with ".") and these.
    static let skippedFolders: Set<String> = ["node_modules", "DerivedData"]

    public init(appDirs: [URL] = LinuxOpenSearch.defaultAppDirs, fileRoots: [URL] = LinuxOpenSearch.defaultFileRoots,
                pinyinTable: URL? = nil, fileIndexLifetime: TimeInterval = LinuxOpenSearch.fileIndexLifetime,
                rebuildQueue: DispatchQueue = DispatchQueue.global(qos: .utility)) {
        self.appDirs = appDirs
        self.fileRoots = fileRoots
        self.lifetime = fileIndexLifetime
        self.rebuildQueue = rebuildQueue
        self.pinyinTableURL = pinyinTable
            ?? LinuxPaths.rimeSharedDir.appendingPathComponent("cn_dicts/8105.dict.yaml")
    }

    /// The application folders, highest precedence first, as the XDG base-directory spec orders
    /// them: the user's (`XDG_DATA_HOME`, default `~/.local/share`), flatpak's user exports, each
    /// of `XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`) in order, flatpak's system
    /// exports, and snap's desktop folder. A desktop file in an earlier folder shadows the same
    /// id in a later one (`refreshAppsIfChanged` keeps the first).
    public static var defaultAppDirs: [URL] {
        appDirs(environment: ProcessInfo.processInfo.environment,
                home: FileManager.default.homeDirectoryForCurrentUser)
    }

    static func appDirs(environment: [String: String], home: URL) -> [URL] {
        func absolute(_ value: String?) -> URL? {
            guard let value, value.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        let dataHome = absolute(environment["XDG_DATA_HOME"])
            ?? home.appendingPathComponent(".local/share", isDirectory: true)
        let dataDirs = (environment["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share")
            .split(separator: ":", omittingEmptySubsequences: true)
            .compactMap { absolute(String($0)) }
        var dirs = [dataHome.appendingPathComponent("applications", isDirectory: true),
                    dataHome.appendingPathComponent("flatpak/exports/share/applications", isDirectory: true)]
        dirs += dataDirs.map { $0.appendingPathComponent("applications", isDirectory: true) }
        dirs += [URL(fileURLWithPath: "/var/lib/flatpak/exports/share/applications", isDirectory: true),
                 URL(fileURLWithPath: "/var/lib/snapd/desktop/applications", isDirectory: true),
                 home.appendingPathComponent("snap", isDirectory: true)
                     .appendingPathComponent("desktop/applications", isDirectory: true)]
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    public static var defaultFileRoots: [URL] {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        return [home, CorePaths.configDir, CorePaths.dataDir]
    }

    // MARK: The index

    /// Makes the indexes ready in the background: called as the first engine is made, on the
    /// engine's thread, so it only queues the work — reading every `.desktop` file there would
    /// hold the first field (review blocking 19). Coalesced: a second call while one runs does
    /// nothing. The async searches refresh synchronously on their own threads, as before.
    public func prepare() {
        lock.lock()
        guard !preparing else { lock.unlock(); return }
        preparing = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            refreshAppsIfChanged()
            refreshPlaces()
            lock.lock()
            let needsFiles = filesBuilt == nil && !building
            if needsFiles { building = true }
            preparing = false
            lock.unlock()
            if needsFiles { rebuildFiles() }
        }
    }

    /// The user's own folders, re-read (off a key): what `results` answers from memory.
    func refreshPlaces() {
        let read = Self.places()
        lock.lock()
        placesCache = read
        lock.unlock()
    }

    /// Re-reads the application folders when any of their entries has changed since the index was
    /// made. Serialized (`refreshLock`), and the stamp is taken again after the read: a file that
    /// changed during the read is read again, and the stamp recorded is always one whose entries
    /// are the ones in the index — never a stamp marked before its read landed.
    public func refreshAppsIfChanged() {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        refreshPlaces()
        for _ in 0..<3 {
            let stamp = appsStampNow()
            lock.lock()
            let current = appsStamp
            lock.unlock()
            guard stamp != current else { return }
            let read = Self.dedupedApps(appDirs.flatMap { Self.readAppEntries(in: $0) })
            let table = pinyinTable()
            let withPinyin = read.map { app in
                var app = app
                // A Chinese name is also found by its pinyin spelling and its initials (`shezhi`, `sz`
                // for 设置）, as a name the desktop's users type: they ride as further names of the app.
                let chinese = app.chineseName ?? (Self.hasHan(app.name) ? app.name : nil)
                if let chinese {
                    for variant in Self.pinyinVariants(for: chinese, table: table) where !app.names.contains(variant) {
                        app.names.append(variant)
                    }
                }
                return app
            }
            // The entries as they stand now: where they changed under the read, go round again
            // rather than record a stamp the index doesn't match.
            guard appsStampNow() == stamp else { continue }
            lock.lock()
            apps = withPinyin
            appsStamp = stamp
            lock.unlock()
            return
        }
    }

    /// The application folders' entries as one stamp: every `.desktop` file's path, size and
    /// modification time, in precedence order — an entry edited in place (its folder's own time
    /// unchanged) is a change, as is one added, removed or shadowed.
    private func appsStampNow() -> String {
        appDirs.flatMap { Self.desktopFiles(in: $0) }.map { file in
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            return "\(file.path)=\(modified):\(size)"
        }.joined(separator: "|")
    }

    /// The apps of every folder, shadowing applied: the first entry of each desktop-file id (the
    /// highest-precedence folder's) is the one kept, and where that entry is hidden the app is
    /// gone, not the system's copy showing through. The same file reached twice (a folder listed
    /// twice, a link to it) is kept once. Never a trap on a repeated path or id.
    static func dedupedApps(_ entries: [(id: String, app: App?)]) -> [App] {
        var seenIDs = Set<String>()
        var seenPaths = Set<String>()
        var kept: [App] = []
        for entry in entries {
            guard seenIDs.insert(entry.id).inserted else { continue }
            guard let app = entry.app, seenPaths.insert(app.path).inserted else { continue }
            kept.append(app)
        }
        return kept
    }

    /// The character table behind the pinyin names (rime-ice's `8105.dict.yaml`: one row a character
    /// and a reading), read once, the first time the app index is made. Absent (level one's data not
    /// installed): no pinyin names, and the rest of the search is as it was.
    private func pinyinTable() -> [Character: [String]] {
        lock.lock()
        if let pinyin { lock.unlock(); return pinyin }
        lock.unlock()
        let read = Self.readPinyinTable(at: pinyinTableURL)
        lock.lock()
        pinyin = read
        lock.unlock()
        return read
    }

    /// One character's readings in the table (at most four, the first the one the variants use).
    static func readPinyinTable(at url: URL) -> [Character: [String]] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var table: [Character: [String]] = [:]
        var inEntries = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inEntries {
                if trimmed == "..." { inEntries = true }
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2, fields[0].count == 1, let char = fields[0].first else { continue }
            let code = fields[1].trimmingCharacters(in: .whitespaces)
            guard !code.isEmpty, code.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) })
            else { continue }
            if table[char] == nil { table[char] = [code] }
            else if table[char]?.count ?? 0 < 4, table[char]?.contains(code) == false { table[char]?.append(code) }
        }
        return table
    }

    /// The names a Chinese name is also found by: its pinyin spelling whole and spaced, and its
    /// initials (two or more: one letter finds everything). A character the table has no reading for
    /// ends it — a half-spelled name matches nothing honestly. Latin and digits ride as themselves.
    static func pinyinVariants(for name: String, table: [Character: [String]]) -> [String] {
        var syllables: [String] = []
        var sawHan = false
        for char in name {
            if hasHan(char) {
                sawHan = true
                guard let first = table[char]?.first else { return [] }
                syllables.append(first)
            } else if !char.isWhitespace {
                syllables.append(String(char).lowercased())
            }
        }
        guard sawHan, !syllables.isEmpty else { return [] }
        let initials = syllables.map { String($0.prefix(1)) }.joined()
        var variants = [syllables.joined(), syllables.joined(separator: " ")]
        if initials.count >= 2 { variants.append(initials) }
        return variants.filter { !$0.isEmpty }
    }

    static func hasHan(_ text: String) -> Bool { text.contains { hasHan($0) } }

    static func hasHan(_ char: Character) -> Bool {
        char.unicodeScalars.contains { (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    /// The file index, rebuilt when an async search finds it stale: the walk is the slow part, and it
    /// never runs on a key's thread. A stale index that exists is rebuilt in the background and the
    /// search answers from it meanwhile — a full search must not wait out a fresh walk of the home
    /// folder (and the content index's reads) just because the lifetime ran out. Only the very
    /// first build runs on the caller's thread: there is no old index to answer from, and
    /// `prepare()` has normally already queued it as the first engine was made.
    public func refreshFilesIfStale() {
        lock.lock()
        let stale = filesBuilt.map { Date().timeIntervalSince($0) > lifetime } ?? true
        let firstBuild = filesBuilt == nil
        let wasBuilding = building
        if stale && !wasBuilding { building = true }
        lock.unlock()
        guard stale && !wasBuilding else { return }
        if firstBuild {
            rebuildFiles()
        } else {
            rebuildQueue.async { [weak self] in self?.rebuildFiles() }
        }
    }

    /// Whether a file-index rebuild is running (a test waits for the background one to land).
    var fileIndexBuilding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return building
    }

    private func rebuildFiles() {
        let walkStarted = Date()
        lock.lock()
        buildGeneration += 1
        let generation = buildGeneration
        let places = placesCache
        lock.unlock()
        let (found, kinds) = Self.walk(roots: fileRoots)
        // The watched folders' stamps, read off the lock (stat'ing is
        // not memory work): a folder changed while the walk was out
        // keeps the walk's start as its stamp, so the next check re-reads
        // it rather than trusting a walk that may have passed it by.
        let stamps = Self.folderStamps(roots: fileRoots, places: places,
                                       kinds: kinds, notAfter: walkStarted)
        lock.lock()
        guard generation == buildGeneration else {
            // A newer rebuild claimed the index while this one walked: its
            // results (and its `building` flag) are the newer one's to set.
            lock.unlock()
            return
        }
        files = found
        fileKinds = kinds
        filesBuilt = Date()
        folderStamps = stamps
        lock.unlock()
        contentIndex.build(from: found)
        // `building` clears only now, after the content build: cleared
        // earlier, a second rebuild could start beside this one's content
        // build and the two could land out of order.
        lock.lock()
        if generation == buildGeneration { building = false }
        let pending = pendingFolderRescans
        pendingFolderRescans = []
        lock.unlock()
        // A folder re-read while this walk was out: its finds may have
        // been overwritten by the walk's older listing, so it is re-read
        // once more over the index as it now stands.
        if !pending.isEmpty { refreshChangedFolders(forceFolders: pending) }
    }

    /// A folder's modification time, or the epoch where it isn't there:
    /// a folder created (or deleted) since its stamp was taken differs
    /// either way. Creating or deleting a direct entry moves it; editing
    /// a file's contents doesn't, and a name search doesn't need it to.
    static func folderModified(_ folder: String) -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder)
        return (attributes?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
    }

    /// The watched folders and their stamps: the roots, the user's own
    /// folders (`places`), and every indexed folder within
    /// `watchedFolderDepth` of a root, shallowest first, at most
    /// `watchedFolderLimit`. A stamp is the folder's modification time,
    /// capped at `notAfter` (the walk's start: `rebuildFiles`).
    static func folderStamps(roots: [URL], places: [FileSearchRanking.Found],
                             kinds: [String: PathKind], notAfter: Date) -> [String: Date] {
        var depthByPath: [String: Int] = [:]
        func note(_ path: String, _ depth: Int) {
            if depth < (depthByPath[path] ?? .max) { depthByPath[path] = depth }
        }
        for root in roots { note(root.standardizedFileURL.path, 0) }
        for place in places { note(place.path, 1) }
        for (path, kind) in kinds where kind.isFolder {
            for root in roots {
                let base = root.standardizedFileURL.path
                guard path.hasPrefix(base + "/") else { continue }
                note(path, path.dropFirst(base.count + 1).split(separator: "/").count)
            }
        }
        let watched = depthByPath
            .filter { $0.value <= watchedFolderDepth }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .prefix(watchedFolderLimit)
        var stamps: [String: Date] = [:]
        for (folder, _) in watched {
            stamps[folder] = min(folderModified(folder), notAfter)
        }
        return stamps
    }

    /// The watched folders whose modification time moved since the index
    /// last read them, re-read and merged (`rescanFolder`): what an async
    /// search asks before answering, so a file created a moment ago in
    /// Documents is in the answer instead of after the index's lifetime.
    /// At most once a `folderCheckInterval` (a test moves `now` past it),
    /// and never before the first build, which reads everything anyway.
    /// The stat'ing and listing are the caller's thread's — the async
    /// search's, off the key's.
    public func refreshChangedFolders(now: Date = Date()) {
        refreshChangedFolders(now: now, forceFolders: [])
    }

    private func refreshChangedFolders(now: Date = Date(), forceFolders: Set<String>) {
        folderRefreshLock.lock()
        defer { folderRefreshLock.unlock() }
        lock.lock()
        let built = filesBuilt != nil
        let stamps = folderStamps
        let lastCheck = lastFolderCheck
        lock.unlock()
        guard built else { return }
        if forceFolders.isEmpty, let lastCheck,
           now.timeIntervalSince(lastCheck) < Self.folderCheckInterval { return }
        lock.lock()
        lastFolderCheck = now
        lock.unlock()
        var changed: [(folder: String, stamp: Date)] = []
        for (folder, stamp) in stamps {
            let modified = Self.folderModified(folder)
            if modified != stamp || forceFolders.contains(folder) {
                changed.append((folder, modified))
            }
        }
        for folder in forceFolders where stamps[folder] == nil {
            changed.append((folder, Self.folderModified(folder)))
        }
        // Shallowest first: a parent re-read before its subfolder, so a
        // subfolder the parent's listing found gone isn't re-read after.
        for entry in changed.sorted(by: { $0.folder.count < $1.folder.count }) {
            rescanFolder(entry.folder, stamp: entry.stamp)
        }
    }

    /// One changed folder re-read and merged into the index: its direct
    /// entries as they now stand (the walk's own rules, depth 0), a
    /// subfolder that wasn't indexed walked whole, entries that vanished
    /// (a deleted file, a deleted folder's whole subtree) taken out, and
    /// the content index told of both. `stamp` is the folder's time as
    /// read before the listing: a change during it differs next check.
    private func rescanFolder(_ folder: String, stamp: Date) {
        let listing = Self.walk(roots: [URL(fileURLWithPath: folder)], depthLimit: 0)
        lock.lock()
        let known = Set(fileKinds.keys)
        let wasBuilding = building
        lock.unlock()
        var subtrees: [(found: [FileSearchRanking.Found], kinds: [String: PathKind])] = []
        var newFolderStamps: [String: Date] = [:]
        for (path, kind) in listing.kinds where kind.isFolder {
            if !known.contains(path) {
                subtrees.append(Self.walk(roots: [URL(fileURLWithPath: path)],
                                          depthLimit: Self.fileIndexDepth))
            }
            if Self.folderDepth(path, roots: fileRoots) <= Self.watchedFolderDepth {
                newFolderStamps[path] = Self.folderModified(path)
            }
        }
        lock.lock()
        let listedPaths = Set(listing.found.map(\.path))
        var removed: [String] = []
        files.removeAll { found in
            guard (found.path as NSString).deletingLastPathComponent == folder,
                  !listedPaths.contains(found.path) else { return false }
            removed.append(found.path)
            return true
        }
        let removedFolders = removed.filter { fileKinds[$0]?.isFolder == true }
        if !removedFolders.isEmpty {
            files.removeAll { found in
                guard removedFolders.contains(where: { found.path.hasPrefix($0 + "/") })
                else { return false }
                removed.append(found.path)
                return true
            }
            for path in folderStamps.keys
            where removedFolders.contains(where: { path.hasPrefix($0 + "/") }) {
                folderStamps[path] = nil
            }
        }
        for path in removed { fileKinds[path] = nil }
        var indexByPath: [String: Int] = [:]
        for (index, found) in files.enumerated() where indexByPath[found.path] == nil {
            indexByPath[found.path] = index
        }
        var added: [String] = []
        func merge(_ founds: [FileSearchRanking.Found], _ kinds: [String: PathKind]) {
            for found in founds {
                if let index = indexByPath[found.path] {
                    files[index] = found
                } else {
                    indexByPath[found.path] = files.count
                    files.append(found)
                    added.append(found.path)
                }
                if let kind = kinds[found.path] { fileKinds[found.path] = kind }
            }
        }
        merge(listing.found, listing.kinds)
        for subtree in subtrees { merge(subtree.found, subtree.kinds) }
        folderStamps[folder] = stamp
        for (path, modified) in newFolderStamps
        where folderStamps[path] == nil && folderStamps.count < Self.watchedFolderLimit {
            folderStamps[path] = modified
        }
        if wasBuilding { pendingFolderRescans.insert(folder) }
        lock.unlock()
        contentIndex.remove(removed)
        for path in added { contentIndex.add(path) }
    }

    /// How deep `path` stands under the nearest of `roots` (a root
    /// itself: 0), or `.max` under none of them.
    static func folderDepth(_ path: String, roots: [URL]) -> Int {
        var depth = Int.max
        for root in roots {
            let base = root.standardizedFileURL.path
            if path == base { depth = min(depth, 0) }
            else if path.hasPrefix(base + "/") {
                depth = min(depth, path.dropFirst(base.count + 1).split(separator: "/").count)
            }
        }
        return depth
    }

    /// The file index's walk: breadth-first across all roots together (a level of each in turn),
    /// so one root — the home folder above all — cannot fill the count before the others are
    /// reached. Hidden entries are skipped whole, build folders are neither listed nor entered,
    /// a symlinked folder is listed but never descended (no cycles, no escaping the roots through
    /// a link), a folder already walked (by its resolved path) is never walked again, and a path
    /// is listed once however many roots reach it.
    /// This shell's own store files, by name: never listed by `@open`'s name
    /// index where they stand in the config/data folders (the content index
    /// already excludes those folders whole). A name search must not surface
    /// the clipboard history's or the config's file as a row to open.
    static let ownStoreNames: Set<String> = [
        "config.json", "linux-defaults.json", "clipboard-history.json",
        "open-history.json", "agent-watch.json", "reminders.json", "usage.json",
        "contacts.vcf", "firstrun-done",
    ]

    /// This shell's own folders under the config/data directories, excluded
    /// whole by path — the folder itself and everything under it, however
    /// deep: the notes and the clipboard's images are the user's private
    /// store, and Rime's and the voice model's files are machinery, none of
    /// it a row to open. By path, not by name, so a user's own `notes.txt`
    /// beside them (or a `notes` folder elsewhere) still lists.
    static let ownStoreFolders: Set<String> = [
        "notes", "clipboard-images", "rime", "rime-pack-data", "voice",
    ]

    /// Whether `path` is one of this shell's own store files or stands under
    /// one of its own folders: the one judgement the walk and the history
    /// rows share, so a path the walk would never list can't surface from
    /// what `@open` opened before either. Only inside the own directories:
    /// the same names in the user's own folders are the user's.
    static func isOwnStoreFile(_ path: String,
                               ownDirectories: [URL] = [CorePaths.configDir, CorePaths.dataDir]) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        for directory in ownDirectories {
            let root = directory.standardizedFileURL.path
            guard standardized.hasPrefix(root + "/") else { continue }
            let relative = standardized.dropFirst(root.count + 1)
            let components = relative.split(separator: "/")
            guard let first = components.first else { continue }
            if ownStoreFolders.contains(String(first)) { return true }
            let name = String(components.last ?? "")
            // Set-aside corrupt copies and the usage store's unreadable
            // copies, wherever under the own directories they stand.
            if name.contains(".corrupt-") || name.hasPrefix("usage.json.unreadable-") {
                return true
            }
            // The store files themselves and any lock file directly in an
            // own directory (`reminder-daemon.lock`, `rime-sync.lock`, a
            // store's own `.lock`): machinery, not rows. A lock file deeper
            // in a user's subfolder there is the user's.
            if components.count == 1,
               ownStoreNames.contains(name) || name.hasSuffix(".lock") {
                return true
            }
        }
        return false
    }

    static func walk(roots: [URL], limit: Int = fileIndexLimit,
                     depthLimit: Int = fileIndexDepth,
                     ownDirectories: [URL] = [CorePaths.configDir, CorePaths.dataDir])
        -> (found: [FileSearchRanking.Found], kinds: [String: PathKind]) {
        var found: [FileSearchRanking.Found] = []
        var kinds: [String: PathKind] = [:]
        var seenPaths = Set<String>()
        var walkedFolders = Set<String>()
        // (folder, depth) in breadth order; the roots seed it together.
        var queue: [(folder: URL, depth: Int)] = roots.map { ($0, 0) }
        var head = 0
        while head < queue.count, found.count < limit {
            let (directory, depth) = queue[head]
            head += 1
            let resolved = directory.standardizedFileURL.resolvingSymlinksInPath().path
            guard walkedFolders.insert(resolved).inserted else { continue }
            let entries = ((try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey,
                                             .isSymbolicLinkKey, .isExecutableKey],
                options: [])) ?? []).sorted { $0.path < $1.path }
            for entry in entries {
                if found.count >= limit { break }
                let name = entry.lastPathComponent
                if name.hasPrefix(".") { continue }  // hidden: not listed, not entered
                if isOwnStoreFile(entry.path, ownDirectories: ownDirectories) { continue }
                let values = try? entry.resourceValues(
                    forKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey,
                              .isExecutableKey])
                let isDirectory = values?.isDirectory == true
                if isDirectory, skippedFolders.contains(name) { continue }
                guard seenPaths.insert(entry.path).inserted else { continue }
                found.append(FileSearchRanking.Found(path: entry.path,
                                                     modified: values?.contentModificationDate))
                kinds[entry.path] = PathKind(isFolder: isDirectory,
                                             reveals: !isDirectory && values?.isExecutable == true)
                if isDirectory, values?.isSymbolicLink != true, depth < depthLimit {
                    queue.append((entry, depth + 1))
                }
            }
        }
        return (found, kinds)
    }

    /// The `.desktop` files of one application folder, its subfolders' too (bounded, and never
    /// through a symlinked folder, so a link cycle can't loop the read), in a stable order.
    static func desktopFiles(in directory: URL) -> [URL] {
        var files: [URL] = []
        var queue: [(folder: URL, depth: Int)] = [(directory, 0)]
        var walked = Set<String>()
        var head = 0
        while head < queue.count {
            let (folder, depth) = queue[head]
            head += 1
            let resolved = folder.standardizedFileURL.resolvingSymlinksInPath().path
            guard walked.insert(resolved).inserted else { continue }
            let entries = ((try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [])) ?? []).sorted { $0.path < $1.path }
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true {
                    if values?.isSymbolicLink != true, depth < 3 { queue.append((entry, depth + 1)) }
                } else if entry.pathExtension == "desktop" {
                    files.append(entry)
                }
            }
        }
        return files
    }

    /// One application folder's entries, in file order: each desktop-file id with its app, or nil
    /// where the entry is hidden — kept in the list so it still shadows a later folder's copy.
    /// The most a `.desktop` file may be and still be read: entries are small;
    /// a huge file at that name is not one, and reading it whole is the cost
    /// this bounds.
    static let maxDesktopBytes = 256 * 1024

    /// A `.desktop` file's text, bounded: a regular file only (never a FIFO or
    /// device, which could hold the read), at most `maxDesktopBytes`, and a
    /// symlink only where it resolves inside a known applications folder or a
    /// flatpak/snap export tree (`LinuxOpen.isLaunchableDesktop`'s rule) — a
    /// link in an applications folder pointing anywhere else is not read, so
    /// its target's contents never enter the index under an installed name.
    static func readDesktopText(_ entry: URL, in directory: URL) -> String? {
        let resolved = entry.resolvingSymlinksInPath()
        if resolved.path != entry.standardizedFileURL.path {
            // A link (or a symlinked folder above it): read only where the
            // target still stands in this applications folder, in a known
            // applications folder, or in a flatpak/snap export tree.
            let root = directory.resolvingSymlinksInPath().path
            guard resolved.path.hasPrefix(root + "/")
                    || LinuxOpen.isLaunchableDesktop(entry.path) else { return nil }
        }
        guard let data = LinuxPrivateFiles.readBounded(resolved, limit: maxDesktopBytes + 1),
              data.count <= maxDesktopBytes else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func readAppEntries(in directory: URL) -> [(id: String, app: App?)] {
        desktopFiles(in: directory).map { entry in
            let id = desktopID(of: entry, in: directory)
            guard let text = readDesktopText(entry, in: directory) else {
                return (id, nil)
            }
            return (id, parseDesktop(text, path: entry.path, id: id))
        }
    }

    /// The apps of one application folder: its shown applications.
    static func readApps(in directory: URL) -> [App] {
        dedupedApps(readAppEntries(in: directory))
    }

    /// A desktop file's id: its path relative to the applications folder, subfolders joined with
    /// `-` (`kde/org.kde.dolphin.desktop` is `kde-org.kde.dolphin.desktop`), as the spec names it.
    static func desktopID(of file: URL, in directory: URL) -> String {
        let base = directory.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return file.lastPathComponent }
        return String(path.dropFirst(base.count + 1)).replacingOccurrences(of: "/", with: "-")
    }

    /// One `.desktop` file's `[Desktop Entry]`: its names (the generic one, every localisation,
    /// its keywords, and the file's own name, which is how a user may name it), or nil when it
    /// isn't a shown application here: not an application, hidden or `NoDisplay`, shown only on
    /// another desktop (`OnlyShowIn`/`NotShowIn` against `XDG_CURRENT_DESKTOP`, where the session
    /// names one), its `TryExec` not installed, or nothing to run (no `Exec`, and not
    /// D-Bus-activatable).
    static func parseDesktop(_ text: String, path: String, id: String? = nil,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> App? {
        var keys: [String: String] = [:]
        var inEntry = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inEntry = trimmed == "[Desktop Entry]"
                continue
            }
            guard inEntry, let equals = trimmed.firstIndex(of: "=") else { continue }
            keys[String(trimmed[..<equals])] = String(trimmed[trimmed.index(after: equals)...])
        }
        guard keys["Type"] == "Application", keys["NoDisplay"] != "true", keys["Hidden"] != "true",
              let name = keys["Name"], !name.isEmpty else { return nil }
        if let exec = keys["Exec"] {
            if exec.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        } else if keys["DBusActivatable"] != "true" {
            return nil
        }
        if let tryExec = keys["TryExec"], !tryExec.isEmpty,
           !isExecutable(tryExec, environment: environment) {
            return nil
        }
        // OnlyShowIn / NotShowIn, where the session says which desktop this is. Unnamed (a bare
        // session): shown, rather than every OnlyShowIn app vanishing from @open.
        let desktops = (environment["XDG_CURRENT_DESKTOP"] ?? "")
            .split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        if !desktops.isEmpty {
            func listed(_ key: String) -> [String] {
                (keys[key] ?? "").split(separator: ";", omittingEmptySubsequences: true).map(String.init)
            }
            let only = listed("OnlyShowIn")
            if !only.isEmpty, Set(only).isDisjoint(with: desktops) { return nil }
            if !Set(listed("NotShowIn")).isDisjoint(with: desktops) { return nil }
        }
        // Names in a deterministic order: the name, the generic name, localised names and
        // generics by locale, keywords by locale, the file's own name. The Chinese name is the
        // first of a fixed preference (zh_CN, then zh_TW, zh_HK, zh, then any zh_* by locale) —
        // never whichever a dictionary happened to yield first.
        var names = [name]
        func add(_ value: String?) {
            if let value, !value.isEmpty, !names.contains(value) { names.append(value) }
        }
        add(keys["GenericName"])
        let localised = keys.keys.filter { $0.hasPrefix("Name[") || $0.hasPrefix("GenericName[") }
            .sorted()
        for key in localised { add(keys[key]) }
        var chinese: String?
        for locale in ["zh_CN", "zh_TW", "zh_HK", "zh"] {
            if let value = keys["Name[\(locale)]"], !value.isEmpty { chinese = value; break }
        }
        if chinese == nil {
            chinese = keys.keys.filter { $0.hasPrefix("Name[zh") }.sorted()
                .compactMap { keys[$0] }.first { !$0.isEmpty }
        }
        for key in ["Keywords"] + keys.keys.filter({ $0.hasPrefix("Keywords[") }).sorted() {
            for keyword in (keys[key] ?? "").split(separator: ";", omittingEmptySubsequences: true) {
                add(String(keyword))
            }
        }
        let fileID = id ?? (path as NSString).lastPathComponent
        add((fileID as NSString).deletingPathExtension)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return App(path: path, id: fileID, name: name, chineseName: chinese == name ? nil : chinese,
                   names: names, modified: modified)
    }

    /// Whether a `TryExec` program is installed: an absolute path that is executable, or a name
    /// found executable on the session's `PATH`.
    static func isExecutable(_ program: String, environment: [String: String]) -> Bool {
        let fm = FileManager.default
        if program.hasPrefix("/") { return fm.isExecutableFile(atPath: program) }
        let path = environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        return path.split(separator: ":", omittingEmptySubsequences: true).contains {
            fm.isExecutableFile(atPath: "\($0)/\(program)")
        }
    }

    // MARK: The query

    /// The rows for `query`, from what the index holds now: the apps, the places (the user's own
    /// folders), what was opened before, and the files — matched and ranked by the core's rules.
    /// Memory only: no folder enumerated, no file stat'ed, however often a key asks. A history
    /// entry whose file has gone may still list (opening it then does nothing) — the price of
    /// never touching the disk on a key, and the async refresh is what prunes the index itself.
    public func results(for query: String, history: OpenHistory) -> [SearchResult] {
        let keywords = FileSearchRanking.keywords(in: query)
        guard !keywords.isEmpty else { return [] }
        lock.lock()
        let (appsNow, filesNow, kinds, places) = (apps, files, fileKinds, placesCache)
        lock.unlock()
        var byPath: [String: FileSearchRanking.Found] = [:]
        // Apps stand as places do in the core's ranking (before files): a `.desktop` file is Linux's app,
        // and the core's `isApp` knows only the Mac's bundles — `isPlace` is the ranking's other way in.
        for app in appsNow where byPath[app.path] == nil {
            byPath[app.path] = FileSearchRanking.Found(path: app.path, modified: app.modified,
                                                       names: app.names, isPlace: true)
        }
        for place in places where byPath[place.path] == nil { byPath[place.path] = place }
        for entry in history.entries where byPath[entry.path] == nil
            && !Self.isOwnStoreFile(entry.path) {
            byPath[entry.path] = FileSearchRanking.Found(path: entry.path, lastUsed: entry.date)
        }
        for file in filesNow where byPath[file.path] == nil { byPath[file.path] = file }
        let matched = byPath.values.filter {
            FileSearchRanking.matches($0.path, names: $0.names, keywords: keywords, places: places)
                && !FileSearchRanking.isNoise($0.path)
        }
        // Merged, never trapped on: a repeated app path keeps the first (highest precedence).
        let appByPath = Dictionary(appsNow.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return FileSearchRanking.rank(matched, keywords: keywords, history: history, limit: 50).map { found in
            Self.result(for: found, app: appByPath[found.path], kind: kinds[found.path])
        }
    }

    /// The full search (`searchFiles`): the name search, then — where the core's rules allow it, as on
    /// the Mac — what the indexed text files contain, composed by `FileSearchRanking.search` itself so
    /// the gating and the order are the core's. The closures answer the core's own questions from
    /// memory: `byName` the files a name search for those keywords would find (one keyword: in the
    /// file's name, as Spotlight's `-name` is; several: every one in the path, so a place-scoped
    /// query like "downloads pdf" still reaches the PDFs in Downloads for `matches` to judge), and
    /// `byContent` the files whose text holds every keyword the core's predicate names — parsed out
    /// of the predicate itself, not assumed to be the query's.
    public func fullResults(for query: String, history: OpenHistory) -> [SearchResult] {
        let keywords = FileSearchRanking.keywords(in: query)
        guard !keywords.isEmpty else { return [] }
        lock.lock()
        let (appsNow, filesNow, kinds, places) = (apps, files, fileKinds, placesCache)
        lock.unlock()
        var appFounds = places
        var seenAppPaths = Set(places.map(\.path))
        for app in appsNow where seenAppPaths.insert(app.path).inserted {
            appFounds.append(FileSearchRanking.Found(path: app.path, modified: app.modified,
                                                     names: app.names, isPlace: true))
        }
        let byPath = Dictionary(filesNow.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let byName: @Sendable ([String]) -> [FileSearchRanking.Found] = { searched in
            let folded = searched.map { Self.folded($0) }.filter { !$0.isEmpty }
            guard !folded.isEmpty else { return [] }
            if folded.count == 1 {
                return filesNow.filter {
                    Self.folded(($0.path as NSString).lastPathComponent).contains(folded[0])
                }
            }
            return filesNow.filter { file in
                let path = Self.folded(file.path)
                return folded.allSatisfy { path.contains($0) }
            }
        }
        let index = contentIndex
        let byContent: @Sendable (String) -> [FileSearchRanking.Found] = { predicate in
            let words = Self.predicateKeywords(predicate)
            guard !words.isEmpty else { return [] }
            return index.paths(matching: words).compactMap { byPath[$0] }
        }
        let listed = FileSearchRanking.search(query, limit: 50, history: history, apps: appFounds,
                                              isCandidate: { _ in true }, byName: byName, byContent: byContent)
        let appByPath = Dictionary(appsNow.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return listed.map { item in
            var row = Self.result(for: byPath[item.path] ?? FileSearchRanking.Found(path: item.path),
                                  app: appByPath[item.path], kind: kinds[item.path])
            row.matchedContent = item.matchedContent
            return row
        }
    }

    /// The keywords a core content predicate names (`kMDItemTextContent == "word"cdw && …`),
    /// unescaped as the core escaped them (`FileSearchRanking.escaped`).
    static func predicateKeywords(_ predicate: String) -> [String] {
        var words: [String] = []
        var rest = Substring(predicate)
        while let open = rest.firstIndex(of: "\"") {
            rest = rest[rest.index(after: open)...]
            var word = ""
            var closed = false
            while let char = rest.first {
                rest = rest.dropFirst()
                if char == "\\", let next = rest.first {
                    word.append(next)
                    rest = rest.dropFirst()
                } else if char == "\"" {
                    closed = true
                    break
                } else {
                    word.append(char)
                }
            }
            if closed, !word.isEmpty { words.append(word) }
            if !closed { break }
        }
        return words
    }

    /// Case- and accent-folded, as the core's matching folds (`FileSearchRanking.folded` is its own).
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The user's own folders, as the Mac's app index keeps Finder's places: the home folder's standard
    /// subfolders that exist, standing for the paths inside them in a query ("downloads pdf"). On a
    /// localised desktop xdg-user-dirs names them in the user's language （桌面/下载/文档…), so the
    /// folder is read from `~/.config/user-dirs.dirs` where it names one — and the place's names keep
    /// both the English name and the folder's own, so "downloads pdf" and "下载 pdf" both reach it.
    static func places(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       userDirsFile: URL? = nil,
                       environment: [String: String] = ProcessInfo.processInfo.environment)
        -> [FileSearchRanking.Found] {
        let standard: [(key: String, name: String)] = [
            ("XDG_DESKTOP_DIR", "Desktop"), ("XDG_DOCUMENTS_DIR", "Documents"),
            ("XDG_DOWNLOAD_DIR", "Downloads"), ("XDG_PICTURES_DIR", "Pictures"),
            ("XDG_MUSIC_DIR", "Music"), ("XDG_VIDEOS_DIR", "Videos"),
        ]
        let localised = userDirs(at: userDirsFile ?? defaultUserDirsFile(home: home, environment: environment),
                                 home: home)
        return standard.compactMap { key, name in
            let candidates = [localised[key], home.appendingPathComponent(name).path]
                .compactMap { $0 }
            guard let path = candidates.first(where: { candidate in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }) else { return nil }
            var names = [name]
            let own = (path as NSString).lastPathComponent
            if !own.isEmpty, !names.contains(own) { names.append(own) }
            return FileSearchRanking.Found(path: path, names: names, isPlace: true)
        }
    }

    /// `user-dirs.dirs`' place: `$XDG_CONFIG_HOME/user-dirs.dirs`, else `~/.config/user-dirs.dirs`.
    static func defaultUserDirsFile(home: URL, environment: [String: String]) -> URL {
        if let config = environment["XDG_CONFIG_HOME"], config.hasPrefix("/") {
            return URL(fileURLWithPath: config, isDirectory: true)
                .appendingPathComponent("user-dirs.dirs")
        }
        return home.appendingPathComponent(".config/user-dirs.dirs")
    }

    /// The folders `user-dirs.dirs` names, by key: `XDG_DOWNLOAD_DIR="$HOME/下载"` — `$HOME`
    /// expanded, quotes taken off, only absolute paths kept (a relative or empty value names
    /// no folder; xdg-user-dirs writes `$HOME` itself for a disabled one, which the caller
    /// then finds is the home folder and the English candidate still gets its turn only
    /// where that path isn't a folder — so a value naming the home folder whole is dropped).
    static func userDirs(at file: URL, home: URL) -> [String: String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        var dirs: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<equals]).trimmingCharacters(in: .whitespaces)
            var value = String(trimmed[trimmed.index(after: equals)...])
                .trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            if value == "$HOME" || value.hasPrefix("$HOME/") {
                value = home.path + value.dropFirst("$HOME".count)
            }
            guard value.hasPrefix("/"), value != home.path else { continue }
            dirs[key] = value
        }
        return dirs
    }

    /// A found path's row, as the Mac's `FileSearch.result` makes it: the file's own name, an app's
    /// Chinese name beside it, a folder a folder, and a program or a script revealed, not run.
    /// `kind` is what the walk saw; a path the walk never saw (a history entry) is a plain file
    /// row — answered from memory, never by stat'ing it on a key.
    static func result(for found: FileSearchRanking.Found, app: App?, kind: PathKind? = nil) -> SearchResult {
        if let app {
            return SearchResult(name: app.name, path: app.path, chineseName: app.chineseName)
        }
        let isFolder = kind?.isFolder ?? found.isPlace
        return SearchResult(name: (found.path as NSString).lastPathComponent, path: found.path,
                            isFolder: isFolder, reveals: kind?.reveals ?? false)
    }
}
