import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Answers with a fixed report, and remembers what it was asked.
private final class FakeCounter: HistoryService, UsageCounting, RunPaging, @unchecked Sendable {
    private let lock = NSLock(); private var _asked: UsageQuery?, _pages: [UsagePage] = [], _cursor: (String?, Int) = (nil, 0)
    var asked: UsageQuery? { lock.withLock { _asked } }; var pages: [UsagePage] { lock.withLock { _pages } }
    var macs: [UsageCoverage.Mac] = [.init(id: "pro", title: "x", complete: true, to: Date(), state: .live)]
    var fullyPriced = false, unknown = false, movesOnly = false, totalsOnly = false
    func countUsage(deadline: TimeInterval) async -> Bool { false }
    func usage(_ q: UsageQuery, prices: PriceBook?, macs others: [String: String], now: Date) async throws -> UsageReport {
        lock.withLock { _asked = q }; let p = try UsagePeriod(q, now: now)
        let f = UsageFigures(tokens: UsageTokens(newInput: 1_000_000, cacheRead: 40_000_000, output: 900_000, thinking: 300_000), cost: UsageCost(usd: 31, priced: fullyPriced ? 41_900_000 : 39_800_000, unpriced: fullyPriced ? 0 : 2_100_000), requests: 12, chats: 3)
        return UsageReport(query: q, from: p.from, to: p.to, zone: q.zone ?? "UTC", hourly: p.hourly, total: f, rows: q.by == .account ? [.init(id: "claude/a", title: "claude/a", figures: f, share: 1)] + (unknown ? [.init(id: "", title: "Account not known", figures: f, share: 0)] : []) : [], coverage: UsageCoverage(macs), unpricedModels: fullyPriced ? [] : ["jade"])
    }
    func usagePage(after cursor: Int, book: String?, limit: Int) async throws -> UsagePage { let n = cursor + 1; return UsagePage(book: "b", names: [], rows: "row \(n)", next: n, more: n < 3, coverage: macs[0]) }
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage {
        if totalsOnly, let totals {
            var p = UsagePage(book: "b", names: [], rows: "", next: cursor, more: true, coverage: macs[0])
            p.totals = []; p.totalsNext = min(totals + 1, 2)
            return p
        }
        guard movesOnly, let moved else { return try await usagePage(after: cursor, book: book, limit: limit) }
        var p = UsagePage(book: "b", names: ["run"], rows: "", next: cursor, more: true, coverage: macs[0])
        p.moved = "0 -1"; p.movedNext = min(moved + 1, 2)
        return p
    }
    func usageMoved(of mac: String, book: String?) async throws -> Int { pages.last?.movedNext ?? 0 }
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { lock.withLock { (_cursor.0, _cursor.1, 0) } }
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws { lock.withLock { _pages.append(page); _cursor = (page.book, page.next) } }
    func runPage(from: Date, after: String?, limit: Int) async throws -> RunPage {
        RunPage(runs: [RunRecord(id: "a", tool: "claude", project: nil, title: "Made up", startedAt: Date(), endedAt: nil, model: "opal", effort: nil, inputTokens: 1, outputTokens: 2, promptBy: "owner", claim: nil, verdict: nil, path: "/x", chosenModel: "amber")], total: 2310, inputTokens: 5_000_000, outputTokens: 700_000, next: after == nil ? "17_a" : nil)
    }
    private var _said: [String] = []; var said: [String] { lock.withLock { _said } }
    func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws { lock.withLock { _said.append("\(id) \(account) \(entry ?? "")") } }
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}

@Suite struct UsageReadTests {
    private func router(_ r: Rig, _ h: FakeCounter) -> Router { let w = r.w; return Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: h, proxy: FakeProxy(w: w))) }
    private func ask(_ r: Router, _ args: Args) async -> Answer { await r.answer(Request(verb: "usage", args: args, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent) }
    private func account(_ name: String, id: String = "claude/a", resets: Date?) -> AccountUsage { AccountUsage(id: id, provider: .claude, email: "\(name.lowercased())@example.com", displayName: name, signedInOn: ["pro"], limits: .init([LimitWindow(id: "week", title: "Week", usedPercent: 10, resetsAt: resets, durationSeconds: 604_800)], state: .live, at: Date(), source: "test")) }

    /// Where an address may not be shown, an account is written as its provider and the end of its ID. That name works as --account too.
    @Test func theNameWithoutAnAddressIsAccepted() throws {
        let all = ["claude/x0b83", "claude/y6bcf"].map { AccountUsage(id: $0, provider: .claude, email: "\($0.suffix(4))@example.com", displayName: "\($0.suffix(4))@example.com", limits: Reading([], state: .live, at: Date(), source: "x")) }
        #expect(Plain.account(all[0]) == "Claude 0b83"); #expect(try Router.account("Claude 0b83", in: all).id == "claude/x0b83" && Router.account("6bcf@example.com", in: all).id == "claude/y6bcf")
    }
    @Test func projectCostIsPartialWhenAPeerSkippedARequest() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let h = FakeCounter(), x = router(r, h)
        h.fullyPriced = true
        #expect(await ask(x, ["project": "Park"]).outcome == .complete)
        h.macs[0].failed = 1; h.macs[0].notRead = 1
        let answer = await ask(x, ["project": "Park"])
        #expect(answer.outcome == .partial && answer.text.contains("API estimate at least $31"))
        let report = try Wire.decoder().decode(UsageReport.self, from: Wire.encoder().encode(#require(answer.data)))
        #expect(report.total.cost.isFloor && report.total.cost.unpriced == 0)
    }
    /// After three bad starts in a row the part for chats stays off, and nothing new is counted. The figures are then the last known ones and never all there is.
    @Test func figuresAreTheLastKnownOnesWhileChatsStayUnread() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let h = FakeCounter(), x = router(r, h); h.fullyPriced = true
        #expect(await ask(x, ["range": "7d"]).outcome == .complete)
        let file = r.folder.appending(path: "start"); for _ in 0..<3 { StartLog.open(file).begin(.chats) }
        let starts = StartLog.open(file), s = Scheduler(hub: r.hub, router: x, services: r.services, facts: r.folder, starts: starts); defer { s.stop() }
        s.every("index", 1) { .well }; await s.round(); let off = await ask(x, ["range": "7d"])
        #expect(off.outcome == .partial, "\(off.text)"); #expect(try Wire.decoder().decode(UsageReport.self, from: Wire.encoder().encode(#require(off.data))).coverage.macs.first?.state == .lastKnown)
        starts.turnOn(); await s.round(); #expect(await ask(x, ["range": "7d"]).outcome == .complete)
    }
    @Test func theAnswerIsShortAndHonest() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.accounts = [account("Work", resets: nil)]; await r.fill(); let h = FakeCounter(), a = await ask(router(r, h), ["range": "7d", "by": "account", "zone": "UTC"])
        #expect(a.error == nil && a.outcome == .partial && h.asked?.by == .account)
        #expect(a.text.contains("41.9M tokens") || a.text.contains("42M tokens")); #expect(a.text.contains("API estimate at least $31") && a.text.contains("2.1M tokens have no price yet: jade.") && a.text.contains("\"Work\"") && a.text.contains(UsageWords.note))
        #expect(a.text.split(separator: "\n").dropFirst().first.map(String.init) == UsageWords.note, "beside the amount, where nothing is cut"); #expect(!a.text.lowercased().contains("spent")); let back = try Wire.decoder().decode(UsageReport.self, from: Wire.encoder().encode(#require(a.data))); #expect(back.total.cost.usd == 31 && back.rows.first?.title == "Work")
    }
    @Test func sinceResetTakesTheAccountsOwnWindow() async throws {
        let r = try await Rig(); defer { r.done() }; let reset = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86400).rounded()); r.w.accounts = [account("Work", resets: reset), account("Home", id: "claude/b", resets: Date(timeIntervalSinceNow: -9 * 86400))]; await r.fill()
        let h = FakeCounter(), x = router(r, h); #expect(await ask(x, ["range": "reset"]).error?.code == .usage)
        #expect(await ask(x, ["range": "reset", "account": "work"]).error == nil && h.asked?.from == reset.addingTimeInterval(-604_800) && h.asked?.account == "claude/a")
        // Reset an hour ago and not read since: the next window starts with the next use, so its start is not known.
        r.w.accounts.append(account("Late", id: "claude/c", resets: Date(timeIntervalSinceNow: -3600))); await r.hub.refreshAccounts(); #expect(await ask(x, ["range": "reset", "account": "Late"]).error?.code == .stale)
        #expect(await ask(x, ["range": "reset", "account": "Home"]).error?.code == .stale); #expect(await ask(x, ["account": "nobody"]).error?.code == .notFound)
    }
    @Test func filtersAreNamedAsTheOwnerNamesThem() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let h = FakeCounter(), x = router(r, h)
        _ = await ask(x, ["mac": "Mini", "provider": "codex", "account": "unknown"]); #expect(h.asked?.mac == "mini" && h.asked?.provider == .codex && h.asked?.account == "")
        _ = await ask(x, ["mac": "all"]); #expect(h.asked?.mac == nil); #expect(await ask(x, ["mac": "attic"]).error?.code == .notFound); #expect(await ask(x, ["range": "decade"]).error?.code == .usage)
    }
    @Test func aCutOffListOfRunsSaysSoAndHowToGoOn() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let x = router(r, FakeCounter())
        func runs(_ a: Args) async -> Answer { await x.answer(Request(verb: "runs", args: a, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent) }
        let one = await runs(["days": 30]); #expect(one.outcome == .partial && one.next == ["MacAgentHelper runs --days 30 --after 17_a"] && one.text.contains("2310 runs in the last 30 days: 5M input tokens, 700K output tokens.") && one.text.contains("not the whole list"))
        #expect(one.facts.first?.values["cut_off"] == true && one.facts.first?.values["total"] == 2310 && one.facts.first?.values["after"] == "17_a")
        let list = try Wire.decoder().decode([RunRecord].self, from: Wire.encoder().encode(#require(one.data))); #expect(list.first?.model == "opal" && list.first?.chosenModel == "amber")
        let last = await runs(["days": 30, "after": "17_a"]); #expect(last.outcome == .complete && last.next.isEmpty && last.text.contains("last page"))
    }
    @Test func aSessionsWordIsKeptOnlyWhenItIsWellFormedAndFromHere() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let h = FakeCounter(), x = router(r, h)
        func start(_ a: Args, via: String? = nil, _ p: PeerInfo = Rig.agent) async -> Answer { await x.answer(Request(verb: "snapshot", args: a, caller: Caller(agent: "claude", pid: 1, viaPeer: via)), peer: p) }
        let good: Args = ["scope": "me", "session": "s-1", "session_account": "claude/0123456789", "session_entry": "claude-desktop"]
        #expect(await start(good).error == nil); #expect(await start(good.merging(["session_account": "sam@example.com"]) { $1 }).error == nil); #expect(await start(good.merging(["session": "far"]) { $1 }, via: "mini", Rig.far).error == nil)
        for _ in 0..<50 where h.said.isEmpty { try await Task.sleep(for: .milliseconds(100)) }; try await Task.sleep(for: .milliseconds(100)); #expect(h.said == ["s-1 claude/0123456789 claude-desktop"])
    }
    @Test func missingMacsAndOldChatsAreSaid() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let h = FakeCounter()
        h.macs = [.init(id: "pro", title: "Pro", complete: false, from: Date(timeIntervalSinceNow: -3 * 86400), to: Date(), state: .live, filesLeft: 120), .init(id: "mini", title: "Mini"), .init(id: "air", title: "Air", complete: true, to: Date(timeIntervalSinceNow: -7200), state: .lastKnown)]
        let t = await ask(router(r, h), ["zone": "UTC"]).text; #expect(t.contains("Still reading older chats on Pro: covered from ") && t.contains("120 files left") && t.contains("Mini has sent no figures yet") && t.contains("Air as of "))
        func accounts() async -> String { await ask(router(r, h), ["zone": "UTC", "by": "account"]).text }
        #expect(await !accounts().contains("own sign-in")); h.unknown = true; #expect(await accounts().contains("the app has its own sign-in, so its limits cannot be asked for here"))
    }
    @Test func pagesAreFetchedUntilThereIsNothingNew() async throws {
        let r = try await Rig(), far = try await Rig(); defer { r.done(); far.done() }
        let theirs = router(far, FakeCounter()), mine = FakeCounter(); r.w.link = { await theirs.answer($0, peer: Rig.far) }
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers()
        await router(r, mine).fetchUsage(); #expect(mine.pages.map(\.rows) == ["row 1", "row 2", "row 3"])
    }
    @Test func noPublicPriceIsSaidOnce() throws {
        let now = Date(), id = "codex-auto-review", f = UsageFigures(tokens: .init(output: 12), cost: .init(unpriced: 12), requests: 1)
        let old = UsageRow(id: id, title: "Codex auto-review", figures: f, share: 1)
        let row = try Wire.decoder().decode(UsageRow.self, from: Wire.bytes(old))
        #expect(row.variants == nil && row.noPublicPrice == nil)
        let r = UsageReport(query: .init(.days7, by: .model), from: now - 86400, to: now, zone: "UTC", hourly: false, total: f, rows: [row], unpricedModels: [id])
        let text = Say.usage(r, me: "pro", now: now)
        #expect(text.components(separatedBy: "no public price").count == 2 && text.contains("12 tokens"))
        #expect(!text.contains("no price yet") && !text.contains(id) && !text.contains("$0"))
    }

    @Test func outsideChatFiles() throws {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        var r = UsageReport(query: .init(.days7), from: now.addingTimeInterval(-86400), to: now, zone: "UTC", hourly: false, total: .init(), coverage: .init([]))
        func answer(_ o: UsageOutside) -> String {
            r.outside = o
            return Say.usage(r, me: "pro", now: now)
        }
        var o = UsageOutside(); o.chats = 2
        #expect(!answer(o).contains("outside chat files"))
        o.unread = 2
        #expect(answer(o).contains("2 chats are left out for now because their files are still being read."))
        o.total.output = 4000; o.figures = .init(tokens: .init(output: 2000), cost: .init(usd: 12, priced: 2000))
        o.edge = 1; o.searches = 1; o.unread = 0
        let text = answer(o)
        #expect(text.contains("Claude Code use outside chat files: 2K tokens, API estimate $12.\n2 Claude Code chats compared · 1 web search in these chats · 1 chat began before this period, so it is not known how much of its extra work belongs in this period."))
        #expect(!text.contains("left out for now"))
        let data = try Wire.encoder().encode(r)
        #expect(String(decoding: data, as: UTF8.self).contains(#""tool_total""#))
        let legacy = try Wire.decoder().decode(UsageReport.self, from: data)
        #expect(legacy.outside == o && legacy.outsideIncluded == nil && legacy.t3 == nil)
        r.t3 = T3Use(tokens: 2000, from: now.addingTimeInterval(-86400), to: now, skipped: 3, failed: true)
        let learnt = try Wire.decoder().decode(UsageReport.self, from: Wire.encoder().encode(r))
        let line = Say.usage(learnt, me: "pro", now: now)
        #expect(line.contains("Included from T3 Code") && line.contains("2K tokens"))
        #expect(line.contains("3 records without a request ID") && line.contains("unreadable T3 Code"))
        r.outsideIncluded = true
        #expect(answer(o).contains("Already included in the total"))
    }

    @Test(arguments: [false, true]) func onlyOneCursorMovesThenNone(totals: Bool) async throws {
        let r = try await Rig(), far = try await Rig(); defer { r.done(); far.done() }
        let source = FakeCounter(), mine = FakeCounter(); source.movesOnly = !totals; source.totalsOnly = totals
        let theirs = router(far, source); r.w.link = { await theirs.answer($0, peer: Rig.far) }
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers()
        await router(r, mine).fetchUsage()
        let progress = mine.pages.compactMap { totals ? $0.totalsNext : $0.movedNext }
        #expect(progress == [1, 2])
        #expect(mine.pages.allSatisfy { $0.next == 0 })
    }
    // late-answers 16
    @Test func nothingFoundInHalfACountIsUnknownAndNotZero() {
        func said(_ m: UsageCoverage.Mac) -> String { let now = Date(); return Say.usage(UsageReport(query: UsageQuery(.days7), from: now.addingTimeInterval(-86400), to: now, zone: "UTC", hourly: false, total: UsageFigures(), coverage: UsageCoverage([m]), unpricedModels: []), me: "pro", now: now) }
        let day = Date(timeIntervalSinceNow: -86400)
        for m in [UsageCoverage.Mac(id: "pro", title: "Pro"), .init(id: "pro", title: "Pro", complete: true, to: day, state: .lastKnown), .init(id: "pro", title: "Pro", from: Date(), to: Date(), state: .live, notRead: 1)] { #expect(said(m).hasPrefix("Tokens and cost are unknown"), "\(said(m))") }
        #expect(said(.init(id: "pro", title: "Pro", complete: true, to: Date(), state: .live)).contains(": 0 tokens."))
    }

}
