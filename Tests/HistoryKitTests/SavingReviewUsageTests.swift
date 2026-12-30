import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What T3 Code alone still knows, when chats come back in part or cannot be read. Made-up figures only.
@Suite struct T3ReturnTests {
    private let first = "2026-05-01T10:00:00Z", second = "2026-05-01T10:05:00Z"
    private func ms(_ t: String) -> Int { Int(at(t).timeIntervalSince1970 * 1000) }
    private func row(_ t: String, _ input: Int) -> String { "[\(ms(t)),0,0,\(input),0,0,5,0,null,null,0,null]" }
    private func scan(_ m: UsageMac) async throws { _ = try await UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home, t3Folder: m.folder).count(m.engine.countedRoots(), until: .infinity, rest: 0, past: false) }
    private func cache(_ m: UsageMac, _ path: String, _ rows: [String]) throws {
        try Data(#"{"files":{"\#(path)":{"s":50,"m":\#(ms(first)),"p":"claude","r":[\#(rows.joined(separator: ","))],"t":[]}},"baseId":"base","version":23,"models":["amber"],"sessions":["s1"]}"#.utf8).write(to: m.folder.appending(path: "usage-scan-cache-v23.json"))
    }

    @Test func aChatThatComesBackInPartTakesOnlyWhatItHas() async throws {
        let m = try await UsageMac(), lost = m.chats.appending(path: "lost.jsonl")
        try cache(m, lost.path, [row(first, 20), row(second, 30)]); try await scan(m)
        #expect(try await m.report().t3?.tokens == 60)
        // The second line is not whole yet.
        let next = reply("two", second, new: 30); try m.write([reply("one", first, new: 20), String(next.prefix(next.count / 2))], "lost.jsonl", end: ""); try await scan(m)
        var r = try await m.report(); #expect(r.total.requests == 2 && r.total.tokens.total == 60 && r.t3?.tokens == 35)
        try m.append(String(next.dropFirst(next.count / 2)) + "\n", "lost.jsonl"); try await scan(m)
        r = try await m.report(); #expect(r.total.requests == 2 && r.total.tokens.total == 60 && (r.t3?.tokens ?? 0) == 0)
    }

    @Test func aChatThatCannotBeReadDelaysOnlyUntilItCan() async throws {
        let m = try await UsageMac(), closed = m.chats.appending(path: "closed.jsonl"), fm = FileManager.default
        try m.write([reply("here", first)], "closed.jsonl"); try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        try cache(m, m.chats.appending(path: "gone.jsonl").path, [row(second, 20)])
        for _ in 0..<2 { try await scan(m); #expect(try await m.report().total.requests == 0) }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: closed.path); try await scan(m)
        let r = try await m.report(); #expect(r.total.requests == 2 && r.t3?.tokens == 25)
        #expect(try await m.context.db.get("usage_t3_stamp")?.hasSuffix("unsure") == false)
    }
}
