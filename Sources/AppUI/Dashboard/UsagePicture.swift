import SwiftUI
import HelperCore
import HelperFacts

extension ReportMeasure {
    var title: String { switch self { case .tokens: DashWords.tokens; case .new: UsageText.new; case .cached: UsageText.cached; case .cost: DashWords.cost } }
    /// What the bold total can be, here and as it begins. The menu of the graph has the other two as well.
    static let headlines: [ReportMeasure] = [.tokens, .cost]
    func text(_ v: Double) -> String {
        if self == .cost { return v > 0 && v < 0.01 ? "<" + Figures.dollars(0.01) : Figures.dollars(v) }
        return Figures.tokens(Int(v.rounded()))
    }
}

/// A time that moves on with every reading and is on no screen. Two pictures that differ only in it are the same picture.
@propertyWrapper struct Unseen<Value: Sendable>: Equatable, Sendable {
    var wrappedValue: Value
    static func == (a: Self, b: Self) -> Bool { true }
}
/// The Usage page, worked out from one report.
struct UsagePicture: Equatable {
    typealias Measure = ReportMeasure
    /// One line of the chart: what each bar of the period used.
    struct Line: Equatable, Identifiable { var id: String, title: String, ink: Color, new: [Double], cached: [Double], usd: [Double]
        func used(_ m: Measure) -> [Double] { m.used(new: new, cached: cached, usd: usd) }
        func total(_ m: Measure) -> Double { m.total(new: new, cached: cached, usd: usd) }
    }
    /// One day or hour. `tokens` is nil where nothing was counted, and `usd` where nothing has a price. Neither is nought.
    struct Bar: Equatable, Identifiable {
        var id: Int, title: String, from: Date
        /// The running day or hour ends now.
        @Unseen var to: Date
        var words: String, detail: String, tokens: Double?, usd: Double?, isPart: Bool, isAhead = false
        typealias Part = ReportBarPart
        var parts: [Part] = []
        var tick = "", cost = UsageCost()
        /// The end as an hour says it. A day only says its date.
        var until = ""
        func label(hourly: Bool, running: Bool) -> String {
            running ? UsageText.until(hourly ? until : title) : title
        }
        func value(_ m: Measure) -> Double { ReportRules.barTotal(parts, m) }
        var spoken: String { PanelWords.join([title, words, detail]) }
    }
    struct Kind: Equatable, Identifiable { var id: String, tokens: String, share: Double?, isPart = false, help = "" }
    struct Row: Equatable, Identifiable {
        var id: String, title: String, detail: String?, provider: Provider?, brand: Brand?
        var new: String, cached: String, cost: String, values: [Measure: Double]
        var share = 0.0, percent = "", ink = ProjectInk.others, costIncomplete = false, costUnknown = false, price = UsageCost(), period = UsageCost(), isPartial = false
        /// `price` is its own, `period` that of everything, and `isPartial` whether some of the period is not counted.
        /// Its share of the chosen figure. A row without any price has no share of the cost: 0% would say that it was free.
        func shareWords(_ m: Measure) -> String { m == .cost && costUnknown || percent == "–" ? "–" : Certainty(m, share, price, of: period, isPartial: isPartial).words(share) }
        var tokens: String { values[.tokens].map(Measure.tokens.text) ?? "–" }
        /// One model at each effort, and in its fast mode. They are already in the row's own figures.
        struct Mode: Equatable, Identifiable {
            var id: Int, title: String, shares: [Measure: String], tokens: String, new: String, cached: String, cost: String, help: String
            init(_ i: Int, _ v: UsageVariant, of all: UsageFigures, isPartial: Bool) {
                let name = PanelWords.join([v.effort.map { DashWords.effortOf(Text.safe($0, max: 20)) }, v.fast == true ? say("Usage.fast") : nil])
                id = i; title = name.isEmpty ? say("Charts.row.unknown") : name
                shares = .init(uniqueKeysWithValues: Measure.allCases.map { m in let whole = m.of(all); return (m, whole > 0 && (m != .cost || v.figures.cost.usd != nil) ? Certainty(m, m.of(v.figures) / whole, v.figures.cost, of: all.cost, isPartial: isPartial).words(m.of(v.figures) / whole) : "–") })
                tokens = Measure.tokens.text(Measure.tokens.of(v.figures)); new = Measure.new.text(Measure.new.of(v.figures)); cached = Measure.cached.text(Measure.cached.of(v.figures))
                cost = PanelWords.costWords(UsagePicture.least(v.figures.cost, isPartial)); help = v.ids.map { Text.safe($0, max: 60) }.joined(separator: ", ")
            }
        }
        var modes: [Mode] = [], modesIncomplete = false
        /// A single line without an effort would only repeat the row.
        static func modes(_ r: UsageRow, isPartial: Bool = false) -> [Mode] {
            guard let all = r.variants, all.count > 1 || all.first?.effort != nil || all.first?.fast == true else { return [] }
            return all.sorted { $0.figures.tokens.total > $1.figures.tokens.total }.enumerated().map { Mode($0.offset, $0.element, of: r.figures, isPartial: isPartial) }
        }
    }
    struct Outside: Equatable {
        struct Amount: Equatable, Identifiable {
            var id: String, title: String, tokens: String, cost: String
            init(_ id: String, _ title: String, _ figures: UsageFigures) {
                self.id = id; self.title = title
                tokens = PanelWords.tokens(figures.tokens.total); cost = PanelWords.cost(figures.cost)
            }
        }
        var heading: Amount, notes: [String], models: [Amount]
        init?(_ o: UsageOutside, included: Bool) {
            guard o.isVisible else { return nil }
            heading = Amount("", DashWords.outsideTitle, o.figures)
            notes = [included ? say("Usage.outside.included") : DashWords.outsideAbout, PanelWords.join([DashWords.outsideCompared(o.chats), o.searches > 0 ? DashWords.outsideSearches(o.searches) : nil])]
            if o.edge > 0 { notes.append(DashWords.outsideEdge(o.edge)) }
            if o.unread > 0 { notes.append(DashWords.outsideUnread(o.unread)) }
            notes.append(DashWords.outsideSettings)
            models = o.models.count > 1 ? o.models.map { Amount($0.id, Text.safe($0.title, max: 60), $0.figures) } : []
        }
    }
    var outside: Outside?
    var phase = OverviewPicture.Phase.reading
    var isOld = true, isEmpty = false, problem: String?
    var releases: [UsageRelease.Mark] = []
    var dates = "", total = "", chats: String?, costNote = PanelWords.costNote
    var isHourly = false, bars: [Bar] = [], ticks: [RunningChart.Tick] = []
    /// The totals in words and as values, and how each compares with the period before.
    /// `figures` say themselves when they can only rise.
    var figures: [Measure: String] = [:], values: [Measure: Double] = [:], changes: [Measure: String] = [:]
    /// Nothing in the period has a price. Its value is then 0, which is only said in words.
    var costUnknown = false
    /// The estimate of the whole period, with what is missing in it.
    var price = UsageCost()
    /// Everything together, the first few rows, and the period before. `ends` is where each bar ends, as a share of the period.
    var whole: Line?, parts: [Line] = [], before: Line?, ends: [Double] = [], beforeEnds: [Double] = [], start = 0.0
    /// What had been used by a place in the period, and the bar it falls into.
    func index(_ x: Double) -> Int? { bars.isEmpty ? nil : min(max(0, ends.count - 1), max(0, ends.firstIndex { $0 >= x - 1e-9 } ?? ends.count - 1)) }
    /// What has a line of its own: the largest few of the chosen figure. The rest is one grey, in the chart and in the table.
    func drawn(_ m: Measure) -> [Line] {
        guard let whole else { return [] }
        let threshold = whole.total(m) * 0.004
        return Array(parts.filter { $0.total(m) > threshold }.sorted { $0.total(m) > $1.total(m) }.prefix(4))
    }
    /// The same parts feed the stacked bars, running lines and legend. Only a complete remainder can be named.
    func breakdown(_ m: Measure) -> [Line] {
        guard let whole else { return [] }
        let some = drawn(m)
        guard !some.isEmpty else { return [] }
        var rest = Line(id: "others", title: say("Usage.others"), ink: ProjectInk.others,
                        new: remains(\.new, whole, some), cached: remains(\.cached, whole, some), usd: remains(\.usd, whole, some))
        let amount = rest.total(m)
        guard amount > 0 else { return some }
        let named = Set(some.map(\.id))
        let other = (rows ?? []).filter { !named.contains($0.id) && ($0.values[m] ?? 0) > 0 }
        if left == 0, other.isEmpty, amount < whole.total(m) * 0.004 { return some }
        if left == 0, other.count == 1, let row = other.first, let value = row.values[m],
           ReportRules.matchesRemainder(amount, value: value, measure: m) {
            rest.id = row.id; rest.title = row.title; rest.ink = row.ink
        } else {
            // A real project can itself be called "others".
            while rows?.contains(where: { $0.id == rest.id }) == true { rest.id += "/" }
        }
        return some + [rest]
    }
    func canSplit(_ m: Measure) -> Bool {
        guard group != .day, !onlyPeriods else { return false }
        if rows == nil { return true } // Keep the choice while the requested breakdown loads.
        let some = drawn(m)
        if some.count != 1 { return some.count > 1 }
        return (left > 0 || (rows?.count ?? 0) > 1) && breakdown(m).count > 1
    }
    func shown(_ choice: Way, _ m: Measure) -> Way { choice == .split && !canSplit(m) ? .total : choice }

    /// The colour of everything in this period, worked out once: for the table, the lines, the days and every moment of a replay. Grey is only what has no name, and all that share the line of the others.
    var inks: [String: Color] = [:]
    /// The rows as the chosen figure sees them: the largest of it first, each with its share of it.
    func rows(by m: Measure) -> [Row]? {
        guard let rows else { return nil }
        let whole = ReportRules.rowTotal(values[m] ?? 0, count: rows.count) { rows[$0].values[m] ?? 0 }
        return rows.map { r in var r = r; r.share = ReportRules.rowShare(r.values, by: m, of: whole); r.percent = DashWords.share(r.share); return r }
            .enumerated().sorted { ($0.element.values[m] ?? 0, -$0.offset) > ($1.element.values[m] ?? 0, -$1.offset) }.map(\.element)
    }
    /// The same rows as they were at a place in the period, each in the place it has at the end: figures and bars move, names never do. A row without a line of its own was only counted as a whole: its past is not known, so it says nothing.
    func rows(by m: Measure, at x: Double?) -> [Row]? {
        guard let x, let rows = rows(by: m) else { return rows(by: m) }
        let lines = Dictionary(parts.map { ($0.id, $0) }) { a, _ in a }, n = ReportRules.elapsedCount(ends, at: x), all = value(m, at: x)
        return rows.map { r -> Row in
            var r = r; guard let l = lines[r.id] else { r.values = [:]; (r.new, r.cached, r.cost, r.percent, r.share) = ("–", "–", "–", "–", 0); return r }
            r.share = ReportRules.replayRow(m, new: l.new, cached: l.cached, usd: l.usd, count: n, total: all, values: &r.values)
            r.new = Measure.new.text(r.values[.new]!); r.cached = Measure.cached.text(r.values[.cached]!); r.cost = r.costIncomplete ? "–" : Measure.cost.text(r.values[.cost]!)
            r.percent = DashWords.share(r.share); return r
        }
    }
    /// Up to where a replay has counted: a day that has grown to its height counts whole.
    @MainActor func reached(_ r: Replay, way: Way) -> Double? {
        guard let x = r.at, usesTrend(way), !ends.isEmpty else { return r.at }
        return ends[min(ends.count - 1, UsageTrend.index(x, bars.count, way == .days || way == .columns))]
    }
    func value(_ m: Measure, at x: Double) -> Double { whole.map { ReportRules.value($0.used(m), ends: ends, at: x) } ?? 0 }
    /// The same in words. Use without a price is never nought: while there is only that, the cost is not known, and after it the amount is the least it can be.
    func text(_ m: Measure, at x: Double) -> String { let c = cost(at: x); return m == .cost && c.isFloor ? PanelWords.costWords(c) : m.text(value(m, at: x)) }
    private func cost(at x: Double) -> UsageCost { ReportRules.cost(ends: ends, count: bars.count, at: x) { bars[$0].cost } }
    /// What a line of the running cost says at a place where some of it has no price. nil: the amount as it is.
    func text(_ l: RunningLine, _ m: Measure, at x: Double) -> String? {
        guard m == .cost, l.role == .main, cost(at: x).isFloor else { return nil }
        if l.id == whole?.id { return text(m, at: x) }
        // A row that has all its prices is exact. For the others and their sum it is not known which day lacks one.
        if let row = rows?.first(where: { $0.id == l.id }), !row.costIncomplete { return nil }
        let v = l.reading(at: x); return v > 0 ? say("Panel.money.atLeast", m.text(v)) : "–"
    }
    /// One day in the colours of the lines: the first few rows, and the rest in grey.
    func stack(_ i: Int, _ m: Measure) -> [(id: String, ink: Color, value: Double)] {
        guard bars.indices.contains(i) else { return [] }
        let lines = breakdown(m)
        if lines.isEmpty {
            let v = bars[i].value(m)
            return v > 0 ? [("total", .primary, v)] : []
        }
        return lines.compactMap { l in
            let values = l.used(m)
            return values.indices.contains(i) && values[i] > 0 ? (l.id, l.ink, values[i]) : nil
        }
    }
    /// Provider lines, accumulated lines and stacked columns. Keep the breakdown and previous-period views too.
    enum Way: String, CaseIterable {
        case parts = "lines", running, days = "bars", split, total, columns, area, layers, rowLines
        var byPeriod: Bool { self != .split && self != .total }
        var grouped: Bool { self == .split || self == .columns || self == .layers || self == .rowLines }
        var isArea: Bool { self == .area || self == .layers }
        func grouped(_ byRow: Bool) -> Self {
            switch self {
            case .parts, .rowLines: byRow ? .rowLines : .parts
            case .days, .columns: byRow ? .columns : .days
            case .running, .split: byRow ? .split : .running
            case .total, .area, .layers: byRow ? .layers : .area
            }
        }
    }
    private func run(_ l: Line, _ m: Measure, _ at: [Double], _ x0: Double, _ role: RunningLine.Role = .main) -> RunningLine { .init(id: l.id, name: l.title, colour: l.ink, points: RunningLine.adding(zip(at, l.used(m)).filter { $0.0 > x0 + 1e-9 }.map { ($0, $1) }, from: x0), role: role, isDashed: l.id.isEmpty) }
    /// Compare the parts on their own scale. The prior period belongs only to the total.
    func running(_ m: Measure) -> [RunningLine] {
        let lines = breakdown(m)
        guard !lines.isEmpty else { return all(m) }
        if rows?.count == 1, left == 0 { return [run(lines[0], m, ends, start)] + all(m).filter { $0.role == .compare } }
        return lines.map { run($0, m, ends, start) }
    }
    private func remains(_ k: KeyPath<Line, [Double]>, _ whole: Line, _ some: [Line]) -> [Double] {
        ReportRules.remains(whole[keyPath: k], count: some.count) { some[$0][keyPath: k] }
    }
    /// All of it, and the period before in grey.
    func all(_ m: Measure) -> [RunningLine] { (whole.map { [run($0, m, ends, start)] } ?? []) + (before.map { $0.total(m) > 0 ? [run($0, m, beforeEnds, 0, .compare)] : [] } ?? []) }
    var kinds: [Kind] = [], cacheHit: String?
    var counts = UsageTokens(), providers: [Source] = [], savings: Saving?
    var chatQuery: UsageQuery?
    var onlyPeriods: Bool { isPartial && !isUncounted && counts.total == 0 }
    /// Calendar rows have no project lines. Show the total for each period, or that total accumulating.
    func usesTrend(_ way: Way) -> Bool { way.byPeriod || group == .day && way == .split || onlyPeriods }
    var rows: [Row]?, left = 0, group = UsageGroup.account
    var notes: [String] = [], rowsNote: String?
    /// The limits show use on other computers or in the cloud, which no chat file counts.
    var excludesOther = false
    /// How far each Mac has been read. Only filled while something in this period is missing.
    struct Cover: Equatable, Identifiable { var id: String, name: String, word: String, left: String?, isWhole: Bool }
    var cover: [Cover] = [], isPartial = false, isCounting = false, isUncounted = false

    init() {}
    /// The product a row is about. A project or a Mac is none.
    private static func brand(_ r: UsageRow, _ g: UsageGroup) -> Brand? {
        guard !r.id.isEmpty else { return nil }
        return switch g { case .app: Brand.app(r.title) ?? .unknown(r.title); case .model: Brand.maker(ofModel: r.id) ?? r.provider.map(Brand.of); default: r.provider.map(Brand.of) }
    }
    /// `r` may be the figures of a moment ago, while the ones asked for are counted. `rows` is nil until they match what was picked.
    init(_ r: UsageReport?, rows: [UsageRow]?, left: Int, group: UsageGroup, isOld: Bool, problem: String?, isDown: Bool, me: String?, names: [String: String] = [:], inks: [String: Color] = [:], now: Date) {
        self.problem = problem; self.group = group
        guard let r else { phase = isDown || problem != nil ? .down : .reading; return }
        phase = .ready; self.isOld = isOld; isHourly = r.hourly
        outside = r.outside.flatMap { Outside($0, included: r.outsideIncluded == true) }; excludesOther = r.excludesOther == true
        var cal = Calendar.current; cal.timeZone = TimeZone(identifier: r.zone) ?? .current
        releases = UsageRelease.marks(r.bars, query: r.query, zone: cal.timeZone)
        let end = min(r.to, now); dates = Self.dates(r.from, end, cal)
        let t = r.total.tokens; counts = t
        providers = Self.sources(r)
        var q = r.query
        q.by = nil; q.compare = false; q.lines = nil; q.from = r.from; q.to = r.query.range == .custom ? r.query.to : nil; q.range = .custom
        chatQuery = q
        total = Figures.tokens(t.total); chats = r.total.chats.map { DashWords.chats($0) }
        bars = r.bars.enumerated().map { i, b in
            let title = r.hourly ? Self.hour(b.from, r.from, cal) : b.from.formatted(Date.FormatStyle(locale: Figures.locale, timeZone: cal.timeZone).weekday(.abbreviated).day().month(.abbreviated)), all = b.figures.tokens.total, isLast = b.to > now.addingTimeInterval(-1) || i == r.bars.count - 1 && r.to >= now.addingTimeInterval(-120)
            let who = Provider.allCases.compactMap { p in b.parts.first { $0.provider == p && $0.figures.tokens.total > 0 }.map { "\(p.title) \(Figures.tokens($0.figures.tokens.total))" } }
            let ahead = b.from > now && all == 0
            let words = ahead ? DashWords.notYet : all == 0 && !b.counted ? PanelWords.notCounted : PanelWords.join([PanelWords.tokens(all), all > 0 ? PanelWords.cost(b.figures.cost) : nil])
            return Bar(id: i, title: title, from: b.from, to: b.to, words: words, detail: PanelWords.join([!b.counted && all > 0 ? DashWords.partCounted : isLast && b.counted ? DashWords.dayNotOver : nil, who.joined(separator: ", ")]),
                       tokens: ahead || all == 0 && !b.counted ? nil : Double(all), usd: all == 0 ? (b.counted && !ahead ? 0 : nil) : b.figures.cost.usd, isPart: !b.counted && all > 0, isAhead: ahead, parts: Self.parts(b),
                       tick: r.hourly ? PanelWords.clock(b.from) : b.from.formatted(Date.FormatStyle(locale: Figures.locale, timeZone: cal.timeZone).day().month(.abbreviated)), cost: b.figures.cost, until: r.hourly ? PanelWords.clock(b.to) : "")
        }
        let names = group == .model ? ModelNames.short((rows ?? []).map(\.id)) : names
        draw(r, rows, names, inks, now); ticks = Self.ticks(bars, hourly: r.hourly, calendar: cal)
        func kind(_ n: String, _ v: Int, part: Bool = false) -> Kind { .init(id: n, tokens: Figures.tokens(v), share: ReportRules.tokenShare(v, of: t.total), isPart: part) }
        kinds = [kind(DashWords.newInput, t.newInput), kind(DashWords.cacheRead, t.cacheRead), kind(DashWords.cacheWrite, t.cacheWrite), kind(DashWords.output, t.output)] + (t.thinking > 0 ? [kind(DashWords.thinking, t.thinking, part: true)] : [])
        cacheHit = t.cacheHit.map(DashWords.share)
        for m in r.coverage.macs {
            let name = Text.safe(m.title, max: 40), files = m.filesLeft > 0 ? DashWords.filesLeft(m.filesLeft) : nil
            let isMissing = m.to == nil && !m.complete, isBehind = !isMissing && !m.covers(r.from) && m.state != .lastKnown
            isCounting = isCounting || isBehind || (isMissing && (m.id == me || m.state == .live))
            isPartial = isPartial || isMissing || isBehind
            let word = isMissing ? (m.id == me ? PanelWords.notCounted : DashWords.noFigures) : m.state == .lastKnown ? m.to.map { DashWords.asOf(PanelWords.when($0, now: now)) } ?? PanelWords.unknown
                : isBehind ? m.from.map { DashWords.countedFrom(Self.dates($0, $0.addingTimeInterval(2), cal)) } ?? DashWords.counting : DashWords.allCounted
            cover.append(.init(id: m.id, name: name, word: word, left: files, isWhole: !isMissing && !isBehind && m.state != .lastKnown))
            if !isMissing, !isBehind, m.state == .lastKnown, let at = m.to { notes.append(DashWords.asOf(name, PanelWords.when(at, now: now))) }
            if m.notRead > 0 { notes.append(DashWords.unread(m.notRead, name)) }
        }
        isPartial = isPartial || (r.adding ?? 0) > 0 || bars.contains { !$0.isAhead && ($0.tokens == nil || $0.isPart) }
        price = r.total.cost
        // What is counted in part changes the words of the rows as well.
        self.rows = rows.map { $0.map { x in .init(id: x.id, title: Self.title(x, group, names), detail: group == .project || group == .account ? nil : x.detail.map { Text.safe($0, max: 60) }, provider: x.provider, brand: Self.brand(x, group), new: Measure.new.text(Measure.new.of(x.figures)), cached: Measure.cached.text(Measure.cached.of(x.figures)), cost: PanelWords.costWords(least(x.figures.cost)), values: .init(uniqueKeysWithValues: Measure.allCases.map { ($0, $0.of(x.figures)) }), ink: self.inks[x.id] ?? ProjectInk.others, costIncomplete: x.figures.cost.isFloor, costUnknown: x.figures.cost.usd == nil, price: x.figures.cost, period: price, isPartial: isPartial, modes: group == .model ? Row.modes(x, isPartial: isPartial) : [], modesIncomplete: x.variantsIncomplete == true) } }
        self.left = left
        savings = Saving(r, incomplete: isPartial)
        if !isPartial { cover = [] }
        // Nothing read yet is not the same as nothing used.
        isUncounted = t.total == 0 && !bars.contains { $0.tokens != nil }
        isEmpty = t.total == 0 && !isPartial && !isUncounted
        if isUncounted { total = PanelWords.notCounted; chats = nil }
        for m in Measure.allCases { let v = m.of(r.total); values[m] = v; let words = m == .cost ? PanelWords.costWords(least(r.total.cost)) : m.text(v)
            // All of them are counted from the same reading. The price may say already that it is the least.
            figures[m] = isPartial && words == m.text(v) ? UsageText.least(words) : words
            if let p = r.previous.map({ m.of($0.figures) }), p > 0, !isPartial, m != .cost || !r.total.cost.isFloor && r.previous?.figures.cost.isFloor == false { let c = v / p - 1; changes[m] = Self.change(c, r, cal) } }
        let c = r.total.cost; costUnknown = c.usd == nil
        if let t = r.t3 {
            if let a = t.from, let b = t.to {
                let style = Date.FormatStyle(locale: Figures.locale, timeZone: cal.timeZone).day().month(.abbreviated).year()
                let range = cal.isDate(a, inSameDayAs: b) ? a.formatted(style) : a.formatted(style) + " – " + b.formatted(style)
                notes.append(say("Usage.t3.included", Figures.tokens(t.tokens), range))
            }
            if t.skipped > 0 { notes.append(say("Usage.t3.skipped", t.skipped)) }
            if t.failed { notes.append(say("Usage.t3.failed")) }
        }
        if c.unpriced > 0 { notes.append(DashWords.unpriced(Figures.tokens(c.unpriced), r.unpricedModels.isEmpty ? nil : r.unpricedModels.prefix(3).map { Text.safe($0, max: 40) }.joined(separator: ", "))) }
        if c.fast > 0 { notes.append(DashWords.fast(Figures.tokens(c.fast))) }
        if group == .account, rows?.contains(where: { $0.id.isEmpty }) == true { rowsNote = DashWords.accountNotKnown }
    }

    /// Against what it is more or less: the same hours of yesterday, or the dates of the period before.
    private static func change(_ c: Double, _ r: UsageReport, _ cal: Calendar) -> String? {
        guard let p = r.previous else { return nil }
        let share = DashWords.share(abs(c)), isSame = abs(c) < 0.02
        // A day that is not over is held against the same hours of the day before.
        if r.hourly, p.to < cal.startOfDay(for: r.from), !isSame { return c > 0 ? say("Home.more", share) : say("Home.less", share) }
        let then = dates(p.from, p.to, cal); return isSame ? UsageText.same(then) : c > 0 ? UsageText.more(share, then) : UsageText.less(share, then)
    }
    private static func parts(_ b: UsageBar) -> [Bar.Part] { ReportRules.parts(b) }
    /// An account is called as everywhere in the app, by its short name.
    private static func title(_ r: UsageRow, _ g: UsageGroup, _ names: [String: String]) -> String {
        let short = g == .account || g == .model && r.title == r.id
        return Text.safe(short ? names[r.id] ?? r.title : r.title, max: 60)
    }
    /// Keep the exact report interval for chat queries, independently of the width of the plotted days.
    private var from = Date.distantPast
    @Unseen private var to = Date.distantFuture
    var span: Range<Date> { from..<max(from, to) }
    private mutating func draw(_ r: UsageReport, _ rows: [UsageRow]?, _ names: [String: String], _ inks: [String: Color], _ now: Date) {
        from = r.from; to = min(r.to, now)
        guard !r.bars.isEmpty else { return }
        // One slot per calendar day or hour, even for the first minute of the last one.
        // Keep unread days and any future hours in their places. Only elapsed slots have readings.
        let past = r.bars.prefix { $0.from <= now }, count = Double(r.bars.count)
        let first = past.firstIndex { $0.counted || $0.figures.tokens.total > 0 } ?? 0
        start = Double(first) / count
        ends = past.indices.map { Double($0 + 1) / count }
        whole = .init(id: "all", title: UsageText.total, ink: .primary, new: past.map { Measure.new.of($0.figures) }, cached: past.map { Measure.cached.of($0.figures) }, usd: past.map { Measure.cost.of($0.figures) })
        if group != .day, let rows {
            let lines = r.lines ?? [], known = Dictionary(rows.map { ($0.id, $0) }) { a, _ in a }, makers = [.provider, .app].contains(group) || group == .model
            // Black and grey are the total's and the last period's. What has only those takes one of the five, made from its name, and so the same each time.
            func isGrey(_ x: UsageRow) -> Bool { ProviderInk.isGrey(Self.brand(x, group), x.provider) }
            // Those with a line come first and have the colours that are furthest apart.
            let drawn = Set(lines.map(\.id)), order = lines.compactMap { known[$0.id] } + rows.filter { !drawn.contains($0.id) }, own = ProjectInk.of(order.filter { !$0.id.isEmpty && inks[$0.id] == nil && (!makers || isGrey($0)) }.map(\.id)); var seen: [Color: Int] = [:]
            for x in order {
                if x.id.isEmpty { self.inks[""] = ProjectInk.others; continue }
                // A provider has the one colour it has everywhere.
                if let c = (group == .provider ? x.provider.map { Hue.of($0).solid } : nil) ?? inks[x.id] ?? own[x.id] { self.inks[x.id] = c; continue }
                let b = Self.brand(x, group), c = makers ? ProviderInk.color(b, x.provider) : ProjectInk.others, n = seen[c, default: 0]; seen[c] = n + 1
                // Two models of one maker would share its colour, and could not be told apart.
                self.inks[x.id] = n > 0 && (group == .model || group == .app) ? (ProviderInk.product(b, x.provider).map { Hue.of(brand: $0.id, n) } ?? Hue.of(brand: b?.id, n)).solid : c
            }
            parts = lines.compactMap { l in known[l.id].map { x in
                Line(id: l.id, title: Self.title(x, group, names), ink: self.inks[l.id] ?? ProjectInk.others, new: l.new.map(Double.init), cached: l.cached.map(Double.init), usd: l.usd)
            } }
        }
        if let p = r.previous, let l = p.line, !l.new.isEmpty {
            // Compare through the same slot, including when a clock change gave the other day one more hour.
            let n = Double(l.new.count), edge = ends.last ?? 0
            beforeEnds = l.new.indices.map { Double($0 + 1) / n * edge }
            before = .init(id: "before", title: UsageText.before, ink: ProjectInk.others, new: l.new.map(Double.init), cached: l.cached.map(Double.init), usd: l.usd)
        }
    }

    /// "26 Dec", "20 to 26 Dec", "28 Nov to 26 Dec". The end is the last day inside the period.
    static func dates(_ from: Date, _ to: Date, _ c: Calendar) -> String {
        let last = to.addingTimeInterval(-1), day = Date.FormatStyle(locale: Figures.locale, timeZone: c.timeZone).day().month(.abbreviated)
        if !c.isDate(from, equalTo: last, toGranularity: .year) {
            return (from..<last).formatted(Date.IntervalFormatStyle(locale: Figures.locale, timeZone: c.timeZone).day().month(.abbreviated).year())
        }
        if c.isDate(from, inSameDayAs: last) { return from.formatted(day) }
        if to.timeIntervalSince(from) < 90000 { return say("UsagePicture.to", PanelWords.clock(from), PanelWords.clock(to)) }
        return (from..<last).formatted(Date.IntervalFormatStyle(locale: Figures.locale, timeZone: c.timeZone).day().month(.abbreviated))
    }
    private static func hour(_ d: Date, _ from: Date, _ c: Calendar) -> String { c.isDate(d, inSameDayAs: from) ? PanelWords.clock(d) : "\(d.formatted(Date.FormatStyle(locale: Figures.locale, timeZone: c.timeZone).weekday(.abbreviated))) \(PanelWords.clock(d))" }
    /// About six dates under the bars, each in the middle of its own.
    private static func ticks(_ bars: [Bar], hourly: Bool, calendar: Calendar) -> [RunningChart.Tick] {
        let n = bars.count, step = n <= 8 ? 1 : n <= 24 ? 4 : n <= 31 ? 5 : 15
        guard n > 0 else { return [] }
        let short = Date.FormatStyle(locale: Figures.locale, timeZone: calendar.timeZone).weekday(.abbreviated).day()
        return stride(from: (n - 1) % step, to: n, by: step).map { i in
            let text = !hourly && n <= 8 ? bars[i].from.formatted(short) : bars[i].tick
            return .init(x: (Double(i) + 0.5) / Double(n), text: text)
        }
    }
}
/// The words of the Tokens page that no other page has.
enum UsageText {
    static let new = say("Usage.new"), cached = say("Usage.cached"), cost = say("Usage.cost"), total = say("Usage.total"), before = say("Usage.before"), all = say("Usage.all")
    static let byHour = say("Usage.byHour"), byDay = say("Usage.byDay"), running = say("Usage.running"), reading = say("Usage.reading"), firstReading = say("Usage.firstReading"), openChat = say("Usage.openChat"), question = say("Usage.question"), showChart = say("Usage.showChart")
    static func until(_ t: String) -> String { say("Usage.until", t) }
    static func more(_ s: String, _ then: String) -> String { say("Usage.more", s, then) }
    static func less(_ s: String, _ then: String) -> String { say("Usage.less", s, then) }
    static func same(_ then: String) -> String { say("Usage.same", then) }
    static func least(_ s: String) -> String { say("Usage.least", s) }
}

extension ReportSource {
    var name: String { provider?.title ?? say("Usage.others") }
    var ink: Color { provider.map { Hue.of($0).solid } ?? ProjectInk.others }
}

extension UsagePicture {
    typealias Source = ReportSource

    /// The bold figure in the unit that was chosen, from the same sum as the graph and the table. It says itself when it can only be the least, and when no price is known.
    func headline(_ m: Measure) -> String { phase == .reading ? "–" : m == .tokens || isUncounted ? total : figures[m] ?? "–" }
    /// The providers with the largest of the chosen figure first. One whose price is not known comes last.
    func sources(by m: Measure) -> [Source] {
        m == .tokens ? providers : providers.enumerated().sorted { a, b in
            let x = Self.amount(a.element, m), y = Self.amount(b.element, m); return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }
    private static func amount(_ s: Source, _ m: Measure) -> Double { m == .cost ? s.figures.cost.usd ?? -1 : m.of(s.figures) }
    /// A provider's part of the bold figure. nil: it is all of it, or not known.
    func share(_ s: Source, _ m: Measure) -> String? {
        let whole = values[m] ?? 0; guard whole > 0, s.figures.tokens.total != counts.total, m != .cost || s.figures.cost.usd != nil else { return nil }
        let part = m.of(s.figures) / whole; return certainty(part, s.figures.cost, m).words(part, digits: 1)
    }
    /// How sure a share is. One rule for the providers, the rows, the days and all of them together.
    enum Certainty: Equatable {
        case exact, least, partial
        /// `c` is what the part costs, `all` what it is a part of. The tokens of a period counted in part say so under the total.
        init(_ m: Measure, _ share: Double, _ c: UsageCost, of all: UsageCost, isPartial: Bool) {
            guard m == .cost else { self = .exact; return }
            if isPartial { self = .partial; return }
            // What is known to be free is none of it, whatever the rest costs.
            guard all.isFloor, share > 0 || c.isFloor else { self = .exact; return }
            // More of its own can only raise its part. More of another could move it either way, so then it is a part of the known prices.
            self = c.isFloor && !all.incomplete && all.unpriced <= c.unpriced && all.fast <= c.fast ? .least : .partial
        }
        func words(_ share: Double, digits: Int = 0) -> String {
            let steps = pow(10, Double(digits + 2)), down = (share * steps + 1e-7).rounded(.down)
            // Rounded down where it is the least it can be. "At least 0%" and "at least 100%" say nothing.
            if self == .least, down >= 1, down < steps { return UsageText.least(Figures.percent(down / steps, digits: digits)) }
            let words = digits == 0 || share <= 0 ? DashWords.share(share) : share * steps < 0.5 ? "<" + Figures.percent(1 / steps, digits: digits) : Figures.percent(share, digits: digits)
            return self == .exact ? words : PanelWords.join([words, say("Usage.partial")])
        }
    }
    private func certainty(_ share: Double, _ c: UsageCost, _ m: Measure) -> Certainty { .init(m, share, c, of: price, isPartial: isPartial) }
    /// Whether a share of the chosen figure may need more than its number.
    func isUnsure(_ m: Measure) -> Bool { m == .cost && !costUnknown && (isPartial || price.isFloor) }
    /// While some of the period is not counted, every amount in it can only rise.
    static func least(_ c: UsageCost, _ isPartial: Bool) -> UsageCost { guard isPartial, c.priced > 0 else { return c }; var c = c; c.incomplete = true; return c }
    private func least(_ c: UsageCost) -> UsageCost { Self.least(c, isPartial) }
    /// At the right of a provider, and the line under it: the chosen figure, then its share and the other unit.
    func sourceWords(_ s: Source, _ m: Measure) -> (figure: String, line: String) {
        let c = least(s.figures.cost)
        guard m == .cost else { return (m.text(m.of(s.figures)), PanelWords.join([share(s, m), PanelWords.cost(c)])) }
        return (c.usd == nil ? "–" : PanelWords.costWords(c), PanelWords.join([c.usd == nil ? PanelWords.cost(c) : share(s, m), PanelWords.tokens(s.figures.tokens.total)]))
    }
    /// The share of one day or hour, or "–" where it is not known.
    func shareWords(_ b: Bar, _ m: Measure) -> String { m == .cost && b.usd == nil ? "–" : certainty(share(b, m), b.cost, m).words(share(b, m)) }
    /// All of what is known, which is not all there was while a price or a day is missing.
    func allWords(_ m: Measure) -> String { m == .cost && costUnknown ? "–" : certainty(1, price, m).words(1) }
    func share(_ b: Bar, _ m: Measure) -> Double { (values[m] ?? 0) > 0 ? b.value(m) / values[m]! : 0 }

    static func sources(_ report: UsageReport) -> [Source] { ReportRules.sources(report) }

    struct Saving: Equatable {
        let amount: Double, partial: Bool
        init?(_ report: UsageReport, incomplete: Bool) {
            guard let saved = ReportRules.saving(report, incomplete: incomplete) else { return nil }
            amount = saved.amount
            partial = saved.partial
        }
    }

    var segments: [Kind] {
        guard let rest = ReportRules.otherOutput(counts) else { return kinds.filter { !$0.isPart } }
        var out = kinds.filter { $0.id != DashWords.output }
        out.append(.init(id: say("Usage.otherOutput"), tokens: Figures.tokens(rest.tokens), share: rest.share))
        return out
    }
}
