import Foundation
import HelperCore
import Testing
@testable import agentbar

/// What an agent types about copies of chats, and what is sent for it.
struct HistoryCommandTests {
    private func parse(_ a: String..., input: String = "") throws -> Request { try Command.parse(a) { Data(input.utf8) }.request }

    @Test func originalsRequiresAFolderReply() throws {
        let command = try Command.parse(["history", "originals"])
        #expect(command.request.verb == "history")
        #expect(command.request.args == ["what": "originals"])
        let old = command.run(send: { r, _ in Answer(req: r.id, text: "old", data: .object(["on": true])) })
        #expect(old.error?.code == .failed && old.data == nil && old.text != "old")
        let places = OriginalsPlaces(place: "ssd", connected: true, folders: [])
        let reply = command.run(send: { r, _ in Answer(req: r.id, data: Wire.value(places)) })
        #expect(reply.data == Wire.value(places))
    }

    @Test func readingAndChanging() throws {
        #expect(try parse("history").verb == "history"); #expect(try parse("history", "show").verb == "history")
        let s = try parse("history", "set", #"{"enabled":true,"to":"ssd","keep":{"claude":["chats"],"codex":[]},"hours":3}"#, "--owner-said", "keep them", "--dry-run")
        #expect(s.verb == "history-set" && s.args["action"] == "set" && s.args["values"]?["to"] == "ssd" && s.args["values"]?["keep"]?["codex"] == .array([]) && s.args["owner_said"] == "keep them" && s.args["dry_run"] == true)
        #expect(try parse("history", "set", "-", input: #"{"hours":0}"#).args["values"]?["hours"] == 0)
        for (a, id) in [("undo", "s_1"), ("cancel", nil)] as [(String, String?)] { let r = try Command.parse(["history", a] + [id].compactMap { $0 }).request; #expect(r.verb == "history-set" && r.args["action"]?.string == a && r.args["id"]?.string == id) }
        #expect(try parse("history", "leave").args["action"] == "leave"); let e = try parse("history", "ended", "codex"); #expect(e.verb == "chat-ended" && e.args["tool"] == "codex")
        for bad in [["set"], ["set", "hours=3"], ["set", "[]"], ["set", "{}"], ["ended"], ["ended", "other"], ["remove"]] { #expect(throws: Failure.self, "\(bad)") { try Command.parse(["history"] + bad) } }
    }
    /// First the plan, then the same words with its mark.
    @Test func movingAndClearing() throws {
        let m = try parse("history", "move", "nas", "--plan"); #expect(m.verb == "history" && m.args["what"] == "move" && m.args["to"] == "nas"); let n = try parse("history", "move", "nas", "--owner-said", "move it"); #expect(n.verb == "history-set" && n.args["action"] == "move" && n.args["owner_said"] == "move it")
        let words = ["history", "clear", "--older-than", "90", "--tool", "claude,codex", "--kind", "older", "--down-to", "20"]; let p = try Command.parse(words + ["--plan"]).request; #expect(p.verb == "history" && p.args["what"] == "clear" && p.args["choice"]?["days"] == 90 && p.args["choice"]?["tools"] == .array(["claude", "codex"])); #expect(p.args["choice"]?["downTo"]?.double == 20e9)
        let marked = words + ["--mark", "m1", "--owner"]
        for env in [["CODEX_THREAD_ID": "run"], ["CLAUDECODE": "1"]] {
            #expect { _ = try Command.parse(marked, environment: env) } throws: { ($0 as? Failure)?.code == .ownerOnly }
        }
        let c = try Command.parse(marked, environment: [:]).request; #expect(c.verb == "history-set" && c.args["mark"] == "m1" && c.args["choice"] == p.args["choice"]); #expect(throws: Failure.self) { try Command.parse(words) }; #expect(throws: Failure.self) { try Command.parse(["history", "clear", "--plan", "--kind", "everything"]) }
        let one = try parse("history", "clear", "--plan", "--chat", "s1, s2"); #expect(one.args["choice"]?["chats"] == .array(["s1", "s2"])); for none in ["", ",", " , "] { #expect(throws: Failure.self) { try Command.parse(["history", "clear", "--plan", "--chat", none]) } }
        #expect(try Command.parse(["history", "put-back", "c_1", "--owner"], environment: [:]).request.args["id"] == "c_1"); let r = try parse("history", "clear-records", "tokens", "--plan"); #expect(r.args["what"] == "records" && r.args["group"] == "tokens")
    }
    @Test func copyingFindingAndRestoring() throws {
        #expect(try parse("backup").verb == "backup"); #expect(try parse("backup", "--pause").args["action"] == "pause"); #expect(try parse("backup", "--resume").args["action"] == "resume")
        let f = try parse("find", "the kite", "--saved", "--provider", "claude", "--date", "2026-12-20"); #expect(f.verb == "find" && f.args["saved"] == true && f.args["q"] == "the kite" && f.args["provider"] == "claude" && f.args["date"] == "2026-12-20")
        #expect(try parse("find", "--saved", "--mac", "air").args["q"] == nil)
        #expect(throws: Failure.self) { try Command.parse(["find", "--saved"]) }; #expect(throws: Failure.self) { try Command.parse(["find", "x", "--saved", "--provider", "other"]) }
        // An agent may restore: it needs no --owner, and the folder is always a full path.
        let r = try parse("restore", "v_1", "--to", "back"); #expect(r.verb == "restore" && r.args["id"] == "v_1" && r.args["folder"]?.string?.hasPrefix("/") == true && r.args["folder"]?.string?.hasSuffix("/back") == true); #expect(throws: Failure.self) { try Command.parse(["restore"]) }
    }
    /// The recording has no copies in it, so it never answers as if they had been searched.
    @Test func theRecordingSaysNothingAboutCopies() throws {
        let r = Recorded(snapshot: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), now: Date())
        for q in [try parse("history"), try parse("find", "kite", "--saved")] { let a = r.answer(q); #expect(a.outcome == .partial && a.text == "Unknown. This information needs the live helper.", "\(a.text)") }
    }
}
