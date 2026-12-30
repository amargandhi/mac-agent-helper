import Foundation
import Testing
@testable import HelperCore
@testable import agentbar

struct LookBackCommandTests {
    private func parse(_ a: [String], _ input: String = "") throws -> Request { try Command.parse(a, environment: ["CLAUDECODE": "1"], input: { Data(input.utf8) }).request }
    private func args(_ a: [String]) throws -> Arguments { var r = try parse(a).args; r["zone"] = nil; return r }
    /// `--app NAME` is in the help of all three, and "T3 Code" has a space in it.
    @Test func anAppIsNamedInWords() throws {
        for c in [["runs", "--all-macs"], ["usage"], ["export", "runs"]] { #expect(try Command.parse(c + ["--app", "T3 Code"]).request.args["app"] == "T3 Code", "\(c)"); #expect(throws: Failure.self) { try Command.parse(c + ["--app"]) } }
        #expect(try Options(["open", "Work", "--app"]).has("app")); #expect(try Options(["open", "--app", "Work"]).words == ["open", "Work"])
    }
    @Test func historyBeforeAndReviews() throws {
        #expect(try parse(["history", "before", "signing fails over ssh", "--project", "alpha"]).verb == "before"); #expect(try args(["history", "before", "signing", "--limit", "5"]) == ["q": "signing", "limit": 5]); #expect(throws: Failure.self) { try parse(["history", "before"]) }
        #expect(try parse(["review"]).verb == "review" && args(["review"]) == ["range": "30d"]); #expect(try args(["review", "--range", "month", "--on", "mini", "--project", "alpha"]) == ["range": "month", "mac": "mini", "project": "alpha"]); #expect(try parse(["review"]).args["zone"] == .string(TimeZone.current.identifier))
        let s = try parse(["review", "save", "--title", "December", "--range", "30d"], #"{"findings":[]}"#); #expect(s.verb == "review-save" && s.args["review"]?["findings"] == .array([]) && s.args["title"] == "December")
        #expect(throws: Failure.self) { try parse(["review", "save", "--title", "x"], "{}") }; #expect(throws: Failure.self) { try parse(["review", "save", "--title", "x", "--range", "7d"], "not json") }; #expect(throws: Failure.self) { try parse(["review", "--range", "decade"]) }
        #expect(try parse(["review", "list"]).verb == "reviews" && parse(["review", "show", "v1"]).args == ["id": "v1"])
        let a = try parse(["review", "answer", "v1", "f2", "not-useful", "--owner-said", "No use"]); #expect(a.verb == "review-answer" && a.args == ["id": "v1", "finding": "f2", "answer": "not-useful", "owner_said": "No use"])
        #expect(throws: Failure.self) { try parse(["review", "delete", "v1"]) }; #expect(try Command.parse(["review", "delete", "v1", "--owner"], environment: [:]).request.verb == "review-delete")
        // Too large for the ordinary wait: it adds up every chat of the period.
        #expect(try Command.parse(["review"]).timeout > 38 && Command.parse(["history", "before", "x"]).timeout > 10)
    }
    @Test func chatsOnAllMacs() throws {
        #expect(try args(["runs", "--days", "3"]) == ["days": 3]); #expect(try args(["runs", "--no-titles"]) == ["days": 7, "titles": false])
        #expect(try args(["runs", "--all-macs", "--on", "mini", "--range", "30d", "--stop", "limit", "--account", "Work", "--subagents"]) == ["all": true, "mac": "mini", "range": "30d", "stop": "limit", "account": "Work", "subagents": true])
        #expect(try args(["runs", "--limit", "2"]) == ["all": true, "days": 7, "limit": 2])
        #expect(try args(["runs", "--started-by", "pro/s1"]) == ["all": true, "started_by": "pro/s1", "days": 7])
        #expect(try args(["runs", "--on", "mini"]) == ["days": 7, "on": "mini"]); #expect(throws: Failure.self) { try parse(["runs", "--stop", "bored"]) }
    }
    @Test func exportStreamsEveryPageAndSaysWhenItWasCutOff() throws {
        #expect(try args(["export", "all"]) == ["what": "all", "range": "30d"]); let f = try parse(["export", "runs", "--format", "sqlite", "--to", "/tmp/x", "--with", "titles"]); #expect(f.verb == "export-file" && f.args["folder"] == "/tmp/x" && f.args["with"] == "titles")
        #expect(throws: Failure.self) { try parse(["export", "runs", "--format", "sqlite"]) }; #expect(throws: Failure.self) { try parse(["export", "chats"]) }; #expect(throws: Failure.self) { try parse(["export", "runs", "--with", "paths"]) }
        var out = Data(), sent: [Request] = [], cut = false
        func go() throws -> Answer? { out = Data(); sent = []; return try ExportCommand.answer(["export", "runs"], out: { out += $0 }, send: { c in
            sent.append(c.request); if cut, sent.count == 2 { return .failed(c.request.id, Failure(.appDown, "gone")) }
            let row = JSONValue.object(["record": "run", "n": .number(Double(sent.count))]); return Answer(req: c.request.id, data: .object(["records": .array([row, row]), "next": sent.count < 3 ? .string("runs:\(sent.count)") : .null, "from": "2026-12-01T00:00:00Z", "to": "2026-12-27T00:00:00Z"])) }) }
        #expect(try go()?.error == nil); let lines = String(decoding: out, as: UTF8.self).split(separator: "\n"); #expect(lines.count == 7 && lines.last!.contains(#""record":"end""#) && lines.last!.contains(#""records":6"#))
        #expect(sent.map { $0.args["after"]?.string } == [nil, "runs:1", "runs:2"] && sent[1].args["from"] == "2026-12-01T00:00:00Z" && sent[1].args["range"] == "custom" && Set(sent.map(\.id)).count == 3)
        cut = true; #expect(try go()?.error?.code == .appDown); #expect(!String(decoding: out, as: UTF8.self).contains("\"end\""))
        #expect(try ExportCommand.answer(["export", "--schema"], out: { _ in }, send: { _ in Issue.record("asked"); return .init(req: "") })?.text.contains("| tokens_total | integer |") == true)
        #expect(try ExportCommand.answer(["export", "all", "--to", "/tmp/x"], out: { _ in }) == nil && ExportCommand.answer(["show"], out: { _ in }) == nil)
    }
    @Test func aSandboxedAgentGetsWhatIsRecordedAndIsToldWhatIsNot() throws {
        let now = Date(), a = AccountUsage(id: "claude/a", provider: .claude, displayName: "Work", limits: Reading([LimitWindow(id: "week", title: "Week", usedPercent: 97, resetsAt: now.addingTimeInterval(9000), durationSeconds: 604800)], state: .live, source: "test"))
        var m = MacSnapshot(id: "pro", title: "Pro"); m.accounts = [a]; let r = Recorded(snapshot: FleetSnapshot(me: "pro", macs: [m, MacSnapshot(id: "mini", title: "Mini")], accounts: [a], needs: [], events: []), now: now)
        let x = r.answer(Request(verb: "review", args: ["range": "30d"], caller: callerFrom([:]))); #expect(x.outcome == .partial && x.text.hasPrefix("Past chats need the live helper") && x.text.contains("97%") && x.data == nil, "\(x.text)")
        let f = r.answer(Request(verb: "show", args: ["topic": "fleet"], caller: callerFrom([:]))); #expect(f.outcome == .partial && f.text.contains("Mini") && f.text.contains("Work"), "\(f.text)")
        #expect(r.answer(Request(verb: "reviews", args: [:], caller: callerFrom([:]))).text.contains("needs the live helper"))
        // Never an empty list that reads as "not done before".
        let b = try Command.parse(["history", "before", "x"]).run(send: { _, _ in throw Failure(.sandboxed, "No access.") }); #expect(b.error?.code == .sandboxed && b.error?.message.contains("not known") == true)
    }
    @Test func helpPutsHistoryFirstAndKeepAwakeLast() throws {
        func at(_ s: String) throws -> Int { firstPage.distance(from: firstPage.startIndex, to: try #require(firstPage.range(of: s), "\(s)").lowerBound) }
        let order = try ["history before", "review", "show fleet", "show limits", "setup", "hold "].map(at); #expect(order == order.sorted())
        for v in ["review", "export", "runs", "history"] { #expect(!(v == "runs" ? verbPage(v)! : v == "review" ? reviewHelp : v == "export" ? exportHelp : historyHelp).isEmpty) }
    }
}
