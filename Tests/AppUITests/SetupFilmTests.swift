import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AppUI

@MainActor @Suite struct SetupFilmTests {
    typealias Facts = SetupFilmFacts
    static let pieces: [String] = {
        var l = ["hello", "macs", "alone", "wake", "blink", "left", "right", "yes", "back-hello", "back-macs", "back-copies", "row", "copies-1", "done", "bye", "away"]
        for n in 2...5 { l.append("copies-\(n)"); l.append("each-\(n)"); l.append("one-\(n)") }
        for a in 0...2 { l.append("agents-\(a)"); for b in 0...2 where a != b { l.append("level-\(a)\(b)") } }
        return l
    }()
    static func macs(_ s: String) -> [Facts.Mac] { s.split(separator: " ").enumerated().map { i, w in .init(id: "\(i)", shape: .init(rawValue: String(w.dropLast()))!, answers: w.hasSuffix("+")) } }
    static func facts(_ s: Facts.Scene, _ m: String = "macBook+ mini+ macBook+", _ change: (inout Facts) -> Void = { _ in }) -> Facts { var f = Facts(s); f.macs = macs(m); change(&f); return f }
    /// As a display would: a picture every 1/120 s, with the changes at their times.
    static func play(_ steps: [(Double, Facts)], to end: Double, each: (Double, FilmPicture, FilmActor) -> Void) -> FilmActor {
        var a = FilmActor(steps[0].1, at: 0), t = 0.0, i = 1
        while t <= end { while i < steps.count, steps[i].0 <= t { a.show(steps[i].1, at: t); i += 1 }; a.advance(t); each(t, a.picture(t), a); t += 1000 / 120 }
        return a
    }

    @Test func everyPieceIsThereAndSmall() throws {
        let folder = try #require(FilmPiece.folder); var sum = 0
        for n in Self.pieces { sum += try Data(contentsOf: folder.appending(path: n + ".mahfilm")).count; let p = FilmPiece.named(n); #expect(!p.picture(at: 0).things.isEmpty, "\(n)"); #expect(p.length > 0 || n == "row") }
        #expect(sum < 400_000)
        for (n, m) in [("alone", ["FAR", "go"]), ("wake", ["land", "up", "leave", "home"]), ("copies-3", ["FIRST", "L2", "GO7"]), ("each-3", ["L2", "BURST", "HOLD"]), ("one-3", ["JOIN", "GO7"]), ("agents-1", ["N1"]), ("away", ["SLIDE", "RET"])] { for k in m { #expect(FilmPiece.named(n).marks[k] != nil, "\(n) \(k)") } }
    }
    @Test func aDamagedPieceIsNoPiece() {
        #expect(FilmPiece("x", Data([1, 2, 3])) == nil); #expect(FilmPiece("x", Data()) == nil)
        if let f = FilmPiece.folder, let d = try? Data(contentsOf: f.appending(path: "macs.mahfilm")) { #expect(FilmPiece("x", d.prefix(d.count / 2)) == nil) }
        #expect(FilmPiece.named("nothing").picture(at: 100).things.isEmpty)
    }
    /// At rest he is the mark of the app, on his spot, exactly.
    @Test(arguments: [Facts.Scene.hello, .macs, .copies, .agents]) func heStandsExactlyAtRest(_ s: Facts.Scene) throws {
        for m in ["macBook+", "macBook+ mini+", "macBook+ mini+ macBook+", "mini+ studio+ iMac+ macBook+ mini+"] {
            let a = Self.play([(0, Self.facts(s, m))], to: 30_000) { _, _, _ in }; #expect(a.isResting(30_000)); #expect(a.hasRested(30_000))
            let v = try #require(a.picture(30_000).mah).values; for (x, y) in zip(v, MahPose.atRest) { #expect(abs(x - y) < 0.05, "\(s) \(m) \(v)") }
        }
    }
    /// A light is on when that Mac answers, and never before.
    @Test func noLightWithoutAnAnswer() {
        let some = "macBook+ mini- iMac+ studio-"
        _ = Self.play([(0, Self.facts(.hello, some)), (500, Self.facts(.macs, some)), (12_000, Self.facts(.copies, some)), (20_000, Self.facts(.agents, some))], to: 25_000) { t, p, a in
            for x in p.things { if let i = x.mac, i == 1 || i == 3 { #expect(x.light < 0.01 && !x.name.hasPrefix("copy"), "\(t) \(x.name) \(a.part)") } }
        }
        let a = Self.play([(0, Self.facts(.macs, some))], to: 12_000) { _, _, _ in }, p = a.picture(12_000); #expect(p["mac.2"]?.light == 1); #expect(p["mac.1"]?.light == 0)
        // One answers later: he goes there, and only his landing puts it on.
        var on: Double?, at: Double?; _ = Self.play([(0, Self.facts(.macs, some)), (12_000, Self.facts(.macs, "macBook+ mini+ iMac+ studio-"))], to: 16_000) { t, p, a in
            if on == nil, (p["mac.1"]?.light ?? 0) > 0.05 { on = t; at = p.mah?[.x] } }
        #expect((on ?? 0) > 12_500 && (on ?? 0) < 13_500); #expect(abs((at ?? 0) + 88) < 25)
    }
    @Test func theAgreedFilmPlaysForTheMacsItWasMadeFor() {
        let a = Self.play([(0, Self.facts(.hello)), (300, Self.facts(.macs))], to: 4000) { _, _, _ in }; #expect(a.part == .agreed)
        let late = Self.play([(0, Self.facts(.macs, "macBook+ mini- macBook-")), (900, Self.facts(.macs))], to: 4000) { _, _, _ in }; #expect(late.part == .agreed)
        let other = Self.play([(0, Self.facts(.macs, "macBook+ macBook+ macBook+"))], to: 4000) { _, _, _ in }; #expect(other.part != .agreed)
    }
    /// The joy is only for a set-up that is finished.
    @Test func doneWaitsForTheTruth() {
        let a = Self.play([(0, Self.facts(.agents)), (6000, Self.facts(.done))], to: 9000) { _, p, _ in #expect(p["desk"] == nil) }; #expect(!a.hasRested(9000))
        let b = Self.play([(0, Self.facts(.agents)), (6000, Self.facts(.done)), (7000, Self.facts(.done) { $0.isFinished = true })], to: 18_000) { _, _, _ in }; #expect(b.hasRested(18_000)); #expect(b.part == .done(true))
        let c = Self.play([(0, Self.facts(.agents)), (6000, Self.facts(.done) { $0.isFinished = true; $0.keeps = false })], to: 18_000) { _, p, _ in #expect(p["copy"] == nil) }; #expect(c.part == .done(false))
    }
    /// Next, Back and every choice, at any moment: he and the camera go on from where they are, and everything comes to rest.
    @Test func nothingJumps() {
        var seed: UInt64 = 20_261_228; func roll(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        let sets = ["macBook+", "macBook+ mini+", "macBook+ mini+ macBook+", "macBook+ iMac+ studio-", "mini+ macBook+ mini+ iMac+", "macBook+ mini+ macBook- studio+ iMac+"]
        for run in 0..<40 {
            var f = Self.facts(.hello, sets[roll(sets.count)]), steps = [(0.0, f)], t = 0.0
            for _ in 0..<9 {
                t += Double(30 + roll(run % 2 == 0 ? 900 : 4000))
                switch roll(6) {
                case 0, 1, 2: let all: [Facts.Scene] = [.hello, .macs, .copies, .agents], i = all.firstIndex(of: f.scene) ?? 0; f.scene = all[min(3, max(0, i + (roll(3) == 0 ? -1 : 1)))]
                case 3: f.place = f.macs.count == 1 ? .onlyThisMac : [.together, .each, .onlyThisMac][roll(3)]
                case 4: f.level = roll(3)
                default: if f.macs.count > 1 { f.macs[1].answers.toggle() }
                }
                steps.append((t, f))
            }
            var was: (Double, Double, Double, Double)?, worst = 0.0, zoom = 0.0, when = ""
            let a = Self.play(steps, to: t + 14_000) { now, p, a in
                guard let m = p.mah else { return }; let c = p.camera, here = (c.size * m[.x] + c.x, c.size * m[.y] + c.y, c.size, m[.turn])
                if let w = was { let d = hypot(here.0 - w.0, here.1 - w.1); if d > worst { worst = d; when = "\(Int(now)) \(a.part)" }; zoom = max(zoom, abs(here.2 / w.2 - 1)) }; was = here
            }
            #expect(worst < 34, "run \(run): \(worst) at \(when), \(steps.map { "\(Int($0.0)) \($0.1.scene) \($0.1.place) \($0.1.level)" })"); #expect(zoom < 0.05, "run \(run): \(zoom)")
            #expect(a.isResting(t + 14_000), "run \(run) \(a.part)")
        }
    }
    /// The next thing asked while the agent's window still moves: it stays one window, with its tabs, wherever they are.
    @Test func theAgentStaysOneWindow() throws {
        for (from, to, wait) in [(1, 2, 300.0), (1, 2, 900), (1, 0, 700), (2, 0, 1000), (0, 2, 60)] { for next in [Facts.Scene.done, .copies] {
            func at(_ s: Facts.Scene, _ l: Int) -> Facts { Self.facts(s) { $0.level = l; $0.isFinished = s == .done } }
            var was: FilmPicture?, worst = 0.0, many = 0
            _ = Self.play([(0, at(.agents, from)), (6000, at(.agents, to)), (6000 + wait, at(next, to))], to: 6000 + wait + 60) { t, p, _ in
                many = max(many, p.things.count { $0.name == "agent" })
                if t > 6000, let a = was?["agent"], let b = p["agent"] { #expect(a.isLike(b)); worst = max(worst, zip(a.values, b.values).map { abs($0 - $1) }.max() ?? 0) }; was = p
            }
            #expect(many == 1, "\(from) \(to) \(wait) \(next)"); #expect(worst < 26, "\(from) \(to) \(wait) \(next): \(worst)")
        } }
    }
    /// Nothing is kept: no copy is in the drive while the agents are asked about, nor at the end. And they leave it without a jump.
    @Test func nothingKeptMeansAnEmptyDrive() throws {
        let full = Self.play([(0, Self.facts(.agents))], to: 6000) { _, _, _ in }.picture(6000), n = try #require(full["drive"]).values.count
        func far(_ p: FilmPicture) -> Double? { p["drive"].map { t in t.values.count > 400 ? t.values[t.values.count - 240] - full["drive"]!.values[n - 240] : 0 } }
        var was = 0.0, last = 0.0
        _ = Self.play([(0, Self.facts(.copies)), (7000, Self.facts(.agents) { $0.keeps = false }), (13_000, Self.facts(.done) { $0.keeps = false; $0.isFinished = true })], to: 14_500) { t, p, a in
            guard t > 6990, let d = far(p) else { return }; if t < 13_000 { #expect(abs(d - was) < 8, "\(t)"); was = d }; last = d; if t > 7600 { #expect(d < -52, "\(t) \(a.part)") }
        }
        #expect(last < -52); let kept = Self.play([(0, Self.facts(.agents) { $0.keeps = false }), (6000, Self.facts(.agents) { $0.keeps = true })], to: 8000) { _, _, _ in }; #expect(abs(try #require(far(kept.picture(8000)))) < 0.1)
    }
    @Test func aBlinkIsShortAndLeavesNothing() throws {
        var a = Self.play([(0, Self.facts(.macs, "macBook+"))], to: 9000) { _, _, _ in }; #expect(a.isResting(9000)); a.fidget(9000); #expect(!a.isResting(9000)); var least = 1.0
        for i in 0...40 { let t = 9000 + Double(i) * 8; a.advance(t); least = min(least, a.picture(t).mah?[.open] ?? 1) }; #expect(least < 0.2); a.advance(9400); #expect(a.isResting(9400)); #expect(try #require(a.picture(9400).mah)[.open] == 1)
    }
    @Test func awaySleepsUntilItIsBack() {
        let a = Self.play([(0, Self.facts(.away))], to: 20_000) { _, _, _ in }; #expect(a.isResting(20_000)); #expect(!a.hasRested(20_000)); let t = a.time(20_000)
        let b = Self.play([(0, Self.facts(.away)), (20_000, Self.facts(.away) { $0.isBack = true })], to: 32_000) { _, _, _ in }; #expect(b.hasRested(32_000)); #expect(b.time(32_000) > t + 1000)
        let c = Self.play([(0, Self.facts(.away) { $0.missing = .mac(.studio) }), (3000, Self.facts(.away) { $0.missing = .mac(.studio); $0.isBack = true })], to: 8000) { t, p, _ in if t < 3000 { #expect(p["mac.0"]?.light == 0) } }; #expect(c.picture(8000)["mac.0"]?.light == 1)
    }
    /// With Reduce Motion there is one picture for each state, at once.
    @Test func stillMeansStill() {
        for s in Facts.Scene.allCases { var a = FilmActor(Self.facts(s == .hello ? .macs : .hello), at: 0, isStill: true); a.show(Self.facts(s) { $0.isFinished = true; $0.isBack = true }, at: 10, isStill: true); #expect(a.isResting(10), "\(s) \(a.part)"); #expect(a.hasRested(10), "\(s)") }
    }
    /// Other tests can play the same pieces, so check their lifetime in a process of our own.
    @Test func closingSetupReleasesItsPiecesAndKeepsTheWatchRow() async {
        await #expect(processExitsWith: .success) { try await SetupFilmTests.closeFilm() }
    }
    private static func closeFilm() async throws {
        _ = NSApplication.shared
        await ProviderIcons.shared.prepare()
        let row = FilmPiece.named("row")
        // Open again with the icons already loaded. Their observer may never be called.
        for _ in 0..<2 {
            let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 640, height: 255), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: SetupFilm(Self.facts(.hello), says: "Hello"))
            w.orderFrontRegardless(); w.contentView?.layoutSubtreeIfNeeded()
            // One piece is held by the cache alone, the other by the player as well.
            let marks = FilmPiece.named("copies-3").marks
            let released = { [weak earlier = FilmPiece.named("copies-3"), weak current = FilmPiece.named("hello")] in earlier == nil && current == nil }
            try #require(!released())
            w.close(); w.contentViewController = nil
            for _ in 0..<50 where !released() { try await Task.sleep(for: .milliseconds(20)) }
            try #require(released())
            try #require(FilmPiece.named("row") === row)
            try #require(FilmPiece.named("copies-3").marks == marks)
        }
    }
    @Test func itRunsOnlyWhileItIsSeen() async throws {
        let v = FilmPlayer(frame: .init(x: 0, y: 0, width: 640, height: 254)), w = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 254), styleMask: .borderless, backing: .buffered, defer: true); w.isReleasedWhenClosed = false; w.contentView = v
        v.show(Self.facts(.hello), isStill: false); #expect(!v.isPlaying); 
        // once more when the providers' pictures are there, and then never again
        await ProviderIcons.shared.prepare(); try await Task.sleep(for: .milliseconds(800)); let n = v.drawn; #expect(n < 12); try await Task.sleep(for: .milliseconds(400)); #expect(v.drawn == n); #expect(!v.isPlaying)
        w.contentView = nil; #expect(!v.isPlaying)
    }
    @Test func shapesComeFromTheSymbolsOfTheApp() { #expect(Facts.Shape(symbol: Symbols.macMini) == .mini); #expect(Facts.Shape(symbol: Symbols.laptop) == .macBook); #expect(Facts.Shape(symbol: Symbols.macPro) == .studio) }
}
