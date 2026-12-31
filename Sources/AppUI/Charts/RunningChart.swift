import SwiftUI
import AppKit
import os

/// One running total. Times are shares of the period, values are what had been used by then.
struct RunningLine: Identifiable, Equatable {
    enum Role { case main, compare }      // compare: last week, or "others". Grey, thinner, and not in the sum
    var id: String, name: String, colour: Color, points: [UnitPoint2], role = Role.main, isDashed = false      // dashed: what is not known
    /// Fewer of the same readings, for the drawing alone, where there are so many that each would be a step. What is said is always read from all of them.
    var few: [UnitPoint2]?
    /// From here on it can still rise: the day or hour that is not over. Drawn dashed.
    var openFrom: Double?
    var drawn: [UnitPoint2] { few ?? points }
    /// Adds up what each stretch used, from a zero at the start.
    static func adding(_ parts: [(x: Double, used: Double)], from x0: Double = 0) -> [UnitPoint2] {
        var t = 0.0; return [.init(x: x0, y: 0)] + parts.sorted { $0.x < $1.x }.map { t += max(0, $0.used); return .init(x: $0.x, y: t) }
    }
    /// The reading at or before a place. Never a value of the curve.
    func reading(at x: Double) -> Double { points.last { $0.x <= x + 1e-9 }?.y ?? 0 }
    var total: Double { points.last?.y ?? 0 }
    /// At most `most` of the readings, and one or two more where many places must be kept, evenly over the time: the last one of each stretch. The first, the last and what had been used at the `keep` places are always among them, so the curve is smooth and still goes through true figures.
    static func thin(_ p: [UnitPoint2], most: Int = 28, keep: [Double] = []) -> [UnitPoint2] {
        guard p.count > most, let a = p.first, let z = p.last, z.x > a.x else { return p }
        func total(_ x: Double) -> Double { p.last { $0.x <= x + 1e-9 }?.y ?? a.y }
        let must = Array(Set(keep.filter { $0 > a.x && $0 < z.x })).sorted().map { UnitPoint2(x: $0, y: total($0)) }, room = max(4, most - 2 - must.count), step = (z.x - a.x) / Double(room)
        // One that stands close before another would only bend the line there.
        var out = [a] + must + [z]
        for k in 1..<room { let x = a.x + step * Double(k); if !out.contains(where: { abs($0.x - x) < step * 0.6 }) { out.append(.init(x: x, y: total(x))) } }
        return out.sorted { $0.x < $1.x }
    }
}
/// Colours that belong to projects, chats and Macs: apart from each other, also with red-green blindness, and from the providers. Kept with the thing, never given by rank.
enum ProjectInk {
    /// Green, rose, gold, blue, violet. Found by search, not by eye: any two of them are at least 0.19 apart in OKLab, and 0.09 for red-green blind eyes.
    static let inks: [(light: UInt32, dark: UInt32)] = [(0x28730C, 0x8CCB1E), (0xC24A6C, 0xD9559A), (0xBC8700, 0xC98500), (0x039BC6, 0x1BADD8), (0x6C15B5, 0x8760F2)]
    /// Teal, brown, indigo: found in the same way, for the rows of a table after the first five. They are nearer to each other, so a chart with few lines never needs them.
    private static let more: [(light: UInt32, dark: UInt32)] = [(0x2E8084, 0x0ACCA5), (0xA8480F, 0xEAA081), (0x005DFF, 0x7291FF)]
    private static let all: [Color] = inks.map { Look.dynamic($0.light, $0.dark) }, wide: [Color] = all + more.map { Look.dynamic($0.light, $0.dark) }
    /// The eight, and after them the same eight paler, and paler again. None of them is the grey of what has no name.
    private static func further(_ i: Int) -> Color { let c = wide[i % wide.count], n = i / wide.count; return n == 0 ? c : c.mix(with: Look.ground, by: n == 1 ? 0.4 : 0.6) }
    static func colour(_ i: Int) -> Color { all[((i % all.count) + all.count) % all.count] }
    static let others = Look.dynamic(0x888E97, 0x8B9199)      // solid, so that nothing shows through its dot
    /// Each thing keeps the colour made from its id. Only when two on one chart meet does the later one move on. After five there are others, in turn.
    static func of(_ ids: [String]) -> [String: Color] {
        var taken: Set<Int> = [], out: [String: Color] = [:]; let first = ids.prefix(all.count)
        for (k, id) in ids.enumerated() where k >= first.count { out[id] = further(k) }
        for id in first { var i = Int(id.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 } % UInt64(all.count)); if taken.count < all.count { while taken.contains(i) { i = (i + 1) % all.count } }; taken.insert(i); out[id] = all[i] }
        return out
    }
}

/// The first view of everything that adds up: a large figure, and smooth running totals with their names at their ends.
/// The pointer changes the figure, the caption and the values beside the names. Nothing floats over the lines.
struct RunningChart: View {
    struct Tick: Equatable { var x: Double, text: String }
    /// `caption`: what the figure is, in a few words. `question` and `finding` are for VoiceOver.
    /// `replayCaption`: what stands there in a replay instead of the time, which its pill says.
    let id: String, lines: [RunningLine], caption: String, ticks: [Tick], question: String, finding: String
    /// `showsReplay`: false where the place around it has its own `ReplayButton(cursor:)`. `nameLines`: lines of names above a narrow plot, 22 each, out of its height. nil: as many as the names need.
    var replayCaption: String?
    var height: CGFloat = 200, showsFigure = true, showsReplay = true, nameLines: Int?
    /// A single reported hour has both a known start and a measured end, even at 00:02.
    var showsSingleInterval = false
    /// `isCount`: whole things, so no step between two of them. `gutter`: room for the values at the left that is the same as in the chart above or below. `showsNames`: false where the line's name and value stand beside the chart. `namesAbove`: over the plot also where there is room at the right.
    var isCount = false, gutter: CGFloat = 0, showsNames = true, namesAbove = false
    let figure: (Double) -> String, time: (Double) -> String
    var pick: ((String) -> Void)?
    /// What a line says at a place where its value alone would mislead: a cost that is not known. nil: the figure.
    var reading: ((RunningLine, Double) -> String?)?
    /// What happened, as dots that stand on the first line. With them the line has no dot of its own at rest.
    var marks: [Mark] = []
    /// What stands between the plot and its times, on the same width and under the same thread.
    var under: Under?
    struct Mark { var x: Double, dot: AnyView }
    struct Under { var height: CGFloat, view: (CGFloat, Double?) -> AnyView }
    let cursor: ChartCursor
    var zoom: ChartZoom?
    private var viewport: TimeViewport { zoom?.viewport ?? TimeViewport() }
    @State private var pointed: String?

    /// Fewer than three readings, or under a tenth of the period: the figure alone says it.
    static func isEnough(_ l: [RunningLine], singleInterval: Bool = false) -> Bool {
        l.contains { line in
            guard line.role == .main, let first = line.points.first, let last = line.points.last else { return false }
            return singleInterval ? last.x > first.x : line.points.count >= 3 && last.x - first.x >= 0.1
        }
    }
    /// Between the names above a narrow plot and the value of its highest rule.
    static let air: CGFloat = 8
    /// How many lines the names take when they stand above the plot. Counted with the final values, which are the longest.
    static func nameRows(_ l: [RunningLine], _ figure: (Double) -> String, in width: CGFloat) -> Int {
        var rows = 1, x: CGFloat = 0
        for w in l.map({ min(width, ChartType.width($0.name) + ChartType.width(figure($0.total)) + 18) }) { if x > 0, x + 12 + w > width { rows += 1; x = w } else { x += (x > 0 ? 12 : 0) + w } }
        return rows
    }
    /// The widest figure on the way, so that no name is cut in a replay: "178K" is wider than "40M". A dozen places tell it.
    static func widest(_ l: RunningLine, _ figure: (Double) -> String) -> CGFloat { stride(from: 0, to: l.points.count, by: max(1, l.points.count / 12)).map { ChartType.width(figure(l.points[$0].y)) }.max() ?? 0 }
    /// Between the names above a narrow plot and its highest value.
    static let underNames: CGFloat = 10
    /// The end of the scale: a round step, three, four or five times, whichever leaves the least air above the line. A low plot has room for two steps only.
    static func scale(_ peak: Double, height: CGFloat = 200, isCount: Bool = false) -> (top: Double, steps: Int) {
        guard peak > 0 else { return (1, isCount ? 1 : 2) }
        return (height < 90 ? [2] : height < 110 ? [3, 4] : [3, 4, 5]).map { n -> (top: Double, steps: Int) in
            let raw = peak * 1.02 / Double(n), p = pow(10, floor(log10(raw))), step = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].map { $0 * p }.first { $0 >= raw - 1e-12 && (!isCount || $0 >= 1 && $0 == $0.rounded()) } ?? 10 * p
            return (step * Double(n), n)
        }.min { $0.top < $1.top }!
    }
    private var mains: [RunningLine] { lines.filter { $0.role == .main } }
    private func sum(_ x: Double?) -> Double { (mains.isEmpty ? lines : mains).reduce(0) { $0 + (x.map($1.reading) ?? $1.total) } }
    private var stops: [Double] { Array(Set(lines.flatMap { $0.points.map(\.x) } + marks.map(\.x))).sorted() }

    /// So that nothing that comes in meanwhile disturbs a replay.
    var body: some View { Held(cursor: cursor, value: self) { $0.chart } }
    /// To now, not to the end of the period before. Its readings are at other times and have no moment of their own.
    private var track: ReplayTrack? { .init(stops: (mains.isEmpty ? lines : mains).flatMap { $0.points.map(\.x) }) }
    @ViewBuilder private var chart: some View {
        let stops = stops, at = cursor.at.map { x in stops.last { $0 <= x + 1e-9 } ?? stops.first ?? 0 }
        VStack(alignment: .leading, spacing: 14) {
            if showsFigure {
                VStack(alignment: .leading, spacing: 2) {
                    // Under the pointer the digits follow at once; only a new reading rolls.
                    if let at { Text(figure(sum(at))).font(ChartType.figure).monospacedDigit() } else { CountingText(figure(sum(nil)), value: sum(nil)).font(ChartType.figure) }
                    Text(cursor.replay.isOn ? replayCaption ?? cursor.at.map(time) ?? caption : at.map(time) ?? caption).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1)
                }.accessibilityHidden(true).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .bottomTrailing) { if showsReplay { ReplayButton(cursor: cursor).offset(y: 6) } }
            }
            if Self.isEnough(lines, singleInterval: showsSingleInterval) {
                Opens(id: id) { o in GeometryReader { g in plot(g.size.width, at, stops, o) } }.frame(height: height + 22 + (under.map { $0.height + 8 } ?? 0))
                    // Without a figure above: under the names at the ends, and beside those over a narrow plot.
                    .overlay { if showsReplay, !showsFigure { GeometryReader { g in let isNarrow = g.size.width < 420; ReplayButton(cursor: cursor).offset(y: isNarrow ? -3 : 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isNarrow ? .topTrailing : .bottomTrailing) } } }
            }
        }
    }
    private func plot(_ width: CGFloat, _ at: Double?, _ stops: [Double], _ o: Opening) -> some View {
        let isReplay = cursor.replay.isOn, mark = isReplay ? nil : at, isNarrow = width < 420 || !showsNames || namesAbove, lead = EndDot.lead + EndDot.mark + 6, values = lines.map { figure($0.total) }, side = isNarrow ? 0 : min(width * 0.4, (zip(lines, values).map { ChartType.width($0.name) + max(ChartType.width($1), Self.widest($0, figure)) + 7 }.max() ?? 0) + lead)
        let rows = !showsNames ? 0 : isNarrow ? nameLines ?? Self.nameRows(lines, figure, in: width) : 0, air = rows == 0 ? 0 : height - 22 * CGFloat(rows) >= 90 ? Self.underNames : Self.air, h = height - 22 * CGFloat(rows) - air, scale = Self.scale(lines.map(\.total).max() ?? 1, height: h, isCount: isCount), top = scale.top
        let rules = (0...scale.steps).map { k in PlotMark(y: Double(k) / Double(scale.steps), text: figure(top * Double(k) / Double(scale.steps))) }, gutter = max(gutter, PlotRules.gutter(rules)), w = max(1, width - side - gutter)
        return VStack(alignment: .leading, spacing: 0) {
            if rows > 0 { ChartFlow(spacing: 12, line: 4) { ForEach(lines) { l in name(l, at, isNarrow: true) } }.frame(height: 22 * CGFloat(rows), alignment: .top).padding(.bottom, air) }
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    ZStack {
                        PlotRules(marks: rules, gutter: gutter)
                        ReplayPlot(cursor: cursor, heads: { lines.map { .init(runs: [unit($0, top)], colour: $0.colour) } }, label: time) { ZStack {
                        if mains.count == 1, let l = mains.first { SmoothLine(unit(l, top), isArea: true).fill(LinearGradient(colors: [l.colour.opacity(0.2), l.colour.opacity(0.02)], startPoint: .top, endPoint: .bottom)).opacity(dim(l)) }
                        ForEach(lines.reversed()) { l in stroke(l, top).opacity(dim(l)) }
                        }.modifier(Uncovered(o: o)).modifier(ClipZoom(enabled: viewport.isZoomed)) }
                        if !o.isThere, !isReplay { Riding(o: o, heads: lines.reversed().map { .init(runs: [unit($0, top)], colour: $0.colour) }).transition(.identity) }
                        if let mark, (0...1).contains(viewport.position(mark)) { Rectangle().fill(ChartInk.aim.opacity(0.5)).frame(width: 1).frame(maxWidth: .infinity, alignment: .leading).offset(x: viewport.position(mark) * w - 0.5) }
                        if !isReplay, let l = mains.first ?? lines.first, !marks.isEmpty { let p = unit(l, top); ForEach(Array(marks.enumerated()), id: \.offset) { _, m in m.dot.position(x: m.x * w, y: (1 - Mono.value(p, Mono.tangents(p), at: min(m.x, p.last?.x ?? 0))) * h).opacity(dim(l)).isReached(o, at: m.x) }.allowsHitTesting(false) }
                        if !isReplay, mark != nil || marks.isEmpty { dots(mark, top, CGSize(width: w, height: h)).takesOver(o) }
                    }
                    .frame(width: w, height: h)
                    .modifier(ChartInput(cursor: cursor, stops: stops, marks: ticks.map { viewport.time($0.x) }, question: question, finding: finding, say: { x in ([time(x)] + lines.map { "\($0.name) \(words($0, x))" }).joined(separator: ", ") }, sayRange: nil, track: track, zoom: zoom)).zIndex(1)
                    if let u = under { u.view(w, at).frame(width: w, height: u.height, alignment: .topLeading).padding(.top, 2) }
                    axis(w)
                }
                .padding(.leading, gutter)
                if !isNarrow { ends(at, top, h).frame(width: side, height: h, alignment: .topLeading).follows(o) }
            }
        }
        .moves(value: lines)
    }
    private struct ClipZoom: ViewModifier {
        let enabled: Bool
        func body(content: Content) -> some View {
            if enabled { content.clipped() } else { content }
        }
    }
    private func unit(_ l: RunningLine, _ top: Double) -> [UnitPoint2] {
        let view = viewport
        return l.drawn.map { .init(x: view.position($0.x), y: $0.y / top) }
    }
    /// Both parts are cut from the one line, so they meet exactly where the day begins.
    @ViewBuilder private func stroke(_ l: RunningLine, _ top: Double) -> some View {
        let shape = SmoothLine(unit(l, top)), width = l.role == .compare ? 1.5 : mains.count == 1 ? 2.25 : 2
        let line = shape.stroke(l.colour, style: .init(lineWidth: width, lineCap: .round, lineJoin: .round, dash: l.isDashed ? [4, 4] : []))
        if let open = l.openFrom, !l.isDashed {
            line.mask { Upright(from: -1, to: open) }
            shape.stroke(l.colour, style: .init(lineWidth: width, dash: [4, 3])).mask { Upright(from: open, to: 2) }
        } else { line }
    }
    /// A part of the width, over the whole height and a little more, so no round end is cut.
    private struct Upright: Shape {
        let from: Double, to: Double
        func path(in r: CGRect) -> Path { Path(CGRect(x: r.minX + from * r.width, y: r.minY - 20, width: (to - from) * r.width, height: r.height + 40)) }
    }
    private func dim(_ l: RunningLine) -> Double { pointed == nil || pointed == l.id ? 1 : 0.15 }
    /// Each line's own reading at or before the pointer: the value beside its name, and never a place between two readings. Where fewer are drawn, its dot rides on the line.
    private func dots(_ at: Double?, _ top: Double, _ z: CGSize) -> some View {
        let spots = lines.map { l -> UnitPoint2? in at.map { x in l.points.last { $0.x <= x + 1e-9 }.map { q in l.few.map { .init(x: q.x, y: Mono.value($0, Mono.tangents($0), at: q.x)) } ?? q } } ?? l.points.last }
        // What is only there to compare with has a smaller dot, but one that is seen like all others.
        let rings = EndDot.rings(spots.map { $0.map { CGFloat(1 - $0.y / top) * z.height } })
        return ForEach(EndDot.order(rings).map { (k: $0, l: lines[$0]) }, id: \.l.id) { k, l in
            if let p = spots[k], (0...1).contains(viewport.position(p.x)) { EndDot(colour: l.colour, ring: rings[k], size: l.role == .compare ? 7 : 8).position(x: viewport.position(p.x) * z.width, y: (1 - p.y / top) * z.height).opacity(dim(l)) }
        }.frame(width: z.width, height: z.height).allowsHitTesting(false)
    }
    /// As many of the dates as stand clear of each other: all, or every second, third … of them back from the last. So they stay evenly spaced.
    static func apart(_ all: [Tick], in w: CGFloat) -> [Tick] {
        guard all.count > 1 else { return all }
        for step in 1..<all.count {
            let some = all.enumerated().filter { (all.count - 1 - $0.offset) % step == 0 }.map(\.element)
            let from = some.map { t in let tw = ChartType.width(t.text); return (min(max(0, t.x * w - tw / 2), max(0, w - tw)), tw) }
            if zip(from, from.dropFirst()).allSatisfy({ $0.0 + $0.1 + 8 <= $1.0 }) { return some }
        }
        return [all[all.count - 1]]
    }
    private func axis(_ w: CGFloat) -> some View {
        ZStack(alignment: .topLeading) { ForEach(Self.apart(ticks, in: w), id: \.x) { t in
            let tw = ChartType.width(t.text); Text(t.text).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().clearsHead(cursor).offset(x: min(max(0, t.x * w - tw / 2), max(0, w - tw)))
        } }.frame(width: w, height: 16, alignment: .topLeading).headRoom().accessibilityHidden(true)
    }
    private func words(_ l: RunningLine, _ x: Double) -> String { reading?(l, x) ?? figure(l.reading(at: x)) }
    /// `isNarrow`: over a narrow plot.
    private func name(_ l: RunningLine, _ at: Double?, isNarrow: Bool = false) -> some View {
        let value = at.map { words(l, $0) } ?? figure(l.total)
        return HStack(spacing: 5) {
            Circle().fill(l.colour).frame(width: isNarrow ? 8 : EndDot.mark, height: isNarrow ? 8 : EndDot.mark)
            Text(l.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
            // At the pointer the figures are of another time than the end of the line: they step forward.
            Text(value).foregroundStyle(at == nil || cursor.replay.isOn ? PanelLook.quiet : .primary).monospacedDigit().fixedSize()
        }
        .font(ChartType.small).opacity(pointed == nil || pointed == l.id ? 1 : 0.4).contentShape(.rect)
        .onHover { h in Motion.run(Motion.quick) { if h { pointed = l.id } else if pointed == l.id { pointed = nil } } }
        .onTapGesture { pick?(l.id) }
    }
    /// The names at the height of their lines, at least 20 apart, each with the colour of its own.
    private func ends(_ at: Double?, _ top: Double, _ h: CGFloat) -> some View {
        let want = lines.map { (1 - CGFloat($0.total / top)) * h }, y = Self.spread(want, gap: 20, in: h), lead = EndDot.lead
        // In a replay each goes with the dot of its line.
        return RidingNames(replay: cursor.replay, rest: y, heads: lines.map { .init(runs: [unit($0, top)], colour: $0.colour) }, height: h) { k in name(lines[k], at).padding(.trailing, lead).offset(x: lead, y: -8) }
    }
    /// Keeps the order and stays inside the plot.
    /// `order`: from the top down, where it is not simply the order of their heights.
    static func spread(_ want: [CGFloat], gap: CGFloat, in h: CGFloat, order: [Int]? = nil) -> [CGFloat] {
        let o = order ?? want.indices.sorted { want[$0] < want[$1] }; var y = want
        for k in o.indices.dropFirst() { y[o[k]] = max(y[o[k]], y[o[k - 1]] + gap) }
        if let l = o.last, y[l] > h { y[l] = h; for k in o.indices.dropLast().reversed() { y[o[k]] = min(y[o[k]], y[o[k + 1]] - gap) } }
        return y
    }
}
enum ChartType {
    static let figure = Font.system(size: 28, weight: .semibold), answer = Font.system(size: 20, weight: .semibold), quiet = Font.system(size: 15, weight: .semibold), small = Font.system(size: 12), axis = Font.system(size: 11)
    struct Label: Identifiable {
        let id: Double, text: String, left: CGFloat, right: CGFloat
    }
    /// Measure after clamping to the plot. If the last two collide, keep the full day.
    static func fitting(_ ticks: [RunningChart.Tick], in w: CGFloat) -> [Label] {
        let gap: CGFloat = 8
        var labels = ticks.compactMap { tick -> Label? in
            let size = width(tick.text)
            guard size <= w else { return nil }
            let left = min(w - size, max(0, (tick.x * w - size / 2).rounded()))
            return Label(id: tick.x, text: tick.text, left: left, right: left + size)
        }
        if labels.count > 1, labels[labels.count - 2].right + gap > labels[labels.count - 1].left {
            labels.removeLast()
            let full = labels.removeLast()
            while let prior = labels.last, prior.right + gap > full.left { labels.removeLast() }
            labels.append(full)
        }
        var edge: CGFloat = 0
        return labels.filter { label in
            guard label.left >= edge else { return false }
            edge = label.right + gap
            return true
        }
    }
    /// How wide a text of the charts is. The same few are asked for at every step of the pointer, so what was measured is kept.
    static func width(_ t: String) -> CGFloat { width(t, size: 12) }
    static func width(_ t: String, size: CGFloat) -> CGFloat { measured(t, size, digits: true) }
    /// Of a word in the size of the axis.
    static func small(_ t: String) -> CGFloat { measured(t, 11, digits: false) }
    private static func measured(_ t: String, _ size: CGFloat, digits: Bool) -> CGFloat {
        let key = Measured(text: t, size: size, digits: digits); if let w = widths.withLock({ $0[key] }) { return w }
        let w = (t as NSString).size(withAttributes: [.font: digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)]).width.rounded(.up)
        widths.withLock { if $0.count >= 2000 { $0 = [:] }; $0[key] = w }; return w
    }
    private struct Measured: Hashable { var text: String, size: CGFloat, digits: Bool }
    private static let widths = OSAllocatedUnfairLock(initialState: [Measured: CGFloat]())
}
