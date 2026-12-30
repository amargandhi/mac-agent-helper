import Foundation
import HelperCore

/// Made-up use for pictures and tests of the graph above the list. Never used by the running app.
enum PreviewUse {
    enum Kind { case whole, short, none, late }
    static func report(_ c: PanelChart, _ now: Date, _ kind: Kind = .whole) -> UsageReport {
        let q = c.query(zone: TimeZone.current.identifier)!, period = try! UsagePeriod(q, now: now), n = period.bars.count, macs: [(String, Double)] = c.macs == .this ? [("pro", 0.55)] : [("pro", 0.55), ("mini", 0.3), ("air", 0.15)]
        let share = macs.reduce(0) { $0 + $1.1 }, isDay = c.period == .today
        /// Working hours and weekdays use more; nothing is random, so every picture is the same.
        func work(_ i: Int, _ seed: Int) -> Double {
            if kind == .none { return 0 }; let d = period.bars[i].start, k = Calendar.current.component(isDay ? .hour : .weekday, from: d)
            if kind == .short { return i >= n - 1 ? 1 : 0 }
            let base = isDay ? (k < 7 ? 0.02 : k < 10 ? 0.6 : k < 19 ? 1 : 0.4) : (k == 1 || k == 7 ? 0.25 : 1); return base * (0.55 + 0.45 * abs(sin(Double(i * 5 + seed * 3 + 1))))
        }
        let split: [(id: String, title: String, provider: Provider, weight: Double)] = switch c.by {
        case .total, .provider: [("claude", "Claude", .claude, 9), ("codex", "Codex", .codex, 5.2), ("antigravity", "Antigravity", .antigravity, 0.9)]
        case .account: [("claude/a", "Studio", .claude, 6), ("claude/b", "Longname", .claude, 4), ("codex/a", "Sam Taylor", .codex, 3), ("codex/b", "Team", .codex, 1.4), ("claude/c", "Taylor", .claude, 0.7)]
        case .model: [("model-a", "Model A", .claude, 8), ("model-b", "Model B", .codex, 5)]
        case .mac: macs.map { ($0.0, $0.0.capitalized, Provider.codex, $0.1 * 12) }
        case .project: [("p1", "Film Cutter", .claude, 6), ("p2", "Agent Helper", .codex, 4.6), ("p3", "Website", .claude, 2.2), ("p4", "Renders", .codex, 1.2), ("p5", "Trailer", .claude, 0.8)]
        }
        func figures(_ t: Double) -> UsageFigures { let all = Int(t), new = all / 9; return .init(tokens: .init(newInput: new, cacheRead: all - new), cost: .init(usd: t / 1e6 * 0.71, priced: all), requests: max(0, all / 60_000)) }
        func used(_ i: Int, _ k: Int) -> Double { work(i, k) * split[k].weight * share * (isDay ? 9e5 : 6e6) }
        var lines = split.map { UsageLine(id: $0.id, bars: n) }, bars: [UsageBar] = []
        for i in 0..<n {
            let mine = split.indices.map { figures(used(i, $0)) }; for k in split.indices { lines[k].add(mine[k], at: i) }
            var all = UsageFigures(); for f in mine { all += f }; bars.append(.init(from: period.bars[i].start, to: period.bars[i].end, figures: all))
        }
        var total = UsageFigures(); for b in bars { total += b.figures }
        let rows = split.indices.map { k -> UsageRow in var f = UsageFigures(); for i in 0..<n { f += figures(used(i, k)) }; return .init(id: split[k].id, title: split[k].title, provider: split[k].provider, figures: f, share: total.tokens.total > 0 ? Double(f.tokens.total) / Double(total.tokens.total) : 0) }
        var r = UsageReport(query: q, from: period.from, to: period.to, zone: TimeZone.current.identifier, hourly: period.hourly, total: total, bars: bars, rows: c.by == .total ? [] : rows,
                            coverage: .init(macs.map { m in let isLate = kind == .late && m.0 == "air"; return .init(id: m.0, title: m.0 == "mini" ? "mini" : m.0.capitalized, complete: true, to: isLate ? now.addingTimeInterval(-9 * 3600) : now, state: isLate ? .lastKnown : .live) }))
        r.lines = c.by == .total ? nil : lines
        if let b = period.before, kind != .none { var l = UsageLine(id: "", bars: n), f = UsageFigures(); for i in 0..<n { let x = figures(split.indices.reduce(0) { $0 + used((i + 2) % n, $1) } * 0.8); l.add(x, at: i); f += x }; var p = UsagePrevious(from: b.start, to: b.end, figures: f); p.line = l; r.previous = p }
        return r
    }
}
