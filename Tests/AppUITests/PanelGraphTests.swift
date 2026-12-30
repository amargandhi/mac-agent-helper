import AppKit
import Foundation
import Testing
import HelperCore
@testable import AppUI

/// The graph above the list of the panel: what it shows, how it is chosen, and what it costs.
@Suite(.serialized) @MainActor struct PanelGraphTests {
    private func graph(_ s: PanelPreview) throws -> PanelPicture.Graph { try #require(s.store.picture.graph) }

    @Test func everyAccountStandsBesideTheOthersHighestFirst() throws {
        let g = try graph(.graph), read = g.bars.compactMap(\.share)
        #expect(read == read.sorted(by: >) && read.count == 5 && g.bars.count == 5)
        #expect(PanelPreview.graph.store.accounts.all.filter { $0.shown?.used != nil }.map(\.id) == g.bars.map(\.id))      // the list is in the same order
        #expect(PanelPreview.graph.store.accounts.all.last?.provider == .antigravity && !g.bars.contains { $0.provider == .antigravity })      // never read is not nought: it is in the list alone
        #expect(g.bars.first?.name == "Team" && g.bars.first?.figure == "64%" && g.title == GraphWords.column(.week, isLeft: false) && g.title != PanelWords.usedColumn)
        // The week, not whichever limit is nearest its end.
        #expect(g.bars.first { $0.id == "claude/b" }?.figure == "48%" && PanelPreview.graph.store.accounts.all.first { $0.id == "claude/b" }?.tightest?.figure == "61%")
        #expect(g.bars.allSatisfy { $0.share == nil || $0.time != nil })
        // Two of one name are told apart by their provider, also when they are only heard.
        #expect(Set(g.bars.map(\.spoken)).count == g.bars.count && g.bars.allSatisfy { $0.spoken.hasPrefix($0.provider.title) })
    }
    @Test func leftTurnsFigureAndPictureRound() throws {
        let used = try graph(.graph), left = try graph(.graphLeft); #expect(left.title == GraphWords.column(.week, isLeft: true))
        for b in used.bars { let o = try #require(left.bars.first { $0.id == b.id }); if let s = b.share { #expect(abs(s + o.share! - 1) < 1e-9 && o.figure != b.figure) } else { #expect(o.share == nil) } }
        #expect(left.bars.first?.figure == "80%" && left.bars.first?.id == used.bars.last { $0.share != nil }?.id)
    }
    @Test func theFiveHoursLeaveOutWhoHasNone() throws {
        let g = try graph(.graphHours); #expect(g.title == GraphWords.column(.hours, isLeft: false) && g.bars.first { $0.id == "claude/b" }?.figure == "61%")
        let f = PanelPreview.graphHours.store.model.fleet!
        for a in f.accounts where a.limits.value.map({ w in !w.contains { $0.id == "5h" } }) == true { #expect(!g.bars.contains { $0.id == a.id }) }
    }
    @Test func thisMacShowsOnlyItsOwnAccounts() throws {
        let all = try graph(.graph), here = try graph(.graphHere), f = PanelPreview.graphHere.store.model.fleet!
        #expect(Set(here.bars.map(\.id)) == Set(f.accounts.filter { $0.signedInOn.contains(f.me) && $0.limits.value != nil }.map(\.id)) && here.bars.count < all.bars.count && here.title.hasSuffix(GraphWords.thisMac))
    }
    @Test func nineAndOne() throws { #expect(try graph(.graphNine).bars.count == 8); let g = try graph(.graphOne); #expect(g.bars.count == 1 && !g.title.contains(GraphWords.thisMac)) }
    @Test func aMacThatIsAwayGivesWhatIsKnownAndUpToWhen() throws {
        let g = try graph(.graphAway), old = g.bars.filter(\.isOld); #expect(old.count == 1 && old[0].share == 0.2 && g.asOf?.contains(old[0].name) == true)
        #expect(try graph(.graph).asOf == nil); let t = try graph(.graphLate); #expect(t.asOf?.contains("Air") == true && t.total?.lines.isEmpty == false); #expect(try graph(.graphTokens).asOf == nil)
    }
    @Test func aWindowUnderAnotherNameIsFoundByItsLength() {
        let w = [LimitWindow(id: "x", title: "x", usedPercent: 10, resetsAt: nil, durationSeconds: 18_000), .init(id: "y", title: "y", usedPercent: 20, resetsAt: nil, durationSeconds: 604_800), .init(id: "z", title: "z", usedPercent: 40, resetsAt: nil, durationSeconds: 604_800)]
        #expect(PanelFacts.window(.week, in: w) == 2 && PanelFacts.window(.hours, in: w) == 0 && PanelFacts.window(.week, in: [w[0]]) == nil)
    }

    // MARK: Running totals
    @Test(arguments: [PanelPreview.graphTokens, .graphTotal, .graphCost, .graphToday, .graphProjects, .graphAccounts, .graphMonth]) func theLinesAddUpToTheFigure(_ p: PanelPreview) throws {
        let s = p.store
        // In the afternoon, whenever the test runs: half an hour after midnight today is no line yet.
        if p == .graphToday { let c = try #require(s.model.panel.chart), q = try #require(c.query(zone: TimeZone.current.identifier)), at = try #require(Calendar.current.date(bySettingHour: 15, minute: 20, second: 0, of: Date())); s.model.graph = .init(query: q, report: PreviewUse.report(c, at), at: at) }
        let at = try #require(s.model.graph).at, seen = p == .graphToday ? PanelFacts.picture(s.model, now: at).graph : s.picture.graph, g = try #require(seen), t = try #require(g.total), r = try #require(s.model.graph?.report), want = g.chart.kind == .cost ? r.total.cost.usd! : Double(r.total.tokens.total)
        #expect(abs(t.whole.total - want) <= want * 1e-6)
        // In the first hour of a day there is one stretch of use: a figure and no lines.
        if r.bars.filter({ $0.figures.tokens.total > 0 }).count < 2 { #expect(p == .graphToday && t.lines.isEmpty); return }
        #expect(t.lines.allSatisfy { l in zip(l.points, l.points.dropFirst()).allSatisfy { $0.x < $1.x && $0.y <= $1.y + 1e-9 } })
        if g.chart.by == .total { #expect(t.lines.map(\.id) == ["all", "before"]) } else {
            #expect(!t.lines.contains { $0.id == "before" }); #expect(abs(t.lines.reduce(0) { $0 + $1.total } - want) <= want * 0.02); #expect(t.lines.filter { $0.role == .main }.count >= 2, "\(t.lines.map(\.name))")
        }
        #expect((1...2).contains(t.nameLines) && RunningChart.isEnough(t.lines) && g.title.contains(GraphWords.period(g.chart.period)))
    }
    @Test func thisMacIsLessThanAllMacs() {
        func sum(_ m: PanelChart.Macs) -> Double { let c = PanelChart(.tokens, macs: m), s = PanelPreview.graphTokens.store; s.model.panel.chart = c; s.model.graph = .init(query: c.query(zone: TimeZone.current.identifier)!, report: PreviewUse.report(c, .now), at: .now); s.update(); return s.picture.graph?.total?.whole.total ?? 0 }
        #expect(sum(.this) > 0 && abs(sum(.this) / sum(.all) - 0.55) < 0.01)
    }
    @Test func littleOrNothingIsAFigureAlone() throws {
        for p in [PanelPreview.graphEmpty, .graphNew] { let t = try #require(try graph(p).total); #expect(!RunningChart.isEnough(t.lines) && !t.figure.isEmpty) }
        #expect(try graph(.graphEmpty).total?.figure == "0")
    }
    /// An answer to another question, or yesterday's, is never drawn as this one.
    @Test func anotherAnswerIsNotUsed() throws {
        let s = PanelPreview.graphTokens.store; s.model.panel.chart = .init(.tokens, .days30); s.update(); #expect(s.picture.graph?.total == nil && s.picture.graph?.isWaiting == true)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(60)
        let c = PanelChart(.tokens, .today), r = PreviewUse.report(c, now.addingTimeInterval(-120))
        var read = GraphReading(query: r.query, report: r, at: now)
        let facts = PanelFacts(try #require(s.model.fleet), now: now)
        #expect(facts.graph(c, read).total == nil && read.needsRefresh(after: 300, now: now))
        read.failed = true
        #expect(!read.needsRefresh(after: 300, now: now))
        #expect(read.needsRefresh(after: 300, now: now.addingTimeInterval(61)))
    }

    @Test func comparisonUsesThePartialHour() throws {
        let now = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_768_500_000)).addingTimeInterval(5400)
        let c = PanelChart(.tokens, .today, by: .total), r = PreviewUse.report(c, now)
        let facts = PanelFacts(try #require(PanelPreview.graphTotal.store.model.fleet), now: now)
        let t = try #require(facts.graph(c, .init(query: r.query, report: r, at: now)).total)
        let previous = try #require(t.lines.first { $0.role == .compare })
        #expect(previous.points.map(\.x) == t.whole.points.map(\.x))
        // The hour that has only begun is as wide as the whole one before it, as on the page of tokens.
        #expect(previous.points.map(\.x) == [0, 0.5, 1] && t.date(0.5) == now.addingTimeInterval(-1800) && t.date(1) == now)
    }

    @Test func missingRowsAreZeroOnlyWhenThePeriodWasCounted() throws {
        let now = Date(), c = PanelChart(.tokens, only: ["codex"])
        var r = PreviewUse.report(c, now)
        let facts = PanelFacts(try #require(PanelPreview.graphTokens.store.model.fleet), now: now)
        func figure() -> String? { facts.graph(c, .init(query: r.query, report: r, at: now)).total?.figure }
        let amount = try #require(figure())
        r.coverage.macs[0].to = now.addingTimeInterval(-30); r.coverage.macs[0].filesLeft = 1
        #expect(figure() == UsageText.least(amount))
        r.rows.removeAll { $0.id == "codex" }
        #expect(figure() == nil)
        r.coverage.macs[0].filesLeft = 0; r.rowsLeftOut = 1
        #expect(figure() == nil)
        r.rowsLeftOut = 0
        #expect(figure() == "0")
    }

    @Test func selectedPricesNeverTurnAnUnknownModelIntoFreeUse() throws {
        let now = Date(), c = PanelChart(.cost, by: .model, style: .bars, only: ["model-a", "model-b"])
        var r = PreviewUse.report(c, now)
        let unknown = UsageCost(unpriced: r.rows[1].figures.tokens.total)
        r.rows[1].figures.cost = unknown
        r.lines?[1].usd = Array(repeating: 0, count: r.bars.count)
        let read = GraphReading(query: r.query, report: r, at: now)
        let chosen = try #require(read.selected(c, now: now)?.report)
        #expect(chosen.bars.allSatisfy { $0.figures.cost.isFloor && $0.figures.cost.priced > 0 })
        #expect(chosen.bars.reduce(0) { $0 + $1.figures.cost.unpriced } == unknown.unpriced)
        let facts = PanelFacts(try #require(PanelPreview.graphTokens.store.model.fleet), now: now)
        let t = try #require(facts.graph(c, read).total)
        #expect(t.lines.map(\.id) == ["model-a"])
        #expect(t.priceNotes.first?.contains(PanelWords.costWords(unknown)) == true)
        #expect(t.prices["all"]?.allSatisfy { $0.isFloor } == true)
        var one = c; one.only = ["model-b"]
        #expect(facts.graph(one, read).total?.figure == PanelWords.costWords(unknown))
    }

    @Test func aProvidersUnknownHourUsesThePricesAlreadyInTheReport() throws {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(5400)
        let c = PanelChart(.cost, .today, style: .lines, only: ["claude", "codex"])
        var r = PreviewUse.report(c, now)
        let line = try #require(r.lines?.first)
        var cost = UsageCost()
        for i in r.bars.indices {
            let n = line.new[i] + line.cached[i]
            let price = i == 0 ? UsageCost(unpriced: n) : UsageCost(usd: line.usd[i], priced: n)
            r.bars[i].parts = [.init(provider: .claude, figures: .init(tokens: .init(newInput: n), cost: price))]
            cost += price
        }
        r.lines?[0].usd[0] = 0; r.rows[0].figures.cost = cost
        let read = GraphReading(query: r.query, report: r, at: now)
        #expect(read.missing(c).isEmpty)
        let facts = PanelFacts(try #require(PanelPreview.graphTokens.store.model.fleet), now: now)
        let t = try #require(facts.graph(c, read).total)
        let trace = try #require(t.lines.first { $0.id == line.id })
        #expect(t.intervalValue(trace, at: 0, kind: .cost) == PanelWords.costWords(UsageCost(unpriced: 1)))
        #expect(t.intervalValue(trace, at: 1, kind: .cost) == PanelWords.costWords(r.bars[1].parts[0].figures.cost))
    }

    @Test func namesNeverNeedMoreLinesThanThereAre() {
        let all = (0..<4).map { RunningLine(id: "\($0)", name: "n", colour: .red, points: [.init(x: 0, y: 0), .init(x: 1, y: 1)]) }
        for w in stride(from: CGFloat(20), through: 400, by: 20) { for most in 1...2 { let l = GraphWords.fitting(all, rows: most, rest: { $0.count < 4 ? .init(id: "others", name: "o", colour: .gray, points: [], role: .compare) : nil }, width: { _ in w }); #expect(!l.isEmpty && (l.filter { $0.role == .main }.count == 1 || GraphWords.rows(l, width: { _ in w }) <= most)) } }
    }

    // MARK: Choosing
    @Test func offIsNoGraphNoStopAndNoCall() {
        let s = PanelPreview.byAccount.store; #expect(s.picture.graph == nil && !s.stops.contains(.graph) && !s.stops.contains(.graphMenu)); #expect(PanelChart(.off).query(zone: "UTC") == nil && PanelChart(.week).query(zone: "UTC") == nil)
    }
    @Test func theKeyboardReachesTheMenuAndTheGraphRightAboveTheList() throws {
        for p in [PanelPreview.graphByMac, .graphTokens] {
            let s = p.store, i = try #require(s.stops.firstIndex(of: .graphMenu)); #expect(s.stops[i + 1] == .graph && s.stops[i + 2] == .addAnotherGraph && s.stops.firstIndex(of: .arrange).map { $0 < i } == true && Set(s.stops).count == s.stops.count)
        }
        // One limit of every account by account is the list itself, so nothing is above it and its menu stands at the head of the figures.
        let list = PanelPreview.graph.store, a = try #require(list.limitList); #expect(list.graph == nil && !list.stops.contains(.graph) && !list.stops.contains(.graphMenu) && list.stops.contains(.column) && list.column == a.title && a.title == "Week used")
        let m = PanelMenus.column(list), more = try #require(m.items.compactMap(\.submenu).first)
        #expect(m.items.contains { $0.title == PanelWords.openWindow })
        #expect(m.items.contains { $0.title == say("Panel.graph.weekStack") })
        #expect(more.items.map(\.title) == [DashWords.tokens, DashWords.cost, GraphWords.kind(.cpu), say("Panel.graph.weekStack")])
        for p in [PanelPreview.graphByMac, .graphHere, .graphTokens] { #expect(p.store.limitList == nil && p.store.graph != nil) }
        let s = PanelPreview.graph.store; s.model.panel.sections = [.needs, .history]; s.model.panel.hidden = [:]; s.settle(); #expect(s.picture.graph != nil && s.stops.contains(.graph) && s.graphPlace == nil)
    }
    @Test func theStandardWeekAndEveryIntervalStyleHaveTheSameDays() throws {
        let standard = try graph(.graphDefault)
        #expect(standard.chart == PanelChart(.tokens, .days7, by: .provider))
        let running = try #require(standard.total)
        #expect(running.ticks.count == 7)
        for preview in [PanelPreview.graphBars, .graphLines, .graphStacked] {
            let plot = try graph(preview)
            let t = try #require(plot.total)
            #expect(t.ticks.map(\.text) == running.ticks.map(\.text))
            #expect(t.ticks.map { t.index($0.x) } == Array(0..<7))
            #expect(t.lines.map(\.total) == running.lines.map(\.total))
        }
    }
    /// What a new Mac shows, and what "Restore defaults" sends: the graph of M011 straight above the list, by Mac and by account, with several Macs or one.
    @Test func aNewAndARestoredPanelHaveTheGraphAboveTheList() throws {
        for (p, group) in [(PanelPreview.graphDefault, CataloguePanel.Group.mac), (.graphDefault, .account), (.oneMac, .account)] {
            let s = p.store; s.model.panel = .init(group: group); s.settle()
            let g = try #require(s.graph); #expect(g.chart == PanelChart(.tokens, .days7, by: .provider) && s.graphsAbove.count == 1 && s.graphPlace == (s.isByMac ? .macs : .usage))
            let at = try #require(s.stops.firstIndex(of: .graphMenu)), list = try #require(s.stops.firstIndex { switch $0 { case .account, .mac, .signedIn: true; default: false } }); #expect(at < list)
        }
        var mine = CataloguePanel(size: .compact, limits: .left, order: ["usage": ["codex/a"]], hidden: ["macs": ["air"]]); mine.beside = "highest"
        for charts in [[], [PanelChart(.week, style: .rings, only: ["claude/a"])], [PanelChart(.cost, by: .project, style: .stacked), .init(.cpu)]] {
            mine.charts = charts; #expect(try mine.changed(by: CataloguePanel().changes(from: mine)) == CataloguePanel())      // as the app sends it
        }
    }
    /// One press on the plus and one on a kind: the graph is there, and the first one is as it was. It used to lead away to Settings.
    @Test func addingAnotherGraphIsAMenuOfKindsUntilThePanelIsFull() throws {
        var tab = "", links = PanelLinks.none
        links.openSettings = { tab = $0 }
        let s = PanelStore(model: PanelPreview.graphDefault.store.model, links: links), first = try #require(s.model.panel.charts.first)
        #expect(s.stops.contains(.addAnotherGraph))
        s.activate(.addAnotherGraph)
        #expect(tab.isEmpty)
        let m = PanelMenus.graph(s, at: s.model.panel.charts.count), i = try #require(m.items.first { $0.title == GraphWords.kind(.cpu) }), a = try #require(i.action)
        #expect(m.items.allSatisfy { $0.state == .off })
        _ = (i.target as? NSObject)?.perform(a)
        #expect(s.model.panel.charts.count == 2 && s.model.panel.charts[0] == first && s.model.panel.charts[1].kind == .cpu)
        let full = PanelPreview.graphSet.store
        #expect(full.width == 320 && full.picture.graphs.count == 3)
        #expect(!full.stops.contains(.addAnotherGraph))
    }
    /// By account the bars of a limit are the list, so the week that is added there comes as its lines and five hours as rings. Before, "Week limit" did nothing that could be seen.
    @Test func aLimitAddedByAccountIsSeen() throws {
        for p in [PanelPreview.byAccount, .oneMac] {
            for k in [PanelChart.Kind.week, .hours] {
                let s = p.store; #expect(s.graph == nil && !s.isByMac)
                let i = try #require(PanelMenus.graph(s, at: s.model.panel.charts.count).items.first { $0.title == GraphWords.kind(k) }), a = try #require(i.action); _ = (i.target as? NSObject)?.perform(a)
                #expect(s.graph?.chart.kind == k && s.graph?.chart.drawing == (k == .week ? .lines : .rings) && s.limitList == nil)
                #expect(!PanelMenus.graph(s).items.contains { $0.submenu?.items.contains { $0.title == GraphWords.style(.bars) } == true })      // the way back into the list would take it away again
            }
        }
    }
    @Test func theMenuTicksWhatIsChosenAndHidesTheGraph() throws {
        let s = PanelPreview.graphTokens.store, m = PanelMenus.graph(s), on = m.items.filter { $0.state == .on }.map(\.title)
        #expect(on == [DashWords.tokens, GraphWords.period(.days7), GraphWords.split(.provider), PanelWords.allMacs])
        func press(_ t: String) throws { let m = PanelMenus.graph(s), i = try #require(m.items.first { $0.title == t }), a = try #require(i.action); _ = (i.target as? NSObject)?.perform(a) }
        try press(GraphWords.period(.days30)); #expect(s.model.panel.chart == .init(.tokens, .days30)); try press(GraphWords.kind(.week)); #expect(s.model.panel.chart == .init(.week, .days30, style: .lines))
        #expect(!PanelMenus.graph(s).items.contains { $0.title == GraphWords.split(.project) })      // a limit has no split
        try press(GraphWords.hide); #expect(s.picture.graph == nil)
        #expect(!PanelMenus.graph(PanelPreview.graphOne.store).items.contains { $0.title == PanelWords.allMacs })
    }
    @Test func graphOffersOnlyReportsThatUsageCanOpen() throws {
        let s = PanelPreview.graphAccounts.store, dash = DashStore(model: s.model)
        let c = PanelChart(.tokens, by: .account, macs: .this, only: ["claude/a", "codex/a"])
        let options = s.destinations(c)
        let broad = try #require(options.first)
        #expect(broad.title.contains(say("Panel.graph.fullReport")) && broad.title.contains(UsagePicture.Measure.tokens.title) && options.allSatisfy { $0.measure == .tokens })
        dash.go(.tokens); dash.measure = .cached
        broad.open(dash)
        #expect(dash.part == .tokens && dash.query.range == .days7 && dash.query.mac == s.model.me?.id)
        #expect(dash.query.account == nil && dash.measure == .tokens)
        let single = try #require(options.first { $0.filters.contains { $0.id == "codex/a" } })
        single.open(dash)
        #expect(dash.query.account == "codex/a" && dash.query.mac == s.model.me?.id && dash.measure == .tokens)
        let project = PanelPreview.graphProjects.store
        let cost = PanelChart(.cost, .days30, by: .project, only: [PanelChart.Split.project.selectionID("p1")])
        let exact = try #require(project.destinations(cost).first)
        exact.open(dash)
        #expect(dash.query.project == "p1" && dash.query.range == .days30 && dash.query.mac == nil && dash.measure == .cost)
        dash.go(.limits); #expect(dash.measure == .cached, "the unit of the page is there again after the visit")
        #expect(s.destinations(.init(.tokens)).map(\.measure) == [.tokens], "the graph of all tokens opens at once, on the total it shows")
    }

    /// A year in the menu opens All activity in its own unit for that visit. After it the unit is the one that was there, or the one somebody picked meanwhile.
    @Test func aYearInTheMenuChangesTheUnitOfAllActivityForThatVisitOnly() throws {
        let was = AppModel.heard; AppModel.heard = { _, _ in }; defer { AppModel.heard = was }
        let s = PanelPreview.graphYear.store, dash = DashStore.kept(for: s.model); s.model.panel.charts = [.init(.cost, by: .total, style: .year)]; s.update(); #expect(s.picture.graphs.first?.chart.yearAsk != nil)
        dash.go(.limits); dash.activityMeasure = .chats; dash.measure = .cached
        s.showGraph(); #expect(dash.part == .tokens && dash.activityMeasure == .cost && dash.measure == .cost)
        s.showGraph(); dash.go(.limits); #expect(dash.activityMeasure == .chats && dash.measure == .cached)
        s.showGraph(); dash.activityMeasure = .tokens; dash.go(.limits); #expect(dash.activityMeasure == .tokens && dash.measure == .cached, "what was picked during the visit stays")
    }

    @Test func threeGraphsShareOnlyMatchingReportsAndMoveTogether() throws {
        let s = PanelPreview.graphTokens.store
        let tokens = PanelChart(.tokens, style: .lines, only: ["codex", "claude"])
        let cost = PanelChart(.cost, style: .stacked)
        let rings = PanelChart(.week, style: .rings, only: ["claude/b"])
        s.model.panel.charts = [tokens, cost, rings]; s.update()
        #expect(s.model.graphQueries.count == 1)
        let plots = s.picture.graphs
        #expect(plots.map(\.chart) == [tokens, cost, rings])
        let lines = try #require(plots.first?.total?.lines)
        #expect(Set(lines.map(\.id)) == Set(["codex", "claude"]))
        let wanted = try #require(s.model.graph?.report).rows.filter { $0.id != "antigravity" }.reduce(0) { $0 + $1.figures.tokens.total }
        #expect(lines.reduce(0) { $0 + $1.intervals.reduce(0, +) } == Double(wanted))
        #expect(plots.last?.bars.map(\.id) == ["claude/b"])
        #expect(s.stops.contains(.otherMenu(2)) && s.stops.contains(.otherGraph(1)) && Set(s.stops).count == s.stops.count)
        var p = s.model.panel; p.charts = [rings, tokens, cost]
        #expect(try s.model.panel.changed(by: p.changes(from: s.model.panel)) == p)
        s.model.panel = p; s.update()
        #expect(s.picture.graphs.first?.bars == plots.last?.bars)
        #expect(s.picture.graphs.last?.total == plots[1].total)
    }

    @Test func aSelectionOutsideTheFirstLinesNeedsOnlyItsOwnMissingSeries() throws {
        let s = PanelPreview.graphProjects.store
        var read = try #require(s.model.graph)
        let last = read.report?.lines?.popLast()
        let removed = try #require(last)
        let chosen = PanelChart(.cost, .days30, by: .project, only: [PanelChart.Split.project.selectionID(removed.id)])
        s.model.graph = read; s.model.panel.charts = [chosen]
        let queries = s.model.graphQueries
        #expect(queries.count == 2 && queries.last?.project == removed.id && queries.last?.compare == false)
        #expect(read.selected(chosen) == nil)
        #expect(chosen.only?.first != removed.id)

        // A failed secondary read can keep its trace, but its older sum cannot replace the new figure.
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        var main = PreviewUse.report(chosen, now)
        main.lines?.removeAll { $0.id == removed.id }
        let old = now.addingTimeInterval(-900), q = try #require(queries.last)
        var earlier = PreviewUse.report(chosen, old)
        earlier.total.cost = .init(usd: 1, priced: 1)
        read = .init(query: main.query, report: main, at: now)
        read.others[q] = .init(query: q, report: earlier, at: now, failed: true)
        let row = try #require(main.rows.first { $0.id == removed.id })
        let facts = PanelFacts(try #require(s.model.fleet), now: now)
        let plot = facts.graph(chosen, read)
        #expect(plot.total?.figure == PanelWords.costWords(row.figures.cost))
        #expect(plot.asOf == DashWords.asOf(PanelWords.when(old, now: now)))
        let end = try #require(plot.total?.lines.first?.points.last?.x)
        // The last of thirty days, as far as that older answer came.
        #expect(abs(end - (29 + (12 * 3600 - 900) / (12 * 3600.0)) / 30) < 1e-9)
    }

    @Test func snapshotGraphsNeverRequireAUsageSeries() {
        let s = PanelPreview.byAccount.store
        #expect(s.stops.contains(.addGraph) && PanelMenus.more(s).items.contains { $0.title == GraphWords.add })
        s.model.panel.charts = [.init(.cpu, macs: .this), .init(.hours)]
        s.update()
        #expect(s.model.graphQueries.isEmpty && s.picture.graph?.processors.count == 1)
        #expect(!s.stops.contains(.addGraph))
    }

    @Test func groupedAccountsRespectShowAll() throws {
        let s = PanelPreview.busy.store
        s.model.panel.rows["usage"] = 1; s.update()
        let group = try #require(s.groups.all.first { $0.accounts.count > 1 })
        let distinct = Set(s.groups.all.flatMap { $0.accounts.map(\.id) })
        #expect(s.groupedAccountCount == distinct.count && distinct.count > (s.groups.all.map { $0.accounts.count }.max() ?? 0))
        #expect(s.shownAccounts(group).count == 1 && s.stops.contains(.all(.usage)))
        s.activate(.all(.usage))
        #expect(s.shownAccounts(group).count == group.accounts.count)
    }

    // MARK: What it costs
    private final class Asked: @unchecked Sendable { private let l = NSLock(); private var r: [Request] = []; func add(_ x: Request) { l.withLock { r.append(x) } }; func of(_ v: String) -> [Request] { l.withLock { r.filter { $0.verb == v } } } }
    @Test func onlyTheLastReaderCancelsTheSharedRequest() async throws {
        let model = PanelPreview.graphTokens.store.model
        let key = PanelRequests.Key(model: ObjectIdentifier(model), query: .panel)
        func join() -> Task<Bool, Never> {
            Task {
                let report = await PanelRequests.read(key) {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return nil }
                    return PanelPreview.today(Date())
                }
                return report != nil
            }
        }
        func waitForReaders(_ n: Int) async throws {
            for _ in 0..<100 where PanelRequests.readers(key) != n { try await Task.sleep(for: .milliseconds(5)) }
            #expect(PanelRequests.readers(key) == n)
        }
        let panel = join(), preview = join()
        defer { panel.cancel(); preview.cancel() }
        try await waitForReaders(2)
        panel.cancel(); try await waitForReaders(1)
        preview.cancel(); try await waitForReaders(0)
        let panelFinished = await panel.value, previewFinished = await preview.value
        #expect(!panelFinished && !previewFinished)
    }

    @Test func oneCallWhileItIsOpenAndNoneWhenItIsOffOrClosed() async throws {
        let asked = Asked(), path = NSTemporaryDirectory() + "graph\(UUID().uuidString.prefix(6)).s", chart = PanelChart(.tokens, .days30, by: .account, macs: .this)
        let server = try TinyHelper(path) { q in
            asked.add(q)
            return switch q.verb { case "usage": Answer(req: q.id, data: Wire.value(PreviewUse.report(q.args["range"] == "today" ? PanelChart(.tokens, .today) : chart, Date()))); case "snapshot": Answer(req: q.id, data: Wire.value(PreviewData.fleet(needs: false, bare: true))); default: Answer(req: q.id) }
        }
        defer { server.stop() }
        let m = AppModel(socket: path); m.fleet = PreviewData.fleet(needs: false, bare: true); m.connection = .live
        m.panel.sections = [.needs, .graph]; m.panel.charts = []
        func mine() -> [Request] { asked.of("usage") }
        func wait(_ n: Int) async throws { for _ in 0..<60 where mine().count < n || m.graph?.report == nil { try await Task.sleep(for: .milliseconds(50)) }; try await Task.sleep(for: .milliseconds(300)) }
        let s = PanelStore(model: m); s.willOpen(); try await Task.sleep(for: .milliseconds(400)); #expect(mine().isEmpty); s.didClose()
        m.panel.chart = .init(.week); s.willOpen(); try await Task.sleep(for: .milliseconds(400)); #expect(mine().isEmpty); s.didClose()
        m.panel.chart = chart; s.update(); try await Task.sleep(for: .milliseconds(300)); #expect(mine().isEmpty)      // nobody looks
        s.willOpen(); m.panel.chart = chart; s.update(); try await wait(1); #expect(mine().count == 1)
        let a = try #require(mine().first?.args); #expect(a["range"] == "30d" && a["by"] == "account" && a["mac"] == "me" && a["compare"] == false)
        for _ in 0..<5 { s.update() }; s.didClose(); s.willOpen(); m.panel.chart = chart; s.update(); try await Task.sleep(for: .milliseconds(300)); #expect(mine().count == 1); s.didClose()      // opened again within the minute
        m.panel = CataloguePanel(sections: [.needs, .today], chart: .init(.off))
        m.today = PreviewUse.report(PanelChart(.tokens, .today), Date(timeIntervalSinceNow: -360))
        s.willOpen(); try await wait(2); s.didClose()
        #expect(mine().count == 2 && mine().last?.args["range"] == "today" && mine().last?.args["lines"] == nil)
    }
    @Test func theMenuSavesItAndPutsItBackWhenItIsRefused() async throws {
        let asked = Asked(), path = NSTemporaryDirectory() + "graph\(UUID().uuidString.prefix(6)).s"
        let server = try TinyHelper(path) { q in asked.add(q); return q.verb == "catalogue" && q.args["action"] == "set" ? Answer(req: q.id, outcome: .notDone, error: Failure(.usage, "Made up.")) : Answer(req: q.id) }
        defer { server.stop() }
        let m = AppModel(socket: path); m.fleet = PreviewData.fleet(needs: false, bare: true); m.connection = .live; let s = PanelStore(model: m); s.update()
        s.choose(chart: .init(.week)); #expect(m.panel.chart == .init(.week))
        for _ in 0..<60 where m.panel.chart != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(m.panel.chart == nil); let sent = try #require(asked.of("catalogue").first { $0.args["action"] == "set" }); #expect(sent.args["entries"]?["panel"]?["chart"]?["kind"] == "week")
    }
}
