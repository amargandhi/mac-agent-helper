import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// Tailscale as a test says it is, and how often it was asked.
final class FakeTailnet: TailnetReading, @unchecked Sendable {
    private let lock = NSLock(); private var _state = Tailnet.State.on, _nodes: [TailNode] = [], _asked = 0
    var state: Tailnet.State { get { lock.withLock { _state } } set { lock.withLock { _state = newValue } } }
    var nodes: [TailNode] { get { lock.withLock { _nodes } } set { lock.withLock { _nodes = newValue } } }
    var asked: Int { lock.withLock { _asked } }
    func read() async -> TailReading { lock.withLock { _asked += 1 }; return .init(tailnet: .init(state, kind: .app, copies: 1, node: "nPro"), nodes: state == .on ? nodes : []) }
    static func node(_ id: String, _ name: String, _ address: String, online: Bool = true, isMac: Bool = true, isOwn: Bool = true, direct: String? = nil) -> TailNode { .init(id: id, name: name, address: address, online: online, isMac: isMac, isOwn: isOwn, direct: direct) }
}

@Suite struct TailscaleCommandTests {
    /// A made-up command in a folder of its own, that keeps what it was asked.
    private func place(_ dir: URL, _ name: String, _ script: String, app: String? = nil, service: String? = nil) throws -> TailscaleCommand.Place {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); let u = dir.appending(path: name)
        try Data("#!/bin/sh\necho \"$TAILSCALE_BE_CLI $*\" >> '\(dir.path)/\(name).asked'\n\(script)\n".utf8).write(to: u); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        return .init(tool: u.path, kind: app == nil ? .brew : .app, app: app, service: service)
    }
    private static let on = #"""
    cat <<'J'
    {"Version":"1.98","BackendState":"Running","Self":{"ID":"nMe1CNTRL","HostName":"pro","OS":"macOS","UserID":7,"TailscaleIPs":["100.64.0.1","fd7a:115c:a1e0::1"],"Online":true},
     "User":{"7":{"LoginName":"someone@example.com"}},
     "Peer":{"k1":{"ID":"nMini","HostName":"mini","OS":"macOS","UserID":7,"TailscaleIPs":["fd7a:115c:a1e0::2","100.64.0.2"],"CurAddr":"192.168.1.9:41641","Online":true},
             "k2":{"ID":"nSix","HostName":"six","OS":"macOS","UserID":8,"TailscaleIPs":["fd7a:115c:a1e0::3"],"CurAddr":"","Online":false},
             "k3":{"ID":"nOdd","HostName":"odd","OS":"macOS","UserID":7,"TailscaleIPs":["93.184.216.34"],"Online":true},
             "k4":{"ID":"-oProxyCommand=x","HostName":"bad","OS":"macOS","UserID":7,"TailscaleIPs":["100.64.0.9"],"Online":true}}}
    J
    """#
    private func temp() -> URL { FileManager.default.temporaryDirectory.appending(path: "tail-\(UUID().uuidString)") }

    @Test func readsWhoIsThereAndKeepsNoPerson() async throws {
        let d = temp(); defer { try? FileManager.default.removeItem(at: d) }
        let r = await TailscaleCommand(places: [try place(d, "app", Self.on, app: "/x/Tailscale.app")], limit: 60).read()
        #expect(r.tailnet.state == .on && r.tailnet.node == "nMe1CNTRL" && r.tailnet.copies == 1 && r.tailnet.app == "/x/Tailscale.app")
        #expect(r.nodes == [.init(id: "nMini", name: "mini", address: "100.64.0.2", online: true, isMac: true, isOwn: true, direct: "192.168.1.9"), .init(id: "nSix", name: "six", address: "fd7a:115c:a1e0::3", online: false, isMac: true, isOwn: false, direct: nil)])
        #expect(!"\(r)".contains("example.com"))
        #expect(try String(contentsOf: d.appending(path: "app.asked"), encoding: .utf8) == "1 status --json\n")       // and nothing else was ever asked of it
    }
    @Test func aSecondCopyIsCountedOnlyWhileItRuns() async throws {
        let d = temp(); defer { try? FileManager.default.removeItem(at: d) }; let sock = d.appending(path: "sock").path
        let out = #"echo '{"BackendState":"NeedsLogin","Self":{"ID":""}}'"#
        let app = try place(d, "app", out, app: "/x/Tailscale.app"), brew = try place(d, "brew", out, service: sock)
        let one = await TailscaleCommand(places: [app, brew], limit: 60).read().tailnet; #expect(one.state == .signedOut && one.copies == 1 && one.kind == .app)
        FileManager.default.createFile(atPath: sock, contents: nil)
        let two = await TailscaleCommand(places: [app, brew], limit: 60).read().tailnet; #expect(two.state == .signedOut && two.copies == 2)
        // The one that is on counts, whichever it is.
        let on = try place(d, "on", Self.on, service: sock); let best = await TailscaleCommand(places: [app, on], limit: 60).read().tailnet; #expect(best.state == .on && best.kind == .brew && best.app == "/x/Tailscale.app")
    }
    @Test func whatItCannotSayIsUnknownOrOff() async throws {
        let d = temp(); defer { try? FileManager.default.removeItem(at: d) }
        func state(_ s: String, limit: Double = 60) async throws -> Tailnet.State { await TailscaleCommand(places: [try place(d, "t\(UUID().uuidString.prefix(6))", s)], limit: limit).read().tailnet.state }
        #expect(await TailscaleCommand(places: [.init(tool: d.path + "/none", kind: .app, app: nil, service: nil)]).read().tailnet.state == .absent)
        #expect(try await state("echo 'failed to connect to local Tailscale service; is Tailscale running?' >&2; exit 1") == .off)
        #expect(try await state(#"echo '{"BackendState":"Stopped"}'"#) == .off); #expect(try await state(#"echo '{"BackendState":"NeedsMachineAuth"}'"#) == .waiting)
        #expect(try await state(#"echo '{"BackendState":"Later"}'"#) == .unknown); #expect(try await state("echo nonsense") == .unknown); #expect(try await state("exec sleep 30", limit: 0.5) == .unknown)
    }
    @Test func theSameIdentityIsCheckedOnEveryWay() throws {
        #expect(TailWay.alias("hostname 192.168.1.9\nport 22\nhostkeyalias mini.local\n") == "mini.local")
        #expect(TailWay.alias("hostname Mini.local\nport 22\n") == "mini.local"); #expect(TailWay.alias("hostname mini.local\nport 2222\n") == "[mini.local]:2222"); #expect(TailWay.alias("") == nil)
        let w = try #require(TailWay(address: "100.64.0.2", over: "mini")); #expect(TailWay(w.host) == w && !Quote.isPlainHost(w.host))
        let o = w.options(alias: "mini.local"); #expect(o.contains("HostKeyAlias=mini.local") && o.contains("StrictHostKeyChecking=yes") && o.contains("HostName=100.64.0.2"))
        for bad in ["192.168.1.2", "100.128.0.1", "100.63.1.1", "8.8.8.8", "-oX", "", "fe80::1", "100.64.0.2/x"] { #expect(TailWay(address: bad, over: "mini") == nil, "\(bad)") }
        #expect(TailWay(address: "100.64.0.2", over: "-x") == nil && TailWay("mini") == nil && TailWay("tailscale/100.64.0.2") == nil)
    }
}

/// Every reading starts a program, so one of "on" holds while nobody needs the list and this Mac's own address on the tailnet stays as it was.
@Suite struct TailnetStillTests {
    private final class Own: @unchecked Sendable { private let lock = NSLock(); private var a = ["utun4 100.64.0.1"]; var now: [String] { get { lock.withLock { a } } set { lock.withLock { a = newValue } } } }
    @Test func aReadingHoldsUntilItsAddressChanges() async throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "still-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        let t = FakeTailnet(), own = Own(), b = TailnetBook(t, db: try Database(path: d.appending(path: "db").path)) { own.now }
        _ = await b.reading(); await b.age(by: 100); _ = await b.reading(still: true); #expect(t.asked == 1)
        _ = await b.reading(); #expect(t.asked == 2)                                                       // somebody needs it
        await b.age(by: 100); _ = await b.reading(fresh: true, still: true); #expect(t.asked == 3)
        await b.age(by: 300); _ = await b.reading(still: true); #expect(t.asked == 4)                     // five minutes are over
        t.state = .signedOut; own.now = []; await b.age(by: 100); #expect(await b.reading(still: true).tailnet.state == .signedOut); #expect(t.asked == 5)
        t.state = .on; own.now = ["utun4 100.64.0.1"]; await b.age(by: 100); #expect(await b.reading(still: true).tailnet.state == .on); #expect(t.asked == 6)      // only "on" holds
    }
    /// A Mac that is signed out has two copies to ask, and both say the same all day.
    @Test(arguments: [Tailnet.State.signedOut, .off]) func aMacWithoutATailnetIsAskedOnceAnHour(_ state: Tailnet.State) async throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "away-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        let t = FakeTailnet(), own = Own(), b = TailnetBook(t, db: try Database(path: d.appending(path: "db").path)) { own.now }
        t.state = state; own.now = []
        for i in 0..<1440 { #expect(await b.reading(still: i % 3 == 0).tailnet.state == state); await b.age(by: 60) }          // a day of beats, also while another Mac is away
        #expect((23...25).contains(t.asked), "\(t.asked)")
        await b.age(by: 0); _ = await b.reading(); let was = t.asked
        _ = await b.reading(fresh: true); #expect(t.asked == was + 1, "a question for now is always asked")
        await b.age(by: 61); own.now = ["utun4 100.64.0.1"]; t.state = .on
        #expect(await b.reading(still: true).tailnet.state == .on); #expect(t.asked == was + 2, "an address that appears is seen on the next beat")
        t.state = .unknown; await b.age(by: 300); own.now = []; _ = await b.reading(still: true); await b.age(by: 61); _ = await b.reading(still: true); #expect(t.asked == was + 4, "not knowing is never kept")
    }
    @Test func ownAddressesAreOnlyThoseOnATailnet() { for a in TailnetBook.ownAddresses() { #expect(a.split(separator: " ").last.map { TailWay.isTailnet(String($0)) } == true) } }
    @Test func binaryTailnetFilterMatchesStringBoundariesAndHostInterfaces() throws {
        let cases: [(String, Bool)] = [
            ("100.63.255.255", false), ("100.64.0.0", true), ("100.64.0.1", true), ("100.127.255.255", true), ("100.128.0.0", false),
            ("127.0.0.1", false), ("192.0.2.1", false),
            ("fd7a:115c:a1df:ffff::1", false), ("fd7a:115c:a1e0::1", true), ("fd7a:115c:a1e0:ffff::ffff", true), ("fd7a:115c:a1e1::1", false),
            ("fe80::1", false), ("::1", false),
        ]
        for (ip, want) in cases {
            #expect(TailWay.isTailnet(ip) == want, "\(ip)")
            var v4 = in_addr(), v6 = in6_addr()
            if inet_pton(AF_INET, ip, &v4) == 1 { #expect(TailWay.isTailnet(v4) == want, "v4 \(ip)") }
            else { #expect(inet_pton(AF_INET6, ip, &v6) == 1 && TailWay.isTailnet(v6) == want, "v6 \(ip)") }
        }
        // Must match the slower getnameinfo reference output on this Mac's live interfaces.
        var first: UnsafeMutablePointer<ifaddrs>?; try #require(getifaddrs(&first) == 0); defer { freeifaddrs(first) }
        var expected: Set<String> = [], text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        for i in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let i, let a = i.pointee.ifa_addr, [AF_INET, AF_INET6].contains(Int32(a.pointee.sa_family)),
                  getnameinfo(a, socklen_t(a.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let s = String(cString: text); if TailWay.isTailnet(s) { expected.insert(String(cString: i.pointee.ifa_name) + " " + s) }
        }
        #expect(TailnetBook.ownAddresses() == expected.sorted())
    }
}

@Suite struct TailscaleRouteTests {
    private let me = Caller(agent: "t", pid: 1), far = TailWay(address: "100.64.0.2", over: "mini-lan")!.host
    private func bench(_ t: FakeTailnet, lead: Double = 60) async throws -> Bench {
        let b = try await Bench(library: false, on: false, lead: lead, tailscale: t); b.link.add(far, b.peerHome)
        var s = MacSnapshot(id: "mini", title: "Mini"); s.tailnet = Tailnet(.on, node: "nMini"); try b.installAgentbar(.init(req: "r", text: "ok", data: Wire.value(s))); return b
    }
    private func ask(_ b: Bench) async -> MacSnapshot? { await b.engine.snapshots(live: true, deadline: Bench.answer).first }

    @Test func noAlternativeWithoutAHomeName() async throws {
        let t = FakeTailnet(); t.nodes = [FakeTailnet.node("nMini", "mini", "100.64.0.2")]
        let b = try await Bench(library: false, on: false, tailscale: t); defer { b.done() }
        try await b.context.config.update { $0.peers[0].hosts = [] }
        let snapshot = await ask(b)
        #expect(snapshot?.id == "mini" && snapshot?.state != .live && b.link.opened.isEmpty)
    }

    @Test func homeFirstThenTailscaleThenLastKnown() async throws {
        let t = FakeTailnet(); t.nodes = [FakeTailnet.node("nMini", "whatever", "100.64.0.2")]; let b = try await bench(t); defer { b.done() }
        #expect(await ask(b)?.way?.kind == .home); #expect(b.link.opened == ["mini-lan"])       // at home Tailscale is not touched, and that Mac has said which node it is
        b.link.kill("mini-lan"); b.link.kill("mini-vpn"); await b.engine.moved()
        let away = await ask(b); #expect(away?.state == .live && away?.way?.kind == .tailscale); #expect(b.link.opened == ["mini-lan", "mini-lan", "mini-vpn", far])
        b.link.kill(far); await b.engine.moved(); let gone = await ask(b); #expect(gone?.state == .lastKnown && gone?.way == nil && gone?.title == "Mini")
        // Back at home: the first try is at home again.
        for h in ["mini-lan", "mini-vpn", far] { b.link.revive(h) }; await b.engine.moved(); #expect(await ask(b)?.way?.kind == .home)
    }
    @Test func aMacThatTailscaleSaysIsAwayIsNotTried() async throws {
        let t = FakeTailnet(); t.nodes = [FakeTailnet.node("nMini", "mini", "100.64.0.2")]; let b = try await bench(t); defer { b.done() }; _ = await ask(b)
        t.nodes[0].online = false; b.link.kill("mini-lan"); b.link.kill("mini-vpn"); await b.engine.moved(); #expect(await ask(b)?.state == .lastKnown); #expect(!b.link.opened.contains(far))
        // No storm: until its pause is over it is left alone. When Tailscale has it on again, it is asked at once.
        let n = b.link.opened.count; for _ in 0..<5 { _ = await ask(b) }; #expect(b.link.opened.count == n)
        _ = await b.engine.tailnet(fresh: true); t.nodes[0].online = true; _ = await b.engine.tailnet(fresh: true); #expect(await ask(b)?.way?.kind == .tailscale)
        #expect(b.link.opened.filter { $0 == far }.count == 1)
    }
    @Test func anUnknownNodeIsFoundButAnotherMacNeverTaken() async throws {
        let t = FakeTailnet(); let b = try await bench(t); defer { b.done() }; let wrong = TailWay(address: "100.64.0.5", over: "mini-lan")!.host, other = b.root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true); b.link.add(wrong, other); b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        // The one with the right name is another Mac. Phones, servers and other people's Macs are never tried.
        t.nodes = [FakeTailnet.node("nOther", "mini", "100.64.0.5"), FakeTailnet.node("nPhone", "phone", "100.64.0.6", isMac: false), FakeTailnet.node("nFriend", "friend", "100.64.0.7", isOwn: false), FakeTailnet.node("nMini", "x", "100.64.0.2")]
        let a = try await b.engine.call(peer: "mini", verb: "vpn", args: [:], caller: me, timeout: Bench.answer); #expect(a.text == "ok")
        #expect(b.link.opened == ["mini-lan", "mini-vpn", wrong, far]); #expect(b.read(other.appending(path: "asked")) == nil)
        // Known from now on, also by the next start of the helper.
        #expect(try await b.context.db.get("tailnet.nodes")?.contains("nMini") == true); await b.engine.moved(); _ = await ask(b); #expect(b.link.opened.filter { $0 == wrong }.count == 1)
    }
    @Test func aSlowHomeDoesNotHoldItUp() async throws {
        let t = FakeTailnet(); t.nodes = [FakeTailnet.node("nMini", "mini", "100.64.0.2")]; let b = try await bench(t, lead: 0.2); defer { b.done() }; _ = await ask(b)
        b.link.hangingHost = "mini-lan"; await b.engine.moved(); let began = ContinuousClock.now; #expect(await ask(b)?.way?.kind == .tailscale); let took = ContinuousClock.now - began
        #expect(b.link.opened.contains(far) && !b.link.opened.contains("mini-vpn"), "\(took)")
    }
    /// Home answers and waits for its key to be approved: Tailscale would only ask for the same key again.
    @Test func aKeyIsNeverAskedForTwice() async throws {
        let t = FakeTailnet(); t.nodes = [FakeTailnet.node("nMini", "mini", "100.64.0.2")]; let b = try await bench(t, lead: 0.05); defer { b.done() }; b.link.answering = ["mini-lan"]; b.link.openDelay = 1
        #expect(await ask(b)?.way?.kind == .home); #expect(b.link.opened == ["mini-lan"])
    }
    @Test func aNodeThatHasGoneDoesNotStartAStorm() async throws {
        let t = FakeTailnet(); t.nodes = [FakeTailnet.node("nMini", "mini", "100.64.0.2")]; let b = try await bench(t); defer { b.done() }; _ = await ask(b)
        let other = TailWay(address: "100.64.0.5", over: "mini-lan")!.host; t.nodes = [FakeTailnet.node("nOther", "mini", "100.64.0.5")]; b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        for _ in 0..<4 { await b.engine.moved(); _ = await ask(b) }; #expect(b.link.opened.filter { $0 == other }.count == 1)
    }
    @Test func offOrSignedOutChangesNothing() async throws {
        for s in [Tailnet.State.absent, .off, .signedOut, .waiting, .unknown] {
            let t = FakeTailnet(); t.state = s; t.nodes = [FakeTailnet.node("nMini", "mini", "100.64.0.2")]; let b = try await bench(t); defer { b.done() }; b.link.kill("mini-lan"); b.link.kill("mini-vpn")
            #expect(await ask(b)?.state == .unknown); #expect(!b.link.opened.contains(far)); #expect(await b.engine.tailnet(fresh: false)?.state == s)
        }
    }
    @Test func atMostOneQuestionAMinute() async throws {
        let t = FakeTailnet(); let b = try await bench(t); defer { b.done() }; for _ in 0..<20 { _ = await b.engine.tailnet(fresh: false) }; #expect(t.asked == 1)
        _ = await b.engine.tailnet(fresh: true); #expect(t.asked == 2)
    }
}
