@testable import BackupKit
import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
@testable import SyncKit
import Testing

/// An app that is updated, and one that is new: what several parts added to the database works together, is done once, and nothing is switched on by it. All chats are made up.
@Suite struct UpdatedTests {
    private struct NoKeys: MailKeyKeeping { func save(_ k: Data, as id: String) throws { Issue.record("The mailbox wrote a key.") }; func load(_ id: String) throws -> Data? { nil }; func remove(_ id: String) {} }
    private final class Mac {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        init() throws {
            let p = base.appending(path: "chats"); try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
            for (chat, folder, n) in [("aaaa", "Park", 100), ("bbbb", "Lake", 1000)] {
                let d = #"{"type":"assistant","sessionId":"chat-\#(chat)-0001","cwd":"\#(base.path)/\#(folder)","timestamp":"2025-05-01T10:10:00Z","message":{"id":"m\#(chat)","model":"claude-opus-4-8","usage":{"input_tokens":\#(n),"output_tokens":7},"stop_reason":"end_turn","content":[{"type":"text","text":"Look north."}]}}"# + "\n"
                try Data(d.utf8).write(to: p.appending(path: "chat-\(chat)-0001.jsonl"))
            }
        }
        deinit { try? FileManager.default.removeItem(at: base) }
        /// The helper starts: its own connection, its own engine.
        func start() async throws -> (engine: HistoryEngine, context: HelperContext) {
            let file = base.appending(path: "config.json"); if absent(file) { try Wire.encoder().encode(Config(macID: "here", macTitle: "Here")).write(to: file) }
            let c = HelperContext(config: try ConfigStore(url: file), db: try Database(path: base.appending(path: "test.sqlite").path)), e = HistoryEngine(c, roots: [base.appending(path: "chats")], rest: 0)
            _ = await e.index(deadline: 60); #expect(await e.indexFailures == 0); #expect(await e.joinRuns(nil, deadline: 60) == false); return (e, c)
        }
        static func by(_ g: UsageGroup, _ e: HistoryEngine) async throws -> [String: Int] {
            let q = UsageQuery(.custom, from: Date(timeIntervalSince1970: 1_735_689_600), to: Date(timeIntervalSince1970: 1_767_225_600), by: g, zone: "UTC"), r = try await e.usage(q, prices: nil, macs: [:], now: Date())
            return Dictionary(r.rows.map { ($0.title, $0.figures.tokens.total) }) { $0 + $1 }
        }
    }
    private func allOff(_ c: HelperContext, _ base: URL, isNew: Bool = false) async throws {
        let store = SetupStore(c.db); try await store.prepare(existing: !isNew); var h = HistoryPlan(try await store.choices()); h.narrow(try await store.marks())
        #expect(!h.on); #expect(!h.keepsHere); #expect(h.place == nil); #expect(h.backup == nil)
        let carry = await CarryPlan.read(c.db); #expect(!carry.on); #expect(carry.takes.isEmpty)
        let box = Mailbox(c, base: base, keys: NoKeys(), uuid: "A", account: { nil }) { _, _, _ in Issue.record("The mailbox asked another Mac."); throw CancellationError() }
        let r = await box.report(); #expect(!r.on); #expect(r.state == .off)
        let vpn = await c.config.value.proxy; #expect(!vpn.enabled); #expect(vpn.kind == "none"); #expect(vpn == ProxyConfig())
    }

    @Test func aNewMacHasEverythingOff() async throws {
        let m = try Mac(), (_, c) = try await m.start(); try await allOff(c, m.base, isNew: true)
    }
    @Test func anOlderDatabaseIsBroughtUpOnceAndNothingIsSwitchedOn() async throws {
        let m = try Mac(); var was: [String: Int] = [:]
        do {
            let (e, c) = try await m.start(); was = try await Mac.by(.project, e); #expect(was == ["Park": 107, "Lake": 1007])
            // As the version before these parts left it.
            for t in try await c.db.run("SELECT name FROM sqlite_master WHERE type='table' AND (name='usage_work' OR name GLOB 'project_*' OR name GLOB 'kept_*' OR name GLOB 'records_*')").compactMap({ $0["name"]?.string }) { try await c.db.run("DROP TABLE \(t)") }
            try await c.db.run("DELETE FROM kv WHERE k IN ('usage_work','usage_gravity','carry.plan','mailbox') OR k GLOB 'records.*'")
        }
        let (e, c) = try await m.start(), n = "SELECT count(*) n,sum(new_input+output) t FROM usage_work"; #expect(try await Mac.by(.project, e) == was); #expect(try await Mac.by(.chat, e).values.sorted() == [107, 1007])
        #expect(try await c.db.run(n).first?["t"]?.int == 1114); #expect(try await c.db.get("usage_work") == "done"); try await allOff(c, m.base)
        // A choice and a clear on the updated one, and another start: neither is lost, and nothing is counted a second time.
        _ = try await e.organise(.make(ProjectSpec(name: "Garden"), folders: ["Park"], chats: []), by: Chosen(by: .person, who: "", at: Date()), isDry: false)
        let (again, d) = try await m.start(); #expect(try await Mac.by(.project, again) == ["Garden": 107, "Lake": 1007]); #expect(try await d.db.run(n).first?["n"]?.int == 2)
        let records = RecordsStore(db: d.db, base: m.base, macID: "here"), gone = try await records.clear(.tokens, mark: try await records.preview(.tokens).mark)
        #expect(try await Mac.by(.project, again).isEmpty); #expect(try await d.db.run(n).first?["n"]?.int == 0)
        try await records.restore(gone.id); #expect(try await Mac.by(.project, again) == ["Garden": 107, "Lake": 1007])
        let (last, l) = try await m.start(); #expect(try await Mac.by(.project, last) == ["Garden": 107, "Lake": 1007]); #expect(try await l.db.run("SELECT count(*) n FROM usage_request").first?["n"]?.int == 2); try await allOff(l, m.base)
    }
}
