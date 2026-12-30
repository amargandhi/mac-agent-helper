import Darwin
import Foundation
import HelperCore
import Testing

struct LinkCommandTests {
    private final class Here {}
    private static let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar")
    private enum Reply { case line(Answer), drop, silence, interrupt }
    private struct Result {
        let out, err: String, requests: [Request], elapsed: Duration
        func says(_ text: String, error: String = "") {
            #expect(out == text)
            #expect(err == error)
        }
    }

    private func listenAt(_ path: String) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        try #require(path.utf8.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        let rc = withUnsafePointer(to: &address) { a in
            a.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0, listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            close(fd); throw Failure(.failed, "Could not listen on the test socket.")
        }
        return fd
    }

    private func ready(_ fd: Int32, _ ms: Int32) throws -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let n = poll(&p, 1, ms)
        try #require(n >= 0 || errno == EINTR)
        return n > 0
    }

    private func readLine(_ fd: Int32, by end: ContinuousClock.Instant) throws -> Request {
        var line = Data(), bytes = [UInt8](repeating: 0, count: 4096)
        while !line.contains(10) {
            try #require(ContinuousClock.now < end && line.count < 65536)
            guard try ready(fd, 20) else { continue }
            let n = recv(fd, &bytes, bytes.count, MSG_DONTWAIT)
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            try #require(n > 0, "The command closed before the end of its request.")
            line.append(bytes, count: n)
        }
        try #require(line.firstIndex(of: 10) == line.count - 1)
        return try Wire.decoder().decode(Request.self, from: line)
    }

    private func tell(_ fd: Int32, _ answer: Answer) throws {
        var on: Int32 = 1
        let rc = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        try #require(rc == 0)
        let data = try answer.written() + [10]
        let n = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        try #require(n == data.count)
    }

    /// Keep each answered socket open. A second request must arrive on another connection, even to stop a test.
    private func run(_ words: [String], _ verbs: [String], code: Int32 = 0, agent: String = "unknown",
                     marks: [String: String] = [:], facts: Data? = nil, reply: ((Request, Int) -> Reply)? = nil) throws -> Result {
        let fm = FileManager.default, home = URL(filePath: "/tmp/link-" + UUID().uuidString), folder = home.appending(path: "h")
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try facts?.write(to: folder.appending(path: "facts.json"))
        let socket = folder.appending(path: "s").path
        let listener = reply == nil ? -1 : try listenAt(socket)
        var connections = [Int32](), requests = [Request]()
        defer { for fd in connections { close(fd) }; if listener >= 0 { close(listener) } }

        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = Self.tool; p.arguments = words; p.currentDirectoryURL = home
        p.environment = ["HOME": home.path, "AGENTHELPER_HOME": folder.path, "PATH": "/usr/bin:/bin"].merging(marks) { _, v in v }
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        let start = ContinuousClock.now, end = start + .seconds(6)
        try p.run()
        defer { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        while p.isRunning {
            try #require(ContinuousClock.now < end, "Timed out running \(words)")
            guard let reply else { Thread.sleep(forTimeInterval: 0.01); continue }
            guard try ready(listener, 10) else { continue }
            let fd = accept(listener, nil, nil)
            try #require(fd >= 0)
            connections.append(fd)
            let q = try readLine(fd, by: end)
            requests.append(q)
            try #require(requests.count <= verbs.count, "Extra request for \(q.verb)")
            switch reply(q, requests.count - 1) {
            case .line(let a): try tell(fd, a)
            case .drop: close(connections.removeLast())
            case .silence: break
            case .interrupt:
                // Dispatch registers the signal source asynchronously. Keep the speed request open meanwhile.
                Thread.sleep(forTimeInterval: 0.05)
                let rc = kill(p.processIdentifier, SIGINT)
                try #require(rc == 0)
            }
        }
        let elapsed = start.duration(to: .now)
        if listener >= 0 { #expect(try ready(listener, 0) == false) }
        else { #expect(fm.fileExists(atPath: socket) == false) }
        for fd in connections {
            var byte: UInt8 = 0
            let n = recv(fd, &byte, 1, MSG_DONTWAIT)
            #expect(n == 0, "Expected the end of the connection after one request.")
        }
        let result = Result(out: String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                            err: String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                            requests: requests, elapsed: elapsed)
        #expect(p.terminationReason == .exit)
        #expect(p.terminationStatus == code, "\(words) \(result.err)")
        try #require(requests.map(\.verb) == verbs)
        #expect(Set(requests.map(\.id)).count == requests.count)
        for q in requests {
            #expect(q.schema == "agentbar/1")
            #expect(Request.isID(q.id) && q.id.hasPrefix("r_"))
            #expect(q.caller.agent == agent)
            #expect(q.caller.viaPeer == nil)
        }
        return result
    }

    @Test(arguments: [false, true]) func show(json: Bool) throws {
        let r = try run(json ? ["show", "--json"] : ["show"], ["now"]) { q, _ in
            var a = Answer(req: q.id, text: "Two Macs.", data: .object(["count": 2]), next: ["MacAgentHelper show macs"])
            a.at = Date(timeIntervalSince1970: 0); return .line(a)
        }
        let q = r.requests[0]
        #expect(q.args.isEmpty)
        if json {
            r.says(#"{"at":"1970-01-01T00:00:00Z","data":{"count":2},"facts":[],"next":["MacAgentHelper show macs"],"outcome":"complete","req":"\#(q.id)","schema":"agentbar/1","text":"Two Macs."}"# + "\n")
        } else { r.says("Two Macs.\nNext: MacAgentHelper show macs\n") }
    }

    @Test(arguments: [2, 200], [false, true]) func recording(minutes: Int, requireLive: Bool) throws {
        let mac = MacSnapshot(id: "air", title: "Air", takenAt: Date().addingTimeInterval(-Double(minutes * 60)))
        let facts = try Wire.encoder().encode(FleetSnapshot(me: mac.id, macs: [mac], accounts: [], needs: [], events: []))
        let r = try run(requireLive ? ["show", "--require-live"] : ["show"], [], code: requireLive ? 4 : 0, facts: facts)
        if requireLive {
            r.says("", error: "Not done: No live confirmation was available.\nFix: Open Mac Agent Helper.\nE_STALE · retry safe · exit 4\n")
        } else {
            let age = "Recorded \(minutes) min ago · \"Air\" · "
            r.says(age + "load unknown, no host reading\n" + age + "holds unknown, no reading\n")
        }
    }

    @Test(arguments: [false, true], [false, true]) func noRecording(damaged: Bool, requireLive: Bool) throws {
        let r = try run(requireLive ? ["show", "--require-live"] : ["show"], [], code: 5, facts: damaged ? Data("{".utf8) : nil)
        let why = damaged ? "The recording is damaged or incompatible." : "No readable recording is available."
        r.says("", error: "Not done: Mac Agent Helper is not running on this Mac. \(why)\nFix: Open Mac Agent Helper.\nE_APP_DOWN · retry safe · exit 5\n")
    }

    @Test func lostAct() throws {
        let r = try run(["label", "d1", "--as", "Spare"], ["label"], code: 6) { _, _ in .drop }
        let q = r.requests[0]
        #expect(q.args == ["drive": "d1", "label": "Spare"])
        r.says("", error: "Unconfirmed: No confirmed reply. Check the request before trying again.\nFix: MacAgentHelper show request \(q.id)\nE_UNCONFIRMED · retry look_up_first · exit 6\n")
    }

    @Test func ownerOnly() throws {
        let r = try run(["label", "d1", "--as", "Spare"], ["label"], code: 3, agent: "codex", marks: ["CODEX_THREAD_ID": "run-1"]) { q, _ in
            .line(Answer(req: q.id, outcome: .notDone, error: Failure(.ownerOnly, "This change needs the owner.", fix: "Ask the owner to do it in the Mac Agent Helper app.")))
        }
        #expect(r.requests[0].args == ["drive": "d1", "label": "Spare"])
        #expect(r.requests[0].caller.run == "run-1")
        r.says("", error: "Not done: This change needs the owner.\nFix: Ask the owner to do it in the Mac Agent Helper app.\nE_OWNER_ONLY · retry no · exit 3\n")
    }

    @Test func otherMac() throws {
        let r = try run(["show", "--on", "mini"], ["now"]) { q, _ in .line(Answer(req: q.id, text: "Mini answered.")) }
        #expect(r.requests[0].args == ["on": "mini"])
        r.says("Mini answered.\n")
    }

    @Test func wrongID() throws {
        let r = try run(["show"], ["now"], code: 5) { _, _ in .line(Answer(req: "r_elsewhere", text: "Somebody else’s answer.")) }
        #expect(r.requests[0].args.isEmpty)
        r.says("", error: "Not done: The answer was lost.\nFix: Try again.\nE_FAILED · retry safe · exit 5\n")
    }

    @Test func vpnEnvironment() throws {
        let vpn = VPNReport(on: true, proven: true, checkedAt: nil, traffic: .init("vpn", ""), listening: true, returned: nil,
                            state: .on, note: nil, todo: nil, by: "apps", ifDown: "stop",
                            apps: [.init(.claude, chosen: true, state: "waiting", port: 48733, last: nil)],
                            vendors: [], exit: nil, checks: [], desktop: nil, engine: .init("not_needed"), outage: nil)
        let r = try run(["vpn", "env", "claude"], ["vpn-state"], agent: "agent-helper") { q, _ in .line(Answer(req: q.id, data: Wire.value(vpn))) }
        #expect(r.requests[0].args.isEmpty)
        r.says("""
        export HTTPS_PROXY='http://127.0.0.1:48733'
        export HTTP_PROXY='http://127.0.0.1:48733'
        export NO_PROXY='localhost,127.0.0.1,::1'
        export http_proxy='http://127.0.0.1:48733'
        export https_proxy='http://127.0.0.1:48733'
        export no_proxy='localhost,127.0.0.1,::1'

        """)
    }

    @Test(arguments: [false, true]) func speed(interrupt: Bool) throws {
        let verbs = interrupt ? ["speed", "speed-test", "speed-test"] : ["speed", "speed-test"]
        let r = try run(["speed", "test", "internet"], verbs, code: interrupt ? 130 : 0) { q, index in
            switch index {
            case 0: return .line(Answer(req: q.id, data: .object(["text": "About 12 seconds."])))
            case 1: return interrupt ? .interrupt : .line(Answer(req: q.id, text: "Test finished."))
            default: return .line(Answer(req: q.id, text: "Stopped."))
            }
        }
        #expect(r.requests[0].args == ["kind": "internet", "plan": true])
        #expect(r.requests[1].args == ["kind": "internet", "timeout_s": 60])
        if interrupt { #expect(r.requests[2].args == ["stop": true, "test": .string(r.requests[1].id)]) }
        r.says(interrupt ? "" : "Test finished.\n", error: "About 12 seconds.\n")
    }

    @Test(arguments: [false, true]) func hook(silent: Bool) throws {
        let r = try run(["show", "--hook", "claude"], ["snapshot"], agent: "claude", marks: ["CLAUDECODE": "1"]) { q, _ in
            if silent { return .silence }
            let vpn = ProxyStatus(state: .failed, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: "")
            return .line(Answer(req: q.id, data: Wire.value(MacSnapshot(id: "air", title: "Air", proxy: vpn))))
        }
        #expect(r.requests[0].args == ["scope": "me"])
        if silent {
            r.says("")
            #expect(r.elapsed >= .milliseconds(900) && r.elapsed < .milliseconds(1800))
        } else { r.says("Mac Agent Helper · VPN failed · run agentbar show\n") }
    }

    @Test func live() throws {
        let r = try run(["live", "--seconds", "1"], ["live", "live"]) { q, index in
            var w = LiveWindow(mac: "mini")
            w.add(LivePoint(at: Date(timeIntervalSince1970: Double(100 + index)), cpu: Double(30 + index), memory: 50, gpu: nil, working: 2))
            return .line(Answer(req: q.id, data: Wire.value(w)))
        }
        #expect(r.requests[0].args.isEmpty)
        #expect(r.requests[1].args == ["after": 100, "wait": true])
        r.says("Every 2s  CPU 30%  memory 50%  graphics ?  working 2\nEvery 2s  CPU 31%  memory 50%  graphics ?  working 2\n")
        #expect(r.elapsed < .seconds(2))
    }
}
