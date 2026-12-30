import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// JSON with hundreds of values inside each other, as somebody could put it into a chat. Reading it used up the stack of a shared thread and ended the helper.
@Suite struct DeepLineTests {
    static func deep(_ n: Int, _ inside: String = "1") -> String { String(repeating: "[", count: n) + inside + String(repeating: "]", count: n) }
    /// As much stack as a shared thread has.
    static func small<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T { await withCheckedContinuation { c in let t = Thread { c.resume(returning: f()) }; t.stackSize = 512 << 10; t.start() } }

    @Test func aSaveGoesOnAndSaysWhatIsMissing() async {
        await #expect(processExitsWith: .success) {
            func must(_ ok: Bool, _ why: @autoclosure () -> String = "", line: Int = #line) { if !ok { print("line \(line): \(why())"); exit(1) } }
            for level in ["light", "core", "all"] { do {
                let r = try await CopyRig(); try await r.on(["history.level": .string(level), "history.data": .array(["chats", "subagents", "pictures", "plans"].map(JSONValue.string))]); let pass = CopyRig.secrets[2]
                let lines = [CopyRig.said("one"), #"{"type":"user","message":{"role":"user","content":["base64 password: \#(pass)","# + DeepLineTests.deep(490, #"{"env":{"K":"\#(pass)"}}"#) + "]}}\n", CopyRig.said("two")]
                try r.write(r.chat, lines.joined()); let s = await r.engine().run("asked"); must(s.problems.isEmpty && s.waitingFor == nil, "\(level) \(s.problems)")
                let all = try await r.copies(); must(all.contains { $0.kind == .chats }, "\(level) \(s) \(all)"); let c = all.first { $0.kind == .chats }!, light = try r.text(c); must(light.contains("one") && light.contains("two") && !light.contains(pass) && light.contains("left_out"), level); must(c.left["lines"] == 1, "\(c.left)")
                if level != "light" {
                    let u = r.place.appending(path: level == "all" ? "originals/pro" : "core/pro").appending(path: "claude/projects/-work-film/s1.jsonl"), d = try Data(contentsOf: u)
                    if level == "all" { must(d == Data(lines.joined().utf8), "as it is, byte for byte") } else { must(d.range(of: Data(("password: " + pass).utf8)) == nil && d.starts(with: Data(lines[0].utf8)) && d.suffix(lines[2].utf8.count) == Data(lines[2].utf8)) }
                }
                let out = r.top.appending(path: "out"); _ = try await r.engine().restore(c.id, to: out)
            } catch { must(false, "\(level) threw \(error)") } }
        }
    }
    /// What a tool was given is JSON inside a text. When it cannot be looked through, it goes.
    @Test func whatCannotBeLookedThroughIsNotKept() async {
        let secret = CopyRig.secrets[2], given = #"{"cmd":"ls","x":"# + Self.deep(600, #"{"env":{"K":"\#(secret)"}}"#) + "}"
        let line = try! JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": ["type": "function_call", "name": "shell", "arguments": given]])
        #expect(await Self.small { var f = ChatFilter(.codex); let s = String(decoding: f.line(line), as: UTF8.self); return !s.contains(secret) && s.contains(ChatFilter.opaque) && f.left["opaque"] == 1 })
        #expect(await Self.small { Redact.holdsSettings(given) && Redact.holdsSettings(Self.deep(600, #""KEY""#)) })
    }
    /// Our own code walks through all that is read, so the deepest that is read has to fit too.
    @Test(arguments: [("[", "]"), ("{\"a\":", "}"), ("[{\"text\":", "}]")]) func theDeepestThatIsReadFits(_ a: String, _ b: String) async {
        let n = (a.count > 6 ? 120 : 124) / (a.count > 6 ? 2 : 1), inner = "\"password: \(CopyRig.secrets[2])\"", s = String(repeating: a, count: n) + inner + String(repeating: b, count: n)
        let line = Data((#"{"type":"user","message":{"role":"user","content":"# + s + "}}").utf8), left = await Self.small { () -> [Bool] in
            #expect(!JSONDepth.isTooDeep(line, limit: JSONDepth.object)); var f = ChatFilter(.claude); return [f.line(line), MaskedLine.mask(line)].map { $0.range(of: Data(CopyRig.secrets[2].utf8)) != nil } + [Redact.holdsSettings(s)] }
        #expect(left == [false, false, false])
    }
}
