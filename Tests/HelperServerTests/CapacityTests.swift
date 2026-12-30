import Foundation
import Testing
import HelperCore
@testable import HelperServer

private struct WindowHistory: HistoryService, WindowReading, PaceReading {
    let calls = Counter(), base = FakeHistory(w: World())
    var since: Double? = nil
    func paceFacts(_ asks: [PaceAsk], prices: any PriceBook, now: Date) async throws -> [String: [PaceFacts]] {
        guard let since else { return [:] }
        let t = PaceFacts.Tokens(sinceReading: since, last5: 1, last15: 1, last30: 1, last60: 1, lastAt: now, beganAt: nil)
        return Dictionary(uniqueKeysWithValues: asks.map { a in
            (a.account, a.windows.map { PaceFacts(windowID: $0.id, used: $0.usedPercent, readAt: a.readAt, resetsAt: $0.resetsAt, length: $0.durationSeconds, tokens: t) })
        })
    }
    var inspect: @Sendable ([String: [WindowStop]]) -> Void = { _ in }
    func readStops(deadline: TimeInterval) async -> Bool { true }
    func stops() async throws -> WindowStopsPage { .init(stops: [.init(chat: "one", at: Date(), resetsAt: Date().addingTimeInterval(60), kind: "five_hour")], complete: true) }
    func windowFacts(others: [String: [WindowStop]], prices: any PriceBook, now: Date) async throws -> WindowFacts {
        calls.add(); inspect(others)
        let samples = (1...6).map { i -> WindowSample in
            let reset = now.addingTimeInterval(-18000 * Double(i))
            return .init(resetsAt: reset, hitAt: reset.addingTimeInterval(-60), low: 100, high: 100, offer: 1, account: "claude/a")
        }
        let job = JobSize(kind: "chat", provider: .claude, model: "m-20260101", effort: "high", speed: "standard", count: 40, tokens: .init(newInput: 2, cacheRead: 6, cacheWrite: 2, output: 4), mean: 10, low: 10, middle: 10, high: 10, spread: 0, hour: nil)
        var other = job; other.effort = "low"; other.count = 20; other.mean = 5
        var fast = job; fast.speed = "fast"; fast.count = 30; fast.mean = 25
        var unknown = job; unknown.effort = nil; unknown.count = 60
        var codex = job; codex.provider = .codex; codex.effort = nil
        var more = codex; more.model = "n"; more.count = 20; more.mean = 15
        return .init(samples: samples, jobs: [other, job, fast, unknown, codex, more])
    }
    func index(deadline: TimeInterval) async -> Int { await base.index(deadline: deadline) }
    func search(_ q: String, limit: Int) async throws -> [SearchHit] { try await base.search(q, limit: limit) }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { try await base.runs(from: from, limit: limit) }
    func claim(run: String, outcome: String, text: String) async throws { try await base.claim(run: run, outcome: outcome, text: text) }
    func week(ending: Date) async throws -> WeekReview { try await base.week(ending: ending) }
}

struct CapacityTests {
    private func account(_ id: String = "a", reset: Double = 3600) -> AccountUsage {
        let short = LimitWindow(id: "5h", title: "5h", usedPercent: 50, resetsAt: Date().addingTimeInterval(reset), durationSeconds: 18000)
        let week = LimitWindow(id: "week", title: "week", usedPercent: 20, resetsAt: Date().addingTimeInterval(86400), durationSeconds: 604800)
        return AccountUsage(id: "claude/\(id)", provider: .claude, email: "\(id)@example.org", displayName: id, signedInOn: ["pro"], limits: .init([short, week], state: .live, source: "test"))
    }
    private func read(_ r: Rig, _ args: Args = [:]) async throws -> Capacity {
        let a = await r.ask("capacity", args)
        return try Wire.decode(Capacity.self, from: #require(a.data))
    }

    @Test func sizeJobsAndWeek() async throws {
        let h = WindowHistory(), r = try await Rig(history: h); defer { r.done() }
        var a = account(); a.displayName = "a@example.org"; r.w.accounts = [a]; await r.fill()
        for i in 0...2 {
            let at = Date().addingTimeInterval(Double(i * 60 - 600))
            try await r.ctx.db.record("usage/claude/a/5h", Double(i * 10), at: at)
            try await r.ctx.db.record("usage/claude/a/week", Double(i), at: at)
        }
        let answer = await r.ask("capacity", ["model": "m"])
        #expect(!String(decoding: try Wire.encoder().encode(answer), as: UTF8.self).contains("@"))
        let c = try Wire.decode(Capacity.self, from: #require(answer.data)), x = try #require(c.accounts.first)
        for part in ["Claude, a typical chat: \"m-20260101\", effort high, from 40 runs. One uses about 10%", " of a 5-hour window.", "Also \"m-20260101\", effort low", "5 hours 50% used", "Room for about 5", "Week 80% left"] { #expect(answer.text.contains(part), "\(part) is not in: \(answer.text)") }
        #expect(!answer.text.contains("=") && !answer.text.contains(")%"), "\(answer.text)")
        #expect(!answer.text.contains("example.org"), "\(answer.text)")
        #expect(c.job?.effort == "high"); #expect(c.plan == nil)
        #expect(c.chosen == ["effort", "speed"] && c.takes?.middle == 0.1)
        #expect(x.size?.work == 100); #expect(x.used == 0.5); #expect(x.left?.middle == 50)
        #expect(x.jobsFull?.middle == 10); #expect(x.jobsLeft?.middle == 5)
        #expect(x.weekLeft == 80); #expect(x.weekPerWindow == .init(middle: 10, low: 9, high: 11))
        let missing = try await read(r, ["model": "other"])
        #expect(missing.why == .notEnoughRead); #expect(missing.accounts.first?.jobsFull == nil); #expect(h.calls.count == 1)
    }

    @Test func comparisons() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        r.w.accounts = [account()]; await r.fill()
        let c = try await read(r, ["jobs": 4])
        #expect(c.chosen == ["model", "effort", "speed"] && c.job?.speed == "standard" && c.speed == nil)
        #expect(c.jobs == 4 && c.takes?.middle == 0.4)
        #expect(c.others.map { $0.job.count } == [60,30,20])
        #expect(c.others.last?.job.effort == "low" && c.others.last?.times == 0.5 && c.others.last?.windows?.middle == 0.2)
        #expect(c.others.allSatisfy { $0.compared == "runsAtThisEffort" })
        let fast = try await read(r, ["speed": "fast", "effort": "high", "model": "m"])
        #expect(fast.chosen.isEmpty && fast.speed == "fast" && fast.job?.mean == 25 && fast.takes?.middle == 0.25)
        #expect(await r.ask("capacity", ["speed": "slow"]).error?.code == .usage)
    }

    @Test func planWithoutAShortReset() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        for used in [100.0, 50.0] {
            var a = account()
            a.limits.value?[0].resetsAt = nil
            a.limits.value?[0].usedPercent = used
            r.w.accounts = [a]; await r.fill()
            let c = try await read(r, ["jobs": 8])
            #expect(c.plan?.notPlaced == (used == 100 ? 8 : 4))
        }
    }

    @Test func sharedAndModelWeeksBindIndependently() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        let short = try #require(account().limits.value?.first)
        func week(_ id: String, _ used: Double) -> LimitWindow {
            LimitWindow(id: id, title: id, usedPercent: used, resetsAt: nil, durationSeconds: 604800)
        }
        let full = week("week", 100), fable = week("week-fable", 10)
        let open = week("week", 10)
        let cases: [([LimitWindow], Double, Int)] = [
            ([full, fable], 0, 1), ([fable, full], 0, 1),
            ([open, week("week-m", 100)], 90, 1), ([week("week-m-on-cli", 100), open], 90, 1),
            ([week("week-fable", 100), open], 90, 0)
        ]
        for (weeks, left, blocked) in cases {
            var a = account(); a.limits.value = [short] + weeks
            r.w.accounts = [a]; await r.fill()
            let c = try await read(r, ["jobs": 1])
            #expect(c.accounts.first?.weekLeft == left)
            #expect(c.plan?.notPlaced == blocked)
        }
    }

    @Test func readingsAndReset() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        var b = account("b"), c = account("c"), d = account("d")
        b.limits.value?.removeFirst(); c.limits.state = .lastKnown; d.limits = .unknown("test", source: "test")
        r.w.accounts = [account(reset: -5), b, c, d]; await r.fill()
        let result = try await read(r, ["jobs": 2])
        let rows = Dictionary(uniqueKeysWithValues: result.accounts.map { ($0.account, $0) })
        #expect(rows["claude/a"]?.used == 0); #expect(rows["claude/a"]?.resetsAt == nil); #expect(rows["claude/a"]?.jobsLeft?.middle == 10)
        #expect(rows["claude/a"]?.weekLeft == 80)
        #expect(rows["claude/b"]?.why == .noWindow); #expect(rows["claude/c"]?.why == .oldReading); #expect(rows["claude/d"]?.why == .noReading)
        #expect(rows["claude/c"]?.jobsFull?.middle == 10); #expect(rows["claude/d"]?.size?.work == 100)
        #expect(result.unknown.contains("claude/c"))
    }

    @Test func separateProvidersAndBounds() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        var b = account("b"); b.id = "codex/b"; b.provider = .codex
        r.w.accounts = [account(), b]; await r.fill()
        let c = try await read(r, ["provider": "codex", "jobs": 1])
        #expect(c.accounts.map(\.account) == ["codex/b"]); #expect(c.accounts.first?.size == nil)
        #expect(c.accounts.first?.why == .noWindow && c.job?.count == 40 && c.job?.effort == nil && c.takes == nil); #expect(c.unknown.contains("codex/b"))
        #expect(c.others.count == 1 && c.others.first?.windows == nil && c.others.first?.times == 1.5)
        #expect(c.accounts.first?.weekLeft == 80)
        for n in [0.0, 1.5, 10001] { #expect(await r.ask("capacity", ["jobs": .number(n)]).error?.code == .usage) }
    }

    @Test func pacesAndExtra() async throws {
        let r = try await Rig(history: WindowHistory(since: 25)); defer { r.done() }
        var a = account()
        var extra = LimitWindow(id: "extra", title: "extra", usedPercent: 100, resetsAt: nil, durationSeconds: 18000)
        extra.extra = true; a.limits.value?.insert(extra, at: 0)
        r.w.accounts = [a]; await r.fill()
        let c = try await read(r, ["effort": "low"])
        #expect(c.job?.effort == "low"); #expect(c.accounts.first?.used == 0.75); #expect(c.accounts.first?.weekLeft == 55)
    }

    /// How many fit goes by the estimate. What is said to be used is the provider's own figure, with the time it was read.
    @Test func anEstimateIsNeverCalledAReading() async throws {
        let r = try await Rig(history: WindowHistory(since: 25)); defer { r.done() }
        var a = account(); a.limits.at = Date() - 970; r.w.accounts = [a]; await r.fill()
        let answer = await r.ask("capacity", ["effort": "low"]), data = try #require(answer.data), x = try #require(try Wire.decode(Capacity.self, from: data).accounts.first)
        #expect(x.used == 0.75 && x.weekLeft == 55, "\(x)")
        #expect(answer.text.contains("5 hours 50% used, read 16 min ago, resets ") && answer.text.contains("Week 80% left, read 16 min ago") && !answer.text.contains("75%"), "\(answer.text)")
        guard case .array(let rows)? = data["accounts"], let row = rows.first else { Issue.record("no accounts"); return }
        #expect(rows.count == 1 && row["account"]?.string == "claude/a" && row["used"]?.double == 0.75 && row["readUsed"]?.double == 0.5 && row["weekReadLeft"]?.double == 80 && row["readAt"]?.string != nil, "\(row)")
        #expect(Router.read(a, Date())?.readUsed == 0.5); a.limits.state = .lastKnown; #expect(Router.read(a, Date()) == nil)
        a.limits.state = .live; a.limits.value![0].resetsAt = Date() - 5; #expect(Router.read(a, Date())?.readUsed == nil && Router.read(a, Date())?.weekReadLeft == 80)
    }

    @Test func split() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        r.w.accounts = [account(), account("b", reset: 7200)]; await r.fill()
        let c = try await read(r, ["jobs": 7])
        #expect(c.plan?.parts.map(\.account) == ["claude/a", "claude/b"]); #expect(c.plan?.notPlaced == 0)
        let one = try await read(r, ["account": "b"]); #expect(one.accounts.map(\.account) == ["claude/b"])
    }

    /// The accounts of that Mac, worked out here. It never answers with the page the Macs send each other.
    @Test func oneMac() async throws {
        let r = try await Rig(history: WindowHistory()); defer { r.done() }
        r.w.link = { q in Answer(req: q.id, text: "window_stops") }
        var theirs = account("b"); theirs.signedInOn = ["mini"]
        r.w.accounts = [account()]; r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [theirs])]; await r.fill(); await r.hub.refreshPeers()
        #expect(try await read(r).accounts.map(\.account) == ["claude/a", "claude/b"]); #expect(try await read(r, ["on": "Mini"]).accounts.map(\.account) == ["claude/b"])
        #expect(await r.ask("capacity", ["on": "nowhere"]).error?.code == .notFound)
    }

    @Test func keepPeerStops() async throws {
        let calls = Counter(), h = WindowHistory { other in #expect(other["mini"]?.first?.chat == "one") }
        let r = try await Rig(history: h); defer { r.done() }
        let router = r.server.router, prices = CataloguePrices(await router.catalogue.value), now = Date(), page = try await h.stops()
        r.w.link = { q in calls.add(); return Answer(req: q.id, text: "window_stops", raw: Wire.bytes(page)) }
        for age in [0.0, 899] {
            let result = try await WindowCache().read(router, h, prices, now.addingTimeInterval(age))
            #expect(result.complete)
        }
        #expect(calls.count == 1)
        r.w.link = { q in calls.add(); return Answer(req: q.id, outcome: .notDone, error: Failure(.usage, "capacity")) }
        let stale = try await WindowCache().read(router, h, prices, now.addingTimeInterval(901))
        #expect(!stale.complete); #expect(calls.count == 2)
    }

    @Test func olderPeerAndLocalOnly() async throws {
        let h = WindowHistory(), r = try await Rig(history: h); defer { r.done() }
        r.w.link = { q in
            #expect(q.verb == "capacity" && q.args["local"] == true)
            return Answer(req: q.id, outcome: .notDone, error: Failure(.usage, "capacity"))
        }
        let local = await r.ask("capacity", ["local": true]), peer = await r.ask("capacity", as: Rig.far, via: "mini")
        for a in [local, peer] {
            let page = try Wire.decode(WindowStopsPage.self, from: #require(a.data))
            #expect(page.stops.map(\.chat) == ["one"]); #expect(a.data?["accounts"] == nil)
        }
        #expect(h.calls.count == 0)
        #expect(await r.ask("capacity").outcome == .partial)
    }
}
