import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// Which agents are named, which Macs are asked, and what stands beside each of them.
@MainActor @Suite struct WatchChipsTests {
    private final class Asked: WatchFeeding {
        var asked: [[String]] = [], hasSensors = true, take: ((LiveWindow) -> Void)?
        func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) { asked.append(macs.map(\.id)); self.take = take }
        func stop() { take = nil }
    }
    private let now = 1_800_000_000.0
    private func board(_ p: WatchPreview) -> WatchBoard { let b = WatchBoard(feed: nil, defaults: nil, now: { [now] in now }); p.fill(b, now); return b }
    /// One Mac with agents that nobody gave a name, each at another program or at none.
    private func nameless(_ programs: [String?]) -> WatchBoard {
        let b = WatchBoard(feed: nil, defaults: nil, now: { [now] in now }), m = WatchPreview.macs(.one)[0]; var w = WatchPreview.window(m, 0, now, .live), all: [WatchAgent] = []
        for (i, p) in programs.enumerated() { var a = WatchAgent(id: "\(i)", tool: "claude", state: .working); a.product = "Claude Code"; a.program = p; a.project = i % 2 == 0 ? "Park" : "Weather"; a.began = now - 900 + Double(i); a.bars = [.init(at: now - 20, tokens: 6000, output: 1)]; all.append(a) }
        w.watch?.agents = all; b.show([(m, w)]); return b
    }
    private func room(_ width: Double, _ height: Double, _ b: WatchBoard) -> WatchRoom { var r = WatchRoom(width: width, height: height, lanes: b.lanes.count); r.rows = b.lanes.map { WatchChip.needs($0.face, r) }.max() ?? 1; return r }
    private func named(_ b: WatchBoard, _ r: WatchRoom) -> [Int] { b.lanes.map { WatchChip.rows($0.face, picked: b.picked, r).rows.reduce(0) { $0 + $1.count } } }

    /// One Mac names all five, three in a tall window two rows and more, and nine keep one row so that all of them stay readable.
    @Test func agentsAreNamedAsFarAsThereIsRoom() {
        let one = nameless(["swift", "other-cl-tool", "xcodebuild", "git", "python3"]), a = room(996, 708, one); #expect(named(one, a) == [5] && a.rows <= 3 && a.lane - a.chips >= a.least - 30)
        let many = board(.many), tall = room(1252, 1000, many), low = room(996, 708, many); #expect(many.lanes.map(\.face.chips.count) == [9, 10, 6])
        #expect(tall.rows == 3 && named(many, tall).reduce(0, +) >= 20, "\(named(many, tall))"); #expect(low.rows == 1 && tall.lane - tall.chips >= tall.least - 30)
        let nine = board(.nine), r = room(996, 708, nine); #expect(r.rows == 1 && named(nine, r).allSatisfy { $0 >= 1 })
        // Names are as long as they are where all have room, and the last of the rest go first where they have not.
        let few = board(.live), wide = room(1252, 1000, few); #expect(few.lanes.allSatisfy { WatchChip.rows($0.face, picked: nil, wide).most == WatchChip.sizes[0] })
    }
    /// Another program of an agent without a name moves nobody, and neither does none: the place of its name has one width, so the lines over it keep their height.
    @Test func anotherProgramMovesNobody() {
        let a = nameless(["git", "zsh", "make", "swift", "python3"]), r = room(996, 708, a); #expect(r.rows == 3)
        func wide(_ b: WatchBoard) -> [Double] { b.lanes[0].face.chips.map { WatchChip.width($0, hasRate: true, most: 260, least: 150) } }
        for other in [["other-cl-tool", "xcodebuild -scheme", "a", "b", "c"], [nil, nil, nil, nil, nil], ["git", nil, "make", nil, nil]] as [[String?]] {
            let b = nameless(other); #expect(wide(b) == wide(a), "\(other)")
            #expect(room(996, 708, b) == r && WatchChip.rows(a.lanes[0].face, picked: nil, r) == WatchChip.rows(b.lanes[0].face, picked: nil, r), "\(other)")
        }
        // What one of them runs is in its own words alone.
        let none = nameless([nil, nil]).lanes[0].face.chips, one = nameless([nil, "git"]).lanes[0].face.chips; #expect(one[0] == none[0] && one[1] != none[1] && none[0].name.contains("Park"))
        // Two that are called the same are told apart by their projects.
        let same = nameless(["git", "git"]).lanes[0].face.chips; #expect(same.map(\.name).count == 2 && same[0].name != same[1].name && same[0].name.contains("Park") && same.allSatisfy(\.isAlike))
    }
    /// The agents that the chosen one started stand right after it, on the page also where others have to go.
    @Test func whomTheChosenOneStartedStandsBesideIt() throws {
        let b = board(.many); b.pick(nil)
        let before = b.lanes[0].face.chips.map(\.id); #expect(!b.lanes.contains { $0.face.isOther })
        b.pick("pro/0-0"); let f = b.lanes[0].face, i = try #require(f.chips.firstIndex { $0.id == "pro/0-0" })
        #expect(f.chips[(i + 1)...(i + 2)].allSatisfy(\.isKin) && f.chips.count(where: \.isKin) == 2 && Set(f.chips.map(\.id)) == Set(before))
        #expect(b.lanes.map(\.face.isOther) == [false, true, true])
        let r = room(800, 500, b), shown = WatchChip.rows(f, picked: b.picked, r).rows.flatMap(\.self).map { f.chips[$0].id }; #expect(shown.contains("pro/0-0") && shown.count < f.chips.count)
        // From one of them back to the one that started it.
        let kid = try #require(b.detail?.kids.first); #expect(b.detail?.parent == nil); b.pick(kid.id); #expect(b.detail?.parent?.id == "pro/0-0" && b.detail?.parent?.name == b.row("pro/0-0")?.name)
    }
    /// One that asks, a Mac that does not answer and a look back change what stands after the names, and not how many rows the names have. So the lines over them keep their height.
    @Test func theLinesKeepTheirHeight() {
        let m = WatchPreview.macs(.one)[0]
        func rows(_ change: (inout [WatchAgent]) -> Void = { _ in }, stale: Bool = false, look x: Double? = nil) -> Int {
            var w = WatchPreview.window(m, 0, now, .live), all = (0..<5).map { i in var a = WatchAgent(id: "\(i)", tool: "claude", state: .working); a.title = "Compare forecast models, part \(i)"; a.began = now - 100 + Double(i); a.bars = [.init(at: now - 20, tokens: 6000, output: 1)]; return a }
            change(&all); w.watch?.agents = all; w.stale = stale; let b = WatchBoard(feed: nil, defaults: nil, now: { [now] in now }); b.show([(m, w)]); if let x { b.look(at: x) }; return room(996, 708, b).rows
        }
        #expect(rows() == 3 && rows(look: 0.5) == 3 && rows(stale: true) == 3 && rows({ for i in $0.indices { $0[i].state = .waiting } }) == 3)
        #expect(rows({ for i in $0.indices { $0[i].state = .ended; $0[i].ended = now - 5; $0[i].own = .init(tokens: 14_200_000, output: 1) } }) == 3)
    }
    /// Somebody who asks and is not in the rows gives the figure of the rest its colour.
    @Test func theFigureOfTheRestSaysThatSomebodyAsks() {
        let f = board(.away).lanes[0].face, i = f.chips.firstIndex { $0.then == .asks }!; #expect(WatchChip.asks(behind: [f.chips.indices.filter { $0 != i }], f) && !WatchChip.asks(behind: [[i]], f) && WatchChip.asks(behind: [], f))
    }
    @Test func rowsFillFromTheFirst() {
        func rows(_ w: [Double], _ must: Set<Int> = [], _ n: Int) -> [[Int]] { WatchRules.placed(w, must: must, in: 120, gap: 6, more: 40, rows: n) }
        let five = [Double](repeating: 50, count: 5); #expect(rows(five, [], 2) == [[0, 1], [2]] && rows(five, [], 3) == [[0, 1], [2, 3], [4]] && rows(five, [4], 2) == [[0, 1], [4]])
        #expect(rows([], [], 2).isEmpty && rows([500, 50], [], 2).isEmpty && rows(five, [0, 1, 2, 3, 4], 2) == [[0, 1], [2]])
    }
    /// A Mac that is off has no lane, is asked nothing, and is off again after a restart.
    @Test func aMacCanBeLeftOut() {
        let f = Asked(), d = UserDefaults(suiteName: "watch-chips-" + UUID().uuidString)!, b = WatchBoard(feed: f, defaults: d, now: { [now] in now }); var macs = WatchPreview.macs(.live); macs[2].id = "back room/2"; b.know(macs)
        b.chosen(true); b.seen(true); b.start(); #expect(f.asked.last == ["pro", "mini", "back room/2"])
        let ids = b.known.map(\.id); b.layout.turn("back room/2", of: ids); #expect(f.asked.last == ["pro", "mini"] && b.lanes.map(\.id) == ["pro", "mini"] && b.known.count == 3)
        b.layout.turn("mini", of: ids); b.layout.turn("pro", of: ids); #expect(b.macs.map(\.id) == ["pro"] && !b.layout.off.contains("pro"), "the last one stays on")
        let again = WatchBoard(feed: f, defaults: d, now: { 0 }); again.know(macs); #expect(again.layout == b.layout && again.macs.map(\.id) == ["pro"])
        b.layout.turn("mini", of: ids); #expect(b.lanes.map(\.id) == ["pro", "mini"] && f.asked.last == ["pro", "mini"])
        // An older version drops the word and keeps the rest.
        #expect(b.layout.words.split(separator: " ").contains("mac-back%20room%2F2") && b.layout.words.hasPrefix("tokens cpu gpu"))
    }
    /// After Stop nothing is asked any more. A Mac that is turned off then and on again has what was read of it, and the head speaks of the Macs that are on.
    @Test func aMacTurnedOffAfterStopComesBackAsItWas() {
        let f = Asked(), b = WatchBoard(feed: f, defaults: nil, now: { [now] in now }), macs = WatchPreview.macs(.live), ids = macs.map(\.id); b.know(macs); b.layout.turn("air", of: ids); b.chosen(true); b.seen(true); b.start()
        for i in 0..<2 { f.take?(WatchPreview.window(macs[i], i, now - 2, .live)) }; b.put()
        // While it runs, one that comes back shows what it had as an old reading until it answers.
        b.layout.turn("mini", of: ids); b.layout.turn("mini", of: ids); #expect(f.asked.last == ["pro", "mini"] && b.lanes[1].lane.reach == .stale && b.lanes[1].lane.points.count > 100)
        // The same reading again is not a new one: WatchSample.
        f.take?(WatchPreview.window(macs[1], 1, now - 2, .live)); b.put(); #expect(b.lanes[1].lane.reach == .recovering)
        for i in 0..<2 { f.take?(WatchPreview.window(macs[i], i, now, .live)) }; b.put(); #expect(b.lanes[1].lane.isLive)
        b.stop(); let was = b.summary, lane = b.lanes[1].lane, top = b.top, n = f.asked.count; #expect(was.working == 3 && !was.isPart && was.sum?.usd != nil && lane.points.count > 100)
        b.layout.turn("mini", of: ids); #expect(b.lanes.map(\.id) == ["pro"] && b.summary.working == 1 && b.summary.sum != was.sum && b.summary.rate != was.rate && !b.summary.isPart)
        b.layout.turn("mini", of: ids); #expect(b.lanes.map(\.id) == ["pro", "mini"] && b.lanes[1].lane == lane && lane.reach == .stale && b.summary == was && b.top == top && f.asked.count == n)
        // One that was off all the time was never read. Nothing is waited for, and the figures say that it is missing.
        b.layout.turn("air", of: ids); #expect(b.lanes[2].lane.reach == .stale && b.lanes[2].face.said == say("Dash.notRead") && b.summary.isPart && b.summary.working == 3)
        b.start(); #expect(b.lanes.map(\.lane.reach) == [.waiting, .waiting, .waiting] && b.lanes.allSatisfy(\.lane.points.isEmpty))
        b.stop(); #expect(b.lanes.allSatisfy { $0.face.reach == .stale }, "after Stop no Mac says that it waits for its first reading")
    }
    /// Dragged onto another reading it takes that one's place, and what is off has none.
    @Test func aReadingIsDraggedToItsPlace() {
        var l = WatchLayout(words: "tokens cpu gpu memory"); l.move(.memory, to: .cpu); #expect(l.readings == [.tokens, .memory, .cpu, .gpu]); l.move(.tokens, to: .gpu); #expect(l.readings == [.memory, .cpu, .gpu, .tokens])
        l.move(.network, to: .cpu); l.move(.cpu, to: .network); l.move(.cpu, to: .cpu); #expect(l.readings == [.memory, .cpu, .gpu, .tokens])
    }
    /// What a Mac has cost is that of the time on the ruler, "at least" where a price is missing, and a dash where none is known.
    @Test func whatAMacCostStandsBesideIt() throws {
        var l = WatchLane(id: "m", title: "m", code: nil, symbol: "macmini"), p = WatchPart(mark: "a", at: now); l.reach = .live; var x = LivePoint(at: Date(timeIntervalSince1970: now), cpu: 1, memory: 1, gpu: 1, working: 1); x.step = 2; l.points = [x]
        p.burn = WatchBurn(at: now, bars: [.init(at: now - 400, tokens: 10, output: 1, usd: 9), .init(at: now - 200, tokens: 10, output: 1, usd: 1.5), .init(at: now - 20, tokens: 10, output: 1, usd: 0.75)]); l.part = p
        let b = board(.live); func said() -> String? { WatchFigures.said(.cost, l, b) }
        #expect(b.span.seconds == 300 && said() == Figures.dollars(2.25)); b.look(at: 0.5); #expect(said() == Figures.dollars(1.5)); b.back()
        // It answers no more, or its chats cannot be read: what is still on the ruler is the least it used, and with nothing left there it is not known.
        func later(_ s: Double) -> String? { WatchFigures.said(.cost, l, WatchBoard(feed: nil, defaults: nil, now: { [now] in now + s })) }
        #expect([0, 95, 200, 400, 7200].map { later($0) } == [Figures.dollars(2.25), "≥ " + Figures.dollars(2.25), "≥ " + Figures.dollars(0.75), nil, nil])
        l.part?.unread = ["tokens"]; l.part?.burn?.at = now - 60; #expect(said() == "≥ " + Figures.dollars(2.25)); l.part?.unread = nil; l.part?.burn?.at = now
        // One that answers and used nothing has used nothing.
        let bars = l.part!.burn!.bars; l.part?.burn?.bars = []; #expect(said() == Figures.dollars(0)); l.part?.burn?.bars = bars
        l.part?.burn?.bars[2].usd = nil; #expect(said() == "≥ " + Figures.dollars(1.5)); l.part?.burn = nil; #expect(said() == nil)
        #expect(WatchReading.allCases.contains(.cost) && !WatchReading.cost.hasLine && !WatchLayout(words: "tokens cpu").readings.contains(.cost))
    }
    /// Only a version that says so itself is an older one. Chats that cannot be read just now, or an answer from before the first look at them, ask nobody to update.
    @Test func onlyAnOlderVersionIsToldToUpdate() {
        func isOlder(_ change: (inout LiveWindow) -> Void) -> Bool { let m = WatchPreview.macs(.one)[0]; var w = WatchPreview.window(m, 0, now, .live); change(&w); let b = WatchBoard(feed: nil, defaults: nil, now: { [now] in now }); b.show([(m, w)]); return b.lanes[0].face.isOlder }
        #expect(!isOlder({ _ in }) && !isOlder({ $0.watch?.burn = nil; $0.watch?.unread = ["tokens"] }) && !isOlder({ $0.watch = nil }) && isOlder({ $0.watch = nil; $0.noWatch = true }))
    }
    /// The model has the name it has in the rest of the app, and the account stands before it, so a narrow window cuts it last.
    @Test func theDetailSaysWhoseAccountItIs() throws {
        let s = DashPreview.overviewLive.store, b = board(.live), f = try #require(DashFacts(s.model, now: Date())); b.know(accounts: f.panel.accounts, isLeft: false); b.pick("pro/0-0")
        let d = try #require(b.detail); #expect(d.model == ChatLine.short("claude-opus-5-6") && d.modelID == "claude-opus-5-6" && d.account == f.panel.accounts.first { $0.id == "claude/a" }?.name && d.account != nil)
    }
    /// Looking back, no minute stands twice at the end of the ruler.
    @Test func noTimeStandsTwice() {
        let v = WatchRulerView(frame: .init(x: 0, y: 0, width: 1200, height: 20)), minute = (now / 60).rounded(.down) * 60; var end = minute + 20, isLive = false
        v.source = { (WatchSpan(end: end, seconds: 300), isLive) }; v.follow(); #expect(v.words.count == Set(v.words).count && v.words.count >= 4 && v.words.last == WatchWords.clock(end))
        isLive = true; end += 2; v.follow(); #expect(v.words.last == WatchWords.now && v.words.count >= 5)
    }
}
