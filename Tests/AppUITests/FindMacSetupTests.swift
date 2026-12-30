import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@MainActor struct FindMacSetupTests {
    private func store(peers: [PeerSpec] = [], found: [PeerSpec]? = nil) -> SettingsStore {
        var preview = SettingsPreview.first
        preview.config?.peers = peers
        preview.found = found
        return SettingsStore(model: .preview(.calm), preview: preview)
    }

    @Test func firstPageAndBackDoNotSearch() async throws {
        let s = store(), guide = SetupGuide(memory: nil)
        guide.begin(s)
        #expect(guide.page == .ask(.macs))
        #expect(guide.move(s) == .next(.ask(.history)))
        guide.go(.ask(.history))
        guide.go(try #require(guide.previous))
        #expect(guide.page == .ask(.macs))
        #expect(s.found == nil && !guide.hasSearched)
        await guide.requestSSHSearch(s)
        #expect(guide.page == .side(.net))
        #expect(s.found == nil && !guide.hasSearched)
        guide.go(try #require(guide.previous))
        #expect(guide.page == .ask(.macs) && guide.window.group == "macs")
    }

    @Test func unavailableHelperCannotStartSSHDiscovery() async {
        let s = store(), guide = SetupGuide(memory: nil)
        await guide.requestSSHSearch(s)
        #expect(guide.page == .ask(.macs))
        guide.begin(s)
        s.model.connection = .down("Synthetic offline helper")
        await guide.requestSSHSearch(s)
        #expect(guide.page == .ask(.macs) && s.found == nil && !guide.hasSearched)
    }

    @Test func addingByNameDoesNotInstallOrBrowse() {
        let s = store(peers: [SettingsPreview.mini]), guide = SetupGuide(memory: nil)
        guide.begin(s)
        for invalid in ["", "-o", "two names", s.myID, "mini.local"] {
            #expect(guide.sshNameProblem(invalid, s) != nil)
        }
        #expect(guide.sshNameProblem("studio.local", s) == nil)
        guide.add(" studio.local ", s)
        guide.add("studio.local", s)
        #expect(guide.toInstall(s).map(\.id) == ["studio.local"])
        #expect(guide.move(s) == .install(then: .ask(.history)))
        #expect(guide.others.runs.isEmpty && !guide.hasSearched && s.found == nil)
    }

    @Test func anSSHNameReselectsTheExistingCandidate() {
        let s = store(found: [SettingsPreview.mini]), guide = SetupGuide(memory: nil)
        guide.begin(s)
        guide.draft.unticked.insert("mini")
        #expect(guide.toInstall(s).isEmpty)
        guide.add("mini.local", s)
        #expect(guide.toInstall(s).map(\.id) == ["mini"])
        #expect(guide.known.count == 1)
    }

    @Test func addedMacCannotBeOfferedForInstallationAgain() {
        let peer = PeerSpec(id: "mini", title: "Mini", hosts: ["mini.local"], uuid: "synthetic-id")
        let candidate = PeerSpec(id: "old", title: "Old", hosts: ["old.local"], uuid: peer.uuid)
        let guide = SetupGuide(memory: nil)
        let before = store(found: [candidate])
        guide.begin(before)
        guide.add("mini.local", before)
        #expect(guide.toInstall(before).count == 2)
        let after = store(peers: [peer], found: [candidate])
        guide.plan(after)
        #expect(guide.toInstall(after).isEmpty)
        #expect(guide.wanted(after).map(\.id) == ["mini"])
        #expect(guide.move(after) == .next(.ask(.history)))
    }

    /// A found Mac that already has an iCloud card is not a row, so it is not counted or installed on either. The hardware ID decides when there is one.
    @Test func aMacWithACardIsNeitherShownNorInstalled() {
        let carded = PeerSpec(id: "mini", title: "Mini", hosts: ["mini.local"], uuid: "hw-mini")
        let sameName = PeerSpec(id: "air", title: "Air", hosts: ["air.local"], uuid: "hw-other")      // its card names "air", but the hardware is another Mac
        let byName = PeerSpec(id: "studio", title: "Studio", hosts: ["studio.local"])
        let cards = [LinkMac(id: "hw-mini", macID: "mini-1", title: "Mini", hosts: ["mini.local"], state: .ready, listed: false),
                     LinkMac(id: "hw-air", macID: "air", title: "Air", hosts: ["air.local"], state: .ready, listed: false),
                     LinkMac(id: "hw-studio", macID: "studio", title: "Studio", hosts: ["studio.local"], state: .joining, listed: false)]
        var preview = SettingsPreview.first
        preview.config?.peers = []; preview.found = [carded, sameName, byName]
        preview.live[SettingsStore.linksVerb] = Wire.value(LinkStatus(on: true, folder: .ok, remoteLoginHere: true, me: nil, macs: cards))
        let s = SettingsStore(model: .preview(.calm), preview: preview), guide = SetupGuide(memory: nil)
        guide.begin(s)
        #expect(Set(guide.known.map(\.id)) == ["mini", "air", "studio"])
        #expect(guide.candidates(s).map(\.id) == ["air"] && guide.toInstall(s).map(\.id) == ["air"])
        #expect(guide.move(s) == .install(then: .ask(.history)))
        guide.change(.macs, s) { $0.unticked.insert("air") }
        #expect(guide.toInstall(s).isEmpty && guide.move(s) == .next(.ask(.history)))
    }

    @Test func discoveryActionsFitTheSmallestSetupPage() {
        let s = store(), guide = SetupGuide(memory: nil)
        guide.begin(s)
        let row = SetupMacActions(guide: guide).environment(s).font(SetupLook.body).fixedSize()
        let size = NSHostingView(rootView: row).fittingSize
        #expect(size.width > 0 && size.width <= min(SetupLook.card, AppRoots.setupLeast.width - 48))
        for title in [SetupWord.onlyThisMac, SetupSay.installOn(2), SettingsWords.next] {
            let foot = HStack(spacing: 10) {
                FootButton(SettingsWords.findBySSH) {}
                FootButton(title, isMain: true) {}
            }.buttonBorderShape(.capsule).controlSize(.extraLarge).fixedSize()
            let width = NSHostingView(rootView: foot).fittingSize.width
            #expect(width > 0 && width <= AppRoots.setupLeast.width - 48)
        }
        #expect(s.found == nil && guide.known.isEmpty)
    }
}
