import Foundation
@testable import HelperCore
import Testing
@testable import AppUI

struct InstallRunTests {
    private func line(_ stage: String, _ rest: String = #""state":"done","ms":1500,"text":"Done.""#) -> String { #"{"schema":"agentbar-install/1","mac":"me","stage":"\#(stage)",\#(rest)}"# }
    private func short(_ all: [InstallRun.Update]) -> [String] { all.map { switch $0 { case .stage(let e): "\(e.stage.rawValue) \(e.state)"; case .ended(let r): r.outcome.rawValue } } }

    @Test func theNextStageIsTheOneThatRuns() {
        var r = InstallLines(stages: InstallStage.thisMac)
        #expect(short(r.begin()) == ["check running"])
        #expect(short(r.read(line("undo"))) == ["undo done", "check running"])       // an earlier run was settled first
        #expect(short(r.read(line("check"))) == ["check done", "copy running"])
        #expect(r.read("Something else") == []); #expect(r.read(line("polish")) == []); #expect(r.read(#"{"schema":"other/1","stage":"copy"}"#) == [])
        for s in ["copy", "stop", "switch"] { _ = r.read(line(s)) }
        #expect(short(r.read(line("start"))) == ["start done", "open running"])
        #expect(short(r.read(line("open"))) == ["open done"])
        #expect(r.read(line("total", #""state":"done","ms":8400,"result":"updated","from":"1","to":"2""#)) == [.ended(.init(outcome: .updated, from: "1", to: "2", seconds: 8.4))])
        #expect(r.end() == [])
    }

    @Test func aFailureKeepsItsReasonToTheEnd() {
        var r = InstallLines(stages: InstallStage.thisMac); _ = r.begin()
        let why = InstallFailure(reason: .loginItems, message: "The helper is held back.", fix: "Allow it.")
        #expect(r.read(line("start", #""state":"failed","ms":10,"error":"The helper is held back.","fix":"Allow it.","reason":"login_items""#)) == [.stage(.init(stage: .start, state: .failed, seconds: 0.01, failure: why))])
        #expect(short(r.read(line("undo"))) == ["undo done"])                         // nothing runs after it
        #expect(r.read(line("total", #""state":"failed","ms":20,"result":"restored""#)) == [.ended(.init(outcome: .restored, seconds: 0.02, failure: why))])
    }

    @Test func anInstallerThatGoesAwayIsUnfinished() {
        var r = InstallLines(stages: InstallStage.otherMac); _ = r.begin(); _ = r.read(line("connect"))
        guard case .ended(let e)? = r.end().last else { Issue.record("no end"); return }
        #expect(e.outcome == .unfinished); #expect(e.failure?.reason == .other); #expect(!e.outcome.worked)
    }

    @Test func aMissingInstallerChangesNothing() async {
        var got: [InstallRun.Update] = []
        for await u in InstallRun.told(LocalInstall.run(URL(fileURLWithPath: "/nowhere/deploy.sh"), []), stages: [.check]) { got.append(u) }
        #expect(short(got) == ["check running", "unchanged"])
    }

    @Test func whatOpeningThisCopyOffers() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "need-" + UUID().uuidString), home = root.appending(path: "home"), apps = root.appending(path: "Applications")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ place: URL, _ build: String, id: String = "com.agenthelper.app") throws {
            try FileManager.default.createDirectory(at: place.appending(path: "Contents"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleVersion": build], format: .xml, options: 0).write(to: place.appending(path: "Contents/Info.plist"))
        }
        func need(_ u: URL) -> InstallNeed { .of(u, applications: apps, home: home) }
        let mine = root.appending(path: "Downloads/Mac Agent Helper.app"), there = apps.appending(path: "Agent Helper.app"), job = home.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist")
        try app(mine, "202612260100")
        #expect(need(mine) == .install); #expect(need(root.appending(path: "out/debug")) == .none)
        try app(there, "202612250100")
        #expect(need(mine) == .update(from: "202612250100", to: "202612260100")); #expect(need(there) == .install)      // dragged there by hand, on a Mac that never had it
        try app(there, "202612260100"); #expect(need(mine) == .install); try app(there, "202612250100")      // and then the one still in the disk image is opened
        let kept = home.appending(path: "Library/Application Support/AgentHelper"); try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true); try Data("{}".utf8).write(to: kept.appending(path: "config.json"))
        #expect(need(there) == .repair)
        try app(there, "202612260100"); #expect(need(mine) == .repair); try app(there, "202612250100")
        try FileManager.default.createDirectory(at: job.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: job)
        #expect(need(there) == .none)
        try app(there, "202612270100"); #expect(need(mine) == .older(installed: "202612270100"))
        try app(there, "202612260100"); #expect(need(mine) == .same)
        try app(there, "202612260100", id: "com.example.other"); #expect(need(mine) == .install)
    }

    @Test func madeUpUpdatesArriveInOrder() async {
        let all: [InstallRun.Update] = [.stage(.init(stage: .check, state: .running)), .ended(.init(outcome: .installed, seconds: 1))]
        var got: [InstallRun.Update] = []; for await u in InstallRun.made(up: all) { got.append(u) }
        #expect(got == all)
    }

    /// The panel's Start helper, when macOS has no such job: the installer's own words say what happened, and only a real success passes.
    @Test @MainActor func aMissingJobIsPutBack() async {
        func end(_ o: InstallResult.Outcome, _ f: InstallFailure? = nil) -> AsyncStream<InstallRun.Update> { InstallRun.made(up: [.stage(.init(stage: .start, state: .running)), .ended(.init(outcome: o, seconds: 1, failure: f))]) }
        for o in [InstallResult.Outcome.repaired, .same] { await #expect(throws: Never.self) { try await PanelActions.putBack(end(o)) } }
        let held = InstallFailure(reason: .loginItems, message: "macOS is not letting the helper start.", fix: "Allow it.")
        await #expect { try await PanelActions.putBack(end(.waiting, held)) } throws: { ($0 as? Failure)?.message == held.message && ($0 as? Failure)?.fix == held.fix }
        for s in [end(.unfinished), InstallRun.made(up: [])] { await #expect(throws: Failure.self) { try await PanelActions.putBack(s) } }
    }
}
