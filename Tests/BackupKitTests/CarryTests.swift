import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Two made-up Macs with a home and a database each. The one that is away hands its saved chats to the other. Nothing here is a real chat, drive or line.
@Suite struct CarryTests {
    final class Two: @unchecked Sendable {
        let away: CopyRig, home: CopyRig, sender: CarryEngine, carrier: CarryEngine, copies: CopiesEngine
        private let lock = NSLock(); private var _here = true, _cut: (@Sendable (Int, String) -> Bool)?, _asked: [String] = [], _change: (@Sendable (JSONValue) -> JSONValue)?, _bytes = 0, _back = false
        /// Whether the drive is at the Mac that carries, and at the one that is away.
        var here: Bool { get { lock.withLock { _here } } set { lock.withLock { _here = newValue } } }
        var back: Bool { get { lock.withLock { _back } } set { lock.withLock { _back = newValue } } }
        /// True: this question, by its number and its kind, is done over there and its answer never comes.
        var cut: (@Sendable (Int, String) -> Bool)? { get { lock.withLock { _cut } } set { lock.withLock { _cut = newValue } } }
        var change: (@Sendable (JSONValue) -> JSONValue)? { get { lock.withLock { _change } } set { lock.withLock { _change = newValue } } }
        var asked: [String] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
        var bytes: Int { get { lock.withLock { _bytes } } set { lock.withLock { _bytes = newValue } } }
        var spool: Int64 = 1 << 40, limit: Double?
        init(_ level: String = "light", same: Bool = true, floorGB: Double = 0) async throws {
            away = try await CopyRig(); home = try await CopyRig(floorGB: floorGB); home.writer = "otherwriter2"; if same { away.place = home.place }
            for (r, n) in [(away, "pro"), (home, "mini")] { let p = r.place.path; try await r.config.update { $0.macID = n; $0.roots = [StorageRoot(id: "ssd", title: "Home drive", kind: .local, driveID: nil, path: p)] }; try await r.on(["history.level": .string(level)])
                try await HistoryTables.prepare(r.db); try await CopyLedger(db: r.db).bind(StorageRoot(id: "ssd", title: "Home drive", kind: .local, driveID: nil, path: p), CopyDrive.volume(p)!, base: r.base) }
            final class Box: @unchecked Sendable { weak var t: Two? }; let a = Box(), away = away, home = home
            away.answers = { _, _ in a.t?.back ?? false }; copies = away.engine()
            sender = CarryEngine(context: HelperContext(config: away.config, db: away.db), home: away.home, base: away.base, now: { away.clock }, free: { u in freeBytes(u).map { min($0, away.room) } }, writer: away.writer)
            carrier = CarryEngine(context: HelperContext(config: home.config, db: home.db), home: home.home, base: home.base, now: { home.clock }, free: { u in freeBytes(u).map { min($0, home.room) } }, writer: home.writer, answers: { _, _ in a.t?.here ?? false }); a.t = self
        }
        @discardableResult func send(_ mayGo: @escaping @Sendable () async -> CarryWait? = { nil }) async -> CarryStatus {
            await sender.send(to: "mini", limitMBps: limit, slice: nil, mayGo: mayGo, progress: { _ in }) { [self] args in
                let step = args["step"]?.string ?? "", n = lock.withLock { _asked.append(step); _bytes += args["d"]?.string?.utf8.count ?? 0; return _asked.count }
                // The same way as over SSH: one request of 1 MB at most, and nothing but text.
                let r = Request(verb: "carry-in", args: args, caller: Caller(agent: "agent-helper", pid: 1)), d = try Wire.encoder().encode(r); #expect(d.count < 1_048_576)
                let there = try Wire.decoder().decode(Request.self, from: d).args, out = try await carrier.take(there, from: "pro", spool: spool)
                if cut?(n, step) == true { throw Failure(.peerDown, "cut") }; return change?(out) ?? out
            }
        }
        var staged: [String] { away.parts(CopyRun.waiting("ssd", away.base)) }
        func waiting() async throws -> Int { try await CopyLedger(db: away.db).number("SELECT COUNT(*) AS n FROM copies_version WHERE waiting=1") }
    }
    static func big(_ n: Int, _ seed: UInt64 = 7) -> String { var s = seed, o = ""; for i in 0..<n { s = s &* 6364136223846793005 &+ 1442695040888963407; o += CopyRig.said("line \(i) \(String(s, radix: 36)) \(String(s &* 31, radix: 36))") }; return o }

    @Test func whatWaitsHereIsPutInPlaceThereAndOnlyThenGoesFromHere() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, CopyRig.said("hello from the train") + CopyRig.said("a dummy " + CopyRig.secrets[0])); _ = await t.copies.run("asked")
        #expect(try await t.waiting() == 1); #expect(!t.staged.isEmpty); #expect(t.away.parts().isEmpty)
        let s = await t.send(); #expect(s.wait == nil); #expect(s.placed.files == 1); #expect(s.left == CarryCount()); #expect(s.isSame == true); #expect(s.place == "Home drive")
        // In this Mac's own folder on the drive, under its own mark, whole, with its logins taken out.
        let c = try #require(try await t.away.copies().first), said = try t.away.text(c); #expect(said.contains("hello from the train")); #expect(!said.contains(CopyRig.secrets[0])); #expect(try await t.waiting() == 0); #expect(t.staged.isEmpty)
        #expect(try String(contentsOf: t.away.archive.appending(path: "owner"), encoding: .utf8) == t.away.writer)
        // Nothing stays with the Mac that carried it.
        #expect(await t.carrier.guests().spool.files == 0); #expect(CarryTaker.size(t.home.base.appending(path: "carry/\(Text.shortHash("pro"))/copies")) == 0); #expect(await t.carrier.guests().macs["pro"]?.placed.files == 1)
        // Back at home the engine takes it for its own work: nothing is copied twice and nothing is wrong.
        t.back = true; let after = await t.copies.run("asked"); #expect(quiet(after)); #expect(after.counts.versions == 1); #expect(after.counts.waiting == 0); #expect(t.away.parts().count == c.pieces.count)
    }
    /// A Mac on 1.0.1 or older reads only the first three providers, and one newer provider in a batch would make it refuse all of it. Its welcome names none,
    /// so a copy of a newer provider waits here for the drive. A Mac that names them is sent everything.
    @Test func aCopyOfANewerProviderGoesOnlyToAMacThatCanReadIt() async throws {
        let t = try await Two(); try await t.away.on(["history.data": .array(["chats", "t3"])])
        try t.away.write(t.away.chat, CopyRig.said("hello from the train"))
        let t3 = try await T3(t.away); try await t3.thread("g", "Said there", "cursor"); try await t3.say("m1", "x", "Asked in T3 with Grok Build", in: "g")
        _ = await t.copies.run("asked"); #expect(try await t.waiting() == 2)
        #expect(Set(try await CopyLedger(db: t.away.db).all(place: "ssd", mac: "pro", waiting: true).map(\.provider)) == [.claude, .grok])
        // What a helper of 1.0.1 says: the same welcome without the providers it can read.
        t.change = { out in
            guard let d = out["d"]?.string, var o = try? JSONSerialization.jsonObject(with: Data(d.utf8)) as? [String: Any], o["providers"] != nil else { return out }
            o["providers"] = nil; return .object(["d": .string(String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self))])
        }
        var s = await t.send(); #expect(s.placed.files == 1); #expect(try await t.waiting() == 1)
        #expect(try await CopyLedger(db: t.away.db).all(place: "ssd", mac: "pro", waiting: true).map(\.provider) == [.grok])
        t.change = nil; s = await t.send(); #expect(s.placed.files == 2); #expect(try await t.waiting() == 0)        // placed counts both sends
    }
    @Test func aChatThatGrewSendsOnlyWhatIsNew() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(9000)); _ = await t.copies.run("asked"); await t.send(); let first = t.bytes; t.bytes = 0
        try t.away.append(t.away.chat, CopyRig.said("one more line")); t.away.clock += 60; _ = await t.copies.run("asked"); #expect(try await t.waiting() == 1); let s = await t.send()
        #expect(s.wait == nil); #expect(t.bytes < first / 4); let all = try await t.away.copies(); #expect(all.count == 2); #expect(try t.away.text(all[1]).hasSuffix(CopyRig.said("one more line"))); #expect(try await t.waiting() == 0)
    }
    @Test func aLineThatIsCutGoesOnWhereItWas() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(90_000)); _ = await t.copies.run("asked"); let all = Set(t.staged)
        // From the second part on nothing comes back: that one arrived, and nobody knows it.
        let size = CarryTaker.size(CopyRun.waiting("ssd", t.away.base).appending(path: "parts")); #expect(size > 3 * Int64(CarryTalk.most), "\(size)"); t.cut = { n, _ in n > 3 }; let s = await t.send(); #expect(s.wait == .macAway); #expect(s.placed.files == 0); #expect(Set(t.staged) == all); #expect(try await t.waiting() == 1)
        t.cut = nil; t.bytes = 0; t.asked = []; let again = await t.send(); #expect(again.wait == nil); #expect(again.placed.files == 1); #expect(Int64(t.bytes) * 3 / 4 < size - 600_000, "\(t.bytes) of \(size)")
        let whole = try String(contentsOf: t.away.home.appending(path: t.away.chat), encoding: .utf8); #expect(try t.away.text(try #require(try await t.away.copies().first)) == whole); #expect(t.staged.isEmpty)
        // Every kind of answer may get lost, one after the other, and nothing is there twice.
        for lost in ["hello", "ask", "put", "land"] { t.away.clock += 60; try t.away.append(t.away.chat, CopyRig.said("after \(lost)")); _ = await t.copies.run("asked"); final class Once: @unchecked Sendable { var done = false }; let o = Once(); t.cut = { _, s in if s == lost, !o.done { o.done = true; return true }; return false }
            let r = await t.send(); #expect(r.wait == nil, "\(lost)"); #expect(try await t.waiting() == 0, "\(lost)") }
        let copies = try await t.away.copies(); #expect(copies.count == 5); #expect(try CopyFolder(url: t.away.archive).open(create: false).listNames().count == 5); #expect(try t.away.text(copies[4]).hasSuffix(CopyRig.said("after land")))
    }
    @Test func whatArrivesOtherThanItWasSentIsNeverPutInPlace() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(400)); _ = await t.copies.run("asked"); let staging = CopyRun.waiting("ssd", t.away.base).appending(path: "parts"), name = try #require(t.staged.first)
        // Its own file here is damaged: it is not sent as if it were the chat.
        let good = try Data(contentsOf: staging.appending(path: name)); var bad = good; bad[bad.count / 2] ^= 0xff; try bad.write(to: staging.appending(path: name)); let s = await t.send(); #expect(s.placed.files == 0); #expect(t.away.parts().isEmpty)
        // A part that says it is something else is thrown away over there.
        let i = CarryTalk.Item(name: UUID().uuidString + ".raw", bytes: 5, sum: digest(Data("other".utf8))); _ = try await t.carrier.take(["step": "put", "d": .string(try CarryTalk.pack([CarryTalk.Piece(item: i, at: 0, data: Data("wrong".utf8))]))], from: "pro", spool: 1 << 30)
        let h = try CarryTalk.unpack([CarryTalk.Has].self, try await t.carrier.take(["step": "ask", "d": .string(try CarryTalk.pack([i]))], from: "pro", spool: 1 << 30)); #expect(h == [.init(name: i.name, at: 0)])
    }
    @Test func namesThatLeadElsewhereAreRefused() async throws {
        let t = try await Two(); await t.send()
        for n in ["../../x", "/etc/x", "f-../../../../../../../../../../../../../../x", "x.json", ""] { await #expect(throws: (any Error).self) { try await t.carrier.take(["step": "ask", "d": .string(try CarryTalk.pack([CarryTalk.Item(name: n, bytes: 1, sum: "x")]))], from: "pro", spool: 1 << 30) } }
        await #expect(throws: (any Error).self) { try await t.carrier.take(["step": "nothing"], from: "pro", spool: 1) }; await #expect(throws: (any Error).self) { try await t.carrier.take(["step": "put", "d": "[]x"], from: "pro", spool: 1) }
    }
    @Test func whileTheDriveIsAwayItWaitsThereAndStaysHereToo() async throws {
        let t = try await Two(); t.here = false; try t.away.write(t.away.chat, Self.big(300)); _ = await t.copies.run("asked"); let staged = t.staged
        let s = await t.send(); #expect(s.held.files == 1); #expect(s.placed.files == 0); #expect(s.left?.files == 0); #expect(t.staged == staged); #expect(try await t.waiting() == 1); #expect(await t.carrier.guests().macs["pro"]?.waiting.files == 1)
        t.asked = []; await t.send(); #expect(!t.asked.contains("put"))                    // not sent a second time
        #expect(await t.carrier.deliver() == false); t.here = true; #expect(await t.carrier.deliver()); #expect(await t.carrier.guests().macs["pro"]?.waiting.files == 0); #expect(!t.away.parts().isEmpty)
        let r = await t.send(); #expect(r.held.files == 0); #expect(r.placed.files == 1); #expect(t.staged.isEmpty); #expect(try await t.waiting() == 0)
        t.back = true; #expect(quiet(await t.copies.run("asked")))
    }
    @Test func whatTheOtherMacLostIsSentAgain() async throws {
        let t = try await Two(); t.here = false; try t.away.write(t.away.chat, Self.big(30)); _ = await t.copies.run("asked"); #expect(await t.send().held.files == 1)
        try FileManager.default.removeItem(at: t.home.base.appending(path: "carry")); t.here = true; let s = await t.send(); #expect(s.placed.files == 1); #expect(s.wait == nil); #expect(t.staged.isEmpty)
    }
    @Test func theSpaceForOtherMacsHasALimit() async throws {
        let t = try await Two(); t.here = false; t.spool = 20_000; try t.away.write(t.away.chat, Self.big(9000)); _ = await t.copies.run("asked"); let staged = t.staged
        let s = await t.send(); #expect(s.wait == .carrierFull); #expect(t.staged == staged); #expect(CarryTaker.size(t.home.base.appending(path: "carry")) < 25_000)
        t.spool = 1 << 30; #expect(await t.send().held.files == 1)
    }
    @Test func aVersionTooLargeToWaitLetsTheNextOneGo() async throws {
        let t = try await Two(); t.here = false; try t.away.write(t.away.chat, Self.big(90_000)); _ = await t.copies.run("asked")
        let large = Set(t.staged); #expect(large.count > 1); t.spool = CarryTaker.size(CopyRun.waiting("ssd", t.away.base).appending(path: "parts")) * 3 / 4
        t.away.clock += 60; try t.away.write(".claude/projects/-work-film/s2.jsonl", CopyRig.said("small")); _ = await t.copies.run("asked")
        let all = try await CopyLedger(db: t.away.db).all(place: "ssd", mac: "pro", waiting: true)
        try #require(all.count == 2); #expect(Set(all[0].pieces.map(\.part.name)) == large)
        let s = await t.send(), box = t.home.base.appending(path: "carry/\(Text.shortHash("pro"))")
        #expect(s.wait == .carrierFull); #expect(s.held.files == 1); #expect(s.left?.files == 1); #expect(large.isSubset(of: t.staged))
        #expect(t.home.parts(box.appending(path: "copies")) == all[1].pieces.map(\.part.name).sorted()); #expect(CarryTaker.size(box.appending(path: "in")) == 0)
        t.asked = []; #expect(await t.send().wait == .carrierFull); #expect(t.asked == ["hello", "put"])
        t.spool *= 2; let next = await t.send(); #expect(next.wait == nil); #expect(next.held.files == 2); #expect(next.left == CarryCount())
    }
    @Test func aLostPutReplyDoesNotCountTheFirstPiecesTwice() async throws {
        let t = try await Two(); t.here = false; try t.away.write(t.away.chat, Self.big(90_000)); _ = await t.copies.run("asked")
        t.spool = CarryTaker.size(CopyRun.waiting("ssd", t.away.base).appending(path: "parts")) + 100_000
        final class Once: @unchecked Sendable { var done = false }
        let o = Once()
        t.cut = { _, step in if step == "put", !o.done { o.done = true; return true }; return false }
        let s = await t.send()
        #expect(s.wait == nil); #expect(s.held.files == 1)
    }
    @Test func theWaitingFolderIsNotWalkedForEveryPut() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(90_000)); _ = await t.copies.run("asked")
        let space = await t.carrier.space, top = t.home.base.appending(path: "carry")
        t.cut = { _, step in if step == "put" { #expect(space.count.bytes == CarryTaker.size(top)) }; return false }
        #expect(await t.send().placed.files == 1); let puts = t.asked.filter { $0 == "put" }.count
        #expect(puts > 3); #expect(space.count.walks > 0 && space.count.walks < puts)
    }
    /// Larger than all that may wait there. It is made once, and from then on only asked about.
    @Test func aReadableFileWithNoRoomThereLetsTheOthersGo() async throws {
        let t = try await Two("all"), dir = t.home.place.appending(path: "originals/pro/claude/projects/-work-film"), small = ".claude/projects/-work-film/s2.jsonl"
        try t.away.write(small, CopyRig.said("a short one")); try t.away.write(t.away.chat, String(repeating: CopyRig.said("the same line"), count: 12_000)); t.spool = 400_000
        // The large one comes first.
        try FileManager.default.setAttributes([.modificationDate: t.away.clock.addingTimeInterval(-86_400)], ofItemAtPath: t.away.home.appending(path: small).path); _ = await t.copies.run("asked")
        let s = await t.send(); #expect(s.wait == .carrierFull); #expect(!absent(dir.appending(path: "s2.jsonl"))); #expect(absent(dir.appending(path: "s1.jsonl"))); #expect(s.left?.files == 1)
        #expect(CarryTaker.size(t.home.base.appending(path: "carry")) < 20_000)        // no half of it stays there
        t.asked = []; t.bytes = 0; #expect(await t.send().wait == .carrierFull); #expect(t.asked == ["hello", "put"]); #expect(t.bytes < 10_000)
        // One that is new goes on in between.
        try t.away.write(".claude/projects/-work-film/s3.jsonl", CopyRig.said("later")); t.away.clock += 60; _ = await t.copies.run("asked"); #expect(await t.send().wait == .carrierFull); #expect(!absent(dir.appending(path: "s3.jsonl")))
        t.spool = 1 << 30; let r = await t.send(); #expect(r.wait == nil); #expect(r.left == CarryCount()); #expect(try Data(contentsOf: dir.appending(path: "s1.jsonl")) == Data(contentsOf: t.away.home.appending(path: t.away.chat)))
    }
    @Test func aWholeFileThatNobodyCameBackForGoesAfterThreeDays() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, CopyRig.said("hello")); _ = await t.copies.run("asked"); await t.send()
        let box = t.home.base.appending(path: "carry/\(Text.shortHash("pro"))/in"), n = "f-" + String(repeating: "a", count: 40)
        for (x, days) in [(n + ".all", 4.0), (String(n.dropLast()) + "b.all", 1)] { let u = box.appending(path: x); try Data("x".utf8).write(to: u); try FileManager.default.setAttributes([.modificationDate: t.home.clock.addingTimeInterval(-days * 86_400)], ofItemAtPath: u.path) }
        await t.send(); #expect(try FileManager.default.contentsOfDirectory(atPath: box.path) == [String(n.dropLast()) + "b.all"])
    }
    /// Only 20,000 are asked about at once. The others are not lost for that.
    @Test func whatWasNotAskedAboutIsNotSentAgain() async throws {
        let t = try await Two(); t.here = false; try t.away.write(t.away.chat, Self.big(30)); _ = await t.copies.run("asked"); #expect(await t.send().held.files == 1)
        var m = try CopyCode.read.decode(CarryEngine.Memory.self, from: Data(try #require(try await t.away.db.get("carry.state")).utf8)); for i in 0..<20_000 { m.held[String(format: "a%05d", i)] = 1 }
        try await t.away.db.set("carry.state", String(decoding: CopyCode.write.encode(m), as: UTF8.self)); t.asked = []; t.here = true
        #expect(await t.send().held.files == 1); let s = await t.send(); #expect(s.held.files == 0); #expect(s.placed.files == 1); #expect(t.asked == ["hello", "hello"]); #expect(try await t.waiting() == 0)
    }
    @Test func aFullDriveStopsItAndKeepsEverything() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(500)); _ = await t.copies.run("asked"); let staged = t.staged, c = try await t.home.config.value.defaultKeepFreeGB; #expect(c == 0)
        try await t.home.config.update { $0.defaultKeepFreeGB = 1 }; t.home.room = 1_000_000_100; let s = await t.send(); #expect(s.wait == .carrierFull || s.wait == .driveFull); #expect(s.placed.files == 0); #expect(t.staged == staged); #expect(try await t.waiting() == 1)
        t.home.room = 1 << 50; #expect(await t.send().placed.files == 1)
    }
    @Test func anotherDriveThanItsOwnGetsACopyAndThisMacKeepsIts() async throws {
        let t = try await Two(same: false); try t.away.write(t.away.chat, Self.big(20)); _ = await t.copies.run("asked"); let staged = t.staged; let s = await t.send()
        #expect(s.isSame == false); #expect(s.placed.files == 1); #expect(s.left?.files == 0); #expect(t.staged == staged); #expect(try await t.waiting() == 1); #expect(t.away.parts(t.home.place.appending(path: "history/pro")).count == staged.count)
        t.asked = []; await t.send(); #expect(!t.asked.contains("land")); t.back = true; let own = await t.copies.run("asked"); #expect(own.counts.waiting == 0); #expect(own.counts.versions == 1); #expect(quiet(own))
    }
    @Test func oneNetworkDriveUnderTwoNamesIsOnePlace() {
        let r = StorageRoot(id: "a", title: "", kind: .network, driveID: "net:nas.local/Share", path: "/Users/x/Share/AgentHelper"); func one(_ d: String?, _ p: String?) -> Bool { CarryTalk.isOne(r, drive: d, path: p, mount: "/Users/x/Share") }
        #expect(one("net:NAS.local/Share", "/Volumes/Share/AgentHelper")); #expect(one("net:nas.local/share", "/Volumes/Share-1/AgentHelper")); #expect(!one("net:nas.local/share", "/Volumes/Share/Other")); #expect(!one("net:other/share", "/Volumes/Share/AgentHelper")); #expect(!one(nil, "/Users/x/Share/AgentHelper")); #expect(!one("net:nas.local/share", "/Volumes/Share"))
    }
    @Test func aPlaceThatTurnsOutToBeItsOwnCountsAsSaved() async throws {
        let t = try await Two(); try await t.home.db.run("UPDATE copies_place SET drive=drive"); try t.away.write(t.away.chat, Self.big(20)); _ = await t.copies.run("asked"); t.change = { v in guard let s = v["d"]?.string, s.contains("isSame") else { return v }; return .object(["d": .string(s.replacingOccurrences(of: #""isSame":true"#, with: #""isSame":false"#))]) }
        #expect(await t.send().isSame == false); #expect(try await t.waiting() == 1); t.change = nil; let s = await t.send(); #expect(s.isSame == true); #expect(s.placed.files == 1); #expect(try await t.waiting() == 0); #expect(t.staged.isEmpty); t.back = true; #expect(quiet(await t.copies.run("asked")))
    }
    @Test func aFolderOfAnotherMacWithTheSameNameIsLeftAlone() async throws {
        let t = try await Two(); let f = t.home.place.appending(path: "history/pro"); try FileManager.default.createDirectory(at: f.appending(path: "parts"), withIntermediateDirectories: true); try Data("somebodyelse".utf8).write(to: f.appending(path: "owner")); try Data("theirs".utf8).write(to: f.appending(path: "parts/x"))
        try t.away.write(t.away.chat, CopyRig.said("mine")); _ = await t.copies.run("asked"); let s = await t.send(); #expect(s.placed.files == 1); #expect(t.away.parts(f) == ["x"]); #expect(t.away.parts(t.home.place.appending(path: "history/pro-" + t.away.writer.prefix(6))).count == 1)
        t.back = true; let own = await t.copies.run("asked"); #expect(quiet(own)); #expect(own.counts.versions == 1); #expect(own.counts.waiting == 0)
    }
    @Test(arguments: ["core", "all"]) func readableFoldersAreCarriedAsTheyWouldBeSaved(_ level: String) async throws {
        let t = try await Two(level), tree = t.home.place.appending(path: level == "all" ? "originals/pro" : "core/pro"), chat = tree.appending(path: "claude/projects/-work-film/s1.jsonl"), secret = CopyRig.secrets[0]
        try t.away.write(t.away.chat, Self.big(15_000) + CopyRig.said("a dummy " + secret)); try t.away.write(".claude/projects/-work-film/memory/MEMORY.md", "kept in mind"); _ = await t.copies.run("asked")
        let s = await t.send(); #expect(s.wait == nil); #expect(s.left == CarryCount()); let there = try Data(contentsOf: chat), mine = try Data(contentsOf: t.away.home.appending(path: t.away.chat))
        if level == "all" { #expect(there == mine) } else { #expect(!String(decoding: there, as: UTF8.self).contains(secret)); #expect(there.count > mine.count / 2) }
        #expect(FileManager.default.fileExists(atPath: tree.appending(path: "files.jsonl").path)); #expect(absent(t.away.base.appending(path: "carry-out"))); let first = t.bytes; t.bytes = 0
        // Only the end of a chat that grew, even when a line was cut in between.
        try t.away.append(t.away.chat, CopyRig.said("and on")); t.away.clock += 60; _ = await t.copies.run("asked"); t.cut = { n, s in s == "file" && n % 2 == 0 }; await t.send(); t.cut = nil; #expect(await t.send().wait == nil); #expect(t.bytes < first / 3)
        #expect(try String(contentsOf: chat, encoding: .utf8).hasSuffix(CopyRig.said("and on"))); #expect(try FileManager.default.contentsOfDirectory(atPath: chat.deletingLastPathComponent().path).filter { $0.contains(".before-") }.isEmpty)
        // Rewritten: the older one stays beside it.
        try t.away.write(t.away.chat, CopyRig.said("begun again")); t.away.clock += 60; _ = await t.copies.run("asked"); await t.send(); #expect(try String(contentsOf: chat, encoding: .utf8) == CopyRig.said("begun again")); #expect(try FileManager.default.contentsOfDirectory(atPath: chat.deletingLastPathComponent().path).filter { $0.contains(".before-") }.count == 1)
        // Back at home nothing of it is saved again.
        t.back = true; let own = await t.copies.run("asked"); #expect(quiet(own)); let o = try #require(own.originals); #expect(o.waitingFor == nil); #expect(o.tools.reduce(0) { $0 + $1.waiting } == 0); #expect(o.versions == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: chat.deletingLastPathComponent().path).filter { $0.contains(".before-") }.count == 1)
    }
    /// Cleared at home by a person, and still with its tool. The next way out does not bring it back.
    @Test func whatAPersonClearedIsNotCarriedThereAgain() async throws {
        let t = try await Two("all"), chat = t.home.place.appending(path: "originals/pro/claude/projects/-work-film/s1.jsonl"); try t.away.write(t.away.chat, Self.big(50)); t.back = true; _ = await t.copies.run("asked"); #expect(!absent(chat))
        var c = ClearChoice(); c.everything = true; _ = try await t.copies.clear(c, mark: try await t.copies.clearPlan(c).mark, now: false); #expect(absent(chat))
        t.back = false; t.away.clock += 60; _ = await t.copies.run("asked"); let s = await t.send(); #expect(s.wait == nil); #expect(s.left == CarryCount()); #expect(absent(chat))
        // Somebody goes on with it: then it counts as new.
        try t.away.append(t.away.chat, CopyRig.said("and on")); t.away.clock += 60; _ = await t.copies.run("asked"); await t.send(); #expect(!absent(chat))
    }
    @Test func atTheLightLevelNoReadableFolderIsMade() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, CopyRig.said("hello")); _ = await t.copies.run("asked"); await t.send(); #expect(try FileManager.default.contentsOfDirectory(atPath: t.home.place.path).filter { !$0.hasPrefix(".") } == ["history"])
    }
    @Test func nothingGoesWhileSavingIsOff() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, CopyRig.said("hello")); _ = await t.copies.run("asked"); try await t.away.choose(["history.on": false]); await t.send(); #expect(t.asked.isEmpty); #expect(t.away.parts().isEmpty)
    }
    @Test func itWaitsWhenItMayNotGoAndStopsWhenAsked() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(20)); _ = await t.copies.run("asked")
        for w in [CarryWait.hotspot, .lowData, .battery] { #expect(await t.send { w }.wait == w); #expect(t.asked.isEmpty) }
        t.limit = 0.02; let u = Task { await t.send() }; try await Task.sleep(for: .milliseconds(400)); await t.sender.stop(); #expect(await u.value.wait == .stopped || t.away.parts().count == 1)
    }
    @Test func itKeepsToItsSpeed() async throws {
        let t = try await Two(); try t.away.write(t.away.chat, Self.big(20_000)); _ = await t.copies.run("asked"); let n = CarryTaker.size(CopyRun.waiting("ssd", t.away.base).appending(path: "parts")); t.limit = Double(n) / 3 / 1e6
        let began = Date(); #expect(await t.send().wait == nil); let took = Date().timeIntervalSince(began); #expect(took > 1.0, "\(n) bytes in \(took) s")
    }
    @Test func thePlanIsOffAtFirstAndKeepsWhatAnOlderVersionLeftOut() throws {
        let p = CarryPlan(); #expect(!p.on); #expect(p.through == nil); #expect(p.takes.isEmpty); let d = try JSONDecoder().decode(CarryPlan.self, from: Data("{}".utf8)); #expect(d == p); var q = p; q.limitMBps = nil; q.takes = ["pro"]; #expect(try JSONDecoder().decode(CarryPlan.self, from: JSONEncoder().encode(q)) == q)
    }
}
