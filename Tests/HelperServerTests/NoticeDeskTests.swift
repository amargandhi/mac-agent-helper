import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

private extension Rig {
    func enableNews() async throws {
        try await ctx.config.update { $0.notify = true; $0.notifyKinds = ["provider": true] }; await hub.refreshConfig()
    }
    // The hub uses the current time. Give the watch its first look ten seconds ago.
    func readyNews() async {
        let me = await hub.needDesk(), choice = await ctx.config.value.noticeChoice, then = Date() - NoticeWatch.gather
        await hub.noticed { w in
            for id in ["i1", "i2"] { w.look(provider: "p1", incident: id, source: me.source, at: then) }
            _ = w.due(me: me, others: [], choice: choice, at: then)
        }
    }
    func takeNews() async throws -> [NoticeGroup] {
        let a = await ask("notices", ["action": "take"], as: Rig.app); return try Wire.decode([NoticeGroup].self, from: #require(a.data?["groups"]))
    }
    func newsFields() async throws -> [String: JSONValue] {
        let report = try Wire.decode(SetupReport.self, from: #require(await ask("setup", as: Rig.app).data))
        var out: [String: JSONValue] = [:]; for f in report.fields where f.id.hasPrefix("notify.") || f.id == "accounts.status" { out[f.id] = f.value }; return out
    }
}

/// One chat whose last lines are only counted when somebody asks for them.
private final class LastLines: HistoryService, RunFacting, ChatWatching, @unchecked Sendable {
    private let lock = NSLock(); private var isRead = false, n = 0; let to: Date
    init(to: Date) { self.to = to }
    var asked: Int { lock.withLock { n } }
    func watchChats() async {}
    func readWaiting(isOnShow: Bool) async { lock.withLock { isRead = true } }
    func runFacts(_ q: RunQuery, _ ask: RunFactAsk) async throws -> RunFactPage {
        let done = lock.withLock { n += 1; return isRead }
        return RunFactPage(runs: [MadeUp.run(1, stop: done ? .finished : .open) { $0.stopAt = done ? self.to : nil }], next: nil, total: 1, coverage: .init(macs: []))
    }
    func runFactSummary(_ q: RunQuery, _ ask: RunFactAsk) async throws -> RunFactSummary { throw Failure(.failed, "Not asked for here.") }
    func joinRuns(_ readings: RunReadings?, deadline: TimeInterval) async -> Bool { false }
    func runNotes(after cursor: Int, book: String?, limit: Int) async throws -> RunNotePage { throw Failure(.failed, "Not asked for here.") }
    func runNotesCursor(of mac: String) async throws -> (book: String?, cursor: Int) { (nil, 0) }
    func addRunNotes(_ page: RunNotePage, from mac: String, now: Date) async throws {}
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}

@Suite struct NoticeDeskTests {
    /// How an agent ended is asked for once its last lines are counted, so the notice is there at once and not after a second or third question, 20 and 65 seconds later.
    @Test func anEndIsReadFromTheLastLinesAtOnce() async throws {
        let now = Date(), h = LastLines(to: now - 30), r = try await Rig(history: h); defer { r.done() }
        try await r.ctx.config.update { $0.notify = true; $0.notifyKinds = ["finished": true] }; await r.hub.refreshConfig()
        await r.hub.tellEnd(of: .init(id: "a", tool: "claude", project: "alpha", from: now - 3600, to: now - 30))
        #expect(h.asked == 1, "asked \(h.asked) times"); let said = await r.hub.noticeWatch.book.list
        #expect(said.count == 1 && said.first?.minutes == 59, "\(said)")
    }
    @Test func onlyTheLocalAppMayReadTakeOrMarkNewsAsSeen() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.enableNews(); await r.readyNews()
        for action in ["due", "take", "seen"] {
            for (p, via) in [(Rig.agent, nil), (Rig.far, "mini"), (PeerInfo(pid: 91), nil)] as [(PeerInfo, String?)] {
                let a = await r.ask("notices", ["action": .string(action)], as: p, via: via); #expect(a.error?.code == .ownerOnly, "\(action) \(p.pid)")
            }
            #expect(await r.ask("notices", ["action": .string(action), "on": "mini"], as: Rig.app).error?.code == .ownerOnly)
        }
        let a = await r.ask("notices", ["action": "due"], as: Rig.app); #expect(a.data?["ready"] == true)
        #expect(try Wire.decode([Notice].self, from: #require(a.data?["notices"])).count == 2)
        #expect(await r.ask("notices", ["action": "seen"], as: Rig.app).data?["groups"] == .array([]))
        #expect(try await r.takeNews().isEmpty); #expect(await r.hub.icon().signal.notices == nil)
    }
    @Test func theIconNamesTheReadyNoticesAndTakingThemSurvivesARestart() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.enableNews()
        #expect(await r.hub.icon().signal.notices == nil); await r.readyNews()
        let a = await r.ask("notices", ["action": "due"], as: Rig.app), due = try Wire.decode([Notice].self, from: #require(a.data?["notices"]))
        try #require(due.count == 2); #expect(a.data?["ready"] == true); #expect(await r.hub.icon().signal.notices == due.map(\.id).sorted())
        let taken = try await r.takeNews(); #expect(taken.count == 1 && taken.first?.notices == due); #expect(try await r.takeNews().isEmpty)
        #expect(await r.hub.icon().signal.notices == nil); #expect(await r.ask("notices", ["action": "due"], as: Rig.app).data?["ready"] == false)

        // Rig always makes a new folder. Start just its hub and router again on the same store.
        let services = r.server.router.s, hub = try await Hub(ctx: r.ctx, services: services), router = Router(hub: hub, ctx: r.ctx, services: services)
        let me = await hub.needDesk()
        await hub.noticed { w in for id in ["i1", "i2"] { w.look(provider: "p1", incident: id, source: me.source, at: Date()) } }
        let request = Request(verb: "notices", args: ["action": "take", "early": true], caller: Caller(agent: "owner", pid: 60))
        #expect(await router.answer(request, peer: Rig.app).data?["groups"] == .array([]))
    }
    @Test func anOldOrDamagedBookLeavesTheHelperAbleToTellNewThings() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.enableNews()
        for saved in [#"{"list":[]}"#, #"{"jobs":7,"told":false}"#, "{"] {
            try await r.ctx.db.set(Hub.noticeKey, saved)
            let h = try await Hub(ctx: r.ctx, services: r.server.router.s); #expect(await h.dueNotices().isEmpty)
            await h.noticed { $0.look(provider: "p1", incident: "new", source: "a", at: Date()) }
            #expect(await h.takeNotices(early: true).flatMap(\.notices).map(\.code) == ["incident"])
        }
    }
    @Test func theAppCanSetAndUndoEveryFieldThatAnAgentCannotChange() async throws {
        let r = try await Rig(); defer { r.done() }
        let source = await r.hub.source; var m = MacSnapshot(id: "mini", title: "Mallow")
        m.desk = NeedDesk(source: "S-mini", state: .live, at: Date(), on: true, sees: [source]); r.w.peers = [m]; await r.fill()
        let before: Args = ["notify.on": false, "notify.target": "local", "notify.sound": false, "notify.need": true, "notify.finished": true, "notify.long_min": 20, "notify.expiring": true, "notify.limits": false, "notify.drive": false, "notify.mac": false, "notify.provider": false, "accounts.status": true]
        var after = before.mapValues { JSONValue.bool($0.bool == false) }; after["notify.long_min"] = 30; after["notify.target"] = "S-mini"
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "read"])], as: Rig.app).error == nil)
        #expect(try await r.newsFields() == before)
        for (key, value) in after {
            let a = await r.ask("setup-set", ["action": "set", "values": .object([key: value])]); #expect(a.error?.code == .ownerOnly, "\(key) \(a.text)")
        }
        #expect(try await r.newsFields() == before)
        let a = await r.ask("setup-set", ["action": "set", "values": .object(after)], as: Rig.app), id = try #require(a.data?["id"]?.string, "\(a.text)")
        #expect(try await r.newsFields() == after)
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(id)], as: Rig.app).error == nil); #expect(try await r.newsFields() == before)
    }
}

private let allClear = Data(#"{"status":{"indicator":"none"},"incidents":[]}"#.utf8)
private final class PageStub: URLProtocol, @unchecked Sendable {
    enum Reply { case offline, redirect, page(Int, Data) }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var reply = Reply.offline, requests: [URLRequest] = []
    static var seen: [URLRequest] { lock.withLock { requests } }
    static func serve(_ r: Reply) { lock.withLock { reply = r; requests = [] } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let answer = Self.lock.withLock { Self.requests.append(request); return Self.reply }
        guard let u = request.url else { return }
        switch answer {
        case .offline: client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .redirect:
            let to = URL(string: "https://elsewhere.invalid/page")!
            guard u != to else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
            let r = HTTPURLResponse(url: u, statusCode: 302, httpVersion: nil, headerFields: ["Location": to.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: r)
        case let .page(code, body):
            let r = HTTPURLResponse(url: u, statusCode: code, httpVersion: nil, headerFields: ["Set-Cookie": "colour=blue"])!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed); client?.urlProtocol(self, didLoad: body); client?.urlProtocolDidFinishLoading(self)
        }
    }
}
private final class PageClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { time } }
    func pass(_ seconds: Double) { lock.withLock { time += seconds } }
}

@Suite(.serialized) struct ProviderPageTests {
    private let web = StatusWeb(stub: [PageStub.self])
    private func router(_ r: Rig) -> Router { Router(hub: r.hub, ctx: r.ctx, services: r.server.router.s, statusWeb: web) }
    private func ask(_ router: Router, look: Bool = true, as peer: PeerInfo = Rig.app) async -> Answer {
        var args: Args = ["provider": "codex"]; if look { args["look"] = true }
        return await router.answer(Request(verb: "provider-status", args: args, caller: Caller(agent: "codex", pid: 1)), peer: peer)
    }
    private func status(_ a: Answer) throws -> ProviderStatus {
        let all = try Wire.decode([ProviderStatus].self, from: #require(a.data?["providers"], "\(a.text)")); try #require(all.count == 1); return try #require(all.first)
    }
    @Test func onlyALookFromTheAppAsksAndOffExplainsWhy() async throws {
        let r = try await Rig(); defer { r.done() }; let router = router(r)
        PageStub.serve(.page(200, allClear))
        #expect(try status(await ask(router, look: false)).state == .unknown)
        #expect(await ask(router, as: Rig.agent).error?.code == .ownerOnly); #expect(PageStub.seen.isEmpty)
        let first = try status(await ask(router)); #expect(first.state == .working && first.at != nil && PageStub.seen.count == 1)
        #expect(try status(await ask(router)) == first); #expect(try status(await ask(router, look: false)) == first); #expect(PageStub.seen.count == 1)
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["accounts.status": false])], as: Rig.app).error == nil)
        let off = try status(await ask(router)); #expect(off.state == .unknown && off.why == "off" && PageStub.seen.count == 1)
        let cold = try status(await ask(self.router(r))); #expect(cold.why == "off" && PageStub.seen.count == 1)
    }
    @Test func thePageIsAskedAgainOnlyAfterTenMinutesAndGetsNoCookie() async throws {
        let clock = PageClock(), pages = ProviderPages(web: web, clock: { clock.now }), p = try #require(ProviderPage.byID["codex"])
        func read() async throws -> ProviderStatus { try #require(await pages.read([p], asks: true, isOn: true).first) }
        PageStub.serve(.page(200, allClear)); let first = try await read()
        #expect(first.at == clock.now && first.state == .working); clock.pass(599); #expect(try await read() == first); #expect(PageStub.seen.count == 1)
        clock.pass(2); let second = try await read(); #expect(second.at == clock.now && second.state == .working && PageStub.seen.count == 2)
        for q in PageStub.seen {
            #expect(q.url == p.feedURL && q.value(forHTTPHeaderField: "User-Agent") == "status-check/1")
            #expect(q.value(forHTTPHeaderField: "Cookie") == nil && q.httpBody == nil)
        }
    }
    @Test func failuresNeverMeanWorkingOrGiveAnOldAnswerANewTime() async throws {
        let r = try await Rig(); defer { r.done() }; let p = try #require(ProviderPage.byID["codex"])
        let big = allClear + Data(repeating: 32, count: StatusParser.cap + 1 - allClear.count)
        for failure in [PageStub.Reply.offline, .redirect, .page(200, big), .page(500, allClear), .page(200, Data("<html>Working</html>".utf8))] {
            PageStub.serve(failure); let unknown = try status(await ask(router(r)))
            #expect(unknown.state == .unknown && unknown.at == nil); #expect(PageStub.seen.map(\.url) == [p.feedURL])
            let clock = PageClock(), pages = ProviderPages(web: web, clock: { clock.now })
            PageStub.serve(.page(200, allClear)); let good = try #require(await pages.read([p], asks: true, isOn: true).first)
            try #require(good.state == .working && good.at == clock.now); clock.pass(601); PageStub.serve(failure)
            let old = try #require(await pages.read([p], asks: false, isOn: true).first)
            #expect((old.state == .unknown || old == good) && old.at != clock.now && PageStub.seen.isEmpty)
            let now = try #require(await pages.read([p], asks: true, isOn: true).first)
            #expect((now.state == .unknown || now == good) && now.at != clock.now); #expect(PageStub.seen.map(\.url) == [p.feedURL])
        }
    }
    @Test func twoLooksShareOneRequestAndThePageCannotChooseTheLink() async throws {
        let r = try await Rig(); defer { r.done() }; let router = router(r); try await r.enableNews()
        let page = #"{"status":{"indicator":"major"},"page":{"url":"https://elsewhere.invalid"},"incidents":[{"id":"i7","name":"Slow replies","shortlink":"https://elsewhere.invalid/i7"}]}"#
        PageStub.serve(.page(200, Data(page.utf8)))
        async let first = ask(router), second = ask(router)
        let answers = await [first, second]; #expect(PageStub.seen.count == 1)
        for a in answers {
            let s = try status(a); #expect(s.state == .incident && s.title == "Slow replies" && s.incident == "i7")
            #expect(s.page == ProviderPage.byID["codex"]?.page && a.text.contains("elsewhere.invalid") == false)
        }
        let due = await r.ask("notices", ["action": "due"], as: Rig.app)
        #expect(try Wire.decode([Notice].self, from: #require(due.data?["notices"])).map(\.code) == ["incident"])
    }
}

/// Real pages and real time, only when asked for: LIVE_STATUS=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LIVE_STATUS"] == "1")) struct StatusForRealTests {
    @Test func everyListedPageAnswersInAShapeWeRead() async throws {
        for p in ProviderPage.all where p.isRead {
            let t0 = Date(), s = try #require(await ProviderPages().read([p], asks: true, isOn: true).first)
            print("status \(p.id) \(s.state.rawValue) \(s.why ?? "") \(Int(Date().timeIntervalSince(t0) * 1000)) ms"); #expect(s.why == nil, "\(p.id)")
        }
    }
    @Test func oneReadingCostsNextToNothing() throws {
        let agents = (0..<20).map { AgentRun(id: "j\($0)", pid: Int32($0 + 10), tool: "codex", host: "Shell", project: "Orchard", startedAt: Date() - 4000, cpuPercent: 40, busy: true) }
        let accounts = (0..<6).map { i in AccountUsage(id: "codex/\(i)", provider: .codex, displayName: "x", limits: .init([LimitWindow(id: "week", title: "Week", usedPercent: 40, resetsAt: Date() + 7200, durationSeconds: 604800)], state: .live, at: Date(), source: "a")) }
        var w = NoticeWatch(), me = NeedDesk(source: "a", state: .live, at: Date(), on: true); me.kinds = NoticeKind.choices.map(\.rawValue); let choice = NoticeChoice(kinds: Set(NoticeKind.choices)), t0 = ContinuousClock.now
        for i in 0..<1000 { let now = Date() + Double(i * 15); _ = w.look(agents: agents, complete: true, at: now); w.look(accounts: accounts, at: now); _ = w.due(me: me, others: [], choice: choice, at: now) }
        print("one reading of 20 agents and 6 accounts: \((ContinuousClock.now - t0) / 1000), book \(try Wire.encoder().encode(w.book).count) bytes")
    }
}
