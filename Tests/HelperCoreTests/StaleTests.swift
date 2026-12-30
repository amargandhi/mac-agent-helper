import Foundation
import Testing
@testable import HelperCore

struct StaleTests {
    private let today = Catalogue.seeded
    private func store(_ f: (CatalogueStore, URL) async throws -> Void) async throws {
        let d = URL(fileURLWithPath: "/tmp/stale-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        try await f(CatalogueStore.at(d), d)
    }
    private func item(_ more: [String: JSONValue] = [:]) -> JSONValue { .object(["stale": .object(["id": "old-thing", "kind": "command", "provider": "claude", "match": .array(["/old-thing"]), "why": "Removed.", "removed": true].merging(more) { $1 })]) }
    private let page = "https://code.claude.com/docs/en/commands.md"

    @Test func whatTheAppShipsWithPassesItsOwnRules() throws {
        let all = Catalogue.builtInStale; #expect(Set(all.map(\.id)).count == all.count)
        for s in all { #expect(throws: Never.self, "\(s.id)") { try CatalogueRules.check(s, today: today) } }
    }
    @Test func noNewestModelIsCalledRetired() {
        let gone = Catalogue.builtInStale.filter { $0.scope?.subject == .model && $0.scope?.effect == .removed }
        for id in ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5", "claude-fable-5-2", "gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gemini-4-neon"] { #expect(!gone.contains { $0.covers(id) }, "\(id)") }
        #expect(gone.contains { $0.covers("claude-3-7-sonnet-20250219") && $0.gone(on: today) }); #expect(gone.contains { $0.covers("claude-opus-4-5") && !$0.gone(on: today) })
    }
    @Test func aDateDecidesAndAnUnlistedNameIsNotGuessedAt() {
        func gone(_ id: String, _ day: String) -> Bool { Catalogue.builtInStale.contains { $0.scope?.subject == .model && $0.scope?.effect == .removed && $0.covers(id) && $0.gone(on: Day(day)!) } }
        for (id, before, on) in [("claude-opus-4-5", "2027-01-21", "2027-01-22"), ("claude-3-haiku-20240307", "2026-04-19", "2026-04-20"), ("claude-3-7-sonnet-20250219", "2026-02-18", "2026-02-19"), ("claude-2.1", "2025-07-20", "2025-07-21"), ("gpt-5.4", "2026-08-30", "2026-08-31"), ("gpt-5.5", "2026-10-13", "2026-10-14"), ("gpt-4.1-nano", "2026-10-22", "2026-10-23"),
                                 ("o3", "2026-12-10", "2026-12-11"), ("gpt-4o-mini-tts", "2027-01-05", "2027-01-06"), ("gpt-4o", "2027-01-13", "2027-01-14"), ("gpt-5.3-codex", "2027-03-31", "2027-04-01"), ("codex-mini-latest", "2026-02-11", "2026-02-12"), ("gemini-3.1-flash-lite", "2027-05-06", "2027-05-07")] { #expect(!gone(id, before) && gone(id, on), "\(id)") }
        for id in ["claude-10", "claude-3", "gpt-4o-something-new", "gpt-5.2", "gpt-5.6-sol", "gemini-2.5-pro", "claude-mythos-preview"] { #expect(!gone(id, "2027-12-31"), "\(id)") }
    }
    @Test func aFactSaysWhereItHolds() throws {
        #expect(ModelName("claude-opus-5-5")!.isOlder(than: ModelName("claude-opus-5-10")!) && ModelName("opus") == nil && ModelName("gpt-5.4-mini")?.family == "mini"); #expect(ModelName.atLeast("0.175.0", "0.174.3") == true && ModelName.atLeast("0.9", "0.175.0") == false && ModelName.atLeast("nightly", "1") == nil)
        let s = StaleItem.Scope(.claudeCode, .setting, .ignored, models: ["claude-opus-5-5+", "claude-haiku-5-5"]); #expect(s.holds(for: "claude-opus-5-6") == true && s.holds(for: "claude-opus-5") == false && s.holds(for: "claude-haiku-5-6") == false && s.holds(for: "opus") == nil)
        let one = try #require(Catalogue.builtInStale.first); var changed = one; changed.why = "Use something else."; #expect(one.shipped && !changed.shipped)
        // No replacement is ever offered for an approval setting.
        #expect(Catalogue.builtInStale.filter { $0.match.contains { $0.contains("approval") } }.allSatisfy { $0.instead == nil })
    }
    @Test func agentsAddCorrectAndUndoOne() async throws {
        try await store { s, _ in
            let r = try #require(try await s.set(item(), source: page, by: "claude", owner: false)); #expect(r.changes.map(\.key) == ["stale:old-thing"])
            let mine = await s.value.stale.last; #expect(mine?.source == page && mine?.checked != nil)
            _ = try await s.set(item(["off": true]), source: page, by: "codex", owner: false); #expect(await s.value.stale.last?.off == true)
            _ = try await s.undo(nil, by: "claude", owner: false); #expect(await s.value.stale.last?.off == nil)
            #expect(try await s.history().count == 3)
        }
    }
    @Test func badOnesAreRefused() async throws {
        try await store { s, _ in
            for (bad, from) in [(item(), "https://example.com/x"), (item(), "http://claude.com/x"), (item(), "https://github.com/someone/claude"), (item(["match": .array([])]), page), (item(["match": .array(["ab"])]), page), (item(["why": "See https://x.y"]), page), (item(["why": "a\nb"]), page),
                                (item(["kind": "model", "match": .array(["c*"])]), page), (item(["bytes": 5000]), page), (item(["extra": 1]), page), (item(["checked": "2999-01-01"]), page),
                                (item(["kind": "scoped"]), page), (item(["scope": .object(["product": "claude-code", "subject": "command", "effect": "removed"])]), page), (item(["kind": "scoped", "scope": .object(["product": "codex", "subject": "command", "effect": "removed"])]), page), (item(["kind": "scoped", "scope": .object(["product": "claude-code", "subject": "command", "effect": "removed", "note": "x"])]), page)] {
                await #expect(throws: Failure.self) { try await s.set(bad, source: from, by: "claude", owner: false) }
            }
            await #expect(throws: Failure.self) { try await s.set(item(), source: nil, by: "claude", owner: false) }
            #expect(await s.value == .builtIn)
        }
    }
}
