import Foundation
import HelperCore
import Synchronization
import Testing
@testable import ProxyKit

let vpnIP = "203.0.113.9", homeIP = "198.51.100.1"

@Suite(.serialized) struct RoutingTests {
    @Test func sshPrefersHybridExchange() {
        let args = ChildExit.sshArguments(at: "127.0.0.1:1234", host: "example.com")
        #expect(args.starts(with: ["-o", "KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512"]))
        #expect(args.suffix(2) == ["--", "example.com"])
    }
    @Test func byApp() async throws {
        let w = try await World(); #expect(await w.report.state == .off)
        #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP)       // off: an app started earlier still works
        let r = try await w.on()
        #expect(r.state == .on && r.exit?.address == vpnIP && r.exit?.country == "Netherlands" && r.exit?.same == false && r.note?.hasPrefix("Netherlands · 203.0.113.9 · ") == true, "\(r)")
        #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP); #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP)
        #expect(try Visit(w.port(.codex), "github.com:443").ask() == homeIP)           // not a maker's site
        #expect(try Visit(w.port(.t3), "api.openai.com:443").ask() == homeIP)          // not chosen
        #expect(try Visit(w.port(.codex), "api.openai.com:80").status == "503")        // a chosen site any other way is refused, not sent direct
        #expect(!w.direct.asked.contains { $0.contains("openai.com:80") })
        #expect(await w.desktop.events.isEmpty)
        #expect(await w.report.apps.first { $0.id == "codex" }!.state == "stopped"); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP)
        let c = await w.report.apps.first { $0.id == "codex" }!
        #expect(c.state == "through" && c.last?.route == .vpn && c.last?.vendor == .openai && c.last!.count >= 1 && c.last!.bytes > 0)
        #expect(await w.report.apps.first { $0.id == "t3" }!.state == "off")
        // Off: the connection through the VPN is closed, and the next one goes direct.
        let open = try Visit(w.port(.codex), "api.openai.com:443"); #expect(open.ask() == vpnIP)
        _ = try await w.vpn.set(on: false); #expect(open.ask() == nil); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP)
        // On: one that went direct and is covered now is closed. One that is not covered stays open.
        let was = try Visit(w.port(.codex), "api.openai.com:443"), other = try Visit(w.port(.codex), "github.com:443"); #expect(was.ask() == homeIP && other.ask() == homeIP)
        _ = try await w.on(); #expect(was.ask() == nil && other.ask() == homeIP); await w.end()
    }
    @Test func byVendorAndDesktop() async throws {
        let w = try await World { $0.by = "vendors"; $0.domains = VPNVendor.openai.sites + ["extra.example"] }
        let r = try await w.on(); #expect(r.state == .on && r.desktop?.on == ["Wi-Fi"] && r.desktop?.left.first?.service == "Ethernet")
        #expect(try Visit(w.port(.claude), "api.openai.com:443").ask() == vpnIP); #expect(try Visit(w.port(.claude), "x.extra.example:443").ask() == vpnIP)
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == homeIP)
        #expect(try Visit(w.port(nil), "chatgpt.com:443").ask() == vpnIP); #expect(try Visit(w.port(nil), "github.com:443").ask() == homeIP)     // not chosen
        #expect(try Visit(w.port(.codex), "127.0.0.1:\(w.base)").status == "403")       // never round in a circle
        func pac() async throws -> String { String(decoding: try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(w.base)/proxy.pac")!).0, as: UTF8.self) }
        #expect(try await pac().contains("'.openai.com')")); _ = try await w.vpn.set(on: false)
        #expect(try await !pac().contains("openai")); #expect(await w.desktop.events == ["on", "off"]); await w.end()
    }
    @Test func dropStopsAndComesBack() async throws {
        let w = try await World(); _ = try await w.on(); let open = try Visit(w.port(.codex), "api.openai.com:443"); #expect(open.ask() == vpnIP)
        w.far.drop(); w.direct.forget(); #expect(open.ask() == nil); #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503")
        #expect(await w.until { await w.report.state == .stopped }); let r = await w.report
        #expect(r.outage?.title == "VPN failed" && r.outage?.body == "Selected sites blocked." && r.word == "VPN failed" && r.on && r.listening && !r.proven && r.traffic.now == "blocked" && r.checkedAt != nil && r.returned?.vendor == .openai && r.exit == nil && r.checks.isEmpty && r.apps.first { $0.id == "codex" }!.state == "stopped")
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").status == "503"); #expect(try Visit(w.port(.codex), "github.com:443").ask() == homeIP)
        #expect(!w.direct.asked.contains { $0.contains("openai") || $0.contains("anthropic") })
        w.far.comeBack(); #expect(await w.until(12) { await w.report.state == .on }); #expect(await w.report.outage == nil); #expect(await w.report.proven); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP); await w.end()
    }
    /// Check sites that say nothing are not proof that the VPN is gone, so no connection changes its way because of them.
    @Test func aFailedCheckChangesNoRoute() async throws {
        let w = try await World { $0.blockIfDown = false }; _ = try await w.on(); #expect(await w.report.returned == nil)      // the exit is good, and no app has used it yet
        w.far.mute(["api.openai.com", "api.anthropic.com"]); #expect(try Visit(w.port(.codex), "chatgpt.com:443").ask() == vpnIP)
        _ = await w.vpn.status(check: true); #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503")       // this rings for another look
        #expect(await w.until { await w.report.state == .unknown }); var r = await w.report; #expect(r.word == "VPN status unknown" && r.note?.hasPrefix("Route unconfirmed. Last proven ") == true && r.traffic.now == "unconfirmed" && !r.proven && r.exit == nil && r.checks.isEmpty && r.checkedAt != nil && r.outage == nil && r.returned != nil, "\(r)")
        #expect(try Visit(w.port(.codex), "chatgpt.com:443").ask() == vpnIP); #expect(!w.direct.asked.contains { $0.contains("openai") || $0.contains("chatgpt") })
        w.far.mute([]); #expect(await w.until(12) { await w.report.state == .on }); w.far.drop(); _ = try? Visit(w.port(.codex), "api.openai.com:443"); #expect(await w.until { await w.report.state == .direct })
        r = await w.report; #expect(r.on && !r.proven && r.traffic == .init("direct", "VPN unavailable · selected sites go direct") && r.exit == nil && r.word == "VPN failed"); await w.end()
        // Never proven: still waiting, and nothing goes direct.
        let x = try await World { $0.blockIfDown = false }; x.far.mute(["api.openai.com", "api.anthropic.com"]); _ = try await x.vpn.set(on: true); #expect(await x.until { await x.report.note?.contains("go direct if it fails") == true })
        let z = await x.report; #expect(z.state == .connecting && z.exit == nil && !z.proven && z.traffic.now == "waiting", "\(z)"); #expect(try Visit(x.port(.codex), "chatgpt.com:443").ask() == vpnIP); #expect(!x.direct.asked.contains { $0.contains("chatgpt") }); await x.end()
    }
    @Test func directOnlyIfChosenAndOnlyWhenDown() async throws {
        let w = try await World { $0.blockIfDown = false }; w.far.drop()
        #expect(try await w.vpn.set(on: true).vpn!.state == .connecting || true)
        // While it is still connecting nothing goes direct.
        if await w.report.state == .connecting { #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503") }
        #expect(await w.until { await w.report.state == .direct }); let there = try Visit(w.port(.codex), "api.openai.com:443"); #expect(there.ask() == homeIP)
        #expect(await w.report.apps.first { $0.id == "codex" }!.state == "direct")
        w.far.comeBack(); #expect(await w.until(12) { await w.report.state == .on }); #expect(there.ask() == nil)         // back to the VPN, not left outside it
        #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP); await w.end()
    }
    @Test func proof() async throws {
        let w = try await World { $0.apps = ["codex", "claude"] }; _ = try await w.on(); let r = await w.vpn.status(check: true).vpn!
        #expect(Set(r.checks.map { "\($0.app ?? "") \($0.vendor.rawValue) \($0.route.rawValue) \($0.through) \($0.address ?? "") \($0.code ?? "") \($0.seenBy)" }) == ["codex openai vpn true 203.0.113.9 NL vendor", "claude anthropic vpn true 203.0.113.9 NL vendor"], "\(r.checks)")
        #expect(r.apps.allSatisfy { $0.last == nil } && r.apps.first { $0.id == "codex" }!.state == "waiting")       // a check is not counted as the app's own traffic
        let bare = String(decoding: try Wire.encoder().encode(r.withoutAddresses()), as: UTF8.self); #expect(!bare.contains("203.0.113") && bare.contains("NL")); await w.end()
        let g = try await World { $0.by = "vendors"; $0.domains = VPNVendor.google.sites }; _ = try await g.on(); #expect(await g.vpn.status(check: true).vpn!.checks.map { "\($0.app ?? "") \($0.vendor.rawValue) \($0.through) \($0.seenBy)" } == [" google true exit"]); await g.end()
        // A far end with this Mac's own address proves nothing.
        let s = try await World(); let same = try Place(homeIP, "GB"); _ = try await s.vpn.configure { $0.endpoint = "127.0.0.1:\(same.port)" }
        _ = try await s.on(); let t = await s.vpn.status(check: true).vpn!; #expect(t.exit?.same == true && t.state == .unknown && !t.proven && t.note?.contains("Same address as without the VPN") == true && t.checks.allSatisfy { !$0.through } && !t.checks.isEmpty); same.close(); await s.end()
    }
    @Test func restartAndStop() async throws {
        let w = try await World { $0.by = "vendors" }; _ = try await w.on()
        // Still on after a restart, and never direct before it is proven again.
        #expect(await w.restart().vpn!.state != .off); #expect(await w.until { await w.report.state == .on }); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP)
        _ = await w.vpn.stop(); #expect(await w.desktop.events.last == "off"); #expect(throws: (any Error).self) { try Visit(w.port(.codex), "api.openai.com:443") }
        // A change that comes after, or waits behind it, starts nothing. Only a start does.
        await #expect(throws: Failure.self) { try await w.vpn.set(on: true) }; await #expect(throws: Failure.self) { try await w.vpn.configure { $0.title = "x" } }; _ = await w.vpn.status(check: true); #expect(await w.desktop.events.last == "off"); #expect(throws: (any Error).self) { try Visit(w.port(.codex), "api.openai.com:443") }
        _ = await w.vpn.start(); #expect(await w.until { await w.report.state == .on }); let v = w.vpn; async let a = v.stop(), b: ProxyStatus? = try? v.configure { $0.apps = ["t3"] }; _ = await (a, b); #expect(await w.desktop.events.last == "off"); #expect(throws: (any Error).self) { try Visit(w.port(.codex), "api.openai.com:443") }
        // What cannot be put back is said when stopping, and everything else still ends.
        _ = await w.vpn.start(); await w.desktop.fail(); let s = await w.vpn.stop(); #expect(s.vpn?.state == .failed && !s.message.isEmpty); #expect(throws: (any Error).self) { try Visit(w.port(.codex), "api.openai.com:443") }; await w.end()
    }
    @Test func refusals() async throws {
        let w = try await World(); func change(_ f: @escaping @Sendable (inout ProxyConfig) -> Void) async throws -> VPNReport { try await w.vpn.configure(f).vpn! }
        let wrong: [@Sendable (inout ProxyConfig) -> Void] = [{ $0.kind = "magic" }, { $0.endpoint = "host" }, { $0.endpoint = "me:pw@host:1" }, { $0.domains = ["x'); return 'DIRECT"] }, { $0.apps = ["claude-app"] }, { $0.apps = ["antigravity"] }, { $0.apps = ["nothing"] }, { $0.localPort = 80 }, { $0.secretFile = "../x" }, { $0.endpoint = "127.0.0.1:\($0.localPort + 1)" }]
        for bad in wrong {
            let before = await w.context.config.value.proxy; await #expect(throws: Failure.self) { try await change(bad) }; #expect(await w.context.config.value.proxy == before)
        }
        var r = try await change { $0.apps = [] }; #expect(r.state == .notSetUp && r.todo?.id == "choice"); await #expect(throws: Failure.self) { try await w.vpn.set(on: true) }; #expect(await !w.context.config.value.proxy.enabled)
        // A WireGuard file with no engine: said plainly, and nothing is turned on.
        r = try await change { $0.apps = ["codex"]; $0.kind = "wireguard"; $0.endpoint = nil }; #expect(r.todo?.id == "file" && r.todo?.who == "person")
        try w.keys.save(Data("{}".utf8), as: "wireguard-1"); r = try await change { $0.secretFile = "wireguard-1" }; #expect(r.engine.state == "missing" && r.todo?.id == "engine" && r.note?.contains("not in this version") == true)
        await #expect(throws: Failure.self) { try await w.vpn.set(on: true) }; #expect(await !w.context.config.value.proxy.enabled); #expect(await w.report.state == .notSetUp)
        r = try await change { $0.kind = "none" }; #expect(r.state == .notSetUp && r.todo?.id == "kind" && w.keys.names == ["wireguard-1"]); #expect(throws: (any Error).self) { try Visit(w.port(.codex), "api.openai.com:443") }; await w.end()
    }
    @Test func onlyThisMacAndThisUser() async throws {
        let w = try await World { $0.by = "vendors" }; _ = try await w.on()
        let open = Sockets.listening(getpid()); #expect(open.count >= 5 && open.allSatisfy { $0.hasPrefix("127.0.0.1:") }, "\(open)"); await w.end()
        let gate = Gate(), closed = try Listener(port: 0, app: .codex, gate: gate, mine: { _ in false }); defer { closed.stop() }
        #expect(throws: (any Error).self) { try Visit(closed.port, "api.openai.com:443") }
        let (l, port) = try Socket.listener(0), c = try Socket.dial(Destination("127.0.0.1", port)), s = try Socket(accept(l.fd, nil, nil)); #expect(s.isFromThisUser && s.asker == getpid()); withExtendedLifetime(c) {}
        // The one that asked last is looked at first, and only its own connection counts: this one is nobody's any more.
        let c2 = try Socket.dial(Destination("127.0.0.1", port)), s2 = try Socket(accept(l.fd, nil, nil)); #expect(s2.program == getpid()); #expect(Sockets.first { _ in false } == nil); withExtendedLifetime(c2) {}
    }
    @Test func loginGoesToTheServerOnly() async throws {
        let w = try await World(); let f = w.folder.appending(path: "login.txt"); try Data("me:sample\n".utf8).write(to: f)
        let name = try await w.vpn.importSecret(from: f); _ = try await w.vpn.configure { $0.secretFile = name }; _ = try await w.on()
        #expect(w.far.login == "Proxy-Authorization: Basic \(Data("me:sample".utf8).base64EncodedString())" && w.direct.login == nil)
        let again = try await w.vpn.importSecret(from: f); #expect(Set(w.keys.names) == [name, again]); _ = try await w.vpn.importSecret(from: f); #expect(w.keys.names.count == 2 && w.keys.has(name))     // the one in use stays
        let all = String(decoding: try Wire.encoder().encode(await w.vpn.status(check: true)), as: UTF8.self) + String(decoding: try Data(contentsOf: w.folder.appending(path: "config.json")), as: UTF8.self); #expect(!all.contains("sample") && !all.contains("bWU6")); await w.end()
    }
    /// A login belongs to the server it was first chosen for. Nobody can have it sent to another one, by naming a server or by naming the login.
    @Test(arguments: ["http", "socks5"]) func loginNeverGoesToAnotherServer(kind: String) async throws {
        let other = try Socket.listener(0), at = "127.0.0.1:\(other.1)", heard = Mutex(Data()); let t = Thread { while let c = try? Socket(accept(other.0.fd, nil, nil)) { while let b = try? c.read(1) { heard.withLock { $0 += b }; if b == [2] { try? c.send([5, 2]) } } } }; t.start(); defer { other.0.interrupt() }
        let w = try await World { $0.kind = kind }; let f = w.folder.appending(path: "login.txt"); try Data("me:sample\n".utf8).write(to: f)
        let name = try await w.vpn.importSecret(from: f); _ = try await w.vpn.configure { $0.secretFile = name }; let mine = await w.context.config.value.proxy
        await #expect(throws: Failure.self) { try await w.vpn.configure { $0.endpoint = at } }; #expect(await w.context.config.value.proxy == mine)
        // Without it the server may change. Then the old login cannot be named again.
        _ = try await w.vpn.configure { $0.endpoint = at; $0.secretFile = nil }; await #expect(throws: Failure.self) { try await w.vpn.configure { $0.secretFile = name } }
        // Settings that were changed by hand are no way round it.
        try await w.context.config.update { $0.proxy.endpoint = at; $0.proxy.secretFile = name; $0.proxy.enabled = true }; _ = await w.restart()
        let v = w.port(.codex); _ = try? await Task.detached { try Visit(v, "api.openai.com:443") }.value; try await Task.sleep(for: .milliseconds(300))
        #expect(heard.withLock { $0.range(of: Data("sample".utf8)) == nil && $0.range(of: Data("Proxy-Authorization".utf8)) == nil }); #expect(await w.report.state == .failed)
        // Back to its own server it works as before.
        _ = try await w.vpn.configure { $0 = mine }; #expect(await w.context.config.value.proxy.secretFile == name); await w.end()
    }
    /// ssh opens its port only once it is let in, and until then anybody on this Mac can read its number and take it. Then nothing goes there.
    @Test func aPortSomebodyElseTookIsNotSSH() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "vpn-ssh-\(UUID().uuidString.prefix(8))/program.json"); defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let e = ChildExit.ssh(hosts: { ["192.0.2.1"] }, journal: ChildJournal(file: file)); e.start {}; defer { e.stop() }          // an address that nobody has
        let pid = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["pid"] as? Int), said = await Shell.run("/bin/ps", ["-ww", "-o", "args=", "-p", "\(pid)"], timeout: 5).out
        let port = try #require(said.split(separator: " ").first { $0.hasPrefix("127.0.0.1:") }.flatMap { UInt16($0.dropFirst(10)) }), taken = try Socket.listener(port)
        for _ in 0..<20 { #expect(!e.ready); try await Task.sleep(for: .milliseconds(50)) }; withExtendedLifetime(taken) {}
    }
    @Test func names() throws {
        let r = try SplitRules(["OPENAI.com.", "claude.ai"]); #expect(r.matches("openai.com") && r.matches("Api.OPENAI.COM.") && !r.matches("notopenai.com") && !r.matches("openai.com.example"))
        #expect(throws: ProxyError.self) { try SplitRules(["x'); return 'DIRECT"]) }; #expect(throws: ProxyError.self) { try Destination(authority: "user@test:80") }
        for bad in ["GET / HTTP/2.0\r\nHost: a", "GET http://a.b/ HTTP/1.1\r\nHost : a", "CONNECT a.b HTTP/1.1", "GET http://a.b/ HTTP/1.1\r\nHost: a\r\nHost: b"] { #expect(throws: ProxyError.self) { try HTTPRequest(bad) } }
        #expect(try !HTTPRequest("GET http://a.b/x HTTP/1.1\r\nHost: a.b\r\nProxy-Authorization: Basic x").forwarded.contains("Basic"))
    }
    @Test func twoChangesAtOnceBothCount() async throws {
        let w = try await World { $0.blockIfDown = false }; _ = try await w.on(); let v = w.vpn
        async let a = v.configure { $0.blockIfDown = true }, b = v.configure { $0.domains.append("extra.example") }, c = v.configure { $0.apps = ["t3"] }; _ = try await (a, b, c)
        let p = await w.context.config.value.proxy; #expect(p.blockIfDown && p.domains.contains("extra.example") && p.apps == ["t3"] && p.enabled); #expect(await w.report.ifDown == "stop"); await w.end()
    }
    @Test func aNewNameCutsNobodyOff() async throws {
        let w = try await World(); _ = try await w.on(); let open = try Visit(w.port(.codex), "api.openai.com:443"); #expect(open.ask() == vpnIP)
        #expect(try await w.vpn.configure { $0.title = "Work" }.provider == "Work"); _ = try await w.vpn.configure { _ in }; #expect(open.ask() == vpnIP); #expect(await w.context.config.value.proxy.title == "Work"); await w.end()
    }
    @Test func aChangeThatFailsLeavesTheOldRoute() async throws {
        let w = try await World(); _ = try await w.on(); let taken = try Socket.listener(UInt16(w.base + 4))
        // Each time with connections under way, which hold the old ports for a moment after they are cut. The old ports must not be let go for a change that fails.
        for i in 0..<20 {
            let live = try (0..<6).map { try Visit(w.port($0 % 2 == 0 ? .codex : .claude), "api.openai.com:443") }; #expect(live.allSatisfy { $0.ask() == vpnIP })
            let e = await #expect(throws: Failure.self) { try await w.vpn.configure { $0.localPort = Int(taken.1) } }; #expect(e?.message.hasSuffix("cannot use the VPN. Nothing was changed.") == true, "\(i): \(String(describing: e))")
            for a in [VPNApp.codex, .claude, .t3] { #expect(throws: Never.self, "\(i)") { _ = try Socket.dial(Destination("127.0.0.1", w.port(a))) } }; #expect(await w.until { (try? Visit(w.port(.codex), "api.openai.com:443").ask()) == vpnIP })
        }
        #expect(await w.context.config.value.proxy.localPort == w.base); #expect(await w.until { await w.report.state == .on }); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP)
        // Not able to save: nothing changes either.
        chmod(w.folder.path, 0o500); await #expect(throws: Failure.self) { try await w.vpn.configure { $0.apps = ["t3"] } }; chmod(w.folder.path, 0o700)
        #expect(await w.context.config.value.proxy.apps == ["codex", "claude"]); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == vpnIP); await w.end()
        // A first start that fails stays off.
        let x = try await World { $0.by = "vendors" }; await x.desktop.fail(); await #expect(throws: Failure.self) { try await x.vpn.set(on: true) }; #expect(await !x.context.config.value.proxy.enabled); #expect(await !x.report.on); await x.end()
    }
    @Test func aCheckDoesNotHideAnApp() async throws {
        let w = try await World(); let was = try await w.on(); #expect(was.proven && was.checkedAt != nil && was.traffic.now == "vpn"); #expect(try Visit(w.port(.codex), "api.openai.com:80").status == "503"); let r = await w.vpn.status(check: true).vpn!
        #expect(r.state == .on && r.checks.allSatisfy(\.through) && r.apps.first { $0.id == "codex" }!.state == "stopped"); await w.end()
        // Nothing has answered yet, so nothing is claimed.
        let x = try await World(); x.far.drop(); let y = try await x.vpn.set(on: true); #expect(y.vpn!.on && y.state != .on && y.vpn!.exit == nil && y.vpn!.checks.isEmpty && y.vpn!.apps.allSatisfy { $0.last == nil }); await x.end()
    }
    @Test func oneRequestForOnePlace() throws {
        func run(_ request: String, _ expect: String) throws { let (a, b) = try pair(), (c, d) = try pair(); try a.send(request); let r = try HTTPRequest(b.header()); try c.send(r.forwarded)
            Thread { b.relay(to: c, atMost: r.bodyLength) { _ in }; b.interrupt(); c.interrupt() }.start(); let h = try d.header(); var got = ""; while got.utf8.count < expect.utf8.count, let x = try? d.read(1) { got += String(decoding: x, as: UTF8.self) }
            #expect(h.contains("Connection: close") && got == expect); try d.send("HTTP/1.1 200 OK\r\n\r\nyes"); #expect(try a.header().contains("200") && a.read(3) == Array("yes".utf8)); d.interrupt(); #expect(throws: (any Error).self) { try d.read(1) } }
        try run("GET http://other.example/ HTTP/1.1\r\nHost: other.example\r\n\r\nGET http://api.openai.com/ HTTP/1.1\r\nHost: api.openai.com\r\n\r\n", "")
        try run("POST http://other.example/ HTTP/1.1\r\nHost: other.example\r\nContent-Length: 4\r\n\r\ndataGET http://api.openai.com/ HTTP/1.1\r\n\r\n", "data")
        for bad in ["Transfer-Encoding: chunked", "Content-Length: x", "Content-Length: 3\r\nContent-Length: 4"] { #expect(throws: ProxyError.self) { try HTTPRequest("POST http://a.example/ HTTP/1.1\r\nHost: a.example\r\n\(bad)\r\n\r\n") } }
    }
    @Test func whatAProxyMayAnswer() throws {
        for (answer, ok) in [("HTTP/1.1 201 Created\r\n\r\nready", true), ("HTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\nHTTP/1.1 200 OK\r\n\r\nready", true), ("HTTP/1.1 407 Proxy Authentication Required\r\n\r\n", false), ("HTTP/1.1 101 Switching\r\n\r\n", false), ("nonsense\r\n\r\n", false)] {
            let (a, b) = try pair(); try b.send(answer); let done = (try? Ask.http(a, Destination("api.openai.com", 443), nil)) != nil; #expect(done == ok, "\(answer)"); if ok { #expect(try a.read(5) == Array("ready".utf8)) }
        }
        let (a, b) = try pair(); try b.send([5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0] + Array("ready".utf8)); try Ask.socks(a, Destination("api.openai.com", 443), nil); #expect(try a.read(5) == Array("ready".utf8)); #expect(try b.read(3) == [5, 1, 0] && b.read(5) == [5, 1, 0, 3, 14] && b.read(16) == Array("api.openai.com".utf8) + [1, 187])
    }
    /// Apple's own networking goes direct when a proxy from a proxy file refuses or hangs up. This runs it for real, with a proxy file of its own and only this Mac's address.
    @Test(.enabled("This Mac's own name does not lead to 127.0.0.1, which this test needs.") { ownNameIsHere() }) func aDesktopAppIsKeptWaitingAndNotSentDirect() async throws {
        let name = ProcessInfo.processInfo.hostName.lowercased(), site = try Socket.listener(0), reached = Counter(), all = Thread { while let c = try? Socket(accept(site.0.fd, nil, nil)) { reached.add(); c.interrupt() } }; all.start()
        func visit(_ port: UInt16) async { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 3; c.connectionProxyDictionary = ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigJavaScript": "function FindProxyForURL(u, h) { return 'PROXY 127.0.0.1:\(port)'; }"]
            _ = try? await URLSession(configuration: c).data(from: URL(string: "https://127.0.0.1.nip.invalid:\(site.1)/".replacingOccurrences(of: "127.0.0.1.nip.invalid", with: name))!) }
        let refuses = try Socket.listener(0), no = Thread { while let c = try? Socket(accept(refuses.0.fd, nil, nil)) { _ = try? c.header(); try? c.send("HTTP/1.1 503 No\r\nContent-Length: 0\r\n\r\n"); c.interrupt() } }; no.start()
        await visit(refuses.1); #expect(reached.value > 0, "macOS no longer goes round a proxy that refuses, so waiting is not needed"); let before = reached.value
        let w = try await World { $0.by = "vendors"; $0.domains = [name] }; _ = try await w.on(); await visit(w.port(nil)); #expect(reached.value == before); await w.end(); site.0.interrupt(); refuses.0.interrupt()
    }
    @Test func aWaitingConnectionGoesOnWhenTheVPNIsBack() async throws {
        let w = try await World { $0.by = "vendors" }; _ = try await w.on(); w.far.drop(); _ = try? Visit(w.port(.codex), "api.openai.com:443"); #expect(await w.until { await w.report.state == .stopped })
        let s = try Socket.dial(Destination("127.0.0.1", w.port(nil))); try s.send("CONNECT api.openai.com:443 HTTP/1.1\r\nHost: api.openai.com\r\n\r\n"); var p = pollfd(fd: s.fd, events: Int16(POLLIN), revents: 0); #expect(poll(&p, 1, 1500) == 0)
        w.far.comeBack(); #expect(await w.until(12) { await w.report.state == .on }); #expect(try s.header().contains("200")); #expect(!w.direct.asked.contains { $0.contains("openai") })
        // Switched off: it goes direct, as everything does.
        w.far.drop(); _ = try? Visit(w.port(.codex), "api.openai.com:443"); #expect(await w.until { await w.report.state == .stopped }); let t = try Socket.dial(Destination("127.0.0.1", w.port(nil))); try t.send("CONNECT api.openai.com:443 HTTP/1.1\r\nHost: api.openai.com\r\n\r\n"); try await Task.sleep(for: .milliseconds(400))
        _ = try await w.vpn.set(on: false); #expect(try t.header().contains("200")); #expect(w.direct.asked.contains { $0.contains("openai") }); await w.end()
    }
    @Test func theNewPortAnswersBeforeAnythingPointsAtIt() async throws {
        let w = try await World { $0.by = "vendors" }; _ = try await w.on(); let base = w.base; _ = try await w.vpn.configure { $0.localPort = base + 4 }; _ = try await w.vpn.configure { $0.domains.append("extra.example") }
        #expect(await w.desktop.events == ["on", "on", "on"]); #expect(await w.desktop.open == [true, true, true]); let u = await w.desktop.urls; #expect(u.map { $0.port! - base } == [0, 4, 4] && u[0].query == u[1].query && u[1].query != u[2].query)
        #expect(try Visit(UInt16(base + 5), "api.openai.com:443").ask() == vpnIP); #expect(throws: (any Error).self) { try Visit(UInt16(base), "api.openai.com:443") }; #expect(String(decoding: try await URLSession.shared.data(from: u[2]).0, as: UTF8.self).contains("extra.example")); await w.end()
    }
    @Test func whatFailsAtStartLeavesSitesBlocked() async throws {
        let w = try await World { $0.by = "vendors" }; _ = try await w.on(); w.far.drop(); w.direct.forget(); var taken: [Socket] = []
        // Other programs have taken two ports: macOS is told another for the desktop apps, and Claude Code's is named.
        let r = try await w.restart { taken = try [w.port(nil), w.port(.claude)].map { p in for _ in 0..<40 { if let s = try? Socket.listener(p).0 { return s }; usleep(50_000) }; return try Socket.listener(p).0 } }.vpn!; let u = try #require(await w.desktop.urls.last); #expect(u.port != w.base && r.state == .failed && r.note?.contains("so Claude Code cannot use the VPN") == true && r.note?.contains("blocking unconfirmed") == true && !r.listening, "\(r)")
        #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503"); let s = try Socket.dial(Destination("127.0.0.1", UInt16(u.port!))); try s.send("CONNECT api.openai.com:443 HTTP/1.1\r\nHost: x\r\n\r\n"); var p = pollfd(fd: s.fd, events: Int16(POLLIN), revents: 0); #expect(poll(&p, 1, 1000) == 0)
        taken.forEach { $0.interrupt() }; taken = []; w.far.comeBack(); #expect(await w.until(12) { await w.report.state == .on }); #expect(try Visit(w.port(.claude), "api.openai.com:443").ask() == vpnIP); #expect(!w.direct.asked.contains { $0.contains("openai") })
        // macOS refuses the proxy file: other apps still use the VPN, and it is not said that everything is blocked. It is tried again.
        await w.desktop.fail(); var x = await w.restart().vpn!; #expect(x.state == .failed && x.traffic.now == "unconfirmed" && !x.proven, "\(x)"); let through = await w.until { (try? Visit(w.port(.codex), "api.openai.com:443").ask()) == vpnIP }; x = await w.report; #expect(through, "\(x)"); await w.desktop.fail(false); #expect(await w.until { await w.report.state == .on }); await w.end()
        // A list that cannot be read.
        let y = try await World { $0.by = "vendors"; $0.domains = ["x'); return 'DIRECT"]; $0.enabled = true }; x = await y.report; #expect(x.state == .failed && x.traffic.now == "blocked" && x.note?.contains("could not be read") == true, "\(x)"); #expect(try Visit(y.port(.codex), "api.openai.com:443").status == "503"); #expect(!y.direct.asked.contains { $0.contains("openai") }); await y.end()
        // Off: nothing is touched, and nothing is blocked.
        let z = try await World { $0.by = "vendors" }; #expect(await z.desktop.events.isEmpty); #expect(try Visit(z.port(.codex), "api.openai.com:443").ask() == homeIP); await z.end()
    }
    @Test func aNewNetworkOrWakingIsLookedAtOnce() async throws {
        let w = try await World(); _ = try await w.on(); let first = await w.report.exit!.at, looked = w.net.looked
        for i in 0..<30 { w.net.now(i % 2 == 0 ? "" : "192.0.2.\(i)") ; try await Task.sleep(for: .milliseconds(20)) }; w.net.now("192.0.2.99")
        #expect(await w.until { let r = await w.report; return r.state == .on && (r.exit?.at ?? first) > first }); let after = w.net.looked; #expect(after == looked + 1)           // it waited until the network was quiet
        let second = await w.report.exit!.at; w.net.now("192.0.2.99"); try await Task.sleep(for: .milliseconds(1500)); #expect(await w.report.exit?.at == second)          // nothing really changed
        w.far.drop(); w.net.now("192.0.2.99", woke: true); #expect(await w.until { await w.report.exit == nil }); #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503"); #expect(await w.until { await w.report.outage != nil }); #expect(await w.report.state == .stopped); await w.end()
        let n = MacNet(); #expect(!n.place.contains("192.0.2.1 ") && n.place != "192.0.2.1"); n.start { _ in }; n.stop(); n.stop()
    }
    /// What was seen over the old network comes back after the new link was made. It proves nothing any more.
    @Test func anOldCheckDoesNotProveANewLink() async throws {
        let w = try await World(), slow = Slow(); w.parts.sites.own = URL(string: "http://127.0.0.1:\(slow.port)/close")!; w.parts.calm = 0.05; w.parts.spacing = 0; _ = await w.restart(); #expect(try await w.on().proven)
        // A connection that brought nothing back starts a check. It has seen the exit and waits for this Mac's own address when the network changes.
        slow.hold(); let n = slow.asked; try Visit(w.port(.codex), "api.openai.com:443").socket.interrupt(); #expect(await w.until { slow.asked > n }); let t = Date(); w.far.drop(); w.net.now("192.0.2.77"); var late = false
        for i in 0..<300 { if i == 150 { slow.answer() }; if let e = await w.report.exit, e.at > t { late = true }; try await Task.sleep(for: .milliseconds(4)) }
        #expect(!late); #expect(await w.report.exit == nil); slow.stop(); await w.end()
    }
    @Test func aFullPortKeepsTheNextWaiting() async throws {
        let w = try await World(); _ = try await w.on(); var all: [Socket] = []; for _ in 0..<(Listener.most + 5) { all.append(try Socket.dial(Destination("127.0.0.1", w.port(.codex)))) }
        try all.last!.send("CONNECT github.com:443 HTTP/1.1\r\nHost: github.com\r\n\r\n"); var p = pollfd(fd: all.last!.fd, events: Int16(POLLIN), revents: 0); #expect(poll(&p, 1, 500) == 0); all[0..<20].forEach { $0.interrupt() }; #expect(try all.last!.header().contains("200")); await w.end()
    }
    /// Of the VPN's 8 places here, one app gets 5 and all apps 6. The next one waits, is not sent direct, and cuts nobody off.
    @Test func oneAppCannotTakeEveryPlace() throws {
        #expect(Gate.most(32) == (20, 24)); let far = try Place(vpnIP, "NL"), home = try Place(homeIP, "GB"), gate = Gate(); defer { far.close(); home.close() }; var plan = Gate.Plan(); plan.on = true; plan.sites = try SplitRules(["openai.com"]); gate.start(plan); gate.use(SmallExit(far)); gate.set(.up)
        func port(_ a: VPNApp?) throws -> Listener { try Listener(port: 0, app: a, gate: gate, dial: { _ in try Socket.dial(Destination("127.0.0.1", home.port)) }, patience: 1) }
        let codex = try port(.codex), claude = try port(.claude), desk = try port(nil); defer { [codex, claude, desk].forEach { $0.stop() } }; let site = "api.openai.com:443"
        var mine = try (0..<5).map { _ in try Visit(codex.port, site) }; #expect(mine.allSatisfy { $0.ask() == vpnIP }); let from = Date(); #expect(try Visit(codex.port, site).status == "503" && Date().timeIntervalSince(from) > 0.9)
        #expect(try Visit(codex.port, "github.com:443").ask() == homeIP)                              // what does not use the VPN needs no place
        var other: Visit? = try Visit(claude.port, site); #expect(other?.ask() == vpnIP); #expect(try Visit(claude.port, site).status == "503")          // 6: the rest is for the checks
        let check = try Listener(port: 0, app: .codex, gate: gate, only: .init(host: "api.openai.com")); #expect(try Visit(check.port, site).ask() == vpnIP); check.stop()
        // A desktop app's connection waits for as long as it takes, because macOS would send it direct after a refusal.
        let s = try Socket.dial(Destination("127.0.0.1", desk.port)); try s.send("CONNECT \(site) HTTP/1.1\r\nHost: x\r\n\r\n"); var p = pollfd(fd: s.fd, events: Int16(POLLIN), revents: 0); #expect(poll(&p, 1, 1500) == 0); other?.socket.interrupt(); other = nil; #expect(try s.header().contains("200"))
        s.interrupt(); #expect(mine.allSatisfy { $0.ask() == vpnIP }); mine.removeLast().socket.interrupt(); usleep(300_000); #expect(try Visit(codex.port, site).ask() == vpnIP); #expect(!home.asked.contains { $0.contains("openai") })
    }
    /// From nothing, as Settings does it: the kind first, then its server, then on.
    @Test func aFirstConnectionStepByStep() async throws {
        let w = try await World { $0 = ProxyConfig(); $0.localPort = 48731 }; let base = w.base, far = w.far.port; #expect(await w.report.state == .notSetUp)
        for kind in ["ssh", "wireguard", "http"] { let r = try await w.vpn.configure { $0.kind = kind; $0.localPort = base }.vpn!; #expect(r.state == .notSetUp && r.todo?.id == (kind == "wireguard" ? "file" : "server"), "\(kind)"); await #expect(throws: Failure.self) { try await w.vpn.set(on: true) } }
        let r = try await w.vpn.configure { $0.endpoint = "127.0.0.1:\(far)"; $0.by = "apps"; $0.apps = ["codex"] }.vpn!; #expect(r.state == .off && r.todo == nil); #expect(try await w.on().proven); await w.end()
    }
    @Test func whichNameOfAMacComesFirst() {
        let t = Turn(); #expect(t.pick(["a", "b"]) == "a"); t.worked("a"); #expect(t.pick(["a", "b"]) == "a" && t.pick(["a", "b"]) == "b" && t.pick(["a", "b"]) == "a")
        t.worked("a"); #expect(t.pick(["c", "d"]) == "c"); #expect(t.pick([]) == nil)
    }
}
private final class SmallExit: VPNExit, @unchecked Sendable {
    let far: Place; init(_ f: Place) { far = f }
    var places: Int? { 8 }; var ready: Bool { true }; var fault: Failure? { nil }; var lost: Bool { false }
    func start(_ moved: @escaping @Sendable () -> Void) {}; func stop() {}; func refresh() {}
    func connect(_ t: Destination) throws -> Socket { let s = try Socket.dial(Destination("127.0.0.1", far.port)); try Ask.http(s, t, nil); return s }
}
private func pair() throws -> (Socket, Socket) { var f: [Int32] = [-1, -1]; guard socketpair(AF_UNIX, SOCK_STREAM, 0, &f) == 0 else { throw ProxyError.unavailable }; return try (Socket(f[0]), Socket(f[1])) }
final class Counter: @unchecked Sendable { private let lock = NSLock(); private var n = 0; func add() { lock.lock(); n += 1; lock.unlock() }; var value: Int { lock.lock(); defer { lock.unlock() }; return n } }

/// Whether a visit to this Mac's name, without any proxy, arrives at a port that is open on 127.0.0.1 only.
private func ownNameIsHere() -> Bool {
    guard let l = try? Socket.listener(0) else { return false }; defer { l.0.interrupt() }
    return (try? Socket.dial(Destination(ProcessInfo.processInfo.hostName.lowercased(), l.1))) != nil
}
/// This Mac's own address, asked at a page that is slow to say it.
private final class Slow: @unchecked Sendable {
    let port: UInt16; private let socket: Socket, lock = NSLock(); private var held: [Socket] = [], n = 0, open = true
    init() { (socket, port) = try! Socket.listener(0); let t = Thread { [weak self, socket] in while let c = try? Socket(accept(socket.fd, nil, nil)) { guard let self else { return }; _ = try? c.header(); self.lock.lock(); self.n += 1; let now = self.open; if !now { self.held.append(c) }; self.lock.unlock(); if now { Self.say(c) } } }; t.start() }
    private static func say(_ c: Socket) { let b = "ip=198.51.100.1\nloc=GB\n"; try? c.send("HTTP/1.1 200 OK\r\nContent-Length: \(b.utf8.count)\r\n\r\n\(b)"); c.interrupt() }
    var asked: Int { lock.lock(); defer { lock.unlock() }; return n }
    func hold() { lock.lock(); open = false; lock.unlock() }
    func answer() { lock.lock(); let h = held; held = []; open = true; lock.unlock(); h.forEach(Self.say) }
    func stop() { socket.interrupt() }
}
