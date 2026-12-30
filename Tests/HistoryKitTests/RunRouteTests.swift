import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private actor Versions: RunReadings {
    private(set) var asked: [Date] = []
    func appVersion(_ app: String, at: Date) async -> String? { asked.append(at); return app == "T3 Code" ? "0.1.18" : nil }
    func limitsAround(account: String, from: Date, to: Date) -> [RunLimit] { [] }
    func macDuring(from: Date, to: Date) -> RunMac? { nil }
}

@Suite struct RunRouteTests {
    private let a = "2026-05-01T10:00:00Z", b = "2026-05-01T10:01:00Z", c = "2026-05-01T10:02:00Z"
    private let cloud = #"{"type":"api-request-route","provider":"bedrock","sessionId":"s1"}"#
    private let counts = [10, 0, 0, 5, 0]
    private func spans(_ m: UsageMac, _ name: String = "s1") async throws -> [RunRoute] {
        let store = await m.engine.usageCounter().store
        return try await store.change { db in try store.routes(store.words.id(name, db), db) }
    }
    @Test func amountsTheToolsTell() {
        #expect(UsageTold.amounts(.claude) == [.newInput, .cacheRead, .cacheWrite5m, .cacheWrite1h, .output, .thinking])
        #expect(UsageTold.amounts(.codex) == [.newInput, .cacheRead, .cacheWrite, .output, .thinking])
        #expect(UsageTold.amounts(.antigravity) == [.newInput, .cacheRead, .output])
    }
    @Test func claudeChangesEffortThenSpeed() async throws {
        let m = try await UsageMac()
        func line(_ id: String, _ time: String, _ effort: String, _ speed: String) -> String {
            reply(id, time, more: #","speed":"\#(speed)","service_tier":"scale_2""#).replacingOccurrences(of: #""requestId""#, with: #""requestedModel":"amber-2","effort":"\#(effort)","promptCacheRequested":"1h","requestId""#)
        }
        try m.write([line("1", a, "low", "fast"), line("2", b, "max", "fast"), line("3", c, "max", "steady")])
        try await m.count()
        let s = try await spans(m)
        #expect(s.map(\.effort) == ["low", "max", "max"] && s.map(\.speed) == ["fast", "fast", "steady"])
        #expect(s.allSatisfy { $0.asked == "amber-2" && $0.effortHow == "said" && $0.speedHow == "said" && $0.tier == "scale_2" && $0.cacheAsked == "1h" })
        try m.append(reply("4", "2026-05-01T10:03:00Z") + "\n"); try await m.count()
        let last = try #require(try await spans(m).last)
        #expect(last.effort == nil && last.effortHow == nil && last.speed == nil && last.speedHow == nil && last.cacheAsked == nil)
    }
    @Test func usesFollowEachRequestAndAddUp() async throws {
        let m = try await UsageMac()
        func line(_ id: String, _ time: String, _ effort: String, _ speed: String) -> String {
            reply(id, time, new: 10, read: 4, w5: 2, w1: 3, out: 6, think: 1, more: #","speed":"\#(speed)","service_tier":"scale_2""#)
                .replacingOccurrences(of: #""requestId""#, with: #""effort":"\#(effort)","requestId""#)
        }
        let first = line("1", a, "low", "fast").replacingOccurrences(of: #""message":{"#, with: #""message":{"diagnostics":{"cache_miss_reason":{"type":"system_changed"}},"#)
        try m.write([first, line("2", b, "low", "fast"), line("3", c, "max", "steady")])
        try await m.count()
        let plain = try #require(try await m.facts().runs.first)
        #expect(plain.uses == nil)
        var f = try #require(try await m.facts { $0.uses = true }.runs.first)
        let rows = try #require(f.uses)
        #expect(rows.count == 2 && rows.allSatisfy { $0.model == "amber" && $0.effortHow == "said" && $0.tier == "scale_2" })
        let low = try #require(rows.first { $0.effort == "low" }), high = try #require(rows.first { $0.effort == "max" })
        #expect(low.speed == "fast" && low.fast == true && low.requests == 2 && low.cacheMisses == 1)
        #expect(low.input == 20 && low.cacheRead == 8 && low.cacheWrite == 10 && low.cacheWrite5m == 4 && low.cacheWrite1h == 6)
        #expect(low.output == 12 && low.thinking == 2)
        #expect(high.speed == "steady" && high.fast == false && high.requests == 1 && high.cacheMisses == 0)
        #expect(high.input == 10 && high.cacheRead == 4 && high.cacheWrite == 5 && high.cacheWrite5m == 2 && high.cacheWrite1h == 3)
        #expect(high.output == 6 && high.thinking == 1)
        #expect(f.requests == low.requests + high.requests)
        #expect(f.tokens?.total == rows.flatMap { [$0.input, $0.cacheRead, $0.cacheWrite, $0.output] }.compactMap { $0 }.reduce(0, +))
        f.uses = nil; #expect(f == plain)
    }
    @Test func aCopiedStartCountsWithTheOnlyKnownMac() async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"), first = reply("1", a)
        try pro.write([first, reply("2", b, cwd: "/Users/made-up-pro/Park")]); try mini.write([first])
        try await pro.count(); try await mini.count(); try await mini.share(with: pro)
        let page = try await pro.facts { $0.uses = true }, f = try #require(page.runs.first)
        #expect(page.runs.count == 1 && f.mac == "pro" && f.requests == 2)
        let uses = try #require(f.uses)
        #expect(uses.reduce(0) { $0 + $1.requests } == f.requests)
        #expect(uses.compactMap(\.input).reduce(0, +) == f.tokens?.input)
    }
    @Test func codexGivesOnlyTheWholeWrite() async throws {
        let m = try await UsageMac()
        try m.write([meta("c1", a), #"{"type":"turn_context","payload":{"model":"mint","effort":"high"}}"#, record("1", b, [20, 4, 3, 5, 0])])
        try await m.count()
        let u = try #require(try await m.facts { $0.uses = true }.runs.first?.uses?.first)
        #expect(u.model == "mint" && u.modelTold == false && u.fast == false && u.effort == "high" && u.effortHow == "setting")
        #expect(u.input == 13 && u.cacheRead == 4 && u.cacheWrite == 3 && u.thinking == 0)
        #expect(u.cacheWrite5m == nil && u.cacheWrite1h == nil && u.cacheMisses == nil)
        try await m.context.db.run("DELETE FROM run_route")
        let old = try #require(try await m.facts { $0.uses = true }.runs.first?.uses?.first)
        #expect(old.effort == "high" && old.effortHow == nil && old.speed == nil && old.tier == nil)
    }
    @Test func codexSettingsSurviveAPause() async throws {
        let m = try await UsageMac()
        let settings = #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"iris","reasoning_effort":"low","service_tier":"priority"}}}"#
        let context = #"{"type":"turn_context","payload":{"model":"mint","effort":"xhigh"}}"#
        try m.write([meta("c1", a), settings, record("1", a, counts), context, record("2", b, counts)])
        try await m.count()
        try m.append(settings.replacingOccurrences(of: #","service_tier":"priority""#, with: "") + "\n" + record("3", c, counts) + "\n")
        try await m.count()
        let s = try await spans(m, "c1")
        // A model in the thread's settings holds from its next turn on, and that turn names it itself.
        #expect(s.map(\.asked) == ["iris", "mint", "mint"] && s.map(\.tier) == ["priority", "priority", nil])
        #expect(s.map(\.effort) == ["low", "xhigh", "xhigh"])
        #expect(s.allSatisfy { $0.effortHow == "setting" && $0.speed == nil && $0.speedHow == nil && $0.cacheAsked == nil })
    }
    @Test func aMissBelongsToOneReply() async throws {
        let m = try await UsageMac(home: "/work"), other = try await UsageMac("mini"), db = m.context.db
        func line(_ id: String, _ time: String, _ miss: String) -> String {
            reply(id, time).replacingOccurrences(of: #""message":{"#, with: #""message":{"diagnostics":{"cache_miss_reason":\#(miss)},"#)
        }
        let one = line("1", a, #"{"type":"messages_changed","cache_missed_input_tokens":8}"#)
        try m.write([one, line("1", a, "null"), reply("1", a, out: 20), line("2", b, #"{"type":"system_changed"}"#), line("3", c, #"{"type":"something else"}"#)])
        try await m.count()
        func check(_ db: Database) async throws {
            let rows = try await db.run("SELECT m.* FROM usage_miss m JOIN usage_request r ON r.key=m.key ORDER BY r.at")
            #expect(rows.map { $0["reason"]?.string } == ["messages_changed", "system_changed", "other"])
            #expect(rows.map { $0["tokens"]?.int } == [8, nil, nil])
            #expect(rows.first?["key"]?.int == UsageItem.key("claude|m1|r1"))
        }
        try await check(db)
        try await db.run("DELETE FROM usage_miss"); try await db.run("INSERT INTO run_again(path,modified) SELECT path,modified FROM usage_file")
        try await m.count(); try await check(db)
        try await m.share(with: other); try await check(other.context.db)
        try await db.run("DELETE FROM usage_request WHERE key=?", [.int(UsageItem.key("claude|m1|r1"))])
        try await db.run("DELETE FROM usage_request WHERE key=?", [.int(UsageItem.key("claude|m2|r2"))])
        #expect(try await db.run("SELECT reason FROM usage_miss").map { $0["reason"]?.string } == ["other"])
    }
    @Test func aChatGoesOnInAnotherApp() async throws {
        let m = try await UsageMac()
        let first = reply("1", a).from("cli"), second = reply("2", b).from("t3code").replacingOccurrences(of: #""entrypoint":"#, with: #""entrypointInherited":true,"entrypoint":"#)
        try m.write([cloud, first, reply("h", a, agent: "helper").from("vscode"), second]); try await m.count()
        let s = try await spans(m)
        #expect(s.map(\.app) == ["Claude Code", "T3 Code"] && s.map(\.how) == ["said", "inherited"])
        #expect(s.map(\.at) == [at(a).timeIntervalSince1970, at(b).timeIntervalSince1970] && s.allSatisfy { $0.route == "cloud" })
        #expect(try await spans(m, "helper").isEmpty)
        let f = try #require(try await m.facts { $0.app = "T3 Code" }.runs.first)
        #expect(f.appWord == "cli" && f.app == "T3 Code" && f.appHow == "inherited" && f.engine == "claude-code" && f.route == "cloud")
        try m.write([first], "copy.jsonl"); try await m.count(); #expect(try await spans(m) == s)
    }
    @Test func aLateRouteFillsTheSpanAndSurvivesAPause() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", a).from("cli")]); try await m.count()
        try m.append(cloud + "\n"); try await m.count()
        #expect(try await spans(m).map(\.route) == ["cloud"])
        try m.append(reply("2", b).from("cli", version: "2.0.2") + "\n"); try await m.count()
        let s = try await spans(m); #expect(s.map(\.engineVersion) == ["2.0.1", "2.0.2"] && s.last?.route == "cloud")
        try m.append(cloud.replacingOccurrences(of: "bedrock", with: "openrouter") + "\n" + reply("3", c).from("cli", version: "2.0.2") + "\n"); try await m.count()
        #expect(try await spans(m).map(\.route) == ["cloud", "cloud", "router"])
    }
    private func session(_ id: String, _ provider: String) -> String {
        meta(id, a).replacingOccurrences(of: #""cwd":"#, with: #""originator":"cli","cli_version":"0.9","model_provider":"\#(provider)","cwd":"#)
    }
    @Test func onlyTheKindOfRouteIsKept() async throws {
        let m = try await UsageMac(), db = m.context.db
        for (id, provider) in [("c1", "openai"), ("c2", "openrouter"), ("c3", "made-up.example.invalid")] {
            try m.write([session(id, provider), record(id, b, counts, thread: id, session: id)], id + ".jsonl")
        }
        try await m.count()
        let first = try #require(try await spans(m, "c1").first)
        #expect(first.app == "Codex CLI" && first.engine == "codex" && first.engineVersion == "0.9" && first.route == nil)
        try m.append(#"{"timestamp":"\#(c)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"plan_type":"made-up-plan"}}}"# + "\n", "c1.jsonl")
        try await m.count(); await m.engine.joinRuns(nil, deadline: 20)
        #expect(try await spans(m, "c1").map(\.route) == ["plan"])
        #expect(try await spans(m, "c2").map(\.route) == ["router"])
        #expect(try await spans(m, "c3").map(\.route) == ["other"])
        for t in try await db.run("SELECT name FROM sqlite_master WHERE type='table'").compactMap({ $0["name"]?.string }) {
            for row in try await db.run("SELECT * FROM \(t)") { for value in row.values {
                let s = switch value { case .text(let s): s; case .blob(let d): String(decoding: d, as: UTF8.self); default: "" }
                #expect(!s.contains("made-up.example.invalid") && !s.contains("openrouter") && !s.contains("made-up-plan"))
            } }
        }
    }
    @Test func antigravityHasNoRecordedRoute() async throws {
        let m = try await UsageMac(folderName: "antigravity:default")
        try m.write([#"{"type":"PLANNER_RESPONSE","step_index":1,"created_at":"2026-05-01T10:00:00Z","model":"sky","input_tokens":8,"output_tokens":3}"#], "x/.system_generated/logs/transcript_full.jsonl")
        try await m.count()
        #expect(try await spans(m, "x") == [RunRoute(at: at(a).timeIntervalSince1970, engine: "antigravity")])
    }
    @Test func antigravityKeepsTheWholeName() async throws {
        let m = try await UsageMac(folderName: "antigravity:default")
        try m.write([#"{"step_index":1,"created_at":"\#(a)","model":"gemini-4-neon-high","input_tokens":8,"output_tokens":3}"#], "x/.system_generated/logs/transcript_full.jsonl")
        try await m.count()
        let s = try #require(try await spans(m, "x").first), f = try #require(try await m.facts().runs.first)
        #expect(s.asked == nil && s.effort == "high" && s.effortHow == "name")
        #expect(f.effort == "high" && f.models.first?.id == "gemini-4-neon-high")
        let u = try #require(try await m.facts { $0.uses = true }.runs.first?.uses?.first)
        #expect(u.input == 8 && u.cacheRead == 0 && u.output == 3 && u.effortHow == "name")
        #expect(u.cacheWrite == nil && u.cacheWrite5m == nil && u.cacheWrite1h == nil)
        #expect(u.fast == nil && u.thinking == nil && u.cacheMisses == nil)
    }
    @Test func copiedRequestsDoNotStartASpan() async throws {
        let m = try await UsageMac()
        try m.write([meta("c2", a, fork: "c1"), total(a, counts), record("x", a, counts), record("y", b, counts)])
        try await m.count(); #expect(try await m.context.db.run("SELECT * FROM run_route").isEmpty)
    }
    @Test func anOldMarkWaitsForOneMoreReading() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([cloud, reply("1", a).from("t3")]); try await m.count(); let before = try await m.report().total
        try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.routes','$.state.route','$.state.plan') AS BLOB)")
        guard case .blob(let data)? = try await db.run("SELECT mark FROM usage_file").first?["mark"] else { Issue.record("mark"); return }
        #expect(try JSONDecoder().decode(UsageMark.self, from: data).state.routes == nil)
        try await db.run("DROP TABLE run_route"); try await db.run("DROP TABLE run_route_local"); try await db.run("DELETE FROM kv WHERE k='run_routes'")
        let again = try await UsageMac(in: m.folder)
        #expect(try await again.facts().runs.first?.app == "T3 Code")
        #expect(try await spans(again).isEmpty)
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)           // whoever reads old chats again puts them there
        try await db.run("INSERT INTO run_again(path,modified) SELECT path,modified FROM usage_file")
        try await again.count(); #expect(try await again.report().total == before)
        #expect(try await spans(again).map(\.route) == ["cloud"])
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)
        try again.append(reply("2", b).from("cli") + "\n"); try await again.count()
        #expect(try await spans(again).map(\.route) == ["cloud", "cloud"])
    }
    @Test func theEndsOfAnOldFileAreMarkedUntilItIsReadWhole() async throws {
        let m = try await UsageMac(), db = m.context.db, first = reply("1", a).from("t3"), last = reply("3", c).from("t3")
        try m.write([cloud, first, reply("2", b).from("cli", version: "2.0.2"), last]); try await m.count()
        let whole = try await spans(m), store = await m.engine.usageCounter().store
        func put(_ s: UsageState) async throws { try await store.change { try store.saveRoutes(s, $0) } }
        func piece(_ lines: [String], _ state: UsageState = UsageState()) -> UsageState {
            var p = UsageParser(state: state, path: "/work/a.jsonl", places: UsagePlaces())
            for l in lines { Array(l.utf8).withUnsafeBufferPointer { p.line(UsageBytes(p: $0.baseAddress!, end: $0.count)) } }
            return p.state
        }
        #expect(whole.count == 3 && whole.allSatisfy { $0.ends == nil })
        var ends = piece([cloud, first, last]); ends.routesFromEnds()
        try await put(ends); #expect(try await spans(m) == whole)
        try await db.run("DELETE FROM run_route"); try await db.run("DELETE FROM run_route_local")
        try await put(ends); #expect(try await spans(m).map(\.ends) == [true])
        #expect(try await m.facts { $0.uses = true }.runs.first?.uses?.allSatisfy { $0.effort == nil && $0.effortHow == nil } == true)
        try await put(piece([reply("4", "2026-05-01T10:03:00Z").from("t3")], ends)); #expect(try await spans(m).map(\.ends) == [true, nil])
        try await put(piece([cloud, first, reply("2", b).from("cli", version: "2.0.2"), last])); #expect(try await spans(m) == whole)
    }
    @Test func onlyCheckedSpansComeFromAnotherMac() async throws {
        let m = try await UsageMac(), now = at(c)
        var n = try Wire.decoder().decode(RunNote.self, from: Data(#"{"run":"s1","provider":"claude","ran":1}"#.utf8))
        #expect(n.routes == nil && n.misses == nil)
        n.routes = [RunRoute(at: 0), RunRoute(at: now.timeIntervalSince1970 + 86400), RunRoute(at: at(a).timeIntervalSince1970, app: "/bad", how: "maybe", appVersion: "x", engine: "unlisted", engineVersion: "/9", route: "address", asked: "/bad", effort: "two words", effortHow: "said", speed: "FAST", speedHow: "maybe", tier: "not here", cacheAsked: String(repeating: "a", count: 25))]
        let line = String(decoding: try Wire.encoder().encode(n), as: UTF8.self)
        try await m.engine.addRunNotes(.init(book: "b", notes: [line], next: 1, more: false, to: now, complete: true), from: "mini", now: now)
        #expect(try await spans(m) == [RunRoute(at: at(a).timeIntervalSince1970)])
    }
    @Test func aShorterNoteCanFillTheSameSpan() async throws {
        let m = try await UsageMac("mini", home: "/work"), other = try await UsageMac(), now = at(c)
        try m.write([reply("1", a), reply("2", b), reply("3", c, session: "s2")])
        try await m.count(); try await m.send(to: other)
        func send(_ n: RunNote) async throws {
            let line = String(decoding: try Wire.encoder().encode(n), as: UTF8.self)
            try await other.engine.addRunNotes(.init(book: "b", notes: [line], next: 1, more: false, to: now, complete: true), from: m.id, now: now)
        }
        let first = RunRoute(at: at(a).timeIntervalSince1970, speed: "fast", speedHow: "said")
        let last = RunRoute(at: at(b).timeIntervalSince1970, asked: "rose", effort: "low", effortHow: "said")
        try await send(RunNote(run: "s1", provider: .claude, routes: [first, last]))
        var more = first; more.speed = nil; more.speedHow = nil; more.cacheAsked = "5m"
        let key = UsageItem.key("claude|m1|r1")
        try await send(RunNote(run: "s1", provider: .claude, routes: [more], misses: [
            UsageMiss(key: key, reason: "/bad", tokens: -1), UsageMiss(key: UsageItem.key("claude|m3|r3"), reason: "tools_changed", tokens: 4)]))
        var filled = first; filled.cacheAsked = "5m"
        #expect(try await spans(other) == [filled, last])
        let rows = try await other.context.db.run("SELECT * FROM usage_miss")
        #expect(rows.count == 1 && rows.first?["key"]?.int == key && rows.first?["reason"]?.string == "other" && rows.first?["tokens"]?.int == nil)
        let f = try #require(try await other.facts().runs.first { $0.run == "s1" })
        #expect(f.chosenModel == "rose" && f.effort == "low")
    }
    @Test func aVersionIsAskedForOnceAndGoesWithTheNote() async throws {
        let m = try await UsageMac(home: "/work"), other = try await UsageMac("mini"), v = Versions()
        try m.write([reply("1", a).from("t3")]); try await m.count(); _ = try await m.facts(); await m.engine.joinRuns(v, deadline: 20)
        try m.append(reply("2", b).from("t3") + "\n"); try await m.count(); await m.engine.joinRuns(v, deadline: 20)
        #expect(await v.asked == [at(a)])
        #expect(try await m.facts().runs.first?.appVersion == "0.1.18")
        try await m.share(with: other); #expect(try await other.facts().runs.first?.appVersion == "0.1.18")
        try other.write([reply("1", a).from("cli")]); try await other.count()
        try await other.context.db.run("DELETE FROM run_peer"); try await m.share(with: other)
        #expect(try await spans(other).first?.app == "Claude Code")
    }
    /// How somebody signed in is nobody's business here, not even to compare it with fixed words.
    @Test func noReaderAsksForAFieldAboutTheSignIn() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/HistoryKit")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(files.contains { $0.lastPathComponent == "UsageParser.swift" })
        // A name in quotes, a path into JSON, or a property a decoder would fill. The names of files that may not be opened are allowed.
        let field = try Regex(#"(?i)["'](?:\$[a-z_.]*\.)?[a-z_]*credentials?\\?["']|\b(?:var|let|case) +[a-z_]*credentials?\b"#)
        for bad in [#"case "credential":"#, "'$.message.credential'", "var credential: String?"] { #expect(bad.contains(field)) }
        #expect(!#"name.hasPrefix(".credentials")"#.contains(field))
        // Two lines may name it: the one that wipes the value before anything reads the line, and the one that takes such words out of a text.
        let allowed = [("UsageBytes.swift", ##"key: StaticString = #""credential""#"##), ("Clean.swift", #"ends(j, "credential") || ends(j, "credentials")"#)]
        // Two more lines, word for word: the lists the search for places to remove looks for. They read no field.
        let lists = [
            #"(.given, ["password", "passwd", "passphrase", "passcode", "pwd", "psk", "secret", "authorization", "credential", "credentials", "cookie", "token", "login"]),"#,
            #""key", "token", "secret", "passw", "passphrase", "pwd", "psk", "credential", "auth", "bearer", "cookie", "login", "api", "session", "seed", "mnemonic", "private", "licence", "license", "webhook", "signature", "密", "令牌", "パスワード", "トークン", "鍵"])"#
        ]
        func hits(_ name: String, _ text: String) -> [Substring] {
            text.split(separator: "\n").filter { line in line.contains(field) && !allowed.contains { $0.0 == name && line.contains($0.1) }
                && !(name == "MaskScan.swift" && lists.contains(line.trimmingCharacters(in: .whitespaces))) }
        }
        for f in files { #expect(try hits(f.lastPathComponent, String(contentsOf: f, encoding: .utf8)).isEmpty, "\(f.lastPathComponent)") }
        // Any other line there still counts, and so does one of these with anything added, or in another file.
        let scan = try String(contentsOf: folder.appending(path: "MaskScan.swift"), encoding: .utf8).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        for l in lists {
            #expect(scan.filter { $0 == l }.count == 1 && hits("MaskScan.swift", l).isEmpty)
            #expect(hits("MaskScan.swift", l + " // more").count == 1 && hits("Clean.swift", l).count == 1)
        }
        for bad in [#"case "credential":"#, #"let v = line["credential"]"#, "var credential: String?"] { #expect(hits("MaskScan.swift", bad).count == 1, "\(bad)") }
    }
    @Test func providersAreOnlyUsedToTellRoutesApart() {
        for p in [nil, "anthropic", "unrecorded"] { #expect(RunRoute.claude(p) == nil) }
        #expect(RunRoute.claude("made-up") == "other" && RunRoute.claude("openrouter") == "router")
        for p in ["aws-Bedrock", "VERTEX", "azure-foundry"] { #expect(RunRoute.claude(p) == "cloud") }
        for p in ["ollama", "ollama-chat", "lmstudio", "oss"] { #expect(RunRoute.codex(provider: p, plan: true) == "local") }
        for p in ["amazon-bedrock", "azure"] { #expect(RunRoute.codex(provider: p, plan: false) == "cloud") }
        #expect(RunRoute.codex(provider: nil, plan: true) == nil)
    }
    @Test func aFullMarkStaysAsItWas() {
        var s = UsageState(tool: .claude)
        for i in 1...60 { s.span(Double(i), "cli", String(i)) }
        let before = s.routes; s.learned("plan"); s.span(61, "t3", "2")
        #expect(before?.count == 60 && s.routes == before)
    }
}
