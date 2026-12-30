import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HistoryKit

/// A search reads over the connection that only reads, so it does not wait for whoever writes, and it has what was written a moment ago.
@Suite(.serialized) struct SearchAsideTests {
    private func line(_ text: String, _ id: String, _ session: String = "s1") -> String {
        #"{"type":"user","uuid":"\#(id)","sessionId":"\#(session)","turnOrigin":"human","timestamp":"2026-05-01T10:00:00.000Z","message":{"role":"user","content":"\#(text)"}}"#
    }
    private func watched(_ m: UsageMac) async throws -> Task<Void, Never> {
        while await m.engine.index(deadline: 60) > 0 {}; await m.engine.recent(every: 3600); let t = Task { await m.engine.watchChats() }
        for _ in 0..<500 { if await m.engine.watch != nil { return t }; try await Task.sleep(for: .milliseconds(20)) }; Issue.record("not watched"); return t
    }

    @Test func itAnswersWhileSomebodyWrites() async throws {
        let m = try await UsageMac(); try m.write([line("Arbeitsspeicher verbraucht Reservoir Bildschirm", "a", "de")], "de.jsonl"); try m.write([line("Нашли утечку памяти в кэше", "b", "ru")], "ru.jsonl"); while await m.engine.index(deadline: 60) > 0 {}
        var other: OpaquePointer?; #expect(sqlite3_open(m.folder.appending(path: "db.sqlite").path, &other) == SQLITE_OK); defer { sqlite3_exec(other, "ROLLBACK", nil, nil, nil); sqlite3_close(other) }
        #expect(try await m.engine.search("Reservoir", limit: 5).count == 1)       // the first question opens the connection, over the one that writes
        // One holds the database, and our own connection for writing is taken as well.
        #expect(sqlite3_exec(other, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK); let db = m.context.db, busy = Task { try? await db.transaction { _ in } }; try await Task.sleep(for: .milliseconds(100))
        let t = ProcessInfo.processInfo.systemUptime
        for q in ["Arbeitsspeicher", "peicher brauch eservoir ildsch", "утечка"] { #expect(try await m.engine.search(q, limit: 5).count == 1, "\(q)") }
        #expect(try await m.engine.past("Arbeitsspeicher Bildschirm", project: nil, skip: nil, limit: 5).count == 1); #expect(ProcessInfo.processInfo.systemUptime - t < 3, "the writer waits for five seconds")
        sqlite3_exec(other, "ROLLBACK", nil, nil, nil); await busy.value
        // And it still cannot write.
        let side = try await m.engine.usageCounter().store.side.open(db)
        await #expect(throws: (any Error).self) { try await side.run("DELETE FROM history_messages") }; await #expect(throws: (any Error).self) { try await side.run("CREATE TEMP TABLE x(a)") }
        #expect(try await db.run("SELECT 1 x FROM history_messages").count == 2)
    }
    /// Several words are looked for in one go. Word for word it must find what looking for each by itself found.
    @Test func longerWordsAreTheSameAsLookedForOneByOne() async throws {
        let m = try await UsageMac(); var g = SystemRandomNumberGenerator(); let parts = ["spei", "cher", "schirm", "brauch", "voir", "kan", "mor", "gan", "tex", "ния", "пам", "ять", "кэш", "утеч", "ذاكر", "ال", "ة", "x_y", "9", "é"]
        func word() -> String { (0..<Int.random(in: 2...4, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined() }
        let words = (0..<400).map { _ in word() }
        for c in 0..<12 { try m.write((0..<40).map { line((0..<12).map { _ in words.randomElement(using: &g)! }.joined(separator: " "), "\(c)-\($0)", "w\(c)") }, "w\(c).jsonl") }; while await m.engine.index(deadline: 60) > 0 {}
        let db = m.context.db, side = try await m.engine.usageCounter().store.side.open(db); var wider = 0
        for _ in 0..<60 {
            let q = SearchText.words((0..<Int.random(in: 1...6, using: &g)).map { _ in let w = words.randomElement(using: &g)!; return String(w.dropFirst(Int.random(in: 0...2, using: &g)).prefix(7)) }.joined(separator: " "))
            for isEmpty in [true, false] { let a = try await Self.before(q, isEmpty: isEmpty, db), b = try await WordIndex.history.wider(q, isEmpty: isEmpty, db), c = try await WordIndex.history.wider(q, isEmpty: isEmpty, side); #expect(a == b && b == c, "\(q.map(\.text))"); if a != nil { wider += 1 } }
        }
        #expect(wider > 30)
    }
    /// As it was: every word by itself.
    private static func before(_ q: [SearchText.Word], isEmpty: Bool, _ db: Database) async throws -> WordIndex.Question? {
        var all: WordIndex.Question = [], isWider = false, looked = 0
        for w in q {
            var ways = [[w]]
            if w.isSigns { if isEmpty, w.signs > 2 { let p = WordIndex.parts(w.text); if p.count > 1 { ways = [p]; isWider = true } } }
            else if isEmpty || !w.isASCII {
                let f = SearchText.folded(w.text), cut = w.isASCII ? f : WordIndex.shorter(f); guard cut.count >= (w.isASCII ? 4 : 3), let first = cut.unicodeScalars.first?.value else { all.append(ways); continue }
                looked += 1; if looked > 4 { all.append(ways); continue }
                let from = first < 0x80 ? (cut.utf8.contains { $0 < 58 } ? "0" : "a") : String(Unicode.Scalar(first & ~0xFF).map(Character.init) ?? "a"), to = first < 0x80 ? "{" : String(Unicode.Scalar((first & ~0xFF) + 0x100).map(Character.init) ?? "{")
                var found: [String] = []; for t in ["history_words", "history_fts"] {
                    try await db.run("CREATE VIRTUAL TABLE IF NOT EXISTS temp.\(t)_vocab USING fts5vocab(main,\(t),row)")
                    found += try await db.run("SELECT term FROM temp.\(t)_vocab WHERE term>=? AND term<? AND term LIKE ? ORDER BY doc DESC LIMIT 12", [.text(from), .text(to), .text("%" + cut + "%")]).compactMap { $0["term"]?.string }
                }
                if w.isASCII, f.utf8.count >= 32, f.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) { found += (7...12).map { String(f.prefix($0)) } }
                for x in Set(found).subtracting([f]).sorted() { ways.append([SearchText.Word(text: x, signs: 0)]); isWider = true }
            }
            all.append(ways)
        }
        return isWider ? all : nil
    }
    /// Somebody asked a moment ago, so what is new is not read for each question. But an empty answer is only given when there really is nothing.
    @Test func nothingFoundIsLookedForOnceMore() async throws {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); let watching = try await watched(m); defer { watching.cancel() }
        for i in 0..<6 {
            try await Task.sleep(for: .milliseconds(900)); try m.append(line("Paint the violet door\(i)x", "d\(i)") + "\n")
            #expect(try await m.engine.search("door\(i)x", limit: 3).count == 1); let before = await m.engine.askedReads
            #expect(try await m.engine.search("harbour", limit: 3).count == 1); #expect(await m.engine.askedReads == before, "what is found is given at once")
            try await Task.sleep(for: .milliseconds(90)); try m.append(line("Count the lantern number\(i)x", "n\(i)") + "\n"); let byPast = i % 2 == 0
            #expect(try await byPast ? m.engine.past("lantern number\(i)x", project: nil, skip: nil, limit: 3).count == 1 : m.engine.search("number\(i)x", limit: 3).count == 1, "written while the rest after the last look was not over")
        }
        // Somebody types words that nobody ever said.
        try await Task.sleep(for: .milliseconds(900)); let before = await m.engine.askedReads, t = ProcessInfo.processInfo.systemUptime
        for _ in 0..<40 { #expect(try await m.engine.search("qqqzzz", limit: 3).isEmpty); try await Task.sleep(for: .milliseconds(25)) }
        // Where there was nothing to read the rest is a tenth of a second, as it always was, and the one look more comes after 0.4 s at the earliest. Not one for each question.
        let took = ProcessInfo.processInfo.systemUptime - t, looks = await m.engine.askedReads - before; #expect(Double(looks) <= 2 + took * (10 + 2.5), "\(looks) in \(took) s")
    }
    /// Two who ask in the same moment have the same answer.
    @Test func whoeverAsksWhileItIsReadWaitsForIt() async throws {
        let m = try await UsageMac(); try m.write([line("Harbour lights", "a")]); let watching = try await watched(m); defer { watching.cancel() }
        for i in 0..<8 {
            try await Task.sleep(for: .milliseconds(900)); try m.append(line("Count the lantern number\(i)x", "n\(i)") + "\n"); let e = m.engine
            let all = try await withThrowingTaskGroup(of: Int.self) { g in for k in 0..<6 { g.addTask { try await k % 2 == 0 ? e.search("number\(i)x", limit: 3).count : e.past("lantern number\(i)x", project: nil, skip: nil, limit: 3).count } }; return try await g.reduce(into: []) { $0.append($1) } }
            #expect(all == [1, 1, 1, 1, 1, 1], "round \(i)")
        }
    }
}
