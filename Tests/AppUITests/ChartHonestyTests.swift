import Testing
import SwiftUI
import HelperCore
@testable import AppUI

private let t0 = Date(timeIntervalSince1970: 1_798_000_000)
private func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
private func pts(_ v: [(Double, Double?)]) -> [SeriesPoint] { v.map { SeriesPoint(at: at($0.0), value: $0.1) } }

/// What is drawn is what is said: rules that can be seen, dots at the height of their figures, and one figure for one thing on every page.
@Suite @MainActor struct ChartHonestyTests {
    /// The rows of a picture in which a grey line runs through a strip without any curve.
    private func rules(_ v: some View, size: CGSize, scale: CGFloat, x: ClosedRange<CGFloat>) throws -> [Int] {
        let r = ImageRenderer(content: v.frame(width: size.width, height: size.height, alignment: .topLeading).background(Color.white).environment(\.colorScheme, .light).environment(\.displayScale, scale)); r.scale = scale
        let i = try #require(r.cgImage), w = i.width, h = i.height; var px = [UInt8](repeating: 0, count: w * h * 4)
        let c = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)); c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        let xs = Int(x.lowerBound * scale)...Int(x.upperBound * scale)
        return (0..<h).filter { y in xs.allSatisfy { px[(y * w + $0) * 4] < 250 } }
    }
    @Test(arguments: [1.0, 2.0] as [CGFloat]) func everyRuleIsOneWholePixelOfTheScreen(_ scale: CGFloat) throws {
        // Heights that put the rules between pixels.
        for h in [101, 155.5, 210] as [CGFloat] {
            let y = try rules(PlotRules(marks: [0, 1.0 / 3, 2.0 / 3, 1].map { PlotMark(y: $0) }), size: .init(width: 80, height: h), scale: scale, x: 10...60)
            #expect(y.count == 4, "\(y) at \(scale)x, \(h) high"); #expect(zip(y, y.dropFirst()).allSatisfy { $1 - $0 > 5 })
        }
        // And in a whole chart, right of a line that has ended.
        let l = RunningLine(id: "a", name: "A", colour: .blue, points: [.init(x: 0, y: 0), .init(x: 0.2, y: 40), .init(x: 0.4, y: 90)])
        let y = try rules(RunningChart(id: "test.rules", lines: [l], caption: "", ticks: [], question: "", finding: "", height: 200, showsFigure: false, figure: { "\(Int($0))" }, time: { "\($0)" }, cursor: ChartCursor()), size: .init(width: 640, height: 230), scale: scale, x: 400...520)
        #expect(y.count == RunningChart.scale(90).steps + 1, "\(y)")
    }
    @Test func aLowPlotHasRoomForItsFigures() { #expect(RunningChart.scale(4.4e6, height: 54).steps == 2 && RunningChart.scale(4.4e6).steps >= 3); #expect(RunningChart.scale(4.4e6, height: 54).top >= 4.4e6) }
    /// All of them stand at the end of the time. The lowest is the small one on top, and each over it a ring that is wider by more than its rim, so that every colour is seen.
    @Test func endsThatMeetLieInEachOther() {
        #expect(EndDot.rings([20, 23, 90, nil, 21]) == [2, 0, 0, 0, 1]); #expect(EndDot.rings([40, 40]) == [1, 0]); #expect(EndDot.rings([40, 49]) == [0, 0] && EndDot.rings([40, 46]) == [0, 0]); #expect(EndDot.order([2, 0, 1]) == [0, 2, 1])
        for k in 0..<3 { #expect(EndDot.size(k + 1) - EndDot.size(k) >= 6) }; #expect(EndDot.lead > EndDot.size(3) / 2)
    }

    /// How far the drawn line is from a place, straight up or down.
    private func off(_ l: DayLine, _ p: UnitPoint2, in z: CGSize) -> CGFloat {
        let c = CGPoint(x: p.x * z.width, y: (1 - min(1, p.y / l.top)) * z.height)
        var near: CGFloat = 99
        for i in l.curves.indices {
            var a = CGPoint.zero; func see(_ q: CGPoint) { near = min(near, hypot(q.x - c.x, q.y - c.y)) }
            l.shape(i, top: l.top).path(in: CGRect(origin: .zero, size: z)).forEach { e in switch e {
            case .move(let q): a = q; see(q)
            case .line(let q): let w = q.x - a.x; see(q); if w > 0, c.x >= a.x, c.x <= q.x { see(.init(x: c.x, y: a.y + (q.y - a.y) * (c.x - a.x) / w)) }; a = q
            case .curve(let q, let k, let m): for s in 0...200 { let t = CGFloat(s) / 200, u = 1 - t; see(.init(x: u * u * u * a.x + 3 * u * u * t * k.x + 3 * u * t * t * m.x + t * t * t * q.x, y: u * u * u * a.y + 3 * u * u * t * k.y + 3 * u * t * t * m.y + t * t * t * q.y)) }; a = q
            case .quadCurve(let q, let k): for s in 0...40 { let t = CGFloat(s) / 40, u = 1 - t; see(.init(x: u * u * a.x + 2 * u * t * k.x + t * t * q.x, y: u * u * a.y + 2 * u * t * k.y + t * t * q.y)) }; a = q
            default: break } }
        }
        return near
    }
    @Test func theDotIsAtTheHeightOfItsFigure() throws {
        let z = CGSize(width: 700, height: 170)
        var lines = [DashPreview.memory.store.macs.line, DashPreview.mac.store.macs.line]; lines += DashPreview.macs.store.macs.sumLines + DashPreview.memoryAll.store.macs.sumLines + DashPreview.mac.store.macs.dayRows.map(\.line)
        // A day that jumps about, with a silence in it.
        lines.append(DayLine(id: "x", points: pts(stride(from: 0.0, through: 1440, by: 3).map { m in (m, m > 600 && m < 720 ? nil : 50 + 40 * sin(m / 37) * cos(m / 11)) }), from: at(0), to: at(1440)))
        for l in lines { for x in l.stops {
            let p = try #require(l.dot(at: x)); #expect(p.x == x && l.value(at: x) == p.y && off(l, p, in: z) <= 1, "\(l.id) \(x)")
        } }
        // Its peak and its low are never smoothed away.
        for l in lines where l.levels.isEmpty { #expect(l.curves.joined().map(\.y).max() == l.runs.joined().map(\.y).max() && l.curves.joined().map(\.y).min() == l.runs.joined().map(\.y).min()) }
    }
    /// Agents are counted in whole ones: the most of each hour, level while nothing changed, and never a part of one.
    @Test func aCountHasNoFractions() throws {
        let l = DayLine(id: "agents", points: pts(stride(from: 0.0, through: 1440, by: 3).map { ($0, $0 > 600 && $0 < 720 ? nil : ($0 / 97).rounded(.down).truncatingRemainder(dividingBy: 5)) }), from: at(0), to: at(1440), isCount: true)
        #expect(l.levels.count == 2 && DayLine.silences([l]).count == 1 && l.top.truncatingRemainder(dividingBy: 2) == 0)
        for v in l.levels { #expect(v.allSatisfy { $0.value == $0.value.rounded() } && zip(v, v.dropFirst()).allSatisfy { $0.to == $1.from && $0.value != $1.value }) }
        #expect(l.curves.joined().allSatisfy { $0.y == $0.y.rounded() } && l.now == 4)
        #expect(l.dot(at: 11.0 / 24) == nil && l.value(at: 11.0 / 24) == nil)
        // Level, or straight up and down with corners of a point and a half: never a slope.
        for i in l.levels.indices {
            var from = CGPoint.zero, rises = 0
            l.shape(i, top: l.top).path(in: CGRect(x: 0, y: 0, width: 900, height: 170)).forEach { e in switch e { case .move(let p): from = p; case .line(let p): #expect(abs(p.y - from.y) < 0.01 || abs(p.x - from.x) < 0.01); if abs(p.y - from.y) > 0.01 { rises += 1 }; from = p; case .quadCurve(let p, _): #expect(abs(p.x - from.x) <= 1.51 && abs(p.y - from.y) <= 1.51); from = p; case .curve: Issue.record("a slope"); default: break } }
            #expect(rises == l.levels[i].count - 1)
        }
    }

    /// The hour that began a few minutes ago had more at work than there are now: no spike for it, and the most is still said.
    @Test func anHourThatJustBeganIsNoSpike() throws {
        for early in [4.0, 9, 15] {
            let l = DayLine(id: "x", points: pts(stride(from: 0.0, through: 1440, by: 1).map { ($0, $0 < 1380 ? 3 : $0 < 1380 + early ? 5 : 2) }), from: at(0), to: at(1440).addingTimeInterval(-60 * (60 - early - 6)), isCount: true)
            let v = try #require(l.levels.last); #expect(v.allSatisfy { $0.to - $0.from > 0.0035 } && v.dropLast().allSatisfy { ($0.to - $0.from) * 24 * 60 > 20 }, "\(early): \(v)")
            #expect(v.last?.value == 2 && v.dropLast().last?.value == 5 && l.top >= 5)
        }
        // On the hour itself, and a few seconds after: what is so now has its own short level, never an upright.
        for late in [0.1, 1, 5] {
            let l = DayLine(id: "x", points: pts(stride(from: 0.0, through: 1440, by: 0.1).map { ($0, $0 < 1380 ? 5 : 2) }), from: at(late - 60), to: at(1380 + late), isCount: true)
            let v = try #require(l.levels.last); #expect(v.last?.value == 2 && v.last!.to - v.last!.from > 0.011, "\(late): \(v)")
        }
    }

    // MARK: One thing, one figure
    @Test func anAccountHasOneFigureEverywhere() throws {
        for q in [DashPreview.overview, .nine, .full, .trouble] {
            let o = q.store, a = AccountsPicture(DashFacts(o.model, now: o.clock()), chosen: nil, meter: nil, reads: o.reads, isLeft: o.model.panel.limits == .left, now: o.clock()), m = MacsPicture(DashFacts(o.model, now: o.clock()), chosen: nil, measure: nil, drive: nil, span: .day, reads: o.reads, now: o.clock()); o.draw(force: true)
            let over = OverviewPicture(o.model, DashFacts(o.model, now: o.clock()), reads: o.reads, chats: o.chats, span: nil, measure: .tokens, now: o.clock())
            #expect(!over.limits.isEmpty && (over.limitsAnswer ?? PanelWords.noReading) == a.answer, "\(q)")
            for l in over.limits { let r = try #require(a.rows.first { $0.id == l.id }); #expect(l.meter?.id == r.meter?.id && l.meter?.figure == r.meter?.figure && l.share == r.meter?.used.map { $0 / 100 }) }
            for c in m.lines.flatMap(\.accounts) { let r = try #require(a.rows.first { $0.id == c.id }); #expect(c.meter?.id == r.meter?.id && c.meter?.figure == r.meter?.figure) }
        }
    }
    @Test func everyIsOnlySaidOfEvery() throws {
        let s = DashPreview.accounts.store, all = try #require(DashFacts(s.model, now: s.clock())).panel.accounts
        func week(_ lost: Double?, old: Bool = false) throws -> PanelPicture.Account {
            var a = try #require(all.first { a in a.meters.contains { $0.id == "week" && $0.allowance?.pace != nil } }), k = try #require(a.meters.firstIndex { $0.id == "week" }); a.meters = [a.meters[k]]; k = 0
            // With what was recorded of it, as every page has it.
            a.meters[k].allowance = AllowanceFacts.history(a.meters[k].allowance!, points: s.reads.track(AccountsPicture.series(a.id, "week"))?.points ?? [])
            if old { a.meters[k].allowance!.points = a.meters[k].allowance!.points.map { .init(at: $0.at.addingTimeInterval(-3 * 86400), value: $0.value) } }
            a.meters[k].allowance!.pace!.leftAtReset = lost; a.meters[k].allowance!.fits = .unknown; return a
        }
        // As the sample of a design check had it: one week all used on Wednesday, one on track, and readings that are old. The five hours of the first come back today and are no headline.
        let line = { (a: PanelPicture.Account) in AccountsPicture.Row.main(a)?.allowance.flatMap { AllowanceLine($0) } }
        let five = try #require(all.flatMap(\.meters).first { $0.id == "5h" && $0.allowance?.pace != nil && $0.allowance?.isOld == false }); var used = try week(0); used.name = "Team B"; used.meters[0].allowance!.points = used.meters[0].allowance!.points.enumerated().map { i, p in .init(at: p.at, value: i >= used.meters[0].allowance!.points.count / 2 ? 100 : p.value) }
        var short = five; let owner = try #require(all.first { $0.meters.contains { $0.id == "5h" && $0.allowance?.pace != nil && $0.allowance?.isOld == false } }); short.allowance = AllowanceFacts.history(short.allowance!, points: s.reads.track(AccountsPicture.series(owner.id, "5h"))?.points ?? []); short.allowance!.pace!.leftAtReset = 40; used.meters.append(short); #expect(used.meters[0].allowance!.isAllUsed); #expect(!short.allowance!.isOld)
        var good = try week(1); good.name = "Codex"; good.meters.append(short)
        let team = AccountsPicture.answer([used, good, try week(0, old: true)], now: s.clock(), line: line); #expect(team.text == AccountsWords.someOnTrack(2) && team.meter == nil && team.under.contains("Team B"), "\(team)")
        #expect(AccountsPicture.answer([good, try week(0, old: true)], now: s.clock(), line: line).text == AccountsWords.oneOnTrack("Codex"))
        var wasted = try week(56); wasted.name = "Taylor"; let taylor = AccountsPicture.answer([used, wasted], now: s.clock(), line: line); #expect(taylor.text == AccountsWords.lost(F.percent(56), "Taylor") && taylor.meter == "week" && taylor.saysUnused)
        // An account that has no week may be a headline with its five hours.
        var only = good; only.meters = [short]; only.tightest = short; #expect(AccountsPicture.answer([used, only], now: s.clock(), line: line).meter == "5h")
        let two = [try week(0), try week(1)], one = [try week(0), try week(0, old: true)]
        // Two readings are no line, so nothing is counted from them: it is not "every" any more, and not two.
        var few = try week(1); few.id = "claude/pat"; few.name = "Pat"; few.meters[0].allowance!.points = Array(few.meters[0].allowance!.points.suffix(2)); #expect(line(few)?.isEnough == false)
        #expect(AccountsPicture.answer([good, few], now: s.clock(), line: line).text == AccountsWords.oneOnTrack("Codex")); #expect(AccountsPicture.answer([few], now: s.clock(), line: line).text == AccountsWords.most("Pat"))
        #expect(AccountsPicture.words(few.meters[0], line(few)) == nil && AccountsPicture.words(good.meters[0], line(good)) == good.meters[0].allowance!.words)
        #expect(AccountsPicture.answer(two, now: s.clock(), line: line).text == AccountsWords.allOnTrack)
        #expect(AccountsPicture.answer(one, now: s.clock(), line: line).text != AccountsWords.allOnTrack)
        #expect(AccountsPicture.answer(all, now: s.clock()) { AccountsPicture.line($0, s.reads) }.text == s.accounts.answer)
    }
    /// The card on top, the number in the sidebar and the list are one rule.
    @Test func whatWaitsIsTheSameInAllThree() throws {
        for q in [DashPreview.overview, .trouble, .review, .down, .empty] {
            let s = q.store, o = s.overview; #expect(s.shell.items == o.needs.count, "\(q)")
            // A chat stands once: in the card on top, or in its place in the list.
            let above = Set(o.needs.compactMap { $0.chat?.id ?? $0.item?.chat }); #expect(o.chats.allSatisfy { !above.contains($0.id) }, "\(q)")
            #expect(zip(o.needs, o.needs.dropFirst()).allSatisfy { $0.rank <= $1.rank })
        }
        let s = DashPreview.overview.store; #expect(s.overview.needs.contains { $0.chat != nil } && s.shell.items > 0)
        #expect(s.overview.agents.filter { $0.state == .quiet }.allSatisfy { $0.doing.hasPrefix(DashWords.maybeStuck) })
    }
    /// Answered or put off, a chat comes back in its place.
    @Test func whatIsPutOffComesBackIntoTheList() throws {
        let s = DashPreview.overview.store, n = try #require(s.overview.needs.first { $0.chat != nil }?.chat); #expect(!s.overview.chats.contains { $0.id == n.id })
        let f = try #require(DashFacts(s.model, now: s.clock())), lines = s.chats.newest()?.lines ?? []; #expect(lines.contains { $0.id == n.id } && f.needs(lines).contains { $0.chat?.id == n.id })
    }
    /// Overview and the page of tokens say one number, over a day and over a week, and the hours add up to it.
    @Test func tokensAreOneNumberOnBothPages() throws {
        for x in WorkPicture.Span.allCases {
            let s = DashPreview.overview.store; s.workSpan = x; let w = s.overview.work; #expect(w.span == x && w.measure == .tokens)
            s.showTokens(x); s.draw(); let u = s.usage
            #expect(s.part == .tokens && s.measure == .tokens && u.values[.tokens] == w.tokens.map(Double.init), "\(x): \(String(describing: u.values[.tokens])) and \(String(describing: w.tokens))")
            #expect(abs(w.lines.reduce(0) { $0 + $1.total } - Double(w.tokens ?? 0)) < 1, "\(x)")
        }
    }
    /// The figure of a drive is the one its bar draws.
    @Test func aDriveSaysWhatItsBarShows() throws {
        for m in DashPreview.macs.store.macs.sums where m.now.isLive { let b = try #require(m.bars.first { $0.id == "space" }), v = try #require(b.share); #expect(b.value == DashWords.percent(v * 100) && b.under != nil) }
    }
    /// No line of the list calls anybody by an address, in any language, and every fact has its words.
    @Test func activityIsSaidWithTheNamesOfTheApp() throws {
        let s = DashPreview.overview.store; s.go(DashPart.activity); s.draw(); let all = s.activity.events
        #expect(all.count == DashPreview.events(s.clock()).count && all.allSatisfy { !$0.line.contains("@") && !$0.line.isEmpty && !$0.line.contains("%") || $0.line.contains("80%") })
        #expect(all.contains { $0.line == say("Helper.event.agent.started", "Claude Code", "Renders") && $0.provider == .claude } && all.contains { $0.line == say("Helper.event.setting.changed", say("Helper.event.owner")) })
        for c in ["agent.started", "agent.stopped", "agent.startedAlone", "agent.stoppedAlone", "drive.on", "drive.off", "hold.until", "hold.over", "mac.back", "mac.gone", "limit.week", "limit.hours", "limit.other", "sync.started", "sync.done", "sync.part", "sync.not", "saved.all", "saved.part", "tools.version", "tools.changed", "update.ready", "need.new", "need.cleared", "need.later", "report.done", "report.failed", "setting.changed", "review.saved", "vpn.changed", "awake.changed"] {
            for l in ["en-GB", "zh-Hans", "ja"] { let w = Language(l).text("Helper.event.\(c)", ["Codex", "14:30"]); #expect(w != nil && w?.contains("$") == false, "\(c) \(l)") }
        }
    }
    @Test func thePartsHaveTheChartToThemselves() throws {
        let p = DashPreview.usage.store.usage; for m in UsagePicture.Measure.allCases {
            let l = p.running(m); #expect(l.count == 5 && l.last?.id == "others" && !l.contains { ["all", "before"].contains($0.id) }); #expect(abs(l.reduce(0) { $0 + $1.total } - p.values[m]!) < p.values[m]! * 0.01)
            #expect(p.all(m).map(\.id) == ["all", "before"])
        }
        // Ink and grey are the total's and the last period's, so an app that is black by itself has another colour, and the same in the table.
        let apps = DashPreview.byApp.store.usage; #expect(!apps.parts.contains { !$0.id.isEmpty && ($0.ink == .primary || $0.ink == ProjectInk.others) }); #expect(Set(apps.parts.map(\.ink)).count == apps.parts.count)
        #expect(apps.running(.new).filter { $0.id.isEmpty }.allSatisfy { $0.isDashed })
    }
}
