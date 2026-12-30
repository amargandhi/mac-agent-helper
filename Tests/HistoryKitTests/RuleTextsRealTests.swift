import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Off unless asked for: fills a copy of a real database with what this Mac's chats, memories and skills say of their rules. RULES_REAL is the folder with the copy, helper.sqlite.
/// Reads the real folders and writes only to the copy. Prints counts, sizes and times, and no word, name or place.
@Suite struct RuleTextsRealTests {
    private static let place = ProcessInfo.processInfo.environment["RULES_REAL"]
    private func p(_ s: String) { print("REAL " + s) }
    @Test(.enabled(if: place != nil), .timeLimit(.minutes(15))) func onACopyOfARealDatabase() async throws {
        let dir = URL(filePath: try #require(Self.place), directoryHint: .isDirectory), file = dir.appending(path: "helper.sqlite"); try #require(file.path != Paths.database.path)
        let db = try Database(path: file.path), c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: db), clock = ContinuousClock()
        if let mac = ProcessInfo.processInfo.environment["RULES_MAC"] { try await c.config.update { $0.macID = mac } }
        let e = HistoryEngine(c, home: FileManager.default.homeDirectoryForCurrentUser, rest: 0), mac = await c.config.value.macID
        func n(_ q: String) async throws -> Int64 { try await db.run(q).first?["n"]?.int ?? -1 }
        func pages() async throws -> Double { Double(try await n("SELECT page_count*(SELECT page_size FROM pragma_page_size) n FROM pragma_page_count")) / 1e6 }
        let size = try await pages(); var t = clock.now; try await e.prepare(); p("tables \(clock.now - t), files known \(try await n("SELECT count(*) n FROM usage_file"))")
        t = clock.now; var turns = 0; let counter = await e.usageCounter(), roots = await e.countedRoots()
        while try await db.get(RulePast.key) != "done", turns < 60 { turns += 1; _ = try await counter.count(roots, until: ProcessInfo.processInfo.systemUptime + 20, rest: 0) }
        p("chats filled in \(clock.now - t), \(turns) turns, done \(try await db.get(RulePast.key) == "done"), \(await counter.bytesRead / 1_000_000) MB read")
        let g = GuideFiles(), places = GuideFiles.places(roots.map(\.url), home: FileManager.default.homeDirectoryForCurrentUser), home = NSHomeDirectory()
        t = clock.now; let new = try await g.run(db, places, home: home, walked: true, rest: 0); p("memories and skills \(clock.now - t), opened \(g.opened), new \(new)")
        t = clock.now; #expect(try await g.run(db, places, home: home, walked: true, rest: 0) == 0); p("the same again \(clock.now - t)")
        for r in try await db.run("SELECT j.kind k,count(*) n,sum(octet_length(t.body)) b,max(octet_length(t.body)) m FROM job_rules j JOIN rule_text t ON t.rule=j.id GROUP BY 1") { p("kind \(r["k"]?.int ?? -1): \(r["n"]?.int ?? 0) versions, \((r["b"]?.int ?? 0) / 1000) KB, longest \((r["m"]?.int ?? 0) / 1000) KB") }
        p("without words \(try await n("SELECT count(*) n FROM job_rules WHERE id NOT IN (SELECT rule FROM rule_text)")), places \(try await n("SELECT count(*) n FROM rule_place")), files \(try await n("SELECT count(DISTINCT place) n FROM rule_place")), uses \(try await n("SELECT count(*) n FROM job_rule_use"))")
        p(String(format: "database %.1f to %.1f MB", size, try await pages()))
        t = clock.now; let all = try await e.ruleFiles(nil, limit: 500); p("list of \(all.files.count) of \(all.total) in \(clock.now - t)")
        if let mark = all.files.first?.versions.first?.mark { t = clock.now; #expect(try await e.ruleWords(mark) != nil); p("one version in \(clock.now - t)") }
        t = clock.now; if let w = T3Work.read(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".t3/userdata/statev2.sqlite")) {
            let saved = try await RunLinks.save(w, mac: mac, db); p("T3 Code \(clock.now - t), \(saved) chats, starts \(try await n("SELECT count(*) n FROM run_start")), halts \(try await n("SELECT count(*) n FROM run_halt"))"); #expect(try await RunLinks.save(w, mac: mac, db) == 0)
        }
        #expect(try await db.run("PRAGMA quick_check").first?["quick_check"]?.string == "ok")
    }
}
