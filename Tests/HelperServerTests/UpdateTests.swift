import CryptoKit
import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

/// Stands in for the network, the disk's space, codesign and our installer.
final class FakeHands: UpdateHands, @unchecked Sendable {
    let key = Curve25519.Signing.PrivateKey(); private let lock = NSLock()
    var newest: String? = "202612280000", lines = "MacAgentHelper update is new.", offline = false, bad: UpdateReason?, room: Int64? = nil, sends: [String: InstallerEnd] = [:], log: String?
    private var done: [String] = []
    var duringCheck: (@Sendable () async throws -> Void)?
    var afterCopy: (@Sendable (URL) async throws -> Void)?
    var did: [String] { lock.withLock { done } }
    private func note(_ s: String) { lock.withLock { done.append(s) } }
    var info: [String: Any] { ["SUFeedURL": "https://github.com/made/up/releases/latest/download/appcast.xml", "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString(), "CFBundleVersion": "202612270000", "CFBundleShortVersionString": "1.0"] }
    func feed(_ s: UpdateSource) async throws -> Data {
        note("feed"); if offline { throw UpdateTrouble(.offline) }
        let item = newest.map { "<item><sparkle:version>\($0)</sparkle:version><sparkle:shortVersionString>1.1</sparkle:shortVersionString><agentbar:agents>\(lines)</agentbar:agents><enclosure url=\"https://github.com/a.zip\" length=\"1000\" sparkle:edSignature=\"c2ln\"/></item>" } ?? ""
        let body = Data("<rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\" xmlns:agentbar=\"urn:agentbar:feed:1\"><channel><sparkle:bundleIdentifier>com.agenthelper.app</sparkle:bundleIdentifier>\(item)</channel></rss>\n".utf8)
        return body + Data("<!-- sparkle-signatures:\nedSignature: \(try key.signature(for: body).base64EncodedString())\nlength: \(body.count)\n-->\n".utf8)
    }
    func download(_ i: UpdateItem, _ s: UpdateSource, to file: URL) async throws { note("download \(i.build)"); if let bad, [.cutOff, .signature, .space, .offline].contains(bad) { throw UpdateTrouble(bad) }; try Data("zip".utf8).write(to: file) }
    func unpack(_ zip: URL, to folder: URL) async throws -> UpdateBundle { let a = folder.appending(path: "Mac Agent Helper.app"); try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true); return try UpdateBundle(in: folder) }
    func check(_ app: UpdateBundle, _ i: UpdateItem, _ s: UpdateSource) async throws { note("check"); try await duringCheck?(); if let bad { throw UpdateTrouble(bad) } }
    func send(_ app: URL, _ hosts: [String], id: String?, strict: Bool) async -> InstallerEnd { note("send \(app.lastPathComponent) \(hosts.joined(separator: ",")) \(strict)" + (id.map { " \($0)" } ?? "")); return sends[hosts[0]] ?? .init(result: .updated, reason: nil) }
    func change(to app: URL, strict: Bool, log file: URL) throws { note("change \(strict)"); if let log { try Data(log.utf8).write(to: file) } }
    func copy(_ app: URL, to place: URL) async throws { note("keep"); try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true); try await afterCopy?(place) }
    func room(at folder: URL) -> Int64? { room }
}

struct UpdateTests {
    private func rig(_ h: FakeHands, build: String = "202612270000", from folder: URL? = nil) async throws -> Rig {
        let r = try await Rig(updates: { base in Updates(base: folder ?? base, info: h.info.merging(["CFBundleVersion": build]) { $1 }, app: base.appending(path: "Mac Agent Helper.app"), hands: h) }); await r.fill(); return r
    }
    private func far(_ build: String?, agents: Bool = false, busy: [UpdateBusy] = [], live: Bool = true) -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: "Mini", state: live ? .live : .lastKnown); m.update = build.map { b in var g = UpdateGlance(build: b, version: "1.0", hasSource: true); g.agents = agents; g.busy = busy; return g }; return m
    }
    private func rows(_ a: Answer) throws -> [UpdateMac] { try Wire.decode([UpdateMac].self, from: #require(a.data?["macs"], "\(a)")) }
    private func line(_ result: String, reason: String? = nil) -> String {
        (reason.map { "{\"schema\":\"agentbar-install/1\",\"stage\":\"start\",\"state\":\"failed\",\"reason\":\"\($0)\"}\n" } ?? "") + "{\"schema\":\"agentbar-install/1\",\"stage\":\"total\",\"state\":\"done\",\"result\":\"\(result)\"}\n"
    }
    /// The helper that starts after the installer ended: the new one, or the earlier one again.
    private func after(_ r: Rig, _ h: FakeHands, build: String) async -> Updates { Updates(base: r.folder, info: h.info.merging(["CFBundleVersion": build]) { $1 }, app: nil, hands: h) }

    @Test func withoutAnAddressNothingIsAsked() async throws {
        let r = try await Rig(updates: { Updates(base: $0, info: ["CFBundleVersion": "1", "SUFeedURL": "", "SUPublicEDKey": ""], app: nil) }); defer { r.done() }; await r.fill()
        #expect(await r.ask("update").error?.code == .notMet); #expect(await r.ask("update", ["action": "install"], as: Rig.app).error?.code == .notMet); await r.server.router.updateBeat()
        #expect(await r.hub.me().update?.hasSource == false); #expect(!FileManager.default.fileExists(atPath: r.folder.appending(path: "updates").path))
    }
    @Test func checkingSaysWhatEachMacHasAndWhatChangedForAgents() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; r.w.peers = [far("202612280000")]
        let a = await r.ask("update", ["action": "check"], id: "r_check"); #expect(a.error == nil, "\(a)"); guard case .array(let m)? = a.data?["macs"] else { Issue.record("no macs"); return }
        #expect(m.count == 2 && m[0]["installed"] == "202612270000" && m[0]["current"] == false && m[0]["safe_now"] == true && m[1]["current"] == true); #expect(a.data?["newest"]?["for_agents"] == .array(["MacAgentHelper update is new."]))
        #expect(a.text.contains("For agents:\n- MacAgentHelper update is new.") && a.next == ["MacAgentHelper update --all"]); #expect(h.did == ["feed"])
        // Looking is a read: it is not kept, and it is open to an agent that may only read.
        #expect(await r.ask("show", ["topic": "request", "id": "r_check"]).error?.code == .notFound)
        #expect(await r.ask("update", ["action": "check", "on": "mini"]).data?["macs"].map { if case .array(let l) = $0 { l.count } else { 0 } } == 1)
        r.w.peers = [far("202612270000", live: false)]; let b = await r.ask("update"); if case .array(let l)? = b.data?["macs"] { #expect(l[1]["answers"] == false && l[1]["safe_now"] == .null) }; #expect(b.text.contains("Mini: away"))
    }
    @Test func offlineIsSaidAndTheListOfBeforeStays() async throws {
        let h = FakeHands(); h.offline = true; let r = try await rig(h); defer { r.done() }
        #expect(await r.ask("update").error?.code == .peerDown); #expect(await r.ask("update", ["action": "install"], as: Rig.app).error?.code == .peerDown)
        let u = r.server.router.updates; #expect(await !u.isDue()); #expect(await u.isDue(Date().addingTimeInterval(3700)))
        h.offline = false; #expect(await u.check(Date().addingTimeInterval(60)) == nil); h.offline = true; #expect(await u.check(Date().addingTimeInterval(120)) == .offline); #expect(await u.newer?.build == "202612280000"); #expect(await u.isDue(Date().addingTimeInterval(4000)))
    }
    @Test func anAgentAsksAndAPersonClicks() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let a = await r.ask("update", ["action": "install"]); #expect(a.error == nil && a.data?["waits_for_owner"] == true); #expect(try rows(a).map(\.reason) == [.owner]); await r.server.router.updateBeat(); #expect(h.did == ["feed"])
        let id = try #require(a.data?["id"]?.string); #expect(await r.hub.me().update?.job?.waitsForOwner == true)
        // The same agent cannot be the person, whatever it says.
        #expect(await r.ask("update", ["action": "install", "ask": .string(id)]).error?.code == .ownerOnly); #expect(await r.ask("update", ["action": "install", "owner": true]).error?.code == .ownerOnly); #expect(await r.ask("update", ["action": "install"], as: Rig.far, via: "mini").error != nil)
        #expect(await r.ask("setup-set", ["values": .object(["updates.agents": true])]).error?.code == .ownerOnly); #expect(await r.ask("setup-set", ["values": .object(["updates.auto": true])]).error?.code == .ownerOnly)
        #expect(await r.ask("update", ["action": "install", "ask": .string(id)], as: Rig.app).error == nil); #expect(try await soon { h.did.contains("change true") }); #expect(h.did == ["feed", "download 202612280000", "check", "change true"])
        #expect(try await rows(r.ask("update", ["action": "status"])).map(\.reason) == [.switching])
    }
    @Test func onlyAPersonCanEnableUpdatesEvenDuringFirstSetup() async throws {
        let levels = AgentAccess.allCases.map { Optional($0) } + [nil]
        for level in levels {
            let r = try await SetupRig(new: level == nil, level); defer { r.done() }
            let before = Wire.value(await r.config), history = try await r.server.hub.setupStore.history(limit: 20)
            for key in ["updates.agents", "updates.auto"] {
                for value: JSONValue in [true, " YES "] {
                    let a = await r.set([key: value], ["owner_said": "Set this Mac up"])
                    #expect(a.error?.code == .ownerOnly)
                }
                let ask = await r.ask("setup-set", ["action": "ask", "values": .object([key: "on"])])
                #expect(ask.error?.code == .ownerOnly)
            }
            #expect(Wire.value(await r.config) == before)
            #expect(try await r.server.hub.setupStore.history(limit: 20) == history)
            if level == .manage {
                let enabled: [String: JSONValue] = ["updates.auto": true, "updates.agents": true]
                #expect(await r.set(enabled, as: Rig.app).error == nil)
                #expect(await r.set(enabled).error?.code == .ownerOnly)
                #expect(await r.set(["updates.auto": false, "updates.agents": false]).error == nil)
                let c = await r.config
                #expect(c.updates?.auto == false && c.updates?.agents == false)
            }
        }
    }
    @Test func aPersonCanLetAgentsInstall() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; #expect(await r.ask("setup-set", ["values": .object(["updates.agents": true])], as: Rig.app).error == nil)
        #expect(await r.ask("update", ["action": "install"]).error == nil); #expect(try await soon { h.did.last == "change true" })
        // And an agent may turn it off again, never on.
        try await r.ctx.config.update { $0.updates?.agents = true }; #expect(await r.server.router.updates.glance(r.ctx.config.value.updates).agents)
    }
    @Test func itWaitsForWorkAndSaysForWhat() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; _ = await r.hub.begin("backup")
        #expect(await r.ask("update", ["action": "install"], as: Rig.app).error == nil); #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .saving }); #expect(!h.did.contains("change true"))
        #expect(await r.ask("update").text.contains("Not now: chats are being saved")); await r.hub.note("backup", nil); #expect(await r.hub.begin("sync")); await r.server.router.updateBeat()
        #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .syncing }); await r.hub.note("sync", nil); await r.server.router.updateBeat(); #expect(try await soon { h.did.last == "change true" })
    }
    @Test(arguments: [UpdateReason.cutOff, .signature, .team, .notChecked, .space]) func aWrongDownloadChangesNothing(_ why: UpdateReason) async throws {
        let h = FakeHands(); h.bad = why; let r = try await rig(h); defer { r.done() }; _ = await r.ask("update", ["action": "install"], as: Rig.app)
        #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.result == .refused }); let a = await r.ask("update", ["action": "status"])
        #expect(a.error?.code == .failed && a.data != nil); #expect(try rows(a).first?.reason == why); #expect(!h.did.contains("change true")); #expect((try? FileManager.default.contentsOfDirectory(atPath: r.folder.appending(path: "updates").path))?.sorted() == ["state.json"])
    }
    @Test func aFullDiskIsKnownBeforeTheDownload() async throws {
        let h = FakeHands(); h.room = 1000; let r = try await rig(h); defer { r.done() }; _ = await r.ask("update", ["action": "install"], as: Rig.app)
        #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .space }); #expect(h.did == ["feed"])
    }
    @Test func aLowerOrEqualVersionIsNeverInstalled() async throws {
        for b in ["202612260000", "202612270000"] {
            let h = FakeHands(); h.newest = b; let r = try await rig(h); defer { r.done() }; let a = await r.ask("update", ["action": "install"], as: Rig.app)
            #expect(try rows(a).map(\.result) == [.current]); await #expect(throws: UpdateTrouble(.lower)) { try await r.server.router.updates.ready(UpdateItem(build: b, version: "1", url: "https://github.com/a", length: 1, signature: "")) }; #expect(h.did == ["feed"])
        }
    }
    @Test func theOtherMacsGoFirstWithTheSameDownload() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; r.w.peers = [far("202612270000")]
        _ = await r.ask("update", ["action": "install", "on": "all"], as: Rig.app); #expect(try await soon { h.did.contains("change true") }); #expect(h.did == ["feed", "download 202612280000", "check", "send Mac Agent Helper.app mini true", "check", "change true"], "\(h.did)")
        #expect(try await rows(r.ask("update", ["action": "status"])).first { $0.id == "mini" }?.result == .updated)
    }
    @Test func eachMacHasAResultOfItsOwn() async throws {
        let h = FakeHands(), r = try await rig(h, build: "202612280000"); defer { r.done() }
        // This Mac is current already, so its own app is what is sent on, and nothing is downloaded.
        for (m, end, want, why) in [(far("202612270000"), InstallerEnd(result: .putBack, reason: .noAnswer), UpdateResult.putBack, UpdateReason?.some(.noAnswer)), (far("202612270000", live: false), .init(result: .updated, reason: nil), .away, nil), (far("202612280000"), .init(result: .updated, reason: nil), .current, nil), (far(nil), .init(result: .updated, reason: nil), .updated, nil)] {
            h.sends = ["mini": end]; r.w.peers = [m]; _ = await r.ask("update", ["action": "install", "on": "mini"], as: Rig.app)
            #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.result == want }, "\(want)"); #expect(try await rows(r.ask("update", ["action": "status"])).first?.reason == why)
        }
        #expect(!h.did.contains { $0.hasPrefix("download") })
    }
    @Test func anAgentNeedsTheOtherMacsYesToo() async throws {
        let h = FakeHands(), r = try await rig(h, build: "202612280000"); defer { r.done() }; try await r.ctx.config.update { $0.updates = .init(agents: true) }
        r.w.peers = [far("202612270000")]; #expect(try await rows(r.ask("update", ["action": "install", "on": "mini"])).first?.reason == .agentsOff)
        r.w.peers = [far("202612270000", agents: true, busy: [.init(.hold)])]; _ = await r.ask("update", ["action": "install", "on": "mini"]); #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .hold }); #expect(!h.did.contains { $0.hasPrefix("send") })
        r.w.peers = [far("202612270000", agents: true)]; await r.server.router.updateBeat(); #expect(try await soon { h.did.contains { $0.hasPrefix("send") } })
    }
    @Test func theNextHelperReadsHowItEnded() async throws {
        for (said, build, want, why) in [(line("updated"), "202612280000", UpdateResult.updated, UpdateReason?.none), (line("restored", reason: "no_answer"), "202612270000", .putBack, .noAnswer), (line("unchanged", reason: "busy"), "202612270000", .waiting, .busy), (line("updated"), "202612270000", .unfinished, .noAnswer), (line("updated"), "202612290000", .current, nil), (line("restored", reason: "no_answer"), "202612280000", .unfinished, .other), (line("unchanged", reason: "signature"), "202612270000", .refused, .signature)] {
            let h = FakeHands(); let r = try await rig(h); defer { r.done() }; _ = await r.ask("update", ["action": "install"], as: Rig.app); #expect(try await soon { h.did.contains("change true") })
            let u = await after(r, h, build: build); #expect(await u.settle("pro") == nil); try Data(said.utf8).write(to: u.log); let m = try #require(await u.settle("pro")); #expect(m.result == want && m.reason == why, "\(m)"); #expect(await u.state.putBack == (want == .putBack ? ["202612280000"] : []))
        }
    }
    @Test func byItselfOnlyWhenChosenAndNeverAVersionThatWasPutBack() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; await r.server.router.updateBeat(); #expect(h.did == ["feed"]); #expect(await r.hub.me().update?.isBehind == true)
        #expect(await r.ask("setup-set", ["values": .object(["updates.auto": true])], as: Rig.app).error == nil); await r.server.router.updateBeat(); #expect(h.did.last == "change true")
        let u = r.server.router.updates; try Data(line("restored", reason: "no_answer").utf8).write(to: u.log); let n = h.did.count; await r.server.router.updateBeat(); await r.server.router.updateBeat(); #expect(await u.state.job?.macs.first?.result == .putBack); #expect(h.did.count == n)
        #expect(await r.ask("setup-set", ["values": .object(["updates.check": false])], as: Rig.app).error == nil); await r.server.router.updateBeat(Date().addingTimeInterval(200_000)); #expect(h.did.count == n)
    }
    /// The installer on this Mac wrote the version down, whoever had sent it.
    @Test func aVersionAnotherMacSentAndThatDidNotStartIsNotTriedAgain() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; #expect(await r.ask("setup-set", ["values": .object(["updates.auto": true])], as: Rig.app).error == nil)
        let u = r.server.router.updates, f = u.log.deletingLastPathComponent(); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true); try Data("202612010000\n202612280000\n".utf8).write(to: f.appending(path: "put-back"))
        await r.server.router.updateBeat(); #expect(h.did == ["feed"])
        // The next version is another matter, and so is a person's own click.
        #expect(await r.ask("update", ["action": "install"], as: Rig.app).error == nil); #expect(try await soon { h.did.last == "change true" })
    }
    /// An agent asked for the mini and waits. The owner puts the version in here: that is no yes for the mini.
    @Test func aClickForOneMacAllowsNoOther() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; r.w.peers = [far("202612270000", agents: true)]
        try await r.ctx.config.update { c in for n in c.peers.indices where c.peers[n].id == "mini" { c.peers[n].uuid = "11111111-2222" } }
        let a = await r.ask("update", ["action": "install", "on": "mini"]); #expect(try rows(a).map(\.reason) == [.owner]); let id = try #require(a.data?["id"]?.string)
        let mine = await r.ask("update", ["action": "install"], as: Rig.app); #expect(mine.error == nil && mine.data?["waits_for_owner"] == false, "\(mine)")
        #expect(try await soon { h.did.contains("change true") }); #expect(!h.did.contains { $0.hasPrefix("send") }, "\(h.did)")
        #expect(try await rows(r.ask("update", ["action": "status"])).first { $0.id == "mini" }?.reason == .owner)
        // An agent adds nothing to what is under way, and the owner's own yes sends it, to the Mac it was meant for.
        #expect(await r.ask("update", ["action": "install", "on": "mini"]).error?.code == .notMet)
        #expect(await r.ask("update", ["action": "install", "ask": .string(id)], as: Rig.app).error == nil); #expect(try await soon { h.did.contains("send Mac Agent Helper.app mini true 11111111-2222") }, "\(h.did)")
    }
    /// A helper with a folder of its own, like the one in these tests, has no installer: the real one knows only the real places.
    @Test func aHelperWithItsOwnFolderInstallsNothing() async throws {
        try #require(RealUpdateHands.isApart)
        let nowhere = URL(fileURLWithPath: "/nonexistent/Mac Agent Helper.app"), hands = RealUpdateHands()
        #expect(throws: UpdateTrouble(.other)) { try hands.change(to: nowhere, strict: true, log: nowhere) }
        #expect(await hands.send(nowhere, ["mini"], id: nil, strict: true) == .init(result: .refused, reason: .other))
        #expect(InstallerRun.environment(["AGENTHELPER_HOME": "/x", "HOME": "/y", "CLAUDECODE": "1"]) == ["HOME=/y", "AGENTHELPER_HOME=/x", "PATH=/usr/bin:/bin:/usr/sbin:/sbin"])
        #expect(RealUpdateHands.words(["a", "b"], id: "ID-1", strict: true) == ["a", "auto", "--json", "--also", "b", "--id", "ID-1", "--after-holds", "--released"])
    }
    @Test func onlyThisMacsAppMayHandOverToSparkle() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let ready: Args = ["action": "ready"], begun: Args = ["action": "begun", "build": "202612280000", "signature": "c2ln"]
        let undo: Args = ["action": "begun", "undo": true], terminal = PeerInfo(pid: 80, hasTerminal: true)
        // An upgraded Mac starts at today. Once changed, that level cannot be selected again.
        let levels: [AgentAccess] = [.today] + AgentAccess.allCases.filter { $0 != .today }
        for level in levels {
            if level != .today {
                let a = await r.ask("setup-set", ["values": .object(["access.level": .string(level.rawValue)])], as: Rig.app)
                try #require(a.error == nil)
            }
            let actual = try await r.hub.setupStore.access()
            try #require(actual == level)
            for args in [ready, begun, undo] {
                #expect(await r.ask("update", args).error?.code == .ownerOnly)
            }
        }
        for args in [ready, begun, undo] {
            var owner = args, remote = args
            owner["owner"] = true; remote["on"] = "mini"
            #expect(await r.ask("update", owner, as: terminal).error?.code == .ownerOnly)
            #expect(await r.ask("update", args, as: Rig.far, via: "mini").error?.code == .ownerOnly)
            #expect(await r.ask("update", args, as: PeerInfo(pid: 90, isApp: true, overSSH: true)).error?.code == .ownerOnly)
            #expect(await r.ask("update", remote, as: Rig.app).error?.code == .ownerOnly)
            let claim = Request(verb: "update", args: args, caller: Caller(agent: "owner", pid: 60, proof: "owner", isApp: true))
            #expect(await r.server.router.answer(claim, peer: Rig.agent).error?.code == .ownerOnly)
        }
        #expect(h.did.isEmpty)
        for args in [ready, begun, undo] { #expect(await r.ask("update", args, as: Rig.app).error == nil) }
        #expect(h.did == ["feed", "download 202612280000", "check", "keep"])
    }
    @Test func aFailedRefreshCannotPrepareAnEarlierOffer() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let u = r.server.router.updates
        try #require(await u.check(Date().addingTimeInterval(-60)) == nil)
        h.offline = true
        let a = await r.ask("update", ["action": "ready"], as: Rig.app)
        #expect(a.error?.code == .peerDown && a.error?.fix == "offline")
        #expect(await u.newer != nil)
        #expect(h.did == ["feed", "feed"])
        #expect(!FileManager.default.fileExists(atPath: u.was.path))
    }
    @Test func aRefreshThatCannotBeSavedAlsoStopsPreparation() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let u = r.server.router.updates
        try #require(await u.check(Date().addingTimeInterval(-60)) == nil)
        h.newest = "202612290000"
        await WholeFile.$breaks.withValue(.rename) {
            await #expect(throws: UpdateTrouble(.other)) { try await u.prepare() }
        }
        #expect(h.did == ["feed", "feed"])
    }
    @Test func overlappingReadyRequestsKeepOneRollbackCopy() async throws {
        let h = FakeHands(), gate = Turns(0)
        h.afterCopy = { _ in await gate.enter() }
        let r = try await rig(h); defer { gate.leave(); gate.leave(); r.done() }
        let router = r.server.router, args: Args = ["action": "ready"]
        let request = Request(verb: "update", args: args, caller: Caller(agent: "owner", pid: 60))
        let first = Task { await router.answer(request, peer: Rig.app) }
        try #require(try await soon { h.did.contains("keep") })
        // A second id reaches the handover while the first is inside the copy. The short deadline leaves both running.
        let retry = await r.ask("update", ["action": "ready", "timeout_s": 1], id: "r_retry", as: Rig.app)
        #expect(retry.error?.code == .unconfirmed)
        gate.leave(); gate.leave()
        let answer = await first.value
        #expect(answer.error == nil)
        #expect(try await soon { await r.ask("update", args, id: "r_retry", as: Rig.app).data?["build"] == "202612280000" })
        #expect(h.did == ["feed", "download 202612280000", "check", "keep"])
        #expect(RealUpdateHands.directory(router.updates.was))
    }
    @Test func aMissingReplacementLeavesTheLastRollbackCopyIntact() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let args: Args = ["action": "ready"], was = r.server.router.updates.was
        try #require(await r.ask("update", args, as: Rig.app).error == nil)
        let mark = was.appending(path: "marker")
        try Data([42]).write(to: mark)
        h.afterCopy = { try FileManager.default.removeItem(at: $0) }
        #expect(await r.ask("update", args, as: Rig.app).error != nil)
        #expect(try Data(contentsOf: mark) == Data([42]))
        h.afterCopy = nil
        #expect(await r.ask("update", args, as: Rig.app).error == nil)
        #expect(RealUpdateHands.directory(was) && !FileManager.default.fileExists(atPath: mark.path))
    }
    @Test func beforeSparkleTheSameFileIsCheckedAndTheOldAppKept() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; #expect(await r.ask("update", ["action": "ready"]).error?.code == .ownerOnly); let a = await r.ask("update", ["action": "ready"], as: Rig.app)
        #expect(a.error == nil && a.data?["build"] == "202612280000" && a.data?["signature"] == "c2ln"); #expect(h.did == ["feed", "download 202612280000", "check", "keep"]); #expect(FileManager.default.fileExists(atPath: r.server.router.updates.was.path))
        h.bad = .team; #expect(await r.ask("update", ["action": "ready"], as: Rig.app).error?.fix == "team")
    }
    @Test func sparkleBeginsOnlyWithTheVersionThatWasChecked() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; let good: Args = ["action": "begun", "build": "202612280000", "signature": "c2ln"]
        #expect(await r.ask("update", good, as: Rig.app).error?.code == .notMet); _ = await r.ask("update", ["action": "ready"], as: Rig.app); #expect(await r.ask("update", good).error?.code == .ownerOnly)
        #expect(await r.ask("update", good.merging(["signature": "eA=="]) { $1 }, as: Rig.app).error?.code == .notMet)
        #expect(await r.hub.begin("sync")); let busy = await r.ask("update", good, as: Rig.app); #expect(busy.error?.fix == "syncing" && busy.error?.retry == "safe"); await r.hub.note("sync", nil)
        #expect(await r.ask("update", good, as: Rig.app).error == nil); #expect(try await rows(r.ask("update", ["action": "status"])).map(\.reason) == [.switching]); #expect(!h.did.contains("change true"))
        #expect(await r.ask("update", ["action": "begun", "undo": true], as: Rig.app).error == nil); #expect(try await rows(r.ask("update", ["action": "status"])).map(\.result) == [.refused])
    }
    @Test func permissionWithdrawnDuringDownloadStopsAgentInstall() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let config = r.ctx.config
        try await config.update { $0.updates = .init(agents: true) }
        h.duringCheck = { _ = try await config.update { $0.updates = .init(agents: false) } }
        _ = await r.ask("update", ["action": "install"])
        #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .owner })
        #expect(h.did.contains("check") && !h.did.contains("change true"))
    }
    @Test func permissionWithdrawnDuringDownloadStopsAutomaticInstall() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let config = r.ctx.config
        try await config.update { $0.updates = .init(auto: true, agents: true) }
        h.duringCheck = { _ = try await config.update { $0.updates?.auto = false } }
        await r.server.router.updateBeat()
        #expect(try await rows(r.ask("update", ["action": "status"])).first?.reason == .owner)
        #expect(h.did.contains("check") && !h.did.contains("change true"))
    }
    @Test func permissionWithdrawnDuringDownloadStopsSendingToPeer() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let config = r.ctx.config
        r.w.peers = [far("202612270000", agents: true)]
        try await config.update { $0.updates = .init(agents: true) }
        h.duringCheck = { _ = try await config.update { $0.updates?.agents = false } }
        _ = await r.ask("update", ["action": "install", "on": "mini"])
        #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .owner })
        #expect(h.did.contains("check") && !h.did.contains { $0.hasPrefix("send") })
    }
    @Test func whatIsTakenBackOrNoLongerAllowedDoesNotGoOn() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }; try await r.ctx.config.update { $0.updates = .init(agents: true) }; _ = await r.hub.begin("backup")
        _ = await r.ask("update", ["action": "install"]); #expect(try await soon { try await rows(r.ask("update", ["action": "status"])).first?.reason == .saving })
        try await r.ctx.config.update { $0.updates = .init(agents: false) }; await r.hub.note("backup", nil); #expect(try await soon { await r.server.router.updateBeat(); return try await rows(r.ask("update", ["action": "status"])).first?.reason == .owner }); #expect(!h.did.contains("change true"))
        #expect(await r.ask("update", ["action": "stop"]).error == nil); await r.server.router.updateBeat(); #expect(try await rows(r.ask("update", ["action": "status"])).first?.result == .refused); #expect(!h.did.contains("change true"))
    }
    @Test func terminalCannotReuseASavedAppReply() async throws {
        let h = FakeHands(), r = try await rig(h); defer { r.done() }
        let actions: [Args] = [["action": "ready"], ["action": "begun", "build": "202612280000", "signature": "c2ln"], ["action": "begun", "undo": true]]
        for args in actions {
            let id = Request.newID()
            try #require(await r.ask("update", args, id: id, as: Rig.app).error == nil)
            var terminal = args; terminal["owner"] = true
            #expect(await r.ask("update", terminal, id: id, as: PeerInfo(pid: 80, hasTerminal: true)).error?.code == .ownerOnly)
            #expect(await r.ask("update", args, id: id, as: Rig.app).error == nil)
        }
        #expect(h.did == ["feed", "download 202612280000", "check", "keep"])
    }
    @Test func theInstallersLinesAreRead() {
        #expect(InstallerEnd.read(line("restored", reason: "space")) == .init(result: .refused, reason: .space))      // not the fault of that version
        #expect(InstallerEnd.read("") == nil); #expect(InstallerEnd.read("rubbish\n{}") == nil); #expect(InstallerEnd.read(line("same")) == .init(result: .current, reason: nil)); #expect(InstallerEnd.read(line("unchanged", reason: "newer")) == .init(result: .refused, reason: .lower)); #expect(InstallerEnd.read(line("unchanged", reason: "unreachable")) == .init(result: .away, reason: nil)); #expect(InstallerEnd.read(line("waiting", reason: "login_items")) == .init(result: .unfinished, reason: .loginItems))
    }
}
