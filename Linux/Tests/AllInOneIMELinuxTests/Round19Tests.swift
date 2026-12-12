import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 19, group A: the fresh-install Chinese default, the Zhuyin/Wubi
/// data in the package, and `@settings` starting from a folder the user
/// can enter (round 18's failures 1, 2 and 4).
struct Round19Tests {
    @Test func aNewUserStartsInChineseWithEnglishBesideIt() {
        let fresh = LinuxConfigAdapt.freshConfig()
        #expect(fresh.inputLanguages == [.chinese, .english])
        #expect(fresh.defaultInput == .chinese)
        // The core's own fresh config, as the engine's cache hands it over
        // where no file exists yet, adapts to the same.
        let adapted = LinuxConfigAdapt.adapt(Config.fresh, configFileExists: false)
        #expect(adapted.inputLanguages == [.chinese, .english])
        #expect(adapted.defaultInput == .chinese)
    }

    @Test func aSavedEnglishOnlyConfigIsRespected() {
        var config = Config.fresh
        config.inputLanguages = [.english]
        config.defaultInput = .english
        let adapted = LinuxConfigAdapt.adapt(config, configFileExists: true)
        #expect(adapted.inputLanguages == [.english])
        #expect(adapted.defaultInput == .english)
        // And a saved start input of English with Chinese on stays English.
        config.inputLanguages = [.english, .chinese]
        #expect(LinuxConfigAdapt.adapt(config, configFileExists: true).defaultInput == .english)
    }

    @Test func settingsWindowStartsFromAnEnterableFolder() {
        // Not this process's working directory, whatever it is: the
        // engine inherits the daemon's, and an unenterable one made
        // `Process.run` refuse the start (round 18's `@settings`).
        let directory = LinuxSettingsWindow.spawnDirectory
        #expect(directory == FileManager.default.homeDirectoryForCurrentUser
                || directory.path == "/")
        #expect(FileManager.default.isExecutableFile(atPath: directory.path))
    }

    @Test func zhuyinAndWubiDataShipInThePackage() throws {
        let linuxDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func read(_ relative: String) throws -> String {
            try String(contentsOf: linuxDir.appendingPathComponent(relative), encoding: .utf8)
        }
        let makefile = try read("IBus/Makefile")
        let check = try read("packaging/check-package.sh")
        let build = try read("packaging/build-deb.sh")
        // Every file the schemes need (`PinyinScheme.zhuyinData`/`wubiData`)
        // is installed by the Makefile and asserted in the staged package,
        // and each upstream repository's license travels with it.
        for file in PinyinScheme.zhuyinData + PinyinScheme.wubiData {
            #expect(makefile.contains(file), "Makefile install does not carry \(file)")
            #expect(check.contains("usr/share/allinoneime/rime/\(file)"),
                    "check-package does not assert \(file)")
        }
        for repo in ["rime-bopomofo", "rime-terra-pinyin", "rime-stroke", "rime-wubi"] {
            #expect(build.contains("\(repo)/LICENSE"), "build-deb does not carry \(repo)'s license")
            #expect(check.contains("licenses/\(repo)-LICENSE"),
                    "check-package does not assert \(repo)'s license")
        }
    }
}
