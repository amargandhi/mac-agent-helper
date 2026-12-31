import Foundation
import Synchronization
import Testing
import HelperCore
@testable import AppUI

@Suite(.serialized) @MainActor struct SetupFirstReadTests {
    private final class Calls: Sendable {
        private let verbs = Mutex<[String]>([])
        func first(_ verb: String) -> Bool {
            verbs.withLock { list in
                let first = !list.contains(verb)
                list.append(verb)
                return first
            }
        }
        var all: [String] { verbs.withLock { $0 } }
    }

    @Test(arguments: ["config", "setup"])
    func aFailedFirstReadRecoversWhileSnapshotsStayLive(_ missing: String) async throws {
        let path = NSTemporaryDirectory() + "first-\(UUID().uuidString.prefix(10)).s"
        try #require(path.utf8.count <= 103)
        let calls = Calls()
        let report = try #require(SettingsPreview.first.report)
        let fleet = { var f = PreviewData.fleet(needs: false, bare: true); f.macs[0].update = UpdateGlance(build: "209912312359", version: "1", hasSource: false); return f }()
        let server = try TinyHelper(path) { q in
            if calls.first(q.verb), q.verb == missing {
                return Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Try again."))
            }
            switch q.verb {
            case "snapshot": return Answer(req: q.id, data: Wire.value(fleet))
            case "config": return Answer(req: q.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "setup": return Answer(req: q.id, data: Wire.value(report))
            default: return Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Unexpected request."))
            }
        }
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: path))
        let guide = SetupGuide(memory: nil)
        store.system.alerts = .on
        await store.model.refresh() // Already live before the window opens. No reconnect to trigger another read.
        try #require(store.model.connection == .live)
        await guide.load(store)
        try #require(store.model.connection == .live)
        // One normal poll, without sleeping, clicking or changing window visibility.
        await guide.look(store, others: false)
        #expect(guide.canGoOn)
        #expect(store.configProblem == nil && store.reportProblem == nil)
        #expect(calls.all.filter { $0 == missing }.count == 2)
        #expect(calls.all.allSatisfy { ["config", "setup", "snapshot"].contains($0) })
    }

    /// Holds the first set-up reading until the test lets it go.
    private final class Hold: Sendable {
        private let seen = Mutex(false), gate = DispatchSemaphore(value: 0)
        /// True once, for the first reading: it waits then.
        func takeFirst() -> Bool { seen.withLock { was in defer { was = true }; return !was } }
        func wait() { _ = gate.wait(timeout: .now() + 10) }
        func release() { gate.signal() }
        var arrived: Bool { seen.withLock { $0 } }
    }
    private static var fleet: FleetSnapshot { var f = PreviewData.fleet(needs: false, bare: true); f.macs[0].update = UpdateGlance(build: "209912312359", version: "1", hasSource: false); return f }

    /// The mini, 30 December 2026: the first reading was cancelled half-way, left no problem, and the page said "Checking…" for good.
    @Test func aFirstReadCancelledMidFlightIsAskedAgain() async throws {
        let path = NSTemporaryDirectory() + "cut-\(UUID().uuidString.prefix(10)).s"
        try #require(path.utf8.count <= 103)
        let hold = Hold(), report = try #require(SettingsPreview.first.report), fleet = Self.fleet
        let server = try TinyHelper(path) { q in
            switch q.verb {
            case "snapshot": return Answer(req: q.id, data: Wire.value(fleet))
            case "config": return Answer(req: q.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "setup": if hold.takeFirst() { hold.wait() }; return Answer(req: q.id, data: Wire.value(report))
            default: return Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Unexpected request."))
            }
        }
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: path)), guide = SetupGuide(memory: nil)
        store.system.alerts = .on
        await store.model.refresh(); try #require(store.model.connection == .live)
        let loading = Task { await guide.load(store) }
        for _ in 0..<250 where !hold.arrived { try await Task.sleep(for: .milliseconds(20)) }
        try #require(hold.arrived)
        store.window = SetupWindow(.done)      // the window changed while the reading was on its way: that reading is cancelled
        hold.release(); await loading.value
        #expect(!guide.canGoOn && store.reportProblem != nil)      // never a silent wait
        await guide.look(store, others: false)
        #expect(guide.canGoOn && store.reportProblem == nil)
    }

    /// Tries come further apart, and after half a minute the page says it still waits.
    @Test func aHelperThatNeverAnswersIsAskedLessOftenAndSaidToWait() async throws {
        let path = NSTemporaryDirectory() + "slow-\(UUID().uuidString.prefix(10)).s"
        try #require(path.utf8.count <= 103)
        let calls = Calls(), fleet = Self.fleet
        let server = try TinyHelper(path) { q in
            _ = calls.first(q.verb)
            switch q.verb {
            case "snapshot": return Answer(req: q.id, data: Wire.value(fleet))
            case "config": return Answer(req: q.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            default: return Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Try again."))
            }
        }
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: path)), guide = SetupGuide(memory: nil), t = Date()
        store.system.alerts = .on
        await store.model.refresh(); await guide.load(store)
        func setups() -> Int { calls.all.filter { $0 == "setup" }.count }
        await guide.look(store, others: false, now: t); #expect(setups() == 2)
        await guide.look(store, others: false, now: t.addingTimeInterval(1)); #expect(setups() == 2)      // the next try is 2 s later
        await guide.look(store, others: false, now: t.addingTimeInterval(2.5)); #expect(setups() == 3 && !guide.isWaitingLong)
        await guide.look(store, others: false, now: t.addingTimeInterval(31)); #expect(guide.isWaitingLong && !guide.canGoOn)
        #expect([1, 2, 3, 4, 5, 9].map(SetupGuide.firstReadPause) == [2, 4, 8, 16, 30, 30])
    }

    /// The first set-up opens by itself until it is done or answers of it are kept.
    @Test func theFirstRunIsSettledOnlyByDoneOrKeptAnswers() throws {
        let name = "first-run-\(UUID().uuidString)", m = try #require(UserDefaults(suiteName: name)); defer { m.removePersistentDomain(forName: name) }
        #expect(!SetupGuide.isFirstRunSettled(done: false, in: m) && SetupGuide.isFirstRunSettled(done: true, in: m))
        m.set(Data("{}".utf8), forKey: "setupDraft"); #expect(SetupGuide.isFirstRunSettled(done: false, in: m))
    }

    @Test(arguments: ["done", "set"])
    func retryKeepsTheFinalChoices(_ failedAction: String) async throws {
        let path = NSTemporaryDirectory() + "last-\(UUID().uuidString.prefix(10)).s"
        try #require(path.utf8.count <= 103)
        let calls = Calls(), report = try #require(SettingsPreview.first.report)
        let fleet = { var f = PreviewData.fleet(needs: false, bare: true); f.macs[0].update = UpdateGlance(build: "209912312359", version: "1", hasSource: false); return f }()
        let alerts = report.value("notify.on")?.bool != true
        let server = try TinyHelper(path) { q in
            switch q.verb {
            case "config": return Answer(req: q.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "setup": return Answer(req: q.id, data: Wire.value(report))
            case "snapshot": return Answer(req: q.id, data: Wire.value(fleet))
            case "setup-set":
                let action = q.args["action"]?.string ?? "missing"
                if action == "set", q.args["values"]?["notify.on"] != .bool(alerts) { _ = calls.first("wrong choice") }
                if calls.first(action), action == failedAction { return Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Try again.")) }
                return Answer(req: q.id)
            default: return Answer(req: q.id, outcome: .notDone, error: Failure(.failed, "Unexpected request."))
            }
        }
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: path)), guide = SetupGuide(memory: nil)
        // No change to login, no notification prompt. Only the simulated helper receives the setting.
        store.system.alerts = .on; store.system.login = .off
        await guide.load(store)
        try #require(guide.canGoOn)
        guide.go(.last); guide.set(store) { $0.alerts = alerts; $0.login = false }
        #expect(await !guide.finish(store))
        #expect(guide.page == .done && guide.endFailure != nil)
        #expect(guide.draft.alerts == alerts && guide.draft.login == false)
        #expect(await guide.finish(store))
        #expect(guide.endFailure == nil && guide.draft.alerts == nil && guide.draft.login == nil)
        #expect(calls.all == (failedAction == "done" ? ["done", "done", "set"] : ["done", "set", "set"]))
    }
}
