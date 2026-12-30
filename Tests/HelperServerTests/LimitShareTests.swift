import Foundation
import Testing
import HelperCore
@testable import HelperServer
@testable import HistoryKit

@Suite struct LimitShareTests {
    private struct Prices: PriceBook {
        let sizeSteps: [Int] = [], version = "test"
        func changes(from: Date, to: Date) -> [Date] { [] }
        func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? { 1_000_000 }
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var read: Date { start.addingTimeInterval(3900) }
    private func ask(_ id: String, used: Double) -> PaceAsk {
        let window = LimitWindow(id: "5h", title: "5h", usedPercent: used, resetsAt: start.addingTimeInterval(18000), durationSeconds: 18000)
        return PaceAsk(account: id, aliases: nil, provider: .codex, plan: "test", windows: [window], readAt: read, agentsWorking: 0)
    }

    // Both accounts used half of five completed windows. The second holds twice as much.
    private func fixture() async throws -> Database {
        let db = try Database(path: ":memory:"), store = UsageStore(db: db)
        try await HistoryStore.prepare(db); try await store.prepare()
        try await db.run("INSERT INTO usage_name VALUES(101,'codex'),(102,'model'),(103,'codex/a'),(104,'codex/b'),(105,'pro'),(106,'project')")
        let coverage = UsageCoverage.Mac(id: "pro", title: "Pro", complete: true, to: read, state: .live)
        try await db.set("usage_coverage", String(decoding: Wire.bytes(coverage), as: UTF8.self))
        for (id, key, factor) in [("codex/a", 103, 1), ("codex/b", 104, 2)] {
            for i in (0...5).reversed() {
                let began = start.addingTimeInterval(-18000 * Double(i))
                let tokens = (i == 0 ? 20 : 50) * factor
                try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,102,106,0,0,?,105,0,0,?,0,0,0,0,0)",
                                 [.real(began.timeIntervalSince1970 + 100), .int(Int64(key)), .int(Int64(tokens))])
                let offsets: [Double] = i == 0 ? [3600] : [0,3600,7200,10800,14400,17900]
                for offset in offsets {
                    let at = began.addingTimeInterval(offset), used: Double = i == 0 ? 20 : offset == 0 ? 0 : 50
                    let w = LimitWindow(id: "5h", title: "5h", usedPercent: used, resetsAt: began.addingTimeInterval(18000), durationSeconds: 18000)
                    try await db.transaction { d in
                        try d.record("usage/\(id)/5h", used, at: at)
                        try LimitLog.note(id, [w], at: at, plan: "test", d)
                    }
                }
            }
        }
        for t in [3600.0,3750,3900] { try await db.record("agents/pro", 0, at: start.addingTimeInterval(t)) }
        try await store.sumHours(me: "pro")
        return db
    }

    private func answer(_ db: Database, used: Double = 60, macs: Set<String> = ["pro"], pending: [String: [SeriesPoint]] = [:]) async throws -> LimitShare {
        let ask = ask("codex/a", used: used), now = read
        let result = try await db.reading { try LimitShares.read([ask], me: "pro", macs: macs, prices: Prices(), now: now, pending: pending, $0) }
        return try #require(result["codex/a"]?["5h"])
    }

    @Test func clearRestAndTwoAccounts() async throws {
        let db = try await fixture(), now = read
        let asks = [ask("codex/a", used: 60), ask("codex/b", used: 20)]
        let result = try await db.reading { try LimitShares.read(asks, me: "pro", macs: ["pro"], prices: Prices(), now: now, $0) }
        let a = try #require(result["codex/a"]?["5h"]), b = try #require(result["codex/b"]?["5h"])
        #expect(a.cleanWindows == 5 && a.explained?.middle == 20)
        #expect(a.byMac?.first?.points.middle == 20 && a.byProject?.first?.name == "project" && a.byModel?.first?.name == "model")
        let other = try #require(a.other)
        #expect(other.middle == 40 && other.low > 0 && other.low < 40 && other.high > 40)
        let shorter = try #require(a.evidence(from: read - 300, to: read))
        #expect(shorter.otherMinimum == 38 && shorter.other == nil && shorter.byMac == nil)
        #expect(a.quietRises?.first?.from == start.addingTimeInterval(3600) && a.quietRises?.first?.to == read)
        #expect(b.fullWork?.middle == 200 && b.explained?.middle == 20 && b.other == nil && b.why == nil)
        var pace = LimitPace(windowID: "5h", code: .idle, at: now)
        #expect(try Wire.decode(LimitPace.self, from: Wire.value(pace)).share == nil)
        pace.share = a
        #expect(try Wire.decode(LimitPace.self, from: Wire.value(pace)).share == a)
        #expect(Say.attribution(a).contains("40 points"))
        var account = AccountUsage(id: "codex/a", provider: .codex, displayName: "", limits: Reading(asks[0].windows, state: .live, at: now, source: "test"))
        account.paces = [pace]
        let limits = try Wire.decode([JSONValue].self, from: #require(Say.fact(account).values["limits"]))
        #expect(limits.first?["share"]?["other"]?["middle"] == 40)
        var report = UsageReport(query: .init(.days7), from: start, to: now, zone: "UTC", hourly: true, total: .init(tokens: .init(newInput: 20)))
        let ordinary = Say.usage(report, me: "pro", now: now)
        #expect(try Wire.decode(UsageReport.self, from: Wire.value(report)).excludesOther == nil)
        report.excludesOther = true
        report.otherLimit = .init(account: "codex/a", window: "5h")
        let decoded = try Wire.decode(UsageReport.self, from: Wire.value(report))
        #expect(decoded.otherLimit == report.otherLimit)
        #expect(decoded.excludesOther == true && decoded.total.tokens.total == 20)
        let annotated = Say.usage(decoded, me: "pro", now: now)
        #expect(ordinary.split(separator: "\n").first == annotated.split(separator: "\n").first)
        #expect(annotated.contains("exclude use elsewhere"))
        let near = try await answer(db, used: 22)
        #expect(near.other == nil && near.why == .withinDoubt)
        try await db.record("agents/pro", nil, at: start.addingTimeInterval(3700))
        #expect(try await answer(db).quietRises == [])
    }

    @Test func firstIdleRiseNeedsNoCalibration() async throws {
        let db = try await fixture()
        try await db.run("DELETE FROM limit_period WHERE began<?", [.real(start.timeIntervalSince1970)])
        let first = try await answer(db, used: 29)
        #expect(first.cleanWindows == 0 && first.hasOther && first.otherMinimum == 7)
        #expect(first.other == nil && first.explained == nil && first.byMac == nil)
        #expect(first.evidence(from: read - 300, to: read)?.otherMinimum == 7)
        #expect(first.evidence(from: read - 299, to: read) == nil)
        #expect(Say.attribution(first).contains("at least"))
        try await db.record("agents/pro", 1, at: read - 120)
        let busy = try await answer(db, used: 29)
        #expect(!busy.hasOther && busy.why == .notLearned)
    }

    @Test func shorterPairsRequireContinuousMacEvidence() async throws {
        let db = try await fixture(), now = read, began = start + 300, reset = start + 300 + 604800
        for i in 0...5 {
            let at = began + Double(i * 600), used = Double(i * 14)
            let w = LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: reset, durationSeconds: 604800)
            try await db.transaction { d in
                try d.record("usage/codex/a/week", used, at: at)
                try LimitLog.note("codex/a", [w], at: at, plan: "test", d)
            }
            if i > 0 {
                try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,102,106,0,0,103,105,0,0,14,0,0,0,0,0)",
                                 [.real(at.timeIntervalSince1970 - 300)])
            }
        }
        for i in 0...21 { try await db.record("agents/pro", 1, at: began + Double(i * 150)) }
        try await UsageStore(db: db).sumHours(me: "pro")
        let week = LimitWindow(id: "week", title: "Week", usedPercent: 90, resetsAt: reset, durationSeconds: 604800)
        let request = PaceAsk(account: "codex/a", aliases: nil, provider: .codex, plan: "test", windows: [week], readAt: now, agentsWorking: 0)
        func result() async throws -> LimitShare {
            let all = try await db.reading { try LimitShares.read([request], me: "pro", macs: ["pro"], prices: Prices(), now: now, $0) }
            return try #require(all["codex/a"]?["week"])
        }
        let first = try await result()
        #expect(first.cleanWindows == 0 && first.cleanPairs == 5 && first.other?.middle == 20)
        try await db.record("agents/pro", nil, at: began + 700)
        let gap = try await result()
        #expect(gap.cleanPairs == 4 && !gap.hasOther && gap.why == .notLearned)
    }

    @Test func pendingEvidenceHereAndOnAPeer() async throws {
        let db = try await fixture(), macs: Set<String> = ["pro", "mini"]
        let m = UsageCoverage.Mac(id: "mini", title: "Mini", complete: true, to: read, state: .live)
        var page = UsagePage(book: "test", names: [], rows: "", next: 0, more: false, coverage: m)
        page.moved = ""; page.movedNext = 0; page.totalsNext = 0
        try await db.set("usage_book", "test")
        func receive(_ page: UsagePage) async throws {
            try await db.run("INSERT OR REPLACE INTO usage_peer VALUES('mini','test',0,?)", [.text(String(decoding: Wire.bytes(page.coverage), as: UTF8.self))])
        }
        try await receive(page)
        #expect(try await answer(db, macs: macs).why == .countBehind)
        try await db.run("INSERT INTO usage_heard VALUES('pending')")
        #expect(try await answer(db).why == .countBehind)
        page.coverage.accountsComplete = try await db.reading { [page] in try LimitShares.confirmed(page, $0) }
        #expect(page.coverage.accountsComplete == false)
        try await db.run("DELETE FROM usage_heard")
        try await receive(page)
        #expect(try await answer(db, macs: macs).why == .countBehind)
        page.coverage.accountsComplete = try await db.reading { [page] in try LimitShares.confirmed(page, $0) }
        try await receive(page)
        #expect(try await answer(db, macs: macs).other?.middle == 40)
        try await db.run("INSERT INTO past_end VALUES('pending',1)")
        #expect(try await answer(db).why == .countBehind)
    }

    @Test func paidWorkAfterTheFirstFullReading() async throws {
        let db = try await fixture(), hit = read.addingTimeInterval(-100)
        #expect(try await answer(db, used: 100).other == nil)
        let w = try #require(ask("codex/a", used: 100).windows.first)
        try await db.transaction { d in
            try d.record("usage/codex/a/5h", 100, at: hit)
            try LimitLog.note("codex/a", [w], at: hit, plan: "test", d)
        }
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,102,106,0,0,103,105,0,0,100,0,0,0,0,0)", [.real(read.timeIntervalSince1970 - 1)])
        try await UsageStore(db: db).sumHours(me: "pro")
        let share = try await answer(db, used: 100)
        #expect(share.readAt == hit && share.explained?.middle == 20 && share.other?.middle == 80)
    }

    @Test func equalClaudeTotalsStillNeedMatchingModelsAndKinds() async throws {
        let db = try await fixture(), from = start, to = read
        try await db.run("INSERT INTO usage_name VALUES(107,'claude'),(108,'another'),(109,'chat')")
        try await db.run("INSERT INTO usage_total VALUES(109,102,105,?,?,0,0,0,0,12,0,0,NULL,1)", [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)])
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,107,102,106,109,0,0,105,0,0,12,0,0,0,0,0)", [.real(to.timeIntervalSince1970 - 5)])
        func missing() async throws -> Bool { try await db.reading { try LimitShares.missingRequests(from, to, $0) } }
        #expect(try await missing())
        try await db.run("UPDATE usage_request SET model=108,output=12,new_input=0 WHERE chat=109")
        #expect(try await missing())
        try await db.run("UPDATE usage_request SET model=102 WHERE chat=109")
        #expect(try await !missing())
        // The exit names the fast mode with the model, the request beside it.
        try await db.run("INSERT INTO usage_name VALUES(110,'claude-fable-5-2'),(111,'claude-fable-5-2-fast'),(112,'us.anthropic.claude-fable-5-2-v1:0')")
        try await db.run("UPDATE usage_total SET model=111 WHERE chat=109")
        #expect(try await missing())
        for id in [110, 112] { try await db.run("UPDATE usage_request SET model=? WHERE chat=109", [.int(Int64(id))]); #expect(try await !missing()) }
    }

    @Test func olderOutputInvalidatesOnlyAffectedWindows() async throws {
        let db = try await fixture()
        try await db.run("INSERT INTO usage_old VALUES('old')")
        try await db.run("INSERT INTO history_usage(run,mid,tool,at,output) VALUES('old','1','claude',?,10)", [.real(read.timeIntervalSince1970 - 5)])
        #expect(try await answer(db).other?.middle == 40)
        try await db.run("UPDATE history_usage SET tool='codex'")
        #expect(try await answer(db).why == .countBehind)
        try await db.run("UPDATE history_usage SET at=at-18000")
        #expect(try await answer(db, used: 22).why == .notLearned)
    }

    @Test func unsavedBusyPointRulesOutIdleRise() async throws {
        let db = try await fixture()
        var recorder = Recorder()
        recorder.put("agents/pro", 1, at: start.addingTimeInterval(3700), src: "test")
        let pending = recorder.tail("agents/pro", from: start, to: read)
        let share = try await answer(db, pending: ["pro": pending])
        #expect(share.other?.middle == 40 && share.quietRises == [])
    }

    @Test func awayOrStillCounting() async throws {
        let db = try await fixture()
        #expect(try await answer(db, macs: []).why == .macAway)
        #expect(try await answer(db, macs: ["pro","mini"]).why == .countBehind)
        let counting = UsageCoverage.Mac(id: "pro", title: "Pro", complete: true, to: read, state: .live, filesLeft: 1)
        try await db.set("usage_coverage", String(decoding: Wire.bytes(counting), as: UTF8.self))
        #expect(try await answer(db).why == .countBehind)
    }

    @Test func changedPlanAndTooLittleHistory() async throws {
        let db = try await fixture()
        try await db.run("UPDATE limit_period SET gap=18000 WHERE began<?", [.real(start.timeIntervalSince1970)])
        #expect(try await answer(db, used: 22).why == .notLearned)
        try await db.run("INSERT INTO limit_plan VALUES('codex/a','new',?)", [.real(read.timeIntervalSince1970 - 1)])
        #expect(try await answer(db).why == .changed)
    }

    @Test func unassignedChatAndReset() async throws {
        let db = try await fixture()
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,102,106,0,0,0,105,0,0,40,0,0,0,0,0)", [.real(read.timeIntervalSince1970 - 1)])
        try await UsageStore(db: db).sumHours(me: "pro")
        let unknown = try await answer(db)
        #expect(unknown.why == .unknownAccount && unknown.other == nil)
        try await db.record("resets/codex/a/5h", read.timeIntervalSince1970, at: read.addingTimeInterval(-60))
        let changed = try await answer(db)
        #expect(changed.why == .changed && changed.other == nil)
    }
}
