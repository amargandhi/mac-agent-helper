import Foundation
import HelperCore
import Testing
@testable import HistoryKit

struct PastSearchSameTests {
    private struct Dice {
        var state: UInt64 = 90421
        mutating func pick(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1; return Int(state >> 32) % n }
        static let words = [
            "sign", "signed", "signing", "signal", "signature", "build", "builder", "building", "map", "mapping", "road", "tree", "bridge", "ssh", "cache", "hub", "swift", "search", "server", "memory",
            "内存", "泄漏", "修复", "內存", "検索", "メモリ", "めもり", "サーバー", "메모리", "누수", "누수를", "утечка", "утечки", "память", "café", "cafe", "réseau", "Straße", "🚀", "👩🏽‍💻", "请看Hub", "swift内存", "cache検索"]
        mutating func text(_ n: Int, plain: Bool = false) -> String {
            (0..<n).map { _ in Self.words[pick(plain ? 20 : Self.words.count)] }.joined(separator: " ")
        }
    }
    private static func message(_ i: Int, _ run: String, _ text: String, _ d: isolated Database) throws {
        let id = Database.Value.int(Int64(i))
        try d.run("INSERT INTO history_messages(seq,run,mid,kind,author,at) VALUES(?1,?2,?1,'prompt','owner',?1)", [id, .text(run)])
        try d.run("INSERT INTO history_fts(rowid,body) VALUES(?,?)", [id, .text(text)])
    }
    private static func fill(_ db: Database) async throws {
        try await db.transaction { d in
            var dice = Dice()
            try d.run("INSERT INTO usage_name VALUES(101,'Park'),(102,'PARK'),(103,'Lac'),(104,'Été')")
            for i in 0..<60 {
                let run = Database.Value.text("run\(i)"), id = Database.Value.int(Int64(200 + i)), folder = ["park", "Lac", "ÉTÉ", "Hill"][dice.pick(4)]
                try d.run("INSERT INTO history_runs(id,tool,title,last_seen,project) VALUES(?,'codex',?,?,?)", [run, .text(dice.text(2)), id, .text(folder)])
                if i % 4 == 0 { try d.run("INSERT INTO history_claims VALUES(?,'done',?)", [run, .text(dice.text(5))]) }
                if i % 5 == 0 { continue }
                try d.run("INSERT INTO usage_name VALUES(?,?)", [id, run])
                let chat = Database.Value.int(Int64(200 + (i % 5 == 2 ? i - 1 : i)))
                for j in 0..<(i % 3 == 0 ? 2 : 1) {
                    let project = Database.Value.int(Int64(101 + (i + j) % 4))
                    try d.run("INSERT INTO usage_request VALUES(NULL,?,0,0,?,?,?,0,0,0,0,0,0,0,0,0,0)", [id, project, chat, id])
                    if i % 7 == 0 && j == 0 { try d.run("INSERT INTO project_place VALUES(?,?,104,0,'choice')", [chat, project]) }
                }
            }
            for i in 1...210 {
                let n = 2 + dice.pick(9)
                try message(i, "run\(i % 60)", dice.text(n, plain: i % 5 == 0), d)
            }
        }
        #expect(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        try await db.transaction { d in
            var dice = Dice(state: 403)
            for i in 211...250 { try message(i, "run\(i % 60)", dice.text(7), d) }
            try d.run("UPDATE history_messages SET author='agent' WHERE seq%19=0")
        }
        #expect(try await !WordIndex.history.isDone(db))
    }

    /// The old way and the new one, the whole answer: chats, order, words quoted, project, times and what was reported.
    /// `page`: also with a small first look, so that the search by chat has to go on from it.
    private static func compare(_ e: HistoryEngine, _ q: String, _ project: String?, _ skip: String?, _ looks: [(limit: Int, page: Int)]) async throws -> Int {
        let old = try await e.pastReference(q, project: project, skip: skip, limit: looks.map(\.limit).max() ?? 0)
        for (limit, page) in looks {
            let want = Array(old.prefix(limit)), got = try await e.past(q, project: project, skip: skip, limit: limit, page: page)
            let what = "\(q), \(project ?? "all"), skip \(skip ?? "none"), limit \(limit), page \(page)"
            #expect(got.map { "\($0.run) \($0.matched)" } == want.map { "\($0.run) \($0.matched)" }, "\(what)")
            #expect(got == want, "\(what)")
        }
        return old.count
    }
    @Test func sameAnswerForEveryLanguage() async throws {
        let f = try Fixture(); try await f.engine.prepare(); try await Self.fill(f.context.db)
        // Cleared: some chats whole, some of others only in part, and some where the chat has gone and its messages are still there.
        try await f.context.db.transaction { d in
            for i in [6, 17, 33] { try d.run("DELETE FROM history_messages WHERE run=?", [.text("run\(i)")]); try d.run("DELETE FROM history_runs WHERE id=?", [.text("run\(i)")]) }
            for i in [8, 21, 45] { try d.run("DELETE FROM history_messages WHERE run=? AND seq%2=0", [.text("run\(i)")]) }
            for i in [11, 40] { try d.run("DELETE FROM history_runs WHERE id=?", [.text("run\(i)")]) }
        }
        var dice = Dice(state: 831), found = 0
        let projects: [String?] = [nil, "park", nil, "été", "LAC", nil, "Hill", "Nowhere"]
        for i in 0..<240 {
            var q = dice.text(1 + i % 7, plain: i % 3 == 0)
            switch i % 8 {
            case 1: q = "\"" + q + "\""
            case 2: q += " zzqqa 謎謎謎"
            case 3: q = q.replacingOccurrences(of: " ", with: " / --") + "()*"
            case 4: q = "「" + q + "」 C++ a_b"
            case 5: q = q.uppercased() + " the and"
            default: break
            }
            let project = projects[dice.pick(projects.count)], skip = i % 2 == 0 ? "run\(dice.pick(60))" : nil
            found += try await Self.compare(f.engine, q, project, skip, [(1, 300), (3, 300), (10, 300), (50, 300), (3, 2), (10, 7), (50, 5), (50, 40)])
        }
        #expect(found > 1500)
    }
    /// More chats than one first look can hold. The project has none of them, a few, a tenth, a third or most.
    @Test func sameAnswerForEverySizeOfProject() async throws {
        let f = try Fixture(); try await f.engine.prepare()
        try await f.context.db.transaction { d in
            var dice = Dice(state: 77)
            let names = ["Nowhere", "Few", "Tenth", "Third", "Most"]
            for (i, n) in names.enumerated() { try d.run("INSERT INTO usage_name VALUES(?,?)", [.int(Int64(101 + i)), .text(n)]) }
            for i in 0..<500 {
                let place = i % 250 == 3 ? 1 : i % 10 == 4 ? 2 : i % 3 == 0 ? 3 : 4, id = Database.Value.int(Int64(1000 + i)), run = Database.Value.text("run\(i)")
                try d.run("INSERT INTO history_runs(id,tool,title,last_seen,project) VALUES(?,'codex',?,?,?)", [run, .text(dice.text(2)), id, .text(names[place])])
                if i % 9 == 0 { try d.run("INSERT INTO history_claims VALUES(?,'done',?)", [run, .text(dice.text(4))]) }
                if i % 6 == 5 { continue }              // not counted: known by its name in the index of chats alone
                try d.run("INSERT INTO usage_name VALUES(?,?)", [id, run])
                for k in 0..<3 { try d.run("INSERT INTO usage_request VALUES(NULL,?,0,0,?,?,?,0,0,0,0,0,0,0,0,0,0)", [.int(Int64(k)), .int(Int64(101 + (k == 2 && i % 25 == 0 ? 2 : place))), id, id]) }
            }
            for i in 1...3000 { let n = 3 + dice.pick(30); try Self.message(i, "run\(dice.pick(500))", dice.text(n, plain: i % 4 != 0), d) }
        }
        #expect(try await WordIndex.history.work(f.context.db, until: .infinity, rest: 0))
        var dice = Dice(state: 5), found: [String: Int] = [:]
        for i in 0..<48 {
            let q = dice.text(1 + i % 7, plain: i % 4 != 0) + (i % 5 == 0 ? " zzqqa" : ""), skip = i % 3 == 0 ? "run\(dice.pick(500))" : nil
            for project in [nil, "Nowhere", "Few", "Tenth", "Third", "Most"] {
                found[project ?? "all", default: 0] += try await Self.compare(f.engine, q, project, skip, [(1, 300), (10, 300), (50, 300), (10, 20)])
            }
        }
        #expect(found["Nowhere"] == 0 && found["Few", default: 0] > 20 && ["all", "Tenth", "Third", "Most"].allSatisfy { found[$0, default: 0] > 400 }, "\(found)")
    }
    /// A chat that was carried on in another file has the same messages at the same times. SQLite did not promise an order for these.
    /// Now the message that was read first comes first.
    @Test func equalMessagesComeInTheOrderTheyWereRead() async throws {
        let f = try Fixture(); try await f.engine.prepare()
        try await f.context.db.transaction { d in
            for i in 1...9 {
                try d.run("INSERT INTO history_runs(id,title) VALUES(?,'Made up')", [.text("run\(i)")])
                try d.run("INSERT INTO history_messages(seq,run,mid,kind,author,at) VALUES(?1,?2,?1,'prompt','owner',?3)", [.int(Int64(i)), .text("run\(i)"), .real(i > 6 ? 9 : 5)])
                try d.run("INSERT INTO history_fts(rowid,body) VALUES(?,'red rose by the gate')", [.int(Int64(i))])
            }
        }
        for q in ["rose gate", "rose gate zzqqa"] {
            for page in [300, 4] { #expect(try await f.engine.past(q, project: nil, skip: nil, limit: 9, page: page).map(\.run) == [7, 8, 9, 1, 2, 3, 4, 5, 6].map { "run\($0)" }) }
            #expect(Set(try await f.engine.pastReference(q, project: nil, skip: nil, limit: 9).map(\.run)).count == 9)
        }
    }
    @Test func equalRanksKeepTheirPageBeforeProjectAndTimeOrdering() async throws {
        let f = try Fixture(); try await f.engine.prepare()
        try await f.context.db.transaction { d in
            try d.run("INSERT INTO history_runs(id,title,project) VALUES('outside','Other','Lake'),('a','First','Park'),('b','Second','Park'),('c','Third','Lake'),('d','Fourth','Park')")
            // The request places c in Park even though its chat has no name.
            try d.run("INSERT INTO usage_name VALUES(101,'Park'),(102,'c')")
            try d.run("INSERT INTO usage_request VALUES(NULL,1,0,0,101,999,102,0,0,0,0,0,0,0,0,0,0)")
            let park = [299: "a", 300: "b", 301: "c", 302: "b", 600: "d", 601: "a"]
            for i in 1...601 { try Self.message(i, park[i] ?? "outside", "red rose by the gate", d) }
        }
        // Every rank is equal. A later page must neither win a tie nor change the
        // timestamp of a chat already found. The same holds for a partial match.
        for q in ["rose gate", "rose gate zzqqa"] {
            let old = try await f.engine.pastReference(q, project: "Park", skip: nil, limit: 4)
            #expect(old.map(\.run) == ["b", "a", "d", "c"])
            #expect(old.compactMap { $0.at?.timeIntervalSince1970 } == [300, 299, 600, 301])
            _ = try await Self.compare(f.engine, q, "Park", nil, [(1, 300), (4, 300), (4, 2)])
            _ = try await Self.compare(f.engine, q, "Park", "b", [(3, 300), (3, 2)])
        }
    }
    @Test func oneChatCannotHideAnother() async throws {
        let f = try Fixture(); try await f.engine.prepare()
        try await f.context.db.transaction { d in
            try d.run("INSERT INTO history_runs(id,title) VALUES('many','Many'),('other','Other')")
            for i in 1...400 { try Self.message(i, "many", "zebra", d) }
            try Self.message(401, "other", "Draw a zebra crossing by the gate", d)
            try Self.message(402, "missing", "zebra zebra zebra", d)
        }
        let hits = try await f.engine.past("zebra", project: nil, skip: nil, limit: 2)
        #expect(hits.map(\.run) == ["many", "other"])
    }
    @Test func heldCountsStemsOnlyOnce() async throws {
        let db = try Database(path: ":memory:")
        try await db.run("CREATE VIRTUAL TABLE sample_words USING fts5(body)")
        try await db.run("INSERT INTO sample_words VALUES('red red red'),('red rose'),('rose blue'),('blue green'),('green'),('red rose blue green')")
        let groups = Database.Value.blob(Data([0,0, 0,0, 1,0, 1,1]))
        let rows = try await db.run("SELECT helper_held(sample_words,?) n FROM sample_words WHERE sample_words MATCH 'red OR rose OR blue OR green' ORDER BY rowid", [groups])
        #expect(rows.compactMap { $0["n"]?.int } == [1, 1, 1, 1, 0, 2])
        for bytes in [Data([0]), Data([0,0,1,0])] {
            await #expect(throws: Database.SQLError.self) { _ = try await db.run("SELECT helper_held(sample_words,?) FROM sample_words WHERE sample_words MATCH 'red'", [.blob(bytes)]) }
        }
    }
}
