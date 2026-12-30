import Foundation
import Testing
@testable import HelperCore
@testable import HistoryKit

/// The quick looks over a chat give what the plain ones gave.
@Suite struct LineSignsTests {
    private func plain(_ t: String, _ p: UnsafePointer<UInt8>, _ n: Int) -> Int? {
        n <= 0 ? nil : memmem(p, n, t, t.utf8.count).map { UnsafeRawPointer(p).distance(to: UnsafeRawPointer($0)) }
    }
    /// What makes a line of Claude Code matter, said once more in the plainest way.
    private func matters(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        func has(_ t: String, _ most: Int = .max) -> Bool { plain(t, p, min(n, most)) != nil }
        if has(#""usage""#) || has(#""api-request-route""#, 200) || has(#""cost-state""#, 512) || has(#""api-request""#) || has(#""session-owner""#) || has(#""credential_org""#) || has(#""session_context""#) { return true }
        return has(#""type":"user""#, 512) && (!has(#""tool_result""#) || has(#""is_error":true"#) || has(#""structuredPatch""#))
    }
    private static let words = [#""usage""#, #""api-request""#, #""api-request-route""#, #""cost-state""#, #""session-owner""#, #""credential_org""#, #""session_context""#, #""type":"user""#, #""tool_result""#, #""is_error":true"#, #""structuredPatch""#,
                                #""type":"assistant""#, #""sessionId":"#, #"\"usage\""#, #""is_error":false"#, #""costs""#, #""usag""#, "\"", "é", #""u"#, #""type": "user""#]

    @Test func linesOfClaudeCode() {
        var r = SplitMix(7)
        for round in 0..<400 {
            var text: [UInt8] = []
            for _ in 0..<Int.random(in: 1...12, using: &r) {
                for _ in 0..<Int.random(in: 0...6, using: &r) {
                    text += [UInt8](repeating: UInt8.random(in: 97...122, using: &r), count: Int.random(in: 0...(round % 3 == 0 ? 300 : 40), using: &r))
                    if Bool.random(using: &r) { text += Array(Self.words.randomElement(using: &r)!.utf8) }
                }
                if Int.random(in: 0..<8, using: &r) > 0 { text.append(10) }
            }
            text.withUnsafeBufferPointer { b in
                guard let p = b.baseAddress else { return }; let n = b.count
                var from = 0, expected: [[Int?]] = [], found: [[Int?]] = []
                while from < n { let e = memchr(p + from, 10, n - from).map { UnsafeRawPointer(p).distance(to: UnsafeRawPointer($0)) }; if matters(p + from, (e ?? n) - from) { expected.append([from, e]) }; guard let e else { break }; from = e + 1 }
                from = 0; while let l = LineSigns.claude(p, from: from, n) { found.append([l.start, l.end]); guard let e = l.end else { break }; from = e + 1 }
                #expect(found == expected)
            }
        }
    }

    @Test func markersAtEveryPlace() {
        var r = SplitMix(3)
        for t in [#""usage""#, #""type":"user""#, "abc", "aaaa", #"\"exit_code\":"#] {
            for n in Array(0..<90) + [127, 128, 129, 200, 257] {
                var b = (0..<n).map { _ in Array("ab\"use:".utf8).randomElement(using: &r)! }
                for at in [nil, 0, n / 2, n - t.utf8.count] as [Int?] {
                    var c = b; if let at, at >= 0, at + t.utf8.count <= n { c.replaceSubrange(at..<(at + t.utf8.count), with: Array(t.utf8)) }
                    c.append(0)
                    c.withUnsafeBufferPointer { q in let p = q.baseAddress!, m = Array(t.utf8); #expect(m.withUnsafeBufferPointer { LineSigns.find($0.baseAddress!, m.count, p, n) } == plain(t, p, n), "\(t) \(n) \(at ?? -1)") }
                }
                b = []
            }
        }
    }

    /// A message about tokens is no tool, wherever its words stand.
    @Test func wordsAboutTokensAreNoTool() async throws {
        let m = try await UsageMac("tool"), at = "2026-05-01T09:00:00.000Z"
        for (i, open) in [#"{"timestamp":"\#(at)","type":"#, #"{"timestamp": "\#(at)","type":"#].enumerated() {
            try m.write([meta("c\(i)", at), open + #""event_msg","payload":{"type":"agent_message","message":"say \"token_count\" now"}}"#,
                         open + #""response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{}","call_id":"x"}}"#, total(at, [10, 0, 0, 5, 0])], "\(i).jsonl")
        }
        try await m.count()
        for r in try await m.context.db.run("SELECT CAST(mark AS TEXT) m FROM usage_file") {
            let mark = try JSONDecoder().decode(UsageMark.self, from: Data(#require(r["m"]?.string).utf8))
            #expect(mark.state.tally?.used == 1 && mark.state.tally?.byTool == ["exec_command": 1])
        }
        #expect(try await m.context.db.run("SELECT 1 FROM usage_file").count == 2)
    }
}
private struct SplitMix: RandomNumberGenerator {
    var s: UInt64; init(_ s: UInt64) { self.s = s }
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}
