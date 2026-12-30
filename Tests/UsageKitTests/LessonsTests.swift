import Foundation
import Testing
import HelperCore
@testable import UsageKit

private func json(_ s: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any] }

/// Faults that T3 Code had to mend (github.com/pingdotgg/t3code, read on 27 December 2026), looked for here.
@Suite struct LessonsTests {
    let clock = Clock()
    let sam = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", plan: "plus")
    private func engine(_ p: FakeProbe) throws -> UsageEngine {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lessons-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: dir.appending(path: "t.sqlite").path)), clock = clock
        return UsageEngine(c, probes: { _ in [p] }, clock: { clock.now })
    }

    /// Codex takes the plan it names from the saved sign-in, which can be from before a change of plan. The answer about limits has the one of now.
    @Test func thePlanIsTheOneTheLimitsAreFor() async throws {
        guard case .read(let w, _, let t) = CodexProbe.limits(json(#"{"result":{"rateLimits":{"limitId":"codex","planType":"pro","primary":{"usedPercent":20,"windowDurationMins":10080,"resetsAt":1800300000}}}}"#)) else { Issue.record("not read"); return }
        #expect(t.plan == "pro")
        for none in [#""planType":null,"#, #""planType":"unknown","#, ""] { if case .read(_, _, let t) = CodexProbe.limits(json(#"{"result":{"rateLimits":{"limitId":"codex",\#(none)"primary":{"usedPercent":20,"windowDurationMins":300}}}}"#)) { #expect(t.plan == nil) } else { Issue.record("not read") } }
        let p = FakeProbe(sam, .read(w, source: "s", terms: t), slot: "codex:default"), e = try engine(p)
        #expect(await e.accounts(fresh: true).first?.plan == "pro")
        // Only who is signed in is asked, or the limits fail: the old name of the sign-in does not come back.
        clock.pass(310); _ = await e.accounts(fresh: false); while await e.isChecking { try await Task.sleep(for: .milliseconds(5)) }; #expect(await e.accounts(fresh: false).first?.plan == "pro")
        p.set(.failed("x")); clock.pass(1000); #expect(await e.accounts(fresh: true).first?.plan == "pro")
        // An older Codex names no plan with its limits, so the sign-in's counts.
        p.set(.read(w, source: "s")); clock.pass(1000); #expect(await e.accounts(fresh: true).first?.plan == "plus")
    }

    @Test func aChatThatRepeatsAnOldFigureIsNotNewer() {
        let read = clock.now, reset = read.addingTimeInterval(300_000), five = read.addingTimeInterval(9000)
        func w(_ id: String, _ used: Double, _ r: Date, _ s: Double) -> LimitWindow { .init(id: id, title: id, usedPercent: used, resetsAt: r, durationSeconds: s) }
        let old = Schedule.after(AccountRow(id: "codex/a", provider: .codex), .read([w("5h", 30, five, 18_000), w("week", 40, reset, 604_800)], source: "s"), now: read)
        func seen(_ a: Double, _ b: Double, after: Double = 60, five: Date? = nil) -> [Double?]? {
            func side(_ u: Double, _ m: Int, _ r: Date) -> [String: Any] { ["usedPercent": u, "windowDurationMins": m, "resetsAt": r.timeIntervalSince1970] }
            let at = read.addingTimeInterval(after)
            return SeenLimits.add([.init(name: "codex", at: at, set: ["primary": side(a, 300, five ?? self.clock.now.addingTimeInterval(9000)), "secondary": side(b, 10_080, reset.addingTimeInterval(1))])], to: old, now: at)?.windows.map(\.usedPercent)
        }
        #expect(seen(31, 41) == [31, 41]); #expect(seen(30, 40) == [30, 40], "the same is no step back")
        #expect(seen(31, 39) == nil, "less of the same week"); #expect(seen(29, 41) == nil, "less of the same five hours")
        #expect(seen(2, 41, after: 9100, five: read.addingTimeInterval(27_000)) == [2, 41], "a new five hours starts low")
        #expect(seen(99, 41, after: 9100) == nil, "written after its own reset")
    }

    @Test func claudeNamesTheLimitOfOneModelInTwoWays() {
        let w = ClaudeLimits.windows(json(#"{"five_hour":{"utilization":54},"seven_day":{"utilization":18.4},"model_scoped":[{"display_name":"Fable","utilization":73,"resets_at":"2026-12-28T08:59:00Z"},{"display_name":"Ghost","utilization":null},{"utilization":4}]}"#))
        #expect(w.map(\.id) == ["5h", "week", "week-fable"] && w.last?.usedPercent == 73 && w.last?.title == "Week, Fable" && w.last?.resetsAt != nil, "\(w)")
        // In both lists: once, and the figure of the one that has it.
        let both = ClaudeLimits.windows(json(#"{"limits":[{"kind":"weekly_scoped","group":"weekly","percent":12,"scope":{"model":{"display_name":"Fable"}}},{"kind":"weekly_scoped","group":"weekly","percent":null,"scope":{"model":{"display_name":"Opus"}}},{"kind":"weekly_scoped","group":"weekly","percent":5,"scope":{"model":{"display_name":"Haiku"},"surface":"Web"}}],"model_scoped":[{"display_name":"Fable","utilization":13},{"display_name":"Opus","utilization":7},{"display_name":"Haiku","utilization":6}]}"#))
        #expect(both.map(\.id) == ["week-fable", "week-haiku-on-web", "week-opus"] && both.map(\.usedPercent) == [12, 5, 7], "\(both)")
    }

    /// A company account with a budget in money and no other limit is no failure of ours, and is not asked twice as hard for it.
    @Test func aBudgetInMoneyIsNotAnAnswerThatCannotBeRead() {
        func answer(_ s: String) -> LimitsResult { ClaudeProbe.limits(fromControl: json(#"{"response":{"response":{"rate_limits_available":true,"rate_limits":\#(s)}}}"#)) }
        guard case .unavailable(_, let t) = answer(#"{"five_hour":null,"seven_day":null,"spend":{"enabled":true,"percent":9},"extra_usage":{"is_enabled":true,"utilization":9.2}}"#) else { Issue.record("said as a failure"); return }
        #expect(t?.paid == true)
        for s in [#"{"five_hour":null,"seven_day":null}"#, #"{"spend":{"enabled":true}}"#, #"{"five_hour":{"utilization":"9"},"seven_day":null,"spend":{"enabled":true}}"#] { guard case .failed = answer(s) else { Issue.record("\(s)"); continue } }
        guard case .read(let w, _, _) = answer(#"{"five_hour":{"utilization":12},"seven_day":null,"spend":{"enabled":true}}"#) else { Issue.record("not read"); return }; #expect(w.map(\.usedPercent) == [12])
    }

    /// A limit that was reset is looked at once more soon after, not at the next ordinary check.
    @Test func aResetIsLookedAtOnce() {
        let t = clock.now; func w(_ reset: Double) -> LimitWindow { .init(id: "5h", title: "5 hours", usedPercent: 100, resetsAt: t.addingTimeInterval(reset), durationSeconds: 18_000) }
        var a = Schedule.after(AccountRow(id: "x", provider: .claude), .read([w(120)], source: "s"), now: t)
        func due(_ s: Double) -> Bool { Schedule.due(a, fresh: false, every: 15, now: t.addingTimeInterval(s)) }
        #expect(!due(120) && !due(179) && due(180) && due(300))
        // The provider still gives the period that has ended: asked once, then as usual.
        a = Schedule.after(a, .read([w(120)], source: "s"), now: t.addingTimeInterval(190)); #expect(!due(260) && !due(1089) && due(1090))
        a = Schedule.after(a, .read([w(1000)], source: "s"), now: t.addingTimeInterval(1090)); #expect(!due(1200), "it was over when it was read")
        a = Schedule.after(a, .read([w(2000)], source: "s"), now: t.addingTimeInterval(1970)); #expect(!due(2059) && due(2060))
        a = Schedule.after(a, .refused("Too often."), now: t.addingTimeInterval(1990)); #expect(!due(2200), "a wait that was asked for is kept")
        a.notBefore = nil; a.failures = 1; #expect(!due(2200), "and so are the waits after a failure")
    }
}
