import AppKit
import Foundation
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct PanelStoreTests {
    @Test func arrowsGoThroughTheRowsAndTabGoesThroughEverything() {
        let s = PanelPreview.quiet.store; s.model.panel.group = .account; s.settle()
        // In the order they stand: the switch at the top, the accounts, and the chats of today over the footer.
        s.press(.down); #expect(s.cursor == .arrange); s.press(.down); #expect(s.cursor == .account("claude/c"))
        s.press(.activate); #expect(s.openAccount == "claude/c")
        s.press(.left); #expect(s.openAccount == nil)
        for _ in 0..<20 { s.press(.down) }
        #expect(s.cursor == .window)
        for _ in 0..<9 { s.press(.right) }
        #expect(s.cursor == .quit); s.press(.left); #expect(s.cursor == .more)
        s.press(.up); #expect(s.cursor == .addGraph)
        s.press(.up); #expect(s.cursor == .history)
        s.press(.up); #expect(s.cursor == .mac(s.picture.macs.all.last!.id))      // the Macs come after the accounts
        s.pointerMoved(); var seen: [PanelStop] = []; for _ in s.stops { s.press(.next); seen.append(s.cursor!) }
        #expect(seen == s.stops && Set(seen).count == seen.count && seen.suffix(5) == [.window, .refreshUsage, .settings, .more, .quit])
        s.press(.next); #expect(s.cursor == s.stops.first); s.press(.previous); #expect(s.cursor == .quit)
    }
    /// Settings has a line for the Macs only where the menu can show them, and a line moved past the missing one still lands where it was put.
    @Test func theLineOfTheMacsIsThereOnlyWhenTheMenuCanShowThem() {
        func agrees(_ p: CataloguePanel, _ macs: Int) -> Bool { let g = MenuPart.sections(isByMac: p.grouped(macs: macs) == .mac, in: p.sections); return MenuLayout.lines(of: g, in: p, macs: macs, isByMac: p.grouped(macs: macs) == .mac).contains { $0 == .macs && p.shows(.macs) } == PanelPicture.Layout(p, macs: macs).middle.contains(.macs) }
        let p = CataloguePanel(), other = CataloguePanel(sections: [.needs, .macs, .usage, .history]); #expect(!PanelPicture.Layout(p, macs: 1).middle.contains(.macs))
        for n in [1, 2, 5] { #expect(agrees(p, n) && agrees(other, n) && agrees(.init(sections: p.sections + [.awake]), n), "\(n)") }
        let g = MenuPart.sections(isByMac: false, in: p.sections), seen = MenuLayout.lines(of: g, in: p, macs: 1).filter { p.shows($0.section) }; #expect(seen == [.accounts, .agents, .history])
        let next = MenuLayout.moving(.accounts, to: MenuLayout.place(1, of: g, in: p, macs: 1), in: MenuLayout.drawn(p)); #expect(next.filter { [.usage, .agents, .history].contains($0) } == [.agents, .usage, .history])
        #expect(MenuLayout.place(1, of: g, in: p, macs: 2) == 1)
    }
    /// By account the standard menu has the agents at work after the accounts, and Settings lists the parts as the menu has them. What is kept stays the standard order, and an order of the owner's own is drawn as it is.
    @Test func theAgentsComeBeforeTheMacsInTheStandardMenu() {
        let lists: Set<CataloguePanel.Section> = [.usage, .agents, .macs]
        func middle(_ p: CataloguePanel) -> [CataloguePanel.Section] { let s = PanelPreview.byAccount.store; s.model.panel = p; s.settle(); return s.picture.layout.middle.filter(lists.contains) }
        let p = CataloguePanel(group: .account); #expect(p.isStandard && middle(p) == [.usage, .agents, .macs] && MenuLayout.drawn(p).filter(lists.contains) == [.usage, .agents, .macs])
        #expect(p.sections == CataloguePanel.standard && Set(MenuLayout.drawn(p)) == Set(p.sections))
        var more = p; more.sections.append(.awake); #expect(middle(more) == [.usage, .agents, .macs])
        for own in [[.needs, .usage, .macs, .agents], [.needs, .macs, .usage, .agents], [.needs, .agents, .macs, .usage, .history]] as [[CataloguePanel.Section]] {
            let mine = CataloguePanel(sections: own, group: .account); #expect(!mine.isStandard && middle(mine) == own.filter(lists.contains) && MenuLayout.drawn(mine) == own)
        }
        // A part that is switched off leaves the others where they are seen.
        let off = CataloguePanel(sections: MenuLayout.setting(.history, on: false, in: MenuLayout.drawn(p)), group: .account); #expect(middle(off) == [.usage, .agents, .macs])
    }
    /// The Macs can be put before the agents, although the standard menu is kept in that order, and an order that looks like the standard menu is the standard one again.
    @Test func theMacsCanBePutBeforeTheAgents() {
        let lists: Set<CataloguePanel.Section> = [.usage, .agents, .macs], p = CataloguePanel(group: .account), g = MenuPart.sections(isByMac: false, in: p.sections)
        func middle(_ p: CataloguePanel) -> [CataloguePanel.Section] { let s = PanelPreview.byAccount.store; s.model.panel = p; s.settle(); return s.picture.layout.middle.filter(lists.contains) }
        func moved(_ part: MenuPart, to i: Int, in p: CataloguePanel) -> CataloguePanel { p.with(MenuLayout.kept(MenuLayout.moving(part, to: MenuLayout.place(i, of: g, in: p, macs: 3), in: MenuLayout.drawn(p)), in: p)) }
        func with(_ s: CataloguePanel.Section, on: Bool, in p: CataloguePanel) -> CataloguePanel { p.with(MenuLayout.kept(MenuLayout.setting(s, on: on, in: MenuLayout.drawn(p)), in: p)) }
        let up = moved(.macs, to: 1, in: p); #expect(up != p && !up.isStandard && Set(up.sections) == Set(p.sections) && middle(up) == [.usage, .macs, .agents] && MenuLayout.drawn(up).filter(lists.contains) == [.usage, .macs, .agents])
        #expect(moved(.agents, to: 2, in: p) == up)
        for back in [moved(.agents, to: 1, in: up), moved(.macs, to: 2, in: up)] { #expect(back.isStandard && middle(back) == [.usage, .agents, .macs]) }
        let off = with(.history, on: false, in: p), on = with(.history, on: true, in: off); #expect(!off.isStandard && middle(off) == [.usage, .agents, .macs] && on.isStandard && middle(on) == [.usage, .agents, .macs])
        let first = moved(.history, to: 0, in: p); #expect(!first.isStandard && middle(first) == [.usage, .agents, .macs] && moved(.history, to: 3, in: first).isStandard)
    }
    /// The accounts stand in Settings as they do in the menu, whichever order was chosen.
    @Test func settingsListsTheAccountsAsTheMenuDoes() throws {
        let s = PanelPreview.byAccount.store, fleet = try #require(s.model.fleet), plain = PanelFacts(fleet); var seen: Set<[String]> = []
        for sort in [nil] + PanelChart.Sort.allCases.map(Optional.some) { for limit in PanelChart.List.allCases {
            var p = CataloguePanel(group: .account); p.sort = sort; p.list = limit; if sort == .own { p.order["usage"] = ["codex/b", "claude/c"] }
            s.model.panel = p; s.settle(); let menu = s.picture.accounts.all.map(\.id), rows = MenuLayout.accounts(plain, p).map(\.id); seen.insert(menu)
            #expect(rows == menu && !menu.isEmpty, "\(String(describing: sort)) \(limit)")
        } }
        #expect(seen.count > 2)
        var hidden = CataloguePanel(group: .account); hidden.hidden["usage"] = ["claude/a"]; #expect(MenuLayout.accounts(plain, hidden).contains { $0.id == "claude/a" })      // to be shown again it has to be there
    }
    /// A name is pressed at once, and a second click takes that back, so the row stands still while its name is written.
    @Test func aDoubleClickOnANameLeavesTheRowAsItWas() {
        let s = PanelPreview.byAccount.store; func double(_ x: PanelStop) { s.press(name: x); s.unpress() }
        s.press(name: .account("claude/a")); #expect(s.openAccount == "claude/a"); s.unpress(); #expect(s.openAccount == nil && s.openPlace == nil)
        s.toggle(account: "claude/b"); double(.account("claude/a")); #expect(s.openAccount == "claude/b"); double(.account("claude/b")); #expect(s.openAccount == "claude/b")
        let m = PanelPreview.macOpen.store; m.press(name: .mac("mini")); #expect(m.openMac == "mini"); m.unpress(); #expect(m.openMac == "pro"); m.press(name: .mac("pro")); #expect(m.openMac == nil); m.unpress(); #expect(m.openMac == "pro")
        m.press(name: .signedIn(mac: "mini", account: "claude/a")); m.unpress(); #expect(m.openAccount == nil && m.openMac == "pro"); m.unpress(); #expect(m.openMac == "pro")      // taken back once
    }
    /// The card at the top has said it already.
    @Test func theAgentOfTheCardIsNotInTheListAsWell() {
        let s = PanelPreview.waiting.store, id = s.picture.alert?.agent; #expect(id == "pro/b" && s.picture.agents.all.contains { $0.id == id } && s.agents.all.isEmpty && !s.parts.contains(.agents) && !s.stops.contains(.agent("pro/b")))
        s.model.panel = .init(sections: CataloguePanel.Section.allCases, group: .account); s.settle(); #expect(s.agents.all.count == s.picture.agents.all.count - 1 && s.parts.contains(.agents))
    }
    /// Each button of the footer leads somewhere, and Today leads to the tokens.
    @Test func theGearOpensSettings() {
        var opened: [String] = [], windows = 0, quits = 0; let m = PanelPreview.busy.store.model
        let s = PanelStore(model: m, links: PanelLinks(openDashboard: { windows += 1 }, openSettings: { opened.append($0) }, quit: { quits += 1 }, close: {}))
        s.activate(.settings); s.activate(.window); s.activate(.today); #expect(opened == [""] && windows == 2 && quits == 0)
        s.activate(.quit); #expect(quits == 1 && windows == 2)
    }
    /// The button that says "Open saved chats" leads to them, and trouble with saving is said once.
    @Test func savedChatsOpenTheSavedChats() {
        var windows = 0, settings = 0; let m = PanelPreview.badSave.store.model
        let s = PanelStore(model: m, links: PanelLinks(openDashboard: { windows += 1 }, openSettings: { _ in settings += 1 }, quit: {}, close: {}))
        #expect(s.picture.alert?.issue == .backup && s.picture.alert?.button == PanelWords.openBackups); s.activate(.alert); #expect(windows == 1 && settings == 0)
    }
    /// A menu that learns more while it is open keeps the submenu somebody is in.
    @Test func anOpenSubmenuStaysTheSame() throws {
        func menu(_ projects: [String]) -> PanelMenu { let m = PanelMenu(), p = PanelMenu(); m.add("Open") {}; for x in projects { p.add(x) {} }; m.add("Projects", menu: p) {}; return m }
        let m = menu(["Looking"]), sub = try #require(m.items[1].submenu); m.become(menu(["A", "B", "C"]))
        #expect(m.items.count == 2 && m.items[1].submenu === sub && sub.items.map(\.title) == ["A", "B", "C"]); m.become(menu([])); #expect(sub.items.isEmpty)
    }
    @Test func everythingThatCanBePressedIsAStop() {
        #expect(PanelPreview.firstRun.store.stops.first == .setUp)
        // Over the footer, as it stands, and the way to the rest of them straight after it.
        let asks = PanelPreview.needsYou.store.stops; #expect(asks.firstIndex(of: .alert).map { asks[$0 + 1] == .review } == true)
        let all = PanelPreview.everything.store.stops; for x in [PanelStop.arrange, .history, .today, .storage, .backups, .awake, .vpn, .sync, .window, .more, .settings, .all(.agents)] { #expect(all.contains(x)) }
    }
    @Test func longListsFoldAndOpenAtOnce() {
        let s = PanelPreview.busy.store
        #expect(s.agents.shown(false).count == 3 && s.agents.all.count == 5)
        s.activate(.all(.agents)); #expect(s.whole == [.agents] && s.agents.shown(true).count == 5)
        s.activate(.all(.agents)); #expect(s.whole.isEmpty)
        let short = PanelPreview.short.store; #expect(short.agents.shown(false).count == 1 && short.macs.shown(false).count == 3 && short.isShort)
        s.activate(.all(.agents)); s.didClose(); #expect(s.whole.isEmpty && s.openAccount == nil)   // the next opening starts afresh
    }
    @Test func aFailedServiceShowsItsSwitchOnce() {
        #expect(PanelPreview.busy.store.switches == [.awake])
        #expect(PanelPreview.vpn.store.switches.isEmpty)                       // the alert already says so
        #expect(PanelPreview.needsYou.store.switches.isEmpty)
        let s = PanelPreview.vpn.store; s.model.fleet!.macs[0].drives[0].freeBytes = 1; #expect(s.picture.alert?.issue == .vpn && s.switches.isEmpty)
        #expect(PanelPreview.helperDown.store.switches.isEmpty && PanelPreview.helperDown.store.picture.awake.state == PanelWords.unknown)
    }
    @Test func aHiddenAccountCanStillBeOpenedDirectly() {
        let s = PanelPreview.limit.store; s.model.panel.hidden = ["usage": ["claude/b"]]; s.settle()
        #expect(!s.accounts.all.contains { $0.id == "claude/b" }); #expect(s.picture.alert == nil)
        s.choose(account: "claude/b"); #expect(s.accounts.all.first?.id == "claude/b" && s.openAccount == "claude/b")
        s.model.panel.size = .compact; s.update(); #expect(s.openAccount == "claude/b")                          // it stays through the next reading
        s.toggle(account: "claude/b"); s.model.panel.size = .comfortable; s.update(); #expect(!s.accounts.all.contains { $0.id == "claude/b" })
    }
    @Test func aNewRequestIsMarkedOnceAndAnOldOneNever() {
        let s = PanelPreview.needsYou.store; s.settle(); #expect(s.arrived == nil)
        let q = PanelPreview.busy.store; q.settle(); q.model.fleet!.needs = s.model.fleet!.needs; q.update(); #expect(q.arrived == "n")
        q.didClose(); q.settle(); #expect(q.arrived == nil)
    }
    @Test func aQuietReadWorksNothingOut() {
        let s = PanelPreview.busy.store, before = s.model.changes; s.settle(); s.update(); #expect(s.model.changes == before)
        s.model.panel.limits = .left; #expect(s.model.changes == before + 1); s.update(); #expect(s.picture.layout.left && s.accounts.all.first { $0.id == "claude/b" }?.tightest?.figure == "39%")
    }
    /// The picture in Settings can be opened and scrolled, and does nothing else.
    @Test func thePictureForSettingsIsInert() {
        let s = PanelStore(picture: PanelPreview.needsYou.store.model); s.willOpen()
        s.activate(.alert); s.activate(.awake); #expect(!s.showsItems && !s.isOpening && s.actions.busy.isEmpty)
        s.activate(.signedIn(mac: "mini", account: "claude/a")); #expect(s.openAccount == "claude/a" && s.openPlace == "mini"); let was = s.arrangement; s.activate(.arrange); #expect(s.arrangement == was)
    }
    @Test func aClosedPanelDoesNoWork() {
        let m = AppModel(socket: "/tmp/none"), s = PanelStore(model: m), before = s.picture
        m.fleet = PreviewData.fleet(needs: true); s.update()
        #expect(s.picture == before)
        s.willOpen(); #expect(s.picture != before && s.picture.phase == .ready)
    }
    @Test func onlyTheOpenAccountUsesHistory() throws {
        let s = PanelPreview.oneAccount.store
        let it = try #require(s.allowance)
        #expect(it.isLive && it.kind == .fiveHour && it.points.count > 1 && it.used == 61)
        s.didClose()
        #expect(s.allowance == nil)
        let week = try #require(PanelPreview.gap.store.allowance)
        #expect(!week.isLive && week.kind == .week && week.points.contains { $0.value == nil })
    }
    @Test func everyPreviewHasAPictureThatFits() {
        for p in PanelPreview.allCases {
            let v = p.store; #expect(v.picture.accounts.all.allSatisfy { !$0.name.isEmpty })
        }
    }
}

@Suite struct AcknowledgementsTests {
    @Test func theAppShowsEveryNotice() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "ThirdPartyNotices.md")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("<") }
        #expect(lines.count > 9 && lines.allSatisfy { Acknowledgements.text.contains($0) })
    }
    /// macOS holds the helper back until the owner allows it, so the button goes there and nothing is started.
    @Test @MainActor func aHelperThatNeedsApprovalIsNotStarted() async throws {
        let m = AppModel(socket: "/tmp/ah-none"); m.connection = .down("x"); m.askApproval = { true }
        let a = PanelActions(model: m); a.startHelper(); for _ in 0..<100 where !a.busy.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(a.stage == nil && a.problem.isEmpty && m.needsApproval)
        let p = PanelPreview.approval.store.picture; #expect(p.alert?.title == PanelWords.needsApproval && p.alert?.button == PanelWords.openLoginItems && p.alert?.fix == .startHelper)
        #expect(PanelPreview.helperDown.store.picture.alert?.button == PanelWords.startHelper)
        m.connection = .live; m.askApproval = { false }; await m.checkApproval(); #expect(m.needsApproval)          // not asked while the helper answers
    }
}
