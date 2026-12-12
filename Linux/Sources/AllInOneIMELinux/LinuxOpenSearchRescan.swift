import AllInOneIMECore
import Foundation

/// `@open`'s changed-folder re-read (`LinuxOpenSearch`'s other half,
/// moved out of its file when that file passed the size a reviewer
/// can hold — AGENTS.md rule 8): the watched folders and their
/// stamps, the check an async search asks for, and one folder
/// re-read and merged into the index under the walk's own bounds.
extension LinuxOpenSearch {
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

    func refreshChangedFolders(now: Date = Date(), forceFolders: Set<String>) {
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
    func rescanFolder(_ folder: String, stamp: Date) {
        // A folder reached through a link — itself one, or an ancestor
        // swapped for one since it was watched — is never re-read:
        // the walk lists a symlinked folder and doesn't descend it,
        // and a re-read holding a lesser line leaks the target's
        // names into `@open` (a watched `Documents/project` whose
        // `Documents` became a link to `~/.config`). What it held as
        // a real folder leaves; its stamp stays, so a real folder
        // standing there again is re-read then.
        guard Self.isWalkableFolder(folder, roots: fileRoots) else {
            lock.lock()
            let removed = files.filter { $0.path.hasPrefix(folder + "/") }.map(\.path)
            files.removeAll { $0.path.hasPrefix(folder + "/") }
            for path in removed { fileKinds[path] = nil }
            for path in folderStamps.keys where path.hasPrefix(folder + "/") { folderStamps[path] = nil }
            folderStamps[folder] = stamp
            lock.unlock()
            contentIndex.remove(removed)
            return
        }
        let listing = Self.walk(roots: [URL(fileURLWithPath: folder)], limit: indexLimit, depthLimit: 0)
        lock.lock()
        let known = Set(fileKinds.keys)
        let wasBuilding = building
        let currentCount = files.count
        let existingDirect = files.filter { ($0.path as NSString).deletingLastPathComponent == folder }.map(\.path)
        lock.unlock()
        // The room new entries may take: the walk's limit over the
        // index as it stands, crediting direct entries the listing
        // found gone and debiting the listing's own new entries. A
        // new subfolder's subtree is walked only into that room —
        // never a limit of its own per folder — and the merge below
        // holds the same bound exactly, so truncation follows the
        // walk's order and what doesn't fit waits for the next
        // rebuild, as a walk's overflow does.
        let listedPaths = Set(listing.found.map(\.path))
        var budget = indexLimit - currentCount
            + existingDirect.filter { !listedPaths.contains($0) }.count
            - listing.found.filter { !known.contains($0.path) }.count
        var subtrees: [(found: [FileSearchRanking.Found], kinds: [String: PathKind])] = []
        var newFolderStamps: [String: Date] = [:]
        for (path, kind) in listing.kinds where kind.isFolder {
            if !known.contains(path), budget > 0, Self.isWalkableFolder(path, roots: fileRoots) {
                let subtree = Self.walk(roots: [URL(fileURLWithPath: path)], limit: budget,
                                        depthLimit: Self.fileIndexDepth)
                budget -= subtree.found.count
                subtrees.append(subtree)
            }
            if Self.folderDepth(path, roots: fileRoots) <= Self.watchedFolderDepth {
                newFolderStamps[path] = Self.folderModified(path)
            }
        }
        lock.lock()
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
                } else if files.count < indexLimit {
                    indexByPath[found.path] = files.count
                    files.append(found)
                    added.append(found.path)
                } else { continue }  // past the limit: no entry, no kind, no content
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

    /// Whether re-reading `folder` stays inside the indexed roots
    /// without following a link: under some root, and resolving to
    /// exactly that root resolved plus the same relative path. A
    /// link anywhere in the relative part — the folder itself, or
    /// an ancestor swapped for one — resolves elsewhere and fails;
    /// a root that is itself a link (a home folder moved) passes,
    /// as the walk seeds it.
    static func isWalkableFolder(_ folder: String, roots: [URL]) -> Bool {
        let standardized = URL(fileURLWithPath: folder).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        return roots.contains { root in
            let base = root.standardizedFileURL.path
            let prefix = base == "/" ? "" : base
            guard standardized == base || standardized.hasPrefix(prefix + "/") else { return false }
            let resolvedBase = root.standardizedFileURL.resolvingSymlinksInPath().path
            return resolved == (resolvedBase == "/" ? "" : resolvedBase) + standardized.dropFirst(prefix.count)
        }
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
}
