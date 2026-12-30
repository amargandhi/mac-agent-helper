import Observation
import Synchronization
import Testing
import Foundation
import HelperCore
import SwiftUI
@testable import AppUI

private let t0 = Date(timeIntervalSince1970: 1_798_000_000)
private func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
private func pts(_ v: [(Double, Double?)]) -> [SeriesPoint] { v.map { SeriesPoint(at: at($0.0), value: $0.1) } }

@Suite struct DashTests {
    // MARK: Lines
    @Test func aValueStandsUntilTheNextThenStops() throws {
        let r = MacTrace.runs(pts([(0, 10), (2, 40), (30, 20)]), from: at(0), to: at(60)); #expect(r.count == 2)
        let t = MacTrace(runs: r); #expect(t.value(at: 1.0 / 60) == 10); #expect(t.value(at: 5.0 / 60) == 40)
        #expect(t.value(at: 20.0 / 60) == nil)                 // a long silence is a gap, not the last value
        #expect(t.value(at: 31.0 / 60) == 20); #expect(t.value(at: 50.0 / 60) == nil)
    }
    @Test func aFailedReadingBreaksTheLine() {
        let r = MacTrace.runs(pts([(0, 10), (1, 10), (2, nil), (3, 12), (4, 12)]), from: at(0), to: at(5)); #expect(r.count == 2); #expect(MacTrace(runs: r).value(at: 0.5) == nil)
    }
    @Test func axisStepsAreWhole() { for (v, top) in [(3.0, 4.0), (4, 4), (5, 6), (11, 20), (409, 600)] { #expect(TimeGraph.niceTop(v) == top) } }
    @Test func theReadingBeforeTheEdgeStillStands() {
        #expect(MacTrace(runs: MacTrace.runs(pts([(-3, 40), (4, 50)]), from: at(0), to: at(10))).value(at: 0) == 40)
        #expect(MacTrace(runs: MacTrace.runs(pts([(-9, 40), (4, 50)]), from: at(0), to: at(10))).value(at: 0.1) == nil)
    }
    @Test func aLimitThatStartedAgainIsNotJoined() { #expect(MacTrace.runs(pts([(0, 90), (30, 3)]), from: at(0), to: at(60), hold: 3960, fall: 5).count == 2); #expect(MacTrace.runs(pts([(0, 90), (30, 88)]), from: at(0), to: at(60), hold: 3960, fall: 5).count == 1) }
    @Test @MainActor func aPickedTimeStaysThatTime() {
        let store = DashPreview.mac.store(at: t0)
        store.macCursor.pinned = 0.75
        store.macCursor.anchor = 0.25
        store.clock = { at(360) }
        store.draw()
        #expect(store.macCursor.pinned == 0.5 && store.macCursor.anchor == 0)
        store.pick(span: .quarter)
        #expect(store.macCursor.pinned == nil && store.macCursor.anchor == nil)
    }
    @Test @MainActor func macRowsUseTheHelpersSeriesAndLimits() throws {
        let store = DashPreview.mac.store(at: t0)
        let busy = pts([(-4, 2), (-2, nil)])
        store.reads.keep(busy, for: "agents/pro", from: at(-1440), to: t0)
        store.draw()
        let day = store.macs.day
        #expect(store.reading.names == ["room/pro", "agents/pro", "pressure/pro", "swap/pro", "pcores/pro", "heat/pro"])
        #expect(day.agents == busy && !day.room.isEmpty && day.length == 86400)
        #expect(day.measures.map(\.id) == ["memory", "swap", "processor", "heat"])
        #expect(day.measures.map(\.tight) == [85, 20, 85, 2])
        #expect(day.measures.map(\.full) == [94, 100, .infinity, 3])
        #expect(day.measures.map({ $0.now(day.to) }) == [89, 45, 92, 2])
        #expect(day.picked == "swap" && day.measures.allSatisfy { !$0.points.isEmpty })
        store.pick(measure: .heat)
        #expect(store.macs.picked == .heat && store.macs.line.kind == .heat && store.macs.line.top == 3)
        store.pick(measure: nil); #expect(store.macs.line.isCount && store.macs.line.id == "agents")
        let model = store.macs.day.ready.model
        let index = try #require(model.rows.firstIndex { $0.id == "heat" })
        let y = LaneChart.high + LaneChart.gap + CGFloat(index) * (LaneChart.lane + LaneChart.gap)
        #expect(LaneChart.row(at: y + 4, in: model) == "heat")
        #expect(LaneChart.row(at: y - 2, in: model) == nil)
        #expect(LaneChart.row(at: 4, in: model) == nil)
    }
    @Test func macHistoryKeepsGapsAndDriveFaults() {
        let spans = MacDay.spans(pts([(0, 85), (8, 94), (9, nil)]), 85, 94, at(0), at(10))
        #expect(spans.map(\.mark) == [.tight, .unknown, .full, .unknown])
        let space = DriveSpace(keep: 15, from: at(0), now: at(10), points: pts([(0, 5), (2, -1), (3, nil)]), hold: 200)
        #expect(space.last == nil && space.model.below && space.model.trace.value(at: 0.5) == nil && space.model.trace.value(at: 0.05) == 20)
        #expect(space.model.macRows.map(\.isGap) == [true, false, false])
    }
    @Test func underHalfReadGivesNoAnswer() {
        let few = MacDay(mac: "Pro", from: at(0), to: at(60), room: (0...20).map { SeriesPoint(at: at(Double($0)), value: 0) } + [SeriesPoint(at: at(21), value: nil)])
        #expect(few.ready.finding.sign == .unknown)
        let most = MacDay(mac: "Pro", from: at(0), to: at(60), room: (0...60).map { SeriesPoint(at: at(Double($0)), value: 0) })
        #expect(most.ready.finding.sign != .unknown && most.ready.model.rows.first?.spans.last?.mark == .room)
    }
    @Test @MainActor func longPeriodsAreAskedForInPieces() { let p = DashReads.pieces(at(0), at(24 * 60 + 6)); #expect(p.count == 4 && p.first?.from == at(0) && p.last?.to == at(24 * 60 + 6)); #expect(zip(p, p.dropFirst()).allSatisfy { $0.to == $1.from }) }
    @Test func memoryIsCountedAsMacOSDoes() { #expect(Figures.memory(34_359_738_368) == "32 GB" && Figures.memory(17_179_869_184) == "16 GB" && Figures.memory(1_610_612_736) == "1.5 GB" && Figures.memory(524_288_000) == "500 MB") }
    @Test func justUnderAMinimumDoesNotReadAsTheMinimum() { #expect(DashWords.size(14_600_000_000) == "14.6 GB" && DashWords.size(15_000_000_000) == "15 GB" && DashWords.size(340_200_000_000) == "340 GB") }

    // MARK: Pages
    @Test @MainActor func overviewPutsTheUrgentFirst() throws {
        let p = DashPreview.trouble.store.overview; #expect(!p.alerts.isEmpty && p.alerts.contains { !$0.items.isEmpty }); #expect(p.agents.first?.state == .waiting); #expect(p.agents.contains { $0.route == "Codex CLI in T3 Code" })
        // An agent waiting for an answer, or quiet for ten minutes, is not working, in the title, on the Mac’s tile and in the table alike.
        let t = DashPreview.trouble.store; #expect(Dictionary(uniqueKeysWithValues: t.overview.macs.map { ($0.id, $0.working) }) == ["pro": 1, "mini": 2, "air": 0] && t.shell.subtitle.hasPrefix("3 agents working"))
        // A problem on another Mac or with one agent opens that very one.
        if let a = t.overview.alerts.first(where: { $0.fix == .dashboard && $0.mac != nil }) { t.show(a); #expect(a.agent != nil ? t.place.agent == a.agent : t.place.mac == a.mac) }
        #expect(p.macs.last?.isLive == false && p.macs.last?.steps == nil); #expect(p.limits.count <= 4 && p.limits.first?.meter?.used != nil)
        // The accounts stand as in the menu: what is lost first is first, and one that was not read is last.
        let known = p.limits.map { $0.meter?.current != nil }; #expect(known == known.sorted { $0 && !$1 })
    }
    @Test @MainActor func nothingKnownIsNotNothingWrong() {
        // A Mac that is away says so on its own row, and requests nobody could read are said at the top.
        let quiet = DashPreview.overview.store.overview; #expect(quiet.macs.last?.title == "Air" && quiet.macs.last?.isLive == false && quiet.macs.last?.way.isEmpty == false)
        let down = DashPreview.down.store; #expect(down.shell.isDown && down.shell.items == 0); #expect(down.overview.agents.isEmpty && !down.overview.knowsAgents); #expect(DashPreview.reading.store.overview.phase == .reading)
    }
    @Test @MainActor func everyAccountIsThereOnceWithItsLine() throws {
        let s = DashPreview.accounts.store, p = s.accounts, all = p.rows.map(\.id); #expect(Set(all).count == all.count && all.count == s.model.fleet?.accounts.count)
        #expect(!p.answer.isEmpty && p.chosen != nil && p.rows.contains { $0.line?.isEnough == true })
        s.show(account: "claude/a", meter: "week")
        let it = try #require(s.accounts.allowance)
        #expect(it.kind == .week && it.points.count > 1 && it.used == s.accounts.meter?.used)
        #expect(it.hue == s.accounts.chosen?.week?.hue)
        #expect(s.reading.names.contains("usage/claude/a/5h") && p.rows.allSatisfy { r in r.meter?.allowance == nil || s.reading.names.contains(AccountsPicture.series(r.id, r.meter!.id)) })
        s.show(account: "claude/gone"); #expect(s.accounts.isGone)
    }
    @Test @MainActor func theAnswerSaysWhatIsLeftOverAndWhose() {
        let nine = DashPreview.nine.store.accounts; #expect(nine.rows.count == 9 && nine.answer.contains(nine.rows[0].account.name) && !nine.under.isEmpty)
        // The headline and the large chart are of one account and one limit until somebody picks another.
        for q in [DashPreview.accounts, .nine] { let o = q.store, a = o.accounts, said = AccountsPicture.answer(DashFacts(o.model, now: o.clock())?.panel.accounts ?? [], now: o.clock()) { AccountsPicture.line($0, o.reads) }; #expect(a.meter?.id == a.chosen?.meter?.id && a.meter != nil && a.isSaid == said.saysUnused, "\(q)")
            if said.account != nil { #expect(a.answer.contains(a.chosen?.account.name ?? "?") && said.account == a.chosen?.id && said.meter == a.meter?.id, "\(q): \(a.answer), \(a.chosen?.account.name ?? "?"), \(a.meter?.id ?? "?")") } }
        #expect(nine.isSaid)
        #expect(DashPreview.full.store.accounts.answer == AccountsWords.allFull); #expect(DashPreview.one.store.accounts.answer == AccountsWords.allOnTrack)
        #expect(AccountsPicture.answer([], now: Date()) { _ in nil }.text == PanelWords.noReading)
    }
    @Test @MainActor func usageFollowsWhatIsPicked() throws {
        let s = DashPreview.usage.store; #expect(s.place.group == .project && s.usage.rows?.count == 6 && !s.usage.isOld); #expect(UsagePicture.Measure.allCases.allSatisfy { s.usage.changes[$0]?.isEmpty == false }); #expect(!s.usage.isPartial && s.usage.cover.isEmpty && !s.ranges.contains(.reset)); #expect(s.usage.rows?.first?.title == "Film Cutter")
        s.only(s.usage.rows![0]); #expect(s.place.filters.count == 1 && s.place.group == .chat && s.query.project == "project/pr_1"); #expect(s.usage.rows == nil && s.usage.isOld)   // the old figures stay, dimmed, until the new ones come
        s.back(); #expect(s.place.filters.isEmpty && !s.usage.isOld && s.canGoForward)
        s.only(s.usage.bars.last!); #expect(s.query.range == .custom && s.query.from == s.place.day?.lowerBound); s.keep(first: 0); #expect(s.query.range == .days7 && s.place.day == nil)
    }
    /// All of it, a project, one of its chats: each step is a place to come back to, and the helper is asked for exactly that.
    @Test @MainActor func aProjectLeadsToItsChatsAndToOneChat() {
        let s = DashPreview.oneChat.store; #expect(s.place.filters.map(\.group) == [.project, .chat] && s.query.chat == "c2" && s.query.project == "project/pr_1" && s.place.group == .model && s.usage.rows?.count == 2)
        s.keep(first: 1); #expect(s.place.filters.map(\.group) == [.project] && s.place.group == .chat && s.query.chat == nil); s.remove(nil); #expect(s.place.filters.isEmpty && s.place.group == .project)
    }
    @Test func modelsAreCalledWhatTheirMakersCallThem() {
        for (id, name) in ["claude-opus-5-5": "Claude Opus 5.5", "claude-haiku-5": "Claude Haiku 5", "claude-sonnet-4-5-20250929": "Claude Sonnet 4.5", "claude-3-5-sonnet-20241022": "Claude 3.5 Sonnet", "gpt-6.3-astra": "GPT-6.3 Astra", "gemini-3.5-pro": "Gemini 3.5 Pro", "o3": "o3", "claude-opus-5-5[1m]": "claude-opus-5-5[1m]", "my/model-7b": "my/model-7b"] { #expect(ModelNames.name(id) == name) }
        #expect(ModelNames.short(["claude-sonnet-4-5", "claude-sonnet-4-5-20250929", "gpt-6"]) == ["claude-sonnet-4-5": "claude-sonnet-4-5", "claude-sonnet-4-5-20250929": "claude-sonnet-4-5-20250929", "gpt-6": "GPT-6"])
    }
    /// The lines add up to the figures beside them, the first is all of it, and a thing keeps its colour in the chart and in the table.
    @Test @MainActor func theLinesAreTheFigures() throws {
        for q in [DashPreview.usage, .cost, .byApp, .hours, .counting] { let p = q.store(at: ChartSamples.now).usage; for m in UsagePicture.Measure.allCases {
            let l = p.all(m), whole = try #require(l.first); #expect(whole.id == "all" && abs(whole.total - p.values[m]!) <= max(2, p.values[m]! * 0.001), "\(q) \(m)")
            let parts = p.running(m), sum = try #require(p.values[m]), peak = try #require(parts.map(\.total).max())
            #expect(parts.count > 1 && parts.allSatisfy { $0.role == .main && $0.id != "all" })
            #expect(abs(parts.reduce(0) { $0 + $1.total } - sum) <= max(2, sum * 0.01), "\(q) \(m)")
            #expect(peak / RunningChart.scale(peak).top > 0.6)
            #expect((l + parts).allSatisfy { x in zip(x.points, x.points.dropFirst()).allSatisfy { $0.x < $1.x && $0.y <= $1.y } && (x.points.last?.x ?? 0) <= 1 }); #expect(abs(p.value(m, at: 1) - whole.total) < 2)
            #expect(l.filter { $0.role == .compare }.count == (p.isPartial ? 0 : 1))
        } }
        // The table stands in the order of the figure that is chosen, and its shares are of that figure.
        for m in UsagePicture.Measure.allCases { let r = try #require(DashPreview.byModel.store.usage.rows(by: m)); #expect(zip(r, r.dropFirst()).allSatisfy { $0.values[m]! >= $1.values[m]! } && abs(r.reduce(0) { $0 + $1.share } - 1) < 0.02) }
        // One colour for each thing: in the table, in the lines, in every day and at every moment of a replay. Grey is only what has no name, and the line of all the others.
        for q in [DashPreview.usage, .byApp, .byModel, .cost, .days] { let u = q.store.usage; #expect(!u.inks.isEmpty, "\(q)")
            for m in UsagePicture.Measure.allCases {
                let rest = try #require(u.rows(by: m)); for r in rest { #expect(r.ink == u.inks[r.id] && (r.ink == ProjectInk.others) == r.id.isEmpty, "\(q) \(m) \(r.id)") }
                for x in u.ends { for r in try #require(u.rows(by: m, at: x)) { #expect(r.ink == u.inks[r.id], "\(q) \(m) \(r.id) at \(x)") } }
                for l in u.running(m) where l.role == .main { #expect(l.colour == u.inks[l.id] ?? ProjectInk.others) }
                for i in u.bars.indices { for part in u.stack(i, m) { #expect(part.ink == u.inks[part.id] ?? (part.id == "total" ? .primary : ProjectInk.others)) } }
            }
        }
        let many = ProjectInk.of((0..<16).map { "project \($0)" }); #expect(Set(many.values).count == 16 && !many.values.contains(ProjectInk.others))
        let p = DashPreview.usage.store.usage; for l in p.parts { #expect(p.rows?.first { $0.id == l.id }?.ink == l.ink) }; #expect(Set(p.running(.new).map(\.colour)).count == 5)
        #expect(ProjectInk.of(["a", "b"])["a"] == ProjectInk.of(["a"])["a"])
    }
    /// Any two colours of projects can be told apart, light and dark, and by red-green blind eyes.
    @Test func projectColoursAreFarApart() {
        func seen(_ hex: UInt32, _ m: [[Double]]) -> Lab {
            func lin(_ v: UInt32) -> Double { let v = Double(v & 255) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            func byte(_ v: Double) -> UInt32 { let v = min(1, max(0, v)); return UInt32((255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)).rounded()) }
            let c = [lin(hex >> 16), lin(hex >> 8), lin(hex)], o = m.map { r in zip(r, c).reduce(0) { $0 + $1.0 * $1.1 } }; return Lab(byte(o[0]) << 16 | byte(o[1]) << 8 | byte(o[2]))
        }
        // Machado, Oliveira and Fernandes 2009, at full strength.
        let plain = [[1.0, 0, 0], [0, 1, 0], [0, 0, 1]], deutan = [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]], protan = [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]]
        for all in [ProjectInk.inks.map(\.light), ProjectInk.inks.map(\.dark)] { for i in all.indices { for j in all.indices where j > i {
            #expect(seen(all[i], plain).apart(seen(all[j], plain)) >= 0.15, "\(i) \(j)"); for m in [deutan, protan] { #expect(seen(all[i], m).apart(seen(all[j], m)) >= 0.08, "\(i) \(j)") }
        } } }
    }
    @Test @MainActor func aCountInProgressSaysSoAndNeverShowsNothing() {
        let some = DashPreview.counting.store.usage; #expect(some.isPartial && some.isCounting && !some.isUncounted); #expect(some.cover.last?.word == DashWords.noFigures)
        let none = DashPreview.uncounted.store.usage; #expect(none.isUncounted && none.total == PanelWords.notCounted && none.chats == nil); #expect(none.bars.allSatisfy { $0.tokens == nil && $0.usd == nil })
        let s = DashPreview.usage.store; s.pick(group: .account); #expect(s.usage.rowsNote != nil && s.usage.rows?.last?.title == "Account not known")
    }
    @Test func modelRowsUseTheHelpersTitle() {
        let id = "claude-opus-4-5-20990101", f = UsageFigures(tokens: .init(output: 1))
        let rows = [UsageRow(id: id, title: id, figures: f, share: 0.5), UsageRow(id: "gemini-4-neon", title: "Gemini Neon", figures: f, share: 0.5)]
        let r = UsageReport(query: .init(.days7, by: .model), from: at(0), to: at(1440), zone: "UTC", hourly: false, total: f, rows: rows)
        let p = UsagePicture(r, rows: rows, left: 0, group: .model, isOld: false, problem: nil, isDown: false, me: nil, now: at(1440))
        #expect(p.rows?.map(\.title) == ["Claude Opus 4.5", "Gemini Neon"], "its title from the helper, and an ID without one as its maker writes it")
    }

    @Test func outsideChatFiles() throws {
        var o = UsageOutside()
        func picture(_ outside: UsageOutside, included: Bool? = nil) -> UsagePicture {
            var r = UsageReport(query: .init(.days7), from: at(0), to: at(1440), zone: "UTC", hourly: false, total: .init(), coverage: .init([]))
            r.outside = outside; r.outsideIncluded = included
            return UsagePicture(r, rows: [], left: 0, group: .model, isOld: false, problem: nil, isDown: false, me: nil, now: at(1440))
        }
        o.edge = 1
        #expect(picture(o).outside == nil)
        o.edgeFigures.tokens.output = 1
        #expect(picture(o).outside?.notes.contains(DashWords.outsideEdge(1)) == true)
        o = UsageOutside(); o.chats = 1; o.total.output = 50
        #expect(picture(o).outside == nil)
        o.unread = 1
        #expect(picture(o).outside?.notes.contains("1 chat is left out for now because its files are still being read.") == true)
        o.unread = 0; o.searches = 2
        o.figures = .init(tokens: .init(output: 20), cost: .init(usd: 12, priced: 20))
        o.models = [.init(id: "amber", title: "Amber", figures: o.figures, share: 1)]
        let one = try #require(picture(o).outside)
        #expect(one.heading.title == "Claude Code use outside chat files" && one.heading.tokens == "20 tokens")
        #expect(one.heading.cost == PanelWords.cost(o.figures.cost) && one.models.isEmpty)
        #expect(picture(o, included: true).outside?.notes.first == say("Usage.outside.included"))
        #expect(one.notes == [DashWords.outsideAbout, "1 Claude Code chat compared · 2 web searches in these chats", "Effort and speed for this work are not known."])
        o.models.append(.init(id: "opal", title: "Opal", figures: .init(), share: 0))
        o.edge = 2; o.unread = 1
        let many = try #require(picture(o).outside)
        #expect(many.models.map(\.title) == ["Amber", "Opal"] && many.models.first?.tokens == "20 tokens")
        #expect(many.notes == Array(one.notes.prefix(2)) + [DashWords.outsideEdge(2), DashWords.outsideUnread(1), DashWords.outsideSettings])
    }
    @Test func aRunningCostIsUnknownUntilTheFirstPriceAndThenTheLeast() throws {
        let none = UsageFigures(tokens: .init(newInput: 10), cost: .init(unpriced: 10)), some = UsageFigures(tokens: .init(newInput: 10), cost: .init(usd: 3, priced: 10))
        var all = none; all += some
        let bars = [none, some].enumerated().map { i, f in UsageBar(from: at(1440 * Double(i)), to: at(1440 * Double(i + 1)), figures: f, parts: [.init(provider: .claude, figures: f)]) }
        let p = UsagePicture(UsageReport(query: .init(.days7), from: at(0), to: at(2880), zone: "UTC", hourly: false, total: all, bars: bars), rows: [], left: 0, group: .model, isOld: false, problem: nil, isDown: false, me: nil, now: at(9000))
        let line = try #require(p.all(.cost).first)
        for (x, c) in [(0.5, none.cost), (1.0, all.cost)] { #expect(p.text(.cost, at: x) == PanelWords.costWords(c) && p.text(line, .cost, at: x) == PanelWords.costWords(c)) }
        #expect(p.text(.cost, at: 0) == UsagePicture.Measure.cost.text(0) && p.text(.cost, at: 0.5) != UsagePicture.Measure.cost.text(0)); #expect(p.text(.tokens, at: 0.5) == "10" && p.text(line, .tokens, at: 0.5) == nil)
    }
    /// The exit of a chat that left no file is use, but no chat that was counted.
    @Test func aProviderWithoutACountedChatIsNotGivenOne() {
        let f = UsageFigures(tokens: .init(newInput: 10), cost: .init(usd: 1, priced: 10), requests: 1); var all = f; all += f; all.chats = 1
        let bar = UsageBar(from: at(0), to: at(1440), figures: all, parts: [.init(provider: .claude, figures: f), .init(provider: .codex, figures: f)])
        let r = UsageReport(query: .init(.days7), from: at(0), to: at(1440), zone: "UTC", hourly: false, total: all, bars: [bar])
        #expect(UsagePicture.sources(r).map(\.figures.chats) == [nil, nil])
    }
    @Test func aDayCountedInPartIsMarked() throws {
        func f(_ n: Int) -> UsageFigures { UsageFigures(tokens: UsageTokens(newInput: n)) }
        let bars = [UsageBar(from: at(0), to: at(1440), figures: f(0), parts: [], counted: false), UsageBar(from: at(1440), to: at(2880), figures: f(50), parts: [], counted: false), UsageBar(from: at(2880), to: at(4320), figures: f(0), parts: [], counted: true)]
        let p = UsagePicture(UsageReport(query: .init(.days7), from: at(0), to: at(4320), zone: "UTC", hourly: false, total: f(50), previous: nil, bars: bars, rows: [], coverage: UsageCoverage([])), rows: [], left: 0, group: .model, isOld: false, problem: nil, isDown: false, me: nil, now: at(9000))
        #expect(p.bars.map(\.tokens) == [nil, 50, 0] && p.bars.map(\.isPart) == [false, true, false])
    }
    @Test @MainActor func whatStoppedAgentsIsQuotedAndNeverMissing() {
        let s = DashPreview.blocked.store; #expect(s.agents.stops.count == 2 && s.agents.stops.allSatisfy { $0.text.hasPrefix("“") }); #expect(s.agents.stops.first?.fix != nil && s.agents.stops.first?.after == .again && s.agents.stops.last?.after == nil)
        // Many runs stopped by one thing do not show that a fix failed: only a report after the latest fix does.
        let t = Date(); s.reads.keep(stops: [BlockedGroup(id: "x", mac: "pro", text: "It stops", command: nil, fix: "Do this", fixBy: "claude", fixAt: t, count: 2, runs: 2, cameBack: true, by: ["claude"], projects: [], firstAt: t.addingTimeInterval(-900), lastAt: t.addingTimeInterval(-60))], on: nil, .week); s.draw()
        #expect(s.agents.stops.first?.after == .notChecked && s.agents.stops.first?.count == 2 && s.agents.stops.first?.runs == 2); s.pick(days: .month); #expect(s.agents.isReading)
    }
    @Test @MainActor func pausedCopiesAreNotSwitchedOff() {
        let on = DashPreview.history.store.history.own, off = DashPreview.copiesOff.store.history.own, paused = DashPreview.copiesPaused.store.history.own
        #expect(on?.state == "Checked" && on?.canCopy == true && on?.facts.contains { $0.id == DashWords.nextCopy } == true)
        #expect(off?.state == "Off" && off?.isOn == false && off?.isPaused == false && off?.canCopy == false)
        #expect(paused?.state == "Paused" && paused?.isOn == true && paused?.isPaused == true && paused?.canCopy == false && paused?.notes.first?.text.hasPrefix(String(say("Dash.notCopiedSince", "\u{1}", "").prefix { $0 != "\u{1}" })) == true)
        // What is not covered yet is said in every state, so an empty list is never read as "you have none".
        for o in [on, off, paused] { #expect(o?.notes.contains { $0.text == DashWords.notKept } == true) }
        // This Mac's copies are described once.
        #expect(DashPreview.history.store.history.copies.contains { $0.id == "pro|backup" } == false && DashPreview.history.store.history.copies.contains { $0.id == "mini|backup" })
        #expect(DashPreview.copiesPaused.store.reads.copies?.value?.job?.state == "checked")
    }
    @Test @MainActor func savedChatsAreSearchedOnTheirOwn() {
        let s = DashPreview.saved.store; #expect(s.history.isSaved && s.history.hits?.map(\.id) == ["v_1", "v_2"] && s.history.hits?.first?.under.contains("2 versions") == true)
        s.reads.keep(saved: HistoryFound(items: [], complete: false)); s.draw(); #expect(!s.history.isWhole && s.history.hitsNote == DashWords.savedPartial)
        s.reads.keep(saved: HistoryFound()); s.draw(); #expect(s.history.isWhole && s.history.hitsNote == DashWords.notKept)
    }
    @Test @MainActor func aSearchCutShortNeverSaysNoneFound() {
        let s = DashPreview.messages.store; #expect(s.history.hits?.count == 2 && s.history.isWhole); s.reads.keep(hits: [], isPartial: true); s.draw(); #expect(s.history.hits?.isEmpty == true && !s.history.isWhole && s.history.hitsNote == DashWords.searchPartial); s.reads.keep(hits: []); s.draw(); #expect(s.history.isWhole && s.history.hitsNote == DashWords.searchedWhat)
    }
    /// A click on a notification picks the first that still waits, even past the first three, and says what became of the rest.
    @Test @MainActor func aNotificationOpensAtItsRequest() {
        let s = DashPreview.review.store, r = s.reviewed
        #expect(s.page == .overview && r?.first?.hasSuffix("/q4") == true && s.model.notices.review == nil && s.overview.alerts.first { !$0.items.isEmpty }?.items.count == 4)
        #expect(s.reviewNotes.count == 1 && s.reviewNotes[0].hasPrefix(DashWords.requestUnknown) && s.overview.snoozed.count == 1 && s.reviewSnoozed.map(\.row) == s.overview.snoozed.map(\.row) && s.reviewSnoozed[0].until?.hasPrefix("Snoozed until ") == true)
        s.go(.macs); #expect(s.reviewed == nil && s.reviewNotes.isEmpty)
    }
    @Test @MainActor func aSilentMacShowsNoFigures() {
        let s = DashPreview.mac.store; #expect(s.macs.isLive && s.macs.left.count == 2 && s.macs.measure == .swap); #expect(s.macs.suspect != nil && s.macs.fails.first?.answer == .no && s.macs.fails.first?.next != nil)
        #expect(s.macs.lines.count == 3 && s.macs.lines.last?.free == "Unknown"); s.open(mac: "air"); #expect(!s.macs.isLive && s.macs.facts.isEmpty && s.macs.gauges.isEmpty && s.macs.awake == nil && s.macs.day.measures.allSatisfy { $0.now(s.macs.day.to) == nil })
        #expect(DashPreview.fit.store.macs.lines.map(\.room) == ["Unavailable", "Ready", "Unknown"]); #expect(DashPreview.fit.store.macs.lines[0].reason.contains("minimum"))
    }
    @Test @MainActor func aDriveUnderItsMinimumComesFirst() {
        let p = DashPreview.driveOpen.store.macs.storage; #expect(p.drives.count > 1); #expect(p.chosen?.id == p.drives[0].id && p.space?.model.trace.isEmpty == false)
        #expect(DashPreview.history.store.history.copies.contains { $0.details.contains("No reply on any route") }); #expect(DashPreview.history.store.history.silent?.contains("Air") == true)
    }
    @Test @MainActor func hiddenMeansNoWork() async {
        let m = AppModel(socket: "/nowhere.s"), s = DashStore(model: m); s.seen(true); s.seen(false); m.fleet = DashPreview.fleet(Date(), trouble: false); s.draw(); #expect(!s.shell.hasFleet); await s.follow(); s.seen(true); #expect(s.shell.hasFleet)
    }

    // MARK: Overview adds up, and Macs stand by their room
    @Test @MainActor func aFullDriveIsALineAndNoNeed() throws {
        let s = DashPreview.overview.store, i = try #require(s.model.fleet?.macs.firstIndex { $0.id == "pro" }), d = try #require(s.model.fleet?.macs[i].drives.firstIndex { $0.kind == .internal })
        s.model.fleet!.macs[i].drives[d].freeBytes = 14_000_000_000; s.draw(force: true)
        #expect(!s.overview.alerts.contains { $0.issue == .space } && s.overview.low.map(\.id) == ["pro"] && s.shell.items == s.overview.needs.count)
        s.model.fleet!.macs[i].drives[d].freeBytes = 900_000_000; s.draw(force: true); #expect(s.overview.alerts.contains { $0.issue == .space })
        let mini = try #require(s.overview.macs.first { $0.id == "mini" }); s.freeSpace(on: mini); #expect(s.part == .compare && s.place.mac == "mini" && s.openParts.contains("drives"))
    }
    @Test @MainActor func theRunningTotalEndsAtTheFigure() {
        let s = DashPreview.overview.store; s.workSpan = .week; let w = s.overview.work
        #expect(w.span == .week && w.measure == .tokens && w.lines.count > 1 && RunningChart.isEnough(w.lines) && w.ticks.count >= 6)
        #expect(Int(w.lines.reduce(0) { $0 + $1.total }) == w.tokens)
        for l in w.lines { #expect(zip(l.points, l.points.dropFirst()).allSatisfy { $0.x <= $1.x && $0.y <= $1.y } && l.points.allSatisfy { (0...1).contains($0.x) }) }
        s.workMeasure = .chats; let c = s.overview.work; if c.canDrawChats { #expect(c.measure == .chats && Int(c.lines.reduce(0) { $0 + $1.total }) == c.chats) }
    }
    @Test @MainActor func theMacWithMostRoomIsFirstAndAnAwayOneLast() {
        let s = DashPreview.mac.store; #expect(s.macs.macs.map(\.id) == ["mini", "pro", "air"] && s.macs.macs.map(\.steps) == [1, 2, nil] && s.macs.look?.id == "pro")
    }
    @Test @MainActor func aNoteInICloudSaysHowAnAwayMacIs() throws {
        let air = try #require(DashPreview.mail.store.macs.look); #expect(!air.isLive && air.steps == nil && air.answer == .unknown && air.working == 1 && air.way.hasPrefix(say("Home.wayMail")))
        #expect(DashPreview.mail.store.macs.macs.first?.id == "mini" && MacNow.answer(DashPreview.mail.store.macs.macs)?.contains("mini") == true)
    }
    @Test @MainActor func aMacIsRenamedWhereItStands() async {
        let s = DashPreview.mac.store; #expect(await s.rename(mac: "mini", to: "Studio")); #expect(s.macs.macs.first?.title == "Studio"); #expect(await s.rename(mac: "mini", to: "")); #expect(s.macs.macs.first?.title == "Mac mini")
    }
    // MARK: All Macs, then one
    @Test @MainActor func allMacsComeFirstAndKeepTheirOrder() throws {
        let s = DashPreview.macs.store, p = s.macs; #expect(p.look == nil && p.tabs.map(\.id) == ["pro", "mini", "air"] && p.sums.map(\.id) == ["mini", "pro", "air"])
        #expect(p.answer?.contains("mini") == true && p.sumLines.map(\.id) == ["mini", "pro"] && p.sumLines.allSatisfy(\.isCount) && Set(p.sumLines.map(\.ink)).count == 2)
        // Every live Mac says the same things in the same order. One that is away has no figures, and no zero.
        #expect(p.sums.prefix(2).allSatisfy { $0.bars.map(\.id) == ["cpu", "pressure", "space"] && $0.bars.allSatisfy { $0.share != nil } } && p.sums[2].bars.isEmpty && p.sums[2].agents.isEmpty)
        #expect(s.reading.names == ["agents/pro", "agents/mini", "agents/air"]); s.pick(measure: .pressure); #expect(s.reading.names == ["pressure/pro", "pressure/mini", "pressure/air"] && s.macs.sumLines.allSatisfy { $0.top == 100 })
    }
    @Test @MainActor func aMacIsOpenedAndLeftAndTheChoiceIsKept() {
        let s = DashPreview.macs.store
        s.step(1); #expect(s.macs.look?.id == "pro" && s.macSide == 1); s.step(1); s.step(1); #expect(s.macs.look?.id == "air"); s.step(1); #expect(s.macs.look == nil && s.macSide == -1); s.step(-1); #expect(s.macs.look?.id == "air")
        s.show(tab: 2); #expect(s.macs.look?.id == "mini"); s.show(tab: 7); #expect(s.macs.look?.id == "mini")
        s.go(.accounts); s.go(.macs); #expect(s.macs.look?.id == "mini"); s.show(tab: 0); #expect(s.macs.look == nil); s.back(); #expect(s.macs.look?.id == "mini")
        s.go(.accounts); s.step(1); #expect(s.part == .tokens); s.step(1); #expect(s.part == .limits)
        // From another page a Mac opens at once.
        s.go(.overview); s.open(mac: "pro"); #expect(s.part == .compare && s.macs.look?.id == "pro")
    }
    @Test @MainActor func oneMacNeedsNoChoice() { let s = DashPreview.alone.store; #expect(s.macs.tabs.count == 1 && s.macs.look?.id == "pro" && !s.macs.isGone); s.step(1); s.show(tab: 0); #expect(s.macs.look?.id == "pro") }
    @Test @MainActor func aMacThatHasGoneLeadsToAll() { let s = DashPreview.macs.store; s.open(mac: "sold"); #expect(s.macs.look == nil && s.macs.isGone && s.macs.sums.count == 3) }
    @Test @MainActor func everyMacAnswersAJob() {
        let p = DashPreview.fit.store.macs; #expect(p.sums.map(\.fit?.answer) == [.yes, .no, .unknown] && p.answer == say("Macs.fitsOne", "mini", DashWords.gigabytes(60)) && p.sums[1].fit?.reason.contains("minimum") == true)
        let s = DashPreview.fit.store; s.reads.keep(fit: .init(gigabytes: 900, answers: ["pro": "no", "mini": "no"], reasons: [:])); s.draw(); #expect(s.macs.answer == say("Macs.fitsNone", DashWords.gigabytes(900))); s.clearFit(); #expect(s.macs.answer?.contains("mini") == true && s.macs.sums.allSatisfy { $0.fit == nil })
    }
    @Test @MainActor func theQuietOneSaysSo() { let a = DashPreview.mac.store.macs; #expect(a.look?.working == 2 && a.agents.filter(\.isWorking).count == 2 && a.agents.last?.detail.contains(PanelWords.quiet(PanelWords.span(1320))) == true) }
    @Test @MainActor func theDriveAndItsRowAgree() { let p = DashPreview.driveOpen.store.macs.storage; #expect(p.space?.last != nil && p.space?.finding.sign == Sign.none && p.space?.due != nil) }
    @Test @MainActor func thePointerFigureLiesOnTheLine() throws {
        let l = DashPreview.memory.store.macs.line; for x in [0.1, 0.31, 0.62, 0.7, 1] { if let p = l.place(at: x) { #expect(l.value(at: x) == p.y && l.dot(at: x) == p && l.runs.contains { $0.contains { $0.y == p.y } }) } }
        #expect(l.now.map(l.words) == "89%")
    }
    private func same(_ a: Color, _ b: Color) -> Bool { a.resolve(in: .init()) == b.resolve(in: .init()) }
    /// A Mac has one colour, made from the owner's order and not from who is busiest: on its card, in the row and the line of all Macs, and on its own page.
    @Test @MainActor func aMacKeepsItsColour() throws {
        let one = DashPreview.mac.store.macs; #expect(same(one.line.ink, Hue.mac.solid) && !one.dayRows.isEmpty && one.dayRows.allSatisfy { same($0.line.ink, one.line.ink) })
        for q in [DashPreview.macs, .memoryAll, .five] {
            let s = q.store, all = s.macs; #expect(!all.sumLines.isEmpty && Set(all.sums.map(\.ink)).count == all.sums.count)
            for l in all.sumLines { #expect(all.sums.first { $0.id == l.id }?.ink == l.ink) }
            s.open(mac: "mini"); let mini = s.macs; #expect(all.sums.first { $0.id == "mini" }?.ink == mini.line.ink && !same(mini.line.ink, Hue.mac.solid) && mini.dayRows.allSatisfy { $0.line.ink == mini.line.ink })
        }
        let s = DashPreview.memoryAll.store.macs; #expect(!same(s.sumLines[0].ink, s.sumLines[1].ink) && s.sumLines.map(\.id) == s.macs.map(\.id).filter { id in s.sumLines.contains { $0.id == id } })
        for l in s.sumLines { let i = try #require(s.tabs.firstIndex { $0.id == l.id }); #expect(l.ink == MacInk.colour(i)) }
    }
    /// The line of a count never lies on the uppermost rule, and half of the scale is a whole number.
    @Test func aCountHasAirOverIt() { for n in 1...90 { let t = DayLine.countTop(Double(n)); #expect(t > Double(n) && t.truncatingRemainder(dividingBy: 2) == 0 && t <= max(2, Double(n) * 2), "\(n): \(t)") } }
    /// The free space is asked in GB, so every card and every row says it so.
    @Test @MainActor func theFreeSpaceIsThereWithManyMacs() { for q in [DashPreview.macs, .five, .nineMacs] { for s in q.store.macs.sums where s.now.isLive { #expect(s.bars.last?.short?.isEmpty == false && s.bars.last?.under?.contains(s.bars.last!.short!) == true) } } }
    @Test @MainActor func agentsOnOneProjectAreOneName() { let m = DashPreview.macs.store.macs.sums.first { $0.id == "mini" }; #expect(m?.agents.count == 2 && m?.groups.count == 1 && m?.groups.first?.all.count == 2) }
    /// Ten Macs in one chart: no two look the same, and none is grey.
    @Test func tenMacsAreToldApart() { for (a, b) in (0..<10).flatMap({ a in (0..<a).map { (a, $0) } }) { #expect(MacInk.colour(a) != MacInk.colour(b) || MacInk.isDashed(a) != MacInk.isDashed(b), "\(a) \(b)") }; #expect(!(0..<5).contains { MacInk.isDashed($0) }) }
    @Test func aDayLineLeavesSilenceOut() {
        let l = DayLine(id: "memory", points: pts(stride(from: 0.0, to: 1440, by: 3).map { ($0, $0 > 600 && $0 < 720 ? nil : 50) }), from: at(0), to: at(1440))
        #expect(l.runs.count == 2 && l.isEnough && l.value(at: 0.2) == 50 && l.value(at: 11.0 / 24) == nil)
        #expect(!DayLine(id: "memory", points: pts([(1435, 20), (1438, 30)]), from: at(0), to: at(1440)).isEnough)
    }

    // MARK: Moving about
    /// The Settings window has what is about the app itself, and nothing twice. Everything else is in the main window: the extras in the sidebar, the rest one click from the page it is about.
    @Test @MainActor func everyPageOfChoicesIsInOnePlace() {
        #expect(SettingsTab.window == [.general, .menubar, .colours, .notifications, .agents, .permissions, .about])
        #expect(Set(SettingsTab.window) == Set(SettingsTab.allCases.filter { $0.home == nil }))      // a page that is no tab has a home, so none is lost
        let homes = SettingsTab.allCases.compactMap(\.home); #expect(Set(homes).count == homes.count && homes.allSatisfy { $0.settings?.home == $0 })
        #expect(DashPage.extras.map(\.settings) == [.vpn, .awake, .speed, .stats, .connections]); #expect(DashPage.main.allSatisfy { $0.settings == nil })
        #expect(DashPage.main.compactMap(\.door) == [.historySettings, .macSettings, .providerSettings] && DashPage.main.allSatisfy { $0.door?.page ?? $0 == $0 })
        #expect(Set(homes) == Set(DashPage.extras.map(\.home) + DashPage.main.compactMap(\.door)))      // each has a way to it
        #expect(DashPage.extras.allSatisfy { $0.title == $0.settings!.title && $0.home.windowTitle == $0.title && !$0.title.isEmpty })
    }
    /// A link keeps its name, wherever the page is now. The panel, a notification, the set-up and `MacAgentHelper` all use these names.
    @Test @MainActor func anOldLinkOpensTheNewPlace() {
        let s = DashPreview.overview.store; var opened: [String] = []; let was = SettingsLinker.opener; SettingsLinker.opener = { opened.append($0) }; defer { SettingsLinker.opener = was }
        for (link, at) in [("storage", DashPart.historySettings), ("backups", .historySettings), ("accounts", .providerSettings), ("macs", .macSettings), ("vpn", .vpn), ("awake", .awake), ("speed", .speed), ("stats", .stats), ("connections", .connections)] as [(String, DashPart)] {
            s.go(.overview); s.openSettings(link); #expect(s.part == at && opened.isEmpty, "\(link)")
            let m = AppModel.preview(); #expect(AppRoots.goes(to: link, m) && DashStore.kept(for: m).part == at, "\(link)")
        }
        s.go(.overview); for link in ["general", "menubar", "colours", "agents", "permissions"] { s.openSettings(link); #expect(!AppRoots.goes(to: link, .preview())) }
        #expect(opened == ["general", "menubar", "colours", "agents", "permissions"] && s.part == .now && !AppRoots.goes(to: "", .preview()) && !AppRoots.goes(to: "setup", .preview()))
        s.fix(.settings("setup")); #expect(opened.last == "setup" && s.part == .now)
        s.testSpeed(of: "mini"); #expect(s.page == .speed && s.extras.mac == "mini")
        // Back leaves the choices again, and so does the page's own row.
        s.go(.macs); s.go(DashPart.macSettings); #expect(s.page == .macs && s.part.windowTitle == s.part.title); s.go(.macs); #expect(s.part == .compare)
        s.go(DashPart.tokens); s.go(DashPart.providerSettings); s.back(); #expect(s.part == .tokens); s.go(DashPart.providerSettings); s.go(.accounts); #expect(s.part == .tokens)
        #expect(SettingsNavigator.shared.tab.home == nil)
    }
    @Test func theVersionSaysItsBuild() { let w = AppVersion.words(["CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "202612271627"]); #expect(w.contains("1.2.0") && w.contains("202612271627")) }
    /// A VPN that was never set up is off, and says so. What nobody knows says nothing.
    @Test @MainActor func theSidebarSaysWhatIsOn() {
        let s = DashPreview.overview.store, m = s.model, me = m.fleet!.macs.firstIndex { $0.id == m.fleet!.me }!
        func shell() -> DashShell { DashShell(m, DashFacts(m, now: Date()), lines: [], now: Date()) }
        m.fleet!.macs[me].proxy = ProxyStatus(state: .notConfigured, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: ""); #expect(shell().vpn == PanelWords.off && shell().vpnPart == .vpnOff)
        m.fleet!.macs[me].proxy = nil; #expect(shell().vpn == nil)
        m.fleet!.macs[me].awake = nil; #expect(shell().awake == nil && shell().awakePart == .awakeOff)
        m.connection = .down("No reply."); #expect(shell().vpn == nil && shell().awake == nil)
    }
    /// Each button under a Mac says whose sign-in it is, and one provider is never told from another by its picture alone.
    @Test @MainActor func aSignInSaysItsProviderAndItsAccount() {
        let all = DashPreview.mac.store.macs.accounts; #expect(!all.isEmpty)
        for a in all { #expect(a.whose != a.provider.title, "\(a.id)"); if a.name != a.provider.title { #expect(a.whose == a.name) } }
        #expect(PanelWords.accounts == SettingsTab.accounts.title && DashPage.accounts.title == SettingsTab.accounts.title)      // one name everywhere
    }
    @Test @MainActor func everyPartHasOnePageAndBackFindsIt() {
        #expect(DashPage.allCases.map(\.rawValue) == ["overview", "history", "reviews", "macs", "accounts", "vpn", "awake", "speed", "stats", "connections"])   // Command-1 to Command-9, then Command-0
        #expect(DashPage.main + DashPage.extras == DashPage.allCases)      // the sidebar leaves none out
        #expect(DashPage.allCases.allSatisfy { p in p.home.page == p && p.tabs.allSatisfy { $0.page == p } && (p.tabs.isEmpty || p.tabs[0] == p.home) })
        let s = DashPreview.overview.store
        s.go(.accounts); #expect(s.part == .limits); s.go(DashPart.tokens); #expect(s.page == .accounts && s.canGoBack)
        s.go(.macs); s.go(.accounts); #expect(s.part == .tokens)      // a page opens at the view last seen
        s.go(.accounts); #expect(s.part == .tokens); s.back(); #expect(s.part == .compare); s.back(); #expect(s.part == .tokens); s.back(); #expect(s.part == .limits); s.back(); #expect(s.part == .now && !s.canGoBack); s.forward(); #expect(s.part == .limits)
        s.go(DashPart.activity); #expect(s.page == .overview && s.part.windowTitle == DashWords.allActivity); s.go(.overview); #expect(s.part == .now)
        // The links that other places use.
        s.show(account: "claude/a", meter: "week"); #expect(s.part == .limits && s.place.meter == "week"); s.open(mac: "mini"); #expect(s.part == .compare && s.place.mac == "mini")
        s.showRuns(on: "mini"); #expect(s.part == .chats && s.place.chats.only == [.mac: "mini"]); s.review(); #expect(s.part == .changed); s.go { $0.page = .overview; $0.agent = "pro/c" }; #expect(s.part == .now && s.detail != nil)
    }

    // MARK: New models
    @Test @MainActor func safetyRulesAreOnlyEverKept() throws {
        let s = DashPreview.models.store, p = s.models; #expect(s.part == .changed); #expect(p.group == .breaks && p.counts[.keep] == 3 && p.counts[.info] == 1)
        s.pick(review: .keep); let all = s.models.files.flatMap(\.findings); #expect(all.count == 3 && all.allSatisfy { $0.why.isEmpty && $0.maker == nil })
        let odd = SetupReview.Finding(id: "", group: "breaks", kind: "rule", path: "~/a.md", line: 1, what: "Ask first", why: "Remove it", keep: true, source: "https://example.com", checked: nil, also: nil); #expect(ModelsPicture.group(odd) == .keep)
    }
    @Test @MainActor func changesAreSaidOnceForEachDay() throws {
        // The two Macs changed 5 and 4.8 hours ago: one line at noon, and two just before 5, when midnight lies between them.
        func at(_ h: Int, _ m: Int) throws -> Date { try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: h, minute: m))) }
        let night = DashPreview.models.store(at: try at(4, 54)).models.days!; #expect(night.map { $0.changes.filter { $0.title == "Claude Code" }.count }.filter { $0 > 0 } == [1, 1])
        let p = DashPreview.models.store(at: try at(12, 0)).models, all = p.days!.flatMap(\.changes), v = all.filter { $0.title == "Claude Code" }; #expect(v.count == 1 && v[0].time.contains("Pro and mini")); #expect(all.contains { $0.what == "Default effort medium to low · Context 272K to 400K tokens · New built-in instructions" })
        #expect(p.tools.last?.text.hasSuffix("gpt-6.3-astra") == true); #expect(ModelsPicture.maker("file:///etc/passwd", nil) == nil)
    }
    @Test func onlyTextFilesInTheHomeFolderOpen() throws {
        let h = FileManager.default.temporaryDirectory.appending(path: "home-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: h) }
        try FileManager.default.createDirectory(at: h.appending(path: "a b"), withIntermediateDirectories: true); try Data("x".utf8).write(to: h.appending(path: "a b/AGENTS.md")); try Data("x".utf8).write(to: h.appending(path: "run.command"))
        try FileManager.default.createSymbolicLink(at: h.appending(path: "out.md"), withDestinationURL: URL(filePath: "/etc/hosts"))
        let f = try #require(FileOpener.file("~/a b/AGENTS.md", home: h.path)); #expect(FileOpener.link("vscode", f, 12)?.absoluteString.hasSuffix("a%20b/AGENTS.md:12") == true)
        #expect(FileOpener.file("~/run.command", home: h.path) == nil); #expect(FileOpener.file("~/out.md", home: h.path) == nil); #expect(FileOpener.file("~/../x.md", home: h.path) == nil); #expect(FileOpener.file("~/gone.md", home: h.path) == nil)
    }

    /// The real client over a real socket, answering like the helper does.
    @Test @MainActor func asksOnlyForWhatIsNew() async throws {
        let n = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded()), seen = Seen(), path = NSTemporaryDirectory() + "dash\(getpid()).s"
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "series": return Answer(req: r.id, data: Wire.value([Series(id: "room/pro", title: "", unit: "", points: [.init(at: n.addingTimeInterval(-60), value: 1), .init(at: n.addingTimeInterval(-30), value: nil)])]))
            case "usage": return Answer(req: r.id, outcome: .notDone, error: Failure(.peerDown, "Counting is not ready.", fix: "Wait a minute."))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let d = DashReads(model: AppModel(socket: path))
        let from = n.addingTimeInterval(-3600); await d.load(["room/pro", "room/mini"], from: from); #expect(d.track("room/pro")?.points.last?.value == nil && d.track("room/mini")?.points == [] && d.trackProblem == nil); #expect(seen.last("series")?.caller.isApp == true)
        let first = seen.last("series")?.args["from"]?.string; await d.load(["room/pro", "room/mini"], from: from); #expect(seen.last("series")?.args["from"]?.string != first)
        #expect(seen.count("series") == 2); await d.load(["room/pro"], from: n.addingTimeInterval(-86400)); #expect(seen.count("series") == 6)    // a day in pieces of eight hours, and the few minutes before it
        let q = UsageQuery(.days7, by: .model, account: ""); await d.loadUsage(q); #expect(d.usageProblem(for: q)?.contains("Counting is not ready.") == true); #expect(seen.last("usage")?.args["account"]?.string == "unknown")
    }
}
final class Seen: @unchecked Sendable { private let l = NSLock(); private var r: [Request] = []; func add(_ x: Request) { l.withLock { r.append(x) } }; func count(_ v: String) -> Int { l.withLock { r.count { $0.verb == v } } }; func last(_ v: String) -> Request? { l.withLock { r.last { $0.verb == v } } } }
final class TinyHelper: @unchecked Sendable {
    let fd: Int32; let path: String
    init(_ path: String, _ f: @escaping @Sendable (Request) -> Answer) throws {
        self.path = path; unlink(path); let fd = socket(AF_UNIX, SOCK_STREAM, 0); self.fd = fd
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); withUnsafeMutableBytes(of: &a.sun_path) { p in _ = path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard rc == 0, listen(fd, 16) == 0 else { throw Failure(.failed, "bind") }
        Thread.detachNewThread { while true { let c = accept(fd, nil, nil); if c < 0 { return }
            var d = Data(), b = [UInt8](repeating: 0, count: 65536); while d.last != 10 { let n = read(c, &b, b.count); if n <= 0 { break }; d.append(b, count: n) }
            if let r = try? Wire.decoder().decode(Request.self, from: d), let o = try? Wire.encoder().encode(f(r)) { Self.tell(c, o) }
            close(c) } }
    }
    func stop() { close(fd); unlink(path) }
    /// One answer and its end. Whoever asked may have stopped waiting long ago: the real helper lives on then, and so must this process. False: nobody was there any more.
    @discardableResult static func tell(_ c: Int32, _ answer: Data) -> Bool {
        var on: Int32 = 1; guard setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, 4) == 0 else { return false }       // refused once the other end has closed
        return (answer + [10]).withUnsafeBytes { p in var n = 0; while n < p.count { let w = write(c, p.baseAddress! + n, p.count - n); if w <= 0 { return false }; n += w }; return true }
    }
}

/// A page that is open while nothing happens: what it asks the helper, and how often its picture is new to the views.
@Suite @MainActor struct DashQuietTests {
    private final class Count: Sendable { private let n = Mutex(0); func add() { n.withLock { $0 += 1 } }; var value: Int { n.withLock { $0 } } }
    struct Quiet { var asked: [String: Int] = [:], pictures = 0, shells = 0 }

    /// `minutes` of an open page on which no figure changes, as DashFeed runs it: the page's own question once a minute, the clock every half.
    private func quiet(_ part: DashPart, minutes: Int) async -> Quiet {
        let model = AppModel(socket: ""), start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(10 * 3600)
        model.fleet = DashPreview.fleet(start, trouble: false); model.connection = .live
        let s = DashStore(model: model, part: part, defaults: nil); var now = start; s.clock = { now }
        var out = Quiet(), copies = DashPreview.copies(start), first: UsageReport?
        copies.lastChecked = start.addingTimeInterval(-7200); copies.next = nil
        s.reads.request = { verb, args, _ in
            out.asked[verb, default: 0] += 1
            if verb == "history" { return Answer(req: verb, data: Wire.value(copies)) }
            guard verb == "usage", args["provider"] == nil else { return Answer(req: verb) }
            // The report ends now, and so does its running bar. No figure moves.
            var r = first ?? DashPreview.report(s.query, start); first = r
            r.to = now; r.bars[r.bars.count - 1].to = min(r.bars[r.bars.count - 1].to, max(now, r.bars[r.bars.count - 1].from.addingTimeInterval(1)))
            return Answer(req: verb, data: Wire.value(r))
        }
        s.seen(true)
        await s.read(s.reading); s.draw()
        out = Quiet()
        func watched(_ change: () async -> Void) async {
            let picture = Count(), shell = Count()
            withObservationTracking { _ = (s.usage, s.history) } onChange: { picture.add() }
            withObservationTracking { _ = s.shell } onChange: { shell.add() }
            await change(); out.pictures += picture.value; out.shells += shell.value
        }
        for _ in 0..<minutes {
            now += 30; await watched { s.draw() }
            now += 30; await watched { s.draw() }
            await watched { await s.read(s.reading); s.draw() }
        }
        return out
    }
    /// While no figure moves, a new reading does not draw the page again.
    @Test func whileNothingIsUsedTheTokensPageStandsStill() async {
        let q = await quiet(.tokens, minutes: 10); print("QUIET tokens 7 days: \(q)")
        #expect(q.pictures == 0 && q.shells == 0 && q.asked == ["usage": 10])
    }
    @Test func savedChatsAndProviderSettingsStandStill() async {
        let saved = await quiet(.saved, minutes: 10), settings = await quiet(.providerSettings, minutes: 10); print("QUIET saved: \(saved)"); print("QUIET settings: \(settings)")
        #expect(saved.pictures == 0 && saved.asked == ["history": 10] && settings.pictures == 0 && settings.asked.isEmpty)
    }
}
