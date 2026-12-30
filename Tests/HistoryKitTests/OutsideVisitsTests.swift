import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What the tools say they used beside the counted requests. A chat whose hours are added up must be answered from those, not from its requests.
@Suite struct OutsideVisitsTests {
    private static let start = at("2026-05-01T09:00:00Z").timeIntervalSince1970, exit = UsageTokens(newInput: 9_000_000, cacheRead: 8_000_000, cacheWrite5m: 700_000, cacheWrite1h: 600_000, output: 5_000_000, thinking: 40_000)
    /// The question as it was at 30eda116: every request of every chat, all in one go.
    private static let original = """
        WITH chats AS (SELECT DISTINCT chat,began,until FROM usage_total WHERE until>=?1 AND until<?2)
        SELECT r.chat,m.text name,\(UsageStore.sums) FROM chats c CROSS JOIN usage_request r INDEXED BY usage_request_chat
          ON r.chat=c.chat AND r.at BETWEEN c.began-1 AND c.until+120 JOIN usage_name m ON m.id=r.model GROUP BY r.chat,r.model
        """

    /// Each chat has requests of two models over four hours, and an exit that says far more, so what is left over shows what was taken away.
    private func fill(_ m: UsageMac, chats: Int, requests: Int) async throws -> UsageStore {
        let store = await m.engine.usageCounter().store; try await m.engine.usageCounter().prepare(); let me = m.id
        try await store.change { db in
            let w = store.words, mac = try w.id(me, db), provider = try w.id("claude", db), models = [try w.id("amber", db), try w.id("mint", db)]
            for c in 0..<chats {
                let chat = try w.id("chat\(c)", db)
                for i in 0..<requests {
                    let at = Self.start + Double(i) * 14_000 / Double(requests)
                    try db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) VALUES(?,?,?,?,0,?,?,0,?,0,0,?,?,?,?,?,?)",
                               [.int(Int64(c * 100_000 + i + 1)), .real(at), .int(provider), .int(models[i % 7 == 0 ? 1 : 0]), .int(chat), .int(chat), .int(mac)] + [i % 11, i % 13, 2, 3, 5 + i % 3, 1].map { .int(Int64($0)) })
                }
                for model in models { try total(chat, model, mac, Self.start, Self.start + 14_400, db) }
            }
        }
        try await store.sumHours(me: me)
        try #require(try await m.context.db.get("usage_work") == "done"); try #require(try await m.context.db.run("SELECT 1 FROM usage_dirty").isEmpty)
        return store
    }
    private func total(_ chat: Int64, _ model: Int64, _ mac: Int64, _ began: Double, _ until: Double, _ db: isolated Database) throws {
        let t = Self.exit
        try db.run("INSERT OR REPLACE INTO usage_total(chat,model,mac,began,until,new_input,cache_read,write_5m,write_1h,output,thinking,searches,usd,rev) VALUES(?,?,?,?,?,?,?,?,?,?,?,0,1,1)",
                   [.int(chat), .int(model), .int(mac), .real(began), .real(until)] + [t.newInput, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h, t.output, t.thinking].map { .int(Int64($0)) })
    }
    private func ask(_ store: UsageStore, _ me: String, chat: String? = nil, model: String? = nil, _ db: isolated Database) throws -> UsageOutside? {
        let now = Date(timeIntervalSince1970: Self.start + 86400); var q = UsageQuery(.custom, from: Date(timeIntervalSince1970: Self.start - 86400), zone: "UTC"), extra: [UsageStore.ExitUse] = []
        q.chat = chat; q.model = model
        let coverage = UsageCoverage([.init(id: me, title: me, complete: true, to: now, state: .live)])
        return try store.outside(q, UsagePeriod(q, now: now), coverage, now, Pricer(nil), UsageStore.Lookup(), db, adding: &extra)
    }
    /// The answer now and the one of the original question, chat by chat and model by model.
    private func compare(_ store: UsageStore, _ me: String, _ chats: Int, _ what: String) async throws {
        try await store.db.reading { db in
            var old: [String: UsageTokens] = [:]
            for r in try db.run(Self.original, [.real(Self.start - 86400), .real(Self.start + 86400)]) { old["\(r["chat"]!.int!) \(r["name"]!.string!)"] = UsageStore.tokens(r) }
            #expect(old.count == chats * 2)
            for c in 0..<chats { for model in ["amber", "mint"] {
                let id = try #require(try db.run("SELECT id FROM usage_name WHERE text=?", [.text("chat\(c)")]).first?["id"]?.int), used = try #require(old["\(id) \(model)"])
                let left = try #require(try ask(store, me, chat: "chat\(c)", model: model, db)).figures.tokens, e = Self.exit
                #expect(left == UsageTokens(newInput: e.newInput - used.newInput, cacheRead: e.cacheRead - used.cacheRead, cacheWrite5m: e.cacheWrite - used.cacheWrite - (e.cacheWrite1h - used.cacheWrite1h),
                                            cacheWrite1h: e.cacheWrite1h - used.cacheWrite1h, output: e.output - used.output, thinking: e.thinking - used.thinking), "\(what), chat \(c), \(model)")
            } }
        }
    }

    @Test func sameAnswerAsTheOriginalQuestion() async throws {
        let m = try await UsageMac(), db = m.context.db; defer { withExtendedLifetime(m) {} }
        let store = try await fill(m, chats: 4, requests: 60), me = m.id
        try await compare(store, me, 4, "whole")
        // One hour of one chat changed and is not added up yet: its sums must not be used.
        _ = try await store.change { db in try db.run("UPDATE usage_request SET output=output+100 WHERE key=20") }
        try #require(try await !db.run("SELECT 1 FROM usage_dirty").isEmpty); try await compare(store, me, 4, "dirty")
        try await store.sumHours(me: me); try await compare(store, me, 4, "added up again")
        // The exit says less than the whole chat: it went on afterwards, or began before.
        try await store.change { db in
            let w = store.words, mac = try w.id(me, db), amber = try w.id("amber", db), mint = try w.id("mint", db)
            for model in [amber, mint] {
                try total(w.id("chat1", db), model, mac, Self.start, Self.start + 5000, db)
                try total(w.id("chat2", db), model, mac, Self.start + 6000, Self.start + 14_400, db)
            }
        }
        try await compare(store, me, 4, "partial")
        // Before the hours are added up by chat there is nothing to read them from.
        try await db.set("usage_work", "0"); try await compare(store, me, 4, "unready")
    }
    /// Two exits of one chat with times that overlap: each time is looked up, and the chat's requests are added for both, as before in one list by chat.
    @Test func overlappingTimesReadBothParts() async throws {
        let m = try await UsageMac(); defer { withExtendedLifetime(m) {} }
        let store = try await fill(m, chats: 1, requests: 60), me = m.id
        try await store.change { db in try total(store.words.id("chat0", db), store.words.id("mint", db), store.words.id(me, db), Self.start + 3000, Self.start + 14_400, db) }
        try await compare(store, me, 1, "overlapping")
    }

    @Test func cleanChatsAreNotReadRequestByRequest() async throws {
        let m = try await UsageMac(), db = m.context.db; defer { withExtendedLifetime(m) {} }
        let store = try await fill(m, chats: 64, requests: 1024), me = m.id
        func visits(_ f: @Sendable (isolated Database) throws -> Void) async throws -> Int {
            let v = StatementVisits(); await db.watch(v)
            do { try await db.reading(f) } catch { await db.watch(nil); throw error }
            await db.watch(nil)
            try #require(v.loops > 0 && v.rows.values.reduce(0, +) > 0, "This SQLite does not say what it reads, so nothing was shown.")
            return v.rows.filter { $0.key.hasPrefix("usage_request") }.values.reduce(0, +)
        }
        let now = try await visits { db in let chats = try ask(store, me, db)?.chats; #expect(chats == 64) }
        #expect(now > 0 && now <= 256, "\(now) requests looked at")
        // The same count has to notice the question as it was.
        let old = try await visits { db in try db.run(Self.original, [.real(Self.start - 86400), .real(Self.start + 86400)]) }
        #expect(old >= 64 * 1024, "\(old) requests looked at")
    }
}
