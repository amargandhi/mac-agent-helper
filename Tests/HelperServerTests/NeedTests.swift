import Foundation
import Testing
@testable import HelperServer
import HelperCore

private typealias J = [String: JSONValue]
private extension Rig {
    func raise(_ text: String = "Sign in", ref: String? = nil, as p: PeerInfo = Rig.agent, run: String? = "s1", via: String? = nil) async -> Answer {
        var a: J = ["kind": "needs-owner", "text": .string(text)]; a["ref"] = ref.map(JSONValue.string); return await ask("report", a, as: p, run: run, via: via)
    }
    func finish(as p: PeerInfo = Rig.agent, run: String? = "s1", via: String? = nil) async -> Answer { await ask("report", ["kind": "done", "text": "ok"], as: p, run: run, via: via) }
    func open() async throws -> [NeedStore.Row] { try await hub.needs.open() }
}
private extension Answer { var item: String { data?["id"]?.string ?? "" } }
private let words = PeerInfo(pid: 9)          // a caller the kernel says nothing about

/// A request is never cleared, joined to another or snoozed by mistake.
@Suite struct NeedSafetyTests {
    @Test func anIdNamesOneItemOnOneMac() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        for r in [a, b] { try await r.ctx.db.run("INSERT INTO server_need(id,text,by,run,there,created) VALUES('n_same','q','claude','old',0,?)", [.real(Date().timeIntervalSince1970)]); await r.hub.reloadNeeds() }
        #expect(await a.ask("clear-need", ["id": "n_same"], as: Rig.app).error == nil)
        #expect(try await a.open().isEmpty); #expect(try await b.open().count == 1)
        // Already cleared here: the one over there is still not touched.
        #expect(await a.ask("clear-need", ["id": "n_same"], as: Rig.app).text == "Item already cleared."); #expect(try await b.open().count == 1)
        #expect(await a.ask("clear-need", ["id": "n_same", "on": "mini"], as: Rig.app).error == nil); #expect(try await b.open().isEmpty)
    }
    @Test func aMissNeverTravels() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        for v in ["clear-need", "snooze-need"] { let x = await r.ask(v, ["id": "n_nowhere"], as: Rig.app); #expect(x.error?.code == .notFound && x.text.contains("Item unavailable")) }
        #expect(!r.w.acts.contains { $0.hasPrefix("call") })
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        try await b.ctx.config.update { $0.peers.append(PeerSpec(id: "air", title: "Air", hosts: ["air"])) }
        let c = b.w.link; let sent = World(); b.w.link = { r in if r.verb == "clear-need" { sent.did(r.verb) }; return await c!(r) }
        #expect(await a.ask("clear-need", ["id": "n_nowhere", "on": "mini"], as: Rig.app).error?.code == .notFound); #expect(sent.acts.isEmpty)
    }
    @Test func anExactIdComesBeforeAName() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        try await r.ctx.config.update { $0.macTitle = "mini" }; await r.hub.refreshConfig()
        #expect(try await r.server.router.resolveMac("mini") == "mini")       // the other Mac's id, though this one is called that
        try await r.ctx.config.update { $0.macTitle = "Pro"; $0.peers = [PeerSpec(id: "a", title: "Studio", hosts: ["a"]), PeerSpec(id: "b", title: "studio", hosts: ["b"])] }
        #expect(await r.ask("clear-need", ["id": "n_1", "on": "Studio"], as: Rig.app).error?.code == .ambiguous)
    }
    @Test func onlyTheSameRunJoinsOrFinishesItsOwn() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        // Two callers nobody can tell apart.
        let a = await r.raise("One", as: words, run: nil), b = await r.raise("One", as: words, run: nil); #expect(a.item != b.item); #expect(try await r.open().count == 2)
        #expect(await r.finish(as: words, run: nil).text == "Report saved without a chat link\n2 pending items left. Clear in the menu."); #expect(try await r.open().count == 2)
        for i in 0..<3 { _ = await r.raise("More \(i)", as: words, run: nil) }
        let full = await r.raise("Six", as: words, run: nil); #expect(full.error?.code == .limit && full.text.hasPrefix("5 pending items for this run.") && full.next.isEmpty && full.error?.fix == "MacAgentHelper show needs")
        // Two named runs, one of them snoozed.
        let x = await r.raise("X", run: "x"), y = await r.raise("Y", run: "y"); #expect(await r.ask("snooze-need", ["id": .string(x.item)], as: Rig.app).error == nil)
        let done = await r.finish(run: "x"); #expect(done.text.contains(x.item) && !done.text.contains(y.item)); #expect(try await r.open().contains { $0.item.id == y.item }); #expect(try await !r.open().contains { $0.item.id == x.item })
        // The same name on two other Macs is two runs.
        let p = await r.raise("P", as: Rig.far, run: "s", via: "mini"), q = await r.raise("P", as: Rig.far, run: "s", via: "air"); #expect(p.item != q.item)
        _ = await r.finish(as: Rig.far, run: "s", via: "mini"); #expect(try await r.open().contains { $0.item.id == q.item })
        #expect(await r.ask("report", ["kind": "failed", "text": "no"], run: "y").error == nil); #expect(try await r.open().contains { $0.item.id == y.item })     // failing settles nothing
    }
    @Test func aProcessIsOneRunWhileItLives() {
        func who(_ started: Double) -> Who { Who(Request(verb: "report", caller: Caller(agent: "claude", pid: 1)), peer: PeerInfo(pid: 50, agent: "claude", agentPid: 40, tool: .init(pid: 40, started: started))) }
        #expect(who(1).asker.isCertain && who(1).asker.key == who(1).asker.key && who(1).asker.key != who(2).asker.key)       // the same number later is another process
        #expect(!Who(Request(verb: "report", caller: Caller(agent: "claude", pid: 1)), peer: PeerInfo(pid: 50, agent: "claude", agentPid: 40)).asker.isCertain)
        // A program we do not know may call itself anything, so its run counts only within that one process.
        func odd(_ p: PeerInfo) -> NeedStore.Asker { Who(Request(verb: "report", caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: p).asker }
        #expect(!odd(words).isCertain); let one = odd(PeerInfo(pid: 9, tool: .init(pid: 8, started: 1))), two = odd(PeerInfo(pid: 9, tool: .init(pid: 8, started: 2))); #expect(one.isRun && one.key != two.key && one.key != odd(Rig.agent).key)
        let far = ["a/b": "c", "a": "b/c"].map { via, run in Who(Request(verb: "report", caller: Caller(agent: "claude", run: run, pid: 1, viaPeer: via)), peer: Rig.far).asker.key }; #expect(Set(far).count == 2)
    }
    @Test func fiveIsFiveHoweverTheyRace() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); for i in 0..<4 { _ = await r.raise("Q\(i)") }
        let got = await withTaskGroup(of: Answer.self) { g in for i in 0..<8 { g.addTask { await r.raise("Race \(i)", ref: "same") } }; var o: [Answer] = []; for await a in g { o.append(a) }; return o }
        #expect(got.allSatisfy { $0.error == nil } && Set(got.map(\.item)).count == 1); #expect(try await r.open().count == 5)
        #expect(await r.raise("Other").error?.code == .limit); #expect(await r.raise("New words", ref: "same").error == nil)
        #expect(try await r.open().first { $0.item.ref == "same" }?.item.text == "New words")
    }
    /// The person looked at one question. Another that took its place meanwhile is not cleared or put off with it.
    @Test func whatWasNotSeenIsNotCleared() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let id = await r.raise("Question A", ref: "same").item
        func seen() async throws -> JSONValue { .string(try #require(try await r.open().first?.item.text)) }
        func act(_ v: String, _ read: JSONValue) async -> Answer { await r.ask(v, ["id": .string(id), "text": read], as: Rig.app) }
        let a = try await seen(); _ = await r.raise("Question A", ref: "same"); #expect(try await seen() == a)
        _ = await r.raise("Question B", ref: "same"); let b = try await seen()
        for v in ["clear-need", "snooze-need"] { let x = await act(v, a); #expect(x.error?.code == .failed && x.text == "This request changed. Review it again.") }
        #expect(try await r.open().first?.item.snoozedUntil == nil); #expect(await act("snooze-need", b).error == nil)
        #expect(await act("clear-need", b).error == nil); #expect(try await r.open().isEmpty)
    }
    /// Another question about the same thing waits for its own answer, not for what the first one waited for.
    @Test func aNewQuestionIsNotClearedByTheOldOnesRule() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let asker = NeedStore.Asker(key: "s", isCertain: true, by: "claude", via: nil, claimed: false), rule = NeedStore.Condition(kind: .account, id: "claude/a")
        func ask(_ t: String, _ c: NeedStore.Condition?) async throws -> NeedItem { try await r.hub.needs.raise(.init(text: t, asker: asker, ref: "claude/a", condition: c)).item }
        let old = try await ask("Free it up?", rule); _ = try await ask("Free it up?", nil); #expect(try await r.open().first?.condition == rule)      // asked again: still the same question
        let new = try await ask("Use it?", nil); #expect(new.id == old.id); #expect(try await r.open().first?.condition == nil)
        #expect(try await r.hub.needs.clear(old.id, why: "met", reading: old.text) == .changed); #expect(try await r.open().count == 1)
    }
    /// The app's last look before it notifies also sees choices that an agent asks for. Nothing an agent wrote is in it.
    @Test func choicesAnAgentAsksForAreInTheDirectList() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let a = SetupRequest(by: "codex", run: nil, fields: [], each: false)
        func seen() async -> JSONValue? { await r.ask("show", ["topic": "needs", "direct": true], as: Rig.app).data?["settings"] }
        #expect(await seen() == .null); try await r.hub.setupStore.save(a, who: "s"); #expect(await seen() == .object(["id": .string(a.id), "at": Wire.value(a.at)]))
        #expect(try await r.hub.setupStore.turn(a.id, from: .waiting, to: .declined)); #expect(await seen() == .null)
    }
    @Test func theReportAndTheItemAreSavedTogether() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); _ = await r.raise("One")
        try await r.ctx.db.run("CREATE TRIGGER t BEFORE INSERT ON server_report BEGIN SELECT RAISE(ABORT,'full'); END")
        #expect(await r.raise("Two").error != nil); #expect(try await r.open().count == 1); #expect(await r.finish().error != nil); #expect(try await r.open().count == 1)
    }
    @Test func anEditKeepsWhatTheOwnerChose() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let a = await r.raise("Old", ref: "x"), before = try #require(try await r.open().first?.item)
        let s = await r.ask("snooze-need", ["id": .string(a.item), "minutes": 5], as: Rig.app), b = await r.raise("New", ref: "x"); #expect(s.error == nil && b.item == a.item && b.text.hasPrefix("Pending item updated · \(a.item)"))
        let n = try #require(try await r.open().first?.item); #expect(n.text == "New" && n.createdAt == before.createdAt && n.snoozedUntil != nil && n.to == before.to)
        let c = await r.raise("Loose"), d = await r.raise("Loose"), e = await r.raise("Loose, changed"); #expect(c.item == d.item && c.item != e.item)
    }
    @Test func snoozeIsWholeMinutesAndNeverRevives() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let id = await r.raise().item
        for bad in [0.5, 0, 43201] { #expect(await r.ask("snooze-need", ["id": .string(id), "minutes": .number(bad)], as: Rig.app).error?.code == .usage) }
        for (m, want) in [(1.0, 60.0), (43200, 43200 * 60), (-1, 3600)] {
            let a = await r.ask("snooze-need", m < 0 ? ["id": .string(id)] : ["id": .string(id), "minutes": .number(m)], as: Rig.app), t = try #require(try await r.open().first?.item.snoozedUntil)
            #expect(a.error == nil && abs(t.timeIntervalSinceNow - want) < 3 && a.data?["snoozedUntil"] == Wire.value(t))
        }
        _ = await r.ask("clear-need", ["id": .string(id)], as: Rig.app); let late = await r.ask("snooze-need", ["id": .string(id)], as: Rig.app)
        #expect(late.error != nil && late.text.hasPrefix("Item already cleared.")); let row = try await r.hub.needs.get(id); #expect(row?.item.clearedAt != nil)
    }
    @Test func theLastClearOrSnoozeCanBeTakenBack() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let n = await r.raise().item; func undo(_ q: String) async -> Answer { await r.ask("undo-need", ["id": .string(q)], as: Rig.app) }
        _ = await r.ask("clear-need", ["id": .string(n)], id: "r_c", as: Rig.app); #expect(await undo("r_c").error == nil); #expect(try await r.open().first?.item.isDue() == true)
        _ = await r.ask("snooze-need", ["id": .string(n)], id: "r_1", as: Rig.app); let first = try await r.open().first?.item.snoozedUntil; _ = await r.ask("snooze-need", ["id": .string(n), "minutes": 5], id: "r_2", as: Rig.app)
        #expect(await undo("r_1").error?.code == .notMet); #expect(await undo("r_2").error == nil); #expect(try await r.open().first?.item.snoozedUntil == first)
        _ = await r.ask("snooze-need", ["id": .string(n)], id: "r_3", as: Rig.app); _ = await r.finish(); #expect(await undo("r_3").error?.code == .notMet); #expect(try await r.open().isEmpty)         // settled meanwhile
        #expect(await undo("r_none").error?.code == .notFound); #expect(await r.ask("undo-need", ["id": "r_1"]).error?.code == .ownerOnly)
    }
    @Test func aRequestKnowsWhichRunAsked() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.agents = [AgentRun(id: "a1", pid: 40, tool: "claude", host: "Terminal", project: nil, startedAt: nil, cpuPercent: 0, busy: false)]; await r.fill()
        _ = await r.raise(as: PeerInfo(pid: 50, agent: "claude", agentPid: 40, tool: .init(pid: 40, started: 7))); #expect(try await r.open().first?.item.agentRun == "a1"); _ = await r.raise("Other", as: words); #expect(try await r.open().first { $0.item.text == "Other" }?.item.agentRun == nil)
    }
    @Test func oldItemsStayReadableAndSilent() async throws {
        let db = try Database(path: FileManager.default.temporaryDirectory.appending(path: "old-\(UUID().uuidString).sqlite").path)
        try await db.run("CREATE TABLE server_need(id TEXT PRIMARY KEY, text TEXT NOT NULL, by TEXT NOT NULL, run TEXT NOT NULL, ref TEXT, there INTEGER NOT NULL, created REAL NOT NULL, cleared REAL, snoozed REAL)")
        try await db.run("INSERT INTO server_need VALUES('n_12ab','q','claude','claude/s1','d1',0,100,NULL,NULL)")
        let s = NeedStore(db: db, mac: "pro", source: "S"); try await s.prepare(); try await s.prepare()
        let r = try #require(try await s.open().first); #expect(r.item.id == "n_12ab" && r.item.kind == nil && r.item.to == nil && r.condition == nil && !r.isCertain)
        #expect(try await s.asItWas(Date(timeIntervalSince1970: 200)).first?.text == "Not recorded")
        let one = try await NeedStore.installation(db); #expect(try await NeedStore.installation(db) == one && one.count == 36)
    }
    @Test func privateWordsAreRefusedBeforeAnythingIsKept() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let key = "sk-ant-" + String(repeating: "a1B2", count: 12)
        let bad: [J] = [["kind": "needs-owner", "text": .string(String(repeating: "x", count: 81))], ["kind": "done", "text": .string(String(repeating: "x", count: 161))], ["kind": "needs-owner", "text": "q", "ref": .string(String(repeating: "x", count: 121))], ["kind": "needs-owner", "text": .string("Use \(key)")], ["kind": "failed", "text": "q", "ref": .string(key)]]
        for g in bad { for on in [nil, "mini"] { var g = g; g["on"] = on.map { .string($0) }; let x = await a.ask("report", g); #expect(x.error?.code == .usage && !x.text.contains("a1B2") && !x.text.contains("xxxx"), "\(x.text)") } }
        #expect(await a.raise("Use \(key)").text.contains("Remove private details and try again."))
        for r in [a, b] { #expect(try await r.open().isEmpty); #expect(try await r.ctx.db.run("SELECT * FROM server_report").isEmpty) }
        #expect(await a.raise(String(repeating: "x", count: 80)).error == nil)
    }
}

/// Cleared by itself only on proof.
@Suite struct NeedConditionTests {
    private static let ssd = World.drive("d1", "SSD", .external, free: 200)
    private static func far(_ drives: [DriveInfo] = [], source: String = "S-mini", state: Freshness = .live, accounts: [AccountUsage] = []) -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: "Mini"); m.state = state; m.takenAt = Date(); m.drives = drives; m.accounts = accounts; m.desk = NeedDesk(source: source, state: .live, at: Date()); return m
    }
    @Test func aDriveOnlyCountsOnTheMacThatAsked() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.drives.append(Self.ssd); await r.fill(); r.w.drives.removeLast(); await r.hub.refreshDrives()
        let a = await r.raise("Plug in the SSD", ref: "d1"); #expect(a.text.hasSuffix("Clears when this Mac can use the drive.")); _ = await r.ask("snooze-need", ["id": .string(a.item)], as: Rig.app)
        r.w.peers = [Self.far([Self.ssd])]; await r.hub.refreshPeers(); await r.hub.refreshDrives(); #expect(try await r.open().count == 1)            // plugged into the other Mac
        r.w.drives.append(World.drive("d2", "SSD", .external, free: 9)); await r.hub.refreshDrives(); #expect(try await r.open().count == 1)              // another drive with that name
        r.w.drives.append(Self.ssd); await r.hub.refreshDrives(); #expect(try await r.open().isEmpty)                                                     // snoozed or not
        #expect(try await r.ctx.db.events(from: .distantPast).contains { $0.text == "Item cleared · Drive available · \(a.item)" })
        let there = await r.raise("Clean up the SSD", ref: "d1"); #expect(there.text.hasSuffix("Clear it in the menu.")); await r.hub.refreshDrives(); #expect(try await r.open().count == 1)
    }
    @Test func twoDrivesOfOneNameAreNotGuessed() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.drives += [Self.ssd, World.drive("d2", "SSD", .external, free: 9)]; await r.fill()
        let x = await r.raise("Plug in", ref: "SSD"); #expect(x.error?.code == .ambiguous && x.text.hasPrefix("More than one drive matches. Use the drive ID.")); #expect(try await r.open().isEmpty)
        #expect(await r.raise("Plug in", ref: "ticket 12").text.hasSuffix("Clear it in the menu."))
    }
    @Test func aShareIsLeftToThePerson() async throws {
        let r = try await Rig(); defer { r.done() }; let nas = World.drive("net:nas/work", "work", .network, free: 9); r.w.drives.append(nas); await r.fill(); r.w.drives.removeLast(); await r.hub.refreshDrives()
        #expect(await r.raise("Connect the share", ref: "net:nas/work").text.hasSuffix("Clear it in the menu.")); r.w.drives.append(nas); await r.hub.refreshDrives(); #expect(try await r.open().count == 1)
    }
    @Test func aMacCountsOnlyWhenItAnswersItself() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [Self.far()]; await r.fill(); r.w.peers = [Self.far(state: .lastKnown)]; await r.hub.refreshPeers()
        let a = await r.raise("Wake the Mini", ref: "mini"); #expect(a.text.hasSuffix("Clears when the Mac replies.")); await r.hub.refreshPeers(); #expect(try await r.open().count == 1)
        r.w.peers = [Self.far(source: "S-other")]; await r.hub.refreshPeers(); #expect(try await r.open().count == 1)            // something else answers on that route
        #expect(await r.hub.fleet().macs[1].needsState == .unknown)
        r.w.peers = [Self.far()]; await r.hub.refreshPeers(); #expect(try await r.open().isEmpty)
    }
    @Test func anAccountNeedsEveryLimitKnownAndLow() async throws {
        let r = try await Rig(); defer { r.done() }
        func acc(_ p: [Double?], reset: Double = 3600) -> AccountUsage { var a = PictureTests.account(0, Date()); a.limits = Reading(p.enumerated().map { LimitWindow(id: "w\($0.offset)", title: "w", usedPercent: $0.element, resetsAt: Date().addingTimeInterval(reset), durationSeconds: 18000) }, state: .live, at: Date(), source: "test"); return a }
        r.w.accounts = [acc([96, 10])]; await r.fill()
        #expect(await r.raise("Which account?", ref: "claude/a").text.hasSuffix("Clears when all current limits are below 90%."))
        for still in [acc([90, 10]), acc([89, nil]), acc([89, 10], reset: -5), acc([])] { r.w.accounts = [still]; await r.hub.refreshAccounts(); #expect(try await r.open().count == 1) }
        r.w.accounts = [acc([89, 10])]; await r.hub.refreshAccounts(); #expect(try await r.open().isEmpty)
    }
    @Test func aFailedMoveIsOneItemAndNobodyIsInterrupted() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.notify = true }; await r.hub.refreshConfig(); await r.fill()
        await r.hub.moveFailed("claude-projects", to: "ssd", "No room."); await r.hub.moveFailed("claude-projects", to: "ssd", "The drive went.")
        let n = try #require(try await r.open().first?.item); #expect(try await r.open().count == 1 && n.text.contains("The drive went") && n.kind == nil && n.to == nil && n.by == NeedItem.helper)
        await r.hub.refreshStorage(); #expect(try await r.open().count == 1); await r.hub.moveSettled("claude-projects"); #expect(try await r.open().isEmpty)
    }
}

/// Who may interrupt, and on which Mac.
@Suite struct NeedRouteTests {
    @Test func onlyAnAgentsRequestMayNotify() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); _ = await r.raise("Quiet")
        let me = await r.hub.source; #expect(try await r.open().first?.item.to == nil)                    // Menu only is where it starts
        try await r.ctx.config.update { $0.notify = true }; await r.hub.refreshConfig()
        _ = await r.raise("Asked"); _ = await r.raise("Passed on", as: Rig.far, via: "mini"); _ = await r.raise("Owner", as: Rig.app); _ = await r.raise("Nobody", as: words)
        let by = Dictionary(uniqueKeysWithValues: try await r.open().map { ($0.item.text, $0.item) })
        #expect(by["Asked"]?.kind == "request" && by["Asked"]?.to == me && by["Passed on"]?.to == me); #expect(by["Owner"]?.kind == nil && by["Owner"]?.to == nil && by["Nobody"]?.kind == nil && by["Nobody"]?.to == nil)
        _ = await r.raise("Quiet", run: "s1"); #expect(try await r.open().first { $0.item.text == "Quiet" }?.item.to == nil)           // a later choice is for later requests
        try await r.ctx.config.update { $0.notifyTarget = "S-mini" }; await r.hub.refreshConfig(); _ = await r.raise("There", run: "s7")
        #expect(try await r.open().first { $0.item.text == "There" }?.item.to == "S-mini"); #expect(await r.hub.needDesk().receives == false)
    }
    @Test func theChoiceIsOneChoice() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); #expect(await !r.ctx.config.value.notify)
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["notify.on": true, "notify.target": "nowhere"])], as: Rig.app).error != nil); #expect(await !r.ctx.config.value.notify)
        let ok = await r.ask("setup-set", ["action": "set", "values": .object(["notify.on": true, "notify.target": "local", "notify.sound": true])], as: Rig.app); #expect(ok.error == nil && ok.text.contains("Check notification access on this Mac."), "\(ok)")
        var c = await r.ctx.config.value; #expect(c.notify && c.notifyTarget == "local" && c.notifySound == true)
        let id = try #require(ok.data?["id"]?.string); #expect(await r.ask("setup-set", ["action": "undo", "id": .string(id)], as: Rig.app).error == nil)
        c = await r.ctx.config.value; #expect(!c.notify && c.notifySound != true)
        #expect(await r.ask("set", ["notify": true], as: Rig.app).error == nil); #expect(await r.ctx.config.value.notifyTarget == "local"); #expect(await r.ask("set", ["notify": true]).error?.code == .ownerOnly)
    }
    @Test func theAppsNotesAreTheAppsOwn() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); var l = NoticeLedger(); l.considered = ["S/n_1"]; l.delivery = .init(id: "one", members: ["S/n_1"], at: Date())
        for (p, via) in [(Rig.agent, nil), (Rig.far, "mini"), (words, nil)] as [(PeerInfo, String?)] { #expect(await r.ask("notices", ["action": "read", "owner": true], as: p, via: via).error?.code == .ownerOnly) }
        #expect(await r.ask("notices", ["action": "try", "ledger": Wire.value(l)], as: Rig.app).data?["did"]?.bool == true)
        l.delivery = .init(id: "two", members: [], at: Date().addingTimeInterval(60)); #expect(await r.ask("notices", ["action": "try", "ledger": Wire.value(l)], as: Rig.app).data?["did"]?.bool == false)      // a crash after the first still counts
        l.delivery = .init(id: "one", members: ["S/n_1"], at: Date(), outcome: "accepted"); #expect(await r.ask("notices", ["action": "end", "ledger": Wire.value(l)], as: Rig.app).data?["did"]?.bool == true)
        let kept = try Wire.decode(NoticeLedger.self, from: #require(await r.ask("notices", ["action": "read"], as: Rig.app).data?["ledger"])); #expect(kept.delivery?.id == "one" && kept.delivery?.outcome == "accepted" && kept.considered == ["S/n_1"])
        #expect(try await r.ctx.db.run("SELECT * FROM server_request").isEmpty)
    }
}

/// Every reader says the same, and says when it does not know.
@Suite struct NeedReadTests {
    @Test func aListIsOnlyAsGoodAsItsLastRead() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); _ = await r.raise(); let first = await r.hub.needDesk(); #expect(first.state == .live)
        try await r.ctx.db.run("ALTER TABLE server_need RENAME TO gone"); await r.hub.refreshHost(); await r.hub.reloadNeeds()
        let m = await r.hub.me(); #expect(m.state == .live && m.desk?.state == .lastKnown && m.desk?.at == first.at && m.desk!.change > first.change && m.needs.count == 1)
        let a = await r.ask("show", ["topic": "needs"]); #expect(a.text.contains("Last known") && a.outcome == .partial && !a.text.contains("No pending items.") && a.facts.first?.values["pending"] == .null, "\(a.text)")
        #expect(await r.hub.icon().signal.needs.isEmpty)
    }
    @Test func pendingAndSnoozedAreTwoThings() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [{ var m = MacSnapshot(id: "mini", title: "Mini"); m.state = .live; m.takenAt = Date(); m.desk = NeedDesk(source: "S", state: .live, at: Date()); return m }()]; await r.fill()
        #expect(await r.ask("show", ["topic": "needs"]).text.hasPrefix("No pending items.")); let id = await r.raise().item; _ = await r.ask("snooze-need", ["id": .string(id)], as: Rig.app)
        let a = await r.ask("show", ["topic": "needs"]); #expect(a.text.hasPrefix("No pending items.") && a.text.contains("Snoozed") && a.facts.count == 2 && a.outcome == .complete, "\(a.text)")
        #expect(await !r.ask("now").text.contains("pending item")); #expect(await r.hub.icon().signal.needs.isEmpty)
        r.w.peers[0].state = .lastKnown; await r.hub.refreshPeers(); #expect(await r.ask("show", ["topic": "needs"]).text.hasPrefix("No pending items on responding Macs."))
        // On the second, not before.
        var n = NeedItem(id: "n", mac: "pro", text: "", by: "claude", ref: nil, createdAt: .distantPast, clearedAt: nil, snoozedUntil: Date(timeIntervalSince1970: 1000)); let t = n.snoozedUntil!
        #expect(!n.isDue(at: t - 1) && n.isDue(at: t) && n.isDue(at: t + 1)); n.clearedAt = t; #expect(!n.isDue(at: t + 1))
    }
    @Test func theOtherMacsListComesFromItself() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let id = await b.raise("There").item; _ = await a.raise("Here")
        let x = await a.ask("show", ["topic": "needs", "mac": "mini"]); #expect(x.text.contains("There") && !x.text.contains("Here") && x.data?["direct"]?.bool == true && x.facts.first?.id == "mini", "\(x.text)")
        _ = await b.ask("clear-need", ["id": .string(id)], as: Rig.app); let one = await a.ask("show", ["topic": "needs", "mac": "mini", "id": .string(id)]); #expect(one.data?["item"]?["state"]?.string == "cleared" && one.data?["item"]?["clearedAt"]?.string != nil, "\(one)")
        a.w.link = nil; #expect(await a.ask("show", ["topic": "needs", "mac": "mini"]).error?.code == .peerDown)      // an answer that is not that helper's own list
    }
    @Test func aWaitIsForOneItemOnOneMac() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let id = await b.raise("There").item; #expect(await a.ask("wait", ["what": "need", "id": .string(id), "up_to_s": 1]).error?.code == .notFound)      // not on this Mac
        let still = await a.ask("wait", ["what": "need", "id": .string(id), "on": "mini", "up_to_s": 1]); #expect(still.error?.code == .notMet && still.text == "Item still open. Check MacAgentHelper show needs.")
        Task { try? await Task.sleep(for: .seconds(0.3)); _ = await b.ask("clear-need", ["id": .string(id)], as: Rig.app) }
        let met = await a.ask("wait", ["what": "need", "id": .string(id), "on": "mini", "up_to_s": 5]); #expect(met.error == nil && met.text.hasPrefix("Item cleared at ") && met.data?["clearedAt"]?.string != nil, "\(met)")
        let far = await a.ask("report", ["kind": "needs-owner", "text": "x", "on": "mini"], run: "z"); #expect(far.next == ["MacAgentHelper wait need \(far.item) --on mini --up-to 90s"], "\(far)")
        let c = await b.raise("Gone").item; a.w.link = nil; let lost = await a.ask("wait", ["what": "need", "id": .string(c), "on": "mini", "up_to_s": 1]); #expect(lost.error != nil && lost.text.hasPrefix("Item status unknown."))
        
    }
    @Test func aLostReplyIsUnknown() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        #expect(await r.ask("show", ["topic": "request", "id": "r_never"]).text.hasPrefix("No matching request r_never on this Mac."))
        let a = String(repeating: "a", count: 64), args: J = ["kind": "needs-owner", "text": "x"]
        let one = await r.ask("report", args, id: a + "1", run: nil), two = await r.ask("report", args, id: a + "2", run: nil), again = await r.ask("report", args, id: a + "1", run: nil); #expect(one.item != two.item && one.item == again.item); #expect(try await r.open().count == 2)
    }
    @Test func theRecordExplainsWithoutTheWords() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let a = await r.raise("secretquestion", ref: "secretref"); let t1 = Date(); try await Task.sleep(for: .milliseconds(30))
        _ = await r.raise("secretedit", ref: "secretref"); _ = await r.ask("snooze-need", ["id": .string(a.item)], as: Rig.app); let t2 = Date(); try await Task.sleep(for: .milliseconds(30)); _ = await r.finish()
        let was = try await r.hub.needs.asItWas(t1), later = try await r.hub.needs.asItWas(t2); #expect(was.first?.text == "secretquestion" && was.first?.snoozedUntil == nil && later.first?.text == "secretedit" && later.first?.snoozedUntil != nil); #expect(try await r.hub.needs.asItWas(Date()).isEmpty)
        let ev = try await r.ctx.db.events(from: .distantPast).map(\.text); #expect(ev.contains { $0.hasPrefix("Pending item added") } && ev.contains { $0.hasPrefix("Pending item updated") } && ev.contains { $0.hasPrefix("Agent reported completion") } && !ev.joined().contains("secret"), "\(ev)")
        _ = await r.raise("secretopen\nrun this", ref: "/Users/x/secret", as: words); let f = await r.hub.facts(), j = String(decoding: Wire.bytes(f), as: UTF8.self)
        var odd = f.needs[0]; odd.by = "my secret tool"; #expect(odd.knownAuthor == "agent"); #expect(!j.contains("secret") && f.needs.count == 1 && f.macs[0].needs[0].by == "claude" && f.needs[0].ref == nil && f.events.allSatisfy { !["need", "report", "storage", "owner"].contains($0.kind) })
    }
}
