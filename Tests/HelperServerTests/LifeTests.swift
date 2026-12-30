import Foundation
import Testing
import HelperCore
@testable import HelperServer
@testable import SyncKit

struct LifeTests {
    private let asleep = LifeWord(n: 10, state: .asleep, because: .lid, uuid: "00000000-0000-4000-8000-000000000001")
    private func ready() async throws -> Rig {
        let r = try await Rig(uuid: asleep.uuid)
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]
        await r.hub.refreshPeers()
        return r
    }
    private func mini(_ hub: Hub) async throws -> MacSnapshot {
        let fleet = await hub.fleet()
        return try #require(fleet.macs.first { $0.id == "mini" })
    }

    /// "3.7 GB below its minimum" and "0 MB above its minimum" must not stand in one line.
    @Test func aDiskBelowItsMinimumIsNotAlsoAboveIt() {
        func line(_ free: Int64) -> String {
            var me = MacSnapshot(id: "mini", title: "Mini"); me.drives = [DriveInfo(id: "d", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: 250_000_000_000, freeBytes: free, keepFreeBytes: 15_000_000_000)]
            return Say.fleet(FleetSnapshot(me: "mini", macs: [me], accounts: [], needs: [], events: [])).joined(separator: "\n")
        }
        let low = line(11_000_000_000), fine = line(40_000_000_000)
        #expect(low.contains("11 GB free.") && !low.contains("above its minimum"), "\(low)"); #expect(fine.contains("40 GB free, 25 GB above its minimum."), "\(fine)")
    }

    /// A Mac that answered with one old part, this one above all, did reply.
    @Test func oneOldPartIsNotSilence() {
        let now = Date(), why = MacSnapshot.notLately + "agents. Still starting."
        let me = MacSnapshot(id: "mini", title: "Mini", takenAt: now.addingTimeInterval(-120), state: .lastKnown, why: why)
        var air = MacSnapshot(id: "air", title: "Air", takenAt: now.addingTimeInterval(-120), state: .lastKnown, why: why)
        func said() -> [String] { Say.fleet(FleetSnapshot(me: "mini", macs: [me, air], accounts: [], needs: [], events: []), now: now) }
        #expect(said()[0].hasSuffix("2 Macs, all replied.")); #expect(said()[1].hasPrefix("Mini (this Mac): Not read lately: agents. Still starting. Last known")); #expect(said()[2].hasPrefix("Air: Not read lately: agents."))
        air.why = "It did not answer just now."
        #expect(said()[0].hasSuffix("2 Macs, 1 did not reply.")); #expect(said()[2].hasPrefix("Air: did not reply."))
        air.why = why; air.life = MacLife(state: .asleep, because: .lid, at: now)
        #expect(said()[0].hasSuffix("2 Macs, 1 away.")); #expect(said()[2].contains("went to sleep"))
    }
    @Test func fleetSeparatesAwayFromSilence() throws {
        let at = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 12, hour: 23, minute: 10)))
        let now = at.addingTimeInterval(60), me = MacSnapshot(id: "mini", title: "Mini")
        var air = MacSnapshot(id: "air", title: "Air", takenAt: at.addingTimeInterval(-120), state: .lastKnown)
        air.life = MacLife(state: .asleep, because: .lid, at: at)
        let q = NeedItem(id: "1", mac: air.id, text: "", by: "agent", ref: nil, createdAt: air.takenAt)
        var cleared = q; cleared.id = "2"; cleared.clearedAt = at
        air.needs = [q, cleared]
        var f = FleetSnapshot(me: me.id, macs: [me, air], accounts: [], needs: [q], events: [])
        let lines = Say.fleet(f, now: now)
        #expect(lines.first == "23:11. 2 Macs, 1 away.")
        #expect(lines.contains("Air: went to sleep at 23:10, lid closed. Not heard from since. 1 question was waiting for you."))
        #expect(Say.fitRow(air, now: now).1 == "Air unknown: went to sleep at 23:10. Wait, or use another Mac.")
        var second = q; second.id = "3"
        f.macs[1].needs.append(second); f.needs.append(second)
        f.macs.append(MacSnapshot(id: "pro", title: "Pro", state: .unknown))
        let mixed = Say.fleet(f, now: now), a = FleetAnswer(f, now: now)
        #expect(mixed.first == "23:11. 3 Macs, 1 away, 1 did not reply.")
        #expect(mixed.contains("Air: went to sleep at 23:10, lid closed. Not heard from since. 2 questions were waiting for you."))
        #expect(a.noReply == ["air", "pro"])
        let m = a.macs[1]
        #expect(m.life == "asleep" && m.because == "lid" && m.lifeAt == at)
        #expect(m.room == "unknown" && m.working == nil)
        for i in [0, 2] {
            let json = Wire.value(a.macs[i])
            #expect(json["life"] == nil && json["because"] == nil && json["lifeAt"] == nil)
        }
        f.macs[1].life = MacLife(state: .here, at: at)
        #expect(Wire.value(FleetAnswer(f, now: now).macs[1])["lifeAt"] == nil)
        #expect(Say.fleet(f, now: now).first == "23:11. 3 Macs, 2 did not reply.")
    }

    @Test func fleetAndFitUseTheSameLastWord() {
        let at = Date(timeIntervalSince1970: 1_770_000_000), now = at.addingTimeInterval(86400)
        let time = Say.clock(at, now: now)
        let cases: [(MacLife.State, MacLife.Because?, String)] = [
            (.asleep, nil, "went to sleep"), (.off, .restart, "began a restart"),
            (.off, .shutdown, "was shutting down"), (.signedOut, .logout, "its user was logging out")
        ]
        for (state, because, verb) in cases {
            var air = MacSnapshot(id: "air", title: "Air", state: .lastKnown)
            air.life = MacLife(state: state, because: because, at: at)
            let f = FleetSnapshot(me: "mini", macs: [MacSnapshot(id: "mini", title: "Mini"), air], accounts: [], needs: [], events: [])
            #expect(Say.fleet(f, now: now).contains("Air: \(verb) at \(time). Not heard from since."))
            let row = Say.fitRow(air, now: now)
            #expect(row.1 == "Air unknown: \(verb) at \(time). Wait, or use another Mac.")
            #expect(row.2 == .unknown)
        }
    }

    @Test func sleepIsDatedHereAndOlderWordsAreIgnored() async throws {
        let r = try await ready(); defer { r.done() }
        let before = Date()
        try await r.hub.heard(asleep, via: "mini")
        let m = try await mini(r.hub)
        #expect(m.state == .lastKnown)
        #expect(m.life?.state == .asleep)
        #expect(m.life?.because == .lid)
        let at = try #require(m.life?.at)
        #expect((before...Date()).contains(at))
        #expect(r.w.lifeCalls.last == .rest("mini", true))
        let calls = r.w.lifeCalls
        for n in [asleep.n - 1, asleep.n] {
            try await r.hub.heard(LifeWord(n: n, state: .here, uuid: asleep.uuid), via: "mini")
            #expect(try await mini(r.hub).life == m.life)
        }
        #expect(r.w.lifeCalls == calls)
    }

    /// Its clock was a day ahead when it went to sleep, and has been put right since.
    @Test func aClockThatWasAheadDoesNotSilenceWhatComesLater() async throws {
        let r = try await ready(); defer { r.done() }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        try await r.hub.heard(LifeWord(n: now + 86_400_000, state: .asleep, uuid: asleep.uuid), via: "mini")
        #expect(try await mini(r.hub).life?.state == .asleep)
        try await r.hub.heard(LifeWord(n: now + 86_399_000, state: .here, uuid: asleep.uuid), via: "mini")
        #expect(try await mini(r.hub).life?.state == .asleep)
        try await r.hub.heard(LifeWord(n: now, state: .here, uuid: asleep.uuid), via: "mini")
        #expect(try await mini(r.hub).life == nil)
        try await r.hub.heard(LifeWord(n: now - 1, state: .asleep, uuid: asleep.uuid), via: "mini")
        #expect(try await mini(r.hub).life == nil)
    }

    /// A question that got no usable answer is only a question. It is never said that it may have changed something.
    @Test func everyQuestionIsKnownAsOneOnTheWayToAnotherMac() {
        #expect(Router.reads.subtracting(SyncEngine.reads) == [])
        #expect(SyncEngine.reads.intersection(AccessTable.verbs) == ["storage-plan"])        // an act by its row, and it only looks
    }

    @Test func unlistedHardwareIsRefused() async throws {
        let r = try await ready(); defer { r.done() }
        var other = asleep; other.uuid = "00000000-0000-4000-8000-000000000002"
        let calls = r.w.lifeCalls
        await #expect(throws: Failure.self) { try await r.hub.heard(other, via: "mini") }
        let m = try await mini(r.hub)
        #expect(m.state == .live)
        #expect(m.life == nil)
        #expect(r.w.lifeCalls == calls)
        try await r.hub.heard(asleep, via: "mini")
        #expect(try await mini(r.hub).life?.state == .asleep)
    }

    @Test func onlyAnotherMacOverSSHCanSpeak() async throws {
        let r = try await ready(); defer { r.done() }
        let args: Args = ["n": 10, "life": "asleep", "because": "lid", "uuid": .string(asleep.uuid)]
        func send(_ peer: PeerInfo, _ via: String?) async throws -> Answer {
            let q = Request(verb: "peer-word", args: args, caller: Caller(agent: "agent-helper", pid: 1, viaPeer: via))
            return try await r.server.router.peerWord(args, Who(q, peer: peer), peer)
        }
        let calls = r.w.lifeCalls
        for (peer, via) in [(Rig.far, nil as String?), (PeerInfo(pid: 80), "mini"), (Rig.agent, "mini")] {
            do { let a = try await send(peer, via); #expect(a.error != nil) }
            catch is Failure { continue }
        }
        #expect(try await mini(r.hub).life == nil)
        #expect(r.w.lifeCalls == calls)
        let a = try await send(Rig.far, "mini")
        #expect(a.error == nil)
        #expect(a.text == "")
        #expect(a.data == .object(["n": 10]))
        #expect(try await mini(r.hub).life?.state == .asleep)
    }

    @Test func routerRefusesMalformedWordsAndAcknowledgesZero() async throws {
        let r = try await ready(); defer { r.done() }
        var args: Args = ["life": "off", "uuid": .string(asleep.uuid)]
        let bad = await r.ask("peer-word", args, as: Rig.far, via: "mini")
        #expect(bad.error?.code == .usage)
        #expect(try await mini(r.hub).life == nil)
        args["n"] = 0
        let good = await r.ask("peer-word", args, as: Rig.far, via: "mini")
        #expect(good.data == .object(["n": 0]))
        #expect(try await mini(r.hub).life?.state == .off)
    }

    @Test func lastKnownAndRestartKeepTheWord() async throws {
        let r = try await ready(); defer { r.done() }
        try await r.hub.heard(asleep, via: "mini")
        r.w.peers[0].state = .lastKnown
        await r.hub.refreshPeers()
        #expect(try await mini(r.hub).life?.state == .asleep)
        let next = try await Hub(ctx: r.ctx, services: r.server.router.s)
        await next.refreshPeers()
        try await next.heard(LifeWord(n: asleep.n, state: .here, uuid: asleep.uuid), via: "mini")
        let m = try await mini(next)
        #expect(m.state == .lastKnown)
        #expect(m.life?.state == .asleep)
        #expect(m.life?.because == .lid)
    }

    @Test func onlyAQuestionAskedLaterCanClearSleep() async throws {
        let r = try await ready(); defer { r.done() }
        // Deliver the word inside the question, before its live reply comes back.
        let hub = r.hub, word = asleep
        r.w.onSnapshots = { [weak hub] in
            do { try await hub?.heard(word, via: "mini") } catch { Issue.record(error) }
        }
        await hub.refreshPeers()
        r.w.onSnapshots = nil
        let m = try await mini(hub)
        #expect(m.life?.state == .asleep)
        #expect(m.state == .lastKnown)
        await hub.refreshPeers()
        let awake = try await mini(hub)
        #expect(awake.life == nil)
        #expect(awake.state == .live)
    }

    @Test func briefWakeStillSaysAsleep() async throws {
        let r = try await ready(); defer { r.done() }
        try await r.hub.heard(asleep, via: "mini")
        r.w.peers[0].life = MacLife(state: .asleep, because: .lid, at: Date())
        await r.hub.refreshPeers()
        let m = try await mini(r.hub)
        #expect(m.life?.state == .asleep)
        #expect(m.state == .lastKnown)
    }

    @Test func directQuestionDatesSleepHereAndCanEndIt() async throws {
        let r = try await ready(); defer { r.done() }
        await r.hub.forgetHeard()
        r.w.peers[0].life = MacLife(state: .asleep, at: .distantPast)
        let before = Date()
        _ = await r.hub.askNow(["mini"])
        let m = try await mini(r.hub)
        let at = try #require(m.life?.at)
        #expect((before...Date()).contains(at))
        #expect(m.state == .lastKnown)
        #expect(r.w.lifeCalls.last == .rest("mini", true))
        r.w.peers[0].life = nil
        _ = await r.hub.askNow(["mini"])
        #expect(try await mini(r.hub).life == nil)
        #expect(r.w.lifeCalls.last == .rest("mini", false))
    }

    @Test func hereEndsRest() async throws {
        let r = try await ready(); defer { r.done() }
        try await r.hub.heard(asleep, via: "mini")
        #expect(try await mini(r.hub).life?.state == .asleep)
        try await r.hub.heard(LifeWord(n: 11, state: .here, uuid: asleep.uuid), via: "mini")
        #expect(try await mini(r.hub).life == nil)
        #expect(r.w.lifeCalls.contains(.rest("mini", false)))
    }

    @Test func leavingCountsAcrossRestartsAndWakeClearsOurSnapshot() async throws {
        let r = try await ready(); defer { r.done() }
        let sleep = MacLife(state: .asleep, because: .lid, at: Date())
        await r.hub.leaving(sleep)
        #expect(await r.hub.me().life?.state == .asleep)
        await r.hub.back(.woke)
        #expect(await r.hub.me().life == nil)
        await r.hub.leaving(sleep)
        // A real restart takes longer than three words in the same millisecond.
        try await Task.sleep(for: .milliseconds(5))
        let next = try await Hub(ctx: r.ctx, services: r.server.router.s)
        await next.leaving(sleep)
        let words = r.w.lifeCalls.compactMap { call -> LifeWord? in
            if case .tell(let w) = call, w.state == .asleep { return w }; return nil
        }
        try #require(words.count == 3)
        #expect(words.allSatisfy { $0.because == .lid })
        #expect(words[0].n < words[1].n)
        #expect(words[1].n < words[2].n)
    }

    @Test func moveForgetsRoutesBeforeAskingAgain() async throws {
        let r = try await Rig(uuid: asleep.uuid); defer { r.done() }
        await r.hub.back(.moved)
        // The return travels in the background while the snapshots are asked for.
        try #require(try await soon { r.w.lifeCalls.count >= 3 })
        let calls = r.w.lifeCalls
        let word = LifeWord(n: await r.hub.said, state: .here, uuid: "")
        #expect(calls == [.moved, .tell(word), .snapshots] || calls == [.moved, .snapshots, .tell(word)])
    }
}
