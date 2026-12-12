import AllInOneIMECore
import CSecretService
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The week's salt, kept apart from the counts as the core's rule asks (`WeekStats`): the Mac keeps it in its
/// keychain; here it is the desktop's Secret Service, under its own service name, through the same C calls the
/// API keys go through (`SecretServiceStore`). One item: the service below, the account `salt`, the salt itself
/// base64, as the Mac's item holds it.
public enum LinuxWeekSalt {
    /// The salt item's service and account, the Mac's own names (`WeekStatsStore.saltService`, its account).
    public static let service = "AllInOneIME week stats"
    public static let account = "salt"

    /// A read of the salt: the one kept, none kept (a first run, or one forgotten), or one that couldn't be
    /// read (no keyring answers, a locked one) — three different answers, as the core keeps them apart
    /// (`WeekStats.saltUnread` is only for the last).
    public enum Read: Equatable, Sendable {
        case held(Data)
        case none
        case unread
        /// An item is there but isn't a salt this shell kept (not base64, not 32 bytes): it is
        /// not "none" — treating it as none would mint a new salt and overwrite the item,
        /// orphaning every app hash counted with whatever it was. It is kept as it stands,
        /// like an unread one, until Forget All.
        case invalid
    }

    /// The salt as the Secret Service holds it now, through `backend` (the desktop's, by default).
    public static func read(backend: Backend = .secretService) -> Read {
        switch backend.read() {
        case .error: return .unread
        case .missing: return .none
        case let .value(text):
            // As the Mac reads its item: base64, and 32 bytes, else it is no salt it kept.
            guard let data = Data(base64Encoded: text), data.count == 32 else { return .invalid }
            return .held(data)
        }
    }

    /// The salt read for a settings surface (the Week page): a caller with no session bus has no keyring to
    /// ask, and asking libsecret then only fails slowly — it reads as `.none`, the page's counts read with a
    /// salt of the page's own, as they did before the salt was kept here. In a session, the read is the
    /// store's own: a held salt counts the file's apps, an unread one keeps them as they are.
    public static func readForSettings(environment: [String: String] = ProcessInfo.processInfo.environment) -> Read {
        guard let bus = environment["DBUS_SESSION_BUS_ADDRESS"], !bus.isEmpty else { return .none }
        return read()
    }

    /// What a raw read of one item gives, behind a seam so a test can stand in for the keyring.
    public enum RawRead: Equatable, Sendable {
        case value(String)
        case missing
        case error
    }

    /// The Secret Service calls for the salt item, behind closures: a test's are a memory, the desktop's are
    /// libsecret's. A write answers whether the item was kept; a delete, whether it is gone (none there is
    /// gone enough).
    public struct Backend: Sendable {
        public var read: @Sendable () -> RawRead
        public var write: @Sendable (String) -> Bool
        public var delete: @Sendable () -> Bool

        public init(read: @escaping @Sendable () -> RawRead, write: @escaping @Sendable (String) -> Bool,
                    delete: @escaping @Sendable () -> Bool) {
            self.read = read
            self.write = write
            self.delete = delete
        }

        /// The desktop's Secret Service, through `CSecretService` (0: done, 1: no such item, else an error).
        public static var secretService: Backend {
            Backend(
                read: {
                    var secret: UnsafeMutablePointer<CChar>?
                    var error: UnsafeMutablePointer<CChar>?
                    let status = aioime_secret_read(service, account, &secret, &error)
                    if let error { aioime_secret_string_free(error) }
                    guard status == 0, let secret else { return status == 1 ? .missing : .error }
                    defer { aioime_secret_string_free(secret) }
                    return .value(String(cString: secret))
                },
                write: { value in
                    var error: UnsafeMutablePointer<CChar>?
                    // No prompt, ever: this keep happens a moment after a
                    // count, behind typing — on a clean user it was the
                    // create-a-keyring dialog stealing the focus (and the
                    // pinyin) mid-sentence. Where no unlocked default
                    // collection exists the salt isn't kept and the apps
                    // aren't counted (`keep`), until a user action (saving
                    // a key in Settings) makes one.
                    let status = aioime_secret_write_no_prompt(service, account, value, service,
                                                     "The salt of this machine's week stats (apps are counted as its hashes)",
                                                     "", "", &error)
                    if let error { aioime_secret_string_free(error) }
                    return status == 0
                },
                delete: {
                    var error: UnsafeMutablePointer<CChar>?
                    let status = aioime_secret_clear(service, account, &error)
                    if let error { aioime_secret_string_free(error) }
                    return status == 0 || status == 1
                })
        }
    }
}

/// This machine's week stats on disk (`WeekStats`): the counts every field adds to, kept in the data
/// directory's `usage.json` (`SettingsSupport.weekFileURL`, the settings page's file), readable by the user
/// alone (0600, the platform's private write). The counterpart of the Mac's `WeekStatsStore`, piece for
/// piece: the salt kept apart in the secret store (`LinuxWeekSalt`), never in the file (the file says only
/// which salt, `WeekStats.kept`); a count changes memory and asks for a write, which lands a moment later
/// on a queue of its own, so no key waits for it; a file that can't be read is moved aside, never written
/// over; a salt the keyring has but can't read changes none of the apps kept and counts none this run.
public final class LinuxWeekStatsStore: @unchecked Sendable {
    /// The engine's one store: every field's services share its counts, as the Mac's fields share theirs.
    public static let shared = LinuxWeekStatsStore()

    /// The shared store made ready off the engine's path: its first making reads the salt from
    /// the Secret Service and the counts from disk, which no field's creation should wait for
    /// (review blocking 19). The shell's start asks for this; by the first field it is done.
    public static func warmUp() {
        DispatchQueue.global(qos: .utility).async { _ = shared }
    }

    /// The counts: `SessionServices.weekStats` in every field.
    public let stats: WeekStats
    public let fileURL: URL
    /// How long a write waits for more counts (the Mac's own delay).
    public static let delay: TimeInterval = 2

    private let backend: LinuxWeekSalt.Backend
    private let writes = DispatchQueue(label: "com.allinoneime.week-stats", qos: .utility)
    private let state = Locked(initialState: (dirty: false, scheduled: false))
    /// The salt in the keyring, as read there or last taken by it (nil: none, or one that couldn't be read);
    /// on `writes` after init.
    private var keptSalt: Data?
    /// The salt the keyring last refused (`keep`): logged once.
    private var refusedSalt: Data?
    /// False while usage.json is a file that couldn't be read nor moved aside (`setAside`): never written
    /// over, but by Forget All.
    private var mayWrite = true

    /// A store over `fileURL`, its salt kept through `backend` (a test's file and memory; the desktop's, the
    /// data directory's file and the Secret Service).
    public init(fileURL: URL = SettingsSupport.weekFileURL, backend: LinuxWeekSalt.Backend = .secretService,
                now: @escaping () -> Date = { Platform.current.clock.now },
                calendar: Calendar = WeekStats.defaultCalendar()) {
        self.fileURL = fileURL
        self.backend = backend
        // The salt kept, if there is one (none: a new one, and the apps counted with the one lost start
        // again). One the keyring has but couldn't read isn't lost: no other is made, the apps counted with
        // it are kept as they are in the file, and none is counted this run (`WeekStats.saltUnread`).
        var salt: Data?
        var unread = false
        switch LinuxWeekSalt.read(backend: backend) {
        case let .held(data): salt = data
        case .none: break
        case .unread, .invalid: unread = true
        }
        keptSalt = salt
        stats = WeekStats(now: now, calendar: calendar, salt: salt)
        if unread {
            stats.saltUnread()
            log("the secret store's apps' salt couldn't be read (or isn't a salt this shell kept): the apps counted before are kept as they are, none is counted until the input method starts again")
        }
        // What was kept: one of an earlier version, or that carries its salt, is written again soon in this
        // one (the salt to the keyring first, then out of the file).
        var again = false
        // Through `readStoreFile`, as every other store reads (batch 7 S2):
        // an unbounded `Data(contentsOf:)` hangs on a FIFO standing at the
        // name and reads a huge file whole, and a directory there was moved
        // aside whole by `setAside`. Unreadable is not corrupt: it is left
        // exactly as it stands and never written over (`mayWrite` false;
        // Forget All still clears it, as it clears a set-aside file).
        switch LinuxPrivateFiles.readStoreFile(fileURL) {
        case .missing:
            break
        case .unreadable:
            mayWrite = false
            log("usage.json is there but couldn't be read as a file (a directory, a FIFO, or past the size a store may be): left as it stands, nothing counted is kept this run")
        case let .data(data):
            do {
                again = try stats.restore(from: data)
            } catch {
                setAside(error, day: WeekStats.key(now(), calendar: calendar))
            }
        }
        stats.changed = { [weak self] in self?.scheduleWrite() }
        if again { scheduleWrite() }
    }

    /// usage.json, which couldn't be read (`error`), moved aside as usage.json.unreadable-<day> (-2, -3 …
    /// after it when that day has one already), so that nothing is written over it: counting starts again
    /// beside it. One that can't be moved either stays as it is, and isn't written this run.
    private func setAside(_ error: Error, day: String) {
        let folder = fileURL.deletingLastPathComponent(), name = Self.asidePrefix + day
        var (aside, number) = (folder.appendingPathComponent(name), 1)
        while FileManager.default.fileExists(atPath: aside.path) {
            number += 1
            aside = folder.appendingPathComponent("\(name)-\(number)")
        }
        let why = error is WeekStats.LaterVersion ? "a later version's" : String(describing: type(of: error))
        do {
            try FileManager.default.moveItem(at: fileURL, to: aside)
            log("usage.json couldn't be read (\(why)): kept as \(aside.lastPathComponent), counting starts again")
        } catch {
            mayWrite = false
            log("usage.json couldn't be read (\(why)) nor kept aside: not written over, nothing counted is kept this run")
        }
    }

    static let asidePrefix = "usage.json.unreadable-"

    /// The counts written soon if they changed, on the store's queue: the caller never waits
    /// for the keyring or the file (a key's thread least of all). `completion`, where given,
    /// is told on the store's queue once the write has landed or failed.
    public func flush(completion: (@Sendable () -> Void)? = nil) {
        writes.async { [self] in
            try? writeIfChanged()
            completion?()
        }
    }

    /// `flush`, waited for: for a caller that is ending (the engine going away, a test) and
    /// must know the counts are on disk before it goes. Never a key's thread.
    public func flushAndWait() {
        writes.sync { try? writeIfChanged() }
    }

    /// Everything counted forgotten (Forget All): in memory before this returns, so that a count after it
    /// is kept and a run that answers later isn't counted (`WeekStats.clearHistory`), and on disk
    /// before it returns too — the file deleted, those kept aside and the salt's item too, or the
    /// file written with only what was counted since — so a process that ends right after (the
    /// settings window closing, the engine going) cannot leave the forgotten counts behind.
    /// A user action's call, never a key's.
    public func forgetAll() {
        stats.clearHistory()
        writes.sync { [self] in
            do {
                try writeIfChanged(forgetting: true)
            } catch {
                log("usage.json couldn't be deleted or written after Forget All (\(String(describing: type(of: error))))")
            }
        }
    }

    private func scheduleWrite() {
        let start = state.withLock { state -> Bool in
            state.dirty = true
            defer { state.scheduled = true }
            return !state.scheduled
        }
        guard start else { return }
        writes.asyncAfter(deadline: .now() + Self.delay) { [weak self] in
            guard let self else { return }
            self.state.withLock { $0.scheduled = false }
            try? self.writeIfChanged()
        }
    }

    /// On `writes`: what is counted now, if it changed since the last write (`forgetting`, Forget All's: in
    /// any case). Nothing counted: no file and no salt kept. The salt goes to the keyring before the file
    /// is written: one the file carries (a file of version 1's) leaves it once the keyring has it, not before.
    private func writeIfChanged(forgetting: Bool = false) throws {
        guard state.withLock({ state -> Bool in
            defer { state.dirty = false }
            return state.dirty
        }) || forgetting else { return }
        guard mayWrite || forgetting else { return }
        do {
            let (kept, salt) = try stats.kept()
            if forgetting {
                mayWrite = true
                removeSetAside()
            }
            guard var data = kept else {
                forgetSalt(always: forgetting)
                // Only a file (or a link) is removed: a directory standing at
                // usage.json's name is not the counts file, and Forget All
                // must not delete it whole (batch 7 S2's other half).
                if Self.isRemovableFile(fileURL) { try FileManager.default.removeItem(at: fileURL) }
                return
            }
            if let salt {
                if keptSalt != salt { keep(salt) }
                if keptSalt == salt, stats.keptApart(salt), let without = try stats.kept().data { data = without }
            }
            LinuxPrivateFiles.ensurePrivateDirectory(fileURL.deletingLastPathComponent())
            try Platform.current.files.writePrivate(data, to: fileURL)
        } catch {
            state.withLock { $0.dirty = true }  // tried again with the next count, or at `flush`
            throw error
        }
    }

    /// On `writes`: `salt` given to the keyring, in place of the one there (`keptSalt` once it took it; else
    /// tried again with the next write). One it refuses is logged once, and the apps aren't counted for the
    /// rest of the run (`WeekStats.countsApps`): no later run could read their hashes back (a salt the file
    /// carries stays in it, `writeIfChanged`).
    private func keep(_ salt: Data) {
        guard backend.write(salt.base64EncodedString()) else {
            stats.countsApps = false
            if refusedSalt != salt {
                refusedSalt = salt
                log("the secret store didn't keep the apps' salt: the apps aren't counted until the input method starts again")
            }
            // The salt already in the keyring stands: deleting it because its replacement was
            // refused would orphan every hash counted with it, for nothing.
            return
        }
        keptSalt = salt
    }

    /// On `writes`: the salt's item deleted (one is known to be there, or `always`: Forget All). One the
    /// keyring keeps is logged, and deleted with the next write that keeps none.
    private func forgetSalt(always: Bool) {
        guard keptSalt != nil || always else { return }
        if backend.delete() {
            keptSalt = nil
        } else {
            log("the secret store didn't delete the apps' salt")
        }
    }

    /// On `writes`: the files usage.json was kept aside as (`setAside`) deleted (Forget All).
    private func removeSetAside() {
        let folder = fileURL.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(Self.asidePrefix) {
            let aside = folder.appendingPathComponent(name)
            guard Self.isRemovableFile(aside) else { continue }
            do {
                try FileManager.default.removeItem(at: aside)
            } catch {
                log("\(name) couldn't be deleted (\(String(describing: type(of: error))))")
            }
        }
    }

    /// A regular file or a symlink (never a directory, FIFO or device): the
    /// only things this store deletes at its file's name.
    private static func isRemovableFile(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        let kind = info.st_mode & S_IFMT
        return kind == S_IFREG || kind == S_IFLNK
    }

    private func log(_ what: String) {
        FileHandle.standardError.write(Data("allinoneime-linux: week stats: \(what)\n".utf8))
    }
}

extension WeekStats {
    /// One counted run of `id` taken back, on `dayKey`'s day (today, as
    /// the counts name it): the shell's answer to a command the core
    /// counted as it was picked whose doing then failed in the shell —
    /// `@settings` whose window couldn't be started (round 18: the failed
    /// attempts stood in the week). The core counts a command that is
    /// done at once at once and has no un-count, so this edits the
    /// counts' own serialized form — the file format this shell keeps —
    /// and restores it: that day's runs of the command one fewer, the
    /// entry (and a day, and the first day counted) gone where nothing
    /// is left, everything else as it was. The app the run was in stays
    /// counted: its hash may have been there from an earlier run that
    /// day, and nothing can tell the two apart after the fact.
    ///
    /// Called synchronously where the failure is known, on the engine's
    /// thread: every count in this process lands on that thread (a
    /// session's answers are pumped there), so no count can slip between
    /// the serializing and the restoring and be lost to it. False where
    /// no such run stands that day (nothing was counted, or the day
    /// turned between the count and the failure): nothing is touched.
    @discardableResult
    public func undoCommandRun(id: String, source: CommandSource,
                               dayKey: String = WeekStats.key(Date(), calendar: WeekStats.defaultCalendar())) -> Bool {
        guard let data = try? serializedData(),
              var record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var days = record["days"] as? [String: Any],
              var day = days[dayKey] as? [String: Any],
              var commands = day["commands"] as? [String: Any],
              var byID = commands[source.rawValue] as? [String: Any],
              var runs = byID[id] as? [String: Any],
              let count = (runs["runs"] as? NSNumber)?.intValue, count > 0
        else { return false }
        if count == 1 {
            byID[id] = nil
        } else {
            runs["runs"] = count - 1
            if let ai = (runs["ai"] as? NSNumber)?.intValue, ai > count - 1 {
                runs["ai"] = count - 1
            }
            byID[id] = runs
        }
        if byID.isEmpty { commands[source.rawValue] = nil } else { commands[source.rawValue] = byID }
        if commands.isEmpty { day["commands"] = nil } else { day["commands"] = commands }
        let dayEmpty = day["commands"] == nil
            && ((day["earlier"] as? [String: Any])?.isEmpty ?? true)
            && ((day["apps"] as? [Any])?.isEmpty ?? true)
            && ((day["clipboardPastes"] as? NSNumber)?.intValue ?? 0) == 0
            && ((day["charactersTyped"] as? NSNumber)?.intValue ?? 0) == 0
        if dayEmpty { days[dayKey] = nil } else { days[dayKey] = day }
        record["days"] = days
        if days.isEmpty { record["since"] = nil }
        guard let edited = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        else { return false }
        do {
            try restore(from: edited)
            return true
        } catch {
            return false
        }
    }
}
