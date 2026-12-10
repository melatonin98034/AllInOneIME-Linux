import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The AI main line through the bridge, headless: a stub on-device model answers `@improve` (the repo's
/// rule: tests stub the provider), and the point under test is the shell's half of the chain — the answer
/// arrives on the model's own thread, and only the bridge's wake (`onWake`, which the C engine turns into
/// an idle callback that pumps) hands it in. Without the wake the results would sit in the bridge's inbox
/// and the panel would never change: the desktop acceptance's round 4 found exactly that, and this test
/// is its reproduction.
@Suite struct SessionBridgeAITests {
    /// A model that answers at once, with one polished line.
    private struct StubModel: AppleModelBackend {
        var availability: AppleModelAvailability { .available }
        var contextSize: Int { 128_000 }
        var supportedLanguages: Set<String> { ["zh", "en"] }
        func respond(to request: AppleModelRequest) -> AsyncThrowingStream<AppleModelSnapshot, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(AppleModelSnapshot(text: "你好呀"))
                continuation.finish()
            }
        }
    }

    @Test func aConversionAnswerIsWokenIntoThePanelAndCommits() {
        let client = RecordingIBusClient()
        let config: Config = {
            var config = Config.fresh
            config.inputLanguages = [.chinese, .english]
            config.defaultInput = .chinese
            config.provider = .apple
            return config
        }()
        var services = SessionServices.linux(engine: StandInEngine())
        services.loadSettings = { config }
        services.converter = Converter(loadConfig: { config }, loadJargon: { _ in [] }, appleModel: StubModel())
        let bridge = SessionBridge(client: client, services: services)
        // The C engine's part, in miniature: a wake pumps on the caller's thread (its idle callback).
        bridge.onWake = { bridge.pump() }

        func press(_ keyval: UInt32, _ typed: String) {
            _ = bridge.key(keyval: keyval, keycode: 0, state: 0, characters: typed)
        }
        func type(_ text: String) { for character in text { press(UInt32(character.unicodeScalars.first?.value ?? 0), String(character)) } }

        bridge.focusIn()
        type("@")
        type("improve")
        press(0xFF0D, "\r")  // Return: the command is chosen
        type("nihao")
        press(0x20, " ")     // Space: 你好 into the command's line
        press(0xFF0D, "\r")  // Return: the command runs

        // The answer lands when it lands; give it five seconds, as a typist would see it stream in.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, client.candidates?.rows.contains(where: { $0.text.contains("你好呀") }) != true {
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(client.candidates?.rows.contains { $0.text.contains("你好呀") } == true)
        press(0xFF0D, "\r")  // Return: the first version goes in
        bridge.flushAfterKey()
        #expect(client.commits.contains { $0.contains("你好呀") })
    }
}
