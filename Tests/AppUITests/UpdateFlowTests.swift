import Foundation
import Testing
import HelperCore
@testable import AppUI

@MainActor struct UpdateFlowTests {
    private func mac(_ build: String = "10", id: String = "pro", newest: String? = nil, source: Bool = true, job: UpdateJob? = nil) -> MacSnapshot {
        var m = MacSnapshot(id: id, title: id, state: .live), g = UpdateGlance(build: build, version: "1.0", hasSource: source); g.newest = newest.map { UpdateItem(build: $0, version: "1.1", url: "", length: 1, signature: "") }; g.job = job; m.update = g; return m
    }
    private func job(_ r: UpdateResult = .waiting, _ why: UpdateReason?) -> UpdateJob { UpdateJob(id: "r1", by: "codex", owner: why != .owner, build: "11", version: "1.1", macs: [UpdateMac(id: "pro", title: "pro", result: r, reason: why, from: "10", to: "11")]) }
    private func act(_ m: MacSnapshot?, _ others: [MacSnapshot] = [], _ p: UpdateFlow.Phase = .idle) -> UpdateFlow.Act? { UpdateFlow.line(m, others: others, phase: p)?.act }

    @Test func thereIsNoLineWithoutAnAddressOrANewVersion() {
        #expect(act(nil) == nil); #expect(act(mac(newest: "11", source: false)) == nil); #expect(act(mac()) == nil); #expect(act(mac(newest: "10")) == nil); #expect(act(mac(newest: "9")) == nil)
    }
    @Test func theLineSaysWhatAClickDoes() {
        #expect(act(mac(newest: "11")) == .update); #expect(act(mac(newest: "11", job: job(.waiting, .owner))) == .allow("r1")); #expect(act(mac(newest: "11", job: job(.waiting, .saving))) == UpdateFlow.Act.none); #expect(act(mac(newest: "11", job: job(.waiting, .switching))) == UpdateFlow.Act.none)
        #expect(act(mac(newest: "11", job: job(.putBack, .noAnswer))) == UpdateFlow.Act.none); #expect(act(mac("11", newest: "11"), [mac(id: "mini"), mac("11", id: "air")]) == .others)
        var away = mac(id: "mini"); away.state = .lastKnown; #expect(act(mac("11", newest: "11"), [away]) == nil); #expect(act(mac(newest: "11"), [], .working) == UpdateFlow.Act.none)
        #expect(UpdateFlow.line(mac(newest: "11"), others: [], phase: .idle)?.text.contains("1.1") == true)
    }
    @Test func lookingForAVersionIsNotCalledUpdating() {
        #expect(UpdateFlow.line(mac("11", newest: "11"), others: [], phase: .checking) == nil); #expect(act(mac(newest: "11"), [], .checking) == .update)
    }
    @Test func theFirstStartAfterSparkleFinishesTheUpdate() {
        #expect(UpdateFinish.need(mine: "11", was: "10", helper: "10") == .finish(was: true)); #expect(UpdateFinish.need(mine: "11", was: "10", helper: "11") == .finish(was: true)); #expect(UpdateFinish.need(mine: "10", was: "10", helper: "10") == .stale)
        #expect(UpdateFinish.need(mine: "11", was: nil, helper: "10") == .finish(was: false)); #expect(UpdateFinish.need(mine: "11", was: nil, helper: "11") == .none); #expect(UpdateFinish.need(mine: "11", was: nil, helper: nil) == .none)
    }
    @Test func everyReasonHasASentence() { for r in UpdateReason.allCases { #expect(UpdateFlow.problem(r)?.hasPrefix("Update.") == false) }; #expect(UpdateFlow.problem(nil) == nil) }
}
