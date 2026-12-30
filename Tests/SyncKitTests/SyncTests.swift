import Foundation
import Testing
import HelperCore
@testable import SyncKit

@Suite struct SyncTests {
    @Test func quotingSurvivesARealShell() async {
        let words = ["a b", "it's", "$HOME `id` \"x\"", "", "semi;colon", "new\nline"]
        let r = await Shell.run("/bin/zsh", ["-fc", Quote.command(["/usr/bin/printf", "[%s]"] + words)])
        #expect(r.out == words.map { "[\($0)]" }.joined())
        #expect(!Quote.isPlainHost("-oProxyCommand=x") && !Quote.isPlainHost("a b") && Quote.isPlainHost("mini-lan"))
    }

    @Test func bothMacsChatsReachTheLibraryAndGrow() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write("one\n", b.chat("p/a.jsonl", on: b.home)); try b.write("far\n", b.chat("p q/it's.jsonl", on: b.peerHome))
        try b.write("nope", b.chat("p/auth.json", on: b.peerHome)); try b.write("nope", b.chat("p/my_token.txt", on: b.home))
        let s = try await b.engine.sync(force: false) { _ in }
        #expect(b.read(b.copy("p/a.jsonl", of: "pro")) == "one\n")
        #expect(b.read(b.copy("p q/it's.jsonl", of: "mini")) == "far\n")
        #expect(b.read(b.copy("p/auth.json", of: "mini")) == nil && b.read(b.copy("p/my_token.txt", of: "pro")) == nil)
        #expect(s.perPeer.first { $0.id == "mini" }?.filesMoved == 1 && !s.running)

        try b.write("one\ntwo\n", b.chat("p/a.jsonl", on: b.home)); try b.write("far\nmore\n", b.chat("p q/it's.jsonl", on: b.peerHome))
        let t = try await b.engine.sync(force: true) { _ in }
        #expect(b.read(b.copy("p/a.jsonl", of: "pro")) == "one\ntwo\n" && b.read(b.copy("p q/it's.jsonl", of: "mini")) == "far\nmore\n")
        #expect(t.perPeer.allSatisfy { $0.conflicts == 0 && $0.filesMoved == 1 })
        let u = try await b.engine.sync(force: true) { _ in }
        #expect(u.perPeer.allSatisfy { $0.filesMoved == 0 } && u.asked == ["mini"])         // this Mac's own copy is no other Mac
        let left = FileManager.default.enumerator(atPath: b.drive.path)?.compactMap { $0 as? String } ?? []
        #expect(!left.contains { $0.contains(".part") || $0.contains(".incoming/") })
    }

    @Test func nothingIsLostWhenBothSidesChanged() async throws {
        let b = try await Bench(); defer { b.done() }
        let chat = b.chat("a.jsonl", on: b.peerHome), kept = b.copy("a.jsonl", of: "mini")
        try b.write("start\nmini\n", chat); try b.write("start\nother and longer\n", kept)
        let s = try await b.engine.sync(force: false) { _ in }
        #expect(s.perPeer.first { $0.id == "mini" }?.conflicts == 1 && b.read(kept) == "start\nmini\n")
        let names = try FileManager.default.contentsOfDirectory(atPath: kept.deletingLastPathComponent().path)
        let aside = try #require(names.first { $0.hasPrefix("a.jsonl.conflict-mini-") })
        #expect(b.read(kept.deletingLastPathComponent().appending(path: aside)) == "start\nother and longer\n")
        // Later growth is ordinary growth, not another conflict.
        try b.write("start\nmini\nmore\n", chat)
        #expect(try await b.engine.sync(force: false) { _ in }.perPeer.first { $0.id == "mini" }?.conflicts == 0)
    }

    @Test func aShorterOrMissingChatNeverShrinksTheLibrary() async throws {
        let b = try await Bench(); defer { b.done() }
        let chat = b.chat("a.jsonl", on: b.home), gone = b.chat("b.jsonl", on: b.home)
        try b.write("1\n2\n3\n", chat); try b.write("x\n", gone); _ = try await b.engine.sync(force: false) { _ in }
        try b.write("1\n", chat); try FileManager.default.removeItem(at: gone)
        _ = try await b.engine.sync(force: true) { _ in }
        #expect(b.read(b.copy("a.jsonl", of: "pro")) == "1\n2\n3\n" && b.read(b.copy("b.jsonl", of: "pro")) == "x\n")
    }

    @Test func aDamagedCopyIsNotKept() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write("good\n", b.chat("a.jsonl", on: b.peerHome)); b.link.damage = true
        let s = try await b.engine.sync(force: false) { _ in }
        #expect(b.read(b.copy("a.jsonl", of: "mini")) == nil && s.perPeer.first { $0.id == "mini" }?.error?.contains("did not match") == true)
        b.link.damage = false; let again = try await b.engine.sync(force: false) { _ in }
        #expect(b.read(b.copy("a.jsonl", of: "mini")) == "good\n", "\(again)")
    }

    @Test func roomAndInternalDiskAreRespected() async throws {
        let full = try await Bench(keepFree: 100_000); defer { full.done() }
        try full.write("a\n", full.chat("a.jsonl", on: full.home))
        #expect(try await full.engine.sync(force: true) { _ in }.message.contains("Not enough room"))
        #expect(full.read(full.copy("a.jsonl", of: "pro")) == nil)
        let inside = try await Bench(kind: .local); defer { inside.done() }
        try inside.write("a\n", inside.chat("a.jsonl", on: inside.peerHome))
        #expect(try await inside.engine.sync(force: true) { _ in }.perPeer.first { $0.id == "mini" }?.error?.contains("own disk") == true)
    }

    @Test func aMissingDriveIsNeverCreated() async throws {
        let b = try await Bench(); defer { b.done() }
        let p = "/Volumes/NoSuchDrive-\(UUID().uuidString)"
        try await b.context.config.update { $0.roots[0].path = p + "/AgentHelper" }
        try b.write("a\n", b.chat("a.jsonl", on: b.home))
        #expect(try await b.engine.sync(force: true) { _ in }.message.contains("not connected") && !FileManager.default.fileExists(atPath: p))
    }

    @Test func aPeerOnTheSameDriveWritesItsOwn() async throws {
        let b = try await Bench(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }
        let id = try #require(b.read(b.drive.appending(path: "chats/.library-id")))
        try b.share("far", library: id, copied: Date()) { $0.names = ["claude/1": .init(name: "Work", at: Date())]; $0.labels = ["d": .init(label: "Media", purpose: nil, keepFreeGB: 50, by: "owner")] }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far")))); try b.write("far\n", b.chat("a.jsonl", on: b.peerHome))
        let s = try await b.engine.sync(force: false) { _ in }
        #expect(b.read(b.copy("a.jsonl", of: "mini")) == nil && s.perPeer.first { $0.id == "mini" }?.error == nil, "\(s)")
        let c = await b.context.config.value
        #expect(c.accountNames["claude/1"] == "Work" && c.driveLabels["d"]?.label == "Media")
    }

    @Test func newestNameWins() async throws {
        let b = try await Bench(); defer { b.done() }
        let store = FactStore(context: b.context, base: b.base); _ = await b.engine.status()
        try await b.context.config.update { $0.accountNames["a"] = "Old" }; _ = try await store.names()
        try await b.context.config.update { $0.accountNames["a"] = "Mine" }; _ = try await store.names()
        func from(_ n: String, _ at: Date) -> SharedFacts { .init(macID: "x", title: "", names: ["a": .init(name: n, at: at)], labels: [:], library: nil, stores: []) }
        try await store.merge(from("Stale", Date().addingTimeInterval(-600))); #expect(await b.context.config.value.accountNames["a"] == "Mine")
        try await b.context.db.run("UPDATE sync_name SET at=at-60"); try await store.merge(from("Newer", Date())); #expect(await b.context.config.value.accountNames["a"] == "Newer")
    }

    /// Two Macs' news taken in at once: the newer reserve and name stay, whichever finishes last, and one bad label holds nothing back.
    @Test(arguments: [true, false]) func newsTakenInAtOnceKeepsTheNewest(olderFirst: Bool) async throws {
        let b = try await Bench(); defer { b.done() }
        let store = FactStore(context: b.context, base: b.base), t = Date().addingTimeInterval(-7200); _ = await b.engine.status()
        try await b.context.config.update { c in c.accountNames["a"] = "First"; for n in 0..<40 { c.accountNames["x\(n)"] = "N" }; var l = Config.DriveLabel(label: "Media", purpose: nil, keepFreeGB: 15, by: "owner"); l.at = t.addingTimeInterval(-7200); c.driveLabels["d"] = l }
        _ = try await store.names(); try await b.context.db.run("UPDATE sync_name SET at=at-9000")
        func from(_ name: String, _ gb: Double, _ at: Date) -> SharedFacts {
            var l = Config.DriveLabel(label: name, purpose: nil, keepFreeGB: gb, by: "owner"); l.at = at; var bad = l; bad.keepFreeGB = 1e10
            return SharedFacts(macID: "x", title: "", names: ["a": .init(name: name, at: at)], labels: ["d": l, "bad": bad], library: nil, stores: [])
        }
        let old = from("Ten", 5, t), new = from("Eleven", 100, t.addingTimeInterval(3600))
        // The bad one is said, and the rest is taken in all the same.
        func take(_ f: SharedFacts) async { await #expect(throws: SyncProblem.self) { try await store.merge(f) } }
        async let x: Void = take(olderFirst ? old : new), y: Void = take(olderFirst ? new : old); _ = await (x, y)
        let c = await b.context.config.value; #expect(c.accountNames["a"] == "Eleven" && c.driveLabels["d"]?.keepFreeGB == 100 && c.driveLabels["d"]?.label == "Eleven" && c.driveLabels["bad"] == nil)
        let at = try #require(try await store.names()["a"]?.at); #expect(abs(at.timeIntervalSince(t.addingTimeInterval(3600))) < 1)
    }
    /// A name the owner changes while another Mac's is being taken in is the owner's.
    @Test func aNameChangedMeanwhileStays() async throws {
        let b = try await Bench(); defer { b.done() }
        let store = FactStore(context: b.context, base: b.base); _ = await b.engine.status()
        for n in 0..<20 {
            try await b.context.config.update { $0.accountNames["a"] = "Before \(n)" }; _ = try await store.names(); try await b.context.db.run("UPDATE sync_name SET at=at-9000")
            async let far: Void = store.merge(.init(macID: "x", title: "", names: ["a": .init(name: "Far \(n)", at: Date().addingTimeInterval(-60))], labels: [:], library: nil, stores: []))
            async let own = b.context.config.update { $0.accountNames["a"] = "Mine \(n)" }; _ = try await (far, own)
            #expect(await b.context.config.value.accountNames["a"] == "Mine \(n)")
        }
    }

    @Test func snapshotsAreLiveThenKeptThenUnknown() async throws {
        let b = try await Bench(); defer { b.done() }
        let none = await b.engine.snapshots(live: true, deadline: Bench.answer)
        #expect(none.first?.state == .unknown && none.first?.why?.contains("not installed") == true)
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far", accounts: [.init(id: "c", provider: .claude, displayName: "C", signedInOn: ["far"], limits: .unknown("", source: ""))]))))
        let live = await b.engine.snapshots(live: true, deadline: Bench.answer)
        #expect(live.first?.state == .live && live.first?.id == "mini" && live.first?.accounts.first?.signedInOn == ["mini"])
        // A helper that is down leaves MacAgentHelper answering from its recording. That must not pass for a live Mac.
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far", state: .lastKnown, accounts: []))))
        let recorded = await b.engine.snapshots(live: true, deadline: Bench.answer)
        #expect(recorded.first?.state == .lastKnown && recorded.first?.accounts.count == 1 && recorded.first?.why?.contains("not answering") == true)
        b.link.kill("mini-lan"); b.link.kill("mini-vpn"); try await b.engine.dropRoutes()
        let kept = await b.engine.snapshots(live: true, deadline: Bench.answer)
        #expect(kept.first?.state == .lastKnown && kept.first?.why?.contains("did not answer") == true)
    }

    @Test func notesAgentsLeftAreNotKeptForAnotherMac() async throws {
        let b = try await Bench(); defer { b.done() }; func stored() async throws -> [String] { try await b.context.db.run("SELECT json FROM sync_snapshot").compactMap { $0["json"]?.string } }
        var far = MacSnapshot(id: "far", title: "far", accounts: []); far.blocked = [BlockedGroup(id: "b_1", mac: "far", text: "zebra trouble", command: nil, fix: nil, fixBy: nil, fixAt: nil, count: 1, runs: 1, cameBack: false, by: ["claude"], projects: [], firstAt: Date(), lastAt: Date())]
        try b.installAgentbar(.init(req: "r", data: Wire.value(far))); #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.blocked?.first?.text == "zebra trouble"); let kept = try await stored(); #expect(kept.count == 1 && !kept[0].contains("zebra"))
        // What an older version kept goes when the helper starts.
        try await b.context.db.run("UPDATE sync_snapshot SET json=?", [.text(String(decoding: try Wire.encoder().encode(far), as: UTF8.self))]); #expect(try await stored().first?.contains("zebra") == true); try await SyncLedger.prepare(b.context.db); let after = try await stored(); try #require(after.count == 1); #expect(!after[0].contains("zebra") && after[0].contains("far"))
    }
    @Test func callsFallBackAndTellTheTruthAboutTimeouts() async throws {
        let b = try await Bench(); defer { b.done() }; let me = Caller(agent: "t", pid: 1)
        b.link.kill("mini-lan"); try b.installAgentbar(.init(req: "r", text: "ok"))
        #expect(try await b.engine.call(peer: "Mini", verb: "hold", args: ["on": "mini", "for_s": 5], caller: me, timeout: Bench.answer).text == "ok")
        #expect(b.link.opened == ["mini-lan", "mini-vpn"])
        let sent = b.read(b.peerHome.appending(path: "asked")) ?? ""; #expect(!sent.contains("\"on\"") && sent.contains("\"viaPeer\":\"pro\""))
        #expect(b.read(b.peerHome.appending(path: "args")) == "--json --peer pro raw ")
        try b.installAgentbar(.init(req: "r"), extra: "sleep 20")
        await #expect { _ = try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: 2) } throws: { ($0 as? Failure)?.code == .unconfirmed }
        b.link.kill("mini-vpn"); try await b.engine.dropRoutes()
        await #expect { _ = try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: 2) } throws: { ($0 as? Failure)?.code == .peerDown }
    }

    @Test func aFarSideThatHangsUpDoesNotEndTheHelper() async throws {
        let b = try await Bench(); defer { b.done() }
        let long = String(repeating: "x", count: 400_000)          // more than a pipe holds, so the write must fail
        await #expect(throws: Failure.self) { _ = try await b.engine.call(peer: "mini", verb: "report", args: ["text": .string(long)], caller: .init(agent: "t", pid: 1), timeout: Bench.answer) }
    }

    @Test func aSecondSyncJoinsTheFirst() async throws {
        let b = try await Bench(); defer { b.done() }
        for i in 0..<30 { try b.write("\(i)\n", b.chat("\(i).jsonl", on: b.home)) }
        let e = b.engine
        async let x = e.sync(force: true) { _ in }; async let y = e.sync(force: true) { _ in }
        let (p, q) = try await (x, y); #expect(p.lastStarted == q.lastStarted && p.perPeer.first { $0.id == "pro" }?.filesMoved == 30)
    }

    // the project’s own notes 19
    @Test func aReplyToAnotherQuestionIsNotAnAnswer() async throws {
        let b = try await Bench(); defer { b.done() }; let me = Caller(agent: "t", pid: 1)
        try b.installAgentbar(.init(req: "somebody-else", text: "ok"))
        await #expect { _ = try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: Bench.answer) } throws: { ($0 as? Failure)?.code == .unconfirmed }
        for verb in ["show", "wait", "usage", "changes", "icon", "setup-scan"] { await #expect { _ = try await b.engine.call(peer: "mini", verb: verb, args: [:], caller: me, timeout: Bench.answer) } throws: { ($0 as? Failure)?.code == .peerDown && ($0 as? Failure)?.retry == "safe" } }
        try b.installAgentbar(.init(req: "r_first", text: "ok")); #expect(try await b.engine.call(peer: "mini", verb: "hold", args: ["request_id": "r_first"], caller: me, timeout: Bench.answer).text == "ok")
    }

    @Test func discoveryLeavesServersOut() {
        #expect(Discovery.names(inConfig: "Host air far\n  User a\nhost *\nHost !no web-?\nHost=mini") == ["air", "far", "mini"])
        #expect(Discovery.names(inConfig: "Host air # spare machine\nHost mini #old") == ["air", "mini"])
        #expect(Discovery.isPrivateAddress("10.0.0.9") && Discovery.isPrivateAddress("Desk.local") && !Discovery.isPrivateAddress("203.0.113.2") && !Discovery.isPrivateAddress("github.com") && !Discovery.isPrivateAddress("127.0.0.1"))
    }
    @Test func aMacThatIsReachedTooLateIsNotStartedOnAnything() async throws {
        let b = try await Bench(); defer { b.done() }; let ran = Tally(); b.link.beforeRun = { _, c in guard c.contains("MacAgentHelper") else { return nil }; ran.add(); return .init(status: 0, out: "", err: "", timedOut: false) }   // not the question which Mac it is
        // Whoever asked has their reply while the connection is still being made. It is let go only after that, or when the reply never comes.
        b.link.holdOpen = true; let link = b.link, never = Task { try await Task.sleep(for: .seconds(120)); link.holdOpen = false }; _ = await b.engine.snapshots(live: true, deadline: 0.1)
        #expect(b.link.holdOpen); never.cancel(); b.link.holdOpen = false; try await Task.sleep(for: .seconds(0.7)); #expect(ran.n == 0)
        _ = await b.engine.snapshots(live: true, deadline: Bench.answer); #expect(ran.n == 1)
    }
    /// A search says which model it found, for its name and picture. The list of Macs never keeps it.
    @Test func aFoundMacSaysItsModelAndTheListDoesNotKeepIt() async throws {
        let b = try await Bench(); defer { b.done() }; b.link.models[b.peerHome.path] = "Mac16,10"; #expect(await MacProbe.ask("mini-lan", b.link)?.model == "Mac16,10")
        b.link.models[b.peerHome.path] = "sysctl: unknown"; #expect(await MacProbe.ask("mini-lan", b.link)?.model == nil); #expect(await MacProbe.ask("mini-lan", b.link)?.uuid == FakeLink.uuid(b.peerHome))
        let real = await Shell.run("/bin/sh", ["-c", MacProbe.script]).out.split(separator: "\n"); #expect(real.count == 3 && real[2].contains("Mac"))
        let added = try await b.engine.addPeer(PeerSpec(id: "mini", title: "Mini", hosts: ["mini-lan"], modelCode: "Mac16,10"), PeerAdd(replacing: "mini")); #expect(added.peer.modelCode == nil); #expect(await b.context.config.value.peers.allSatisfy { $0.modelCode == nil })
    }
    @Test func theRoundOfEveryMinuteIsOneCommandToTheRightMac() async throws {
        let b = try await Bench(); defer { b.done() }; let far = MacSnapshot(id: "mini", title: "Mini"); try b.installAgentbar(.init(req: "r", text: "", data: Wire.value(far)))
        func round() async -> (commands: Int, opened: Int, state: Freshness?) { let c = b.link.commands.count, o = b.link.opened.count, s = await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state; return (b.link.commands.count - c, b.link.opened.count - o, s) }
        var r = await round(); #expect(r.commands == 2 && r.opened == 1 && r.state == .live)                                          // which Mac it is, then the question
        for _ in 0..<3 { await b.engine.age("mini", by: 60); r = await round(); #expect(r.commands == 1 && r.opened == 0 && r.state == .live) }
        await b.engine.age("mini", by: 700); r = await round(); #expect(r.commands == 2 && r.opened == 1 && r.state == .live)          // too long ago: from the start
        b.link.closed = true; await b.engine.age("mini", by: 60); r = await round(); #expect(r.commands == 2 && r.opened == 1 && r.state == .live)
        // The address leads to another Mac now. It is not asked anything, and the last reading is shown as old.
        b.link.closed = false; let other = b.root.appending(path: "other"); try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true); b.link.add("mini-lan", other); b.link.add("mini-vpn", other)
        await b.engine.age("mini", by: 60); r = await round(); #expect(r.state == .lastKnown && !FileManager.default.fileExists(atPath: other.appending(path: "asked").path))
    }
    /// An open connection that says nothing is dead, or that Mac is very busy. It is asked the whole way too, and whichever answers first counts.
    @Test func aBusyMacIsNotTakenForOneThatIsGone() async throws {
        let b = try await Bench(quick: 0.05); defer { b.link.busy = false; b.done() }; try b.installAgentbar(.init(req: "r", text: "", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        func state() async -> Freshness? { await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state }
        #expect(await state() == .live); let link = b.link
        // Dead: the new connection answers.
        link.busy = true; await b.engine.age("mini", by: 60); #expect(await state() == .live); link.busy = false
        // Busy: a new connection gets nothing either, and then the first question is answered after all.
        link.beforeRun = { [weak link] _, c in guard c.contains(SyncEngine.agentbarScript) || c.contains(SyncEngine.nearScript) else { return nil }; link?.busy = false; return .init(status: 255, out: "", err: "", timedOut: true) }
        link.busy = true; await b.engine.age("mini", by: 60); let opened = link.opened.count; #expect(await state() == .live); #expect(link.opened.count == opened + 1)
        // No way to it at all, and still it answers: it is not left alone for a minute.
        link.beforeRun = { [weak link] _, c in guard c.last == MacProbe.script else { return nil }; link?.busy = false; return .init(status: 255, out: "", err: "", timedOut: true) }
        for _ in 0..<2 { link.busy = true; await b.engine.age("mini", by: 60); #expect(await state() == .live) }
        // Neither says anything: the last reading, as old.
        link.beforeRun = { [weak link] _, _ in link?.busy = false; return .init(status: 255, out: "", err: "", timedOut: true) }
        link.busy = true; await b.engine.age("mini", by: 60); #expect(await state() == .lastKnown)
    }
    /// Macs are updated one at a time. The one that does not know the short way is asked the earlier way, once an hour more than that.
    @Test func anOlderCommandIsAskedTheEarlierWay() async throws {
        let b = try await Bench(); defer { b.done() }; try b.installAgentbar(.init(req: "r", text: "", data: Wire.value(MacSnapshot(id: "mini", title: "Mini")))); b.link.olderBar = true
        func round() async -> (commands: [[String]], state: Freshness?) { let c = b.link.commands.count, s = await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state; return (Array(b.link.commands.dropFirst(c)), s) }
        _ = await round(); await b.engine.age("mini", by: 60); var r = await round()
        #expect(r.state == .live && r.commands.count == 2 && r.commands[0].contains("--only-on") && !r.commands[1].contains("--only-on"))
        await b.engine.age("mini", by: 60); r = await round(); #expect(r.state == .live && r.commands.count == 1 && !r.commands[0].contains("--only-on"))
        // Also then, another Mac at that address is asked nothing.
        let other = b.root.appending(path: "other"); try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true); b.link.add("mini-lan", other); b.link.add("mini-vpn", other)
        await b.engine.age("mini", by: 60); r = await round(); #expect(r.state == .lastKnown && !FileManager.default.fileExists(atPath: other.appending(path: "asked").path))
    }
    /// The picture comes as what is different from the last one, and is the same as a whole one. When it cannot be put together it is asked for whole, at once.
    @Test func onlyWhatIsNewCrossesBetweenMacs() async throws {
        let b = try await Bench(); defer { b.done() }
        var one = MacSnapshot(id: "mini", title: "Mini"); one.osVersion = "27.1"; var two = one; two.osVersion = "27.2"
        let first = Wire.bytes(one), then = Wire.bytes(two), marked = (mark: SmallReply.mark(first), data: first)
        func said() throws -> [[String: JSONValue]] { (b.read(b.peerHome.appending(path: "asked")) ?? "").split(separator: "\n").compactMap { try? Wire.decoder().decode(Request.self, from: Data($0.utf8)).args } }
        try b.installAgentbar(.init(req: "r", text: "", data: SmallReply.pack(first)))
        #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.osVersion == "27.1"); #expect(try said().last?["small"] == true && said().last?["have"] == nil)
        try b.installAgentbar(.init(req: "r", text: "", data: SmallReply.pack(then, before: marked))); await b.engine.age("mini", by: 60)
        #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.osVersion == "27.2"); #expect(try said().last?["have"]?.string == marked.mark)
        // Packed against a picture this Mac no longer has: it is asked again, and an answer of the earlier kind is taken as before.
        let before = try said().count, whole = b.peerHome.appending(path: "whole.json"); try Wire.encoder().encode(Answer(req: "r", text: "", data: Wire.value(one))).write(to: whole)
        try b.installAgentbar(.init(req: "r", text: "", data: SmallReply.pack(then, before: marked)), extra: #"case "$in" in *'"small":true'*) ;; *) reply whole.json; exit 0 ;; esac"#); await b.engine.age("mini", by: 60)
        let s = await b.engine.snapshots(live: true, deadline: Bench.answer).first; #expect(s?.state == .live && s?.osVersion == "27.1"); #expect(try said().count == before + 2)
    }
    @Test func aQuietMinuteKeepsTheOtherMacsTimes() async throws {
        let b = try await Bench(); defer { b.done() }; let at = Date(timeIntervalSince1970: 1_700_000_000), read = at - 3600
        var far = MacSnapshot(id: "far", title: "Far", osVersion: "27.1", takenAt: at)
        far.accounts = [AccountUsage(id: "codex/a", provider: .codex, displayName: "Work", signedInOn: ["far"], limits: Reading([], state: .live, at: read, source: "test"))]
        far.host = HostStats(cpuPercent: 5, load1: 1, cores: 8, memoryUsedPercent: 30, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil)
        var before: (mark: String, data: Data)?
        func round(_ seconds: Double, age: Double = 60) async throws -> MacSnapshot {
            far.takenAt = at + seconds
            let d = Wire.bytes(far), v = try #require(SameReply.pack(d, before: before))
            if before != nil { #expect(SameReply.isMoved(v)); await b.engine.age("mini", by: age) }
            try b.installAgentbar(.init(req: "r", data: v)); before = (SmallReply.mark(d), d)
            let s = try #require(await b.engine.snapshots(live: true, deadline: Bench.answer).first)
            #expect(s.state == .live && s.takenAt == far.takenAt && s.accounts.first?.limits.at == read)
            return s
        }
        func saved() async throws -> MacSnapshot {
            let j = try #require(try await b.context.db.run("SELECT json FROM sync_snapshot WHERE peer='mini'").first?["json"]?.string)
            return try Wire.decoder().decode(MacSnapshot.self, from: Data(j.utf8))
        }
        _ = try await round(0); _ = try await round(60)
        far.host?.cpuPercent = 7; let same = try await round(60)
        #expect(same.host?.cpuPercent == 7 && same.takenAt == at + 60)
        #expect(try await saved().takenAt == at)
        let questions = try #require(b.read(b.peerHome.appending(path: "asked"))).split(separator: "\n")
        let q = try Wire.decoder().decode(Request.self, from: Data(try #require(questions.last).utf8))
        #expect(questions.count == 3 && q.args["small"] == true && q.args["moved"] == true && q.args["have"] != nil)
        _ = try await round(300, age: 180); #expect(try await saved().takenAt == at + 300)
        _ = try await round(360, age: -300); #expect(try await saved().takenAt == at + 360)
        far.osVersion = "27.2"; _ = try await round(420); #expect(try await saved().osVersion == "27.2")
        _ = try await round(480); _ = try await round(540); #expect(try await saved().takenAt == at + 420)
        b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        let last = try #require(await b.engine.snapshots(live: true, deadline: Bench.answer).first), kept = try await saved()
        #expect(last.state == .lastKnown && last.takenAt == at + 540 && last.accounts.first?.limits.at == read)
        #expect(kept.takenAt == last.takenAt && kept.id == "mini" && kept.title == "Mini" && kept.accounts.first?.signedInOn == ["mini"] && kept.way == nil)
    }
    /// The far Mac of a test, minute by minute: what it says is packed against what it said before, as its helper does.
    private final class Far {
        let b: Bench; var m: MacSnapshot, before: (mark: String, data: Data)?
        init(_ b: Bench, _ at: Date) { self.b = b; m = MacSnapshot(id: "far", title: "Far", osVersion: "27.1", takenAt: at)
            m.host = HostStats(cpuPercent: 5, load1: 1, cores: 8, memoryUsedPercent: 30, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil) }
        func say() throws { let d = Wire.bytes(m); try b.installAgentbar(.init(req: "r", data: SameReply.pack(d, before: before))); before = (SmallReply.mark(d), d) }
        func round(_ age: Double = 60) async throws -> MacSnapshot { if before != nil { await b.engine.age("mini", by: age) }; try say(); return try #require(await b.engine.snapshots(live: true, deadline: Bench.answer).first) }
        func saved() async throws -> MacSnapshot { try Wire.decoder().decode(MacSnapshot.self, from: Data(try #require(try await b.context.db.run("SELECT json FROM sync_snapshot WHERE peer='mini'").first?["json"]?.string).utf8)) }
        /// The helper here is started anew on the same database, and that Mac does not answer.
        func afterAStart() async throws -> MacSnapshot {
            let link = FakeLink(); return try #require(await SyncEngine(b.context, transport: link, base: b.base, home: b.home.path, uuid: FakeLink.uuid(b.home)).snapshots(live: true, deadline: Bench.answer).first)
        }
    }
    /// "Unchanged", said over and over, is no new reading. The age that is shown is the one of the day it was read over there.
    @Test func anOldReadingNeverLooksFreshHoweverOftenItIsUnchanged() async throws {
        let b = try await Bench(); defer { b.done() }; let at = Date(timeIntervalSince1970: Double(Int(Date().timeIntervalSince1970)) - 7200), far = Far(b, at)
        for i in 0..<12 {
            let s = try await far.round(); #expect(s.state == .live && s.takenAt == at, "round \(i)")
            let reply = try #require(b.read(b.peerHome.appending(path: "answer.json")))
            let v = try #require(Wire.decoder().decode(Answer.self, from: Data(reply.utf8)).data); #expect(i == 0 || v["moved"]?.string == "")
        }
        #expect(try await far.saved().takenAt == at); b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        await b.engine.age("mini", by: 60); let s = await b.engine.snapshots(live: true, deadline: Bench.answer).first; #expect(s?.state == .lastKnown && s?.takenAt == at)
        #expect(try await b.context.db.run("SELECT at FROM sync_snapshot").first?["at"]?.double == at.timeIntervalSince1970)
    }
    /// What waits in memory: gone with a helper that is killed, never gone with one that ends in the ordinary way. What is left is as old as it says.
    @Test func whatAKilledHelperLosesIsFiveQuietMinutesAtMost() async throws {
        let b = try await Bench(); defer { b.done() }; let at = Date(timeIntervalSince1970: 1_700_000_000), far = Far(b, at)
        for i in 0..<5 { far.m.takenAt = at + Double(i) * 60; far.m.host?.load1 = Double(i); _ = try await far.round() }
        let killed = try await far.afterAStart(); #expect(killed.state == .lastKnown && killed.takenAt == at && killed.host?.load1 == 0, "the figures and their time belong together")
        await b.engine.settle(); let ended = try await far.afterAStart(); #expect(ended.takenAt == at + 240 && ended.host?.load1 == 4)
        // Before this Mac sleeps, too, and not for a word that it is still here.
        far.m.takenAt = at + 300; _ = try await far.round(10); _ = await b.engine.tell(LifeWord(n: 1, state: .here, uuid: ""), within: 0.2); #expect(try await far.saved().takenAt == at + 240)
        _ = await b.engine.tell(LifeWord(n: 2, state: .asleep, uuid: ""), within: 0.2); for _ in 0..<1200 where try await far.saved().takenAt != at + 300 { try await Task.sleep(for: .milliseconds(50)) }; #expect(try await far.saved().takenAt == at + 300)
        // A word that changed over there is not waited with.
        far.m.takenAt = at + 360; far.m.osVersion = "27.2"; _ = try await far.round(10); #expect(try await far.afterAStart().osVersion == "27.2")
        // A list that is taken back finds the newest reading.
        far.m.takenAt = at + 420; _ = try await far.round(10); #expect(try await far.saved().takenAt == at + 360)
        let was = await b.context.config.value.peers; try await b.engine.replacePeers([]); try await b.engine.replacePeers(was); #expect(await b.engine.snapshots(live: false, deadline: 1).first?.takenAt == at + 420)
    }
    /// That Mac's clock was a day ahead and is put right, or this one's jumps. Nothing ever stands as newer than now, and what is right again is taken.
    @Test func aWrongClockOverThereNeverMakesAReadingNewer() async throws {
        let b = try await Bench(); defer { b.done() }; let real = Date(timeIntervalSince1970: Double(Int(Date().timeIntervalSince1970))), far = Far(b, real + 86_400)
        for i in 0..<3 { far.m.takenAt = real + 86_400 + Double(i) * 60; let s = try await far.round(), now = Date(); #expect(s.takenAt <= now && s.takenAt > now - 60); #expect(try await far.saved().takenAt <= now) }
        far.m.takenAt = real - 30; far.m.host?.load1 = 9; let s = try await far.round(); #expect(s.takenAt == real - 30 && s.host?.load1 == 9)
        far.m.takenAt = real + 60; far.m.host?.load1 = 10; try await Task.sleep(for: .seconds(1.1)); _ = try await far.round(400); #expect(try await far.saved().host?.load1 == 10)
    }
    /// The line went dead in the middle of an answer. Half an answer is none: nothing of it is taken, and the next one is put together with what was there before.
    @Test func halfAnAnswerIsNone() async throws {
        let b = try await Bench(); defer { b.done() }; let at = Date(timeIntervalSince1970: 1_700_000_000), far = Far(b, at); _ = try await far.round()
        let had = try #require(far.before); far.m.takenAt = at + 60; far.m.host?.load1 = 2; try far.say(); let whole = try #require(b.read(b.peerHome.appending(path: "answer.json")))
        for n in [0, 1, whole.count / 3, whole.count / 2, whole.count - 2] {
            try b.write(String(whole.prefix(n)), b.peerHome.appending(path: "answer.json")); await b.engine.age("mini", by: 60)
            let s = await b.engine.snapshots(live: true, deadline: Bench.answer).first; #expect(s?.state == .lastKnown && s?.takenAt == at && s?.host?.load1 == 1, "cut after \(n)")
        }
        far.before = had; let s = try await far.round(); #expect(s.state == .live && s.takenAt == at + 60 && s.host?.load1 == 2)
        let asked = try #require(b.read(b.peerHome.appending(path: "asked"))).split(separator: "\n").last; #expect(asked?.contains(had.mark) == true)
    }
    @Test func theWrongMarkMeansOneWholeQuestionAtOnce() async throws {
        let b = try await Bench(); defer { b.done() }
        var far = MacSnapshot(id: "mini", title: "Mini", osVersion: "27.1"); let first = Wire.bytes(far)
        func round() async -> MacSnapshot? { await b.engine.snapshots(live: true, deadline: Bench.answer).first }
        try b.installAgentbar(.init(req: "r", data: SmallReply.pack(first))); #expect(await round()?.osVersion == "27.1")
        far.osVersion = "27.2"; try Wire.encoder().encode(Answer(req: "r", data: Wire.value(far))).write(to: b.peerHome.appending(path: "whole.json"))
        try b.installAgentbar(.init(req: "r", data: .object(["moved": "", "mark": "wrong"])), extra: #"case "$in" in *'"small":true'*) ;; *) reply whole.json; exit 0 ;; esac"#)
        await b.engine.age("mini", by: 60); let s = await round(); #expect(s?.state == .live && s?.osVersion == "27.2")
        try b.installAgentbar(.init(req: "r", data: Wire.value(far))); #expect(await round()?.state == .live)
        let all = try #require(b.read(b.peerHome.appending(path: "asked"))).split(separator: "\n").map { try Wire.decoder().decode(Request.self, from: Data($0.utf8)).args }
        try #require(all.count == 4); #expect(all[1]["have"]?.string == SmallReply.mark(first) && all[1]["moved"] == true)
        #expect(all[2] == ["scope": "me"]); #expect(all[3]["moved"] == true && all[3]["have"] == nil)
    }
    @Test func aMacWithOnlyTheAppIsSearchedOnce() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        func round() async -> [String] {
            let n = b.link.commands.count; await b.engine.age("mini", by: 60)
            #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state == .live)
            // FakeLink checks --only-on itself and prefixes the script with a no-op.
            return b.link.commands.dropFirst(n).filter { $0.last == "raw" }.map { $0[2] }
        }
        _ = await round(); let near = ": ; " + SyncEngine.nearScript, search = ": ; " + SyncEngine.agentbarScript
        #expect(await round() == [near])
        let bin = b.peerHome.appending(path: "Applications/Mac Agent Helper.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: b.peerHome.appending(path: ".local/bin/MacAgentHelper"), to: bin.appending(path: "MacAgentHelper"))
        #expect(await round() == [near, search]); #expect(await round() == [search])
    }
    @Test func theCheckOfTheMacIsPartOfTheCommand() async {
        let s = MacProbe.onlyOn + "echo \"$@\"", me = await MacProbe.thisMac() ?? ""
        let yes = await Shell.run("/bin/sh", ["-c", s, "MacAgentHelper", me, "raw", "a b"]), no = await Shell.run("/bin/sh", ["-c", s, "MacAgentHelper", "00000000-0000-0000-0000-000000000000", "raw"])
        #expect(yes.out == "raw a b\n" && yes.ok); #expect(no.out == "" && no.status == 96)
    }
    private final class Tally: @unchecked Sendable { private let l = NSLock(); private var c = 0; func add() { l.withLock { c += 1 } }; var n: Int { l.withLock { c } } }
}
