import Foundation
import HelperCore
import Testing
@testable import ProxyKit

struct TaskRoutingTests {
    private func taskPort(_ port: UInt16) throws -> UInt16 {
        let r = Abandon.run("/usr/bin/curl", ["-qfsS", "--noproxy", "*", "--max-time", "3",
            "http://127.0.0.1:\(port)/us-task-port"], limit: 4, env: [:])
        guard r.ok, r.out.hasPrefix("us-task-v1 "), let p = UInt16(r.out.dropFirst("us-task-v1 ".count)) else {
            throw ProxyError.unavailable
        }
        return p
    }

    @Test func onlyTasksStopWhenAProviderIsDeselected() async throws {
        let w = try await World(country: "US") {
            $0.by = "chosen"; $0.through = ["claude", "codex"]; $0.web = ["example.org", "openai.com"]
            $0.blockIfDown = false
        }
        let on = try await w.on()
        #expect(on.exit?.code == "US" && on.exit?.same == false)
        let regular = w.port(.claude), task = try taskPort(regular), site = "api.openai.com:443"
        #expect(try taskPort(regular) == task)
        #expect(try taskPort(w.port(.codex)) != task)
        #expect(throws: ProxyError.self) { try taskPort(w.port(nil)) }
        #expect(throws: ProxyError.self) { try taskPort(task) }
        let visit = try Visit(task, site)
        #expect(visit.ask() == w.far.ip)
        #expect(try Visit(task, "api.anthropic.com:443").ask() == w.far.ip)
        #expect(try Visit(task, "cdn.example.org:443").ask() == w.far.ip)
        for bad in ["notexample.org:443", "example.org:80", "127.0.0.1:443", "openai.com.invalid:443"] {
            #expect(try Visit(task, bad).status != "200")
        }
        let plain = try Socket.dial(Destination("127.0.0.1", task))
        try plain.send("GET http://example.org:443/ HTTP/1.1\r\nHost: example.org\r\n\r\n")
        #expect(try plain.header().contains("403"))
        _ = try await w.vpn.choose(VPNChange(providers: [.openai: false]))
        #expect(await w.until { await w.report.exit?.code == "US" })
        #expect(visit.ask() == nil)
        #expect(try Visit(task, site).status == "503")
        #expect(try Visit(task, "api.anthropic.com:443").ask() == w.far.ip)
        #expect(w.direct.asked.isEmpty)
        #expect(try Visit(regular, site).ask() == w.direct.ip)
        _ = try await w.vpn.set(on: false)
        w.direct.forget()
        #expect(try Visit(task, "api.anthropic.com:443").status == "503")
        #expect(w.direct.asked.isEmpty)
        await w.end()
        #expect(throws: ProxyError.self) { try Visit(task, site) }
    }

    @Test func aWorkingVPNInAnotherCountryDoesNotQualify() async throws {
        let w = try await World(country: "GB")
        _ = try await w.on()
        let regular = w.port(.codex), task = try taskPort(regular)
        #expect(try Visit(regular, "api.openai.com:443").ask() == w.far.ip)
        #expect(try Visit(task, "api.openai.com:443").status == "503")
        #expect(w.direct.asked.isEmpty)
        await w.end()
    }

    @Test func losingProofCutsExistingAndInFlightTasksEvenWithDirectFallback() throws {
        let gate = Gate(), far = try Place("203.0.113.9", "US")
        gate.start(.init(on: true, direct: true, sites: try SplitRules(["openai.com"])))
        gate.use(ServerExit(try Destination("127.0.0.1", far.port), http: true, login: nil))
        gate.set(.up, verifiedUS: true)
        let direct = Counter(), dial: Dial = { _ in direct.add(); throw ProxyError.unavailable }
        let task = try Listener(port: 0, app: .codex, gate: gate, task: true, dial: dial)
        defer { task.stop(); far.close() }
        let site = "api.openai.com:443", live = try Visit(task.port, site)
        #expect(live.ask() == far.ip)
        let pending = try gate.connect(Destination(authority: site), .init(.codex), for: live.socket, check: nil, task: true, dial: dial)
        gate.set(.up)
        #expect(live.ask() == nil)
        #expect(try Visit(task.port, site).status == "503")
        gate.set(.down)
        #expect(try Visit(task.port, site).status == "503")
        gate.set(.up, verifiedUS: true)
        #expect(!gate.keep(pending, client: live.socket))
        #expect(try Visit(task.port, site).ask() == far.ip)
        #expect(direct.value == 0)
    }
}

extension TaskRoutingTests {
    private final class Here {}

    /// The compiled CLI asks a stand-in helper, discovers the real task listener, applies the macOS
    /// profile and launches a shell. Curl tunnels a plain fixture request so no test key is needed.
    @Test func localCommandAndChildUseOnlyTheTaskPort() async throws {
        let w = try await World(country: "US")
        let report = try await w.on()
        let path = w.folder.appending(path: "s").path
        let server = try Socket(socket(AF_UNIX, SOCK_STREAM, 0))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        try #require(path.utf8.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server.fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0 && listen(server.fd, 1) == 0)
        let reply = Task.detached {
            let client = try Socket(accept(server.fd, nil, nil))
            var bytes = Data()
            while bytes.count < 4096, bytes.last != 10 { bytes.append(contentsOf: try client.read(1)) }
            let request = try Wire.decoder().decode(Request.self, from: bytes)
            try client.send(Array(Wire.bytes(Answer(req: request.id, data: Wire.value(report)))) + [10])
            return request
        }
        let cli = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar")
        let script = """
        /usr/bin/nc -z -w 1 127.0.0.1 \(w.port(.codex)) && exit 77
        /usr/bin/curl -qfsS --max-time 5 --proxytunnel --resolve api.openai.com:443:127.0.0.1 http://api.openai.com:443/close
        """
        let r = Abandon.run(cli.path, ["vpn", "task", "codex", "--", "/bin/sh", "-c", script],
                            limit: 12, env: ["AGENTHELPER_HOME": w.folder.path, "no_proxy": "*", "NO_PROXY": "*"])
        let request = try await reply.value
        #expect(request.verb == "vpn" && request.args["action"] == "check")
        #expect(r.ok && r.out.contains(w.far.ip) && r.out.contains("loc=US"), "\(r.out)")
        #expect(w.direct.asked.isEmpty)
        await w.end()
    }
}
