import AppKit
import SwiftUI
import Testing
@testable import AppUI

/// The clock of these tests stands still until it is moved, so nothing here waits. One after the other, as only one replay runs at a time.
@MainActor @Suite(.serialized) struct ReplayTests {
    final class Clock { var t = 100.0 }
    /// Eleven readings from 0 to 0.8, so each is 0.08 of the plot and a tenth of the replay.
    private func made(_ marks: [Double] = (0...10).map { Double($0) * 0.08 }) -> (ChartCursor, Replay, Clock) {
        let c = ChartCursor(), k = Clock(); c.replay.clock = { k.t }; c.replay.track = .init(stops: marks); return (c, c.replay, k)
    }
    private func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-6 } ?? false }

    @Test func tooFewReadingsHaveNoReplay() {
        #expect(ReplayTrack(stops: []) == nil); #expect(ReplayTrack(stops: [0.4]) == nil); #expect(ReplayTrack(stops: [0, 1]) == nil); #expect(ReplayTrack(stops: [0.5, 0.501, 0.502]) == nil)
        #expect(ReplayTrack(stops: [0.2, 0.2, 0.2]) == nil); #expect(ReplayTrack(stops: [0, .nan, 1]) == nil)
        #expect(ReplayTrack(columns: 0) == nil); #expect(ReplayTrack(columns: 2) == nil); #expect(ReplayTrack(columns: 24, now: 1) == nil); #expect(ReplayTrack(columns: 7) != nil)
        let c = ChartCursor(); c.replay.begin(still: false); #expect(!c.replay.isOn && c.at == nil)
    }
    @Test func aReplayTakesFiveToEightSecondsWhateverThePeriod() {
        for n in [3, 8, 24, 30, 90, 365, 2000] { let t = ReplayTrack(stops: (0..<n).map { Double($0) / Double(n - 1) })!; #expect((5...8).contains(t.seconds)); #expect(t.marks.count <= 100); #expect(t.marks.first?.at == 0 && t.marks.last?.at == 1) }
    }
    /// In a silence the time goes on and the figure does not, and a step passes over it.
    @Test func throughASilenceTheTimeIsStillSaid() {
        let t = ReplayTrack(stops: [0, 0.1, 0.9, 1], fills: true)!, c = ChartCursor(), k = Clock(), r = c.replay; #expect(t.marks.contains { $0.at > 0.45 && $0.at < 0.55 && !$0.isReading }); #expect(t.marks.count { $0.isReading } == 4 && t.seconds == 5)
        #expect(zip(t.marks, t.marks.dropFirst()).allSatisfy { $1.at > $0.at && $1.at - $0.at < 0.101 }); r.clock = { k.t }; r.track = t; r.begin(still: false)
        k.t += 2.5; r.tick(); #expect(abs((c.at ?? 0) - 0.5) < 0.022); r.step(1); #expect(near(c.at, 0.9)); r.step(-1); #expect(near(c.at, 0.1)); r.stop()
    }
    /// At each moment the figure is that of the last reading the head has passed: never one from later.
    @Test func theFigureIsTheLastReadingAtThatMoment() {
        let (c, r, k) = made(), l = RunningLine(id: "a", name: "A", colour: .red, points: (0...10).map { .init(x: Double($0) * 0.08, y: Double($0 * $0)) }); r.begin(still: false)
        for i in 0..<100 {
            k.t = 100 + r.seconds * Double(i) / 100; r.tick(); let head = 0.8 * Double(i) / 100
            #expect(near(r.share, head)); let truth = l.points.last { $0.x <= head + 1e-9 }!.y; #expect(c.at.map(l.reading) == truth); #expect(c.at! <= head + 1e-9)
        }
        r.stop()
    }
    @Test func aColumnIsSaidWhenItIsWhole() {
        let c = ChartCursor(), k = Clock(), r = c.replay; r.clock = { k.t }; r.track = .init(columns: 10, now: 5); r.begin(still: false)
        #expect(r.running?.to == 0.5); k.t += r.seconds * 0.5; r.tick(); #expect(near(r.share, 0.25)); #expect(near(c.at, 0.15)); k.t += r.seconds * 0.11; r.tick(); #expect(near(c.at, 0.25)); r.stop()
    }
    /// Under columns the pill stands in the middle of the one that is whole, half a column behind the head, and the words there make way for it.
    @Test func underColumnsThePillStandsInTheMiddle() throws {
        let c = ChartCursor(), k = Clock(), r = c.replay, first = Replay.Span(from: 0, to: 30), fifth = Replay.Span(from: 170, to: 190)
        r.clock = { k.t }; r.track = .init(columns: 10); r.begin(still: true)
        r.pill(half: 20, width: 400, behind: 0.05); r.stands(first); r.stands(fifth); #expect(r.hidden == [first])
        r.seek(0.5); #expect(r.hidden == [fifth]); r.seek(1); #expect(r.hidden.isEmpty); r.stop(); #expect(r.hidden.isEmpty)
        let way = try #require(Replay.over(fifth, half: 20, width: 400, behind: 0.05)), plain = try #require(Replay.over(fifth, half: 20, width: 400))
        #expect(near(way.lowerBound, plain.lowerBound + 0.05) && near(way.upperBound, plain.upperBound + 0.05))
    }
    @Test func atTheEndItRestsOnThePresent() {
        let (c, r, k) = made(); c.pinned = 0.3; r.begin(still: false); #expect(c.pinned == nil && near(c.at, 0)); k.t += r.seconds + 0.01; r.tick()
        #expect(!r.isOn && c.at == nil && c.pointed == nil && Replay.current == nil)
    }
    @Test func aClickPausesAtOnceAndASecondOneLater() {
        let (_, r, k) = made(); r.begin(still: false); k.t += 2; r.click(at: 1); #expect(r.phase == .paused); let x = r.share; k.t += 50; r.tick(); #expect(r.share == x)
        r.click(at: 10); #expect(r.phase == .playing); k.t += 1; #expect(r.share > x); r.stop()
    }
    /// Two clicks quickly: the pause is taken back and only the loop has changed.
    @Test func aDoubleClickLoopsAndPlaysOn() {
        let (c, r, k) = made(); r.begin(still: false); k.t += 1; r.click(at: 1); r.click(at: 1.1); #expect(r.phase == .playing && r.loops)
        k.t = 100 + r.seconds + 0.1; r.tick(); #expect(r.isOn && near(c.at, 0.8)); k.t = 100 + r.seconds + Replay.rest + 0.01; r.tick(); #expect(r.isOn && near(c.at, 0) && r.share < 0.01)
        r.click(at: 20); r.click(at: 20.1); #expect(!r.loops); k.t += r.seconds + 0.1; r.tick(); #expect(!r.isOn)
        r.begin(still: false); r.click(at: 30); r.click(at: 30.1); r.click(at: 30.2); #expect(r.phase == .paused && r.loops); r.stop(); #expect(!r.loops)
    }
    @Test func aDragMovesThroughTimeAndPlaysOnAfterwards() {
        let (c, r, k) = made(); r.begin(still: false); k.t += 1; r.drag(to: 0.4, begins: true); #expect(near(c.at, 0.4) && r.phase == .paused); r.drag(to: 0.19); #expect(near(c.at, 0.16) && near(r.share, 0.19))
        r.drag(to: -3); #expect(near(r.share, 0)); r.drag(to: 0.2); r.drop(); #expect(r.phase == .playing); k.t += r.seconds / 10; #expect(near(r.share, 0.28))
        r.pause(); r.drag(to: 0.6, begins: true); r.drop(); #expect(r.phase == .paused); r.resume(); r.drag(to: 9, begins: true); r.drop(); #expect(!r.isOn)
    }
    @Test func theKeysStepFromReadingToReading() {
        let (c, r, k) = made(); r.begin(still: false); k.t += r.seconds * 0.55; r.press(.back); #expect(r.phase == .paused && near(c.at, 0.4)); r.press(.back); #expect(near(c.at, 0.32)); r.press(.forward); #expect(near(c.at, 0.4))
        r.press(.first); #expect(near(c.at, 0)); r.press(.back); #expect(near(c.at, 0)); r.press(.last); #expect(near(c.at, 0.8) && r.isOn); r.press(.toggle); #expect(r.phase == .playing && near(r.share, 0)); r.press(.loop); #expect(r.loops); r.press(.end); #expect(!r.isOn && c.at == nil)
    }
    @Test func withLessMotionNothingPlaysByItself() {
        let (c, r, k) = made(); r.begin(still: true); #expect(r.phase == .paused && near(c.at, 0)); k.t += 60; r.tick(); r.toggle(); #expect(near(c.at, 0.08) && r.phase == .paused); r.resume(); #expect(r.phase == .paused)
        r.drag(to: 0.5, begins: true); r.drop(); #expect(near(c.at, 0.48) && r.phase == .paused); r.toggleLoop(); #expect(!r.loops); r.stop(); #expect(c.at == nil)
    }
    /// What comes in while it runs changes neither its length nor its moment.
    @Test func newReadingsDoNotDisturbIt() {
        let (c, r, k) = made(); r.begin(still: false); k.t += 2; r.tick(); let x = r.share, at = c.at; r.track = .init(stops: (0...40).map { Double($0) / 40 }); r.tick(); #expect(r.share == x && c.at == at && r.running?.to == 0.8)
        r.track = nil; k.t += 1; #expect(r.share > x); r.stop()
    }
    @Test func onlyOneRunsAtATime() {
        let (_, a, _) = made(), (_, b, _) = made(); a.begin(still: false); b.begin(still: false); #expect(!a.isOn && b.isOn && Replay.current === b); b.stop()
    }
    @Test func outOfSightItWaits() {
        let (_, r, k) = made(); r.begin(still: false); k.t += 1; r.cover(true); let x = r.share; k.t += 9; #expect(r.share == x); r.cover(false); #expect(r.phase == .playing && near(r.share, x)); r.pause(); r.cover(true); r.cover(false); #expect(r.phase == .paused); r.stop()
    }
    /// By the real clock, with nothing pushing it: it says its figures and ends by itself.
    @Test func itRunsByItself() async throws {
        let c = ChartCursor(), r = c.replay; r.track = .init(stops: [0, 0.3, 0.6, 1]); var said: [Double] = []; r.begin(still: false); let t = ContinuousClock.now
        while r.isOn, t.duration(to: .now) < .seconds(12) { if let x = c.at, said.last != x { said.append(x) }; try await Task.sleep(for: .milliseconds(20)) }
        let took = t.duration(to: .now) / .seconds(1); #expect(!r.isOn); #expect(said.starts(with: [0, 0.3, 0.6])); #expect(took >= 4.95 && took < 9)
    }

    /// The words under a plot and the pill with the time are never nearer than six points, and a word that it does not reach stays.
    @Test func thePillAndTheWordsKeepApart() throws {
        let w: CGFloat = 600, k: CGFloat = 40
        for s in [Replay.Span(from: 0, to: 34), .init(from: 180, to: 214), .init(from: 560, to: 600)] {
            let r = try #require(Replay.over(s, half: k, width: w))
            for x in stride(from: 0.0, through: 1, by: 0.002) { let m = Replay.middle(x, half: k, width: w), isNear = m + k + Replay.gap > s.from && m - k - Replay.gap < s.to; #expect(!isNear || r.contains(x), "\(s) at \(x)"); if r.contains(x), !isNear { #expect(min(abs(x - r.lowerBound), abs(x - r.upperBound)) < 0.003) } }
        }
        #expect(Replay.over(.init(from: 700, to: 730), half: k, width: w) == nil)
    }
    @Test func aWordMakesWayAndComesBack() throws {
        let r = Replay(), word = Replay.Span(from: 280, to: 320); var t = 0.0; r.clock = { t }; r.track = .init(stops: [0, 0.25, 0.5, 0.75, 1]); r.begin(still: false); defer { r.stop() }
        r.pill(half: 40, width: 600); r.stands(word); #expect(r.hidden.isEmpty)
        t = r.seconds * 0.5; r.tick(); #expect(r.hidden == [word]); t = r.seconds * 0.8; r.tick(); #expect(r.hidden.isEmpty); r.stop(); #expect(r.hidden.isEmpty)
    }
    /// Every name rides beside its own dot, 20 from the next, and in the order of the dots.
    @Test func theNamesRideWithTheirDots() {
        let heads = [0.9, 0.5, 0.1].map { v in ReplayHead(runs: [[.init(x: 0, y: 0), .init(x: 0.5, y: v / 2), .init(x: 1, y: v)]], colour: .red).course }
        for x in [0.0, 0.3, 0.7, 1] { let y = RidingNames<EmptyView>.places(heads, at: x, in: 200); #expect(zip(y, y.dropFirst()).allSatisfy { $1 - $0 >= 19.99 } && y.allSatisfy { $0 >= 0 && $0 <= 200.01 }) }
        #expect(abs(RidingNames<EmptyView>.places(heads, at: 1, in: 200)[0] - 20) < 0.5)
    }

    // MARK: Where the pages stand

    private var usage: DashStore { let s = DashPreview.usage.store; s.pick(range: .days30); s.draw(force: true); return s }
    @Test func theListIsThatOfTheMoment() throws {
        let s = usage, p = try #require(s.usage as UsagePicture?), n = p.bars.count; #expect(!p.parts.isEmpty && n > 5)
        #expect(p.rows(by: .new, at: nil) == p.rows(by: .new))
        for k in [2, n / 2, n - 1] {
            let x = p.ends[min(k, p.ends.count - 1)], rows = try #require(p.rows(by: .new, at: x)), known = rows.filter { $0.new != "–" }
            for r in known { let l = try #require(p.parts.first { $0.id == r.id }); let truth = l.new.prefix(p.ends.count { $0 <= x + 1e-9 }).reduce(0, +); #expect(abs((r.values[.new] ?? -1) - truth) < 1e-6); #expect(r.share >= 0 && r.share <= 1) }
        }
    }
    /// The list stands still while its figures run: at every moment each name is in the place it has at the end. So no two of them are ever nearer than two rows are.
    @Test func noNameMovesInAReplay() throws {
        for m in UsagePicture.Measure.allCases {
            let p = usage.usage, last = try #require(p.rows(by: m)).map(\.id); #expect(last.count > 3)
            for k in 0...300 { #expect(p.rows(by: m, at: Double(k) / 300)?.map(\.id) == last, "\(m) at \(k)") }
            // Before the first day is whole everything is at nought.
            for r in try #require(p.rows(by: m, at: 0)) { #expect(r.share == 0) }
        }
    }
    @Test func anotherSubjectEndsItAndReadingsDoNot() {
        let s = usage, r = s.usageCursor.replay
        func on() { r.track = .init(stops: [0, 0.5, 1]); r.begin(still: false); #expect(r.isOn) }
        on(); s.draw(force: true); #expect(r.isOn); s.measure = .cost; #expect(!r.isOn); on(); s.usageWay = .total; #expect(!r.isOn); on(); s.pick(range: .days7); #expect(!r.isOn); on(); s.go(.now); #expect(!r.isOn)
    }

    // MARK: Drawn

    private func hosted(_ v: some View, _ size: CGSize) -> NSWindow {
        let w = NSWindow(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: v.frame(width: size.width, height: size.height)); w.orderFrontRegardless(); w.contentView!.layoutSubtreeIfNeeded(); return w
    }
    /// A busy Mac draws later. What is waited for has to come all the same.
    private func soon(_ holds: () -> Bool) async throws -> Bool { for _ in 0..<1500 { if holds() { return true }; try await Task.sleep(for: .milliseconds(20)) }; return holds() }
    private func stage(_ v: NSView?) -> ReplayStage? { guard let v else { return nil }; if let s = v as? ReplayStage { return s }; for q in v.subviews { if let s = stage(q) { return s } }; return nil }
    @Test func aGraphIsReplayedAtEverySizeAndClosingEndsIt() async throws {
        for size in [CGSize(width: 260, height: 200), .init(width: 640, height: 320), .init(width: 1500, height: 420)] {
            let c = ChartCursor(), w = hosted(RunningChart(id: "t", lines: ReplayScene.lines(3, 12), caption: "", ticks: [], question: "", finding: "", height: 120, figure: { "\(Int($0))" }, time: { "\(Int($0 * 12))" }, cursor: c), size)
            try await Task.sleep(for: .milliseconds(100)); #expect(c.replay.track != nil); #expect(stage(w.contentView) == nil, "nothing of it is there at rest")
            c.replay.begin(still: false); try await Task.sleep(for: .milliseconds(200)); let s = try #require(stage(w.contentView)); #expect(s.bounds.width > 100 && s.bounds.height > 60)
            c.replay.pause(); c.replay.seek(0.5); #expect(abs(c.replay.share - 0.5) < 1e-6); let line = try #require(s.lineX); #expect(abs(line - s.bounds.width / 2) < 0.6)
            w.contentView = nil; w.close(); try await Task.sleep(for: .milliseconds(100)); #expect(!c.replay.isOn)
        }
    }
    /// The charts of all Macs, of one Mac and of a drive can be replayed, and go on being so after they were drawn again.
    @Test func howBusyAndTheDriveHaveAReplay() async throws {
        for q in [DashPreview.macs, .five, .mac] {
            let s = q.store, w = hosted(MacsPage(store: s), .init(width: 980, height: 860)); defer { w.close() }
            try await Task.sleep(for: .milliseconds(400)); #expect(s.macCursor.replay.track != nil, "\(q)")
            s.pick(measure: .cpu); try await Task.sleep(for: .milliseconds(300)); #expect(s.macCursor.replay.track != nil, "\(q), processor")
        }
        let s = DashPreview.driveOpen.store, w = hosted(MacsPage(store: s), .init(width: 980, height: 1400)); defer { w.close() }
        try await Task.sleep(for: .milliseconds(400)); #expect(s.driveCursor.replay.track != nil)
    }
    /// The chart that goes takes its own track with it, not that of the one that came in its place.
    @Test func aChartThatGoesLeavesTheNextOneItsReplay() async throws {
        struct Two: View { let c: ChartCursor, k: Int; var body: some View { RunningChart(id: "two", lines: ReplayScene.lines(3, 12), caption: "", ticks: [], question: "", finding: "", height: 120, figure: { "\(Int($0))" }, time: { "\(Int($0 * 12))" }, cursor: c).id(k).transition(.opacity) } }
        let c = ChartCursor(), w = hosted(Two(c: c, k: 0), .init(width: 640, height: 320)); defer { w.close() }; try await Task.sleep(for: .milliseconds(150)); #expect(c.replay.track != nil)
        for k in 1...3 { (w.contentView as? NSHostingView<AnyView>)?.rootView = AnyView(EmptyView()); w.contentView = NSHostingView(rootView: Two(c: c, k: k).frame(width: 640, height: 320)); w.contentView!.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150)); #expect(c.replay.track != nil, "\(k)") }
    }
    /// Escape and R soon after each other: what the first replay leaves behind must not end the second.
    @Test func aReplayThatEndedDoesNotEndTheNext() async throws {
        let c = ChartCursor(), w = hosted(RunningChart(id: "n", lines: ReplayScene.lines(3, 12), caption: "", ticks: [], question: "", finding: "", height: 200, figure: { "\(Int($0))" }, time: { "\(Int($0 * 12))" }, cursor: c), .init(width: 640, height: 320)); defer { w.close() }
        try await Task.sleep(for: .milliseconds(150)); let r = c.replay; r.begin(still: false); #expect(try await soon { stage(w.contentView) != nil })
        // R waits already while the first picture is taken away, so the next one begins before the picture has had its last word. AppKit may hold the old picture until then, and so does this test.
        let old = try #require(stage(w.contentView)); r.stop(); DispatchQueue.main.async { r.begin(still: false) }
        w.contentView!.layoutSubtreeIfNeeded(); try #require(old.window == nil && !r.isOn)
        try await Task.sleep(for: .milliseconds(150)); #expect(r.isOn, "the second goes on"); #expect(stage(w.contentView).map { $0 !== old } == true); r.stop(); withExtendedLifetime(old) {}
    }
    /// The mouse and the keys themselves, through the window: a click, two quick ones, a drag, Space, an arrow and Escape.
    @Test func theMouseAndTheKeysReachIt() async throws {
        _ = NSApplication.shared; let c = ChartCursor(), size = CGSize(width: 640, height: 320), r = c.replay
        let w = hosted(RunningChart(id: "m", lines: ReplayScene.lines(3, 12), caption: "", ticks: [], question: "", finding: "", height: 200, figure: { "\(Int($0))" }, time: { "\(Int($0 * 12))" }, cursor: c), size); defer { w.close() }
        try await Task.sleep(for: .milliseconds(150)); var n = 0
        func mouse(_ t: NSEvent.EventType, _ x: CGFloat) async throws {
            n += 1; let e = try #require(NSEvent.mouseEvent(with: t, location: .init(x: x, y: 150), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: n, clickCount: 1, pressure: 1)); w.sendEvent(e); try await Task.sleep(for: .milliseconds(15))
        }
        func click(_ x: CGFloat) async throws { try await mouse(.leftMouseDown, x); try await mouse(.leftMouseUp, x) }
        try await click(200); #expect(c.pinned != nil && !r.isOn, "with no replay a click keeps a reading, as before")
        r.begin(still: false); #expect(c.pinned == nil); try await Task.sleep(for: .milliseconds(200))
        try await click(200); #expect(r.phase == .paused && c.pinned == nil); try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1)); try await click(200); #expect(r.phase == .playing && !r.loops)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1)); try await click(200); try await click(200); #expect(r.phase == .playing && r.loops)
        let s = try #require(stage(w.contentView)), left = s.convert(CGPoint.zero, to: nil).x
        try await mouse(.leftMouseDown, 150); for x in [160, 200, 260, left + s.bounds.width * 0.75] { try await mouse(.leftMouseDragged, x) }; #expect(r.phase == .paused && abs(r.share - 0.75) < 0.01); try await mouse(.leftMouseUp, left + s.bounds.width * 0.75); #expect(r.phase == .playing)
        func key(_ code: UInt16, _ t: String) async throws { let e = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: t, charactersIgnoringModifiers: t, isARepeat: false, keyCode: code)); w.sendEvent(e); try await Task.sleep(for: .milliseconds(40)) }
        try await key(49, " "); #expect(r.phase == .paused); let x = r.share; try await key(123, "\u{F702}"); #expect(r.share < x); try await key(37, "l"); #expect(!r.loops); try await key(53, "\u{1B}"); #expect(!r.isOn && c.at == nil)
        #expect(try await soon { stage(w.contentView) == nil }); let changed = r.changed, from = CACurrentMediaTime(); var said: [String] = []; r.changed = { said.append(String(format: "%.2f %@", CACurrentMediaTime() - from, r.isOn ? "begins" : "ends")); changed() }
        try await key(15, "r"); #expect(try await soon { r.isOn }, "\(said), the keys go to \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nobody"), \(r.track == nil ? "nothing" : "something") to replay"); r.stop()
    }
    private func click(_ w: NSWindow, _ at: CGPoint, _ n: Int) async throws {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { w.sendEvent(try #require(NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: n, clickCount: 1, pressure: 1))); try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(60))
    }
    /// The graph in the menu opens the window with a click. In a replay the same click pauses, and Escape leads back to now without closing the menu.
    @Test func aClickOnTheMenuGraphPausesAReplayAndOpensNothing() async throws {
        _ = NSApplication.shared; var opened = 0
        let from = PanelPreview.graphProjects.store, s = PanelStore(model: from.model, links: PanelLinks(openDashboard: { opened += 1 }, openSettings: { _ in }, quit: {}, close: {})); s.update()
        let g = try #require(s.picture.graph), r = s.graphCursor.replay, w = hosted(PanelGraph(store: s, graph: g), .init(width: 380, height: 220)); defer { w.close() }
        try await Task.sleep(for: .milliseconds(200)); #expect(r.track != nil)
        // Where its lines are, asked of a replay that is then ended.
        r.begin(still: false); try await Task.sleep(for: .milliseconds(200)); let v = try #require(stage(w.contentView)); #expect(v.bounds.width > 200 && v.bounds.height > 40); let mid = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil); r.stop(); try await Task.sleep(for: .milliseconds(200))
        try await click(w, mid, 1); #expect(opened == 1 && !r.isOn)
        r.begin(still: false); try await Task.sleep(for: .milliseconds(200)); #expect(r.phase == .playing)
        try await click(w, mid, 2); #expect(r.phase == .paused && opened == 1); try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1)); try await click(w, mid, 3); #expect(r.phase == .playing && opened == 1)
        #expect(ReplayKeys.takes(.press(.activate), in: w) && r.phase == .paused && opened == 1); #expect(ReplayKeys.takes(.close, in: w) && !r.isOn); #expect(!ReplayKeys.takes(.close, in: w))
        try await Task.sleep(for: .milliseconds(200)); try await click(w, mid, 4); #expect(opened == 2)
        r.begin(still: false); s.didClose(); #expect(!r.isOn)
    }
    /// The chart of all Macs and that of one: played with their silences, held while new readings come, and ended by another Mac or measure.
    @Test func theMacsAreReplayed() async throws {
        for p in [DashPreview.macs, .mac] {
            let s = p.store, r = s.macCursor.replay, w = hosted(MacsPage(store: s), .init(width: 980, height: 760)); defer { w.close() }
            try await Task.sleep(for: .milliseconds(250)); #expect(r.track?.marks.contains { !$0.isReading } == true, "\(p)"); r.begin(still: false); try await Task.sleep(for: .milliseconds(200)); #expect(stage(w.contentView) != nil)
            r.pause(); r.seek(0.7); let l = try #require(p == .mac ? s.macs.line : s.macs.sumLines.first), at = try #require(s.macCursor.at); #expect(abs(at - 0.7) < 0.03 && l.value(at: at) != nil && s.macCursor.pointed == nil)
            s.draw(force: true); #expect(r.isOn); s.pick(measure: .pressure); #expect(!r.isOn)
        }
    }
    /// The small days of History: a click shows a day, and in a replay it pauses and the day is named. Another question ends the replay.
    @Test func theDaysOfHistoryAreReplayed() async throws {
        let s = DashPreview.agents.store, c = s.chats, d = try #require(c.days), r = c.dayCursor.replay, w = hosted(ChatHead(chats: c, days: d, width: 1000), .init(width: 1000, height: 76)); defer { w.close() }
        try await Task.sleep(for: .milliseconds(200)); #expect(r.track?.marks.count == d.bars.count)
        r.begin(still: false); try await Task.sleep(for: .milliseconds(200)); let v = try #require(stage(w.contentView)); #expect(v.bounds.width > 100 && v.bounds.height > 30)
        let day = try #require(d.bars.last { $0.chats > 0 }), at = v.convert(CGPoint(x: min(v.bounds.width - 2, max(2, v.bounds.width * Double(day.id) / Double(d.bars.count - 1))), y: v.bounds.midY), to: nil)
        try await click(w, at, 1); #expect(r.phase == .paused && c.query.day == nil)
        r.seek(1); #expect(d.place(c.dayCursor.at) == d.bars.count - 1); r.stop(); try await Task.sleep(for: .milliseconds(200)); try await click(w, at, 2); #expect(c.query.day == day.from..<day.to)
        r.begin(still: false); #expect(r.isOn); s.narrow { $0.span = .month }; try await Task.sleep(for: .milliseconds(200)); #expect(!r.isOn)
    }
    /// The window's store goes before its views do: a head and a review that are drawn once more must not stop the app.
    @Test func theHeadOfHistoryOutlivesItsWindow() async throws {
        weak var gone: DashStore?; var kept: (ChatStore, ReviewsStore, ChatDays)?
        try autoreleasepool { let s = DashPreview.agents.store; gone = s; kept = (s.chats, s.reviews, try #require(s.chats.days)) }
        #expect(try await soon { gone == nil }); let (c, r, d) = try #require(kept)
        #expect(c.query == ChatQuery() && c.chosen.isEmpty && c.dash.model.isPreview && r.dash === c.dash)
        let w = hosted(ChatHead(chats: c, days: d, width: 1000), .init(width: 1000, height: 76)); defer { w.close() }
        c.dayCursor.replay.begin(still: true); try await Task.sleep(for: .milliseconds(100)); c.dayCursor.replay.stop(); w.contentView?.layoutSubtreeIfNeeded(); #expect(c.query == ChatQuery())
    }
    /// A chat's own line with its work under it. Another chat ends the replay.
    @Test func aChatIsReplayed() async throws {
        let s = DashPreview.run.store, c = s.chats, r = c.storyCursor.replay, w = hosted(ChatSide(store: s, chats: c), .init(width: 380, height: 900)); defer { w.close() }
        let story = try #require(c.story); #expect(RunningChart.isEnough(story.lines))
        #expect(try await soon { r.track != nil }); r.begin(still: false); #expect(try await soon { stage(w.contentView) != nil }); r.pause(); r.seek(0.5); #expect(c.storyCursor.at.map { $0 <= 0.5 + 1e-9 } == true)
        let other = try #require(c.rows.first { !c.chosen.contains($0.id) }); c.choose([other.id]); #expect(try await soon { !r.isOn })
    }
    /// What Overview adds up is another graph with another period or measure.
    @Test func anotherPeriodOfOverviewEndsItsReplay() {
        let s = DashPreview.overview.store, r = s.workCursor.replay
        for change in [{ s.workSpan = s.workSpan == .week ? .today : .week }, { s.workMeasure = s.workMeasure == .chats ? .tokens : .chats }] as [@MainActor () -> Void] { r.track = .init(columns: 9); r.begin(still: false); #expect(r.isOn); change(); #expect(!r.isOn) }
    }
    @Test func theHeadRidesOnTheLine() {
        let h = ReplayHead(runs: [[.init(x: 0.2, y: 0), .init(x: 0.4, y: 0.5)], [.init(x: 0.6, y: 1), .init(x: 0.8, y: 0.2)]], colour: .red, isSmooth: false, stays: false).course
        #expect(h.y(at: 0.1) == nil && h.y(at: 0.5) == nil && h.y(at: 0.9) == nil); #expect(near(h.y(at: 0.3), 0.25) && near(h.y(at: 0.7), 0.6))
        let t = ReplayHead(runs: [[.init(x: 0, y: 0), .init(x: 0.5, y: 0.5), .init(x: 0.7, y: 0.9)]], colour: .red).course; #expect(near(t.y(at: 0.5), 0.5) && near(t.y(at: 1), 0.9))
        #expect(ReplayHead(runs: [], colour: .red).course.y(at: 0.5) == nil)
    }
}
