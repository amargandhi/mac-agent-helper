import Foundation
import Testing
@testable import HelperServer
import HelperCore

private actor ChangeHistory: HistoryService, ChangeReading {
    private(set) var asks: [ChangeAsk] = []
    private var noted = false

    func change(_ ask: ChangeAsk, now: Date, limit: Double) async throws -> ChangeReport? {
        asks.append(ask)
        #expect(limit == 4)
        guard ask.model != "missing" else { return nil }
        let start = now.addingTimeInterval(-ask.since)
        let before = ChangeSide(model: ask.beforeModel ?? ask.model, from: start.addingTimeInterval(-ask.against), to: start, chats: 10, requests: 80, readWhole: ask.model != "part")
        let after = ChangeSide(model: ask.model, from: start, to: now, chats: 12, requests: 90)
        var measures = [ChangeResult(measure: .task, code: .notEnoughRead)]
        if ask.model != "few" {
            measures.append(.init(measure: .step, code: .more, ratio: 1.58, low: 1.27, high: 1.97, seenFrom: 1.34, chatsBefore: 8, chatsAfter: 9, sameCases: 0.76))
        }
        measures[0].effort = "with_unknown"
        var report = ChangeReport(at: now, provider: "test", before: before, after: after, measures: measures,
                            parts: .init(total: 1.5, requests: 1, model: 1, effort: 1, speed: 1, mix: 1, sameCase: 1.5, covered: 0.9),
                            beside: [.init(kind: "app", value: "/tmp/private", day: start), .init(kind: "model", value: "a@example.invalid", day: now)],
                            noted: [note(now)])
        report.providerParts = .init(total: 3, requests: 1, model: 2, effort: 1.2, speed: 1.25, mix: 1, sameCase: 1, covered: 1)
        report.choices = [.init(model: "new", effort: nil, speed: "fast", stepsBefore: 0, stepsAfter: 45, shareBefore: 0, shareAfter: 0.5, weightedBefore: nil, weightedAfter: 220)]
        return report
    }

    private func note(_ now: Date) -> ChangeNote {
        .init(at: now, model: "new", beforeModel: "old", measure: .step, code: .more, ratio: 1.5, low: 1.2, high: 1.8, day: nil)
    }
    func noteChanges(now: Date) async throws -> [ChangeNote] {
        guard !noted else { return [] }
        noted = true
        return [note(now)]
    }

    func index(deadline: TimeInterval) async -> Int { 0 }
    func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}
    func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { throw Failure(.failed, "unused") }
}

@Suite struct ChangeShowTests {
    @Test func reportAndCache() async throws {
        let h = ChangeHistory(), r = try await Rig(history: h); defer { r.done() }
        let args: Args = ["topic": "change", "model": " new\n", "from_model": "old", "since": "1d", "against": "28d"]
        let a = await r.ask("show", args)
        #expect(a.outcome == .complete)
        let data = try #require(a.data)
        let report = try Wire.decode(ChangeReport.self, from: data)
        #expect(report.before.model == "old" && report.after.model == "new")
        #expect(a.text.hasPrefix("change model=new before_model=old from="))
        #expect(a.text.contains("chats=10/12 requests=80/90 read_whole=true"))
        #expect(a.text.contains("measure=step code=more ratio=1.58 low=1.27 high=1.97 seen_from=1.34 same_cases=0.76 chats=8/9 effort=known"))
        #expect(a.text.contains("effort=with_unknown\n"))
        #expect(a.text.contains("\nparts total=1.50 requests=1.00 model=1.00 effort=1.00 speed=1.00 mix=1.00 same_case=1.50 covered=0.90"))
        #expect(a.text.contains("\nprovider_parts total=3.00 requests=1.00 model=2.00 effort=1.20 speed=1.25 mix=1.00 same_case=1.00 covered=1.00"))
        #expect(a.text.contains("\nchoice model=new effort=unknown speed=fast steps=0/45 share=0.00/0.50 weighted=unknown/220.00"))
        #expect(report.choices.first?.stepsAfter == 45 && report.providerParts?.model == 2)
        #expect(a.text.contains("side=before shortened_per_1000=unknown"))
        #expect(a.text.contains("\nday=unknown\nbeside kind=app value=unknown"))
        #expect(a.text.contains("\nnoted at=") && a.text.hasSuffix("limit_weight=not_measured_here"))
        #expect(!a.text.contains("/tmp/") && !a.text.contains("@"))
        let again = await r.ask("show", args)
        #expect(again.data == a.data)
        #expect(await h.asks == [ChangeAsk(model: "new", beforeModel: "old", since: 86400, against: 2_419_200)])
    }

    @Test func partialAndUnknown() async throws {
        let h = ChangeHistory(), r = try await Rig(history: h); defer { r.done() }
        for model in ["part", "few"] {
            let a = await r.ask("show", ["topic": "change", "model": .string(model)])
            #expect(a.outcome == .partial)
        }
        let a = await r.ask("show", ["topic": "change", "model": "missing"])
        #expect(a.error?.code == .notFound && a.error?.message == ChangeWords.modelUnknown)
        #expect(await h.asks == ["part", "few", "missing"].map { ChangeAsk(model: $0) })
    }

    @Test func validatesBeforeAskingHistory() async throws {
        let r = try await Rig(); defer { r.done() }
        let invalid: [(Args, String)] = [
            (["model": ""], ChangeWords.modelMissing), (["model": .string(String(repeating: "é", count: 41))], ChangeWords.modelTooLong),
            (["since": "23h"], ChangeWords.span), (["against": "29d"], ChangeWords.span), (["against": "bad"], ChangeWords.span),
            (["mac": "mini"], ChangeWords.allMacs), (["on": "pro"], ChangeWords.allMacs)
        ]
        for (extra, key) in invalid {
            let args: Args = ["topic": "change", "model": "new"]
            let a = await r.ask("show", args.merging(extra) { _, value in value })
            #expect(a.error?.code == .usage && a.error?.message == key)
        }
        let a = await r.ask("show", ["topic": "change", "model": "new"])
        #expect(a.error?.code == .failed && a.error?.message == ChangeWords.notAvailable)
    }

    @Test func logsNewNotesOnce() async throws {
        let r = try await Rig(history: ChangeHistory()); defer { r.done() }
        await r.server.router.noteChanges()
        await r.server.router.noteChanges()
        let events = try await r.ctx.db.events(from: .distantPast).filter { $0.kind == "usage" }
        #expect(events.map(\.text) == ["change_noted model=new measure=step code=more ratio=1.50"])
    }
}
