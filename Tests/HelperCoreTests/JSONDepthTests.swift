import Foundation
import HelperCore
import Testing

/// Without the count these end the whole process, so a failure here is a crash.
@Suite struct JSONDepthTests {
    static func deep(_ d: Int, _ a: String, _ b: String) -> String { "{\"x\":" + String(repeating: a, count: d) + "1" + String(repeating: b, count: d) + "}" }
    /// As much stack as a shared thread has.
    static func small<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in let t = Thread { c.resume(returning: f()) }; t.stackSize = 512 << 10; t.start() }
    }

    @Test(arguments: [200, 490, 511, 600, 5000, 300_000]) func whatIsTooDeepIsRefusedAndNothingEnds(_ d: Int) async {
        let read = await Self.small { [("[", "]"), ("{\"a\":", "}"), ("[[],", "]"), ("[\"\\\"\",", "]")].filter { a, b in (try? JSONDepth.safeObject(with: Data(Self.deep(d, a, b).utf8))) != nil }.count }
        #expect(read == 0)
    }
    @Test func whatIsNotIsReadAsBefore() async {
        let isSame = await Self.small { [0, 20, 127].allSatisfy { d in let s = Data(Self.deep(d, "{\"a\":", "}").utf8); return (try? JSONDepth.safeObject(with: s)) as? NSDictionary == (try? JSONSerialization.jsonObject(with: s)) as? NSDictionary && (try? JSONDepth.safeObject(with: s)) != nil } }
        #expect(isSame)
        #expect((try? JSONDepth.safeObject(with: Data("\"a\"".utf8), options: .fragmentsAllowed)) as? String == "a")
        #expect(throws: (any Error).self) { try JSONDepth.safeObject(with: Data("{\"a\":".utf8)) }
    }
    @Test func bracketsInATextAreText() {
        let many = String(repeating: "[{", count: 500)
        for s in ["{\"a\":\"\(many)\"}", "{\"a\":\"\\\"\(many)\\\\\",\"b\":[1]}"] { #expect(!JSONDepth.isTooDeep(Data(s.utf8), limit: 2), "\(s.prefix(20))") }
        #expect(JSONDepth.isTooDeep(Data("{\"a\":\"\\\\\",\"b\":[[1]]}".utf8), limit: 2) && !JSONDepth.isTooDeep(Data("{\"a\":[1],\"b\":[1]}".utf8), limit: 2))
        // A piece of a larger one starts at another index.
        let d = Data("xx[[[1]]]".utf8); #expect(JSONDepth.isTooDeep(d.dropFirst(2), limit: 2) && !JSONDepth.isTooDeep(d.dropFirst(2), limit: 3))
    }
    /// The quick look and the plain count say the same of anything.
    @Test func theQuickLookIsAsStrict() {
        func plainly(_ b: [UInt8], _ limit: Int) -> Bool {
            var depth = 0, inText = false, i = 0
            while i < b.count { let c = b[i]; i += 1; if c == 0 { return true }
                if inText { if c == 92 { if i < b.count, b[i] == 0 { return true }; i += 1 } else if c == 34 { inText = false } } else if c == 34 { inText = true } else if c == 91 || c == 123 { depth += 1; if depth > limit { return true } } else if c == 93 || c == 125 { depth -= 1 } }
            return false
        }
        var s: UInt64 = 7, seen = [0, 0]; func roll(_ n: Int) -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int(s >> 33) % n }
        for _ in 0..<20_000 { let b = (0..<roll(60)).map { _ in Array(#"[[[{{{]}""\\\a:,"#.utf8)[roll(16)] } + (roll(40) == 0 ? [0, 34] : []), n = roll(6); let x = plainly(b, n); seen[x ? 1 : 0] += 1; #expect(JSONDepth.isTooDeep(Data(b), limit: n) == x, "\(String(decoding: b, as: UTF8.self)) \(n)") }
        #expect(seen[0] > 2000 && seen[1] > 2000)
    }
    /// "∀" holds the byte of a quotation mark in UTF-16.
    @Test(arguments: [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian]) func anotherEncodingIsNoWayRound(_ e: String.Encoding) async throws {
        let d = try #require(("{\"∀\":" + String(repeating: "[", count: 600)).data(using: e)); #expect(JSONDepth.isTooDeep(d, limit: 128))
        #expect(await Self.small { (try? JSONDepth.safeObject(with: d)) == nil })
    }
}
