import Foundation
import Testing
@testable import HelperCore

/// What happened, kept as words and as facts. All of it is made up.
@Suite struct EventSaidTests {
    @Test func factsComeBackWithTheirEventAndAnOlderHelperStillWrites() async throws {
        let db = try Database(path: ":memory:"), t = Date(timeIntervalSince1970: 1_800_000_000)
        let e = EventItem(id: "a", at: t, mac: "pro", kind: "limit", text: "Claude Week is 80% used.", said: Said("event.limit.week", .text("claude/x"), .percent(80)))
        try await db.log(e); try await db.log(e); try await db.log(EventItem(id: "b", at: t.addingTimeInterval(-60), mac: "pro", kind: "sync", text: "Words alone."))
        // As a helper from before the facts writes it: five values, no more.
        try await db.run("INSERT OR IGNORE INTO event VALUES(?,?,?,?,?)", [.text("c"), .real(t.timeIntervalSince1970 - 120), .text("mini"), .text("mac"), .text("mini is replying again.")])
        let all = try await db.events(from: t.addingTimeInterval(-3600), to: t.addingTimeInterval(1))
        #expect(all.map(\.id) == ["a", "b", "c"] && all[0] == e && all[1].said == nil && all[2].said == nil)
    }
    @Test func anEventFromAnOlderMacIsRead() throws {
        let e = try Wire.decoder().decode(EventItem.self, from: Data(#"{"id":"a","at":"2026-12-27T10:00:00Z","mac":"mini","kind":"mac","text":"x"}"#.utf8)); #expect(e.said == nil && e.text == "x")
    }
}
