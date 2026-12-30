import Foundation
import Testing
@testable import HistoryKit
@testable import HelperCore
@testable import HelperServer

/// The real index and token count, from made-up chats in a temporary home.
struct LookBackWholeTests {
    static func line(_ s: String, _ id: String, _ minutes: Double, _ text: String? = nil, tokens: Int = 0) -> String {
        let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-7200 + minutes * 60))
        return text.map { #"{"type":"user","uuid":"\#(id)","sessionId":"\#(s)","turnOrigin":"human","cwd":"/Users/person/private/alpha","timestamp":"\#(at)","message":{"role":"user","content":"\#($0)"}}"# }
            ?? #"{"type":"assistant","sessionId":"\#(s)","cwd":"/Users/person/private/alpha","timestamp":"\#(at)","requestId":"r\#(id)","message":{"id":"m\#(id)","role":"assistant","model":"claude-opus-5-6","stop_reason":"end_turn","usage":{"input_tokens":\#(tokens),"output_tokens":7,"cache_read_input_tokens":3,"cache_creation_input_tokens":2}}}"#
    }
    @Test func reviewEqualsUsageAndNothingPrivateComesOut() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ah-" + UUID().uuidString), chats = base.appending(path: "chats/project"); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: base) }
        for (s, n) in [("s1", 100), ("s2", 250)] {
            try Data([Self.line(s, s + "-p", 0, "Marzipan signing fails over ssh in /Users/person/private/alpha/Secret.swift"), Self.line(s, s + "-1", 1, tokens: n), Self.line(s, s + "-2", 2, tokens: n)].map { $0 + "\n" }.joined().utf8).write(to: chats.appending(path: s + ".jsonl"))
        }
        let ctx = HelperContext(config: try ConfigStore(url: base.appending(path: "c.json")), db: try Database(path: base.appending(path: "k.sqlite").path)); try await ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }
        let engine = HistoryEngine(ctx, roots: [base.appending(path: "chats")], usage: [UsageRoot(url: base.appending(path: "chats"), folder: "claude:default")], home: "/Users/person", rest: 0); _ = await engine.index(deadline: 30); await engine.countUsage(deadline: 30); await engine.joinRuns(nil, deadline: 30)
        let r = try await Rig(history: engine); defer { r.done() }; r.w.accounts = [ReviewTests.account("claude/a", "person@example.com")]; await r.fill()
        let windows = r.w.accounts[0].limits.value ?? []; try await r.ctx.db.transaction { try LimitLog.note("claude/a", windows, at: Date(), plan: nil, $0) }
        let zone = JSONValue.string(TimeZone.current.identifier), u = try Wire.decode(UsageReport.self, from: #require(await r.ask("usage", ["range": "7d", "zone": zone]).data)), a = await r.ask("review", ["range": "7d", "zone": zone]), d = try #require(a.data, "\(a)")
        #expect(u.total.tokens.total == 748 && d["totals"]?["period_tokens"]?["total"] == .number(Double(u.total.tokens.total)) && d["totals"]?["requests"] == .number(Double(u.total.requests)) && d["totals"]?["chats"] == 2 && d["totals"]?["chat_tokens"] == 748, "\(a.text)")
        // The one reading is one period, from the same rows as `limits --periods`. It is not over, so nothing is said of it.
        guard case .array(let l)? = d["limits"] else { Issue.record("no limits: \(d)"); return }; #expect(l.count == 1 && l[0]["account"] == "claude/a" && l[0]["reached"] == 0, "\(l)")
        var all = [a, await r.ask("runs", ["all": true, "titles": false]), await r.ask("runs", ["days": 7, "titles": false]), await r.ask("show", ["topic": "fleet"]), await r.ask("export", ["what": "all"])]
        while let n = all.last?.data?["next"]?.string { all.append(await r.ask("export", ["what": "all", "after": .string(n)])) }
        for x in all { #expect(x.error == nil, "\(x)"); let s = String(decoding: try x.written(), as: UTF8.self); for bad in ["Marzipan", "marzipan", "example.com", "/Users", "Secret.swift"] { #expect(!s.contains(bad), "\(bad) in \(s.prefix(300))") } }
        #expect(all.contains { String(decoding: (try? $0.written()) ?? Data(), as: UTF8.self).contains("\"alpha\"") })
        let b = await r.ask("before", ["q": "marzipan signing"], run: "s1"), v = try Wire.decode(PastAnswer.self, from: #require(b.data)); #expect(v.chats.map(\.run) == ["s2"] && v.chats.first?.project == "alpha" && v.notSearched.map(\.id) == ["mini"], "\(b)")
        let saved = await r.ask("review-save", ["title": "x", "range": "7d", "review": ReviewTests.one("Two tries.", ["run:pro/s1", "run:pro/s2"])]); #expect(saved.error == nil, "\(saved)"); #expect(await r.ask("reviews", ["id": saved.data?["id"] ?? .null]).data?["missing_evidence"] == .array([]))
    }
}
