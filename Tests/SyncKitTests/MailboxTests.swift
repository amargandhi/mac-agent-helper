import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// Keeps keys as the Keychain does, in memory.
final class Pocket: MailKeyKeeping, @unchecked Sendable {
    private let lock = NSLock(); private var all: [String: Data] = [:]; var locked = false
    func save(_ k: Data, as id: String) throws { if locked { throw Failure(.failed, "locked") }; lock.withLock { all[id] = k } }
    func load(_ id: String) throws -> Data? { if locked { throw Failure(.failed, "locked") }; return lock.withLock { all[id] } }
    func remove(_ id: String) { lock.withLock { all[id] = nil } }
    var count: Int { lock.withLock { all.count } }; var ids: [String] { lock.withLock { all.keys.sorted() } }
    func lose() { lock.withLock { all = [:] } }
}
final class Hands: @unchecked Sendable { private let lock = NSLock(); private var t = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    var now: Date { get { lock.withLock { t } } set { lock.withLock { t = newValue } } } }

/// Made-up Macs with one made-up folder in place of iCloud Drive.
final class Post: @unchecked Sendable {
    struct Mac { let id: String, uuid: String, base: URL, ctx: HelperContext, box: Mailbox, keys: Pocket, carrier: MailCarrier }
    let folder: URL, drive: URL, hands = Hands(); private let lock = NSLock()
    private var macs: [String: Mac] = [:], said: [(from: String, to: String, args: [String: JSONValue])] = [], cut: Set<String> = []
    var words: [(from: String, to: String, args: [String: JSONValue])] { lock.withLock { said } }
    var liar: (@Sendable (String, [String: JSONValue]) -> Answer?)?
    func unlink(_ a: String, _ b: String) { lock.withLock { cut.formUnion([a + b, b + a]) } }
    init() throws { folder = FileManager.default.temporaryDirectory.appending(path: "mail-" + UUID().uuidString); drive = folder.appending(path: "Made-up Drive"); try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true) }
    func done() { lock.withLock { macs.values }.forEach { $0.carrier.stop() }; try? FileManager.default.removeItem(at: folder) }
    static func uuid(_ i: Int) -> String { "00000000-0000-4000-8000-00000000000\(i)" }
    subscript(_ id: String) -> Mac { lock.withLock { macs[id]! } }
    func add(_ id: String, _ i: Int, knows: [(String, Int)], account: String? = "one") async throws {
        let base = folder.appending(path: id); try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let c = try ConfigStore(url: base.appending(path: "config.json"))
        try await c.update { $0.macID = id; $0.macTitle = id; $0.peers = knows.map { PeerSpec(id: $0.0, title: $0.0.capitalized, hosts: [$0.0], uuid: Self.uuid($0.1)) } }
        let ctx = HelperContext(config: c, db: try Database(path: base.appending(path: "h.sqlite").path)), keys = Pocket(), hands = hands
        let box = Mailbox(ctx, base: base, keys: keys, uuid: Self.uuid(i), account: { account }, clock: { hands.now }) { [weak self] to, args, _ in
            guard let self else { throw CancellationError() }
            if let a = liar?(to, args) { return a }
            let far = self.lock.withLock { () -> Mac? in self.said.append((id, to, args)); return self.cut.contains(id + to) ? nil : self.macs[to] }
            guard let far else { throw Failure(.peerDown, "no way") }
            do { return Answer(req: "", data: try await far.box.heard(args)) } catch let f as Failure { return Answer(req: "", outcome: .notDone, text: f.message, error: f) }
        }
        lock.withLock { macs[id] = Mac(id: id, uuid: Self.uuid(i), base: base, ctx: ctx, box: box, keys: keys, carrier: MailCarrier(base: base, drive: drive, hasDrive: { true })) }
    }
    func note(_ f: (inout MailNote) -> Void = { _ in }) -> (MailNote, Glance) {
        var n = MailNote(at: hands.now); n.working = 0; n.mains = true; n.room = .yes; f(&n)
        return (n, Glance(room: n.room, working: n.working, spareBytes: n.spareBytes, mains: n.mains, battery: n.battery, net: n.net.flatMap { Glance.Net(rawValue: $0.rawValue) }))
    }
    @discardableResult func beat(_ id: String, live: Set<String> = [], _ f: (inout MailNote) -> Void = { _ in }) async -> Bool { let (n, g) = note(f); return await self[id].box.beat(n, g, live: live) }
    func share(_ a: String, _ b: String) async { await self[a].box.offer(b, self[b].uuid) }
    var notes: [URL] { ((try? FileManager.default.contentsOfDirectory(at: drive.appending(path: MailCarrier.folderName), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "note" } }
    func state(_ a: String, of b: String) async -> MailboxReport.Mac.State? { await self[a].box.report().macs.first { $0.id == b }?.state }
    /// Two Macs with the key and a note each.
    static func pair() async throws -> Post {
        let p = try Post(); try await p.add("pro", 1, knows: [("mini", 2)]); try await p.add("mini", 2, knows: [("pro", 1)])
        try await p["pro"].box.set(on: true, everyMac: true); await p.share("pro", "mini"); await p.round(); return p
    }
    func round() async { for _ in 0..<2 { for id in ["pro", "mini"] { await beat(id); self[id].carrier.carryNow() } }; for id in ["pro", "mini"] { await beat(id) } }
}

struct MailboxTests {
    @Test func offWritesAndAsksNothing() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)])
        #expect(await p.beat("pro", live: ["mini"]) == false); p["pro"].carrier.carryNow()
        #expect(p.words.isEmpty && p.notes.isEmpty && p["pro"].keys.count == 0); #expect(try FileManager.default.contentsOfDirectory(atPath: p.drive.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: p["pro"].base.appending(path: "mailbox").path)); let r = await p["pro"].box.report(); #expect(r.state == .off && !r.on)
    }
    @Test func twoMacsReadEachOther() async throws {
        let p = try await Post.pair(); defer { p.done() }
        await p.beat("pro") { _ in }; #expect(p.notes.count == 2)
        #expect(await p["pro"].box.notes()["mini"]?.note.room == .yes); #expect(await p["mini"].box.notes()["pro"]?.note.mains == true)
        // One switch: the other Mac joined without being asked again.
        for id in ["pro", "mini"] { let r = await p[id].box.report(); #expect(r.on && r.everyMac && r.state == .ready && r.wrote != nil, "\(id) \(r)") }
        #expect(await p.state("pro", of: "mini") == .ready)
    }
    @Test func theFileSaysNothingWithoutTheKey() async throws {
        let p = try await Post.pair(); defer { p.done() }
        p.hands.now += 400; await p.beat("pro") { $0.jobs = [.init(tool: "claude", since: nil, waiting: false)]; $0.working = 1 }; p["pro"].carrier.carryNow()
        for u in p.notes {
            let d = try Data(contentsOf: u), t = String(decoding: d, as: UTF8.self); #expect(d.count % 1024 == 0 && d.count < 3000 && MailPlace.isName(u.lastPathComponent))
            for w in ["claude", "pro", "mini", Post.uuid(1), "mains"] { #expect(!t.contains(w)) }
            #expect(throws: MailKey.Trouble.otherKey) { try MailKey().open(d, from: Post.uuid(1)) }
        }
        #expect(Set(p.notes.map { try! Data(contentsOf: $0).count }).count == 1)        // a busy Mac's note is no bigger
        // The key went over the link between the Macs only, never into a file beside the notes.
        let sent = p.words.compactMap { $0.args["k"]?.string }, k = try #require(sent.first)
        for u in FileManager.default.enumerator(at: p.folder, includingPropertiesForKeys: nil)!.compactMap({ $0 as? URL }) { if let d = try? Data(contentsOf: u) { #expect(d.range(of: Data(k.utf8)) == nil && d.range(of: Data(base64Encoded: k)!) == nil, "\(u.lastPathComponent)") } }
    }
    @Test func aChangedNoteOrOneOfAnotherMacIsRefused() throws {
        let k = MailKey(), d = try k.seal(MailNote(at: Date()), from: Post.uuid(1)); _ = try k.open(d, from: Post.uuid(1)); var bad = d; bad[bad.count - 20] ^= 1
        #expect(throws: MailKey.Trouble.broken) { try k.open(bad, from: Post.uuid(1)) }; #expect(throws: MailKey.Trouble.broken) { try k.open(d, from: Post.uuid(2)) }
        #expect(throws: MailKey.Trouble.notANote) { try k.open(Data("hello".utf8), from: Post.uuid(1)) }
        #expect(try k.seal(MailNote(at: Date()), from: Post.uuid(1)) != d)
    }
    @Test func anOldNotePutBackIsNoNews() async throws {
        let p = try await Post.pair(); defer { p.done() }
        let names = p.notes.map(\.lastPathComponent), out = p["mini"].base.appending(path: "mailbox/out").path, its = names.first { FileManager.default.fileExists(atPath: out + "/" + $0) }, file = try #require(its)
        let u = p.drive.appending(path: MailCarrier.folderName).appending(path: file), old = try Data(contentsOf: u)
        p.hands.now += 400; await p.beat("mini") { $0.mains = false; $0.battery = 60 }; p["mini"].carrier.carryNow(); p["pro"].carrier.carryNow()
        #expect(await p.beat("pro")); let seen = try #require(await p["pro"].box.notes()["mini"]); #expect(seen.note.battery == 60)
        try old.write(to: u); p["pro"].carrier.carryNow(); #expect(await p.beat("pro") == false)
        #expect(await p["pro"].box.notes()["mini"] == seen); #expect(await p.state("pro", of: "mini") == .unreadable)
    }
    @Test func timeMakesANoteOld() {
        let t = Date(timeIntervalSince1970: 1_800_000_000); var n = MailNote(at: t); n.holds = 3600; var s = MailSeen(note: n, arrived: t)
        #expect(s.isCurrent(at: t + 5600) && !s.isCurrent(at: t + 5800)); s.note.life = .asleep; #expect(!s.isCurrent(at: t + 1))
    }
    @Test func aClockAheadDoesNotMakeANoteNewer() async throws {
        let p = try await Post.pair(); defer { p.done() }; let t = p.hands.now
        p.hands.now = t + 7200; await p.beat("mini") { $0.working = 1 }; p["mini"].carrier.carryNow(); p.hands.now = t + 200; p["pro"].carrier.carryNow(); await p.beat("pro")
        let s = try #require(await p["pro"].box.notes()["mini"]); #expect(s.note.working == 1 && s.note.at == t + 200)
    }
    @Test func writtenOnlyForNewsAndNotTooOften() {
        let p = try! Post(); defer { p.done() }; let t = p.hands.now, (n, g) = p.note(); let told = (glance: g, note: n)
        func due(_ after: Double, _ f: (inout MailNote) -> Void = { _ in }) -> Bool { let (n, g) = p.note(f); return Mailbox.isDue(n, g, told: told, wrote: t, now: t + after) }
        #expect(!due(200) && !due(3000) && due(3600)); #expect(!due(100) { $0.mains = false } && due(181) { $0.mains = false })
        #expect(!due(30) { $0.room = .no } && due(61) { $0.room = .no }); #expect(due(200) { $0.net = .hotspot }); #expect(due(200) { $0.awakeUntil = t + 5000 })
    }
    @Test func aKeyThatNobodyGaveIsNotTaken() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("mini", 2, knows: [("pro", 1)]); try await p.add("pro", 1, knows: [("mini", 2)])
        let k = MailKey(), f = MailKeyFact(id: k.id, round: 9, made: 5), word = f.args.merging(["uuid": .string(Post.uuid(1)), "every_mac": true, "active": true, "k": .string(k.bytes.base64EncodedString())]) { $1 }
        // Any program with SSH access could say this. The Mac it names is asked, and says no.
        await #expect(throws: Failure.self) { try await p["mini"].box.heard(word) }; #expect(p["mini"].keys.count == 0); #expect(await p["mini"].box.report().on == false)
        await #expect(throws: Failure.self) { try await p["mini"].box.heard(word.merging(["uuid": .string(Post.uuid(7))]) { $1 }) }
    }
    /// One Mac that is somebody else's by now gives a key with the last number there is. The others could never change theirs again.
    @Test func aRoundFarAheadIsRefusedAndAMillionIsNotTheEnd() async throws {
        let p = try await Post.pair(); defer { p.done() }; let was = p["mini"].keys.ids, k = MailKey(), f = MailKeyFact(id: k.id, round: 999_999, made: 5)
        let word = f.args.merging(["uuid": .string(Post.uuid(1)), "every_mac": true, "active": true, "k": .string(k.bytes.base64EncodedString())]) { $1 }
        p.liar = { _, _ in Answer(req: "", data: .object(f.args.merging(["yes": true, "every_mac": true]) { $1 })) }
        await #expect(throws: Failure.self) { try await p["mini"].box.heard(word) }; #expect(p["mini"].keys.ids == was); p.liar = nil
        try await p["mini"].box.newKey(); #expect(p["mini"].keys.ids != was); #expect(MailKeyFact(.object(MailKeyFact(id: k.id, round: 1_000_000, made: 5).args)) != nil)
    }
    @Test func switchedOffByHandStaysOff() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)]); try await p.add("mini", 2, knows: [("pro", 1)])
        try await p["mini"].box.set(on: false, everyMac: false); try await p["pro"].box.set(on: true, everyMac: true); await p.share("pro", "mini")
        #expect(await p["mini"].box.report().on == false); #expect(await p.state("pro", of: "mini") == .off)
    }
    @Test func onForThisMacOnlyGivesTheKeyAndNoMore() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)]); try await p.add("mini", 2, knows: [("pro", 1)])
        try await p["pro"].box.set(on: true, everyMac: false); #expect(await p.state("pro", of: "mini") == .needsKey); await p.share("pro", "mini")
        #expect(p["mini"].keys.count == 1); #expect(await p["mini"].box.report().on == false)
    }
    @Test func twoKeysBecomeOne() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)]); try await p.add("mini", 2, knows: [("pro", 1)])
        try await p["pro"].box.set(on: true, everyMac: false); p.hands.now += 60; try await p["mini"].box.set(on: true, everyMac: false)
        await p.share("mini", "pro"); await p.share("pro", "mini"); await p.round()
        for (a, b) in [("pro", "mini"), ("mini", "pro")] { #expect(await p.state(a, of: b) == .ready); #expect(p[a].keys.count == 1) }
        #expect(p.notes.count == 2)         // the note under the earlier name was taken away
    }
    @Test func aThirdMacGetsTheKeyByWayOfOne() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2), ("air", 3)]); try await p.add("mini", 2, knows: [("pro", 1)]); try await p.add("air", 3, knows: [("pro", 1)])
        try await p["mini"].box.set(on: true, everyMac: true); await p.share("mini", "pro"); await p.share("pro", "air")
        #expect(await p["air"].box.report().on); #expect(p["air"].keys.count == 1)
    }
    @Test func aRemovedMacReadsNothingNew() async throws {
        let p = try await Post.pair(); defer { p.done() }
        try await p["pro"].ctx.config.update { $0.peers = [] }; p.hands.now += 400; await p.beat("pro"); p["pro"].carrier.carryNow(); await p.beat("pro"); p["mini"].carrier.carryNow()
        #expect(await p.beat("mini") == false); #expect(p.notes.count == 2); let old = await p["mini"].box.notes()["pro"]; #expect(old.map { $0.note.at < p.hands.now } == true)
        // It asks for the new key and does not get it: it is no longer on the list.
        await p.share("mini", "pro"); #expect(p["pro"].keys.count == 1)
    }
    /// The owner's Mac C got the key from B. A read its note, so A knows that it has the key.
    @Test func aMacThatGotTheKeyElsewhereIsCountedToo() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2), ("air", 3)]); try await p.add("mini", 2, knows: [("pro", 1), ("air", 3)]); try await p.add("air", 3, knows: [("pro", 1), ("mini", 2)])
        try await p["pro"].box.set(on: true, everyMac: true); await p.share("pro", "mini"); await p.share("mini", "air"); await p.beat("air"); p["air"].carrier.carryNow(); p["pro"].carrier.carryNow(); await p.beat("pro")
        #expect(await p.state("pro", of: "air") == .ready); let old = try #require(p["pro"].keys.ids.first)
        try await p["pro"].ctx.config.update { $0.peers.removeAll { $0.id == "air" } }
        p["pro"].keys.locked = true; p.hands.now += 400; await p.beat("pro"); #expect(await p["pro"].box.report().state == .keyTrouble); p["pro"].keys.locked = false; #expect(p["pro"].keys.ids == [old])      // tried again until it worked
        await p.beat("pro"); #expect(p["pro"].keys.count == 1 && p["pro"].keys.ids != [old])
    }
    @Test func everyMacAlsoReachesOneThatOnlyHadTheKey() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)]); try await p.add("mini", 2, knows: [("pro", 1)])
        try await p["pro"].box.set(on: true, everyMac: false); await p.share("pro", "mini"); #expect(await p["mini"].box.report().on == false)
        try await p["pro"].box.set(on: true, everyMac: true); await p.share("pro", "mini"); #expect(await p["mini"].box.report().on)
        // Also one whose own key is the older one and stays.
        let q = try Post(); defer { q.done() }; try await q.add("pro", 1, knows: [("mini", 2)]); try await q.add("mini", 2, knows: [("pro", 1), ("air", 3)]); try await q.add("air", 3, knows: [("mini", 2)])
        try await q["pro"].box.set(on: true, everyMac: false); await q.share("pro", "mini"); q.hands.now += 60; try await q["air"].box.set(on: true, everyMac: true); await q.share("air", "mini"); #expect(await q["mini"].box.report().on)
        await q.share("mini", "air"); #expect(q["air"].keys.ids == q["pro"].keys.ids)
        #expect(!p.words.contains { $0.args["on"] != nil })         // the way over SSH takes that name out
    }
    @Test func offWithALockedKeychainStillTakesTheNoteAway() async throws {
        let p = try await Post.pair(); defer { p.done() }; let m = p["pro"], h = p.hands
        let again = Mailbox(m.ctx, base: m.base, keys: m.keys, uuid: m.uuid, account: { "one" }, clock: { h.now }) { _, _, _ in throw CancellationError() }
        m.keys.locked = true; try await again.set(on: false, everyMac: false); m.carrier.carryNow(); #expect(p.notes.count == 1)
    }
    @Test func manyThingsAtOnceEndAsTheLastOneSaid() async throws {
        let p = try await Post.pair(); defer { p.done() }; let box = p["pro"].box
        await withTaskGroup(of: Void.self) { g in for i in 0..<30 { g.addTask { switch i % 5 { case 0: await p.beat("pro"); case 1: await p.share("mini", "pro"); case 2: try? await box.newKey(); case 3: await p.share("pro", "mini"); default: await p.beat("mini") } } } }
        await p.share("pro", "mini"); await p.share("mini", "pro"); await p.round(); #expect(p["pro"].keys.ids == p["mini"].keys.ids && p["pro"].keys.count == 1); #expect(p.notes.count == 2)
        try await box.set(on: false, everyMac: false); await p.beat("pro"); p["pro"].carrier.carryNow(); #expect(p.notes.count == 1)
    }
    @Test func offTakesTheNoteAway() async throws {
        let p = try await Post.pair(); defer { p.done() }
        try await p["pro"].box.set(on: false, everyMac: false); p["pro"].carrier.carryNow(); #expect(p.notes.count == 1); #expect(await p["pro"].box.notes().isEmpty)
        await p.beat("pro"); #expect(await p["pro"].box.report() == MailboxReport(on: false, state: .off, everyMac: false, wrote: nil, macs: [.init(id: "mini", title: "Mini", state: .ready, seen: nil)]))
        try await p["pro"].box.set(on: true, everyMac: false); await p.round(); #expect(p.notes.count == 2)
    }
    @Test func sleepIsWrittenAtOnce() async throws {
        let p = try await Post.pair(); defer { p.done() }; p.hands.now += 5
        var (n, _) = p.note(); n.life = .asleep; n.because = .lid; await p["mini"].box.leaving(n); p["mini"].carrier.carryNow(); p["pro"].carrier.carryNow(); #expect(await p.beat("pro"))
        let s = try #require(await p["pro"].box.notes()["mini"]); #expect(s.note.life == .asleep && s.note.because == .lid && !s.isCurrent(at: p.hands.now))
    }
    @Test func anotherAppleAccountIsNamedAsSuch() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)], account: "one"); try await p.add("mini", 2, knows: [("pro", 1)], account: "two")
        try await p["pro"].box.set(on: true, everyMac: true); await p.share("pro", "mini"); #expect(await p.state("pro", of: "mini") == .otherAccount); await p.share("mini", "pro"); #expect(await p.state("mini", of: "pro") == .otherAccount)
        #expect(!p.words.contains { $0.args["account"]?.string == "one" })
    }
    @Test func anOlderAppIsNamedAsSuch() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)]); try await p["pro"].box.set(on: true, everyMac: true)
        p.liar = { _, _ in Answer(req: "", outcome: .notDone, text: "", error: Failure(.usage, "There is no command called “mailbox-word”. Nothing was done.")) }
        await p["pro"].box.offer("mini", Post.uuid(2)); #expect(await p.state("pro", of: "mini") == .older)
    }
    @Test func theAppAndTheKeychainAreNamedWhenTheyAreMissing() async throws {
        let p = try Post(); defer { p.done() }; try await p.add("pro", 1, knows: [("mini", 2)]); let box = p["pro"].box; p["pro"].keys.locked = true
        await #expect(throws: Failure.self) { try await box.set(on: true, everyMac: true) }; #expect(await box.report().state == .off); p["pro"].keys.locked = false
        try await box.set(on: true, everyMac: true); #expect(await box.report().state == .starting); p.hands.now += 100; #expect(await box.report().state == .waitingForApp)
        p.hands.now = Date(); try await box.set(on: true, everyMac: true); await p.beat("pro"); p["pro"].carrier.carryNow(); #expect(await box.report().state == .waitingForMacs)
    }
    @Test func aRestartGoesOnWithTheSameKeyAndCounter() async throws {
        let p = try await Post.pair(); defer { p.done() }; let m = p["pro"], h = p.hands
        let again = Mailbox(m.ctx, base: m.base, keys: m.keys, uuid: m.uuid, account: { "one" }, clock: { h.now }) { _, _, _ in throw CancellationError() }
        #expect(await again.notes()["mini"] != nil); let r = await again.report(); #expect(r.on && r.macs.first?.state == .ready); #expect(m.keys.count == 1)
    }
    @Test func twoBeatsAMinuteKeepOneSmallFile() async throws {
        let p = try await Post.pair(); defer { p.done() }
        for i in 0..<40 { p.hands.now += 400; await p.beat("pro") { $0.mains = i % 2 == 0 }; p["pro"].carrier.carryNow() }
        #expect(p.notes.count == 2); #expect(try FileManager.default.contentsOfDirectory(atPath: p["pro"].base.appending(path: "mailbox/out").path).count == 1)
    }
}

struct MailCarrierTests {
    private func rig(_ drive: Bool = true) throws -> (URL, URL, MailPlace) {
        let f = FileManager.default.temporaryDirectory.appending(path: "carry-" + UUID().uuidString), d = f.appending(path: "Drive"); try FileManager.default.createDirectory(at: drive ? d : f, withIntermediateDirectories: true)
        let p = MailPlace(f.appending(path: "base")); try p.prepare(); return (f, d, p)
    }
    private let mine = String(repeating: "a", count: 24) + ".note", other = String(repeating: "b", count: 24) + ".note"
    private func said(_ p: MailPlace) -> MailCarried? { p.load(MailCarried.self, p.carried) }
    @Test func saysWhyItCannot() throws {
        let (f, d, p) = try rig(false); defer { try? FileManager.default.removeItem(at: f) }; try p.save(MailErrand(on: true, mine: mine, others: [], drop: []), to: p.errand)
        let c = MailCarrier(base: f.appending(path: "base"), drive: d, hasDrive: { true }); defer { c.stop() }; c.carryNow(); #expect(said(p)?.state == .noDrive)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500]); c.carryNow(); #expect(said(p)?.state == .notAllowed)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path); c.carryNow(); #expect(said(p)?.state == .ok)
        let out = MailCarrier(base: f.appending(path: "base"), drive: d, hasDrive: { false }); defer { out.stop() }; out.carryNow(); #expect(said(p)?.state == .noDrive)
    }
    @Test func carriesOnlyItsOwnNamesAndSmallFiles() throws {
        let (f, d, p) = try rig(); defer { try? FileManager.default.removeItem(at: f) }; let box = d.appending(path: MailCarrier.folderName); try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: box.appending(path: "Holiday.txt")); try Data(count: 20_000).write(to: box.appending(path: other)); try Data("sealed".utf8).write(to: p.out(mine))
        try p.save(MailErrand(on: true, mine: mine, others: [other, "../../x"], drop: ["Holiday.txt", "../Drive/\(MailCarrier.folderName)/Holiday.txt"]), to: p.errand)
        let c = MailCarrier(base: f.appending(path: "base"), drive: d, hasDrive: { true }); defer { c.stop() }; c.carryNow()
        #expect(try Data(contentsOf: box.appending(path: mine)) == Data("sealed".utf8)); #expect(FileManager.default.fileExists(atPath: box.appending(path: "Holiday.txt").path)); #expect(!FileManager.default.fileExists(atPath: p.in(other).path))
        try Data("small".utf8).write(to: box.appending(path: other)); c.carryNow(); #expect(try Data(contentsOf: p.in(other)) == Data("small".utf8)); #expect(said(p)?.dropped == [])
    }
    @Test func aFolderOfTheOwnersInItsPlaceStays() throws {
        let (f, d, p) = try rig(); defer { try? FileManager.default.removeItem(at: f) }; let box = d.appending(path: MailCarrier.folderName), film = box.appending(path: mine).appending(path: "film.mov")
        try FileManager.default.createDirectory(at: film.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("film".utf8).write(to: film); try Data("mine".utf8).write(to: box.appending(path: other)); try Data("sealed".utf8).write(to: p.out(mine))
        try p.save(MailErrand(on: false, mine: nil, others: [], drop: [mine, other]), to: p.errand); let c = MailCarrier(base: f.appending(path: "base"), drive: d, hasDrive: { true }); defer { c.stop() }; c.carryNow()
        #expect(FileManager.default.fileExists(atPath: film.path) && FileManager.default.fileExists(atPath: box.appending(path: other).path))
        try p.save(MailErrand(on: true, mine: mine, others: [], drop: []), to: p.errand); c.carryNow(); #expect(said(p)?.state == .failed && FileManager.default.fileExists(atPath: film.path))
    }
    @Test func aNoteThatWasTakenAwayIsPutBack() throws {
        let (f, d, p) = try rig(); defer { try? FileManager.default.removeItem(at: f) }; let u = d.appending(path: MailCarrier.folderName).appending(path: mine); try Data("sealed".utf8).write(to: p.out(mine))
        try p.save(MailErrand(on: true, mine: mine, others: [], drop: []), to: p.errand); let c = MailCarrier(base: f.appending(path: "base"), drive: d, hasDrive: { true }); defer { c.stop() }; c.carryNow()
        try FileManager.default.removeItem(at: u); c.carryNow(); #expect(FileManager.default.fileExists(atPath: u.path))
    }
    /// No beat, no timer: the folder itself says that something came.
    @Test func hearsOfANewNoteByItself() async throws {
        let (f, d, p) = try rig(); defer { try? FileManager.default.removeItem(at: f) }; try p.save(MailErrand(on: true, mine: mine, others: [other], drop: []), to: p.errand)
        let c = MailCarrier(base: f.appending(path: "base"), drive: d, hasDrive: { true }); defer { c.stop() }; c.carryNow()
        try Data("new".utf8).write(to: d.appending(path: MailCarrier.folderName).appending(path: other), options: .atomic)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: p.in(other).path) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(try Data(contentsOf: p.in(other)) == Data("new".utf8))
    }
    @Test func aFileMovedOutToTheCloudIsKnownByItsMark() { #expect(MailCarrier.isAway(0x4000_0020) && !MailCarrier.isAway(0x20)) }
    @Test func aRefusalIsKnownThroughItsWrapping() {
        #expect(MailCarrier.isRefusal(POSIXError(.EPERM))); #expect(!MailCarrier.isRefusal(POSIXError(.ENOSPC)))
        #expect(MailCarrier.isRefusal(NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 1)])))
    }
}
