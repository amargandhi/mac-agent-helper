import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// the project’s own notes, 6 to 19: answers an agent could follow to the wrong Mac, the wrong hold or the wrong drive.
@Suite struct LateAnswersTests {
    private typealias Args = [String: JSONValue]
    private func joined() async throws -> (Rig, Rig) { try await TwoMacTests.pair() }
    private func part(_ a: Rig, _ b: Rig) { a.w.link = nil; b.w.link = nil; a.done(); b.done() }

    // 6
    @Test func aStepFromAnotherMacNamesThatMac() async throws {
        let (a, b) = try await joined(); defer { part(a, b) }; let router = a.server.router, who = Who(Request(verb: "backup", caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent)
        func aimed(_ s: String, lookups: Bool = false) async throws -> Answer { try await router.fromFar(Answer(req: "", text: "Paused. \(s)", next: [s], error: Failure(.notMet, "No.", fix: s)), "mini", who, lookups: lookups) }
        for (s, want) in [("MacAgentHelper backup --resume", "MacAgentHelper backup --on mini --resume"), ("MacAgentHelper history", "MacAgentHelper history --on mini"), ("MacAgentHelper show backup", "MacAgentHelper show --on mini backup"), ("MacAgentHelper show holds h_1", "MacAgentHelper show --on mini holds h_1")] {
            let x = try await aimed(s); #expect(x.next == [s + " --on mini"] && x.error?.fix == want && x.text.hasSuffix(want), "\(x)")
        }
        // Where a request is looked up is where it was sent from. A question about that Mac's own request stays there.
        let own = "MacAgentHelper show request r_1"; let here = try await aimed(own); #expect(here.next == [own] && here.error?.fix == own); #expect(try await aimed(own, lookups: true).next == [own + " --on mini"])
        for r in [a, b] { try await r.ctx.config.update { $0.syncEnabled = true } }
        let started = await a.ask("sync", ["on": "mini"]); #expect(started.next == ["MacAgentHelper show sync --on mini"], "\(started.next)")
        let held = await a.ask("hold", ["for_s": 60, "reason": "x", "on": "mini"]), id = held.data?["id"]?.string ?? ""; #expect(held.next == ["MacAgentHelper release \(id) --on mini"], "\(held.next)")
        #expect(await a.ask("sync").next == ["MacAgentHelper show sync"])
    }
    @Test func openTakesAnExactIDFirstAndNeverGuesses() async throws {
        let r = try await Rig(); defer { r.done() }
        try await r.ctx.config.update { $0.macTitle = "mini"; $0.peers = [PeerSpec(id: "mini", title: "Work", hosts: ["w"]), PeerSpec(id: "air", title: "Work", hosts: ["x"])] }; await r.hub.refreshConfig()
        r.w.peers = [MacSnapshot(id: "mini", title: "Work"), MacSnapshot(id: "air", title: "Work")]
        r.w.accounts = [AccountUsage(id: "claude/aa", provider: .claude, email: nil, displayName: "Home", signedInOn: ["pro", "mini", "air"], limits: .unknown("x", source: "x"))]; await r.fill()
        _ = await r.ask("open-account", ["account": "Home", "mac": "mini"]); #expect(r.w.acts == ["call mini open-account "], "\(r.w.acts)")
        #expect(await r.ask("open-account", ["account": "Home", "mac": "Work"]).error?.code == .ambiguous)
    }

    // 7
    @Test func anotherRequestOfTheSameNameConfirmsNothing() async throws {
        let (a, b) = try await joined(); defer { part(a, b) }; let to = a.w.link
        _ = await b.ask("report", ["kind": "done", "text": "theirs"], id: "r_same")
        a.w.link = { q in q.verb == "hold" ? Router.failed(q.id, Failure(.unconfirmed, "lost", retry: "look_up_first")) : await to!(q) }
        #expect(await a.ask("hold", ["for_s": 60, "reason": "x", "on": "mini"], id: "r_same").error?.code == .unconfirmed)
        let l = await a.ask("show", ["topic": "request", "id": "r_same"]); #expect(l.error?.code == .unconfirmed && l.error?.fix == "MacAgentHelper show request r_same", "\(l.text)")
        // The reply is lost, the act is not: then its own number is there.
        a.w.link = { q in let x = await to!(q); return q.verb == "hold" ? Router.failed(q.id, Failure(.unconfirmed, "lost", retry: "look_up_first")) : x }
        _ = await a.ask("hold", ["for_s": 60, "reason": "y", "on": "mini"], id: "r_mine"); let id = try #require(b.w.holds.keys.first)
        let found = await a.ask("show", ["topic": "request", "id": "r_mine"]); #expect(found.error == nil && found.next == ["MacAgentHelper show holds \(id) --on mini"] && !found.facts.contains { $0.what == "receipt" }, "\(found.text) \(found.next)")
        // An older helper sends no number.
        a.w.link = { q in var x = await to!(q); x.facts = []; return x }; #expect(await a.ask("show", ["topic": "request", "id": "r_mine"]).error?.code == .unconfirmed)
    }

    // 8
    @Test func aHoldOnAnotherMacIsTheSameProgramsNextTime() async throws {
        let (a, b) = try await joined(); defer { part(a, b) }; let to = a.w.link, n = Pids()
        a.w.link = { q in var q = q; q.caller.pid = n.next(); return await to!(q) }                // each request arrives in a new process, as over SSH
        func prog(_ pid: Int32, _ tool: Int32, _ start: Double) -> PeerInfo { PeerInfo(pid: pid, agent: "codex", agentPid: tool, tool: .init(pid: tool, started: start)) }
        let me = prog(5, 100, 7)
        let one = await a.ask("hold", ["for_s": 60, "reason": "build", "on": "mini"], as: me), again = await a.ask("hold", ["for_s": 90, "reason": "build", "on": "mini"], as: me)
        let id = try #require(one.data?["id"]?.string); #expect(again.data?["id"]?.string == id && again.text.hasPrefix("Renewed") && b.w.holds.count == 1, "\(again.text)")
        for other in [prog(6, 101, 7), prog(6, 100, 8)] { #expect(await a.ask("release", ["id": .string(id), "on": "mini"], as: other).error?.code == .notYours) }
        #expect(await a.ask("release", ["id": .string(id), "on": "mini"], as: me).error == nil && b.w.holds.isEmpty)
    }
    private final class Pids: @unchecked Sendable { private let l = NSLock(); private var n: Int32 = 900; func next() -> Int32 { l.withLock { n += 1; return n } } }

    // 9
    @Test func aHoldTakenAfterTheLastMessageHasNotEnded() async throws {
        let (a, b) = try await joined(); defer { part(a, b) }
        var m = await b.hub.me(); m.id = "mini"; a.w.peers = [m]; await a.hub.refreshPeers()        // Mini's last message is from before the hold
        let id = try #require(await a.ask("hold", ["for_s": 60, "reason": "x", "on": "mini"]).data?["id"]?.string)
        a.w.peers = [m]; await a.hub.refreshPeers()
        let w = await a.ask("wait", ["what": "hold", "id": .string(id), "up_to_s": 1]); #expect(w.error?.code == .notMet, "\(w.text)")
        #expect(await a.ask("release", ["id": .string(id), "on": "mini"]).error == nil); #expect(await a.ask("wait", ["what": "hold", "id": .string(id), "up_to_s": 5]).error == nil)
    }
    @Test func aListThatWasNotReadDoesNotEndAHold() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        var p = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: false, note: nil), report = Self.report(); report.listRead = false; p.report = report
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", awake: p, accounts: [], needs: [])]; await r.hub.refreshPeers()
        #expect(await r.ask("wait", ["what": "hold", "id": "h_9", "up_to_s": 1]).error?.code == .notMet)
    }
    static func report() -> AwakeReport { AwakeReport(at: Date(), state: .off, word: "", until: nil, mac: false, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [], others: nil, rules: [], settings: AwakeSettings(), preset: nil, hasBattery: false) }

    // 10
    @Test func aStoredHoldIsAReceiptAndNotTheHold() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let args: Args = ["for_s": 60, "reason": "x"]
        let first = await r.ask("hold", args, id: "r_h"), id = try #require(first.data?["id"]?.string); #expect(await r.ask("release", ["id": .string(id)]).error == nil)
        for a in [await r.ask("show", ["topic": "request", "id": "r_h"]), await r.ask("hold", args, id: "r_h")] {
            #expect(a.error == nil && a.text.contains("Hold \(id) was accepted at ") && a.text.contains("Its current state is unknown.") && !a.text.contains("held awake"), "\(a.text)")
            #expect(a.facts.allSatisfy { $0.state == .lastKnown } && !a.facts.isEmpty && a.next == ["MacAgentHelper show holds \(id)"] && a.outcome == first.outcome, "\(a.facts) \(a.next)")
        }
        #expect(r.w.holds.isEmpty && r.w.acts.filter { $0.hasPrefix("hold") }.count == 1)
        var then = Answer(req: "", facts: [Fact(what: "hold", id: "h", state: .live, ageSeconds: 5, src: "x")], data: .object(["id": "h"])); then.at = Date(timeIntervalSinceNow: -7200); let old = Router.receipt("r", "hold", then.at, then)
        #expect((7200...7210).contains(old.facts[0].ageSeconds ?? 0))
        // What was refused was refused, and still says so.
        _ = await r.ask("hold", ["for_s": 90_000, "reason": "x"], id: "r_no"); #expect(await r.ask("show", ["topic": "request", "id": "r_no"]).error?.code == .limit)
    }

    // 11
    @Test func whatIsNotConfirmedAlwaysSaysWhereToLook() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        r.w.link = { q in Router.failed(q.id, Failure(.unconfirmed, "Mini was asked to do this but did not confirm it.", fix: "MacAgentHelper show macs --on mini", retry: "look_up_first")) }
        for on in ["mini", "all"] { let a = await r.ask("backup", ["on": .string(on)], id: "r_" + on); #expect(a.error?.code == .unconfirmed && a.error?.fix == "MacAgentHelper show request r_\(on)" && a.next == ["MacAgentHelper show request r_\(on)"], "\(a.error?.fix ?? "") \(a.next)") }
    }

    // 12
    @Test func theCopyOnThisMacIsNoOtherMac() async throws {
        typealias Row = SyncStatus.PeerSync
        func row(_ id: String, _ ok: Bool) -> Row { Row(id: id, reachable: ok, route: nil, lastSynced: nil, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: ok ? nil : "off") }
        for (rows, asked, met) in [([row("pro", true), row("mini", false)], ["mini"], false), ([row("pro", true), row("mini", false), row("air", true)], ["mini", "air"], true), ([row("pro", true), row("mini", false), row("air", true)], ["mini"], false),
                                   ([row("pro", true)], [], true), ([row("pro", false)], [], false), ([row("mini", false)], nil, false), ([row("pro", true), row("mini", true)], [], true)] as [([Row], [String]?, Bool)] {
            let r = try await Rig(); defer { r.done() }; await r.fill(); await r.hub.refreshSync(); let w = r.w, hub = r.hub
            Task { try? await Task.sleep(for: .seconds(0.3)); var y = w.syncState; y.perPeer = rows; y.asked = asked; y.lastFinished = Date(); w.syncState = y; await hub.refreshSync() }
            let a = await r.ask("wait", ["what": "sync", "up_to_s": 60]); #expect(a.error?.code == (met ? nil : .notMet) && (a.data?["met"] == true) == met, "\(rows.map(\.id)) \(asked ?? []): \(a.text)")
            if rows.contains(where: { $0.id == "mini" && !$0.reachable }) { let said = a.text + (a.error?.message ?? ""); #expect(said.contains("mini")) }
        }
    }

    // 13
    @Test func eachShareHasItsOwnAnswer() throws {
        func share(_ id: String, _ path: String) -> DriveInfo { DriveInfo(id: id, name: (path as NSString).lastPathComponent, kind: .network, mountPath: path, totalBytes: 9, freeBytes: 9, keepFreeBytes: 0) }
        func check(_ path: String, _ a: CanCheck.Answer, place: Bool = true) -> CanCheck { var c = CanCheck("drives", (path as NSString).lastPathComponent, "x", a, "x", from: "helper"); if place { c.place = path }; return c }
        let long = String(repeating: "n", count: 60), pairs = [("/Volumes/Media", "/Users/x/Media"), ("/Volumes/\(long)1", "/Volumes/\(long)2")]
        for (one, two) in pairs {
            var m = MacSnapshot(id: "pro", title: "Pro"); m.drives = [share("a", one), share("b", two)]
            for list in [[check(one, .yes), check(two, .no)], [check(two, .no), check(one, .yes)]] { m.can = list; #expect(Say.check(of: m.drives[0], on: m)?.answer == .yes && Say.check(of: m.drives[1], on: m)?.answer == .no) }
            m.can = [check(one, .yes)]; #expect(Say.check(of: m.drives[1], on: m) == nil)                                      // the other one's answer
            m.can = [check(one, .yes, place: false)]; #expect(Say.check(of: m.drives[0], on: m) == nil && Say.check(of: m.drives[1], on: m) == nil)      // an older check, and two it could be
            m.drives = [share("a", one)]; #expect(Say.check(of: m.drives[0], on: m)?.answer == .yes)
        }
    }

    // 14
    @Test func spaceThatWasNotReadIsNoYes() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.drives[0].spaceKnown = false; await r.fill()
        #expect(await r.hub.canFromReadings().first { $0.id == "space/disk" }?.answer == .unknown)
        for (more, want) in [(-1, CanCheck.Answer.no), (0, .yes), (1, .yes)] as [(Int64, CanCheck.Answer)] {
            r.w.drives[0].spaceKnown = nil; r.w.drives[0].freeBytes = r.w.drives[0].keepFreeBytes + more; await r.hub.refreshDrives()
            #expect(await r.hub.canFromReadings().first { $0.id == "space/disk" }?.answer == want)
        }
    }

    // 15
    @Test func aBackupReadingHasItsOwnMacsDate() async throws {
        let (a, b) = try await joined(); defer { part(a, b) }
        var m = await b.hub.me(); m.id = "mini"; m.backup = BackupStatus(running: false, destination: nil, lastFinished: Date(), sources: [], health: .ok, message: "Fine."); a.w.peers = [m]; await a.hub.refreshPeers()
        // Mini never read its backup. Its message is new all the same.
        let there = await a.ask("show", ["topic": "backup", "mac": "mini"]); #expect(there.facts.allSatisfy { $0.state != .live } && !there.facts.isEmpty && !there.text.contains("Fine."), "\(there.text) \(there.facts)")
        a.w.link = { q in Router.failed(q.id, Failure(.peerDown, "Mini did not answer in time.", retry: "safe")) }
        let down = await a.ask("show", ["topic": "backup", "mac": "mini"]); #expect(down.error == nil && down.facts.first?.state == .lastKnown && down.facts.first?.ageSeconds == nil && down.text.contains("Mini did not answer in time") && down.text.contains("Fine."), "\(down.text)")
    }

    // 17
    @Test func wordsThatOnlyBeginTheSameAreNotTheSame() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let long = String(repeating: "a", count: 80), start = String(repeating: "a", count: 74)
        func need(_ s: String) async -> String? { await r.ask("report", ["kind": "needs-owner", "text": .string(start + s)]).data?["id"]?.string }
        let x = await need(" diskA"), y = await need(" diskB"); #expect(x != nil && y != nil && x != y); #expect(await need(" diskB") == y)
        #expect(try await r.hub.needs.open().map(\.item.text).sorted() == [start + " diskA", start + " diskB"])
        _ = await r.ask("report", ["kind": "failed", "text": .string(String(repeating: "b", count: 155) + " last")]); #expect(try await r.ctx.db.run("SELECT text FROM server_report WHERE kind='failed'").first?["text"]?.string?.hasSuffix(" last") == true)
        #expect(await r.ask("report", ["kind": "done", "text": .string(String(repeating: "c", count: 161))]).error?.message.contains("160 characters") == true)
        for s in [" disk A", " disk B"] { #expect(await r.ask("hold", ["for_s": 60, "reason": .string(long + s)]).error?.message.contains("80 characters") == true) }; #expect(r.w.holds.isEmpty)
        for s in ["disk A", "disk B"] { #expect(await r.ask("hold", ["for_s": 60, "reason": .string(s)]).error == nil) }; #expect(r.w.holds.count == 2)
    }

    // 19
    @Test func theDataHasTheStoresOfTheWords() async throws {
        let r = try await Rig(); defer { r.done() }
        func store(_ id: String, _ t: Provider, _ title: String) -> StoreStatus { StoreStatus(spec: StoreSpec(id: id, tool: t, title: title, path: "/x"), phase: .original, rootID: nil, resolvedPath: "/x", bytes: 1, files: 1, keptOriginal: nil, progress: nil, health: .ok, message: "") }
        var mini = MacSnapshot(id: "mini", title: "Mini"); mini.storage = StorageStatus(roots: [], stores: [store("codex-sessions", .codex, "Codex chats"), store("claude-projects", .claude, "Claude chats")]); r.w.peers = [mini]; await r.fill()
        func ids(_ v: JSONValue?) -> [String] { guard case .array(let l)? = v?["stores"] else { return [] }; return l.compactMap { $0["spec"]?["id"]?.string } }
        let one = await r.ask("show", ["topic": "storage", "id": "codex"]); #expect(one.data?["mac"] == "mini" && ids(one.data) == ["codex-sessions"], "\(one.text)")
        let both = await r.ask("show", ["topic": "storage", "id": "claude"]); guard case .array(let macs)? = both.data?["macs"] else { Issue.record("no list: \(both.text)"); return }
        #expect(macs.map { $0["mac"]?.string } == ["pro", "mini"] && macs.allSatisfy { ids($0) == ["claude-projects"] })
        r.w.link = { q in Router.failed(q.id, Failure(.peerDown, "Off.", retry: "safe")) }; let named = await r.ask("show", ["topic": "storage", "id": "codex", "mac": "mini"]); #expect(named.data?["mac"] == "mini" && ids(named.data) == ["codex-sessions"])
    }
}
