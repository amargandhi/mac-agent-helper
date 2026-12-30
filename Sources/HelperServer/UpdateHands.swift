import Darwin
import Foundation
import HelperCore
import Security

/// Why an update stopped, in the word that is kept. Nothing was changed when one of these is thrown.
struct UpdateTrouble: Error, Equatable { var reason: UpdateReason; init(_ r: UpdateReason) { reason = r } }

/// Everything that touches the network, the disk or a program, so tests can stand in for it.
protocol UpdateHands: Sendable {
    func feed(_ s: UpdateSource) async throws -> Data
    func download(_ i: UpdateItem, _ s: UpdateSource, to file: URL) async throws
    func unpack(_ zip: URL, to folder: URL) async throws -> UpdateBundle
    func check(_ app: UpdateBundle, _ i: UpdateItem, _ s: UpdateSource) async throws
    /// `id`: the hardware ID that Mac was put on the list with. A name that leads to another Mac now is passed over.
    func send(_ app: URL, _ hosts: [String], id: String?, strict: Bool) async -> InstallerEnd
    func change(to app: URL, strict: Bool, log: URL) throws
    func copy(_ app: URL, to place: URL) async throws
    func room(at folder: URL) -> Int64?
}

struct RealUpdateHands: UpdateHands {
    func feed(_ s: UpdateSource) async throws -> Data { try await UpdateFetch(s, most: Int64(UpdateFeed.cap), file: nil, seconds: 30).run(s.feed) }
    func download(_ i: UpdateItem, _ s: UpdateSource, to file: URL) async throws {
        guard let u = URL(string: i.url), s.allows(u) else { throw UpdateTrouble(.feed) }
        _ = try await UpdateFetch(s, most: i.length, file: file, seconds: 3600).run(u)
        try Self.checkDownload(file, i, s)
    }
    /// All of it, and exactly what the feed said, before anybody looks inside.
    static func checkDownload(_ file: URL, _ i: UpdateItem, _ s: UpdateSource) throws {
        var st = stat()
        guard lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= i.length else { throw UpdateTrouble(.cutOff) }
        guard st.st_size == i.length, (1...UpdateFeed.mostBytes).contains(i.length) else { throw UpdateTrouble(.feed) }
        guard let d = try? Data(contentsOf: file, options: .alwaysMapped), Int64(d.count) == i.length, UpdateFeed.holds(i.signature, d, key: s.key) else { throw UpdateTrouble(.signature) }
    }
    /// The team that signed this very helper. Nobody else's app takes its place, whoever signed the feed.
    static let team: String? = {
        var c: SecCode?, s: SecStaticCode?, i: CFDictionary?
        guard SecCodeCopySelf([], &c) == 0, let c, SecCodeCopyStaticCode(c, [], &s) == 0, let s, SecCodeCopySigningInformation(s, SecCSFlags(rawValue: kSecCSSigningInformation), &i) == 0 else { return nil }
        return (i as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()
    func check(_ app: UpdateBundle, _ i: UpdateItem, _ s: UpdateSource) async throws {
        try await Self.checkApp(app, i, s, team: Self.team)
    }
    typealias CodeSign = @Sendable ([String]) async -> (status: Int32, timedOut: Bool)
    static func checkApp(_ bundle: UpdateBundle, _ i: UpdateItem, _ s: UpdateSource, team: String?, codesign: CodeSign = { args in
        let result = await Shell.run("/usr/bin/codesign", args, timeout: 120)
        return (result.status, result.timedOut)
    }) async throws {
        func holds(_ what: URL, _ rule: String, deep: Bool = false) async -> Bool {
            var args = ["--verify", "--strict"]
            if deep { args.append("--deep") }
            args += ["-R=" + rule, what.path]
            let result = await codesign(args)
            return result.status == 0 && !result.timedOut
        }
        let app = bundle.url
        guard let d = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")), let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              p["CFBundleIdentifier"] as? String == "com.agenthelper.app", p["CFBundleExecutable"] as? String == "AgentHelperApp",
              p["CFBundleVersion"] as? String == i.build, i.version.isEmpty || p["CFBundleShortVersionString"] as? String == i.version else { throw UpdateTrouble(.signature) }
        guard let team, !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw UpdateTrouble(.team) }
        let by = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        guard await holds(app, #"identifier "com.agenthelper.app""#, deep: true) else { throw UpdateTrouble(.signature) }
        // The command's present name is a second name of the program `agentbar`. Whatever stands there has to be theirs as well.
        let second = app.appending(path: "Contents/MacOS/\(CommandName.now)"), names = (try? FileManager.default.attributesOfItem(atPath: second.path)) == nil ? [] : [CommandName.now]
        for part in [app] + (["agent-helperd", CommandName.earlier, "AgentHelperApp"] + names).map({ app.appending(path: "Contents/MacOS/\($0)") }) { guard await holds(part, by) else { throw UpdateTrouble(.team) } }
        if !s.isTest { guard await holds(app, "anchor apple generic and notarized", deep: true) else { throw UpdateTrouble(.notChecked) } }
    }
    private static let script = "Contents/Resources/install/"
    /// A helper with a data folder of its own is a test or a second copy. The installer only knows the real places, so such a helper installs nothing, here or anywhere.
    static var isApart: Bool { ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] != nil }
    static func words(_ hosts: [String], id: String?, strict: Bool) -> [String] {
        hosts.prefix(1) + ["auto", "--json"] + hosts.dropFirst().flatMap { ["--also", $0] } + (id.map { ["--id", $0] } ?? []) + options(strict)
    }
    /// An update that nobody started at that Mac also waits for the holds of agents there.
    static func options(_ strict: Bool) -> [String] { ["--after-holds"] + (strict ? ["--released"] : []) }
    func send(_ app: URL, _ hosts: [String], id: String?, strict: Bool) async -> InstallerEnd {
        guard !Self.isApart else { return .init(result: .refused, reason: .other) }
        guard !hosts.isEmpty else { return .init(result: .away, reason: nil) }
        let r = await Shell.run("/bin/zsh", ["-f", app.appending(path: Self.script + "send.sh").path, app.path] + Self.words(hosts, id: id, strict: strict), timeout: 900, most: 1_000_000)
        return InstallerEnd.read(r.out) ?? .init(result: .unfinished, reason: .other)
    }
    func change(to app: URL, strict: Bool, log: URL) throws { guard !Self.isApart, InstallerRun.start(app, options: Self.options(strict), log: log) else { throw UpdateTrouble(.other) } }
    func copy(_ app: URL, to place: URL) async throws {
        let r = await Shell.run("/usr/bin/ditto", [app.path, place.path], timeout: 300); guard r.ok else { throw UpdateTrouble(r.err.contains("No space left") ? .space : .other) }
    }
    func room(at folder: URL) -> Int64? { var s = statfs(); return statfs(folder.path, &s) == 0 ? Int64(s.f_bavail) * Int64(s.f_bsize) : nil }
}

/// One file from the feed's own site. It sends no cookie, no login and nothing about this Mac, and follows no redirect to another site.
private final class UpdateFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: UpdateSource, most: Int64, file: URL?, seconds: Double
    // Used on the session's own queue only, one call at a time.
    private var body = Data(), out: FileHandle?, got: Int64 = 0, trouble: UpdateTrouble?, done: CheckedContinuation<Data, Error>?
    init(_ s: UpdateSource, most: Int64, file: URL?, seconds: Double) { source = s; self.most = most; self.file = file; self.seconds = seconds }
    func run(_ u: URL) async throws -> Data {
        if let file {
            unlink(file.path); guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]), let h = try? FileHandle(forWritingTo: file) else { throw UpdateTrouble(.space) }; out = h
        }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = seconds; c.urlCache = nil; c.urlCredentialStorage = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.httpCookieAcceptPolicy = .never
        c.httpAdditionalHeaders = ["User-Agent": "update-check/1", "Accept": "*/*", "Accept-Language": "en", "Accept-Encoding": "identity"]
        let s = URLSession(configuration: c, delegate: self, delegateQueue: nil), t = s.dataTask(with: URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData)); defer { s.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { k in s.delegateQueue.addOperation { self.done = k; t.resume() } } } onCancel: { t.cancel() }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest, completionHandler go: @escaping (URLRequest?) -> Void) {
        if source.allows(n.url) { return go(n) }; trouble = UpdateTrouble(.feed); go(nil); task.cancel()
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler go: @escaping (URLSession.ResponseDisposition) -> Void) {
        if trouble == nil, (r as? HTTPURLResponse)?.statusCode != 200 || !source.allows(r.url) || r.expectedContentLength > most { trouble = UpdateTrouble(.feed) }
        go(trouble == nil ? .allow : .cancel)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive d: Data) {
        guard trouble == nil else { return }; got += Int64(d.count)
        if got > most { trouble = UpdateTrouble(.feed); return dataTask.cancel() }
        guard let out else { return body.append(d) }
        do { try out.write(contentsOf: d) } catch { trouble = UpdateTrouble(.space); dataTask.cancel() }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if out != nil, (try? out?.close()) == nil, trouble == nil { trouble = UpdateTrouble(.space) }
        let c = done; done = nil
        if let trouble { c?.resume(throwing: trouble) } else if e != nil { c?.resume(throwing: UpdateTrouble(got > 0 ? .cutOff : .offline)) } else { c?.resume(returning: body) }
    }
}
