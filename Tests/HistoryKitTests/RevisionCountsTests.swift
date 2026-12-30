import Foundation
import HelperCore
import Testing
@testable import HistoryKit

struct RevisionCountsTests {
    private static func item(_ key: Int64) -> UsageItem {
        UsageItem(key: key, at: 1_776_000_000, provider: .claude, model: "amber", project: nil, chat: "park", run: "branch",
                  grade: 1, written: 1_776_000_010, tokens: UsageTokens(newInput: 438, output: 57))
    }

    @Test(arguments: ["at", "model", "project", "chat", "fast", "tokens", "seen", "bits", "ran"])
    func oneColumn(_ column: String) async throws {
        let m = try await UsageMac(); try await m.count()
        let store = await m.engine.usageCounter().store, w = store.words
        try await store.change { d in
            let mac = try w.id("one", d), first = try SavedRequest(Self.item(71), w, d)
            try w.put(first, key: 71, ran: 1, ownSignIn: false, mac: mac, own: true, folder: 0, account: 0, d)
            let before = try #require(try d.run("SELECT rev FROM usage_copy").first?["rev"]?.int)
            #expect(before > 0 && w.causes.sets == ["new": 1])
            var next = first
            switch column {
            case "at": next.at -= 1
            case "model": next.model = try w.id("mint", d)
            case "project": next.project = try w.id("Brook", d)
            case "chat": next.chat = try w.id("pond", d)
            case "fast": next.fast = true
            case "tokens": next.tokens.thinking = 3
            case "seen": next.seen += 1
            case "bits": next.grade = 2
            default: break
            }
            try w.put(next, key: 71, ran: column == "ran" ? 2 : 1, ownSignIn: false, mac: mac, own: true,
                      folder: 0, account: 0, copiedIn: column == "chat" ? "park" : nil, d)
            let after = try #require(try d.run("SELECT rev FROM usage_copy").first?["rev"]?.int)
            #expect(after > before)
            #expect(w.causes.sets == ["new": 1, column: 1])
            #expect(w.causes.total == 2)
            // An identical sighting asks for a revision but writes nothing.
            try w.put(next, key: 71, ran: 1, ownSignIn: false, mac: mac, own: true, folder: 0, account: 0, d)
            #expect(try d.run("SELECT rev FROM usage_copy").first?["rev"]?.int == after)
            #expect(w.causes.total == 2)
        }
    }

    @Test func runAloneAndAnUnnamedDifference() async throws {
        // The earlier sighting supplies run and date together. The copy correction also changes chat.
        let a = SavedRequest(at: 1, provider: 2, model: 3, project: 4, chat: 5, run: 6, tokens: .init(), seen: 7, grade: 1, told: false, advice: false, fast: false)
        var b = a, c = a, counts = RevisionCounts(); b.run += 1; c.provider += 1
        counts.rise(a, b, changed: true); counts.rise(a, c, changed: true)
        #expect(counts.sets == ["run": 1] && counts.other == 1 && counts.total == 2)
    }

    @Test func everyRiseCountsOnce() async throws {
        let m = try await UsageMac(); try await m.count()
        let store = await m.engine.usageCounter().store, w = store.words
        try await store.add([(Self.item(2), "")], from: "peer") { _ in }
        try await store.change { d in
            #expect(w.causes.total == 0)
            let mac = try w.id("one", d), sample = try w.id(UsageRoot.sampleFolder, d), folder = try w.id("codex:default", d)
            for k in [Int64(1), 3, 4] { try w.put(Self.item(k), mac: mac, own: true, folder: k == 3 ? sample : folder, account: 0, d) }
            try d.run("CREATE TEMP TABLE before AS SELECT key,rev FROM usage_copy WHERE rev>0")
            let start = w.causes.total
            for k in Int64(1)...5 {
                var i = Self.item(k)
                if k == 1 { i.written = i.at + 20; i.grade = 2; i.tokens.output += 1 }
                try w.put(i, mac: mac, own: true, folder: folder, account: 0, d)
            }
            let rises = try d.run("SELECT count(*) n FROM usage_copy c LEFT JOIN before b USING(key) WHERE c.rev>coalesce(b.rev,0)").first?["n"]?.int
            let counts = w.causes
            #expect(rises == 4)
            #expect(Int64(counts.sets.values.reduce(0, +) + counts.other - start) == rises)
            #expect(counts.sets == ["new": 4, "ran": 1, "tokens+seen+bits": 1] && counts.other == 1)
            #expect(counts.byColumn == ["new": 4, "ran": 1, "tokens": 1, "seen": 1, "bits": 1])
        }
        try await store.sumHours(me: "one")
        #expect(try await store.db.get("usage_rev_causes") == "new:4,ran:1,tokens+seen+bits:1,other:1")
        #expect(try await RevisionCounts.saved(store.db).total == 7)
    }

    @Test func oneRequestCountsOnceAndOnlyWhenItGoesAgain() async throws {
        let m = try await UsageMac(); try m.write([reply("one", "2026-05-01T10:00:00Z")]); try await m.count()
        let store = await m.engine.usageCounter().store, w = store.words
        let row = try #require(try await store.db.run("SELECT path,mark FROM usage_file").first), path = try #require(row["path"]?.string)
        guard case .blob(let data)? = row["mark"] else { Issue.record("mark"); return }
        let mark = try JSONDecoder().decode(UsageMark.self, from: data)
        func item(_ key: Int64) -> UsageItem { var i = Self.item(key); i.project = "Park"; i.chat = "copy"; i.run = "copy"; return i }
        try await store.add([(item(2), "")], from: "peer") { _ in }
        try await store.change { d in
            let mac = try w.id("one", d), sample = try w.id(UsageRoot.sampleFolder, d), folder = try w.id("claude:default", d)
            for k in [Int64(3), 4] { try w.put(item(k), mac: mac, own: true, folder: k == 3 ? sample : folder, account: 0, d) }
            // Its own folder and a new figure at once.
            let start = w.causes; var i = item(3); i.tokens.thinking = 3
            try w.put(i, mac: mac, own: true, folder: folder, account: 0, d)
            #expect(w.causes.total == start.total + 1 && w.causes.other == start.other)
            #expect(w.causes.sets["tokens"] == 1)
        }
        // Another project and another chat for a request of another Mac and one of ours.
        try await store.db.run("CREATE TEMP TABLE was AS SELECT * FROM usage_copy")
        let start = try await store.change { _ in w.causes }
        let found = UsageStore.Reread(projects: [2: ("Park", "Brook"), 4: ("Park", "Brook")], copies: [2: ("copy", "home"), 4: ("copy", "home")])
        #expect(try await store.saveAgain(path, mark, found, me: "one"))
        let moved = try await store.db.run("SELECT key FROM usage_request WHERE chat=(SELECT id FROM usage_name WHERE text='home') AND project=(SELECT id FROM usage_name WHERE text='Brook') ORDER BY key")
        #expect(moved.compactMap { $0["key"]?.int } == [2, 4])
        let counts = try await store.change { _ in w.causes }
        let rows = try await store.db.run("SELECT key FROM usage_copy c JOIN was USING(key,mac) WHERE c.rev<>was.rev").compactMap { $0["key"]?.int }
        #expect(rows == [4] && counts.other == start.other + rows.count && counts.total == start.total + rows.count)
    }

    @Test func saveAndRollBackWithTheHours() async throws {
        let m = try await UsageMac(), db = m.context.db; try await m.count()
        let store = await m.engine.usageCounter().store, w = store.words
        try await store.change { d in try w.put(Self.item(71), mac: try w.id("one", d), own: true, folder: 0, account: 0, d) }
        await #expect(throws: CancellationError.self) {
            try await store.change { d -> Void in _ = try w.nextRev(d); throw CancellationError() }
        }
        try await db.run("CREATE TEMP TRIGGER stop BEFORE INSERT ON usage_hour BEGIN SELECT raise(ABORT,'stop'); END")
        await #expect(throws: Database.SQLError.self) { try await store.sumHours(me: "one") }
        #expect(try await db.get("usage_rev_causes") == nil)
        let pending = try await store.change { d in try w.causes.includingSaved(d) }
        #expect(pending.total == 1 && pending.sets == ["new": 1])
        try await db.run("DROP TRIGGER stop"); try await store.sumHours(me: "one")
        #expect(try await db.get("usage_rev_causes") == "new:1")
        #expect(try await store.change { _ in w.causes.total } == 0)
        let next = UsageStore(db: db); try await next.prepare()
        try await next.change { d in try next.words.withdraw(99, d) }
        #expect(try await db.run("SELECT * FROM usage_dirty").isEmpty)
        try await next.sumHours(me: "one")
        #expect(try await db.get("usage_rev_causes") == "new:1,other:1")
        #expect(try await RevisionCounts.saved(db).total == 2)
        try await db.run("CREATE TEMP TRIGGER no_write BEFORE UPDATE ON kv WHEN new.k='usage_rev_causes' BEGIN SELECT raise(ABORT,'again'); END")
        try await next.sumHours(me: "one"); try await db.run("DROP TRIGGER no_write")
        for bad in ["seen:4,unknown:1", "bits:-3", "new:9223372036854775807", "new:2,new:1", "new+bits:3"] {
            try await db.set("usage_rev_causes", bad); #expect(try await RevisionCounts.saved(db).total == 0)
        }
    }
}
