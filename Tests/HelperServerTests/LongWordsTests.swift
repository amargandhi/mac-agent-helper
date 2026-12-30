import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// The owner's words are kept for good. A request may be a megabyte, so an agent could fill the disk with them.
@Suite struct LongWordsTests {
    @Test func oneActCannotLeaveAMegabyteBehind() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let long = "Yes " + String(repeating: "a", count: 900_000)
        _ = await r.ask("peer-discover", ["owner_said": .string(long)])
        let kept = try #require(try await r.ctx.db.run("SELECT words FROM server_said").first?["words"]?.string)
        #expect(kept.count == 4000 && long.hasPrefix(kept))
    }
    /// It says that it saves nothing, so what the owner said is not kept either.
    @Test func aDryRunKeepsNoneOfThem() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let said: [String: JSONValue] = ["owner_said": "Set this Mac up for me", "dry_run": true]
        func kept() async throws -> Int { try await r.ctx.db.run("SELECT words FROM server_said").count }
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["prices.auto": "off"])].merging(said) { $1 }).error == nil)
        _ = await r.ask("history-set", ["action": "set", "values": .object(["hours": 12])].merging(said) { $1 }); #expect(try await kept() == 0)
        _ = await r.ask("setup-set", ["action": "set", "values": .object(["prices.auto": "off"]), "owner_said": "Turn it off"]); #expect(try await kept() == 1)
    }
}
