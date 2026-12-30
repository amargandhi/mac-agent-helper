import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
import Testing

/// Two Macs, each with its own real history, joined by a link that carries a question as SSH does.
@Suite struct RunPeerTests {
    private func router(_ r: Rig, _ h: HistoryEngine) -> Router { let w = r.w; return Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: h, proxy: FakeProxy(w: w))) }
    private func line(_ id: String, _ time: Date, _ session: String, _ cwd: String) -> String {
        #"{"parentUuid":null,"isSidechain":false,"cwd":"\#(cwd)","sessionId":"\#(session)","entrypoint":"t3-code","version":"2.0.1","message":{"model":"amber","id":"m\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"Done with the orchard."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5}},"requestId":"q\#(id)","type":"assistant","uuid":"u\#(id)","timestamp":"\#(time.ISO8601Format())"}"# + "\n"
    }
    private func engine(_ r: Rig, _ home: String, _ text: String) async throws -> (HistoryEngine, URL) {
        let chats = FileManager.default.temporaryDirectory.appending(path: "runs-" + UUID().uuidString); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); try Data(text.utf8).write(to: chats.appending(path: "a.jsonl"))
        return (HistoryEngine(r.ctx, roots: [chats], usage: [UsageRoot(url: chats, folder: "claude:default")], home: home, rest: 0), chats)
    }
    /// Counts what is new, and joins nothing.
    private func count(_ h: HistoryEngine) async { _ = await h.countUsage(deadline: 20) }
    private func ask(_ r: Router, _ args: Args = ["titles": true]) async throws -> RunFactPage { let a = await r.answer(Request(verb: "run-facts", args: args, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent); return try Wire.decoder().decode(RunFactPage.self, from: Wire.encoder().encode(#require(a.data, "\(a.text)"))) }

    @Test func anotherMacsRunsComeWithTheirReadingsAndStayWhenItIsOff() async throws {
        let near = try await Rig(), far = try await Rig(); defer { near.done(); far.done() }; let now = Date(), start = now.addingTimeInterval(-7200)
        try await near.ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }; try await far.ctx.config.update { $0.macID = "mini"; $0.macTitle = "Mini" }
        let (mine, a) = try await engine(near, "/Users/made-up-pro", line("1", start, "s1", "/Users/made-up-pro/Park")), (theirs, b) = try await engine(far, "/Users/made-up-mini", line("2", start, "s2", "/Users/made-up-mini/Lake") + line("3", start + 600, "s2", "/Users/made-up-mini/Lake")); defer { for f in [a, b] { try? FileManager.default.removeItem(at: f) } }
        let db = far.ctx.db; try await db.run("CREATE TABLE IF NOT EXISTS usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try await db.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',?,NULL)", [.real(start.timeIntervalSince1970 - 9000)])
        for (m, v) in [(-5.0, 40.0), (12, 44)] { try await db.record("usage/claude/a/week", v, at: start + m * 60) }; for m in 0..<11 { try await db.record("cpu/\(far.hub.macID)", 30, at: start + Double(m) * 60) }
        let here = router(near, mine), there = router(far, theirs); await there.countUsage(); await here.countUsage()
        // An older version over there does not know the question.
        near.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await near.hub.refreshPeers()
        near.w.link = { r in var r = r; r.args["also"] = nil; return r.verb == "run-page" ? Answer(req: r.id, error: Failure(.usage, "There is no command called \"run-page\". Nothing was done.")) : await there.answer(r, peer: Rig.far) }
        await here.fetchUsage(); var p = try await ask(here), r = try #require(p.runs.first { $0.run == "s2" }); #expect(p.total == 2 && r.mac == "mini" && r.tokens?.total == 30 && r.app == nil && r.stop == .unknown && r.limits.isEmpty)
        #expect(p.coverage.macs.first { $0.mac == "mini" }.map { $0.to == nil && !$0.complete } == true, "missing, never none")
        // It is updated: its runs come with the next page of token counts. Asked for by themselves they wait for the hour.
        near.w.link = { r in var r = r; r.args["also"] = nil; return await there.answer(r, peer: Rig.far) }; await here.fetchUsage(); #expect(try await ask(here).runs.first { $0.run == "s2" }?.app == nil)
        try await near.ctx.db.set("runs.refused.mini", "\(now.timeIntervalSince1970 - 3700)"); await here.fetchUsage(); p = try await ask(here); r = try #require(p.runs.first { $0.run == "s2" })
        #expect(r.app == "T3 Code" && r.stop == .finished && r.account == "claude/a" && r.limits.map(\.before) == [40] && r.limits.first?.after == 44 && r.limits.first?.others == 0 && r.load?.cpuAverage == 30 && r.project == "Lake")
        #expect(p.titles?["s2"] == nil && p.coverage.macs.first { $0.mac == "mini" }?.to != nil && r.accountProof == .folder)
        // Off for the night: its last answer is still here.
        near.w.link = { r in Answer(req: r.id, error: Failure(.failed, "Offline")) }; await here.fetchUsage(); #expect(try await ask(here).runs.first { $0.run == "s2" }?.stop == .finished)
    }

    /// The round of every five minutes is one question to another Mac, not three, and brings the same.
    @Test func runsAndProjectsComeWithTheTokenCounts() async throws {
        let near = try await Rig(), far = try await Rig(); defer { near.w.link = nil; near.done(); far.done() }; let start = Date().addingTimeInterval(-7200)
        try await near.ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }; try await far.ctx.config.update { $0.macID = "mini"; $0.macTitle = "Mini" }
        let (mine, x) = try await engine(near, "/Users/made-up-pro", line("1", start, "s1", "/Users/made-up-pro/Park")), (theirs, y) = try await engine(far, "/Users/made-up-mini", line("2", start, "s2", "/Users/made-up-mini/Lake")); defer { for f in [x, y] { try? FileManager.default.removeItem(at: f) } }
        let here = router(near, mine), there = router(far, theirs), one = Counter(), other = Counter(); await there.countUsage(); await here.countUsage()
        near.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await near.hub.refreshPeers()
        near.w.link = { r in (r.verb == "usage-page" ? one : other).add(); return await there.answer(r, peer: Rig.far) }
        await here.fetchUsage(); #expect(one.count == 1 && other.count == 0); #expect(try await ask(here).runs.first { $0.run == "s2" }?.app == "T3 Code")
        await here.fetchUsage(); #expect(one.count == 2 && other.count == 0); let (_, runs) = try await mine.runNotesCursor(of: "mini"), organised = try await mine.organiseCursor(of: "mini"); #expect(runs > 0 && organised.book != nil)
        // An older helper leaves out what it does not know, and is asked for each.
        near.w.link = { r in var r = r; r.args["also"] = nil; (r.verb == "usage-page" ? one : other).add(); return await there.answer(r, peer: Rig.far) }
        await here.fetchUsage(); #expect(one.count == 3 && other.count == 2)
    }

    /// Between two rounds nothing is asked, unless somebody looks: then a Mac with agents is asked once a minute at most, and one without them once.
    @Test func whoLooksIsToldWhatIsNewBetweenTwoRounds() async throws {
        let near = try await Rig(), far = try await Rig(); defer { near.w.link = nil; near.done(); far.done() }; let start = Date().addingTimeInterval(-600)
        try await near.ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }; try await far.ctx.config.update { $0.macID = "mini"; $0.macTitle = "Mini" }
        let (mine, x) = try await engine(near, "/Users/made-up-pro", line("1", start, "s1", "/Users/made-up-pro/Park")), (theirs, y) = try await engine(far, "/Users/made-up-mini", line("2", start, "s2", "/Users/made-up-mini/Lake")); defer { for f in [x, y] { try? FileManager.default.removeItem(at: f) } }
        let here = router(near, mine), there = router(far, theirs), looks = Counter(); await there.countUsage(); await here.countUsage()
        var mini = MacSnapshot(id: "mini", title: "Mini"); mini.agents = [AgentRun(id: "a", pid: 4, tool: "claude", host: "T3", project: nil, startedAt: nil, cpuPercent: 1, busy: true)]; near.w.peers = [mini]; await near.hub.refreshPeers()
        near.w.link = { r in if r.verb == "run-page" { looks.add(); #expect(r.args["looks"] == true && Set(r.args.keys).isSubset(of: ["after", "limit", "book", "looks", "owner", "request_id", "timeout_s"]), "`now` would try a Mac that is known to be down") }; return await there.answer(r, peer: Rig.far) }
        await here.fetchUsage(); #expect(try await ask(here).runs.first { $0.run == "s2" }?.stop == .finished); #expect(looks.count == 0, "the round has just brought it")
        // The chat over there goes on. Its next round is minutes away.
        let f = y.appending(path: "a.jsonl"), more = line("3", Date().addingTimeInterval(-5), "s2", "/Users/made-up-mini/Lake").replacingOccurrences(of: #""stop_reason":"end_turn""#, with: #""stop_reason":"refusal""#); let h = try FileHandle(forWritingTo: f); try h.seekToEnd(); try h.write(contentsOf: Data(more.utf8)); try h.close(); await count(theirs)
        // A Mac that has not told all of it since this helper began is left to the round, and no other Mac knows more of the chats of this one.
        let joins = await mine.usageCounter().store.joins; joins.heard["mini"] = nil; _ = try await ask(here); #expect(looks.count == 0)
        joins.heard["mini"] = ProcessInfo.processInfo.systemUptime - 60; #expect(try await ask(here, ["runs": .array(["pro/s1"])]).runs.map(\.run) == ["s1"]); #expect(looks.count == 0)
        #expect(try await ask(here).runs.first { $0.run == "s2" }?.stop == .error); #expect(looks.count == 1)
        for _ in 0..<3 { _ = try await ask(here) }; #expect(looks.count == 1, "not again within a minute"); joins.heard["mini"] = ProcessInfo.processInfo.systemUptime - 60; _ = try await ask(here); #expect(looks.count == 1)
    }

    /// Another Mac that is slow or gone holds up no window, not after its first picture either, and a command only once.
    @Test(arguments: [true, false]) func aMacThatDoesNotAnswerHoldsUpNoWindowAndACommandOnce(_ isApp: Bool) async throws {
        let near = try await Rig(), far = try await Rig(); defer { near.w.link = nil; near.done(); far.done() }; let start = Date().addingTimeInterval(-600)
        try await near.ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }; try await far.ctx.config.update { $0.macID = "mini"; $0.macTitle = "Mini" }
        let (mine, x) = try await engine(near, "/Users/made-up-pro", line("1", start, "s1", "/Users/made-up-pro/Park")), (theirs, y) = try await engine(far, "/Users/made-up-mini", line("2", start, "s2", "/Users/made-up-mini/Lake")); defer { for f in [x, y] { try? FileManager.default.removeItem(at: f) } }
        let here = router(near, mine), there = router(far, theirs), asked = Counter(); await there.countUsage(); await here.countUsage()
        var mini = MacSnapshot(id: "mini", title: "Mini"); mini.agents = [AgentRun(id: "a", pid: 4, tool: "claude", host: "T3", project: nil, startedAt: nil, cpuPercent: 1, busy: true)]; near.w.peers = [mini]; await near.hub.refreshPeers()
        near.w.link = { r in await there.answer(r, peer: Rig.far) }; await here.fetchUsage()
        near.w.link = { r in if r.verb == "run-page" { asked.add(); try? await Task.sleep(for: .seconds(8)) }; return await there.answer(r, peer: Rig.far) }
        let joins = await mine.usageCounter().store.joins; joins.heard["mini"] = ProcessInfo.processInfo.systemUptime - 60; var took: [Duration] = []
        for _ in 1...3 { let began = ContinuousClock.now; _ = await here.answer(Request(verb: "run-facts", args: ["titles": true], caller: Caller(agent: isApp ? "owner" : "claude", pid: 1)), peer: isApp ? Rig.app : Rig.agent); took.append(ContinuousClock.now - began) }
        #expect(took[1...].allSatisfy { $0 < .seconds(1.4) }, "\(took)"); #expect(isApp ? took[0] < .seconds(1.4) : took[0] >= .seconds(1.4), "\(took)"); #expect(asked.count == 1)
    }
    /// After three bad starts the chats are left alone, also when another Mac asks for them.
    @Test func nothingIsJoinedForOthersWhileChatsAreLeftAlone() async throws {
        let far = try await Rig(); defer { far.done() }; let (theirs, y) = try await engine(far, "/Users/made-up-mini", line("2", Date().addingTimeInterval(-600), "s2", "/Users/made-up-mini/Lake")); defer { try? FileManager.default.removeItem(at: y) }
        let there = router(far, theirs), file = y.appending(path: "start"); await count(theirs); for _ in 0..<3 { StartLog.open(file).begin(.chats) }
        let starts = StartLog.open(file), s = Scheduler(hub: far.hub, router: there, services: there.s, facts: y, starts: starts); defer { s.stop() }; s.every("index", 1) { .well }; await s.round()
        func notes() async throws -> Int { let a = await there.answer(Request(verb: "run-page", args: ["after": 0], caller: Caller(agent: "agent-helper", pid: 1)), peer: Rig.far); return try Wire.decoder().decode(RunNotePage.self, from: Wire.encoder().encode(#require(a.data, "\(a.text)"))).notes.count }
        #expect(try await notes() == 0); starts.turnOn(); await s.round(); #expect(try await notes() == 1)
    }

    /// Titles of the other Mac come only when the app asks, and that Mac has checked it. Everybody else gets the runs without them.
    @Test func onlyTheOwnersAppGetsTheTitlesOfAnotherMac() async throws {
        let near = try await Rig(), far = try await Rig(); defer { near.w.link = nil; far.w.link = nil; near.done(); far.done() }; let start = Date().addingTimeInterval(-7200)
        try await near.ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }; try await far.ctx.config.update { $0.macID = "mini"; $0.macTitle = "Mini"; $0.peers = [PeerSpec(id: "pro", title: "Pro", hosts: ["pro"])] }
        func said(_ words: String, _ s: String) -> String { #"{"type":"user","uuid":"p\#(s)","sessionId":"\#(s)","turnOrigin":"human","cwd":"/Users/made-up/Lake","timestamp":"\#(start.formatted(.iso8601))","message":{"role":"user","content":"\#(words)"}}"# + "\n" }
        let (mine, x) = try await engine(near, "/Users/made-up-pro", line("1", start, "s1", "/Users/made-up-pro/Park")), (theirs, y) = try await engine(far, "/Users/made-up-mini", said("Draw the heron map", "s2") + line("2", start, "s2", "/Users/made-up-mini/Lake")); defer { for f in [x, y] { try? FileManager.default.removeItem(at: f) } }
        let here = router(near, mine), there = router(far, theirs); _ = await theirs.index(deadline: 20); await there.countUsage(); await here.countUsage()
        #expect(try await ask(there).titles == ["s2": "Draw the heron map"])
        near.w.link = { r in var r = r; r.caller.viaPeer = "pro"; return await there.answer(r, peer: Rig.far) }; far.w.link = { r in var r = r; r.caller.viaPeer = "mini"; return await here.answer(r, peer: Rig.far) }
        let args: Args = ["on": "mini", "titles": true, "only": "titles", "runs": .array(["s2"])]
        func page(_ r: Router, _ q: Request, _ p: PeerInfo) async throws -> RunFactPage { let a = await r.answer(q, peer: p); return try Wire.decoder().decode(RunFactPage.self, from: Wire.encoder().encode(#require(a.data, "\(a.text)"))) }
        let got = try await page(here, Request(verb: "run-facts", args: args, caller: Caller(agent: "app", pid: 1)), Rig.app); #expect(got.titles == ["s2": "Draw the heron map"] && got.runs.isEmpty)
        // An agent here gets the run and no title, at every level.
        for level in AgentAccess.allCases {
            try await near.ctx.db.set("setup.start", level.rawValue); #expect(try await near.hub.setupStore.access() == level); var a = args; a["only"] = nil
            let p = try await page(here, Request(verb: "run-facts", args: a, caller: Caller(agent: "claude", pid: 1)), Rig.agent); #expect(p.titles == nil && p.runs.map(\.run) == ["s2"], "\(level)")
        }
        // Saying that it is the owner, over SSH or through a Mac that did not ask, is not enough. Nor is an answer for another question.
        var plain = args; plain["on"] = nil; plain["only"] = nil; await near.hub.vouch("r_real", mark: RequestLog.mark("run-facts", ["titles": true])); plain["request_id"] = "r_real"
        for (via, p) in [("pro", Rig.far), (nil, Rig.far), ("air", Rig.far)] as [(String?, PeerInfo)] { let l = try await page(there, Request(verb: "run-facts", args: plain, caller: Caller(agent: "owner", pid: 1, proof: "owner", viaPeer: via, isApp: true)), p); #expect(l.titles == nil && l.runs.map(\.run) == ["s2"]) }
        // Nothing of it is kept here, or goes in an export or what a review reads.
        await here.fetchUsage(); let kept = try await near.ctx.db.run("SELECT text FROM usage_name").compactMap { $0["text"]?.string }; #expect(!kept.contains { $0.contains("heron") }); #expect(try await ask(here).titles?["s2"] == nil)
        for args in [["what": "runs"], ["what": "runs", "with": "titles"]] as [Args] { let e = await here.answer(Request(verb: "export", args: args, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent); #expect(!String(decoding: try Wire.encoder().encode(e), as: UTF8.self).contains("heron")) }
        let review = await here.answer(Request(verb: "review", args: [:], caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent); #expect(!String(decoding: try Wire.encoder().encode(review), as: UTF8.self).contains("heron"))
    }
}
