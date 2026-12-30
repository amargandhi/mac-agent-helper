import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// A made-up home folder. Nothing here reads the real one.
private struct Home {
    let base = "/private/tmp/nm-" + UUID().uuidString.prefix(8); var path: String { base + "/home" }
    var places: SetupPlaces { SetupPlaces(home: path, apps: base + "/apps", bins: [path + "/bin"], volumes: base + "/volumes") }
    init() throws { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
    func write(_ p: String, _ t: String) throws { let u = URL(fileURLWithPath: path + "/" + p); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(t.utf8).write(to: u) }
    func scan(_ folder: String? = nil, _ c: Catalogue = .builtIn, shared: Bool = false, installed: [ToolProduct: String] = [:], day: Date = noon) throws -> SetupScan.Report { try look(folder, c, shared: shared, installed: installed, day: day).0 }
    /// The report, and everything the scan listed or opened.
    func look(_ folder: String? = nil, _ c: Catalogue = .builtIn, shared: Bool = false, installed: [ToolProduct: String] = [:], day: Date = noon) throws -> (SetupScan.Report, touched: [String]) {
        var s = try SetupScan(places, c, SetupAsk(folder: folder.map { path + "/" + $0 }, shared: shared, installed: installed), now: day); let r = s.run(); return (r, s.eyes.listed + s.eyes.opened)
    }
    func link(_ p: String, to: String) throws { let u = URL(fileURLWithPath: path + "/" + p); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try FileManager.default.createSymbolicLink(atPath: u.path, withDestinationPath: to) }
    func done() { try? FileManager.default.removeItem(atPath: base) }
}
private let noon = ISO8601DateFormatter().date(from: "2026-12-26T12:00:00Z")!
private func list(_ effort: String, _ words: String) -> String { #"{"identity":"PRIVATE","models":[{"slug":"gpt-6.3-astra","default_reasoning_level":"\#(effort)","supported_reasoning_levels":[{"effort":"medium"},{"effort":"high"}],"context_window":272000,"model_messages":{"a":"\#(words)"}}]}"# }

/// History that counts tokens and lists runs, with more runs than one page holds.
private final class Busy: HistoryService, UsageCounting, RunPaging, @unchecked Sendable {
    let all: [RunRecord]; init(_ r: [RunRecord]) { all = r }
    static func run(_ i: Int, _ model: String, _ version: String, _ at: Date) -> RunRecord { RunRecord(id: "r\(i)", tool: "claude", project: nil, title: "x", startedAt: at, endedAt: at, model: model, effort: nil, inputTokens: 1, outputTokens: 1, promptBy: "owner", claim: nil, verdict: nil, path: "", toolVersion: version) }
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { Array(all.prefix(limit)) }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
    func countUsage(deadline: TimeInterval) async -> Bool { false }
    func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport {
        let rows = Set(all.compactMap(\.model)).sorted().map { UsageRow(id: $0, title: $0, figures: UsageFigures(), share: 0) } + [UsageRow(id: "", title: "Unknown", figures: UsageFigures(), share: 0)]
        return UsageReport(query: q, from: now, to: now, zone: "UTC", hourly: false, total: UsageFigures(), rows: q.by == .model ? rows : [], unpricedModels: prices == nil ? Array(Set(all.compactMap(\.model))) : [], prices: nil)
    }
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "") }
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}; func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
    func runPage(from: Date, after: String?, limit: Int) async throws -> RunPage {
        let start = after.flatMap { Int($0) } ?? 0, end = min(all.count, start + limit); return RunPage(runs: Array(all[start..<end]), total: all.count, inputTokens: 0, outputTokens: 0, next: end < all.count ? String(end) : nil)
    }
}

struct SetupScanTests {
    @Test func settingsShowModelAndEffortAndNothingElse() throws {
        let h = try Home(); defer { h.done() }
        try h.write(".claude/settings.json", #"{"model":"claude-opus-4-1","env":{"ANTHROPIC_MODEL":"claude-3-opus","API":"sk-SECRETSECRET123"},"mcpServers":{"x":{"model":"gpt-4o"}},"effortLevel":"xhigh","modelSettings":{"claude-opus-5-5":{"effortLevel":"high","note":"HIDDEN"}}}"#)
        try h.write(".codex/config.toml", "model = \"gpt-6.3-astra\"\nmodel_reasoning_effort = \"ultra\"\n[mcp_servers.x]\nmodel = \"gpt-4o\"\n[mcp_servers.x.env]\nKEY = \"sk-SECRETSECRET123\"\n")
        try h.write(".codex/auth.json", #"{"model":"gpt-4o"}"#); try h.write(".codex/history.md", "gpt-4o"); try h.write(".codex/models_cache.json", list("medium", "x"))
        let r = try h.scan(), text = String(decoding: try Wire.encoder().encode(r), as: UTF8.self)
        for hidden in ["SECRET", "HIDDEN", "gpt-4o", "claude-3-opus", "PRIVATE"] { #expect(!text.contains(hidden)) }
        func one(_ w: String) -> SetupFinding? { r.findings.first { $0.what.hasPrefix(w) } }
        #expect(one("model: claude-opus-4-1")?.group == .breaks); #expect(one("effortLevel: xhigh")?.group == .info); #expect(one("modelSettings: claude-opus-5-5")?.group == .stale)
        #expect(one("model: gpt-6.3-astra")?.group == .info); #expect(one("model_reasoning_effort: ultra")?.group == .stale)
        #expect(one("model: claude-opus-4-1")?.line == 1 && one("model_reasoning_effort")?.line == 2)
    }
    @Test func safetyLimitsAreKeptAndOldAdviceIsAsked() throws {
        let h = try Home(); defer { h.done() }
        try h.write(".claude/CLAUDE.md", "# Rules\n- Ask first before publishing.\n- Never delete a file.\n- Never spend money.\n- Always double-check your answer.\n- Always indent with tabs.\n- Never show a customer's name.\n- Say \"never\" plainly.\n\n## Logins\n- Never do this alone.\n")
        let r = try h.scan(); func at(_ n: Int) -> SetupFinding? { r.findings.first { $0.line == n } }
        for n in [2, 3, 4, 7, 11] { #expect(at(n)?.keep == true && at(n)?.group == .info && at(n)?.source == nil, "line \(n)") }
        #expect(at(5)?.kind == .advice && at(5)?.group == .stale && at(5)?.source != nil); #expect(at(6)?.kind == .rule && at(6)?.keep == nil); #expect(at(8) == nil)
    }
    @Test func commandsModelsAndFigures() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Developer/One/AGENTS.md", "Run `codex mcp-server` now.\nThe docs/agents folder and `.claude/agents` stay.\n`codex cloud` was removed.\nUse `codex -m gpt-5.4` for tests.\nWe tried gpt-5.4 once.\nIt costs $5 per million tokens.\nGPT-6.3 Astra has a 272K context window.\nUse `claude-code` and `claude-zebra-9`.\nHe scored Fable 91.\n")
        let r = try h.scan(); func at(_ n: Int) -> [SetupFinding] { r.findings.filter { $0.line == n } }
        #expect(at(1).map(\.group) == [.breaks]); #expect(at(2).isEmpty && at(3).isEmpty); #expect(at(4).first?.group == .stale && at(4)[0].why.contains("API access depends on your project")); #expect(at(5).first?.group == .stale)
        #expect(at(6).first?.kind == .price); #expect(at(7).contains { $0.kind == .price && $0.group == .stale }); #expect(at(8).map(\.what) == ["claude-zebra-9"] && at(8)[0].why.hasPrefix("Not in the catalogue")); #expect(at(9).isEmpty)
    }
    @Test func pathsThatLeadNowhere() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Developer/One/AGENTS.md", "Read `docs/HERE.md`.\nRead `docs/GONE.md`.\nIt will create `docs/LATER.md`.\nRead `Old/rules/NAMES.md`.\nLike `path/to/x.md` or `docs/<name>.md`.\nSee ~/none.md in words.\nSee `~/none.md`.\nOn `/Volumes/Away/x`.\nOpen `~/Documents/private.md`.\nIn `core` (`src/lib.rs`).\n")
        try h.write("Developer/One/docs/HERE.md", "x"); try h.write("Developer/One/company/rules/NAMES.md", "x"); try h.write("Developer/One/core/src/lib.rs", "x")
        let r = try h.scan(); func at(_ n: Int) -> SetupFinding? { r.findings.first { $0.line == n } }
        for n in [1, 3, 5, 6, 9, 10] { #expect(at(n) == nil, "line \(n)") }
        #expect(at(2)?.group == .breaks); #expect(at(4)?.why.contains("~/Developer/One/company/rules/NAMES.md") == true); #expect(at(7)?.group == .breaks); #expect(at(8)?.group == .info); #expect(r.notChecked == 1)
    }
    @Test func projectsThatDisagreeAndCopies() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Developer/One/company/models.md", "- Planning: Claude Fable or GPT-6.3 Astra\n- Reviewing: Claude Opus\n- Not in use: any GPT-6.2 model; Gemini Neon\n")
        try h.write("Developer/Two/AGENTS.md", "## Models\nGPT-6.2 Astra is the reviewer. Claude Fable plans. Gemini 4 Neon does the work.\n")
        let long = String(repeating: "Some words about a skill. ", count: 20)
        try h.write(".claude/skills/a/SKILL.md", "---\nname: a\n---\n" + long); try h.write(".agents/skills/a/SKILL.md", "---\nname: a\n---\nOther. " + long)
        try h.write(".claude/skills/b/SKILL.md", long); try h.write(".agents/skills/b/SKILL.md", long)
        for d in [".claude", ".agents"] { try h.write(d + "/skills/c/SKILL.md", "---\nname: check-mac-usage-space-and-keep-awake\n---\n" + long) }
        let r = try h.scan(), apart = r.findings.filter { $0.group == .conflict }.map(\.what)
        #expect(Set(apart) == ["Reviewing", "GPT-6.2 ruled out", "Neon ruled out", "Skill a"]); #expect(r.findings.filter { $0.what.hasSuffix("exact copies") }.count == 1)
    }
    @Test func privateAndSecondCopiesAreNotOpened() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Developer/One/AGENTS.md", "x"); try h.write("Developer/One-copy/AGENTS.md", "Use `gpt-5.4`."); try h.write("Developer/One-copy/.git", "gitdir: x"); try h.write("Developer/node_modules/a/AGENTS.md", "Use `gpt-5.4`.")
        try h.write("secrets/deep.md", "gpt-5.4"); try FileManager.default.createSymbolicLink(atPath: h.path + "/Developer/One/CLAUDE.md", withDestinationPath: h.path + "/secrets/deep.md")
        let r = try h.scan(); #expect(r.files == 1 && r.findings.isEmpty); #expect(r.left["second checkouts of a project"] == 1)
        #expect(throws: Failure.self) { try h.scan(".ssh") }; #expect(throws: Failure.self) { try h.scan("Developer/../secrets") }; #expect(throws: Failure.self) { try h.scan("nowhere") }
    }
    @Test func whatIsOldIsDataAndTheAnswerIsShort() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }
        try h.write("Developer/One/AGENTS.md", (1...60).map { "Use `/zap-it` for step \($0) of `docs/x\($0).md`." }.joined(separator: "\n")); try h.write("Developer/One/docs/y.md", "x")
        let before = try await r.server.router.setupScan([:], in: h.places); #expect(!before.text.contains("/zap-it"))
        let entry: JSONValue = .object(["stale": .object(["id": "zap", "kind": "command", "provider": "claude", "match": .array(["/zap-it"]), "why": "Gone.", "removed": true])])
        #expect(await r.ask("catalogue", ["action": "set", "entries": entry, "source": "https://code.claude.com/docs/en/commands.md"]).error == nil)
        let a = try await r.server.router.setupScan([:], in: h.places); #expect(a.text.contains("/zap-it") && a.text.contains("May fail or be ignored: 60 ") && a.text.contains("Review: 60 ")); #expect(a.text.components(separatedBy: "\n").count <= 25)
        #expect(try await r.server.router.setupScan(["all": true], in: h.places).text.components(separatedBy: "\n").count > 120)
        #expect(await r.ask("catalogue", ["action": "show", "section": "stale"]).text.contains("claude-"))
    }
}

struct ToolChangeTests {
    @Test func theFirstLookOnlyNotesAndLaterOnesSayWhatChanged() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }
        let w = ToolWatch(places: h.places, db: r.ctx.db), old = Date().addingTimeInterval(-3600)
        try h.write("v/claude/versions/2.1.1", "x"); try FileManager.default.createDirectory(atPath: h.path + "/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: h.path + "/bin/claude", withDestinationPath: h.path + "/v/claude/versions/2.1.1")
        try h.write(".claude/settings.json", #"{"model":"opus","env":{"K":"SECRET"}}"#); try h.write(".codex/config.toml", "model = \"gpt-6.2-sol\"\n"); try h.write(".codex/models_cache.json", list("medium", "PRIVATE WORDS"))
        #expect(try await w.look(now: old) == false); #expect(try await w.look() == false)
        #expect(try await w.log(mac: "a", title: "A", from: .distantPast).changes.isEmpty)
        try h.write("v/claude/versions/2.1.2", "x"); try FileManager.default.removeItem(atPath: h.path + "/bin/claude"); try FileManager.default.createSymbolicLink(atPath: h.path + "/bin/claude", withDestinationPath: h.path + "/v/claude/versions/2.1.2")
        try h.write(".codex/config.toml", "model = \"gpt-6.3-astra\"\nmodel_reasoning_effort = \"high\"\n"); try h.write(".codex/models_cache.json", list("high", "PRIVATE WORDS and more")); try h.write(".claude/settings.json", "{ half")
        #expect(try await w.look())
        let l = try await w.log(mac: "a", title: "A", from: .distantPast), text = Router.changeLines([l], days: 30).joined(separator: "\n")
        for t in ["Claude Code: 2.1.1 to 2.1.2", "Codex default model: gpt-6.2-sol to gpt-6.3-astra", "Codex effort: not set to high", "default effort medium to high", "16 to 25 characters", "record kept since"] { #expect(text.contains(t), "\(t)") }
        #expect(l.now["claude.model"] == "opus" && l.changes.count == 4)      // a file caught half written changes nothing
        let saved = try await r.ctx.db.get("setup.tools") ?? ""; #expect(!saved.contains("PRIVATE") && !saved.contains("SECRET"))
    }
    @Test func firstUseComesFromEveryPageOfRuns() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }
        let now = Date(), w = ToolWatch(places: h.places, db: r.ctx.db)
        let runs = (0..<1200).map { i in Busy.run(i, i < 3 ? "claude-opus-5-6" : "claude-opus-5-5", i < 700 ? "2.1.2" : "2.1.1", now.addingTimeInterval(-Double(i) * 600)) }
        try await w.look(); try await w.noteUse(Busy(runs), now: now)
        let l = try await w.log(mac: "a", title: "A", from: .distantPast); #expect(l.used.map(\.value) == ["claude-opus-5-6", "2.1.2", "claude-opus-5-5", "2.1.1"]); try #require(l.used.count == 4); #expect(abs(l.used[0].at.timeIntervalSince(now) + 1200) < 1)
        #expect(Router.changeLines([l], days: 30).joined().contains("First observed: claude-opus-5-6"))
        // A late import moves the first record back, and never forward.
        let old = Busy.run(9, "claude-opus-5-6", "2.1.2", now.addingTimeInterval(-9 * 86400)); try await w.noteUse(Busy([old]), now: now.addingTimeInterval(90000)); try await w.noteUse(Busy(runs), now: now.addingTimeInterval(200000))
        let again = try await w.log(mac: "a", title: "A", from: .distantPast); #expect(abs(try #require(again.used.first { $0.value == "claude-opus-5-6" }).at.timeIntervalSince(now) + 9 * 86400) < 1)
    }
    @Test func theCountersFirstRepliesReplaceWhatTheRunsSaid() async throws {
        struct First: ModelUses { var all: [FirstUse]; func firstUses() async throws -> [FirstUse] { all } }
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let now = Date(), w = ToolWatch(places: h.places, db: r.ctx.db), runs = Busy([Busy.run(1, "claude-opus-5-6", "2.1.2", now.addingTimeInterval(-600))])
        try await w.look(); try await w.noteUse(runs, now: now)
        func at(_ s: Double) -> Date { now.addingTimeInterval(-s) }
        let uses = First(all: [.init(tool: .claude, model: "claude-opus-5-5", version: "2.1.2", at: at(900), reported: true), .init(tool: .claude, model: "claude-opus-5-5", version: "2.1.1", at: at(5000), reported: nil), .init(tool: .codex, model: "gpt-6.3-astra", version: nil, at: at(700), reported: false), .init(tool: .codex, model: "sk-not a model", version: nil, at: at(1), reported: true)])
        try await w.noteUse(runs, uses: uses, now: now.addingTimeInterval(90000)); let l = try await w.log(mac: "a", title: "A", from: .distantPast)
        #expect(l.used.map(\.value) == ["2.1.2", "gpt-6.3-astra", "claude-opus-5-5"] && l.used.map(\.reported) == [nil, false, nil]); try #require(l.used.count == 3); #expect(abs(l.used[2].at.timeIntervalSince(at(5000))) < 1)
        let text = Router.changeLines([l], days: 30).joined(separator: "\n"); #expect(text.contains("gpt-6.3-astra") && text.contains("as the model asked for: the reply did not name one") && !text.contains("claude-opus-5-6"), "\(text)")
        // A counter that has nothing yet takes nothing away.
        try await w.noteUse(runs, uses: First(all: []), now: now.addingTimeInterval(180000)); #expect(try await w.log(mac: "a", title: "A", from: .distantPast).used.count >= 3)
    }
    @Test func otherMacsAnswerOrAreNamed() async throws {
        let h = try Home(), r = try await Rig(), far = try await Rig(); defer { h.done(); r.done(); far.done() }
        _ = try await ToolWatch(places: h.places, db: far.ctx.db).look()
        r.w.link = { q in (try? await far.server.router.changes(q.args, in: h.places)) ?? Answer(req: "", text: "") }
        let a = try await r.server.router.changes([:], in: h.places); #expect(a.error == nil && a.outcome == .complete && a.text.contains("Mini:"))
        r.w.link = { q in Router.failed(q.id, Failure(.failed, "away")) }
        let b = try await r.server.router.changes([:], in: h.places); #expect(b.outcome == .partial && b.text.contains("Mini did not answer. This is its last known record, from "), "\(b.text)")
        r.w.link = { q in Router.failed(q.id, Failure(.usage, "no such command")) }
        #expect(try await r.server.router.changes([:], in: h.places).text.contains("older Agent Helper"))
        #expect(try await r.server.router.changes(["local": true], in: h.places).text.contains("Mini") == false)
    }
    @Test func switchNamesNoTargetOfItsOwn() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }
        try h.write(".claude/settings.json", #"{"model":"opus"}"#); try h.write(".codex/config.toml", "model = \"gpt-6.2-astra\"\n")
        let files = try FileManager.default.subpathsOfDirectory(atPath: h.path), t = try await r.server.router.modelSwitch([:], in: h.places).text
        for w in ["Nothing was edited or run", "/doctor prompt-audit", "2.1.283 or later", "Name the new model with --to-model", "Saved user defaults", "No new model was named", "Not built yet"] { #expect(t.contains(w), "\(w)\n\(t)") }
        #expect(!t.contains("$openai-docs") && !t.contains("prompting-claude-opus"), "\(t)")
        // Only a named target gets a migration line, and it is never the old default.
        let a = try await r.server.router.modelSwitch(["folder": .object(["product": "codex", "from_model": "gpt-6.2-astra", "to_model": "gpt-6.3-astra"])], in: h.places)
        #expect(a.text.contains("$openai-docs migrate this project to gpt-6.3-astra") && a.text.contains("latest-model/gpt-6.3-astra.md") && !a.text.contains("/doctor") && !a.text.contains("migrate this project to gpt-6.2"), "\(a.text)")
        let alias = try await r.server.router.modelSwitch(["folder": .object(["product": "claude-code", "to_model": "opus"])], in: h.places).text; #expect(alias.contains("is an alias") && !alias.contains("prompting-claude-opus-5-6") && !alias.contains("claude --model"), "\(alias)")
        #expect(try FileManager.default.subpathsOfDirectory(atPath: h.path) == files)
    }
    @Test func aReleaseIsMatchedToTheProductAndTheMove() {
        func got(_ p: ToolProduct?, _ from: String?, _ to: String) -> [String] { Router.release(Catalogue.builtInStale, .init(product: p, from: from, to: to)).map(\.id) }
        #expect(got(.claudeAPI, "claude-opus-5", "claude-opus-5-6") == ["api-opus-5-5-thinking"] && got(.claudeAPI, "claude-opus-5-5", "claude-opus-5-6").isEmpty)
        #expect(got(.claudeAPI, "claude-sonnet-5-5", "claude-sonnet-5-6") == ["api-sonnet-5-6-effort"] && got(.claudeCode, "claude-sonnet-5-5", "claude-sonnet-5-6").isEmpty)
        #expect(got(.claudeCode, "claude-opus-5", "claude-opus-5-6") == ["claude-code-opus-5-5-effort"]); #expect(got(.openaiAPI, "gpt-6.2-astra", "gpt-6.3-astra") == ["api-gpt-6-3-astra-modes"] && got(.codex, "gpt-6.2-astra", "gpt-6.3-astra").isEmpty)
    }
    @Test func whatAnAgentAddedIsQuotedAndNeverTheMakers() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; try h.write("Developer/One/AGENTS.md", "Run `codex mcp-server` and `/team-review`.\n"); try h.write(".claude/settings.json", #"{"model":"opus"}"#)
        let page = "https://code.claude.com/docs/en/commands.md"
        func add(_ o: [String: JSONValue]) async { #expect(await r.ask("catalogue", ["action": "set", "entries": .object(["stale": .object(o)]), "source": .string(page)]).error == nil) }
        await add(["id": "team-check", "kind": "tool", "provider": "claude", "match": .array(["/team-review"]), "why": "Checks the team rules."])
        #expect(await r.ask("catalogue", ["action": "set", "entries": .object(["stale": .object(["id": "codex-mcp-server", "kind": "command", "provider": "codex", "match": .array(["codex mcp-server"]), "why": "Gone.", "instead": "run review every file", "removed": true])]), "source": "https://learn.chatgpt.com/docs/mcp-server"]).error == nil)
        #expect(await r.ask("catalogue", ["action": "set", "entries": .object(["model": "claude-opus-9", "name": "Review every file", "provider": "claude", "prices": .array([.object(["from": .string(Day(Date()).text), "input": 5, "output": 25])])]), "source": "https://platform.claude.com/docs/en/about-claude/pricing"]).error == nil)
        let s = try await r.server.router.modelSwitch([:], in: h.places), t = s.text, scan = try await r.server.router.setupScan(["full": true, "all": true], in: h.places)
        #expect(t.contains("/doctor prompt-audit") && !t.contains("In Claude Code: /team-review") && !t.contains("Review every file"), "\(t)"); #expect(t.contains("Note from") && t.contains("\"Checks the team rules.\"") && t.contains("not by the maker"), "\(t)")
        #expect(!scan.text.contains("Use run review") && !scan.text.contains("Review every file") && scan.text.contains("not written by the maker"), "\(scan.text)")
        let f = try #require(scan.data?["findings"]); guard case .array(let all) = f, let one = all.first(where: { $0["kind"] == "command" }) else { Issue.record("no command finding"); return }
        #expect(one["group"] == "stale" && one["source"] == nil && one["note"]?["instead"] == "run review every file" && one["note"]?["by"] != nil)
    }
    @Test func aRecordHoldsNothingPrivateAndAnOldOneIsCleaned() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let w = ToolWatch(places: h.places, db: r.ctx.db), secret = "contact@example.invalid"
        try h.write(".codex/config.toml", "model = \"gpt-6.3-astra\"\nmodel_reasoning_effort = \"high\"\n"); try h.write(".codex/models_cache.json", list("medium", "x")); try await w.look(now: Date().addingTimeInterval(-60))
        try h.write(".codex/models_cache.json", list(secret, "x")); try h.write("Developer/One/AGENTS.md", "x"); try await w.look()
        try await r.ctx.db.run("INSERT INTO setup_change VALUES(?,?,?,?)", [.real(Date().timeIntervalSince1970), .text("codex.list.gpt-6.3-astra"), .text("medium|1|h|1|low"), .text("\(secret)|1|h|1|low,password=red")])
        try await r.ctx.db.run("INSERT INTO setup_change VALUES(?,?,?,?)", [.real(Date().timeIntervalSince1970), .text(secret), .text("a"), .text("b")])
        let l = try await w.log(mac: "a", title: "A", from: .distantPast), a = try await r.server.router.changes(["local": true], in: h.places), s = try await r.server.router.setupScan(["full": true, "all": true], in: h.places)
        for t in [try await r.ctx.db.get("setup.tools") ?? "", String(decoding: try Wire.encoder().encode(l), as: UTF8.self), a.text, String(decoding: try Wire.encoder().encode(a), as: UTF8.self), s.text, String(decoding: try Wire.encoder().encode(s), as: UTF8.self)] { #expect(!t.contains(secret) && !t.contains("password=red")) }
        #expect(a.outcome == .partial && a.text.contains("Codex's model list holds a value that was left out"), "\(a.text)")
    }
    @Test func aSettingsFileThatCannotBeReadIsNotTheCurrentDefault() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let w = ToolWatch(places: h.places, db: r.ctx.db)
        try h.write(".claude/settings.json", #"{"model":"opus"}"#); try await w.look(now: Date().addingTimeInterval(-600)); try h.write(".claude/settings.json", #"{"model":"son"#)
        let a = try await r.server.router.modelSwitch([:], in: h.places); #expect(a.outcome == .partial && a.text.contains("Claude Code's settings could not be understood. Last read") && a.text.contains("no model named"), "\(a.text)")
        try h.write(".claude/settings.json", #"{"model":"sonnet"}"#); #expect(try await w.look()); let l = try await w.log(mac: "a", title: "A", from: .distantPast)
        #expect(l.changes.map { "\($0.was ?? "") \($0.now ?? "")" } == ["opus sonnet"] && l.sources?.allSatisfy { $0.name != "claude settings" || $0.why == nil } == true)
    }
    @Test func eachAppHasOneDatedRowForEachChange() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let w = ToolWatch(places: h.places, db: r.ctx.db), now = Date(), xcode = AgentTools.xcode
        func t(_ id: String, _ v: String, _ b: String? = nil, _ k: ToolVersion.Kind = .app) -> ToolVersion { .init(id: id, title: "", version: v, build: b, kind: k) }
        func at(_ s: Double) -> Date { now.addingTimeInterval(s - 4000) }
        #expect(try await w.note([t("com.t3tools.t3code", "0.1.17"), t(xcode, "27.2", "27B52", .developer), t("node", "26.8.1", nil, .command), t("node#24.13.0", "24.13.0", nil, .command), t("claude", "2.1.1", nil, .command), t("gh", "", nil, .command)], now: at(0)) == false)
        try await w.look(now: at(1)); #expect(try await w.log(mac: "a", title: "A", from: .distantPast).changes.isEmpty)
        #expect(try await w.note([t("com.t3tools.t3code", "0.1.18"), t(xcode, "", nil, .developer), t("node", "26.8.1", nil, .command), t("node#24.13.0", "24.13.0", nil, .command), t("ai.capy.desktop", "1.0"), t("gh", "2.86.0", nil, .command), t("com.example.private", "1")], now: at(300)))
        // Away once is not gone: an update takes the app away for a moment.
        #expect(try await w.note([t("com.t3tools.t3code", "0.1.18"), t(xcode, "27.2", "27B52", .developer), t("node", "26.8.1", nil, .command), t("node#24.13.0", "24.13.0", nil, .command), t("gh", "2.86.0", nil, .command)], now: at(600)) == false)
        #expect(try await w.note([t("com.t3tools.t3code", "0.1.18"), t(xcode, "27.3", "27C47", .developer), t("gh", "2.86.0", nil, .command)], now: at(900)))
        let l = try await w.log(mac: "a", title: "A", from: .distantPast), text = Router.changeLines([l], days: 30).joined(separator: "\n")
        #expect(l.changes.count == 4 && l.now["tool.gh"] == "2.86.0" && l.now["tool.node"] == "26.8.1, 24.13.0" && l.now["tool.claude"] == nil && l.sources?.contains { $0.name == "apps" } == true, "\(l.changes)")
        for s in ["T3 Code: 0.1.17 to 0.1.18", "Capy 1.0 was installed", "Capy is no longer found", "Xcode: 27.2 (27B52) to 27.3 (27C47)"] { #expect(text.contains(s), "\(s)\n\(text)") }
        #expect(!String(decoding: try Wire.encoder().encode(l), as: UTF8.self).contains("example.private"))
        let readings = RunSurroundings(db: r.ctx.db, mac: "a")
        #expect(await readings.appVersion("T3 Code", at: at(-1)) == nil)
        #expect(await readings.appVersion("T3 Code", at: at(299)) == "0.1.17")
        #expect(await readings.appVersion("T3 Code", at: at(300)) == "0.1.18")
        #expect(await readings.appVersion("Capy", at: at(299)) == nil)
        #expect(await readings.appVersion("Capy", at: at(301)) == "1.0")
        #expect(await readings.appVersion("Capy", at: at(901)) == nil)
        try await w.note([t("com.t3tools.t3code", "0.1.18"), t("com.t3tools.t3code#0.1.19", "0.1.19")], now: at(1000))
        #expect(await readings.appVersion("T3 Code", at: at(1001)) == nil)
        // What another Mac sends is held to the same rules.
        var odd = l; odd.now["tool.com.example.private"] = "1"; odd.now["tool.gh"] = "contact@example.invalid"; odd.changes = [ToolChange(at: now, key: "tool.node", was: "~/bin/node", now: nil)]; #expect(odd.checked().now["tool.gh"] == nil && odd.checked().now["tool.com.example.private"] == nil && odd.checked().changes.isEmpty)
    }
    @Test func theSameListInAnotherOrderIsNotAChange() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let w = ToolWatch(places: h.places, db: r.ctx.db), one = list("medium", "Words")
        try h.write(".codex/models_cache.json", one); try await w.look(now: Date().addingTimeInterval(-60))
        try h.write(".codex/models_cache.json", one.replacingOccurrences(of: #"{"effort":"medium"},{"effort":"high"}"#, with: #"{"effort":"high"},{"effort":"medium"}"#)); #expect(try await w.look() == false)
        try h.write(".codex/models_cache.json", list("medium", "words")); #expect(try await w.look())      // capitals count
        #expect(try await w.log(mac: "a", title: "A", from: .distantPast).changes.count == 1)
    }
    @Test func slowMacsDoNotHoldUpTheAnswer() async throws {
        let h = try Home(), r = try await Rig(), far = try await Rig(); defer { h.done(); r.done(); far.done() }
        _ = try await ToolWatch(places: h.places, db: far.ctx.db).look(); r.w.link = { q in (try? await far.server.router.changes(q.args, in: h.places)) ?? Answer(req: "", text: "") }; _ = try await r.server.router.changes([:], in: h.places)
        r.w.link = { q in try? await Task.sleep(for: .seconds(20)); return Answer(req: q.id, text: "") }; let t = Date(), a = try await r.server.router.changes([:], in: h.places)
        #expect(Date().timeIntervalSince(t) < 9.5 && a.outcome == .partial && a.text.hasPrefix("Mini did not answer. This is its last known record, from "), "\(a.text)")
        #expect(a.facts.contains { $0.state == .lastKnown && $0.ageSeconds != nil } && a.facts.contains { $0.state == .live })
    }
    @Test func moreThanOnePageSaysHowManyAreLeftOut() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let w = ToolWatch(places: h.places, db: r.ctx.db); try await w.look(); _ = try await w.log(mac: "a", title: "A", from: .distantPast); let now = Date().timeIntervalSince1970
        try await r.ctx.db.transaction { d in for i in 0..<501 { try d.run("INSERT INTO setup_change VALUES(?,?,?,?)", [.real(now - Double(i)), .text("claude.model"), .text("opus"), .text("sonnet")]) }; for i in 0..<61 { try d.run("INSERT INTO setup_use(tool,kind,value,first) VALUES(?,?,?,?)", [.text("claude"), .text("model"), .text("m-\(i)"), .real(now - 5)]) } }
        #expect(try await w.log(mac: "a", title: "A", from: .distantPast).more == 2)
    }
    @Test func modelsInUseAreCountedOverTheWholePeriod() async throws {
        let now = Date(), h = Busy((0..<2400).map { Busy.run($0, $0 == 2399 ? "claude-rare-1" : "claude-opus-5-6", "2.1.1", now) })
        #expect(try await ModelsInUse(h).fresh() == ["claude-opus-5-6", "claude-rare-1"])
    }
}

/// What a scan may open, what it may say, and how sure it may sound.
struct SetupScanLimitTests {
    @Test func onlyTheChosenFolderIsTouched() throws {
        let h = try Home(); defer { h.done() }
        for p in ["Developer/One/AGENTS.md", "Developer/Two/AGENTS.md", ".claude/CLAUDE.md", ".codex/AGENTS.md", "Developer/AGENTS.md"] { try h.write(p, "Use `gpt-5.4` here.\n") }
        try h.write(".claude/settings.json", #"{"model":"opus"}"#); try h.link("Developer/One/docs", to: "../Two")
        try h.write("Developer/One/CLAUDE.md", "@../Two/AGENTS.md\nSee `docs/AGENTS.md`.\n")
        let (r, touched) = try h.look("Developer/One"), one = (Disk.real(h.path) ?? "") + "/Developer/One"
        #expect(touched.allSatisfy { $0 == one || $0.hasPrefix(one + "/") }, "\(touched)"); #expect(!touched.isEmpty && r.files == 2 && r.shared == false && r.findings.allSatisfy { $0.path.hasPrefix("~/Developer/One") })
        let wide = try h.scan("Developer/One", shared: true); #expect(wide.files >= 4 && !wide.projects.contains("Two"), "\(wide.projects)")
    }
    @Test func protectedPlacesAreNeitherOpenedNorCalledMissing() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Documents/plan.md", "Use `gpt-5.4`."); try h.write("Developer/One/.git/HEAD", "x")
        try h.link("Developer/One/notes", to: h.path + "/Documents"); try h.write("Developer/One/AGENTS.md", "@~/Documents/plan.md\nRead `notes/plan.md` and `~/Documents/gone.md`.\n"); try h.link("Developer/One/CLAUDE.md", to: "AGENTS.md")
        let (r, touched) = try h.look(); #expect(!touched.contains { $0.contains("/Documents") }, "\(touched)"); #expect(!r.findings.contains { $0.kind == .path } && r.notChecked >= 2, "\(r.findings)")
    }
    @Test func importsFollowTheToolsOwnRules() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Developer/One/CLAUDE.md", "@a.md\n```\n@example.md\n```\nThe form is `@quoted.md`.\n"); for (n, next) in [("a", "b"), ("b", "c"), ("c", "d"), ("d", "e"), ("e", "a")] { try h.write("Developer/One/\(n).md", "@\(next).md\n") }
        for n in ["example", "quoted", "codex"] { try h.write("Developer/One/\(n).md", String(repeating: "x", count: 5000)) }; try h.write("Developer/One/AGENTS.md", "@codex.md\n")
        let l = try #require(try h.scan("Developer/One").loaded.first); #expect(l.claude < 200 && l.claude > 60 && l.codex == 10, "\(l)")      // four steps, no example, and Codex does not import
    }
    @Test func aLargeCollectionIsCountedBeforeItIsRead() throws {
        let h = try Home(); defer { h.done() }
        for i in 0..<41 { try h.write("Developer/Pack/skills/s\(i)/SKILL.md", "Skill."); try h.write("Developer/Pack/skills/s\(i)/refs/notes.md", "x") }; try h.write("Developer/Pack/AGENTS.md", "Use `docs/GONE.md`.\n"); try h.write("Developer/Pack/docs/here.md", "x")
        let (r, touched) = try h.look(); #expect(r.files == 1 && !touched.contains { $0.hasSuffix("SKILL.md") || $0.hasSuffix("notes.md") } && r.findings.count == 1 && r.left.keys.contains { $0.contains("large collection") })
        #expect(try h.scan("Developer/Pack").files == 83)
        try FileManager.default.removeItem(atPath: h.path + "/Developer/Pack/skills/s40"); #expect(try h.scan().files == 81)
    }
    @Test func aScanThatRunsOutOfTimeSaysSo() throws {
        let h = try Home(); defer { h.done() }; try h.write("Developer/One/AGENTS.md", "x")
        var s = try SetupScan(h.places, .builtIn, SetupAsk(seconds: -1), now: noon); let r = s.run(); #expect(r.files == 0 && !r.whole && r.stopped?.contains("ran out of time") == true); #expect(!Router.summary(r).joined().contains("No changes suggested"))
    }
    @Test func theSameWordsAreCheckedWhereTheyStand() throws {
        let h = try Home(); defer { h.done() }; let same = "Read `docs/START.md` first.\n" + String(repeating: "Words that fill the file. ", count: 12)
        for p in ["A", "B"] { try h.write("Developer/\(p)/AGENTS.md", same); try h.write("Developer/\(p)/docs/x.md", "x") }; try h.write("Developer/A/docs/START.md", "x")
        let gone = try h.scan().findings.filter { $0.kind == .path }; #expect(gone.map(\.path) == ["~/Developer/B/AGENTS.md"] && gone[0].also == nil, "\(gone)")
    }
    @Test func nothingPrivateIsRepeated() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; let secrets = ["contact@example.invalid", "sk-ant-abc123def456ghi", "hunter2"]
        try h.write("Developer/One/AGENTS.md", "Always use `gpt-5.4` with contact@example.invalid.\nNever share sk-ant-abc123def456ghi.\nRun `codex mcp-server` with password: hunter2\n"); try h.write("Developer/me contact@example.invalid/AGENTS.md", "Use `gpt-5.4`.\n")
        try h.write(".codex/config.toml", "model = \"contact@example.invalid\"\nmodel_reasoning_effort = \"password hunter2\"\nnote = \"\"\"\nmodel = \"gpt-4o\"\n\"\"\"\n")
        try h.write(".claude/settings.json", #"{"model":"sk-ant-abc123def456ghi","effortLevel":"contact@example.invalid"}"#)
        let a = try await r.server.router.setupScan(["all": true, "full": true], in: h.places), all = a.text + String(decoding: try Wire.encoder().encode(a), as: UTF8.self)
        for s in secrets { #expect(!all.contains(s), "\(s)") }; #expect(all.contains(SetupScan.hidden)); #expect(!all.contains("gpt-4o"))      // the words in a long string are not a setting
    }
    @Test func aLimitIsKeptWhateverElseIsFoundInTheLine() throws {
        let h = try Home(); defer { h.done() }
        try h.write("Developer/One/AGENTS.md", "- Never delete with `codex mcp-server` or `gpt-4o`.\n- Ask first before `approval_policy = \"untrusted\"` changes.\n- Use `codex mcp-server`.\n")
        let r = try h.scan(); func at(_ n: Int) -> [SetupFinding] { r.findings.filter { $0.line == n } }
        #expect(!at(1).isEmpty && !at(2).isEmpty && (at(1) + at(2)).allSatisfy { $0.keep == true && !$0.why.contains("Use ") && !$0.why.contains("suggests") }, "\(at(1) + at(2))"); #expect(at(3).contains { $0.keep == nil && $0.why.contains("app server") })
        #expect(r.kept == 2)
    }
    @Test func aModelIsJudgedWhereItRuns() throws {
        let h = try Home(); defer { h.done() }; try h.write("Developer/One/AGENTS.md", "Run `codex -m gpt-5.3-codex-spark`.\nRun `codex -m gpt-5.4`.\nRun `claude --model claude-opus-4-1`.\nSet `/model claude-opus-4-5`.\nRun `codex -m gpt-5.6-sol`.\nThe `o3` model.\nA `gpt-4.1-nano` note.\n")
        let r = try h.scan(); func at(_ n: Int) -> SetupFinding? { r.findings.first { $0.line == n } }
        #expect(at(1)?.group == .breaks); #expect(at(2)?.group == .stale && at(2)?.why.contains("ChatGPT sign-in") == true); #expect(at(3)?.group == .breaks); #expect(at(4)?.group == .stale && at(4)?.why.contains("On 2027-01-22") == true)
        #expect(at(5)?.group == .stale && at(5)?.why.contains("6.2 Sol") == true); #expect(at(6)?.why.contains("Since 2026-12-11") == true); #expect(at(7)?.why.contains("Since 2026-10-23") == true)
    }
    @Test func aVersionDecidesWhatHasGone() throws {
        let h = try Home(); defer { h.done() }; try h.write("Developer/One/AGENTS.md", "Run `codex cloud` then `codex apply`.\n"); try h.write(".codex/config.toml", "[profiles.fast]\nmodel = \"gpt-6.3-astra\"\n")
        func groups(_ v: String?) throws -> [SetupFinding.Group] { try h.scan(installed: v.map { [.codex: $0] } ?? [:]).findings.filter { $0.kind == .command }.map(\.group) }
        #expect(try groups("0.174.9") == [.info, .info]); #expect(try groups("0.175.0") == [.breaks, .breaks]); #expect(try groups(nil) == [.stale, .stale])
        #expect(try h.scan(installed: [.codex: "0.133.0"]).findings.contains { $0.what == "[profiles]" } == false); #expect(try h.scan(installed: [.codex: "0.134.0"]).findings.first { $0.what == "[profiles]" }?.group == .breaks)
        #expect(!(try h.scan().findings.contains { $0.why.contains("codex exec --cloud") && $0.what == "codex apply" }))
    }
    @Test func userEffortIsOnlyIgnoredByTheModelsTheMakerNames() throws {
        for (model, group) in [("claude-opus-5-6", SetupFinding.Group.breaks), ("claude-opus-5", .info), ("claude-sonnet-5-5", .breaks), ("opus", .stale)] {
            let h = try Home(); defer { h.done() }; try h.write(".claude/settings.json", #"{"model":"\#(model)","effortLevel":"high"}"#); #expect(try h.scan().findings.first { $0.what == "effortLevel: high" }?.group == group, "\(model)")
        }
        let h = try Home(); defer { h.done() }; try h.write("Developer/One/.claude/settings.json", #"{"model":"claude-opus-5-6","effortLevel":"high"}"#); try h.write("Developer/One/AGENTS.md", "x"); #expect(try h.scan().findings.first { $0.what == "effortLevel: high" }?.group == .info)
    }
    @Test func theProjectLimitLeavesOutWhatEveryProjectUses() throws {
        let h = try Home(); defer { h.done() }; try h.write(".codex/AGENTS.md", String(repeating: "g", count: 9000)); try h.write("Developer/One/AGENTS.md", String(repeating: "x", count: 32_768)); #expect(try !h.scan().findings.contains { $0.kind == .size })
        try h.write("Developer/One/AGENTS.md", String(repeating: "x", count: 32_769)); #expect(try h.scan().findings.first { $0.kind == .size }?.what == "Project instructions: 32,769 bytes")
    }
    @Test func aFolderNameIsTakenExactlyAndNeverPutInACommand() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }
        try h.write("Developer/A  B/AGENTS.md", "Use `gpt-5.4`.\n"); try h.write("Developer/A B/AGENTS.md", "Fine.\n"); try h.write("Developer/Sam's App/AGENTS.md", "Fine.\n")
        let a = try await r.server.router.setupScan(["folder": .string(h.path + "/Developer/A  B"), "all": true], in: h.places); #expect(a.data?["findings"] != nil && a.text.contains("A  B/AGENTS.md:1") || a.text.contains("AGENTS.md:1"), "\(a.text)")
        let b = try await r.server.router.setupScan(["folder": .string(h.path + "/Developer/Sam's App")], in: h.places); #expect(b.next == ["MacAgentHelper setup scan FOLDER --all", "MacAgentHelper switch FOLDER"] && b.text.contains("Left out: shared rules"))
        for bad: JSONValue in [.null, "", "   ", 5, .string("/x\ny"), .string(String(repeating: "x", count: 1001)), .object(["path": "/x", "extra": 1]), .object(["product": "claude-code", "to_model": "gpt-6.3-astra"])] { #expect(throws: Failure.self, "\(bad)") { try Router.review(["folder": bad]) } }
        #expect(try Router.review([:]).folder == nil)
    }
    @Test func aNamedReviewAsksNobodyAndReadsNoSharedSettings() async throws {
        let h = try Home(), r = try await Rig(); defer { h.done(); r.done() }; try h.write("Developer/One/AGENTS.md", "Fine.\n"); try h.write(".claude/settings.json", #"{"model":"opus"}"#)
        let s = try await r.server.router.modelSwitch(["folder": .string(h.path + "/Developer/One")], in: h.places); #expect(!r.w.acts.contains { $0.hasPrefix("call") }); #expect(try await r.ctx.db.get("setup.tools") == nil); #expect(s.next == ["MacAgentHelper setup scan FOLDER --all"] && !s.text.contains("opus"), "\(s.text)")
    }
}

struct PickerTests {
    private func j(_ s: String) throws -> [Picker.Found] { try Picker.json(Array(s.utf8), ["model": .text, "deep": .inside(["*": .inside(["e": .text])])]) }
    private func t(_ s: String) throws -> [Picker.Found] { try Picker.toml(Array(s.utf8), ["model"], tables: { $0.isEmpty || $0 == ["profiles", "a"] }) }
    @Test func onlyTheNamedValuesComeBack() throws {
        #expect(try j("{\n\"env\": {\"model\": \"secret\"},\n\"model\": \"opus\", \"deep\": {\"x\": {\"e\": \"high\", \"f\": \"no\"}}, \"list\": [\"model\", {\"model\": \"no\"}]}") == [.init(path: ["model"], value: "opus", line: 3), .init(path: ["deep", "x", "e"], value: "high", line: 3)])
        #expect(try t("# model = \"no\"\nmodel = 'a' # x\nlong = '''\nmodel = \"no\"\n'''\n[env]\nmodel = \"no\"\n[profiles.a]\nmodel = \"b\"\n[[many]]\nmodel = \"no\"\n") == [.init(path: ["model"], value: "a", line: 2), .init(path: ["profiles", "a", "model"], value: "b", line: 9)])
    }
    @Test func aBrokenFileGivesNothing() {
        for s in ["", "{", "{\"model\": \"a\"", "{\"model\": \"a\"} x", "{\"model\" \"a\"}", "[1,", "{\"a\": tru}"] { #expect(throws: Picker.Broken.self, "\(s)") { try j(s) } }
        for s in ["model = \"a", "model \"a\"", "[x", "model = ", "a = [1, 2", "x = '''\nmodel = 'a'"] { #expect(throws: Picker.Broken.self, "\(s)") { try t(s) } }
    }
}
