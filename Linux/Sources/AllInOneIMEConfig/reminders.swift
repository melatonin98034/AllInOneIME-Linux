import AllInOneIMECore
import AllInOneIMELinux
import Foundation

/// The reminder alarm's and Rime sync's commands (`main.swift`'s switch): the shell's own machinery,
/// run as their own processes — systemd runs `remind-fire` at a reminder's time, the session's
/// autostart runs `reminder-daemon`, and `rime-sync` is asked for by hand (the Mac's learned-word
/// sync is its iCloud controller's, which has no counterpart here).

/// `remind-fire <id>`: the alarm for one reminder, as its systemd timer's service runs it
/// (`LinuxReminderScheduler.fire` — marked fired first, then the notification).
func remindFire(_ id: String) {
    let fired = LinuxReminderScheduler.shared.fire(id: id)
    print(fired ? "reminder \(id): fired" : "reminder \(id): nothing to fire (unknown, timeless, or already fired)")
}

/// `reminder-daemon`: the watcher for sessions with no systemd user manager — reads the store every
/// few seconds and fires what is due (`LinuxReminderScheduler.fireDue`). Runs until the session ends
/// it; started by the install's autostart entry, as it is started here by hand for a test.
func reminderDaemon() -> Never {
    FileHandle.standardError.write(Data("allinoneime-config: reminder daemon watching \(LinuxPaths.remindersFile.path)\n".utf8))
    while true {
        for stored in LinuxReminderScheduler.shared.fireDue() {
            FileHandle.standardError.write(Data("allinoneime-config: reminder fired: \(stored.title)\n".utf8))
        }
        Thread.sleep(forTimeInterval: 5)
    }
}

/// `rime-sync`: the learned words synced with the sync folder's other installations
/// (`RimeServiceLinux.syncUserData`), waited out here — a command can wait; the engine's keys never
/// do. Prints the sync folder librime names, so what was synced where is on the record.
func rimeSync() {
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
