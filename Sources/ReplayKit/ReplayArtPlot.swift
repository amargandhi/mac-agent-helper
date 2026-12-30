import CoreGraphics
import Foundation

/// Tokens, money or a limit over time. A reading that is missing leaves a hole, and a reset is a new line.
struct ArtPlot {
    /// Readings without a hole between them, in seconds and in the unit of the graph.
    struct Run { var curve: ArtCurve; var base: ArtCurve?
        var from: Double { curve.x[0] }; var to: Double { curve.x[curve.x.count - 1] }
        func callAsFunction(_ s: Double) -> Double { curve(s) + (base?(s) ?? 0) }
    }
    struct Series { var name: String?; var value: String?; var colour: CGColor; var runs: [Run]; var end: (Double, Double)? { runs.last.map { ($0.to, $0($0.to)) } } }
    let series: [Series], resets: [Double], span: Double, top: Double, ticks: [(Double, String)]

    init(_ card: ReplayCard) throws {
        let s = card.samples, times = s.map(\.seconds); span = max(card.duration, times.last ?? 0, 1e-9)
        /// `cuts`: a new line begins at this sample.
        func runs(cuts: Bool = false, _ f: (ReplayCard.Sample) -> Double?) -> [[(Double, Double)]] {
            var all: [[(Double, Double)]] = [], isOpen = false
            for x in s { if cuts, x.reset { isOpen = false }; guard let v = f(x) else { isOpen = false; continue }; if isOpen { all[all.count - 1].append((x.seconds, v)) } else { all.append([(x.seconds, v)]); isOpen = true } }
            return all
        }
        var most = 0.0, resets: [Double] = []; let word: (Double) -> String
        if card.metric == .usage {
            resets = s.filter(\.reset).map(\.seconds)
            series = [Series(colour: ArtInk.main, runs: runs(cuts: true, \.used).map { Run(curve: ArtCurve($0)) })]
            most = 100; word = { "\(Int($0))%" }
        } else if card.metric == .spend, s.contains(where: { $0.usd != nil }) {
            let r = runs(\.usd); series = [Series(colour: ArtInk.main, runs: r.map { Run(curve: ArtCurve($0)) })]; most = r.joined().map(\.1).max() ?? 0; word = { ArtWords.dollars($0) }
        } else {
            let own = runs { $0.tokens.map(Double.init) }, hasHelpers = s.contains { $0.subagents ?? 0 > 0 }, last = s.last { $0.tokens != nil }?.tokens
            var all = [Series(colour: ArtInk.main, runs: own.map { Run(curve: ArtCurve($0)) })]
            // Named when it is not the whole of the figure above.
            if hasHelpers || card.totalTokens != nil && card.totalTokens != last { all[0].name = "Main agent"; all[0].value = last.map(ArtWords.tokens) }
            if hasHelpers {
                // On top of the first agent's, so both have to be known. Where his never are, they stand on the floor.
                let both = s.map { x in let own = last == nil ? 0 : x.tokens; return ReplayCard.Sample(seconds: x.seconds, tokens: x.subagents == nil ? nil : own, subagents: own == nil ? nil : x.subagents) }
                var parts: [[ReplayCard.Sample]] = [], isOpen = false; for x in both { if x.tokens == nil { isOpen = false } else if isOpen { parts[parts.count - 1].append(x) } else { parts.append([x]); isOpen = true } }
                all.append(Series(name: "Sub-agents", value: s.last { $0.subagents != nil }?.subagents.map(ArtWords.tokens), colour: ArtInk.helpers,
                                  runs: parts.map { p in Run(curve: ArtCurve(p.map { ($0.seconds, Double($0.subagents!)) }), base: ArtCurve(p.map { ($0.seconds, Double($0.tokens!)) })) }))
                most = both.map { Double(($0.tokens ?? 0) + ($0.subagents ?? 0)) }.max() ?? 0
            }
            most = max(most, own.joined().map(\.1).max() ?? 0); series = all; word = { ArtWords.tokens(Int($0)) }
        }
        guard series.contains(where: { !$0.runs.isEmpty }) else { throw ReplayError.noData }
        self.resets = resets; top = card.metric == .usage ? 100 : Self.round(most, isMoney: card.metric == .spend); ticks = [0, top / 2, top].map { ($0, word($0)) }
    }
    /// The next number up that is easy to halve in the head.
    static func round(_ v: Double, isMoney: Bool) -> Double {
        guard v > 0 else { return isMoney ? 1 : 10 }; let e = pow(10, floor(log10(v))); let n = [1, 1.2, 1.6, 2, 3, 4, 5, 6, 8, 10].first { $0 * e >= v * 0.9999 } ?? 10; return isMoney ? max(0.02, n * e) : max(2, n * e)
    }

    /// Returns where the head of the line is.
    func draw(_ pen: ArtPen, _ beat: ArtBeat) -> Double {
        let scale = ticks.map { ArtText($0.1, 24, .regular, ArtInk.quiet) }, names = series.filter { $0.name != nil && $0.value != nil && $0.end != nil }
        let labels = names.map { (ArtText($0.value!, 34, .semibold, ArtInk.ink), ArtText($0.name!, 24, .medium, ArtInk.quiet)) }
        let left = ArtPage.left + (scale.map(\.width).max() ?? 0) + 18, right = ArtPage.right - (labels.map { max($0.0.width, $0.1.width + 20) + 26 }.max() ?? 8), wide = right - left, tall = ArtPage.floor - ArtPage.top
        func x(_ s: Double) -> Double { left + s / span * wide }
        func y(_ v: Double) -> Double { ArtPage.floor - v / top * tall }
        for (t, l) in zip(ticks, scale) { pen.box(left, y(t.0).rounded() - 1, wide, 1.5, ArtInk.rule); l.draw(pen, x: left - 18 - l.width, y: y(t.0) + 8) }
        let begin = ArtText("0 min", 24, .regular, ArtInk.quiet), end = ArtText(ArtWords.span(span), 24, .regular, ArtInk.quiet); begin.draw(pen, x: left, y: ArtPage.axis); end.draw(pen, x: right - end.width, y: ArtPage.axis)

        let head = x(beat.reveal * span)
        func path(_ r: Run, _ f: (Double) -> Double) -> [CGPoint] {
            let a = x(r.from), b = x(r.to), n = max(1, Int(((b - a) / 1.5).rounded(.up))); return (0...n).map { let q = r.from + (r.to - r.from) * Double($0) / Double(n); return CGPoint(x: x(q), y: y(f(q))) }
        }
        func marks(isTrace: Bool) {
            for s in series.reversed() { for r in s.runs where r.to > r.from {
                let up = path(r) { r($0) }, line = CGMutablePath(); line.addLines(between: up)
                let area = CGMutablePath(); area.addLines(between: up + (r.base.map { b in path(r) { b($0) }.reversed() } ?? [CGPoint(x: x(r.to), y: y(0)), CGPoint(x: x(r.from), y: y(0))])); area.closeSubpath()
                if !isTrace { pen.fill(area, ArtInk.pale(s.colour)) }
                pen.line(line, isTrace ? ArtInk.trace : s.colour, isTrace ? 3 : 5)
            } }
        }
        if beat.reveal < 1 { pen.only(from: head, to: Double(ReplayArt.width)) { marks(isTrace: true) } }
        pen.only(from: 0, to: beat.reveal < 1 ? head : Double(ReplayArt.width)) { marks(isTrace: false) }

        // Where the limit began again.
        for (i, s) in resets.enumerated() {
            let since = beat.since(s / span), at = x(s), p = since < 0 ? 0 : ArtBeat.spring(since, 0.4)
            pen.box(at - 1, ArtPage.top - 14, 2, tall + 14, ArtInk.mix(ArtInk.trace, ArtInk.quiet, p))
            if i == resets.count - 1 { let t = ArtText("Limit reset", 24, .medium, ArtInk.mix(ArtInk.quiet, ArtInk.ink, p)); t.draw(pen, x: min(max(left, at - t.width / 2), right - t.width), y: ArtPage.top - 24) }
        }
        for s in series.reversed() {
            for r in s.runs where r.to == r.from && x(r.from) <= head + 0.01 { pen.dot(CGPoint(x: x(r.from), y: y(r(r.from))), 5, s.colour, ring: 3) }
            let now = beat.reveal * span
            if let r = s.runs.last(where: { now >= $0.from && now <= $0.to || $0.to <= now && $0.to == s.end?.0 }) {
                let q = min(now, r.to), at = CGPoint(x: x(q), y: y(r(q)))
                if let d = beat.done, d < 620, r.to == s.end?.0 { let p = 1 - pow(1 - d / 620, 3); pen.ring(at, 12 + 11 * p, s.colour, 5 * (1 - p)) }
                pen.dot(at, 9, s.colour)
            }
        }
        // Beside their ends, and apart from each other.
        let order = names.indices.sorted { y(names[$0].end!.1) < y(names[$1].end!.1) }, need = 76.0
        var places = order.map { min(max(ArtPage.top + 12, y(names[$0].end!.1)), ArtPage.floor - 26) }
        for i in places.indices.dropFirst() { places[i] = max(places[i], places[i - 1] + need) }
        if let last = places.last, last > ArtPage.floor - 26 { places[places.count - 1] = ArtPage.floor - 26; for i in places.indices.dropLast().reversed() { places[i] = min(places[i], places[i + 1] - need) } }
        for (i, n) in order.enumerated() { let l = labels[n], at = right + 26; l.0.draw(pen, x: at, y: places[i] + 6); pen.dot(CGPoint(x: at + 6, y: places[i] + 27), 6, names[n].colour, ring: 0); l.1.draw(pen, x: at + 20, y: places[i] + 35) }
        return head
    }
}
