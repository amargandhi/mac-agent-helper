import CoreGraphics
import Foundation

/// The agents of one chat over its time. Each leaves the one that started it at the moment it began and ends where it ended. How thick it is says how many tokens it used.
struct ArtTree {
    struct Lane { var node: Int, y = 0.0, colour: CGColor }
    static let most = 90
    let branches: [ReplayCard.Branch], span: Double, main: Int, lanes: [Lane], left: Int, trunk: Int

    init(_ card: ReplayCard) {
        let b = card.branches; branches = b; span = max(card.duration, b.map(\.end).max() ?? 0, 1e-9); let main = b.firstIndex { $0.parent == nil } ?? 0; self.main = main
        // Of very many, those with the most tokens, and all that lead to them.
        var shown = Set(b.indices)
        if b.count > Self.most { shown = [main]; for i in b.indices.sorted(by: { (b[$0].tokens ?? -1, -$0) > (b[$1].tokens ?? -1, -$1) }) where shown.count < Self.most { var up: [Int] = [i]; while let p = b[up.last!].parent, !shown.contains(p) { up.append(p) }; if shown.count + up.count <= Self.most + 6 { shown.formUnion(up) } } }
        left = b.count - shown.count
        // One that nobody is known to have started stands beside the first one, without a stem.
        var under: [Int: [Int]] = [:]; for i in shown.sorted(by: { (b[$0].start, $0) < (b[$1].start, $1) }) where i != main { under[b[i].parent ?? main, default: []].append(i) }
        let first = under[main] ?? []; var colours: [Int: CGColor] = [main: ArtInk.main]
        for (k, i) in first.enumerated() { colours[i] = first.count > ArtInk.agents.count ? ArtInk.helpers : ArtInk.agents[k] }
        /// From the inside out: the latest is nearest, so no stem has to cross an agent that is at work.
        func outward(_ i: Int) -> [Int] { [i] + (under[i] ?? []).reversed().flatMap { c -> [Int] in colours[c] = colours[c] ?? colours[i]; return outward(c) } }
        var up: [[Int]] = [], down: [[Int]] = []
        for i in first { let o = outward(i); if up.joined().count <= down.joined().count { up.append(o) } else { down.append(o) } }
        let over = Array(up.reversed().joined().reversed()), below = Array(down.reversed().joined()); trunk = over.count
        lanes = (over + [main] + below).map { Lane(node: $0, colour: colours[$0] ?? ArtInk.helpers) }.enumerated().map { k, l in var l = l; l.y = Double(k); return l }
    }

    func draw(_ pen: ArtPen, _ beat: ArtBeat) -> Double {
        let n = Double(lanes.count), tall = ArtPage.floor - ArtPage.top, even = n > 1 ? min(58, tall / (n - 1)) : 0
        let most = Double(branches.compactMap(\.tokens).max() ?? 0), widest = n > 1 ? min(20, max(5, even * 1.3)) : 20
        // More room beside the first one where the others lie close.
        let extra = max(0, widest / 2 + 7 - even * 0.7), space = n > 1 ? min(58, (tall - 2 * extra) / (n - 1)) : 0, full = n > 1 ? min(20, space * 0.6) : 20, thin = min(4, full), begin = (ArtPage.top + ArtPage.floor) / 2 - 4 - (space * (n - 1) + 2 * extra) / 2
        let words = lanes.map { l in branches[l.node].tokens.map { ArtText(ArtWords.tokens($0), 24, .semibold, ArtInk.ink) } }
        let left = ArtPage.left + 10, right = ArtPage.right - (words.compactMap { $0?.width }.max() ?? 0) - 26, wide = right - left
        func x(_ s: Double) -> Double { left + s / span * wide }
        func thick(_ i: Int) -> Double { guard let t = branches[i].tokens, most > 0 else { return min(8, full) }; let w = thin + (widest - thin) * (Double(t) / most).squareRoot(); return i == main ? w : min(w, full) }
        var place: [Int: Double] = [:]; for l in lanes { place[l.node] = begin + space * l.y + (l.y == Double(trunk) ? extra : l.y > Double(trunk) ? 2 * extra : 0) }
        let head = x(beat.reveal * span)

        pen.box(left, ArtPage.floor + 14, wide, 1.5, ArtInk.rule)
        ArtText("0 min", 24, .regular, ArtInk.quiet).draw(pen, x: left, y: ArtPage.axis + 4); let end = ArtText(ArtWords.span(span), 24, .regular, ArtInk.quiet); end.draw(pen, x: right - end.width, y: ArtPage.axis + 4)
        if self.left > 0 { let t = ArtText("and \(ArtWords.whole(self.left)) more", 24, .regular, ArtInk.quiet); t.draw(pen, x: (left + right - t.width) / 2, y: ArtPage.axis + 4) }

        func bend(_ i: Int) -> Double { let b = branches[i]; guard let q = b.parent, let from = place[q], let y = place[i] else { return 0 }; return max(3, min(26 + abs(y - from) * 0.42, 96, x(b.end) - x(b.start))) }
        /// How high one runs at a place across. It leaves the one that started it with a soft bend, measured from where that one runs itself, so the two never cross.
        func level(_ i: Int, _ at: Double) -> Double {
            let b = branches[i], y = place[i] ?? 0; guard let q = b.parent, let from = place[q] else { return y }; let p = (at - x(b.start)) / bend(i)
            return level(q, at) + (y - from) * (p >= 1 ? 1 : p <= 0 ? 0 : soft(p))
        }
        /// Where its own bend, and those of all that lead to it, are over.
        func settled(_ i: Int) -> Double { var end = 0.0, up: Int? = i; while let k = up { end = max(end, x(branches[k].start) + bend(k)); up = branches[k].parent }; return end }
        /// Never later than it ended.
        func path(_ i: Int) -> CGPath {
            let b = branches[i], a = x(b.start), e = max(x(b.end), a + (b.parent == nil ? 0.01 : 3)), p = CGMutablePath(), stem = min(e, settled(i)), n = max(1, Int(((stem - a) / 1.5).rounded(.up)))
            p.addLines(between: (0...n).map { let q = a + (stem - a) * Double($0) / Double(n); return CGPoint(x: q, y: level(i, q)) } + [CGPoint(x: e, y: level(i, e))]); return p
        }
        // The first one lies on top, so every stem comes out from under it.
        let order = lanes.map { ($0, depth($0.node), path($0.node)) }.sorted { $0.1 > $1.1 }
        /// One that is thicker than the one that started it begins as thin as that one, and is as thick as it should be where its bend ends.
        func stroke(_ i: Int, _ p: CGPath, _ colour: CGColor, _ part: Double) {
            let w = thick(i), b = branches[i]; guard let q = b.parent, place[q] != nil, thick(q) < w else { return pen.line(p, colour, w * part) }
            let from = thick(q), a = x(b.start), own = bend(i), e = max(x(b.end), a + 3), stem = min(e, settled(i)) - a, n = max(2, Int(stem)); var last = CGPoint(x: a, y: level(i, a))
            for k in 1...n { let t = Double(k) / Double(n), at = a + stem * t, to = CGPoint(x: at, y: level(i, at)), bit = CGMutablePath(); bit.move(to: last); bit.addLine(to: to); pen.line(bit, colour, (from + (w - from) * ArtBeat.smooth((at - a) / own)) * part); last = to }
            if e > a + stem { let rest = CGMutablePath(); rest.move(to: last); rest.addLine(to: CGPoint(x: e, y: level(i, e))); pen.line(rest, colour, w * part) }
        }
        func marks(isTrace: Bool) { for (l, _, p) in order { stroke(l.node, p, isTrace ? ArtInk.trace : l.colour, 1); if branches[l.node].tokens == nil { stroke(l.node, p, ArtInk.ground, 0.5) } } }
        if beat.reveal < 1 { pen.only(from: head, to: Double(ReplayArt.width)) { marks(isTrace: true) } }
        pen.only(from: 0, to: beat.reveal < 1 ? head : Double(ReplayArt.width)) { marks(isTrace: false) }

        // One that ended as soon as it began is a point.
        for l in lanes where x(branches[l.node].end) - x(branches[l.node].start) < 8 && lanes.count <= 14 && beat.since(branches[l.node].end / span) >= 0 { pen.dot(CGPoint(x: x(branches[l.node].end), y: place[l.node] ?? 0), thick(l.node) / 2 + 3, l.colour, ring: 0) }

        // Their figures, where there is room for them. The largest choose first, and of many only those have one.
        var taken: [CGRect] = lanes.map { l in let b = branches[l.node], w = thick(l.node); return CGRect(x: x(b.start), y: (place[l.node] ?? 0) - w / 2, width: x(b.end) - x(b.start), height: w) }
        for l in lanes { let b = branches[l.node]; if let q = b.parent, let y = place[l.node] { let from = level(q, x(b.start)); taken.append(CGRect(x: x(b.start), y: min(y, from), width: bend(l.node), height: abs(y - from))) } }
        for (rank, k) in lanes.indices.sorted(by: { (branches[lanes[$0].node].tokens ?? 0) > (branches[lanes[$1].node].tokens ?? 0) }).enumerated() {
            guard let t = words[k], lanes.count <= 14 || rank < 6 else { continue }; let i = lanes[k].node, y = place[i] ?? 0, at = x(branches[i].end) + thick(i) / 2 + 12, r = CGRect(x: at, y: y - 11, width: t.width, height: 22)
            guard !taken.contains(where: { $0.intersects(r) }) else { continue }; taken.append(r.insetBy(dx: -8, dy: -2))
            let since = beat.since(branches[i].end / span), p = since < 0 ? 0 : ArtBeat.smooth(since / 160)
            ArtText(ArtWords.tokens(branches[i].tokens ?? 0), 24, .semibold, ArtInk.mix(ArtInk.faint, ArtInk.ink, p)).draw(pen, x: at, y: y + 8.5)
        }
        if beat.time != nil, beat.reveal < 1, let y = place[main] { let b = branches[main], at = x(b.end); if head <= at, head >= x(b.start) { pen.dot(CGPoint(x: head, y: y), widest / 2 + 4, ArtInk.ink) } }
        return head
    }
    /// The bend of the app's flow of agents: level at both ends. Worked out once.
    private static let bends: [Double] = (0...256).map { k in
        var lo = 0.0, hi = 1.0; for _ in 0..<30 { let t = (lo + hi) / 2, u = 1 - t; if 3 * u * u * t * 0.55 + 3 * u * t * t * 0.45 + t * t * t < Double(k) / 256 { lo = t } else { hi = t } }; return lo * lo * (3 - 2 * lo)
    }
    private func soft(_ p: Double) -> Double { let q = min(255.999, max(0, p * 256)), i = Int(q); return Self.bends[i] + (Self.bends[i + 1] - Self.bends[i]) * (q - Double(i)) }
    private func depth(_ i: Int) -> Int { var n = 0, i = i; while let p = branches[i].parent { n += 1; i = p }; return n }
}
