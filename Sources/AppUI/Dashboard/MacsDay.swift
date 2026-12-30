import SwiftUI
import HelperCore
import HelperFacts

/// One measure of a Mac along the period, smooth, with nothing where nothing was read.
struct DayLine: Equatable, Identifiable {
    var id = "", runs: [[UnitPoint2]] = [], top = 1.0, ticks: [RunningChart.Tick] = [], from = Date.distantPast, to = Date.distantPast, kind = MacDay.Measure.Kind.share, isCount = false
    /// Several lines in one chart: whose it is, and its colour.
    var name = "", ink = Hue.mac.solid, isDashed = false
    /// Free space in GB, and how much of it the person keeps free.
    var isSpace = false, aim: Double?
    /// A word for each step, for what is no number.
    var steps: [String] = []
    /// What the line is drawn through, and where the pointer stands: readings that were made, never a mean of them. So the dot is always at the height of its figure.
    private(set) var curves: [[UnitPoint2]] = []
    /// A count is drawn as levels of whole numbers.
    private(set) var levels: [[CountLevel]] = []
    static let places = 96
    init() {}
    init(id: String, points: [SeriesPoint], from: Date, to: Date, kind: MacDay.Measure.Kind = .share, isCount: Bool = false, steps: [String] = [], hold: TimeInterval = 360) {
        self.id = id; self.from = from; self.to = to; self.kind = kind; self.isCount = isCount; self.steps = steps; ticks = HomeTicks.at(from, to)
        let t = MacTrace(runs: MacTrace.runs(points, from: from, to: to, hold: hold)); guard !t.isEmpty else { return }
        let n = Self.places; var run: [UnitPoint2] = []
        for k in 0..<n {
            let v = (0..<8).compactMap { t.value(at: (Double(k) + (Double($0) + 0.5) / 8) / Double(n)) }
            if let middle = SeriesRules.middle(v) { run.append(.init(x: (Double(k) + 0.5) / Double(n), y: middle)) }
            else if !run.isEmpty { runs.append(run); run = [] }
        }
        // It ends at what is so now, which is what the figure beside it says.
        if let now = t.value(at: 1), run.last?.x ?? 0 > 0.98 { run.append(.init(x: 1, y: now)) }
        if !run.isEmpty { runs.append(run) }
        let peak = runs.joined().map(\.y).max() ?? 0
        top = kind == .heat ? 3 : !steps.isEmpty ? Double(max(1, steps.count - 1)) : isCount ? Self.countTop(peak) : kind == .share ? 100 : max(1, TimeGraph.niceTop(peak))
        if isCount, steps.isEmpty { count(t); top = Self.countTop(levels.joined().map(\.value).max() ?? peak) } else { curves = steps.isEmpty && kind != .heat ? runs.map(Self.calm) : runs }
    }
    /// The free space of a drive. `points` are above what is kept free, as the helper records them.
    init(space s: DriveSpace) {
        self.init(id: "space/\(s.drive)", points: s.points.map { .init(at: $0.at, value: $0.value.map { max(0, $0 + s.keep) }) }, from: s.from, to: s.now, kind: .rate, hold: s.hold)
        isSpace = true; curves = runs; aim = s.keep > 0 ? s.keep : nil; top = TimeGraph.niceTop(max(runs.joined().map(\.y).max() ?? 1, s.keep * 1.3, 1))
    }
    private static func calm(_ r: [UnitPoint2]) -> [UnitPoint2] {
        guard r.count > 6 else { return r }
        let high = r.map(\.y).max()!, low = r.map(\.y).min()!, n = Double(places); var out = [r[0]], i = 1
        while i < r.count - 1 {
            let k = Int(r[i].x * n) / 3; var g: [UnitPoint2] = []; while i < r.count - 1, Int(r[i].x * n) / 3 == k { g.append(r[i]); i += 1 }
            if let y = SeriesRules.representative(g.map(\.y), high: high, low: low) {
                out.append(.init(x: g.reduce(0) { $0 + $1.x } / Double(g.count), y: y))
            }
        }
        return out + [r[r.count - 1]]
    }
    /// The end of the scale for a count: its half is a whole number too.
    /// Always above the highest reading, so that a line of two points does not lie on the uppermost rule.
    static func countTop(_ peak: Double) -> Double { var p = 1.0; while p < 1e9 { if let t = [2, 4, 6, 8, 10, 12, 16, 20].first(where: { $0 * p > peak }) { return t * p }; p *= 10 }; return peak }
    /// The most at work in each hour, and at the end what is so now, for as long as it has been so.
    private mutating func count(_ t: MacTrace) {
        let periods = SeriesRules.hours(from: from, to: to, calendar: .current), all = t.stretches
        let readings = all.lazy.map { (from: $0.from, to: $0.to, value: $0.y) }
        for r in runs {
            guard let a = r.first, let b = r.last else { continue }
            let half = 0.5 / Double(Self.places), x0 = max(0, a.x - half), x1 = b.x > 0.98 ? 1 : min(1, b.x + half)
            var hours = SeriesRules.counts(readings, from: x0, to: x1, hours: periods, fallback: a.y)
            if x1 == 1, let now = t.value(at: 1)?.rounded(), let last = hours.last, last.value != now {
                let since = min(1 - 0.012, max(last.from, all.last { $0.y.map { $0.rounded() != now } ?? true }?.to ?? last.from))
                hours.removeLast()
                // An hour that has only just begun would be a spike. It belongs to the one before, which had the most of both.
                if let before = hours.last, since - last.from < 3 * half { hours[hours.count - 1] = (from: before.from, to: since, value: max(before.value, last.value)) }
                else if since > last.from + 0.004 { hours.append((from: last.from, to: since, value: last.value)) }; hours.append((from: hours.last?.to ?? last.from, to: 1, value: now))
            }
            // What is so now is always wide enough to be seen, also when its hour began a moment ago.
            if x1 == 1, hours.count > 1, hours[hours.count - 1].from > 1 - 0.012, hours[hours.count - 2].from < 1 - 0.024 { hours[hours.count - 2].to = 1 - 0.012; hours[hours.count - 1].from = 1 - 0.012 }
            // A sliver of an hour at either edge belongs to the hour beside it.
            if hours.count > 1, hours[0].to - hours[0].from < half { hours[1].from = hours[0].from; hours[1].value = max(hours[0].value, hours[1].value); hours.removeFirst() }
            curves.append(hours.map { .init(x: $0.to == 1 ? 1 : ($0.from + $0.to) / 2, y: $0.value) })
            levels.append(SeriesRules.joined(hours, make: CountLevel.init))
        }
    }
    /// What the pointer is at: the place itself, so the dot, the figure and the time are one thing.
    func dot(at x: Double) -> UnitPoint2? { place(at: x) }
    /// From where to where each stretch was read.
    var spans: [ClosedRange<Double>] { curves.indices.map { i in levels.indices.contains(i) ? levels[i][0].from...levels[i].last!.to : curves[i][0].x...curves[i][curves[i].count - 1].x } }
    static func silences(_ all: [DayLine]) -> [ClosedRange<Double>] {
        SeriesRules.silences(all.flatMap(\.spans), places: places)
    }
    /// The corners of one stretch, for the dot that rides along it in a replay.
    func course(_ i: Int) -> [UnitPoint2] { levels.indices.contains(i) ? levels[i].flatMap { [UnitPoint2(x: $0.from, y: $0.value), .init(x: $0.to, y: $0.value)] } : curves[i] }
    /// Its end in a replay, on this scale.
    func head(_ top: Double) -> ReplayHead { .init(runs: curves.indices.map { course($0).map { .init(x: $0.x, y: min(1, $0.y / top)) } }, colour: ink, isSmooth: levels.isEmpty, stays: false) }
    /// The shape of one stretch, on this scale.
    func shape(_ i: Int, top: Double, isArea: Bool = false) -> SmoothLine { levels.indices.contains(i) ? .init(levels: levels[i], top: top, isArea: isArea) : .init(curves[i].map { .init(x: $0.x, y: min(1, $0.y / top)) }, isArea: isArea) }
    /// A line of a few minutes says less than its figure.
    var isEnough: Bool { runs.joined().count >= Self.places / 10 }
    var stops: [Double] { curves.joined().map(\.x) }
    /// The place on the line nearest to the pointer. nil in a silence.
    func place(at x: Double) -> UnitPoint2? {
        let edge = 1 / Double(Self.places)
        return curves.enumerated().first { i, c in let a = levels.indices.contains(i) ? levels[i][0].from : c[0].x, b = levels.indices.contains(i) ? levels[i].last!.to : c[c.count - 1].x; return a - edge < x && x < b + edge }?.element.min { abs($0.x - x) < abs($1.x - x) }
    }
    func value(at x: Double) -> Double? { place(at: x)?.y }
    /// What it is now. nil when the last reading is too long ago.
    var now: Double? { curves.last?.last.flatMap { $0.x > 0.98 ? $0.y : nil } }
    func words(_ v: Double) -> String {
        if !steps.isEmpty { return steps[min(steps.count - 1, max(0, Int(v.rounded())))] }
        if isSpace { return F.bytes(v) }
        if isCount { return Figures.number(Int(v.rounded())) }
        return switch kind { case .share: DashWords.percent(v); case .rate: DashWords.rate(v); case .heat: W.t("mac.heat.\(min(3, max(0, Int(v.rounded()))))") }
    }
    /// A count is that of its whole hour.
    func time(_ x: Double) -> String {
        if isCount, steps.isEmpty, let i = place(at: x)?.x, to.timeIntervalSince(from) < 90000, i < 1 { let h = Calendar.current.dateInterval(of: .hour, for: from.addingTimeInterval(i * to.timeIntervalSince(from))); if let h { return "\(PanelWords.clock(h.start))\u{2013}\(PanelWords.clock(h.end))" } }
        let d = from.addingTimeInterval(x * to.timeIntervalSince(from)); return to.timeIntervalSince(from) < 90000 ? PanelWords.clock(d) : PanelWords.when(d, now: to)
    }
}
/// Which Mac has which colour in a chart: its place in the owner's order, never its rank. Slate first, then green, blue and violet that no project and no provider has, told apart by their hue and not only by how light they are. After five they come again with a broken line and a ring for a dot, so ten Macs are told apart without pointing.
enum MacInk {
    /// Found by search: any two are at least 0.11 apart in OKLab, and at least 0.1 from every colour of a project or a provider.
    static let inks: [(light: UInt32, dark: UInt32)] = [(0x64707D, 0x9AA4B0), (0x109371, 0x49E2B2), (0x144097, 0x377EE3), (0x8370C7, 0xB4A2F6), (0x8AA0AE, 0x61717F)]
    private static let all: [Color] = [Hue.mac.solid] + inks.dropFirst().map { Look.dynamic($0.light, $0.dark) }
    static func colour(_ i: Int) -> Color { all[((i % all.count) + all.count) % all.count] }
    static func isDashed(_ i: Int) -> Bool { i >= all.count }
}
extension DayLine {
    func stroke(_ width: CGFloat) -> StrokeStyle { .init(lineWidth: width, lineCap: .round, lineJoin: .round, dash: isDashed ? [width * 3, width * 2.6] : []) }
}
/// Hours of which nothing is known: quiet ground and no line. The word that says so stands over the plot (`SilenceWords`). In a replay they come when their time does.
struct Silences: View {
    let all: [ClosedRange<Double>], cursor: ChartCursor
    /// Those a replay has reached. At rest all of them.
    static func reached(_ all: [ClosedRange<Double>], _ at: Double?) -> [ClosedRange<Double>] { at.map { x in all.filter { $0.lowerBound <= x + 1e-9 } } ?? all }
    var body: some View {
        GeometryReader { g in ForEach(Self.reached(all, cursor.replay.at), id: \.lowerBound) { s in Rectangle().fill(.primary.opacity(0.05)).frame(width: (s.upperBound - s.lowerBound) * g.size.width).offset(x: s.lowerBound * g.size.width) } }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
/// A band without a word is taken for a fault of the drawing. It stands in a line of its own over the plot, where no line and no rule can touch it, with its middle over the band and all of it inside the plot.
struct SilenceWords: View {
    let all: [ClosedRange<Double>], cursor: ChartCursor
    static let high: CGFloat = 16
    var body: some View {
        if !all.isEmpty {
            GeometryReader { g in ForEach(Self.words(Silences.reached(all, cursor.replay.at), MacsWords.noReadings, in: g.size.width), id: \.x) { w in Text(MacsWords.noReadings).font(ChartType.axis).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize().position(x: w.x, y: Self.high / 2 - 2) } }
                .frame(height: Self.high).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    struct Word: Equatable { var x: CGFloat, width: CGFloat }
    /// The widest band first. One whose word would touch another's is too near to need its own.
    static func words(_ all: [ClosedRange<Double>], _ t: String, in width: CGFloat) -> [Word] {
        var out: [Word] = []; guard width > 60 else { return [] }; let w = ChartType.small(t)
        for s in all.sorted(by: { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }) {
            let x = min(width - w / 2, max(w / 2, (s.lowerBound + s.upperBound) / 2 * width))
            if !out.contains(where: { abs($0.x - x) < ($0.width + w) / 2 + 6 }) { out.append(.init(x: x, width: w)) }
        }
        return out
    }
}

/// The day of one Mac, or of all of them on one scale. Shares are lines in one plot with their names at their ends. Agents are whole numbers that often meet, so each Mac has its own row there.
struct DayLineChart: View {
    let lines: [DayLine], name: String, cursor: ChartCursor; var height: CGFloat = 150, id = "home.mac"
    /// A click on a name.
    var pick: ((String) -> Void)?
    @Environment(\.cardFills) private var fills
    @State private var pointed: String?
    init(line: DayLine, name: String, cursor: ChartCursor, height: CGFloat = 150, id: String = "home.mac") { lines = [line]; self.name = name; self.cursor = cursor; self.height = height; self.id = id }
    init(lines: [DayLine], name: String, cursor: ChartCursor, height: CGFloat = 190, id: String = "home.macs", pick: ((String) -> Void)?) { self.lines = lines; self.name = name; self.cursor = cursor; self.height = height; self.id = id; self.pick = pick }

    private func dim(_ l: DayLine) -> Double { pointed == nil || pointed == l.id ? 1 : 0.15 }
    private var top: Double { lines.map(\.top).max() ?? 1 }
    private var stops: [Double] { Array(Set(lines.flatMap(\.stops))).sorted() }
    var isRows: Bool { lines.count > 1 && lines.allSatisfy { $0.isCount && $0.steps.isEmpty } }
    /// So that nothing that comes in meanwhile disturbs a replay.
    var body: some View { Held(cursor: cursor, value: self) { v in if v.isRows { v.rows } else { v.plot } } }
    private func input(_ first: DayLine) -> ChartInput {
        .init(cursor: cursor, stops: stops, marks: first.ticks.map(\.x), question: name, finding: PanelWords.join(lines.map { said($0, nil) }), say: { x in PanelWords.join([first.time(x)] + lines.map { said($0, x) }) }, sayRange: nil, track: .init(stops: stops, fills: true))
    }
    @ViewBuilder private var plot: some View {
        if let first = lines.first {
            let isOne = lines.count == 1, top = top, marks = [0, 0.5, 1].map { PlotMark(y: $0, text: first.words(top * $0)) }, scale = max(24, PlotRules.gutter(marks)), hasGap = lines.contains { $0.curves.count > 1 }
            let ends = isOne ? 0 : min(240, (lines.map { ChartType.width($0.name) + 7 + max(ChartType.width(first.words(top)), hasGap ? ChartType.width(DashWords.notRead) : 0) }.max() ?? 0) + 30)
            let silent = DayLine.silences(lines)
            Opens(id: id) { o in VStack(alignment: .leading, spacing: 6) {
                SilenceWords(all: silent, cursor: cursor).padding(.bottom, -6)
                ZStack {
                    Silences(all: silent, cursor: cursor); PlotRules(marks: marks, gutter: scale)
                    if let aim = first.aim, isOne { GeometryReader { g in Rectangle().fill(ChartInk.aim.opacity(0.6)).frame(height: 1).position(x: g.size.width / 2, y: g.size.height * (1 - min(1, aim / top))) }.accessibilityHidden(true) }
                    ReplayPlot(cursor: cursor, heads: { lines.map { $0.head(top) } }, label: first.time) {
                        ZStack { ForEach(lines.reversed()) { l in ForEach(l.curves.indices, id: \.self) { i in
                            if isOne { l.shape(i, top: top, isArea: true).fill(LinearGradient(colors: [l.ink.opacity(0.22), l.ink.opacity(0.02)], startPoint: .top, endPoint: .bottom)) }
                            l.shape(i, top: top).stroke(l.ink, style: l.stroke(2.25)).opacity(dim(l))
                        } } }.modifier(Uncovered(o: o))
                    }
                    if !o.isThere, !cursor.replay.isOn { Riding(o: o, heads: lines.map { $0.head(top) }).transition(.identity) }
                    DayDots(lines: lines, top: top, cursor: cursor, pointed: pointed).takesOver(o)
                }
                .frame(minHeight: height, idealHeight: height, maxHeight: fills ? 340 : height)
                .modifier(input(first)).zIndex(1)
                .overlay(alignment: .topTrailing) { if !isOne { GeometryReader { g in DayNames(lines: lines, top: top, height: g.size.height, cursor: cursor, pointed: $pointed, pick: pick) }.frame(width: ends).offset(x: ends).follows(o) } }
                DayTimes(line: first, cursor: cursor, saysPointed: !isOne)
            } }
            .padding(.trailing, ends).padding(.leading, scale).moves(value: lines.map(\.id) + [first.kind == .share ? "" : "\(first.kind)"])
        }
    }

    // MARK: A row for each Mac

    private static let gutter: CGFloat = 32
    /// As wide as the longest name with its figure, up to the width of two ordinary ones.
    private var names: CGFloat { min(210, max(110, (lines.map { ChartType.width($0.name) }.max() ?? 0).rounded(.up) + 44)) }
    /// High enough that one agent more is a step the eye sees. Many Macs have a little less each.
    static func rowSize(_ n: Int) -> (high: CGFloat, apart: CGFloat) { (n >= 6 ? 32 : 44, 12) }
    /// The most that worked at once in the period, and at least four, so one agent alone does not fill a row.
    static func rowTop(_ lines: [DayLine]) -> Double { max(4, lines.flatMap { $0.levels.joined().map(\.value) }.max() ?? 0) }
    private var high: CGFloat { Self.rowSize(lines.count).high }
    private var apart: CGFloat { Self.rowSize(lines.count).apart }
    /// Where a share of a row's own height is in the whole of them, for the dots of a replay.
    private func place(_ k: Int, _ y: Double) -> Double { let all = Double(lines.count) * Double(high + apart) - Double(apart); return 1 - (Double(k) * Double(high + apart) + Double(high) * (1 - min(1, y / Self.rowTop(lines)))) / all }
    @ViewBuilder private var rows: some View {
        if let first = lines.first {
            let top = Self.rowTop(lines), high = high, step = high + apart, heads = lines.enumerated().map { k, l in ReplayHead(runs: l.curves.indices.map { l.course($0).map { .init(x: $0.x, y: place(k, $0.y)) } }, colour: l.ink, isSmooth: false, stays: false) }, gutter = max(Self.gutter, PlotRules.gutter([.init(y: 1, text: first.words(top))]))
            let silent = DayLine.silences(lines), hasAll = lines.count < 6
            Opens(id: id) { o in VStack(alignment: .leading, spacing: 6) {
                SilenceWords(all: silent, cursor: cursor).padding(.leading, names + gutter).padding(.bottom, -6)
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: apart) { ForEach(lines) { l in RowName(line: l, cursor: cursor, pointed: $pointed, pick: pick).frame(width: names, height: high) } }
                    ZStack(alignment: .topLeading) {
                        // The hours in which no Mac was read are one band through all rows. A Mac that was away alone has only no line there.
                        Silences(all: silent, cursor: cursor)
                        // The same scale for every row, both its ends at the lines they are. Where rows are many and low it stands once, at the first.
                        ForEach(Array(lines.enumerated()), id: \.element.id) { k, l in PlotRules(marks: [.init(y: 0, text: hasAll || k == 0 ? first.words(0) : ""), .init(y: 0.5), .init(y: 1, text: hasAll || k == 0 ? first.words(top) : "")], gutter: gutter).frame(height: high).offset(y: CGFloat(k) * step) }
                        ReplayPlot(cursor: cursor, heads: { heads }, label: first.time) {
                            ZStack(alignment: .topLeading) { ForEach(Array(lines.enumerated()), id: \.element.id) { k, l in
                                ZStack { ForEach(l.curves.indices, id: \.self) { i in l.shape(i, top: top, isArea: true).fill(l.ink.opacity(0.22)); l.shape(i, top: top).stroke(l.ink, style: .init(lineWidth: 1.75, lineCap: .butt, lineJoin: .round)) } }.frame(height: high).offset(y: CGFloat(k) * step).opacity(dim(l))
                            } }.frame(maxHeight: .infinity, alignment: .top).modifier(Uncovered(o: o))
                        }
                        if !o.isThere, !cursor.replay.isOn { Riding(o: o, heads: heads, size: 5).transition(.identity) }
                        RowDots(lines: lines, cursor: cursor, place: place).takesOver(o)
                    }
                    .frame(height: CGFloat(lines.count) * step - apart)
                    .modifier(input(first)).padding(.leading, gutter)
                }.zIndex(1)
                DayTimes(line: first, cursor: cursor).padding(.leading, names + gutter)
            } }
            .padding(.top, 6).moves(value: lines.map(\.id))
        }
    }
    private func said(_ l: DayLine, _ x: Double?) -> String { let v = (x.map { l.value(at: $0) } ?? l.now).map(l.words) ?? (x == nil ? DashWords.unknown : DashWords.notRead); return l.name.isEmpty ? v : "\(l.name) \(v)" }
}
/// A Mac and how many work there now, or worked there where the pointer is. A click opens the Mac.
private struct RowName: View {
    let line: DayLine, cursor: ChartCursor
    @Binding var pointed: String?
    let pick: ((String) -> Void)?
    var body: some View {
        let l = line, at = cursor.at, v = at == nil ? l.now : l.value(at: at!)
        Button { pick?(l.id) } label: {
            HStack(spacing: 6) {
                Text(l.name).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                if let v { Text(l.words(v)).fontWeight(.semibold).monospacedDigit().fixedSize() } else { Text(at == nil ? "\u{2013}" : DashWords.notRead).foregroundStyle(PanelLook.quiet).fixedSize() }
            }
            .font(ChartType.small).frame(maxHeight: .infinity).contentShape(.rect)
        }
        .buttonStyle(.plain).opacity(pointed == nil || pointed == l.id ? 1 : 0.4).help(l.name)
        .onHover { h in Motion.run(Motion.quick) { if h { pointed = l.id } else if pointed == l.id { pointed = nil } } }.accessibilityHidden(true)
    }
}
/// Each row ends in a dot at now, so the figure at its left belongs to it. Under the pointer there is one upright through all rows, and the dot is at the height of its figure there.
private struct RowDots: View {
    let lines: [DayLine], cursor: ChartCursor, place: (Int, Double) -> Double
    var body: some View {
        if let x = cursor.pointed { GeometryReader { g in
            Rectangle().fill(ChartInk.aim.opacity(0.5)).frame(width: 1).offset(x: (lines.lazy.compactMap { $0.place(at: x)?.x }.first ?? x) * g.size.width - 0.5)
            ForEach(Array(lines.enumerated()), id: \.element.id) { k, l in if let p = l.dot(at: x) { EndDot(colour: l.ink, ring: 0, size: 7).position(x: p.x * g.size.width, y: (1 - place(k, p.y)) * g.size.height) } }
        }.allowsHitTesting(false) }
        else if !cursor.replay.isOn { GeometryReader { g in ForEach(Array(lines.enumerated()), id: \.element.id) { k, l in if let v = l.now { Circle().fill(l.ink).frame(width: 5, height: 5).position(x: g.size.width, y: (1 - place(k, v)) * g.size.height) } } }.allowsHitTesting(false) }
    }
}
/// The times under a plot. With several lines the pointer's own time takes the place of those near it, since no figure above says it.
private struct DayTimes: View {
    /// `saysPointed`: no figure above says the time of the pointer. `replays`: the plot over it is the one a replay runs in.
    let line: DayLine, cursor: ChartCursor; var saysPointed = true, replays = true
    var body: some View {
        GeometryReader { g in ZStack(alignment: .topLeading) {
            let w = g.size.width, at = saysPointed ? cursor.pointed : nil, here = at.map { line.time($0) }, left = { (x: Double, t: String) -> CGFloat in let tw = ChartType.width(t); return min(max(0, x * w - tw / 2), max(0, w - tw)) }
            ForEach(line.ticks, id: \.x) { t in
                let isUnder = at.map { abs(left(t.x, t.text) - left($0, here ?? "")) < ChartType.width(here ?? "") + 8 } ?? false
                Text(t.text).foregroundStyle(PanelLook.quiet).opacity(isUnder ? 0 : 1).fixedSize().clearsHead(replays ? cursor : nil).offset(x: left(t.x, t.text))
            }
            if let at, let here { Text(here).fixedSize().offset(x: left(at, here)) }
        }.font(ChartType.small).monospacedDigit() }.frame(height: 16).headRoom().accessibilityHidden(true)
    }
}
/// Where the lines are, now or at the pointer. A replay has dots of its own.
private struct DayDots: View {
    let lines: [DayLine], top: Double, cursor: ChartCursor, pointed: String?
    var body: some View {
        if !cursor.replay.isOn { GeometryReader { g in
            if let x = cursor.pointed { Rectangle().fill(ChartInk.aim.opacity(0.5)).frame(width: 1).offset(x: (lines.lazy.compactMap { $0.place(at: x)?.x }.first ?? x) * g.size.width - 0.5) }
            let spots = lines.map { l in cursor.pointed.map { l.dot(at: $0) } ?? l.curves.last?.last.flatMap { $0.x > 0.98 ? $0 : nil } }, rings = EndDot.rings(spots.map { $0.map { CGFloat(1 - min(1, $0.y / top)) * g.size.height } })
            ForEach(EndDot.order(rings).map { (k: $0, l: lines[$0]) }, id: \.l.id) { k, l in
                if let p = spots[k] { EndDot(colour: l.ink, ring: rings[k], isOpen: l.isDashed).position(x: p.x * g.size.width, y: (1 - min(1, p.y / top)) * g.size.height).opacity(pointed == nil || pointed == l.id ? 1 : 0.15) }
            }
        }.allowsHitTesting(false) }
    }
}
/// Each name beside where its line ends, with the colour of it and its value now or at the pointer.
private struct DayNames: View {
    let lines: [DayLine], top: Double, height: CGFloat, cursor: ChartCursor
    @Binding var pointed: String?
    let pick: ((String) -> Void)?
    var body: some View {
        let want = lines.map { l in (1 - CGFloat(min(1, (l.curves.last?.last?.y ?? 0) / top))) * height }, y = RunningChart.spread(want, gap: 20, in: height), at = cursor.at
        ZStack(alignment: .topLeading) {
            RidingNames(replay: cursor.replay, rest: y, heads: lines.map { $0.head(top) }, height: height) { k in
                let l = lines[k], v = at == nil ? l.now : l.value(at: at!)
                Button { pick?(l.id) } label: {
                    HStack(spacing: 5) {
                        Circle().strokeBorder(l.ink, lineWidth: l.isDashed ? 1.5 : EndDot.mark / 2).frame(width: EndDot.mark, height: EndDot.mark)
                        Text(l.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                        Text(v.map(l.words) ?? (at == nil ? "\u{2013}" : DashWords.notRead)).foregroundStyle(at == nil || cursor.replay.isOn ? PanelLook.quiet : .primary).monospacedDigit().fixedSize()
                    }
                    .font(ChartType.small).frame(height: 18).contentShape(.rect)
                }
                .buttonStyle(.plain).opacity(pointed == nil || pointed == l.id ? 1 : 0.4).help(l.name)
                .onHover { h in Motion.run(Motion.quick) { if h { pointed = l.id } else if pointed == l.id { pointed = nil } } }
                .padding(.leading, EndDot.lead).offset(y: -9)
            }
        }.accessibilityHidden(true)
    }
}

/// What was in the way of one more agent, one smooth line for each thing on the same hours. A click opens it in the chart above.
struct DayRows: View {
    struct Row: Equatable, Identifiable { var id: String, name: String, value: String, line: DayLine }
    let finding: Finding, question: String, rows: [Row], cursor: ChartCursor, picked: String?
    /// Those that the chart above can show. The others are only read, and are no buttons.
    var canPick: (String) -> Bool = { _ in true }
    let pick: (String) -> Void
    var body: some View {
        let names = min(170, rows.map { ChartType.width($0.name) }.max() ?? 0), values = min(150, rows.flatMap { r in [r.value] + [r.line.words(r.line.top)] }.map(ChartType.width).max() ?? 0), x = cursor.at
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) { Text(finding.title).font(.system(size: 13, weight: .medium)); Text(finding.under).font(ChartType.small).foregroundStyle(PanelLook.quiet) }.fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { r in DayRow(row: r, names: names, values: values, cursor: cursor, isChosen: picked == r.id, press: canPick(r.id) ? { pick(r.id) } : nil) }
                if let l = rows.first?.line { DayTimes(line: l, cursor: cursor, replays: false).padding(.leading, names + 22).padding(.trailing, values + 22) }
            }
            .padding(.horizontal, -8)
        }
        .accessibilityElement(children: .contain).accessibilityLabel(question)
    }
}
private struct DayRow: View {
    let row: DayRows.Row, names: CGFloat, values: CGFloat, cursor: ChartCursor, isChosen: Bool, press: (() -> Void)?
    @State private var isUnder = false
    var body: some View {
        if let press {
            Button(action: press) { line }.buttonStyle(.plain).onHover { isUnder = $0 }
                .accessibilityElement(children: .ignore).accessibilityLabel(row.name).accessibilityValue(row.value).accessibilityHint(DashWords.showsGraph).accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        } else { line.accessibilityElement(children: .ignore).accessibilityLabel(row.name).accessibilityValue(row.value) }
    }
    private var line: some View {
        let l = row.line, x = cursor.at
        return
            HStack(spacing: 14) {
                Text(row.name).lineLimit(1).frame(width: names, alignment: .leading)
                ZStack(alignment: .bottom) {
                    ForEach(l.curves.indices, id: \.self) { i in
                        l.shape(i, top: l.top, isArea: true).fill(l.ink.opacity(0.14)); l.shape(i, top: l.top).stroke(l.ink, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                    PlotRules(marks: [.init(y: 0)])
                    if x != nil { DayDots(lines: [l], top: l.top, cursor: cursor, pointed: nil) }
                }
                .frame(maxWidth: .infinity).frame(height: 26)
                .overlay { GeometryReader { g in Color.clear.contentShape(.rect).onContinuousHover { h in let at: Double? = if case .active(let p) = h { min(1, max(0, p.x / g.size.width)) } else { nil }; if cursor.preview != at { cursor.preview = at } } } }
                Text(x.map { l.value(at: $0).map(l.words) ?? "\u{2013}" } ?? row.value).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).frame(width: values, alignment: .trailing)
            }
            .font(ChartType.small).padding(.horizontal, 8).padding(.vertical, 5).background { RowGround(isChosen: isChosen, isUnder: isUnder) }.contentShape(.rect)
    }
}
