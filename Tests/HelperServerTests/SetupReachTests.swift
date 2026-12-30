import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// Whether the helper may use a drive, asked before anything is saved there.
@Suite struct SetupReachTests {
    @Test func onlyADriveIsOpened() {
        #expect(DriveDoor.volume("/Volumes/UNAS/AgentHelper/x") == "/Volumes/UNAS" && DriveDoor.volume("/Volumes/UNAS") == "/Volumes/UNAS")
        for p in ["/Volumes", "/Users/me/x", "/Volumes/../etc", "/Volumes/A/../../etc"] { #expect(DriveDoor.volume(p) == nil, "\(p)") }
        #expect(DriveDoor.open("/Volumes/no-such-drive-\(UUID().uuidString)") == .away)
    }
    @Test func theAnswerIsPassedOn() async throws {
        let t = try await SetupRig(); defer { t.done() }; let router = t.server.router
        for r in [PlaceReach.ok, .refused, .away] { #expect(try await router.reach("/Volumes/Shuttle/x") { v in v == "/Volumes/Shuttle" ? r : .waiting }.data?["reach"]?.string == r.rawValue) }
        #expect(try await router.reach("/Users/me/x") { _ in .refused }.data?["reach"] == "ok")                                                                     // this Mac's own disk is never opened for this
        #expect(try await router.reach("/Volumes/Shuttle/x", patience: 0.1) { _ in Thread.sleep(forTimeInterval: 1); return .ok }.data?["reach"] == "waiting")       // macOS is still asking
        await #expect(throws: Failure.self) { try await router.reach("nowhere") { _ in .ok } }
    }
    /// It is the person's button. An agent, at any level, never makes macOS ask, and nothing is changed by it.
    @Test func onlyThePersonAsks() async throws {
        let t = try await SetupRig(.manage); defer { t.done() }; let before = await t.config.backupEnabled
        #expect(await t.ask("setup-set", ["action": "reach", "place": "/Volumes/no-such-drive"]).error != nil)
        let a = await t.ask("setup-set", ["action": "reach", "place": "/Volumes/no-such-drive"], as: Rig.app); #expect(a.error == nil && a.data?["reach"] == "away"); #expect(await t.config.backupEnabled == before)
        #expect(await t.ask("setup-set", ["action": "reach", "place": "/Volumes/x", "values": .object([:])], as: Rig.app).error != nil)      // one thing at a time
    }
}
