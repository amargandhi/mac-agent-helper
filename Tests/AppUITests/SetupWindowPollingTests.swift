import Foundation
import HelperCore
import Synchronization
import Testing
@testable import AppUI

@MainActor struct SetupWindowPollingTests {
    @Test func onlyAnUncoveredWindowStartsANewVisit() throws {
        let guide = SetupGuide(memory: nil)
        #expect(guide.visit == nil)
        guide.sight(ordered: false, minimised: false, visible: true)
        #expect(guide.visit == nil)
        guide.sight(ordered: true, minimised: false, visible: true)
        let first = try #require(guide.visit)
        guide.sight(ordered: true, minimised: false, visible: true)
        #expect(guide.visit == first)
        guide.sight(ordered: true, minimised: true, visible: true)
        #expect(guide.visit == nil)
        guide.sight(ordered: true, minimised: false, visible: false)
        #expect(guide.visit == nil)
        guide.sight(ordered: true, minimised: false, visible: true)
        let second = try #require(guide.visit)
        #expect(second != first)
        guide.sight(ordered: true, minimised: false, visible: false)
        #expect(guide.visit == nil)
    }

    @Test func returningFromSystemSettingsChecksARefusedDriveOnceWhenVisible() {
        let guide = SetupGuide(page: .side(.refused), draft: SetupDraft())
        #expect(guide.shouldRecheckDrive(activated: true) == false)
        guide.sight(ordered: true, minimised: false, visible: true)
        #expect(guide.shouldRecheckDrive(activated: false))
        #expect(guide.shouldRecheckDrive(activated: false) == false)
        #expect(guide.shouldRecheckDrive(activated: true))
        guide.sight(ordered: true, minimised: true, visible: false)
        #expect(guide.shouldRecheckDrive(activated: true) == false)
        guide.go(.ask(.history))
        guide.sight(ordered: true, minimised: false, visible: true)
        #expect(guide.shouldRecheckDrive(activated: false) == false)
    }

    private final class Reads: Sendable {
        private let pages = Mutex<[String]>([])
        func record(_ request: Request) -> Int {
            pages.withLock {
                let window = request.args["window"]
                $0.append(window == .null ? "closed" : window?["page"]?.string ?? "missing")
                return $0.count
            }
        }
        var all: [String] { pages.withLock { $0 } }
    }

    @Test(.timeLimit(.minutes(1))) func coverDuringSleepStopsBothLoopsAndReturnReadsBeforeSleeping() async throws {
        let path = NSTemporaryDirectory() + "sight-\(UUID().uuidString.prefix(8)).s"
        try #require(path.utf8.count <= 103)
        let reads = Reads(), report = try #require(SettingsPreview.first.report)
        let fleet = PreviewData.fleet(needs: false, bare: true)
        let server = try TinyHelper(path) { request in
            switch request.verb {
            case "config": return Answer(req: request.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "snapshot": return Answer(req: request.id, data: Wire.value(fleet))
            case "setup":
                let number = reads.record(request)
                var current = report
                if number > 1 {
                    current.progress = SetupProgress(agent: "test", run: nil, step: "Step \(number)", startedAt: Date(timeIntervalSince1970: 100), at: Date(timeIntervalSince1970: 101))
                }
                return Answer(req: request.id, data: Wire.value(current))
            default: return Answer(req: request.id, outcome: .notDone, error: Failure(.failed, "Unexpected request."))
            }
        }
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: path)), guide = SetupGuide(memory: nil)
        store.system.alerts = .on
        func show() { guide.sight(ordered: true, minimised: false, visible: true) }
        func cover() { guide.sight(ordered: true, minimised: false, visible: false) }

        show()
        let first = try #require(guide.visit)
        await guide.live(store, visit: first) {
            #expect(reads.all == ["ask"])
            cover()
        }
        try #require(guide.canGoOn)
        #expect(reads.all == ["ask"])
        let revision = store.report?.revision
        show()
        let second = try #require(guide.visit)
        await guide.live(store, visit: first) { Issue.record("A superseded visit restarted"); cover() }
        await guide.live(store, visit: second) {
            #expect(store.report?.progress?.step == "Step 2")
            #expect(store.report?.revision == revision)
            #expect(guide.page == .agent)
            cover()
        }
        #expect(reads.all == ["ask", "ask"])

        show()
        let third = try #require(guide.visit)
        await store.shows(guide.window) // SetupRoot sends the changed page.
        var ticks = 0
        await guide.liveAgent(store, visit: third) {
            ticks += 1
            if ticks == 2 { cover(); show() } // SwiftUI need not render the intervening hidden state.
            if ticks > 2 { cover() }
        }
        #expect(ticks == 2)
        #expect(reads.all == ["ask", "ask", "agent", "agent"])
        await store.shows(nil)
        #expect(reads.all.last == "closed")
    }
}
