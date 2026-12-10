import AllInOneIMECore
import Foundation

/// Looking for a new version by itself, as the Mac's `UpdateController` does: at most once a day
/// (`UpdateSchedule`), only while the setting is on, and a newer one is announced with a desktop
/// notification while its setting is on — the download itself is the package's (a new .deb, as
/// `packaging/README.md` says: this shell's releases are packages, not the manifest's Mac archive,
/// whose version the signed manifest still vouches for). The check is the core's `Updater` over the
/// same signed manifest the Mac reads; the install ID is kept and forgotten as the Mac keeps and
/// forgets its own (`Config.sendsInstallID`), in this shell's defaults.
///
/// Asked as a field's bridge is made, so asking itself must cost the engine's thread nothing: the
/// decision (config, schedule) is made on a queue of its own, at most once per
/// `reevaluateInterval` in a process — a bridge made per field never re-reads the config and the
/// defaults per field to learn a check isn't due.
public enum LinuxUpdateCheck {
    /// The manifest every platform's check reads (the Mac's `defaultManifestURL`, in its shell),
    /// built from its parts; nil only where the parts don't make a URL, and then no check runs.
    public static let manifestURL: URL? = {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "allinoneime.com"
        components.path = "/update-v2.json"
        return components.url
    }()

    private static let lastSuccessKey = "linuxUpdateLastSuccess"
    private static let lastAttemptKey = "linuxUpdateLastAttempt"
    private static let installIDKey = "linuxInstallID"
    /// How often the due decision is re-made in one process, at most.
    static let reevaluateInterval: TimeInterval = 3600
    /// The decision's state: when it was last made, and whether a check has started from it.
    private static let decision = LockedBox<(evaluatedAt: Date?, started: Bool)>((nil, false))
    private static let queue = DispatchQueue(label: "allinoneime.update-check", qos: .utility)

    /// Runs a check when one is due; called as a field's bridge is made (the Mac checks at launch
    /// and as a field is activated). The asking only queues the decision; not due, a check
    /// already started in this process, or a decision made within the hour: nothing.
    public static func runIfDue(now: Date = Date()) {
        let ask = decision.withLock { state -> Bool in
            if let evaluatedAt = state.evaluatedAt,
               now.timeIntervalSince(evaluatedAt) < reevaluateInterval {
                return false
            }
            state.evaluatedAt = now
            return true
        }
        guard ask else { return }
        queue.async { evaluate(now: now) }
    }

    private static func evaluate(now: Date) {
        let due: Bool? = decision.withLock { state in
            guard !state.started else { return nil }
            guard let config = try? Config.load(), config.checkForUpdates else { return nil }
            let defaults = Platform.current.defaults
            let success = defaults.string(forKey: lastSuccessKey).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            let attempt = defaults.string(forKey: lastAttemptKey).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            guard UpdateSchedule.isDue(now: now, lastSuccess: success, lastAttempt: attempt, enabled: true) else { return nil }
            state.started = true
            defaults.set(String(now.timeIntervalSince1970), forKey: lastAttemptKey)
            return config.notifiesUpdates
        }
        guard let due else { return }
        Task.detached { await check(now: now, notifies: due) }
    }

    /// One check, whenever it is asked for (the config tool's `update-check` runs this shape by hand):
    /// the manifest's version against this build's, and what that means.
    public static func checkNow() async -> (current: String, latest: String, availability: UpdateAvailability)? {
        guard let manifestURL else { return nil }
        let updater = Updater(manifestURL: manifestURL, installID: installID())
        guard let (manifest, availability, _, _) = try? await updater.check() else { return nil }
        return (AppVersion.string, manifest.version, availability)
    }

    private static func check(now: Date, notifies: Bool) async {
        guard let result = await checkNow() else { return }
        Platform.current.defaults.set(String(now.timeIntervalSince1970), forKey: lastSuccessKey)
        guard result.availability == .available, notifies else { return }
        LinuxDesktopNotification.send(title: "AllInOneIME \(result.latest)",
                                      body: "A new version is available — this one is \(result.current).")
    }

    /// This install's ID while sending it is on (made once, kept in the defaults); off, it is
    /// forgotten and nothing is sent, as the Mac forgets its own. A config that can't be read
    /// is neither: nothing is sent, and the ID stands — a corrupt file must not forget it.
    static func installID(config: () throws -> Config = { try Config.load() }) -> String? {
        let defaults = Platform.current.defaults
        guard let config = try? config() else { return nil }
        guard config.sendsInstallID else {
            defaults.removeValue(forKey: installIDKey)
            return nil
        }
        if let kept = defaults.string(forKey: installIDKey), InstallID.isValid(kept) { return kept }
        let made = InstallID.make()
        defaults.set(made, forKey: installIDKey)
        return made
    }
}
