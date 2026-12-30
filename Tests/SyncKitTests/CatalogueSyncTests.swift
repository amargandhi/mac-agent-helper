import Foundation
import Testing
import HelperCore
@testable import SyncKit

struct CatalogueSyncTests {
    @Test func theCatalogueTravelsWithTheNames() async throws {
        let a = try await Bench(), b = try await Bench(); defer { a.done(); b.done() }
        _ = await a.engine.status(); _ = await b.engine.status()       // makes the tables
        _ = try await a.context.catalogue.set(.object(["limit": "week", "title": "7 days"]), source: nil, by: "claude")
        _ = try await a.context.catalogue.set(.object(["panel": .object(["colours": .object(["codex": "#1020FF", "account:claude/0123456789": "#AA0011"])])]), source: nil, by: "claude")
        try await FactStore(context: a.context, base: a.base).publish(library: nil)
        let text = try Data(contentsOf: a.base.appending(path: SharedFacts.file)), sent = try Wire.decoder().decode(SharedFacts.self, from: text)
        let store = FactStore(context: b.context, base: b.base); try await store.merge(sent)
        #expect(await b.context.catalogue.value.title(limit: "week") == "7 days")
        #expect(await b.context.catalogue.value.panel.colours == ["codex": "#1020FF", "account:claude/0123456789": "#AA0011"])
        // A Mac without this part, or with a broken one, still gives its names.
        var old = sent; old.catalogue = nil; try await store.merge(old)
        old.catalogue = "broken"; old.names = ["a": .init(name: "Work", at: Date())]; try await store.merge(old)
        #expect(await b.context.config.value.accountNames["a"] == "Work"); #expect(await b.context.catalogue.value.title(limit: "week") == "7 days")
    }
}
