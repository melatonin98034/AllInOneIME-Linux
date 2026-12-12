import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The input fields' settings surface (`SettingsInputFields`): each CLI command's
/// parse-and-apply and the dump's section for it, round-tripped on a throwaway
/// `Config` in hand — no config file, keyring or `~/.aws` of the user's is touched
/// (the AWS names and the Rime folder are given, as the dump's caller gives them).
@Suite struct SettingsInputFieldsTests {
    private func dump(_ config: Config) -> [String: Any] {
        SettingsSupport.inputFieldsDump(config, awsProfileNames: ["default", "work"],
                                        rimeFolder: "/tmp/rime")
    }

    @Test func schemeAndCharactersRoundTrip() {
        var config = Config.default
        // Zhuyin picked first picks Taiwan's characters, as the Mac's Settings does.
        SettingsSupport.applyPinyinScheme(.zhuyin, to: &config)
        #expect(config.typedPinyin == .zhuyin)
        #expect(config.chineseCharacters == .taiwan)
        // Characters already picked stay when Quick follows.
        SettingsSupport.applyPinyinScheme(.quick, to: &config)
        #expect(config.chineseCharacters == .taiwan)
        var fresh = Config.default
        SettingsSupport.applyPinyinScheme(.quick, to: &fresh)
        #expect(fresh.chineseCharacters == .hongkong)

        let view = dump(config)
        #expect(view["pinyinScheme"] as? String == "quick5")
        let schemes = view["pinyinSchemes"] as? [[String: Any]] ?? []
        #expect(schemes.map { $0["id"] as? String ?? "" } == PinyinScheme.allCases.map(\.rawValue))
        #expect(schemes.first?["nameZh"] as? String == "全拼")
        // Availability is the engine's answer (`LinuxSchemeData`), carried
        // in the dump so Settings can't keep blocking a scheme whose
        // data has arrived.
        #expect(schemes.allSatisfy { $0["available"] is Bool })
        let available = SettingsSupport.inputFieldsDump(
            config, awsProfileNames: [], rimeFolder: "/tmp/rime",
            schemeAvailable: { $0 == .wubi || $0 == .zhuyin })
        let availableSchemes = available["pinyinSchemes"] as? [[String: Any]] ?? []
        #expect(availableSchemes.first { $0["id"] as? String == "wubi86" }?["available"] as? Bool == true)
        #expect(availableSchemes.first { $0["id"] as? String == "bopomofo" }?["available"] as? Bool == true)
        #expect(availableSchemes.first { $0["id"] as? String == "full" }?["available"] as? Bool == false)

        #expect(SettingsSupport.applyChineseCharacters("simplified", to: &config))
        #expect(config.chineseCharacters == .simplified)
        #expect(SettingsSupport.applyChineseCharacters("system", to: &config))
        #expect(config.chineseCharacters == nil)
        #expect(dump(config)["chineseCharacters"] as? String == "system")
        #expect(!SettingsSupport.applyChineseCharacters("traditional", to: &config))
        #expect(config.chineseCharacters == nil)
    }

    @Test func fuzzyPinyinComesFromTheCoreCatalog() {
        var config = Config.default
        #expect(SettingsSupport.applyFuzzyPinyin("in-ing,z-zh", to: &config))
        // The catalog's order, as the Mac saves it.
        #expect(config.fuzzyPinyin == ["z-zh", "in-ing"])
        let fuzzy = dump(config)["fuzzyPinyin"] as? [String: Any] ?? [:]
        #expect(fuzzy["enabled"] as? [String] == ["z-zh", "in-ing"])
        let pairs = fuzzy["pairs"] as? [[String: String]] ?? []
        #expect(pairs.map { $0["id"] ?? "" } == FuzzyPinyin.pairs.map(\.id))
        #expect(!SettingsSupport.applyFuzzyPinyin("z-zh,z-zh", to: &config))
        #expect(!SettingsSupport.applyFuzzyPinyin("x-y", to: &config))
        #expect(config.fuzzyPinyin == ["z-zh", "in-ing"])
        #expect(SettingsSupport.applyFuzzyPinyin("", to: &config))
        #expect(config.fuzzyPinyin.isEmpty)
    }

    @Test func outputLanguagesKeepTheirOrderAndUnknownOnes() {
        var config = Config.default
        #expect(SettingsSupport.applyOutputLanguages("ja,en,zh", to: &config))
        #expect(config.outputLanguages.map(\.code) == ["ja", "en", "zh"])
        #expect(config.outputLanguage.code == "ja")
        #expect(!SettingsSupport.applyOutputLanguages("", to: &config))
        #expect(!SettingsSupport.applyOutputLanguages("en,en", to: &config))
        #expect(!SettingsSupport.applyOutputLanguages("xx", to: &config))
        #expect(config.outputLanguages.map(\.code) == ["ja", "en", "zh"])

        // A language the catalog doesn't name, already in the file: shown in the
        // dump's catalog and kept by an apply that names it.
        config.setOrder([OutputLanguage("zh-Hant-TW"), .english])
        let output = dump(config)["outputLanguages"] as? [String: Any] ?? [:]
        #expect(output["enabled"] as? [String] == ["zh-Hant-TW", "en"])
        let catalog = output["catalog"] as? [[String: String]] ?? []
        #expect(catalog.map { $0["code"] ?? "" }
            == OutputLanguage.catalog.map(\.code) + ["zh-Hant-TW"])
        #expect(SettingsSupport.applyOutputLanguages("en,zh-Hant-TW", to: &config))
        #expect(config.outputLanguages.map(\.code) == ["en", "zh-Hant-TW"])
    }

    @Test func candidateListsRoundTrip() {
        var config = Config.default
        config.removedCandidates = ["鸡虎", "Bedrock"]
        let added = SettingsSupport.addEnglishWords("Bedrock, Kiro", to: &config)
        #expect(added.words == ["Bedrock", "Kiro"])
        // Adding the word takes it off the removed list, as Settings' Add does.
        #expect(config.removedCandidates == ["鸡虎"])
        #expect(dump(config)["englishWords"] as? [String] == ["Bedrock", "Kiro"])
        #expect(dump(config)["removedCandidates"] as? [String] == ["鸡虎"])

        #expect(SettingsSupport.restoreRemovedCandidate("鸡虎", to: &config))
        #expect(config.removedCandidates.isEmpty)
        #expect(!SettingsSupport.restoreRemovedCandidate("鸡虎", to: &config))

        #expect(SettingsSupport.removeEnglishWord("bedrock", to: &config))
        #expect(config.englishWords == ["Kiro"])
        #expect(!SettingsSupport.removeEnglishWord("bedrock", to: &config))
    }

    @Test func profileLayoutSelectionAndActionKeyRoundTrip() {
        var config = Config.default
        #expect(SettingsSupport.applyAWSProfile("work", to: &config))
        #expect(dump(config)["awsProfile"] as? String == "work")
        #expect(dump(config)["awsProfiles"] as? [String] == ["default", "work"])
        #expect(dump(config)["rimeFolder"] as? String == "/tmp/rime")
        #expect(!SettingsSupport.applyAWSProfile("two words", to: &config))
        #expect(!SettingsSupport.applyAWSProfile("  ", to: &config))
        #expect(config.awsProfile == "work")

        #expect(SettingsSupport.applyCandidateLayout("vertical", to: &config))
        #expect(dump(config)["candidateLayout"] as? String == "vertical")
        #expect(!SettingsSupport.applyCandidateLayout("diagonal", to: &config))

        config.useSelection = false
        #expect(dump(config)["useSelection"] as? Bool == false)

        #expect(SettingsSupport.applyActionKey("space", to: &config))
        #expect(config.actionKey == .space)
        #expect(dump(config)["actionKey"] as? String == "space")
        // A recorded shortcut is shown as itself and never made from a name.
        config.actionKey = .shortcut(KeyShortcut(usage: 40, modifiers: [.control], name: "⌃⏎"))
        #expect(dump(config)["actionKey"] as? String == "shortcut")
        #expect(!SettingsSupport.applyActionKey("shortcut", to: &config))
        #expect(SettingsSupport.applyActionKey("enter", to: &config))
        #expect(config.actionKey == .enter)
    }

    @Test func notionTargetIsKeptAsTheDestination() {
        var config = Config.default
        let target = NotionTarget(id: "12345678-1234-1234-1234-123456789abc",
                                  kind: .database, title: "Inbox")
        SettingsSupport.applyNotionTarget(target, to: &config)
        #expect(config.notes.notion == target)
        #expect(config.notes.destination == .notion)
    }

    /// The window's half, in Python as it ships: `normalize_data` carries the new
    /// dump fields (and defaults them from an empty dump), the settings lock tells
    /// "already open" from "lock refused" (a fifo at the lock's name is refused by
    /// the fstat check, not locked), and an empty `XDG_CONFIG_HOME` falls back to
    /// `~/.config` in the first-run flag's path.
    @Test func windowNormalizeLockAndFirstRun() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-inputfields-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let linuxDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = """
        import importlib.machinery, importlib.util, os, sys
        def load(name, path):
            loader = importlib.machinery.SourceFileLoader(name, path)
            spec = importlib.util.spec_from_loader(name, loader)
            module = importlib.util.module_from_spec(spec)
            loader.exec_module(module)
            return module
        settings = load("settings", sys.argv[1])
        data = settings.normalize_data({
            "pinyinScheme": "quick5", "chineseCharacters": "hongkong",
            "fuzzyPinyin": {"enabled": ["z-zh"], "pairs": [{"id": "z-zh", "label": "z"}]},
            "outputLanguages": {"enabled": ["ja"], "catalog": [{"code": "ja"}]},
            "removedCandidates": ["x"], "englishWords": ["Kiro"],
            "awsProfile": "work", "awsProfiles": ["work"], "rimeFolder": "/tmp/rime",
            "candidateLayout": "vertical", "useSelection": False,
            "actionKey": "space", "actionKeys": [{"id": "space"}],
        })
        assert data["pinyinScheme"] == "quick5" and data["chineseCharacters"] == "hongkong"
        assert data["fuzzyPinyin"]["enabled"] == ["z-zh"]
        assert data["outputLanguages"]["enabled"] == ["ja"]
        assert data["removedCandidates"] == ["x"] and data["englishWords"] == ["Kiro"]
        assert data["awsProfile"] == "work" and data["rimeFolder"] == "/tmp/rime"
        assert data["candidateLayout"] == "vertical" and data["useSelection"] is False
        assert data["actionKey"] == "space"
        empty = settings.normalize_data({})
        assert empty["pinyinScheme"] == "full" and empty["chineseCharacters"] == "system"
        assert empty["useSelection"] is True and empty["actionKey"] == "enter"
        # A fifo at the lock's name: refused, not "already open".
        os.mkfifo(os.path.join(os.environ["XDG_RUNTIME_DIR"], "allinoneime-settings.lock"))
        assert settings.acquire_single_instance() is False
        assert settings._instance_lock_status == "lock-refused", settings._instance_lock_status
        os.unlink(os.path.join(os.environ["XDG_RUNTIME_DIR"], "allinoneime-settings.lock"))
        assert settings.acquire_single_instance() is True
        assert settings._instance_lock_status == "acquired"
        # Empty XDG_CONFIG_HOME: the flag path falls back to ~/.config.
        os.environ["XDG_CONFIG_HOME"] = ""
        firstrun = load("firstrun", sys.argv[2])
        assert firstrun.FLAG == os.path.join(
            os.path.expanduser("~/.config"), "allinoneime", "firstrun-done"), firstrun.FLAG
        print("ok")
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script,
                             linuxDir.appendingPathComponent("Settings/allinoneime-settings").path,
                             linuxDir.appendingPathComponent("Settings/allinoneime-firstrun").path]
        var environment = ProcessInfo.processInfo.environment
        environment["XDG_RUNTIME_DIR"] = folder.path
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(process.terminationStatus == 0, "\(output)")
        #expect(output.contains("ok"), "\(output)")
    }
}
