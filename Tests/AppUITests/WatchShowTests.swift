import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What Watch shows of itself: the way of MAH from the page before Start, the columns of ten seconds, and what it says when a Mac is missing.
@MainActor @Suite struct WatchShowTests {
    private let now = 1_800_000_000.0
    private func scene(from: CGRect? = nil, moreMacs: Int = 0) -> WatchScene {
        var s = WatchScene(); s.macs = (0..<3).map { .init(id: "\($0)", title: "Mac \($0)", code: nil, symbol: "macmini", agents: 1, arrived: 300) }
        s.home = .init(x: 20, y: 14, width: 44, height: 32); s.plot = 160...800; s.from = from; s.moreMacs = moreMacs; return s
    }
    private func lane(_ id: String, _ bars: [WatchBar]?, working: Int? = 2) -> WatchLane {
        var l = WatchLane(id: id, title: id, code: nil, symbol: "macmini"); l.reach = .live
        l.points = stride(from: now - 300, through: now, by: 2).map { t in var p = LivePoint(at: Date(timeIntervalSince1970: t), cpu: 20, memory: 50, gpu: 10, working: working); p.step = 2; return p }
        if let bars { var p = WatchPart(mark: "a", at: now); p.burn = WatchBurn(at: now, bars: bars); l.part = p }; return l
    }
    private func board(_ p: WatchPreview, entering: Bool = false) -> WatchBoard { let b = WatchBoard(feed: nil, defaults: nil, now: { [now] in now }); p.fill(b, now, entering: entering); return b }

    // MARK: The start

    @Test func heStartsWhereHeStood() {
        let from = CGRect(x: 386, y: 90, width: 128, height: 93), v = WatchEntranceView(frame: .init(x: 0, y: 0, width: 900, height: 560))
        v.hold(scene(from: from), at: 0)
        #expect(abs(v.place.midX - from.midX) < 0.01 && abs(v.place.maxY - from.maxY) < 0.01 && abs(v.place.width - from.width) < 0.01 && v.covered == 1)
        // The page stays covered until he stands in its head. Then the live edge opens it from there, once, and never goes back.
        let end = v.plan.lands; for t in stride(from: 0.0, to: end - 10, by: 50) { v.show(t); #expect(v.covered == 1, "\(t)") }
        v.show(end + 1); #expect(abs(v.place.midX - 42) < 1); var was = 1.0
        for t in stride(from: end, through: v.plan.whole, by: 16) { v.show(t); #expect(v.covered <= was); was = v.covered }
        v.show(WatchBeat.whole); #expect(WatchStageTests.isSame(v.place, CGRect(x: 20, y: 46 - 44 * 13 / 18.0, width: 44, height: 44 * 13 / 18.0)) && v.covered == 0)
        v.hold(scene(), at: 0); #expect(abs(v.place.midX - 42) < 0.01 && abs(v.place.maxY - 46) < 0.01 && v.covered == 0)      // a replay
    }
    /// The entrance has nothing of light in it: his layer, the edge, and the ground with the flat Macs and their names.
    @Test func thereIsNoLightEffectInIt() throws {
        let v = WatchEntranceView(frame: .init(x: 0, y: 0, width: 900, height: 560)); v.hold(scene(from: .init(x: 386, y: 90, width: 128, height: 93)), at: 1500)
        func all(_ l: CALayer) -> [CALayer] { [l] + (l.sublayers ?? []).flatMap(all) }
        let layers = all(try #require(v.layer)); #expect(layers.count == 4 + 3 * 2); #expect(!layers.contains { $0 is CAGradientLayer || $0 is CAShapeLayer || $0.shadowOpacity > 0 || $0.filters?.isEmpty == false })
    }
    /// The page before Start tells the board where he stands. A replay comes from the head of the page.
    @Test func thePageBeforeStartSaysWhereHeStands() async throws {
        let m = AppModel(socket: "/nonexistent/watch.sock"), b = WatchBoard(feed: nil, defaults: nil), s = DashStore(model: m, part: .watch); m.watchBoard = b; b.know(WatchPreview.macs(.live))
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 1000, height: 640), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        w.contentView = NSHostingView(rootView: WatchPage(store: s).frame(width: 1000, height: 640)); w.orderFrontRegardless()
        for _ in 0..<80 where b.restFace == nil { try await Task.sleep(for: .milliseconds(25)) }
        let r = try #require(b.restFace); #expect(abs(r.midX - 500) < 1 && abs(r.width - 128) < 1 && r.minY > 0 && r.maxY < 400)
        func scene() -> WatchScene { WatchScene(b, WatchRoom(width: 1000, height: 640, lanes: 3), began: 0) }
        b.start(); #expect(b.from == r && scene().from == r); let was = scene().macs.compactMap(\.was)
        #expect(was.count == 3 && was.allSatisfy { abs($0.width - 56) < 0.5 && $0.minY > r.maxY } && was.map(\.midX) == was.map(\.midX).sorted(), "the Macs begin where they stood")
        b.entered(); b.replay(); #expect(b.from == nil && scene().macs.allSatisfy { $0.was == nil }); b.stop(); b.start(); #expect(b.from == nil)
    }

    // MARK: The columns

    @Test func aBurstOfTenSecondsStandsAsItWasCounted() {
        let l = lane("m", [.init(at: now - 100, tokens: 60_000, output: 1), .init(at: now - 5, tokens: 20_000, output: 1), .init(at: now - 400, tokens: 900_000, output: 1)]), span = WatchSpan(end: now, seconds: 300)
        #expect(WatchRules.bars(l, span) == [.init(at: now - 100, value: 6000), .init(at: now - 5, value: 2000)])
        #expect(WatchRules.peak([l], span) == 6000 && (WatchRules.rates(l, span).map(\.value).max() ?? 0) <= 1400)       // the line is still the mean of a minute
        let p = WatchPlotPicture(l, span: span, top: WatchRules.top(6000, was: 20), shown: WatchReading.allCases); #expect(p.bars.count == 2)
        let c = p.column(p.bars[0], 600, 120), z = p.column(p.bars[1], 600, 120)
        #expect(abs(c.minX - 400) < 0.01 && abs(c.width - 19) < 0.01 && c.minY > 5 && abs(c.maxY - p.y(.tokens, 0, 120)) < 0.01 && z.maxX <= 600)
        #expect(WatchPlotPicture(l, span: span, top: 100, shown: [.cpu]).bars.isEmpty && WatchRules.bars(lane("old", nil), span).isEmpty)
    }

    /// The mean of a minute is never higher than its highest ten seconds, and nothing is in it before it was used.
    @Test func theLineIsAMeanOfTheColumns() {
        let first = (now / 10).rounded(.down) * 10 - 200, l = lane("m", (0..<12).map { .init(at: first + Double($0) * 10, tokens: 6000, output: 1) }), span = WatchSpan(end: now, seconds: 300), all = WatchRules.rates(l, span)
        #expect(abs((all.map(\.value).max() ?? 0) - 600) < 0.001 && all.first { $0.at == first }?.value == 0 && all.first { $0.at == first + 30 }?.value == 300)
        #expect(WatchRules.rate(lane("n", [.init(at: now - 4, tokens: 6000, output: 1)]), at: now) == 100)       // what is being counted now is there at once
    }

    // MARK: Totals

    @Test func aTotalSaysWhichMacsAreMissing() {
        let span = WatchSpan(end: now, seconds: 300), full = lane("a", [.init(at: now - 20, tokens: 6000, output: 1, usd: 1)]), old = lane("b", nil)
        let all = WatchRules.summary([full, full], span, at: nil); #expect(!all.isPart && !all.isWorkingPart)
        let one = WatchRules.summary([full, old], span, at: nil); #expect(one.isPart && !one.isWorkingPart && one.working == 4)       // it knows its agents and not its tokens
        var gone = full; gone.reach = .stale; let two = WatchRules.summary([full, gone], span, at: nil); #expect(two.isPart && two.isWorkingPart)
        var silent = full; silent.part?.unread = ["tokens"]; silent.part?.burn?.at = now - 60; #expect(WatchRules.summary([full, silent], span, at: nil).isPart)
    }
    @Test func theHeadSaysHowManyAnswer() {
        let away = board(.away); #expect(away.answering == 2 && away.lanes.count == 4 && away.saysPart && away.summary.isPart)
        let live = board(.live); #expect(live.answering == nil && !live.summary.isPart && !live.summary.isWorkingPart)
        #expect(board(.first).answering == nil && !board(.first).saysPart)                    // nobody has answered yet
        let e = board(.away, entering: true); #expect(e.answering == nil && !e.saysPart); e.entered(); #expect(e.answering == 2)
        away.stop(); #expect(away.summary.isPart && away.summary.isWorkingPart)
    }
    /// A Mac that answered and then went to sleep did answer: while the other is still waited for, the figures say that a Mac is missing.
    @Test func aMacThatAnsweredAndWentIsMissing() {
        let two = Array(WatchPreview.macs(.live).prefix(2)); var a = two[0], b = two[1]; b.away = "Asleep"
        let x = WatchBoard(feed: nil, defaults: nil, now: { [now] in now }); x.show([(mac: a, window: WatchPreview.window(a, 0, now, .live)), (mac: b, window: nil)])
        #expect(x.answering == 1 && x.saysPart)
        a.away = "Asleep"; b.away = nil; x.know([a, b]); #expect(x.lanes[1].lane.reach == .waiting && x.answering == 0 && x.saysPart)
    }
    /// A Mac that is asleep has not answered, so the others are still waited for.
    @Test func aSleepingMacIsNoAnswer() {
        let macs = WatchPreview.macs(.away), b = board(.away); b.show(macs.map { (mac: $0, window: nil) }); #expect(b.answering == nil && !b.saysPart)
        b.show(macs.map { m in var m = m; m.away = "Asleep"; return (mac: m, window: nil) }); #expect(b.answering == 0 && b.saysPart)
    }
    /// "At least" is only true of a figure that was not rounded up.
    @Test func atLeastIsNeverRoundedUp() {
        func use(_ n: Int, _ d: Double, _ least: Bool? = nil) -> WatchUse { WatchUse(tokens: n, output: 0, usd: d, atLeast: least) }
        #expect(WatchWords.money(use(1, 11.7), isPart: true) == Figures.dollars(11) && WatchWords.money(use(1, 11.7)) == Figures.dollars(12) && WatchWords.money(use(1, 11.7, true)) == "≥ " + Figures.dollars(11))
        #expect(WatchWords.money(use(1, 9.999), isPart: true) == Figures.dollars(9.99) && WatchWords.money(use(1, 0.29), isPart: true) == Figures.dollars(0.29) && WatchWords.money(nil, isPart: true) == WatchWords.none)
        #expect(WatchWords.tokens(use(1_460_000, 1), isPart: true) == Figures.tokens(1_400_000) && WatchWords.tokens(use(1_460_000, 1)) == Figures.tokens(1_500_000))
        for (v, to) in [(0.0, 0.0), (59.9, 59), (999.7, 999), (1300, 1300), (9_960, 9000), (12_900, 12_000), (999_700, 999_000), (2_300_000, 2_300_000), (1.99e9, 1.9e9)] { #expect(abs(WatchWords.floor(v) - to) < 0.001, "\(v)") }
        #expect(WatchWords.perSecond(1460, isPart: true) == WatchWords.perSecond(1400))
    }

    // MARK: Many agents

    /// Whoever waits for a person keeps his place in the row, also when another one is chosen that started many. The chosen one has the next place.
    @Test func whoeverAsksStaysInTheRow() {
        func chip(_ i: Int, _ then: WatchRules.Moment, kin: Bool = false) -> WatchChipFace { var c = WatchChipFace(id: "\(i)", name: "Read all the forecasts \(i)", brands: ChatBrands(tool: "claude", host: "")); c.then = then; c.isKin = kin; return c }
        for asks in 1...2 { for wide in stride(from: 640.0, through: 1400, by: 40) {
            let f = WatchLaneFace(chips: (0..<12).map { chip($0, $0 < asks ? .asks : .works, kin: $0 > 3) }); var r = WatchRoom(width: wide, height: 560, lanes: 6); r.rows = 1
            let on = Set(WatchChip.rows(f, picked: "11", r).rows.joined()); #expect(on.count < 12 && on.contains(0), "\(wide)"); if wide >= 680 { #expect(on.contains(11), "\(wide) \(asks) \(on)") }; if wide >= 1000 { #expect(on.contains(asks - 1) && on.contains(11), "\(wide) \(asks) \(on)") }
        } }
    }

    // MARK: Many Macs

    @Test func macsWithoutAPictureAreCounted() {
        let b = board(.nine), s = WatchScene(b, WatchRoom(width: 1000, height: 640, lanes: 9), began: 0)
        #expect(s.macs.count == 5 && s.moreMacs == 4 && s.macs.allSatisfy { $0.agents == 0 || $0.brand != nil }, "a Mac where an agent works has its icon")
        #expect(WatchScene(board(.live), WatchRoom(width: 1000, height: 640, lanes: 3), began: 0).moreMacs == 0)
        let v = WatchEntranceView(frame: .init(x: 0, y: 0, width: 900, height: 560)); v.hold(s, at: 1500); #expect(v.othersShown == 1); v.hold(scene(), at: 1500); #expect(v.othersShown == nil)
    }
}
