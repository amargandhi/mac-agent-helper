#if !DEBUG
import Foundation
import Testing
import HelperCore
@testable import HistoryKit

/// Old and new in turns, in processor time, on made-up text. Only on request: AGENTHELPER_BENCH=1, release, `--filter AskMeasure`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTHELPER_BENCH"] == "1")) struct AskMeasure {
    static func cpu() -> Double { var o = rusage(); getrusage(RUSAGE_SELF, &o); func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }; return s(o.ru_utime) + s(o.ru_stime) }
    struct Dice { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double((s >> 11) & ((1 << 53) - 1)) / Double(1 << 53) } }

    /// 100,000 messages of about 200 MB in 7,142 chats with 400,000 requests. One chat is in the project Rare, a tenth in Tenth, the others in Park.
    @Test func questions() async throws {
        var dice = Dice(s: 7)
        var w = try String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8).split(separator: "\n").map { $0.lowercased() }.filter { (3...9).contains($0.count) && $0.utf8.allSatisfy { (97...122).contains($0) } }
        for i in stride(from: w.count - 1, to: 0, by: -1) { w.swapAt(i, Int(dice.next() * Double(i + 1))) }; w = Array(w.prefix(60000))
        var cum: [Double] = [], sum = 0.0; for i in w.indices { sum += 1 / pow(Double(i + 3), 1.02); cum.append(sum) }
        func word() -> String { let x = dice.next() * sum; var a = 0, b = cum.count - 1; while a < b { let m = (a + b) / 2; if cum[m] < x { a = m + 1 } else { b = m } }; return w[a] }
        let m = try await UsageMac("pro"), db = m.context.db, e = m.engine; _ = try await e.past("nothing here", project: nil, skip: nil, limit: 3)
        let n = 100_000; var i = 0, bytes = 0
        while i < n {
            var rows: [(Int, String)] = []; for _ in 0..<500 where i < n { i += 1; let u = max(1e-9, dice.next()), v = dice.next(); let k = max(8, Int(exp(5 + (-2 * log(u)).squareRoot() * cos(2 * .pi * v)))); let t = (0..<min(k, 4000)).map { _ in word() }.joined(separator: " ") + (i % 10 == 0 ? " 修复构建" : ""); bytes += t.utf8.count; rows.append((i, t)) }
            let these = rows
            try await db.transaction { d in for (i, t) in these { try d.run("INSERT INTO history_messages(seq,run,mid,kind,author,at) VALUES(?,?,?,'answer','agent',?)", [.int(Int64(i)), .text("run\(i / 14)"), .text("m\(i)"), .real(Double(i))]); try d.run("INSERT INTO history_fts(rowid,body) VALUES(?,?)", [.int(Int64(i)), .text(t)]) } }
        }
        let chats = n / 14
        try await db.transaction { d in
            for c in 0...chats { try d.run("INSERT INTO history_runs(id,path,tool,started,last_seen,project,title) VALUES(?,?,'claude',1.0,1.0,'Park','Made up')", [.text("run\(c)"), .text("/nowhere/\(c)")]); try d.run("INSERT INTO usage_name(id,text) VALUES(?,?)", [.int(Int64(1000 + c)), .text("run\(c)")]) }
            for (id, t) in [(500, "Park"), (501, "Rare"), (502, "Tenth")] { try d.run("INSERT INTO usage_name(id,text) VALUES(?,?)", [.int(Int64(id)), .text(t)]) }
            let cols = try d.run("PRAGMA table_info(usage_request)").compactMap { $0["name"]?.string }
            for k in 0..<400_000 { let c = k % (chats + 1); let v: [String: Int] = ["key": k + 1, "at": k, "project": c == 77 ? 501 : c % 10 == 3 ? 502 : 500, "chat": 1000 + c, "run": 1000 + c]; try d.run("INSERT INTO usage_request VALUES(\(cols.map { _ in "?" }.joined(separator: ",")))", cols.map { .int(Int64(v[$0] ?? 0)) }) }
        }
        try await db.run("DELETE FROM usage_dirty"); while try await WordIndex.history.step(db, 2000) {}
        print("ASK text \(bytes / 1_000_000) MB, chats \(chats + 1)")
        func q(_ r: [Int]) -> String { r.map { w[$0] }.joined(separator: " ") }
        let common = [1, 4, 8, 13, 20, 28, 40], middle = [60, 75, 90, 110, 130, 160, 200], scarce = [2000, 2500, 3000, 3600, 4000, 5000, 6000]
        let questions = [("7 common", q(common)), ("5 common 2 unknown", q(Array(common.prefix(5))) + " zzqqa zzqqb"), ("4 common 3 scarce", q(Array(common.prefix(4) + scarce.prefix(3)))), ("3 common 4 scarce", q(Array(common.prefix(3) + scarce.prefix(4)))),
                         ("1 common 6 scarce", q(Array(common[1...1] + scarce.prefix(6)))), ("2 common 3 scarce", q(Array(common.prefix(2) + scarce.prefix(3)))), ("7 middling", q(middle)), ("4 middling", q(Array(middle.prefix(4)))), ("2 middling 3 scarce", q([60, 90] + scarce.prefix(3))),
                         ("7 scarce", q(scarce)), ("2 common", q([4, 13])), ("1 common", q([4])), ("1 middling", q([90])), ("1 scarce", q([2500])), ("mixed Chinese", q([60, 90]) + " 修复构建")]
        for limit in [10, 50] {
            for (name, text) in questions {
                for project in limit == 10 ? [String?.none, "Nowhere", "Rare", "Tenth", "Park"] : [nil, "Tenth", "Park"] {
                    var best = [Double.infinity, .infinity], answers: [[PastChat]?] = [nil, nil], ended = [true, true]
                    for _ in 0..<3 {
                        for way in 0...1 where ended[way] {
                            let a = Self.cpu(), task = Task { way == 1 ? try await e.past(text, project: project, skip: nil, limit: limit) : try await e.pastReference(text, project: project, skip: nil, limit: limit) }
                            let stop = Task { try await Task.sleep(for: .seconds(5)); task.cancel() }, r = await task.result; stop.cancel()
                            best[way] = min(best[way], Self.cpu() - a); answers[way] = try? r.get(); ended[way] = answers[way] != nil
                        }
                    }
                    func said(_ i: Int) -> String { (ended[i] ? "" : "NO ANSWER after ") + String(format: "%.1f ms", best[i] * 1000) + " \(answers[i]?.count ?? 0) chats" }
                    print("ASK limit \(limit), \(name), project \(project ?? "-"): old \(said(0)), new \(said(1)), \(!ended[0] ? "nothing to compare" : answers[0] == answers[1] ? "same" : "DIFFERENT")")
                }
            }
        }
    }

    /// Files `sized-N.jsonl.zst` and `plain-N.jsonl.zst` in ASK_FILES: the same text, with its length in the header and without. Without it the file goes the old way, two passes.
    @Test func packed() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["ASK_FILES"]))
        func read(_ name: String) throws -> (time: Double, bytes: Int, kept: Bool) {
            let url = folder.appending(path: name), input = try FileHandle(forReadingFrom: url), slot = PackedPass(); var s = stat(); try #require(fstat(input.fileDescriptor, &s) == 0)
            let a = Self.cpu(), chat = try PackedChat.open(TranscriptFile(url.path, s), input, s, limit: 1 << 30, end: .infinity, slot: slot), kept = chat.keepsText; var n = 0
            while true { let d = try chat.read(128 << 10, end: .infinity); if d.isEmpty { break }; n += d.count }
            return (Self.cpu() - a, n, kept)
        }
        for size in [1, 8, 16, 40] {
            var best = [Double.infinity, .infinity], bytes = [0, 0], kept = [false, false]
            for _ in 0..<5 { for (i, kind) in ["plain", "sized"].enumerated() { let r = try read("\(kind)-\(size).jsonl.zst"); best[i] = min(best[i], r.time); bytes[i] = r.bytes; kept[i] = r.kept } }
            #expect(bytes[0] == bytes[1])
            print("ASK packed \(size) MB, \(bytes[0]) bytes: two passes \(String(format: "%.2f", best[0] * 1000)) ms, \(kept[1] ? "one pass" : "two passes") \(String(format: "%.2f", best[1] * 1000)) ms, \(String(format: "%.2f", best[0] / best[1])) times")
        }
    }
}
#endif
