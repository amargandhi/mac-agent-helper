import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: gives the requests in a private COPY of a real database their accounts, from the real chats, read only.
/// ACCOUNTS_REAL is the folder with that copy, helper.sqlite. Prints counts and times, and no name, id or word of a chat.
@Suite struct ChatOwnerRealTests {
    private static let place = ProcessInfo.processInfo.environment["ACCOUNTS_REAL"]
    private func p(_ s: String) { print("REAL " + s) }
    private func cpu() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }

    @Test(.enabled(if: place != nil)) func theRealPast() async throws {
        let dir = URL(filePath: Self.place!), path = dir.appending(path: "helper.sqlite").path
        #expect(!path.contains("/Library/")); guard !path.contains("/Library/") else { return }       // never the running copy
        let db = try Database(path: path), mac = try await db.run("SELECT mac,count(*) n FROM usage_copy WHERE rev>0 GROUP BY mac ORDER BY n DESC LIMIT 1").first!["mac"]!.int!
        let id = try await db.run("SELECT text FROM usage_name WHERE id=?", [.int(mac)]).first!["text"]!.string!, edge = try await db.run("SELECT max(at) a FROM usage_request").first!["a"]!.double!
        let config = try ConfigStore(url: dir.appending(path: "config-copy.json")); try await config.update { $0.macID = id }
        let c = HelperContext(config: config, db: db), e = HistoryEngine(c), counter = await e.usageCounter(), roots = await e.countedRoots()
        func say(_ when: String) async throws {
            for r in try await db.run("SELECT p.text p,coalesce(u.origin,'?') o,count(*) n,sum(c.account<>0) known,sum(\(["new_input", "cache_read", "write_5m", "write_1h", "output"].map { "r." + $0 }.joined(separator: "+"))) t FROM usage_request r JOIN usage_copy c ON c.key=r.key AND c.mac=? JOIN usage_name p ON p.id=r.provider LEFT JOIN usage_run u ON u.run=r.run WHERE r.at<=? GROUP BY 1,2 ORDER BY 3 DESC", [.int(mac), .real(edge)]) {
                p("\(when) \(r["p"]!.string!) \(r["o"]!.string!): \(r["n"]!.int!) requests, \(r["known"]!.int!) with an account, \(r["t"]?.int ?? 0) tokens") }
        }
        try await say("before"); let t = ProcessInfo.processInfo.systemUptime, u = cpu(); var rounds = 0, more = true
        while more, rounds < 200 { more = try await counter.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0); rounds += 1 }
        p(String(format: "finished %@ after %d rounds, %.1f s, %.1f s processor, %.0f MB read", more ? "no" : "yes", rounds, ProcessInfo.processInfo.systemUptime - t, cpu() - u, Double(await counter.bytesRead) / 1e6))
        try await say("after")
        let q = ProcessInfo.processInfo.systemUptime, v = cpu(); _ = try await counter.count(roots, until: q + 60, rest: 0); p(String(format: "once more with nothing old left: %.2f s processor", cpu() - v))
        let left = try await db.run("SELECT (SELECT count(*) FROM run_again) a,(SELECT count(*) FROM usage_heard) h,(SELECT count(*) FROM usage_told) t,(SELECT count(DISTINCT who||org) FROM usage_link) l").first!
        p("left to read again \(left["a"]!.int!), to look at \(left["h"]!.int!), rows told \(left["t"]!.int!), pairs named \(left["l"]!.int!)")
    }
}
