import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: what it costs this Mac when another says whose its old requests are. ARRIVE_REAL is a folder with a private COPY of a
/// real database, helper.sqlite. The accounts that arrive are made up here. Prints counts, times and sizes, and no name, id or word of a chat.
@Suite struct ArriveCostRealTests {
    private static let place = ProcessInfo.processInfo.environment["ARRIVE_REAL"], all = ProcessInfo.processInfo.environment["ARRIVE_ALL"] != nil
    private func p(_ s: String) { print("COST " + s) }
    private func used() -> (cpu: Double, read: Double, written: Double, at: Double) {
        var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        var own = rusage(); getrusage(RUSAGE_SELF, &own); func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return (s(own.ru_utime) + s(own.ru_stime), Double(r.ri_diskio_bytesread), Double(r.ri_diskio_byteswritten), ProcessInfo.processInfo.systemUptime)
    }

    @Test(.enabled(if: place != nil)) func accountsOfAnotherMacArrive() async throws {
        let dir = URL(filePath: Self.place!), path = dir.appending(path: "helper.sqlite").path
        #expect(!path.contains("/Library/")); guard !path.contains("/Library/") else { return }       // never the running copy
        let db = try Database(path: path), config = try ConfigStore(url: dir.appending(path: "config-copy.json")); try await config.update { $0.macID = "made-up-here" }
        let e = HistoryEngine(HelperContext(config: config, db: db)), counter = await e.usageCounter(), store = await counter.store; try await counter.prepare(); let words = store.words
        // The requests of this Mac become those of another one, or those that others really sent here do. Nobody has a second copy.
        let other = "made-up-other", all = Self.all
        try await store.change { db in
            let mac = try words.id(other, db), mine = try db.run("SELECT mac FROM usage_copy WHERE rev>0 LIMIT 1").first?["mac"]?.int ?? 0, whose = all ? "mac=?2" : "mac<>?2"
            try db.run("DELETE FROM usage_copy WHERE NOT (\(whose.replacing("?2", with: "?1"))) AND key IN (SELECT key FROM usage_copy WHERE \(whose.replacing("?2", with: "?1")))", [.int(mine)])
            try db.run("UPDATE OR REPLACE usage_copy SET mac=?1,rev=0,account=0,ran=1 WHERE \(whose)", [.int(mac), .int(mine)])
            try db.run("UPDATE usage_request SET mac=?1,account=0 WHERE key IN (SELECT key FROM usage_copy WHERE mac=?1)", [.int(mac)])
        }
        try await store.sumHours(me: "made-up-here"); try await db.run("DELETE FROM run_dirty")
        let sums = "SELECT count(*) n,sum(r.at) at,sum(r.new_input+r.cache_read+r.write_5m+r.write_1h+r.output) t,sum(r.model*(r.key%1000)) m,sum(r.chat*(r.key%1000)) c,sum(r.run*(r.key%1000)) u,(SELECT count(*) FROM usage_copy) k FROM usage_request r"
        func shape(_ r: [String: Database.Value]) -> String { r.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") }
        let before = shape(try await db.run(sums).first!)

        // A line for each run, as `moves` writes it. Every fifth run changes hands in the middle.
        let runs = try await db.run("SELECT n.text run,r.run id,count(*) n,CAST(avg(r.at)*1000 AS INTEGER) mid FROM usage_request r JOIN usage_copy c ON c.key=r.key AND c.mac=(SELECT id FROM usage_name WHERE text=?) JOIN usage_name n ON n.id=r.run GROUP BY r.run ORDER BY n.text", [.text(other)])
        var pages: [UsagePage] = [], bytes = 0
        for from in stride(from: 0, to: runs.count, by: 1000) {
            let some = Array(runs[from..<min(from + 1000, runs.count)])
            let lines = some.indices.map { i in let id = some[i]["id"]!.int!, a = 1000 + Int(id % 7); return id % 5 == 0 ? "\(i) \(a) \(some[i]["mid"]!.int!) \(1000 + Int((id + 1) % 7))" : "\(i) \(a)" }
            let names = some.map { $0["run"]!.string! } + [String](repeating: "", count: 1000 - some.count) + (0..<7).map { "claude/made-up-\($0)" }
            var page = UsagePage(book: "made-up-book", names: names, rows: "", next: 1, more: from + 1000 < runs.count, coverage: UsageCoverage.Mac(id: other, title: other, state: .live))
            page.moved = lines.joined(separator: "\n"); page.movedNext = from + some.count; page.proof = ""; pages.append(page); bytes += try Wire.encoder().encode(page).count
        }
        p("arriving: \(runs.reduce(0) { $0 + $1["n"]!.int! }) requests in \(runs.count) runs, \(pages.count) pages, \(bytes / 1000) kB")
        try await db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let a = used()
        for page in pages { try await e.addUsage(page, from: other, now: Date()) }
        try await db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let b = used(); try await store.sumHours(me: "made-up-here"); try await db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let c = used()
        for (what, x, y) in [("writing the accounts", a, b), ("adding up the hours", b, c)] { p(String(format: "%@: %.1f s, %.1f s processor, %.0f MB read, %.0f MB written", what, y.at - x.at, y.cpu - x.cpu, (y.read - x.read) / 1e6, (y.written - x.written) / 1e6)) }

        let after = shape(try await db.run(sums).first!); #expect(before == after, "Something else changed."); p("everything else the same: \(before == after)")
        let wrong = try await db.run("""
            SELECT count(*) n FROM usage_request r JOIN usage_copy c ON c.key=r.key AND c.mac=(SELECT id FROM usage_name WHERE text=?1) JOIN usage_name n ON n.id=c.account
              JOIN (SELECT q.run,CAST(avg(q.at)*1000 AS INTEGER) mid FROM usage_request q JOIN usage_copy d ON d.key=q.key AND d.mac=(SELECT id FROM usage_name WHERE text=?1) GROUP BY q.run) m ON m.run=r.run
            WHERE r.account<>c.account OR n.text<>'claude/made-up-'||((r.run+(r.run%5=0 AND CAST(round(r.at*1000) AS INTEGER)>=m.mid))%7)
            """, [.text(other)]).first!["n"]!.int!
        p("requests with another account than was sent: \(wrong)"); #expect(wrong == 0)
        p("integrity: \(try await db.run("PRAGMA integrity_check").first?.values.first?.string ?? "-")")
    }
}
