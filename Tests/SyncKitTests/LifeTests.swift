import Foundation
import Testing
import HelperCore
@testable import SyncKit

struct LifeTests {
    private func word(_ b: Bench) -> LifeWord { LifeWord(n: 42, state: .asleep, because: .lid, uuid: FakeLink.uuid(b.home)) }
    private func asked(_ b: Bench) throws -> [Request] {
        try (b.read(b.peerHome.appending(path: "asked")) ?? "").split(separator: "\n").map { try Wire.decoder().decode(Request.self, from: Data($0.utf8)) }
    }
    private func ready() async throws -> Bench {
        let b = try await Bench(on: false)
        try b.installAgentbar(Answer(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        return b
    }

    @Test func wordsOnTheWire() throws {
        let w = LifeWord(n: 9_007_199_254_740_991, state: .signedOut, because: .logout, uuid: "00000000-0000-4000-8000-000000000001")
        let args: [String: JSONValue] = ["n": .number(Double(w.n)), "life": "signed_out", "because": "logout", "uuid": .string(w.uuid)]
        #expect(w.args == args)
        #expect(LifeWord(args) == w)
        var a = args; a["because"] = nil
        #expect(LifeWord(a) == LifeWord(n: w.n, state: .signedOut, uuid: w.uuid))
        for key in ["n", "life", "uuid"] {
            var bad = args; bad[key] = nil; #expect(LifeWord(bad) == nil)
            bad[key] = .bool(true); #expect(LifeWord(bad) == nil)
        }
        a["n"] = 1.5; #expect(LifeWord(a) == nil)
        a["n"] = .number(9_007_199_254_740_992); #expect(LifeWord(a) == nil)
        a["n"] = 2; a["life"] = "later"; a["because"] = "later"
        #expect(LifeWord(a) == nil)
        a["life"] = "signed_out"
        #expect(LifeWord(a) == LifeWord(n: 2, state: .signedOut, because: .unknown, uuid: w.uuid))
        #expect((try? Wire.decode(MacLife.State.self, from: "later")) == .unknown)
        #expect((try? Wire.decode(MacLife.Because.self, from: "later")) == .unknown)
    }

    @Test func moveStartsWithTheFirstHostAgain() async throws {
        let b = try await ready(); defer { b.done() }
        b.link.kill("mini-lan")
        #expect(await b.engine.snapshots(live: true, deadline: 5).first?.state == .live)
        #expect(b.link.opened == ["mini-lan", "mini-vpn"])
        b.link.revive("mini-lan")
        await b.engine.moved()
        #expect(b.link.forgets == 1)
        #expect(await b.engine.snapshots(live: true, deadline: 5).first?.state == .live)
        #expect(b.link.opened == ["mini-lan", "mini-vpn", "mini-lan"])
    }

    /// A break of a few seconds hides a Mac, and a question that waits there, for no more than the next beat.
    @Test func aShortBreakIsTriedAgainSoon() async throws {
        let b = try await ready(); defer { b.done() }
        b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        _ = await b.engine.snapshots(live: true, deadline: 5)
        let wait = try #require(await b.engine.pause("mini")); #expect(wait > 0 && wait <= 15)
        #expect(SyncEngine.pauses == SyncEngine.pauses.sorted() && SyncEngine.pauses.prefix(5).reduce(0, +) <= 150 && SyncEngine.pauses.last == 300)
    }

    @Test func moveClearsMissesAndThePause() async throws {
        let b = try await ready(); defer { b.done() }
        b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        _ = await b.engine.snapshots(live: true, deadline: 5)
        #expect(await b.engine.misses["mini"] == 1)
        b.link.revive("mini-lan")
        await b.engine.moved()
        #expect(await b.engine.misses.isEmpty)
        #expect(await b.engine.snapshots(live: true, deadline: 5).first?.state == .live)
    }

    @Test func oneWordOnTheOpenConnection() async throws {
        let b = try await ready(); defer { b.done() }
        _ = try await b.engine.way(to: "mini")
        let w = word(b)
        var sent = w; sent.uuid = FakeLink.uuid(b.drive)
        #expect(await b.engine.tell(sent, within: 20) == ["mini"])
        #expect(b.link.opened == ["mini-lan"])
        let requests = try asked(b)
        #expect(requests.map(\.verb) == ["peer-word"])
        #expect(requests.first?.args == w.args)
        #expect(requests.first?.caller.viaPeer == "pro")
    }

    @Test func firstConnectionChecksTheMac() async throws {
        let b = try await ready(); defer { b.done() }
        b.link.closed = true
        #expect(await b.engine.tell(word(b), within: 20) == ["mini"])      // it runs several real programs, and a busy Mac needs more than a second for those
        #expect(b.link.opened == ["mini-lan"])
        #expect(b.link.commands.first?.last == MacProbe.script)
        #expect(try asked(b).map(\.verb) == ["peer-word"])
    }

    @Test func wrongMacGetsNothing() async throws {
        let b = try await ready(); defer { b.done() }
        b.link.add("mini-lan", b.home); b.link.add("mini-vpn", b.home)
        #expect(await b.engine.tell(word(b), within: 1).isEmpty)
        #expect(b.link.commands.contains { $0.last == MacProbe.script })
        #expect(!b.link.commands.contains { $0.last == "raw" })
    }

    @Test func openConnectionNowLeadsElsewhere() async throws {
        let b = try await ready(); defer { b.done() }
        _ = try await b.engine.way(to: "mini")
        b.link.add("mini-lan", b.home)
        #expect(await b.engine.tell(word(b), within: 1).isEmpty)
        #expect(b.link.opened == ["mini-lan"])
        #expect(b.link.commands.last?.contains("--only-on") == true)
        #expect(try asked(b).isEmpty)
    }

    @Test func oneMacCannotHoldUpTheOther() async throws {
        let b = try await ready(); defer { b.done() }
        b.link.hangingHost = "air"
        let uuid = FakeLink.uuid(b.drive)
        try await b.context.config.update { $0.peers.insert(PeerSpec(id: "air", title: "Air", hosts: ["air"], uuid: uuid), at: 0) }
        let w = word(b), start = ContinuousClock.now
        let took = await b.engine.tell(w, within: 4)     // starting a program can take a second on a busy Mac
        let elapsed = start.duration(to: .now)
        #expect(elapsed <= .seconds(4))
        #expect(took == ["mini"])
        #expect(b.link.opened.contains("air"))
        #expect(try asked(b).map(\.verb) == ["peer-word"])
    }

    @Test func olderHelperRefuses() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        try b.installAgentbar(Answer(req: "r", outcome: .notDone, error: Failure(.usage, "")))
        #expect(await b.engine.tell(word(b), within: 20).isEmpty)
        #expect(try asked(b).map(\.verb) == ["peer-word"])
    }

    @Test func onlyAnExplicitQuestionDisturbsASleepingMac() async throws {
        let b = try await ready(); defer { b.done() }
        await b.engine.rest("mini", true)
        #expect(await b.engine.tell(word(b), within: 1).isEmpty)
        _ = await b.engine.snapshots(live: true, deadline: 5)
        #expect(b.link.opened.isEmpty)
        #expect(b.link.commands.isEmpty)
        #expect(await b.engine.snapshot(of: "mini", deadline: 5)?.state == .live)
        #expect(try asked(b).map(\.verb) == ["snapshot"])
    }

    @Test func endOfRestLetsOrdinaryQuestionsThrough() async throws {
        let b = try await ready(); defer { b.done() }
        await b.engine.rest("mini", true)
        _ = await b.engine.snapshots(live: true, deadline: 5)
        #expect(b.link.opened.isEmpty)
        await b.engine.rest("mini", false)
        #expect(await b.engine.snapshots(live: true, deadline: 5).first?.state == .live)
        #expect(try asked(b).map(\.verb) == ["snapshot"])
    }
}
