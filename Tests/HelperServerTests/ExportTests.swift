import Foundation
import SQLite3
import Testing
@testable import HelperCore
@testable import HelperServer

struct ExportTests {
    static func full(_ i: Int, mac: String = "pro") -> RunFact {
        MadeUp.run(i, mac: mac) { r in
            var use = RunUse(requests: 1); use.model = r.models.first?.id; use.effort = r.effort; use.fast = false
            use.input = 100; use.cacheRead = 0; use.cacheWrite = 0; use.cacheWrite5m = 0; use.cacheWrite1h = 0; use.output = 0; use.thinking = 0; use.cacheMisses = 0; r.uses = [use]
            r.limits = [RunLimit(account: "claude/a", window: "week", before: 10, after: 12.5)]; r.tools = RunTools(used: 4, failed: 1, filesChanged: 2, linesAdded: 9, linesRemoved: 1, byTool: ["Bash": 3, "Read": 1]); var l = RunMac(); l.covered = 1; l.cpuAverage = 40; r.load = l
        }
    }
    static func rig(_ n: Int) async throws -> (Rig, MadeUp) {
        var bad = full(0); bad.project = "/Users/person/Secret plan/alpha"; bad.app = "person@example.com"
        let m = MadeUp([bad] + (1..<n).map { full($0, mac: $0 % 2 == 0 ? "pro" : "mini") }, limits: [MadeUp.week(1, 100)], macs: [MacSpec(mac: "pro", from: Date().addingTimeInterval(-9e6))]), r = try await Rig()
        r.w.accounts = [ReviewTests.account("claude/a", "Work"), ReviewTests.account("claude/b", "person@example.com")]; await r.fill(); r.server.router.factPlace.source = m; r.server.router.factPlace.home = r.folder.path; return (r, m)
    }
    static func pages(_ r: Rig, _ args: [String: JSONValue]) async throws -> [JSONValue] {
        var a = args, all: [JSONValue] = []
        while true { let x = await r.ask("export", a); #expect(x.error == nil, "\(x)"); guard case .array(let p)? = x.data?["records"] else { return all }; all += p; guard let n = x.data?["next"]?.string else { return all }; a["after"] = .string(n) }
    }
    static func names(_ all: [JSONValue]) -> [String] { all.compactMap { $0["record"]?.string } }

    @Test func accountSourceInRunAndExport() throws {
        var run = Self.full(1); run.accountFrom = "app-record+org"
        let data = try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(run))
        #expect(data["accountFrom"] == "app-record+org")
        #expect(ExportRows.run(run, title: nil).first?["account_from"] == "app-record+org")
    }

    @Test func theRouteAndBothVersionsAreSeparateFields() throws {
        var r = Self.full(1); r.appHow = "inherited"; r.appVersion = "0.1.18"; r.engine = "claude-code"; r.toolVersion = "2.0.1"; r.route = "plan"
        let row = try #require(ExportRows.run(r, title: nil).first)
        #expect(row["app_how"] == "inherited" && row["app_version"] == "0.1.18" && row["engine"] == "claude-code" && row["tool_version"] == "2.0.1" && row["route"] == "plan")
    }
    @Test func usesLeaveEarlierRecordsAlone() throws {
        var r = Self.full(1); r.uses = nil
        let old = ExportRows.run(r, title: nil)
        var use = RunUse(requests: 1); use.input = 100; use.cacheRead = 0; use.output = 0
        r.uses = [use]
        let rows = ExportRows.run(r, title: nil), row = try #require(rows.first { $0["record"] == "run_use" })
        #expect(rows.filter { $0["record"] != "run_use" } == old)
        #expect(row["run_id"] == .string(r.id) && row["tokens_cache_read"] == 0)
        for k in ["model", "fast", "tokens_cache_write", "tokens_cache_write_5m", "tokens_cache_write_1h", "tokens_thinking", "cache_misses"] { #expect(row[k] == .null) }
    }
    @Test func everyPageWithCoverageFirstAndEveryField() async throws {
        let (r, source) = try await Self.rig(1203); defer { r.done() }; let all = try await Self.pages(r, ["what": "all", "range": "30d"]), n = Self.names(all)
        #expect(source.asked.first?.uses == nil && source.asked.dropFirst().allSatisfy { $0.uses == true })
        #expect(n.filter { $0 == "run_use" }.count == 1203 && n.filter { $0 == "run_model" }.count == 1203)
        #expect(n.prefix(5) == ["export", "coverage", "coverage", "account", "account"] && n.filter { $0 == "run" }.count == 1203 && n.filter { $0 == "run_tool" }.count == 2406 && n.contains("limit") && n.last == "mac")
        for x in all { guard case .object(let o) = x, let name = o["record"]?.string else { Issue.record("no record"); continue }; if Set(o.keys) != Set(ExportSchema.fields(name).map(\.name) + ["record"]) { Issue.record("\(name): \(Set(o.keys).symmetricDifference(ExportSchema.fields(name).map(\.name)))"); break } }
        let s = String(decoding: try Wire.encoder().encode(all), as: UTF8.self); #expect(!s.contains("example.com") && !s.contains("/Users") && !s.contains("Secret plan") && !s.contains("Title of"))
        #expect(all.first { $0["record"] == "run" }?["title"] == .null); #expect(Set(Self.names(try await Self.pages(r, ["what": "limits"]))) == ["export", "coverage", "account", "limit"])
    }
    @Test func titlesOnlyWhenAskedAndOnlyOfThisMac() async throws {
        let (r, _) = try await Self.rig(3); defer { r.done() }; let runs = try await Self.pages(r, ["what": "runs", "with": "titles"]).filter { $0["record"] == "run" }
        #expect(runs.map { $0["title"] } == ["Title of run-0", .null, "Title of run-2"]); #expect(await r.ask("export", ["what": "runs", "with": "titles"], as: Rig.far, via: "mini").error != nil)
    }
    /// A title can be the first line somebody typed. The one writer of rows serves both formats.
    @Test func aTitleWithAPathALoginOrAnAddressIsLeftOut() throws {
        func title(_ s: String) -> JSONValue? { ExportRows.run(Self.full(1), title: s).first?["title"] }
        for bad in ["Check /Users/sam/Notes.txt", "Look in ~/Work", "Open “/Volumes/Work SSD/film”", "Fix Sources/App/main.swift", "/Us\u{200B}ers/sam/x is wrong", "Sub-agent of Check /Users/sam/Notes.txt", "Write to sam@example.com", "password: hunter22"] { #expect(title(bad) == .null, "\(bad)") }
        for good in ["Repair audio drift", "Compare 24/7 and 9/5", "Is it on and/or off?", "/review the last change", "Move to version 2.1"] { #expect(title(good) == .string(good), "\(good)") }
    }
    /// Read back with SQLite itself, as another tool would.
    @Test func aDatabaseAnyToolCanReadThatNeverReplacesAnother() async throws {
        let (r, _) = try await Self.rig(700); defer { r.done() }; let to = r.folder.appending(path: "out"); try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        let args: [String: JSONValue] = ["what": "all", "format": "sqlite", "folder": .string(to.path), "range": "30d", "timeout_s": 60], a = await r.ask("export-file", args), path = try #require(a.data?["path"]?.string, "\(a)")
        var db: OpaquePointer?; #expect(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK); defer { sqlite3_close(db) }
        func one(_ q: String) -> String? { var s: OpaquePointer?; guard sqlite3_prepare_v2(db, q, -1, &s, nil) == SQLITE_OK else { return "error" }; defer { sqlite3_finalize(s) }; return sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_text(s, 0).map { String(cString: $0) } : nil }
        #expect(one("SELECT count(*) FROM run_use WHERE tokens_input=100 AND fast=0 AND speed IS NULL AND cache_misses=0") == "700")
        #expect(one("PRAGMA integrity_check") == "ok" && one("PRAGMA journal_mode") == "delete" && one("SELECT count(*) FROM run") == "700" && one("SELECT sum(tokens_total) FROM run") == "70000" && one("SELECT after_pct FROM run_limit LIMIT 1") == "12.5")
        #expect(one("SELECT count(*) FROM coverage") == "2" && one("SELECT count(*) FROM run WHERE parent IS NULL") == "700" && one("SELECT unit FROM field WHERE record='run' AND name='tokens_total'") == "tokens" && one("SELECT typeof(complete) FROM \"limit\"") == "integer")
        #expect(try FileManager.default.contentsOfDirectory(atPath: to.path).count == 1); let before = try Data(contentsOf: URL(fileURLWithPath: path))
        let b = await r.ask("export-file", args); #expect(b.data?["path"]?.string != path && b.error == nil); #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: r.ctx.folder.appending(path: "exports").path).isEmpty)
    }
    @Test func linesInAFileEndWithTheirCount() async throws {
        let (r, _) = try await Self.rig(3); defer { r.done() }; let a = await r.ask("export-file", ["what": "runs", "format": "jsonl", "folder": .string(r.folder.path)]); let lines = try String(contentsOfFile: #require(a.data?["path"]?.string, "\(a)"), encoding: .utf8).split(separator: "\n")
        let records = try lines.map { try Wire.decoder().decode(JSONValue.self, from: Data($0.utf8)) }
        #expect(records.filter { $0["record"] == "run_use" }.count == 3)
        let last = try #require(records.last); #expect(last["record"] == "end" && last["records"] == .number(Double(lines.count - 1)))
    }
    @Test(arguments: ["/etc", "/private/tmp", "/tmp", NSTemporaryDirectory(), "/Volumes/SSD", "~/Library/x", "~/.ssh", "~/Documents", "relative", "/private/tmp/not-there-\(UUID().uuidString)"]) func refusesOtherPlaces(_ p: String) async throws {
        #expect(throws: Failure.self) { try Router.exportFolder((p as NSString).expandingTildeInPath) }
    }
    @Test func theDocumentSaysWhatTheSchemaSays() throws {
        let doc = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "docs/REVIEW-DATA.md"), encoding: .utf8)
        #expect(doc.hasSuffix(ExportSchema.text)); for r in ExportSchema.records { #expect(Set(r.fields.map(\.name)).count == r.fields.count && r.fields.allSatisfy { !$0.unit.isEmpty && !$0.source.isEmpty && !$0.empty.isEmpty }) }
    }
}
