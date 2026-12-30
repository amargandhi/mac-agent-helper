import Darwin
import Foundation
import HelperCore
@testable import HistoryKit
import Testing

/// Chats that somebody crafted, or that were damaged on the way. All of them made up here. None may stop the helper or keep it busy for ever.
@Suite struct HostileChatTests {
    func took(_ f: () -> Void) -> Double { let d = ContinuousClock().measure(f); return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

    /// Bytes that only ever go on with a letter, and never begin one.
    @Test(arguments: [UInt8(0x80), 0xBF, 92]) func aTextWithoutOneWholeLetterIsShort(_ byte: UInt8) async {
        setenv("HOSTILE_BYTE", "\(byte)", 1)
        await #expect(processExitsWith: .success) {
            let byte = UInt8(ProcessInfo.processInfo.environment["HOSTILE_BYTE"]!)!, line = [34] + [UInt8](repeating: byte, count: 900) + [34]
            line.withUnsafeBufferPointer { b in for most in [200, 400, 600] { precondition(UsageBytes(p: b.baseAddress!, end: b.count).start(0, b.count, most: most)?.isEmpty == true) } }
        }
    }
    /// About 480 values inside each other were enough to use up the stack of a shared thread. Such a line is passed over and counted, and all others are read.
    @Test func aLineNestedTooDeeplyEndsNothing() async {
        await #expect(processExitsWith: .success) {
            func must(_ ok: Bool, _ why: @autoclosure () -> String = "", line: Int = #line) { if !ok { print("line \(line): \(why())"); exit(1) } }
            func deep(_ n: Int, _ a: String = "[", _ b: String = "]") -> String { String(repeating: a, count: n) + String(repeating: b, count: n) }
            func said(_ text: String, _ more: String = "") -> String { #"{"type":"user","sessionId":"s1","uuid":"\#(UUID().uuidString)","cwd":"/work/film","timestamp":"2026-05-01T10:00:00.000Z","message":{"role":"user","content":[{"type":"text","text":"\#(text)"}\#(more)]}}"# + "\n" }
            func more(_ s: String) -> String { #",{"type":"other","x":"# + s + "}" }
            let f = try Fixture(), all = said("Harbour lights") + said("lost one", more(deep(490))) + said("lost two", more(deep(500, #"{"a":"#, "}").replacingOccurrences(of: ":}", with: ":1}"))) + said("lost three", more(deep(100_000))) + said("shallow", more(deep(100))) + said("Orchards")
            try f.write(all); _ = await f.index()
            for (word, n) in [("Harbour", 1), ("Orchards", 1), ("shallow", 1), ("lost", 0)] { let r = try await f.engine.search(word, limit: 5); must(r.count == n, "\(word) \(r.count)") }
            let notes = try await f.engine.week(ending: Date()).notes; must(notes.contains { $0.contains("Skipped 3 chat lines") }, "\(notes)")
            // The same in what an agent passed to its shell, and in the readers of single lines.
            let made = f.directory.appending(path: "made.jsonl"), cmd = "git commit " + deep(600), o: [[String: Any]] = [["timestamp": "2026-12-01T10:00:00Z", "type": "response_item", "payload": ["type": "function_call", "call_id": "a", "arguments": #"{"cmd":"git commit","x":"# + deep(600) + "}", "name": cmd]]]
            try (o.map { try JSONSerialization.data(withJSONObject: $0) + Data([10]) }.reduce(Data(), +) + Data(#"{"x":"commit","y":"#.utf8) + Data((deep(490) + "}\n").utf8)).write(to: made); _ = MadeReader.read(made.path, "run")
        }
    }
    @Test func aCommandWithManyOptionsIsReadAtOnce() throws {
        func made(_ cmd: String) throws -> ChatMade {
            let f = FileManager.default.temporaryDirectory.appending(path: "options-\(UUID().uuidString).jsonl"); defer { try? FileManager.default.removeItem(at: f) }
            var d = Data(); for o: [String: Any] in [["timestamp": "2026-12-01T10:00:00Z", "message": ["content": [["type": "tool_use", "id": "a", "input": ["command": cmd]]]]], ["timestamp": "2026-12-01T10:00:01Z", "message": ["content": [["type": "tool_result", "tool_use_id": "a", "content": "[main 1a2b3c4] Fix it"]]]]] { d += try JSONSerialization.data(withJSONObject: o); d.append(10) }
            try d.write(to: f); return try #require(MadeReader.read(f.path, "run"))
        }
        for part in [" -ca", " --no-pager"] { var c: ChatMade?; let t = took { c = try? made("git" + String(repeating: part, count: 24) + " x; commit") }; #expect(t < 2, "\(t) s"); #expect(c?.commits.isEmpty == true) }
        for s in ["git -c a=b commit", "git -ca=b commit", "git -C /w commit -m x", "git --no-pager -c a=b -C /w commit", "git -P commit", "git --git-dir=/x --work-tree=/y commit -q", "git -C/w commit"] { #expect(try made(s).commits == ["1a2b3c4"], "\(s)") }
    }
    /// The start of a login again and again, and never the end of one.
    @Test func halfLoginsAreReadAtOnce() {
        let s = String(repeating: "eyJaaaaaaa_", count: 6000) + " a@b.cd"; let t = took { #expect(!Clean.allowed(s)) }; #expect(t < 1, "\(t) s")
        let u = String(repeating: "ab://a:", count: 9000) + " a@b.cd", v = took { #expect(!Clean.allowed(u)) }; #expect(v < 2, "\(v) s")
        for (x, ok) in [("eyJhbGciOi.eyJzdWIi.c2ln", false), ("x_eyJhbGciOi.a.b", false), ("eyJa.eyJhbGciOi.a.b", false), ("eyJeyJhbGc.a.b", false), ("EYJHBGCIOI.A.B", false), ("eyJhbGciOi.a", true), ("eyJab.a.b", true), ("eyJhbGciOi..b", true)] { #expect(Clean.slow(x) == ok, "\(x)") }
    }
    /// However long a text is, a key at its end is seen.
    @Test func aKeyAtTheEndOfAVeryLongTextIsSeen() {
        for part in ["a b ", "x_", "é中 ", "= "] { let s = String(repeating: part, count: 1_500_000) + " password: dummy-value-1"; #expect(!Clean.slow(s), "\(part)") }
    }
}

/// Good lines with something broken in them, a few thousand times over. The same ones at every run.
@Suite struct DamagedLineTests {
    struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) } }
    static let good = [
        #"{"parentUuid":null,"isSidechain":false,"message":{"model":"amber","id":"1","type":"message","role":"assistant","content":[{"type":"text","text":"Fertig \u00e4\ud83d\ude00 \"so\""},{"type":"tool_use","id":"a","name":"Edit","input":{"file_path":"/work/Park/a.md","old_string":"x\ny","new_string":"z"}}],"stop_reason":"tool_use","usage":{"input_tokens":1,"cache_creation_input_tokens":2,"cache_read_input_tokens":3,"cache_creation":{"ephemeral_5m_input_tokens":1,"ephemeral_1h_input_tokens":1},"output_tokens":4}},"requestId":"r1","type":"assistant","uuid":"u1","timestamp":"2026-05-01T10:00:00.123Z","cwd":"/work/Park","sessionId":"0b6f1c1e-0000-4000-8000-0000000000a1","version":"2.1.0","entrypoint":"cli"}"#,
        #"{"parentUuid":"x","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"a","type":"tool_result","content":"an answer","is_error":true}]},"uuid":"b1","timestamp":"2026-05-01T10:00:01Z","toolUseResult":{"structuredPatch":[{"lines":["+a","-b"]}]},"cwd":"/work/Park","sessionId":"0b6f1c1e-0000-4000-8000-0000000000a1"}"#,
        #"{"type":"user","message":{"role":"user","content":"Bitte schön 中文 "# + String(repeating: "é", count: 500) + #""},"uuid":"t1","timestamp":"2026-05-01T10:00:02Z","sessionId":"0b6f1c1e-0000-4000-8000-0000000000a1"}"#,
        #"{"timestamp":"2026-05-01T10:00:00Z","type":"session_meta","payload":{"id":"0b6f1c1e-0000-4000-8000-0000000000b2","cwd":"/work/film","cli_version":"1.0","source":{"subagent":{"thread_spawn":{"parent_thread_id":"p1"}}}}}"#,
        #"{"timestamp":"2026-05-01T10:00:01Z","type":"turn_context","payload":{"model":"amber","effort":"high","cwd":"/work/film"}}"#,
        #"{"timestamp":"2026-05-01T10:00:03Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":5,"output_tokens":3,"reasoning_output_tokens":1,"total_tokens":13},"last_token_usage":{"input_tokens":10,"cached_input_tokens":5,"output_tokens":3,"reasoning_output_tokens":1,"total_tokens":13}},"rate_limits":{"primary":{"used_percent":12.5,"window_minutes":300,"resets_at":1777630000}}}}"#,
        #"{"timestamp":"2026-05-01T10:00:04Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"{\"output\":\"x\",\"metadata\":{\"exit_code\":1}}"}}"#,
        #"{"timestamp":"2026-05-01T10:00:05Z","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","call_id":"c2","input":"*** Begin Patch\n*** Update File: a.swift\n@@\n-a\n+b\n*** End Patch"}}"#]
    static func damaged(_ dice: inout Dice) -> [UInt8] {
        var b = Array(good.randomElement(using: &dice)!.utf8)
        for _ in 0..<Int.random(in: 1...4, using: &dice) { guard b.count > 4 else { break }; let i = Int.random(in: 0..<b.count, using: &dice), n = min(b.count - i, Int.random(in: 1...60, using: &dice))
            switch Int.random(in: 0..<8, using: &dice) {
            case 0: b[i] = UInt8.random(in: 0...255, using: &dice)
            case 1: b.removeSubrange(i..<i + n)
            case 2: b.insert(contentsOf: b[i..<i + n], at: Int.random(in: 0...b.count, using: &dice))
            case 3: b.insert(contentsOf: [UInt8](repeating: [0x80, 92, 34, 123, 91, 125, 93, 0, 0xFF, 57, 45][Int.random(in: 0..<11, using: &dice)], count: Int.random(in: 1...900, using: &dice)), at: i)
            case 4: b.removeLast(b.count - i)
            case 5: b.insert(contentsOf: Array(["\\u", "\\ud83d", "1e999", "-9223372036854775809", "99999999999999999999", "null", "{\"a\":", "\"type\":\"user\",", "0001-13-99T99:99:99Z"][Int.random(in: 0..<9, using: &dice)].utf8), at: i)
            // A number where one was, and a much larger one.
            case 6: if let d = b[i...].firstIndex(where: { (48...57).contains($0) }) { b.insert(contentsOf: Array("9999999999999999999".utf8.prefix(Int.random(in: 1...19, using: &dice))), at: d) }
            default: b.swapAt(i, Int.random(in: 0..<b.count, using: &dice)) }
        }
        return b.filter { $0 != 10 }
    }
    @Test(arguments: 0..<8) func noneStopsAReader(_ seed: Int) async {
        setenv("DAMAGED_SEED", "\(seed)", 1)
        await #expect(processExitsWith: .success) {
            var dice = Dice(s: UInt64(ProcessInfo.processInfo.environment["DAMAGED_SEED"]!)! &* 7919 &+ 1); let places = UsagePlaces(home: "/Users/made-up")
            for _ in 0..<400 {
                var all: [UInt8] = []; for _ in 0..<12 { all += DamagedLineTests.damaged(&dice) + [10] }; let whole = all
                for path in ["/x/projects/p/0b6f1c1e-0000-4000-8000-0000000000a1.jsonl", "/x/sessions/2026/05/01/rollout-2026-05-01T10-00-00-0b6f1c1e-0000-4000-8000-0000000000b2.jsonl"] {
                    var parser = UsageParser(state: UsageState(), path: path, places: places); all = whole
                    all.withUnsafeMutableBufferPointer { raw in let p = raw.baseAddress!; var from = 0
                        while let line = parser.next(UnsafePointer(p), from: from, raw.count) { if let b = UsageBytes.scrub(p + line.start, (line.end ?? raw.count) - line.start) { parser.line(b) }; guard let stop = line.end else { break }; from = stop + 1 } }
                    _ = try? JSONEncoder().encode(parser.state)
                    var words = TranscriptParser(state: Checkpoint(), file: TranscriptFile(url: URL(fileURLWithPath: path), size: 0, modified: 0)); for l in whole.split(separator: 10) { _ = words.consume(Data(l)) }
                }
            }
        }
    }
}
