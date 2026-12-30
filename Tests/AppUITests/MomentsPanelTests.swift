import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// What was last seen, and which row starts from there. Moments 4 and 5 of the project’s own notes.
@Suite @MainActor struct SinceYouLookedTests {
    typealias Seen = SinceYouLooked.Seen
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ days: Double) -> Date { now.addingTimeInterval(days * 86400) }
    private func row(_ a: String, _ mac: String? = nil) -> SinceYouLooked.Row { .init(account: a, meter: "week", mac: mac) }
    private func pick(_ rows: [String], _ was: [String: Seen], _ new: [String: Seen], told: @escaping (Moment, String) -> Bool = { _, _ in false }) -> SinceYouLooked.Play? {
        func keyed(_ d: [String: Seen]) -> [String: Seen] { Dictionary(uniqueKeysWithValues: d.map { ($0.key + "/week", $0.value) }) }
        return SinceYouLooked.pick(rows.map { row($0) }, from: keyed(was), to: keyed(new), only: [.lastBit, .freshWeek], told: told)
    }
    static func account(_ id: String, _ used: Double?, reset: Date?, hours: Double = 168, state: Freshness = .live, kept: Date? = nil, extra: Bool? = nil) -> AccountUsage {
        var w = LimitWindow(id: hours > 24 ? "week" : "5h", title: "Week", usedPercent: used, resetsAt: reset, durationSeconds: hours * 3600); w.readAt = kept; w.extra = extra
        return AccountUsage(id: id, provider: .claude, email: nil, plan: "Max", displayName: id, signedInOn: ["pro"], limits: Reading([w], state: state, at: Date(), source: "test"), forecasts: [])
    }
    static func fleet(_ a: [AccountUsage]) -> FleetSnapshot { FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro", model: "MacBook Pro")], accounts: a, needs: [], events: []) }

    @Test func onlyLiveReadingsOfLongLimitsAreFacts() {
        func n(_ a: AccountUsage) -> Int { SinceYouLooked.facts(Self.fleet([a]), now: now).count }
        #expect(n(Self.account("a", 40, reset: at(2))) == 1 && n(Self.account("a", 40, reset: at(0.1), hours: 5)) == 0 && n(Self.account("a", 40, reset: at(0.5), hours: 24)) == 1)      // five hours never, a day already
        #expect(n(Self.account("a", nil, reset: at(2))) == 0 && n(Self.account("a", 40, reset: nil)) == 0)      // unknown is not zero
        #expect(n(Self.account("a", 40, reset: at(2), state: .lastKnown)) == 0 && n(Self.account("a", 40, reset: at(2), kept: at(-1))) == 0 && n(Self.account("a", 40, reset: at(-0.1))) == 0 && n(Self.account("a", 40, reset: at(2), extra: true)) == 0)
    }
    @Test func theLastBit() {
        #expect(pick(["a"], ["a": .init(used: 82, reset: at(2))], ["a": .init(used: 100, reset: at(2))])?.moment == .lastBit)
        #expect(pick(["a"], ["a": .init(used: 82, reset: at(2))], ["a": .init(used: 100, reset: at(2))])?.used == 82)
        #expect(pick(["a"], [:], ["a": .init(used: 100, reset: at(2))]) == nil)      // true when the app first looked: no news
        #expect(pick(["a"], ["a": .init(used: 82, reset: at(2))], [:]) == nil)       // unknown now
        #expect(pick(["a"], ["a": .init(used: 82, reset: at(2))], ["a": .init(used: 99, reset: at(2))]) == nil)
        #expect(pick(["a"], ["a": .init(used: 100, reset: at(2))], ["a": .init(used: 100, reset: at(2))]) == nil)
        #expect(pick([], ["a": .init(used: 82, reset: at(2))], ["a": .init(used: 100, reset: at(2))]) == nil)      // its row shows another limit
    }
    @Test func aFreshWeek() {
        func fresh(_ was: Double, _ new: Double, later: Double) -> Bool { pick(["a"], ["a": .init(used: was, reset: at(1))], ["a": .init(used: new, reset: at(1 + later / 24))])?.moment == .freshWeek }
        #expect(fresh(94, 2, later: 168) && fresh(12, 2, later: 1) && fresh(94, 0, later: 168))
        #expect(!fresh(11, 2, later: 168) && !fresh(94, 2, later: 0.9) && !fresh(94, 2, later: 0) && !fresh(30, 60, later: 168))      // hardly used; the same period, corrected; more used
    }
    @Test func oneRowTheLastBitFirstThenTheTopmost() {
        let was = ["a": Seen(used: 94, reset: at(1)), "b": Seen(used: 90, reset: at(1)), "c": Seen(used: 70, reset: at(3))], two = ["a": Seen(used: 2, reset: at(8)), "b": Seen(used: 1, reset: at(8)), "c": Seen(used: 70, reset: at(3))]
        #expect(pick(["b", "a", "c"], was, two)?.row.account == "b" && pick(["a", "b", "c"], was, two)?.row.account == "a")      // two started again at once
        var three = two; three["c"] = Seen(used: 100, reset: at(3)); let p = pick(["a", "b", "c"], was, three); #expect(p?.row.account == "c" && p?.moment == .lastBit)
        let first = p!.fact; #expect(pick(["a", "b", "c"], was, three) { m, f in m == .lastBit && f == first }?.row.account == "a")      // told before
    }
    /// The same end is given some seconds earlier or later each time, also over the full hour.
    @Test func aPeriodIsToldOnce() {
        let end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + 86400), stage = MomentStage(defaults: nil, clock: { 0 }, quiet: { false })
        let p = pick(["a"], ["a": .init(used: 82, reset: end)], ["a": .init(used: 100, reset: end.addingTimeInterval(-20))])!; #expect(stage.begin(p.moment, seen: true, once: p.fact))
        #expect(pick(["a"], ["a": .init(used: 82, reset: end)], ["a": .init(used: 100, reset: end.addingTimeInterval(20))], told: stage.wasTold) == nil)
        #expect(pick(["a"], ["a": .init(used: 82, reset: end)], ["a": .init(used: 100, reset: end.addingTimeInterval(7 * 86400))], told: stage.wasTold) != nil)
    }
    @Test func keptAcrossARestartAndWrittenOnlyWhenItChanged() throws {
        let name = "test.since.\(UUID().uuidString)", d = UserDefaults(suiteName: name)!; defer { d.removePersistentDomain(forName: name) }
        let s = SinceYouLooked(defaults: d); s.closes(["a/week": .init(used: 82, reset: at(2)), "b/week": .init(used: 5, reset: at(3))], at: now); let kept = try #require(d.data(forKey: SinceYouLooked.key)); #expect(kept.count < 200)
        d.removeObject(forKey: SinceYouLooked.key); s.closes(["a/week": .init(used: 82, reset: at(2).addingTimeInterval(20))], at: now); #expect(d.data(forKey: SinceYouLooked.key) == nil && s.last.count == 2)      // the same, said a little later; and one that is silent stays
        d.set(kept, forKey: SinceYouLooked.key); let again = SinceYouLooked(defaults: d); #expect(again.last == s.last)
        #expect(again.opens(["a/week": .init(used: 100, reset: at(2))], rows: [row("a")]) { _, _ in false }?.used == 82)
        s.closes([:], at: at(60)); #expect(s.last.isEmpty)      // long gone
        d.set(Data("no".utf8), forKey: SinceYouLooked.key); #expect(SinceYouLooked(defaults: d).last.isEmpty)
        let none = SinceYouLooked(defaults: nil); none.closes(["a/week": .init(used: 82, reset: at(2))], at: now); #expect(none.last.count == 1)
    }
    @Test func whileTheyLookOnlyTheLastBitCounts() {
        let s = SinceYouLooked(defaults: nil), rows = [row("a")]; _ = s.opens(["a/week": .init(used: 97, reset: at(2))], rows: rows) { _, _ in false }
        #expect(s.changes(["a/week": .init(used: 98, reset: at(2))], rows: rows) { _, _ in false } == nil); #expect(s.changes(["a/week": .init(used: 100, reset: at(2))], rows: rows) { _, _ in false }?.isHeld == false)
        #expect(s.changes(["a/week": .init(used: 1, reset: at(9))], rows: rows) { _, _ in false } == nil)      // the bar goes back by itself, as it always did
    }
    /// Budget: nothing that an opening of the panel would feel.
    @Test func lookingBackCostsNothingToSpeakOf() {
        let all = (0..<12).map { Self.account("claude/\($0)", 40, reset: Date().addingTimeInterval(86400)) }, f = Self.fleet(all), rows = all.map { row($0.id) }, s = SinceYouLooked(defaults: nil), t = CACurrentMediaTime()
        for _ in 0..<1000 { _ = s.opens(SinceYouLooked.facts(f), rows: rows) { _, _ in false } }
        let each = (CACurrentMediaTime() - t) * 1000; print("look back, 12 accounts: \(String(format: "%.1f", each * 1000 / 1000)) µs × 1000 = \(String(format: "%.2f", each)) ms"); #expect(each < 500)
    }
}

/// The night this Mac stayed up. Moment 6.
@Suite struct NightTests {
    private static let london = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }()
    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { Self.london.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))! }
    static func report(_ mac: Bool, state: AwakeReport.State? = nil, others: [AwakeOther]? = []) -> AwakeReport { AwakeReport(at: Date(), state: state ?? (mac ? .active : .idle), word: "", until: nil, mac: mac, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [], others: others, rules: [], settings: AwakeSettings(), preset: nil, hasBattery: true) }
    static func fleet(_ r: AwakeReport?, state: Freshness = .live) -> FleetSnapshot { var m = MacSnapshot(id: "pro", title: "Pro", model: "MacBook Pro", state: state); if let r { var a = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: r.mac, note: nil); a.report = r; m.awake = a }; return FleetSnapshot(me: "pro", macs: [m], accounts: [], needs: [], events: []) }
    /// Held from one time to the other, a reading each `step` seconds, and then one that says it was let go. `during`: something that happens at each reading.
    private func night(_ from: Date, _ to: Date, step: Double = 300, watch given: GoodNewsWatch? = nil, during: (inout GoodNewsWatch, Date) -> Void = { _, _ in }) -> (news: GoodNews?, watch: GoodNewsWatch) {
        var w = given ?? GoodNewsWatch(memory: .init()), t = from
        while t <= to { let n = w.night(Self.fleet(Self.report(true)), now: t, calendar: Self.london); if n != nil { Issue.record("told while it goes on") }; during(&w, t); t += step }
        return (w.night(Self.fleet(Self.report(false)), now: to.addingTimeInterval(60), calendar: Self.london), w)
    }
    @Test func aWholeNightIsTold() { #expect(night(day(2026, 12, 27, 23), day(2026, 12, 28, 6)).news == .keptAwake(seconds: 7 * 3600)) }
    @Test func fiveHoursAcrossFourOClock() {
        #expect(night(day(2026, 12, 28, 0), day(2026, 12, 28, 5)).news == .keptAwake(seconds: 5 * 3600)); #expect(night(day(2026, 12, 28, 0), day(2026, 12, 28, 4, 55)).news == nil)
        #expect(night(day(2026, 12, 27, 21), day(2026, 12, 28, 3, 55)).news == nil); #expect(night(day(2026, 12, 27, 22), day(2026, 12, 28, 4)).news != nil); #expect(night(day(2026, 12, 28, 4, 5), day(2026, 12, 28, 14)).news == nil)      // a day at work
    }
    @Test func aGapAnUnknownStateOrAnotherAppIsNoNight() {
        let a = day(2026, 12, 27, 23), b = day(2026, 12, 28, 6)
        #expect(night(a, b, step: 600).news != nil && night(a, b, step: 660).news == nil)
        #expect(night(a, b) { w, t in if t == a.addingTimeInterval(4 * 3600) { _ = w.night(Self.fleet(nil), now: t.addingTimeInterval(10)) } }.news == nil)
        #expect(night(a, b) { w, t in if t == a.addingTimeInterval(4 * 3600) { _ = w.night(Self.fleet(Self.report(true), state: .lastKnown), now: t.addingTimeInterval(10)) } }.news == nil)
        #expect(night(a, b) { w, t in if t == a.addingTimeInterval(4 * 3600) { _ = w.night(Self.fleet(Self.report(false, state: .other, others: [.init(name: "Player", pid: 1, display: false)])), now: t.addingTimeInterval(10)) } }.news == nil)      // from then on another app held it
        #expect(GoodNewsWatch.isHeld(Self.fleet(Self.report(false, others: nil))) == nil && GoodNewsWatch.isHeld(Self.fleet(Self.report(false, state: .unknown))) == nil && GoodNewsWatch.isHeld(Self.fleet(Self.report(false))) == false)
        // The last reading of the night is too far from the one that says it is over.
        var w = night(a, b).watch; w = GoodNewsWatch(memory: .init(night: .init(since: a, last: b))); #expect(w.night(Self.fleet(Self.report(false)), now: b.addingTimeInterval(3600), calendar: Self.london) == nil && w.memory?.night == nil)
        // The clock was set back.
        var c = GoodNewsWatch(memory: .init(night: .init(since: a, last: b))); #expect(c.night(Self.fleet(Self.report(false)), now: b.addingTimeInterval(-3600), calendar: Self.london) == nil)
    }
    /// Real hours, not those on the clock. In March the clocks go from 1:00 to 2:00, in October from 2:00 back to 1:00.
    @Test func theNightTheClocksChange() {
        #expect(night(day(2027, 3, 27, 23, 30), day(2027, 3, 28, 5)).news == nil); #expect(night(day(2027, 3, 27, 23), day(2027, 3, 28, 5)).news == .keptAwake(seconds: 5 * 3600))
        #expect(night(day(2027, 10, 31, 0, 30), day(2027, 10, 31, 4, 30)).news == .keptAwake(seconds: 5 * 3600))
    }
    @Test func aRestartInTheMiddle() throws {
        let a = day(2026, 12, 27, 23), half = a.addingTimeInterval(4 * 3600), first = night(a, half), d = try JSONEncoder().encode(GoodNewsWatch.Memory(night: .init(since: a, last: half.addingTimeInterval(-240)))); #expect(first.news == nil)
        let w = GoodNewsWatch(memory: try JSONDecoder().decode(GoodNewsWatch.Memory.self, from: d)), again = night(half.addingTimeInterval(120), day(2026, 12, 28, 6), watch: w); guard case .keptAwake(let s)? = again.news else { Issue.record("lost"); return }; #expect(abs(s - 7 * 3600) < 301)
        #expect(night(half.addingTimeInterval(900), day(2026, 12, 28, 6), watch: w).news == nil)      // it was away for too long
    }
    @Test func onceADayAndWhatWasKeptBeforeStillReads() throws {
        var told = night(day(2026, 12, 27, 23), day(2026, 12, 28, 6)).watch; #expect(told.memory?.nightTold != nil)
        told.memory!.night = .init(since: day(2026, 12, 28, 6), last: day(2026, 12, 28, 6)); #expect(night(day(2026, 12, 28, 18), day(2026, 12, 28, 23, 50), watch: told).news == nil); #expect(night(day(2026, 12, 28, 22), day(2026, 12, 29, 6), watch: told).news != nil)
        let old = try JSONDecoder().decode(GoodNewsWatch.Memory.self, from: Data(#"{"version":"1.4","used":{"claude/a/week":820000000},"hasSaved":true}"#.utf8)); #expect(old.version == "1.4" && old.used.count == 1 && old.hasSaved && old.night == nil && old.nightTold == nil)
    }
    /// Asked at each reading of a whole night, it is written a few times an hour and no more.
    @Test func itIsKeptSeldom() {
        var w = GoodNewsWatch(memory: .init()), writes = 0; let a = day(2026, 12, 27, 23)
        for i in 0..<420 { let was = w.memory; _ = w.night(Self.fleet(Self.report(true)), now: a.addingTimeInterval(Double(i) * 60), calendar: Self.london); if w.memory != was { writes += 1 } }
        #expect(writes == 84)
    }
    @Test @MainActor func whatWaitsGivesWayOnlyToWhatIsRarer() {
        let name = "test.news.\(UUID().uuidString)", d = UserDefaults(suiteName: name)!; defer { d.removePersistentDomain(forName: name) }
        let order: [GoodNews] = [.updated("2"), .finished("Tidy", seconds: 5000), .keptAwake(seconds: 25000), .usedUp("Studio"), .firstSaved]
        for (i, a) in order.enumerated() { for (j, b) in order.enumerated() { let k = GoodNewsDesk(defaults: d); k.keep(a); k.keep(b); #expect(k.next?.news == (j >= i ? b : a), "\(a) then \(b)") } }
        let k = GoodNewsDesk(defaults: d), now = Date(); k.keep(.firstSaved, now: now.addingTimeInterval(-13 * 3600)); k.keep(.updated("2"), now: now); #expect(k.next?.news == .updated("2"))      // half a day old is no news
        #expect(k.take(now: now) == .updated("2") && k.take(now: now) == nil); k.keep(.keptAwake(seconds: 25000), now: now); #expect(k.take(now: now.addingTimeInterval(12.1 * 3600)) == nil)
        #expect(GoodNews.keptAwake(seconds: 1).act == .nightShift && GoodNews.usedUp("a").act == .wellDone)
    }
}

/// The panel itself: when a row plays, what breaks it off, and that nothing is left.
@Suite @MainActor struct PanelMomentTests {
    private func store(_ used: Double, reset: Double = 2, was: Double? = 82, wasReset: Double = 2, quiet: Bool = false, state: Freshness = .live) -> PanelStore {
        let m = AppModel(socket: "/nowhere/agenthelper-test.sock"), s = PanelStore(model: m), base = Date()
        let d = UserDefaults(suiteName: "test.moments.panel")!; d.removePersistentDomain(forName: "test.moments.panel"); s.desk = GoodNewsDesk(defaults: d)      // its first look, so nothing in it is news
        m.fleet = SinceYouLookedTests.fleet([SinceYouLookedTests.account("claude/a", used, reset: base.addingTimeInterval(reset * 86400), state: state), SinceYouLookedTests.account("claude/b", 30, reset: base.addingTimeInterval(3 * 86400))]); m.connection = .live; m.readAt = base
        s.past = SinceYouLooked(defaults: nil); if let was { s.past.closes(["claude/a/week": .init(used: was, reset: base.addingTimeInterval(wasReset * 86400))]) }
        s.stage = MomentStage(defaults: nil, quiet: { quiet }); return s
    }
    @Test func theRowStartsFromWhatWasSeenAndGoesToTheTruth() async throws {
        let s = store(100); s.willOpen(); let p = try #require(s.since); #expect(p.isHeld && p.used == 82 && p.moment == .lastBit && p.run == 1 && s.play("claude/a", "week") != nil && s.play("claude/b", "week") == nil)
        #expect(s.accounts.all.first { $0.id == "claude/a" }?.tightest?.figure == PanelWords.percent(100))      // the picture itself is always true
        let t = CACurrentMediaTime(); func waits(_ f: () -> Bool) async throws { while !f(), CACurrentMediaTime() - t < 90 { try await Task.sleep(for: .milliseconds(10)) } }      // the Mac that tests may be busy
        try await waits { s.since?.isHeld == false }; #expect(s.since?.isHeld == false && CACurrentMediaTime() - t > 0.15); try await waits { s.since?.isDone == true }; #expect(s.since?.isDone == true && CACurrentMediaTime() - t > 1.5)
        s.didClose(); #expect(s.since == nil && s.past.last["claude/a/week"]?.used == 100); s.willOpen(); #expect(s.since == nil); s.didClose()
    }
    /// It begins at the figure last seen, ends at the true one, and says whole numbers on the way.
    @Test func theFigureCounts() {
        typealias C = SeenFigure.Counting; #expect(C.value(0, 82.4, 100) == 82.4 && C.value(1, 82.4, 99.6) == 99.6 && C.value(0.5, 82, 100) == 91 && C.value(0.98, 82, 100) == 100)
    }
    @Test func aFreshWeekAndTheOtherFacts() {
        let f = store(2, reset: 8, was: 94, wasReset: 1); f.willOpen(); #expect(f.since?.moment == .freshWeek && f.since?.used == 94); f.didClose()
        for s in [store(100, was: nil), store(100, state: .lastKnown), store(90)] { s.willOpen(); #expect(s.since == nil); s.didClose() }
    }
    @Test func quietOrTakenShowsTheEnd() {
        let q = store(100, quiet: true); q.willOpen(); #expect(q.since == nil); q.didClose()
        let t = store(100); _ = t.stage.begin(.needle, seen: true); t.willOpen(); #expect(t.since == nil); t.didClose()
    }
    @Test func aClickAKeyOrClosingEndsItAtOnce() {
        for act in [{ $0.activate(.account("claude/b")) }, { $0.press(.down) }, { $0.didClose() }] as [(PanelStore) -> Void] {
            let s = store(100); s.willOpen(); #expect(s.since != nil); act(s); #expect(s.since == nil); #expect(s.stage.begin(.needle, seen: true)); s.didClose()
        }
    }
    /// The panel laid out ahead of the first click has been seen by nobody.
    @Test func layingItOutForgetsNothing() { let s = store(100); s.settle(); s.didClose(); #expect(s.past.last["claude/a/week"]?.used == 82); s.willOpen(); #expect(s.since != nil); s.didClose() }
    @Test func whileItIsOpenTheStrokesComeWithTheReading() {
        let s = store(97, was: 97); s.willOpen(); #expect(s.since == nil)
        var f = s.model.fleet!; f.accounts[0].limits.value![0].usedPercent = 100; s.model.fleet = f; s.update(); #expect(s.since?.moment == .lastBit && s.since?.isHeld == false && s.since?.run == 0); s.didClose()
    }
    @Test func theNewsAndTheNightShareOneStage() {
        let s = store(100); s.desk.keep(.keptAwake(seconds: 25000)); s.willOpen(); #expect(s.news == .keptAwake(seconds: 25000) && s.since?.moment == .lastBit && s.isNewsStill); s.didClose(); #expect(!s.isNewsStill)
        let n = store(2, reset: 8, was: 94, wasReset: 1); n.desk.keep(.keptAwake(seconds: 25000)); n.willOpen(); #expect(n.since == nil && !n.isNewsStill); n.activate(.account("claude/b")); #expect(n.isNewsStill); n.didClose()
        let q = store(40, quiet: true); q.desk.keep(.keptAwake(seconds: 25000)); q.willOpen(); #expect(q.news != nil && q.isNewsStill); q.didClose()
    }
    @Test func theStrokesStayInTheirRoomAndEnd() {
        #expect(BarStrokes.Rays(at: 0, isLeft: false).path(in: .init(x: 0, y: 0, width: 24, height: 24)).isEmpty && BarStrokes.Rays(at: 1, isLeft: false).path(in: .init(x: 0, y: 0, width: 24, height: 24)).isEmpty)
        for i in 1..<50 { for left in [false, true] { let b = BarStrokes.Rays(at: Double(i) / 50, isLeft: left).path(in: .init(x: 0, y: 0, width: 24, height: 24)).boundingRect; guard !b.isNull, !b.isEmpty else { continue }; #expect((left ? 9 - b.minX : b.maxX - 14) <= (left ? 9.01 : 10.01) && b.minY >= 0 && b.maxY <= 24, "\(i) \(b)") } }      // the bar's end is 2 points behind the middle, the row is cut 10 points further
        #expect(BarStrokes.Rays.ends(0.17).to - BarStrokes.Rays.ends(0.17).from > 4.5 && BarStrokes.after + BarStrokes.seconds < 0.75)
    }
    /// The real view in a window: it is seen on its way, and after that nothing moves any more.
    @Test func inAWindowItMovesAndEnds() async throws {
        let stage = MotionStage(), w = NSWindow(contentViewController: NSHostingController(rootView: MomentScenes.Opening(s: stage, kind: .lastBit))); w.isReleasedWhenClosed = false; w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { w.close() }
        func picture() -> Data? { w.contentView.flatMap { v in v.bitmapImageRepForCachingDisplay(in: v.bounds).map { v.cacheDisplay(in: v.bounds, to: $0); return $0.tiffRepresentation ?? Data() } } }
        try await Task.sleep(for: .milliseconds(300)); stage.step = 1
        var seen: Set<Data> = [], last: Data?, same = 0, looks = 0
        while same < 12, looks < 120 { try await Task.sleep(for: .milliseconds(100)); looks += 1; let p = picture(); same = p == last ? same + 1 : 0; last = p; if let p { seen.insert(p) } }
        #expect(same == 12 && seen.count >= 3, "\(seen.count) pictures, still for \(same) looks of \(looks)")
    }
}
