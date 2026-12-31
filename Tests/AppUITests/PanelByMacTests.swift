import AppKit
import SwiftUI
import Testing
import HelperCore
import HelperFacts
@testable import AppUI

/// The panel by Mac and by account, its History line, and the extras that come and go.
@Suite @MainActor struct PanelByMacTests {
    private func facts(_ s: PanelStore, _ change: (inout FleetSnapshot) -> Void = { _ in }) -> PanelPicture { var f = s.model.fleet!; change(&f); return PanelFacts(f, panel: s.model.panel).picture }

    @Test func anAccountIsUnderEachMacItIsSignedInOnWithOneFigure() {
        let p = PanelPreview.busy.store.picture; #expect(p.layout.group == .mac && p.layout.middle == [.history, .macs])
        #expect(p.groups.all.map(\.id) == ["pro", "mini", "air"]); let studio = p.groups.all.flatMap(\.accounts).filter { $0.id == "claude/a" }
        #expect(studio.count == 2 && studio[0] == studio[1] && studio[0].tightest?.figure == "38%")
        #expect(p.groups.all[1].accounts.map(\.id) == ["codex/b", "claude/a", "codex/a"] && p.others.isEmpty && p.groups.all[0].accounts.map(\.id) == ["claude/a", "claude/b", "codex/a", "antigravity/a"])      // in the order of the weeks they show
        #expect(p.groups.all[0].work == PanelWords.places(["Film Cutter", "Agent Helper", "Website"]) || p.groups.all[0].work.hasSuffix(" +1")); #expect(p.groups.all[1].work == "Renders" && p.groups.all[2].work.isEmpty)
        #expect(p.groups.all.map(\.mac.steps) == [2, 1, 1] && p.groups.all[0].mac.word == Room.Answer.tight.title)
        #expect(Set(p.groups.all.flatMap(\.accounts).map(\.name)) == Set(p.accounts.all.map(\.name)))      // the same name on both sides
    }
    /// The same account under two Macs is two rows, and VoiceOver has to say which is which.
    @Test func noTwoRowsUnderTheMacsAreSpokenAlike() {
        for s in [PanelPreview.busy.store, PanelPreview.nineByMac.store, PanelPreview.trouble.store] {
            let all = s.groups.all.flatMap { g in g.accounts.map { PanelAccountRow(store: s, account: $0, mac: g.id, showsGraphs: false).spoken } }
            #expect(all.count > 2 && Set(all).count == all.count, "\(all)")
        }
    }
    @Test func aMacThatIsSilentSaysSinceWhenAndNothingElse() {
        let g = PanelPreview.offline.store.picture.groups.all[2]; #expect(g.isSilent && g.mac.seen != nil && g.mac.steps == nil && g.mac.word == Room.Answer.unknown.title && g.mac.why == g.mac.seen && g.work.isEmpty && g.agents.all.isEmpty && g.accounts.count == 1)
        #expect(PanelPreview.helperDown.store.picture.groups.all.allSatisfy { $0.words.isEmpty && $0.mac.steps == nil })      // said once, at the top
    }
    /// A Mac at its limit is a normal day: three steps, one word, and nothing at the top.
    @Test func aFullMacIsNoTrouble() {
        let s = PanelPreview.nineByMac.store, m = s.picture.groups.all.first { $0.id == "studio" }?.mac; #expect(m?.steps == 3 && m?.word == Room.Answer.no.title && s.picture.alert == nil)
        let under = facts(PanelPreview.busy.store) { $0.macs[1].drives[0].freeBytes = 14_600_000_000 }; #expect(under.alert == nil && under.groups.all[1].mac.steps == 3)     // under the owner's own minimum
        #expect(PanelPreview.disk.store.picture.alert?.issue == .space)
    }
    /// Whether another agent can start is said in words and in a shape, each its own. A Mac with room is not called idle, whatever works there, and one without a network says so beside its word.
    @Test func roomForAnotherAgentIsSaidInWordsAndInAShape() {
        typealias Space = PanelPicture.Mac.Space
        #expect(Set(Space.allCases.map(RoomMark.symbol)).count == Space.allCases.count)
        let busy = PanelPreview.busy.store.picture.groups.all, mini = busy[1]; #expect(busy.map(\.mac.space) == [.limited, .room, .room] && mini.mac.word == Room.Answer.yes.title && !mini.working.isEmpty)
        #expect(Set([Room.Answer.yes, .tight, .no, .unknown].map(\.title)).count == 4)
        let s = PanelPreview.busy.store, cut = facts(s) { $0.macs[0].network?.online = false }, silent = PanelPreview.offline.store.picture.groups.all[2].mac
        if s.model.fleet?.macs[0].network != nil { #expect(cut.groups.all[0].mac.space == .noNetwork && cut.groups.all[0].mac.word == Room.Answer.no.title && cut.groups.all[0].mac.why == ReadyReason.offline.words) }
        #expect(silent.space == .away && silent.seen != nil); #expect(facts(s) { $0.macs[1].host = nil }.groups.all[1].mac.space == .unknown)
        #expect(PanelPreview.helperDown.store.picture.groups.all.allSatisfy { $0.mac.space == nil })
    }
    /// The agents have a line of their own under each Mac and a list of their own by account, each with its Mac. An account never says who works with it.
    @Test func agentsStandApartFromTheAccounts() throws {
        let s = PanelPreview.busy.store, pro = s.picture.groups.all[0]; #expect(pro.working.count == s.picture.agents.all.count { $0.id.hasPrefix("pro/") } && !pro.working.isEmpty)
        s.model.panel.sections.removeAll { $0 == .agents }; s.settle(); #expect(s.picture.groups.all.allSatisfy { $0.working.isEmpty && $0.work.isEmpty })
        let a = PanelPreview.byAccount.store; #expect(a.picture.layout.middle == [.history, .usage, .agents, .macs] && a.stops.contains { if case .mac = $0 { true } else { false } } && a.picture.macs.all.allSatisfy { $0.space != nil } && !a.picture.agents.all.isEmpty && a.picture.agents.all.allSatisfy { !$0.mac.isEmpty })
        #expect(a.stops.contains { if case .agent = $0 { true } else { false } }); let names = Set(a.picture.agents.all.map(\.name)).subtracting(a.accounts.all.map(\.name)); #expect(!names.isEmpty)
        for x in a.accounts.all { let said = PanelAccountRow(store: a, account: x, showsGraphs: true).spoken; #expect(!names.contains { said.contains($0) }) }
    }
    /// The line under a Mac, what VoiceOver says of it and the rows of the opened Mac name the same agents, whatever the owner lets the panel show.
    @Test func theAgentsLineKeepsToWhatThePanelShows() throws {
        let s = PanelPreview.busy.store, fleet = try #require(s.model.fleet)
        func pro(_ change: (inout CataloguePanel) -> Void) -> PanelPicture.MacGroup { var p = s.model.panel; change(&p); return PanelFacts(fleet, panel: p).picture.groups.all[0] }
        let all = pro { _ in }; #expect(Set(all.working.compactMap(\.provider)) == [.claude, .codex])
        let hidden = pro { $0.hidden["agents"] = ["claude"] }; #expect(!hidden.working.isEmpty && hidden.working.allSatisfy { $0.provider == .codex } && hidden.working == hidden.agents.all)
        #expect(hidden.work == PanelWords.places(["Film Cutter"]))
        let calm = pro { $0.onlyWhenNeeded = [.agents] }; #expect(calm.working.isEmpty && calm.work.isEmpty && calm.agents.all.isEmpty)
        let cut = pro { $0.rows["agents"] = 1 }; #expect(cut.working == all.working && cut.work == all.work)      // a shorter list still says how many more there are
    }
    /// An agent and an account can have the same icon, so a folded Mac has them on two lines, and one name of an agent has the room it needs, also when many others work there.
    @Test func agentsAndAccountsOfAFoldedMacStandOnTwoLines() throws {
        let s = PanelPreview.nineByMac.store, g = try #require(s.groups.all.first { s.isFolded($0) && !$0.working.isEmpty && !$0.accounts.isEmpty }), one = try #require(g.working.first), room = PanelStore.width - 2 * PanelLook.inset
        func tall(_ agents: [PanelPicture.Agent], _ accounts: [PanelPicture.Account]) -> CGFloat { NSHostingView(rootView: PanelMacRow(store: s, mac: g.mac, agents: agents, isOpen: false, accounts: accounts).frame(width: room)).fittingSize.height }
        #expect(tall(g.working, g.accounts) > tall(g.working, []) + 10 && tall([], g.accounts) == tall(g.working, []))
        for n in [1, 2, 10, 11, 40] {
            let all = (0..<n).map { i in var a = one; if i > 0 { a.name = "Task \(i)" }; return a }
            let needs = NSHostingView(rootView: MacAgents(agents: all).names(all, 1).font(ChartType.small).lineLimit(1)).fittingSize.width; #expect(needs > 80 && needs < room - 60, "\(n) agents need \(needs)")
        }
    }
    /// Beside "Unavailable" a long name of a Mac goes on to another line, and to a third, instead of being cut.
    @Test func aLongNameOfAMacIsWhole() throws {
        // Not this Mac, so nothing but its name can make it taller.
        let s = PanelPreview.longNames.store, m = try #require(s.picture.groups.all.first { $0.mac.title.hasPrefix("Studio render") && !$0.mac.isMine }?.mac), room = PanelStore.width - 2 * PanelLook.inset
        func tall(_ title: String) -> CGFloat { var m = m; m.title = title; return NSHostingView(rootView: PanelMacRow(store: s, mac: m, isOpen: false).frame(width: room)).fittingSize.height }
        let one = tall("Studio render"), two = tall(m.title), three = tall(m.title + " behind the green door")
        #expect(two > one + 10 && three > two + 10, "\(one), \(two), \(three)")
    }
    /// The time of the last check is said by a live reading, not by an old one, and is no part of the picture: no row changes for it.
    @Test func aCheckIsSaidAndChangesNoRow() throws {
        let s = PanelPreview.byAccount.store, was = try #require(s.model.fleet), i = try #require(was.accounts.firstIndex { $0.limits.state == .live && $0.limits.value?.isEmpty == false && $0.limits.at != nil })
        var fleet = was; let now = Date(), id = was.accounts[i].id
        fleet.accounts[i].limits.at = now.addingTimeInterval(-7200); let first = PanelFacts(fleet, now: now)
        fleet.accounts[i].limits.at = now.addingTimeInterval(-60); let next = PanelFacts(fleet, now: now)
        #expect(first.checked(id) == DashWords.checked(PanelWords.when(now.addingTimeInterval(-7200), now: now)) && next.checked(id) != first.checked(id))
        /// The line of a limit ends at the newest reading and moves by itself. Nothing else in a row may.
        func rows(_ f: PanelFacts) -> [PanelPicture.Account] { f.accounts.map { var a = $0; for i in a.meters.indices { a.meters[i].allowance = nil }; a.tightest?.allowance = nil; a.shown?.allowance = nil; a.pressing?.allowance = nil; return a } }
        #expect(rows(next) == rows(first))
        #expect(PanelFacts(fleet, down: true, now: now).checked(id) == nil); fleet.accounts[i].limits.at = nil; #expect(PanelFacts(fleet, now: now).checked(id) == nil)
    }
    /// A limit the last answer left out keeps its own older time. Then no one time is right for all of them, and that limit says its own on its card.
    @Test func aCheckIsNotSaidOfALimitThatWasNotInIt() throws {
        let d = DashPreview.accounts.store, now = d.clock(); var fleet = try #require(d.model.fleet)
        let i = try #require(fleet.accounts.firstIndex { $0.limits.state == .live && ($0.limits.value?.count ?? 0) > 1 && $0.limits.at != nil }), id = fleet.accounts[i].id, kept = try #require(fleet.accounts[i].limits.value?.first?.id)
        #expect(PanelFacts(fleet, now: now).checked(id) != nil)
        fleet.accounts[i].limits.value![0].readAt = now.addingTimeInterval(-7200); #expect(PanelFacts(fleet, now: now).checked(id) == nil)
        d.model.fleet = fleet; d.show(account: id); d.draw()
        let at = now.addingTimeInterval(-7200), time = PanelWords.lastRead(PanelWords.when(at, now: now)); #expect(d.accounts.chosen?.id == id && d.accounts.limits.count > 1)
        for l in d.accounts.limits {
            let isKept = l.id == kept, card = PanelWords.join([l.words, l.under(l.words)])
            #expect(l.under(nil).contains(time) == isKept && l.under("40% goes unused").contains(time) == isKept, "\(l.under(nil))")
            #expect(card.components(separatedBy: PanelWords.clock(at)).count == (isKept ? 2 : 1), "once on its own card, and on no other: \(card)")
        }
    }
    /// The Mac an agent works on is whole while the row has the room, at the narrow width too. Only a long one gives way, and only as far as it must.
    @Test func theMacOfAnAgentIsWholeWhileThereIsRoom() throws {
        var a = try #require(PanelPreview.byAccount.store.picture.agents.all.first { $0.name == "Website" }); a.mac = "Pro"; a.word = PanelWords.quiet("22 min")
        #expect(PanelAgentRow.macWidth(a, in: 320) == ChartType.width("Pro") && PanelAgentRow.macWidth(a, in: PanelStore.width) == ChartType.width("Pro"))
        a.mac = "Studio render machine in the cupboard"; let narrow = PanelAgentRow.macWidth(a, in: 320), usual = PanelAgentRow.macWidth(a, in: PanelStore.width); #expect(narrow >= 64 && usual > narrow && usual < ChartType.width(a.mac))
        // In the row as it is drawn: the agent's name keeps its one line beside a Mac with a long name.
        let s = PanelPreview.byAccount.store; func tall(_ mac: String) -> CGFloat { var b = a; b.mac = mac; return NSHostingView(rootView: PanelAgentRow(store: s, agent: b).frame(width: PanelStore.width - 2 * PanelLook.inset)).fittingSize.height }
        for (name, word) in [("Renders", "6 min"), ("Website", PanelWords.quiet("22 min")), ("Film Cutter", "24 min"), ("Agent Helper", "1 hr 12 min")] { a.name = name; a.word = word; #expect(tall(a.mac) == tall("Pro"), "\(name)") }
        a.name = String(repeating: "Long name ", count: 5); #expect(PanelAgentRow.macWidth(a, in: 320) == 64)
    }
    /// The one the person sits at is named once, and never where there is only one.
    @Test func onlyThisMacIsCalledSo() {
        #expect(PanelPreview.busy.store.picture.groups.all.map(\.mac.isMine) == [true, false, false] && PanelPreview.nineByMac.store.picture.groups.all.count(where: \.mac.isMine) == 1); #expect(PanelPreview.oneMac.store.picture.macs.all.allSatisfy { !$0.isMine })
        let m = PanelMenus.mac(PanelPreview.busy.store, "mini"); #expect(m.items.first?.title == PanelWords.rename)
    }
    /// Signed in nowhere is worth a line only when there is something to do about it. Nothing is lost by account.
    @Test func anAccountOnNoMacIsNamedOnlyWhenItMatters() {
        let s = PanelPreview.busy.store
        let quiet = facts(s) { $0.accounts[3].signedInOn = [] }; #expect(quiet.others.isEmpty && quiet.accounts.all.contains { $0.id == "codex/a" })
        let near = facts(s) { $0.accounts[1].signedInOn = [] }; #expect(near.others.isEmpty)
        s.model.panel.hidden = ["macs": ["pro"]]; #expect(facts(s).groups.all.map(\.id) == ["mini", "air"] && facts(s).others.isEmpty)     // on a Mac that is not shown
    }
    @Test func aLostSignInIsSaidUnderItsMac() { let p = PanelPreview.trouble.store.picture; #expect(p.groups.all.map { $0.signIns.map(\.text) } == [[], [], ["Sign in to Claude again"]]) }
    /// It is a way there and not only a sentence: a stop of its own in both views, the same item in the menu of its Mac, and nothing of any other Mac.
    @Test func aLostSignInCanBePressed() throws {
        let s = PanelPreview.trouble.store, all = s.picture.signIns, one = try #require(all.first); #expect(all.count == 1 && one.provider == .claude && one.text.contains("Air"))
        #expect(s.stops.contains(one.stop) && s.stops.firstIndex(of: one.stop)! > s.stops.firstIndex(of: .mac(one.mac))!)
        for g in s.groups.all { #expect(PanelMenus.mac(s, g.id).items.contains { $0.title == PanelWords.signInAgainHere("Claude") } == (g.id == one.mac)) }
        s.model.panel.group = .account; s.settle(); #expect(!s.isByMac && s.stops.contains(one.stop) && Set(s.stops).count == s.stops.count)
        // That Mac is away, so no terminal can reach it: its page comes instead.
        var opened = 0; let t = PanelStore(model: s.model, links: .init(openDashboard: { opened += 1 }, openSettings: { _ in }, quit: {}, close: {})); t.settle(); t.activate(one.stop); #expect(opened == 1)
    }
    @Test func oneMacIsByAccountWithNoChoice() {
        let p = PanelPreview.oneMac.store; #expect(p.picture.layout.group == .account && !p.picture.layout.isChoice && !p.stops.contains(.arrange) && p.accounts.all.first?.marks.isEmpty == true)
        p.model.panel.group = .mac; p.settle(); #expect(p.picture.layout.group == .account)
        #expect(PanelPreview.firstRun.store.picture.phase == .noAccounts)
    }
    @Test func theArrowsChooseTheArrangementAndOpenAMac() {
        let s = PanelPreview.busy.store; s.press(.down); #expect(s.cursor == .arrange)
        s.press(.left); #expect(s.arrangement == .account && s.model.panel.group == .account && s.cursor == .arrange); s.press(.right); #expect(s.arrangement == .mac)
        s.press(.down); #expect(s.cursor == .mac("pro")); s.press(.right); #expect(s.openMac == "pro" && s.stops.contains(.showMac("pro")) && s.stops.contains(.agent("pro/a")))
        let seen = s.stops; #expect(Set(seen).count == seen.count)
        s.press(.left); #expect(s.openMac == nil && !s.stops.contains(.showMac("pro")))
        s.press(.down); s.press(.right); #expect(s.isOpen(account: "claude/a", under: "pro") && s.openStop == .signedIn(mac: "pro", account: "claude/a"))
    }
    /// The same account under another Mac stays shut, and the one that is open goes on being open when the arrangement changes.
    @Test func oneRowOpensAtATime() {
        let s = PanelPreview.busy.store; s.activate(.signedIn(mac: "mini", account: "claude/a")); #expect(s.isOpen(account: "claude/a", under: "mini") && !s.isOpen(account: "claude/a", under: "pro"))
        s.activate(.signedIn(mac: "pro", account: "claude/a")); #expect(s.isOpen(account: "claude/a", under: "pro"))
        s.arrangement = .account; #expect(s.isOpen(account: "claude/a")); s.arrangement = .mac; #expect(s.isOpen(account: "claude/a", under: "pro"))
        s.model.fleet!.accounts[0].signedInOn = ["mini"]; s.update(); #expect(s.isOpen(account: "claude/a", under: "mini"))     // it was signed out there
    }
    @Test func aMacPastTheFoldIsOpenedForItsAccount() {
        let s = PanelPreview.busy.store; s.model.panel.rows["macs"] = 1; s.settle(); #expect(s.groups.shown(false).count == 1 && s.stops.contains(.all(.macs)))
        s.choose(account: "claude/c"); #expect(s.whole == [.macs] && s.openPlace == "air")
    }
    /// Under a Mac, the terminal opens on that Mac, whatever was picked elsewhere.
    @Test func theTerminalOpensOnTheMacTheRowIsUnder() {
        let o = OpenAccountStore(defaults: UserDefaults(suiteName: "under-\(UUID().uuidString)")!); o.remember("claude/a", OpenChoice(mac: "pro", project: "/x", carryOn: true))
        #expect(o.usual("claude/a", on: ["pro", "mini"], under: "mini") == OpenChoice(mac: "mini")); #expect(o.usual("claude/a", on: ["pro", "mini"], under: "pro").project == "/x"); #expect(o.usual("claude/a", on: ["pro", "mini"], under: nil).mac == "pro")
    }
    /// Two makers, one person: the names are the same, so under a Mac the product stands with them. Nothing is added to the others.
    @Test func namesakesAreToldApart() {
        let a = PanelPreview.busy.store.picture.accounts.all, same = a.filter(\.isNamesake)
        #expect(Set(same.map(\.name)) == ["Sam Taylor"] && Set(same.map(\.product)) == ["Claude Pro", "Codex Plus"] && a.count > same.count)
    }
    /// A label, else the shortest name that tells it apart. Never an address, and never two alike.
    @Test func anAccountIsCalledByTheShortestNameThatTellsItApart() {
        func names(_ all: [String], _ p: Provider = .claude) -> [String] { let a = all.enumerated().map { AccountUsage(id: "\(p.rawValue)/\($0.offset)", provider: p, displayName: $0.element, limits: .unknown("", source: "test")) }, n = AccountNames.short(a); return a.map { n[$0.id] ?? "" } }
        #expect(names(["sam@example.com"], .codex) == ["Codex"] && names(["Work"], .codex) == ["Work"])
        #expect(names(["sam.home@example.com", "sam.work@example.com", "Studio"]) == ["Home", "Work", "Studio"])
        #expect(names(["sam@home.com", "sam@studio.com"]) == ["Home", "Studio"])
        #expect(names(["sam.taylor@example.com", "sam.taylor.long@example.com"]) == ["Sam Taylor", "Long"])
        #expect(names(["sam@example.com (Team)", "sam@example.com (Plus)"]) == ["Sam Team", "Sam Plus"])
        let hard = names(["Work", "sam.work@example.com", "work@example.com", "sam@example.com 2"]); #expect(Set(hard).count == 4 && !hard.contains { $0.contains("@") })
    }
    @Test func aNameOfItsOwnHasNoMarks() {
        let p = PanelPreview.trouble.store.picture, s = PanelPreview.needsYou.store.picture
        #expect(p.agents.all.allSatisfy { !($0.name + $0.mac).contains("“") } && p.accounts.all.allSatisfy { !$0.name.contains("@") } && s.alert?.title == PanelWords.needsYou("Codex", "Pro"))
        #expect(p.alert?.title == "VPN failed on “Pro”" && s.alert?.lines.first?.hasPrefix("“") == true)      // inside our sentence, and words somebody else wrote
    }

    // MARK: History

    private func line(_ s: PanelStore, _ change: (inout FleetSnapshot) -> Void) -> PanelPicture.History { var f = s.model.fleet!; change(&f); return PanelFacts(f).history(s.model.today) }
    @Test func theHistoryLineSaysHowManyAndWhenOrWhatIsWrong() throws {
        let s = PanelPreview.busy.store, h = try #require(s.picture.history); #expect(h.chats == "18 chats today" && h.line == "18 chats today · 4 working" && h.trouble == nil && h.saved.hasPrefix("Saved ") && h.level == .calm && !h.isOff)
        let off = try #require(PanelPreview.notSaved.store.picture.history); #expect(off.isOff && off.saved == "Not saved" && off.trouble == nil)     // the owner chose it, so it is not spoken of
        #expect(line(s) { $0.macs[1].backup!.message = BackupStatus.stoppedWords }.saved == "Saved on 1 of 2 Macs")
        let old = Date().addingTimeInterval(-3 * 86400); #expect(line(s) { $0.macs[1].backup!.lastFinished = old }.saved == "Saved " + PanelWords.when(old, now: Date()))     // the oldest, not the best
        let bad = line(s) { $0.macs[1].backup!.sources[0].saved -= 12 ; $0.macs[1].backup!.health = .problem }; #expect(bad.saved == "12 chats not saved on mini" && bad.level == .fast)
        #expect(line(s) { $0.macs[0].backup = nil; $0.macs[1].backup = nil }.saved == PanelWords.savedUnknown)
        #expect(line(s) { $0.macs[0].backup!.lastFinished = nil }.saved == PanelWords.notSavedYet)
        let waits = line(s) { $0.macs[0].backup!.health = .warning; $0.macs[0].backup!.message = "Waiting for the drive." }; #expect(waits.level == .fast && waits.detail == "Pro · Waiting for the drive.")
    }
    /// Saving off because the first set-up was left says so; any save under way, first or later, is "Saving now".
    @Test func aLeftSetUpAndAFirstSaveSayWhatTheyAre() throws {
        let s = PanelPreview.busy.store
        func facts(left: Bool = false, _ change: (inout FleetSnapshot) -> Void) -> PanelPicture.History { var f = s.model.fleet!; change(&f); var p = PanelFacts(f); p.setupLeft = left; return p.history(s.model.today) }
        let stopped: (inout FleetSnapshot) -> Void = { f in for i in f.macs.indices { f.macs[i].backup?.message = BackupStatus.stoppedWords } }
        let left = facts(left: true, stopped); #expect(left.saved == ChatWords.offSetupLeft && left.isSetupLeft && left.isOff && left.detail == SettingsWords.resumeDetail)
        let off = facts(stopped); #expect(off.saved == PanelWords.notSaved && !off.isSetupLeft)
        let n = s.model.fleet!.macs.reduce(0) { $0 + ($1.backup?.sources.reduce(0) { $0 + $1.saved } ?? 0) }; #expect(n > 0)
        let first = facts { f in for i in f.macs.indices { f.macs[i].backup?.running = true; f.macs[i].backup?.lastFinished = nil } }
        // Nothing tells a first save from a later one, so both say Saving now.
        #expect(first.saved == PanelWords.savingNow)
        #expect(facts { $0.macs[0].backup?.running = true }.saved == PanelWords.savingNow)
    }
    @Test func aCountIsOnlyWhatWasCounted() {
        #expect(PanelWords.chatsToday(0, all: false) == nil && PanelWords.chatsToday(0, all: true) == "No chats today" && PanelWords.chatsToday(1, all: true) == "1 chat today" && PanelWords.chatsToday(4, all: false) == "At least 4 chats today")
        let s = PanelPreview.busy.store; s.model.today!.coverage.macs[1].state = .lastKnown; #expect(line(s) { _ in }.chats == "At least 18 chats today"); s.model.today = nil; #expect(line(s) { _ in }.chats == nil)
    }

    // MARK: Extras

    @Test func extrasAreThereWhileTheyAreOn() {
        #expect(PanelPreview.offline.store.switches.isEmpty)                         // it follows the agents by itself, which is not news
        #expect(PanelPreview.busy.store.switches == [.awake] && PanelPreview.extras.store.switches == [.awake, .vpn])
        let s = PanelPreview.offline.store; s.model.panel.sections.append(.sync); s.settle(); #expect(s.switches == [.sync])
        #expect(PanelMenus.more(PanelPreview.offline.store).items.contains { $0.title == PanelWords.keepAwake && $0.submenu != nil })
    }
}
