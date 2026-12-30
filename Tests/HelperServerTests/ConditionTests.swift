import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct ConditionTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private func made(locked: Bool? = false, lid: Bool? = false, mains: Bool? = true) -> MacCondition { var c = MacCondition(); c.screenLocked = locked; c.hasLid = lid.map { _ in true }; c.lidClosed = lid; c.displays = 1; c.otherDisplays = 0; c.onMains = mains; c.batteryPercent = 80; return c }

    @Test func onlyChangesAreKeptAndTheNewestOfEachPartStays() async throws {
        let r = try await Rig(); defer { r.done() }; let l = r.hub.links; #expect(try await l.note(made(), at: t0)["screen"] == t0)
        var c = made(); c.batteryPercent = 71; #expect(try await l.note(c, at: t0 + 60)["charging"] == t0, "the percentage alone is no change"); let since = try await l.note(made(locked: true), at: t0 + 120); #expect(since["screen"] == t0 + 120 && since["lid"] == t0)
        #expect(try await l.conditionChanges(from: t0 + 60, to: t0 + 999).filter { $0.part == .screen }.map(\.value) == ["unlocked", "locked"]); #expect(try await l.conditions(at: t0 + 100).first { $0.part == .screen }?.value == "unlocked"); #expect(try await l.conditions(at: t0 - 1).isEmpty)
        try await l.prune(now: t0 + LinkLog.longest + 9999); #expect(try await l.latestConditions().count == MacCondition.Part.allCases.count - 1, "how it is now is never forgotten"); #expect(try await l.conditions(at: t0 + 100).first { $0.part == .screen } == nil)
    }
    /// Mains or battery is already in `power/`, and is not written a second time.
    @Test func powerComesFromTheSeriesThatHasIt() async throws {
        let r = try await Rig(); defer { r.done() }; let l = r.hub.links; try await r.ctx.db.record("power/pro", 0, at: t0 - 60); try await r.ctx.db.record("power/pro", 1, at: t0 + 60); #expect(try await l.note(made(), at: t0)["power"] == t0 - 60); #expect(try await l.latestConditions().allSatisfy { $0.part != .power })
        #expect(try await l.note(made(), at: t0 + 70)["power"] == nil, "what is on record says something else, so since when is not known"); #expect(try await l.conditions(at: t0 + 30).first { $0.part == .power }?.words == "on mains power"); #expect(try await l.conditionChanges(from: t0 + 30, to: t0 + 99).filter { $0.part == .power }.map(\.value) == ["mains", "battery"])
    }
    @Test func timeWithoutTheHelperIsNotKnown() async throws {
        let r = try await Rig(); defer { r.done() }; let l = r.hub.links; _ = try await l.note(made(), at: t0); try await l.prepare(now: t0 + 500); #expect(try await l.latestConditions().allSatisfy { $0.value == nil }); let n = try await l.conditionChanges(from: t0 - 1, to: t0 + 999).count
        try await l.prepare(now: t0 + 600); #expect(try await l.conditionChanges(from: t0 - 1, to: t0 + 999).count == n, "said once"); #expect(try await l.note(made(), at: t0 + 700)["screen"] == t0 + 700)
    }
    @Test func theXcodeInUseIsSaidBesideIt() { let x = ToolVersion(id: AgentTools.xcode, title: "Xcode", version: "27.3", build: "27C47", kind: .developer, selected: true), old = ToolVersion(id: AgentTools.xcode + "#26.4", title: "Xcode", version: "26.4", kind: .developer, selected: false), sim = ToolVersion(id: AgentTools.simulator, title: "iOS simulator", version: "27.2", kind: .developer), t = Say.condition(made(), tools: [x, old, sim]); #expect(t.contains("Xcode 27.3 (27C47), iOS simulator 27.2") && !t.contains("26.4"), "\(t)"); #expect(!Say.condition(made()).contains("Xcode")) }
    @Test func anAgentIsToldWhatIsInTheWayAndWhy() async throws {
        let r = try await Rig(); defer { r.done() }; #expect(await r.ask("show", ["topic": "state", "mac": "pro"]).facts.first?.state == .unknown, "nothing read is not all well")
        var c = made(); c.restartedAt = Date().addingTimeInterval(-7200); r.w.condition = c; await r.fill(); let follow = Task { await r.hub.followCondition() }; defer { follow.cancel() }
        r.w.conditions.continuation.yield(); #expect(try await soon { await r.hub.me().condition?.since?["screen"] != nil }); let calm = await r.ask("show", ["topic": "state", "mac": "pro"])
        #expect(calm.text.contains("Screen unlocked") && calm.text.contains("Last restart") && !calm.text.contains("fail"), "\(calm.text)"); #expect(calm.facts.first?.health == nil && calm.facts.first?.values["restart_waiting"] == .null)
        c.screenLocked = true; c.weakCharge = .init(since: Date(), from: 62, to: 58); c.macUpdate = "macOS 27.3.1"; r.w.condition = c; r.w.conditions.continuation.yield(); #expect(try await soon { await r.hub.me().condition?.screenLocked == true })
        let bad = await r.ask("show", ["topic": "state", "mac": "pro"]); #expect(bad.text.contains("screen tests and screenshots fail") && bad.text.contains("62% has become 58%") && !bad.text.contains("MacOS") && bad.text.contains("does not say whether a restart is already waiting"), "\(bad.text)"); #expect(bad.facts.first?.health == .warning && bad.facts.first?.values["concerns"]?["screen"] != nil)
        let was = await r.ask("show", ["topic": "state", "since": "1h"]); #expect(was.text.contains("screen locked") && was.text.contains("battery falling while plugged in"), "\(was.text)"); #expect(await r.ask("show", ["topic": "state", "at": "2001-01-01T00:00:00Z"]).error?.code == .notFound)
        r.w.link = { _ in Answer(req: "x", text: "theirs") }; #expect(await r.ask("show", ["topic": "state", "mac": "mini", "since": "1h"]).text.contains("theirs"))
    }
}
