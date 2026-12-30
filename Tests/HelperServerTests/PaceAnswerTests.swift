import Foundation
import Testing
import HelperCore
@testable import HelperServer

private struct PaceHistory: HistoryService, PaceReading {
    let calls = Counter(), base = FakeHistory(w: World())
    var inspect: @Sendable ([PaceAsk]) -> Void = { _ in }
    func paceFacts(_ asks: [PaceAsk], prices: any PriceBook, now: Date) async throws -> [String: [PaceFacts]] {
        calls.add(); inspect(asks)
        let tokens = PaceFacts.Tokens(sinceReading: 0, last5: 4, last15: 4, last30: 4, last60: 4, lastAt: now, beganAt: nil)
        var result: [String: [PaceFacts]] = [:]
        for a in asks {
            result[a.account] = a.windows.map { PaceFacts(windowID: $0.id, used: $0.usedPercent, readAt: a.readAt, resetsAt: $0.resetsAt, length: $0.durationSeconds, tokens: tokens, agentsWorking: a.agentsWorking) }
        }
        return result
    }
    func index(deadline: TimeInterval) async -> Int { await base.index(deadline: deadline) }
    func search(_ q: String, limit: Int) async throws -> [SearchHit] { try await base.search(q, limit: limit) }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { try await base.runs(from: from, limit: limit) }
    func claim(run: String, outcome: String, text: String) async throws { try await base.claim(run: run, outcome: outcome, text: text) }
    func week(ending: Date) async throws -> WeekReview { try await base.week(ending: ending) }
}

struct PaceAnswerTests {
    private func account() -> AccountUsage {
        let w = LimitWindow(id: "5h", title: "5h", usedPercent: 90, resetsAt: Date().addingTimeInterval(3600), durationSeconds: 18000)
        return AccountUsage(id: "claude/a", provider: .claude, displayName: "a", signedInOn: ["pro"], limits: Reading([w], state: .live, source: "test"))
    }
    private func limit(_ answer: Answer) throws -> JSONValue {
        let limits = try #require(answer.facts.first { $0.what == "usage" }?.values["limits"])
        return try #require(Wire.decode([JSONValue].self, from: limits).first)
    }

    @Test func usageAndFleetShareOneRead() async throws {
        let h = PaceHistory(), r = try await Rig(history: h); defer { r.done() }
        r.w.accounts = [account()]; await r.fill()
        let plain = await r.ask("snapshot", ["scope": "fleet", "since": "none"])
        let revision = try #require(plain.data?["revision"])
        let original = try Wire.decode(FleetSnapshot.self, from: #require(plain.data))
        let first = try #require(original.accounts.first); #expect(first.paces == nil)
        #expect(h.calls.count == 0)
        async let show = r.ask("show", ["topic": "usage"])
        async let fleet = r.ask("snapshot", ["scope": "fleet", "pace": true, "since": revision])
        let (answer, snapshot) = await (show, fleet)
        let p = try #require(limit(answer)["pace"])
        #expect(p["code"] == "short"); #expect(p["left_pct"] == 10); #expect(p["pace_pct_h"] == 4)
        #expect(p["needed_pct_h"] == 10); #expect(p["left_at_reset"] == 6); #expect(p["times"] == 2.5)
        let fields = try Wire.decode([String: JSONValue].self, from: p)
        #expect(p["unknown"] == .array(fields.keys.filter { fields[$0] == .null }.sorted().map { .string($0) }))
        let f = try Wire.decode(FleetSnapshot.self, from: #require(snapshot.data))
        #expect(f.accounts.first?.paces?.first?.code == .short); #expect(h.calls.count == 1)
        #expect(f.macs.flatMap(\.accounts).allSatisfy { $0.paces == nil })
        #expect(await r.hub.facts().accounts.first?.paces == nil)
        // The cases come with the paces, in both answers, and nowhere else.
        #expect(f.accounts.first?.cases != nil && f.macs.flatMap(\.accounts).allSatisfy { $0.cases == nil })
        guard case .array(let cases)? = answer.facts.first(where: { $0.what == "usage" })?.values["cases"] else { Issue.record(); return }
        #expect(cases.count == f.accounts.first?.cases?.count)
        #expect(await r.hub.facts().accounts.first?.cases == nil)
    }

    @Test func withoutPaceReading() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.accounts = [account()]; await r.fill()
        let p = try #require(limit(await r.ask("show", ["topic": "usage"]))["pace"])
        #expect(p["left_pct"] == 10); #expect(p["needed_pct_h"] == 10); #expect(p["pace_pct_h"] == .null); #expect(p["why"] == "noTokens")
    }

    @Test func oldReadings() async throws {
        let r = try await Rig(history: PaceHistory()); defer { r.done() }
        var a = account(); a.limits.state = .lastKnown
        for _ in 0..<2 {
            r.w.accounts = [a]; await r.hub.refreshAccounts()
            let p = try #require(limit(await r.ask("show", ["topic": "usage"]))["pace"])
            #expect(p["code"] == "unknown"); #expect(p["why"] == "oldReading"); #expect(p["left_pct"] == .null)
            a.limits.state = .live; a.limits.value?[0].readAt = Date().addingTimeInterval(-300)
        }
    }

    @Test func workingOnLiveMacs() async throws {
        let h = PaceHistory { asks in
            #expect(asks.count == 1)
            #expect(asks.first?.agentsWorking == 2)
            #expect(asks.first?.aliases?.first?.id == "claude/b")
        }
        let r = try await Rig(history: h); defer { r.done() }
        var a = account(); a.idsOn = ["mini": ["claude/b"]]
        let run = AgentRun(id: "a", pid: 1, tool: "claude", host: "test", project: nil, startedAt: nil, cpuPercent: 1, busy: true)
        var idle = run, other = run; idle.busy = false; other.tool = "codex"
        let macs = [MacSnapshot(id: "pro", title: "pro", agents: [run, idle, other]), MacSnapshot(id: "mini", title: "mini", agents: [run]), MacSnapshot(id: "air", title: "air", state: .lastKnown, agents: [run])]
        _ = await r.server.router.withPaces([a], agents: macs)
        #expect(h.calls.count == 1)
    }

    @Test func localOnly() async throws {
        let h = PaceHistory(), r = try await Rig(history: h); defer { r.done() }
        var a = account(); a.paces = [LimitPace(windowID: "5h", code: .short, at: Date())]
        r.w.accounts = [a]; r.w.peers = [MacSnapshot(id: "mini", title: "mini", takenAt: Date(), state: .live, accounts: [a])]; await r.fill()
        let mine = try Wire.decode(MacSnapshot.self, from: #require(await r.ask("snapshot", as: Rig.far, via: "mini").data))
        let local = try #require(mine.accounts.first); #expect(local.paces == nil)
        let peer = await r.ask("snapshot", ["scope": "fleet", "pace": true], as: Rig.far, via: "mini")
        let f = try Wire.decode(FleetSnapshot.self, from: #require(peer.data))
        let merged = try #require(f.accounts.first); #expect(merged.paces == nil)
        #expect(f.macs.flatMap(\.accounts).allSatisfy { $0.paces == nil })
        #expect(try limit(await r.ask("show", ["topic": "usage"], as: Rig.far, via: "mini"))["pace"] == nil)
        #expect(h.calls.count == 0)
        #expect(Accounts.merge([("mini", true, [a])], names: [:]).first?.paces == nil)
        a.cases = [UseCase(.noRoom, at: Date(), sure: .measured, money: .none)]
        #expect(Accounts.merge([("mini", true, [a])], names: [:]).first?.cases == nil && Accounts.dated([a], why: nil).first?.cases == nil)
        #expect(Accounts.dated([a], why: nil).first?.paces == nil)
    }
}
