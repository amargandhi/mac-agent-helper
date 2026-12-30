import Foundation
import HelperCore

/// Made up: invented projects, sentences and chats, and round figures. For previews, pictures and tests only, never for the running app.
@MainActor enum LookSamples {
    static let now = ChartSamples.now, zone = TimeZone.current.identifier, old = "claude-opus-5-4", new = "claude-opus-5-5"
    private static func day(_ back: Int, _ hour: Int = 0) -> Date { let c = Calendar.current; return c.date(byAdding: DateComponents(day: -back, hour: hour), to: c.startOfDay(for: now))! }
    private static func ids(_ n: Int, _ s: String) -> [String] { (1...n).map { "pro/made-up-\(s)-\($0)" } }

    // MARK: Two models
    static var models: LookAnswer {
        var m = pair(old: 60, new: 40)
        func row(_ k: LookMeasure.Kind, _ n: (Int, Int), _ a: (Double, Double?, Double?), _ b: (Double, Double?, Double?), _ s: LookMeasure.Sure) -> LookMeasure { .init(k, old: .init(known: n.0, value: a.0, low: a.1, high: a.2), new: .init(known: n.1, value: b.0, low: b.1, high: b.2), sure: s) }
        m.measures = [row(.tokens, (57, 38), (2_000_000, 1_100_000, 3_600_000), (3_000_000, 1_800_000, 5_000_000), .higher), row(.cost, (57, 38), (1.8, 0.9, 3.4), (1.9, 1, 3.3), .unclear), row(.active, (57, 38), (1800, 900, 3300), (1200, 600, 2100), .lower), row(.prompts, (57, 38), (6, 3, 10), (4, 2, 8), .unclear),
                      row(.toolsFailed, (57, 38), (0.05, 0.02, 0.09), (0.04, 0.02, 0.08), .unclear), row(.stoppedByError, (57, 38), (9.0 / 57, nil, nil), (6.0 / 38, nil, nil), .unclear), row(.triedAgain, (57, 38), (20.0 / 57, nil, nil), (3.0 / 38, nil, nil), .lower),
                      row(.reportedDone, (8, 5), (0.75, nil, nil), (0.8, nil, nil), .few)]
        m.leftOut = 10; m.limitStops = 5; return answer(m)
    }
    /// The new one is only days old here.
    static var few: LookAnswer {
        var m = pair(old: 60, new: 4, since: 3)
        m.measures = LookMeasure.Kind.allCases.map { k in let share = LookMeasures.shares.contains(k) || k == .toolsFailed; return .init(k, old: .init(known: 50, value: share ? 0.4 : 40), new: .init(known: 4, value: share ? 0.5 : 30), sure: .few) }
        m.alsoChanged = ["claude.version", "tool.com.microsoft.VSCode"]; m.new.efforts = ["medium": 4]; return answer(m)
    }
    /// Only one model has been used so far.
    static var one: LookAnswer { answer(nil) }
    private static func pair(old a: Int, new b: Int, since: Int = 26) -> LookModels {
        var m = LookModels(old: .init(model: old, from: day(since + 30), to: day(since), chats: a, efforts: ["high": a], runs: ids(12, "old")), new: .init(model: new, from: day(since, 9), to: now, chats: b, efforts: ["high": b], runs: ids(min(12, b), "new")))
        m.projects = ["Weather", "Recipes", "Garden"]
        m.choices = [.init(id: new, provider: .claude, first: day(since, 9), chats: b), .init(id: old, provider: .claude, first: day(80), chats: a), .init(id: "gpt-5.5", provider: .codex, first: day(70), chats: 30), .init(id: "claude-haiku-4-5", provider: .claude, first: day(85), chats: 20)]
        return m
    }
    private static func answer(_ m: LookModels?) -> LookAnswer { var a = LookAnswer(.model, from: day(29), to: now, zone: zone); a.models = m; a.chats = (m?.old.chats ?? 0) + (m?.new.chats ?? 0); return a }

    /// 90 days by model. The new one comes in 26 days ago and the old one goes slowly.
    static var usage: UsageReport { report(since: 26) }
    static var usageFew: UsageReport { report(since: 3) }
    static var usageOne: UsageReport { report(since: nil) }
    private static func report(since: Int?) -> UsageReport {
        let all: [(String, Provider)] = since == nil ? [(old, .claude)] : [(new, .claude), (old, .claude), ("gpt-5.5", .codex), ("claude-haiku-4-5", .claude)], n = 90
        var lines = all.map { UsageLine(id: $0.0, bars: n) }, bars: [UsageBar] = []
        for i in 0..<n {
            let back = n - 1 - i, wave = 1 + 0.45 * sin(Double(i) * 0.9) + 0.3 * sin(Double(i) * 0.23), rest = Calendar.current.isDateInWeekend(day(back)) ? 0.35 : 1, here = since.map { back <= $0 } ?? false
            let share = since.map { min(1, max(0, Double($0 - back) / 12)) } ?? 0
            var f = UsageFigures()
            for (k, m) in all.enumerated() {
                let v: Double = switch m.0 { case new: here ? 5 + 13 * share : 0; case old: i < 8 ? 0 : 16 * (1 - 0.85 * share); case "gpt-5.5": i < 20 ? 0 : 4; default: 1.5 }
                let t = Int(v * wave * rest * 1_000_000), x = UsageFigures(tokens: .init(newInput: t / 10, cacheRead: t - t / 10)); lines[k].add(x, at: i); f += x
            }
            bars.append(.init(from: day(back), to: day(back - 1), figures: f))
        }
        var total = UsageFigures(); for b in bars { total += b.figures }
        let rows = zip(all, lines).map { m, l in let t = l.new.reduce(0, +), c = l.cached.reduce(0, +); return UsageRow(id: m.0, title: m.0, provider: m.1, figures: .init(tokens: .init(newInput: t, cacheRead: c)), share: Double(t + c) / Double(max(1, total.tokens.total))) }
        var q = UsageQuery(.days90, by: .model, compare: false); q.lines = true
        var r = UsageReport(query: q, from: day(89), to: now, zone: zone, hourly: false, total: total, bars: bars, rows: rows); r.lines = lines; return r
    }

    // MARK: Said again and again
    static var again: LookAnswer {
        var a = LookAnswer(.again, from: day(29), to: now, zone: zone); a.prompts = 400; a.notLooked = [.init(id: "mini", title: "mini", why: ""), .init(id: "air", title: "Air", why: "")]
        func say(_ id: String, _ words: String, _ days: [Int], _ projects: [String]) -> LookRepeat {
            let at = days.sorted(by: >).enumerated().map { day($0.element, 10 + $0.offset % 6) }, n = Set(days).count
            return .init(id: id, words: words, times: at.count, chats: at.count, days: n, first: at[0], last: at[at.count - 1], at: at, projects: projects, runs: ids(min(12, at.count), id))
        }
        a.repeats = [say("a", "Run the tests again before you say it is finished", [28, 26, 26, 23, 19, 19, 19, 15, 12, 8, 8, 5, 2, 1], ["Weather", "Recipes", "Garden"]), say("b", "Use the metric units in the forecast", [21, 20, 14, 13, 13, 6, 0], ["Weather"]),
                     say("c", "Keep the pictures smaller than one megabyte", [17, 16, 9, 9, 3], ["Recipes"]), say("d", "Do not change the plant list by hand", [24, 11, 4], ["Garden"])]
        return a
    }
    /// Looked through, and nothing came again.
    static var againNone: LookAnswer { var a = again; a.repeats = []; return a }

    // MARK: Done before?
    static let beforeWords = "rain radar map"
    static var before: PastAnswer {
        func chat(_ n: Int, _ mac: String, _ title: String, _ text: String, _ project: String, _ tool: String, back: Int, matched: Int, stop: RunStop = .finished, claim: String? = "done") -> PastChat {
            var c = PastChat(mac: mac, run: "made-up-before-\(n)", title: title, snippet: text, tool: tool, matched: matched, asked: 3); c.macTitle = mac == "pro" ? "Pro" : "mini"; c.project = project; c.at = day(back, 9); c.ended = day(back, 11); c.stop = stop; c.claim = claim; return c
        }
        var gone = chat(4, "pro", "First sketch of the map", "A plain map with one colour for rain. The radar can come later.", "Weather", "claude", back: 80, matched: 3, claim: nil); gone.gone = true; gone.saved = "made-up-copy"
        var a = PastAnswer(chats: [chat(1, "pro", "Rain radar on the map", "The rain radar now moves over the map in steps of ten minutes, and the map stays still under it.", "Weather", "claude", back: 12, matched: 3),
                                   chat(2, "mini", "Radar pictures load too slowly", "Each radar picture is asked for twice. The map waits for both of them.", "Weather", "codex", back: 20, matched: 2, stop: .error, claim: "failed"),
                                   chat(3, "mini", "A map of the vegetable beds", "Draw the beds on a map, with those that need rain in blue.", "Garden", "claude", back: 41, matched: 2), gone], notSearched: [.init(id: "air", title: "Air", why: "")])
        a.stillReading = ["mini"]; return a
    }
    /// Nothing found, while one Mac did not answer: that is not "never done".
    static var beforeNone: PastAnswer { .init(chats: [], notSearched: [.init(id: "air", title: "Air", why: "")]) }
}
