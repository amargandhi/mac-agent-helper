import SwiftUI
import HelperCore

/// Made-up data for the chart pictures. Never used by the running app.
@MainActor enum ChartSamples {
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 14, minute: 12))!
    static func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))! }
    static func noise(_ h: Double, _ k: Double) -> Double { 0.5 + 0.28 * sin(h * k) + 0.22 * sin(h * k * 2.7 + 1) }
    static func line(_ from: Double, _ step: Double, _ f: (Double) -> Double?) -> [SeriesPoint] { stride(from: from, through: 0, by: -step).map { .init(at: ago($0), value: f($0)) } }

    // MARK: Usage at the edges of a day

    static let usageClocks = [at(28, 0, 2), at(28, 1, 30), at(28, 12), at(28, 23, 58)]
    static let usageRanges: [UsageRange] = [.today, .days7, .days30, .days90]

    /// Use the helper's actual hour and day boundaries. Include work in the first two minutes.
    static func usage(_ range: UsageRange, at now: Date) throws -> UsageReport {
        let zone = TimeZone.current.identifier, q = UsageQuery(range, by: .project, zone: zone)
        let period = try UsagePeriod(q, now: now)
        var total = UsageFigures(), prior = UsageFigures()
        var comparison = UsageLine(id: "", bars: period.bars.count)
        let providers: [Provider] = [.claude, .codex]
        var lines = providers.map { UsageLine(id: $0.rawValue, bars: period.bars.count) }
        var sums = providers.map { _ in UsageFigures() }
        func figures(_ n: Int) -> UsageFigures {
            .init(tokens: .init(newInput: n, cacheRead: 4 * n, output: n), cost: .init(usd: Double(n) * 0.00001, priced: 6 * n))
        }
        let bars = period.bars.enumerated().map { i, slot in
            var sum = UsageFigures()
            let parts = providers.indices.map { j in
                let f = figures(1000 + (i * 7919 + j * 1381) % 5000)
                lines[j].add(f, at: i); sums[j] += f; sum += f
                return UsageBar.Part(provider: providers[j], figures: f)
            }
            let old = figures(2500 + (i * 997) % 4000)
            comparison.add(old, at: i); prior += old; total += sum
            return UsageBar(from: slot.start, to: slot.end, figures: sum, parts: parts)
        }
        let rows = providers.indices.map { i in
            UsageRow(id: lines[i].id, title: ["Amber", "Jade"][i], provider: providers[i], figures: sums[i],
                     share: Double(sums[i].tokens.total) / Double(max(1, total.tokens.total)))
        }
        var previous = period.before.map { UsagePrevious(from: $0.start, to: $0.end, figures: prior) }
        previous?.line = comparison
        var report = UsageReport(query: q, from: period.from, to: period.to, zone: zone, hourly: period.hourly,
                                 total: total, previous: previous, bars: bars, rows: rows)
        report.lines = lines
        return report
    }

    // MARK: Allowances
    /// What the helper would say of a made-up pace: percent an hour, low to high.
    static func paced(_ a: Allowance, _ r: ClosedRange<Double>?, _ basis: LimitPace.Basis) -> Allowance {
        var a = a; let mid = r.map { ($0.lowerBound + $0.upperBound) / 2 }, gone = { (v: Double) in max(0, a.left - v * a.hours) }
        var p = LimitPace(windowID: a.kind == .week ? "week" : "5h", code: a.left < 0.5 ? .usedUp : r == nil ? .settling : mid == 0 ? .idle : gone(mid!) >= 1 ? .willNotUse : .willUse, at: now)
        p.basis = basis; p.usedNow = a.used; p.left = a.left; p.resetsAt = a.resets; p.needed = a.left / a.hours; p.pace = mid; p.paceLow = r?.lowerBound; p.paceHigh = r?.upperBound
        p.leftAtReset = mid.map(gone); p.leftLow = r.map { gone($0.upperBound) }; p.leftHigh = r.map { gone($0.lowerBound) }
        if let mid, mid > 0, a.left / mid < a.hours { p.allUsedAt = now.addingTimeInterval(a.left / mid * 3600) }
        a.pace = p; return a
    }
    static func five(_ account: String, _ hue: Hue, _ p: Provider, used: Double, left hours: Double, live: ClosedRange<Double>? = nil) -> Allowance {
        let gone = 5 - hours; return paced(Allowance(account: account, hue: hue, provider: p, kind: .fiveHour, from: ago(gone), resets: ago(-hours), now: now, points: line(gone, 0.1) { h in min(100, (used * pow(1 - h / max(gone, 0.1), 1.2)).rounded()) } + [.init(at: now, value: used)]), live, .live)
    }
    static func week(_ account: String, _ hue: Hue, _ p: Provider, used: Double, resets: Date, usual: ClosedRange<Double>? = nil, fits: Allowance.Fits = .yes(need: 6, fit: 14), fullAt: Double? = nil) -> Allowance {
        let gone = 168 - resets.timeIntervalSince(now) / 3600
        return paced(Allowance(account: account, hue: hue, provider: p, kind: .week, from: resets.addingTimeInterval(-7 * 86400), resets: resets, now: now, points: line(gone, 1) { h in
            let x = 1 - h / gone, night = 0.02 * sin(h / 24 * 2 * .pi); return min(100, (fullAt.map { 100 * min(1, x / $0) } ?? used * min(1, max(0, x + night * x * (1 - x) * 4))).rounded()) } + [.init(at: now, value: used)], fits: fits), usual, .usual)
    }
    static func allowance(_ k: String) -> Allowance {
        switch k {
        case "early": var a = five("Team A", .claude, .claude, used: 68, left: 2.4, live: 27.8...42.7); a.agents = 4; a.other = .init(account: "Studio", left: 64, resets: at(28, 7)); return a
        case "last": var a = five("Team A", .claude, .claude, used: 90, left: 1, live: 3.2...4.8); a.agents = 2; a.macsHaveRoom = true; return a
        case "lost": return week("Studio", .init(family: .claude, step: 1), .claude, used: 36, resets: at(28, 23), usual: 0.5...0.9, fits: .tight(need: 6, fit: 7))
        case "late": return week("Studio", .init(family: .claude, step: 1), .claude, used: 40, resets: at(27, 23), usual: 1...2, fits: .no(lost: 38))
        case "track": return week("Codex", .codex, .codex, used: 57, resets: at(30, 9, 52), usual: 0.58...0.7)
        case "plenty": return week("Research", .google, .antigravity, used: 12, resets: ago(-150), usual: 0.52...0.68, fits: .free)
        case "used": var a = five("Team A", .claude, .claude, used: 100, left: 2.4); a.points = line(2.6, 0.05) { h in min(100, (100 * pow((2.6 - h) / 1.7, 1.1)).rounded()) }; a.other = .init(account: "Studio", left: 64, resets: at(28, 7)); return a
        case "few": var a = five("Team A", .claude, .claude, used: 8, left: 4.8); a.points = [.init(at: ago(0.15), value: 3), .init(at: ago(0.05), value: 8)]; return a
        case "old": var a = week("Team C", .init(family: .claude, step: 2), .claude, used: 71, resets: at(29, 18)); a.points = a.points.map { .init(at: $0.at, value: $0.at > at(26, 22, 40) ? nil : $0.value) }; return a
        case "gap": var a = five("Team A", .claude, .claude, used: 56, left: 2.4, live: 15...20); a.hold = 1200; a.points = a.points.filter { !($0.at > ago(1.9) && $0.at < ago(0.9)) }; return a
        case "codex-early": return week("Codex", .codex, .codex, used: 74, resets: at(31, 9, 52), usual: 0.5...0.75, fits: .free)
        default: var a = five("Team A", .claude, .claude, used: 0, left: 5); a.points = []; return a }
    }
    // MARK: One Mac
    static func busy(_ h: Double) -> Double { h < 2.4 ? 1 : h > 5 && h < 6 ? 0.85 : h > 14 && h < 17 ? 0.9 : h > 19 ? 0.3 : 0.12 }
    static func mac(_ k: String) -> MacDay {
        let hours = k == "month" ? 720.0 : 24.0, step = hours > 100 ? 1.0 : 0.05, calm = k == "calm"
        var d = MacDay(mac: "Pro", from: ago(hours), to: now, other: "mini")
        let gap: (Double) -> Bool = { k == "gap" ? $0 > 3 && $0 < 9 : $0.truncatingRemainder(dividingBy: 240) > 8.5 && $0.truncatingRemainder(dividingBy: 240) < 10.2 }
        func b(_ h: Double) -> Double { calm ? 0.1 : busy(h == 24 ? 23.9 : h.truncatingRemainder(dividingBy: 24)) }
        func mem(_ h: Double) -> Double { min(98, 40 + b(h) * 50 + 8 * noise(h, 3)) }
        func cpu(_ h: Double) -> Double { min(100, b(h) * 72 + 30 * noise(h, 7)) }
        func swap(_ h: Double) -> Double { max(0, b(h) * 60 * noise(h, 1.3) - 22) }
        d.measures = [.init(id: "memory", points: line(hours, step) { gap($0) ? nil : mem($0) }, tight: 85, full: 94), .init(id: "swap", points: line(hours, step) { gap($0) ? nil : swap($0) }, tight: 20, full: 100, kind: .rate), .init(id: "processor", points: line(hours, step) { gap($0) ? nil : cpu($0) }, tight: 85, full: .infinity)]
        d.room = line(hours, step) { h in gap(h) ? nil : mem(h) >= 94 ? 2 : mem(h) >= 85 || cpu(h) >= 85 || swap(h) >= 20 ? 1 : 0 }
        d.agents = line(hours, step) { h in gap(h) ? nil : calm ? (noise(h, 0.4) > 0.5 ? 1 : 0) : (b(h) * 5.4 * (0.6 + 0.4 * noise(h, 0.9))).rounded(.down) }
        if k == "none" { d.room = []; d.measures = []; d.agents = [] }
        return d
    }
    static func drive(_ k: String) -> DriveSpace {
        var d = DriveSpace(drive: "Macintosh HD", keep: 15, from: ago(168), now: now, hold: 4000)
        if k == "below" { d.points = line(168, 1) { h in h * 0.16 - 3.4 + 2 * noise(h, 0.2) } } else { d.ahead = 1.2 * 86400; d.points = line(168, 1) { h in 6 + h * 0.17 + 4 * noise(h, 0.13) }; d.falls = 6.9 / (17 * 3600) }
        return d
    }
    static func colours(_ k: String) -> ColourChoices {
        var c = ColourChoices(products: ["claude", "codex", "antigravity", "grok", "gemini", "qwen"].compactMap { Brand[$0] }, accounts: [.init(id: "a", name: "Team A", provider: .claude, step: 0, own: nil), .init(id: "b", name: "Studio", provider: .claude, step: 1, own: nil), .init(id: "c", name: "Research", provider: .antigravity, step: 0, own: nil)])
        if k == "own" { c.picked = ["codex": 0x14235C]; c.accounts[2].own = 0x3E8E3A }; return c
    }
}
