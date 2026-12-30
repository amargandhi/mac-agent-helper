import CoreGraphics
import Foundation

/// The beats of the entrance, in thousandths of a second: which Mac he leaps on to and when, from when each has answered.
/// Nothing in it looks ahead: an answer that comes later changes only what comes later.
struct WatchPlan: Equatable {
    struct Hop: Equatable { var now: Double, at: Double, takes: Double, mac: Int; var lands: Double { at + takes } }
    var hops: [Hop] = []
    /// When he nods, with all of them awake. nil: one has not answered.
    var glad: Double?
    /// He crouches, leaves for the head of the page, is over it, lands.
    var down = 0.0, leaves = 0.0, top = 0.0, lands = 0.0
    var whole: Double { lands + Self.settles }
    static let settles = 440.0, coil = 200.0, crouch = 270.0

    /// `rise` and `fall`: how long the leap to the head of the page takes, up and down.
    init(_ arrived: [Double?], rise: Double, fall: Double) {
        // With five Macs the pauses are shorter. A leap is never quicker than the films' own (470) by more than 1.35.
        let n = arrived.count, quick = n < 4 ? 1.0 : n == 4 ? 0.92 : 0.7, flight = max(quick, 0.871), joy = n == 1 ? 400.0 : 540 * max(quick, 0.8)
        // He crouches for the last leap no later than this, so all of it is in time. He goes to another Mac only if there is still room for his joy after it.
        let last = WatchBeat.whole - 60 - Self.settles - fall - rise - Self.crouch
        var awake = Set<Int>(), here: Int?, free = Self.coil, until = 1460.0
        func hop(_ i: Int, _ now: Double) -> Hop { let far = here.map { Double(abs($0 - i) - 1) }; return Hop(now: now, at: now + (far == nil ? 40 : 190 * quick), takes: far.map { (400 + 55 * $0) * flight } ?? 480, mac: i) }
        // One that has answered by now, in the order of the row from where he stands. Else the first that does in time.
        func next() -> Hop? {
            let from = here.map { $0 + 1 } ?? 0, open = (0..<n).map { ($0 + from) % max(n, 1) }.filter { !awake.contains($0) }
            func inTime(_ h: Hop) -> Hop? { h.lands + 330 <= last ? h : nil }
            for i in open { if let a = arrived[i], a <= free, let h = inTime(hop(i, free)) { return h } }
            return open.compactMap { i in arrived[i].flatMap { $0 > free && $0 <= until ? inTime(hop(i, $0)) : nil } }.min { $0.now < $1.now }
        }
        while let h = next() { hops.append(h); awake.insert(h.mac); here = h.mac; free = h.lands + 130 * quick; until = h.lands + 760 }
        if let end = hops.last?.lands, awake.count == n { glad = end + 170; down = min(last, end + 170 + joy) } else { down = min(last, max(until, free)) }
        leaves = down + Self.crouch; top = leaves + rise; lands = top + fall
    }
}

/// The entrance as one more scene of the set-up films: one floor, flat Macs on it, and him, who wakes them with his weight and then leaps to the head of the page.
/// Places are points of the page, y down. What his body does is in the films' own numbers and comes from their films "wake", "yes" and "done".
/// It is worked out from the facts and the time alone, so every moment can be drawn and tested.
struct WatchStage {
    typealias Shape = SetupFilmFacts.Shape
    let scene: WatchScene, size: CGSize, plan: WatchPlan
    /// How large everything on the floor is: points for one unit of the films.
    let unit: Double, floor: Double, places: [Double]
    /// Where he stands first and at the end: under the middle of his bar.
    let start: Spot, home: Spot
    struct Spot: Equatable { var x: Double, y: Double, size: Double
        init(x: Double, y: Double, size: Double) { self.x = x; self.y = y; self.size = size }
        /// As a face of the page has him: his bar on its lower edge, which is on a whole point.
        init(_ r: CGRect) { x = Double(r.midX); size = Double(r.width) / 216; y = Double(r.minY) + (156 * size).rounded(.up) }
    }
    /// How far two Macs are from each other, and what a leap falls with, as in all films.
    static let step = 236.0, pull = 3200.0
    static func shape(_ symbol: String) -> Shape { symbol.hasPrefix("laptop") ? .macBook : Shape(symbol: symbol) }
    /// Where he sits on it, over the floor.
    static func height(_ s: Shape) -> Double { s.height * s.size }

    init(_ s: WatchScene, _ size: CGSize) {
        scene = s; self.size = size; let w = Double(size.width), h = Double(size.height)
        let n = s.macs.count, wide = Double(max(n, 1)) + (s.moreMacs > 0 ? 0.5 : 0), unit = min(1.1, h > 420 ? 0.5 + (h - 420) * 0.00154 : max(320, h) / 840, max(120, w - 56) / (wide * Self.step))      // large in a large page; in the smallest there is just room for his joy
        let floor = min(h - 56, h * 0.5 + 140 * unit); self.unit = unit; self.floor = floor
        places = (0..<n).map { w / 2 + (Double($0) - (wide - 1) / 2) * Self.step * unit }
        home = Spot(s.home); start = s.from.map(Spot.init) ?? home
        // One throw, at the films' one pull: up past his place, over the top, down on to it.
        let over = min(14, max(4, home.y - 156 * home.size - 2)), foot = floor - Self.height(s.macs.last.map { Self.shape($0.symbol) } ?? .macBook) * unit, high = max(60, foot - home.y + over) / unit
        plan = WatchPlan(s.macs.map(\.arrived), rise: min(600, 1000 * (2 * high / Self.pull).squareRoot()), fall: 1000 * (2 * over / unit / Self.pull).squareRoot())
        body = Body(plan, start: start, home: home, places: places, middle: w / 2)
    }
    private let body: Body

    // MARK: Tools of the films
    static func spring(_ ms: Double, _ takes: Double, _ damp: Double = 1) -> Double { FilmActor.spring(ms, takes, damp) }
    static func soft(_ t: Double, _ a: Double, _ b: Double) -> Double { let p = min(1, max(0, (t - a) / (b - a))); return p * p * (3 - 2 * p) }
    /// A struck thing gives, then settles.
    static func kick(_ t: Double, _ at: Double, _ a: Double, _ w: Double = 0.34, _ q: Double = 8) -> Double { let u = (t - at) / 1000; return u < 0 ? 0 : a * exp(-q * u) * sin(2 * .pi * u / w) }
    private static func shut(_ t: Double, _ a: Double, _ b: Double, _ o: Double = 150) -> Double { 1 - soft(t, a, a + 80) + soft(t, b, b + o) }
    /// A value that is sent to new places. A new move adds to the one still going, so speed always carries over.
    private struct Track { var rest: Double, moves: [(at: Double, to: Double, takes: Double, damp: Double)] = []
        init(_ r: Double) { rest = r }
        mutating func go(_ at: Double, _ to: Double, _ takes: Double, _ damp: Double = 1) { moves.append((at, to, takes, damp)) }
        mutating func sort() { moves = moves.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element) }
        func callAsFunction(_ t: Double) -> Double { var v = rest, to = rest; for m in moves { guard m.at < t else { break }; v += (m.to - to) * WatchStage.spring(t - m.at, m.takes, m.damp); to = m.to }; return v }
    }

    // MARK: His body
    private struct Body {
        var gap = Track(0), high = Track(1), turn = Track(0), bar = Track(0), side = Track(0), barWide = Track(1), barHigh = Track(1), dip = Track(0), lookX = Track(0), lookY = Track(0), shuts: [(Double, Double, Double)] = []
        init(_ p: WatchPlan, start: Spot, home: Spot, places: [Double], middle: Double) {
            func toward(_ a: Double, _ b: Double) -> Double { abs(b - a) < 8 ? 0 : b > a ? 1 : -1 }
            func look(_ at: Double, _ x: Double, _ y: Double) { lookX.go(at, x, 0.15); lookY.go(at, y, 0.15) }
            func leap(_ at: Double, _ d: Double, _ e: Double, _ way: Double, _ c: Double, _ l: Double, _ r: Double) {      // "wake": gathers, stretches, the head goes first and pulls the bar after it, the bar lands first
                gap.go(at - 35, 16 * c, 0.2); gap.go(at + d * 0.5, 2, 0.34); gap.go(at + d * 0.8, 9 * c, 0.24); gap.go(e + 8, -15 * l, 0.14); gap.go(e + 100 + l * 35, 0, r, 0.68)
                high.go(at - 28, 1 + 0.11 * c, 0.18); high.go(at + d * 0.45, 1, 0.32); high.go(e + 12, 1 - 0.14 * l, 0.13); high.go(e + 105 + l * 45, 1, r + 0.02, 0.64)
                turn.go(at - 30, 11 * way * c, 0.25); turn.go(at + d * 0.55, -4 * way * c, 0.34); turn.go(e + 18, 5 * way * l, 0.17); turn.go(e + 150 + l * 30, 0, r + 0.04, 0.7)
                bar.go(at + 15, -8 * way * c, 0.23); bar.go(at + d * 0.5, 7 * way * c, 0.27); bar.go(e - 55, 0, 0.13)
                side.go(at - 20, 9 * way * c, 0.23); side.go(at + d * 0.5, 0, 0.34); side.go(e + 5, 6.5 * way * l, 0.17); side.go(e + 140, 0, r + 0.05, 0.72)
            }
            func gather(_ now: Double, _ way: Double, _ c: Double) { gap.go(now, -13 * c, 0.26); high.go(now, 1 - 0.14 * c, 0.26); turn.go(now + 10, -5 * way * c, 0.28); side.go(now, -5 * way * c, 0.28) }
            // Before the first leap he sees the row, gathers himself and waits for the first answer.
            let one = places.first.map { toward(start.x, $0) } ?? 0; look(0, 13 * one, 12); gather(0, one, 1.25)
            if p.hops.first.map({ $0.now > 620 }) ?? true, places.count > 1 { look(560, 13 * toward(start.x, places[places.count - 1]), 12); look(1000, 13 * one, 12) }
            var x = start.x
            for (k, h) in p.hops.enumerated() {
                let to = places[h.mac], way = toward(x, to), c = k == 0 ? 1.25 : 0.95, l = k == 0 ? 1.35 : 1.2, e = h.lands
                if k > 0 { look(h.now - 20, 16 * way, 3); gather(h.now, way, c) }
                leap(h.at, h.takes, e, way, c, l, 0.36); look(h.at + h.takes * 0.5, 9 * way, 13); look(e + 60, 2 * way, 14)
                shuts.append((e - 50, e + 80, 110)); x = to
            }
            let end = p.hops.last?.lands ?? 0
            if let g = p.glad {      // "yes", and his joy: up, pressed down, and high with shut eyes
                let end = p.down; look(g - 40, 0, 0); gap.go(g, 8, 0.18); gap.go(g + 100, -13, 0.14); gap.go(g + 205, 30, 0.2); high.go(g, 1.05, 0.18); high.go(g + 100, 0.86, 0.13); high.go(g + 205, 1.14, 0.2)
                turn.go(g + 100, 0, 0.2); turn.go(g + 205, 8, 0.22); turn.go((g + 205 + end) / 2, -7, 0.24); side.go(g + 205, 6, 0.22); side.go((g + 205 + end) / 2, -5, 0.24)
                shuts.append((g + 60, end - 70, 90))
            } else if let here = p.hops.last?.mac, let dark = places.indices.first(where: { i in !p.hops.contains { $0.mac == i } }) {      // the one that has not answered: he only looks at it
                let way = toward(places[here], places[dark]); look(end + 260, 16 * way, 6); turn.go(end + 300, 9 * way, 0.34); side.go(end + 300, 8 * way, 0.34); gap.go(end + 300, 6, 0.36)
            }
            // "done": he looks up to his place, crouches lower than ever, is thrown up, turns over the top and lands on his bar.
            let way = toward(x, home.x), d = p.down, go = p.leaves, up = p.top - go, land = p.lands
            look(d - 120, 14 * way, -14); look(go + up * 0.75, 2 * way, 8); look(land + 60, 0, 0)
            gap.go(d, -9, 0.2); gap.go(d + 90, -14, 0.28); gap.go(go - 45, 24, 0.16); gap.go(go + 40, 44, 0.2); gap.go(go + up * 0.33, -15, 0.3); gap.go(land - 105, 4, 0.16); gap.go(land - 14, -14, 0.085); gap.go(land + 110, 5, 0.22); gap.go(land + 230, 0, 0.26)
            high.go(d, 0.82, 0.2); high.go(d + 90, 0.7, 0.28); high.go(go - 42, 1.3, 0.15); high.go(go + 90, 1.18, 0.3); high.go(go + up * 0.36, 0.82, 0.3); high.go(land - 90, 1, 0.16); high.go(land - 8, 0.69, 0.085); high.go(land + 110, 1.06, 0.2); high.go(land + 225, 1, 0.24)
            turn.go(d + 5, -8 * way, 0.24); turn.go(d + 90, -11 * way, 0.28); turn.go(go - 48, 14 * way, 0.18); turn.go(go + up * 0.5, 5 * way, 0.3); turn.go(go + up - 40, 0, 0.2)
            bar.go(go + 10, 12 * way, 0.2); bar.go(go + up * 0.36, 0, 0.24)
            side.go(d, -7 * way, 0.24); side.go(go - 40, 7 * way, 0.18); side.go(go + up * 0.5, 0, 0.3)
            barWide.go(go + 5, 0.76, 0.18); barWide.go(go + up * 0.6, 0.97, 0.26); barWide.go(land, 1.17, 0.08); barWide.go(land + 110, 1, 0.28, 0.7)
            barHigh.go(go + 5, 1.1, 0.18); barHigh.go(go + up * 0.6, 1, 0.26); barHigh.go(land, 0.8, 0.08); barHigh.go(land + 105, 1, 0.28, 0.7)
            dip.go(land - 4, 11, 0.09); dip.go(land + 100, 0, 0.3, 0.6)
            shuts.append((land - 30, land + 30, 90)); shuts.append((land + 190, land + 290, 100))
            gap.sort(); high.sort(); turn.sort(); bar.sort(); side.sort(); lookX.sort(); lookY.sort()
        }
    }
    /// Which Mac he is on, if he is on one.
    private func sits(_ t: Double) -> (hop: WatchPlan.Hop, leaves: Double)? {
        guard let k = plan.hops.lastIndex(where: { $0.lands <= t }) else { return nil }
        let go = k + 1 < plan.hops.count ? plan.hops[k + 1].at : plan.leaves; return t < go ? (plan.hops[k], go) : nil
    }
    func pose(_ t: Double) -> MahPose {
        if t >= plan.whole { return rest(home) }; if t <= 0 { return rest(start) }
        // He grows with the Macs while he gathers himself, as if one came nearer, so the leap itself is no zoom.
        var x = start.x, y = start.y, k = scene.from == nil ? start.size : start.size + (unit - start.size) * Self.spring(t, 0.44, 0.86), air = false
        for h in plan.hops where t >= h.at {
            let p = min(1, (t - h.at) / h.takes), s = h.takes / 1000, to = places[h.mac], top = floor - Self.height(Self.shape(scene.macs[h.mac].symbol)) * unit; air = p < 1
            x += (to - x) * p; y += (top - y) * p - (air ? 4 * Self.pull * s * s / 8 * unit * p * (1 - p) : 0); k += (unit - k) * Self.soft(p, 0, 1)
            if air { break }
        }
        if t >= plan.leaves {
            let all = plan.lands - plan.leaves, p = min(1, (t - plan.leaves) / all), up = (plan.top - plan.leaves) / 1000, over = home.y - topmost, u = (t - plan.leaves) / 1000, y0 = y, down = (plan.lands - plan.top) / 1000; air = p < 1
            x += (home.x - x) * (1 - pow(1 - p, 1.45)); k += (home.size - k) * Self.soft(p, 0, 1)
            let q = 1 - min(1, u / up), f = min(1, max(0, (u - up) / down)); y = p >= 1 ? home.y : u < up ? topmost + (y0 - topmost) * q * q : topmost + over * f * f
        }
        var turn = body.turn(t), bar = body.bar(t)
        if let s = sits(t) {
            let m = moves(s.hop.mac, t), foot = CGPoint(x: x, y: y).applying(m.map); x = foot.x; y = foot.y
            turn += m.turn - 1.2 * moves(s.hop.mac, t - 75).turn; bar += m.turn
        } else if !air { y -= 96 * k * sin(abs(bar) * .pi / 180) }
        let high = body.high(t), raw = body.gap(t), room = -14 + 84 * abs(sin((turn - bar) * .pi / 180)), gap = raw > room + 12 ? raw : room + 12 * exp((raw - room - 12) / 12)      // his lid never cuts into his bar
        var open = 1.0; for s in body.shuts { open *= Self.shut(t, s.0, s.1, s.2) }
        if t > plan.leaves { let over = 8 - (y - (36 + gap + 120 * high) * k); if over > 0 { y += over - 5 * (1 - exp(-0.056 * over)) } }      // in a low page the top of his arc is flatter, and never nearer to the edge than 3 points
        let calm = 1 - Self.soft(t, plan.whole - 90, plan.whole); func ease(_ v: Double, _ to: Double) -> Double { to + (v - to) * calm }
        return MahPose([x, y + body.dip(t) * k * calm, ease(gap, 0), ease(body.side(t) + (27 + gap) * sin(bar * .pi / 180) * 0.85, 0), ease(turn, 0), ease(bar, 0), ease(1 / high.squareRoot(), 1), ease(high, 1), ease(body.barWide(t), 1), ease(body.barHigh(t), 1), ease(body.lookX(t), 0), ease(body.lookY(t), 0), max(0.12, min(1, open)), k])
    }
    private var topmost: Double { home.y - min(14, max(4, home.y - 156 * home.size - 2)) }
    private func rest(_ s: Spot) -> MahPose { var v = MahPose.atRest; v[0] = s.x; v[1] = s.y; v[13] = s.size; return MahPose(v) }

    // MARK: The Macs
    /// What his weight does to a Mac: it tips over on one foot, gives, and springs back as he leaves.
    private func moves(_ i: Int, _ t: Double) -> (turn: Double, map: CGAffineTransform) {
        guard let k = plan.hops.firstIndex(where: { $0.mac == i }), t > plan.hops[k].lands else { return (0, .identity) }
        let h = plan.hops[k], before = k == 0 ? start.x : places[plan.hops[k - 1].mac], go = k + 1 < plan.hops.count ? plan.hops[k + 1].at : plan.leaves, on = k + 1 < plan.hops.count ? plan.hops[k + 1].now : plan.down, next = k + 1 < plan.hops.count ? places[plan.hops[k + 1].mac] : home.x
        func way(_ a: Double, _ b: Double) -> Double { b >= a ? 1 : -1 }
        let turn = way(before, places[i]) * Self.kick(t, h.lands, 7, 0.46, 3.6) * (1 - Self.soft(t, on, go)) - way(places[i], next) * Self.kick(t, go + 10, 3.4, 0.4, 6)
        let press = Self.spring(t - on, 0.24) - Self.spring(t - go + 20, 0.1), high = 1 - Self.kick(t, h.lands - 6, 0.3, 0.3, 8.5) - 0.07 * press - Self.kick(t, go, 0.05, 0.3, 9)
        let half = Self.shape(scene.macs[i].symbol).hasScreen ? 94 * 0.8 : 62 * 0.9, foot = places[i] + (turn < 0 ? -half : half) * unit
        let map = CGAffineTransform(translationX: foot, y: floor).rotated(by: turn * .pi / 180).translatedBy(x: places[i] - foot, y: 0).scaledBy(x: 1 + (1 - high) * 0.3, y: high).translatedBy(x: -places[i], y: -floor)
        return (turn, map)
    }
    /// One Mac at one moment.
    func mac(_ i: Int, _ t: Double) -> WatchMacLook {
        var m = WatchMacLook(shape: Self.shape(scene.macs[i].symbol), x: places[i], y: floor, size: unit)
        // It goes to its place on the floor from where it stood before Start, and grows. In a replay it comes up there.
        if let r = scene.macs[i].was, r.width > 0 {
            let p = Self.spring(t - 30 * Double(i), 0.44, 0.86); guard abs(1 - p) > 4e-4 || t < 440 else { m.moved = moves(i, t).map; return awake(m, i, t) }
            func to(_ a: Double, _ b: Double) -> Double { a + (b - a) * p }
            m.x = to(Double(r.midX), places[i]); m.y = to(Double(r.maxY) - 1, floor); m.size = to(Double(r.width) / WatchMacLook.row, unit); m.foot = to(14.5, 26); m.moved = moves(i, t).map; return awake(m, i, t)
        }
        let come = t - 20 - 45 * Double(i); m.alpha = min(1, max(0, come / 160)); let grown = 0.7 + 0.3 * Self.spring(come, 0.4, 0.7)
        m.moved = moves(i, t).map; if grown != 1 { m.moved = m.moved.translatedBy(x: places[i], y: floor).scaledBy(x: grown, y: grown).translatedBy(x: -places[i], y: -floor) }
        return awake(m, i, t)
    }
    /// With what his landing did to it: its light, and then the card of an agent at work there.
    private func awake(_ m: WatchMacLook, _ i: Int, _ t: Double) -> WatchMacLook {
        guard let h = plan.hops.first(where: { $0.mac == i }) else { return leaving(m, i, t) }; var m = m; m.light = Self.spring(t - h.lands - 5, 0.1)
        if scene.macs[i].agents > 0 { m.card = Self.spring(t - max(h.lands + 110, scene.macs[i].known ?? 0), 0.34, 0.6) }; return leaving(m, i, t)
    }
    /// As he leaves, each Mac goes to its picture in the rows, one after the other, and the page then opens round Macs that are already there. None stands on the page twice.
    private func leaving(_ m: WatchMacLook, _ i: Int, _ t: Double) -> WatchMacLook {
        let u = t - plan.leaves - 40 - 30 * Double(i); guard u > 0 else { return m }; var m = m; m.named = 1 - Self.soft(u, 0, 140)
        guard let r = scene.macs[i].goes, r.width > 0 else { m.alpha *= 1 - Self.soft(u, 60, 240); return m }
        let p = Self.spring(u, 0.3), dx = (Double(r.midX) - m.x) * p, dy = (Double(r.maxY) - 1 - m.y) * p
        if !m.moved.isIdentity { m.moved = CGAffineTransform(translationX: -dx, y: -dy).concatenating(m.moved).concatenating(.init(translationX: dx, y: dy)) }
        m.x += dx; m.y += dy; m.size += (Double(r.width) / WatchMacLook.row - m.size) * p; m.isSmall = p > 0.5; return m
    }
    /// How far the live edge has gone across the page. What is right of it is covered. In a replay it first goes back to him.
    func edge(_ t: Double) -> Double {
        let w = Double(size.width), out = scene.from == nil ? 1 - Self.spring(t, 0.26) : 0
        return t >= plan.whole ? w : max(out > 0.004 ? out * w : 0, min(w, 1.05 * w * Self.spring(t - plan.lands + 6, 0.42)))
    }
}

/// A Mac of the films as it looks at one moment: its light, the card of an agent on it, and how it is moved.
struct WatchMacLook: Equatable {
    var shape: SetupFilmFacts.Shape, x: Double, y: Double, size: Double
    /// 0 asleep, 1 awake. And how much of the card is there; a spring may take it a little over 1.
    var light = 0.0, card = 0.0, alpha = 1.0, moved = CGAffineTransform.identity
    /// How much of its name is there.
    var named = 1.0
    /// In the rows of the page the icon alone, as large as the glass lets it be: its lines could not be seen there.
    var isSmall = false
    /// How far under it the middle of its name is.
    var foot = 26.0
    /// How wide the largest of them is, in units: what a picture in a row has room for.
    static let row = 236 * 0.8
    /// Everything it can cover, with room for a tilt.
    var bounds: CGRect { let k = size * shape.size, w = (shape.hasScreen ? 236.0 : 176) * k, h = shape.height * k; return CGRect(x: x - w / 2 - 14 * size, y: y - h - 22 * size, width: w + 28 * size, height: h + 34 * size) }

    /// In the steps of the films, so their own pen draws it, in light and in dark.
    @MainActor func picture(hasIcon: Bool = true) -> FilmPicture {
        let piece = FilmPiece.named("row"); func hue(_ h: UInt32) -> Int32 { Int32(piece.colours.firstIndex(of: h) ?? 0) }
        var ops: [Int32] = [15, 2], v = [x, y, 0.8 * size, light]
        func squ(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ c: UInt32) {      // the soft corner of the films
            let e = min(1.3 * r, w / 2, h / 2), c0 = max(0, (2.343 * r - e) / 3), X = x + w, Y = y + h
            ops += [10, 10, 0, 1, 2, 1, 2, 1, 2, 1, 2, 3, 11, 0, hue(c)]
            v += [x + e, y, X - e, y, X - c0, y, X, y + c0, X, y + e, X, Y - e, X, Y - c0, X - c0, Y, X - e, Y, x + e, Y, x + c0, Y, x, Y - c0, x, Y - e, x, y + e, x, y + c0, x + c0, y, x + e, y]
        }
        func line(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: UInt32) { ops += [8, 11, 0, hue(c)]; v += [x, y, w, h, h / 2] }
        if card > 0.01 {
            // On the glass, in its middle. One without glass holds it before its front, between the slots and the light, so both can be seen.
            let k = size * shape.size, at: (Double, Double, Double) = switch shape { case .macBook: (0, -73, isSmall ? 0.93 : 1); case .iMac: (0, -88, 0.9); case .mini: (isSmall ? -4 : 4, -32, 0.62); case .studio: (4, -45, isSmall ? 0.8 : 0.7) }
            let s = k * at.2 * (0.7 + 0.3 * card); ops += [1, 2, 4]; v += [x + at.0 * k, y + at.1 * k, s, s]
            if card < 0.6 { ops += [5]; v += [min(1, card * 1.7)] }
            if isSmall { squ(-45, -45, 90, 90, 21, 0xe1e1e6); if hasIcon { ops += [13, 0]; v += [-38, -38, 76] }; ops += [0] } else {
            squ(-66, -42, 132, 84, 18, 0xe1e1e6); if hasIcon { ops += [13, 0]; v += [-54, -28, 56] } else { squ(-54, -28, 56, 56, 13, 0xc4c4c9) }; line(14, -20, 40, 11, 0x111113); line(14, 3, 26, 11, 0xa2a2a8); ops += [0] }
        }
        var t = FilmPicture.Thing(name: "mac", piece: piece, steps: .init(id: -1, ops: ops, first: []), values: v); t.shape = shape; t.moved = moved; t.alpha = alpha
        return FilmPicture(camera: .init(size: 1, x: 0, y: 0), things: [t])
    }
}
extension MahPose {
    /// Him alone, for the films' own pen.
    @MainActor var picture: FilmPicture { FilmPicture(camera: .init(size: 1, x: 0, y: 0), things: [.init(name: "mah", piece: FilmPiece.named("row"), steps: .init(id: -2, ops: [16], first: []), values: values)]) }
}
