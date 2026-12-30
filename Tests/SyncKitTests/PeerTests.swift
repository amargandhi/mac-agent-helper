import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// Which Mac an SSH name leads to, and what the list may become.
@Suite struct PeerTests {
    @Test func liveDeadlineEndsDiscoveryBeforeAnotherHostOrIdentityCheck() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        b.link.openDelay = 2
        _ = try await b.engine.copiesChats()
        try? await Shell.$deadline.withValue(.now + .seconds(1)) { try await b.engine.follow(peer: "mini", after: nil) { _ in } }
        // On a busy Mac the time may be over before the first one is tried.
        #expect(b.link.opened.allSatisfy { $0 == "mini-lan" } && b.link.opened.count <= 1)
        #expect(b.link.commands.isEmpty)
    }

    private let me = Caller(agent: "t", pid: 1)
    private func another(_ b: Bench, _ name: String, _ hosts: String..., facts id: String? = nil) throws -> URL {
        let h = b.root.appending(path: name + "-" + UUID().uuidString.prefix(4)); try FileManager.default.createDirectory(at: h, withIntermediateDirectories: true); b.link.names[h.path] = name
        for x in hosts { b.link.add(x, h) }; if let id { try publish(b, h, id) }; return h
    }
    private func publish(_ b: Bench, _ h: URL, _ id: String) throws { try b.write(String(decoding: Wire.encoder().encode(SharedFacts(macID: id, title: "", names: [:], labels: [:], library: nil, stores: [])), as: UTF8.self), h.appending(path: "Library/Application Support/AgentHelper/\(SharedFacts.file)")) }
    private func peers(_ b: Bench) async -> [PeerSpec] { await b.context.config.value.peers }
    private func bytes(_ b: Bench) throws -> Data { try Data(contentsOf: b.root.appending(path: "config.json")) }

    @Test func aNameThatLeadsToAnotherMacIsNeverUsed() async throws {
        let b = try await Bench(); defer { b.done() }
        let air = try another(b, "Air", "mini-vpn"); try b.installAgentbar(.init(req: "r", text: "ok"))
        for f in [".local/bin/MacAgentHelper", "answer.json"] { let to = air.appending(path: f); try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true); try FileManager.default.copyItem(at: b.peerHome.appending(path: f), to: to) }
        b.link.kill("mini-lan")
        await #expect { _ = try await b.engine.call(peer: "mini", verb: "vpn", args: ["on": true], caller: me, timeout: Bench.answer) } throws: { ($0 as? Failure)?.message.contains("leads to “Air”, not “Mini”") == true }
        let s = await b.engine.snapshots(live: true, deadline: Bench.answer); #expect(s.first?.state == .unknown)
        let r = try await b.engine.sync(force: true) { _ in }; #expect(r.perPeer.first { $0.id == "mini" }?.reachable == false)
        #expect(b.read(air.appending(path: "asked")) == nil); #expect(try await b.context.db.run("SELECT * FROM sync_snapshot").isEmpty)
        // The same name leads to the right Mac again: one action, over that name.
        b.link.add("mini-vpn", b.peerHome); await b.engine.dropRoutes()
        #expect(try await b.engine.call(peer: "mini", verb: "vpn", args: [:], caller: me, timeout: Bench.answer).text == "ok"); #expect(b.read(b.peerHome.appending(path: "args")) == "--json --peer pro raw ")
    }
    @Test func anOlderEntryLearnsWhichMacItMeans() async throws {
        let b = try await Bench(); defer { b.done() }; try b.installAgentbar(.init(req: "r", text: "ok"))
        let facts = b.peerHome.appending(path: "Library/Application Support/AgentHelper/\(SharedFacts.file)"); try? FileManager.default.removeItem(at: facts)
        try await b.context.config.update { $0.peers[0].uuid = nil }
        await #expect { _ = try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: Bench.answer) } throws: { ($0 as? Failure)?.message.contains("save it once") == true }   // two names, and nothing says which is right
        #expect(await peers(b)[0].uuid == nil && b.read(b.peerHome.appending(path: "asked")) == nil)
        try publish(b, b.peerHome, "mini"); _ = try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: Bench.answer)
        #expect(await peers(b)[0].uuid == FakeLink.uuid(b.peerHome))
        // One name only: that is the Mac it has always meant. And the owner saving it settles it too.
        try FileManager.default.removeItem(at: b.peerHome.appending(path: "Library/Application Support/AgentHelper/\(SharedFacts.file)"))
        try await b.context.config.update { $0.peers[0].uuid = nil; $0.peers[0].hosts = ["mini-lan"] }; await b.engine.dropRoutes(); _ = try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: Bench.answer)
        #expect(await peers(b)[0].uuid != nil)
        try await b.context.config.update { $0.peers[0].uuid = nil; $0.peers[0].hosts = ["mini-lan", "mini-vpn"] }
        _ = try await b.engine.addPeer(.init(id: "", title: "Mini", hosts: ["mini-lan", "mini-vpn"]), .init(replacing: "mini")); #expect(await peers(b)[0].uuid != nil)
    }
    @Test func twoMacsWithOneNameBothKeepTheirPlace() async throws {
        let b = try await Bench(); defer { b.done() }
        _ = try another(b, "Studio", "one"); _ = try another(b, "Studio", "two")
        let first = try await b.engine.addPeer(.init(id: "", title: "Studio", hosts: ["one"]), .init(chats: true)); #expect(first.isNew && first.peer.id == "studio")
        let list = await peers(b), file = try bytes(b)
        await #expect { _ = try await b.engine.addPeer(.init(id: "", title: "Studio", hosts: ["two"]), .init()) } throws: { ($0 as? Failure)?.code == .ambiguous }
        await #expect { _ = try await b.engine.addPeer(.init(id: "studio", title: "Studio", hosts: ["two"]), .init(replacing: "studio")) } throws: { ($0 as? Failure)?.code == .ambiguous }
        await #expect { _ = try await b.engine.addPeer(.init(id: "", title: "Both", hosts: ["one", "two"]), .init()) } throws: { ($0 as? Failure)?.message.contains("different Macs") == true }
        #expect(await peers(b) == list); #expect(try bytes(b) == file)
    }
    @Test func testingChangesNothingAndAnEditKeepsItsPlace() async throws {
        let b = try await Bench(); defer { b.done() }
        _ = try another(b, "Studio", "studio-lan"); _ = try await b.engine.addPeer(.init(id: "", title: "Studio", hosts: ["studio-lan"]), .init(chats: true))
        // It now gives itself a name that another entry has. Testing it, or editing it, leaves both where they are.
        try publish(b, b.peerHome, "studio"); let file = try bytes(b), list = await peers(b)
        let t = try await b.engine.addPeer(list[0], .init(replacing: "mini", saves: false)); #expect(t.peer.id == "mini" && !t.isNew)
        #expect(try bytes(b) == file)
        b.link.kill("mini-vpn"); let e = try await b.engine.addPeer(.init(id: "mini", title: "Mini 2", hosts: ["mini-vpn", "mini-lan"]), .init(replacing: "mini", chats: false))
        #expect(e.silent == ["mini-vpn"]); let now = await peers(b); #expect(now.map(\.id) == ["mini", "studio"] && now[0].hosts == ["mini-vpn", "mini-lan"] && now[0].title == "Mini 2" && !now[0].syncChats && now[1] == list[1])
        // Adding a Mac that is already there, under another name, changes that entry. A new one starts without chat copies.
        let again = try await b.engine.addPeer(.init(id: "", title: "Desk", hosts: ["studio-lan"]), .init()); #expect(!again.isNew && again.peer.id == "studio" && again.peer.syncChats); #expect(await peers(b).count == 2)
        _ = try another(b, "电脑", "far"); let odd = try await b.engine.addPeer(.init(id: "", title: "", hosts: ["far"]), .init()); #expect(odd.isNew && odd.peer.id.hasPrefix("mac-") && !odd.peer.syncChats)
        _ = try another(b, "All", "every"); #expect(try await b.engine.addPeer(.init(id: "", title: "", hosts: ["every"]), .init()).peer.id.hasPrefix("all-"))
    }
    @Test func aRemovedMacIsForgottenEvenWhileItAnswers() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far", accounts: []))), extra: "touch \"$HOME/started\"; sleep 1")
        async let late = b.engine.snapshots(live: true, deadline: Bench.answer)
        while b.read(b.peerHome.appending(path: "started")) == nil { try await Task.sleep(for: .milliseconds(20)) }
        try await b.engine.removePeer("mini"); #expect(await late.isEmpty)
        #expect(try await b.context.db.run("SELECT * FROM sync_snapshot").isEmpty); #expect(await b.engine.status().perPeer.allSatisfy { $0.id != "mini" })
        await #expect { try await b.engine.removePeer("mini") } throws: { ($0 as? Failure)?.code == .notFound }
        // While its chats are being copied: no more are fetched, and it does not come back in the status.
        _ = try await b.engine.addPeer(.init(id: "", title: "Mini", hosts: ["mini-lan"]), .init(chats: true)); let id = await peers(b)[0].id
        for i in 0..<900 { try b.write("\(i)\n", b.chat("\(i).jsonl", on: b.peerHome)) }
        let run = Task { try await b.engine.sync(force: false) { _ in } }, saved = b.drive.appending(path: "chats")
        func count() -> Int { (FileManager.default.enumerator(at: saved, includingPropertiesForKeys: nil)?.allObjects as? [URL])?.count { $0.path.contains("copied-by-pro") && $0.pathExtension == "jsonl" } ?? 0 }
        while count() == 0 { try await Task.sleep(for: .milliseconds(2)) }
        try await b.engine.removePeer(id); let s = try await run.value; #expect(s.perPeer.map(\.id) == ["pro"]); #expect(count() < 900)
        let left = count(); _ = try await b.engine.sync(force: false) { _ in }; #expect(count() == left)
        #expect(try await b.engine.addPeer(.init(id: "", title: "Mini", hosts: ["mini-lan"]), .init()).isNew); #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state == .live)
    }
    @Test func whatTheHelperFetchesByItselfWaitsAndAPersonDoesNot() async throws {
        let b = try await Bench(); defer { b.done() }; try b.installAgentbar(Answer(req: "r", text: "fine")); b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        let own = Caller(agent: "agent-helper", pid: getpid(), proof: "process"), person = Caller(agent: "claude", pid: 9, proof: "process")
        func ask(_ v: String, _ c: Caller) async -> Bool { (try? await b.engine.call(peer: "mini", verb: v, args: [:], caller: c, timeout: Bench.answer)) != nil }
        #expect(await ask("usage-page", own) == false); let first = b.link.opened.count; #expect(first == 2)
        #expect(await ask("usage-page", own) == false); #expect(await ask("icon", own) == false); #expect(b.link.opened.count == first, "it waits")
        for all in ["before", "changes", "github"] { #expect(await ask(all, own) == false) }; #expect(b.link.opened.count == first, "a question to all Macs does not wait for one that is known not to answer")
        #expect(await ask("usage", person) == false); #expect(b.link.opened.count == first + 2, "somebody asked")
        b.link.revive("mini-lan"); #expect(await ask("icon", own) == false); #expect(await ask("usage", person)); #expect(await ask("usage-page", own), "it answers again")
    }
    /// Two questions at once share one attempt. Both are told in words that it did not answer.
    @Test func everyoneWhoWaitedIsToldInWords() async throws {
        let b = try await Bench(); defer { b.done() }; b.link.kill("mini-lan"); b.link.kill("mini-vpn"); b.link.openDelay = 0.1
        let said = await withTaskGroup(of: String.self) { g in
            for _ in 0..<4 { g.addTask { do { _ = try await b.engine.call(peer: "mini", verb: "sync", args: [:], caller: .init(agent: "t", pid: 1), timeout: Bench.answer); return "answered" } catch { return (error as? Failure).map { "\($0.code) \($0.message)" } ?? "raw: \(error)" } } }
            return await g.reduce(into: [String]()) { $0.append($1) }
        }
        #expect(said.count == 4 && said.allSatisfy { $0.hasPrefix("peerDown") && !$0.contains("Unreached") }, "\(said)")
    }
    @Test func aListTakenBackLosesNothing() async throws {
        let b = try await Bench(); defer { b.done() }; let was = await peers(b), rows = { try await b.context.db.run("SELECT peer FROM sync_snapshot").count }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far", accounts: [])))); #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state == .live)
        // Taken off and put back, as a failed change does it. The last reading is still there with the Mac away.
        try await b.engine.replacePeers([]); #expect(await b.engine.snapshots(live: false, deadline: 1).isEmpty); #expect(try await rows() == 1)
        var plain = was; for i in plain.indices { plain[i].uuid = nil }; try await b.engine.replacePeers(plain); #expect(await peers(b) == was)      // and it is known which Mac it was
        #expect(await b.engine.snapshots(live: false, deadline: 1).first?.state == .lastKnown); try await b.engine.forgetRemoved(); #expect(try await rows() == 1)
        // A new way there is used at once, and never the old one.
        plain[0].hosts = ["nowhere"]; try await b.engine.replacePeers(plain); #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state == .lastKnown)
        try await b.engine.replacePeers([]); try await b.engine.forgetRemoved(); #expect(try await rows() == 0)
        await #expect { try await b.engine.replacePeers(was + was) } throws: { ($0 as? Failure)?.code == .usage }; #expect(await peers(b).isEmpty)
    }
    /// A choice that is still being saved is not one yet. A sync waits for it, and copies what was kept.
    /// The other Mac's clock was a day ahead for one reading.
    @Test func aReadingFromAClockThatWasAheadIsReplacedByTheNextOne() async throws {
        let b = try await Bench(); defer { b.done() }
        func far(_ at: Date, _ version: String) throws { try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far", osVersion: version, takenAt: at, accounts: [])))) }
        try far(Date().addingTimeInterval(86_400), "first"); let s = await b.engine.snapshots(live: true, deadline: Bench.answer).first
        #expect(s?.state == .live); #expect(s.map { $0.takenAt <= Date() } == true)
        // One that an earlier version kept as it came.
        try await b.context.db.run("UPDATE sync_snapshot SET at=at+86400"); try far(Date(), "second"); _ = await b.engine.snapshots(live: true, deadline: Bench.answer)
        let k = await b.engine.snapshots(live: false, deadline: 1).first; #expect(k?.state == .lastKnown); #expect(k?.osVersion == "second")
    }
    @Test func aSyncNeverActsOnAChoiceThatIsTakenBack() async throws {
        let b = try await Bench(); defer { b.done() }; try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "far", title: "far", accounts: []))))
        try b.write("far\n", b.peerHome.appending(path: ".claude/projects/p/far.jsonl")); let was = await peers(b); var off = was; for i in off.indices { off[i].syncChats = false }; try await b.engine.replacePeers(off)
        await b.engine.settling("one", true); try await b.engine.replacePeers(was); let e = b.engine; let t = Task { try await e.sync(force: true) { _ in } }
        try await Task.sleep(for: .milliseconds(400)); #expect(await !e.status().running); try await b.engine.replacePeers(off); await b.engine.settling("one", false); _ = try await t.value
        #expect(b.read(b.copy("p/far.jsonl", of: "mini")) == nil && b.read(b.copy("p/far.jsonl", of: "far")) == nil)
        #expect(await b.engine.snapshots(live: true, deadline: Bench.answer).first?.state == .live)
        try await b.engine.replacePeers(was); _ = try await b.engine.sync(force: true) { _ in }; #expect(b.read(b.copy("p/far.jsonl", of: "mini")) ?? b.read(b.copy("p/far.jsonl", of: "far")) == "far\n")
    }
}
