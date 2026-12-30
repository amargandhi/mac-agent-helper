import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Remembers what it was asked and by whom. What PowerKit does with it is tested in PowerKitTests.
actor FakeAwake: PowerService, AwakeService {
    var asked: [(AwakeAct, AwakeWho)] = [], fed: AwakeFeed?, holds: [Hold] = [], r = AwakeReport(at: .now, state: .idle, word: "Automatic", until: nil, mac: false, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [], others: [], rules: [], settings: .init(), preset: nil, hasBattery: true)
    var agents: [Int32?] = [], listener: AsyncStream<Void>.Continuation?, partial = false
    func set(_ f: @Sendable (inout AwakeReport) -> Void) { f(&r); listener?.yield() }
    func half() { partial = true }
    private var file: ConfigStore?; func saving(_ c: ConfigStore) { file = c }        // keeps the choice where PowerKit does
    func status() async -> AwakeStatus { var s = AwakeStatus(mode: r.mode, modeUntil: nil, holds: holds, otherHolders: [], awake: r.mac, note: nil); s.report = r; return s }
    func setMode(_ m: AwakeMode, until: Date?) async throws { r.mode = m }
    var whose: [String: String] = [:]; func holdOwner(_ id: String) async -> String? { holds.contains { $0.id == id } ? whose[id] ?? "" : nil }
    func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold { agents.append(agent); let id = holds.first { whose[$0.id] == who && $0.reason == reason }?.id ?? id; whose[id] = who; let h = Hold(id: id, reason: reason, by: by, proof: proof, pid: pid, startedAt: .now, until: until); holds.removeAll { $0.id == id }; holds.append(h); r.reasons = [AwakeReason(id: id, kind: "request", title: reason, quoted: true, by: by, proof: proof, until: until, display: false, state: r.mode == .off ? .off : .active)]; r.mac = r.mode != .off; return h }
    func release(_ id: String) async throws -> Hold { let h = holds.first { $0.id == id }!; holds.removeAll { $0.id == id }; return h }
    func tick(agentsBusy: Bool) async -> [Hold] { [] }
    func report() async -> AwakeReport { r }; func feed(_ f: AwakeFeed) async { fed = f }
    func act(_ a: AwakeAct, by who: AwakeWho) async throws -> AwakeDone {
        asked.append((a, who)); if case .end(let id) = a { holds.removeAll { $0.id == id } }; if case .set(_, let v) = a { r.settings.display = v.bool ?? false }
        if let file { try await file.update { c in if case .set(_, let v) = a { c.awake?.settings.display = v.bool ?? false }; if case .undo = a { c.awake?.settings.display = false } } }
        return AwakeDone("Fine.", id: "s_1", change: { if case .set = a { "a_1" } else { nil } }(), partial: partial, undid: { if case .undo(let id) = a { id ?? "a_1" } else { nil } }())
    }
    var isIn = true, fresh: [Bool] = []; func unplug() { isIn = false }
    func choices() async -> [AwakeChoice] { [AwakeChoice(id: "drive:D1", kind: "drive", title: "My \"SSD\"", now: isIn ? .yes : .no)] }
    func choices(fresh f: Bool) async -> [AwakeChoice] { fresh.append(f); return await choices() }
    func processes(named q: String) async -> [AwakeChoice] { q == "none" ? [] : [AwakeChoice(id: "pid:7", kind: "command", title: q, now: .yes)] }
    func transfers(in folder: URL) async -> [AwakeChoice] { [] }
    func changes() async -> AsyncStream<Void> { AsyncStream { listener = $0 } }
}

@Suite struct AwakeTests {
    let k = FakeAwake()
    private func rig() async throws -> Rig { let r = try await Rig(power: k); await r.fill(); return r }
    /// A look that is already under way may still bring the reading from before.
    private func seen(_ r: Rig, _ f: (AwakeReport) -> Bool) async throws { for _ in 0..<200 { await r.hub.refreshAwake(); if await r.hub.awake.value?.report.map(f) == true { return }; try await Task.sleep(for: .milliseconds(20)) } }
    private func last() async -> (AwakeAct, AwakeWho)? { await k.asked.last }

    /// The page that is open asks every few seconds. The list goes over once, and again when it is another one.
    @Test func theListOfChoicesIsSentOnce() async throws {
        let r = try await rig(); defer { r.done() }
        let a = try #require(await r.ask("awake", ["choices": true]).data), mark = try #require(a["choicesMark"]?.string); #expect(a["choices"] != nil)
        let b = await r.ask("awake", ["choices": true, "have": .string(mark)]); #expect(b.data?["choicesMark"]?.string == mark && (b.data?["choices"] ?? .null) == .null && b.data?["settings"] != nil); #expect(!b.text.contains("SSD"))
        await k.unplug(); let c = try #require(await r.ask("awake", ["choices": true, "have": .string(mark)]).data); #expect(c["choices"] != nil && c["choicesMark"]?.string != mark)
        #expect(await k.fresh == [true, false, false], "only who has a list can do with the one made last")
        let none = try #require(await r.ask("awake", [:]).data); #expect((none["choicesMark"] ?? .null) == .null && (none["choices"] ?? .null) == .null); #expect(await r.ask("awake", ["have": "x"]).error?.code == .usage)
    }
    @Test func theTableDecidesWhoMay() async throws {
        let r = try await rig(); defer { r.done() }
        let on: JSONValue = .array(["power:ac"]), low: [[String: JSONValue]] = [["action": "start", "for_s": 60], ["action": "rule-add", "name": "x", "when": on], ["action": "end", "id": "s_1"], ["action": "undo"]], screen: [[String: JSONValue]] = [["action": "lock"], ["action": "saver"]], high: [[String: JSONValue]] = [["action": "mode", "mode": "off"], ["action": "set", "name": "display", "value": true], ["action": "shortcut", "name": "timer", "value": "ctrl+k"]]
        for a in low { #expect(await r.ask("awake-set", a).error == nil); #expect(await last()?.1.manage == false) }
        let n = await k.asked.count; for a in high + screen { #expect(await r.ask("awake-set", a).error?.code == .ownerOnly) }; #expect(await k.asked.count == n)
        for a in screen + high { #expect(await r.ask("awake-set", a, as: Rig.app).error == nil) }; #expect(await last()?.1.person == true); #expect(await last()?.1.key == "owner")
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage"])], as: Rig.app).error == nil); for a in high { #expect(await r.ask("awake-set", a).error == nil) }; #expect(await last()?.1.manage == true); #expect(await last()?.1.person == false)
        for a in screen { #expect(await r.ask("awake-set", a).error?.code == .ownerOnly) }      // the screen stays the person's at every level
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "read"])], as: Rig.app).error == nil); #expect(await r.ask("awake-set", low[0]).error?.code == .ownerOnly); #expect(await r.ask("awake-set", low[2]).error == nil); #expect(await r.ask("awake").error == nil)
    }
    @Test func whatIsAskedArrivesWhole() async throws {
        let r = try await rig(); defer { r.done() }
        _ = await r.ask("awake-set", ["action": "start", "for_s": 60, "reason": "build", "display": true]); guard case .start(let s)? = await last()?.0 else { Issue.record("not a start"); return }
        #expect(s.seconds == 60 && s.reason == "build" && s.display == .on && !s.indefinite)
        _ = await r.ask("awake-set", ["action": "edit", "id": "s_1", "display": .null]); guard case .edit("s_1", let e)? = await last()?.0 else { Issue.record("not an edit"); return }; #expect(e.display == .asSet)
        _ = await r.ask("awake-set", ["action": "set", "name": "low-power", "value": false], as: Rig.app); guard case .set("low_power", .bool(false))? = await last()?.0 else { Issue.record("not a setting"); return }
        for bad: [String: JSONValue] in [["action": "stort"], [:], ["action": "start", "for": 60], ["action": "extend", "id": "s_1"], ["action": "end"], ["action": "rule-edit", "id": "r_1"], ["action": "start", "display": "maybe"]] { #expect(await r.ask("awake-set", bad).error?.code == .usage) }
    }
    @Test func theSameRequestActsOnce() async throws {
        let r = try await rig(); defer { r.done() }; for _ in 0..<2 { #expect(await r.ask("awake-set", ["action": "toggle", "what": "timer"], id: "r_t", as: Rig.app).error == nil) }; #expect(await k.asked.count == 1)
    }
    @Test func whatIsSavedButNotInForceIsPartial() async throws { let r = try await rig(); defer { r.done() }; await k.half(); #expect(await r.ask("awake-set", ["action": "start", "for_s": 60]).outcome == .partial) }
    @Test func aRequestIsItsOwnersToEnd() async throws {
        let r = try await rig(); defer { r.done() }; let id = try #require(await r.ask("hold", ["for_s": 60, "reason": "b"]).data?["id"]?.string)
        _ = await r.ask("awake-set", ["action": "pause", "id": .string(id)], run: "s2"); #expect(await last()?.1.key == "claude/s2@40"); #expect(await last()?.1.manage == false)
        _ = await r.ask("awake-set", ["action": "end", "id": .string(id)]); #expect(await last()?.1.key == "claude/s1@40"); #expect(await k.whose[id] == "claude/s1@40"); #expect(await k.holdOwner(id) == nil)     // PowerKit compares the two
    }
    @Test func agentsWaitingForAPersonAreNotWorking() async throws {
        let r = try await rig(); defer { r.done() }; var a = AgentRun(id: "1", pid: 1, tool: "codex", host: "Terminal", project: nil, startedAt: nil, cpuPercent: 1, busy: true), b = a; b.id = "2"; b.tool = "claude"; b.load = AgentLoad(waiting: true); a.load = nil
        r.w.agents = [a, b]; await r.hub.refreshAgents(); await r.hub.refreshAwake(); #expect(await k.fed?.working == ["codex"]); #expect(await k.fed?.work.first?.kind == .answer); #expect(await k.fed?.work.first?.tool == "claude"); #expect(await k.fed?.readAt != nil)
    }
    @Test func anIncompleteScanStillTellsPowerAboutRemoteWork() async throws {
        let r = try await rig(); defer { r.done() }
        let job = AwakeWork(kind: .remote, name: "make", since: .now - 60)
        r.w.scan = AgentScan(runs: [], complete: false, work: [job])
        await r.hub.refreshAgents(); await r.hub.refreshAwake()
        let first = try #require(await k.fed)
        #expect(first.complete == false); #expect(first.work == [job])
        r.w.noList = true; await r.hub.refreshAgents(); await r.hub.refreshAwake()
        #expect(await k.fed?.work == [job]); #expect(await k.fed?.readAt == first.readAt)
    }
    @Test func aHoldSaysWhatIsSoAndWhoAsked() async throws {
        let r = try await rig(); defer { r.done() }; let a = await r.ask("hold", ["for_s": 60, "reason": "b"]); #expect(a.outcome == .complete && a.text.hasPrefix("Done: Pro is held awake")); #expect(await k.agents == [40])
        await k.set { $0.mode = .off }; let b = await r.ask("hold", ["for_s": 60, "reason": "c"]); #expect(b.outcome == .partial && b.text.hasPrefix("Saved, but Pro may sleep. Keep awake is turned off")); #expect(b.data?["id"] != nil)
        for n: JSONValue in [1e20, 410.9, -1, 0] { #expect(await r.ask("hold", ["for_s": 60, "reason": "d", "pid": n]).error?.code == .usage) }
        _ = await r.ask("hold", ["for_s": 60, "reason": "far"], as: Rig.far, via: "mini"); #expect(await k.agents.last == .some(nil))      // another Mac's process number means nothing here
    }
    @Test func renewalNeedsConfirmationOfTheNewExpiry() async throws {
        let r = try await rig(); defer { r.done() }
        let first = await r.ask("hold", ["for_s": 60, "reason": "build"])
        #expect(first.facts.first?.values["active"] == true)
        let flight = await r.hub.inflight
        try #require(flight.begin("awake"))
        let renewed = await r.ask("hold", ["for_s": 600, "reason": "build"])
        flight.end("awake")
        #expect(renewed.data?["id"] == first.data?["id"] && renewed.data?["until"] != first.data?["until"])
        #expect(renewed.outcome == .partial && renewed.facts.first?.values["active"] == .null)
        #expect(renewed.text.contains("not confirmed") && !renewed.text.contains("held awake"))
        var status = await k.status()
        let saved = try #require(status.holds.first)
        status.report?.reasons[0].until = .now + 30
        #expect(Say.active(saved, status, now: .now) == nil)
        status.report?.reasons[0].until = saved.until; status.report?.reasons[0].state = .unconfirmed
        #expect(Say.active(saved, status, now: .now) == nil)
        await k.set { $0.listRead = false }
        let unread = await r.ask("hold", ["for_s": 700, "reason": "build"])
        #expect(unread.outcome == .partial && unread.facts.first?.values["active"] == .null)
    }

    @Test func onlyConfirmedHoldsCount() async throws {
        let r = try await rig(); defer { r.done() }
        _ = await r.ask("hold", ["for_s": 600, "reason": "build"])
        func list() async -> Fact? { await r.hub.refreshAwake(); return await r.ask("show", ["topic": "holds", "on": "pro"]).facts.first }
        #expect(await list()?.values["active"] == 1)
        await k.set { report in
            var rule = report.reasons[0]; rule.id = "rule"; rule.kind = "rule"
            report.reasons[0].state = .paused; report.reasons.append(rule)
        }
        let paused = await list()
        #expect(paused?.values["saved"] == 1 && paused?.values["active"] == 0)
        await k.set { $0.reasons[0].state = .unconfirmed }
        #expect(await list()?.values["active"] == .null)
        await k.set { $0.listRead = false }
        #expect(await list()?.values["saved"] == .null)
    }

    @Test func aLiveMacCannotConfirmAnOldOrExpiredHold() async throws {
        let r = try await rig(); defer { r.done() }
        let id = try #require(await r.ask("hold", ["for_s": 600, "reason": "build"]).data?["id"])
        func look(_ peer: MacSnapshot) async -> Answer {
            var m = peer; m.id = "mini"; m.title = "Mini"
            r.w.peers = [m]; await r.hub.refreshPeers()
            return await r.ask("show", ["topic": "holds", "id": id, "on": "mini"])
        }
        let fresh = await r.hub.me()
        #expect(await look(fresh).facts.first?.values["active"] == true)
        var mixed = fresh, other = try #require(fresh.awake?.holds.first)
        other.id = "old"; other.until = .now - 1; mixed.awake?.holds.append(other)
        let valid = await look(mixed)
        #expect(valid.facts.first?.state == .live && valid.facts.first?.values["active"] == true)
        #expect(await r.ask("show", ["topic": "holds", "on": "mini"]).facts.first?.values["active"] == .null)
        let flight = await r.hub.inflight
        try #require(flight.begin("awake")); await r.hub.refreshAwake(); flight.end("awake")
        let failed = await r.hub.me(); #expect(failed.state == .live)
        var old = fresh, ended = fresh, legacy = fresh
        old.awake?.report?.at = Date().addingTimeInterval(-120)
        ended.awake?.holds[0].until = Date().addingTimeInterval(-1)
        legacy.awake?.report = nil
        for peer in [failed, old, ended, legacy] {
            let a = await look(peer)
            #expect(a.outcome == .partial && a.facts.first?.state == .lastKnown && a.facts.first?.values["active"] == .null)
            #expect(!a.text.contains("in force"))
        }
    }
    @Test func whatIsListedIsNotAlwaysWhatKeepsItAwake() async throws {
        let r = try await rig(); defer { r.done() }; _ = await r.ask("hold", ["for_s": 60, "reason": "b"]); let on = await r.ask("show", ["topic": "holds"]).text; #expect(!on.contains("Not in force"), "\(on)")
        await k.set { $0.mode = .off; $0.mac = false; $0.reasons[0].state = .off }; try await seen(r) { $0.mode == .off }; let off = await r.ask("show", ["topic": "holds"]).text; #expect(off.contains("turned off by the owner, so 1 request is saved but not in force. This Mac may sleep.") && off.contains("Not in force: saved"), "\(off)")
        await k.set { $0.others = [AwakeOther(name: "Zoom", pid: 5, display: true)] }; try await seen(r) { $0.others?.first?.name == "Zoom" }; let z = await r.ask("now").text; #expect(z.contains("Another app keeps this Mac awake."), "\(z)")
        await k.set { $0.others = nil }; try await seen(r) { $0.others == nil }; #expect(await r.ask("now").text.contains("Whether another app keeps it awake is unknown."))
        var m = await r.hub.fleet().macs[0]; m.awake!.report!.at = m.takenAt - 600; #expect(Say.awake(m).contains(" As of ")); m.awake!.report!.at = m.takenAt - 20; #expect(!Say.awake(m).contains(" As of "))
    }
    @Test func twoFirstRequestsMakeOneHold() async throws {
        let r = try await rig(); defer { r.done() }; async let a = r.ask("hold", ["for_s": 60, "reason": "b"]), b = r.ask("hold", ["for_s": 60, "reason": "b"]); let (x, y) = await (a, b); #expect(x.data?["id"] == y.data?["id"]); #expect(await k.holds.count == 1)
    }
    @Test func waitingForAHoldNeedsAReading() async throws {
        let r = try await rig(); defer { r.done() }; var f = await r.hub.fleet(), far = MacSnapshot(id: "mini", title: "Mini", takenAt: .now, state: .live, why: nil); let empty = f.macs[0].awake; f.macs = [f.macs[0]]
        f.macs[0].awake = nil; #expect(Router.hold("h_1", nil, f) == nil); f.macs[0].awake = empty; #expect(Router.hold("h_1", nil, f) == false); f.macs[0].awake!.holds = [Hold(id: "h_1", reason: "", by: "", proof: "", pid: nil, startedAt: .now, until: .now + 9)]; #expect(Router.hold("h_1", nil, f) == true)
        far.awake = f.macs[0].awake; f.macs[0].awake = empty; f.macs.append(far); #expect(Router.hold("h_1", "pro", f) == false); #expect(Router.hold("h_1", nil, f) == true); f.macs[1].state = .lastKnown; #expect(Router.hold("h_1", nil, f) == nil); #expect(Router.hold("h_2", nil, f) == false); #expect(Router.hold("h_2", "mini", f) == nil)
        f.macs = [f.macs[0]]; #expect(Router.hold("h_1", nil, f) == false); f.macs[0].awake!.report!.listRead = false; #expect(Router.hold("h_1", nil, f) == nil)      // the saved list could not be read
        f.macs[0].awake!.report!.listRead = nil; f.macs[0].awake!.report!.at = .now - 120; #expect(Router.hold("h_1", nil, f) == nil)
        f.macs[0].awake!.report!.at = .now; f.macs[0].still = [StandsStill(part: "awake")]
        #expect(Router.hold("h_1", nil, f) == nil)
        await k.set { $0.at = .now - 120 }; await r.hub.refreshAwake()
        let result = await r.ask("wait", ["what": "hold", "id": "h_1", "on": "pro", "up_to_s": 1])
        #expect(result.error?.code == .notMet && result.data?["met"] != true)
    }
    @Test func whatIsNotKnownIsAGapInTheGraph() async throws {
        let r = try await rig(); defer { r.done() }
        for (mac, others, want) in [(false, [AwakeOther](), 0.0), (false, nil, nil), (true, nil, 1)] as [(Bool, [AwakeOther]?, Double?)] {
            await k.set { $0.mac = mac; $0.others = others; $0.state = mac ? .active : others == nil ? .unknown : .idle }; await r.hub.refreshAwake(); await r.hub.record()
            #expect(try await r.ctx.db.run("SELECT value FROM sample WHERE series='awake/pro' ORDER BY rowid DESC LIMIT 1").first?["value"]?.double == want)
        }
    }
    @Test func failedAwakeRefreshRecordsAGapEvenWhenTheMacIsLive() async throws {
        let r = try await rig(); defer { r.done() }
        await k.set { $0.mac = true; $0.state = .active }; await r.hub.refreshAwake(); await r.hub.record()
        let flight = await r.hub.inflight
        try #require(flight.begin("awake")); await r.hub.refreshAwake(); flight.end("awake")
        #expect(await r.hub.me().state == .live); await r.hub.record()
        let rows = try await r.ctx.db.run("SELECT value FROM sample WHERE series='awake/pro' ORDER BY rowid DESC LIMIT 2")
        #expect(rows.count == 2 && rows.first?["value"]?.double == nil && rows.last?["value"]?.double == 1)
    }
    @Test func anUnreadMacIsNotAnIdleOne() async throws { let r = try await Rig(power: k); defer { r.done() }; await r.hub.refreshAwake(); #expect(await k.fed?.working == nil); #expect(await k.fed?.drives == nil) }
    @Test func aChangeIsSeenWithoutWaitingForTheNextRound() async throws {
        let r = try await rig(); defer { r.done() }; let hub = r.hub, t = Task { await hub.followAwake() }; defer { t.cancel() }
        for _ in 0..<100 { if await k.listener != nil { break }; try await Task.sleep(for: .milliseconds(10)) }
        await k.set { $0.word = "Timer" }; for _ in 0..<200 { if await hub.awake.value?.report?.word == "Timer" { return }; try await Task.sleep(for: .milliseconds(10)) }; Issue.record("the change never arrived")
    }
    @Test func sandboxedReadersGetNoNames() async throws {
        let r = try await rig(); defer { r.done() }
        await k.set { $0.reasons = [AwakeReason(id: "s_1", kind: "session", title: "Secret film", quoted: true, by: "claude", proof: "process", while: AwakeMatch(id: "drive:D9", kind: "drive", title: "Client SSD", match: .yes), display: false, state: .active)]; $0.word = "“Secret film”"; $0.others = [AwakeOther(name: "PrivateApp", pid: 4, display: false)] }
        await r.hub.refreshAwake(); let t = String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self); for word in ["Secret film", "Client SSD", "D9", "PrivateApp"] { #expect(!t.contains(word)) }; #expect(t.contains("s_1"))
        #expect(await r.ask("awake").text.contains("\"Secret film\"")); #expect(await r.ask("show", ["topic": "holds"]).text.contains("Awake: \"Secret film\""))
    }
    @Test func reading() async throws {
        let r = try await rig(); defer { r.done() }
        #expect(await r.ask("awake", ["choices": true]).text == "drive:D1  \"My 'SSD'\", matches now"); #expect(await r.ask("awake", ["find": "none"]).text.contains("No running process")); #expect(await r.ask("awake", ["folder": "/no/such"]).error?.code == .notFound); #expect(await r.ask("awake", ["colour": true]).error?.code == .usage)
        await k.set { $0.others = nil }; #expect(await r.ask("awake").outcome == .partial)
        await k.set { $0.others = [AwakeOther(name: "Amphetamine", pid: 5, display: true)] }; #expect(await r.ask("awake").text.contains("only they can end: \"Amphetamine\"")); await r.hub.refreshAwake(); #expect(await r.ask("show", ["topic": "holds"]).text.contains("Awake: \"Amphetamine\" is keeping it awake."))
    }
    @Test func changesAreInTheOneListWithTheirOwnWayBack() async throws {
        let r = try await rig(); defer { r.done() }; _ = await r.ask("awake-set", ["action": "set", "name": "display", "value": true], as: Rig.app)
        let c = try await r.hub.setupStore.history(limit: 5); #expect(c.first?.undo == "MacAgentHelper awake undo a_1"); let n = c.count; _ = await r.ask("awake-set", ["action": "start", "for_s": 60]); #expect(try await r.hub.setupStore.history(limit: 5).count == n)
    }
    @Test func setUpCanChangeTheLimitsAndPutThemBack() async throws {
        let r = try await rig(); defer { r.done() }
        let a = await r.ask("setup-set", ["action": "set", "values": .object(["awake.battery_min": 30, "awake.display": true, "awake.click_min": 90])], as: Rig.app); #expect(a.error == nil, "\(a.text)")
        let s = await r.ctx.config.value.awake?.settings; #expect(s?.battery == 30 && s?.display == true && s?.duration == 5400)
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["awake.battery_min": 3])], as: Rig.app).error?.code == .usage)
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["awake.battery_min": .null])], as: Rig.app).error == nil); #expect(await r.ctx.config.value.awake?.settings.battery == nil)
        #expect(await r.ask("setup-set", ["action": "undo"], as: Rig.app).error == nil); #expect(await r.ctx.config.value.awake?.settings.battery == 30)
    }
    @Test func anotherMacsSessionIsAskedThere() async throws {
        let r = try await rig(); defer { r.done() }; var far = MacSnapshot(id: "mini", title: "Mini", takenAt: .now, state: .live, why: nil), st = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: true, note: nil), rep = await k.r
        rep.reasons = [AwakeReason(id: "s_far", kind: "session", title: "Timer", by: "claude", proof: "process", display: false, state: .active)]; st.report = rep; far.awake = st; r.w.peers = [far]; await r.hub.refreshPeers()
        #expect(await r.ask("awake-set", ["action": "end", "id": "s_far"]).text == "Done on mini."); #expect(await k.asked.isEmpty)
    }
    @Test func theOwnerReachesTheOtherMacAndAPretenderDoesNot() async throws {
        let a = try await Rig(), b = try await Rig(power: k); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        try await b.ctx.config.update { $0.macTitle = "Mini"; $0.peers = [PeerSpec(id: "pro", title: "Pro", hosts: ["pro"])] }; let ra = a.server.router, rb = b.server.router
        a.w.link = { r in var r = r; r.caller.viaPeer = "pro"; return await rb.answer(r, peer: Rig.far) }; b.w.link = { r in var r = r; r.caller.viaPeer = "mini"; return await ra.answer(r, peer: Rig.far) }; await a.fill(); await b.fill(); await b.hub.refreshConfig()
        #expect(await a.ask("awake-set", ["action": "mode", "mode": "off", "on": "mini"], as: Rig.app).error == nil); #expect(await last()?.1.person == true); let n = await k.asked.count
        let liar = Caller(agent: "owner", run: "s9", pid: 1, proof: "owner", viaPeer: "pro", isApp: true); #expect(await rb.answer(Request(verb: "awake-set", args: ["action": "mode", "mode": "off"], caller: liar), peer: Rig.far).error?.code == .ownerOnly); #expect(await k.asked.count == n)
        #expect(await a.ask("awake", ["on": "mini"]).text.hasPrefix("Awake: no."))
    }
    @Test func aHelperThatIsNotRunningIsNamed() async throws {
        let a = try await Rig(); defer { a.w.link = nil; a.done() }; await a.fill(); a.w.link = { Answer(req: $0.id, outcome: .notDone, text: "", error: Failure(.appDown, "Mac Agent Helper is not running on this Mac. The Mac may still sleep.", fix: "Open Mac Agent Helper.", retry: "safe")) }
        let title = try #require(await a.ctx.config.value.peers.first { $0.id == "mini" }?.title)
        for (verb, args) in [("awake-set", ["action": "end", "id": "s_1", "on": "mini"]), ("awake", ["on": "mini"])] as [(String, [String: JSONValue])] {
            let e = try #require(await a.ask(verb, args, as: Rig.app).error, "\(verb)"); #expect(e.message.hasPrefix("Mac Agent Helper is not running on \(title). ")); #expect(e.fix == "Open Mac Agent Helper on \(title).")
        }
    }
    @Test func workAndSleepInWords() async throws {
        let r = try await rig(); defer { r.done() }
        let now = Date(), remote = AwakeWork(kind: .remote, name: "make", since: now - 60)
        await k.set {
            $0.work = [remote, remote, AwakeWork(kind: .remote, name: "sleep", since: now)]; $0.mac = true; $0.state = .active
            $0.reasons = [AwakeReason(id: "auto", kind: "automatic", title: "A command from another Mac", by: "agents", proof: "process", display: false, state: .active)]
            $0.slept = [.init(id: "1", at: now, why: .idle, work: [remote], held: true, mains: true, percent: nil),
                        .init(id: "2", at: now - 3600, until: now - 600, why: .chosen, work: [], held: false, mains: true, percent: nil)]
        }
        let line = await r.ask("awake").text
        #expect(line.hasPrefix("Awake: yes, by a command from another Mac.")); #expect(line.contains("At work now: a command from another Mac (\"make\", \"sleep\").")); #expect(line.contains("Last sleep:"))
        await k.set { $0.reasons.insert(AwakeReason(id: "always", kind: "always", title: "Always", by: "owner", proof: "owner", display: false, state: .active), at: 0) }
        #expect(await r.ask("awake").text.hasPrefix("Awake: yes, by the Always setting and a command from another Mac."))
        let list = await r.ask("awake", ["sleeps": true]).text
        #expect(list.split(separator: "\n").count == 2); #expect(list.contains("while a command from another Mac ran: idle.")); #expect(list.contains("nothing was at work."))
    }
    @Test func aHelperWithoutItSaysSo() async throws { let r = try await Rig(); defer { r.done() }; #expect(await r.ask("awake").error != nil); #expect(await r.ask("awake-set", ["action": "start", "for_s": 60]).error != nil) }
    @Test func aTimeIsTheTimeWhereTheMacIs() throws {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Tokyo")!; let now = Date(timeIntervalSince1970: 1_800_000_000)      // 17:00 in Tokyo
        func t(_ s: JSONValue, _ extra: [String: JSONValue] = [:]) throws -> Double? { try Router.localTime(["until_local": s].merging(extra) { $1 }, now: now, calendar: c)?.timeIntervalSince(now) }
        #expect(try t("18:30") == 5400); #expect(try t("16:00") == 23 * 3600); for bad in ["24:00", "9:00", "ab:cd", "18:3"] { #expect(throws: Failure.self) { try t(.string(bad)) } }; #expect(throws: Failure.self) { try t("18:30", ["until": "2027-01-15T10:00:00Z"]) }
    }
}
