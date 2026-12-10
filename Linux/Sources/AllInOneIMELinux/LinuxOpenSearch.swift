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
/// The app index is the XDG application folders' `.desktop` files (their generic and localised names —
/// a Chinese name rides as the row's `chineseName`, as an app's does on the Mac, and its pinyin
/// spelling and initials ride as further names, from rime-ice's character table, so `shezhi` and `sz`
/// find 设置）. The file index walks the home folder (and the core's own config and data folders) to a
/// bounded depth and count, skipping hidden and build folders; it is memory, refreshed when it is
/// older than `fileIndexLifetime` and an async search asks.
public final class LinuxOpenSearch: @unchecked Sendable {
    public static let shared = LinuxOpenSearch()

    /// An app of the desktop's: its entry file, its names, and when the file last changed.
    struct App {
        var path: String
        var name: String
        var chineseName: String?
        var names: [String]
        var modified: Date?
    }

    private let appDirs: [URL]
    private let fileRoots: [URL]
    private let pinyinTableURL: URL
    private let lock = NSLock()
    private var apps: [App] = []
    private var appsStamp = ""
    private var files: [FileSearchRanking.Found] = []
    private var filesBuilt: Date?
    private var building = false
    private var pinyin: [Character: [String]]?
    /// What the indexed text files contain (`searchFiles`' second half), rebuilt with the file index.
    let contentIndex = LinuxContentIndex()

    static let fileIndexLifetime: TimeInterval = 120
    static let fileIndexLimit = 30_000
    static let fileIndexDepth = 8
    /// Folders the walk never enters: hidden ones (any name starting with ".") and these.
    static let skippedFolders: Set<String> = ["node_modules", "DerivedData"]

    public init(appDirs: [URL] = LinuxOpenSearch.defaultAppDirs, fileRoots: [URL] = LinuxOpenSearch.defaultFileRoots,
                pinyinTable: URL? = nil) {
        self.appDirs = appDirs
        self.fileRoots = fileRoots
        self.pinyinTableURL = pinyinTable
            ?? LinuxPaths.rimeSharedDir.appendingPathComponent("cn_dicts/8105.dict.yaml")
    }

    public static var defaultAppDirs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [URL(fileURLWithPath: "/usr/share/applications"),
                URL(fileURLWithPath: "/usr/local/share/applications"),
                home.appendingPathComponent(".local/share/applications"),
                URL(fileURLWithPath: "/var/lib/flatpak/exports/share/applications"),
                home.appendingPathComponent(".local/share/flatpak/exports/share/applications")]
    }

    public static var defaultFileRoots: [URL] {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        return [home, CorePaths.configDir, CorePaths.dataDir]
    }

    // MARK: The index

    /// Makes the app index ready (and starts the file index in the background): called as the first
    /// engine is made, and again by the async searches when the application folders have changed.
    public func prepare() {
        refreshAppsIfChanged()
        lock.lock()
        let needsFiles = filesBuilt == nil && !building
        if needsFiles { building = true }
        lock.unlock()
        if needsFiles {
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.rebuildFiles() }
        }
    }

    /// Re-reads the application folders when any of them has changed since the index was made.
    public func refreshAppsIfChanged() {
        let stamp = appDirs.map { directory -> String in
            let modified = (try? FileManager.default.attributesOfItem(atPath: directory.path))?[.modificationDate] as? Date
            return "\(directory.path)=\(modified?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "|")
        lock.lock()
        guard stamp != appsStamp else { lock.unlock(); return }
        appsStamp = stamp
        lock.unlock()
        let read = appDirs.flatMap { Self.readApps(in: $0) }
        let table = pinyinTable()
        lock.lock()
        apps = read.map { app in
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
        lock.unlock()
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
    /// never runs on a key's thread.
    public func refreshFilesIfStale() {
        lock.lock()
        let stale = filesBuilt.map { Date().timeIntervalSince($0) > Self.fileIndexLifetime } ?? true
        let wasBuilding = building
        if stale && !wasBuilding { building = true }
        lock.unlock()
        if stale && !wasBuilding { rebuildFiles() }
    }

    private func rebuildFiles() {
        var found: [FileSearchRanking.Found] = []
        for root in fileRoots {
            Self.walk(root, depth: 0, into: &found)
            if found.count >= Self.fileIndexLimit { break }
        }
        lock.lock()
        files = found
        filesBuilt = Date()
        building = false
        lock.unlock()
        contentIndex.build(from: found)
    }

    /// One folder's entries, then its subfolders' (breadth by hand, so the walk stops at the depth and
    /// the count): folders are results too (a folder opens, and Tab goes into it).
    private static func walk(_ directory: URL, depth: Int, into found: inout [FileSearchRanking.Found]) {
        guard depth <= fileIndexDepth, found.count < fileIndexLimit else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [])) ?? []
        var subfolders: [URL] = []
        for entry in entries {
            if found.count >= fileIndexLimit { break }
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            let isDirectory = values?.isDirectory == true
            if isDirectory {
                let name = entry.lastPathComponent
                if !name.hasPrefix("."), !skippedFolders.contains(name) { subfolders.append(entry) }
            }
            found.append(FileSearchRanking.Found(path: entry.path, modified: values?.contentModificationDate))
        }
        for subfolder in subfolders { walk(subfolder, depth: depth + 1, into: &found) }
    }

    /// The apps of one application folder: its `.desktop` files that are applications shown in menus.
    static func readApps(in directory: URL) -> [App] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return entries.filter { $0.pathExtension == "desktop" }.compactMap { entry in
            guard let text = try? String(contentsOf: entry, encoding: .utf8),
                  let app = parseDesktop(text, path: entry.path) else { return nil }
            return app
        }
    }

    /// One `.desktop` file's `[Desktop Entry]`: its names (the generic one, every localisation, and the
    /// file's own name, which is how a user may name it), or nil when it isn't a shown application.
    static func parseDesktop(_ text: String, path: String) -> App? {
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
        var names = [name]
        var chinese: String?
        for (key, value) in keys where key.hasPrefix("Name[") && !value.isEmpty {
            names.append(value)
            if key.hasPrefix("Name[zh"), chinese == nil { chinese = value }
        }
        let id = (path as NSString).lastPathComponent
        names.append((id as NSString).deletingPathExtension)
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return App(path: path, name: name, chineseName: chinese == name ? nil : chinese,
                   names: names, modified: modified)
    }

    // MARK: The query

    /// The rows for `query`, from what the index holds now: the apps, the places (the user's own
    /// folders), what was opened before, and the files — matched and ranked by the core's rules.
    public func results(for query: String, history: OpenHistory) -> [SearchResult] {
        let keywords = FileSearchRanking.keywords(in: query)
        guard !keywords.isEmpty else { return [] }
        lock.lock()
        let (appsNow, filesNow) = (apps, files)
        lock.unlock()
        let places = Self.places()
        var byPath: [String: FileSearchRanking.Found] = [:]
        // Apps stand as places do in the core's ranking (before files): a `.desktop` file is Linux's app,
        // and the core's `isApp` knows only the Mac's bundles — `isPlace` is the ranking's other way in.
        for app in appsNow {
            byPath[app.path] = FileSearchRanking.Found(path: app.path, modified: app.modified,
                                                       names: app.names, isPlace: true)
        }
        for place in places { byPath[place.path] = place }
        for entry in history.entries where byPath[entry.path] == nil {
            guard FileManager.default.fileExists(atPath: entry.path) else { continue }
            byPath[entry.path] = FileSearchRanking.Found(path: entry.path, lastUsed: entry.date)
        }
        for file in filesNow where byPath[file.path] == nil { byPath[file.path] = file }
        let matched = byPath.values.filter {
            FileSearchRanking.matches($0.path, names: $0.names, keywords: keywords, places: places)
                && !FileSearchRanking.isNoise($0.path)
        }
        let appByPath = Dictionary(uniqueKeysWithValues: appsNow.map { ($0.path, $0) })
        return FileSearchRanking.rank(matched, keywords: keywords, history: history, limit: 50).map { found in
            Self.result(for: found, app: appByPath[found.path])
        }
    }

    /// The full search (`searchFiles`): the name search, then — where the core's rules allow it, as on
    /// the Mac — what the indexed text files contain, composed by `FileSearchRanking.search` itself so
    /// the gating and the order are the core's. The content closure is handed the core's predicate and
    /// answers with this shell's index instead: every keyword a word in the file's text (case and
    /// accents folded), which is what the predicate says.
    public func fullResults(for query: String, history: OpenHistory) -> [SearchResult] {
        let keywords = FileSearchRanking.keywords(in: query)
        guard !keywords.isEmpty else { return [] }
        lock.lock()
        let (appsNow, filesNow) = (apps, files)
        lock.unlock()
        let places = Self.places()
        var appFounds = places
        for app in appsNow {
            appFounds.append(FileSearchRanking.Found(path: app.path, modified: app.modified,
                                                     names: app.names, isPlace: true))
        }
        let byPath = Dictionary(filesNow.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let byName: @Sendable ([String]) -> [FileSearchRanking.Found] = { searched in
            let folded = searched.map { Self.folded($0) }
            return filesNow.filter { file in
                let name = Self.folded((file.path as NSString).lastPathComponent)
                return folded.contains { name.contains($0) }
            }
        }
        let index = contentIndex
        let byContent: @Sendable (String) -> [FileSearchRanking.Found] = { _ in
            index.paths(matching: keywords).compactMap { byPath[$0] }
        }
        let listed = FileSearchRanking.search(query, limit: 50, history: history, apps: appFounds,
                                              isCandidate: { _ in true }, byName: byName, byContent: byContent)
        let appByPath = Dictionary(uniqueKeysWithValues: appsNow.map { ($0.path, $0) })
        return listed.map { item in
            var row = Self.result(for: byPath[item.path] ?? FileSearchRanking.Found(path: item.path),
                                  app: appByPath[item.path])
            row.matchedContent = item.matchedContent
            return row
        }
    }

    /// Case- and accent-folded, as the core's matching folds (`FileSearchRanking.folded` is its own).
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The user's own folders, as the Mac's app index keeps Finder's places: the home folder's standard
    /// subfolders that exist, standing for the paths inside them in a query ("downloads pdf").
    static func places() -> [FileSearchRanking.Found] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Videos"].compactMap { name in
            let path = home.appendingPathComponent(name).path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue
            else { return nil }
            return FileSearchRanking.Found(path: path, names: [name], isPlace: true)
        }
    }

    /// A found path's row, as the Mac's `FileSearch.result` makes it: the file's own name, an app's
    /// Chinese name beside it, a folder a folder, and a program or a script revealed, not run.
    static func result(for found: FileSearchRanking.Found, app: App?) -> SearchResult {
        if let app {
            return SearchResult(name: app.name, path: app.path, chineseName: app.chineseName)
        }
        let path = found.path
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        let isFolder = exists && isDirectory.boolValue
        let reveals = exists && !isFolder && FileManager.default.isExecutableFile(atPath: path)
        return SearchResult(name: (path as NSString).lastPathComponent, path: path,
                            isFolder: isFolder, reveals: reveals)
    }
}
