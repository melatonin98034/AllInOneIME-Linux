import AllInOneIMECore
import Foundation

/// Where the Linux shell keeps what is its own, under the XDG base directories, as the core's own paths do
/// (`CorePaths`: the config in `$XDG_CONFIG_HOME/allinoneime`, data in `$XDG_DATA_HOME/allinoneime`).
public enum LinuxPaths {
    /// This shell's own small values (`FileKeyValueStore`), beside the core's config: the config directory's
    /// `linux-defaults.json`. One file, written atomically through the platform's file ops.
    public static var defaultsFile: URL {
        CorePaths.configDir.appendingPathComponent("linux-defaults.json")
    }

    /// Where the shell's own files live: the core's data directory itself (`$XDG_DATA_HOME/allinoneime`
    /// — `CorePaths.dataDir` already ends in `allinoneime`; appending it again nested a second one).
    public static var dataDir: URL { CorePaths.dataDir }

    /// `@note`'s own folder on Linux (the shell's destination for Notes, where the Mac's is Apple
    /// Notes): the core's data directory's `notes`, beside the clipboard history's file.
    public static var notesDir: URL { CorePaths.dataDir.appendingPathComponent("notes", isDirectory: true) }

    /// `@reminder`'s store on Linux (there is no system reminders service to add to): one JSON file
    /// in the core's data directory, beside the clipboard history's.
    public static var remindersFile: URL { CorePaths.dataDir.appendingPathComponent("reminders.json") }

    /// Level one's shared data: rime-ice's files, as the install puts them (`/usr/share/allinoneime/rime`;
    /// `ALLINONEIME_RIME_SHARED_DIR` overrides, for a build tree or a test).
    public static var rimeSharedDir: URL {
        if let override = ProcessInfo.processInfo.environment["ALLINONEIME_RIME_SHARED_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL(fileURLWithPath: "/usr/share/allinoneime/rime", isDirectory: true)
    }

    /// Level one's user data (what librime learns, its compiled dictionaries, its logs): the core's config
    /// directory's `rime`, beside the config the shell reads (`ALLINONEIME_RIME_USER_DIR` overrides).
    public static var rimeUserDir: URL {
        if let override = ProcessInfo.processInfo.environment["ALLINONEIME_RIME_USER_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return CorePaths.configDir.appendingPathComponent("rime", isDirectory: true)
    }
}
