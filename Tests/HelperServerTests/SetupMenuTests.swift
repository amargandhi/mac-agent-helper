import Foundation
import HelperOperations
import Testing
@testable import HelperServer
import HelperCore

/// Set-up changes the parts of the menu that were chosen in it, and nothing else about the menu.
@Suite struct SetupMenuTests {
    private static let own = JSONValue.object(["panel": .object(["sections": .array(["needs", "macs", "agents", "usage"]), "limits": "left", "rows": .object(["agents": 5]), "order": .object(["macs": .array(["mini", "pro"])]), "hidden": .object(["agents": .array(["antigravity"])])])])
    private func edit(_ r: SetupRig, _ e: JSONValue) async { let a = await r.ask("catalogue", ["action": "set", "entries": e], as: Rig.app); #expect(a.error == nil, "\(a.error?.message ?? "")") }

    @Test func todayAccessCanSetAndClearChartColours() async throws {
        let r = try await SetupRig(.today); defer { r.done() }
        let set = await r.ask("catalogue", ["action": "set", "entries": .object(["panel": .object(["colours": .object(["codex": "#1020FF"])])])])
        #expect(set.error == nil)
        #expect(try await r.value("menubar.colours") == .object(["codex": "#1020FF"]))
        #expect(await r.set(["menubar.colours.codex": "#abcdef"], ["dry_run": true]).error != nil)
        #expect(await r.set(["menubar.colours.codex": ""]).error == nil)
        #expect(await r.ctx.catalogue.value.panel.colours == nil)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil)
        #expect(await r.ctx.catalogue.value.panel.colours?["codex"] == "#1020FF")
    }
    /// The graph is chosen in four fields, seen as one, listed with who did it, and taken back.
    @Test func todayAccessCanChooseTheGraphAndTakeItBack() async throws {
        let r = try await SetupRig(.today); defer { r.done() }
        #expect(try await r.value("menubar.chart") == "tokens"); #expect(await r.set(["menubar.chart": "tokens", "menubar.chart_macs": "this"]).error == nil)
        #expect(await r.ctx.catalogue.value.panel.chart == .init(.tokens, macs: .this)); #expect(await r.set(["menubar.chart_period": "30d", "menubar.chart_by": "project"]).error == nil)
        #expect(await r.ctx.catalogue.value.panel.chart == .init(.tokens, .days30, by: .project, macs: .this)); #expect(try await r.value("menubar.chart_period") == "30d")
        #expect(await r.set(["menubar.chart": "nonsense"]).error != nil); #expect(await r.ask("catalogue", ["action": "set", "entries": .object(["panel": .object(["chart": .object(["colour": "red"])])])]).error != nil)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(await r.ctx.catalogue.value.panel.chart == .init(.tokens, macs: .this))
    }
    @Test func settingUpAgainKeepsTheOwnersMenu() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; await edit(r, Self.own); var want = await r.ctx.catalogue.value.panel
        #expect(await r.set(["menubar.size": "compact", "prices.auto": false]).error == nil); want.size = .compact; #expect(await r.ctx.catalogue.value.panel == want)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); want.size = .comfortable; #expect(await r.ctx.catalogue.value.panel == want)
    }
    /// One save has looked at the menu and waits for another part. What a second one saves meanwhile stays, in either order.
    @Test(arguments: [("menubar.size", JSONValue.string("compact"), "menubar.icon", JSONValue.string("number")), ("menubar.icon", .string("number"), "menubar.size", .string("compact"))])
    func aChangeSavedMeanwhileStays(_ first: String, _ a: JSONValue, _ second: String, _ b: JSONValue) async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; await edit(r, Self.own); var want = await r.ctx.catalogue.value.panel; want.size = .compact; want.icon = .number
        r.b.held = ["awake"]; async let saving = r.set(["awake.mode": "on", first: a]); try await Task.sleep(for: .milliseconds(300))
        #expect(await r.set([second: b]).error == nil); r.b.held = []; let done = await saving
        #expect(done.error == nil, "\(done.error?.message ?? "")"); #expect(await r.ctx.catalogue.value.panel == want)
    }
}
/// The panel tells "not chosen" from a fault by these words.
@Suite struct SavedStateTests {
    /// `show backup` names a change of folder under way, and whether the backup pause holds it as well.
    @Test func aMoveShowsWhetherThePauseHoldsIt() throws {
        var s = CopiesStatus(); s.move = CopyMove(id: "m_1", from: "nas", to: "ssd", done: 3, of: 20, message: "")
        let held = Maintenance.backup(s, on: true, paused: true), going = Maintenance.backup(s, on: true, paused: false)
        #expect(held.isPaused && held.move?.id == "m_1" && held.move?.paused == true)
        #expect(going.move?.done == 3 && going.move?.paused == nil); #expect(Maintenance.backup(CopiesStatus(), on: true, paused: true).move == nil)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(held)) as? [String: Any], move = wire?["move"] as? [String: Any]
        #expect(move?["paused"] as? Bool == true)
        // A Mac that has not heard of the field reads the rest as before.
        let older = try JSONDecoder().decode(BackupStatus.self, from: Data(#"{"running":false,"sources":[],"health":"ok","message":"Backups paused."}"#.utf8)); #expect(older.move == nil && older.isPaused)
    }
    @Test func stoppedAndPausedAreNotFaults() {
        #expect(Maintenance.backup(CopiesStatus(), on: false, paused: false).isOff); let p = Maintenance.backup(CopiesStatus(), on: true, paused: true); #expect(p.isPaused)
        var s = CopiesStatus(); s.place = CopyPlace(id: "d", title: "UNAS", kind: "network", path: "/x", connected: nil, freeBytes: nil, keepFreeBytes: 0); let on = Maintenance.backup(s, on: true, paused: false); #expect(!on.isOff && !on.isPaused); #expect(Maintenance.backup(s, on: false, paused: false).isOff)
    }
}
