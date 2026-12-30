import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Numbers that are the same in every run with the same seed.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed + 1) &* 0xD1B5_4A32_D192_ED03; state ^= state >> 29 }
    mutating func next() -> UInt64 { state &+= 0x9E37_79B9_7F4A_7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    mutating func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &self) }
}

extension RecoveryTests {
    /// Chats as sync, a backup that was put back, a crash and a full drive leave them, in any order: grown, half a line, cut short, written anew, renamed, back as they were
    /// with their old dates, two files of one session, gone. In between saves fail in the middle, somebody holds the database, and helpers end. When all of that is over, what is known of the
    /// files that are there is what a helper finds that sees them for the first time, no request is there twice, and nobody says that something waits.
    @Test(arguments: 0..<10) func whateverHappensToTheFilesTheEndIsRight(seed: Int) async throws {
        var dice = Dice(seed), told: [String] = []; let m = try await UsageMac(), db = m.context.db, roots = [UsageRoot(url: m.chats, folder: "claude:default")]
        let other = try Database(path: m.folder.appending(path: "db.sqlite").path); try await db.run("PRAGMA busy_timeout=20")
        func start() -> HistoryEngine { HistoryEngine(m.context, roots: [m.chats], usage: roots, home: m.home, rest: 0) }
        var engine = start(), clock = Date(timeIntervalSinceNow: -86_000), last = 0, names = 0, isHeld = false
        var files: [String: (session: Int, data: Data, rest: Data, date: Date)] = [:], kept: [(name: String, session: Int, data: Data, date: Date)] = []
        func lines(_ n: Int, _ session: Int) -> Data {
            var out = ""
            for _ in 0..<n { last += 1; let t = "2026-05-01T1\(last / 3600):\(String(format: "%02d", last / 60 % 60)):\(String(format: "%02d", last % 60))"
                out += #"{"type":"user","uuid":"u\#(last)","sessionId":"s\#(session)","timestamp":"\#(t).000Z","message":{"role":"user","content":"Paint the w\#(last)x wall\#(last % 7 == 0 ? String(repeating: " and the gate", count: 400) : "")"}}"# + "\n" + reply("\(last)", t + "Z", new: last, session: "s\(session)") + "\n" }
            return Data(out.utf8)
        }
        func put(_ name: String, date: Date? = nil) throws {
            let f = m.chats.appending(path: name); clock += Double(1 + dice.roll(20)); if let date { files[name]!.date = date } else { files[name]!.date = clock }
            // Half of them in place, as a tool writes, the others as sync does: a new file under the same name.
            if dice.roll(2) == 0, let h = try? FileHandle(forWritingTo: f) { try h.truncate(atOffset: 0); try h.write(contentsOf: files[name]!.data); try h.close() } else { try files[name]!.data.write(to: f, options: .atomic) }
            try m.date(name, files[name]!.date)
        }
        for step in 0..<90 {
            let name = files.keys.sorted().randomElement(using: &dice), what = dice.roll(13)
            switch what {
            case 0, 1: names += 1; let s = dice.roll(6), n = "c\(names).jsonl"; guard !files.values.contains(where: { $0.session == s }) else { fallthrough }; files[n] = (s, lines(1 + dice.roll(12), s), Data(), clock); try put(n)
            case 2, 3, 4: guard let name else { break }; var f = files[name]!; f.data += f.rest; f.rest = Data(); var new = lines(1 + dice.roll(8), f.session)
                if dice.roll(3) == 0 { let cut = new.count - dice.roll(min(300, new.count)); f.rest = Data(new.suffix(from: cut)); new = Data(new.prefix(cut)) }; f.data += new; files[name] = f; try put(name)
            case 5: guard let name else { break }; let f = files[name]!; kept.append((name, f.session, f.data, f.date))
            case 6: guard let name, dice.roll(2) == 0 else { break }; files[name]!.data = Data(files[name]!.data.prefix(dice.roll(files[name]!.data.count + 1))); files[name]!.rest = Data(); try put(name)
            case 7: guard let name, dice.roll(2) == 0 else { break }; files[name]!.data = lines(1 + dice.roll(10), files[name]!.session); files[name]!.rest = Data(); try put(name)
            case 8: guard let name else { break }; names += 1; let to = "r\(names).jsonl"; try FileManager.default.moveItem(at: m.chats.appending(path: name), to: m.chats.appending(path: to)); files[to] = files.removeValue(forKey: name)
            case 9: guard let k = kept.randomElement(using: &dice) else { break }; files[k.name] = (k.session, k.data, Data(), k.date); try put(k.name, date: k.date)
            case 10: guard let name else { break }; names += 1; let to = "d\(names).jsonl"; files[to] = files[name]!; try put(to)
            case 11: guard let name, dice.roll(3) == 0 else { break }; try FileManager.default.removeItem(at: m.chats.appending(path: name)); files[name] = nil
            default: engine = start(); for p in SaveHealth.Part.allCases { db.saving.set(p, failed: false) }          // the next helper begins with a memory of its own
            }
            told.append("\(step):\(what) \(name ?? "")")
            // The trouble comes and goes: no page more than so many, or somebody else holds the database.
            switch dice.roll(9) {
            case 0: let pages = try await db.run("PRAGMA page_count").first?.values.first?.int ?? 0; try await db.run("PRAGMA max_page_count=\(pages + Int64(dice.roll(12)))"); told.append("full")
            case 1: if !isHeld { try await other.run("BEGIN IMMEDIATE"); isHeld = true; told.append("held") }
            case 2, 3, 4: try await db.run("PRAGMA max_page_count=1000000"); if isHeld { try await other.run("COMMIT"); isHeld = false }; told.append("well")
            default: break
            }
            let c = await engine.usageCounter()
            switch dice.roll(7) {
            case 0, 1: _ = try? await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, atMost: dice.roll(3) == 0 ? 1 : .max); told.append("count")
            case 2, 3: _ = await engine.index(deadline: 60); told.append("index")
            case 4: if let name = files.keys.sorted().randomElement(using: &dice), let f = UsageFiles.one(m.chats.appending(path: name).path, roots) { try? await c.changed([f]); told.append("changed \(name)") }
            case 5: await engine.indexRecent(); told.append("recent")
            default: break
            }
        }
        try await db.run("PRAGMA max_page_count=1000000"); if isHeld { try await other.run("COMMIT") }
        func settle(_ e: HistoryEngine) async throws {
            let c = await e.usageCounter(); for _ in 0..<20 { if try await !c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0) { break } }
            for _ in 0..<20 { if await e.index(deadline: 60) == 0 { break } }; await e.indexRecent()
        }
        try await settle(engine); let story = Comment(rawValue: "seed \(seed): " + told.joined(separator: ", "))
        #expect(db.saving.failures.isEmpty, story); #expect(await !engine.usageCounter().isBehind, story); #expect(await !engine.couldNotSave, story); #expect(await !engine.cannotRead, story); #expect(try await engine.pastRead(), story)

        let clean = try await UsageMac("clean"), first = HistoryEngine(clean.context, roots: [m.chats], usage: roots, home: m.home, rest: 0); try await settle(first); let new = clean.context.db
        let asked = "SELECT r.key||' '||r.at||' '||m.text||' '||c.text||' '||n.text||' '||new_input||' '||output t FROM usage_request r JOIN usage_name m ON m.id=r.model JOIN usage_name c ON c.id=r.chat JOIN usage_name n ON n.id=r.run"
        func texts(_ d: Database, _ sql: String, _ v: [Database.Value] = []) async throws -> [String] { try await d.run(sql, v).compactMap { $0["t"]?.string } }
        let wanted = try await texts(new, asked), found = try await texts(db, asked); #expect(Set(wanted).isSubset(of: Set(found)), story)
        #expect(found.count <= last, story); #expect(try await db.run("SELECT sum(requests) n FROM usage_hour").first?["n"]?.int ?? 0 == Int64(found.count), story)
        let total = try await engine.usage(UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), zone: "UTC"), prices: nil, macs: [:], now: Date()).total; #expect(total.requests == found.count && total.tokens.output == 5 * found.count, story)
        // Each session is told from its newest file. One whose newest file has gone keeps what was known of it.
        let words = "SELECT m.mid||' '||m.kind||' '||m.author||' '||coalesce(f.body,'-') t FROM history_messages m LEFT JOIN history_fts f ON f.rowid=m.seq WHERE m.run=? ORDER BY m.seq"; var compared = 0
        for r in try await new.run("SELECT id,path FROM history_runs") {
            guard let id = r["id"], let path = r["path"]?.string, let mine = try await db.run("SELECT path FROM history_runs WHERE id=?", [id]).first?["path"]?.string else { Issue.record("A session is missing. \(story)"); continue }
            guard mine == path else { #expect(!FileManager.default.fileExists(atPath: mine), "\(id): \(mine) and not \(path). \(story)"); continue }
            compared += 1; #expect(try await texts(db, words, [id]) == texts(new, words, [id]), "\(id) \(story)")
        }
        #expect(compared > 0 || files.isEmpty, story); #expect(try await db.run("SELECT count(*) n FROM history_fts WHERE rowid NOT IN (SELECT seq FROM history_messages)").first?["n"]?.int == 0, story)
    }
}
