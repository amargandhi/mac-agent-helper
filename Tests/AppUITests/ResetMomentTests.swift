import AppKit
import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// "Celebrate resets": which reset is shown, how often, and what each frame of the scene looks like.
@Suite @MainActor struct ResetMomentTests {
    let now = Date()
    private func picture(_ used: Double?, five: Double? = nil, state: Freshness = .live, warn: Bool = false) -> PanelPicture {
        func w(_ id: String, _ u: Double?, _ s: Double) -> LimitWindow { LimitWindow(id: id, title: id, usedPercent: u, resetsAt: now.addingTimeInterval(s * 0.9), durationSeconds: s) }
        var a = AccountUsage(id: "claude/a", provider: .claude, displayName: "Studio", limits: Reading([w("week", used, 604_800), w("5h", five ?? used, 18_000)], state: state, at: now, source: "test")); if warn { a.signInAgainOn = ["pro"] }
        return PanelFacts(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [a], needs: [], events: []), now: now).picture
    }
    private func seen(_ window: String = "week", ago: Double = 60, before: Double = 100, account: String = "claude/a") -> ResetSeen { .init(id: "\(account)/\(window)/1", account: account, window: window, at: now.addingTimeInterval(-ago), before: before) }
    private func pick(_ f: [ResetSeen], _ p: PanelPicture, left: Bool = false, told: Set<String> = []) -> ResetPlay? { ResetPlay.pick(f, in: p, isLeft: left, now: now) { f, _ in told.contains(f.id) } }

    /// MAH is drawn in ink, dark in light and light in dark, and not in what the glass under him makes of the primary colour.
    @Test func theFaceIsDrawnInInk() throws {
        #expect(MahMark.ink(dark: false) == FilmLook().colour(0x111113) && MahMark.ink(dark: true) == FilmLook(isDark: true).colour(0x111113) && MahMark.blue(dark: false) == FilmLook().colour(0x0a60dc) && MahMark.blue(dark: true) == FilmLook(isDark: true).colour(0x0a60dc))      // the films' own
        for dark in [false, true] {
            let r = ImageRenderer(content: PanelResetLine(play: .sample(isLeft: false), plays: false, frozen: SecondWind.seconds).frame(width: 320).environment(\.colorScheme, dark ? .dark : .light)); r.scale = 2
            let i = try #require(r.cgImage), w = i.width, h = i.height, left = Int(PanelLook.pad * 2); var px = [UInt8](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes { b in CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(i, in: .init(x: 0, y: 0, width: w, height: h)) }
            var ink = 0, other = 0      // where the face is, over the meter
            for y in 0..<(h - 28) { for x in left..<(left + 72) { let k = (y * w + x) * 4, a = Double(px[k + 3]); guard a > 150 else { continue }; let l = Double(px[k]) / a; if dark ? l > 0.9 : l < 0.1 { ink += 1 } else { other += 1 } } }
            #expect(ink > 100 && other == 0, "dark \(dark): \(ink) in ink, \(other) not")
        }
    }
    @Test func itIsOffUntilSomebodyWantsIt() throws {
        var p = CataloguePanel(); #expect(!p.celebrates && p.chart == nil); p.celebrates = true; #expect(p.celebrates && p.charts == [PanelChart()] && p != CataloguePanel())
        #expect(try CataloguePanel().changed(by: p.changes(from: .init())).celebrates); p.charts = []; #expect(p.celebrates); p.celebrates = false; p.charts = [.init()]; #expect(p == CataloguePanel())
        #expect(try !p.changed(by: ["chart": ["celebrates": false]]).celebrates)
    }
    /// Only a reset that was seen, of an account with a live reading of the new period, and each period once.
    @Test func onlyATrueAndFreshResetIsShown() throws {
        let one = try #require(pick([seen()], picture(3))); #expect(one.used == 3 && one.before == 100 && one.isWeek && one.said == PanelWords.used("3%") && one.words.contains("Studio"))
        #expect(pick([], picture(3)) == nil && pick([seen()], picture(3), told: ["claude/a/week/1"]) == nil && pick([seen(account: "claude/b")], picture(3)) == nil)
        #expect(pick([seen()], picture(3, state: .lastKnown)) == nil && pick([seen()], picture(nil)) == nil && pick([seen()], picture(3, warn: true)) == nil)      // old, unknown, or signed out
        #expect(pick([seen(before: 40)], picture(60)) == nil)       // more used than before: nothing to wind back
        #expect(pick([seen("5h", ago: 1700)], picture(3)) != nil && pick([seen("5h", ago: 1900)], picture(3)) == nil && pick([seen(ago: 3600)], picture(3)) != nil && pick([seen(ago: 70_000)], picture(3)) == nil && pick([seen("fable")], picture(3)) == nil)
        #expect(pick([seen("5h", ago: 5), seen(ago: 600)], picture(3))?.isWeek == true)
    }
    /// The helper's own fact is the only source, under the id it has on every Mac.
    @Test func theHelpersFactIsTheOnlySource() {
        let r = LimitReset(account: "claude/a", window: "week", observedAt: now, expectedAt: now.addingTimeInterval(-30), resetsAt: nil, used: 1, usedBefore: 97, readBefore: now.addingTimeInterval(-300))
        var p = LimitPace(windowID: "week", code: .willUse, at: now); var a = AccountUsage(id: "claude/a", provider: .claude, displayName: "Studio", limits: Reading([], state: .live, at: now, source: "test"))
        func all() -> [ResetSeen] { ResetSeen.all(FleetSnapshot(me: "pro", macs: [], accounts: [a], needs: [], events: [])) }
        #expect(all().isEmpty); a.paces = [p]; #expect(all().isEmpty); p.reset = r; a.paces = [p]; #expect(all() == [.init(id: r.id, account: "claude/a", window: "week", at: now, before: 97)])
        a.id = "claude/b"; #expect(all().isEmpty)      // of another sign-in
        a.id = "claude/a"; a.limits.state = .lastKnown; #expect(all().isEmpty)
    }
    private func store(on: Bool, quiet: Bool = false, seenBefore: Bool = false, stage: MomentStage? = nil) -> PanelStore {
        let m = AppModel(socket: "/nowhere/agenthelper-test.sock"), s = PanelStore(model: m), base = Date(), d = UserDefaults(suiteName: "test.moments.reset")!; d.removePersistentDomain(forName: "test.moments.reset"); s.desk = GoodNewsDesk(defaults: d)
        var a = SinceYouLookedTests.account("claude/a", 2, reset: base.addingTimeInterval(6.9 * 86400)), p = LimitPace(windowID: "week", code: .willUse, at: base)
        p.reset = .init(account: "claude/a", window: "week", observedAt: base.addingTimeInterval(-60), expectedAt: base.addingTimeInterval(-90), resetsAt: nil, used: 1, usedBefore: 94, readBefore: base.addingTimeInterval(-400)); a.paces = [p]
        m.fleet = SinceYouLookedTests.fleet([a]); m.connection = .live; m.readAt = base; m.panel.celebrates = on
        s.past = SinceYouLooked(defaults: nil); if seenBefore { s.past.closes(["claude/a/week": .init(used: 94, reset: base.addingTimeInterval(-90))]) }
        s.stage = stage ?? MomentStage(defaults: nil, quiet: { quiet }); return s
    }
    /// Off, everything is as it was. On, there is one act for one reset, and none at the next opening.
    @Test func oneActForOneReset() {
        let off = store(on: false, seenBefore: true); off.willOpen(); #expect(off.reset == nil && off.since?.moment == .freshWeek); off.didClose()
        let on = store(on: true, seenBefore: true); on.willOpen(); #expect(on.reset?.used == 2 && on.reset?.before == 94 && on.since == nil && !on.isNewsStill); on.didClose(); #expect(on.reset == nil); on.willOpen(); #expect(on.reset == nil && on.since == nil); on.didClose()
        // The fresh week was told first, before the switch was on.
        let t = store(on: true, stage: off.stage); off.stage.end(); t.willOpen(); #expect(t.reset == nil && t.since == nil); t.didClose()
        let still = store(on: true, quiet: true); still.willOpen(); #expect(still.reset != nil && still.isNewsStill); still.didClose(); still.willOpen(); #expect(still.reset == nil); still.didClose()
    }
    /// A week nobody has used yet has no end. When its first use gives it one, that is still the same reset. The week after it is told again.
    @Test func aWeekThatGetsItsEndLaterIsNotToldTwice() {
        let s = store(on: true, seenBefore: true), end = Date().addingTimeInterval(6.9 * 86400)
        func week(_ used: Double, _ to: Date?) { s.model.fleet!.accounts[0].limits = Reading([LimitWindow(id: "week", title: "week", usedPercent: used, resetsAt: to, durationSeconds: 604_800)], state: .live, at: Date(), source: "test") }
        week(0, nil); s.willOpen(); #expect(s.reset?.used == 0 && s.since == nil); s.didClose(); s.stage.end()
        week(2, end); s.willOpen(); #expect(s.reset == nil && s.since == nil); s.didClose(); s.stage.end()
        // A later week of which the helper has told no reset.
        s.past.closes(["claude/a/week": .init(used: 80, reset: end)]); week(1, end.addingTimeInterval(604_800)); s.willOpen(); #expect(s.reset == nil && s.since?.moment == .freshWeek); s.didClose()
    }
    /// Under somebody's pointer the list never moves for good news: it is there at the next opening, once.
    @Test func whatComesWhileThePanelIsOpenWaits() {
        let s = store(on: true), paces = s.model.fleet!.accounts[0].paces; s.model.fleet!.accounts[0].paces = nil; s.willOpen(); #expect(s.reset == nil)
        s.model.fleet!.accounts[0].paces = paces; s.model.fleet!.accounts[0].limits.value![0].usedPercent = 3; let was = s.picture; s.update(); #expect(s.picture != was && s.reset == nil); s.didClose()
        s.willOpen(); #expect(s.reset?.used == 3); s.didClose(); s.willOpen(); #expect(s.reset == nil); s.didClose()
    }
    /// While another moment has the stage it waits, and what needs the person comes first.
    @Test func itGivesWay() {
        let s = store(on: true); _ = s.stage.begin(.needle, seen: true); s.willOpen(); #expect(s.reset == nil); s.didClose(); s.stage.end(); s.willOpen(); #expect(s.reset != nil); s.didClose()
        let need = store(on: true); need.model.connection = .down("x"); need.willOpen(); #expect(need.reset == nil); need.didClose()
    }
    /// The first frame is the spent meter and the last one the true figure, for used and for left. In between it is folded into a spring under him, and he goes up and comes down once.
    @Test func theSceneEndsAtTheTrueFigure() {
        for (was, new) in [(1.0, 0.03), (0.0, 0.97), (0.62, 0.0)] {
            let first = SecondWind.at(0, width: 300, was: was, now: new), last = SecondWind.at(SecondWind.seconds, width: 300, was: was, now: new)
            #expect(first.from == 0 && abs(first.to - was * 300) < 0.01 && first.carries == 0 && first.tall == 0); #expect(last == SecondWind(from: 0, to: new * 300 > 0 ? max(5, new * 300) : 0))
            let times = (0...160).map { Double($0) / 100 }, all = times.map { SecondWind.at($0, width: 300, was: was, now: new) }; #expect(all.allSatisfy { $0.from >= 0 && $0.to <= 300.01 && $0.to >= -0.01 && $0.tall >= 0 && $0.tall < 24 && $0.carries >= 0 && abs($0.gives) < 1.3 })
            let near = SecondWind.at(SecondWind.seconds - 0.01, width: 300, was: was, now: new); #expect(abs(near.to - last.to) < 1 && near.tall < 0.3 && abs(near.gives) < 0.1)      // no step at the end
            // Wound up it stands under him and carries him. In the air it is never higher than he is.
            let wound = SecondWind.at(SecondWind.thrown, width: 300, was: was, now: new); #expect(wound.tall > 6 && abs(wound.tall - wound.carries) < 0.01 && wound.to - wound.from < 26 && wound.from > 5)
            for (t, s) in zip(times, all) { #expect(s.tall <= s.carries + SecondWind.pose(t).up * SecondWind.side / MahMark.wide + 0.01, "\(t)") }
        }
        let up = (0...160).map { SecondWind.pose(Double($0) / 100).up }, ways = zip(up, up.dropFirst()).map { $1 - $0 }.filter { abs($0) > 0.5 }.map { $0 > 0 }; #expect(zip(ways, ways.dropFirst()).count { $0 != $1 } == 1 && up.max()! > 90, "he goes up once and comes down once")
        #expect(Moment.secondWind.seconds == SecondWind.seconds)
    }
    /// He gathers himself on the spring, is thrown with shut eyes, a stretch and a tilt, comes down wide, and ends awake and at rest.
    @Test func heIsThrownAndLandsWide() {
        let low = SecondWind.pose(SecondWind.thrown - 0.02), top = SecondWind.pose((SecondWind.thrown + SecondWind.lands) / 2), down = SecondWind.pose(SecondWind.lands + 0.07), end = SecondWind.pose(SecondWind.seconds)
        #expect(low[.high] < 0.86 && low[.wide] > 1.07 && low.up < 2 && top[.open] < 0.05 && top.up > 85 && top[.gap] > 10 && abs(top[.turn]) > 8 && down[.high] < 0.92 && down[.lineWide] > 1.02 && down.up < 1 && end.body == .still)
        let near = SecondWind.pose(SecondWind.seconds - 0.001); #expect(abs(near[.turn]) < 0.6 && abs(near[.gap]) < 1 && abs(near[.high] - 1) < 0.01, "\(near)")
    }
    /// Nothing of him leaves the picture, and his line of the menu keeps its height.
    @Test func theLeapHasRoomAndTheLineKeepsItsHeight() throws {
        for t in [0.0, 0.6, 0.84, 1.1, SecondWind.seconds] { let h = NSHostingView(rootView: PanelResetLine(play: .sample(isLeft: false), plays: false, frozen: t).frame(width: 320)); #expect(h.fittingSize.height == 60, "\(t)") }
        let top = (0...160).map { t -> Double in let t = Double(t) / 100, s = SecondWind.at(t, width: 320, was: 1, now: 0.02); return s.carries + SecondWind.pose(t).top * SecondWind.side / MahMark.wide }.max()!; #expect(top < 50 + 14, "\(top)")
    }
    /// The preview is made of its own figures and has a name of its own, so it can never use up a real one.
    @Test func thePreviewChangesNothing() {
        let l = ResetPlay.sample(isLeft: true, run: 2), u = ResetPlay.sample(isLeft: false); #expect(l.said == PanelWords.left("98%") && u.said == PanelWords.used("2%") && l.fact.id != ResetPlay.sample(isLeft: true, run: 3).fact.id)
        #expect(pick([l.fact], picture(3)) == nil)
    }
}
