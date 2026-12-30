import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// One yes for exact choices, and the level stays as it was.
@Suite struct SetupAskTests {
    private let want: [String: JSONValue] = ["prices.auto": false, "awake.mode": "on", "drives.names.d1": "Work SSD"]
    private func ask(_ r: SetupRig, _ v: [String: JSONValue]? = nil, _ more: [String: JSONValue] = [:], run: String? = "s1", via: String? = nil) async -> Answer { await r.ask("setup-set", ["action": "ask", "values": .object(v ?? want)].merging(more) { $1 }, run: run, via: via) }
    private func yes(_ r: SetupRig, _ id: String) async -> Answer { await r.ask("setup-set", ["action": "approve", "id": .string(id)], as: Rig.app) }
    private func id(_ a: Answer) throws -> String { try #require(a.data?["id"]?.string) }

    @Test func onlyWhatWasShownIsChangedAndTheLevelStays() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let was = Wire.value(await r.config)
        #expect(await r.set(want).error?.code == .ownerOnly)
        let a = await ask(r); #expect(a.error == nil && a.outcome == .partial && a.text.contains("Nothing was changed yet"), "\(a.error?.message ?? "")"); #expect(Wire.value(await r.config) == was)
        let q = try #require(try await r.report().asked); #expect(q.state == .waiting && q.by == "claude" && q.run == "s1" && Set(q.fields.map(\.field)) == ["prices.auto", "awake.mode", "drives.names"])
        let shown = q.fields.first { $0.field == "prices.auto" }; #expect(shown?.before == true && shown?.after == false)
        #expect(await r.server.hub.setup?.asked == q); #expect(try await r.report().left.contains { $0.who == "person" && $0.what == "Review 3 choices from Claude." })
        // It is not finished while it waits, and no agent can say yes.
        #expect(await r.ask("setup-set", ["action": "done"]).error?.code == .notMet); #expect(await !r.config.setupDone)
        for v in [nil, "mini"] { #expect(await r.ask("setup-set", ["action": "approve", "id": .string(q.id)], via: v).error?.code == .ownerOnly); #expect(await r.ask("setup-set", ["action": "approve", "id": .string(q.id), "owner": true], as: Rig.far, via: "mini").error?.code == .ownerOnly) }
        #expect(Wire.value(await r.config) == was)

        let y = await yes(r, q.id); #expect(y.error == nil && y.text.contains("Agent access stays the same."), "\(y.error?.message ?? "")")
        let c = await r.config, auto = try await r.auto(); #expect(!auto && c.awakeMode == .on && c.driveLabels["d1"]?.label == "Work SSD")
        let after = try await r.report(); #expect(after.access.level == "tasks"); #expect(after.asked?.state == .approved && after.asked?.changes == [after.changes[0].id])
        #expect(after.changes[0].person && after.changes[0].askedBy == "claude"); #expect(Set(after.progress?.done ?? []) == Set(q.fields.map(\.field)) && after.progress?.agent == "claude"); #expect(!after.left.contains { $0.field == "asked" })
        #expect(await r.set(["prices.auto": true]).error?.code == .ownerOnly); #expect(await yes(r, q.id).error?.code == .notMet)       // once, and nothing more
        // Now this one may finish, though its level could not. Another may not.
        #expect(await r.ask("setup-set", ["action": "done"], run: "other").error == nil); #expect(await !r.config.setupDone)
        #expect(await r.ask("setup-set", ["action": "done"]).error == nil); #expect(await r.config.setupDone)
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(after.changes[0].id)]).error?.code == .ownerOnly)
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(after.changes[0].id)], as: Rig.app).error == nil); #expect(try await r.auto())
    }
    @Test func aYesToAnOldPictureChangesNothing() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let first = try id(await ask(r))
        #expect(await r.set(["awake.mode": "off"], as: Rig.app).error == nil)
        let a = await yes(r, first); #expect(a.error?.code == .notMet && a.error?.message.hasPrefix("Settings changed elsewhere") == true, "\(a.error?.message ?? a.text)"); let c = await r.config, auto = try await r.auto(); #expect(c.awakeMode == .off && auto)
        let q = try #require(try await r.report().asked); #expect(q.id != first && q.state == .waiting && q.fields.first { $0.field == "awake.mode" }?.before == "off")
        #expect(await yes(r, first).error?.code == .notMet); #expect(await yes(r, q.id).error == nil); #expect(await r.config.awakeMode == .on)
        // What somebody has chosen meanwhile is not asked about again.
        let two = try id(await ask(r, ["prices.auto": true])); #expect(await r.set(["prices.auto": true], as: Rig.app).error == nil); #expect(await yes(r, two).error == nil); #expect(try await r.report().asked?.state == .approved)
    }
    @Test func noStopTimeAndTakingBackAllEndIt() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let was = Wire.value(await r.config), s = r.server.hub.setupStore
        var q = try id(await ask(r)); #expect(await r.ask("setup-set", ["action": "decline"], run: "other").error?.code == .notFound); #expect(await r.ask("setup-set", ["action": "decline", "id": .string(q)], as: Rig.app).error == nil)
        #expect(await yes(r, q).error?.code == .notMet); #expect(try await r.report().asked?.state == .declined); #expect(await r.ask("setup", ["status": true]).text.contains("The owner said no"))
        q = try id(await ask(r)); #expect(await r.ask("setup-set", ["action": "decline"]).error == nil); #expect(await yes(r, q).error?.code == .notMet)
        q = try id(await ask(r)); #expect(try await s.asked(now: Date().addingTimeInterval(SetupRequest.lasts + 1))?.ask.state == .expired); #expect(try await !s.turn(q, from: .waiting, to: .saving, now: Date().addingTimeInterval(SetupRequest.lasts + 1)))
        #expect(await r.ask("setup-set", ["action": "stop"], as: Rig.app).error == nil); #expect(await yes(r, q).error?.code == .notMet); #expect(try await r.report().asked?.state == .stopped)
        #expect(await ask(r).error?.code == .ownerOnly); #expect(await r.ask("setup-set", ["action": "done"]).error?.code == .ownerOnly)      // a stopped run cannot ask again
        #expect(Wire.value(await r.config) == was)
    }
    @Test func oneAtATimeAndNeverForMoreAccess() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let q = try id(await ask(r))
        #expect(await ask(r, ["prices.auto": false], run: "other").error?.code == .notMet); let again = try id(await ask(r, ["prices.auto": false])); #expect(again != q); #expect(await yes(r, q).error?.code == .notMet)
        for bad: [String: JSONValue] in [["access.level": "manage"], ["vpn.if_down": "direct"], ["history.keep_days": 30], ["prices.auto": "perhaps"], ["nothing.here": 1]] { let a = await ask(r, bad.merging(["awake.mode": "on"]) { $1 }); #expect(a.error != nil && a.data == nil, "\(bad)") }
        #expect(try await r.report().asked?.id == again)
        // Read only may not ask. Manage needs no yes, and changes them at once.
        #expect(await r.set(["access.level": "read"]).error == nil); #expect(await ask(r).error?.code == .ownerOnly)
        let m = try await SetupRig(.manage); defer { m.done() }; let a = await ask(m); #expect(a.error == nil && a.text.contains("Changed 3 fields")); #expect(try await m.report().asked == nil); #expect(try await !m.auto())
    }
    @Test func aFailureCanBeAnsweredAgainAndEachGroupStandsAlone() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; r.b.all = ["awake"]; let was = Wire.value(await r.config)
        var q = try id(await ask(r)); #expect(await yes(r, q).error != nil); #expect(Wire.value(await r.config) == was); #expect(try await r.report().asked?.state == .waiting)
        r.b.all = []; #expect(await yes(r, q).error == nil)
        #expect(await r.set(["prices.auto": true, "awake.mode": "auto"], as: Rig.app).error == nil); r.b.all = ["awake"]
        q = try id(await ask(r, nil, ["each": true])); let a = await yes(r, q); #expect(a.error == nil && a.outcome == .partial, "\(a.text)"); #expect(try await !r.auto())
        let p = try #require(try await r.report().progress); #expect(p.agent == "claude" && p.done.contains("prices.auto") && p.failed?.map(\.field) == ["awake.mode"], "\(p.done)")
    }
    @Test func aPreviewSavesAndAsksNothingWhateverGoesWithIt() async throws {
        let r = try await SetupRig(.tasks), m = try await SetupRig(.manage); defer { r.done(); m.done() }
        for x in [r, m] {
            let was = Wire.value(await x.config), n = try await x.report().changes.count
            for action in ["set", "ask"] { for each in [nil, true] as [JSONValue?] { var a: [String: JSONValue] = ["action": .string(action), "values": .object(want), "dry_run": true]; a["each"] = each; _ = await x.ask("setup-set", a) } }
            let r = try await x.report(); #expect(Wire.value(await x.config) == was && r.changes.count == n && r.asked == nil && r.progress == nil)
        }
    }
    @Test func twoMacsNeedOneYesEach() async throws {
        let a = try await SetupRig(new: true, .tasks), b = try await SetupRig(new: true); defer { a.w.link = nil; a.done(); b.done() }
        try await a.ctx.config.update { $0.peers = [PeerSpec(id: "studio", title: "Studio", hosts: ["studio"])] }; a.w.link = { q in await b.server.router.answer(q, peer: Rig.far) }
        let here = try id(await ask(a, ["notify.on": true, "macs.share_chats": false, "setup.done": true])), there = try id(await a.ask("setup-set", ["action": "ask", "on": "studio", "values": .object(["notify.on": true, "awake.mode": "auto"])]))
        #expect(await a.ask("setup-set", ["action": "approve", "id": .string(there), "on": "studio"], as: Rig.app).error?.code == .ownerOnly)      // on that Mac itself
        #expect(await yes(a, here).error == nil); #expect(await yes(b, there).error == nil); let (x, y) = (await a.config, await b.config); #expect(x.notify && x.setupDone && y.notify && y.awakeMode == .auto)
        #expect(await a.ask("setup-set", ["action": "done", "on": "studio"]).error == nil); #expect(await b.config.setupDone)
        for r in [a, b] { #expect(try await r.report().access.level == "tasks") }
    }
    /// Chosen by a person in the app on another Mac: one yes here, no agent is said to be at work, and the set-up here is over.
    @Test func whatWasChosenOnAnotherMacEndsTheSetUpHere() async throws {
        let a = try await SetupRig(new: true, .tasks), b = try await SetupRig(new: true); defer { a.w.link = nil; a.done(); b.done() }
        try await a.ctx.config.update { $0.peers = [PeerSpec(id: "studio", title: "Studio", hosts: ["studio"])] }; a.w.link = { q in await b.server.router.answer(q, peer: Rig.far) }
        func send() async throws -> SetupRequest { let x = await a.ask("setup-set", ["action": "ask", "on": "studio", "values": .object(["notify.on": true, "awake.mode": "auto"])], as: Rig.app); #expect(x.error == nil && x.outcome == .partial, "\(x.error?.message ?? x.text)"); return try #require(try await b.report().asked) }
        let q = try await send(), r = try await b.report(); #expect(q.isOpen && q.from != nil && r.progress == nil && r.asked?.id == q.id); var c = await b.config; #expect(!c.notify && !c.setupDone)
        #expect(await b.ask("setup-set", ["action": "decline", "id": .string(q.id)], as: Rig.app).error == nil); c = await b.config; #expect(!c.setupDone && !c.notify)       // a no leaves this Mac's own questions
        let again = try await send(); #expect(await yes(b, again.id).error == nil); let after = try await b.report()
        c = await b.config; #expect(c.setupDone && c.notify); #expect(after.progress == nil && after.asked?.state == .approved && after.access.level == "tasks")
    }
    /// It waits a week, because that Mac may stay closed. An agent's request still waits a day.
    @Test func anotherMacsRequestWaitsLonger() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let s = r.server.hub.setupStore, f = [SetupChange.Part("notify.on", before: false, after: true)], day = 86400.0
        for (from, lasts) in [(nil, 1.0), ("pro", 7.0)] as [(String?, Double)] {
            let a = SetupRequest(by: "unknown", run: nil, fields: f, each: false, from: from); try await s.save(a, who: "w")
            #expect(try await s.asked(now: a.at.addingTimeInterval(lasts * day - 60))?.ask.state == .waiting); #expect(try await s.asked(now: a.at.addingTimeInterval(lasts * day + 60))?.ask.state == .expired)
        }
    }
    @Test func anotherAgentsFailuresAreNotRetried() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.all = ["awake"]
        #expect(await r.set(want, ["each": true]).outcome == .partial); r.b.all = []
        #expect(await r.ask("setup-set", ["action": "retry"], run: "other").text.contains("Nothing is waiting")); #expect(await r.config.awakeMode != .on)
        #expect(await r.ask("setup-set", ["action": "retry"]).error == nil); #expect(await r.config.awakeMode == .on)
    }
}
