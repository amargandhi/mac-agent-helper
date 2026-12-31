import Darwin
import Foundation
import HelperCore
import Testing
@testable import ProxyKit

struct PACAccessTests {
    @Test func systemCanReadOnlyTheLocalPAC() throws {
        let gate = Gate(), attempts = Counter()
        gate.start(.init(on: true, sites: try SplitRules(["example.org"])))
        gate.missed([OpenApp(id: "com.apple.Safari", pid: 1, since: Date())])
        let desk = try Listener(port: 0, app: nil, gate: gate, dial: { _ in attempts.add(); throw ProxyError.unavailable }, mine: { _ in false }, asker: { _ in "com.apple.Safari" })
        let app = try Listener(port: 0, app: .codex, gate: gate, mine: { _ in false })
        defer { desk.stop(); app.stop() }
        func get(_ port: UInt16, _ target: String, _ host: String) throws -> String {
            let s = try Socket.dial(Destination("127.0.0.1", port))
            try s.send("GET \(target) HTTP/1.1\r\nHost: \(host)\r\n\r\n")
            return try s.header()
        }
        let host = "127.0.0.1:\(desk.port)"
        for path in ["/proxy.pac", "/proxy.pac?1234abcd"] {
            let header = try get(desk.port, path, host)
            #expect(header.hasPrefix("HTTP/1.1 200") && header.contains("application/x-ns-proxy-autoconfig"))
            #expect(header.contains("nosniff") && header.contains("same-origin"))
        }
        #expect(gate.strays.count == 1)
        for (target, given) in [("/proxy.pac", "example.org"), ("/proxy.pac", "127.0.0.1:1"),
                                ("/us-task-port", host), ("http://\(host)/proxy.pac", host), ("http://example.org/", host)] {
            #expect(throws: ProxyError.self) { try get(desk.port, target, given) }
        }
        #expect(throws: ProxyError.self) { try get(app.port, "/proxy.pac", "127.0.0.1:\(app.port)") }
        #expect(throws: ProxyError.self) { try Visit(desk.port, "unrelated.example:443") }
        #expect(attempts.value == 0)
        let tls = try Socket.dial(Destination("127.0.0.1", desk.port))
        try tls.send([0x16, 3, 1])
        var poller = pollfd(fd: tls.fd, events: Int16(POLLIN), revents: 0)
        #expect(poll(&poller, 1, 1500) == 1)
        #expect(throws: ProxyError.self) { try tls.read(1) }
    }
}
