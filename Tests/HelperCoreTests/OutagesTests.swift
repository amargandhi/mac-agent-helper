import Foundation
import Testing
@testable import HelperCore

/// What a status page says of the past. All of it made up.
@Suite struct OutagesTests {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private func page(_ i: [String]) -> Data { Data(#"{"page":{"id":"x"},"incidents":[\#(i.joined(separator: ","))]}"#.utf8) }
    private func one(_ id: String = "a1", _ name: String = "Errors on some models", state: String = "resolved", impact: String = "major", from: String = "2026-12-20T10:00:00.123Z", until: String? = "2026-12-20T11:30:00.000Z", parts: [String] = ["API", "Code"]) -> String {
        #"{"id":"\#(id)","name":"\#(name)","status":"\#(state)","impact":"\#(impact)","created_at":"\#(from)","started_at":"\#(from)","resolved_at":\#(until.map { "\"\($0)\"" } ?? "null"),"components":[\#(parts.map { #"{"name":"\#($0)"}"# }.joined(separator: ","))],"incident_updates":[{"body":"long"}]}"#
    }
    private func list(_ d: Database, from: Double = -90) async throws -> [ProviderOutage]? { let a = now.addingTimeInterval(from * 86400), b = now; return try await d.reading { try Outages.list(from: a, to: b, $0) } }
    private func save(_ d: Database, _ all: [[ProviderOutage]?]) async throws { let now = now; try await d.transaction { try Outages.save(all, now: now, $0) } }

    @Test func readsWhatItKnowsAndLeavesOutWhatMakesNoSense() throws {
        let got = try #require(Outages.read(page([one(), "7", one("b", "Slow\\u202e answers", state: "new word", impact: "odd", until: nil, parts: []), one("../x"), one("c", until: "2026-12-19T00:00:00Z"), #"{"id":"d","name":"no time"}"#]), provider: "claude"))
        #expect(got.map(\.incident) == ["a1", "b", "c"]); let a = got[0]
        #expect(a.id == "claude/a1" && a.impact == "major" && a.state == "resolved" && a.parts == ["API", "Code"] && a.until.map { $0.timeIntervalSince(a.from) }.map { abs($0 - 5399.877) < 0.01 } == true)
        #expect(got[1].impact == "unknown" && got[1].state == "unknown" && got[1].until == nil && !got[1].title.unicodeScalars.contains("\u{202e}")); #expect(got[2].until == nil, "it cannot end before it began")
        #expect(Outages.read(page([]), provider: "claude") == []); for bad in [Data("<html>".utf8), Data("{}".utf8), Data(count: Outages.cap + 1)] { #expect(Outages.read(bad, provider: "claude") == nil) }
    }
    @Test func keepsWhatThePageNoLongerSays() async throws {
        let d = try Database(path: ":memory:"); #expect(try await list(d) == nil, "never read is not the same as nothing happened")
        let open = try #require(Outages.read(page([one(until: nil), one("old", from: "2026-05-01T10:00:00Z", until: "2026-05-01T11:00:00Z")]), provider: "claude")); try await save(d, [open, nil])
        #expect(try await list(d)?.map(\.incident) == ["a1"]); #expect(try await list(d, from: -300)?.count == 2)
        // It ended, its parts are gone from the page, and the old one is no longer listed.
        try await save(d, [Outages.read(page([one(parts: [])]), provider: "claude"), []]); let l = try #require(try await list(d, from: -300)); #expect(l.count == 2 && l[0].until != nil && l[0].parts == ["API", "Code"])
    }
    @Test func isAskedAFewTimesADayAndNotWhenItIsOff() async throws {
        let d = try Database(path: ":memory:"), now = now; func due(_ after: Double) async throws -> Bool { try await d.reading { try Outages.isDue(now.addingTimeInterval(after), $0) } }
        #expect(try await due(0)); try await save(d, [[], []]); #expect(try await !due(Outages.every - 1)); #expect(try await due(Outages.every)); #expect(try await due(-90_000), "the clock was put back")
        try await save(d, [nil, []]); #expect(try await !due(Outages.again - 1)); #expect(try await due(Outages.again))
        try await d.run("CREATE TABLE setup_choice(field TEXT PRIMARY KEY, value TEXT)"); try await d.run("INSERT INTO setup_choice VALUES('history.outages','false')"); #expect(try await !due(Outages.every))
        try await save(d, [Outages.read(page([one()]), provider: "claude")]); #expect(try await list(d) == [])
    }
    @Test func onlyPagesWithAListAreAsked() { #expect(Outages.pages.map(\.id) == ["claude", "codex", "copilot"] && Outages.pages.allSatisfy { $0.pastURL?.scheme == "https" && $0.pastURL?.path == "/api/v2/incidents.json" }) }

    @Test func everyPartHasItsSwitchAndIsOnUntilItIsTurnedOff() async throws {
        let d = try Database(path: ":memory:"); for p in SavedPart.allCases {
            let f = try #require(SetupFields.byID[p.field], "\(p)"); #expect(f.fallback == true && f.level == .manage); #expect(try await p.isOn(d)); #expect(p.isOn([:]) && !p.isOn([p.field: false]))
        }
        try await d.run("CREATE TABLE setup_choice(field TEXT PRIMARY KEY, value TEXT)"); #expect(try await SavedPart.rules.isOn(d)); try await d.run("INSERT INTO setup_choice VALUES('history.rules','false'),('history.guides','true')")
        #expect(try await !SavedPart.rules.isOn(d)); #expect(try await SavedPart.guides.isOn(d))
    }
}
