import Foundation
import Testing
import HelperCore
@testable import HelperServer

actor FakeMailbox: MailboxService {
    var asked: [String] = [], written: [MailNote] = [], left: [MailNote] = [], seen: [String: MailSeen] = [:], live: Set<String> = [], on = false, words: [[String: JSONValue]] = []
    func put(_ id: String, _ s: MailSeen) { seen[id] = s }
    func report() async -> MailboxReport { MailboxReport(on: on, state: on ? .ready : .off, everyMac: false, wrote: nil, macs: [.init(id: "mini", title: "Mini", state: seen["mini"] == nil ? .needsKey : .ready, seen: seen["mini"])]) }
    func set(on: Bool, everyMac: Bool) async throws { self.on = on; asked.append("\(on ? "on" : "off")\(everyMac ? " every" : "")") }
    func newKey() async throws { asked.append("key") }
    func beat(_ note: MailNote, _ glance: Glance, live: Set<String>) async -> Bool { written.append(note); self.live = live; return false }
    func leaving(_ note: MailNote) async { left.append(note) }
    func notes() async -> [String: MailSeen] { seen }
    func heard(_ word: [String: JSONValue]) async throws -> JSONValue { words.append(word); return ["wants": true] }
}
extension JSONValue: @retroactive ExpressibleByDictionaryLiteral { public init(dictionaryLiteral e: (String, JSONValue)...) { self = .object(Dictionary(e, uniquingKeysWith: { a, _ in a })) } }

struct MailboxTests {
    private func seen(_ at: Date) -> MailSeen { var n = MailNote(at: at); n.room = .yes; n.mains = false; n.battery = 55; n.net = .hotspot; n.spareBytes = 40_000_000_000; n.working = 2; return MailSeen(note: n, arrived: at) }
    @Test func theOwnerTurnsItOnAndAnAgentNeedsTheirWords() async throws {
        let f = FakeMailbox(), r = try await Rig(mailbox: f); defer { r.done() }
        #expect(await r.ask("mailbox", ["action": "on"]).error?.code == .ownerOnly); #expect(await f.asked.isEmpty)
        #expect(await r.ask("mailbox", ["action": "on", "every_mac": true, "owner_said": "turn on the mailbox"]).error == nil); #expect(await r.ask("mailbox", ["action": "off"]).error == nil)
        #expect(await r.ask("mailbox", ["action": "new-key"]).error?.code == .ownerOnly); #expect(await r.ask("mailbox", ["action": "off", "owner_said": "x"], as: Rig.app).error == nil)
        // The level it takes, and not a higher one the owner would then be asked for.
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "read"])], as: Rig.app).error == nil); #expect(await r.ask("mailbox", ["action": "on", "owner_said": "turn on the mailbox"]).error?.message.hasPrefix("Run tasks access required") == true)
        #expect(await f.asked == ["on every", "off", "off"]); #expect(await r.ask("mailbox", ["action": "sideways"], as: Rig.app).error?.code == .usage)
    }
    @Test func lookingIsAReadAndCarriesTheReport() async throws {
        let f = FakeMailbox(), r = try await Rig(mailbox: f); defer { r.done() }
        for a in [[:], ["action": "show"]] as [[String: JSONValue]] { let x = await r.ask("mailbox", a, id: "r_look"); #expect(try Wire.decode(MailboxReport.self, from: #require(x.data)).state == .off) }
        #expect(await r.ask("show", ["topic": "request", "id": "r_look"]).error?.code == .notFound)
    }
    @Test func aWordComesOnlyOverSSHAndIsNeverKept() async throws {
        let f = FakeMailbox(), r = try await Rig(mailbox: f); defer { r.done() }; let w: [String: JSONValue] = ["uuid": "x", "k": "c2VjcmV0"]
        #expect(await r.ask("mailbox-word", w).error?.code == .usage); #expect(await r.ask("mailbox-word", w, as: Rig.app).error != nil); #expect(await f.words.isEmpty)
        let a = await r.ask("mailbox-word", w, id: "r_word", as: Rig.far, via: "mini"); #expect(a.error == nil && a.data?["wants"]?.bool == true); #expect(await f.words == [w])
        #expect(await r.ask("show", ["topic": "request", "id": "r_word"]).error?.code == .notFound)
        for u in try FileManager.default.contentsOfDirectory(at: r.folder, includingPropertiesForKeys: nil) { if let d = try? Data(contentsOf: u) { #expect(d.range(of: Data("c2VjcmV0".utf8)) == nil) } }
    }
    @Test func aNoteStandsBesideWhatWasLastKnownAndNeverMakesAMacLive() async throws {
        let f = FakeMailbox(), r = try await Rig(mailbox: f); defer { r.done() }; await f.put("mini", seen(Date()))
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", takenAt: Date().addingTimeInterval(-9000), state: .lastKnown)]; await r.fill(); await r.hub.beatMail()
        func mini() async -> MacSnapshot? { await r.hub.fleet().macs.first { $0.id == "mini" } }
        #expect(await mini()?.mail?.note.battery == 55); #expect(await mini()?.state == .lastKnown); #expect(await f.live.isEmpty)
        #expect(await r.ask("show", ["topic": "macs"]).text.contains("hotspot")); #expect(await r.ask("fit").text.contains("Mini") == true)
        // It answers itself, so its note is not needed. And one older than the last reading says nothing.
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers(); await r.hub.beatMail(); #expect(await mini()?.mail == nil); #expect(await f.live == ["mini"])
        await f.put("mini", seen(Date().addingTimeInterval(-9000))); r.w.peers = [MacSnapshot(id: "mini", title: "Mini", state: .lastKnown)]; await r.hub.refreshPeers(); await r.hub.beatMail(); #expect(await mini()?.mail == nil)
    }
    @Test func theNoteHasNoTitlesFoldersOrAddresses() async throws {
        let f = FakeMailbox(), r = try await Rig(mailbox: f); defer { r.done() }
        r.w.agents = (0..<12).map { AgentRun(id: "chat-title-\($0)", pid: 5, tool: "claude", host: "Terminal", project: "Secret Film", startedAt: Date(), cpuPercent: 3, busy: true) }
        r.w.accounts = [AccountUsage(id: "claude/0123456789", provider: .claude, email: "person@example.com", organisation: "Org", plan: "Max", displayName: "Person", signedInOn: ["pro"], limits: Reading([LimitWindow(id: "week", title: "Week", usedPercent: 30, resetsAt: Date().addingTimeInterval(9000), durationSeconds: 604_800)], state: .live, source: "t"), forecasts: [])]
        await r.fill(); await r.hub.refreshAccounts(); await r.hub.beatMail(); let n = try #require(await f.written.last)
        #expect(n.jobs.count == 8 && n.working == 12 && n.limits == [.init(account: "claude/0123456789", window: "week", used: 30, resets: n.limits.first?.resets)]); #expect(n.limits.first?.left == 70)
        let t = String(decoding: Wire.bytes(n), as: UTF8.self); for w in ["Secret", "example.com", "Person", "Org", "Terminal", "chat-title", "Macintosh"] { #expect(!t.contains(w)) }
        #expect(try MailKeySize.fits(n))
        await r.hub.leaving(MacLife(state: .asleep, because: .lid, at: Date())); #expect(await f.left.last?.life == .asleep)
    }
}
enum MailKeySize { static func fits(_ n: MailNote) throws -> Bool { try Wire.encoder().encode(n).count < 8000 } }
