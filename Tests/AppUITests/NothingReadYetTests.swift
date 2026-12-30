import Foundation
import Testing
import HelperCore
@testable import AppUI

/// Nobody is told that there is nothing before somebody has looked.
@Suite @MainActor struct NothingReadYetTests {
    static func fleet(unread: Bool?, far: (Freshness, Bool?)? = nil) -> FleetSnapshot {
        var me = MacSnapshot(id: "pro", title: "Pro", accounts: [], needs: []); me.accountsUnread = unread; var macs = [me]
        if let far { var m = MacSnapshot(id: "mini", title: "mini", state: far.0, accounts: [], needs: []); m.accountsUnread = far.1; macs.append(m) }
        return FleetSnapshot(me: "pro", macs: macs, accounts: [], needs: [], events: [])
    }
    static func model(_ f: FleetSnapshot, down: Bool = false) -> AppModel { let m = AppModel(previewFleet: f, series: [:]); if down { m.connection = .down("gone") }; return m }
    static func page(_ m: AppModel) -> (page: AccountsPicture, strip: PanelPicture.Phase) {
        let page = DashStore(model: m, part: .limits), now = DashStore(model: m, part: .now); page.draw(force: true); now.draw(force: true); return (page.accounts, now.overview.accounts)
    }

    /// The helper has started and has not looked for accounts yet.
    @Test func accountsAreNotDeniedBeforeAnybodyLooked() {
        let m = Self.model(Self.fleet(unread: true)), p = Self.page(m)
        #expect(PanelFacts.picture(m).phase == .reading); #expect(p.page.isEmpty && p.page.phase == .reading); #expect(p.strip == .reading)
    }
    /// It has looked, or it is an older one that does not say.
    @Test func afterALookThereAreNone() {
        let m = Self.model(Self.fleet(unread: nil)), p = Self.page(m)
        #expect(PanelFacts.picture(m).phase == .noAccounts); #expect(p.page.isEmpty && p.page.phase == .ready); #expect(p.strip == .noAccounts)
    }
    @Test func withoutTheHelperNobodyKnows() {
        for unread in [true, nil] as [Bool?] {
            let m = Self.model(Self.fleet(unread: unread), down: true), p = Self.page(m)
            #expect(PanelFacts.picture(m).phase == .ready); #expect(p.page.isEmpty && p.page.phase == .down); #expect(p.strip == .ready)
        }
    }
    /// A Mac that answers is waited for. One that is away is not, or the page would look for ever.
    @Test func anotherMacCountsOnlyWhileItAnswers() {
        #expect(Self.fleet(unread: nil, far: (.live, true)).isLookingForAccounts); #expect(!Self.fleet(unread: nil, far: (.lastKnown, true)).isLookingForAccounts); #expect(!Self.fleet(unread: nil, far: (.live, nil)).isLookingForAccounts)
    }
    /// Before the first answer the page has nothing to say yet.
    @Test func aPageWithoutFactsIsStillReading() { #expect(AccountsPicture().phase == .reading) }
    @Test func firstSetupPictureUsesTheSetupWindow() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let renderer = try String(contentsOf: root.appending(path: "Sources/AgentHelperApp/RenderMode.swift"), encoding: .utf8)
        let line = try #require(renderer.split(separator: "\n").first { $0.contains("storage-setup-first-") })
        #expect(line.contains("AppRoots.firstSetupPicture") && line.contains("AppRoots.setupSize"))
        #expect(AppRoots.firstSetupPicture is SetupRoot)
    }
    @Test func theOtherMacsAreNotDeniedBeforeTheSettingsArrive() {
        let s = SettingsStore(model: AppModel(socket: "/tmp/agenthelper-no-such-\(UUID().uuidString.prefix(6))")); #expect(s.peers.isEmpty && !s.knowsPeers && ConnectionsTab.hasPeers(s) == nil)
        let read = SettingsStore(model: .preview(.firstRun), preview: .first)
        #expect(read.knowsPeers && ConnectionsTab.hasPeers(read) == false)
        #expect(ConnectionsTab.hasPeers(SettingsStore(model: .preview(.ready))) == true)
    }
}
