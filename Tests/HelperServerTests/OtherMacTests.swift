import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// What another Mac may set off here, and what this one says when it cannot be sure.
@Suite struct OtherMacTests {
    private final class Count: @unchecked Sendable { private let l = NSLock(); private var _n: [String] = []; func add(_ s: String) { l.withLock { _n.append(s) } }; var all: [String] { l.withLock { _n } } }
    static func third(_ hold: String, _ need: String) -> MacSnapshot {
        MacSnapshot(id: "air", title: "Air", awake: AwakeStatus(mode: .auto, modeUntil: nil, holds: [Hold(id: hold, reason: "x", by: "claude", proof: "process", pid: nil, startedAt: Date(), until: Date().addingTimeInterval(600))], otherHolders: [], awake: true, note: nil), accounts: [], needs: [NeedItem(id: need, mac: "air", text: "Sign in", by: "claude", ref: nil, createdAt: Date())])
    }

    @Test func theModelCodeIsReadAndKeptForTheOtherMacs() async throws {
        let r = try await Rig(); defer { r.done() }; var far = MacSnapshot(id: "mini", title: "Mini"); far.modelCode = "Mac16,11"; r.w.peers = [far]; await r.fill()
        let f = try Wire.decode(FleetSnapshot.self, from: #require(await r.ask("snapshot", ["scope": "fleet"]).data)); #expect(f.macs.map(\.modelCode) == ["Mac16,10", "Mac16,11"])
    }
    /// The round between two Macs sends only what is new since the last one. Everybody else, and an older helper, gets the whole picture as before.
    @Test func anotherMacIsSentOnlyWhatIsNew() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let me = await r.hub.macID
        func ask(_ args: Args, via: String? = "air") async throws -> JSONValue { try #require(await r.ask("snapshot", args.merging(["scope": "me"]) { $1 }, as: Rig.far, via: via).data) }
        let one = try await ask(["small": true]), first = try #require(SmallReply.unpack(one)); #expect(one["before"] == nil); #expect(try Wire.decoder().decode(MacSnapshot.self, from: first.data).id == me)
        await r.hub.log("mac", "Something happened."); await r.fill()
        let two = try await ask(["small": true, "have": .string(first.mark)]), then = try #require(SmallReply.unpack(two, before: first)); #expect(two["before"]?.string == first.mark)
        #expect(try #require(two["packed"]?.string).count < first.data.count / 2); #expect(try Wire.decoder().decode(MacSnapshot.self, from: then.data).id == me)
        // A picture it does not have any more, or that another Mac was sent, is nothing to go on.
        #expect(try await ask(["small": true, "have": "0011"])["before"] == nil); #expect(try await ask(["small": true, "have": .string(first.mark)], via: "studio")["before"] == nil)
        #expect(try await !SmallReply.isPacked(ask([:]))); #expect(try await !SmallReply.isPacked(ask(["small": true], via: nil)))
    }
    @Test func onlyTheMacThatWasSentThePictureCanAskForWhatMoved() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        func ask(_ args: Args, via: String = "air") async -> Answer { await r.ask("snapshot", args, as: Rig.far, via: via) }
        let one = try #require(await ask(["scope": "me", "small": true, "moved": true]).data), before = try #require(SmallReply.unpack(one))
        let args: Args = ["scope": "me", "small": true, "moved": true, "have": .string(before.mark)]
        let a = await ask(args), v = try #require(a.data), plain = await ask(["scope": "me"])
        #expect(a.text.isEmpty && SameReply.isMoved(v) && v["moved"]?.string == "")
        let whole = try #require(SameReply.unpack(v, before: before)); #expect(whole.data == before.data); #expect(try plain.written().range(of: whole.data) != nil)
        let older = try #require(await ask(["scope": "me", "small": true, "have": .string(before.mark)]).data)
        #expect(SmallReply.isPacked(older) && older["before"]?.string == before.mark)
        let other = try #require(await ask(args, via: "studio").data); #expect(SmallReply.isPacked(other) && other["before"] == nil)
    }
    /// Whoever is refused is refused before its mark is looked at. A right mark, a wrong one and none at all get the same answer, letter for letter.
    @Test func aRefusalSaysNothingOfTheMark() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let good: Args = ["scope": "me", "small": true, "moved": true]
        let reply = try #require(await r.ask("snapshot", good, as: Rig.far, via: "air").data)
        let first = try #require(SmallReply.unpack(reply))
        func said(_ args: Args, _ mark: JSONValue?, id: String = "r_same", verb: String = "snapshot", schema: String = Wire.schema) async throws -> Answer {
            var a = args; a["have"] = mark; var q = Request(id: id, verb: verb, args: a, caller: Caller(agent: "claude", run: "s1", pid: 1, viaPeer: "air")); q.schema = schema
            var x = await r.server.router.answer(q, peer: Rig.far); x.at = .distantPast; return x
        }
        let refused: [(Args, String, String, String)] = [(["scope": "nonsense"], "r_same", "snapshot", Wire.schema), (["at": "yesterday"], "r_same", "snapshot", Wire.schema), (["small": "perhaps"], "r_same", "snapshot", Wire.schema), (["moved": "perhaps"], "r_same", "snapshot", Wire.schema),
            (["on": "all"], "r_same", "snapshot", Wire.schema), (["on": "mini"], "r_same", "snapshot", Wire.schema), ([:], "r_same", "snapshot", "agentbar/0"), ([:], "no id at all", "snapshot", Wire.schema), ([:], "r_same", "no-such-verb", Wire.schema)]
        for (bad, id, verb, schema) in refused {
            let args = good.merging(bad) { $1 }, right = try await said(args, .string(first.mark), id: id, verb: verb, schema: schema)
            #expect(right.error != nil && right.data == nil, "\(bad) \(verb) \(schema)")
            for mark in [nil, "0011", .string(String(first.mark.reversed()))] as [JSONValue?] { #expect(try await said(args, mark, id: id, verb: verb, schema: schema).written() == right.written(), "\(bad) \(verb) \(schema)") }
        }
        // And nothing was forgotten or kept because of it. A mark that is no text is refused like any other word that is none.
        #expect(try await said(good, .string(first.mark)).data?["moved"]?.string == ""); #expect(try await said(good, .number(7)).error?.code == .usage)
        // An agent on this Mac that calls itself another one is that agent. It gets the plain picture, and its mark is not looked at.
        let agent = await r.ask("snapshot", good.merging(["have": .string(first.mark)]) { $1 }, as: Rig.agent, via: "air"), v = try #require(agent.data); #expect(!SameReply.isMoved(v) && !SmallReply.isPacked(v))
    }
    /// The mark of long ago, or from before this helper was started, is nothing to go on: the whole picture comes, and it is the right one.
    @Test func anOldMarkGetsTheWholePicture() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let good: Args = ["scope": "me", "small": true, "moved": true]
        func ask(_ rig: Rig, _ mark: String?) async throws -> JSONValue { try #require(await rig.ask("snapshot", mark.map { good.merging(["have": .string($0)]) { $1 } } ?? good, as: Rig.far, via: "air").data) }
        var held = [try #require(SmallReply.unpack(try await ask(r, nil)))]
        for n in 1...3 {
            r.w.load = 1 + Double(n) * 0.25; await r.hub.refreshHost(); let before = try #require(held.last), v = try await ask(r, before.mark), now = try #require(SameReply.unpack(v, before: before))
            #expect(SameReply.isMoved(v) && now.data != before.data); held.append((now.mark, now.data))
        }
        // The two newest are still known, because either answer may be the one that arrived.
        let one = try await ask(r, held[2].mark); #expect(SameReply.isMoved(one) && SameReply.unpack(one, before: held[2])?.data == held[3].data)
        for old in held.prefix(2) { let v = try await ask(r, old.mark); #expect(SmallReply.isPacked(v) && v["before"] == nil && SameReply.unpack(v, before: old)?.data == held[3].data) }
        let anew = try await Rig(); defer { anew.done() }; await anew.fill(); let last = held[3], v = try await ask(anew, last.mark); #expect(SmallReply.isPacked(v) && v["before"] == nil)
        let whole = try #require(SameReply.unpack(v, before: last)), plain = await anew.ask("snapshot", ["scope": "me"], as: Rig.far, via: "air"); #expect(try plain.written().range(of: whole.data) != nil)
    }
    /// From the start until the first look an empty list means "not looked yet", and then "none".
    @Test func untilAccountsWereLookedForTheHelperSaysSo() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.accounts = []; #expect(await r.hub.me().accountsUnread == true); #expect(await r.hub.fleet().isLookingForAccounts)
        await r.hub.refreshAccounts(); #expect(await r.hub.me().accountsUnread == nil); #expect(await !r.hub.fleet().isLookingForAccounts)
    }
    @Test func whatIsPassedOnOnceIsNeverPassedOnAgain() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let sent = Count(), ra = a.server.router
        b.w.link = { r in if r.verb == "show" { var r = r; r.caller.viaPeer = "mini"; return await ra.answer(r, peer: Rig.far) }; sent.add(r.verb); return Answer(req: r.id, text: "Done.") }
        b.w.peers = [Self.third("h_far", "n_far")]; await b.hub.refreshPeers()
        for (verb, args) in [("clear-need", ["id": "n_far"]), ("snooze-need", ["id": "n_far"]), ("release", ["id": "h_far"])] as [(String, [String: JSONValue])] {
            #expect(await a.ask(verb, args.merging(["on": "mini"]) { $1 }, as: Rig.app).error?.code == .notFound, "\(verb)")
            #expect(await b.ask(verb, args.merging(["on": .string(b.hub.macID)]) { $1 }, as: Rig.app).error?.code == .notFound, "\(verb), this Mac named")
            #expect(sent.all.isEmpty)
        }
        await #expect(throws: Failure.self) { _ = try await b.server.router.forward("r_x", "backup", [:], Who(Request(verb: "backup", caller: Caller(agent: "claude", pid: 1, viaPeer: "pro")), peer: Rig.far), to: "air") }
        // Asked here, and nowhere in particular: it is found where it is. On two Macs it is a question.
        #expect(await b.ask("clear-need", ["id": "n_far"], as: Rig.app).error == nil && sent.all == ["clear-need"])
        var twin = Self.third("h_far", "n_far"); twin.id = "studio"; b.w.peers.append(twin); for _ in 0..<100 { await b.hub.refreshPeers(); if await b.hub.peers.value?.count == 2 { break }; try await Task.sleep(for: .milliseconds(20)) }      // a round that had begun before does not know it yet
        for v in ["clear-need", "release"] { #expect(await b.ask(v, ["id": v == "release" ? "h_far" : "n_far"], as: Rig.app).error?.code == .ambiguous) }; #expect(sent.all.count == 1)
    }
    @Test func aHoldElsewhereIsForgottenOnceItHasEnded() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        for i in 0..<5 { #expect(await a.ask("hold", ["for_s": .number(Double(60 * (i + 1))), "reason": .string("r\(i)"), "on": "mini"], as: Rig.app).error == nil) }; #expect(await a.hub.farHoldCount == 5)
        let id = try #require(b.w.holds.values.max { $0.until < $1.until }?.id); #expect(await a.hub.farHold(id) == ["mini"]); await a.hub.endedFarHold(id, on: "air"); #expect(await a.hub.farHoldCount == 5)       // another Mac ended something of its own
        #expect(await a.ask("release", ["id": .string(id)], as: Rig.app).error == nil); #expect(await a.hub.farHoldCount == 4)
        await a.hub.forgetFarHolds(at: .now + .seconds(200)); #expect(await a.hub.farHoldCount == 2); await a.hub.forgetFarHolds(at: .now + .seconds(9000)); #expect(await a.hub.farHoldCount == 0)
        var m = Self.third("h_left", "n"); m.id = "mini"; a.w.peers = [m]; for _ in 0..<100 { await a.hub.refreshPeers(); if await !a.hub.farHold("h_left").isEmpty { break }; try await Task.sleep(for: .milliseconds(20)) }; do { let left = "h_left"; #expect(await a.hub.farHold(left) == ["mini"]) }      // the Mac that lists it is still asked
    }
    @Test func theOwnersWordCountsOnTheOtherMacOnceItIsChecked() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        // More than an agent may have, from the app and from the owner's own Terminal window.
        #expect(await a.ask("hold", ["for_s": 28800, "reason": "owner", "on": "mini"], as: Rig.app).error == nil); #expect(await a.ask("hold", ["for_s": 28800, "reason": "agent", "on": "mini"]).error?.code == .limit)
        #expect(await a.ask("hold", ["for_s": 28800, "reason": "terminal", "on": "mini", "owner": true], as: PeerInfo(pid: 9, hasTerminal: true)).error == nil); #expect(b.w.holds.count == 2)
        // A price the owner set there is the owner's: an agent cannot take it back.
        let off = await a.ask("catalogue", ["action": "auto", "value": "off", "on": "mini"], as: Rig.app); #expect(off.error == nil, "\(off.text)")
        #expect(await a.ask("catalogue", ["action": "auto", "value": "on", "on": "mini"]).error?.code == .ownerOnly)
    }
    @Test func notBeingAbleToAskIsNotANo() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let n = try await TwoMacTests.raise(b), rb = b.server.router, long = String(repeating: "p", count: 41), asked = Count()
        // A 41-letter id is looked up as it is.
        try await b.ctx.config.update { $0.peers = [PeerSpec(id: long, title: "Pro", hosts: ["pro"])] }; let ra = a.server.router
        a.w.link = { r in var r = r; r.caller.viaPeer = long; return await rb.answer(r, peer: Rig.far) }
        b.w.link = nil; b.w.onCall = { peer in asked.add(peer) }
        let silent = await a.ask("clear-need", ["id": .string(n), "on": "mini"], as: Rig.app)      // the stand-in answers, but knows nothing of it
        #expect(silent.error?.code == .ownerOnly && asked.all == [long])
        b.w.link = { r in Answer(req: r.id, outcome: .notDone, text: "", error: Failure(.appDown, "no helper")) }
        let down = await a.ask("clear-need", ["id": .string(n), "on": "mini"], as: Rig.app)
        #expect(down.error?.code == .peerDown && down.text == "\"Mini\" couldn’t check with \"Pro\". Nothing was changed." && down.error?.fix == "Open Mac Agent Helper on \"Mini\".", "\(down.text)")
        #expect(await b.hub.fleet().needs.count == 1)
        b.w.link = { r in var r = r; r.caller.viaPeer = "mini"; return await ra.answer(r, peer: Rig.far) }
        #expect(await a.ask("clear-need", ["id": .string(n), "on": "mini"], as: Rig.app).error == nil)
    }
}
