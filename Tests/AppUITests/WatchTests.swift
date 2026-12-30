import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// A feed that says when it was started and stopped, and hands over what a test puts in it.
@MainActor private final class Feed: WatchFeeding {
    var asked: [[String]] = [], stops = 0, hasSensors = true, take: ((LiveWindow) -> Void)?
    var isOn: Bool { take != nil }
    func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) { asked.append(macs.map(\.id)); self.take = take }
    func stop() { stops += 1; take = nil }
}
@MainActor private func defaults() -> UserDefaults { let d = UserDefaults(suiteName: "watch-tests-" + UUID().uuidString)!; return d }
@MainActor private func made(_ f: Feed, _ d: UserDefaults? = nil, at now: Double = 1_800_000_000) -> WatchBoard { let b = WatchBoard(feed: f, defaults: d, now: { now }); b.know(WatchPreview.macs(.live)); return b }
private func point(_ at: Double, cpu: Double? = 20, gpu: Double? = 10, step: Int? = 2, working: Int? = 1) -> LivePoint { var p = LivePoint(at: Date(timeIntervalSince1970: at), cpu: cpu, memory: 50, gpu: gpu, working: working); p.step = step; return p }
private func agent(_ id: String, began: Double, parent: String? = nil, _ s: WatchAgent.State = .working, ended: Double? = nil) -> WatchAgent { var a = WatchAgent(id: id, tool: "claude", state: s); a.began = began; a.parent = parent; a.ended = ended; return a }
private func row(_ a: WatchAgent) -> WatchRow { WatchRow(agent: a, name: a.id, brands: ChatBrands(tool: a.tool, host: ""), mac: "m") }

/// 60 tokens a second without a pause, as a Mac sends them: a reading every two seconds and bars of ten seconds, the last of them only as far as it is.
private func steady(_ mac: String, _ now: Double) -> LiveWindow {
    var w = LiveWindow(mac: mac), p = WatchPart(mark: "a.1", at: now), b = WatchBurn(at: now); w.every = 2
    for t in stride(from: now - 598, through: now, by: 2) { w.add(point(t)) }
    for t in stride(from: ((now - 600) / 10).rounded(.down) * 10, to: now, by: 10) { b.bars.append(.init(at: t, tokens: Int(60 * min(10, now - t)), output: 1, usd: 0.001)) }
    p.burn = b; var c = WatchCounts(listed: 0); c.working = 1; p.counts = c; w.watch = p; return w
}
private func lane(_ w: LiveWindow) -> WatchLane { var l = WatchLane(id: w.mac, title: w.mac, code: nil, symbol: "macmini"); l.points = w.points; l.part = w.watch; l.reach = .live; return l }
@MainActor private func hidden(_ v: some View) -> NSWindow {
    let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 1000, height: 640), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: v.frame(width: 1000, height: 640)); w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); return w
}

@MainActor @Suite struct WatchGateTests {
    @Test func closingWatchForgetsChatNamesUntilTheyAreReadAgain() {
        let f = Feed(), b = made(f), now = 1_800_000_000.0
        var far = steady("mini", now), a = agent("1", began: now - 300)
        a.run = "far"; far.watch?.agents = [a]
        b.know(b.known, titles: ["mini/far": "Previous title"])
        b.chosen(true); b.seen(true); b.start(); b.entered()
        f.take?(far); b.put()
        #expect(b.rows.first?.name == "Previous title")
        b.stop()
        #expect(b.rows.first?.name == "Previous title")
        #expect(b.summary.working == 1 && b.summary.rate == 60)
        b.closed()
        b.layout.minutes = 10
        #expect(b.summary.working == nil && b.summary.rate == nil)
        b.seen(true); b.start(); b.entered()
        f.take?(far); b.put()
        #expect(b.rows.first?.name != "Previous title")
        #expect(b.nameless.map(\.id) == ["mini/far"])
        b.know(b.known, titles: ["mini/far": "Updated title"])
        #expect(b.rows.first?.name == "Updated title")
        b.closed()
    }
    @Test func nothingIsAskedForUntilSomebodyStartsIt() {
        let f = Feed(), b = made(f); b.chosen(true); b.seen(true)
        #expect(b.phase == .rest && !b.isRunning && f.asked.isEmpty)
        b.start()
        #expect(b.isRunning && f.asked == [["pro", "mini", "air"]] && b.entrances == 1 && b.isEntering)
    }
    @Test func itStopsAtOnceWhenItCannotBeSeen() {
        let f = Feed(), b = made(f); b.start()
        #expect(!b.isRunning && f.asked.isEmpty)          // started, and not on the screen yet
        b.chosen(true); b.seen(true); #expect(f.isOn)
        b.seen(false); #expect(!f.isOn && b.isOn && !b.isRunning)              // covered, hidden or minimised
        b.seen(true); #expect(f.isOn && b.entrances == 1)                      // it goes on without a second entrance
        b.chosen(false); #expect(!f.isOn)                                      // another tab
        b.chosen(true); #expect(f.isOn)
        b.slept(true); #expect(!f.isOn); b.slept(false); #expect(f.isOn)
        b.stop(); #expect(!f.isOn && !b.isOn); if case .stopped = b.phase {} else { Issue.record("not stopped") }
        b.seen(false); b.seen(true); b.slept(true); b.slept(false); #expect(!f.isOn)     // Stop holds
    }
    @Test func aClosedWindowForgetsThatItWasStartedAndKeepsTheLayout() {
        let f = Feed(), d = defaults(), b = made(f, d); b.chosen(true); b.seen(true); b.start(); b.layout.turn(.gpu); b.layout.minutes = 10
        b.layout.turn(.temperature); #expect(!f.hasSensors); b.layout.turn(.temperature); #expect(f.hasSensors)
        b.closed(); #expect(!f.isOn && b.phase == .rest && b.lanes.isEmpty)
        b.seen(true); #expect(!f.isOn && !b.isOn)
        let next = WatchBoard(feed: f, defaults: d, now: { 0 }); #expect(next.layout == b.layout && !next.layout.readings.contains(.gpu) && next.layout.minutes == 10 && next.phase == .rest)
    }
    /// The real page in a real window: closing it ends what was started, and covering it is another matter.
    @Test func closingTheWindowEndsIt() async throws {
        let f = Feed(), m = AppModel(socket: "/nonexistent/watch.sock"), b = WatchBoard(feed: f, defaults: nil), s = DashStore(model: m, part: .watch); m.watchBoard = b; b.know(WatchPreview.macs(.live))
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 1000, height: 640), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: WatchPage(store: s).frame(width: 1000, height: 640)); w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless()
        for _ in 0..<40 where !b.isChosen { try await Task.sleep(for: .milliseconds(25)) }
        #expect(b.isChosen); b.seen(true); b.start(); #expect(f.isOn && b.isOn)
        w.close(); try await Task.sleep(for: .milliseconds(50)); #expect(!f.isOn && !b.isOn && b.phase == .rest)
    }
    /// Started, then another tab, then the window is closed. The next window does not go on with it.
    @Test func closingTheWindowFromAnotherTabEndsItToo() async throws {
        let f = Feed(), m = AppModel(socket: "/nonexistent/watch.sock"), b = WatchBoard(feed: f, defaults: nil); m.fleet = PreviewData.fleet(needs: false); let s = DashStore(model: m, part: .watch); m.watchBoard = b; b.know(WatchPreview.macs(.live))
        let w = hidden(DashboardRoot(store: s)); for _ in 0..<80 where !b.isChosen { try await Task.sleep(for: .milliseconds(25)) }
        #expect(b.isChosen); b.seen(true); b.start(); #expect(f.isOn)
        s.go(.now); for _ in 0..<80 where b.isChosen { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!b.isChosen && !f.isOn && b.isOn)                 // another tab: it waits
        w.close(); #expect(!b.isOn && b.phase == .rest)
        let n = f.asked.count, next = hidden(DashboardRoot(store: s)); defer { next.close() }
        s.go(.watch); for _ in 0..<80 where !b.isChosen { try await Task.sleep(for: .milliseconds(25)) }
        b.seen(true); #expect(b.isChosen && !b.isOn && !b.isRunning && f.asked.count == n)
    }
    @Test func onlyMacsThatCanAnswerAreAsked() {
        let f = Feed(), b = made(f); b.chosen(true); b.seen(true); b.start()
        var macs = WatchPreview.macs(.live); macs[1].away = "Asleep"; b.know(macs)
        #expect(f.asked.last == ["pro", "air"] && b.lanes.map(\.lane.reach) == [.waiting, .away("Asleep"), .waiting])
        let n = f.asked.count; b.know(macs); #expect(f.asked.count == n)       // the same list is no news
        macs[1].away = nil; b.know(macs); #expect(f.asked.last == ["pro", "mini", "air"] && b.lanes[1].lane.reach == .waiting)
    }
    /// After the page was covered each Mac is asked anew. One that does not answer then keeps what was read of it, as old as it is. One that never answered says so, and nothing old is news when it does.
    @Test func aMacThatIsAwayWhenThePageIsSeenAgainKeepsItsLines() {
        let f = Feed(), b = made(f), now = 1_800_000_000.0, macs = WatchPreview.macs(.live); b.chosen(true); b.seen(true); b.start(); b.entered()
        func bare(_ id: String) -> LiveWindow { var w = LiveWindow(mac: id); w.stale = true; return w }
        f.take?(bare("pro")); f.take?(WatchPreview.window(macs[1], 1, now, .live)); b.put(); #expect(b.lanes[0].lane.reach == .stale && b.lanes[0].face.said == say("Dash.notRead"))
        f.take?(WatchPreview.window(macs[0], 0, now, .live)); b.put(); #expect(b.lanes[0].lane.isLive && b.lanes[0].lane.part?.events?.isEmpty == false && b.act == .ready)
        let was = b.lanes[1].lane; #expect(was.isLive && was.points.count > 100 && was.rows.count == 2); b.seen(false); b.seen(true); f.take?(bare("mini")); b.put()
        let l = b.lanes[1]; #expect(l.lane.reach == .stale && l.lane.points == was.points && l.lane.rows == was.rows && l.lane.part == was.part && l.face.said == PanelWords.lastRead(WatchWords.time(was.last!.at)) && l.face.chips.count == 2)
    }
    @Test func oneEntranceForEachStartAndEachReplay() {
        let f = Feed(), b = made(f); b.chosen(true); b.seen(true); b.replay(); #expect(b.entrances == 0)
        b.start(); b.start(); b.entered(); #expect(b.entrances == 1 && !b.isEntering)
        b.replay(); #expect(b.entrances == 2 && f.asked.count == 1); b.entered()
        b.stop(); b.replay(); #expect(b.entrances == 2)
    }
    @Test func withoutAnyoneItsModelMakesNoFeedOfItsOwn() { let m = AppModel.preview(); #expect(m.watchBoard === m.watchBoard && m.watchBoard.phase == .rest) }
}

@MainActor @Suite struct WatchQuietTests {
    /// Between readings nothing is put on the screen, and the same reading again changes nothing.
    @Test func readingsThatComeTogetherAreOneStep() async throws {
        let f = Feed(), b = made(f); b.chosen(true); b.seen(true); b.start()
        let now = 1_800_000_000.0, macs = WatchPreview.macs(.live), all = macs.enumerated().map { WatchPreview.window($1, $0, now, .live) }
        all.forEach { f.take?($0) }; #expect(b.puts == 0)
        for _ in 0..<40 where b.puts == 0 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(b.puts == 1 && b.lanes.allSatisfy(\.lane.isLive) && b.arrived.count == 3)
        let was = b.summary; try await Task.sleep(for: .milliseconds(1500)); #expect(b.puts == 1 && b.summary == was)
        f.take?(all[0]); b.stop(); f.take?(all[1]); #expect(b.summary.sum == was.sum)
    }
    @Test func stopKeepsTheFiguresOfItsLastMoment() {
        let f = Feed(), b = made(f); b.chosen(true); b.seen(true); b.start()
        for (i, m) in WatchPreview.macs(.live).enumerated() { f.take?(WatchPreview.window(m, i, 1_800_000_000, .live)) }
        b.put(); let was = b.summary; #expect(was.working == 4 && was.rate != nil)
        b.stop(); #expect(b.summary == was); b.look(at: 0.5); #expect(b.summary != was); b.back(); #expect(b.summary == was)
    }
    /// What somebody looks at stays, however long they look and whatever the newer readings have dropped.
    @Test func lookingBackKeepsWhatWasThere() {
        let now = 1_800_000_000.0, f = Feed(), b = made(f); b.layout.minutes = 10; b.chosen(true); b.seen(true); b.start(); b.entered()
        for m in b.macs { f.take?(steady(m.id, now)) }; b.put()
        b.look(at: 0.2); let was = b.summary, lines = b.lanes.map(\.lane); #expect(abs((was.rate ?? 0) - 180) < 0.01 && was.sum?.tokens ?? 0 > 20_000 && was.working == 3)
        for k in stride(from: 10.0, through: 300, by: 10) { for m in b.macs { f.take?(steady(m.id, now + k)) }; b.put() }
        #expect(b.summary == was && b.lanes.map(\.lane) == lines && b.edge == now + 300 && b.span.end == now)
        var away = steady("mini", now + 302); away.stale = true; f.take?(away); b.put(); #expect(b.lanes[1].lane.reach == .stale && b.lanes[1].lane.points == lines[1].points)
        b.seen(false); #expect(b.summary == was); b.seen(true)     // covered meanwhile
        for m in b.macs { f.take?(steady(m.id, now + 310)) }; b.put()
        b.stop(); #expect(b.summary == was && b.isBack && b.lanes.allSatisfy { !$0.lane.isLive })
        b.back(); #expect(b.span.end == now + 310 && b.lanes.allSatisfy { $0.lane.last?.at == now + 310 && $0.lane.reach == .stale } && b.summary.working == 3 && b.summary.rate == 180)
        // Started again and stopped: the figures of the second stop, not of the first.
        b.start(); b.entered(); for m in b.macs.prefix(1) { f.take?(steady(m.id, now + 400)) }; b.stop(); #expect(b.summary.rate == 60 && b.summary.working == 1)
    }
    /// The lanes share the time, so one Mac's reading moves all of them. Only its own lines are drawn, and of these only the newest piece.
    @Test func oneMacsReadingDrawsItsOwnLaneOnly() async throws {
        let f = Feed(), s = DashPreview.overviewLive.store, b = made(f), now = 1_800_000_000.0; s.model.watchBoard = b; s.go(.watch)
        let w = hidden(WatchPage(store: s).environment(\.isStillPicture, true)); defer { b.closed(); w.close() }
        try await Task.sleep(for: .milliseconds(200)); b.chosen(true); b.seen(true); b.start(); b.entered()
        for m in b.macs { f.take?(steady(m.id, now)) }; b.put(); try await Task.sleep(for: .milliseconds(500))
        func find(_ v: NSView) -> [WatchPlotView] { (v as? WatchPlotView).map { [$0] } ?? v.subviews.flatMap(find) }
        // The last column of the others goes on to the live edge until its ten seconds are over, and is the newest for ten more.
        for k in 1...11 { f.take?(steady("pro", now + Double(k) * 2)); b.put(); try await Task.sleep(for: .milliseconds(20)) }
        let plots = find(try #require(w.contentView)), was = plots.map(\.draws), pieces = plots.map(\.pieces); #expect(plots.count == 3)
        for k in 12...41 { f.take?(steady("pro", now + Double(k) * 2)); b.put(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(plots.map(\.draws) == [was[0] + 30, was[1], was[2]]); #expect(plots[0].pieces - pieces[0] <= 90 && plots[1].pieces == pieces[1], "\(plots.map(\.pieces)) after \(pieces)")
    }
    /// A reading changes figures and lines. Nothing that SwiftUI lays out is another, so the page is laid out only when an agent comes, asks or goes.
    @Test func aReadingLaysNothingOut() async throws {
        final class Told: @unchecked Sendable { private let l = NSLock(); private var n = 0; func add() { l.withLock { n += 1 } }; var times: Int { l.withLock { n } } }
        let f = Feed(), s = DashPreview.overviewLive.store, b = made(f), now = 1_800_000_000.0, told = Told(); s.model.watchBoard = b; s.go(.watch)
        let w = hidden(WatchPage(store: s).environment(\.isStillPicture, true)); defer { b.closed(); w.close() }
        try await Task.sleep(for: .milliseconds(200)); b.chosen(true); b.seen(true); b.start(); b.entered()
        var all = b.macs.enumerated().map { WatchPreview.window($1, $0, now, .live) }; all.forEach { f.take?($0) }; b.put(); try await Task.sleep(for: .milliseconds(500))
        func find<V: NSView>(_ v: NSView, _ t: V.Type) -> [V] { ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { find($0, t) } }
        let page = try #require(w.contentView), texts = find(page, WatchSaidView.self), columns = find(page, WatchColumnView.self), said = texts.map(\.text), drawn = columns.map(\.draws); #expect(texts.count >= 8 && columns.count == 3)
        withObservationTracking { _ = (b.phase, b.isOn, b.isEntering, b.head, b.detail, b.top, b.nameless, b.cursor, b.held, b.picked, b.act, b.accounts, b.burns, b.arrived, b.isHeard); _ = b.lanes.map(\.face) } onChange: { told.add() }
        for k in 1...4 {
            for i in all.indices { var p = all[i].points.last!; p.at = now + Double(k) * 2; p.cpu = 30 + 7 * k; p.gpu = 20 + 3 * k; p.down = 100_000 * k; all[i].add(p); all[i].watch?.at = p.at; if let n = all[i].watch?.burn?.bars.indices.last { all[i].watch?.burn?.bars[n].tokens += 900 * k }; all[i].watch?.burn?.at = p.at; f.take?(all[i]) }
            b.put(); try await Task.sleep(for: .milliseconds(40))
        }
        #expect(told.times == 0 && b.puts == 5); #expect(columns.map(\.draws) == drawn.map { $0 + 4 } && texts.map(\.text) != said)
        // An agent that asks is another page.
        let a = try #require(all[1].watch?.agents.first); all[1].watch?.agents[0].state = .waiting; all[1].watch?.events?.append(WatchEvent(at: now + 9, .asks, a)); f.take?(all[1]); b.put(); #expect(told.times == 1 && b.lanes[1].face.chips.first { $0.id == "mini/" + a.id }?.asked == now + 9)
    }
    /// Agents without a name are called by the program they run, and that is another one or none at almost every reading. The lines over them keep their height, and only their newest pieces are drawn.
    @Test func programsThatComeAndGoLeaveTheLinesAlone() async throws {
        let f = Feed(), s = DashPreview.overviewLive.store, now = 1_800_000_000.0, b = WatchBoard(feed: f, defaults: nil, now: { now }); b.know(WatchPreview.macs(.one)); s.model.watchBoard = b; s.go(.watch)
        let w = hidden(WatchPage(store: s).environment(\.isStillPicture, true)); defer { b.closed(); w.close() }
        try await Task.sleep(for: .milliseconds(200)); b.chosen(true); b.seen(true); b.start(); b.entered()
        func reading(_ k: Int) -> LiveWindow {
            var x = steady("pro", now + Double(k) * 2)
            x.watch?.agents = ["git", "swift", "zsh", "make", "python3"].enumerated().map { i, p in var a = agent("\(i)", began: now - 900 + Double(i)); a.product = "Claude Code"; a.project = "Park"; a.program = k % 2 == 0 ? nil : p; a.bars = [.init(at: now - 20, tokens: 6000, output: 1)]; return a }
            return x
        }
        func find(_ v: NSView) -> [WatchPlotView] { (v as? WatchPlotView).map { [$0] } ?? v.subviews.flatMap(find) }
        f.take?(reading(0)); b.put(); try await Task.sleep(for: .milliseconds(500)); let page = try #require(w.contentView), plot = try #require(find(page).first), was = plot.pieces; var heights = Set([plot.bounds.height])
        for k in 1...12 { f.take?(reading(k)); b.put(); try await Task.sleep(for: .milliseconds(40)); heights.insert(plot.bounds.height) }
        #expect(heights.count == 1 && plot.pieces - was <= 36 && plot.bounds.height > 100, "\(heights), \(plot.pieces - was) pieces in 12 readings")
    }
    /// An agent of another Mac that comes without a name gets the one its own Mac has for its chat, asked for once. Every wait in here ends by itself and says what did not come.
    @Test(.timeLimit(.minutes(1))) func agentsOfOtherMacsGetTheirNames() async throws {
        final class Asked: @unchecked Sendable { private let l = NSLock(); private var all: [Request] = []; func add(_ r: Request) { l.withLock { all.append(r) } }; var far: [Request] { l.withLock { all.filter { $0.args["on"] != nil && $0.verb == "run-facts" } } } }
        let asked = Asked(), path = NSTemporaryDirectory() + "wn\(getpid()).s"
        let server = try TinyHelper(path) { r in
            asked.add(r)
            if r.verb == "run-facts", r.args["on"] != nil { return Answer(req: r.id, data: Wire.value(RunFactPage(runs: [], titles: ["far": "Render the short films", "sub": "Look through the takes"]))) }
            return r.verb == "snapshot" ? Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false))) : Answer(req: r.id)
        }
        defer { server.stop() }
        let m = AppModel(socket: path), read = Task { await m.refresh() }; defer { read.cancel() }
        for _ in 0..<400 where m.fleet == nil { try await Task.sleep(for: .milliseconds(25)) }
        try #require(m.fleet != nil, "no answer of the small helper in ten seconds")
        let f = Feed(), b = WatchBoard(feed: f, defaults: nil), s = DashStore(model: m, part: .watch); m.watchBoard = b
        let w = hidden(WatchPage(store: s)); defer { w.close() }
        for _ in 0..<80 where !b.isChosen { try await Task.sleep(for: .milliseconds(25)) }
        s.seen(true); for _ in 0..<80 where b.macs.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(b.macs.contains { $0.id == "mini" }); b.start(); b.entered(); let now = Date().timeIntervalSince1970
        var far = steady("mini", now), a = agent("1", began: now - 300), c = agent("2", began: now - 200, parent: "1"), n = agent("3", began: now - 5); a.run = "far"; a.product = "Claude Code"; c.run = "sub"; c.chatOnly = true; n.run = "new"; far.watch?.agents = [a, c, n]
        f.take?(far); b.put(); #expect(Set(b.nameless.map(\.id)) == ["mini/far", "mini/sub"])      // the newest has no name anywhere yet
        for _ in 0..<200 where !b.nameless.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(b.rows.prefix(2).map(\.name) == ["Render the short films", "Look through the takes"])
        let r = try #require(asked.far.first); #expect(r.args["on"] == "mini" && r.args["only"] == "titles" && r.args["subagents"] == true)
        far.add(point(now + 2)); f.take?(far); b.put(); try await Task.sleep(for: .milliseconds(300)); #expect(asked.far.count == 1 && b.rows.first?.name == "Render the short films")
    }
    /// The whole page with three Macs: a reading draws each lane once, and nothing is drawn between readings. The time of the processor is printed; alone in its run it is that of the page.
    @Test func aReadingDrawsEachLaneOnce() async throws {
        let f = Feed(), s = DashPreview.overviewLive.store, b = made(f), now = 1_800_000_000.0, macs = WatchPreview.macs(.live); s.model.watchBoard = b; s.go(.watch)
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 1000, height: 700), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { b.closed(); w.close() }
        let h = NSHostingView(rootView: WatchPage(store: s).environment(\.isStillPicture, true).frame(width: 1000, height: 700)); w.contentView = h; w.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(200)); b.chosen(true); b.seen(true); b.start(); b.entered()
        var all = macs.enumerated().map { WatchPreview.window($1, $0, now, .live) }; all.forEach { f.take?($0) }; b.put(); try await Task.sleep(for: .milliseconds(500))
        func find(_ v: NSView) -> [WatchPlotView] { (v as? WatchPlotView).map { [$0] } ?? v.subviews.flatMap(find) }
        let plots = find(h), was = plots.map(\.draws), times = 40; #expect(plots.count == 3)
        func spent() -> Double { var t = timespec(); clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t); return Double(t.tv_sec) * 1000 + Double(t.tv_nsec) / 1e6 }
        let a = spent()
        for k in 1...times {
            for i in all.indices { var p = all[i].points.last!; p.at = now + Double(k) * 2; all[i].add(p); f.take?(all[i]) }
            b.put(); try await Task.sleep(for: .milliseconds(60))
        }
        let z = spent(); #expect(plots.map(\.draws) == was.map { $0 + times })
        try await Task.sleep(for: .milliseconds(60 * times)); let q = spent(); #expect(plots.map(\.draws) == was.map { $0 + times })
        print(String(format: "WATCH COST: %.2f ms of processor time for each reading of 3 Macs, %.2f ms for as long a rest, %d readings", (z - a) / Double(times), (q - z) / Double(times), times))
    }
    @Test func aLaneThatDidNotChangeIsNotDrawnAgain() throws {
        let v = WatchPlotView(frame: .init(x: 0, y: 0, width: 600, height: 120)), now = 1_800_000_000.0, m = WatchPreview.macs(.live)[0]
        let w = WatchPreview.window(m, 0, now, .live); var l = WatchLane(id: m.id, title: m.title, code: m.code, symbol: m.symbol); l.points = w.points; l.part = w.watch; l.reach = .live
        let span = WatchSpan(end: now, seconds: 300); func drawn() { w0.displayIfNeeded(); CATransaction.flush() }
        let w0 = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 600, height: 120), styleMask: .borderless, backing: .buffered, defer: false); w0.isReleasedWhenClosed = false; w0.contentView = v; w0.orderFrontRegardless(); defer { w0.close() }; drawn()
        v.picture = WatchPlotPicture(l, span: span, top: 100, shown: WatchReading.allCases); drawn(); #expect(v.draws == 1)
        v.picture = WatchPlotPicture(l, span: span, top: 100, shown: WatchReading.allCases); drawn(); #expect(v.draws == 1)
        for x in 0..<50 { v.cursor = now - Double(x) * 4; drawn() }; #expect(v.draws == 1)       // looking back moves the dots only
        // The next reading draws the end of the lines and moves the rest.
        let whole = v.pieces; #expect(whole >= 10); l.points.append(point(now + 2)); v.picture = WatchPlotPicture(l, span: WatchSpan(end: now + 2, seconds: 300), top: 100, shown: WatchReading.allCases); drawn(); #expect(v.draws == 2 && v.pieces <= whole + 3, "\(v.pieces) after \(whole)")
        #expect(v.layer?.sublayers?.allSatisfy { $0.animationKeys()?.isEmpty ?? true } ?? true)
    }
}

@Suite struct WatchRuleTests {
    @Test func aLayoutComesBackAsItWasLeft() {
        var l = WatchLayout(); #expect(l.readings == WatchReading.allCases && l.minutes == 5)
        l.turn(.network); l.move(.temperature, by: -2); l.minutes = 2; l.isWeek = true; #expect(WatchLayout(words: l.words) == l && !l.readings.contains(.network))
        #expect(WatchLayout(words: "cpu cpu fans span=7 tokens").readings == [.cpu, .tokens] && WatchLayout(words: "cpu span=7").minutes == 5)
        #expect(WatchLayout(words: "") == WatchLayout() && WatchLayout(words: nil) == WatchLayout())
        var one = WatchLayout(words: "cpu"); one.turn(.cpu); #expect(one.readings == [.cpu])       // never none
        for r in WatchReading.allCases where r != .network { #expect(r.strip != nil, "\(r) has the name the menu bar knows it by") }
    }
    @Test func aGapStaysAGap() {
        let a = [point(100), point(102), point(104), point(130), point(132), point(134, cpu: nil), point(136)]
        #expect(WatchRules.runs(a, .cpu).map(\.count) == [2 + 1, 2, 1])
        #expect(WatchRules.value(.cpu, a, at: 105) == 20 && WatchRules.value(.cpu, a, at: 115) == nil && WatchRules.value(.cpu, a, at: 99) == nil)
        #expect(WatchRules.value(.temperature, a, at: 104) == nil)       // never read, never nought
    }
    @Test func theFiguresOfAMomentAreOfThatMoment() {
        let now = 1_800_000_000.0
        var l = WatchLane(id: "m", title: "m", code: nil, symbol: "desktopcomputer"); l.reach = .live
        l.points = stride(from: now - 300, through: now, by: 2).map { point($0, working: $0 < now - 100 ? 1 : 4) }
        var p = WatchPart(mark: "a", at: now); p.burn = WatchBurn(at: now, bars: [.init(at: now - 200, tokens: 6000, output: 10, usd: 1), .init(at: now - 20, tokens: 60_000, output: 10, usd: 2)])
        var c = WatchCounts(listed: 9); c.working = 7; c.subagents = 5; p.counts = c; l.part = p
        let span = WatchSpan(end: now, seconds: 300), live = WatchRules.summary([l], span, at: nil), then = WatchRules.summary([l], span, at: now - 150)
        #expect(live.working == 7 && live.subagents == 5 && live.sum?.tokens == 66_000 && live.rate == 1000)
        #expect(then.working == 1 && then.subagents == nil && then.sum?.tokens == 6000 && then.sum?.usd == 1 && then.rate == 100)
    }
    /// A steady use is one figure: along the line, at its end, at each moment one looks back to, and for each part of ten seconds that has passed.
    @Test(arguments: [0.0, 2, 4, 7, 9.5]) func aSteadyUseIsOneFigureEverywhere(_ part: Double) {
        let now = 1_800_000_000.0 + part, l = lane(steady("m", now))
        for m in WatchLayout.spans {
            let span = WatchSpan(end: now, seconds: Double(m) * 60), line = WatchRules.rates(l, span)
            #expect(line.count > 6 * (m - 1) && line.allSatisfy { abs($0.value - 60) < 0.01 }); #expect(line.last?.at == now && line.first?.at == max(span.start, now - 540))
            #expect(abs((WatchRules.summary([l], span, at: nil).rate ?? 0) - 60) < 0.01)
            for x in stride(from: max(span.start, now - 540), through: now, by: 3.7) { #expect(abs((WatchRules.summary([l], span, at: x).rate ?? 0) - 60) < 0.01) }
        }
    }
    @Test func noTokensShowBeforeTheyWereUsed() {
        let now = 1_800_000_000.0, b = [WatchBar(at: now - 100, tokens: 6000, output: 1)]
        #expect([-110.0, -100, -95, -90, -40, -35, -30, 0].map { WatchRules.perSecond(b, at: now + $0, known: now) } == [0, 0, 50, 100, 100, 50, 0, 0])
        // Ten seconds that are still going on lie wholly before now.
        #expect(WatchRules.perSecond([WatchBar(at: now - 4, tokens: 600, output: 1)], at: now, known: now) == 10)
    }
    /// Before what a Mac has kept nothing is known: no line that rises from nought, and no figure.
    @Test func beforeWhatWasKeptThereIsNoFigure() {
        let now = 1_800_000_000.0, l = lane(steady("m", now)), span = WatchSpan(end: now + 200, seconds: 600), long = WatchSpan(end: now, seconds: 900)
        #expect(WatchRules.rates(l, long).first?.at == now - 540 && WatchRules.rate(l, at: now - 550) == nil && WatchRules.rate(l, at: now - 540) == 60 && WatchRules.rates(l, span).first?.at == now - 400)
        let before = WatchRules.summary([l], long, at: now - 700); #expect(before.sum == nil && before.rate == nil && before.isPart)
        let minute = WatchRules.summary([l], WatchSpan(end: now, seconds: 600), at: now - 580); #expect(minute.rate == nil && minute.sum?.tokens == 1800 && !minute.isPart)      // the tokens are known there, a minute's mean is not
    }
    /// The line of the tokens ends with the last reading, and before that where the chats could not be read.
    @Test func tokensEndWhereTheReadingsEnd() {
        let now = 1_800_000_000.0; var l = WatchLane(id: "m", title: "m", code: nil, symbol: "desktopcomputer"), p = WatchPart(mark: "a", at: now)
        l.points = [point(now - 102), point(now - 100)]; p.burn = WatchBurn(at: now - 130, bars: [.init(at: now - 140, tokens: 600, output: 1)]); l.part = p
        let span = WatchSpan(end: now, seconds: 300); #expect(WatchRules.rates(l, span).last?.at == now - 100 && WatchRules.rate(l, at: now) == nil && WatchRules.rate(l, at: now - 100) == 10)
        l.part?.unread = ["tokens"]; #expect(WatchRules.rates(l, span).last?.at == now - 130 && WatchRules.rate(l, at: now - 100) == nil)
    }
    /// A Mac that went away used at least what is still on the ruler. With nothing of it left there it says nothing, and is no nought in the sum of the others.
    @Test func aMacThatIsGoneIsNoNought() {
        let now = 1_800_000_000.0, gone = lane(steady("gone", now)); func sum(_ all: [WatchLane], _ later: Double) -> WatchUse? { WatchRules.summary(all, WatchSpan(end: now + later, seconds: 300), at: nil).sum }
        #expect(sum([gone], 0)?.atLeast == nil && sum([gone], 60)?.atLeast == true && sum([gone], 60)?.tokens ?? 0 > 10_000 && sum([gone], 400) == nil)
        var here = lane(steady("here", now + 400)); #expect(sum([here, gone], 400) == sum([here], 400) && sum([here], 400)?.atLeast == nil)
        // Of the one that answers no price is known. The other has none either, and that is not $0.
        for i in here.part!.burn!.bars.indices { here.part?.burn?.bars[i].usd = nil }; #expect(sum([here, gone], 400)?.usd == nil)
    }
    @Test func whatIsNotKnownIsNotNought() {
        let now = 1_800_000_000.0; var l = WatchLane(id: "m", title: "m", code: nil, symbol: "desktopcomputer"); l.points = [point(now, working: nil)]; l.reach = .live
        let s = WatchRules.summary([l], WatchSpan(end: now, seconds: 300), at: nil); #expect(s.working == nil && s.rate == nil && s.sum == nil && s.isPart && s.pulse.isEmpty)
        #expect(WatchRules.rates(l, WatchSpan(end: now, seconds: 300)).isEmpty && WatchRules.rate(l, at: now) == nil)
        #expect(WatchRules.use([.init(at: now, tokens: 5, output: 1)], from: now - 9, to: now).usd == nil)
        #expect(WatchRules.joined(WatchUse(tokens: 1, output: 1, usd: 2), WatchUse(tokens: 1, output: 1)).atLeast == true)
    }
    @Test func agentsStandUnderTheOneThatStartedThem() {
        let all = [agent("c", began: 30, parent: "a"), agent("b", began: 20), agent("a", began: 10), agent("d", began: 40, parent: "c"), agent("e", began: 5, parent: "gone")].map(row)
        #expect(WatchRules.ordered(all).map(\.agent.id) == ["e", "a", "c", "d", "b"])
        #expect(WatchRules.children(of: "m/a", in: all).map(\.agent.id) == ["c", "d"])
        let circle = [agent("x", began: 1, parent: "y"), agent("y", began: 2, parent: "x")].map(row); #expect(WatchRules.ordered(circle).count == 2 && WatchRules.children(of: "m/x", in: circle).count == 1)
    }
    @Test func whoeverAsksStandsFirstAndAResultLeavesWithTheRuler() {
        let all = [agent("a", began: 1, .ended, ended: 50), agent("b", began: 2), agent("c", began: 3, .waiting), agent("d", began: 4, .ended, ended: 5)].map(row)
        #expect(WatchRules.shown(WatchRules.kept(all, since: 20)).map(\.agent.id) == ["c", "b", "a"])
    }
    /// Looking back, an agent is shown as it was then.
    @Test func anAgentIsShownAsItWasThen() {
        var p = WatchPart(mark: "a", at: 100); let a = agent("a", began: 10, .waiting), b = agent("b", began: 60, .ended, ended: 80); p.events = [WatchEvent(at: 50, .asks, a), WatchEvent(at: 60, .began, b), WatchEvent(at: 80, .ended, b)]
        func then(_ x: WatchAgent, _ t: Double?) -> WatchRules.Moment { WatchRules.moment(row(x), p, at: t) }
        #expect(then(a, nil) == .asks && then(a, 40) == .works && then(a, 55) == .asks && then(a, 5) == .before)
        #expect(then(b, nil) == .ended && then(b, 55) == .before && then(b, 70) == .works && then(b, 80) == .ended)
        p.events = nil; #expect(then(a, 40) == .works); p.needs = [WatchNeed(id: "n", agent: "a", at: 30, text: "")]; #expect(then(a, 40) == .asks && then(a, 20) == .works)
    }
    /// Seven readings always have air to those of the next Mac, and no tokens stand on the dotted line.
    @MainActor @Test func readingsOfTwoMacsDoNotTouch() {
        for h in [500.0, 700, 1000] { #expect(WatchRoom(width: 900, height: h, lanes: 9).lane >= 7 * WatchRoom.line + 2 * WatchRoom.air) }
        var l = WatchLane(id: "m", title: "m", code: nil, symbol: "macmini"), p = WatchPart(mark: "a", at: 100); p.burn = WatchBurn(at: 100); l.part = p; l.points = [point(98), point(100)]
        let pic = WatchPlotPicture(l, span: WatchSpan(end: 100, seconds: 120), top: 20, shown: WatchReading.allCases); #expect(pic.y(.tokens, 0, 90) == WatchPlotPicture.middle(90))
    }
    @Test func theChipsThatFitLeaveRoomForTheFigure() {
        #expect(WatchRules.fit([50, 50, 50], in: 162, gap: 6, more: 40) == 3); #expect(WatchRules.fit([50, 50, 50], in: 161, gap: 6, more: 40) == 2); #expect(WatchRules.fit([50, 50, 50], in: 140, gap: 6, more: 40) == 1)
        #expect(WatchRules.fit([], in: 100, gap: 6, more: 40) == 0 && WatchRules.fit([90], in: 100, gap: 6, more: 40) == 1)
    }
    @Test func theScaleIsCalm() {
        #expect(WatchRules.top(95, was: 20) == 150); #expect(WatchRules.top(100, was: 150) == 150); #expect(WatchRules.top(10, was: 150) == 20)
        #expect(WatchSpan(end: 1000, seconds: 300).ticks == [720, 780, 840, 900, 960] && WatchSpan(end: 1000, seconds: 600).ticks == [480, 600, 720, 840, 960])
    }
    /// At the least width of the window nothing is wider than the page.
    @Test(arguments: [600.0, 716, 900, 996, 1180, 1720, 2600], [1, 3, 9]) func thePartsFillThePage(_ width: Double, _ n: Int) {
        let r = WatchRoom(width: width, height: 560, lanes: n); #expect(abs(r.machine + r.plot + r.column - r.content) < 0.5 && r.content <= width && r.plot >= 200 && r.lane >= r.least && r.picture > 30)
    }
}

@MainActor @Suite struct WatchEntranceTests {
    private func scene(_ arrived: [Double?]) -> WatchScene { var s = WatchScene(); s.macs = arrived.enumerated().map { .init(id: "\($0)", title: "Mac \($0)", code: nil, symbol: "macmini", agents: 1, arrived: $1) }; s.home = .init(x: 20, y: 14, width: 44, height: 46); s.plot = 160...800; return s }
    @Test func heLooksOnlyAtMacsThatAnswered() {
        let s = scene([300, nil, 700]).macs
        #expect(WatchBeat.leaves(1, s[1]) == nil && WatchBeat.leaves(2, s[2]) == 730 && WatchBeat.leaves(0, s[0]) == 460 && WatchBeat.leaves(0, .init(id: "", title: "", code: nil, symbol: "", agents: 0, arrived: 2500)) == nil)
        #expect(WatchBeat.pose(620, s).down < -0.7 && WatchBeat.pose(1200, s).down > 0.7 && WatchBeat.pose(1200, s).look < -0.9)
        #expect(WatchBeat.pose(1200, scene([nil, nil]).macs).look == 0)
        #expect(abs(WatchBeat.pose(WatchBeat.whole, s).look) < 0.001)
    }
    @Test func itBeginsAndEndsWithThePage() {
        #expect(WatchBeat.veil(0) == 0 && WatchBeat.veil(1200) == 1 && WatchBeat.veil(WatchBeat.whole) == 0 && WatchBeat.sweep(2300) == 0 && WatchBeat.sweep(WatchBeat.whole) == 1)
        let v = WatchEntranceView(frame: .init(x: 0, y: 0, width: 900, height: 560)); v.hold(scene([300, 500]), at: 1500); #expect(!v.isPlaying && v.frames > 0)
        let n = v.frames; v.take(scene([300, 500])); #expect(v.frames == n)
    }
    /// It ends by itself after its time, also on a screen that gives no frames, and leaves no clock behind.
    @Test func itEndsByItself() async throws {
        let v = WatchEntranceView(frame: .init(x: 0, y: 0, width: 900, height: 560)); var ends = 0; v.ended = { ends += 1 }
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 900, height: 560), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        v.play(scene([300, 500])); #expect(!v.isPlaying); w.contentView = v; w.orderFrontRegardless(); #expect(v.isPlaying)
        let clock = ContinuousClock.now; while ends == 0, clock.duration(to: .now) < .seconds(8) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ends == 1 && !v.isPlaying && clock.duration(to: .now) < .seconds(6)); print("WATCH ENTRANCE: \(v.frames) frames"); try await Task.sleep(for: .milliseconds(900)); #expect(ends == 1)
    }
    /// Taken out of the window and put back while it plays, it goes on and ends once at its own time. Left out, it ends too.
    @Test(arguments: [true, false]) func itEndsAlsoWhenItIsTakenOut(comesBack: Bool) async throws {
        let v = WatchEntranceView(frame: .init(x: 0, y: 0, width: 900, height: 560)); var ends = 0; v.ended = { ends += 1 }
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 900, height: 560), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        let room = NSView(frame: v.frame); w.contentView = room; room.addSubview(v); w.orderFrontRegardless(); v.play(scene([300, 500])); #expect(v.isPlaying)
        let clock = ContinuousClock.now; try await Task.sleep(for: .milliseconds(700)); v.removeFromSuperview(); #expect(!v.isPlaying && ends == 0)
        try await Task.sleep(for: .milliseconds(300)); if comesBack { room.addSubview(v); #expect(v.isPlaying && ends == 0) }
        while ends == 0, clock.duration(to: .now) < .seconds(8) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ends == 1 && !v.isPlaying && clock.duration(to: .now) < .seconds(6))
        // Over is over: a later move does not start it again.
        v.removeFromSuperview(); room.addSubview(v); try await Task.sleep(for: .milliseconds(700)); #expect(ends == 1 && !v.isPlaying)
    }
    /// Reduce Motion: the page is simply there, and nothing on it plays.
    @Test func withoutMotionThereIsNoEntrance() async throws {
        let s = DashPreview.overviewLive.store, b = s.model.watchBoard; WatchPreview.live.fill(b, Date().timeIntervalSince1970); s.go(.watch)
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 1000, height: 640), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        let h = NSHostingView(rootView: WatchPage(store: s).environment(\.isStillPicture, true).frame(width: 1000, height: 640)); w.contentView = h; w.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300)); b.replay()
        for _ in 0..<40 where b.isEntering { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!b.isEntering); func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let views = all(h); #expect(!views.contains { $0 is WatchEntranceView } && views.count { $0 is WatchPlotView } == 3 && !views.contains { ($0 as? FaceOfWatch)?.isMoving == true })
        // Quiet: with no new reading no lane is drawn again.
        let plots = views.compactMap { $0 as? WatchPlotView }, was = plots.map(\.draws); try await Task.sleep(for: .seconds(2)); #expect(plots.map(\.draws) == was)
    }
}
