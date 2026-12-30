import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// An answer with values inside values used up the stack of the thread that read it, which ended the helper here, and again a minute later.
@Suite struct DeepAnswerTests {
    @Test func aVeryDeepAnswerIsNoAnswer() async throws {
        let b = try await Bench(); defer { b.done() }
        for d in [150, 199, 511, 5000] {
            let out = "{\"schema\":\"agentbar/1\",\"req\":\"local\",\"at\":\"2026-12-01T10:00:00Z\",\"outcome\":\"complete\",\"text\":\"\",\"facts\":[],\"next\":[],\"data\":{\"x\":" + String(repeating: "{\"a\":", count: d) + "1" + String(repeating: "}", count: d) + "}}\n"
            b.link.beforeRun = { _, c in c.contains("raw") ? .init(status: 0, out: out, err: "", timedOut: false) : nil }
            let s = await b.engine.snapshots(live: true, deadline: Bench.answer).first; #expect(s != nil && s?.state != .live)
        }
    }
    /// The short line a Mac leaves is four thousand bytes at most, which is room enough for seven hundred.
    @Test func aVeryDeepLineIsNoLine() async {
        let isNone = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let t = Thread { c.resume(returning: [200, 500, 670].allSatisfy { d in GlanceLine(Data((String(repeating: "{\"\":", count: d) + "1" + String(repeating: "}", count: d) + "\n").utf8)) == nil }) }; t.stackSize = 512 << 10; t.start()
        }
        #expect(isNone)
    }
}
