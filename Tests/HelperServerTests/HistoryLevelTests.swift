import Foundation
import HelperCore
import Testing
@testable import HelperServer

private struct LevelCopies: CopyService, OriginalsService {
    var folders = OriginalsPlaces(place: nil, connected: false, folders: [])
    var report: OriginalsStatus?
    func places() async -> OriginalsPlaces { folders }
    func originals() async -> OriginalsStatus? { report }
    func status() async -> CopiesStatus { var s = CopiesStatus(); s.originals = report; return s }
    func accept(_ why: String) async throws -> CopyJob { throw Router.noCopies }
    func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { await status() }
    func stop() async {}
    func look() async -> Bool { false }
    func check(_ place: StorageRoot) async throws { throw Router.noCopies }
    func leave() async throws -> CopiesStatus { throw Router.noCopies }
    func restore(_ version: String, to folder: URL) async throws -> URL { throw Router.noCopies }
    func lines(_ version: String, _ line: @escaping @Sendable (Data) -> Void) async throws { throw Router.noCopies }
    func deleteExpired() async throws -> Int { throw Router.noCopies }
    func week(_ span: DateInterval) async throws -> HistoryWeek { throw Router.noCopies }
}

@Suite struct HistoryLevelTests {
    private func router(_ r: Rig, _ copies: LevelCopies) -> Router {
        var services = r.server.router.s
        services.copies = copies
        return Router(hub: r.hub, ctx: r.ctx, services: services)
    }

    @Test func onlyTheOwnerCanChooseAll() async throws {
        let r = try await Rig(); defer { r.done() }
        let access = await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage"])], as: Rig.app)
        try #require(access.error == nil)
        let server = router(r, LevelCopies()), store = r.hub.setupStore
        func set(_ values: [String: JSONValue], as peer: PeerInfo = Rig.agent) async -> Answer {
            await server.answer(Request(verb: "history-set", args: ["action": "set", "values": .object(values)], caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: peer)
        }
        let before = try await store.choices(), marks = try await store.marks()
        #expect(await set(["level": "all", "hours": 3]).error?.code == .ownerOnly)
        #expect(try await store.choices() == before)
        #expect(try await store.marks() == marks)
        for level in ["light", "core", "all"] {
            let a = await set(["level": .string(level)], as: level == "all" ? Rig.app : Rig.agent)
            #expect(a.error == nil)
            #expect(try await store.choices()["history.level"]?.string == level)
            #expect(await r.ask("history").data?["level"]?.string == level)
        }
    }

    @Test(arguments: [true, false]) func firstLevel(saved: Bool) async throws {
        let r = try await Rig(); defer { r.done() }
        let store = r.hub.setupStore
        try await r.ctx.db.run("DELETE FROM kv WHERE k='history.first_level'")
        if saved {
            try await store.save(SetupChange(by: "owner", person: true, run: nil, what: "test", fields: [.init("history.on", before: nil, after: true)]), keep: ["history.on"])
        }
        try await store.prepare(existing: saved)
        #expect(await r.ask("history").data?["level"]?.string == (saved ? "light" : "core"))
    }

    @Test(arguments: [-1, 0, 1]) func narrowing(offset: Int) {
        let at = Date(timeIntervalSince1970: 100)
        var plan = HistoryPlan(["history.level": "all", "history.data": .array(["chats"])])
        plan.narrow(["history.level": .init(by: .person, name: "owner", at: at),
                     "history.data": .init(by: .person, name: "owner", at: at.addingTimeInterval(Double(offset)))])
        #expect(plan.narrows == (offset >= 0))
    }

    /// The same exclusion sent again with a new level is a choice made with it, so it holds for the readable folders too.
    @Test func anExclusionSentAgainWithTheLevelHolds() async throws {
        let r = try await Rig(); defer { r.done() }
        let server = router(r, LevelCopies()), store = r.hub.setupStore
        func set(_ values: [String: JSONValue]) async -> Answer { await server.answer(Request(verb: "history-set", args: ["action": "set", "values": .object(values)], caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: Rig.app) }
        func plan() async throws -> HistoryPlan { var p = HistoryPlan(try await store.choices()); p.narrow(try await store.marks()); return p }
        #expect(await set(["history.data_codex": "none"]).error == nil)
        try await r.ctx.db.run("UPDATE setup_mark SET at=at-100")
        #expect(await set(["level": "light"]).error == nil); #expect(try await !plan().narrows, "chosen before the level")
        try await r.ctx.db.run("UPDATE setup_mark SET at=at-100")
        #expect(await set(["level": "all", "history.data_codex": "none"]).error == nil)
        let p = try await plan(); #expect(p.level == .all && p.narrows && p.keep[.codex] == [])
        // And alone, after the level.
        try await r.ctx.db.run("UPDATE setup_mark SET at=at-100 WHERE field<>'history.level'"); #expect(try await !plan().narrows)
        #expect(await set(["history.data_codex": "none"]).error == nil); #expect(try await plan().narrows)
    }

    @Test func countsOnlyForToolsFound() async throws {
        let r = try await Rig(); defer { r.done() }
        var tool = OriginalsTool(id: "codex", title: "Codex")
        tool.found = 3
        tool.saved = 2
        var status = OriginalsStatus(level: .core)
        status.tools = [tool, OriginalsTool(id: "absent", title: "Absent", state: "none")]
        let server = router(r, LevelCopies(report: status))
        let a = await server.answer(Request(verb: "history", caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: Rig.agent)
        #expect(a.text.contains("Codex: 2 of 3 files are saved") && !a.text.contains("Absent"))
    }

    @Test func originalsRead() async throws {
        let r = try await Rig(); defer { r.done() }
        #expect(await r.ask("history", ["what": "originals"]).error?.code == .appDown)
        #expect(await r.ask("history", ["what": "other"]).error?.code == .usage)
        #expect(await r.ask("history", ["what": .null]).error?.code == .usage)
        let folder = OriginalsFolder(mac: "pro", tool: "codex", level: .core, path: "/x/a b", mine: true)
        func read(_ places: OriginalsPlaces) async -> Answer {
            let server = router(r, LevelCopies(folders: places))
            return await server.answer(Request(verb: "history", args: ["what": "originals"], caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: Rig.agent)
        }
        var places = OriginalsPlaces(place: nil, connected: false, folders: [])
        #expect(await read(places).outcome == .notDone)
        places.place = "ssd"
        #expect(await read(places).outcome == .notDone)
        places.connected = true
        places.folders = [folder]
        let a = await read(places)
        #expect(a.text == "pro  codex  core  \"/x/a b\"")
        #expect(a.data == Wire.value(places))
    }
}
