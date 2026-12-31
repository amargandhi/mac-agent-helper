import Darwin
import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct SteadyStatePublicationPerfTests {
    private func box(_ body: (URL) async throws -> Void) async throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "steady-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
            try? FileManager.default.removeItem(at: d)
        }
        try await body(d.appending(path: "facts.json"))
    }

    private func readFleet(_ url: URL) throws -> FleetSnapshot {
        try Wire.decoder().decode(FleetSnapshot.self, from: Data(contentsOf: url))
    }

    private actor StubMailbox: MailboxService {
        var seen: [String: MailSeen] = [:]
        func report() async -> MailboxReport { MailboxReport(on: false, state: .off, everyMac: false, wrote: nil, macs: []) }
        func set(on: Bool, everyMac: Bool) async throws {}
        func newKey() async throws {}
        func beat(_ note: MailNote, _ glance: Glance, live: Set<String>) async -> Bool { false }
        func leaving(_ note: MailNote) async {}
        func notes() async -> [String: MailSeen] { seen }
        func heard(_ word: [String: JSONValue]) async throws -> JSONValue { .object([:]) }
    }

    @Test func restingBeatsSkipFactsLookAndFactsWordConstruction() async throws {
        try await box { url in
            let t = ContinuousClock.now, wall = Date(timeIntervalSince1970: 1_800_000_000)
            for i in 0..<5 {
                let delta = Double(i) * Beat.rest
                let f = FactsFileTests.later(i, wall.addingTimeInterval(delta))
                #expect(await Scheduler.writeFacts(f, to: url, now: t + .seconds(delta), wall: wall.addingTimeInterval(delta)))
                #expect(try Data(contentsOf: url) == Wire.encoder().encode(f))
                #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
            }
            #expect(await FactsMark.shared.looksBuilt[url] == nil, "due resting beats must not build FactsLook")
            #expect(await FactsMark.shared.wordsBuilt[url] == nil, "due resting beats must not build FactsWord")
            #expect(await FactsMark.shared.reused(url) > 0)
            let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            #expect(files == ["facts.json"])

            // Waking up to a young beat lazily builds FactsLook and suppresses a no-news write.
            let beforeWorked = await FactsMark.shared.workedOut[url] ?? 0
            let youngAt = Double(4) * Beat.rest + 15
            #expect(await !Scheduler.writeFacts(FactsFileTests.later(5, wall.addingTimeInterval(youngAt)), to: url, now: t + .seconds(youngAt), wall: wall.addingTimeInterval(youngAt)))
            #expect(await FactsMark.shared.workedOut[url] == beforeWorked)
            #expect((await FactsMark.shared.looksBuilt[url] ?? 0) == 2)

            // A real change on the next young beat still writes immediately.
            var changed = FactsFileTests.later(6, wall.addingTimeInterval(youngAt + 15))
            changed.macs[0].agents[0].busy = false
            #expect(await Scheduler.writeFacts(changed, to: url, now: t + .seconds(youngAt + 15), wall: wall.addingTimeInterval(youngAt + 15)))
            #expect(try readFleet(url).macs[0].agents[0].busy == false)
        }
    }

    @Test func storeBytesAndFilesGrowthStaysInFactsLookWithoutEncoding() async throws {
        try await box { url in
            let t = ContinuousClock.now, wall = Date(timeIntervalSince1970: 1_800_000_000)
            var base = FactsFileTests.fleet(wall)
            #expect(await Scheduler.writeFacts(base, to: url, now: t, wall: wall))
            #expect(await FactsMark.shared.workedOut[url] == 1)

            // Growing chat store byte/file counts wait up to a minute without triggering clean/encode/FactsWord.
            for step in 1...2 {
                var f = FactsFileTests.fleet(wall.addingTimeInterval(Double(step) * 15))
                f.macs[0].storage!.stores[0].bytes += Int64(step) * 50_000_000
                f.macs[0].storage!.stores[0].files += step * 12
                #expect(FactsLook(base).covers(FactsLook(f)))
                let before = try FactsWord(base, Wire.encoder().encode(base))
                let after = try FactsWord(f, Wire.encoder().encode(f))
                #expect(before.covers(after))
                #expect(await !Scheduler.writeFacts(f, to: url, now: t + .seconds(Double(step) * 15), wall: wall.addingTimeInterval(Double(step) * 15)))
            }
            #expect(await FactsMark.shared.workedOut[url] == 1)
            #expect(await FactsMark.shared.wordsBuilt[url] == nil)

            // Meaningful store metadata changes still publish immediately on the next beat.
            var uncounted = FactsFileTests.fleet(wall.addingTimeInterval(20))
            uncounted.macs[0].storage!.stores[0].sizeKnown = false
            #expect(await Scheduler.writeFacts(uncounted, to: url, now: t + .seconds(20), wall: wall.addingTimeInterval(20)))
            let sizeKnown = try readFleet(url).macs[0].storage?.stores.first?.sizeKnown
            #expect(sizeKnown == false)

            var attention = uncounted
            attention.macs[0].takenAt = wall.addingTimeInterval(25)
            attention.macs[0].storage!.stores[0].phase = .needsAttention
            #expect(await Scheduler.writeFacts(attention, to: url, now: t + .seconds(25), wall: wall.addingTimeInterval(25)))
            let phase = try readFleet(url).macs[0].storage?.stores.first?.phase
            #expect(phase == .needsAttention)

            var countedAt = attention
            countedAt.macs[0].takenAt = wall.addingTimeInterval(30)
            countedAt.macs[0].storage!.stores[0].countedAt = wall.addingTimeInterval(30)
            #expect(await Scheduler.writeFacts(countedAt, to: url, now: t + .seconds(30), wall: wall.addingTimeInterval(30)))
            let savedCountedAt = try readFleet(url).macs[0].storage?.stores.first?.countedAt
            #expect(savedCountedAt == wall.addingTimeInterval(30))
            base = countedAt
            #expect(base.macs[0].storage?.stores.first?.phase == .needsAttention)
        }
    }

    @Test func redactedOnlyChangeSkipsRewriteAndPreservesPrivacy() async throws {
        try await box { url in
            let t = ContinuousClock.now, wall = Date(timeIntervalSince1970: 1_800_000_000)
            let first = FactsFileTests.fleet(wall)
            #expect(await Scheduler.writeFacts(first, to: url, now: t, wall: wall, clean: Hub.forAnyReader))
            let firstBytes = try Data(contentsOf: url)

            // Only redacted fields change: FactsLook misses, clean strips them, identical bytes skip FactsWord and disk write.
            var noisy = first
            noisy.accounts[0].email = "secret@example.invalid"
            noisy.macs[0].accounts[0].email = "secret@example.invalid"
            noisy.macs[0].drives[0].purpose = "private-drive-note"
            noisy.events.insert(EventItem(id: "e_owner", at: wall.addingTimeInterval(10), mac: "pro", kind: "owner", text: "Owner's words: secret@example.invalid"), at: 0)
            #expect(await !Scheduler.writeFacts(noisy, to: url, now: t + .seconds(15), wall: wall.addingTimeInterval(15), clean: Hub.forAnyReader))
            #expect(await FactsMark.shared.wordsBuilt[url] == nil)
            #expect(try Data(contentsOf: url) == firstBytes)

            // A real plain event still writes, with secrets redacted and 0600 permissions preserved.
            var real = noisy
            real.macs[0].takenAt = wall.addingTimeInterval(20)
            real.events.insert(EventItem(id: "e_plain", at: wall.addingTimeInterval(20), mac: "pro", kind: "agent", text: "Codex started."), at: 0)
            #expect(await Scheduler.writeFacts(real, to: url, now: t + .seconds(20), wall: wall.addingTimeInterval(20), clean: Hub.forAnyReader))
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.contains("Codex started."))
            #expect(!text.contains("secret@example.invalid") && !text.contains("private-drive-note"))
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func failedYoungWriteRetriesCleanlyWithoutLeavingTempFiles() async throws {
        try await box { url in
            let fm = FileManager.default, folder = url.deletingLastPathComponent()
            let t = ContinuousClock.now, wall = Date(timeIntervalSince1970: 1_800_000_000)
            #expect(await Scheduler.writeFacts(FactsFileTests.fleet(wall), to: url, now: t, wall: wall))
            let original = try Data(contentsOf: url)

            var changed = FactsFileTests.fleet(wall.addingTimeInterval(15))
            changed.macs[0].agents[0].busy = false
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            #expect(await !Scheduler.writeFacts(changed, to: url, now: t + .seconds(15), wall: wall.addingTimeInterval(15)))
            #expect(try Data(contentsOf: url) == original)
            #expect(try fm.contentsOfDirectory(atPath: folder.path) == ["facts.json"])

            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            #expect(await Scheduler.writeFacts(changed, to: url, now: t + .seconds(20), wall: wall.addingTimeInterval(20)))
            #expect(try readFleet(url).macs[0].agents[0].busy == false)
            #expect(try fm.contentsOfDirectory(atPath: folder.path) == ["facts.json"])
        }
    }

    @Test func macPartsAndFleetPartsMatchWireEncoderAndReuseUnchangedSections() throws {
        let wall = Date(timeIntervalSince1970: 1_800_000_000)
        var macParts = MacParts()
        var m = FactsFileTests.fleet(wall).macs[0]
        m.tools = (0..<20).map { ToolVersion(id: "tool-\($0)", title: "Tool \($0)", version: "1.0.\($0)", build: nil, kind: .command, selected: nil) }

        let first = try macParts.bytes(m)
        #expect(first == (try Wire.encoder().encode(m)))
        let repeatSame = try macParts.bytesWithRevision(m)
        #expect(repeatSame.data == first && macParts.written == 0 && repeatSame.hashed)
        let repeatCached = try macParts.bytesWithRevision(m)
        #expect(repeatCached.data == first && repeatCached.rev == repeatSame.rev && !repeatCached.hashed)

        m.takenAt = wall.addingTimeInterval(60)
        m.host!.cpuPercent += 7
        let next = try macParts.bytesWithRevision(m)
        let wholeNext = try Wire.encoder().encode(m)
        #expect(next.data == wholeNext && next.rev == Revision.of(wholeNext) && next.hashed)
        #expect(macParts.written * 3 < next.data.count && macParts.reused * 2 > next.data.count)

        // Optional fields toggling nil <-> non-nil stay byte-for-byte identical to JSONEncoder.
        m.proxy = nil; #expect(try macParts.bytes(m) == Wire.encoder().encode(m))
        m.why = "Temporary issue"; #expect(try macParts.bytes(m) == Wire.encoder().encode(m))
        m.why = nil; #expect(try macParts.bytes(m) == Wire.encoder().encode(m))

        // FleetParts shares per-Mac cache across .plain and .pace variants and skips Revision.of on repeats.
        var fleetParts = FactsParts()
        var f = FactsFileTests.fleet(wall)
        var mini = m; mini.id = "mini"; mini.title = "Mini"
        var air = m; air.id = "air"; air.title = "Air"
        f.macs = [m, mini, air]

        let plain1 = try fleetParts.bytesWithRevision(f, variant: .plain)
        let wholePlain = try Wire.encoder().encode(f)
        #expect(plain1.data == wholePlain && plain1.rev == Revision.of(wholePlain))

        var paced = f
        paced.accounts[0].paces = [LimitPace(windowID: "5h", code: .onPace, at: wall)]
        let pace1 = try fleetParts.bytesWithRevision(paced, variant: .pace)
        let wholePaced = try Wire.encoder().encode(paced)
        #expect(pace1.data == wholePaced && pace1.rev == Revision.of(wholePaced))
        #expect(fleetParts.reused * 2 > pace1.data.count, "pace variant reuses cached Mac JSON")

        let pace2 = try fleetParts.bytesWithRevision(paced, variant: .pace)
        #expect(pace2.data == wholePaced && pace2.rev == pace1.rev && !pace2.hashed && fleetParts.written == 0)

        let plain2 = try fleetParts.bytesWithRevision(f, variant: .plain)
        #expect(plain2.data == wholePlain && plain2.rev == plain1.rev && !plain2.hashed && fleetParts.written == 0)
    }

    @Test func snapshotRPCRecurringMeAndFleetReuseCacheAndPreserveSemantics() async throws {
        let r = try await Rig(peer: Rig.app); defer { r.done() }
        r.w.tools = (0..<20).map { ToolVersion(id: "t\($0)", title: "Tool \($0)", version: "2.0.\($0)", build: nil, kind: .command, selected: nil) }
        r.w.accounts = [ChangesTests.account(42)]
        var mini = MacSnapshot(id: "mini", title: "Mini", takenAt: Date(), state: .live)
        mini.tools = r.w.tools
        r.w.peers = [mini]
        await r.fill(); await r.hub.refreshTools()

        // Peer incremental poll (scope: me, small: true, moved: true).
        let peer1 = await r.ask("snapshot", ["scope": "me", "small": true, "moved": true], as: Rig.far, via: "mini")
        let d1 = try #require(peer1.data)
        let unpacked1 = try #require(SameReply.unpack(d1, before: nil))
        let decoded1 = try Wire.decoder().decode(MacSnapshot.self, from: unpacked1.data)
        #expect(decoded1.id == "pro" && decoded1.tools?.count == 20)

        await r.hub.refreshHost()
        let peer2 = await r.ask("snapshot", ["scope": "me", "small": true, "moved": true, "have": .string(unpacked1.mark)], as: Rig.far, via: "mini")
        let d2 = try #require(peer2.data)
        let unpacked2 = try #require(SameReply.unpack(d2, before: (unpacked1.mark, unpacked1.data)))
        let decoded2 = try Wire.decoder().decode(MacSnapshot.self, from: unpacked2.data)
        #expect(decoded2.id == "pro" && decoded2.tools?.count == 20)
        #expect(await r.server.router.snapshots.meReused > 0)

        // Local scope: me with since (uses stampedMe + MacParts).
        func askJSON(_ args: [String: JSONValue]) async throws -> Answer {
            try Answer.read(SocketServer.line(await r.ask("snapshot", args, as: Rig.app)))
        }
        let meFirst = try #require(try await askJSON(["scope": "me", "since": "none"]).data)
        let meRev = try #require(meFirst["revision"]?.string)
        #expect(try await askJSON(["scope": "me", "since": .string(meRev)]).data == .object(["unchanged": true, "revision": .string(meRev)]))
        r.w.drives.append(World.drive("ssd", "SSD", .external, free: 50))
        await r.hub.refreshDrives()
        let meChanged = try #require(try await askJSON(["scope": "me", "since": .string(meRev)]).data)
        #expect(meChanged["unchanged"] == nil && meChanged["revision"]?.string != meRev)
        #expect(try Wire.decode(MacSnapshot.self, from: meChanged).drives.contains { $0.id == "ssd" })

        // Local scope: fleet with pace: true and pace: false.
        let fleetPaced = try #require(try await askJSON(["scope": "fleet", "since": "none", "pace": true]).data)
        let decodedPaced = try Wire.decode(FleetSnapshot.self, from: fleetPaced)
        #expect(decodedPaced.accounts.first?.paces != nil)
        #expect(decodedPaced.macs.allSatisfy { m in m.accounts.allSatisfy { $0.paces == nil && $0.cases == nil } })
        let fleetPlain = try #require(try await askJSON(["scope": "fleet", "since": "none"]).data)
        let decodedPlain = try Wire.decode(FleetSnapshot.self, from: fleetPlain)
        #expect(decodedPlain.accounts.first?.paces == nil)
        #expect(await r.server.router.snapshots.fleetReused > 0)
    }

    @Test func unchangedConfigStorageAndUnreadyMailDoNotWakeIconSignalWhileRealChangesDo() async throws {
        let mailbox = StubMailbox()
        let r = try await Rig(peer: Rig.app, mailbox: mailbox); defer { r.done() }
        // Before live readings arrive, beatMail with unchanged empty notes must not bump .peers.
        let peersBefore = r.hub.changes.stamp(.peers)
        await r.hub.beatMail()
        #expect(r.hub.changes.stamp(.peers) == peersBefore)

        await r.fill()
        let file = Paths.iconSignal(in: r.folder)
        let writer = IconSignalWriter(hub: r.hub, file: file, together: 60)
        writer.start(); defer { writer.stop() }
        #expect(try await soon { writer.looks == 1 && FileManager.default.fileExists(atPath: file.path) })
        let initialInode = inode(of: file)

        // Snapshot revision mark must still invalidate on refreshConfig and refreshStorage,
        // while IconSignalWriter stays asleep because no icon-relevant field changed.
        let rev = try #require(await r.ask("snapshot", ["scope": "fleet", "since": "none"], as: Rig.app).data?["revision"]?.string)
        #expect(await r.hub.isStill("fleet", rev))
        let iconStamp = r.hub.changes.stamp(Hub.iconParts)
        await r.hub.refreshConfig()
        #expect(await !r.hub.isStill("fleet", rev))
        #expect(r.hub.changes.stamp(Hub.iconParts) == iconStamp)

        let (_, s2, u2) = await r.hub.stamped(); await r.hub.keep("fleet", "k", stamp: s2, until: u2)
        await r.hub.refreshStorage()
        #expect(await !r.hub.isStill("fleet", "k"))
        #expect(r.hub.changes.stamp(Hub.iconParts) == iconStamp)
        try await Task.sleep(for: .milliseconds(150))
        #expect(writer.looks == 1 && writer.late == 0 && inode(of: file) == initialInode)

        // A real storage attention transition DOES wake IconSignalWriter and update the file atomically.
        r.w.stores = [StoreStatus(spec: StoreSpec(id: "codex-sessions", tool: .codex, title: "Codex", path: "/y"), phase: .needsAttention, rootID: nil, resolvedPath: "/y", bytes: 100, files: 1, keptOriginal: nil, progress: nil, health: .problem, message: "Check drive")]
        await r.hub.refreshStorage()
        #expect(try await soon { r.hub.beatEnd.isAwaited })
        r.hub.beatEnd.say()
        #expect(try await soon { readIcon(file)?.storage == true })
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

        // A real config peer change DOES bump .config and update the icon's Mac list.
        try await r.ctx.config.update { $0.peers.append(PeerSpec(id: "air", title: "Air", hosts: ["air"])) }
        await r.hub.refreshConfig()
        #expect(try await soon { r.hub.beatEnd.isAwaited })
        r.hub.beatEnd.say()
        #expect(try await soon { readIcon(file)?.macs.map(\.id) == ["pro", "mini", "air"] })

        // A snooze expiry (deadline wakeup, no iconParts stamp bump) updates immediately without waiting for beatEnd(60s).
        let beforeSnoozeLooks = writer.looks
        let item = try await r.hub.needs.raise(.init(text: "Check me", asker: .init(key: "s", isCertain: true, by: "claude", via: nil, claimed: false))).item
        _ = try await r.hub.needs.snooze(item.id, until: Date().addingTimeInterval(1.5))
        await r.hub.reloadNeeds()
        #expect(try await soon { r.hub.beatEnd.isAwaited })
        r.hub.beatEnd.say()
        #expect(try await soon { writer.looks >= beforeSnoozeLooks + 1 })
        #expect(readIcon(file)?.needs.isEmpty == true)
        let start = ContinuousClock.now
        #expect(try await soon { readIcon(file)?.needs == [item.id] })
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(writer.late == 0)
    }

    @Test func refreshSetupGlanceMatchesFullSetupPictureAndSkipsUnchangedBump() async throws {
        let r = try await Rig(peer: Rig.app); defer { r.done() }
        await r.fill()
        let saved = await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage", "history.on": false])], as: Rig.app)
        #expect(saved.error == nil)
        await r.server.router.refreshSetup()
        let glance = try #require(await r.hub.setup)

        // Compare against a SetupGlance computed from the full setupPicture().
        let full = try await r.server.router.setupPicture()
        let left = full.left, main = SetupFields.all.filter(\.main)
        var going = full.progress; going?.left = left.filter { $0.who == "person" }
        let mine = try await r.hub.setupStore.history(limit: 10, agentsSince: Date().addingTimeInterval(-7 * 86400))
        var expected = SetupGlance(access: full.access.rawValue, chosen: main.count - main.filter { full.by($0) == nil }.count, total: main.count, left: left, progress: going, agentChanges: mine, asked: full.asked.flatMap { $0.isOpen ? $0 : nil })
        expected.chats = full.chats[full.mac]; expected.done = full.config.setupDone
        #expect(glance == expected)

        // Repeated refreshSetup with no changes must not invalidate snapshot revision marks.
        let (_, stamp, until) = await r.hub.stamped()
        await r.hub.keep("fleet", "same", stamp: stamp, until: until)
        #expect(await r.hub.isStill("fleet", "same"))
        await r.server.router.refreshSetup()
        #expect(await r.hub.isStill("fleet", "same"))

        // Corrupted access.level still fails closed to .read and updates setup immediately.
        try await r.ctx.db.run("UPDATE setup_choice SET value='\"everything\"' WHERE field='access.level'")
        await r.server.router.refreshSetup()
        #expect(await r.hub.setup?.access == AgentAccess.read.rawValue)
        #expect(await !r.hub.isStill("fleet", "same"))
    }

    private func readIcon(_ file: URL) -> IconSignal? {
        (try? Data(contentsOf: file)).flatMap { try? Wire.decoder().decode(IconSignal.self, from: $0) }
    }
    private func inode(of file: URL) -> UInt64 {
        var s = stat(); return stat(file.path, &s) == 0 ? s.st_ino : 0
    }
}
