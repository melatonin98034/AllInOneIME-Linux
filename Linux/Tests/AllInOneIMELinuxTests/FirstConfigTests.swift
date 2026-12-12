import AllInOneIMECore
@testable import AllInOneIMELinux
import Foundation
import Testing

/// `LinuxFirstConfig`: a new install offers Chinese and English and starts in Chinese; a config that exists
/// is never changed.
struct FirstConfigTests {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aNewInstallTypesChineseAndEnglish() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        #expect(Config.fresh.inputLanguages == [.english])  // the core's own fresh config, unchanged
        #expect(LinuxFirstConfig.ensure(at: url))
        let config = try Config.load(from: url)
        #expect(config.inputLanguages == [.chinese, .english])
        #expect(config.defaultInput == .chinese)
        #expect(!LinuxFirstConfig.ensure(at: url))  // only the first time
    }

    @Test func anExistingChoiceStays() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        _ = try Config.change(at: url) { $0.inputLanguages = [.english]; $0.defaultInput = .english }
        #expect(!LinuxFirstConfig.ensure(at: url))
        #expect(try Config.load(from: url).inputLanguages == [.english])
        // A link to nowhere is not "no config": nothing is written through it.
        let link = dir.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appendingPathComponent("missing.json").path)
        #expect(!LinuxFirstConfig.ensure(at: link))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("missing.json").path))
    }
}
