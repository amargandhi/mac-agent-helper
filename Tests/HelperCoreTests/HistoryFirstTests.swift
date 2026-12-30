import Foundation
import Testing
@testable import HelperCore

private extension Database { func policy() throws -> HistoryPolicy { try HistoryPolicy.read(self) } }
/// What is kept when nobody chose the kinds. The first list grew once: a Mac that was saving already keeps the one it had.
@Suite struct HistoryFirstTests {
    private let old: Set<HistoryKind> = [.chats, .subagents]
    private func db() throws -> Database { try Database(path: FileManager.default.temporaryDirectory.appending(path: "first-" + UUID().uuidString + ".sqlite").path) }
    private func save(_ s: SetupStore, _ v: [String: JSONValue?], undoes: String? = nil) async throws { try await s.save(SetupChange(id: "c_" + UUID().uuidString, at: Date(), by: "Owner", person: true, run: nil, what: "test", fields: v.map { .init($0.key, before: nil, after: $0.value) }, undoes: undoes), keep: Set(v.keys)) }
    private func plan(_ s: SetupStore) async throws -> HistoryPlan { HistoryPlan(try await s.choices()) }
    /// As the version before left it: the tables, and nothing about which list was the first.
    private func before(_ d: Database, _ v: [[String: JSONValue?]]) async throws -> SetupStore { let s = SetupStore(d); try await s.prepare(existing: true); try await d.run("DELETE FROM kv WHERE k='history.first'"); for x in v { try await save(s, x) }; return s }

    @Test func aMacThatWasSavingKeepsWhatItHad() async throws {
        let d = try db(), s = try await before(d, [["history.on": true, "history.place": "ssd"]]); try await s.prepare(existing: true); var p = try await plan(s)
        #expect(p.on && p.keep[.claude] == old && p.keep[.codex] == old && !p.stages); let inside = try await d.policy(); #expect(inside.plan == p, "the same inside a transaction"); #expect(try await s.marks()["history.data"] == nil, "nobody is named for it")
        try await s.prepare(existing: true); #expect(try await plan(s) == p)
        // A choice made before and undone now leads back to the list it had. So does turning it off and on.
        try await save(s, ["history.data": .array(["plans"])]); #expect(try await plan(s).keep[.claude] == [.plans]); try await save(s, ["history.data": nil], undoes: "c_1"); #expect(try await plan(s) == p)
        try await save(s, ["history.on": false]); try await s.prepare(existing: true); try await save(s, ["history.on": true]); p = try await plan(s); #expect(p.keep[.claude] == old && !p.stages)
    }
    @Test func whatWasChosenStays() async throws {
        let s = try await before(try db(), [["history.on": true, "history.data": .array(["chats", "memories"]), "history.away": "stage"]]); try await s.prepare(existing: true); let p = try await plan(s); #expect(p.keep[.claude] == [.chats, .memories] && p.stages)
    }
    /// It was on once, and is off now. Turning it on again is not the first time.
    @Test func offNowButOnBefore() async throws {
        let s = try await before(try db(), [["history.on": true], ["history.on": false]]); try await s.prepare(existing: true); try await save(s, ["history.on": true]); #expect(try await plan(s).keep[.claude] == old)
    }
    @Test(arguments: [[], [["history.on": false]], [["history.place": "ssd"]]] as [[[String: JSONValue?]]]) func theFirstTimeGetsTheWholeList(_ was: [[String: JSONValue?]]) async throws {
        let s = try await before(try db(), was); try await s.prepare(existing: true); try await save(s, ["history.on": true]); try await s.prepare(existing: true); let p = try await plan(s); #expect(p.on && p.keep == HistoryPlan().keep && p.stages)
    }
    /// Asked only of a Mac that saves with the shorter list because nobody chose one, and only where it would save more.
    @Test func theLongerListIsAskedFor() async throws {
        let s = try await before(try db(), [["history.on": true]]); try await s.prepare(existing: true); let v = try await s.choices(); let o = try #require(HistoryOffer(v, chosen: false)); #expect(o.data == HistoryPlan.firstKinds && o.text.hasPrefix("Claude also deletes plans and file history. Save them too?")); #expect(try await plan(s).keep[.claude] == old, "asking changes nothing")
        #expect(HistoryOffer(v, chosen: true) == nil && HistoryOffer(["history.on": true], chosen: false) == nil)
        for x in [["history.on": false], ["history.data_claude": .array(["chats"])], ["history.providers": .array(["codex"])]] as [[String: JSONValue]] { #expect(HistoryOffer(v.merging(x) { $1 }, chosen: false) == nil, "\(x)") }
    }
}
