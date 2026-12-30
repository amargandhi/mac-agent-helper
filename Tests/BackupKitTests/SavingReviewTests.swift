import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Ways to lose a saved chat that the second review found, one test for each. Made-up homes only.
@Suite struct SavingReviewTests {
    let k = KeptTests()
    /// About 2.5 MB, so that it is a piece of its own, which later versions share.
    private var long: String { String(repeating: CopyRig.said("a line that is long enough to fill a piece of its own"), count: 13_000) }
    /// As zstd writes what it cannot make smaller. So this needs no other program.
    private func packed(_ d: Data) -> Data {
        var o = Data([0x28, 0xB5, 0x2F, 0xFD, 0xE0]); withUnsafeBytes(of: UInt64(d.count).littleEndian) { o.append(contentsOf: $0) }
        for start in stride(from: 0, to: d.count, by: 100_000) {
            let part = d.dropFirst(start).prefix(100_000), head = UInt32(part.count) << 3 | (start + part.count == d.count ? 1 : 0)
            o.append(contentsOf: [UInt8(head & 255), UInt8(head >> 8 & 255), UInt8(head >> 16)]); o.append(part)
        }
        return o
    }
    private func unpacked(_ u: URL) throws -> Data { let z = ZstdReader(try openReader(u)); var o = Data(); while let d = try z.read(upToCount: 1 << 20) { o.append(d) }; return o }
    private func texts(_ r: CopyRig, _ place: String = "ssd") async throws -> [String] {
        let at = place == "ssd" ? r.archive : k.second(r).appending(path: "history/pro")
        return try await r.copies(place).map { try r.text($0, at) }
    }
    private func clear(_ e: CopiesEngine, now: Bool = false, _ f: (inout ClearChoice) -> Void) async throws -> ClearedHistory {
        let c = k.choice(f); return try await e.clear(c, mark: try await e.clearPlan(c).mark, now: now)
    }

    /// Recovering an old database must not reinstate an earlier decision to save chats.
    private func chooseSavingAgain(_ db: Database, at now: Date) async throws {
        let settings = SetupStore(db)
        try #require(try await settings.choices()["history.on"] == false)
        let choice = SetupChange(id: "c_" + UUID().uuidString, at: now, by: "Owner", person: true,
                                 run: nil, what: "test", fields: [.init("history.on", before: false, after: true)])
        try await settings.save(choice, keep: ["history.on"])
        try #require(try await settings.choices()["history.on"] == true)
    }

    // MARK: 1. Shortened twice
    @Test func aChatThatWasShortenedTwiceKeepsBothWholeVersions() async throws {
        let r = try await CopyRig(); try await r.on(["history.keep_days": 1])
        let a = CopyRig.said("a"), b = a + CopyRig.said("b"), c = a + CopyRig.said("c")
        for t in [b, a, c, a] { try r.write(r.chat, t); #expect(await r.engine().run("asked").problems.isEmpty); r.clock += 60 }
        for _ in 0..<4 { r.clock += 2 * 86400; _ = await r.engine().run("asked"); _ = try? await r.engine().deleteExpired() }
        let kept = try await texts(r)
        #expect(kept.contains(b)); #expect(kept.contains(c))
        // The list on the drive says the same as this Mac's own.
        #expect(try CopyRun.onDrive(CopyFolder(url: r.archive).open(create: false), "pro").copies.count == kept.count)
    }

    // MARK: 2. A piece that a cleared version shares with one that expires
    @Test func whatExpiresLeavesWhatIsRecentlyDeleted() async throws {
        let r = try await CopyRig(), id = UUID().uuidString.lowercased(), p = ".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-\(id).jsonl"
        try await r.on(["history.keep_days": 1]); let e = r.engine(), more = String(CopyRig.codex(id, "more").split(separator: "\n")[1]) + "\n"
        let first = CopyRig.codex(id, "hello") + String(repeating: more, count: 15_000)
        try r.write(p, first); #expect(quiet(await e.run("asked"))); r.clock += 60
        try r.append(p, more); #expect(quiet(await e.run("asked"))); r.clock += 60
        let (v1, v2) = (try #require(try await r.copies().first), try #require(try await r.copies().last))
        try #require(Set(v1.pieces.map(\.part.name)).intersection(v2.pieces.map(\.part.name)).isEmpty == false)
        let cleared = try await clear(e) { $0.what = [.older] }; #expect(try await r.copies().map(\.id) == [v2.id])
        // Codex packs the chat: the pieces are all new ones.
        try r.append(p, more); let u = r.home.appending(path: p)
        try packed(try Data(contentsOf: u)).write(to: u.appendingPathExtension("zst")); try FileManager.default.removeItem(at: u)
        for _ in 0..<4 { _ = await e.run("asked"); r.clock += 2 * 86400 }
        try #require(try await !r.copies().contains { $0.id == v2.id })
        #expect(try await e.putBack(cleared.id).state == "restored")
        #expect(try await texts(r).contains(first)); #expect(await e.cleared().isEmpty)
    }
    @Test func aSharedPieceGoesWithTheLastThatNeedsIt() async throws {
        let r = try await CopyRig(), id = UUID().uuidString.lowercased(), p = ".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-\(id).jsonl"
        try await r.on(["history.keep_days": 1]); let e = r.engine(), more = String(CopyRig.codex(id, "more").split(separator: "\n")[1]) + "\n"
        try r.write(p, CopyRig.codex(id, "hello") + String(repeating: more, count: 15_000)); _ = await e.run("asked"); r.clock += 60; let v1 = try #require(try await r.copies().first)
        try r.append(p, more); _ = await e.run("asked"); r.clock += 60; let cleared = try await clear(e) { $0.what = [.older] }
        try r.append(p, more); let u = r.home.appending(path: p)
        try packed(try Data(contentsOf: u)).write(to: u.appendingPathExtension("zst")); try FileManager.default.removeItem(at: u)
        for _ in 0..<4 { _ = await e.run("asked"); r.clock += 2 * 86400 }
        _ = try await e.deleteNow(cleared.id); #expect(await e.cleared().isEmpty)
        let all = FileManager.default.enumerator(atPath: r.place.path)?.allObjects as? [String] ?? []
        for n in v1.pieces.map(\.part.name) { #expect(!all.contains { $0.hasSuffix(n) }) }
        #expect(try await texts(r).count == 1)
    }

    /// The database is from before a clear was put back. Deleting that clear must not take what the lists on the drive have again.
    @Test func aRepairThatForgotWhatWasPutBackLeavesItsPieces() async throws {
        let r = try await CopyRig(); try await r.on(); let e = r.engine(); try r.write(r.chat, long); _ = await e.run("asked"); r.clock += 60
        let c = try await clear(e) { $0.everything = true; $0.lastOnes = true }; try #require(c.state == "held")
        let dir = r.base.appending(path: "repaired"), url = dir.appending(path: "test.sqlite"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try DatabaseCare.backUp(r.base.appending(path: "test.sqlite"), settings: nil); try FileManager.default.copyItem(at: r.base.appending(path: "test.sqlite.backup"), to: dir.appending(path: "test.sqlite.backup"))
        #expect(try await e.putBack(c.id).state == "restored"); let parts = Set(k.tree(r.archive.appending(path: "parts")).keys); try #require(!parts.isEmpty)
        try #require(try DatabaseCare.healIfNeeded(url) != nil); let db = try Database(path: url.path)
        let after = CopiesEngine(context: HelperContext(config: r.config, db: db), home: r.home, base: r.base, now: { r.clock }, writer: r.writer, isBusy: { false }, removes: true, answers: r.answers)
        try #require(await after.cleared().map(\.id) == [c.id]); _ = try await after.deleteNow(c.id); #expect(await after.cleared().isEmpty)
        #expect(Set(k.tree(r.archive.appending(path: "parts")).keys) == parts)
        try await chooseSavingAgain(db, at: r.clock)
        r.clock += 60; #expect(quiet(await after.run("asked")))
        #expect(try await CopyLedger(db: db).all(place: "ssd", mac: "pro").map { try r.text($0) } == [long])
    }

    // MARK: 3. Moving to a place where the same version was cleared
    @Test func movingBackBringsWhatWasClearedThere() async throws {
        let r = try await k.rig("light"), e = r.engine(); _ = await e.run("asked"); let had = try await texts(r).sorted()
        try await r.choose(["history.place": "hdd"]); r.clock += 60; try #require(await e.run("asked").place?.id == "hdd")
        _ = try await clear(e, now: true) { $0.place = "ssd"; $0.everything = true; $0.lastOnes = true }; try #require(try await r.copies("ssd").isEmpty)
        try await r.choose(["history.place": "ssd"]); r.clock += 60; let st = await e.run("asked"); #expect(quiet(st) && st.place?.id == "ssd" && st.move == nil)
        for _ in 0..<2 { r.clock += 60; #expect(quiet(await e.run("asked"))); #expect(try await texts(r).sorted() == had) }
        #expect(try await texts(r, "hdd").sorted() == had)
    }

    // MARK: 4. A repaired database
    @Test func aRepairedDatabaseDoesNotTakeAnOldVersionForTheNewest() async throws {
        let r = try await CopyRig(); try await r.on(); let one = CopyRig.said("one"), two = one + CopyRig.said("two")
        try r.write(r.chat, one); #expect(quiet(await r.engine().run("asked"))); let old = try #require(try await r.copies().first?.id)
        try DatabaseCare.backUp(r.base.appending(path: "test.sqlite"), settings: nil)
        r.clock += 60; try r.write(r.chat, two); #expect(quiet(await r.engine().run("asked")))
        // The database is lost, and yesterday's copy of it is all there is.
        let dir = r.base.appending(path: "repaired"), url = dir.appending(path: "test.sqlite"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: r.base.appending(path: "test.sqlite.backup"), to: dir.appending(path: "test.sqlite.backup")); try #require(try DatabaseCare.healIfNeeded(url) != nil)
        let db = try Database(path: url.path), e = CopiesEngine(context: HelperContext(config: r.config, db: db), home: r.home, base: r.base, now: { r.clock }, writer: r.writer, isBusy: { false }, removes: true, answers: r.answers)
        func said(_ id: String, _ out: String) async throws -> String { let u = try await e.restore(id, to: r.top.appending(path: out)), n = try #require(try FileManager.default.contentsOfDirectory(atPath: u.path).first { $0 != "Chat.md" }); return try String(contentsOf: u.appending(path: n), encoding: .utf8) }
        #expect(try await said("s1", "newest") == two); #expect(try await said(old, "dated") == one)
        // While the drive is away nobody can say which is the newest.
        let away = r.top.appending(path: "gone"); try FileManager.default.moveItem(at: r.place, to: away)
        await #expect(throws: Failure.self) { try await e.restore("s1", to: r.top.appending(path: "away")) }
        try FileManager.default.moveItem(at: away, to: r.place)
        try await chooseSavingAgain(db, at: r.clock)
        r.clock += 60; #expect(quiet(await e.run("asked"))); #expect(try await said("s1", "after") == two)
        #expect(try await !CopyLedger(db: db).isUnsure("ssd"))
    }

    // MARK: 5. A line that is too long to look through
    @Test func aLineThatIsTooLongLeavesWhatWasSavedOnTheList() async throws {
        let r = try await k.rig("core"), e = r.engine(), p = "claude/projects/-work-film/s1.jsonl", whole = k.result; _ = await e.run("asked")
        let ledger = OriginalsLedger(db: r.db, place: "ssd", mac: "pro", level: .core), u = r.place.appending(path: "core/pro/" + p)
        let was = try #require(try await ledger.files()[p]); try #require(was.left == nil && was.dst > 0); let bytes = try #require(k.bytes(u))
        try r.append(r.chat, CopyRig.said(String(repeating: "x", count: 65 << 20)))
        for _ in 0..<2 { r.clock += 60; _ = await e.run("asked"); let now = try #require(try await ledger.files()[p])
            #expect(now.left == nil && now.dst == was.dst && now.dstSum == was.dstSum && now.refusedWhy == "too_big"); #expect(k.bytes(u) == bytes) }
        let st = await e.status(); #expect(st.originals?.tools.first { $0.id == "claude" }?.left["too_big"] == 1); #expect(st.leftOut.contains { $0.why == "too_big" && $0.count == 1 })
        // It is saved again as soon as it can be.
        try r.write(r.chat, whole + CopyRig.said("on")); r.clock += 60; _ = await e.run("asked"); let after = try #require(try await ledger.files()[p])
        #expect(after.left == nil && after.refused == nil); #expect(String(decoding: k.bytes(u) ?? Data(), as: UTF8.self).contains("on"))
    }

    /// A few pictures sent at once make one line of more than ten million letters. The third real run left 34 of the longest chats out for that.
    @Test(arguments: [false, true]) func aChatWithSeveralPicturesInOneLineIsSavedWhole(_ isPacked: Bool) async throws {
        let r = try await k.rig("core"), e = r.engine(), shot = String(repeating: "iVBORw0KGgoAAAA+/", count: 400_000), key = CopyRig.secrets[0]
        let line = #"{"type":"user","sessionId":"s1","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(shot)"}},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(shot)"}},{"type":"text","text":"both pictures \#(key) after"}]}}"# + "\n"
        #expect(line.utf8.count > 13_000_000); let all = CopyRig.said("before") + line + CopyRig.said("behind"); var path = r.chat
        if isPacked { guard let tool = MaskedZstd.tool else { return }; path = ".codex/sessions/2026/12/20/rollout-2026-12-20T10-00-00-0a.jsonl.zst"; let plain = try r.write("plain.jsonl", all), to = r.home.appending(path: path); try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true); let p = try Process.run(URL(fileURLWithPath: tool), arguments: ["-q", plain.path, "-o", to.path]); p.waitUntilExit(); try #require(p.terminationStatus == 0) } else { try r.write(path, all) }
        // Noted as left out by the version before this one, so it has to be tried again although nothing changed.
        _ = await e.run("asked"); let name = isPacked ? "codex/" + path.dropFirst(7) : "claude/" + path.dropFirst(8)
        try await r.db.run("UPDATE originals_file SET record=json_set(json_remove(record,'$.packedRule'),'$.left','opaque') WHERE path=?", [.text(name)]); try? FileManager.default.removeItem(at: r.place.appending(path: "core/pro/" + name)); r.clock += 60; _ = await e.run("asked")
        let u = r.place.appending(path: "core/pro/" + name), d = isPacked ? try unpacked(u) : try #require(k.bytes(u)), s = String(decoding: d, as: UTF8.self), lines = s.split(separator: "\n")
        #expect(lines.count == 3); #expect(s.contains("before") && s.contains("behind") && s.contains("both pictures")); #expect(!s.contains(key) && !s.contains("iVBORw0KGgo") && s.count < 5000)
        #expect((try? JSONSerialization.jsonObject(with: Data(lines[1].utf8))) != nil); #expect(await e.status().leftOut.allSatisfy { $0.why != "too_big" })
    }
    /// What Claude Code writes down of a sub-agent's further calls is in no other file.
    @Test func whatASubAgentsFurtherCallsWereIsSavedToo() async throws {
        let r = try await k.rig("core"), key = CopyRig.secrets[0], path = "projects/-work-film/s1/subagents/model-calls/calls.jsonl.record"; try r.write(r.chat, CopyRig.said("one")); try r.write(".claude/" + path, CopyRig.said("further call \(key)")); _ = await r.engine().run("asked")
        let s = String(decoding: try #require(k.bytes(r.place.appending(path: "core/pro/claude/" + path))), as: UTF8.self); #expect(s.contains("further call") && !s.contains(key))
        try r.append(".claude/" + path, CopyRig.said("and another")); r.clock += 60; _ = await r.engine().run("asked"); #expect(String(decoding: try #require(k.bytes(r.place.appending(path: "core/pro/claude/" + path))), as: UTF8.self).contains("and another"))
    }
    /// One large file that does not fit does not hold back the small ones behind it.
    @Test func whatIsSmallGoesPastTheOneThatDoesNotFit() async throws {
        let r = try await CopyRig(floorGB: 2); try await r.on(["history.level": "core"]); let small = CopyRig.said("small"); try r.write(".claude/projects/-work-film/large.jsonl", String(repeating: small, count: 6000))
        try FileManager.default.setAttributes([.modificationDate: r.clock], ofItemAtPath: r.home.appending(path: ".claude/projects/-work-film/large.jsonl").path)
        for i in 0..<5 { try r.write(".claude/projects/-work-film/f\(i).jsonl", small); try FileManager.default.setAttributes([.modificationDate: r.clock.addingTimeInterval(-Double(i + 1) * 60)], ofItemAtPath: r.home.appending(path: ".claude/projects/-work-film/f\(i).jsonl").path) }
        let st = await r.engine(free: { u in u.path.contains("/core") ? 2_000_100_000 : 1 << 50 }).run("asked"), t = st.originals?.tools.first { $0.id == "claude" }
        #expect(st.originals?.waitingFor == "full" && st.failed); #expect(t?.saved == 5 && t?.waiting == 1); r.clock += 60
        let after = await r.engine().run("asked"); #expect(after.originals?.waitingFor == nil && after.originals?.tools.first { $0.id == "claude" }?.saved == 6)
    }

    // MARK: 6. Put back with a piece that is gone
    @Test(arguments: [true, false]) func nothingIsPutBackWithoutAPieceItNeeds(_ goes: Bool) async throws {
        let r = try await CopyRig(); try await r.on(); let e = r.engine(); try r.write(r.chat, long); _ = await e.run("asked"); r.clock += 60
        try r.append(r.chat, CopyRig.said("more")); _ = await e.run("asked"); let all = try await r.copies(); try #require(all.count == 2)
        let shared = try #require(Set(all[0].pieces.map(\.part.name)).intersection(all[1].pieces.map(\.part.name)).first), u = r.archive.appending(path: "parts/" + shared)
        let c = try await clear(e) { $0.what = [.older] }, whole = try Data(contentsOf: u)
        if goes { try FileManager.default.removeItem(at: u) } else { try whole.dropLast(9).write(to: u) }
        #expect((try? await e.putBack(c.id))?.state != "restored"); #expect(await e.cleared().contains { $0.id == c.id }); #expect(try await r.copies().count == 1)
        // With the piece it comes back.
        try whole.write(to: u); #expect(try await e.putBack(c.id).state == "restored"); #expect(try await texts(r).contains(long))
    }

    // MARK: 7. Every folder of Antigravity
    @Test func everyFolderOfAntigravityIsSaved() async throws {
        let homes = [".gemini/antigravity-acp", ".gemini/antigravity-backup", ".config/antigravity"], line = { (s: String) in #"{"type":"USER_INPUT","created_at":"2026-12-20T10:00:00Z","content":"\#(s)"}"# + "\n" }
        for level in ["light", "core", "all"] {
            let r = try await CopyRig(); try await r.on(["history.level": .string(level)])
            for (n, h) in homes.enumerated() { try r.write(h + "/brain/b\(n)/.system_generated/logs/transcript.jsonl", line("Plan \(n)")) }
            #expect(quiet(await r.engine().run("asked")))
            if level == "light" { #expect(try await r.copies().filter { $0.kind == .chats }.count == 3) }
            else { let t = k.tree(r.place.appending(path: level == "all" ? "originals/pro" : "core/pro")).filter { $0.key.hasSuffix("transcript.jsonl") }; #expect(t.count == 3, "\(t.keys)") }
        }
    }

    // MARK: 10. Half a place
    @Test func aPlaceWithoutItsFingerprintIsReadAgainFromTheStart() async throws {
        let r = try await CopyRig(); try await r.on(); try r.write(r.chat, long); _ = await r.engine().run("asked")
        try await r.db.run("UPDATE copies_version SET record=json_remove(record,'$.pieces[#-1].srcHash')"); try await r.db.run("DELETE FROM copies_resume")
        try #require(try await r.copies().first?.pieces.last.map { $0.src != nil && $0.srcHash == nil } == true)
        try r.append(r.chat, CopyRig.said("more")); r.clock += 60; #expect(await r.engine().run("asked").problems.isEmpty)
        #expect(try await texts(r).last == long + CopyRig.said("more"))
    }

    // MARK: 11. Expiry and clearing at once
    private actor Gate {
        private(set) var armed = false, entered = false, free = false
        func arm() { armed = true }; func enter() { entered = true }; func open() { free = true }
        func waitEntered() async { while !entered { try? await Task.sleep(for: .milliseconds(2)) } }
        func waitFree() async { while !free { try? await Task.sleep(for: .milliseconds(2)) } }
    }
    @Test(.timeLimit(.minutes(1))) func anExpiryWaitsForAClearThatBeganMeanwhile() async throws {
        let r = try await CopyRig(), gate = Gate(); try await r.on(["history.keep_days": 1])
        try r.write(r.chat, CopyRig.said("one")); _ = await r.engine().run("asked"); r.clock += 60; try r.append(r.chat, CopyRig.said("two")); _ = await r.engine().run("asked")
        let plain = r.answers, asked = AsyncStream<Void>.makeStream()
        r.answers = { root, s in
            guard await gate.armed else { return await plain(root, s) }
            if s == 2 { asked.continuation.yield(); await gate.waitEntered() } else { await gate.enter(); await gate.waitFree() }
            return await plain(root, s)
        }
        let e = r.engine(); r.clock += 3 * 86400; #expect(quiet(await e.run("asked"))); try #require(try await r.copies().count == 2)
        let c = k.choice { $0.everything = true; $0.lastOnes = true }, mark = try await e.clearPlan(c).mark; await gate.arm()
        let clearing = Task { for await _ in asked.stream { break }; return try await e.clear(c, mark: mark, now: false) }
        await #expect(throws: Failure.self) { try await e.deleteExpired() }
        #expect(try await r.db.run("SELECT 1 FROM copies_gone").isEmpty); await gate.open()
        #expect(try await clearing.value.state == "held"); #expect(try await r.copies().isEmpty)
    }

    // MARK: 12. Pictures one at a time
    @Test func picturesAreHandedOnOneAtATime() throws {
        struct Stop: Error {}
        let u = FileManager.default.temporaryDirectory.appending(path: "pictures-" + UUID().uuidString + ".jsonl"); defer { try? FileManager.default.removeItem(at: u) }
        func shot(_ n: UInt8) -> String { let d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data((0..<300).map { UInt8($0 % 250) ^ n }); return #"{"type":"user","sessionId":"s1","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","data":"\#(d.base64EncodedString())"}}]}}"# + "\n" }
        try Data((shot(1) + shot(2) + shot(3)).utf8).write(to: u)
        let item = CopyItem(provider: .claude, kind: .pictures, form: .inside, url: u, name: "s1", stamp: try Stamp(u), chat: "s1"); var names = [String]()
        #expect(throws: Stop.self) { try CopyWriter.inside(item) { n, _ in names.append(n); throw Stop() } }; #expect(names.count == 1)
        _ = try CopyWriter.inside(item) { n, _ in names.append(n) }; #expect(Set(names).count == 3)
    }
}
