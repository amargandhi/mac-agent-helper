import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What the rows of Watch say: what each agent uses now, and how each limit stands.
@MainActor @Suite struct WatchRowsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func row(_ bars: [WatchBar]?) -> WatchRow { var a = WatchAgent(id: "a", tool: "claude", state: .working); a.bars = bars; return WatchRow(agent: a, name: "a", brands: ChatBrands(tool: "claude", host: ""), mac: "m") }
    private func board(_ change: (inout LiveWindow) -> Void = { _ in }) -> WatchBoard {
        let b = WatchBoard(feed: nil, defaults: nil, now: { now.timeIntervalSince1970 }), m = WatchPreview.macs(.one)[0]
        var w = WatchPreview.window(m, 0, now.timeIntervalSince1970, .one); change(&w); b.show([(mac: m, window: w)]); return b
    }

    private func time(_ t: Double, known: Double? = nil) -> WatchLive.Time { .init(at: t, known: known ?? t) }

    @Test func aWorkingAgentSaysWhatItUsesNow() {
        let t = now.timeIntervalSince1970, bars = [WatchBar(at: t - 30, tokens: 60_000, output: 1), WatchBar(at: t - 300, tokens: 6_000_000, output: 1)]
        #expect(WatchLive.figure(row(bars), .works, at: time(t)) == WatchWords.perSecond(1000))
        #expect(WatchLive.figure(row(bars), .works, at: time(t - 290, known: t)) == WatchWords.perSecond(100_000))      // looking back: as it was then
        // Nothing known, nothing used, over, or asking: no figure, and never nought.
        #expect(WatchLive.figure(row(nil), .works, at: time(t)) == nil && WatchLive.figure(row([]), .works, at: time(t)) == nil && WatchLive.figure(row(bars), .works, at: nil) == nil)
        #expect(WatchLive.figure(row(bars), .ended, at: time(t)) == nil && WatchLive.figure(row(bars), .asks, at: time(t)) == nil)
        let slow = WatchLive.figure(row([WatchBar(at: t - 30, tokens: 20, output: 1)]), .works, at: time(t)); #expect(slow == nil)
    }
    /// 60 tokens a second without a pause, all of one agent: the Mac, the line, the head and the agent say the same, now and at each moment somebody looks back to.
    @Test(arguments: [0.0, 2, 4, 7, 9.5]) func aSteadyUseIsTheSameForTheMacAndItsAgent(_ part: Double) throws {
        let now = 1_800_000_000 + part, m = WatchPreview.macs(.one)[0]; var w = LiveWindow(mac: m.id), p = WatchPart(mark: "a.1", at: now), a = WatchAgent(id: "a", tool: "claude", state: .working); w.every = 2
        for t in stride(from: now - 598, through: now, by: 2) { var x = LivePoint(at: Date(timeIntervalSince1970: t), cpu: 20, memory: 50, gpu: 10, working: 1); x.step = 2; w.add(x) }
        let bars = stride(from: ((now - 600) / 10).rounded(.down) * 10, to: now, by: 10).map { WatchBar(at: $0, tokens: Int(60 * min(10, now - $0)), output: 1) }
        a.began = now - 3000; a.bars = bars; p.burn = WatchBurn(at: now, bars: bars); p.agents = [a]; w.watch = p
        let b = WatchBoard(feed: nil, defaults: nil, now: { now }); b.show([(mac: m, window: w)]); let l = b.lanes[0].lane, r = try #require(l.rows.first), said = WatchWords.perSecond(60)
        #expect(WatchLive.now(r, l, b) == said && b.summary.rate.map { WatchWords.perSecond($0) } == said && WatchRules.rates(l, b.span).allSatisfy { abs($0.value - 60) < 0.01 })
        for x in stride(from: 0.0, to: 0.99, by: 0.07) + [0.985, 0.99, 0.994] {
            b.look(at: x); let t = try #require(WatchLive.time(l, b))
            #expect(WatchLive.figure(r, .works, at: t) == said && abs((WatchRules.rate(l, at: t.at) ?? 0) - 60) < 0.01 && abs((b.summary.rate ?? 0) - 60) < 0.01 && abs(bars.perSecond(at: t.at, known: t.known) - 60) < 0.01)
        }
    }
    /// The Macs do not answer in step. The minute of one that is two seconds behind ends where it had counted, so neither its own rate nor the head's is too low.
    @Test func aMacThatIsTwoSecondsBehindUsesNoLess() throws {
        let now = 1_800_000_007.0, macs = Array(WatchPreview.macs(.live).prefix(2)), said = WatchWords.perSecond(60)
        let all = macs.enumerated().map { i, m in
            let to = now - Double(i) * 2; var w = LiveWindow(mac: m.id), p = WatchPart(mark: m.id, at: to), a = WatchAgent(id: m.id, tool: "claude", state: .working); w.every = 2
            for t in stride(from: to - 598, through: to, by: 2) { var x = LivePoint(at: Date(timeIntervalSince1970: t), cpu: 20, memory: 50, gpu: 10, working: 1); x.step = 2; w.add(x) }
            let bars = stride(from: ((to - 600) / 10).rounded(.down) * 10, to: to, by: 10).map { WatchBar(at: $0, tokens: Int(60 * min(10, to - $0)), output: 1) }
            a.began = to - 3000; a.bars = bars; p.burn = WatchBurn(at: to, bars: bars); p.agents = [a]; w.watch = p; return (mac: m, window: LiveWindow?.some(w))
        }
        let b = WatchBoard(feed: nil, defaults: nil, now: { now }); b.show(all)
        func check(_ t: Double, _ what: Comment) throws {
            #expect(abs((b.summary.rate ?? 0) - 120) < 0.01, what)
            for l in b.lanes.map(\.lane) {
                let r = try #require(l.rows.first)
                #expect(abs((WatchRules.rate(l, at: t) ?? 0) - 60) < 0.01 && WatchLive.figure(r, .works, at: WatchLive.time(l, b)) == said, what)
            }
        }
        #expect(b.lanes.count == 2 && b.lanes[1].lane.last?.at == now - 2); try check(b.edge, "now")
        for back in [1.0, 1.9, 2, 3] { b.back(); b.step(-back); #expect(b.cursor == b.span.end - back); try check(b.cursor!, "\(back) s back") }
    }
    /// The lanes stand still while somebody looks back, so what they have is not of now.
    @Test func lookingBackSaysNoRateOfNow() throws {
        let b = board(), l = b.lanes[0].lane, r = try #require(l.rows.first { WatchLive.now($0, l, b) != nil })
        b.look(at: 0.8); #expect(WatchLive.now(r, l, b) == nil && WatchLive.time(l, b) != nil); b.back(); #expect(WatchLive.now(r, l, b) != nil)
    }
    @Test func theChipKeepsOnePlaceForEveryRate() {
        let t = now.timeIntervalSince1970; func wide(_ b: [WatchBar]?, _ at: WatchLive.Time?) -> Double { WatchChip.width(row(b), .works, at: at, isSmall: false) }
        func used(_ n: Int) -> [WatchBar] { [WatchBar(at: t - 30, tokens: n, output: 1)] }
        for b in [nil, [], used(20), used(600), used(6_000_000)] { #expect(wide(b, time(t)) == wide(used(600), time(t)) && wide(b, nil) == wide(nil, nil) && wide(b, nil) < wide(b, time(t))) }
        for v in [1.0, 59, 999, 9900, 99_900, 999_000] { #expect(ChartType.width(WatchWords.perSecond(v)) <= WatchLive.room) }
    }
    /// Where the Mac does not answer or its chats cannot be read, there is no rate of now.
    @Test func aMacThatDoesNotCountHasNoRateOfNow() {
        let live = board(); #expect(WatchLive.time(live.lanes[0].lane, live) != nil)
        let stale = board { $0.stale = true }; #expect(WatchLive.time(stale.lanes[0].lane, stale) == nil)
        let old = board { $0.watch?.burn = nil }; #expect(WatchLive.time(old.lanes[0].lane, old) == nil)
    }

    private func account(_ ids: [String], used: Double? = 60) -> PanelPicture.Account {
        let all = ids.map { PanelPicture.Meter(id: $0, title: $0 == "5h" ? "5 hours" : "Week", used: used, level: .calm, percent: "", resets: "Resets", to: now.addingTimeInterval(9000), hue: .codex, short: $0 == "5h" ? "5-hour" : "Week") }
        return PanelPicture.Account(id: "a", provider: .codex, name: "Codex", tightest: nil, meters: all, line: "", macs: "", about: "", foot: "", isOld: false)
    }
    private func burn(_ rise: Double, readAgo: Double = 60, reset: Double = 9000) -> LimitBurn? {
        let read = now.addingTimeInterval(-readAgo), w = LimitWindow(id: "5h", title: "5 hours", usedPercent: 60, resetsAt: now.addingTimeInterval(reset), durationSeconds: 18000)
        return LimitBurn.work(w, readAt: read, points: (1...3).reversed().map { SeriesPoint(at: read.addingTimeInterval(-240 * Double($0)), value: 60 - rise * Double($0) / 3) }, now: now)
    }
    private func words(_ a: PanelPicture.Account, _ b: LimitBurn? = nil, id: String = "5h", at: Date? = nil) -> WatchLimit { WatchLimit(a, a.meters.first { $0.id == id } ?? a.meters[0], chosen: id, burn: b, isLeft: false, now: at ?? now) }

    @Test func anotherLimitThanTheChosenOneSaysItsName() {
        #expect(words(account(["week"])).other == "Week" && words(account(["week"])).all.hasPrefix("Week"))
        #expect(words(account(["5h", "week"])).other == nil && words(account(["5h", "week"]), id: "week").other == nil)
    }
    @Test func whatWasUsedLatelyIsSaidAndWhenItIsFullIsAnEstimate() throws {
        let b = try #require(burn(12)), w = words(account(["5h"]), b), from = try #require(b.fullEarliest)
        #expect(w.burn == WatchWords.burn(12, 12) && w.full == WatchWords.full(PanelWords.when(from, now: now), b.fullLatest.map { PanelWords.when($0, now: now) }))
        #expect(w.all.contains(w.burn!) && w.all.contains(w.full!) && w.all.contains("Resets"))
        // The reading is never in the estimate's colour, and never stands there without it.
        #expect(w.short == [.init(reading: w.burn, estimate: w.full), .init(estimate: w.full)])
        let lasts = words(account(["5h"]), burn(3)); #expect(lasts.short.last == .init(reading: lasts.burn) && lasts.short.allSatisfy { $0.estimate == nil })
    }
    @Test func withoutABurnTheRowStaysAsItIs() throws {
        let a = account(["5h"]), b = try #require(burn(12)), none = words(a)
        #expect(none.burn == nil && none.full == nil && none.short == [.init(reading: "Resets")])
        #expect(words(a, burn(0)) == none)
        #expect(words(account(["5h"], used: nil), b).burn == nil)                               // no reading
        #expect(words(a, b, at: now.addingTimeInterval(1500)).burn == nil)                      // too old to be about now
        let past = words(a, b, at: b.fullEarliest!.addingTimeInterval(1)); #expect(past.full == nil)
        let lasts = words(a, burn(3)); #expect(lasts.burn != nil && lasts.full == nil)          // lasts to the reset
    }
    /// The same words twice in the line that picks what fits would end the app.
    @Test func noLineIsOfferedTwice() {
        for a in [account(["5h"]), account(["week"])] { for b in [nil, burn(3), burn(12)] { var x = words(a, b); for r in [nil, "Resets"] { x.resets = r; #expect(Set(x.short).count == x.short.count) } } }
    }
    @Test func theBurnIsThatOfTheSameAccountAndLimit() throws {
        let m = DashPreview.overviewLive.store.model, now = Date(); WatchPreview.burn(m, now); let f = try #require(m.fleet), all = WatchLimits.burns(f, now: now), a = WatchLimits.key("claude/a", "5h")
        #expect(Set(all.keys) == [a, WatchLimits.key("claude/b", "5h")] && all[a]?.fullEarliest != nil && WatchLimits.burns(nil, now: now).isEmpty)
        var old = f; for i in old.accounts.indices { old.accounts[i].limits.state = .lastKnown }; #expect(WatchLimits.burns(old, now: now).isEmpty)
        // An answer without paces: the last ones, unless the limit began anew since.
        let kept = Dictionary(uniqueKeysWithValues: f.accounts.compactMap { x in x.paces.map { (x.id, (at: now, paces: $0)) } })
        var bare = f; for i in bare.accounts.indices { bare.accounts[i].paces = nil }; #expect(WatchLimits.burns(bare, now: now).isEmpty && WatchLimits.burns(bare, kept: kept, now: now) == all)
        for i in bare.accounts.indices { bare.accounts[i].limits.value = bare.accounts[i].limits.value?.map { var w = $0; w.usedPercent = 0; return w } }; #expect(WatchLimits.burns(bare, kept: kept, now: now).isEmpty)
        // As much used as before and yet a new period: it began after the last reading.
        var next = f; for i in next.accounts.indices { next.accounts[i].paces = nil; next.accounts[i].limits.value = next.accounts[i].limits.value?.map { var w = $0; if let d = w.durationSeconds { w.resetsAt = now.addingTimeInterval(d + 1) }; return w } }
        #expect(WatchLimits.burns(next, kept: kept, now: now).isEmpty)
        // It is over: first the estimate, then the reading.
        let e = try #require(all[a]?.fullEarliest); let past = WatchLimits.burns(f, now: max(e, now).addingTimeInterval(1))[a]; #expect(past?.fullEarliest == nil && past?.fullLatest == nil)
        #expect(WatchLimits.burns(f, now: now.addingTimeInterval(3000)).isEmpty)
    }
    /// The limits take their burn from the board, and the board gets it only while the page is seen.
    @Test func aCoveredPageWorksOutNoLimits() async throws {
        let made = DashPreview.overviewLive.store.model, now = Date(); WatchPreview.burn(made, now)
        let m = AppModel(socket: "/nonexistent/watch.sock"), b = WatchBoard(feed: nil, defaults: nil), s = DashStore(model: m, part: .watch); m.watchBoard = b; m.fleet = made.fleet; s.clock = { now }
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 1000, height: 640), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        w.contentView = NSHostingView(rootView: WatchPage(store: s).frame(width: 1000, height: 640)); w.orderFrontRegardless()
        for _ in 0..<80 where !b.isChosen { try await Task.sleep(for: .milliseconds(25)) }
        s.seen(false); try await Task.sleep(for: .milliseconds(100)); b.know(burns: [:]); m.readAt = now; try await Task.sleep(for: .milliseconds(200)); #expect(b.burns.isEmpty)
        s.seen(true); for _ in 0..<80 where b.burns.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(b.burns == WatchLimits.burns(made.fleet, now: now) && b.burns.count == 2)
    }
    @Test func codexIsNotVioletHereUnlessThePersonPickedIt() {
        #expect(WatchInk.limit(.codex) == WatchInk.blue && WatchInk.limit(.claude) == Hue.claude.solid)
        let own = Hue(family: .codex, own: 0x8B7DFF); #expect(WatchInk.limit(own) == own.solid)
    }
    @Test func atLeastFourAccountsAreInView() {
        for h in [560.0, 700, 860] { #expect(WatchRoom(width: 1000, height: h, lanes: 3).accounts == 4) }
        #expect(WatchRoom(width: 1000, height: 1000, lanes: 3).accounts == 5)
    }
    /// The room that is reckoned for the limits holds them, with the padding over and under them.
    @Test(arguments: [800.0, 1000]) func theLimitsHaveTheirRoom(_ height: Double) throws {
        let now = Date(), s = DashPreview.overviewLive.store, b = s.model.watchBoard, room = WatchRoom(width: 1200, height: height, lanes: 3); s.clock = { now }; WatchPreview.burn(s.model, now)
        let f = try #require(DashFacts(s.model, now: now)); b.know(accounts: f.panel.accounts, isLeft: false); b.know(burns: WatchLimits.burns(s.model.fleet, now: now)); #expect(b.accounts.count { !$0.meters.isEmpty } >= room.accounts)
        let h = NSHostingView(rootView: WatchLimits(store: s, board: b, most: room.accounts).frame(width: 500)).fittingSize.height; #expect(h > 100 && h + 14 + 16 <= room.below, "\(h)")
    }
}
