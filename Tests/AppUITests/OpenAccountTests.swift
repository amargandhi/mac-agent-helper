import AppKit
import Foundation
import HelperCore
import Testing
@testable import AppUI

@Suite @MainActor struct OpenAccountTests {
    private func store() -> OpenAccountStore { OpenAccountStore(defaults: UserDefaults(suiteName: "open-\(UUID().uuidString)")!) }

    @Test func remembersTheLastChoiceWhileItCanBeDone() {
        let o = store(), c = OpenChoice(mac: "mini", project: "/p", carryOn: true)
        #expect(o.usual("claude/a", on: ["pro"]) == OpenChoice())
        o.remember("claude/a", c); #expect(o.usual("claude/a", on: ["pro", "mini"]) == c && o.usual("claude/b", on: ["mini"]) == OpenChoice())
        #expect(o.usual("claude/a", on: ["pro"]) == OpenChoice())       // signed out there since
    }
    @Test func theMenuNamesTheTerminalAndSaysNothingItDoesNotKnow() {
        let s = PanelPreview.busy.store, o = store(), m = PanelMenu(); OpenAccountMenu.fill(m, "claude/a", s, o)
        #expect(m.items.first?.title == PanelWords.rename && m.items[2].title == "Open in Terminal" && m.items.contains { $0.title == OpenWords.copy })
        #expect(m.items.first { $0.title == OpenWords.carryOn }?.isEnabled == false)          // no chat known yet
        #expect(m.items.first { $0.title == OpenWords.project }?.submenu?.items.contains { $0.title == OpenWords.looking } == true)
        let none = PanelMenu(); OpenAccountMenu.fill(none, "claude/zz", s, o); #expect(none.items[2].isEnabled == false && none.items[2].subtitle == OpenWords.notHere)
    }
    /// The Mac the menu names is the one it opens on. One that has gone is never swapped for another.
    @Test func opensOnlyOnTheMacThatIsShown() {
        let s = PanelPreview.busy.store, id = s.model.fleet!.accounts.first { $0.signedInOn.count > 1 }!.id, macs = OpenAccountStore.macs(id, s.model).map(\.id)
        #expect(OpenAccountStore.mac(nil, id, s.model)?.id == s.model.me?.id && OpenAccountStore.mac(macs.last, id, s.model)?.id == macs.last)
        let i = s.model.fleet!.accounts.firstIndex { $0.id == id }!; s.model.fleet!.accounts[i].signedInOn = ["mini", "air"]; let first = s.model.fleet!.macs.firstIndex { $0.id == "air" }!
        s.model.fleet!.macs[first].state = .lastKnown; #expect(OpenAccountStore.mac(nil, id, s.model)?.id == "mini")
    }
}
