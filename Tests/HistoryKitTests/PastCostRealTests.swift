import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: what it costs to give the whole past of this Mac its accounts. PAST_REAL is a folder with a private COPY of a real
/// database, helper.sqlite. The real chats are only read. Prints counts, times and sizes, and no name, id or word of a chat.
@Suite struct PastCostRealTests {
    private static let place = ProcessInfo.processInfo.environment["PAST_REAL"], share = Double(ProcessInfo.processInfo.environment["PAST_SHARE"] ?? "1") ?? 1
    private func p(_ s: String) { print("COST " + s) }
    private struct Used { var cpu = 0.0, read = 0.0, written = 0.0, at = 0.0 }
    private func used() -> Used {
        var r = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        var own = rusage(), kids = rusage(); getrusage(RUSAGE_SELF, &own); getrusage(RUSAGE_CHILDREN, &kids)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return Used(cpu: s(own.ru_utime) + s(own.ru_stime) + s(kids.ru_utime) + s(kids.ru_stime), read: Double(r.ri_diskio_bytesread), written: Double(r.ri_diskio_byteswritten), at: ProcessInfo.processInfo.systemUptime)
    }
    private func size(_ s: some Encodable) throws -> Int { try Wire.encoder().encode(s).count }

    @Test(.enabled(if: place != nil)) func theWholePast() async throws {
        let dir = URL(filePath: Self.place!), path = dir.appending(path: "helper.sqlite").path
        #expect(!path.contains("/Library/")); guard !path.contains("/Library/") else { return }       // never the running copy
        let db = try Database(path: path), mac = try await db.run("SELECT mac,count(*) n FROM usage_copy WHERE rev>0 GROUP BY mac ORDER BY n DESC LIMIT 1").first!["mac"]!.int!
        let id = try await db.run("SELECT text FROM usage_name WHERE id=?", [.int(mac)]).first!["text"]!.string!, edge = try await db.run("SELECT max(at) a FROM usage_request").first!["a"]!.double!
        let config = try ConfigStore(url: dir.appending(path: "config-copy.json")); try await config.update { $0.macID = id }
        let c = HelperContext(config: config, db: db), e = HistoryEngine(c), counter = await e.usageCounter(), roots = await e.countedRoots()
        let pause = Self.share >= 1 ? 0 : (1 - Self.share) / Self.share
        func known(_ when: String) async throws {
            for r in try await db.run("SELECT p.text p,count(*) n,sum(c.account<>0) k,sum(r.new_input+r.cache_read+r.write_5m+r.write_1h+r.output) t FROM usage_request r JOIN usage_copy c ON c.key=r.key AND c.mac=? JOIN usage_name p ON p.id=r.provider WHERE r.at<=? GROUP BY 1 ORDER BY 2 DESC", [.int(mac), .real(edge)]) {
                p("\(when) \(r["p"]!.string!): \(r["n"]!.int!) requests, \(r["k"]!.int!) with an account, \(r["t"]?.int ?? 0) tokens") }
        }
        // First what is new since the copy was made, which has nothing to do with the past.
        var more = true, rounds = 0
        while more, rounds < 20 { more = try await counter.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, past: false); rounds += 1 }
        _ = await e.joinRuns(nil, deadline: 300); try await known("before")
        let old = try await db.run("SELECT key,account FROM usage_copy WHERE mac=? AND rev>0", [.int(mac)]).reduce(into: [Int64: Int64]()) { $0[$1["key"]!.int!] = $1["account"]!.int! }
        let revs = try await db.run("SELECT (SELECT max(rev) FROM usage_copy) c,(SELECT max(rev) FROM run_note) n").first!, book = try await db.get("usage_book")
        let files = try await db.run("SELECT (SELECT count(*) FROM past_end) e,(SELECT count(*) FROM run_again) a").first!; p("to read: \(files["e"]!.int!) ends, \(files["a"]!.int!) whole")
        try await db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let a = used(), bytes = await counter.bytesRead; more = true; rounds = 0
        while more, rounds < 400 { more = try await counter.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: pause, past: true); rounds += 1 }
        let mid = used(); _ = await e.joinRuns(nil, deadline: 900); try await db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let z = used()
        func line(_ what: String, _ a: Used, _ z: Used) { p(String(format: "%@: %.1f s, %.1f s processor, %.0f MB from the disk, %.0f MB written", what, z.at - a.at, z.cpu - a.cpu, (z.read - a.read) / 1e6, (z.written - a.written) / 1e6)) }
        line("past, \(rounds) rounds, \(more ? "not finished" : "finished")", a, mid); line("joining the runs", mid, z); p("read from chats: \((await counter.bytesRead - bytes) / 1_000_000) MB")
        try await known("after")

        // What goes to another Mac: now, and as it was when each changed request went out again.
        let now = try await db.run("SELECT key,account FROM usage_copy WHERE mac=? AND rev>0", [.int(mac)]); var changed = 0
        for r in now where old[r["key"]!.int!].map({ $0 != r["account"]!.int! }) ?? false { changed += 1 }
        var cursor = Int(revs["c"]!.int!), moved = 0, sent = 0, pages = 0, rows = 0, lines = 0
        while pages < 1000 {
            let g = try await e.usagePage(after: cursor, book: book, limit: 2000, moved: moved); pages += 1; sent += try size(g)
            rows += g.rows.split(separator: "\n").count; lines += (g.moved ?? "").split(separator: "\n").count; cursor = g.next; moved = g.movedNext ?? moved; if !g.more { break }
        }
        p("sent for tokens: \(pages) pages, \(sent / 1000) kB, \(rows) requests, \(lines) runs")
        var full = 0, count = 0, at = 0; for _ in 0..<20 { let g = try await e.usagePage(after: at, book: book, limit: 2000); full += try size(g); count += g.rows.split(separator: "\n").count; at = g.next; if !g.more { break } }
        p("as before it would be \(changed) requests, \(changed * full / max(1, count) / 1000) kB (\(full / max(1, count)) bytes each)")
        var from = Int(revs["n"]?.int ?? 0), notes = 0, noteBytes = 0
        while true { let g = try await e.runNotes(after: from, book: book, limit: 500); notes += g.notes.count; noteBytes += try size(g); from = g.next; if !g.more { break } }
        p("notes of runs: \(notes), \(noteBytes / 1000) kB")
        let b = used(); _ = try await counter.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, past: true); line("once more, with nothing left", b, used())
    }
}
