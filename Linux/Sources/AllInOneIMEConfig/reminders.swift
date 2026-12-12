import AllInOneIMECore
import AllInOneIMELinux
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The reminder alarm's and Rime sync's commands (`main.swift`'s switch): the shell's own machinery,
/// run as their own processes — systemd runs `remind-fire` at a reminder's time, the session's
/// autostart runs `reminder-daemon`, and `rime-sync` is asked for by hand (the Mac's learned-word
/// sync is its iCloud controller's, which has no counterpart here).

/// `remind-fire <id>`: the alarm for one reminder, as its systemd timer's service runs it
/// (`LinuxReminderScheduler.fire` — marked fired first, then the notification).
func remindFire(_ id: String) {
    // One-shot: the fired reminder's systemd units are taken down synchronously
    // before this process exits (`fireOneShot`), or the Persistent timer would
    // re-fire a no-op at every login.
    let fired = LinuxReminderScheduler.shared.fireOneShot(id: id)
    let shown = id.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        .map(String.init).joined()
    print(fired ? "reminder \(shown): fired" : "reminder \(shown): nothing to fire (unknown, timeless, or already fired)")
}

/// `reminder-daemon`: the watcher for sessions with no systemd user manager — reads the store every
/// few seconds and fires what is due (`LinuxReminderScheduler.fireDue`). Runs until the session ends
/// it; started by the install's autostart entry, as it is started here by hand for a test.
func reminderDaemon() -> Never {
    // Where a systemd user manager answers, its timers are the alarm: fire what is
    // already due, arm any reminder that has no timer yet (added in a session
    // without one), waited for, and stand down instead of polling every 5 s in
    // every session beside the timers. A session with no user manager, or one
    // where a timer couldn't be armed, keeps the watcher.
    if LinuxReminderScheduler.shared.armAllPendingAndWait() {
        FileHandle.standardError.write(Data(
            "allinoneime-config: systemd user timers handle reminders; watcher standing down\n".utf8))
        exit(0)
    }
    // One watcher, however many autostarts ask: a second daemon stands down.
    guard let daemonLock = LinuxReminderScheduler.shared.acquireDaemonLock() else {
        FileHandle.standardError.write(Data("allinoneime-config: a reminder daemon is already watching; standing down\n".utf8))
        exit(0)
    }
    _ = daemonLock  // held for the daemon's life
    FileHandle.standardError.write(Data("allinoneime-config: reminder daemon watching \(LinuxPaths.remindersFile.path)\n".utf8))
    while true {
        for _ in LinuxReminderScheduler.shared.fireDue() {
            // No title: stderr is the journal, and a reminder's text is the user's.
            FileHandle.standardError.write(Data("allinoneime-config: reminder fired\n".utf8))
        }
        Thread.sleep(forTimeInterval: 5)
    }
}

/// `rime-sync`: the learned words synced with the sync folder's other installations
/// (`RimeServiceLinux.syncUserData`), waited out here — a command can wait; the engine's keys never
/// do. Prints the sync folder librime names, so what was synced where is on the record.
func rimeSync() {
    // One sync across processes: two `rime-sync` runs (or one racing the engine's own
    // deploy) writing librime's user data at once is how learned words are lost. The lock
    // is the kernel's, held for this process's life; a second run says so and stops.
    guard let syncLock = LinuxPrivateFiles.tryLock(
        CorePaths.dataDir.appendingPathComponent("rime-sync.lock")) else {
        fail("another rime-sync is already running")
    }
    _ = syncLock  // held until this process ends
    let service = RimeServiceLinux.shared
    service.start()
    guard service.waitUntilReady(timeout: 120) else { fail("librime is still deploying after 120s; not synced") }
    let done = DispatchSemaphore(value: 0)
    let result = Locked(initialState: false)
    guard service.syncUserData(done: { ok in result.withLock { $0 = ok }; done.signal() }) else {
        fail("Rime isn't ready to sync (deploying, or syncing already)")
    }
    guard done.wait(timeout: .now() + 120) == .success else { fail("the sync didn't finish in 120s") }
    guard result.withLock({ $0 }) else { fail("librime's sync tasks failed") }
    print("learned words synced\(service.userDataSyncDir.map { " (sync folder: \($0.path))" } ?? "")")
}
