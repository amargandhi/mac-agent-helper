import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The list switch and weekly chart choices in both standard and customised panels.
@Suite(.serialized) @MainActor struct PanelViewsTests {
    private func bare(_ charts: [PanelChart], group: CataloguePanel.Group? = nil) -> PanelStore {
        let s = PanelPreview.busy.store
        s.model.panel.sections = [.needs]; s.model.panel.group = group; s.model.panel.charts = charts; s.settle(); return s
    }

    @Test func oneClickDrawsTheWeekAndKeepsACustomGraph() {
        let s = PanelPreview.graphCost.store, custom = s.model.panel.charts
        // Beside the switch only where there is no list to arrange: over a list, the week is swiped instead.
        #expect(s.weekStyle == nil && s.stops.contains(.weekly) == (s.arranged == nil))
        s.weekStyle = .lines
        #expect(s.model.panel.charts == [PanelChart(.week, style: .lines)] + custom && s.weekStyle == .lines && s.graph?.chart.weeklyLines == true)
        s.weekStyle = .rings
        #expect(s.model.panel.charts == [PanelChart(.week, style: .rings)] + custom)
    }
    @Test func oneSharedChartStaysAboveEitherListAndDetailsOpenOnDemand() throws {
        let s = PanelPreview.graphDefault.store
        #expect(s.graphsAbove.count == 1 && s.openAccount == nil)
        s.weekStyle = .lines
        #expect(s.graphsAbove.count == 1 && s.graph?.chart.weeklyLines == true)
        s.arrangement = .account
        let shared = try #require(s.accounts.all.first { $0.places.count > 1 })
        let before = try #require(s.graph?.bars.map(\.id))
        #expect(s.arranged == .usage && s.openAccount == nil)
        s.toggle(account: shared.id)
        #expect(s.openAccount == shared.id && s.openPlace == nil && s.accountHistory(of: shared.id) != nil)
        s.toggle(account: shared.id)
        #expect(s.openAccount == nil)
        s.arrangement = .mac
        #expect(s.arranged == .macs && s.graphsAbove.count == 1 && s.graph?.bars.map(\.id) == before)
        let groups = s.groups.all.filter { $0.accounts.contains { $0.id == shared.id } }
        #expect(Set(groups.map(\.id)) == Set(shared.places))
        let place = try #require(groups.first?.id)
        s.toggle(account: shared.id, under: place)
        #expect(s.openAccount == shared.id && s.openPlace == place)
    }
    @Test func theSwitchKeepsTheAccountsAndMacsOfAWeekThatIsThere() {
        let kept = PanelChart(.week, macs: .this, style: .rings, only: ["claude/a"]), five = PanelChart(.hours, style: .rings), s = bare([five, kept])
        s.activate(.weekly)
        var lines = kept; lines.style = .lines
        #expect(s.model.panel.charts == [five, lines])
        // The week that is the list itself comes out of it.
        let list = PanelPreview.graph.store; #expect(list.weekStyle == nil && list.limitList != nil)
        list.weekStyle = .rings; #expect(list.model.panel.charts == [PanelChart(.week, style: .rings)] && list.limitList == nil)
    }
    @Test func threeOtherGraphsAreNeverThrownAway() {
        let model = bare([.init(.tokens), .init(.cost), .init(.cpu)]).model, was = model.panel; var tab = ""
        let s = PanelStore(model: model, links: .init(openDashboard: {}, openSettings: { tab = $0 }, quit: {}, close: {})); s.settle()
        s.weekStyle = .lines
        #expect(model.panel == was && tab == "menubar")
    }
    /// Rings alone, with no list under them, still have both sides, and nobody's account is missing on either.
    @Test func ringsAloneAreArrangedByMacAndByAccount() throws {
        for style in [PanelChart.Style.rings, .lines, .bars] {
            let s = bare([.init(.week, style: style)])
            #expect(s.arranged == nil && s.offersArrange && s.stops.contains(.arrange) && s.arrangement == .account)
            let all = try #require(s.graph?.bars); #expect(!all.isEmpty && s.graph?.places.isEmpty == true)
            s.arrangement = .mac
            let g = try #require(s.graph)
            #expect(s.arrangement == .mac && s.model.panel.sections == [.needs] && g.places.map(\.id).starts(with: ["pro", "mini", "air"]))
            #expect(Set(g.places.flatMap { $0.bars.map(\.id) }) == Set(all.map(\.id)) && g.bars == all)
            s.arrangement = .account; #expect(s.graph?.places.isEmpty == true)
        }
    }
    @Test func aSavedLayoutWithOneListGetsTheOther() {
        for (sections, side) in [([CataloguePanel.Section.needs, .usage], CataloguePanel.Group.account), ([.needs, .macs], .mac)] {
            let s = PanelPreview.busy.store; s.model.panel.sections = sections; s.model.panel.group = nil; s.settle()
            #expect(s.arrangement == side && s.stops.contains(.arrange))
            s.activate(.arrange)
            #expect(s.arrangement != side && s.model.panel.shows(.usage) && s.model.panel.shows(.macs) && s.arranged != nil)
            #expect(s.stops.count { $0 == .arrange } == 1)
        }
    }
    @Test func anAccountNobodyHasReadIsNamedWhereThereIsNoList() throws {
        let s = bare([.init(.week, style: .lines)]), id = try #require(s.graph?.bars.first?.id), i = try #require(s.model.fleet?.accounts.firstIndex { $0.id == id })
        s.model.fleet!.accounts[i].limits.value = nil
        let panel = s.model.panel, fleet = try #require(s.model.fleet), g = PanelFacts(fleet, panel: panel).graph(panel.charts[0], nil)
        let bar = try #require(g.bars.first { $0.id == id }); #expect(bar.share == nil && bar.figure.isEmpty && bar.spoken.contains(PanelWords.usageUnknown) && bar.seriesName != nil)
        var listed = panel; listed.sections = [.needs, .usage]
        #expect(!PanelFacts(fleet, panel: listed).graph(panel.charts[0], nil).bars.contains { $0.id == id })      // the list has it
    }
    @Test func oneMacHasNothingToArrangeButHasTheWeek() {
        let s = PanelPreview.oneMac.store; #expect(!s.offersArrange && !s.stops.contains(.arrange) && s.stops.contains(.weekly))
        let none = PanelPreview.firstRun.store; #expect(!none.offersArrange && !none.offersWeek)
    }
    @Test func theKeysReachTheWeekAndTheRowsKeepTheirOrder() {
        // Over a list the week is swiped, so the switch is where there is nothing to arrange.
        #expect(!PanelPreview.busy.store.stops.contains(.weekly))
        let s = PanelPreview.oneMac.store; for _ in s.stops where s.cursor != .weekly { s.press(.next) }
        #expect(s.cursor == .weekly); s.press(.right); #expect(s.weekStyle == .rings && s.cursor == .weekly); s.press(.left); #expect(s.weekStyle == .lines)
        #expect(Set(s.stops).count == s.stops.count)
        let inert = PanelStore(picture: s.model); #expect(!inert.stops.contains(.weekly)); inert.weekStyle = .rings; #expect(inert.weekStyle == .lines)
    }
    @Test func theSwitchesFitANarrowMenu() {
        for width in [CGFloat(320), PanelStore.width] {
            let s = PanelStore(model: PanelPreview.busy.store.model, width: width); s.settle(room: 460)
            let views = PanelViews(store: s), room = width - 2 * PanelLook.edge
            // The last resort has to fit by itself: a row that is too wide is cut off, not made smaller.
            let last = NSHostingView(rootView: views.row(.symbols).fixedSize()).fittingSize.width; #expect(last > 100 && last <= room, "\(last) in \(room)")
            let tall = NSHostingView(rootView: views.frame(width: width)).fittingSize.height; #expect(tall > 20 && tall < 44, "\(tall)")
        }
    }
}
