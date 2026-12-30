import Darwin
import Foundation
import Testing
import HelperCore
import HelperFacts
import HelperLink
@testable import HelperServer

@Suite struct LinkSummaryTests {
    private func ask(_ r: Rig, _ since: String = "none") async -> Answer {
        await r.ask("snapshot", ["scope": "fleet", "background": true, "link": "summary", "since": .string(since)])
    }
    private func account(_ i: Int, used: Double? = 50) -> AccountUsage {
        let now = Date(), later = now.addingTimeInterval(7200), address = "person\(i)@example.test"
        var w = LimitWindow(id: "5h", title: address, usedPercent: used, resetsAt: later, durationSeconds: 18000)
        w.extra = false
        var extra = LimitWindow(id: "extra", title: "Extra", usedPercent: nil, resetsAt: nil, durationSeconds: nil)
        extra.extra = true
        let list = [w, LimitWindow(id: "week", title: "Week", usedPercent: 12.5, resetsAt: later, durationSeconds: 604800), extra]
        return AccountUsage(id: "codex/\(i)", provider: .codex, email: address, displayName: i == 0 ? address : "\(i) " + String(repeating: "Long name ", count: 40),
                            limits: Reading(list, state: .live, at: now, source: "test"))
    }
    private func agent(_ id: String) -> AgentRun {
        AgentRun(id: id, pid: 1, tool: "codex", host: "Terminal", project: nil, startedAt: nil, cpuPercent: 5, busy: true)
    }

    @Test func featuresAndOldPaths() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let a = await r.ask("snapshot", ["scope": "fleet", "link": "features"])
        let c = try Wire.decode(Capabilities.self, from: #require(a.data?["link"]))
        #expect(c.major == 1 && c.minor == 0)
        #expect(c.features == ["summary", "revisions", "icon", "series", "live", "request", "needs.snooze"])
        #expect(c.limits == ["live_points": 320, "series_names": 60, "request_id_bytes": 128])
        #expect(await r.ask("snapshot", ["scope": "fleet", "link": "later"]).error?.code == .usage)

        // Fix only the envelope clock and id. Keep the raw payload intact, including its key order.
        let f = await r.hub.fleet(), id = "r_same"
        let old = await r.ask("snapshot", ["scope": "fleet"], id: id)
        var original = Answer(req: id, text: old.text, raw: Wire.bytes(f)); original.at = old.at
        #expect(SocketServer.line(old) == SocketServer.line(original))
        var far = await r.ask("snapshot", ["scope": "fleet", "link": "summary"], id: id, as: Rig.far, via: "mini")
        far.at = old.at
        #expect(SocketServer.line(far) == SocketServer.line(old))
        let me = await r.ask("snapshot", ["scope": "me"], id: id)
        var ignored = await r.ask("snapshot", ["scope": "me", "link": "later"], id: id); ignored.at = me.at
        #expect(SocketServer.line(me) == SocketServer.line(ignored))
        let at = Wire.value(Date().addingTimeInterval(-300))
        let past = await r.ask("snapshot", ["scope": "fleet", "at": at], id: id)
        var then = await r.ask("snapshot", ["scope": "fleet", "at": at, "link": "later"], id: id); then.at = past.at
        #expect(SocketServer.line(past) == SocketServer.line(then))
    }

    @Test func summaryMatchesTheFleetAndChangesWithIt() async throws {
        let r = try await Rig(); defer { r.done() }
        r.w.reads = true; r.w.accounts = [account(0), account(1, used: nil)]
        var waiting = agent("waiting"); waiting.load = AgentLoad(waiting: true)
        r.w.agents = [agent("busy"), waiting]
        await r.fill(); await r.hub.refreshBackup()
        let a = try Answer.read(SocketServer.line(await ask(r))), d = try #require(a.data)
        let s = try Wire.decode(Summary.self, from: d), f = await r.hub.fleet()
        #expect(d["link"] == 1)
        #expect(Wire.value(s) == Wire.value(SummaryFacts.summary(f, now: a.at)))
        #expect(s.me == "pro" && s.macs.map(\.id) == f.macs.map(\.id))
        let m = try #require(s.macs.first), other = try #require(s.macs.last)
        #expect(m.agents == 2 && m.working == 1 && m.room == "yes" && m.awake == false && m.health == .ok)
        #expect(other.state == .unknown && other.agents == nil && other.working == nil && other.awake == nil && other.health == .unknown)
        #expect(s.needs.silent.contains("mini"))
        let first = try #require(s.allowances.first { $0.id == "codex/0" })
        #expect(first.name == nil && first.windows.map(\.used) == [50, 12.5, nil])
        #expect(first.windows.map(\.extra) == [nil, nil, true])
        let mark = try #require(d["revision"]?.string)
        #expect(await ask(r, mark).data == .object(["revision": .string(mark), "unchanged": true]))
        r.w.accounts = [account(0, used: 99), account(1, used: nil)]; await r.hub.refreshAccounts()
        let updated = try #require(await ask(r, mark).data?["revision"]?.string)
        #expect(mark != updated)
        r.w.agents = []; await r.hub.refreshAgents()
        let changed = try #require(await ask(r, updated).data)
        #expect(changed["revision"]?.string != updated && changed["unchanged"] == nil)
        #expect(try Wire.decode(Summary.self, from: changed).macs.first?.working == 0)
    }

    @Test func olderWindowAndMissingReadings() throws {
        let then = Date(timeIntervalSince1970: 100)
        var a = account(0), m = MacSnapshot(id: "m", title: "me@example.test")
        a.limits.value?[1].readAt = then
        m.awake = AwakeStatus(mode: .on, modeUntil: nil, holds: [], otherHolders: [], awake: true, note: nil)
        m.still = [.init(part: "awake")]
        let other = MacSnapshot(id: "x@example.test", title: "X@example.test", state: .lastKnown)
        let busy = MacSnapshot(id: "b", title: "Busy", state: .lastKnown, agents: [agent("busy")])
        let f = FleetSnapshot(me: "m", macs: [m, other, busy], accounts: [a], needs: [], events: [])
        let s = try Wire.decode(Summary.self, from: Wire.value(SummaryFacts.summary(f, now: Date())))
        #expect(s.allowances.first?.windows.map(\.readAt) == [nil, then, nil])
        #expect(s.macs.map(\.title) == ["m", "", "Busy"])
        #expect(s.macs.map(\.awake) == [nil, nil, nil])
        #expect(s.macs.map(\.agents) == [0, nil, 1] && s.macs.map(\.working) == [0, nil, 1])
    }

    @Test func needsFollowTheirOwnClockAndList() {
        let now = Date(timeIntervalSince1970: 2000)
        var m = MacSnapshot(id: "m", title: "Mac\nhere"), other = MacSnapshot(id: "x", title: "Other", state: .lastKnown)
        m.backup = BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .warning, message: "")
        other.backup = m.backup
        let items = ["a", "b", "c"].map { id in NeedItem(id: id, mac: id == "c" ? "x" : "m", text: "private", by: "test", ref: nil, createdAt: now, snoozedUntil: id == "b" ? now.addingTimeInterval(1) : nil) }
        let f = FleetSnapshot(me: "m", macs: [m, other], accounts: [], needs: items, events: [])
        let summary = SummaryFacts.summary(f, now: now)
        #expect(summary.needs == .init(pending: 1, snoozed: 1, lastKnown: 1, silent: ["x"]))
        #expect(summary.macs.map(\.health) == [.warning, .unknown] && summary.macs[0].title == "Mac here")
        #expect(SummaryFacts.summary(f, now: now.addingTimeInterval(1)).needs.pending == 2)
    }

    @Test func sizePrivacyAndProcessorTime() async throws {
        let r = try await Rig(); defer { r.done() }
        r.w.peers = [MacSnapshot(id: "air", title: "private@example.test"), MacSnapshot(id: "mini", title: String(repeating: "Mini ", count: 100))]
        r.w.accounts = (0..<12).map { account($0) }
        await r.fill()
        let a = await ask(r), bytes = SocketServer.line(a), s = try Wire.decode(Summary.self, from: #require(a.data))
        #expect(s.macs.count == 3 && s.allowances.count == 12)
        #expect(s.allowances.allSatisfy { ($0.name?.count ?? 0) <= 40 })
        #expect(bytes.count <= 8192 && !bytes.contains(64))
        let f = await r.hub.fleet(), now = Date()
        func cost(_ make: () -> Data) -> UInt64 {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let data = make(); _ = Revision.of(data)
            return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
        }
        var small: [UInt64] = [], whole: [UInt64] = []
        for _ in 0..<31 {
            small.append(cost { Wire.bytes(SummaryFacts.summary(f, now: now)) })
            whole.append(cost { Wire.bytes(f) })
        }
        #expect(small.sorted()[15] <= whole.sorted()[15])
    }

    @Test func socketKeepsTheAgentsAccessLevel() async throws {
        let r = try await Rig(peer: Rig.agent); defer { r.done() }; await r.fill()
        let raised = await r.ask("report", ["kind": "needs-owner", "text": "Choose a project"])
        let id = try #require(raised.data?["id"]?.string)
        try r.server.start()
        let c = Client(endpoint: Endpoint(home: r.folder)), action = Action<Snoozed>.snooze(need: id, text: "Choose a project", minutes: 3)
        let s = try await c.read(.summary)
        #expect(s.value?.needs.pending == 1)
        let no = try await c.perform(action, id: Client.newID())
        #expect(no.outcome == .notDone && no.problem?.code == .ownerOnly && no.problem?.remedy == .askOwner && no.value == nil)
        let claimed = try await Client.app(r.socket).perform(action, id: Client.newID())
        #expect(claimed.outcome == .notDone && claimed.problem?.code == .ownerOnly)
        let changed = await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage"])], as: Rig.app)
        try #require(changed.error == nil)
        let old = try await c.perform(.snooze(need: id, text: "Choose a folder", minutes: 3), id: Client.newID())
        #expect(old.problem?.code == .failed && old.value == nil)
        #expect(try await c.read(.summary).value?.needs.pending == 1)
        let yes = try await c.perform(action, id: Client.newID())
        #expect(yes.problem == nil && yes.value?.id == id && yes.value?.source != nil)
        #expect(try await c.read(.request(yes.id)).value?.state == .done)
        #expect(try await c.read(.summary).value?.needs.snoozed == 1)
    }
}
