import Foundation

/// Which piece plays, from which moment, and how one goes over into the next. It knows the facts and nothing of views or clocks: all times are given, in ms.
/// Whatever is asked in the middle of a move, everything goes on from where it stands and at the speed it has.
@MainActor struct FilmActor {
    typealias Facts = SetupFilmFacts
    /// What plays now. `each` and `one` are the two ways between one drive and a small one for each Mac; `solo` is this Mac alone.
    enum Part: Equatable { case hello, backHello, agreed, alone, wake(id: String, from: String?), macs, backMacs, copies(Int), each(Int), one(Int), solo, backCopies, agents(Int), level(Int, Int), done(Bool), away, awayMac }
    private struct Play { var piece: FilmPiece, at: Double, since: Double, rate = 1.0; func time(_ now: Double) -> Double { min(piece.length, at + max(0, now - since) * rate) } }
    /// The camera of a piece is right for three Macs. For another number it is moved, from one place to the other.
    private struct Fix { var from: FilmPicture.Camera, to: FilmPicture.Camera, at: Double, takes: Double; func callAsFunction(_ t: Double) -> FilmPicture.Camera { from + (to - from) * FilmActor.spring(t - at, takes) } }
    private struct Light { var from: Double, isOn: Bool, since: Double, takes: Double; func callAsFunction(_ now: Double) -> Double { let p = min(1, max(0, (now - since) / takes)), to = isOn ? 1.0 : 0; return from + (to - from) * p } }
    private struct Slide { var by: Double, since: Double; func callAsFunction(_ now: Double) -> Double { by * (1 - FilmActor.spring(now - since, 0.45)) } }
    /// What was seen before a change, taken over into what comes after it.
    private struct Blend {
        struct Off { var place: [Double], speed: [Double] }
        var since: Double, off: [String: Off] = [:], camera = [0.0, 0, 0], cameraSpeed = [0.0, 0, 0], gone: [FilmPicture.Thing] = [], under: [FilmPicture.Thing] = [], new: Set<String> = [], moves: [String: Double] = [:], hop: (by: Off, takes: Double, high: Double)? = nil, grows = false
        static let takes = 900.0
    }
    private struct Aside { var piece: FilmPiece, since: Double, stays: Bool, back: Double? }

    private(set) var facts: Facts, part: Part
    private var play: Play, fix: Fix?, blend: Blend?, aside: Aside?, lights: [String: Light] = [:], slides: [String: Slide] = [:], came: [String: Double] = [:], ghosts: [(FilmPicture.Thing, Double)] = [], isStill = false, turns = 0
    /// While a change is worked out: how it was before, with the facts of then. One or none.
    private var origin: [FilmActor] = []

    // MARK: Places of the world
    nonisolated static let home = 480.0, drive = 820.0, slots = [150.0, -88, -318, -548, -778], most = 5
    typealias Camera = FilmPicture.Camera
    /// He and that many Macs; and the drive too; and a small drive beside each.
    static func near(_ n: Int) -> Camera { let c = [(285, 1.12), (197, 1), (82, 0.89), (-33, 0.7), (-148, 0.59)][min(max(n, 1), most) - 1]; return .over(Double(c.0), c.1) }
    static func wide(_ n: Int) -> Camera { let c = [(482, 0.92), (369, 0.8), (254, 0.66), (139, 0.563), (24, 0.49)][min(max(n, 1), most) - 1]; return .over(Double(c.0), c.1) }
    nonisolated static func spring(_ ms: Double, _ takes: Double, _ damp: Double = 1) -> Double {
        let u = ms / 1000, w = 2 * Double.pi / takes; guard u > 0 else { return 0 }; guard damp < 1 else { return 1 - exp(-w * u) * (1 + w * u) }
        let d = w * (1 - damp * damp).squareRoot(); return 1 - exp(-damp * w * u) * (cos(d * u) + damp * w / d * sin(d * u))
    }

    // MARK: Start and change
    /// Opened with these facts. The first piece starts from its beginning.
    init(_ facts: Facts, at now: Double, isStill: Bool = false) {
        self.facts = facts; self.isStill = isStill; part = .hello; play = Play(piece: .named("hello"), at: 0, since: now); lights = Self.lit(facts); go(from: nil, now); if isStill { settle(now) }
    }
    private static func lit(_ f: Facts) -> [String: Light] { Dictionary(f.macs.prefix(most).enumerated().map { i, m in (m.id, Light(from: 0, isOn: i == 0 || f.scene != .macs && m.answers, since: -1e6, takes: 1)) }) { a, _ in a } }
    /// Something is different now.
    mutating func show(_ f: Facts, at now: Double, isStill: Bool = false) {
        self.isStill = isStill; guard f != facts else { return }
        let old = facts, before = self; origin = [before]; facts = f; row(old, now, before)
        if f.scene != old.scene { go(from: old.scene, now) }
        else {
            switch f.scene {
            case .hello: if f.isInstalling != old.isInstalling { installs(now, before) }
            case .macs: if part == .agreed, !isAgreed { rest(.macs, now) } else if f.macs.count != old.macs.count, part != .agreed { carry(before, now) }
            case .copies: places(old, now)
            case .agents: if f.level != old.level { levels(now) } else if f.keeps != old.keeps { carry(before, now) }
            case .done, .away: break
            }
        }
        origin = []; if isStill { settle(now) } else { advance(now) }
    }
    /// The Macs of the picture: a new one comes, one that is gone fades, and the others move up.
    private mutating func row(_ old: Facts, _ now: Double, _ before: FilmActor) {
        let was = Array(old.macs.prefix(Self.most)), new = Array(facts.macs.prefix(Self.most)); if was.map(\.id) != new.map(\.id) {
            let seen = before.picture(now)
            for (i, m) in was.enumerated() where i > 0 && !new.contains(where: { $0.id == m.id }) { if let t = seen["mac.\(i)"] { ghosts.append((t, now)) } }
            for (i, m) in new.enumerated() where i > 0 {
                if let j = was.firstIndex(where: { $0.id == m.id }) { if i != j { slides[m.id] = Slide(by: Self.slots[j] + (slides[m.id]?(now) ?? 0) - Self.slots[i], since: now) } } else { came[m.id] = now }
            }
        }
        for (i, m) in new.enumerated() {
            let isOn = i == 0 || m.answers, l = lights[m.id]
            if l == nil { lights[m.id] = Light(from: 0, isOn: i == 0 || isOn && facts.scene != .macs, since: now, takes: 250) }
            else if let l, l.isOn, !isOn { lights[m.id] = Light(from: l(now), isOn: false, since: now, takes: 400) }
            else if let l, !l.isOn, isOn, facts.scene != .macs { lights[m.id] = Light(from: l(now), isOn: true, since: now, takes: 250) }
        }
        if case .wake(let id, _) = part, !new.contains(where: { $0.id == id && $0.answers }) { rest(.macs, now) }
    }
    private var macs: [Facts.Mac] { Array(facts.macs.prefix(Self.most)) }
    /// How many Macs are in the pictures after the first two.
    private var count: Int { facts.place == .onlyThisMac ? 1 : max(1, macs.count) }
    /// The film the owner agreed: a second Mac that is a mini, a third with a screen, and both answer.
    private var isAgreed: Bool { let m = macs; return m.count >= 3 && m[1].shape == .mini && m[2].shape.hasScreen && m[1].answers && m[2].answers }
    private var asleep: [(Int, Facts.Mac)] { macs.enumerated().filter { $0.offset > 0 && $0.element.answers && lights[$0.element.id]?.isOn != true }.map { ($0.offset, $0.element) } }

    private mutating func go(from old: Facts.Scene?, _ now: Double) {
        if part == .agreed { for m in macs.dropFirst() where m.answers { lights[m.id] = Light(from: play.time(now) > 4200 ? 1 : 0, isOn: true, since: now, takes: 250) } }
        else if facts.scene != .macs { for (_, m) in asleep { lights[m.id] = Light(from: lights[m.id]?(now) ?? 0, isOn: true, since: now, takes: 250) } }
        aside = nil; let isFirst = old == nil, n = macs.count
        switch facts.scene {
        case .hello: if old == .macs { start(.backHello, "back-hello", now, fix: Fix(from: Self.near(n) - Self.near(3), to: .none, at: 110, takes: 0.6)) } else if isFirst { start(.hello, "hello", now, isCut: true); if facts.isInstalling { installs(now, self) } } else { rest(.hello, now) }
        case .macs:
            if old == .copies { start(.backMacs, "back-macs", now, fix: Fix(from: Self.wide(count) - Self.wide(3), to: Self.near(n) - Self.near(3), at: 90, takes: 0.6)) }
            else if isFirst || old == .hello { for m in macs.dropFirst() { lights[m.id] = Light(from: 0, isOn: false, since: -1e6, takes: 1) }; isAgreed ? start(.agreed, "macs", now, isCut: isFirst) : start(.alone, "alone", now, isCut: isFirst) }
            else { rest(.macs, now) }
        case .copies:
            if old == .macs || isFirst { count == 1 ? start(.solo, "copies-1", now, isCut: isFirst) : start(.copies(count), "copies-\(count)", now, isCut: isFirst) }
            else if old == .agents, facts.place != .each || count == 1 { start(.backCopies, "back-copies", now, fix: Fix(from: .none, to: Self.wide(count) - Self.wide(3), at: 230, takes: 0.62)) }
            else { choose(now) }
        case .agents: start(.agents(level), "agents-\(level)", now, isCut: isFirst, fix: Fix(from: Self.wide(count) - Self.wide(3), to: .none, at: 0, takes: 0.5))
        case .done: if isFirst && !facts.isFinished { part = .agents(level); play = Play(piece: .named("agents-\(level)"), at: 1e6, since: now) }; if facts.isFinished { start(.done(facts.keeps), facts.keeps ? "done" : "bye", now, at: tabsDown, isCut: isFirst) }
        case .away: if case .mac = facts.missing { rest(.awayMac, now, isCut: isFirst) } else { start(.away, "away", now, isCut: isFirst) }
        }
    }
    /// The end begins with two tabs up. Where only one was up, it begins when they are down, so no second one looks out for a moment.
    private var tabsDown: Double { level == 0 ? 210 : 0 }
    private var level: Int { min(2, max(0, facts.level)) }
    /// A piece from a moment of it. Everything on the picture goes over into it.
    private mutating func start(_ p: Part, _ name: String, _ now: Double, at: Double = 0, rate: Double = 1, isCut: Bool = false, fix f: Fix? = nil) {
        let before = origin.first ?? self; part = p; play = Play(piece: .named(name), at: at, since: now, rate: rate); fix = f; if isCut { blend = nil } else { carry(before, now) }
    }
    /// The last picture of a scene, without its film.
    private mutating func rest(_ p: Part, _ now: Double, isCut: Bool = false) {
        let name: String = switch p { case .hello: "hello"; case .macs, .awayMac: "alone"; case .solo: "copies-1"; case .copies(let n): "copies-\(n)"; case .each(let n): "each-\(n)"; default: play.piece.name }
        start(p, name, now, at: 1e6, isCut: isCut)
    }
    private mutating func installs(_ now: Double, _ before: FilmActor) {
        if facts.isInstalling { if part != .hello || !ends(now) { rest(.hello, now) }; aside = Aside(piece: .named("yes"), since: now + (blend == nil ? 0 : 200), stays: true, back: nil) } else { aside?.back = now }
    }
    /// The choice of the place, or the number of Macs, is another one.
    private mutating func places(_ old: Facts, _ now: Double) {
        let n = count, t = play.time(now), wants = facts.place == .each && n > 1, marks = play.piece.marks
        let was: Int = switch part { case .copies(let m), .each(let m), .one(let m): m; case .solo, .backCopies: old.place == .onlyThisMac ? 1 : max(1, min(Self.most, old.macs.count)); default: 0 }
        guard was == n else { if was == 1 || n > 1, !wants { start(.copies(n), "copies-\(n)", now, at: max(0, (FilmPiece.named("copies-\(n)").marks["FIRST"] ?? 0) - 1250)) } else if n == 1 { glance(.solo, now) } else if was == 1 { start(.each(n), "each-\(n)", now) } else { choose(now) }; return }
        switch part {
        case .copies where wants: if t < (marks["FIRST"] ?? 0) - 1050 || t > (marks["GO7"] ?? 0) { start(.each(n), "each-\(n)", now) }      // or as soon as he sits on the drive, see advance
        case .backCopies where wants: start(.each(n), "each-\(n)", now)
        case .each where !wants:
            if t < marks["BURST"] ?? 0 { let c = FilmPiece.named("copies-\(n)"); start(.copies(n), c.name, now, at: (c.marks["GO7"] ?? 0) - 260) } else { start(.one(n), "one-\(n)", now) }
        case .one where wants:
            let e = FilmPiece.named("each-\(n)"); start(.each(n), e.name, now, at: t < marks["JOIN"] ?? 0 ? (e.marks["HOLD"] ?? 0) : t < marks["GO7"] ?? 0 ? (e.marks["L2"] ?? 0) + 260 : 0)
        default: break
        }
    }
    private mutating func choose(_ now: Double) { count == 1 ? rest(.solo, now) : facts.place == .each ? rest(.each(count), now) : rest(.copies(count), now) }
    private mutating func glance(_ p: Part, _ now: Double) { rest(p, now); aside = Aside(piece: .named("left"), since: now + 120, stays: false, back: nil) }
    private mutating func levels(_ now: Double) {
        let new = level
        switch part {
        case .agents(let l): if l == new { return }; let t = play.time(now); if t < play.piece.marks["N1"] ?? 0 { let f = fix; start(.agents(new), "agents-\(new)", now, at: t, fix: f) } else { start(.level(l, new), "level-\(l)\(new)", now) }
        case .level(_, let l): if l != new { start(.level(l, new), "level-\(l)\(new)", now) }
        default: break
        }
    }

    // MARK: Time
    /// Where the piece is now.
    func time(_ now: Double) -> Double { play.time(now) }
    private func ends(_ now: Double) -> Bool { play.time(now) >= play.piece.length }
    /// What follows by itself.
    mutating func advance(_ now: Double) {
        let t = play.time(now), m = play.piece.marks
        if let b = blend, now - b.since > Blend.takes { blend = nil }
        if let a = aside, a.back.map({ now - $0 > 500 }) ?? (!a.stays && now - a.since > a.piece.length) { aside = nil }
        slides = slides.filter { now - $0.value.since < 900 }; came = came.filter { now - $0.value < 600 }; ghosts.removeAll { now - $0.1 > 300 }
        guard !isStill else { return }
        switch part {
        case .alone:
            if isAgreed, t < m["FAR"] ?? 0 { let before = self; part = .agreed; play.piece = .named("macs"); fix = nil; carry(before, now) }
            else if t > (m["go"] ?? 0) + 700, !asleep.isEmpty { wake(now, from: nil) } else if ends(now) { part = .macs }
        case .agreed: if ends(now) { for x in macs[1...2] { lights[x.id] = Light(from: 1, isOn: true, since: now, takes: 1) }; rest(.macs, now) }
        case .backHello: if ends(now) { rest(.hello, now) }
        case .backMacs: if ends(now) { rest(.macs, now) }
        case .backCopies: if ends(now) { rest(count == 1 ? .solo : .copies(count), now) }
        case .macs: if !asleep.isEmpty { wake(now, from: nil) }
        case .awayMac: if facts.isBack, lights["away"]?.isOn != true { lights["away"] = Light(from: 0, isOn: true, since: now + 420, takes: 200); aside = Aside(piece: .named("left"), since: now, stays: false, back: nil) }
        case .wake(let id, _):
            if t >= m["land"] ?? 0, lights[id]?.isOn != true { lights[id] = Light(from: 0, isOn: true, since: now, takes: 90) }
            guard lights[id]?.isOn == true else { return }
            let here = macs.firstIndex { $0.id == id } ?? 0
            if t >= m["up"] ?? 0, t < m["leave"] ?? 0, asleep.first(where: { $0.0 > here }) != nil { wake(now, from: id) }
            else if t >= (m["home"] ?? 0) + 260, !asleep.isEmpty { wake(now, from: nil) } else if ends(now) { rest(.macs, now) }
        case .copies(let n): if facts.place == .each, let l = m["L2"], t > l + 260, t < (m["GO7"] ?? 0) + 40 || ends(now) { let e = FilmPiece.named("each-\(n)"); start(.each(n), e.name, now, at: ends(now) ? 0 : (e.marks["L2"] ?? 0) + 260) }
        case .one(let n): if ends(now) { rest(.copies(n), now) }
        case .away:
            let sleeps = (m["SLIDE"] ?? 0) + 900
            if facts.isBack { if t < sleeps - 1 { if t > 1500 { start(.away, "away", now, at: (m["RET"] ?? 0)) } } else if play.rate == 0 { play = Play(piece: play.piece, at: t, since: now) } } else if t >= sleeps, play.rate > 0 { play = Play(piece: play.piece, at: sleeps, since: now, rate: 0) }
        case .agents, .level, .done, .hello, .each, .solo: if facts.scene == .done, facts.isFinished { if case .done = part {} else { start(.done(facts.keeps), facts.keeps ? "done" : "bye", now, at: tabsDown) } }
        }
    }
    private mutating func wake(_ now: Double, from: String?) {
        let here = from.flatMap { f in macs.firstIndex { $0.id == f } }; guard let (i, m) = asleep.first(where: { $0.0 > here ?? 0 }) ?? asleep.first else { return }
        let far = abs(Self.slots[i] - (here.map { Self.slots[$0] } ?? Self.home)) / 798
        start(.wake(id: m.id, from: from), "wake", now, rate: 1 / min(1.18, max(0.84, 0.72 + 0.28 * far)))
    }
    /// Nothing moves until a fact changes or he blinks.
    func isResting(_ now: Double) -> Bool {
        guard blend == nil, slides.isEmpty, came.isEmpty, ghosts.isEmpty, aside == nil || aside.map({ $0.stays && $0.back == nil && now - $0.since > $0.piece.length }) == true, lights.values.allSatisfy({ now - $0.since > $0.takes }) else { return false }
        if part == .away, play.rate == 0 { return true }
        return ends(now) && (facts.scene != .macs || asleep.isEmpty || isStill)
    }
    /// The film of this scene has come to its end.
    func hasRested(_ now: Double) -> Bool { guard isResting(now) else { return false }; if case .done = part { return true }; return facts.scene != .done && (facts.scene != .away || facts.isBack) }
    /// With Reduce Motion: the last picture of what is asked, at once.
    mutating func settle(_ now: Double) {
        blend = nil; slides = [:]; came = [:]; ghosts = []; aside = nil
        for (i, m) in macs.enumerated() { lights[m.id] = Light(from: 0, isOn: i == 0 || m.answers, since: -1e6, takes: 1) }
        switch facts.scene { case .hello: rest(.hello, now, isCut: true); case .macs: rest(.macs, now, isCut: true); case .copies: choose(now); case .agents: start(.agents(level), "agents-\(level)", now, at: 1e6, isCut: true); case .done: if facts.isFinished { start(.done(facts.keeps), facts.keeps ? "done" : "bye", now, at: 1e6, isCut: true) }
        case .away: if case .mac = facts.missing { rest(.awayMac, now, isCut: true); lights["away"] = facts.isBack ? Light(from: 1, isOn: true, since: -1e6, takes: 1) : nil } else { start(.away, "away", now, at: facts.isBack ? 1e6 : (FilmPiece.named("away").marks["SLIDE"] ?? 0) + 900, isCut: true); if !facts.isBack { play.rate = 0 } } }
        blend = nil
    }
    /// He blinks, and now and then looks at what is there.
    mutating func fidget(_ now: Double) {
        guard isResting(now), !isStill, part != .away || facts.isBack, aside == nil else { return }; turns += 1; var n = "blink"
        if turns % 4 == 0 { switch part { case .done, .awayMac: break; case .hello, .copies, .one, .backCopies: n = turns % 8 == 0 ? "right" : "left"; default: n = "left" } }
        aside = Aside(piece: .named(n), since: now, stays: false, back: nil)
    }

    // MARK: The picture
    func picture(_ now: Double) -> FilmPicture {
        var p = plain(now)
        if let b = blend {
            let u = now - b.since, w = 13.0, f = { (o: Double, v: Double) -> Double in let s = u / 1000; return (o + (v + w * o) * s) * exp(-w * s) }
            p.camera = p.camera + Camera(size: f(b.camera[0], b.cameraSpeed[0]), x: f(b.camera[1], b.cameraSpeed[1]), y: f(b.camera[2], b.cameraSpeed[2]))
            for i in p.things.indices {
                let name = p.things[i].name
                if name == "mah", let h = b.hop {
                    let q = min(1, u / h.takes), s = q * q * q * (q * (6 * q - 15) + 10); var m = MahPose(p.things[i].values)
                    for k in m.values.indices { m.values[k] += h.by.place[k] * (1 - s) }
                    m[.y] -= 4 * h.high * q * (1 - q); m[.high] *= 1 + 0.05 * sin(.pi * min(1, q * 1.2)); let l = u - h.takes; if l > 0 { m[.gap] -= 13 * exp(-l / 90) * sin(min(.pi, l / 45)); m[.high] *= 1 - 0.09 * exp(-l / 100) * sin(min(.pi, l / 50)) }
                    m[.lineTurn] += (h.by.place[0] > 0 ? -7 : 7) * sin(2 * .pi * q) * (q < 1 ? 1 : 0); p.things[i].values = m.values
                } else if let o = b.off[name], o.place.count == p.things[i].values.count { for k in o.place.indices { p.things[i].values[k] += f(o.place[k], o.speed[k]) } }
                if let d = b.moves[name] { p.things[i].moved = p.things[i].moved.concatenating(CGAffineTransform(translationX: f(d, 0), y: 0)) }
                if b.new.contains(name) { p.things[i].alpha *= min(1, u / 180) }
                if b.grows, name == "drive" { let s = Self.spring(u, 0.42), k = 0.58 + 0.42 * s, x = 338 + (Self.drive - 338) * s; p.things[i].moved = CGAffineTransform(translationX: x, y: FilmPicture.ground - 120 * s * (1 - s)).scaledBy(x: k, y: k).translatedBy(x: -Self.drive, y: -FilmPicture.ground) }
            }
            // drawn in another way than before: the old one lies over the new one and goes, so nothing changes at once
            if u < 170 { for o in b.under { if let i = p.things.firstIndex(where: { $0.name == o.name }) { p.things[i].alpha *= min(1, u / 60); var o = o; o.alpha *= 1 - max(0, u - 40) / 130; p.things.insert(o, at: i + 1) } } }
            if u < 170 { p.things.insert(contentsOf: b.gone.map { var t = $0; t.alpha *= 1 - u / 170; return t }, at: 0) }
        }
        if let a = aside, let q = a.piece.picture(at: now - a.since).mah, now >= a.since, var m = p.mah {
            let k = a.back.map { 1 - Self.spring(now - $0, 0.4) } ?? 1
            for i in m.values.indices where i != MahPose.Part.open.rawValue && i < q.values.count { m.values[i] += (q.values[i] - MahPose.atRest[i]) * k }
            m[.open] *= 1 + (q[.open] - 1) * k; p.mah = m
        }
        return p
    }
    /// Without what is left over from before.
    private func plain(_ now: Double) -> FilmPicture {
        let t = play.time(now); var p = play.piece.picture(at: t), isRow = facts.scene == .macs, n = facts.scene == .macs || facts.scene == .hello ? macs.count : count
        if let f = fix { p.camera = p.camera + f(t) }
        switch part {
        case .alone: p.camera = p.camera + (Self.near(macs.count) - Self.near(1)) * Self.spring(t - (play.piece.marks["go"] ?? 0), 0.66); n = 1
        case .macs: p.camera = Self.near(macs.count); n = 1
        case .awayMac:
            n = 1; isRow = false; p.camera = Self.near(1); if case .mac(let s) = facts.missing, var m = p["mac.0"] { m.light = lights["away"]?(now) ?? 0; m.shape = s; p["mac.0"] = m }; return p
        case .agreed: n = 3
        case .wake(let id, let from): p = waking(p, id, from, now); n = 1
        case .backMacs, .backHello: isRow = false
        default: isRow = false
        }
        if !facts.keeps, facts.scene == .agents || facts.scene == .done { for i in p.things.indices { p.things[i].empties() } }
        let all = macs; p.things = p.things.compactMap { t in
            guard let i = t.mac, i > 0 || !t.name.hasPrefix("mac") else { if t.name == "mac.0" { var t = t; t.shape = all.first?.shape ?? .macBook; return t }; return t }
            guard i < n, i < all.count else { return nil }
            var t = t; t.shape = all[i].shape; t.light = part == .agreed || i == 0 ? 1 : lights[all[i].id]?(now) ?? 0
            if t.name.hasPrefix("copy") { guard t.light > 0.5, t.name.hasSuffix(t.shape.hasScreen || i == 0 ? ".screen" : ".flat") else { return nil }; t.light = 1 } else if let s = slides[all[i].id] { t.moved = CGAffineTransform(translationX: s(now), y: 0) }
            return t
        }
        if isRow, part != .agreed || ends(now) || all.count > 3 {
            let row = FilmPiece.named("row").picture(at: 0); var others: [FilmPicture.Thing] = []
            for i in all.indices.reversed() where i > 0 && !(part == .agreed && i < 3) {
                guard var t = row["mac.\(i)"] else { continue }; let m = all[i]; t.shape = m.shape; t.light = lights[m.id]?(now) ?? 0; t.moved = CGAffineTransform(translationX: slides[m.id]?(now) ?? 0, y: 0)
                if let c = came[m.id] { let s = Self.spring(now - c, 0.4, 0.7), x = Self.slots[i], k = 0.7 + 0.3 * s; t.alpha = min(1, (now - c) / 160); t.moved = t.moved.concatenating(.identity).translatedBy(x: x, y: FilmPicture.ground).scaledBy(x: k, y: k).translatedBy(x: -x, y: -FilmPicture.ground) }
                if case .wake(let id, _) = part, id == m.id { t.moved = pressed(Self.slots[i], t.moved, now) }
                if part == .alone { t.alpha *= min(1, max(0, (play.time(now) - (play.piece.marks["go"] ?? 0)) / 120)) }      // still out of the picture until then
                others.append(t)
            }
            p.things.insert(contentsOf: others, at: p.things.firstIndex { $0.name.hasPrefix("mac") || $0.name == "mah" } ?? 0)
        }
        for (g, since) in ghosts { var g = g; g.alpha *= max(0, 1 - (now - since) / 220); p.things.insert(g, at: 0) }
        return p
    }
    /// His leap in the film goes to the third Mac. Here it goes to the one that has answered, from where he is, to its height.
    private func waking(_ p: FilmPicture, _ id: String, _ from: String?, _ now: Double) -> FilmPicture {
        var p = p; guard var m = p.mah, let g = p["target"].map({ MahPose($0.values) }), let row = FilmPiece.named("alone").picture(at: 1e6)["mac.0"], let i = macs.firstIndex(where: { $0.id == id }) else { return p }
        func spot(_ i: Int) -> (Double, Double) { (Self.slots[i] + (slides[macs[i].id]?(now) ?? 0), macs[i].shape.height * macs[i].shape.size) }
        let a = from.flatMap { f in macs.firstIndex { $0.id == f } }.map(spot) ?? (Self.home, 0), b = spot(i), out = g[.x] / 100, back = g[.y] / 100
        if back <= 0 { m[.x] += a.0 + (b.0 - a.0) * out - (Self.home + (-318 - Self.home) * out); m[.y] += 112 * out - (a.1 + (b.1 - a.1) * out) }
        else { m[.x] += (b.0 + 318) * (1 - back); m[.y] += (112 - b.1) * (1 - back) }
        p.mah = m; p["target"] = nil; p.things.insert(row, at: 0); p.camera = Self.near(macs.count); return p
    }
    private func pressed(_ x: Double, _ m: CGAffineTransform, _ now: Double) -> CGAffineTransform {
        guard let g = play.piece.picture(at: play.time(now))["target"].map({ MahPose($0.values) }) else { return m }; let y = FilmPicture.ground
        return m.translatedBy(x: x, y: y).rotated(by: g[.turn] * .pi / 180).scaledBy(x: g[.wide], y: g[.high]).translatedBy(x: -x, y: -y)
    }
    /// What is seen now is taken over into the new piece: places and speeds, so nothing jumps and nothing stops dead.
    private mutating func carry(_ old: FilmActor, _ now: Double) {
        let step = 8.0, a0 = old.picture(now - step), a = old.picture(now), b = plain(now), b1 = plain(now + step), rate = 1000 / step; var k = Blend(since: now)
        func parts(_ c: Camera) -> [Double] { [c.size, c.x, c.y] }
        let speed = parts(a.camera - a0.camera), goes = parts(b1.camera - b.camera); k.camera = parts(a.camera - b.camera); k.cameraSpeed = (0..<3).map { (speed[$0] - goes[$0]) * rate }
        for t in b.things {
            guard let o = a.things.first(where: { $0.name == t.name }) else { k.new.insert(t.name); continue }
            guard o.isLike(t) else { if let x = o.stands, let y = t.stands { if abs(x - y) > 0.01 { k.moves[t.name] = x - y } } else { k.under.append(o) }; continue }
            let o0 = a0.things.first { $0.isLike(o) }?.values ?? o.values, t1 = b1.things.first { $0.isLike(t) }?.values ?? t.values
            let off = Blend.Off(place: zip(o.values, t.values).map(-), speed: o.values.indices.map { ((o.values[$0] - o0[$0]) - (t1[$0] - t.values[$0])) * rate })
            if off.place.contains(where: { abs($0) > 1e-6 }) || off.speed.contains(where: { abs($0) > 1e-3 }) { k.off[t.name] = off }
            if t.name == "mah" { let d = hypot(off.place[0], off.place[1]) * b.camera.size; if d > 34 { k.hop = (off, min(470, 290 + 0.35 * d), min(70, 14 + 0.1 * d)) } }
        }
        k.gone += a.things.filter { t in !b.things.contains { $0.name == t.name } }
        if b["drive"] != nil, a["drive"] == nil, a.things.contains(where: { $0.name.hasPrefix("small.0") }) { k.grows = true; k.new.remove("drive"); k.gone.removeAll { $0.name.hasPrefix("small.0") } }
        let isSame = k.off.isEmpty && k.moves.isEmpty && k.gone.isEmpty && k.under.isEmpty && k.new.isEmpty && k.camera.allSatisfy { abs($0) < 0.02 } && k.cameraSpeed.allSatisfy { abs($0) < 0.5 }
        blend = isSame ? nil : k
    }
}
extension FilmPicture.Camera { static let none = FilmPicture.Camera(size: 0, x: 0, y: 0) }
