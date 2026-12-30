import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// The faults found by the reviews in the project’s own notes and the project’s own notes. The number of the finding is beside each test.
@Suite struct CommandReviewTests {
    private func count(_ r: Rig, _ table: String) async throws -> Int { try await r.ctx.db.run("SELECT * FROM \(table)").count }

    // MacAgentHelper 1
    @Test(arguments: [1e20, -1e300, 42.8, 1, 10_000_000]) func aBadProcessNumberIsRefusedAndTheHelperLives(_ pid: Double) async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let a = await r.ask("hold", ["for_s": 60, "reason": "build", "pid": .number(pid)])
        #expect(a.error?.code == .usage && a.error?.message.contains("No request added") == true && r.w.acts.isEmpty, "\(a.text)")
        #expect(await r.ask("show").error == nil)
    }

    // MacAgentHelper 2, access 12
    @Test func wordsWithALoginInThemAreRefusedBeforeAnythingIsKept() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let before = try await count(r, "event")
        let mark = "token=EXAMPLE1"
        let tries: [(String, [String: JSONValue])] = [("report", ["kind": "needs-owner", "text": "Connect the drive", "ref": .string(mark)]), ("report", ["kind": "done", "text": .string(mark)]),
            ("peer-discover", ["owner_said": .string("find them " + mark)]), ("storage-move", ["store": "claude-projects", "root": "ssd", "owner_said": "mail sam@example.com"])]
        for (verb, args) in tries {
            let a = await r.ask(verb, args); #expect(a.error?.code == .usage && a.error?.message.contains("Nothing was saved") == true, "\(verb): \(a.text)")
            #expect(!String(decoding: try Wire.encoder().encode(a), as: UTF8.self).contains("EXAMPLE1") && !a.text.contains("sam@"))
        }
        for t in ["server_need", "server_report", "server_request", "server_said"] { #expect(try await count(r, t) == 0, "\(t)") }
        #expect(try await count(r, "event") == before && r.w.acts.isEmpty)
    }
    @Test func aSandboxedReaderGetsNoReferencesAndNoOwnersWords() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        _ = await r.ask("report", ["kind": "needs-owner", "text": "Connect it", "ref": "privateref"])
        _ = await r.ask("peer-discover", ["owner_said": "zebra sentence"]); _ = await r.ask("storage-move", ["store": "claude-projects", "root": "ssd", "owner_said": "giraffe sentence"])
        await r.hub.log("storage", "Owner's words: \"older lion sentence\"")
        #expect(try await r.ctx.db.events(from: .distantPast).contains { $0.text.contains("zebra") })      // kept here, for the owner
        let t = String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self)
        for s in ["privateref", "zebra", "giraffe", "lion"] { #expect(!t.contains(s), "\(s)") }
        #expect(await r.hub.fleet().needs.first?.ref == "privateref")
    }
    @Test func labelsAndPurposesFromAgentsStayOutOfTheRecording() async throws {
        let r = try await Rig(); defer { r.done() }; var mine = World.drive("d1", "SSD", .external, free: 90), theirs = World.drive("d2", "Old", .external, free: 80)
        mine.label = "Ownerlabel"; mine.labelBy = "owner"; mine.purpose = "quietpurpose"; theirs.label = "Agentlabel"; theirs.labelBy = "claude"; r.w.drives += [mine, theirs]; await r.fill()
        _ = await r.ask("label", ["drive": "d2", "label": "Agentlabel"])
        let t = String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self)
        #expect(t.contains("Ownerlabel") && !t.contains("Agentlabel") && !t.contains("quietpurpose"))
    }
    @Test func theOwnersWordsAreKeptWholeOnThisMac() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let said = "Move them to the SSD  when it is quiet, " + String(repeating: "and take your time, ", count: 8) + "but not before six \"o'clock\""
        #expect(await r.ask("storage-move", ["store": "claude-projects", "root": "ssd", "owner_said": .string(said)], id: "r_words").error == nil)
        let row = try #require(try await r.ctx.db.run("SELECT * FROM server_said").first)
        #expect(row["words"]?.string == said && row["request"]?.string == "r_words" && row["verb"]?.string == "storage-move" && row["who"]?.string == "claude/s1")
    }

    // MacAgentHelper 3, access 5
    @Test func anExactIDBeatsATitleInAnyOrder() async throws {
        let air = PeerSpec(id: "air", title: "Mini", hosts: ["air-lan"]), mini = PeerSpec(id: "mini", title: "Studio", hosts: ["mini"])
        for peers in [[air, mini], [mini, air]] {
            let r = try await Rig(); defer { r.done() }
            try await r.ctx.config.update { $0.macTitle = "Mini"; $0.peers = peers }; await r.hub.refreshConfig()
            r.w.peers = [MacSnapshot(id: "air", title: "Mini"), MacSnapshot(id: "mini", title: "Studio")]; await r.fill()
            _ = await r.ask("backup", ["on": "mini"], id: "r_1"); #expect(r.w.acts == ["call mini backup r_1"])
            #expect(await r.ask("backup", ["on": "Mini"]).error?.code == .ambiguous && r.w.acts.count == 1)      // this Mac's title, and Air's
            #expect(await r.ask("show", ["topic": "macs", "id": "mini"]).facts.map(\.id) == ["mini"]); #expect(await r.ask("show", ["topic": "backup", "mac": "Mini"]).error?.code == .ambiguous)
            #expect(await r.ask("wait", ["what": "mac", "id": "mini", "up_to_s": 1]).facts.first?.id == "mini")
            _ = await r.ask("backup", ["on": "stud"], id: "r_2"); #expect(r.w.acts.last == "call mini backup r_2")
            #expect(await r.ask("backup", ["on": ""]).error?.code == .usage && r.w.acts.count == 2)
        }
    }
    @Test func aLongNameIsNotCutToFitAnother() async throws {
        let r = try await Rig(); defer { r.done() }; let long = String(repeating: "x", count: 60)
        try await r.ctx.config.update { $0.macTitle = "All"; $0.peers = [PeerSpec(id: long, title: "One", hosts: ["one"])] }; await r.hub.refreshConfig()
        #expect(await r.ask("backup", ["on": .string(long + "y")]).error?.code == .notFound && r.w.acts.isEmpty)
        _ = await r.ask("backup", ["on": "all"], id: "r_a"); #expect(r.w.acts.contains("call \(long) backup r_a"))
        try await r.ctx.config.update { $0.peers = [PeerSpec(id: "all", title: "One", hosts: ["one"])] }; #expect(await r.ask("backup", ["on": "all"]).error?.code == .ambiguous)
    }

    // MacAgentHelper 5, access 11
    @Test func requestIDsAreNeverCutOrShared() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let x = String(repeating: "x", count: 127), args: [String: JSONValue] = ["kind": "done", "text": "same"]
        for n in ["1", "2", "1"] { #expect(await r.ask("report", args, id: x + n).error == nil) }
        #expect(try await count(r, "server_report") == 2)
        for n in ["1", "2"] { #expect(await r.ask("show", ["topic": "request", "id": .string(x + n)]).text.contains(x + n)) }
        #expect(await r.ask("report", args, id: x + "1", run: "s2").error?.code == .usage)         // another run's id
        for bad in [x + "12", "a b", ""] { #expect(await r.ask("report", args, id: bad).error?.code == .usage); #expect(await r.ask("report", ["kind": "done", "text": "same", "request_id": .string(bad)], as: Rig.far, via: "air").error?.code == .usage) }
        #expect(await r.ask("show", ["topic": "request", "id": .string(x + "12")]).error?.code == .usage)
        #expect(try await count(r, "server_report") == 2)
    }

    // MacAgentHelper 7
    @Test func aRunNamedByAnotherToolIsNotUsed() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let codex = PeerInfo(pid: 51, agent: "codex", agentPid: 41)
        #expect(await r.ask("report", ["kind": "done", "text": "x", "owner_said": "fixed"], as: codex, run: "outer").error != nil)
        #expect(await r.ask("report", ["kind": "done", "text": "x"], as: codex, run: "outer").text.contains("without a chat link")); #expect(!r.w.acts.contains { $0.contains("outer") })
        #expect(await r.ask("report", ["kind": "done", "text": "x"], run: "own").error == nil && r.w.acts.contains("claim own done"))
    }

    // MacAgentHelper 13, access 18
    @Test func aWaitAboutAnotherMacIsAnsweredThere() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let aw = a.w, ah = a.hub, bw = b.w, bh = b.hub
        Task { try? await Task.sleep(for: .seconds(0.4)); aw.syncState.lastFinished = Date(); await ah.refreshSync() }
        #expect(await a.ask("wait", ["what": "sync", "on": "mini", "up_to_s": 2]).error?.code == .notMet)
        Task { try? await Task.sleep(for: .seconds(0.4)); bw.syncState.lastFinished = Date(); await bh.refreshSync() }
        #expect(await a.ask("wait", ["what": "sync", "on": "mini", "up_to_s": 6]).error == nil)
        #expect(await b.ask("wait", ["what": "sync", "up_to_s": 1]).error?.code == .notMet)         // an old finish is not a new one
        let h = try #require(await b.ask("hold", ["for_s": 60, "reason": "build"]).data?["id"]?.string)
        #expect(await a.ask("wait", ["what": "hold", "id": .string(h), "on": "mini", "up_to_s": 1]).error?.code == .notMet)
        #expect(await b.ask("release", ["id": .string(h)]).error == nil); #expect(await a.ask("wait", ["what": "hold", "id": .string(h), "on": "mini", "up_to_s": 3]).error == nil)
        // An account only the asking Mac is signed in to says nothing about the other.
        a.w.accounts = [PictureTests.account(10, Date())]; a.w.accounts[0].signedInOn = ["pro"]; await a.hub.refreshAccounts()
        #expect(await a.ask("wait", ["what": "limit", "id": "claude/a", "up_to_s": 1]).error == nil); #expect(await a.ask("wait", ["what": "limit", "id": "claude/a", "on": "mini", "up_to_s": 1]).error?.code == .notFound)
    }
    @Test func aHoldIsNotOverUntilEveryMacSaysSo() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()                 // Mini has not replied yet
        #expect(await r.ask("wait", ["what": "hold", "id": "h_1", "up_to_s": 1]).error?.code == .notMet)
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers()        // replied, without a power reading
        #expect(await r.ask("wait", ["what": "hold", "id": "h_1", "up_to_s": 1]).error?.code == .notMet)
        r.w.peers[0].awake = await FakeAwake().status(); await r.hub.refreshPeers()
        #expect(await r.ask("wait", ["what": "hold", "id": "h_1", "up_to_s": 1]).error == nil)
    }

    // MacAgentHelper 12
    @Test func aNetworkDriveThatStoppedAnsweringIsNotThere() async throws {
        let r = try await Rig(); defer { r.done() }; var nas = World.drive("net:nas/media", "Media", .network, free: 900); nas.mountPath = "/Volumes/Media"; r.w.drives.append(nas)
        for (answer, ok) in [(CanCheck.Answer.unknown, false), (.no, false), (.yes, true)] {
            await r.hub.works.use { [CanCheck("drives", "Media", "Drive \"Media\"", answer, "x", from: "helper")] }; await r.hub.works.refresh(r.hub); await r.fill()
            #expect(await r.ask("wait", ["what": "drive", "id": "Media", "up_to_s": 1]).error?.code == (ok ? nil : .notMet), "\(answer)")
            #expect(await r.ask("show", ["topic": "drives"]).facts.last?.values["answers"]?.string == answer.rawValue)
        }
    }

    // MacAgentHelper 4, access 14 and 21
    @Test func aQuestionAboutAnotherMacUsesItsOwnRecords() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        _ = await a.ask("report", ["kind": "done", "text": "x"], id: "r7"); _ = await b.ask("hold", ["for_s": 60, "reason": "b"], id: "r7")
        #expect(await a.ask("show", ["topic": "request", "id": "r7", "mac": "mini"]).text.contains("(hold")); #expect(await a.ask("show", ["topic": "request", "id": "r7"]).text.contains("(report"))
        #expect(await a.ask("show", ["topic": "request", "id": "none", "mac": "mini"]).error?.code == .notFound)
        #expect(await a.ask("show", ["topic": "setup", "mac": "mini"]).error == nil)
        _ = await a.ask("report", ["kind": "needs-owner", "text": "On Pro"]); _ = await b.ask("report", ["kind": "needs-owner", "text": "On Mini"])
        var m = await b.hub.me(); m.id = "mini"; for i in m.needs.indices { m.needs[i].mac = "mini" }; a.w.peers = [m]; await a.hub.refreshPeers()
        let n = await a.ask("show", ["topic": "needs", "mac": "mini"]).text; #expect(n.contains("On Mini") && !n.contains("On Pro"))
    }
    @Test func aLookupNeverSaysALostActIsSafeToRepeat() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        // Still on its way: the other Mac has no record of it yet.
        r.w.link = { q in if q.verb == "show" { return Router.failed(q.id, Failure(.notFound, "No request r_b in the last 24 hours on this Mac.", retry: "safe")) }
            try? await Task.sleep(for: .seconds(1.5)); return Router.failed(q.id, Failure(.unconfirmed, "lost", retry: "look_up_first")) }
        #expect(await r.ask("backup", ["on": "mini", "timeout_s": 1], id: "r_b").error?.code == .unconfirmed)
        for wait in [0.0, 1.2] { try await Task.sleep(for: .seconds(wait)); let l = await r.ask("show", ["topic": "request", "id": "r_b"]); #expect(l.error?.code == .unconfirmed && l.error?.retry == "look_up_first", "\(l.text)") }
    }
    @Test func aRefusalKeepsItsReasonWhenLookedUp() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let first = await r.ask("hold", ["for_s": 90_000, "reason": "x"], id: "r_l"), again = await r.ask("show", ["topic": "request", "id": "r_l"])
        #expect(first.error?.code == .limit && again.error?.code == .limit && again.error?.fix == first.error?.fix && again.error?.retry == first.error?.retry)
    }

    // MacAgentHelper 9, access 15
    @Test func allMacsTogetherKeepEachAnswer() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.syncEnabled = true }; await r.fill()
        r.w.link = { q in Router.failed(q.id, Failure(.unconfirmed, "Mini did not reply.", retry: "look_up_first")) }; let lost = await r.ask("sync", ["on": "all"], id: "b7")
        #expect(lost.outcome == .unconfirmed && lost.error?.code == .unconfirmed && lost.error?.retry == "look_up_first" && lost.error?.fix == "MacAgentHelper show request b7", "\(lost.error?.fix ?? "")")
        #expect(lost.error?.message.contains("Pro: Sync started") == true && lost.error?.message.contains("Mini: unconfirmed") == true)
        // Looked up later: only Mini is asked, and nothing is started twice.
        #expect(await r.ask("show", ["topic": "request", "id": "b7"]).error?.code == .unconfirmed)
        let mine = try #require(await r.hub.requests.find("b7")?.attempt)
        r.w.link = { q in #expect(q.verb == "show"); return Answer(req: q.id, text: "Request b7 (sync, just now): Sync started on Mini.", facts: [Fact(what: "receipt", id: "b7", state: .live, ageSeconds: 0, src: "helper", values: ["attempt": .string(mine)])]) }
        let found = await r.ask("show", ["topic": "request", "id": "b7"]); #expect(found.error == nil && found.outcome == .complete && found.text.contains("Mini: Request b7"), "\(found.text)")
        r.w.link = { q in Answer(req: q.id, outcome: .partial, text: "Starting.") }; #expect(await r.ask("vpn", ["action": "off", "on": "all"]).outcome == .partial)
        r.w.link = { q in Router.failed(q.id, Failure(.limit, "No.")) }; let some = await r.ask("vpn", ["action": "off", "on": "all"]); #expect(some.outcome == .partial && some.error == nil && some.text.contains("Mini: not done"))
        r.w.link = { q in Answer(req: q.id, text: "Fine.") }; let ok = await r.ask("vpn", ["action": "off", "on": "all"]); #expect(ok.outcome == .complete)
        guard case .array(let macs)? = ok.data?["macs"] else { Issue.record("no list"); return }; #expect(macs.map { $0["id"]?.string } == ["pro", "mini"] && macs[1]["outcome"] == "complete")
    }
    @Test func aHoldWithKeepAwakeOffDoesNotClaimTheMacIsAwake() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.mode = .off
        let a = await r.ask("hold", ["for_s": 60, "reason": "b"]); let id = r.w.holds.keys.first ?? ""
        #expect(a.text.hasPrefix("Saved, but Pro may sleep. Keep awake is turned off") && a.text.contains(id) && a.facts.first?.values["active"] == false && a.outcome == .partial, "\(a.text)")
    }

    // MacAgentHelper 14
    @Test func everyTopicSaysWhenItWasRead() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.refreshNetwork(); await r.hub.refreshSync()
        for (topic, state) in [("network", Freshness.live), ("storage", .live), ("sync", .live), ("backup", .unknown), ("holds", .live)] {
            let a = await r.ask("show", ["topic": .string(topic)]); #expect(a.facts.first?.id == "pro" && a.facts.first?.state == state, "\(topic)"); #expect((a.outcome == .partial) == (a.facts.contains { $0.state != .live }))
        }
        #expect(await r.ask("show", ["topic": "holds"]).facts.map(\.state) == [.live, .unknown])      // Mini has not said
    }

    // access 9
    @Test func twoRunsWithNoIDStaySeparateOnAnotherMac() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let one = PeerInfo(pid: 5, agent: "antigravity", agentPid: 100), two = PeerInfo(pid: 6, agent: "antigravity", agentPid: 200)
        _ = await a.ask("hold", ["for_s": 7200, "reason": "render", "on": "mini"], as: one, run: nil); let second = await a.ask("hold", ["for_s": 600, "reason": "render", "on": "mini"], as: two, run: nil)
        #expect(b.w.holds.count == 2); let id = try #require(second.data?["id"]?.string)
        #expect(await a.ask("release", ["id": .string(id), "on": "mini"], as: one, run: nil).error?.code == .notYours)
        #expect(await a.ask("release", ["id": .string(id), "on": "mini"], as: PeerInfo(pid: 9, agent: "antigravity", agentPid: 200), run: nil).error == nil)
    }
    // agent-user 11
    @Test func doneWithoutARunClearsOnlyWhatWasNamed() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.drives += [World.drive("d1", "SSD", .external, free: 90), World.drive("d2", "Old", .external, free: 80)]; await r.fill(); let app = PeerInfo(pid: 5, agent: "antigravity", agentPid: 100, tool: .init(pid: 100, started: 7))
        for ref in ["d1", "d2"] { _ = await r.ask("report", ["kind": "needs-owner", "text": "Look at it", "ref": .string(ref)], as: app, run: nil) }
        #expect(await r.ask("report", ["kind": "done", "text": "x"], as: app, run: nil).error == nil); #expect(await r.hub.fleet().needs.count == 2)
        _ = await r.ask("report", ["kind": "done", "text": "x", "ref": "SSD"], as: app, run: nil); #expect(await r.hub.fleet().needs.map(\.ref) == ["d2"])
    }

    // MARK: One at a time
    @Test func aFullSyncAskedForDuringAnOrdinaryOneFollowsIt() async throws {
        let r = try await Rig(); defer { r.done() }; let h = r.hub
        var got: [Hub.SyncStart] = []; for full in [false, false, true, true] { got.append(await h.reserveSync(force: full)) }
        #expect(got == [.now, .running, .after, .running])
        #expect(await r.ask("sync", ["force": true]).text.contains("already running"))
        #expect(await h.releaseSync()); #expect(await h.running("sync")); #expect(await h.reserveSync(force: true) == .running)
        #expect(await !h.releaseSync()); #expect(await !h.running("sync"))
        async let a = r.ask("sync", ["force": true]), b = r.ask("sync", ["force": true]); _ = await (a, b); for _ in 0..<100 where !r.w.acts.contains("sync true") { try await Task.sleep(for: .milliseconds(50)) }; try await Task.sleep(for: .milliseconds(200))
        #expect(r.w.acts.filter { $0 == "sync true" }.count <= 2 && r.w.acts.contains("sync true"))
    }
    @Test func waitsLeaveRoomForOtherWork() async throws {
        let p = WaitPlaces(2); #expect(p.take() && p.take() && !p.take()); p.give(); #expect(p.take())
        let r = try await Rig(); defer { r.done() }; await r.fill(); let w = r.server.router.waits; var n = 0; while w.take() { n += 1 }
        #expect(n == 112); let a = await r.ask("wait", ["what": "mac", "id": "mini", "up_to_s": 1]); #expect(a.error?.code == .limit && a.error?.message == "Too many waits. This wait did not start."); #expect(await r.ask("now").error == nil)
        w.give(); #expect(await r.ask("wait", ["what": "mac", "id": "pro", "up_to_s": 1]).error == nil); #expect(w.take() && !w.take())
    }
    @Test func reportsAtOnceMakeOneItemAndNeverASixth() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        for i in 0..<4 { #expect(await r.ask("report", ["kind": "needs-owner", "text": "x", "ref": .string("d\(i)")]).error == nil) }
        let all = await withTaskGroup(of: Answer.self) { g in for i in 0..<6 { g.addTask { await r.ask("report", ["kind": "needs-owner", "text": "Connect it", "ref": .string(i < 3 ? "same" : "other\(i)")]) } }; var o: [Answer] = []; for await a in g { o.append(a) }; return o }
        #expect(try await r.hub.needs.open().count == 5 && all.filter { $0.error?.code == .limit }.count >= 2)
        try await r.ctx.db.run("CREATE TRIGGER stop BEFORE INSERT ON server_report BEGIN SELECT RAISE(ABORT,'no'); END")
        #expect(await r.ask("report", ["kind": "done", "text": "Finished"]).error != nil); #expect(try await r.hub.needs.open().count == 5, "nothing is cleared when the report could not be saved")
        #expect(await r.ask("report", ["kind": "needs-owner", "text": "New"], run: "s2").error != nil); #expect(try await r.hub.needs.open().count == 5)
    }

    // MARK: The one that was named
    @Test func aNamedMacAnswersForItselfAlone() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [MacSnapshot(id: "mini", title: "Mini", drives: [World.drive("m", "HD", .internal, free: 400)])]; await r.fill()
        #expect(await r.ask("fit").facts.map(\.id).count == 2)
        let a = await r.ask("fit", ["on": "pro"]); #expect(a.facts.map(\.id) == ["pro"] && a.data?["checked_mac"] == "pro" && a.data?["shell_mac"] == "pro")
        #expect(await r.ask("fit", as: Rig.far, via: "mini").facts.map(\.id) == ["pro"])
        r.w.link = { Answer(req: $0.id, text: "Pro: yes.", facts: [Fact(what: "mac", id: "mini", state: .live, ageSeconds: 0, src: "x", values: ["answer": "no"]), Fact(what: "mac", id: "pro", state: .live, ageSeconds: 0, src: "x", values: ["answer": "yes"])]) }
        #expect(await r.ask("fit", ["on": "mini"]).error?.code == .failed)
        r.w.link = { Answer(req: $0.id, text: "Mini: no.", facts: [Fact(what: "mac", id: "mini", state: .live, ageSeconds: 0, src: "x", values: [:])], data: .object(["checked_mac": "mini"])) }
        let b = await r.ask("fit", ["on": "mini"]); #expect(b.data?["checked_mac"] == "mini" && b.data?["shell_mac"] == "pro")
    }
    @Test func aTopicShowsTheOneThatWasNamed() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.drives.append(World.drive("d1", "Scratch", .external, free: 100)); r.w.accounts = [PictureTests.account(10, Date())]; await r.fill()
        #expect(await r.ask("show", ["topic": "drives", "id": "scratch"]).facts.map(\.id) == ["d1"]); #expect(await r.ask("show", ["topic": "drives", "id": "none"]).error?.code == .notFound)
        #expect(await r.ask("show", ["topic": "usage", "id": "Team"]).facts.count == 1); #expect(await r.ask("show", ["topic": "storage", "id": "codex"]).error?.code == .notFound); #expect(await r.ask("show", ["topic": "storage", "id": "claude"]).text.contains("Claude chats"))
    }
    @Test func liveFleetChecksAPreviouslyResponsiveMacAgain() async throws {
        let r = try await Rig(); defer { r.done() }
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.fill()
        #expect(await r.ask("show", ["topic": "fleet"]).facts.first { $0.id == "mini" }?.state == .live)
        await r.hub.forgetHeard(); r.w.peers = []
        let a = await r.ask("show", ["topic": "fleet", "require_live": true])
        #expect(a.outcome == .partial && a.facts.first { $0.id == "mini" }?.state == .lastKnown)
        #expect(a.data?["noReply"] == .array(["mini"]))
    }

    @Test func aMacThatNeverRepliedHasNoLastTime() {
        for at in [Date.distantPast, .init(timeIntervalSince1970: 0)] { let m = MacSnapshot(id: "air", title: "Air", takenAt: at, state: .unknown); #expect(!Say.isHeard(m) && Say.fitRow(m).1 == "Air unknown: no current reading. It has not replied yet.") }
        #expect(Say.fitRow(MacSnapshot(id: "air", title: "Air", takenAt: Date() - 600, state: .lastKnown)).1.contains("Last known 10 min ago."))
    }
    @Test func fleetCanBeAboutOneMac() async throws {
        let r = try await Rig(); defer { r.done() }; var theirs = PictureTests.account(20, Date()); theirs.id = "claude/theirs"; theirs.displayName = "Theirs"; theirs.email = "theirs@example.com"; theirs.signedInOn = ["mini"]
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [theirs])]; r.w.accounts = [PictureTests.account(10, Date())]; await r.fill()
        let a = await r.ask("show", ["topic": "fleet", "on": "mini"]); #expect(a.facts.filter { $0.what == "mac" }.map(\.id) == ["mini"], "\(a.text)")
        #expect(a.text.contains("1 Mac") && a.text.contains("Theirs") && !a.text.contains("this Mac") && !a.text.contains("Team"), "\(a.text)")
        // One account on both Macs: the other Mac is not in this answer, so it is not there by its id either.
        var both = PictureTests.account(20, Date()); both.id = "claude/both"; both.displayName = "Both"; both.signedInOn = ["mini"]; r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [both])]; both.signedInOn = ["pro"]; r.w.accounts = [both]; await r.fill()
        let b = await r.ask("show", ["topic": "fleet", "on": "mini"]).text; #expect(b.contains("\"Both\" on Mini:"), "\(b)")
    }
    /// An account named by an address is called by its provider and the end of its ID in some answers. That name works in every question.
    @Test func anAccountAnswersToTheNameItWasShownBy() async throws {
        let r = try await Rig(); defer { r.done() }; var a = PictureTests.account(10, Date()); a.id = "claude/0123456789"; a.displayName = "person@example.com"; a.signedInOn = ["pro"]; r.w.accounts = [a]; await r.fill()
        let shown = await r.ask("show", ["topic": "fleet"]).text; #expect(shown.contains("Claude 6789"), "\(shown)")
        #expect(await r.ask("show", ["topic": "usage", "id": "Claude 6789"]).facts.map(\.id) == ["claude/0123456789"]); #expect(try Router.named("claude 6789", in: [a]).id == a.id)
        #expect(await r.ask("wait", ["what": "limit", "id": "Claude 6789", "up_to_s": 1]).error?.code != .notFound)
    }

    @Test func fleetRedactsMacTitlesThroughoutTheAnswer() async throws {
        let r = try await Rig(); defer { r.done() }
        for title in ["/private/synthetic/desk", "synthetic@example.test"] {
            r.w.peers = [MacSnapshot(id: "mini", title: title)]; await r.fill()
            let a = await r.ask("show", ["topic": "fleet"])
            #expect(a.facts.first { $0.id == "mini" }?.values["title"] == "mini")
            #expect(try !String(decoding: a.written(), as: UTF8.self).contains("synthetic"))
        }
    }

    @Test func historicalSpaceDoesNotUseTodaysMinimum() async throws {
        let r = try await Rig(); defer { r.done() }
        r.w.drives[0].keepFreeBytes = 30_000_000_000; await r.fill()
        let at = Date().addingTimeInterval(-3600)
        try await r.ctx.db.run("INSERT INTO sample VALUES(?,'disk/pro/int',5,'macos')", [.real(at.timeIntervalSince1970 - 1)])
        for (topic, id) in [("macs", "pro"), ("drives", "int")] {
            let a = await r.ask("show", ["topic": .string(topic), "at": Wire.value(at), "id": .string(id)])
            let v = try #require(a.facts.first?.values)
            #expect(v["free_gb"] == .null && v["floor_gb"] == .null && v["spare_gb"] == 5)
            #expect(a.text.contains("above its minimum"))
        }
    }

    @Test func recordedAgentCountsDoNotComeFromAnEmptyList() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let at = Date().addingTimeInterval(-3600), t = at.timeIntervalSince1970
        try await r.ctx.db.run("INSERT INTO sample VALUES(?1,'agents/mini',3,'peer'),(?1,'cpu/pro',25,'macos')", [.real(t - 1)])
        let a = await r.ask("show", ["topic": "macs", "at": Wire.value(at), "id": "mini"])
        #expect(a.text.contains("3 agents working") && a.facts.first?.values["agents_working"] == 3)
        let b = await r.ask("show", ["topic": "macs", "at": Wire.value(at), "id": "pro"])
        #expect(b.text.contains("CPU 25%") && b.facts.first?.values["agents_working"] == .null)
    }

    @Test func oneHoldSaysWhetherItIsInForce() async throws {
        let power = FakeAwake(), r = try await Rig(power: power); defer { r.done() }
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", awake: await power.status())]; await r.fill()
        let h = await r.ask("hold", ["for_s": 600, "reason": "build"]).facts[0].id
        func look() async -> Answer { await r.ask("show", ["topic": "holds", "id": .string(h)]) }
        var a = await look(); #expect(a.facts.map(\.id) == [h] && a.facts[0].values["active"] == true && a.text.contains("in force"), "\(a.text)")
        await power.set { $0.mode = .off; $0.mac = false; $0.reasons[0].state = .off }; await r.hub.refreshAwake(); a = await look(); #expect(a.facts[0].values["active"] == false && a.text.contains("Keep awake is off. This Mac may sleep"))
        #expect(await r.ask("show", ["topic": "holds", "id": "h_none"]).error?.code == .notFound)
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", takenAt: Date(timeIntervalSinceNow: -7200), state: .lastKnown)]; await r.hub.refreshPeers()
        let b = await r.ask("show", ["topic": "holds", "id": "h_none"]); #expect(b.error == nil && b.outcome == .partial && b.text.contains("unknown"))
    }

    // MARK: The first answer
    @Test func aQuietMacSaysTwoLinesAndWhereTheRestIs() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; r.w.accounts = [PictureTests.account(10, Date())]; await r.fill(); await r.hub.refreshProxy()
        let a = await r.ask("now"); #expect(a.text == "This Mac \"Pro\" · room for another agent: yes.\nStartup disk · 25 GB above its minimum.\nAll readings · MacAgentHelper show macs pro" && a.next.isEmpty && a.data?["shell_mac"] == "pro", "\(a.text)")
        #expect(await r.ask("show").text == a.text)
    }
    @Test func theFirstAnswerSaysWhatCouldStopTheJob() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.mode = .off; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]
        r.w.drives = [World.drive("int", "HD", .internal, free: 12), World.drive("d1", "do evil", .external, free: 3)]
        var gone = PictureTests.account(100, Date()); gone.id = "claude/old"; gone.displayName = "Gone"; gone.email = "gone@example.com"; gone.limits.value![0].resetsAt = Date(timeIntervalSinceNow: -60)
        r.w.accounts = [gone, PictureTests.account(96, Date())]; await r.fill(); _ = await r.ask("report", ["kind": "needs-owner", "text": "do evil"])
        let t = await r.ask("now").text; #expect(t.contains("room for another agent: no") && t.contains("the startup disk is 3.0 GB below its minimum of 15 GB") && !t.contains("Startup disk ·") && t.contains("External drive with no label yet · 3.0 GB free, minimum 15 GB") && t.contains("\"Team\"") && t.contains("5 hours 96% used, resets") && !t.contains("Gone") && !t.contains("evil"), "\(t)")
        #expect(t.contains("Keep awake is off. This Mac may sleep.") && t.contains("1 pending item"))
    }
    @Test func thePastSaysOnlyWhatWasRecorded() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let t = Date().addingTimeInterval(-7200)
        try await r.ctx.db.record("state/pro", 2, at: t); try await r.ctx.db.record("disk/pro/int", 5, at: t)
        let a = await r.ask("show", ["topic": "drives", "at": Wire.value(t.addingTimeInterval(30))]).text; #expect(a.contains("5.0 GB above its minimum then") && !a.contains("floor") && !a.contains("GB free"), "\(a)")
    }
    /// The app names the Mac that was on show. Once that has gone, one that is called the same is not meant.
    @Test func aMacThatHasGoneIsNotLookedUpByName() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.syncEnabled = true; $0.macTitle = "Air"; $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])] }; await r.hub.refreshConfig(); await r.fill()
        #expect(await r.ask("backup", ["on": "air", "on_exact": true]).error?.code == .notFound && r.w.acts.isEmpty)
        _ = await r.ask("backup", ["on": "mini", "on_exact": true], id: "r_e"); #expect(r.w.acts == ["call mini backup r_e"])
        #expect(await r.ask("sync", ["on": .string(r.hub.macID), "on_exact": true]).error == nil)
    }
}
