import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// The entrance as a scene of the set-up films: he is the cause of every light, nothing jumps, it ends in time, and he lands exactly where the page has him.
@Suite struct WatchStageTests {
    static let page = CGSize(width: 996, height: 700)
    static func isSame(_ a: CGRect, _ b: CGRect) -> Bool { [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height].allSatisfy { abs($0) < 1e-6 } }
    static func scene(_ arrived: [Double?], symbols: [String] = [Symbols.laptop, Symbols.macMini, Symbols.laptop, Symbols.macStudio, Symbols.otherMac], from: CGRect? = .init(x: 434, y: 150, width: 128, height: 93), more: Int = 0) -> WatchScene {
        var s = WatchScene(); s.macs = arrived.enumerated().map { .init(id: "\($0)", title: "Mac \($0)", code: nil, symbol: symbols[$0 % symbols.count], agents: $0 == 1 ? 0 : 2, arrived: $1, brand: Brand["claude"]) }
        s.home = .init(x: 20, y: 22, width: 44, height: 32); s.plot = 160...800; s.from = from; s.moreMacs = more; return s
    }
    /// Answers as they really come: at once, one after the other, late, some never, none.
    static let answers: [[Double?]] = {
        var all: [[Double?]] = []; for n in 1...5 { all += [Array(repeating: 0, count: n), (0..<n).map { 320 + 190 * Double($0) }, (0..<n).map { 900 - 150 * Double($0) }, (0..<n).map { $0 % 2 == 0 ? 120 : nil }, (0..<n).map { $0 == n - 1 ? 2300 : 200 }, Array(repeating: nil, count: n), (0..<n).map { 700 * Double($0) }] }; return all }()

    @Test func itIsNeverLongerThanItMayBe() {
        for a in Self.answers { for from in [Self.scene([]).from, nil] { for size in [Self.page, CGSize(width: 620, height: 420), CGSize(width: 2400, height: 1300)] {
            let s = WatchStage(Self.scene(a, from: from), size), p = s.plan; #expect(p.whole < WatchBeat.whole && p.whole > 2000, "\(a) \(size) \(p.whole)")
            #expect(p.down >= p.hops.last?.lands ?? 0 && p.leaves > p.down && p.lands > p.top)
        } } }
        for n in 1...5 { for h in WatchStage(Self.scene(Array(repeating: 0, count: n)), Self.page).plan.hops { #expect(h.takes * 1.35 >= 470, "a leap at \(470 / h.takes) of the films' own pace") } }
        let three = WatchStage(Self.scene([60, 200, 350]), Self.page).plan.whole, one = WatchStage(Self.scene([60]), Self.page).plan.whole; #expect(three > 3200 && three < 4600 && one > 2200 && one < 2800, "\(three) \(one)")
    }
    /// He lands on each Mac that has answered, after it has, and only his landing puts its light on. The others stay dark.
    @Test func onlyHisWeightWakesAMac() throws {
        for a in Self.answers {
            let s = WatchStage(Self.scene(a), Self.page); #expect(Set(s.plan.hops.map(\.mac)).count == s.plan.hops.count)
            for h in s.plan.hops { let heard = try #require(a[h.mac]); #expect(h.now >= heard) }
            for (i, x) in a.enumerated() { if x.map({ $0 < 1300 }) ?? false { #expect(s.plan.hops.contains { $0.mac == i }, "\(a) \(i)") } }
            for i in a.indices {
                let at = s.plan.hops.first { $0.mac == i }?.lands
                for t in stride(from: 0, through: s.plan.whole, by: 50) { let m = s.mac(i, t); if at.map({ t <= $0 }) ?? true { #expect(m.light == 0 && m.card == 0) } }
                let end = s.mac(i, s.plan.whole); #expect(at == nil ? end.light == 0 : end.light > 0.99); #expect((end.card > 0.9) == (at != nil && i != 1), "no agent, no card")
                if let at { let q = s.pose(at + 1); #expect(abs(q[.x] - s.places[i]) < 6 * s.unit + 1 && abs(q[.y] - s.floor + WatchStage.height(s.mac(i, 0).shape) * s.unit) < 14) }
            }
            #expect((s.plan.glad != nil) == (s.plan.hops.count == a.count), "joy only when all are awake")
        }
    }
    /// The first picture is the page before Start and the last one the head of the page, to the point: his mark, exactly.
    @Test func heLandsExactlyInTheHead() {
        for a in Self.answers { for from in [Self.scene([]).from, nil] {
            let g = Self.scene(a, from: from), s = WatchStage(g, Self.page), first = s.pose(0), last = s.pose(s.plan.whole), at = WatchStage.Spot(g.home), was = WatchStage.Spot(from ?? g.home)
            for (q, p) in [(first, was), (last, at)] { #expect(q[.x] == p.x && q[.y] == p.y && q[.size] == p.size); for (v, r) in zip(q.values.dropFirst(2).dropLast(), MahPose.atRest.dropFirst(2).dropLast()) { #expect(v == r) } }
            #expect(s.edge(0) == (from == nil ? Double(Self.page.width) : 0) && s.edge(s.plan.whole) == Double(Self.page.width))
        } }
        #expect(WatchStage.Spot(.init(x: 20, y: 22, width: 44, height: 32)).y == 54 && WatchStage.Spot(.init(x: 434, y: 150, width: 128, height: 93)).y == 243, "on the lower edge of the face")
    }
    /// The Macs of the page before Start are the ones on the floor: they go there from their places and grow, and stand before he lands on the first.
    @Test func theMacsComeFromThePageBeforeStart() {
        var g = Self.scene([0, 0, 0]); for i in 0..<3 { g.macs[i].was = .init(x: 340 + 130 * Double(i), y: 420, width: 56, height: 37) }; let s = WatchStage(g, Self.page), land = s.plan.hops[0].lands
        for i in 0..<3 {
            let a = s.mac(i, 0), b = s.mac(i, land); #expect(a.x == 368 + 130 * Double(i) && a.y == 456 && abs(a.size * WatchMacLook.row - 56) < 1e-9 && a.alpha == 1 && a.light == 0)
            #expect(abs(b.x - s.places[i]) < 0.6 && abs(b.y - s.floor) < 0.6 && abs(b.size - s.unit) < 0.01, "\(b)"); let c = s.mac(i, s.plan.whole); #expect(c.x == s.places[i] && c.y == s.floor && c.size == s.unit && c.foot == 26)
            var was = a.x; for t in stride(from: 0.0, through: 900, by: 1000 / 120.0) { let m = s.mac(i, t); #expect(abs(m.x - was) < 12); was = m.x }
        }
    }
    /// As he leaves, each Mac goes to its picture in the rows and stands there when he lands and the page opens, so none is seen twice. Its name is gone by then. One whose place is not known has faded.
    @Test func theMacsGoToTheirRows() {
        for n in 1...5 { for size in [Self.page, CGSize(width: 620, height: 420), CGSize(width: 1800, height: 1100)] {
            var g = Self.scene(Array(repeating: 0, count: n)); for i in 0..<n where i != 3 { g.macs[i].goes = .init(x: 20, y: 130 + 84 * Double(i), width: 64, height: 42) }; let s = WatchStage(g, size), p = s.plan
            for i in 0..<n {
                let a = s.mac(i, p.leaves), b = s.mac(i, p.lands); #expect(a.x == s.places[i] && a.y == s.floor && a.size == s.unit && a.alpha == 1 && a.named == 1 && !a.isSmall)
                guard let r = g.macs[i].goes else { #expect(b.alpha == 0 && b.named == 0); continue }
                #expect(abs(b.x - r.midX) < 1.5 && abs(b.y - r.maxY + 1) < 1.5 && abs(b.size * WatchMacLook.row - r.width) < 0.6 && b.alpha == 1 && b.named == 0 && b.isSmall && b.light > 0.99, "\(n) \(size) \(i): \(b)")
                var was = a; let far = hypot(r.midX - a.x, r.maxY - a.y)
                for t in stride(from: p.leaves, through: p.whole, by: 1000 / 120.0) {
                    let m = s.mac(i, t), foot = CGPoint(x: m.x, y: m.y).applying(m.moved); #expect(hypot(m.x - was.x, m.y - was.y) < 0.075 * far + 1, "\(n) \(size) \(i) \(t)"); was = m
                    #expect(hypot(foot.x - m.x, foot.y - m.y) < 12 * s.unit, "his push moves it on its foot, wherever it is")
                }
            }
        } }
    }
    /// He is as large as the Macs before he leaves the ground, so the first leap is a leap and no zoom. In a replay he keeps his size.
    @Test func heGrowsBeforeHeLeaps() {
        for from in [Self.scene([]).from, nil] {
            let s = WatchStage(Self.scene([0, 0, 0], from: from), Self.page), a = s.start.size, k = s.pose(s.plan.hops[0].at)[.size]; #expect(from == nil ? k == a : k > a + 0.85 * (s.unit - a) && k < s.unit * 1.05, "\(a) \(k) \(s.unit)")
            #expect(abs(s.pose(s.plan.hops[0].lands)[.size] - s.unit) < 0.02)
        }
    }
    /// Answers come while it plays, each only when it comes. Nothing he has done is changed, and nothing jumps, in every size of the page: no picture is further from the one before than his throw to the head takes him, about an eighth of his own width.
    @Test func nothingJumpsWhenAnAnswerComes() {
        for size in [Self.page, CGSize(width: 620, height: 420), CGSize(width: 1800, height: 1100)] { for a in Self.answers {
            var told: [Double?] = a.map { _ in nil }, s = WatchStage(Self.scene(told), size), was = s.pose(0), t = 0.0, worst = 0.0, when = 0.0
            while t < s.plan.whole {
                t += 1000 / 120.0; let new = a.map { x in x.flatMap { $0 <= t ? $0 : nil } }
                if new != told { let before = s.pose(t); told = new; s = WatchStage(Self.scene(told), size); let after = s.pose(t); for k in [MahPose.Part.x, .y] { #expect(abs(before[k] - after[k]) < 0.6, "\(a) \(t)") }; #expect(abs(before[.high] - after[.high]) < 0.03 && abs(before[.turn] - after[.turn]) < 1.2, "\(a) \(t) \(before[.high] - after[.high]) \(before[.turn] - after[.turn])") }
                let q = s.pose(t), d = hypot(q[.x] - was[.x], q[.y] - was[.y]) / s.unit * min(1, 1000 / size.width); if d > worst { worst = d; when = t }; was = q
            }
            #expect(worst < 30, "\(size) \(a): \(worst) at \(when)")
        } }
    }
    /// Nothing cuts a leap: all of him stays on the page.
    @Test func heStaysOnThePage() {
        for size in [Self.page, CGSize(width: 620, height: 420), CGSize(width: 1800, height: 1100)] { for a in Self.answers {
            let s = WatchStage(Self.scene(a, from: .init(x: size.width / 2 - 64, y: size.height * 0.2, width: 128, height: 93)), size)
            for t in stride(from: 0, through: s.plan.whole, by: 8) {
                let q = s.pose(t), k = q[.size], top = q[.y] - (36 + q[.gap] + 120 * q[.high]) * k; #expect(top > -1 && q[.y] < size.height && q[.x] - 96 * k > 0 && q[.x] + 96 * k < size.width, "\(size) \(a) \(t) \(top)")
            }
            for i in a.indices { let b = s.mac(i, 0).bounds; #expect(b.minX > 0 && b.maxX < size.width && b.maxY < size.height) }
        } }
    }
    /// From one Mac to nine, five of them in the row and the others in a figure beside it: all of it is on the page, it is over in time, and he lands in the head.
    @Test(arguments: 1...9) func fromOneToNineMacs(_ n: Int) {
        for size in [Self.page, CGSize(width: 620, height: 420), CGSize(width: 1400, height: 900)] {
            let on = min(n, WatchScene.mostMacs), g = Self.scene((0..<on).map { 150 * Double($0) }, more: n - on), s = WatchStage(g, size); #expect(s.plan.hops.count == on && s.plan.glad != nil && s.plan.whole < WatchBeat.whole)
            for i in 0..<on { let b = s.mac(i, 0).bounds; #expect(b.minX > 0 && b.maxX < size.width); if i > 0 { #expect(b.minX > s.places[i - 1] && s.places[i] - s.places[i - 1] > 80, "\(n) \(size)") } }
            if n > on { #expect(s.places[on - 1] + 0.7 * WatchStage.step * s.unit + 14 < size.width, "the figure of the others is on the page") }
            #expect(s.pose(s.plan.whole).values == s.pose(1e6).values && s.pose(1e6)[.x] == Double(g.home.midX))
        }
    }
    @Test func everyMacIsTheOneItIs() {
        #expect(WatchStage.shape("laptopcomputer") == .macBook && WatchStage.shape(Symbols.laptop) == .macBook && WatchStage.shape(Symbols.macMini) == .mini && WatchStage.shape(Symbols.macStudio) == .studio && WatchStage.shape(Symbols.otherMac) == .iMac)
    }
}
/// The same in its view: what it covers, that it ends, and that nothing runs then.
@MainActor @Suite struct WatchStageViewTests {
    static let page = WatchStageTests.page
    static func scene(_ arrived: [Double?], from: CGRect? = .init(x: 434, y: 150, width: 128, height: 93), more: Int = 0) -> WatchScene { WatchStageTests.scene(arrived, from: from, more: more) }
    private func window(_ v: NSView) -> NSWindow { let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: Self.page.width, height: Self.page.height), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = v; w.orderFrontRegardless(); return w }
    /// Low Power Mode, a hot Mac and Reduce Motion: the page is there at once, without one picture of it.
    @Test func quietMeansStraightToThePage() async throws {
        let v = WatchEntranceView(frame: .init(origin: .zero, size: Self.page)); var ends = 0; v.ended = { ends += 1 }; v.isQuiet = { true }; let w = window(v); defer { w.close() }
        v.play(Self.scene([0, 0, 0])); #expect(v.isHidden && !v.isPlaying); for _ in 0..<40 where ends == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ends == 1 && v.frames == 0 && !v.isPlaying)
    }
    /// Where the rows are is asked once, as he leaves for the head.
    @Test func theRowsAreAskedForAsHeLeaves() {
        let v = WatchEntranceView(frame: .init(origin: .zero, size: Self.page)); var asked = 0; v.rows = { asked += 1; return ["0": .init(x: 20, y: 130, width: 64, height: 42)] }
        v.hold(Self.scene([0, 0]), at: 100); let p = v.plan; v.show(p.leaves - 1); #expect(asked == 0); for t in stride(from: p.leaves, through: p.whole, by: 8) { v.show(t) }; #expect(asked == 1 && v.plan == p)
    }
    /// With Macs that never answer it ends in its time. After its end nothing is drawn and no clock runs, a click ends it at once, and it can be played again.
    @Test func nothingRunsAfterIt() async throws {
        let v = WatchEntranceView(frame: .init(origin: .zero, size: Self.page)); var ends = 0; v.ended = { ends += 1 }; v.isQuiet = { false }; let w = window(v); defer { w.close() }
        let clock = ContinuousClock.now; v.play(Self.scene([nil, nil, nil], more: 4)); #expect(v.isPlaying)
        while ends == 0, clock.duration(to: .now) < .seconds(7) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ends == 1 && !v.isPlaying && clock.duration(to: .now) < .seconds(5.6)); let n = v.frames; try await Task.sleep(for: .milliseconds(700)); #expect(v.frames == n && ends == 1)
        #expect(v.layer?.sublayers?.allSatisfy { $0.animationKeys()?.isEmpty ?? true } == true)
        v.play(Self.scene([0, 0], from: nil)); try await Task.sleep(for: .milliseconds(300)); #expect(v.isPlaying); v.finish(); #expect(ends == 2 && !v.isPlaying)
    }
    /// In the head of the page he stands when the page comes. Another act than the one he came with is played, and with Reduce Motion it is simply so.
    @Test func heMovesOnlyWhenSomethingHappened() async throws {
        func face(_ v: NSView) -> FaceView? { v as? FaceView ?? v.subviews.lazy.compactMap(face).first }
        for isStill in [false, true] {
            func he(_ a: FaceAct) -> WatchFace { WatchFace(act: a, side: 44, ink: .green, isStill: isStill) }
            let h = NSHostingView(rootView: he(.ready)), w = window(NSView(frame: .init(origin: .zero, size: Self.page))); defer { w.close() }; h.frame = .init(x: 20, y: 22, width: 44, height: 32); w.contentView?.addSubview(h); h.layoutSubtreeIfNeeded()
            let f = try #require(face(h)); f.isQuiet = { false }; try await Task.sleep(for: .milliseconds(120)); #expect(!f.isMoving && f.frame.size == CGSize(width: 44, height: 32))
            h.rootView = he(.ready); h.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(60)); #expect(!f.isMoving, "the same again is nothing new")
            h.rootView = he(.waits); h.layoutSubtreeIfNeeded(); for _ in 0..<40 where !isStill && !f.isMoving { try await Task.sleep(for: .milliseconds(10)) }; #expect(f.isMoving != isStill); w.contentView?.subviews.forEach { $0.removeFromSuperview() }; #expect(!f.isMoving, "out of the window no clock runs")
        }
    }
    /// The flat Mac beside a lane: it moves when that Mac answers, stops or gets an agent, and then stands still. The same again moves nothing.
    @Test func aMacMovesOnlyWhenSomethingChanged() throws {
        let v = WatchMacPicture(frame: .init(x: 0, y: 0, width: 56, height: 37)), w = window(NSView(frame: .init(origin: .zero, size: Self.page))); defer { w.close() }; w.contentView?.addSubview(v); v.isQuiet = { false }
        func on(_ answers: Bool, _ works: Bool, still: Bool = false) { v.show(.macBook, answers: answers, works: works, icon: nil, isStill: still) }
        on(false, false); #expect(!v.isMoving && v.now.light == 0 && v.now.card == 0, "how it stands at first is no change")
        on(true, false); #expect(v.isMoving); for _ in 0..<60 where v.isMoving { v.step(16.7) }; #expect(!v.isMoving && v.now.light == 1 && v.now.card == 0)
        on(true, true); #expect(v.isMoving); for _ in 0..<60 where v.isMoving { v.step(16.7) }; #expect(!v.isMoving && v.now.light == 1 && v.now.card == 1); let n = v.changes
        on(true, true); #expect(!v.isMoving && v.changes == n); on(false, false, still: true); #expect(!v.isMoving && v.now.light == 0 && v.now.card == 0, "with Reduce Motion it is simply so")
        on(true, true); #expect(v.isMoving); v.removeFromSuperview(); #expect(!v.isMoving && v.now.light == 1, "out of the window no clock runs")
    }
    /// Before he moves and when he has landed he is the face of the page to the pixel, in light and in dark, on one and on two pixels a point.
    @Test func atRestHeIsTheFaceOfThePage() throws {
        for dark in [false, true] {
            let v = WatchEntranceView(frame: .init(origin: .zero, size: Self.page)); v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); let g = Self.scene([0, 0, 0])
            for (t, r) in [(0.0, try #require(g.from)), (WatchBeat.whole, g.home)] {
                v.hold(g, at: t); let he = try #require(v.layer?.sublayers?.last), scale = he.contentsScale, i = try #require(he.contents).self as! CGImage
                let face = try #require(FaceView.picture(MahFace(), size: r.size, over: 2, aside: 2, under: 2, scale: scale, ink: MahMark.ink(dark: dark), isStill: true))
                #expect(he.frame == r.insetBy(dx: -2, dy: -2) && i.width == face.width && i.dataProvider?.data as Data? == face.dataProvider?.data as Data?)
            }
        }
    }
    /// What one frame costs: his layer and the Mac that moves, at two pixels a point.
    @Test func aFrameIsCheap() {
        let v = WatchEntranceView(frame: .init(origin: .zero, size: Self.page)), g = Self.scene([0, 0, 0, 0, 0], more: 4); v.hold(g, at: 0); var all: [Double] = []
        for t in stride(from: 0, through: v.plan.whole, by: 1000 / 60) { let c = ContinuousClock.now; v.show(t); let d = c.duration(to: .now); all.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000) }
        all.sort(); let mean = all.reduce(0, +) / Double(all.count); print(String(format: "WATCH STAGE: %d frames, mean %.2f ms, p95 %.2f ms, worst %.2f ms", all.count, mean, all[Int(Double(all.count - 1) * 0.95)], all[all.count - 1])); #expect(mean < 4)
    }
}

/// The words of the old entrance that WatchTests.swift still uses. They say nothing about the new one and go with those two tests.
extension WatchBeat {
    static func between(_ t: Double, _ a: Double, _ b: Double) -> Double { ease((t - a) / (b - a)) }
    static func leaves(_ i: Int, _ m: WatchScene.Mac) -> Double? { m.arrived.flatMap { $0 > 1650 ? nil : max(460 + 135 * Double(i), $0) } }
    static func veil(_ t: Double) -> Double { between(t, 30, 530) * (1 - between(t, 2210, 2700)) }
    static func sweep(_ t: Double) -> Double { between(t, 2340, 3530) }
    static func pose(_ t: Double, _ macs: [WatchScene.Mac]) -> EyePose {
        var e = EyePose(); let n = macs.count
        for l in macs.enumerated().compactMap({ i, m in leaves(i, m).map { (at: $0, down: n < 2 ? 0 : -0.75 + 1.5 * Double(i) / Double(n - 1)) } }).sorted(by: { $0.at < $1.at }) { let k = between(t, l.at - 90, l.at + 130); e.look += (-1 - e.look) * k; e.down += (l.down - e.down) * k }
        let home = between(t, 1990, 2220); e.look *= 1 - home; e.down *= 1 - home; return e
    }
}
