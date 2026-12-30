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
