import CryptoKit
import Foundation
import HelperCore
@testable import SyncKit

final class FakePorts: PortReading, @unchecked Sendable {
    let isReal = true
    private let lock = NSLock(), events = AsyncStream.makeStream(of: Void.self)
    private var hosts: [String: WayPort] = [:], ports: [OwnPort] = [], count = 0
    var map: [String: WayPort] { get { lock.withLock { hosts } } set { lock.withLock { hosts = newValue } } }
    var own: [OwnPort] { get { lock.withLock { ports } } set { lock.withLock { ports = newValue } } }
    var asked: Int { lock.withLock { count } }
    func port(of host: String) async -> WayPort? { lock.withLock { count += 1; return hosts[host] } }
    func now() -> [OwnPort] { own }
    func changes() -> AsyncStream<Void> { events.stream }
    func changed() { events.continuation.yield() }
}

/// Stands in for ssh: every "host" is a home folder on this Mac, and the real shell scripts and rsync run against it.
final class FakeLink: PeerTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var homes: [String: URL] = [:], dead: Set<String> = [], log: [String] = []
    var beforeOpen: (@Sendable (String) async -> Void)?
    var openDelay = 0.0
    private var held = false; var holdOpen: Bool { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }      // no connection is made until this is let go
    var damage = false                                          // break the first file of every fetch
    var beforeRun: (@Sendable (String, [String]) -> LinkReply?)?
    var odd: [(String, String)]?                                // Claude chats of a far Mac whose drive tells these names apart, which this one may not
    var cut: (@Sendable (URL, [String]) -> LinkReply?)?         // what goes wrong with files that have just been fetched
    private var said: [[String]] = []; var commands: [[String]] { lock.withLock { said } }
    private var asIs: [[String]] = []; var sent: [[String]] { lock.withLock { asIs } }          // every command as the engine gave it, before anything here changes it
    func add(_ host: String, _ home: URL) { lock.withLock { homes[host] = home } }
    /// The hardware id of the Mac that plays this home. The real script would name the Mac the tests run on.
    static func uuid(_ home: URL) -> String { let h = digestOf(home.path).uppercased(); func p(_ a: Int, _ n: Int) -> Substring { h.dropFirst(a).prefix(n) }; return "\(p(0, 8))-\(p(8, 4))-\(p(12, 4))-\(p(16, 4))-\(p(20, 12))" }
    var names: [String: String] = [:]                           // home path -> the computer name it gives
    var models: [String: String] = [:]                          // and the code of its model
    func kill(_ host: String) { lock.withLock { _ = dead.insert(host) } }
    func revive(_ host: String) { lock.withLock { _ = dead.remove(host) } }
    var opened: [String] { lock.withLock { log } }
    private var ends: [String] = [], questions: [String] = [], checks: [String] = []
    var closedHosts: [String] { lock.withLock { ends } }
    var askedHosts: [String] { lock.withLock { questions } }
    var checkedHosts: [String] { lock.withLock { checks } }
    func close(_ host: String) async { lock.withLock { ends.append(host) } }
    private var waiting: String?
    var waitForClose: String? { get { lock.withLock { waiting } } set { lock.withLock { waiting = newValue } } }
    private var forgotten = 0
    var forgets: Int { lock.withLock { forgotten } }
    func forget() async { lock.withLock { forgotten += 1 } }
    var hangingHost: String?
    var olderBar = false                                        // its MacAgentHelper does not know --only-on yet
    private var up: Set<String> = []
    var answering: Set<String> { get { lock.withLock { up } } set { lock.withLock { up = newValue } } }
    func isAnswering(_ host: String) async -> Bool { lock.withLock { checks.append(host); return up.contains(host) } }
    private func home(_ h: String) -> URL? { lock.withLock { dead.contains(h) ? nil : homes[h] } }

    func open(_ host: String, timeout: TimeInterval) async -> LinkReply {
        await beforeOpen?(host)
        if host == hangingHost {
            lock.withLock { log.append(host) }
            try? await Task.sleep(for: .seconds(2))
            return .init(status: 255, out: "", err: "", timedOut: true)
        }
        lock.withLock { log.append(host) }; if openDelay > 0 { try? await Task.sleep(for: .seconds(openDelay)) }; while holdOpen { try? await Task.sleep(for: .milliseconds(10)) }
        return home(host) == nil ? .init(status: 255, out: "", err: "ssh: connect to host \(host) port 22: Operation timed out", timedOut: false) : .init(status: 0, out: "", err: "", timedOut: false)
    }
    private var tested: [[String]] = []; var streamed: [[String]] { lock.withLock { tested } }
    private var own: [String] = []; var lanes: [String] { lock.withLock { own } }; func openOwn(_ host: String) async -> Bool { lock.withLock { own.append("open") }; return true }; func closeOwn(_ host: String) async { lock.withLock { own.append("close") } }
    private var streams: [String] = []; var streamedHosts: [String] { lock.withLock { streams } }
    func stream(_ host: String, _ command: [String]) async -> LinkStream? { guard home(host) != nil else { return nil }; lock.withLock { tested.append(command); streams.append(host) }; return LinkStream(tool: command[0], args: Array(command.dropFirst()), env: [:], carrier: nil) }
    func long(_ host: String, _ command: [String]) async -> LinkStream? {
        guard let h = home(host) else { return nil }; var command = command
        if command[2].hasPrefix(MacProbe.onlyOn) { command[2] = command[2].replacingOccurrences(of: MacProbe.onlyOn, with: command[4] == Self.uuid(h) ? "shift; " : "exit 96; ") }
        return LinkStream(tool: "/bin/zsh", args: ["-fc", Quote.ascii(Quote.command(command))], env: ["HOME": h.path, "AGENTHELPER_APPS": h.path + "/Applications"], carrier: nil)
    }
    var closed: Bool { get { lock.withLock { shut } } set { lock.withLock { shut = newValue } } }; private var shut = false                    // no connection is left open
    private var slow = false; var busy: Bool { get { lock.withLock { slow } } set { lock.withLock { slow = newValue } } }                      // nothing comes back over the open connection until this is let go
    func runIfOpen(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply {
        guard !closed, home(host) != nil else { return .init(status: 255, out: "", err: "", timedOut: false) }
        while busy { try? await Task.sleep(for: .milliseconds(10)) }
        return await run(host, command, input: input, timeout: timeout)
    }
    func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply {
        lock.withLock { asIs.append(command) }
        if command.last == "raw" {
            lock.withLock { questions.append(host) }
            if host == waitForClose {
                let end = ContinuousClock.now + .seconds(timeout)
                while !Task.isCancelled && !closedHosts.contains(host) && ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
                return .init(status: 255, out: "", err: "Connection closed", timedOut: false)
            }
        }
        guard let h = home(host) else { return .init(status: 255, out: "", err: "Connection closed", timedOut: false) }
        // Both ways of sending a word must check the fake Mac, never the Mac running the tests.
        var command = command
        if command.count > 4, command[2].hasPrefix(MacProbe.onlyOn) {
            guard command[4] == Self.uuid(h) else { lock.withLock { said.append(command) }; return .init(status: 96, out: "", err: "", timedOut: false) }
            command[2] = command[2].replacingOccurrences(of: MacProbe.onlyOn, with: "shift; ")
        }
        if let i = command.firstIndex(of: "--only-on") {
            if olderBar {
                lock.withLock { said.append(command) }; let no = Answer(req: "local", outcome: .notDone, error: Failure(.usage, "Unknown option --only-on."))
                return .init(status: 2, out: String(decoding: (try? Wire.encoder().encode(no)) ?? Data(), as: UTF8.self) + "\n", err: "", timedOut: false)
            }
            guard command[i + 1] == Self.uuid(h) else { lock.withLock { said.append(command) }; return .init(status: 96, out: "", err: "", timedOut: false) }
            command.removeSubrange(i...(i + 1))
            command[2] = ": ; " + command[2]          // still told apart from the whole way, as with the earlier check
        }
        lock.withLock { said.append(command) }; if let r = beforeRun?(host, command) { return r }
        // A fake Mac has no ports unless the test gives it some.
        if command.last == CableWay.ask || command.last == FarPort.ask { return .init(status: 0, out: "", err: "", timedOut: false) }
        if command.last == MacProbe.script { return .init(status: 0, out: "\(Self.uuid(h))\n\(names[h.path] ?? h.lastPathComponent)\n\(models[h.path] ?? "")\n", err: "", timedOut: false) }
        if let odd, command.contains(Copier.listScript), command.last?.contains(".claude/projects") == true {
            return .init(status: 0, out: "ROOT\t/odd\n" + odd.enumerated().map { "\($1.1.utf8.count)\t1700000000.5\t1700000000.5\t\($0)\t./\($1.0)" + "\n" }.joined() + "END\n", err: "", timedOut: false)
        }
        if let odd, command.last == "/odd" {
            let want = Set((input ?? "").split(separator: "\n").map { Data($0.split(separator: "\t", maxSplits: 1)[1].utf8) })
            return .init(status: 0, out: odd.filter { want.contains(Data($0.0.utf8)) }.map { digestOf($0.1) + "\t" + $0.0 + "\n" }.joined(), err: "", timedOut: false)
        }
        // Through a shell, as ssh does, so the quoting is tested too.
        return LinkReply(await Shell.run("/bin/zsh", ["-fc", Quote.ascii(Quote.command(command))], input: input, env: ["HOME": h.path, "AGENTHELPER_APPS": h.path + "/Applications"], timeout: timeout))
    }
    /// One try at going on with a large chat: what was there, what was there after it, and what rsync says crossed the wire.
    struct Try: Sendable { var had: Int64, has: Int64, sent: Int64 }
    private var goes: [Try] = []; var tries: [Try] { lock.withLock { goes } }
    var most: Int64?                                            // the connection breaks after this many bytes of each try
    var speed: Int?                                             // kilobytes a second
    var onTransfer: (@Sendable () async -> Void)?               // happens a moment after the bytes began to come
    private func during<T: Sendable>(_ work: () async -> T) async -> T {
        let t = onTransfer.map { f in Task { try? await Task.sleep(for: .milliseconds(300)); await f() } }; let r = await work(); await t?.value; return r
    }
    private var rate: [String] { speed.map { ["--bwlimit=\($0)"] } ?? [] }
    /// The same options as over ssh, and rsync at both ends, so that what it really does with a beginning is tested. Only the connection is made up.
    func resume(_ host: String, folder: String, file: String, into: URL, timeout: TimeInterval) async -> LinkReply {
        guard home(host) != nil else { return .init(status: 255, out: "", err: "Connection closed", timedOut: false) }
        let own = FileManager.default.temporaryDirectory.appending(path: "resume-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: own) }
        try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let list = own.appending(path: "list"), ssh = own.appending(path: "ssh"), part = into.appending(path: file)
        try? Data("./\(file)\n".utf8).write(to: list); try? Data("#!/bin/sh\nshift\nexec /bin/sh -c \"$*\"\n".utf8).write(to: ssh)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        func size() -> Int64 { ((try? FileCopy.look(part)) ?? nil)?.size ?? 0 }
        let had = size(), limit = rate
        let r = await during { LinkReply(await Shell.run("/usr/bin/rsync", ["-rt", "--stats"] + SSHTransport.goOn + limit + ["--files-from=\(list.path)", "-e", Quote.word(ssh.path), "far:\(Quote.ascii(Quote.word(folder + "/")))", into.path + "/"], timeout: timeout)) }
        var isCut = false; if let most, size() > had + most { truncate(part.path, off_t(had + most)); isCut = true }
        let sent = r.out.firstMatch(of: #/Unmatched data: (\d+)/#).flatMap { Int64($0.1) } ?? -1
        lock.withLock { goes.append(.init(had: had, has: size(), sent: sent)) }
        return isCut ? .init(status: 12, out: "", err: "Connection closed", timedOut: false) : r
    }
    func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply {
        guard home(host) != nil else { return .init(status: 255, out: "", err: "Connection closed", timedOut: false) }
        if folder == "/odd" {
            for f in files { try? Data((odd?.first { Data($0.0.utf8) == Data(f.utf8) }?.1 ?? "").utf8).write(to: into.appending(path: f)) }
            return .init(status: 0, out: "", err: "", timedOut: false)
        }
        let list = into.deletingLastPathComponent().appending(path: "list-\(UUID().uuidString)")
        try? Data((files.map { "./" + $0 }.joined(separator: "\n") + "\n").utf8).write(to: list)
        let limit = rate, r = await during { LinkReply(await Shell.run("/usr/bin/rsync", ["-rt"] + limit + ["--files-from=\(list.path)", folder + "/", into.path + "/"], timeout: timeout)) }
        if damage, let f = files.first, let h = try? FileHandle(forWritingTo: into.appending(path: f)) { try? h.write(contentsOf: Data("X".utf8)); try? h.close() }
        return cut?(into, files) ?? r
    }
}

func digestOf(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

/// Two homes, a stand-in drive and an engine. Everything is under one temp folder.
struct Bench {
    /// The folder that stands in for a drive always answers, but on a busy Mac not always within the 8 seconds a real one gets.
    static let look = 300.0
    /// How long a test waits for an answer that it expects. It ends as soon as the answer is there.
    static let answer = 240.0
    let root: URL, home: URL, peerHome: URL, drive: URL, base: URL, link = FakeLink(), context: HelperContext, engine: SyncEngine
    init(library: Bool = true, kind: StorageRoot.Kind = .external, keepFree: Double = 0, on: Bool = true, quick: Double = Bench.answer, silence: Double = 1.5, lead: Double = 60, tailscale: TailnetReading = NoTailscale(), ports: PortReading = NoPorts()) async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "synckit \(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        home = root.appending(path: "me"); peerHome = root.appending(path: "it's peer"); drive = root.appending(path: "drive"); base = home.appending(path: "Library/Application Support/AgentHelper")
        for u in [home, peerHome, drive, base] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        let config = try ConfigStore(url: root.appending(path: "config.json")), d = drive.path
        let far = FakeLink.uuid(peerHome)
        try await config.update { c in c.macID = "pro"; c.macTitle = "Pro"; c.syncEnabled = true; c.defaultKeepFreeGB = keepFree; c.peers = [.init(id: "mini", title: "Mini", hosts: ["mini-lan", "mini-vpn"], syncChats: true, uuid: far)]
            if library { c.roots = [.init(id: "r", title: "SSD", kind: kind, driveID: nil, path: d)]; c.libraryRootID = "r" } }
        context = .init(config: config, db: try Database(path: root.appending(path: "db").path))
        engine = SyncEngine(context, transport: link, base: base, home: home.path, pace: 0.05, silence: silence, look: Bench.look, quick: quick, lead: lead, uuid: FakeLink.uuid(home), tailscale: tailscale, ports: ports)
        link.add("mini-lan", peerHome); link.add("mini-vpn", peerHome)
        if on { try await engine.setCopiesChats(true); try share() }
    }
    var peerBase: URL { peerHome.appending(path: "Library/Application Support/AgentHelper") }
    /// What the far Mac says about itself. As it stands: its chats may be copied, and it has no place of its own for them.
    func share(_ mac: String = "mini", chats: String? = "on", library: String? = nil, asks: Bool? = true, copied: Date? = nil, stores: [ChatStore] = ChatStore.usual, at: Date = Date(), change: (inout SharedFacts) -> Void = { _ in }) throws {
        var f = SharedFacts(macID: mac, title: "Mini", names: [:], labels: [:], library: library, stores: stores, at: at); f.chats = chats; f.with = chats == nil ? nil : [FakeLink.uuid(home)]; f.asks = asks
        if let library, let copied { f.copied = .init(library: library, at: copied) }; change(&f)
        try write(String(decoding: try Wire.encoder().encode(f), as: UTF8.self), peerBase.appending(path: SharedFacts.file))
    }
    /// The helper on the far Mac for real, with the same drive and this Mac on its list. Its MacAgentHelper wakes it, as the real one does.
    func farEngine(silence: Double = 1.5) async throws -> SyncEngine {
        let config = try ConfigStore(url: root.appending(path: "far.json")), d = drive.path, near = FakeLink.uuid(home)
        try await config.update { c in c.macID = "mini"; c.macTitle = "Mini"; c.defaultKeepFreeGB = 0; c.syncEnabled = true; c.peers = [.init(id: "pro", title: "Pro", hosts: ["pro-lan"], syncChats: true, uuid: near)]; c.roots = [.init(id: "r", title: "SSD", kind: .external, driveID: nil, path: d)]; c.libraryRootID = "r" }
        let back = FakeLink(); back.add("pro-lan", home); try FileManager.default.createDirectory(at: peerBase, withIntermediateDirectories: true)
        let e = SyncEngine(.init(config: config, db: try Database(path: root.appending(path: "far.db").path)), transport: back, base: peerBase, home: peerHome.path, pace: 0.05, silence: silence, look: Bench.look, quick: Bench.answer, uuid: FakeLink.uuid(peerHome))
        try await e.setCopiesChats(true)
        // The reply itself is lost, so only the result that is left behind can count.
        func wakes(_ l: FakeLink, _ e: SyncEngine) { l.beforeRun = { _, c in
            guard c.contains(SyncEngine.agentbarScript) else { return nil }; Task { _ = try? await e.sync(force: false) { _ in } }; return .init(status: 0, out: "", err: "", timedOut: false)
        } }
        wakes(link, e); wakes(back, engine); return e
    }
    func done() { try? FileManager.default.removeItem(at: root) }
    func write(_ text: String, _ u: URL, at: Date? = nil) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(text.utf8).write(to: u)
        if let at { try FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: u.path) }
    }
    func chat(_ rel: String, on h: URL) -> URL { h.appending(path: ".claude/projects").appending(path: rel) }
    /// This Mac writes its own folder. What it fetches from another goes in one that says so.
    func copy(_ rel: String, of mac: String) -> URL { drive.appending(path: "chats/\(mac == "pro" ? mac : mac + "-copied-by-pro")/claude-projects").appending(path: rel) }
    func read(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
    /// Puts a small stand-in for MacAgentHelper on the far Mac. It answers with `answer` and keeps what it was sent.
    func installAgentbar(_ answer: Answer, extra: String = "") throws {
        let u = peerHome.appending(path: ".local/bin/MacAgentHelper"), f = peerHome.appending(path: "answer.json")
        try Wire.encoder().encode(answer).write(to: f)
        // Every reply carries the id of its question, as a real helper's does.
        try write(#"""
        #!/bin/sh
        printf '%s ' "$@" >> "$HOME/args"
        in=$(cat); printf '%s\n' "$in" >> "$HOME/asked"
        id=$(printf %s "$in" | sed -n 's/.*"id":"\([^"]*\)","schema".*/\1/p')
        reply() { sed "s/\"req\":\"r\"/\"req\":\"$id\"/" "$HOME/$1"; }
        \#(extra)
        reply answer.json

        """#, u)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
    }
}
