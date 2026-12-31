import SwiftUI
import HelperCore

/// What the agents did, added up along a day or a week.
struct WorkPicture: Equatable {
    enum Span: String, CaseIterable, Identifiable { case today, week
        var id: String { rawValue }
        var title: String { say(self == .today ? "Dash.range.today" : "Chat.span.week") }
        var query: UsageQuery { UsageQuery(self == .today ? .today : .days7, by: self == .today ? .provider : .hour, compare: true, zone: TimeZone.current.identifier) }
    }
    enum Measure: String { case chats, tokens }
    var span = Span.today, measure = Measure.tokens
    /// nil: not read yet.
    var chats: Int?
    var tokens: Int? { reading.total }
    /// The tokens of the period, and today beside a usual day. Both are worked out here, so the page follows only this value.
    var reading = OverviewTokens(), day = OverviewDay()
    var failed: [Span] = [], isRead = false
    /// An answer that decides what is drawn has not come yet, so the chart keeps its place.
    var isWaiting = false
    var from = Date.distantPast, to = Date.distantPast, lines: [RunningLine] = [], ticks: [RunningChart.Tick] = []
    /// False when the chats of the period are not all on hand, and then only their number is said.
    var canDrawChats = false

    /// An agent at work and the last request of its chat. nil: no chat of it is known. Whoever works now is counted now, once.
    struct Alone { let provider: Provider?; let began: Date; let last: Date? }

    init() {}
    @MainActor init(reads: DashReads, chats: ChatStore.Newest?, agents: [Alone] = [], span picked: Span?, measure: Measure, now: Date) {
        self = Self.one(picked ?? .today, reads, chats, agents, measure, now)
        // A morning with one chat has nothing to draw yet: the week is shown until somebody picks the day.
        if picked == nil, !RunningChart.isEnough(lines) { let w = Self.one(.week, reads, chats, agents, measure, now); if RunningChart.isEnough(w.lines) { self = w } }
        let today = reads.usage(Span.today.query), week = reads.usage(Span.week.query)
        day = OverviewDay(today: today, week: week, now: now)
        reading = span == .today ? day.tokens : OverviewTokens(week, now: now)
        isRead = today != nil || week != nil
        failed = Span.allCases.filter { reads.usageProblem(for: $0.query) != nil }
        isWaiting = failed.isEmpty && (reads.usage(span.query) == nil || picked == nil && week == nil && !RunningChart.isEnough(lines))
    }
    @MainActor private static func one(_ s: Span, _ reads: DashReads, _ list: ChatStore.Newest?, _ agents: [Alone], _ m: Measure, _ now: Date) -> WorkPicture {
        var p = WorkPicture(); p.span = s; let r = reads.usage(s.query), day = Calendar.current.startOfDay(for: now)
        let start = s == .today ? day : r?.from ?? Calendar.current.date(byAdding: .day, value: -6, to: day)!
        // The same as the rows of the list under it: every chat of the period, and every agent at work whose chat is not among them.
        let more = agents.filter { $0.last.map { $0 < start } ?? true }
        let starts = list?.starts ?? []
        p.canDrawChats = list?.reaches(start) == true
        p.measure = m == .chats && p.canDrawChats ? .chats : .tokens
        var mine: [(provider: Provider?, began: Date)] = []
        var first: Date?
        if p.measure == .chats {
            for chat in starts where chat.last >= start { mine.append((chat.provider, chat.began)) }
            for agent in more { mine.append((agent.provider, agent.began)) }
            p.chats = mine.count
            if s == .today { first = mine.lazy.map { max($0.began, start) }.min() }
        } else {
            // Tokens need the chat count, not a second array of every chat in the period.
            p.chats = p.canDrawChats ? starts.count { $0.last >= start } + more.count : s == .week ? list?.week.map { $0 + more.count } : nil
            if s == .today { first = r?.bars.first { $0.figures.tokens.total > 0 && $0.from >= start && $0.from < now }?.from }
        }
        p.to = now; p.from = s == .week ? start : first.map { max(start, $0.addingTimeInterval(-1800)) } ?? start
        let length = now.timeIntervalSince(p.from); guard length > 0 else { return p }
        func x(_ d: Date) -> Double { min(1, max(0, d.timeIntervalSince(p.from) / length)) }
        // Three hours together in a week: the curve shows days and nights, not every request.
        let step = s == .week ? 3 : 1
        let bars = p.measure == .tokens ? (r?.bars ?? []).filter { $0.to > p.from && $0.from < now } : []
        let n = s == .week ? 21 : 12
        var counts: [Provider: [Double]] = [:]
        for chat in mine {
            guard let provider = chat.provider else { continue }
            let index = chatBin(x(max(chat.began, start)), count: n)
            counts[provider, default: Array(repeating: 0, count: n)][index] += 1
        }
        for v in reads.model.shown.all {
            var parts: [(x: Double, used: Double)] = []
            if p.measure == .tokens {
                var i = 0
                while i < bars.count { let g = bars[i..<min(i + step, bars.count)]; parts.append((x(g.last!.to), Double(g.reduce(0) { $0 + ($1.parts.first { $0.provider == v }?.figures.tokens.total ?? 0) }))); i += step }
            } else if let bins = counts[v] {
                parts = bins.enumerated().map { (Double($0.offset + 1) / Double(n), $0.element) }
            }
            guard parts.contains(where: { $0.used > 0 }) else { continue }
            p.lines.append(.init(id: v.rawValue, name: v.title, colour: Hue.of(v).solid, points: RunningLine.adding(parts)))
        }
        p.lines.sort { $0.total > $1.total }; p.ticks = HomeTicks.at(p.from, now); return p
    }
    /// Each interval includes its right edge. Compare with that edge directly because multiplying
    /// a nearby fraction by the number of intervals can round it to an integer.
    static func chatBin(_ x: Double, count: Int) -> Int {
        let i = min(count - 1, Int(x * Double(count)))
        return i > 0 && x <= Double(i) / Double(count) ? i - 1 : i
    }
    /// The large figure and what it counts.
    var headline: (figure: String, label: String, spoken: String) {
        if measure == .chats { return (chats.map(Figures.number) ?? "\u{2013}", PanelWords.join([span.title, say("Chat.chatsMeasure")]), chats.map(DashWords.chats) ?? DashWords.unknown) }
        return (tokens.map(Figures.tokens) ?? "\u{2013}", PanelWords.join([span.title, DashWords.tokens]), tokens.map(PanelWords.tokens) ?? DashWords.unknown)
    }
    func figure(_ v: Double) -> String { measure == .tokens ? Figures.tokens(Int(v)) : Figures.number(Int(v)) }
    func time(_ x: Double) -> String { let d = from.addingTimeInterval(x * to.timeIntervalSince(from)); return span == .today ? PanelWords.clock(d) : PanelWords.when(d, now: to) }
}
/// Marks of the axis: whole hours in a day, whole days in a week.
enum HomeTicks {
    static func at(_ from: Date, _ to: Date) -> [RunningChart.Tick] {
        let c = Calendar.current, length = to.timeIntervalSince(from); guard length > 0 else { return [] }
        let hours = length / 3600, isDays = hours > 36, every = hours <= 5 ? 1 : hours <= 10 ? 2 : hours <= 18 ? 3 : 6
        var out: [RunningChart.Tick] = [], d = c.dateInterval(of: isDays ? .day : .hour, for: from)?.start ?? from
        while d <= to {
            if d >= from, isDays || c.component(.hour, from: d) % every == 0 { out.append(.init(x: d.timeIntervalSince(from) / length, text: isDays ? weekday(d) : PanelWords.clock(d))) }
            guard let n = c.date(byAdding: isDays ? .day : .hour, value: 1, to: d) else { break }; d = n
        }
        return out
    }
    static func weekday(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Figures.locale).weekday(.abbreviated)) }
}

/// An agent's tool is not its identity. Match the short run reference even when several
/// agents use the same tool. The full scan supplies the project and the detail pane.
struct LiveRoster {
    struct NewRun: Identifiable { let id: String, name: String, mac: String }
    struct Work: Equatable {
        var count: Int, items: [LiveDetail.Work]
        init?(_ window: LiveWindow) {
            guard !window.stale, let n = window.points.last?.working, let list = window.detail?.work else { return nil }
            count = n; items = list
        }
    }
    var active: [DashAgent] = [], idle: [DashAgent] = [], new: [NewRun] = []
    init(_ p: OverviewPicture, _ feeds: [String: Work], selected: String?) {
        if feeds.isEmpty { active = p.agents; idle = p.idle; return }
        var work: [String: LiveDetail.Work] = [:], complete: Set<String> = []
        for m in p.macs where m.canAskLive {
            guard let w = feeds[m.id] else { continue }
            if w.items.count == w.count && w.items.allSatisfy({ $0.run != nil }) { complete.insert(m.id) }
            for item in w.items { if let ref = item.run { work[m.id + "/" + ref] = item } }
        }
        for var row in p.agents + p.idle {
            let ref = row.macID + "/" + HelperCore.Text.shortHash(String(row.id.dropFirst(row.macID.count + 1)))
            if let item = work.removeValue(forKey: ref) {
                row.state = .working
                row.doing = item.program.map { PanelWords.running(SettingsWords.quote($0)) } ?? DashWords.working
            } else if row.state == .working, complete.contains(row.macID) {
                guard row.id == selected else { continue }
                // Keep the selected row beside its open detail, without claiming it is still working.
                row.state = .idle; row.doing = DashWords.unknown
                active.append(row); continue
            }
            if row.state == .idle { idle.append(row) } else { active.append(row) }
        }
        for key in work.keys.sorted() {
            guard let item = work[key], let m = p.macs.first(where: { key.hasPrefix($0.id + "/") }) else { continue }
            let doing = item.program.map { PanelWords.running(SettingsWords.quote($0)) } ?? DashWords.working
            new.append(NewRun(id: key, name: PanelWords.join([SettingsWords.quote(item.tool), doing]), mac: m.title))
        }
    }
}
