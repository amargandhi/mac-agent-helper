import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What was wrong in the menu bar panel and must not come back: a bar and a figure that disagree, a menu item that does nothing, a list too long for the screen, the same trouble said twice.
@MainActor @Suite(.serialized) struct PanelMendTests {
    // MARK: Menus

    /// What can be picked and yet does nothing.
    private func dead(_ m: NSMenu, _ path: String = "") -> [String] {
        m.items.flatMap { i -> [String] in
            guard i.isEnabled, !i.isSeparatorItem, !i.isSectionHeader else { return [] }
            if let sub = i.submenu { return sub.items.isEmpty ? [path + i.title] : dead(sub, path + i.title + " > ") }
            return i.title.isEmpty || i.action == nil || i.target?.responds(to: i.action!) != true ? [path + i.title] : []
        }
    }
    @Test(arguments: PanelPreview.allCases) func everyItemOfEveryMenuDoesSomething(_ p: PanelPreview) {
        let s = p.store
        var all: [(String, NSMenu)] = [("more", PanelMenus.more(s)), ("eye", PanelMenus.awake(s)), ("vpn", PanelMenus.vpn(s)), ("sync", PanelMenus.sync(s)), ("graph", PanelMenus.graph(s)), ("used", PanelMenus.column(s))]
        for g in s.groups.all { all.append(("mac " + g.id, PanelMenus.mac(s, g.id))) }
        for (name, m) in all { #expect(dead(m).isEmpty, "\(p.rawValue): \(name): \(dead(m))"); #expect(!m.items.isEmpty, "\(p.rawValue): \(name) is empty") }
    }
    @Test func theGearOpensSettings() {
        for p in PanelPreview.allCases { var opened = 0; let s = PanelStore(model: p.store.model, links: .init(openDashboard: {}, openSettings: { _ in opened += 1 }, quit: {}, close: {})); s.activate(.settings); #expect(opened == 1, "\(p.rawValue)") }
    }

    // MARK: One rule for bar and figure

    @Test func theGraphIsNamedByWhatItShows() throws {
        let used = try #require(PanelPreview.graph.store.picture.graph), left = try #require(PanelPreview.graphLeft.store.picture.graph)
        #expect(used.title == "Week used" && left.title == "Week left")
        // Two of one name carry the maker, and nobody else does.
        let twice = Dictionary(grouping: used.bars, by: \.name).filter { $0.value.count > 1 }; #expect(!twice.isEmpty)
        #expect(used.bars.allSatisfy { ($0.maker != nil) == (twice[$0.name] != nil) } && Set(twice.values.flatMap { $0 }.map(\.maker)).count > 1)
    }
    @Test func oneLimitHasOneName() throws {
        for p in [PanelPreview.openAccount, .byAccount, .usedUp] { for a in p.store.accounts.all { for m in a.meters { #expect(m.name == m.short || m.short.isEmpty && m.name == m.title) } } }
    }
    @Test func anAccountWithoutAFigureSaysWhereToLook() throws {
        let s = PanelPreview.byAccount.store, a = try #require(s.accounts.all.first { $0.provider == .antigravity }); #expect(a.tightest?.used == nil && a.note == "View limit in Antigravity")
        #expect(s.accounts.all.filter { $0.tightest?.used != nil }.allSatisfy { $0.note == nil })
        #expect(PanelPreview.helperDown.store.accounts.all.allSatisfy { $0.note == nil })      // the card at the top says why
    }

    // MARK: Round three

    /// One part that wants more than the panel has pushes every row aside, as the button of the card for approval did. The other languages are asked of the app itself, which takes its language at its start.
    @Test func noStateIsWiderThanThePanel() { for x in AppRoots.widths { #expect(x.wants <= x.has + 0.5, "\(x.name) wants \(x.wants) of \(x.has)") } }
    @Test(arguments: ["zh-Hans", "ja"]) func norInAnotherLanguage(_ code: String) throws {
        let app = try #require(sequence(first: Bundle.module.bundleURL) { $0.pathComponents.count > 1 ? $0.deletingLastPathComponent() : nil }.map { $0.appending(path: "AgentHelperApp") }.first { FileManager.default.isExecutableFile(atPath: $0.path) && !$0.hasDirectoryPath })
        let box = FileManager.default.temporaryDirectory.appending(path: "widths-" + UUID().uuidString); try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: box) }
        let p = Process(), out = Pipe(); p.executableURL = app; p.arguments = ["--render", box.path, "--widths"]; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        p.environment = ProcessInfo.processInfo.environment.merging(["AGENTHELPER_LANGUAGE": code, "AGENTHELPER_HOME": box.path]) { $1 }
        try p.run(); let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit(); #expect(p.terminationStatus == 0 && said.contains("fit"), "\(said)")
    }
    /// The words that lead to the app with the figure are a stop of their own, after the account they belong to, and no dash stands beside them.
    @Test func theWayToTheOtherAppIsAStop() throws {
        let s = PanelPreview.byAccount.store, a = try #require(s.accounts.all.first { $0.provider == .antigravity }), i = try #require(s.stops.firstIndex(of: .account(a.id)))
        #expect(a.app == "antigravity" && s.stops[i + 1] == .inApp(a.id, mac: nil) && s.stops.filter { if case .inApp = $0 { true } else { false } }.count == 1)
        let m = PanelPreview.busy.store, g = try #require(m.groups.all.first { $0.accounts.contains { $0.id == a.id } }), j = try #require(m.stops.firstIndex(of: .signedIn(mac: g.id, account: a.id))); #expect(m.stops[j + 1] == .inApp(a.id, mac: g.id))
        // Without that app here it is only said that nobody knows.
        var f = PanelFacts(s.model.fleet!, panel: s.model.panel); f.hasAntigravity = false; let b = try #require(f.picture.accounts.all.first { $0.id == a.id }); #expect(b.app == nil && b.note == PanelWords.limitsUnknown)
    }
    @Test func usedOrLeftIsChosenAtTheHeadOfTheFigures() throws {
        let s = PanelPreview.byAccount.store; #expect(s.stops.contains(.column) && s.column == GraphWords.column(.week, isLeft: false))
        let i = try #require(PanelMenus.column(s).items.first { $0.title == PanelWords.leftColumn }); _ = (i.target as? NSObject)?.perform(try #require(i.action))
        #expect(s.model.panel.limits == .left && s.column == GraphWords.column(.week, isLeft: true) && s.accounts.all.first { $0.id == "claude/b" }?.shown?.figure == "52%")
    }
    /// One column, one kind of figure: the week of every account, until one has none or the person wants the limit that runs out first.
    @Test func everyRowIsAboutTheSameLimit() throws {
        let s = PanelPreview.byAccount.store, read = s.accounts.all.filter { $0.shown?.used != nil }
        #expect(s.picture.list == .week && read.count == 5 && read.allSatisfy { $0.shown?.id == "week" && $0.pressing == nil } && s.accounts.all.first { $0.id == "claude/b" }?.shown?.figure == "48%")
        func press(_ l: PanelChart.List) throws { let i = try #require(PanelMenus.column(s).items.first { $0.title == GraphWords.list(l) }); _ = (i.target as? NSObject)?.perform(try #require(i.action)) }
        try press(.first); #expect(s.column == PanelWords.usedColumn && s.accounts.all.first { $0.id == "claude/b" }?.shown?.figure == "61%" && PanelMenus.column(s).items.first { $0.title == GraphWords.list(.first) }?.state == .on)
        try press(.hours); #expect(s.column == GraphWords.column(.hours, isLeft: false) && s.accounts.all.first { $0.id == "codex/b" }.map { $0.isOther && $0.shown?.id == "week" && $0.shown?.used != nil } == true); try press(.week); #expect(s.model.panel.chart?.kind == .off && s.model.panel.chart?.list == .week)
        // Where the graph is the list, both change together.
        let g = PanelPreview.graph.store; g.choose(list: .hours); #expect(g.limitList?.chart.kind == .hours && g.listLimit == .hours); g.choose(list: .first); #expect(g.limitList == nil && g.graph == nil && g.listLimit == .first)
        // One without a week, and nothing chosen: then each says its own.
        var week = CataloguePanel(); week.list = .week
        var f = try #require(s.model.fleet); let i = try #require(f.accounts.firstIndex { $0.id == "claude/b" }); f.accounts[i].limits.value?.removeAll { $0.id == "week" }; #expect(PanelFacts(f).shownLimit == .first && PanelFacts(f, panel: week).shownLimit == .week)
    }
    /// A 5-hour limit that stops the account is said beside its week, and not twice.
    @Test func aLimitThatIsNearlyGoneStaysInSight() throws {
        let a = try #require(PanelPreview.usedUp.store.accounts.all.first { $0.id == "claude/a" }); #expect(a.shown?.id == "week" && a.shown?.figure == "71%" && a.pressing?.id == "5h" && a.pressing?.used == 100)
        #expect(PanelPreview.trouble.store.accounts.all.first { $0.id == "codex/a" }?.pressing == nil)      // its week is all used: nothing else counts then
    }
    /// Two clicks 0.7 s apart are two, however late a busy Mac hands them over. The second half of a double-click is not a click of its own.
    @Test func clicksAreToldApartByWhenTheyWereMade() {
        var p = NameLabel.Presses(); #expect(!p.isSecond(at: 100, within: 0.5) && !p.isSecond(at: 100.7, within: 0.5) && !p.isSecond(at: 101.4, within: 0.5))
        #expect(p.isSecond(at: 101.6, within: 0.5) && !p.isSecond(at: 101.8, within: 0.5))      // a third quick one starts anew
    }
    /// The eye that was shut here stays, and one press takes back what shut it. Closing the panel takes it away.
    @Test func theShutEyeStaysUntilThePanelCloses() {
        let s = PanelPreview.oneMac.store; #expect(!s.switches.contains(.awake) && s.reopensEye == nil)
        s.settle(); s.shutsEye(change: "ch_1", isTimer: false); #expect(s.switches.contains(.awake) && s.reopensEye == ["action": "undo", "id": "ch_1"])
        s.shutsEye(change: nil, isTimer: true); #expect(s.reopensEye == ["action": "start", "preset": true])
        s.shutsEye(change: nil, isTimer: false); #expect(s.reopensEye == nil && s.switches.contains(.awake)); s.didClose(); #expect(!s.switches.contains(.awake))
    }
    /// One account, one colour: its bar in the list, its bar in the graph of limits and its line in the graph of tokens.
    @Test func anAccountHasOneColourInThePanel() throws {
        let s = PanelPreview.graphAccounts.store, hues = Dictionary(uniqueKeysWithValues: s.picture.accounts.all.compactMap { a in a.meters.first.map { (a.id, $0.hue) } }), lines = try #require(s.picture.graph?.total?.lines.filter { hues[$0.id] != nil })
        #expect(lines.count >= 3 && lines.allSatisfy { l in hues[l.id].map { l.colour.resolve(in: .init()) == $0.solid.resolve(in: .init()) } == true } && Set(hues.values).count == hues.count)
        let g = PanelPreview.graphByMac.store; #expect(try #require(g.picture.graph).bars.allSatisfy { $0.hue == hues[$0.id] })
    }

    // MARK: Round five

    /// The graph of one limit by account is the list: choosing it puts the highest first, and those without that limit show the one they have, after the others.
    @Test func choosingTheGraphSortsTheList() throws {
        let s = PanelPreview.byAccount.store, before = s.accounts.all.map(\.id); s.choose(chart: .init(.week))
        let used = s.accounts.all.map { $0.shown?.used ?? -1 }; #expect(used == used.sorted(by: >) && s.accounts.all.map(\.id) != before && Set(s.accounts.all.map(\.id)) == Set(before) && s.stops.filter { if case .account = $0 { true } else { false } } == s.accounts.all.map { .account($0.id) })
        let order = s.accounts.all.map(\.id)
        s.choose(limits: .left)
        let left = s.accounts.all.compactMap { $0.shown?.used.map { 100 - $0 } }
        #expect(s.accounts.all.map(\.id) == order && left == left.sorted() && s.accounts.all.last?.shown?.used == nil)
        s.choose(limits: .used); s.choose(chart: .init(.hours)); let own = s.accounts.all.filter { !$0.isOther && $0.shown?.used != nil }
        #expect(own.count == 2 && s.accounts.all.prefix(2).map(\.id) == own.map(\.id) && s.listLimit == .hours && s.accounts.all.filter(\.isOther).allSatisfy { $0.shown?.id == "week" && $0.shown?.used != nil })
        s.choose(chart: .init(.off)); #expect(s.accounts.all.map(\.id) == before)
        let m = PanelPreview.busy.store, was = m.picture.accounts.all.map(\.id); m.choose(chart: .init(.week)); #expect(m.graph != nil && m.picture.accounts.all.map(\.id) == was)      // by Mac the graph stands above the list
    }
    /// Which limit keeps an account from work, whatever the list is about, and of two the one that lasts longer.
    @Test func whatHasStoppedAnAccountIsKnown() throws {
        let a = try #require(PanelPreview.usedUp.store.accounts.all.first { $0.id == "claude/a" }); #expect(a.stop?.id == "5h" && a.stop?.until != nil && a.shown?.id == "week")
        #expect(PanelPreview.byAccount.store.accounts.all.allSatisfy { $0.stop == nil })
        var f = try #require(PanelPreview.usedUp.store.model.fleet); let i = try #require(f.accounts.firstIndex { $0.id == "claude/a" }), w = try #require(f.accounts[i].limits.value?.firstIndex { $0.id == "week" }); f.accounts[i].limits.value?[w].usedPercent = 100
        #expect(PanelFacts(f).accounts.first { $0.id == "claude/a" }?.stop?.id == "week")
    }
    /// A Mac is all used only when none of its accounts can be used, and then the first to come back counts.
    @Test func aMacWithNothingLeftSaysSo() throws {
        let all = PanelPreview.nineByMac.store.groups.all, some = try #require(all.first { $0.id == "studio" }); #expect(some.stop == nil && some.accounts.contains { $0.stop != nil })
        var g = try #require(all.first { $0.id == "loft" }); #expect(g.accounts.count == 2 && g.stop?.id == "5h"); g.accounts = []; #expect(g.stop == nil)
    }
    /// The height of a place that opens is one number, and all that is under it goes by that.
    @Test func theCardTheRowsAndTheFooterMoveTogether() async throws {
        let s = PanelPreview.byAccount.store, host = NSHostingView(rootView: PanelRoot(store: s)); host.sizingOptions = [.intrinsicContentSize]; s.settle()
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: s.width, height: host.intrinsicContentSize.height), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = host; w.orderFrontRegardless(); defer { w.close() }
        try await Task.sleep(for: .milliseconds(400)); let small = host.intrinsicContentSize.height; s.toggle(account: "claude/b"); #expect(s.isUnfolding || Motion.isStill)
        // While the main thread has far too much to do, as on a full Mac. Eleven turns are 0.7 s; other tests that run beside this one take time, but not its turns.
        for _ in 0..<11 { let busy = ContinuousClock.now + .milliseconds(60); while ContinuousClock.now < busy {}; try await Task.sleep(for: .milliseconds(2)); w.setContentSize(.init(width: s.width, height: host.intrinsicContentSize.height)) }
        func button() throws -> [UInt8] {
            let at = try #require(s.spots["account dots"]), r = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: r); let k = CGFloat(r.pixelsWide) / host.bounds.width
            var out: [UInt8] = []; let y = Int(at.midY * k)
            for x in Int(at.minX) - 90 ..< Int(at.maxX) { let c = r.colorAt(x: Int(CGFloat(x) * k), y: y)?.usingColorSpace(.deviceRGB); out.append(UInt8((c?.brightnessComponent ?? 0) * 255)) }
            return out
        }
        let then = try button(); #expect(host.intrinsicContentSize.height > small + 100 && Set(then).count > 3, "the button is there 0.7 s after a click")
        try await Task.sleep(for: .milliseconds(1200)); for _ in 0..<600 where s.isUnfolding { try await Task.sleep(for: .milliseconds(50)) }; #expect(!s.isUnfolding); let last = try button(); #expect(zip(then, last).allSatisfy { abs(Int($0) - Int($1)) < 40 })
    }
    /// Just after midnight the name of today does not lie over yesterday's.
    @Test func theDaysUnderTheGraphNeverTouch() throws {
        let c = Calendar.current, day = c.startOfDay(for: Date(timeIntervalSince1970: 1_798_000_000))
        for n in [2, 7, 8, 30] { let dates = try (0..<n).map { try #require(c.date(byAdding: .day, value: $0 - n + 1, to: day)) }, x = GraphWords.slots(dates, hourly: false).map(\.x); #expect(x.count >= 2 && x.allSatisfy { $0 > 0 && $0 < 1 } && zip(x, x.dropFirst()).allSatisfy { $1 - $0 >= 0.0999 }, "\(n)") }
    }
    /// A menu says nothing in the helper's own English: every second line is one of the app's texts.
    @Test func noMenuCarriesTheHelpersEnglish() throws {
        let known = Set(try LanguageTests.texts(LanguageTests.folder.appending(path: "en-GB.xcstrings")).values.flatMap(\.values))
        #expect(known.contains(OpenWords.note(.otherAccount)))
        for f in try LanguageTests.swift() where f.text.contains("AccountApp") && f.text.contains(".said(") { Issue.record("\(f.name) shows the command's words") }
    }
    /// The hue is the account's own: neither a new name nor a new account moves it to another.
    @Test func aHueStaysWithItsAccount() {
        func one(_ id: String, _ name: String, _ shade: AccountShade? = nil) -> AccountUsage { var a = AccountUsage(id: "claude/" + id, provider: .claude, displayName: name, limits: .unknown("", source: "test")); a.shade = shade; return a }
        let t = Date(timeIntervalSince1970: 1000), was = AccountShade.steps([one("b", "Work"), one("c", "Home")]); #expect(was == ["claude/b": 0, "claude/c": 1])
        #expect(AccountShade.steps([one("b", "Zebra"), one("c", "Home")]) == was)
        let now = AccountShade.steps([one("a", "New"), one("b", "Work", .init(step: 0, at: t)), one("c", "Home", .init(step: 1, at: t))]); #expect(now == ["claude/a": 2, "claude/b": 0, "claude/c": 1])
        #expect(AccountShade.first(.init(step: 3, at: t.addingTimeInterval(5)), .init(step: 1, at: t)) == .init(step: 1, at: t))
    }

    // MARK: Room

    @Test func theMacsGiveWayBeforeThePlanAndNoStepComesTwice() {
        let marks = (0..<5).map { PanelPicture.Mark(id: "m\($0)", name: "Mac \($0)", code: nil, symbol: "laptopcomputer") }, steps = MacMarks.steps(marks)
        #expect(steps.first == .init(most: 5, names: .whole) && steps.last == .init(most: 0, names: .none) && Set(steps).count == steps.count)
        #expect(Set(MacMarks.steps([])).count == MacMarks.steps([]).count)
    }
    @Test func fromFourMacsOnOnlyThisOneIsUnfolded() throws {
        let few = PanelPreview.busy.store; #expect(few.groups.all.count == 3 && !few.groups.all.contains { few.isFolded($0) })
        let s = PanelPreview.nineByMac.store, all = s.groups.all; #expect(all.count > 3 && all.filter { !s.isFolded($0) }.map(\.mac.isMine) == [true])
        let other = try #require(all.first { !$0.mac.isMine && !$0.accounts.isEmpty }), inside = other.accounts.map { PanelStop.signedIn(mac: other.id, account: $0.id) }
        #expect(!s.stops.contains(inside[0])); s.toggle(mac: other.id)
        #expect(!s.isFolded(other) && inside.allSatisfy { s.stops.contains($0) })      // what is seen can be reached, in the order it is seen
        #expect(try #require(s.stops.firstIndex(of: .showMac(other.id))) > s.stops.firstIndex(of: inside.last!)!)
        s.toggle(mac: other.id); #expect(s.isFolded(other))
    }

    // MARK: Said once

    @Test func chatsThatWereNotSavedAreSaidOnce() throws {
        let h = try #require(PanelPreview.trouble.store.picture.history); #expect(PanelPreview.trouble.store.picture.alert?.issue == .vpn && h.isCounted && h.saved == "210 chats not saved on Pro" && h.detail == nil)
        #expect(PanelPreview.busy.store.picture.history?.isCounted == false)
    }
    @Test func aNameInChineseSignsHasNoSpaces() {
        #expect(OpenWords.tight("在 终端 中打开", "终端") == "在终端中打开" && OpenWords.tight("在 iTerm 中打开", "iTerm") == "在 iTerm 中打开" && OpenWords.tight("Open in Terminal", "Terminal") == "Open in Terminal" && OpenWords.tight("x", "") == "x")
    }

    // MARK: How old a figure is

    private func account(_ s: PanelStore, _ id: String) throws -> PanelPicture.Account { try #require(s.picture.accounts.all.first { $0.id == id }) }
    /// The reset has passed and nothing was read since: no old figure, no other limit in its place, and the time it was due where the next reset would stand.
    @Test func aLimitWhoseResetHasPassedSaysWhenItWasDue() throws {
        for s in [PanelPreview.limitDue.store, PanelPreview.limitDueByMac.store] {
            for id in ["claude/b", "codex/a"] {
                let a = try account(s, id), m = try #require(a.shown), due = try #require(m.due), said = PanelAccountRow(store: s, account: a, showsGraphs: true).spoken
                #expect(m.id == "week" && !a.isOther && m.used == nil && m.current == nil && due == m.resets, "\(id)")
                #expect(said.contains(due) && said.contains(m.title) && !said.contains("%"), "\(said)")
            }
            #expect(try account(s, "codex/a").note == account(s, "codex/a").shown?.due && account(s, "codex/a").app == nil)
            // Its week still runs, so the row is about that. The five hours say it in the open account.
            let a = try account(s, "claude/a"); #expect(a.shown?.used == 38 && a.shown?.due == nil && a.meters.first { $0.id == "5h" }?.due != nil)
        }
        #expect(PanelPreview.byAccount.store.picture.accounts.all.allSatisfy { $0.meters.allSatisfy { $0.due == nil } })
    }
    /// A live reading says its age in the closed row only when it is more than five minutes old and the account was used since. The estimate is never the figure.
    @Test func aFigureThatIsBehindSaysWhenItWasRead() throws {
        for s in [PanelPreview.limitBehind.store, PanelPreview.limitBehindByMac.store] {
            for id in ["claude/a", "codex/a"] {
                let a = try account(s, id), read = try #require(s.model.fleet?.accounts.first { $0.id == id }?.limits.at), at = try #require(a.readAt), used = try #require(a.shown?.used), said = PanelAccountRow(store: s, account: a, showsGraphs: true).spoken
                #expect(!a.isOld && used == (id == "claude/a" ? 38 : 28) && at.contains(PanelWords.when(read, now: Date())), "\(id) \(at)")
                let until = try #require(a.shown?.until); #expect(said.contains(at) && (s.picture.layout.group == .mac || said.contains(until)), "\(said)")
            }
            for id in ["claude/b", "claude/c", "codex/b"] { #expect(try account(s, id).readAt == nil, "\(id)") }      // read just now, or not used since
        }
        let now = Date(); func said(_ age: Double, _ since: Double?, at: Double = 0, used: Double = 40, state: Freshness = .live) -> String? {
            let w = LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: now.addingTimeInterval(9e4), durationSeconds: 604800)
            var a = AccountUsage(id: "codex/z", provider: .codex, email: nil, plan: nil, displayName: "z", signedInOn: [], limits: Reading([w], state: state, at: now.addingTimeInterval(-age), source: "test"))
            var p = LimitPace(windowID: "week", code: .willNotUse, at: now.addingTimeInterval(at)); p.usedNow = since; a.paces = [p]
            return PanelFacts(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [a], needs: [], events: []), now: now).behind(a)
        }
        #expect(said(301, 41) != nil && said(3600, 90) != nil)
        #expect(said(299, 90) == nil && said(3600, 40.9) == nil && said(3600, nil) == nil && said(600, 60, at: -601) == nil && said(3600, 100, used: 100) == nil && said(3600, 90, state: .lastKnown) == nil)
    }
    /// The open account says when all its limits were checked, once. A limit that the last answer left out says its own time, and the common line is not there.
    @Test func theOpenAccountSaysWhenItWasChecked() throws {
        let now = Date(); func line(_ x: PanelPreview, _ id: String) -> String? { PanelFacts.checked(id, x.store.model, now: now) }
        #expect(line(.openAccount, "claude/b") != nil && line(.limitKept, "claude/b") == nil && line(.limitKept, "claude/a") != nil && line(.openAccount, "antigravity/a") == nil && line(.antigravity, "antigravity/a") != nil)
        let s = PanelPreview.limitKept.store, kept = try account(s, "claude/b"), read = try #require(kept.meters.first { $0.id == "week" }?.lastRead); #expect(kept.meters.first { $0.id == "5h" }?.lastRead == nil)
        // The week is the limit of the row, so the row says its age, also while it is closed.
        #expect(kept.shown?.lastRead == read && PanelAccountRow(store: s, account: kept, showsGraphs: true).spoken.contains(read) && PanelAccountRow(store: s, account: kept, mac: "pro", showsGraphs: true).spoken.contains(read))
    }
    /// The five hours and the week of a second group of models are two lines, and their names say which is which.
    @Test func noTwoLimitsOfAnAccountHaveOneName() throws {
        for p in [PanelPreview.antigravity, .graphDefault, .everything, .limitKept] { for a in p.store.picture.accounts.all { let names = a.meters.map(\.name); #expect(Set(names).count == names.count && !names.contains(""), "\(p) \(names)") } }
        let own = try account(PanelPreview.antigravity.store, "antigravity/a"); #expect(own.meters.count == 4 && own.shown?.id == "week" && own.shown?.used == 0 && own.shown?.short == PanelPreview.byAccount.store.picture.accounts.all[0].shown?.short && own.note == nil && own.app == nil)
    }
    /// A second limit that is nearly gone has one word in the closed row, and under a Mac the age gives way to it. Nothing is lost: the open account has the whole name and the time, and VoiceOver says both.
    @Test func aRowHasRoomForASecondLimit() throws {
        func row(_ p: PanelPreview, _ id: String, mac: String? = nil) throws -> PanelAccountRow { let s = p.store; return PanelAccountRow(store: s, account: try account(s, id), mac: mac, showsGraphs: true) }
        let a = try row(.limitBehind, "claude/a"), b = try row(.limitBehindByMac, "claude/a", mac: "pro"), read = try #require(b.account.readAt)
        #expect(a.pressing?.id == "5h" && a.told == a.account.readAt && a.told != nil && a.below == nil && b.pressing?.id == "5h" && b.told == nil && b.below == read && b.spoken.contains(read), "the age is said in either row")
        let alone = try row(.limitBehindByMac, "codex/a", mac: "pro"); #expect(alone.pressing == nil && alone.told != nil && alone.told == alone.account.readAt)
        let c = try row(.antigravity, "antigravity/a"), second = try #require(c.pressing), whole = try #require(c.account.meters.first { $0.id == "5h-claude" }?.title)
        #expect(second.id == "5h-claude" && c.word(second) == "Claude" && second.name == whole && whole != "Claude" && c.spoken.contains(whole))
        for m in c.account.meters where LimitWindow.only(m.id) == nil { #expect(c.word(m) == m.short) }
        var odd = second; odd.id = "5h-3f9a2c"; #expect(c.word(odd) == whole)      // no word to be had from such an id
    }
    /// The word for whether a Mac has room stands out like a figure. What is not an answer stays quiet.
    @Test func onlyAnAnswerStandsOut() {
        #expect(PanelPicture.Mac.Space.allCases.filter { RoomMark.isAnswer($0) } == [.room, .limited, .full, .noNetwork])
    }

    // MARK: The eye

    @Test func aSmallShutEyeIsOneLine() {
        #expect(EyeInk.lashes(side: 18, open: 0) == 1 && EyeInk.lashes(side: 18, open: 1) == 0 && EyeInk.lashes(side: 12, open: 0) == 0 && EyeInk.hasLashes(side: 28) && abs(EyeInk.pen(side: 18, open: 0) - 1.3) < 1e-9 && EyeInk.dip(side: 18, open: 0) == 1 && EyeInk.dip(side: 18, open: 1) == 0 && EyeInk.dip(side: 28, open: 0) == 0 && abs(EyeInk.pen(side: 18) - 0.9) < 1e-9)
    }
}
