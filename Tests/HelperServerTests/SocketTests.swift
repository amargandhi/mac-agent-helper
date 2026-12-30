import Foundation
import Testing
@testable import HelperServer
import HelperCore

@Suite(.serialized) struct SocketTests {
    static func raw(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }; return fd
    }
    static func send(_ path: String, _ verb: String) async throws -> (Answer, Double) {
        try await withCheckedThrowingContinuation { c in Thread.detachNewThread { let t = Date(); c.resume(with: Result { (try HelperClient.send(Request(verb: verb, caller: Caller(agent: "x", pid: 0)), socket: path), Date().timeIntervalSince(t)) }) } }
    }
    @Test func twentyCallersPastSlowClientsAndAStuckService() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.hostDelay = 30; try r.server.start()
        #expect(try FileManager.default.attributesOfItem(atPath: r.socket)[.posixPermissions] as? Int == 0o600)
        let idle = (0..<30).map { _ in Self.raw(r.socket) }; defer { idle.forEach { close($0) } }
        for fd in idle.prefix(10) { _ = "{\"half".withCString { write(fd, $0, 6) } }
        let path = r.socket
        let times = try await withThrowingTaskGroup(of: Double.self) { g in for _ in 0..<20 { g.addTask { let (a, t) = try await Self.send(path, "now"); #expect(a.error == nil); return t } }; var o: [Double] = []; for try await t in g { o.append(t) }; return o }
        #expect(times.count == 20 && times.max()! < 1)
    }
    /// The second caller's program cannot be looked up, for example because its drive has gone. Nobody else waits for that, and nothing is done for it.
    @Test func oneSlowCheckOfACallerHoldsUpNobody() async throws {
        final class Slow: PeerIdentifying, @unchecked Sendable {
            let lock = NSLock(), go = DispatchSemaphore(value: 0); var n = 0
            var asked: Int { lock.withLock { n } }
            func identify(fd: Int32) -> PeerInfo? { let k = lock.withLock { n += 1; return n }; if k == 2 { go.wait() }; return PeerInfo(pid: Int32(k)) }
        }
        let folder = URL(fileURLWithPath: "/tmp/ahs-" + UUID().uuidString.prefix(8)), path = folder.appending(path: "s").path; try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        let slow = Slow(), did = Count(); let server = SocketServer(path: path, peers: slow, readDeadline: 1) { d, who in did.add(); return SocketServer.line(Answer(req: (try? Wire.decoder().decode(Request.self, from: d))?.id ?? "", text: "\(who.pid)")) }; try server.start()
        func read(_ fd: Int32) async -> String { await withCheckedContinuation { c in Thread.detachNewThread { var b = [UInt8](repeating: 0, count: 4096); let n = Darwin.read(fd, &b, 4096); c.resume(returning: String(decoding: b[0..<max(0, n)], as: UTF8.self)) } } }
        #expect(try await Self.send(path, "now").0.text == "1")
        let stuck = Self.raw(path); _ = "{}\n".withCString { write(stuck, $0, 3) }; #expect(try await soon { slow.asked == 2 })
        for k in 3...6 { let (a, t) = try await Self.send(path, "now"); #expect(a.text == "\(k)" && t < 1) }
        let idle = Self.raw(path); #expect(await read(idle) == ""); close(idle)
        #expect(await read(stuck).contains("could not check who is asking")); close(stuck)
        let t = Date(); server.stop(); #expect(Date().timeIntervalSince(t) < 0.5); slow.go.signal(); try await Task.sleep(for: .milliseconds(200)); #expect(did.n == 5)
    }
    /// Two programs on a drive that no longer answers. Their checks never end, and everybody else is still heard. Only so many of them are ever left behind.
    @Test func stuckChecksShutNobodyOut() async throws {
        final class Stuck: PeerIdentifying, @unchecked Sendable {
            let lock = NSLock(), go = DispatchSemaphore(value: 0); private var n = 0, hangs = true
            var started: Int { lock.withLock { n } }
            func let_(_ on: Bool) { lock.withLock { hangs = on } }
            func identify(fd: Int32) -> PeerInfo? { let stay = lock.withLock { n += 1; return hangs }; if stay { go.wait(); return nil }; return PeerInfo(pid: 5) }
        }
        let folder = URL(fileURLWithPath: "/tmp/ahs-" + UUID().uuidString.prefix(8)), path = folder.appending(path: "s").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stuck = Stuck(), copies = Count()
        let server = SocketServer(path: path, peers: stuck, readDeadline: 0.5, duplicate: {
            copies.add(); return fcntl($0, F_DUPFD_CLOEXEC, 0)
        }) { d, _ in SocketServer.line(Answer(req: (try? Wire.decoder().decode(Request.self, from: d))?.id ?? "", text: "heard")) }
        try server.start(); defer { server.stop(); for _ in 0..<40 { stuck.go.signal() } }
        let a = Self.raw(path), b = Self.raw(path); defer { close(a); close(b) }
        try #require(try await soon { stuck.started == 2 }); stuck.let_(false)
        #expect(try await soon { try await Self.send(path, "now").0.text == "heard" })
        #expect(try await Self.send(path, "now").0.text == "heard")
        stuck.let_(true); let more = (0..<30).map { _ in Self.raw(path) }; defer { more.forEach { close($0) } }
        let before = copies.n - 2; try await Task.sleep(for: .seconds(6))
        #expect(copies.n - before <= 2 + SocketServer.mostLost, "\(copies.n - before) are held")
    }

    /// Another login on this Mac, or a caller macOS says nothing about. No request of it reaches the helper, and it gets no answer.
    @Test func aCallerWhoCannotBeKnownIsNotHeard() async throws {
        struct Nobody: PeerIdentifying { func identify(fd: Int32) -> PeerInfo? { nil } }
        let folder = URL(fileURLWithPath: "/tmp/ahs-" + UUID().uuidString.prefix(8)), path = folder.appending(path: "s").path; try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        let did = Count(), server = SocketServer(path: path, peers: Nobody()) { d, _ in did.add(); return SocketServer.line(Answer(req: "", text: "heard")) }; try server.start(); defer { server.stop() }
        for _ in 0..<5 {
            let fd = Self.raw(path); var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4); let ask = SocketServer.line(Answer(req: "")); _ = ask.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
            let got: Int = await withCheckedContinuation { c in Thread.detachNewThread { var b = [UInt8](repeating: 0, count: 4096); c.resume(returning: Darwin.read(fd, &b, 4096)) } }; close(fd); #expect(got <= 0, "it was answered")
        }
        try await Task.sleep(for: .milliseconds(200)); #expect(did.n == 0)
    }
    @Test func badAndHugeRequestsAreRefused() async throws {
        let r = try await Rig(); defer { r.done() }; try r.server.start()
        let fd = Self.raw(r.socket); _ = "hello\n".withCString { write(fd, $0, 6) }; var b = [UInt8](repeating: 0, count: 4096); let n = read(fd, &b, 4096); close(fd)
        #expect(try Wire.decoder().decode(Answer.self, from: Data(b[0..<max(0, n)])).error?.code == .usage)
        let big = Self.raw(r.socket); var on: Int32 = 1; setsockopt(big, SOL_SOCKET, SO_NOSIGPIPE, &on, 4); let chunk = [UInt8](repeating: 65, count: 65536); var sent = 0
        while sent < 3_000_000 { let k = write(big, chunk, chunk.count); if k <= 0 { break }; sent += k }; close(big)
        #expect(try await Self.send(r.socket, "now").0.error == nil)
        #expect(try await Self.send(r.socket, "nwo").0.error?.code == .usage)
    }
    @Test func staleSocketIsReplacedButALiveOneIsNot() async throws {
        let r = try await Rig(); defer { r.done() }
        let old = SocketServer(path: r.socket, peers: SocketPeers()) { _, _ in Data() }; try old.start()
        #expect(throws: Failure.self) { try r.server.start() }
        old.stop()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); withUnsafeMutableBytes(of: &a.sun_path) { p in r.socket.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }; close(fd)   // left behind by a crash
        try r.server.start(); #expect(try await Self.send(r.socket, "now").0.error == nil)
    }
    @Test func peerIsReadFromTheKernel() throws {
        var p: [Int32] = [0, 0]; #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &p) == 0); defer { close(p[0]); close(p[1]) }
        let i = try #require(SocketPeers().identify(fd: p[0])); #expect(i.pid == getpid() && !i.isApp)
        #expect(SocketPeers.agentName(path: "/Users/a/.local/share/claude/versions/2.1.0", args: []) == "claude")
        #expect(SocketPeers.agentName(path: "/opt/homebrew/bin/node", args: ["node", "/x/bin/codex"]) == "codex")
        #expect(SocketPeers.agentName(path: "/bin/zsh", args: ["-zsh"]) == nil)
        // A person's own script is not a tool because of its name. A tool, however it is started, still is.
        #expect(SocketPeers.agentName(path: "/bin/zsh", args: ["zsh", "codex-maintenance.sh"]) == nil && SocketPeers.agentName(path: "/usr/bin/python3", args: ["python3", "/Users/a/codex-report.py"]) == nil)
        for (path, args, tool) in [("/opt/homebrew/lib/node_modules/@openai/codex/bin/codex-aarch64-apple-darwin", ["codex"], "codex"), ("/usr/local/bin/bun", ["bun", "/x/codex-cli"], "codex"), ("/bin/sh", ["sh", "/usr/local/bin/claude"], "claude"), ("/opt/homebrew/bin/node", ["claude"], "claude"),
                                   ("/Applications/Antigravity.app/Contents/MacOS/Electron", ["Electron"], "antigravity"), ("/usr/local/bin/agy", ["agy"], "antigravity"), ("/opt/homebrew/bin/node", ["node", "/x/node_modules/@anthropic-ai/claude-code/cli.js"], "claude")] { #expect(SocketPeers.agentName(path: path, args: args) == tool) }
    }

    // MARK: Who a caller is, from the programs above it
    private typealias Step = SocketPeers.Step
    private static let bar = Step(pid: 9, path: "/usr/local/bin/MacAgentHelper"), shell = Step(pid: 8, started: 80, path: "/bin/zsh"), login = Step(pid: 7, path: "login")
    private static let ghostty = Step(pid: 6, path: "/Applications/Ghostty.app/Contents/MacOS/ghostty", tty: false)
    /// The remover asks who started it. Only our own app counts, right above the script, with nothing else in between.
    @Test func theRemoverFromTheAppIsKnown() {
        let app = "/Applications/Mac Agent Helper.app/Contents/MacOS/AgentHelperApp", top = Step(pid: 5, path: app, tty: false)
        func from(_ s: [Step], _ mine: String? = app, whole: Bool = true) -> Bool { SocketPeers.judge(s, whole: whole, app: mine).fromApp }
        #expect(from([Self.bar, Self.shell, top])); #expect(from([Step(pid: 9, path: "/usr/local/bin/agentbar"), Self.shell, top])); #expect(!from([Step(pid: 9, path: "/usr/local/bin/agentbar2"), Self.shell, top]))
        #expect(!from([Self.bar, Self.shell, top], nil)); #expect(!from([Self.bar, Self.shell, top], whole: false)); #expect(!from([Self.bar, top])); #expect(!from([Step(pid: 9, path: "/usr/bin/python3"), Self.shell, top]))
        #expect(!from([Self.bar, Self.shell, Step(pid: 5, path: "/Users/a/Fake.app/Contents/MacOS/AgentHelperApp")])); #expect(!from([Self.bar, Self.shell, Self.ghostty]))
        for tool in ["/Users/a/.local/bin/claude", "/Users/a/.new/agent-of-next-year"] { #expect(!from([Self.bar, Self.shell, Step(pid: 6, path: tool), Self.shell, top]), "\(tool)") }
    }
    @Test func onlyAPersonsOwnTerminalWindowIsTheOwner() {
        func owner(_ s: [Step], whole: Bool = true) -> Bool { let p = SocketPeers.judge(s, whole: whole); return Who(Request(verb: "set", args: ["owner": true], caller: Caller(agent: "owner", pid: 1, proof: "owner", isApp: true)), peer: p).owner }
        #expect(owner([Self.bar, Self.shell, Self.login, Self.ghostty])); #expect(owner([Self.bar, Self.shell, Step(pid: 5, path: "/bin/zsh"), Step(pid: 4, path: "/Applications/iTerm.app/Contents/MacOS/iTermServer-3.5"), Step(pid: 3, path: "/Applications/iTerm.app/Contents/MacOS/iTerm2")]))
        // An agent, known here or not, in that same window. A script with its own idea, a caller that is not ours, an editor, a missing step, SSH, no terminal.
        for tool in ["/Users/a/.local/bin/grok", "/opt/devin/devin", "/opt/homebrew/bin/python3", "/Users/a/.new/agent-of-next-year"] { #expect(!owner([Self.bar, Self.shell, Step(pid: 5, path: tool), Step(pid: 4, path: "/bin/zsh"), Self.login, Self.ghostty]), "\(tool)") }
        var quiet = Self.bar; quiet.tty = false
        for s in [[Step(pid: 9, path: "/usr/bin/python3"), Self.shell, Self.ghostty], [Self.bar, Self.shell, Step(pid: 6, path: "/Applications/Visual Studio Code.app/Contents/MacOS/Electron")], [Self.bar, Self.shell, Step(pid: 6, path: "/Applications/Warp.app/Contents/MacOS/stable")],
                  [Self.bar, Self.shell, Step(pid: 5, path: "/usr/libexec/sshd-session")], [Self.bar, Self.shell], [Self.bar, Self.ghostty], [quiet, Self.shell, Self.login, Self.ghostty]] { #expect(!owner(s)) }
        #expect(!owner([Self.bar, Self.shell, Self.login, Self.ghostty], whole: false))
        #expect(SocketPeers.judge([Self.bar, Step(pid: 5, path: "/Users/a/.local/bin/grok")], whole: true).agent == "grok")
    }
    /// Any program may ask for a window with a script or a command in it: `open -a Terminal x.command`, `open -na Ghostty --args -e …`. Nobody typed that.
    @Test func aWindowThatRunsAFileIsNotThePerson() {
        let app = "/Applications/Mac Agent Helper.app/Contents/MacOS/AgentHelperApp", ours = "/Applications/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper"
        func bar(_ group: Int32 = 9, _ path: String? = nil) -> Step { Step(pid: 9, path: path ?? ours, group: group) }
        func zsh(_ pid: Int32, _ kind: SocketPeers.Shell = .typed, group: Int32 = 0) -> Step { Step(pid: pid, path: "/bin/zsh", group: group, shell: kind) }
        func who(_ s: [Step], _ verb: String = "setup-set", _ args: [String: JSONValue] = ["action": "approve"]) -> Bool {
            Who(Request(verb: verb, args: args.merging(["owner": true]) { $1 }, caller: Caller(agent: "owner", pid: 1)), peer: SocketPeers.judge(s, whole: true, app: app)).owner }
        let window = [Self.login, Self.ghostty]
        #expect(who([bar(), zsh(8)] + window)); #expect(who([bar(7), zsh(8)] + window))      // typed, and typed at the end of a pipe
        #expect(!who([bar(8), zsh(8, .script), zsh(6)] + window))                              // a file with its shell in the first line
        #expect(!who([bar(8), zsh(8), zsh(6)] + window))                                       // one without: the shell above runs it, under its own name
        #expect(!who([bar(), zsh(8, .script)] + window)); #expect(!who([bar()] + window))      // a terminal's own -e, with and without a shell
        let beside = "/Applications/Mac Agent Helper.app/Contents/MacOS/"
        #expect(who([bar(9, beside + "agentbar"), zsh(8)] + window))                            // the earlier name of the same program
        // Another program of either name, one inside another app, and another name beside ours.
        for other in ["/tmp/MacAgentHelper", "/tmp/agentbar", "/Applications/Other.app/Contents/MacOS/MacAgentHelper", beside + "agent-helperd", beside + "MacAgentHelper2", beside + "x/agentbar"] { #expect(!who([bar(9, other), zsh(8)] + window), "\(other)") }
        // The remover is a script. It counts from a window somebody typed in, and only for what the remover does.
        for (verb, args, may) in [("uninstall", [:], true), ("vpn", ["action": "off"], true), ("vpn", ["action": "restore"], true), ("vpn", ["action": "on"], false), ("setup-set", ["action": "approve"], false)] as [(String, [String: JSONValue], Bool)] {
            #expect(who([bar(8), zsh(8, .remover), zsh(6)] + window, verb, args) == may, "\(verb)"); #expect(!who([bar(8), zsh(8, .remover)] + window, verb, args)); #expect(!who([bar(8), zsh(8, .remover), zsh(6, .script), zsh(5)] + window, verb, args))
        }
        let remover = "/Applications/Mac Agent Helper.app/Contents/Resources/install/uninstall.sh"
        for (words, kind) in [(["-zsh"], .typed), (["/bin/zsh", "-il"], .typed), (["bash", "--posix"], .typed), (["/bin/zsh", "/tmp/x.command"], .script), (["bash", "-c", "MacAgentHelper vpn on --owner"], .script), (["zsh", "-ic", "x"], .script), (["zsh", "-s"], .script), ([], .script),
                              (["/bin/zsh", "-f", remover, "--force"], .remover), (["/bin/zsh", "-f", "/tmp/uninstall.sh"], .script), (["/bin/zsh", "-c", "x", remover], .script), (Array(repeating: "-i", count: 12), .script)] as [([String], SocketPeers.Shell)] {
            #expect(SocketPeers.Shell(words, remover: remover) == kind, "\(words)") }
    }
    @Test func twoProgramsAreNeverOne() {
        func who(_ s: [Step], _ name: String = "unknown", run: String? = nil) -> Who { Who(Request(verb: "hold", caller: Caller(agent: name, run: run, pid: 1)), peer: SocketPeers.judge(s, whole: true)) }
        func tool(_ pid: Int32, _ at: Double, _ path: String = "/opt/x/newagent", tty: Bool = true, shell: Int32 = 8) -> [Step] { [Self.bar, Step(pid: shell, started: 80, path: "/bin/zsh"), Step(pid: pid, started: at, path: path, tty: tty)] }
        let a = who(tool(5, 10)).holder; #expect(a != nil && a == who(tool(5, 10, shell: 88)).holder)              // the next command of the same program
        for other in [tool(4, 10), tool(5, 11)] { #expect(who(other).holder != a) }                                 // another program, and the same number used again
        #expect(who(tool(5, 10), "claude", run: "s1").holder != who(tool(4, 10), "claude", run: "s1").holder)       // two that give the same name
        #expect(who(tool(5, 10, "/x/claude", tty: false), "claude", run: "s1").holder != who(tool(5, 10, "/x/claude", tty: false), "claude", run: "s2").holder)   // two sessions of one server
        #expect(who(tool(5, 10, tty: false, shell: 8)).holder != who(tool(5, 10, tty: false, shell: 88)).holder)    // a server that names no session: only its shell tells
        #expect(who([Self.bar]).holder == nil && who([Self.bar, Step(pid: 5, path: "/x/server", tty: false)]).holder == nil)
        #expect(who([Self.bar, Self.shell, Self.login, Self.ghostty]).holder?.hasPrefix("unknown/8.") == true)       // a person who did not say --owner
    }
    @Test func aHoldBelongsToOneProgram() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let one = PeerInfo(pid: 9, tool: .init(pid: 5, started: 10)), two = PeerInfo(pid: 9, tool: .init(pid: 4, started: 10)), none = PeerInfo(pid: 9)
        func hold(_ p: PeerInfo) async -> Answer { await r.ask("hold", ["for_s": 60, "reason": "build"], as: p) }
        let a = await hold(one).data?["id"]?.string, b = await hold(two).data?["id"]?.string; #expect(a != nil && b != nil && a != b); #expect(await hold(one).data?["id"]?.string == a); #expect(r.w.holds.count == 2)
        #expect(await r.ask("release", ["id": .string(a!)], as: two).error?.code == .notYours); #expect(await r.ask("release", ["id": .string(a!)], as: one).error == nil)
        #expect(await hold(none).error?.code == .notMet); #expect(await r.ask("now", as: none).error == nil); #expect(await r.ask("release", ["id": .string(b!)], as: Rig.app).error == nil && r.w.holds.isEmpty)
    }
}
final class Count: @unchecked Sendable { private let lock = NSLock(); private var c = 0; var n: Int { lock.withLock { c } }; func add() { lock.withLock { c += 1 } } }
