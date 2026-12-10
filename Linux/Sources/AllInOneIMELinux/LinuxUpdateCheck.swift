import AllInOneIMECore
import Foundation

/// Looking for a new version by itself, as the Mac's `UpdateController` does: at most once a day
/// (`UpdateSchedule`), only while the setting is on, and a newer one is announced with a desktop
/// notification while its setting is on — the download itself is the package's (a new .deb, as
/// `packaging/README.md` says: this shell's releases are packages, not the manifest's Mac archive,
/// whose version the signed manifest still vouches for). The check is the core's `Updater` over the
/// same signed manifest the Mac reads; the install ID is kept and forgotten as the Mac keeps and
/// forgets its own (`Config.sendsInstallID`), in this shell's defaults.
public enum LinuxUpdateCheck {
    /// The manifest every platform's check reads (the Mac's `defaultManifestURL`, in its shell).
    public static let manifestURL = URL(string: "https://allinoneime.com/update-v2.json")!

    private static let lastSuccessKey = "linuxUpdateLastSuccess"
    private static let lastAttemptKey = "linuxUpdateLastAttempt"
    private static let installIDKey = "linuxInstallID"
    /// Whether a check has started in this process (the schedule's dates govern the rest).
    private static let started = LockedBox(false)

    /// Runs a check when one is due; called as a field's bridge is made (the Mac checks at launch
    /// and as a field is activated). Not due, or a check already started in this process: nothing.
    public static func runIfDue(now: Date = Date()) {
        let due: Bool = started.withLock { started in
            guard !started else { return false }
            guard let config = try? Config.load(), config.checkForUpdates else { return false }
            let defaults = Platform.current.defaults
            let success = defaults.string(forKey: lastSuccessKey).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            let attempt = defaults.string(forKey: lastAttemptKey).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            guard UpdateSchedule.isDue(now: now, lastSuccess: success, lastAttempt: attempt, enabled: true) else { return false }
            started = true
            defaults.set(String(now.timeIntervalSince1970), forKey: lastAttemptKey)
            return true
        }
        guard due else { return }
        Task.detached { await check(now: now) }
    }

    /// One check, whenever it is asked for (the config tool's `update-check` runs this shape by hand):
    /// the manifest's version against this build's, and what that means.
    public static func checkNow() async -> (current: String, latest: String, availability: UpdateAvailability)? {
        let updater = Updater(manifestURL: manifestURL, installID: installID())
        guard let (manifest, availability, _, _) = try? await updater.check() else { return nil }
        return (AppVersion.string, manifest.version, availability)
    }

    private static func check(now: Date) async {
        guard let result = await checkNow() else { return }
        Platform.current.defaults.set(String(now.timeIntervalSince1970), forKey: lastSuccessKey)
        guard result.availability == .available,
              let config = try? Config.load(), config.notifiesUpdates else { return }
        LinuxDesktopNotification.send(title: "AllInOneIME \(result.latest)",
                                      body: "A new version is available — this one is \(result.current).")
    }

    /// This install's ID while sending it is on (made once, kept in the defaults); off, it is
    /// forgotten and nothing is sent, as the Mac forgets its own.
    private static func installID() -> String? {
        let defaults = Platform.current.defaults
        guard let config = try? Config.load(), config.sendsInstallID else {
            defaults.removeValue(forKey: installIDKey)
            return nil
        }
        if let kept = defaults.string(forKey: installIDKey), InstallID.isValid(kept) { return kept }
        let made = InstallID.make()
        defaults.set(made, forKey: installIDKey)
        return made
    }
}
