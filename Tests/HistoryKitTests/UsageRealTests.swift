import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: counts the real chats of the Mac it runs on, read only, into a database that is thrown away.
/// Prints totals, times and memory, and nothing from any chat.
@Suite struct UsageRealTests {
    private static let on = ProcessInfo.processInfo.environment["USAGE_REAL"] != nil
    private func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
    private func memory(_ peak: Bool) -> Double {
        var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Double(peak ? UInt64(i.ledger_phys_footprint_peak) : i.phys_footprint) / 1e6
    }
    private func p(_ s: String) { print("REAL " + s) }

    @Test(.enabled(if: on)) func countsTheRealFolders() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "usage-real-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func open() throws -> (HelperContext, HistoryEngine) { let c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: dir.appending(path: "t.sqlite").path)); return (c, HistoryEngine(c)) }
        let (c, e) = try open(), counter = await e.usageCounter(), only = ProcessInfo.processInfo.environment["USAGE_ONLY"], roots = await e.countedRoots().filter { r in only.map { r.folder.hasPrefix($0) } ?? true }, rest = Double(ProcessInfo.processInfo.environment["USAGE_REST"] ?? "0")!, start = memory(false)
        let full = Double(ProcessInfo.processInfo.environment["USAGE_SECONDS"] ?? "600")!
        var t = ProcessInfo.processInfo.systemUptime, u = cpu()
        let more = try await Task.detached(priority: only == nil ? .background : .userInitiated) { try await counter.count(roots, until: ProcessInfo.processInfo.systemUptime + full, rest: rest) }.value
        var wall = ProcessInfo.processInfo.systemUptime - t; let used = cpu() - u, mb = Double(await counter.bytesRead) / 1e6
        p(String(format: "count: %.0f MB read, %.1f s, %.1f s processor (%.0f %% of a core), %.0f MB/s, finished %@, memory %.0f to %.0f MB peak", mb, wall, used, used / wall * 100, mb / wall, more ? "no" : "yes", start, memory(true)))
        for r in try await c.db.run("SELECT p.text p,count(*) n,\(UsageStore.sums),count(DISTINCT chat) chats FROM usage_request r JOIN usage_name p ON p.id=r.provider GROUP BY 1") { p("\(r["p"]!.string!) requests \(r["n"]!.int!) chats \(r["chats"]!.int!) new \(r["new_input"]!.int!) read \(r["cache_read"]!.int!) 5m \(r["write_5m"]!.int!) 1h \(r["write_1h"]!.int!) out \(r["output"]!.int!) thinking \(r["thinking"]!.int!)") }
        let same = try await c.db.run("SELECT (SELECT sum(output) FROM usage_hour)-(SELECT sum(output) FROM usage_request) d,(SELECT count(*) FROM usage_hour) h,(SELECT count(*) FROM usage_request WHERE mac<>0) m").first!; p("hours \(same["h"]!.int!), sums differ by \(same["d"]!.int!), requests with a known Mac \(same["m"]!.int!)")
        for k in ["origin", "effort"] { p(k + " " + (try await c.db.run("SELECT coalesce(\(k),'not said') w,count(*) n FROM usage_run GROUP BY 1 ORDER BY 2 DESC LIMIT 12")).map { "\($0["w"]!.string!) \($0["n"]!.int!)" }.joined(separator: ", ")) }
        if only != nil {
            for r in try await c.db.run("SELECT n.text w,count(*) n,count(r.project) p,sum(thinking) t FROM usage_request r LEFT JOIN usage_name n ON n.id=r.model GROUP BY 1 ORDER BY 2 DESC LIMIT 20") { p("model \(r["w"]?.string ?? "not said") requests \(r["n"]!.int!), with a project \(r["p"]!.int!), thinking \(r["t"]!.int!)") }
            p("ends " + (try await c.db.run("SELECT json_extract(body,'$.stop') w,count(*) n FROM run_tally GROUP BY 1 ORDER BY 2 DESC")).map { "\($0["w"]?.string ?? "not said") \($0["n"]!.int!)" }.joined(separator: ", "))
            for w in try await e.usage(UsageQuery(.custom, from: Date().addingTimeInterval(-700 * 86_400), by: .model), prices: CataloguePrices(.builtIn), macs: [:], now: Date()).unpricedModels { p("no price: \(w)") }
        }
        let facts = try await c.db.run("SELECT count(*) n,count(version) v,sum(asked<>model) d FROM usage_run").first!; p("runs \(facts["n"]!.int!), with a version \(facts["v"]!.int!), served another model than chosen \(facts["d"]?.int ?? 0)")
        p("coverage \(try await counter.coverage().filesLeft) left, \(try await counter.coverage().notRead) not read")
        p("lines with usage that could not be read: \(try await c.db.run("SELECT sum(json_extract(CAST(mark AS TEXT),'$.long')) n FROM usage_file").first!["n"]?.int ?? 0)")
        for (n, q) in [("panel", UsageQuery.panel), ("90 days by model", UsageQuery(.days90, by: .model)), ("30 days by chat", UsageQuery(.days30, by: .chat))] {
            t = ProcessInfo.processInfo.systemUptime; let r = try await e.usage(q, prices: CataloguePrices(.builtIn), macs: [:], now: Date()); wall = ProcessInfo.processInfo.systemUptime - t
            p(String(format: "%@: %.1f ms, %@ tokens, %@, unpriced %d, models without a price %d", n, wall * 1000, UsageWords.tokens(r.total.tokens.total), r.total.cost.words, r.total.cost.unpriced, r.unpricedModels.count))
        }
        guard !more else { return }
        // A restart with nothing new: a new engine on the same database.
        let (_, again) = try open(); t = ProcessInfo.processInfo.systemUptime; u = cpu(); _ = await again.countUsage(deadline: 60)
        p(String(format: "restart, tokens only: %.2f s processor in %.2f s, %lld bytes read", cpu() - u, ProcessInfo.processInfo.systemUptime - t, await again.usageCounter().bytesRead))
        if let s = ProcessInfo.processInfo.environment["USAGE_TEXT"].flatMap(Double.init) {
            t = ProcessInfo.processInfo.systemUptime; u = cpu(); let folders = await e.countedRoots().map(\.url), quick = HistoryIndexer(db: c.db); let n = await Task.detached(priority: .background) { await quick.scan(folders, until: ProcessInfo.processInfo.systemUptime + s, rest: 0).changed }.value; p(String(format: "text index: %d chats, %.1f s processor in %.1f s, peak %.0f MB", n, cpu() - u, ProcessInfo.processInfo.systemUptime - t, memory(true)))
            for r in try await c.db.run("SELECT r.tool t,m.kind k,m.author a,count(*) n,count(DISTINCT m.run||f.body) d FROM history_messages m JOIN history_runs r ON r.id=m.run JOIN history_fts f ON f.rowid=m.seq GROUP BY 1,2,3") { p("text: \(r["t"]!.string!) \(r["k"]!.string!) \(r["a"]!.string!) \(r["n"]!.int!), different ones \(r["d"]!.int!)") }
            let (_, third) = try open(); t = ProcessInfo.processInfo.systemUptime; u = cpu(); let k = await third.index(deadline: 60); p(String(format: "restart, everything: %.2f s processor in %.2f s, %d chats", cpu() - u, ProcessInfo.processInfo.systemUptime - t, k))
            for w in ["the", "the and to of", "swift", "zebrafinch"] { t = ProcessInfo.processInfo.systemUptime; let h = try await third.search(w, limit: 20).count; p(String(format: "search for %@: %.0f ms, %d hits", w, (ProcessInfo.processInfo.systemUptime - t) * 1000, h)) }
        }
        // The chats that are being written to while this runs, watched as the helper does. Every request is then looked for once more by a full count.
        if let s = ProcessInfo.processInfo.environment["USAGE_WATCH"].flatMap(Double.init) {
            let (d, live) = try open(); func have() async throws -> Int64 { try await d.db.run("SELECT count(*) n FROM usage_request").first!["n"]!.int! }
            await live.countUsage(deadline: 60); let watching = Task { await live.watchChats() }, before = try await have(), lines = await live.usageCounter().bytesRead; u = cpu(); var late = 0.0, seen = 0
            let end = ProcessInfo.processInfo.systemUptime + s; var last = Date()
            while ProcessInfo.processInfo.systemUptime < end { try await Task.sleep(for: .milliseconds(200))
                if let at = try await d.db.run("SELECT max(at) a FROM usage_request").first?["a"]?.double.map(Date.init(timeIntervalSince1970:)), at > last { late = max(late, Date().timeIntervalSince(at)); seen += 1; last = at } }
            let watched = try await have(), had = Set(try await d.db.run("SELECT key FROM usage_request").compactMap { $0["key"]?.int }), stop = Date(); watching.cancel(); let used = cpu() - u, read = await live.usageCounter().bytesRead - lines; await live.countUsage(deadline: 60)
            for r in try await d.db.run("SELECT r.key,r.at,p.text p FROM usage_request r JOIN usage_name p ON p.id=r.provider") where !had.contains(r["key"]!.int!) { p(String(format: "found late: %@, %.1f s before the end", r["p"]!.string!, stop.timeIntervalSince1970 - (r["at"]?.double ?? 0))) }
            p(String(format: "watching: %.0f s, %lld new requests, %d times a newer one, at most %.1f s after its own time, %.2f s processor, %lld bytes read, %lld found only by the full count after it", s, watched - before, seen, late, used, read, try await have() - watched))
        }
    }
}
