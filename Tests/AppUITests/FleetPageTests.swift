import Foundation
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct FleetPageTests {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [Request] = []
        func add(_ r: Request) { lock.withLock { requests.append(r) } }
        var all: [Request] { lock.withLock { requests } }
    }

    private func bench(_ answer: @escaping @Sendable (Request) -> Answer) throws -> (TinyHelper, Seen, SettingsStore) {
        let path = NSTemporaryDirectory() + "fleet-\(UUID().uuidString.prefix(8)).s", seen = Seen()
        let helper = try TinyHelper(path) { r in seen.add(r); return answer(r) }
        return (helper, seen, SettingsStore(model: AppModel(socket: path)))
    }

    @Test func leavingAndChangingMac() {
        let s = SettingsStore(model: .preview(.calm))
        #expect(s.aim == .here)
        s.fail("awake/display", Failure(.failed, "Test"))
        s.say("field/vpn.on", "Test"); s.say("history", "Keep")
        s.aim = .mac("mini")
        #expect(s.far == "mini" && s.problems.isEmpty && s.notes == ["history": "Keep"])
        s.aim = .all; s.leavePage()
        #expect(s.aim == .here && s.aim.args.isEmpty)
    }

    @Test func theReportGoesWithTheQuestion() async throws {
        let (helper, seen, s) = try bench { q in Answer(req: q.id, data: q.args["on"]) }
        defer { helper.stop() }
        s.live = ["awake": "pro", "vpn-state": "pro", "awake@air": "air"]
        s.aim = .mac("mini")
        #expect(await s.awake("awake/mode", "mode", ["mode": "on"]))
        let vpn = await s.vpn("vpn.only", ["action": "choose", "only": "claude"])
        #expect(vpn != nil)
        let calls = seen.all.filter { ["awake-set", "awake", "vpn", "vpn-state"].contains($0.verb) }
        #expect(calls.map(\.verb) == ["awake-set", "awake", "vpn", "vpn-state"])
        #expect(calls.allSatisfy { $0.args["on"] == "mini" && $0.args["on_exact"] == true })
        let read = try #require(calls.first { $0.verb == "awake" })
        #expect(read.args["choices"] == true)
        #expect(s.live["awake@mini"] == "mini" && s.live["vpn-state@mini"] == "mini")
        #expect(s.live["awake"] == "pro" && s.live["vpn-state"] == "pro" && s.live["awake@air"] == "air")
        s.aim = .mac("air")
        await s.look("vpn-state", ["on": "mini", "on_exact": true])
        #expect(s.live["vpn-state@air"] == nil)
    }

    /// The list of what a rule can wait for is kept by its mark, for each Mac on its own. A helper without marks is asked as before.
    @Test func theListOfChoicesIsKeptByItsMark() async throws {
        let (helper, seen, s) = try bench { q in
            let id = q.args["on"]?.string ?? "here", list: JSONValue = [["id": .string("drive:" + id)]]; if id == "old" { return Answer(req: q.id, data: ["choices": list]) }
            return Answer(req: q.id, data: q.args["have"] == .string("m-" + id) ? ["choicesMark": .string("m-" + id), "word": "kept"] : ["choicesMark": .string("m-" + id), "choices": list, "word": "sent"])
        }
        defer { helper.stop() }; let want: [String: JSONValue] = ["choices": true]
        for (key, args) in [("awake", want), ("awake@mini", want.merging(["on": "mini"]) { $1 })] {
            let id = key == "awake" ? "here" : "mini"; await s.look("awake", args); #expect(s.live[key]?["word"] == "sent")
            await s.look("awake", args); #expect(s.live[key]?["word"] == "kept" && s.live[key]?["choices"]?.items.first?["id"]?.string == "drive:" + id); #expect(seen.all.last?.args["have"]?.string == "m-" + id)
            await s.look("awake", args, fresh: true); #expect(s.live[key]?["word"] == "sent" && seen.all.last?.args["have"] == nil, "who is about to choose gets it anew")
        }
        for _ in 0..<2 { await s.look("awake", want.merging(["on": "old"]) { $1 }); #expect(seen.all.last?.args["have"] == nil && s.live["awake@old"]?["choices"]?.items.count == 1) }
        await s.look("awake"); #expect(seen.all.last?.args.isEmpty == true)
    }

    @Test func malformedKeepAwakeNumbersAreNotMenuChoices() {
        #expect(AwakeNumbers.battery(.null) == 0)
        #expect(AwakeNumbers.battery(20) == 20)
        #expect(AwakeNumbers.battery(20.5) == nil)
        #expect(AwakeNumbers.battery(nil) == nil)
        #expect(AwakeNumbers.duration(3600) == 60)
        #expect(AwakeNumbers.duration(604800) == 10080)
        #expect(AwakeNumbers.duration(604801) == nil)
        #expect(AwakeMore.length(600) == SettingsWords.length(minutes: 10))
        let missing = ScreenCard.detail(.init(want: .off, on: false, offAfter: nil))
        for invalid in [Double.greatestFiniteMagnitude, Double(Int.max), -1, .infinity, .nan] {
            #expect(AwakeNumbers.battery(.number(invalid)) == nil)
            #expect(AwakeNumbers.duration(.number(invalid)) == nil)
            #expect(AwakeMore.length(invalid) == FleetWords.unknown)
            #expect(ScreenCard.detail(.init(want: .off, on: false, offAfter: invalid)) == missing)
        }
    }

    @Test func aLateLocalPollDoesNotUndoAScreenChange() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream(), resume = DispatchSemaphore(value: 0)
        let (helper, seen, s) = try bench { q in
            signal.yield(())
            _ = resume.wait(timeout: .now() + 5)
            return Answer(req: q.id, data: ["screen": ["want": "off"], "choicesMark": "same"])
        }
        defer { helper.stop() }
        s.live["awake"] = ["screen": ["want": "off"], "choices": [], "choicesMark": "same"]
        let poll = Task {
            defer { signal.finish() }
            await s.look("awake", ["choices": true], watching: true)
        }
        for await _ in started { break }
        s.live["awake"] = ["screen": ["want": "work"], "choices": [], "choicesMark": "same"]
        resume.signal()
        await poll.value
        #expect(seen.all.first?.args["have"] == "same")
        #expect(s.live["awake"]?["screen"]?["want"] == "work")
    }

    @Test func changingMacWhileTheFirstOneAnswers() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream(), resume = DispatchSemaphore(value: 0)
        let (helper, seen, s) = try bench { q in
            if q.verb == "vpn" { signal.yield(()); _ = resume.wait(timeout: .now() + 5) }
            return Answer(req: q.id, text: "mini", data: q.args["on"])
        }
        defer { helper.stop() }
        s.aim = .mac("mini")
        let work = Task {
            defer { signal.finish() }
            await s.vpn("vpn.drop", ["action": "configure", "block_if_down": true])
        }
        for await _ in started { break }
        s.aim = .mac("air")
        resume.signal()
        await work.value
        let read = try #require(seen.all.first { $0.verb == "vpn-state" })
        #expect(read.args["on"] == "mini" && read.args["on_exact"] == true)
        #expect(s.live["vpn-state@mini"] == "mini" && s.live["vpn-state@air"] == nil)
        #expect(s.notes["vpn.drop"] == nil)
    }

    @Test(arguments: [Outcome.partial, .notDone])
    func oneChangeAndOnlyTheAwayMacAgain(_ outcome: Outcome) async throws {
        let data = SettingsPreview.combined(.awake).data
        let (helper, seen, s) = try bench { q in
            Answer(req: q.id, outcome: outcome, data: data, error: outcome == .notDone ? Failure(.peerDown, "Away") : nil)
        }
        defer { helper.stop() }
        s.aim = .all
        let f = try #require(FleetOutcome(SettingsPreview.combined(.awake))?.settings)
        let display = try #require(f["awake.display"])
        #expect(await s.fleet(display, to: true))
        #expect(seen.all.count == 1)
        let change = try #require(seen.all.first)
        #expect(change.verb == "awake-set" && change.args == ["action": "set", "name": "display", "value": true, "on": "all"])
        #expect(s.problems.isEmpty && s.settings(.awake)?["awake.display"]?.state == .mixed)
        let said = try #require(s.fleetSaid[.awake])
        #expect(said.result("pro")?.result == .done && said.result("mini")?.result == .refused)
        let air = try #require(said.result("air"))
        #expect(FleetWords.result(air) == FleetWords.asleep)
        #expect(said.outcome.again == ["air"])
        await s.tryAgain(.awake)
        #expect(seen.all.count == 2)
        let retry = try #require(seen.all.last)
        #expect(retry.verb == change.verb)
        #expect(retry.args == ["action": "set", "name": "display", "value": true, "on": .array(["air"]), "on_exact": true])
    }

    @Test func noMacListIsAnOrdinaryProblem() async throws {
        let (helper, seen, s) = try bench { q in Answer(req: q.id, outcome: .notDone, error: Failure(.notMet, "No list")) }
        defer { helper.stop() }
        s.aim = .all
        let v = try #require(FleetOutcome(SettingsPreview.combined(.vpn))?.settings?["vpn.app/claude"])
        let ok = await s.fleet(v, to: false)
        #expect(!ok && s.problems[v.id]?.code == .notMet && s.fleetSaid.isEmpty)
        #expect(seen.all.first?.args["apps"]?["claude"] == false)
    }

    @Test func picturesUseTheHelperValues() async throws {
        let s = SettingsStore(model: .preview(.calm))
        s.aim = .all
        await s.watchPage(.awake, on: .all); await s.watchPage(.vpn, on: .all)
        let a = try #require(s.settings(.awake)), v = try #require(s.settings(.vpn))
        #expect(a["awake.display"]?.on == ["mini"])
        #expect(a["awake.battery_min"]?.macs.map(\.mac) == ["pro", "air"])
        #expect(v.macs.first { $0.id == "air" }?.need == .file)
        #expect(v["vpn.server"]?.macs.map(\.mac) == ["mini", "air"])
        #expect(s.live["awake@mini"]?["hasBattery"] == false && s.live["vpn-state@mini"]?["server"] == "pro")
    }
}
