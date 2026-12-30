import SwiftUI
import HelperCore

extension PanelPicture {
    /// The graph above the list: a bar for each account, or running totals.
    struct Graph: Equatable {
        /// One account's part of the chosen limit, as much as is used or left.
        struct Bar: Equatable, Identifiable {
            var id: String, name: String, provider: Provider, hue: Hue
            var maker: String?           // behind a name that another account has too
            var meter: String?
            var lastPoint: SeriesPoint?, periodStart: Date?, weeklyReset: LimitReset?
            /// When this limit starts again. The pages of the week stand in this order, the soonest first.
            var resetsAt: Date?
            var seriesName: String? { meter.map { AccountsPicture.series(id, $0) } }
            var share: Double?, figure = "", isOld = false
            var time: String?            // when it starts again, or when it was last read
            var tell: String?            // the plan and the Macs, for two accounts of one name
            var places: [String] = []    // the Macs it is signed in on
            /// Beside the account's own name. Nil where that name is the maker's already.
            var product: String? { name == provider.title ? nil : provider.title }
            var spoken: String { PanelWords.join([provider.title, name, tell, figure.isEmpty ? PanelWords.usageUnknown : figure, time]) }
        }
        /// Everything at once, for the figure, and the lines that are drawn.
        struct Total: Equatable {
            var from = Date.distantPast, to = Date.distantPast, isHourly = false
            var gaps: Set<Int> = [], starts: [Date] = []
            var prices: [String: [UsageCost]] = [:], priceNotes: [String] = []
            var keepHeadline = false
            var whole = RunningLine(id: "all", name: "", colour: .primary, points: []), lines: [RunningLine] = [], ticks: [RunningChart.Tick] = [], figure = "", nameLines = 1
            /// Where each day or hour begins, and where the last one ends. All are equally wide, even one that has only begun, as on the page of tokens.
            var edges: [Date] = []
            func date(_ x: Double) -> Date {
                guard edges.count > 1 else { return from.addingTimeInterval(x * to.timeIntervalSince(from)) }
                let p = min(1, max(0, x)) * Double(edges.count - 1), i = min(edges.count - 2, Int(p + 1e-9)), part = min(1, max(0, p - Double(i)))
                return min(to, edges[i].addingTimeInterval(part * edges[i + 1].timeIntervalSince(edges[i])))
            }
        }
        struct Processor: Equatable, Identifiable {
            var id: String, name: String, fullName: String, share: Double?, asOf: String?
        }
        /// The limits of one Mac's accounts. An account on two Macs is under both with the same figure.
        struct Place: Equatable, Identifiable { var id: String, name: String, bars: [Bar] }
        var chart: PanelChart, title: String
        /// By Mac without a list under the graphs, they are arranged by Mac themselves.
        var places: [Place] = []
        var processors: [Processor] = []
        var bars: [Bar] = [], total: Total?, activity: ActivityYearPicture?
        var asOf: String?                // up to when what is missing is known
        var isWaiting = false            // asked for, and not here yet
        var isOut = false                // it is about accounts, and there are none: it keeps its place among those that were chosen, and is not shown
    }
}

extension PanelFacts {
    @MainActor func graph(_ c: PanelChart, _ read: GraphReading?, tones: ProjectTones? = nil, years: YearReads? = nil) -> PanelPicture.Graph {
        let whose = c.macs == .this && fleet.macs.count > 1 ? GraphWords.thisMac : nil
        if let ask = c.yearAsk {
            var g = PanelPicture.Graph(chart: c, title: PanelWords.join([GraphWords.kind(c.kind), GraphWords.period(c), whose]))
            let read = years?[ask]
            if let read, let year = read.answer {
                if read.failed { g.asOf = DashWords.asOf(PanelWords.when(read.at, now: now)) }
                g.activity = ActivityYearPicture(year, c.kind == .cost ? .cost : .tokens, ask: ask, accounts: fleet.accounts)
            } else { g.isWaiting = !down && read?.failed != true }
            return g
        }
        if c.kind == .cpu {
            var g = PanelPicture.Graph(chart: c, title: PanelWords.join([GraphWords.kind(.cpu), whose]))
            for m in fleet.macs where (c.macs == .all || m.id == fleet.me) && (c.only?.contains(m.id) ?? true) {
                g.processors.append(.init(id: m.id, name: short(m.id), fullName: title(m.id), share: m.host?.knownCPU.map { $0 / 100 },
                                          asOf: live(m) ? nil : DashWords.asOf(PanelWords.when(m.takenAt, now: now))))
            }
            return g
        }
        return c.kind.isLimit ? limits(c, whose) : total(c, whose, read?.selected(c, now: now), tones)
    }

    // MARK: Every account's limit

    private func limits(_ c: PanelChart, _ whose: String?) -> PanelPicture.Graph {
        let hidden = Set(panel.hidden["usage"] ?? []), known = Dictionary(fleet.accounts.map { ($0.id, $0) }) { a, _ in a }, isLeft = panel.limits == .left
        let hues = ChartColours.hues(fleet.accounts, own: Colours.accounts)
        var bars: [PanelPicture.Graph.Bar] = [], old: [(name: String, at: Date)] = []
        for row in accounts where !hidden.contains(row.id) && (c.only?.contains(row.id) ?? true) && (c.macs == .all || row.places.contains(me?.id ?? "")) {
            guard let a = known[row.id] else { continue }
            let windows = a.limits.value ?? []
            // An account without this limit, or that nobody has read, is no line here. It stays in the list. Without a list, one that nobody has read is named here instead of being missing.
            guard let i = Self.window(c.kind, in: windows), row.meters.indices.contains(i), case let m = row.meters[i], let u = m.used else {
                if !panel.shows(.usage), windows.isEmpty || Self.window(c.kind, in: windows) != nil {
                    bars.append(.init(id: row.id, name: row.name, provider: row.provider, hue: hues[row.id] ?? Hue.of(row.provider), maker: row.isNamesake ? row.provider.title : nil, meter: c.kind == .week ? "week" : "5h", isOld: true, places: row.places))
                }
                continue
            }
            if m.current == nil, !down, let at = windows[i].readAt ?? a.limits.at { old.append((row.name, at)) }
            bars.append(.init(id: row.id, name: row.name, provider: row.provider, hue: m.hue, maker: row.isNamesake ? row.provider.title : nil, meter: m.id, share: (isLeft ? 100 - u : u) / 100, figure: m.figure, isOld: m.current == nil, time: m.current == nil ? m.lastRead ?? row.readAt ?? m.resets : m.resets, places: row.places))
            // Every drawing of the week can be swiped to the lines, so each brings what they need.
            if c.kind == .week {
                let k = bars.count - 1
                bars[k].resetsAt = m.to
                bars[k].weeklyReset = m.weeklyReset
                bars[k].periodStart = m.allowance?.from
                if let at = windows[i].readAt ?? a.limits.at, at <= now {
                    bars[k].lastPoint = SeriesPoint(at: at, value: u)
                }
            }
            if row.isNamesake { let on = fleet.macs.filter { a.signedInOn.contains($0.id) }.map { short($0.id) }; bars[bars.count - 1].tell = PanelWords.join([PanelWords.accountPlan(a).map(PanelWords.plan), on.isEmpty || fleet.macs.count < 2 ? nil : PanelWords.list(on)]) }
        }
        // The highest first, and those that are level as they stand in the list.
        bars = bars.enumerated().sorted { a, b in let x = a.element.share ?? -1, y = b.element.share ?? -1; return x != y ? x > y : a.offset < b.offset }.map(\.element)
        var g = PanelPicture.Graph(chart: c, title: PanelWords.join([GraphWords.column(c.kind, isLeft: isLeft), whose]), bars: bars)
        g.asOf = GraphWords.asOf(old, now)
        if panel.graphsByMac(macs: fleet.macs.count) {
            let away = Set(panel.hidden["macs"] ?? []), macs = fleet.macs.filter { !away.contains($0.id) && (c.macs == .all || $0.id == me?.id) }
            g.places = macs.map { m in .init(id: m.id, name: short(m.id), bars: bars.filter { $0.places.contains(m.id) }) }
            // On none of them, or only on one that is not shown: it still has a place.
            let ids = Set(macs.map(\.id)), rest = bars.filter { ids.isDisjoint(with: $0.places) }
            if !rest.isEmpty { g.places.append(.init(id: "", name: PanelWords.otherAccounts, bars: rest)) }
        }
        return g
    }
    /// The limit all work counts in. A maker with a name of its own for it is found by how long it lasts.
    static func window(_ k: PanelChart.Kind, in all: [LimitWindow]) -> Int? {
        let id = k == .week ? "week" : "5h", length = k == .week ? 604_800.0 : 18_000
        if let i = all.firstIndex(where: { $0.id == id }) { return i }
        return all.indices.filter { i in all[i].durationSeconds.map { abs($0 - length) < length * 0.1 } ?? false }.max { (all[$0].usedPercent ?? -1) < (all[$1].usedPercent ?? -1) }
    }

    // MARK: Running totals

    private static func nameWidth(_ l: RunningLine, _ k: PanelChart.Kind) -> CGFloat { ChartType.width(l.name) + ChartType.width(GraphWords.value(l.total, k)) + 17 }

    @MainActor private func total(_ c: PanelChart, _ whose: String?, _ read: GraphReading?, _ tones: ProjectTones?) -> PanelPicture.Graph {
        var g = PanelPicture.Graph(chart: c, title: PanelWords.join([c.kind == .tokens ? DashWords.tokens : DashWords.cost, GraphWords.period(c.period), whose]))
        // Yesterday's answer is not today's, whatever the period.
        guard let q = c.query(zone: TimeZone.current.identifier), let read, read.query == q else { g.isWaiting = !down; return g }
        guard let r = read.report, r.to > r.from, Calendar.current.isDate(r.to, inSameDayAs: now) else { g.isWaiting = read.report != nil && !down && !read.failed; return g }
        let isCost = c.kind == .cost, slots = Double(max(1, r.bars.count))
        func amount(_ f: UsageFigures) -> Double { isCost ? f.cost.usd ?? 0 : Double(f.tokens.total) }
        func amounts(_ l: UsageLine) -> [Double] { isCost ? l.usd : zip(l.new, l.cached).map { Double($0 + $1) } }
        // What nobody has read yet at the start is left out, not drawn as nothing.
        let bars = r.bars.filter { $0.from < r.to }, first = bars.firstIndex { $0.counted || $0.figures.tokens.total > 0 } ?? 0
        // One slot per calendar day or hour, even for the first minutes of the last one, as on the page of tokens.
        func x(_ d: Date) -> Double {
            guard let i = bars.lastIndex(where: { $0.from <= d }) else { return 0 }
            let b = bars[i], whole = min(b.to, r.to).timeIntervalSince(b.from)
            return (Double(i) + (whole > 0 ? min(1, d.timeIntervalSince(b.from) / whole) : 1)) / slots
        }
        let start = Double(first) / slots, ends = bars.indices.map { Double($0 + 1) / slots }
        // The last day or hour goes on until the clock says so. A period that ends in the past has no such part.
        let open: Double? = bars.count > 1 ? bars.last.flatMap { b in
            let whole = r.hourly ? 3600 : 86400.0
            return now.timeIntervalSince(b.to) < 3600 && b.to.timeIntervalSince(b.from) < whole * 0.95 ? ends.last! - 1 / slots : nil
        } : nil
        func run(_ id: String, _ name: String, _ ink: Color, _ used: [Double], _ role: RunningLine.Role = .main) -> RunningLine {
            let until = read.seriesEnd[id].map(x) ?? 1
            var points: [(x: Double, used: Double)] = []
            for (end, value) in zip(ends, used) where end > start + 1e-9 {
                points.append((min(until, end), value))
            }
            return .init(id: id, name: name, colour: ink, points: RunningLine.adding(points, from: start), role: role, openFrom: role == .main ? open : nil)
        }
        var t = PanelPicture.Graph.Total(from: r.from, to: r.to, isHourly: r.hourly)
        let all = bars.map { amount($0.figures) }
        t.starts = bars.dropFirst(first).map(\.from); t.edges = r.bars.map(\.from) + (r.bars.last.map { [$0.to] } ?? [])
        t.whole = run("all", UsageText.total, .accentColor, all)
        t.gaps = Set(bars.indices.filter { i in
            (!bars[i].counted && bars[i].figures.tokens.total == 0) || (isCost && bars[i].figures.cost.usd == nil)
        }.map { $0 - first })
        let isPart = !r.countedThroughEnd(now)
        let late = r.coverage.macs.compactMap { m -> (name: String, at: Date)? in
            guard m.removed != true, m.state == .lastKnown, let at = m.to else { return nil }
            return (short(m.id), at)
        }
        let oldest = min(r.to, read.seriesEnd.values.min() ?? r.to)
        let dated = read.failed || down || oldest < r.to || now.timeIntervalSince(oldest) > 330
        if let at = late.map(\.at).min(), !dated || at <= oldest { g.asOf = GraphWords.asOf(late, now) }
        else if dated { g.asOf = DashWords.asOf(PanelWords.when(oldest, now: now)) }
        if r.total.tokens.total == 0 && (isPart || !late.isEmpty || (c.only == nil && bars.allSatisfy({ !$0.counted }))) {
            t.figure = PanelWords.notCounted; g.total = t; return g
        }
        let figure = isCost ? PanelWords.costWords(r.total.cost) : Figures.tokens(r.total.tokens.total)
        t.figure = isPart && !(isCost && (r.total.cost.isFloor || r.total.cost.usd == nil)) ? UsageText.least(figure) : figure
        t.keepHeadline = isPart || read.failed || oldest < r.to || (isCost && r.total.cost.isFloor)
        if read.incompleteSeries { g.total = t; return g }
        if isCost {
            t.prices = read.prices.mapValues { Array($0.dropFirst(first)) }
            t.prices["all"] = bars.dropFirst(first).map(\.figures.cost)
            if c.only != nil {
                for row in r.rows where row.figures.cost.isFloor {
                    t.priceNotes.append(PanelWords.join([HelperCore.Text.safe(row.title, max: 24), PanelWords.costWords(row.figures.cost)]))
                }
            }
            if r.total.cost.usd == nil { g.total = t; return g }
        }
        if c.by == .total {
            t.lines = [t.whole]
            // The period before, as far along as this one is, so the two can be compared.
            if let p = r.previous, let l = p.line, !l.new.isEmpty, !isCost || !p.figures.cost.isFloor {
                let q = UsageQuery(.custom, from: p.from, to: p.to, by: r.hourly ? .hour : .day, compare: false, zone: r.zone)
                let values = amounts(l), edge = ends.last ?? 1
                if let period = try? UsagePeriod(q, now: r.to), period.bars.count == values.count {
                    let points: [(x: Double, used: Double)] = values.enumerated().map { (Double($0.offset + 1) / Double(values.count) * edge, $0.element) }
                    t.lines.append(.init(id: "before", name: UsageText.before, colour: ProjectInk.others, points: RunningLine.adding(points), role: .compare))
                }
            }
        } else {
            let names = AccountNames.short(fleet.accounts), hues = ChartColours.hues(fleet.accounts, own: Colours.accounts), titles = Dictionary(r.rows.map { ($0.id, $0) }) { a, _ in a }
            let mine = (r.lines ?? []).filter { l in
                guard !l.id.isEmpty else { return false }
                guard isCost, c.only != nil, let cost = titles[l.id]?.figures.cost else { return true }
                // The shared running chart has a single numeric formatter. Keep uncertain prices in the labelled key.
                return cost.usd != nil && (c.drawing != .running || !cost.isFloor)
            }.sorted { amounts($0).reduce(0, +) > amounts($1).reduce(0, +) }
            let inks = c.by == .project ? (tones ?? ProjectTones()).colours(of: mine.map { titles[$0.id] ?? UsageRow(id: $0.id, title: $0.id, figures: .init(), share: 0) }) : [:], sum = all.reduce(0, +)
            let named = mine.map { l -> RunningLine in
                let p = Provider(rawValue: l.id)
                let fallback = titles[l.id]?.title ?? l.id
                let name: String, ink: Color?
                switch c.by {
                case .provider: name = p?.title ?? l.id; ink = p.map { Hue.of($0).solid }
                case .account: name = names[l.id] ?? fallback; ink = hues[l.id]?.solid
                default: name = fallback; ink = inks[l.id]
                }
                return run(l.id, HelperCore.Text.safe(name, max: c.only == nil ? 24 : 14), ink ?? ProjectInk.others, amounts(l))
            }.filter { c.only != nil || $0.total > sum * 0.004 }
            // Names of accounts and projects are long. They may take a second line, so that more of them are told apart.
            t.lines = c.only != nil ? named : GraphWords.fitting(named, rows: c.by == .provider ? 1 : 2) { some in
                var remaining = all
                for l in some {
                    guard let line = mine.first(where: { $0.id == l.id }) else { continue }
                    let used = amounts(line)
                    for i in remaining.indices where used.indices.contains(i) { remaining[i] -= used[i] }
                }
                let rest = run("others", say("Usage.others"), ProjectInk.others, remaining.map { max(0, $0) }, .compare)
                return rest.total > sum * (c.drawing == .running ? 0.01 : 1e-9) ? rest : nil
            } width: { Self.nameWidth($0, c.kind) }
        }
        t.nameLines = c.by == .total ? 1 : GraphWords.rows(t.lines) { Self.nameWidth($0, c.kind) }
        // One stretch of use is a figure, not a course.
        if c.drawing == .running, all.count(where: { $0 > 0 }) < 2 { t.lines = [] }
        t.ticks = c.drawing == .running ? GraphWords.slots(r.bars.map(\.from), hourly: r.hourly, atStart: r.hourly) : GraphWords.slots(t.starts, hourly: r.hourly)
        g.total = t; return g
    }
}

extension PanelChart {
    /// A graph that was just asked for. The week starts as its lines; one that is kept already stays as it was drawn.
    static func fresh(_ k: Kind) -> PanelChart { .init(k, style: k == .week ? .lines : nil) }
}
extension CataloguePanel {
    /// The side that is chosen. A layout with one of the two lists stands on that list's side, and one with neither still says which side its graphs are on.
    func side(macs: Int) -> Group {
        guard macs > 1 else { return .account }
        return shows(.usage) ? grouped(macs: macs) : shows(.macs) ? .mac : group ?? .account
    }
    /// The other side. Where one list is shown the other comes with it, since each side needs both. A layout of graphs alone stays one.
    func turned(to g: Group) -> CataloguePanel {
        var p = self; p.group = g
        if shows(.usage) != shows(.macs) { for s in [Section.usage, .macs] { p.sections = MenuLayout.setting(s, on: true, in: p.sections) } }
        return p
    }
    func graphsByMac(macs: Int) -> Bool { !shows(.usage) && !shows(.macs) && side(macs: macs) == .mac }
    /// The weekly graph that the switch in the menu is about: one that is drawn as lines or rings, else the first of the week.
    var weekSlot: Int? { charts.firstIndex { $0.kind == .week && $0.drawing != .bars } ?? charts.firstIndex { $0.kind == .week } }
    /// How it is drawn. Nil: there is none, or it is the list itself, side by side.
    var weekStyle: PanelChart.Style? { weekSlot.map { charts[$0].drawing }.flatMap { $0 == .bars ? nil : $0 } }
    /// Replace the standard seven-day graph in place. Keep custom graphs and filters intact.
    func drawingWeek(_ s: PanelChart.Style) -> CataloguePanel? {
        var p = self, all = charts
        if let i = weekSlot { all[i].draw(s) }
        else if all == [PanelChart()] { all = [.init(.week, style: s)] }
        else if all.count < 3 { all.insert(.init(.week, style: s), at: 0) }
        else { return nil }
        p.charts = all; return p
    }
    /// The chosen graph that the list of accounts is itself: one limit of every account, side by side. The list has a bar and a figure for each of them already, so nothing stands twice. Nil by Mac, or when that list is not shown.
    func listGraph(macs: Int) -> Int? {
        guard shows(.usage), grouped(macs: macs) != .mac else { return nil }
        return charts.firstIndex { $0.kind.isLimit && $0.drawing == .bars && $0.only == nil && ($0.macs == .all || macs < 2) }
    }
    /// The same layout with another limit in the list. Where a graph is the list, both change together.
    func listing(_ l: PanelChart.List, macs: Int) -> CataloguePanel {
        var p = self, all = charts
        if let i = listGraph(macs: macs) { if l == .first { all.remove(at: i) } else { all[i].select(l == .hours ? .hours : .week) }; p.charts = all }
        p.list = l; return p
    }
}
enum GraphWords {
    static let add = say("Panel.graph.add"), type = say("Panel.graph.type")
    static let weeklyLines = say("Panel.graph.weeklyLines"), weekly = PanelWords.join([kind(.week), type])
    static func style(_ s: PanelChart.Style, for kind: PanelChart.Kind) -> String {
        kind == .week && s == .lines ? say("Panel.graph.weekLines") : style(s)
    }
    static func style(_ s: PanelChart.Style) -> String {
        switch s { case .bars: say("Panel.graph.bars"); case .rings: say("Panel.graph.rings"); case .lines: say("Panel.graph.lines"); case .stacked: say("Panel.graph.stacked"); case .running: say("Usage.running"); case .year: say("Activity.style") }
    }
    static let thisMac = say("Settings.thisMac"), change = say("Panel.graph.change"), noLimit = say("Panel.graph.noLimit"), hide = say("Settings.remove")
    static func kind(_ k: PanelChart.Kind) -> String { switch k { case .off: PanelWords.off; case .week: say("Panel.graph.week"); case .hours: say("Panel.graph.hours"); case .tokens: DashWords.tokens; case .cost: DashWords.cost; case .cpu: say("Charts.mac.cpu") } }
    static func list(_ l: PanelChart.List) -> String { switch l { case .week: kind(.week); case .hours: kind(.hours); case .first: say("Panel.list.first") } }
    /// The title of the graph of limits: which limit, and what the figures are. The list under it may show another one.
    static func column(_ k: PanelChart.Kind, isLeft: Bool) -> String { k == .hours ? isLeft ? say("Panel.graph.column.five.left") : say("Panel.graph.column.five.used") : isLeft ? say("Panel.graph.column.week.left") : say("Panel.graph.column.week.used") }
    static func period(_ c: PanelChart) -> String { c.drawing == .year ? Figures.whole(weeks: PanelChart.weeks) : period(c.period) }
    static func period(_ p: PanelChart.Period) -> String { switch p { case .today: say("Dash.range.today"); case .days7: say("Dash.range.days7"); case .days30: say("Dash.range.days30") } }
    static func split(_ s: PanelChart.Split) -> String { switch s { case .total: UsageText.total; case .provider: say("Settings.byVendor"); case .account: say("Chat.splitBy.account"); case .project: say("Chat.field.project"); case .model: say("Chat.field.model"); case .mac: DashWords.mac } }
    static func value(_ v: Double, _ k: PanelChart.Kind) -> String { k == .cost ? Figures.dollars(v) : Figures.tokens(Int(v.rounded())) }
    /// Which ones are not from now, and the oldest time. Two are named; with more the time is enough.
    static func asOf(_ all: [(name: String, at: Date)], _ now: Date) -> String? {
        all.map(\.at).min().map { let t = PanelWords.when($0, now: now); return all.count < 3 ? DashWords.asOf(PanelWords.list(all.map(\.name)), t) : DashWords.asOf(t) }
    }
    /// As many of the largest as have room for their names, at most four, and the rest together.
    static func fitting(_ all: [RunningLine], rows most: Int, rest: ([RunningLine]) -> RunningLine?, width: (RunningLine) -> CGFloat) -> [RunningLine] {
        for n in stride(from: min(4, all.count), to: 0, by: -1) {
            let some = Array(all.prefix(n)), out = some + (rest(some).map { [$0] } ?? [])
            if n == 1 || rows(out, width: width) <= most { return out }
        }
        return rest([]).map { [$0] } ?? []
    }
    /// How many lines the names take, set one after the other as the chart sets them.
    static func rows(_ all: [RunningLine], room: CGFloat = PanelStore.width - 2 * PanelLook.edge, width: (RunningLine) -> CGFloat) -> Int {
        var n = 1, x: CGFloat = 0
        for w in all.map(width) { if x > 0, x + 12 + w > room { n += 1; x = w } else { x += (x > 0 ? 12 : 0) + w } }
        return n
    }
    /// `atStart`: a running total passes an hour where it begins. A day is named in its middle.
    static func slots(_ dates: [Date], hourly: Bool, atStart: Bool = false, locale: Locale = Figures.locale) -> [RunningChart.Tick] {
        let count = dates.count, step = hourly ? (count <= 3 ? 1 : count <= 7 ? 2 : count <= 13 ? 4 : 6) : count <= 8 ? 1 : 7
        return dates.indices.compactMap { i in
            guard i % step == 0 else { return nil }
            let date = dates[i], format = Date.FormatStyle(locale: locale)
            let label = hourly ? PanelWords.clock(date) : date.formatted(step == 1 ? format.weekday(.abbreviated) : format.day().month(.abbreviated))
            return .init(x: (Double(i) + (atStart ? 0 : 0.5)) / Double(count), text: label)
        }
    }
}
