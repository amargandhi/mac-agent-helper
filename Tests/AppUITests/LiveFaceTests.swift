import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The acts of the live face, frame by frame, without a screen, and which moment gives which.
@Suite @MainActor struct LiveFaceTests {
    static let all: [FaceAct] = [.asleep, .peeks, .starts, .wakes(working: true), .wakes(working: false), .fails, .noAccounts, .noChats, .notFound, .noMacs, .greets, .page(1), .joins(0), .joins(3), .ready, .wellDone, .waits, .away, .reads(1), .reads(6), .nightShift, .carries(0), .carries(4), .carries(5), .carries(10), .landed, .secondWind]
    private func run(_ f: inout FaceActor, most: Int = 600) -> [MahFace] { var out = [f.pose]; while out.count < most { let on = f.step(1.0 / 60); out.append(f.pose); if !on { break } }; return out }

    /// No act goes on for ever or jumps, whichever act it comes from and whenever it comes in, and it ends exactly where its still picture is.
    @Test func everyActEndsWhereItsStillPictureIs() {
        let to = CGVector(dx: -0.8, dy: 0.6)
        for a in Self.all { for b in Self.all where a != b { for cut in [600, 17, 33] {
            var f = FaceActor(stillAt: a == .asleep ? .away : .asleep, toward: to); f.play(a, toward: to); _ = run(&f, most: cut); f.play(b, toward: to); let p = run(&f), end = FaceActor(stillAt: b, toward: to)
            #expect(p.count < 140, "\(a) to \(b): \(p.count) frames"); #expect(f.pose == end.pose && f.filled == end.filled && !f.isMoving, "\(a) to \(b)")
            for (x, y) in zip(p, p.dropFirst()) { #expect(abs(x[.gap] - y[.gap]) < 14 && abs(x.up - y.up) < 14 && abs(x[.turn] - y[.turn]) < 4 && abs(x[.lineTurn] - y[.lineTurn]) < 4 && abs(x[.high] - y[.high]) < 0.12 && abs(x[.lookX] - y[.lookX]) < 8.5 && abs(x[.lookY] - y[.lookY]) < 8.5 && abs(x[.open] - y[.open]) < 0.45, "\(a) to \(b)") }
        } } }
    }
    /// The movement is the films' own: the nod for "yes" has the numbers of the recorded piece at every moment.
    @Test func hisNodIsThatOfTheFilms() throws {
        let nod = FaceTrack().nods(0), piece = FilmPiece.named("yes")
        for t in stride(from: 0.0, through: 560, by: 8) { let q = try #require(piece.picture(at: t).mah); #expect(abs(nod.value(.gap, t) - q[.gap]) < 0.1 && abs(nod.value(.high, t) - q[.high]) < 0.002, "\(t): \(nod.value(.gap, t)) \(q[.gap])") }
        #expect([0.0, 90, 250, 700].allSatisfy { abs(FaceTrack.spring($0, 0.45) - FilmActor.spring($0, 0.45)) < 1e-12 && abs(FaceTrack.spring($0, 0.36, 0.68) - FilmActor.spring($0, 0.36, 0.68)) < 1e-12 })
    }
    /// The whole body acts in every one of them: the lid leans, he gathers himself low and wide before he leaps, his bar tilts in the air, and he comes down wide.
    @Test func heGathersLeapsAndLandsWide() {
        for a in [FaceAct.ready, .wellDone, .landed, .greets, .joins(1), .reads(3), .nightShift, .secondWind, .wakes(working: true)] {
            var f = FaceActor(stillAt: .wellDone); f.play(a); let p = run(&f), off = p.firstIndex { $0.up > 0.5 }!, top = p.indices.max { p[$0].up < p[$1].up }!, down = p[top...].firstIndex { $0.up < 0.5 }!
            #expect(p[..<off].contains { $0[.high] < 0.92 && $0[.wide] > 1.04 } && p[top].up > 30, "\(a) \(p[top].up)"); #expect(p[off...down].contains { abs($0[.lineTurn]) > 3 && $0[.gap] > 6 } && p[down...].prefix(12).contains { $0[.high] < 0.92 }, "\(a)")
        }
        for a in [FaceAct.noAccounts, .noMacs, .notFound, .page(1), .waits, .noChats] { var f = FaceActor(stillAt: .wellDone); f.play(a); let p = run(&f); #expect(p.contains { abs($0[.turn]) > 2 } && p.allSatisfy { $0.up == 0 || abs($0[.lineTurn]) > 0 }, "\(a)") }
    }
    @Test func aSleeperKeepsBothEyesShutUntilAHandIsOnTheButton() {
        var f = FaceActor(stillAt: .asleep, toward: .init(dx: -1, dy: 0.5)); let low = f.pose.top; #expect(f.pose[.open] == 0 && f.pose.peek == 0 && f.pose[.turn] > 15 && f.pose[.high] < 0.9 && !f.step(1.0 / 60))
        f.play(.peeks, toward: .init(dx: -1, dy: 0.5)); let p = run(&f); #expect(p.last![.open] == 0 && p.last!.peek < -0.6 && p.last![.lookX] < 0 && p.last![.turn] < 0 && low > 0)      // the left eye, for a button at the left
        f.play(.asleep); #expect(run(&f).last!.peek == 0)
        var g = FaceActor(stillAt: .asleep); g.play(.peeks, toward: .init(dx: 1, dy: 0)); #expect(run(&g).last!.peek > 0.6)
    }
    /// Pressed, he stretches with his eyes shut, and is only half awake: nobody has answered yet.
    @Test func pressedItStretchesAndIsNotAwakeYet() {
        var f = FaceActor(stillAt: .peeks); f.play(.starts); let p = run(&f), top = p.max { $0.top < $1.top }!
        #expect(top[.high] > 1.12 && top[.gap] > 18 && top[.open] < 0.1 && p.last![.open] > 0.3 && p.last![.open] < 0.5 && p.last![.gap] < 2 && p.last!.up == 0)
    }
    /// Awake, one blink, a look down over the list, and up again. The whole of the stretch is seen also when the helper answers at once or comes back by itself.
    @Test func itWakesWithABlinkAndLooksAtTheList() {
        for from in [FaceAct.starts, .asleep, .peeks] {
            var f = FaceActor(stillAt: .asleep); if from != .asleep { f.play(from); _ = f.step(1.0 / 60) }
            f.play(.wakes(working: true)); let p = run(&f)
            #expect(p.contains { $0[.high] > 1.12 && $0[.open] < 0.1 }, "\(from)"); let wide = p.firstIndex { $0[.open] > 0.95 }!, blink = p[wide...].firstIndex { $0[.open] < 0.1 }!, down = p.firstIndex { $0[.lookY] > 8 && $0[.lookX] < -10 }!
            #expect(wide < blink && blink < down && f.pose == FaceActor(stillAt: .wellDone).pose, "\(from)")
            #expect(Double(p.count) / 60 < PanelStore.wakes + 0.95, "\(from) \(p.count)")
        }
    }
    @Test func whenItFailsItIsAsleepAgainAndNeverGlad() {
        var f = FaceActor(stillAt: .starts); f.play(.fails); let p = run(&f); #expect(f.pose == FaceActor(stillAt: .asleep).pose && p.allSatisfy { $0.up < 4 && abs($0[.lookX]) < 3 })
    }
    /// A leap with shut eyes only where something went well.
    @Test func gladOnlyForGoodNews() {
        for a in Self.all { var f = FaceActor(stillAt: .away); f.play(a); let glad = run(&f).contains { $0.up > 20 && $0[.open] < 0.05 }; let may = switch a { case .greets, .joins, .ready, .wellDone, .reads, .nightShift, .landed, .secondWind: true; default: false }; #expect(glad == may, "\(a)") }
    }
    /// When something is done the joy is the largest leap of all and has a second one.
    @Test func theJoyIsTheLargest() {
        func leap(_ a: FaceAct, _ room: Double = 200) -> [Double] { var f = FaceActor(stillAt: .wellDone); f.play(a, room: room); return run(&f).map(\.up) }
        let joy = leap(.ready); for a in Self.all where a != .ready && a != .wellDone && a != .landed { #expect(leap(a).max()! < joy.max()!, "\(a)") }
        #expect(joy.max()! > 100 && zip(joy, joy.dropFirst()).count { $0 < 1 && $1 >= 1 } == 2)
        let low = leap(.ready, 72); #expect(low.max()! < 40 && low.max()! > 30)      // good news at the top of the menu: he leaps as high as there is room
    }
    /// Close under an edge every leap and every stretch stays under it.
    @Test func nothingGoesOverTheEdgeAboveHim() {
        for room in [33.0, 44, 60, 72, 100, 140] { for a in Self.all where a != .secondWind { for from in [FaceAct.wellDone, .asleep] {
            var f = from == .wellDone ? a.enters : FaceActor(stillAt: from); f.play(a, toward: .init(dx: -1, dy: 0.5), room: room); let top = run(&f).map(\.top).max()! - MahMark.high; #expect(top <= room, "\(a) from \(from): \(top) of \(room)") } } }
    }
    /// On the pages themselves there is room over him: nothing that holds him cuts what is outside his place, and an edge above him is seen.
    @Test func thePagesLeaveHimRoom() throws {
        func faces(_ v: NSView) -> [FaceView] { (v as? FaceView).map { [$0] } ?? v.subviews.flatMap(faces) }
        func seen<V: View>(_ size: CGSize, _ v: V) -> [FaceView] {
            let h = NSHostingView(rootView: v.frame(width: size.width, height: size.height)), w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = h; h.layoutSubtreeIfNeeded(); kept.append(w); return faces(h)
        }
        var kept: [NSWindow] = []; defer { kept.forEach { $0.close() } }
        let free = try #require(seen(.init(width: 200, height: 200), VStack { Spacer(); LiveFace(.ready, side: 64) }).first); #expect(free.room == 200, "\(free.room)")
        let edge = try #require(seen(.init(width: 200, height: 200), ScrollView { LiveFace(.ready, side: 64).padding(.top, 20) }).first); #expect(abs(edge.room - 20 * MahMark.wide / 64) < 1, "\(edge.room)")
        let down = PanelPreview.helperDown.store; down.settle(); let card = try #require(seen(.init(width: PanelStore.width, height: 560), PanelRoot(store: down)).first { $0.bounds.width == 64 }); #expect(card.room > 33, "helper: \(card.room)")      // the card cuts what is outside it
        let news = PanelPreview.byAccount.store; news.showPreview(news: .finished("Tidy the charts", seconds: 5980)); news.settle(); let line = try #require(seen(.init(width: PanelStore.width, height: 420), PanelRoot(store: news)).first { $0.bounds.width == 36 }); #expect(line.room > 60, "news: \(line.room)")
        let page = try #require(seen(.init(width: 520, height: 300), PageNote(title: PanelWords.noAccounts, detail: PanelWords.signInFirst, button: DashWords.openAccounts, face: .noAccounts)).first); #expect(page.room > 150 && page.bounds.width == 72, "page: \(page.room)")
    }
    /// One breath is slow and small, starts and ends at rest, and the whole of them lasts about a minute.
    @Test func aBreathIsSlowAndEnds() {
        let b = stride(from: 0, through: FaceBreath.seconds * 0.999, by: 1.0 / 30).map(FaceBreath.lift)
        #expect(b[0] == 0 && b.last! < 0.001 && b.allSatisfy { $0 >= 0 && $0 <= 1.0001 } && zip(b, b.dropFirst()).allSatisfy { abs($0 - $1) < 0.06 })
        #expect(FaceBreath.seconds * Double(FaceBreath.times) < 70)
        // Few steps, each too small to see (a face 64 wide: under a third of a point), and it ends lying still.
        let h = FaceBreath.steps.map(FaceBreath.lift), tops = ([0] + h).map { v in var f = FaceActor(stillAt: .asleep); f.breath = v; return f.pose.top * 64 / MahMark.wide }
        #expect(Double(h.count) / FaceBreath.seconds < 4 && h.last! < 0.0001 && zip(tops, tops.dropFirst()).allSatisfy { abs($0 - $1) < 0.34 } && tops.max()! - tops[0] > 1)
        var f = FaceActor(stillAt: .asleep); f.breath = 1; let was = f.pose; f.play(.starts); #expect(abs(f.pose.top - was.top) < 0.5)      // woken in the middle of a breath he goes on from there
    }
    /// Lines get finer against the size and lie on whole pixels at 1x and 2x.
    @Test func finerAndSharpAtEverySize() {
        for scale in [1.0, 2] { var was = 9.0
            for side in [28.0, 36, 44, 64, 72, 96] { let p = EyeInk.facePens(side: side, scale: scale), pt = p.outline * side / 18
                #expect(p.outline <= was + 0.2 && abs(pt * scale - (pt * scale).rounded()) < 0.001 && pt >= 1 && pt <= 2 && p.eye * side / 18 <= 1.5, "\(side) \(scale) \(pt)"); was = p.outline } }
        #expect(EyeInk.facePens(side: 18, scale: 2).outline == 1)
        // His own picture: the bar at the bottom, ink from the first pixel of a row to the last, never a grey neighbour above or below.
        for side in [28.0, 36, 44, 64, 72] { let i = FaceView.picture(FaceActor(stillAt: .wellDone).pose, size: .init(width: side, height: (side * FaceView.tall).rounded(.up)), scale: 1, ink: MahMark.ink(dark: false), isStill: true)!, r = NSBitmapImageRep(cgImage: i)
            let a = (0..<i.height).map { r.colorAt(x: i.width / 2, y: $0)!.alphaComponent }; #expect(a.allSatisfy { $0 < 0.02 || $0 > 0.98 } && a.last! > 0.98, "\(side) \(a)") }
    }
    /// The tallest and the widest moment of any act has room in his picture: nothing of him is at its edge, at any size.
    @Test func noLeapIsCut() {
        var seen: [MahFace] = []; for from in [FaceAct.asleep, .peeks, .away] { for a in Self.all { var f = FaceActor(stillAt: from); f.play(a, toward: .init(dx: 1, dy: 1)); let p = run(&f); seen.append(p.max { $0.top < $1.top }!); seen.append(p.max { abs($0[.dx]) + abs($0[.turn]) < abs($1[.dx]) + abs($1[.turn]) }!) } }
        for side in [28.0, 64] { let k = side / MahMark.wide, over = (FaceView.over * k).rounded(.up), aside = (FaceView.aside * k).rounded(.up), under = (FaceView.under * k).rounded(.up)
            for f in seen { let i = FaceView.picture(f, size: .init(width: side, height: (side * FaceView.tall).rounded(.up)), over: over, aside: aside, under: under, scale: 2, ink: .black)!, r = NSBitmapImageRep(cgImage: i)
                #expect((0..<i.width).allSatisfy { r.colorAt(x: $0, y: 0)!.alphaComponent < 0.02 } && (0..<i.height).allSatisfy { r.colorAt(x: 0, y: $0)!.alphaComponent < 0.02 && r.colorAt(x: i.width - 1, y: $0)!.alphaComponent < 0.02 }, "\(side) \(f)") } }
    }
    /// In every act he ends in there are two holes in a solid lid, one at each side, wherever he looks.
    @Test func twoEyesInEveryAct() {
        for a in Self.all { let f = FaceActor(stillAt: a, toward: .init(dx: -1, dy: 1)).pose, i = FaceView.picture(f, size: .init(width: 216, height: 156), over: 60, aside: 40, scale: 1, ink: .black)!, r = NSBitmapImageRep(cgImage: i), turn = f[.turn] * .pi / 180
            func ink(_ x: Double, _ y: Double) -> CGFloat { let u = (x - 108) * f[.wide], v = (y - 150) * f[.high]; return r.colorAt(x: Int(148 + f[.dx] + u * cos(turn) - v * sin(turn)), y: Int(216 + f[.y] - 36 - f[.gap] + u * sin(turn) + v * cos(turn)))!.alphaComponent }
            let y = 90 + f[.lookY]; for x in [75 + f[.lookX], 141 + f[.lookX]] { #expect(ink(x, y) < 0.3, "\(a)") }; #expect(ink(108 + f[.lookX], y) > 0.9 && ink(108, 45) > 0.9, "\(a)") }
    }
    // MARK: Where it stands
    private func woken() -> PanelStore { let s = PanelPreview.helperDown.store; s.settle(); return s }
    @Test func theCardStaysForTheFaceAndGoesWithThePanel() {
        let s = woken(); #expect(s.picture.alert?.issue == .helper && s.awoken == nil)
        s.model.connection = .live; s.model.readAt = Date(); s.update()
        #expect(!s.picture.down); if s.picture.alert == nil { #expect(s.awoken?.title == PanelWords.helperBack && s.awoken?.button == "" && !s.stops.contains(.alert)) } else { #expect(s.awoken == nil) }
        s.didClose(); #expect(s.awoken == nil && s.news == nil)
    }
    @Test func aClosedPanelWakesNobody() { let s = PanelPreview.helperDown.store; s.didClose(); s.model.connection = .live; s.model.readAt = Date(); s.update(); #expect(s.awoken == nil) }
    /// What needs the person comes before a face that wakes.
    @Test func aNeedComesFirst() {
        let s = woken(); s.model.fleet = PanelPreview.needsYou.store.model.fleet; s.model.connection = .live; s.model.readAt = Date(); s.update(); #expect(s.picture.alert != nil && s.awoken == nil)
    }
    /// No clock at rest and none without a window. The first picture of a sleeper is a sleeper.
    @Test func nothingRunsAtRest() {
        let v = FaceView(.asleep, toward: .zero, plays: true); v.frame = .init(x: 0, y: 0, width: 64, height: 47)
        #expect(!v.isMoving && !v.breathes && v.frames == 0); v.show(.asleep, toward: .zero); #expect(!v.isMoving)
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 80, height: 60), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView!.addSubview(v)
        #expect(!v.isMoving && v.breathes && v.frames > 0); let n = v.frames; v.show(.asleep, toward: .zero); #expect(v.frames == n)
        v.show(.peeks, toward: .init(dx: -1, dy: 0)); #expect(v.isMoving && v.breathes); v.show(.starts, toward: .zero); #expect(!v.breathes)
        v.removeFromSuperview(); #expect(!v.isMoving && !v.breathes)
        let still = FaceView(.asleep, toward: .zero, plays: false); still.isStill = true; still.frame = v.frame; w.contentView!.addSubview(still); #expect(!still.breathes && !still.isMoving); still.show(.wakes(working: false), toward: .zero); #expect(!still.isMoving && !still.breathes)      // Reduce Motion
        w.close()
    }
    /// Every act takes its clock away with its last picture: no display link, no timer, no movement of a layer. And his place on the page is as large as before, whatever he does.
    @Test func everyActLeavesNothingRunning() {
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 80, height: 60), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        for a in Self.all where !a.isAsleep && a != .away {
            let v = FaceView(a, toward: .init(dx: -1, dy: 0.5), plays: true); v.isQuiet = { false }; v.frame = .init(x: 8, y: 6, width: 64, height: 47); w.contentView!.addSubview(v); guard v.isMoving else { Issue.record("\(a) does not play"); continue }
            var n = 0; while v.isMoving, n < 400 { v.advance(1.0 / 60); n += 1 }; let drawn = v.frames
            #expect(!v.isMoving && !v.breathes && n < 140 && (v.layer?.sublayers ?? []).allSatisfy { ($0.animationKeys() ?? []).isEmpty } && v.frame == .init(x: 8, y: 6, width: 64, height: 47), "\(a) \(n)")
            v.show(a, toward: .zero); v.layoutSubtreeIfNeeded(); #expect(!v.isMoving && v.frames <= drawn + 1, "\(a)"); v.removeFromSuperview()
        }
        for side in [28.0, 36, 44, 52, 64, 72] { let h = NSHostingView(rootView: LiveFace(.ready, side: side, plays: false)); #expect(h.fittingSize == CGSize(width: side, height: (side * 13 / 18).rounded(.up)), "\(side)") }
    }
    @Test func theMenuBarIsGladOnceAndNeverBesideATrouble() {
        var f = FaceMotion(.work); f.gladden(); var n = 0, glad = 0, open = 9.0; while n < 300 { n += 1; let on = f.step(1.0 / 60); if f.pose.glad > 0 { glad += 1; open = min(open, f.pose.open) }; if !on { break } }
        #expect(n < 70 && glad > 20 && open < 0.05 && f.pose == .rest)
        for g in [FaceMotion.Goal.silent, .unknown, .waits(working: true)] { var f = FaceMotion(g); f.gladden(); _ = f.step(1.0 / 60); #expect(f.pose.glad == 0) }
    }
}
/// What is good news, and what only looks like it.
@Suite struct GoodNewsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fleet(used: Double = 40, reset: Double = 3 * 86400, long: Bool = true, saved: Int = 0, busy: Bool? = nil, waiting: Bool = false, state: Freshness = .live) -> FleetSnapshot {
        let w = LimitWindow(id: long ? "week" : "5h", title: "Week", usedPercent: used, resetsAt: now.addingTimeInterval(reset), durationSeconds: long ? 604800 : 18000)
        let a = AccountUsage(id: "claude/a", provider: .claude, email: nil, plan: "Max", displayName: "Studio", signedInOn: ["pro"], limits: Reading([w], state: .live, at: now, source: "test"))
        var run = AgentRun(id: "r", pid: 1, tool: "claude", host: "Terminal", project: "Website", startedAt: nil, cpuPercent: 1, busy: busy == true); run.load = AgentLoad(waiting: waiting)
        var m = MacSnapshot(id: "pro", title: "Pro", model: "MacBook Pro", takenAt: now, state: state, agents: busy == nil ? [] : [run])
        m.backup = BackupStatus(running: false, destination: "NAS", lastFinished: now, sources: [BackupSource(id: "claude", title: "Claude", found: 9, saved: saved, skipped: 0, oldestUnprotected: nil, verifiedTo: nil, error: nil)], health: .ok, message: "")
        return FleetSnapshot(me: "pro", macs: [m], accounts: [a], needs: [], events: [])
    }
    @Test func whatWasTrueBeforeIsNoNews() { var w = GoodNewsWatch(); let r = w.look(fleet(used: 100, saved: 50), version: "1.0", now: now); #expect(r.news == nil && !r.ended && w.memory?.hasSaved == true && w.memory?.used.count == 1) }
    @Test func aLongLimitUsedUpIsToldOnceForItsPeriod() {
        var w = GoodNewsWatch(); _ = w.look(fleet(), version: "1", now: now); #expect(w.look(fleet(used: 99.4), version: "1", now: now).news == nil)
        #expect(w.look(fleet(used: 100), version: "1", now: now).news == .usedUp("Studio")); #expect(w.look(fleet(used: 100, reset: 3 * 86400 + 40), version: "1", now: now).news == nil)      // the same end, given 40 seconds later
        var again = GoodNewsWatch(memory: w.memory); #expect(again.look(fleet(used: 100), version: "1", now: now).news == nil)      // the app was started anew
        #expect(w.look(fleet(used: 100, reset: 10 * 86400), version: "1", now: now).news == .usedUp("Studio"))
        var short = GoodNewsWatch(); _ = short.look(fleet(long: false), version: "1", now: now); #expect(short.look(fleet(used: 100, long: false), version: "1", now: now).news == nil)      // five hours: every day
    }
    @Test func anUpdateAndTheFirstChat() {
        var w = GoodNewsWatch(); _ = w.look(fleet(), version: "1.9", now: now); #expect(w.look(fleet(), version: "1.10", now: now).news == .updated("1.10")); #expect(w.look(fleet(), version: "1.10", now: now).news == nil && w.look(fleet(), version: "1.2", now: now).news == nil)
        #expect(w.look(fleet(saved: 1), version: "1.2", now: now).news == .firstSaved); #expect(w.look(fleet(saved: 2), version: "1.2", now: now).news == nil)
    }
    @Test func onlyLongWorkThatStoppedWithoutAQuestionIsAskedAbout() {
        func ends(after s: Double, waiting: Bool = false, state: Freshness = .live) -> Bool { var w = GoodNewsWatch(); _ = w.look(fleet(busy: true), version: "1", now: now); return w.look(fleet(busy: false, waiting: waiting, state: state), version: "1", now: now.addingTimeInterval(s)).ended }
        #expect(ends(after: 3000) && !ends(after: 600) && !ends(after: 3000, waiting: true) && !ends(after: 3000, state: .lastKnown))
        var gone = GoodNewsWatch(); _ = gone.look(fleet(busy: true), version: "1", now: now); #expect(gone.look(fleet(), version: "1", now: now.addingTimeInterval(3000)).ended && !gone.look(fleet(), version: "1", now: now.addingTimeInterval(3010)).ended)
    }
    @Test func finishedOnlyByTheToolsOwnRecord() {
        func run(_ id: String, _ s: RunStop, _ active: Double?, ago: Double) -> RunFact { var r = RunFact(mac: "pro", run: id, provider: .claude, stop: s); r.activeSeconds = active; r.stopAt = now.addingTimeInterval(-ago); return r }
        let t = ["a": "Tidy the charts", "b": "Other", "c": "Short", "d": "Old"]
        #expect(GoodNewsWatch.finished(.init(runs: [run("b", .interrupted, 9000, ago: 5), run("c", .finished, 300, ago: 5), run("d", .finished, 9000, ago: 4000), run("a", .finished, 5980, ago: 30)], titles: t), now: now) == .finished("Tidy the charts", seconds: 5980))
        #expect(GoodNewsWatch.finished(.init(runs: [run("a", .finished, 5980, ago: 30)]), now: now) == nil && GoodNewsWatch.finished(.init(runs: [run("a", .finished, nil, ago: 30)], titles: t), now: now) == nil)
    }
}
