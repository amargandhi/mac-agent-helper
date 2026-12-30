import Foundation
import Testing
import HelperCore
@testable import SyncKit

struct BestWayTests {
    private let lan = OwnPort(name: "en1", kind: .ethernet, addresses: ["10.0.1.1/24"])
    private let air = OwnPort(name: "en0", kind: .wifi, addresses: ["10.0.2.1/24"])
    private let cable = OwnPort(name: "bridge0", kind: .thunderbolt, addresses: ["10.4.0.1/24", "fe80::1"])
    private let found = "thunderbolt/10.4.0.2/mini-lan"
    private func way(_ p: OwnPort) -> WayPort { .init(name: p.name, kind: p.kind, isDirect: true) }
    private func ports() -> FakePorts {
        let p = FakePorts(); p.own = [lan, air, cable]
        p.map = ["mini-lan": way(lan), "mini-wifi": way(air), "mini-cable": way(cable), found: way(cable),
                 "mini-router": .init(name: lan.name, kind: .ethernet, isDirect: false), "mini-vpn": .init(name: "utun3", kind: .unknown, isDirect: true)]
        return p
    }
    private func bench(_ p: PortReading, _ hosts: [String] = ["mini-lan", "mini-cable"]) async throws -> Bench {
        let b = try await Bench(library: false, on: false, ports: p)
        try await b.context.config.update { $0.peers[0].hosts = hosts }
        for h in hosts { b.link.add(h, b.peerHome) }
        try b.installAgentbar(.init(req: "r", text: "ok")); return b
    }
    private func ask(_ b: Bench, _ verb: String = "show") async throws -> Answer {
        try await b.engine.call(peer: "mini", verb: verb, args: [:], caller: Caller(agent: "t", pid: 1), timeout: Bench.answer)
    }
    private func until(_ ready: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(Bench.answer / 2)
        while ContinuousClock.now < end { if await ready() { return }; try await Task.sleep(for: .milliseconds(20)) }
        try #require(await ready(), "The change did not arrive")
    }

    @Test func theFirstQuestionTakesTheCable() async throws {
        let b = try await bench(ports()); defer { b.done() }
        #expect(try await ask(b).text == "ok"); #expect(b.link.opened == ["mini-cable"] && b.link.askedHosts == ["mini-cable"])
    }
    @Test func theListBreaksTiesAndStandsAsItIsWithoutPorts() async throws {
        let hosts = ["mini-vpn", "mini-router", "mini-wifi", "mini-second", "mini-lan", "mini-cable"], p = ports()
        p.map["mini-second"] = way(lan)
        let b = try await bench(p, hosts); defer { b.done() }
        let peer = try await b.engine.peer("mini")
        #expect(await b.engine.order(peer).map(\.host) == ["mini-cable", "mini-second", "mini-lan", "mini-wifi", "mini-router", "mini-vpn"])
        let plain = try await bench(NoPorts(), hosts); defer { plain.done() }
        #expect(await plain.engine.order(peer).map(\.host) == hosts)
    }
    @Test func oneNameWithoutACableNeedsNoLookAtItsPort() async throws {
        let p = ports(); p.own = [lan, air]; let b = try await bench(p, ["mini-lan"]); defer { b.done() }
        #expect(try await ask(b).text == "ok"); try await until { await b.engine.book.looking["mini"] == nil }
        #expect(p.asked == 0)
    }
    @Test func aBridgeWithItsAddressButNoCableDoesNotComeFirst() async throws {
        let p = ports(); p.own = [lan, air]; let b = try await bench(p, ["mini-cable", "mini-lan"]); defer { b.done() }
        #expect(try await ask(b).text == "ok"); #expect(b.link.opened == ["mini-lan"])
    }
    @Test(arguments: ["show", "hold"])
    func onlyAReadIsAskedAgainWhenTheCableComesOut(_ verb: String) async throws {
        let p = ports(), b = try await bench(p); defer { b.done() }
        b.link.waitForClose = "mini-cable"
        let question = Task { try await ask(b, verb) }; defer { question.cancel() }
        try await until { b.link.askedHosts.isEmpty == false }
        try #require(b.link.askedHosts == ["mini-cable"])
        b.link.kill("mini-cable"); p.own = [lan, air]; p.changed()
        try await until { await b.engine.routes["mini"]?.host == "mini-lan" && b.link.closedHosts.contains("mini-cable") }
        if verb == "show" {
            let a = try await question.value
            #expect(a.error == nil && a.text == "ok"); #expect(b.link.askedHosts == ["mini-cable", "mini-lan"])
        } else {
            let e = await #expect(throws: Failure.self) { try await question.value }
            #expect(e?.code == .unconfirmed); #expect(b.link.askedHosts == ["mini-cable"])
        }
        #expect(b.link.closedHosts == ["mini-cable"])
    }
    @Test func losingWiFiFirstDoesNotHideTheCableComingOut() async throws {
        let p = ports(), b = try await bench(p); defer { b.done() }
        _ = try await ask(b); try await until { await b.engine.book.looking["mini"] == nil }
        p.own = [lan, cable]; await b.engine.portsChanged()
        try #require(await b.engine.routes["mini"]?.host == "mini-cable")
        b.link.kill("mini-cable"); p.own = [lan]; await b.engine.portsChanged()
        try #require(await b.engine.routes["mini"]?.host != "mini-cable")
        try await until { await b.engine.routes["mini"]?.host == "mini-lan" }
        #expect(try await ask(b).text == "ok")
    }
    @Test func aCablePutInTakesOverWithoutAFailedQuestion() async throws {
        let p = ports(); p.own = [lan, air]; let b = try await bench(p); defer { b.done() }
        b.link.answering = ["mini-cable"]
        #expect(try await ask(b).text == "ok"); try await until { await b.engine.book.looking["mini"] == nil }
        try #require(await b.engine.routes["mini"]?.host == "mini-lan")
        p.own.append(cable); p.changed()
        try await until { await b.engine.routes["mini"]?.host == "mini-cable" }
        #expect(try await ask(b).text == "ok"); #expect(b.link.askedHosts == ["mini-lan", "mini-cable"])
    }

    @Test(arguments: ["same Mac", "another Mac", "open failed", "no answer"])
    func aCableOutsideTheListMustLeadToTheSameMac(_ reply: String) async throws {
        let p = ports(); p.own = [lan, OwnPort(name: cable.name, kind: .thunderbolt, addresses: ["10.4.0.1/24"])]
        let b = try await bench(p, ["mini-lan"]); defer { b.done() }
        b.link.beforeRun = { h, c in
            guard c.last == CableWay.ask else { return nil }
            #expect(h == "mini-lan"); return .init(status: 0, out: "CABLE 10.4.0.2 fe80::2\n", err: "", timedOut: false)
        }
        if reply != "no answer" { b.link.answering = [found] }
        if reply == "same Mac" { b.link.add(found, b.peerHome) }
        if reply == "another Mac" { b.link.add(found, b.home) }
        let first = try await ask(b)
        try await until { await b.engine.book.looking["mini"] == nil }
        #expect(b.link.checkedHosts.contains(found)); #expect(b.link.opened.contains(found) == (reply != "no answer"))
        let same = reply == "same Mac", used = same ? found : "mini-lan"
        #expect(await b.engine.routes["mini"]?.host == used)
        let next = try await ask(b)
        for a in [first, next] { #expect(a.error == nil && a.text == "ok" && a.next.isEmpty) }
        #expect(b.link.askedHosts == ["mini-lan", used]); #expect(await b.engine.silence(of: "mini") == nil)
        #expect(await b.engine.routes(to: "mini", now: false) == [MacRoute(same ? .thunderbolt : .ethernet, inUse: true, found: same)])
    }
    @Test func tailscaleComesLastAndHomeWorksAgainAfterAMove() async throws {
        let p = ports(); p.own = [lan, air]
        p.map["mini-tail"] = WayPort(name: "utun4", kind: .unknown, isDirect: true, isTailnet: true)
        let b = try await bench(p, ["mini-tail", "mini-wifi", "mini-lan"]); defer { b.done() }
        b.link.kill("mini-lan"); b.link.kill("mini-wifi")
        #expect(try await ask(b).text == "ok"); #expect(b.link.opened == ["mini-lan", "mini-wifi", "mini-tail"])
        #expect(await b.engine.routes(to: "mini", now: false) == [MacRoute(.tailscale, inUse: true)])
        try await until { await b.engine.book.looking["mini"] == nil }
        b.link.revive("mini-lan"); await b.engine.moved()
        #expect(try await ask(b).text == "ok"); #expect(b.link.askedHosts == ["mini-tail", "mini-lan"])
        #expect(await b.engine.routes(to: "mini", now: false) == [MacRoute(.ethernet, inUse: true)])
    }
    @Test func onlyOtherWaysThatAnswerAreNamedInOrder() async throws {
        let b = try await bench(ports(), ["mini-wifi", "mini-lan", "mini-cable"]); defer { b.done() }
        b.link.answering = ["mini-wifi"]
        #expect(await b.engine.routes(to: "mini", now: true) == [MacRoute(.thunderbolt, inUse: true), MacRoute(.wifi)])
        #expect(b.link.opened == ["mini-cable"])
        b.link.answering.insert("mini-lan")
        #expect(await b.engine.routes(to: "mini", now: false) == [MacRoute(.thunderbolt, inUse: true), MacRoute(.ethernet), MacRoute(.wifi)])
    }
    @Test func aTestOverEthernetLeavesTheCableInUse() async throws {
        let b = try await bench(ports()); defer { b.done() }; b.link.answering = ["mini-lan"]
        b.link.beforeRun = { h, c in
            guard c.last == FarPort.ask else { return nil }
            #expect(h == "mini-lan"); return .init(status: 0, out: "PORT en1\nNAME Ethernet\n", err: "", timedOut: false)
        }
        _ = try await ask(b)
        let result = try await b.engine.linkSpeed(peer: "mini", over: .ethernet, bytes: 2 * 1_048_576, seconds: 30)
        #expect(result.figures.usedBytes > 0 && result.there == .ethernet)
        #expect(b.link.streamedHosts == ["mini-lan", "mini-lan", "mini-lan"])
        #expect(await b.engine.routes["mini"]?.host == "mini-cable")
    }
    @Test func aMissingWayStreamsNothing() async throws {
        let b = try await bench(ports()); defer { b.done() }
        let e = await #expect(throws: Failure.self) { try await b.engine.linkSpeed(peer: "mini", over: .wifi, bytes: 1_048_576, seconds: 30) }
        #expect(e?.code == .notMet); #expect(b.link.streamed.isEmpty && b.link.lanes.isEmpty)
    }

    @Test func onlyTheOtherEndOfThisCableIsTried() {
        func ways(_ s: String) -> [String] { CableWay.ways(s, own: [lan, air, cable], over: "mini-lan").map(\.address) }
        #expect(ways("CABLE fe80::1 fe80::2 10.4.0.1 10.8.0.2 10.0.1.2 10.4.0.2") == ["10.4.0.2", "fe80::2%bridge0"])
        #expect(ways("CABLE 10.4.0.2 10.4.0.3 10.4.0.4 10.4.0.5 10.4.0.6 fe80::2") == ["10.4.0.2", "10.4.0.3", "10.4.0.4", "10.4.0.5"])
        for bad in ["203.0.113.2", "10.4.0.2; rm", "-oProxyCommand=x", "fe80::2%en1", "10.4.0." + String(repeating: "2", count: 500)] {
            #expect(ways("CABLE " + bad).isEmpty, "\(bad)"); #expect(CableWay.isCable(bad) == (bad == "fe80::2%en1"), "a port may stand behind it, but only this Mac puts it there")
        }
        #expect(ways("NAME 10.4.0.2").isEmpty)
    }
    @Test func theCableKeepsTheIdentityOfTheNameOnTheList() throws {
        #expect(CableWay.isCable("10.4.0.2") && CableWay.isCable("fe80::2%bridge0"))
        #expect(CableWay.isCable("fe80::2") == false && CableWay.isCable("fe80::2%utun4") == false)
        let w = try #require(CableWay(address: "fe80::2%bridge0", over: "mini-lan"))
        #expect(w.host == "thunderbolt/fe80::2%bridge0/mini-lan" && CableWay(w.host) == w)
        #expect(CableWay(found)?.address == "10.4.0.2" && CableWay(found)?.over == "mini-lan")
        for bad in ["mini-lan", "thunderbolt/10.4.0.2", found + "/more", "thunderbolt/10.4.0.2/-oProxyCommand=x"] { #expect(CableWay(bad) == nil) }
        let o = w.options(alias: "mini-local")
        #expect(o.contains("StrictHostKeyChecking=yes") && o.contains("HostKeyAlias=mini-local"))
        #expect(o.contains("UpdateHostKeys=no") && o.contains("HostName=fe80::2%%bridge0"))
    }
    @Test func aProxyDoesNotGiveADirectAddress() throws {
        let base = "hostname 10.0.1.2\nport 2222\n"
        let a = try #require(SSHAddress(base + "proxyjump none\nproxycommand none\n"))
        #expect(a.host == "10.0.1.2" && a.port == "2222" && SSHAddress(base) == a)
        #expect(SSHAddress(base + "proxyjump mini-lan") == nil && SSHAddress(base + "proxycommand x") == nil)
    }
    @Test func aRouterAndAnUnknownWayComeBeforeATunnel() {
        let p = ports().map
        #expect(["mini-cable", "mini-lan", "mini-wifi", "mini-router", "mini-unknown", "mini-vpn"].map { WayPort.rank(p[$0]) } == [0, 1, 2, 3, 3, 4])
        #expect(WayPort.rank(.init(name: "en3", kind: .ethernet, isDirect: true, isTailnet: true)) == 4)
    }
    @Test func theOtherMacNamesItsPort() {
        #expect(FarPort.kind("PORT bridge0\nNAME Thunderbolt Bridge") == .thunderbolt)
        #expect(FarPort.kind("PORT en0\nNAME Wi-Fi") == .wifi && FarPort.kind("PORT en0\nNAME AirPort\nTYPE WiFi") == .wifi)
        #expect(FarPort.kind("PORT en1\nNAME Ethernet") == .ethernet)
        #expect(FarPort.kind("PORT en2\nNAME Thunderbolt Ethernet Slot 1") == .ethernet)
        #expect(FarPort.kind("") == nil)
    }
    @Test func bothQuestionsRunInTheMacsShell() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["HOME": dir.path, "AGENTHELPER_HOME": dir.path, "SSH_CONNECTION": "127.0.0.1 1 127.0.0.1 22"]
        let cables = await Shell.run("/bin/sh", ["-c", CableWay.ask], env: env, cwd: dir.path, timeout: Bench.answer)
        let port = await Shell.run("/bin/sh", ["-c", FarPort.ask], env: env, cwd: dir.path, timeout: Bench.answer)
        #expect(cables.ok && port.ok); #expect(port.out.split(separator: "\n").contains("PORT lo0"))
    }
    @Test func theWayToThisMacIsLoopback() {
        #expect(SystemPorts.look("127.0.0.1", "22")?.name == "lo0")
        _ = SystemPorts().now()
    }
}
