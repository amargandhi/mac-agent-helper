import Foundation
import Testing
import HelperCore

/// A newer Mac can send a provider this version does not know. Only the row it is in is lost, never the whole answer.
struct NewerRowsTests {
    private struct Row: Codable, Equatable { var provider: Provider; var n: Int }
    private struct Page: Codable { var rows: [Row]; var title: String }
    private struct Nested: Codable { var groups: [Group] }
    private struct Group: Codable { var name: String; var inner: Inner }
    private struct Inner: Codable { var provider: Provider? }
    private struct Bare: Codable { var providers: [Provider] }
    private struct One: Codable { var one: Row }
    private static func data(_ s: String) -> Data { Data(s.utf8) }

    @Test func aRowWithANewerProviderIsLeftOutAndTheRestIsRead() throws {
        let p = try Wire.decoder().decode(Page.self, from: Self.data(#"{"title":"made up","rows":[{"provider":"claude","n":1},{"provider":"zeta","n":2},{"provider":"codex","n":3},{"provider":"omega","n":4}]}"#))
        #expect(p.title == "made up")
        #expect(p.rows == [Row(provider: .claude, n: 1), Row(provider: .codex, n: 3)])
    }
    @Test func theRowGoesWhereverInsideItTheProviderIs() throws {
        let n = try Wire.decoder().decode(Nested.self, from: Self.data(#"{"groups":[{"name":"a","inner":{"provider":"zeta"}},{"name":"b","inner":{"provider":"grok"}},{"name":"c","inner":{}}]}"#))
        #expect(n.groups.map(\.name) == ["b", "c"])
    }
    @Test func theSameThroughAJSONValue() throws {
        let v: JSONValue = .object(["title": "x", "rows": .array([.object(["provider": "zeta", "n": 1]), .object(["provider": "gemini", "n": 2])])])
        #expect(try Wire.decode(Page.self, from: v).rows == [Row(provider: .gemini, n: 2)])
    }
    /// Leaving out an item of a plain list, or a field that is not in a list, could change what the rest means. That still fails, as before.
    @Test func aNewerProviderThatIsNotARowStillFails() {
        #expect(throws: DecodingError.self) { try Wire.decoder().decode(Bare.self, from: Self.data(#"{"providers":["claude","zeta"]}"#)) }
        #expect(throws: DecodingError.self) { try Wire.decoder().decode(One.self, from: Self.data(#"{"one":{"provider":"zeta","n":1}}"#)) }
        #expect(throws: DecodingError.self) { try Wire.decoder().decode(Provider.self, from: Self.data(#""zeta""#)) }
    }
    /// Anything else wrong in a row is not a newer word: the answer fails as it did, with its first error.
    @Test func otherMistakesAreNotPassedOver() {
        #expect(throws: DecodingError.self) { try Wire.decoder().decode(Page.self, from: Self.data(#"{"title":"x","rows":[{"provider":"zeta","n":1},{"provider":"claude","n":"two"}]}"#)) }
        #expect(throws: DecodingError.self) { try Wire.decoder().decode(Page.self, from: Self.data(#"{"rows":[{"provider":"claude","n":1}]}"#)) }
    }
    /// A Mac's whole snapshot, as another Mac sends it, with an account and a usage row of a provider from the future.
    @Test func anotherMacsSnapshotKeepsEverythingElse() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func account(_ id: String, _ p: Provider) -> AccountUsage { AccountUsage(id: id, provider: p, displayName: id, signedInOn: ["far"], limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: 40, resetsAt: now, durationSeconds: 18000)], state: .live, at: now, source: "made up")) }
        let m = MacSnapshot(id: "far", title: "Far", appVersion: "9.0.0", takenAt: now, accounts: [account("claude/a", .claude), account("grok/b", .grok)])
        guard case .object(var o) = Wire.value(m), case .array(var list)? = o["accounts"], case .object(var second) = list[1] else { Issue.record("not an object"); return }
        second["provider"] = "zeta"; list[1] = .object(second); o["accounts"] = .array(list)
        let back = try Wire.decode(MacSnapshot.self, from: .object(o))
        #expect(back.id == "far" && back.appVersion == "9.0.0" && back.accounts.map(\.id) == ["claude/a"])
        let r = try Wire.decode(UsageRowList.self, from: .object(["rows": .array([Wire.value(UsageRow(id: "a", title: "A", provider: .claude, figures: UsageFigures(), share: 0.5)), .object(["id": "b", "title": "B", "provider": "zeta", "figures": Wire.value(UsageFigures()), "share": 0.5])])]))
        #expect(r.rows.map(\.id) == ["a"])
    }
    private struct UsageRowList: Codable { var rows: [UsageRow] }
}
