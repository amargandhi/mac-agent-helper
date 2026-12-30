import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
import Testing

@Suite struct UsageExchangeTests {
    private func receiver(_ r: Rig) async -> (Router, HistoryEngine) {
        let history = HistoryEngine(r.ctx, roots: [], usage: [], home: r.folder.path, rest: 0)
        var services = r.services
        services.history = history
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]
        await r.hub.refreshPeers()
        return (Router(hub: r.hub, ctx: r.ctx, services: services), history)
    }

    @Test(arguments: [true, false])
    func unchangedProjectsNeedNoWrite(bundled: Bool) async throws {
        let r = try await Rig(); defer { r.done() }
        let (router, history) = await receiver(r)
        let page = OrganisePage(book: "b", entries: [], next: 7, more: false, told: nil, toldMark: "same")
        try await router.fetchOrganised(from: "mini", first: page)
        let position = try await history.organiseCursor(of: "mini")
        #expect(position.book == "b" && position.after == 7 && position.told == "same")

        let calls = Counter()
        r.w.link = { request in
            calls.add()
            #expect(request.verb == "organise-page")
            #expect(request.args["book"] == "b" && request.args["after"] == 7 && request.args["told"] == "same")
            return Answer(req: request.id, raw: Wire.bytes(page))
        }
        let before = try await r.ctx.db.run("SELECT total_changes() n").first?["n"]?.int
        let changed = try await router.fetchOrganised(from: "mini", first: bundled ? page : nil)
        let after = try await r.ctx.db.run("SELECT total_changes() n").first?["n"]?.int
        #expect(before != nil && before == after)
        #expect(!changed && calls.count == (bundled ? 0 : 1))
    }

    @Test func ruleMatchesAndNewBooksSurviveAnEmptyPage() async throws {
        let r = try await Rig(); defer { r.done() }
        let (router, history) = await receiver(r)
        var page = OrganisePage(book: "b", entries: [], next: 7, more: false, told: ["rule/a": ["chat"]], toldMark: "a")
        try await Hardware.$given.withValue(.some(nil)) {
            try await router.fetchOrganised(from: "mini", first: page)
            #expect(try await r.ctx.db.run("SELECT chat FROM project_fit WHERE mac='mini'").first?["chat"]?.string == "chat")
            // An explicit empty set clears previous matches even without a new project entry.
            page.told = [:]; page.toldMark = "b"
            let changed = try await router.fetchOrganised(from: "mini", first: page)
            #expect(changed)
            #expect(try await r.ctx.db.run("SELECT chat FROM project_fit WHERE mac='mini'").isEmpty)
        }
        page.told = nil; page.next = 6
        try await router.fetchOrganised(from: "mini", first: page)
        #expect(try await history.organiseCursor(of: "mini").after == 7)
        page.book = "new"; page.next = 0
        try await router.fetchOrganised(from: "mini", first: page)
        let restarted = try await history.organiseCursor(of: "mini")
        #expect(restarted.book == "new" && restarted.after == 0 && restarted.told == "b")
    }

    @Test(arguments: ["runs", "organise"])
    func malformedExtraRetriesOnlyThatPageAndKeepsCorrections(bad: String) async throws {
        let r = try await Rig(); defer { r.done() }
        let (router, history) = await receiver(r)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 10)
        let at = Int(now.timeIntervalSince1970 - 120) * 1000
        var usage = UsagePage(book: "b", names: ["claude", "amber", "s"],
                              rows: "1 \(at) 0 1 -1 2 2 -1 1 0 5 0 0 0 5 0", next: 1, more: false,
                              coverage: .init(id: "mini", title: "Mini", complete: true, to: now - 60))
        try await history.addUsage(usage, from: "mini", now: now)
        #expect(try await r.ctx.db.run("SELECT key FROM usage_request WHERE key=1").count == 1)
        usage.rows = ""; usage.withdrawn = ["1"]; usage.next = 2
        usage.moved = ""; usage.movedNext = 3; usage.totals = []; usage.totalsNext = 4
        usage.coverage.to = now; usage.coverage.accountsComplete = true
        let runs = Wire.bytes(RunNotePage(book: "b", notes: [], next: 5, more: false, to: now, complete: true))
        let projects = Wire.bytes(OrganisePage(book: "b", entries: [], next: 6, more: false, told: nil, toldMark: "a"))
        let invalid = Data("{}".utf8)
        let reply = Router.joined(Wire.bytes(usage), [("runs", bad == "runs" ? invalid : runs),
                                                    ("organise", bad == "organise" ? invalid : projects)])
        let calls = Counter()
        r.w.link = { request in
            calls.add()
            if request.verb == "usage-page" {
                #expect(request.args["after"] == 1)
                return Answer(req: request.id, raw: reply)
            }
            #expect(request.verb == (bad == "runs" ? "run-page" : "organise-page"))
            return Answer(req: request.id, raw: bad == "runs" ? runs : projects)
        }
        await Hardware.$given.withValue(.some(nil)) { await router.fetchUsage() }
        #expect(calls.count == 2)
        #expect(try await r.ctx.db.run("SELECT key FROM usage_request WHERE key=1").isEmpty)
        let cursor = try await history.usageCursor(of: "mini")
        #expect(cursor.book == "b" && cursor.cursor == 2 && cursor.totals == 4)
        #expect(try await history.usageMoved(of: "mini", book: "b") == 3)
        #expect(try await history.runNotesCursor(of: "mini").cursor == 5)
        #expect(try await history.organiseCursor(of: "mini").after == 6)
        let saved = try await r.ctx.db.run("SELECT coverage FROM usage_peer WHERE mac='mini'").first?["coverage"]?.string
        let body = try #require(saved)
        let coverage = try Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(body.utf8))
        #expect(coverage.to == now && coverage.accountsComplete == true)
    }
}
