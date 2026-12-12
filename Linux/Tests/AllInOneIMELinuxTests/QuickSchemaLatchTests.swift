import AllInOneIMECore
import Foundation
import Testing

@testable import AllInOneIMELinux

/// The packaged build's Quick never engaging: the schema selection attempted while librime deployed
/// failed once and the core never asked again, because level one never reported `.starting` and the
/// engine was never invalidated. These pin the shell's half of the contract the core assumes.
@Suite struct QuickSchemaLatchTests {
    @Test func engineValidityFollowsDeploymentAndGeneration() {
        // Deploying: never valid, session or not — the core drops the engine and clears the schema
        // it had selected, so a selection that failed mid-deployment is asked for again after it.
        #expect(!RimeEngine.isValid(ready: false, generation: 1, sessionGeneration: 1, hasSession: true))
        #expect(!RimeEngine.isValid(ready: false, generation: 1, sessionGeneration: -1, hasSession: false))
        // Deployed, no session made yet: valid; the first key makes one and selects on it.
        #expect(RimeEngine.isValid(ready: true, generation: 1, sessionGeneration: -1, hasSession: false))
        // Deployed, session of this generation: valid.
        #expect(RimeEngine.isValid(ready: true, generation: 2, sessionGeneration: 2, hasSession: true))
        // A redeploy dropped the session (the generation moved): invalid until the core takes the
        // engine afresh and its new session is selected on.
        #expect(!RimeEngine.isValid(ready: true, generation: 3, sessionGeneration: 2, hasSession: true))
    }

    @Test func schemaListAtStartListsQuickBesideFullPinyin() throws {
        // The start's schema list (`prepareUserFolder` through `LinuxRimeFollow.applySchemaList`)
        // for a config typing Quick: quick5 is listed beside rime_ice, so the first deployment
        // compiles it — forcing full pinyin here was what left the first selection nothing to take.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aioime-quick-latch-\(UUID().uuidString)", isDirectory: true)
        let user = folder.appendingPathComponent("user", isDirectory: true)
        let shared = folder.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("schema:\n  schema_id: quick5\n".utf8)
            .write(to: shared.appendingPathComponent("quick5.schema.yaml"))
        let applied = try LinuxRimeFollow.applySchemaList(.quick, userDir: user, shared: shared)
        #expect(applied.outcome == .written)
        let list = try String(contentsOf: user.appendingPathComponent("default.custom.yaml"),
                              encoding: .utf8)
        #expect(list.contains("- schema: rime_ice"))
        #expect(list.contains("- schema: quick5"))
        // Written once is written: the same scheme again is no rewrite and no redeploy owed.
        let again = try LinuxRimeFollow.applySchemaList(.quick, userDir: user, shared: shared)
        #expect(again.outcome == .unchanged)
    }

    @Test func standInEngineStaysLevelOneAndValid() {
        // The tests' engine is not librime's: level one hands it out at once and it never goes
        // invalid, as before.
        let engine = StandInEngine()
        let services = SessionServices.linux(engine: engine)
        switch services.levelOne() {
        case let .engine(given): #expect(given === engine)
        case .starting, .none: Issue.record("the stand-in engine wasn't handed out")
        }
        #expect(services.engineIsValid(engine))
    }
}
