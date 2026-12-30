import SwiftUI
import HelperCore

/// One line of the last five minutes. A reading that is missing leaves a gap, never a zero.
struct StatsCurve: Equatable {
    var runs: [[UnitPoint2]] = [], most = 0.0, ink: Color
    /// Whether the line reaches now.
    var isLive = false
    /// `looks`: read with every reading, or with each second one. The points between have nothing to say, and are no gap.
    init(_ w: LiveWindow, _ value: (LivePoint) -> Double?, ink: Color, looks: Int = 1) {
        self.ink = ink; let end = w.cursor ?? 0, span = LiveWindow.sensorSeconds
        var last: LivePoint?
        for p in w.points where p.at >= end - span {
            guard let v = value(p) else { if looks == 1 { last = nil }; continue }
            if last.map({ looks == 1 ? LiveTrace.joins($0, p) : p.at - $0.at <= 1.6 * Double(looks * max(p.step ?? 2, $0.step ?? 2)) }) != true { runs.append([]) }
            runs[runs.count - 1].append(.init(x: 1 - (end - p.at) / span, y: v)); most = max(most, v); last = p
        }
        isLive = last.map { end - $0.at <= 1.6 * Double((looks - 1) * w.every) + 0.001 } ?? false
    }
    init(_ w: LiveWindow, _ value: KeyPath<LivePoint, Int?>, ink: Color) { self.init(w, { $0[keyPath: value].map(Double.init) }, ink: ink) }
    init(_ w: LiveWindow, _ value: KeyPath<LivePoint, Double?>, ink: Color, looks: Int = 1) { self.init(w, { $0[keyPath: value] }, ink: ink, looks: looks) }
}
/// Drawn once for each reading, and still in between: moving it all the time would cost more than taking the readings.
/// Plain shapes: a canvas for each of these small graphs took more memory than all the rest of the page.
struct StatsGraph: View, Equatable {
    let lines: [StatsCurve], top: Double?
    var body: some View {
        let top = top ?? TimeGraph.niceTop(max(1, lines.map(\.most).max() ?? 1))
        ZStack {
            PlotRules(marks: [PlotMark(y: 0), PlotMark(y: 0.5), PlotMark(y: 1)])
            ForEach(Array(lines.enumerated().reversed()), id: \.offset) { _, l in
                if lines.count == 1, l.runs.count == 1 { StatsTrace(runs: l.runs, top: top, part: .area).fill(l.ink.opacity(0.14)) }
                StatsTrace(runs: l.runs, top: top, part: .line).stroke(l.ink, style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            GeometryReader { g in
                // A sensor can be one sample behind. Keep its dot at that time.
                let bounds = CGRect(origin: .zero, size: g.size)
                let points = lines.map { line -> CGPoint? in
                    guard line.isLive, let end = line.runs.last?.last else { return nil }
                    return StatsTrace.place(end, in: bounds, top: top)
                }
                let rings = Self.rings(points)
                ForEach(EndDot.order(rings), id: \.self) { i in
                    if let p = points[i] {
                        EndDot(colour: lines[i].ink, ring: rings[i], size: 5).position(p)
                    }
                }
            }
        }
        // The rules, fill, line and dots all receive the same five-minute plot.
        .padding(.vertical, 3).padding(.trailing, 4)
    }
    /// At most two series share a card. Only widen a dot if its neighbour would cover it.
    static func rings(_ points: [CGPoint?]) -> [Int] {
        if points.count == 2, let a = points[0], let b = points[1],
           hypot(a.x - b.x, a.y - b.y) >= EndDot.near { return [0, 0] }
        return EndDot.rings(points.map { $0?.y })
    }
}
struct StatsTrace: Shape {
    enum Part { case area, line }
    let runs: [[UnitPoint2]], top: Double, part: Part
    static func place(_ p: UnitPoint2, in r: CGRect, top: Double) -> CGPoint {
        .init(x: r.minX + p.x * r.width, y: r.maxY - min(1, max(0, p.y / top)) * r.height)
    }
    func path(in r: CGRect) -> Path {
        var path = Path()
        func place(_ x: Double, _ y: Double) -> CGPoint { Self.place(.init(x: x, y: y), in: r, top: top) }
        for run in runs {
            guard let first = run.first, let last = run.last else { continue }
            path.move(to: place(first.x, first.y)); let m = Mono.tangents(run)
            for (i, q) in zip(run, run.dropFirst()).enumerated() {
                let h = (q.1.x - q.0.x) / 3
                path.addCurve(to: place(q.1.x, q.1.y), control1: place(q.0.x + h, q.0.y + h * m[i]), control2: place(q.1.x - h, q.1.y - h * m[i + 1]))
            }
            if part == .area { path.addLine(to: place(last.x, 0)); path.addLine(to: place(first.x, 0)); path.closeSubpath() }
        }
        return path
    }
}
/// The figures in the reader's language. What they are was decided by the helper.
enum StatsWords {
    static let warmest = 110.0
    static let temperature = say("Stats.temperature"), power = say("Stats.power"), fans = say("Stats.fans"), noFan = say("Stats.noFan"), drives = say("Macs.drives"), programs = say("Stats.programs"), others = say("Stats.others"), nothingBusy = say("Stats.nothingBusy"), reading = say("Stats.reading")
    static let kept = say("Stats.kept"), older = say("Stats.older"), fast = say("Dash.fastCores"), efficient = say("Stats.efficiencyCores"), pressure = say("Charts.mac.pressure"), used = say("Stats.used"), swap = say("Charts.mac.swap"), ssd = say("Dash.ssdKind"), battery = say("Dash.battery"), heat = say("Dash.heat")
    static let received = say("Stats.received"), sent = say("Stats.sent"), read = say("Stats.read"), written = say("Stats.written")
    static func percent(_ n: Int?) -> String { n.map { DashWords.percent(Double($0)) } ?? DashWords.unknown }
    static func size(_ n: Int64?) -> String { n.map { Figures.memory($0) } ?? DashWords.unknown }
    static func rate(_ n: Int?) -> String { n.map { LiveMetric.network.words(Double($0)) } ?? DashWords.unknown }
    static func of(_ a: Int64?, _ b: Int64?) -> String { a.flatMap { a in b.map { say("Stats.of", Figures.memory(a), Figures.memory($0)) } } ?? DashWords.unknown }
    static func celsius(_ c: Double?) -> String { c.map { Measurement(value: $0.rounded(), unit: UnitTemperature.celsius).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))).locale(Figures.locale)) } ?? DashWords.unknown }
    static func watts(_ w: Double?) -> String { w.map { Measurement(value: $0, unit: UnitPower.watts).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength($0 < 10 ? 1 : 0))).locale(Figures.locale)) } ?? DashWords.unknown }
    static func fan(_ n: Int) -> String { say("Stats.fan", n) }
    static func turns(_ f: LiveStats.Fan) -> String { f.rpm == 0 ? say("Stats.fanStill") : say("Stats.rpm", Figures.number(f.rpm)) }
    static func pressure(_ s: String?) -> String { switch s { case "normal": say("Stats.pressure.normal"); case "warning": say("Stats.pressure.high"); case "critical": say("Stats.pressure.full"); default: DashWords.unknown } }
    static func heat(_ s: String?) -> String { switch s { case "normal": DashWords.heats[0]; case "warm": DashWords.heats[1]; case "hot": DashWords.heats[2]; case "critical": DashWords.heats[3]; default: DashWords.unknown } }
}
/// Made-up readings for pictures. Never used by the running app.
enum StatsSample {
    static func window(_ id: String, _ now: Date) -> LiveWindow {
        var w = LiveWindow(mac: id); let isMini = id != "pro"
        for age in stride(from: 300, through: 0, by: -2) {
            let x = Double(300 - age), wave = sin(x / 24) * 12 + sin(x / 7) * 5 + sin(x / 2.7) * 2, busy = (70...140).contains(age) ? 28.0 : 0
            var p = LivePoint(at: now.addingTimeInterval(-Double(age)), cpu: 38 + wave + busy, memory: 61 + wave / 5, gpu: 22 - wave, working: 2)
            p.step = 2; p.down = Int(max(0, 900_000 + wave * 60_000)); p.up = Int(max(0, 240_000 - wave * 9000)); w.add(p)
            var s = LiveStats(at: now); s.at = p.at; s.factsAt = s.at; s.sensorsAt = s.at; s.programsAt = s.at; let c = 58 + wave * 0.6 + busy / 3
            s.temperatures = [.init(.cpu, c), .init(.gpu, c - 7), .init(.ssd, 39)] + (isMini ? [] : [.init(.battery, 32)])
            s.fans = isMini ? [.init(rpm: 1000, most: 4900)] : [.init(rpm: 2798, most: 5779), .init(rpm: 3012, most: 6241)]; s.watts = 24 + wave / 2 + busy / 2; s.diskRead = Int(max(0, 14e6 + wave * 9e5)); s.diskWrite = Int(max(0, 5e6 - wave * 3e5))
            s.performanceCores = [false, false] + Array(repeating: true, count: 8); s.cores = [31, 22, 74, 61, 88, 43, 52, 19, 35, 67]; s.performance = 55; s.efficiency = 27
            s.heat = "normal"; s.pressure = "normal"; s.memoryTotal = 34_359_738_368; s.memoryBytes = 20_900_000_000; s.swapBytes = 1_200_000_000
            s.programs = [.init(name: "Xcode", mostly: "swift-frontend", cpu: 312), .init(name: "Google Chrome", cpu: 41), .init(name: "Terminal", mostly: "node", cpu: 24), .init(name: "Music", cpu: 6)]; s.others = 38
            w.take(s)
        }
        return w
    }
}
