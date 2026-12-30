import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HistoryKit

/// What a search may miss is said, and what an older version left out comes back by itself. Every chat here is made up.
@Suite struct SearchGapsTests {
    static func line(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self) + "\n" }
    static func asked(_ chat: String, _ id: String, _ t: String, at: String = "2025-01-01T00:05:00Z") -> String { line(["type": "user", "uuid": id, "sessionId": chat, "turnOrigin": "human", "cwd": "/repo/Park", "timestamp": at, "message": ["role": "user", "content": t]]) }
    /// `tool`: what follows is a call, so these are words between two calls.
    static func said(_ chat: String, _ id: String, _ t: String, tool: Bool = false, at: String = "2025-01-01T00:10:00Z") -> String {
        line(["type": "assistant", "uuid": "u" + id, "sessionId": chat, "timestamp": at, "message": ["id": id, "role": "assistant", "model": "amber", "stop_reason": tool ? "tool_use" : "end_turn", "content": [["type": "text", "text": t]]]])
    }
    /// As the version before left it: the message is known, its words are not.
    private func makeOld(_ f: Fixture, _ word: String) async throws {
        try await f.context.db.run("DELETE FROM history_fts WHERE history_fts MATCH ?", [.text(word)]); try await f.context.db.set("history_version", "2")
        #expect(try await f.find(word).isEmpty)
    }
    private let hash = MaskTests.commit

    @Test func whatAnOlderVersionLeftOutComesBack() async throws {
        let f = try Fixture(); try f.write(Self.asked("s", "p", "Draw the orchard") + Self.said("s", "a", "The lighthouse is drawn. Commit \(hash).")); #expect(await f.index() == 1); #expect(try await f.engine.pastGaps().isEmpty)
        try await makeOld(f, "lighthouse"); let new = HistoryEngine(f.context, roots: [f.directory], rest: 0)
        #expect(try await new.search("orchard", limit: 5).count == 1, "what was known is found meanwhile"); #expect(try await new.pastGaps() == [PastGap(.reading, 0)]); #expect(try await new.pastRead() == false); #expect(await new.backlog()?.isLeft == true, "so the helper goes on by itself")
        let saved = try await new.find(copies: CopySearch(words: "lighthouse"), here: [], titles: [:]); #expect(!saved.complete)
        #expect(await new.index(deadline: 60) == 1); #expect(try await new.search("lighthouse", limit: 5).count == 1); #expect(try await new.pastGaps().isEmpty); #expect(try await new.pastRead()); #expect(await new.index(deadline: 60) == 0, "once")
    }
    /// Its original is gone, so what was left out stays out, and that is said and not waited for.
    @Test func whatCannotComeBackIsSaid() async throws {
        let f = try Fixture(), gone = f.directory.appending(path: "gone.jsonl"); try f.write(Self.asked("s", "p", "Draw the orchard")); try f.write(Self.asked("g", "p", "Draw the harbour") + Self.said("g", "a", "The lighthouse is drawn. Commit \(hash)."), to: gone); #expect(await f.index() == 2)
        try await makeOld(f, "lighthouse"); try FileManager.default.removeItem(at: gone); let new = HistoryEngine(f.context, roots: [f.directory], rest: 0); _ = await new.index(deadline: 60)
        #expect(try await new.search("harbour", limit: 5).count == 1); #expect(try await new.pastGaps() == [PastGap(.gone, 1)]); #expect(try await new.pastRead(), "nothing is waited for")
        #expect(try await f.context.db.run("SELECT 1 x FROM history_files WHERE complete IS NOT 1").isEmpty)
        let saved = try await new.find(copies: CopySearch(words: "lighthouse"), here: [], titles: [:]); #expect(!saved.complete && saved.note == "1 chat was only partly read, and the original file is gone.", "\(saved.note ?? "")")
        // The same file comes back, with the same size and date: it is read.
        try f.write(Self.asked("g", "p", "Draw the harbour") + Self.said("g", "a", "The lighthouse is drawn. Commit \(hash)."), to: gone); let at = try await f.context.db.run("SELECT modified FROM history_files WHERE path LIKE '%gone.jsonl'").first?["modified"]?.double ?? 0
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: at)], ofItemAtPath: gone.path); _ = await new.index(deadline: 60); #expect(try await new.search("lighthouse", limit: 5).count == 1); #expect(try await new.pastGaps().isEmpty)
    }
    @Test func aChatThatCannotBeReadIsSaid() async throws {
        let f = try Fixture(), shut = f.directory.appending(path: "shut.jsonl"); try f.write(Self.asked("s", "p", "Draw the orchard")); try f.write(Self.asked("t", "p", "Draw the harbour"), to: shut)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: shut.path); _ = await f.engine.index(deadline: 60)
        #expect(try await f.engine.pastGaps() == [PastGap(.files, 1)]); #expect(try await f.find("orchard").count == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: shut.path); _ = await f.engine.index(deadline: 60); #expect(try await f.engine.pastGaps().isEmpty); #expect(try await f.find("harbour").count == 1)
    }
    /// A line too long to read counts only when somebody's words could be in it.
    @Test func aLineTooLongIsSaidUnlessAToolWroteIt() async throws {
        let big = String(repeating: "word ", count: 1_100_000)
        for (words, gaps) in [(false, []), (true, [PastGap(.parts, 1)])] {
            let f = try Fixture(), long = words ? Self.asked("s", "q", big) : #"{"type":"user","sessionId":"s","uuid":"q","message":{"role":"user","content":[{"tool_use_id":"x","type":"tool_result","content":"\#(big)"}]}}"# + "\n"
            try f.write(Self.asked("s", "p", "Draw the orchard") + long + Self.said("s", "a", "The lighthouse is drawn.")); #expect(await f.index() == 1); #expect(try await f.engine.pastGaps() == gaps); #expect(try await f.find("lighthouse").count == 1)
        }
    }

    /// 100 last answers as agents write them, with a word of its own in each. A third name a commit in full.
    static func answers() -> [(word: String, hash: String?, text: String)] {
        var r = DamagedLineTests.Dice(s: 7); func hex(_ n: Int) -> String { String((0..<n).map { _ in "0123456789abcdef".randomElement(using: &r)! }) }
        let plain = ["The beds are drawn and the paths meet at the gate.", "All 212 tests pass on the mini in 41 seconds.", "I checked the light and the dark picture; both are right.", "What I did not test: the page with more than 1,000 rows.", "The gate opened twice because two timers were running. Now there is one.", "Changed: `Sources/Park/Gate.swift`, `Tests/ParkTests/GateTests.swift`.", "Next I would look at the pond, which still reloads on every step.", "- the list scrolls without a jump\n- the title is cut at one line\n- the empty page says what to do", "It costs about 3 ms for each row, measured five times.", "Nothing was pushed."]
        let commits = ["Last commit: `H`.", "Commit H on `night-park`.", "Committed as `H`, not pushed.", "| Step | Commit |\n|---|---|\n| gate | H |", "The branch is at H.", "Last commit H (tests pass).", "`H` is the last commit.", "Joined up to H.", "Stand: H", "git show H says the same."]
        return (0..<100).map { i in
            let word = "zq" + String(i, radix: 26).map { String(UnicodeScalar(97 + Int(String($0), radix: 26)!)!) }.joined() + "marker"; var parts = (0..<Int.random(in: 4...10, using: &r)).map { _ in plain.randomElement(using: &r)! }; var hash: String?
            if i % 3 == 0 { let h = hex(40); hash = h; parts.append(commits[i / 3 % commits.count].replacingOccurrences(of: "H", with: h)) }
            if i % 25 == 7 { let h = hex(64); hash = h; parts.append("SHA-256 of the archive: \(h)") }; if i % 50 == 11 { parts.append("Signed with \(MaskTests.long) for the test.") }; if i % 50 == 23 { parts.append("Also `testThatTheGateOpensOnlyOnceAfterTheUserClicksOnIt`.") }; if i % 50 == 31 { parts.append("Token counting is right again; write to someone@example.com.") }
            parts.insert("The \(word) is done.", at: Int.random(in: 0...1, using: &r)); return (word, hash, parts.joined(separator: "\n\n"))
        }
    }
    static func size(_ db: Database) async throws -> Int { try await db.run("VACUUM"); let r = try await db.run("SELECT (SELECT page_count FROM pragma_page_count)*(SELECT page_size FROM pragma_page_size) n"); return Int(r.first?["n"]?.int ?? 0) }

    /// With what stands between: prompts, and the short words before a call.
    @Test func aHundredLastAnswers() async throws {
        let f = try Fixture(), all = Self.answers(), before = all.filter { Clean.allowed($0.text) }.count
        for (i, a) in all.enumerated() { try f.write(Self.asked("c\(i)", "p", "Please look at the \(a.word.dropLast(6))gate and say what is wrong with it. It opened twice this morning.") + Self.said("c\(i)", "a", a.text), to: f.directory.appending(path: "c\(i).jsonl")) }
        #expect(await f.index() == 100); var found = 0, hashes = 0
        for a in all { if try await f.find(a.word).count == 1 { found += 1 }; if let h = a.hash { if try await !f.find(h).isEmpty { hashes += 1 } } }
        let after = try await Self.size(f.context.db); let texts = Set(all.filter { !Clean.allowed($0.text) }.map(\.word))
        for w in texts { try await f.context.db.run("DELETE FROM history_fts WHERE history_fts MATCH ?", [.text(w)]) }
        try await f.context.db.run("INSERT INTO history_fts(history_fts) VALUES('optimize')"); let small = try await Self.size(f.context.db)
        print("MEASURED answers before \(before) after \(found), hashes \(hashes) of \(all.filter { $0.hash != nil }.count), bytes before \(small) after \(after)")
        #expect(found == 100); #expect(hashes >= 30); #expect(try await f.find(MaskTests.long).isEmpty); #expect(try await f.find("someone").isEmpty)
    }

    /// What an agent says between its calls is not looked through, because the index would grow by more than half. This is what it would cost: 60 chats of 4 turns, 14 calls in each, words before 6 of them.
    @Test func whatWordsBetweenCallsWouldCost() async throws {
        var r = DamagedLineTests.Dice(s: 11), sizes: [Int] = [], reads: [Double] = [], texts = [0, 0]
        let words = Self.answers().flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
        func text(_ n: Int) -> String { (0..<n).map { _ in words.randomElement(using: &r)! }.joined(separator: " ") }
        let chats = (0..<60).map { c in (0..<4).map { t in (ask: text(Int.random(in: 15...70, using: &r)), steps: (0..<6).map { _ in text(Int.random(in: 8...30, using: &r)) }, end: text(Int.random(in: 80...220, using: &r))) } }
        for with in [false, true] {
            let f = try Fixture(); for (c, turns) in chats.enumerated() {
                try f.write(turns.enumerated().map { t, x in texts[with ? 1 : 0] += x.ask.utf8.count + x.end.utf8.count + (with ? x.steps.reduce(0) { $0 + $1.utf8.count } : 0)
                    return Self.asked("chat-\(c)-0000-7000-8000-000000000001", "p\(t)", x.ask) + (with ? x.steps.enumerated().map { Self.said("chat-\(c)-0000-7000-8000-000000000001", "s\(t)-\($0)", $1) }.joined() : "") + Self.said("chat-\(c)-0000-7000-8000-000000000001", "a\(t)", x.end) }.joined(), to: f.directory.appending(path: "c\(c).jsonl")) }
            let empty = try await { _ = try await f.engine.pastRead(); return try await Self.size(f.context.db) }(); let from = ProcessInfo.processInfo.systemUptime
            #expect(await f.index() == 60); reads.append(ProcessInfo.processInfo.systemUptime - from); sizes.append(try await Self.size(f.context.db) - empty)
        }
        print("MEASURED between: text \(texts[0]) then \(texts[1]), index \(sizes[0]) then \(sizes[1]), reading \(reads[0]) s then \(reads[1]) s"); #expect(sizes[1] > sizes[0])
    }
}
