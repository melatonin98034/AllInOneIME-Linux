import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// Round 20's runtime Quick switch never engaging: the one schema
/// selection the core asks for failed (it races the async follow's
/// write and deployment, or a redeploy dropping the session under it)
/// and stayed latched, full pinyin typing on through refocus and
/// minutes of waiting, while a cold start in Quick and Quick back to
/// full pinyin both worked. The engine now owes a failed selection a
/// bounded retry (`SchemaSelectionRetry`): it invalidates itself, the
/// core clears its latch and asks again, and the picked scheme engages
/// without an IBus restart.
@Suite struct Round20QuickRetryTests {
    // MARK: The retry bound

    @Test func retriesAreBoundedPerSchemaAndGeneration() {
        var retry = SchemaSelectionRetry()
        var owedNow = false
        // The first failure and each retry within the limit are owed.
        for failure in 1...(SchemaSelectionRetry.retryLimit + 1) {
            owedNow = retry.record(schema: "quick5", generation: 7, selected: false)
            #expect(owedNow == (failure <= SchemaSelectionRetry.retryLimit))
            #expect(retry.failures == failure)
        }
        // Past the limit in this generation: given up, so a scheme
        // whose data isn't installed doesn't invalidate every key.
        owedNow = retry.record(schema: "quick5", generation: 7, selected: false)
        #expect(!owedNow)
        #expect(!retry.owed(generation: 7))
        // A redeploy (a new generation) owes the ask again, with a
        // fresh count: that deployment is what compiles the scheme.
        #expect(retry.owed(generation: 8))
        owedNow = retry.record(schema: "quick5", generation: 8, selected: false)
        #expect(owedNow)
        #expect(retry.failures == 1)
        // Another scheme starts its own count, and a success forgets all.
        owedNow = retry.record(schema: "wubi86", generation: 8, selected: false)
        #expect(owedNow)
        #expect(retry.failures == 1)
        owedNow = retry.record(schema: "wubi86", generation: 8, selected: true)
        #expect(!owedNow)
        #expect(retry.failedSchema == nil)
        #expect(!retry.owed(generation: 8))
    }

    // MARK: Through the bridge, as the field sees it

    /// Level one whose Quick selection fails the first `failures`
    /// asks — the deployment not landed yet — then takes, with the
    /// production retry state deciding its validity, as `RimeEngine`
    /// wires it (`isValid` false while a retry is owed and ready).
    private final class FlakyQuickEngine: PinyinEngine {
        var failuresLeft: Int
        private(set) var schema = "rime_ice"
        private(set) var attempts: [String] = []
        private var retry = SchemaSelectionRetry()
        private var input = ""
        private var pending: String?
        private let dictionary: [String: [String: [String]]] = [
            "rime_ice": ["a": ["啊"], "ab": ["岸邊", "安保"], "fd": ["饭店"]],
            "quick5": ["a": ["日"], "ab": ["明"], "fd": ["米"]],
        ]

        init(failures: Int) { failuresLeft = failures }

        var isValid: Bool { !retry.owed(generation: 1) }

        func selectSchema(_ id: String) -> Bool {
            attempts.append(id)
            if id == schema {
                retry.reset()
                return true
            }
            if failuresLeft > 0 {
                failuresLeft -= 1
                retry.record(schema: id, generation: 1, selected: false)
                return false
            }
            schema = id
            input = ""
            retry.record(schema: id, generation: 1, selected: true)
            return true
        }

        private func candidates() -> [String] {
            dictionary[schema]?[input] ?? (input.isEmpty ? [] : [input])
        }

        func processKey(_ keycode: Int32, mask: Int32) -> Bool {
            switch keycode {
            case 0x61...0x7A:
                input.append(Character(Unicode.Scalar(UInt8(keycode))))
                return true
            case RimeKey.space where !input.isEmpty:
                pending = (pending ?? "") + candidates()[0]
                input = ""
                return true
            case RimeKey.escape where !input.isEmpty:
                input = ""
                return true
            default:
                return !input.isEmpty
            }
        }

        func takeCommit() -> String? { defer { pending = nil }; return pending }
        func snapshot() -> EngineSnapshot {
            EngineSnapshot(
                isComposing: !input.isEmpty, preedit: input, cursor: input.count,
                candidates: candidates().enumerated().map {
                    EngineCandidate(label: String($0.offset + 1), text: $0.element)
                },
                highlighted: 0, isAsciiMode: false)
        }
        func selectCandidate(onPage index: Int) -> Bool {
            guard candidates().indices.contains(index) else { return false }
            pending = (pending ?? "") + candidates()[index]
            input = ""
            return true
        }
        func commitComposition() -> String? {
            guard !input.isEmpty else { return nil }
            pending = (pending ?? "") + candidates()[0]
            input = ""
            return takeCommit()
        }
        var rawInput: String { input }
        func clearComposition() { input = "" }
        func setAsciiMode(_ on: Bool) {}
    }

    @Test func quickEngagesAfterFailedSelectionsWithoutRestart() {
        var config = Config.fresh
        config.inputLanguages = [.chinese, .english]
        config.defaultInput = .chinese
        config.chineseCharacters = nil
        let box = LockedBox(config)
        // The first two asks fail, as they did racing the deployment.
        let engine = FlakyQuickEngine(failures: 2)
        let client = RecordingIBusClient()
        var services = SessionServices.linux(engine: engine)
        services.loadSettings = { box.withLock { $0 } }
        services.unwrittenRemovals = { [] }
        services.removeCandidate = { _ in }
        services.learnEnglishWord = { _ in }
        services.levelOne = { .engine(engine) }
        services.engineIsValid = { _ in engine.isValid }
        let bridge = SessionBridge(client: client, services: services)
        bridge.configProblemProvider = { nil }
        bridge.schemeMissingFiles = { _ in [] }
        func press(_ keyval: UInt32, _ typed: String) {
            _ = bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
        }
        func type(_ text: String) {
            for character in text {
                press(character.unicodeScalars.first?.value ?? 0, String(character))
            }
        }
        bridge.focusIn()
        // Quick picked and saved, as Settings writes it (Hong Kong
        // characters with it); the field refocuses and types at once.
        box.withLock { SettingsSupport.applyPinyinScheme(.quick, to: &$0) }
        bridge.focusOut()
        bridge.focusIn()
        type("ab")
        press(0x20, " ")
        // However the failed asks fell, Quick is what types now, in
        // the same field and process: ab is 明, fd is 米.
        type("ab")
        #expect(client.candidates?.rows.first?.text == "明")
        press(0x20, " ")
        type("fd")
        press(0x20, " ")
        #expect(engine.schema == "quick5")
        #expect(client.commits.suffix(2) == ["明", "米"])
        #expect(engine.attempts.filter { $0 == "quick5" }.count >= 3)
    }
}
