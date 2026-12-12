import AllInOneIMECore
import AllInOneIMELinux
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#endif

/// The twelfth round's commands: the settings' interface language, the AI page's Test Connection,
/// the About page's update check and Report Issue, and the language packs Quick's data comes from.
/// Each is the same call the Mac's surface makes (the core's own), printed as one line the settings
/// window can show; the two that wait on the network wait on a semaphore because this tool's whole
/// job is to wait — it is not the input method's thread (the repo's rule 6 is the engine's).

/// A value handed from the task below to the waiting tool, behind a lock.
private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    func put(_ value: T) { lock.withLock { self.value = value } }
    func take() -> T? { lock.withLock { value } }
}

/// Runs an async body to its end and hands its value back (this tool only; see the header).
/// Bounded: a network call that never answers must not hang the tool (and the settings
/// window waiting on it) forever — past the timeout the answer is nil, said as such.
func awaitResult<T: Sendable>(timeout: TimeInterval = 300,
                              _ body: @escaping @Sendable () async -> T) -> T? {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    Task.detached {
        box.put(await body())
        semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + timeout) == .success else { return nil }
    return box.take()
}

/// `ui-language`: the interface language the settings and panels speak (`Config.uiLanguage`): a
/// setting of "zh" (简体中文）, "en", or the system's, shown when no value is given.
func uiLanguageCommand(_ value: String?) {
    guard let value else {
        let config = load()
        print("interface language: \(config.uiLanguage ?? "system")")
        return
    }
    switch value {
    case "zh", "en":
        change { $0.uiLanguage = value }
        print("interface language: \(value)")
    case "system":
        change { $0.uiLanguage = nil }
        print("interface language: system")
    default:
        fail("usage: ui-language [zh | en | system]")
    }
}

/// `test-connection`: the AI page's Test button — the core's own test of the provider as configured
/// (`SettingsStore.testConnection`), its line printed as the settings window shows it.
func testConnectionCommand() {
    let config = load()
    guard let status = awaitResult(timeout: 300, {
        await SettingsStore.testConnection(config) { try await AWSCredentialResolver.shared.resolve(profile: $0) }
    }) else {
        fail("connection test: no answer within five minutes")
    }
    switch status {
    case let .passed(line):
        print("connection test: passed — \(line.replacingOccurrences(of: "\n", with: " · "))")
    case let .failed(line):
        print("connection test: failed — \(line)")
        exit(1)
    case .idle, .running:
        fail("connection test: no answer")
    }
}

/// `update-check`: the About page's check — the signed manifest read through the core's `Updater`
/// (`LinuxUpdateCheck.checkNow`), this build's version against its newest.
func updateCheckCommand() {
    guard let result = awaitResult(timeout: 120, { await LinuxUpdateCheck.checkNow() }), let result else {
        print("update check: the update server couldn't be reached")
        exit(1)
    }
    switch result.availability {
    case .upToDate:
        print("update check: \(result.current) is the newest version")
    case .available:
        print("update check: \(result.latest) is available (this is \(result.current)) — install the new package to update")
    case .needsNewerSystem:
        print("update check: \(result.latest) needs a newer system than this one (this is \(result.current))")
    }
}

/// `report-issue`: the About page's Report Issue — the new-issue address with this machine's
/// diagnostics in it (`LinuxIssueReport`), printed for the window to open.
func reportIssueCommand(_ title: String) {
    print(LinuxIssueReport.url(title: title, config: load()).absoluteString)
}

/// A pack archive downloaded in pieces: counted and hashed as it lands, stopped the
/// moment it passes the size the signed index states, so a hostile or broken server
/// can't fill the disk with an endless body the hash check would only catch at the end.
/// Redirects are followed only where the address stays https (or loopback http where the
/// library allows it) — the core's own download rule.
private final class PackDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var hasher = LinuxSHA256.Hasher()
    private var received: Int64 = 0
    private var failure: String?
    private let expectedSize: Int64
    private let allowsLocalHTTP: Bool
    private let done = DispatchSemaphore(value: 0)

    init(expectedSize: Int64, allowsLocalHTTP: Bool) {
        self.expectedSize = expectedSize
        self.allowsLocalHTTP = allowsLocalHTTP
    }

    /// Downloads `url` to `destination` (created 0600); returns the sha256 of what landed.
    func run(url: URL, to destination: URL) throws -> String {
        FileManager.default.createFile(atPath: destination.path, contents: nil,
                                       attributes: [.posixPermissions: 0o600])
        handle = try FileHandle(forWritingTo: destination)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 1_800
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        session.dataTask(with: url).resume()
        done.wait()
        session.invalidateAndCancel()
        try? handle?.close()
        if let failure { throw LanguagePackError.unreachable(failure) }
        guard received == expectedSize else { throw LanguagePackError.hashMismatch }
        return hasher.hexDigest()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let url = request.url
        let allowed = url?.scheme?.lowercased() == "https"
            || (allowsLocalHTTP && ["127.0.0.1", "localhost", "::1"].contains(url?.host ?? ""))
        if !allowed { lock.withLock { failure = "the pack's download redirected somewhere it must not" } }
        completionHandler(allowed ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.withLock { failure = "the pack's download answered HTTP \(http.statusCode)" }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        received += Int64(data.count)
        if received > expectedSize {
            failure = "the pack's download is larger than the index says"
            lock.unlock()
            dataTask.cancel()
            return
        }
        hasher.update(data)
        try? handle?.write(contentsOf: data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, failure == nil {
            lock.withLock { failure = error.localizedDescription }
        }
        done.signal()
    }
}

/// Runs the system tar with its output drained (a chatty listing must not block on a full
/// pipe) and a bound on its time. Returns its status and what it said.
private func runTar(_ arguments: [String], timeout: TimeInterval = 300) throws -> (status: Int32, output: String) {
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.arguments = arguments
    let pipe = Pipe()
    tar.standardOutput = pipe
    tar.standardError = pipe
    try tar.run()
    let drained = ResultBox<Data>()
    let reader = Thread {
        drained.put(pipe.fileHandleForReading.readDataToEndOfFile())
    }
    reader.start()
    let deadline = Date().addingTimeInterval(timeout)
    while tar.isRunning, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.1)
    }
    if tar.isRunning {
        tar.terminate()
        Thread.sleep(forTimeInterval: 2)
        if tar.isRunning { kill(tar.processIdentifier, SIGKILL) }
    }
    tar.waitUntilExit()
    while reader.isExecuting { Thread.sleep(forTimeInterval: 0.05) }
    let output = String(bytes: drained.take() ?? Data(), encoding: .utf8) ?? ""
    return (tar.terminationStatus, output)
}

/// The fallback `pack install` (see its note): the newest entry from the core's signed index,
/// downloaded in pieces against the entry's size and sha256, its listing judged entry by
/// entry before anything is extracted (no links, devices, or escapes), unpacked with the
/// system's tar under restricted flags, and put in place by the core store's `adopt` (its
/// content checked as a download's is). An installed pack is moved aside first — `adopt`
/// alone would return the old install and report the new version as installed — and put
/// back if the new one doesn't take.
private func installWithSystemTar(_ pack: LanguagePack, library: LanguagePackLibrary) async throws -> LanguagePackRecord {
    let index = try await library.fetchIndex()
    guard let entry = library.newest(pack, in: index) else { throw LanguagePackError.notOffered(pack.id) }
    guard let url = URL(string: entry.url, relativeTo: library.baseURL)?.absoluteURL,
          entry.sha256.count == 64, entry.sha256.allSatisfy({ $0.isHexDigit }) else {
        throw LanguagePackError.invalidEntry(entry.id)
    }
    if let problem = LinuxConfigValidation.packDownloadProblem(
        url: url, size: entry.size, allowsLocalHTTP: library.allowsLocalHTTP) {
        throw LanguagePackError.invalidEntry(problem)
    }
    // The work folder is beside the packs, not in the temporary directory: a pack unpacks to
    // hundreds of megabytes, and a small tmpfs (this VM's /tmp is 512 MB) would fill mid-unpack.
    let work = library.store.directory
        .appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: work) }
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let archive = work.appendingPathComponent("pack.tar.xz")
    let digest = try PackDownload(expectedSize: entry.size, allowsLocalHTTP: library.allowsLocalHTTP)
        .run(url: url, to: archive)
    guard digest == entry.sha256.lowercased() else { throw LanguagePackError.hashMismatch }

    // Judge the listing before extracting: every entry a regular file or directory inside
    // the folder, and the listed sizes within the installed cap.
    let listing = try runTar(["-t", "-v", "-J", "-f", archive.path])
    guard listing.status == 0 else {
        throw LanguagePackError.unpack("the system tar couldn't list the pack")
    }
    var listedBytes: Int64 = 0
    for line in listing.output.split(separator: "\n") {
        // GNU tar -tv: mode owner/group size date time name (the name may hold spaces).
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 6, let type = fields[0].first,
              let size = Int64(fields[2]) else {
            throw LanguagePackError.unpack("the pack's listing couldn't be read")
        }
        let name = fields[5...].joined(separator: " ")
        if let problem = LinuxConfigValidation.tarEntryProblem(type: type, name: name) {
            throw LanguagePackError.unpack(problem)
        }
        listedBytes += size
        guard listedBytes <= LanguagePackLibrary.maxInstalledBytes else {
            throw LanguagePackError.invalidContent("too large unpacked")
        }
    }

    let unpacked = work.appendingPathComponent("data", isDirectory: true)
    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
    let extracted = try runTar(LinuxConfigValidation.tarExtractArguments(
        archive: archive.path, into: unpacked.path))
    guard extracted.status == 0 else {
        throw LanguagePackError.unpack("the system tar couldn't unpack the pack")
    }

    let installed = library.store.directory.appendingPathComponent(pack.id, isDirectory: true)
    let aside = work.appendingPathComponent("previous", isDirectory: true)
    let hadInstalled = FileManager.default.fileExists(atPath: installed.path)
    if hadInstalled { try FileManager.default.moveItem(at: installed, to: aside) }
    do {
        return try library.store.adopt(pack, from: unpacked, version: entry.version, withLua: true)
    } catch {
        if hadInstalled { try? FileManager.default.moveItem(at: aside, to: installed) }
        throw error
    }
}

/// `scheme`: the Chinese typing scheme (`Config.pinyinScheme`) — full pinyin when no value is
/// given, else the scheme named: a Shuangpin, Zhuyin, Wubi, or Quick (`quick5`, whose data the
/// language pack carries; `LinuxPackRimeData`). The settings the Mac picks in Settings → Input.
func schemeCommand(_ value: String?) {
    guard let value else {
        print("pinyin scheme: \(load().typedPinyin.rawValue)")
        return
    }
    guard let scheme = PinyinScheme(rawValue: value) else {
        fail("usage: scheme <\(PinyinScheme.allCases.map(\.rawValue).joined(separator: " | "))> (full pinyin is rime_ice)")
    }
    change { SettingsSupport.applyPinyinScheme(scheme, to: &$0) }
    print("pinyin scheme: \(scheme.rawValue)")
}

/// `pack`: the language packs — what the catalog offers and what is installed, and installing one
/// (the Chinese pack carries Quick's data; `LinuxPackRimeData` links it where librime reads it).
func packCommand(_ rest: [String]) {
    switch rest.first {
    case "list", nil:
        guard rest.count <= 1 else { fail("usage: pack [list | install <id>]") }
        let store = LanguagePackStore()
        for pack in LanguagePack.catalog {
            let installed = store.installed(pack).map { "installed \($0.version)" } ?? "not installed"
            print("\(pack.id): \(installed)")
        }
    case "install":
        guard rest.count == 2, let pack = LanguagePack.catalog.first(where: { $0.id == rest[1] }) else {
            fail("usage: pack install <\(LanguagePack.catalog.map(\.id).joined(separator: " | "))>")
        }
        let outcome = awaitResult(timeout: 1_800) { () async -> String in
            let library = LanguagePackLibrary()
            do {
                let record = try await library.install(pack)
                return "installed \(record.id) \(record.version)"
            } catch {
                // The core's unpack calls /usr/bin/tar with bsdtar's flags (`--no-mac-metadata` and
                // its kin), which GNU tar refuses: on a GNU-tar system the install dies there, after
                // the download's hash has already checked out. The shell's fallback is for exactly
                // that failure and no other (`isGNUtarFlagFailure`): a hash mismatch, a pack not
                // offered, a corrupt archive are integrity answers the fallback must not bypass by
                // re-downloading what the core refused. Where it does run, it keeps every check the
                // core's path makes — the signed index, the entry's sha256 and size, the listing
                // judged before extraction, and the core store's own validation on the way in.
                guard LinuxConfigValidation.isGNUtarFlagFailure(error) else {
                    return "failed: \(error.localizedDescription)"
                }
                do {
                    let record = try await installWithSystemTar(pack, library: library)
                    return "installed \(record.id) \(record.version) (through the shell's tar: the core's unpack wants bsdtar's flags)"
                } catch {
                    return "failed: \(error.localizedDescription)"
                }
            }
        } ?? "failed: no answer within thirty minutes"
        print("pack \(pack.id): \(outcome)")
        if outcome.hasPrefix("failed") { exit(1) }
    default:
        fail("usage: pack [list | install <id>]")
    }
}
