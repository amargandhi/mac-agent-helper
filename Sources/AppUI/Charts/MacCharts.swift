import SwiftUI
import HelperCore

/// Could this Mac take another agent, and what was in the way? A row for each thing that can fill it up. Calm slate: only the height says how much room there was.
struct MacDay: Equatable {
    struct Measure: Equatable, Identifiable { enum Kind: Equatable { case share, rate, heat }; var id: String, points: [SeriesPoint], tight: Double, full: Double, kind = Kind.share
        /// The end of the line that is drawn, and nothing when that is too long ago.
        func now(_ to: Date) -> Double? { points.last { $0.at <= to }.flatMap { to.timeIntervalSince($0.at) <= (id == "cpu" ? 200 : 360) ? $0.value : nil } }
        var name: String { W.t("mac.\(id)") }
        func words(_ v: Double) -> String { switch kind { case .share: F.percent(v); case .rate: Measurement(value: v, unit: UnitInformationStorage.megabytes).formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))).locale(F.locale)) + "/s"; case .heat: W.t("mac.heat.\(min(3, max(0, Int(v))))") } }
    }
    var mac = "", from = Date.distantPast, to = Date.distantPast, agents: [SeriesPoint] = [], measures: [Measure] = [], other: String?, picked: String?
    /// The helper's own answer, 0 yes, 1 limited, 2 no. It decides. Its reason was not kept, so no chart here guesses one from the rows under it.
    var room: [SeriesPoint] = []
    var showsAllMeasures = false
    var length: TimeInterval { to.timeIntervalSince(from) }
    static func spans(_ p: [SeriesPoint], _ tight: Double, _ full: Double, _ from: Date, _ to: Date) -> [LaneModel.Span] {
        let r = MacTrace(runs: MacTrace.runs(p, from: from, to: to, hold: 360)); var out: [LaneModel.Span] = []
        for s in r.stretches { let k: Mark = s.y.map { $0 >= full ? .full : $0 >= tight ? .tight : .room } ?? .unknown; if let l = out.last, l.mark == k { out[out.count - 1].to = s.to } else { out.append(.init(from: s.from, to: s.to, mark: k)) } }
        return out
    }
    /// The period as Neon says it inside a sentence.
    var period: String { let h = length / 3600; return h == 24 ? W.t("mac.period.day") : h == 168 ? W.t("mac.period.week") : W.t("mac.period.hours", ["k": F.number(h)]) }
    var ready: (finding: Finding, model: LaneModel) {
        let rows = measures.map { Self.spans($0.points, $0.tight, $0.full, from, to) }, all = Self.spans(room, 1, 2, from, to)
        let runs = MacTrace.runs(agents, from: from, to: to, hold: 360)
        let t = { (k: Mark) in LaneModel.time(all, k, length) }, none = t(.full), little = t(.tight), unread = t(.unknown), most = runs.joined().map(\.y).max()
        let under = most.map { W.t(length == 86400 ? "mac.under" : "mac.under.period", ["mac": mac, "k": F.number($0), "period": period]) } ?? mac, help = other.map { W.t("mac.other", ["mac": $0]) }, f: Finding
        if all.isEmpty || unread >= length - 0.001 {
            f = .init(title: W.t(length == 86400 ? "mac.title.unknown" : "mac.title.unknown.period", ["mac": mac, "period": period]), under: under, sign: .unknown)
        }
        // Less than half was read: that is no answer for the whole time.
        else if unread > length / 2 { f = .init(title: W.t("mac.title.half", ["mac": mac, "unread": F.span(unread), "period": period]), under: W.t("mac.under.half", ["span": F.span(t(.room))]), sign: .unknown) }
        else if none >= 300 || none > 0.001 && little >= 300 { f = .init(title: W.t("mac.title.no.plain", ["span": F.span(none)]), under: under, advice: help, button: other == nil ? nil : W.t("mac.button")) }
        else if little >= 300 { f = .init(title: W.t("mac.title.little.plain", ["span": F.span(little)]), under: under, advice: help, button: other == nil ? nil : W.t("mac.button")) }
        else if unread + none + little > 0.001 {
            f = .init(title: W.t("mac.title.partial", ["room": F.span(t(.room)), "unread": F.span(unread), "period": period]), under: under, sign: .unknown)
        } else { f = .init(title: W.t(length == 86400 ? "mac.title.yes" : "mac.title.yes.period", ["period": period]), under: under) }
        var m = LaneModel(from: from, to: to, ticks: ChartTicks.at(from, to), picked: picked)
        m.steps = .init(name: W.t("mac.row.agents"), runs: runs, gaps: MacTrace(runs: runs).stretches.filter { $0.y == nil }.map { $0.from...$0.to }, top: max(2, (most ?? 0) * 1.1), end: most.map { W.t("more.end.agents", ["k": F.number($0)]) } ?? W.t("mac.now.unknown"))
        let last = all.last?.mark ?? .unknown, say: [Mark: String] = [.room: W.t("mac.key.room"), .tight: W.t("mac.key.little"), .full: W.t("mac.key.none"), .unknown: W.t("mac.key.unread")]
        m.rows = [.init(id: "room", name: W.t("mac.row.room"), spans: all, end: W.t(last == .room ? "mac.now.yes" : last == .tight ? "mac.now.little" : last == .full ? "mac.now.none" : "mac.now.unknown"), say: say)]
        // On the interactive page even a quiet row can be opened for detail.
        for (q, s) in zip(measures, rows) where showsAllMeasures || s.contains(where: { $0.mark == .tight || $0.mark == .full }) || picked == q.id { m.rows.append(.init(id: q.id, name: q.name, spans: s, end: q.now(to).map { W.t("mac.now.value", ["value": q.words($0)]) } ?? W.t("mac.now.unknown"), say: say)) }
        return (f, m)
    }
}
struct MacDayChart: View {
    let day: MacDay, cursor: ChartCursor; var isNarrow = false, isPlain = false
    var pick: ((String) -> Void)?
    var body: some View {
        let (finding, model) = day.ready
        MacLanes(f: finding, m: model, period: day.period, cursor: cursor, isNarrow: isNarrow, isPlain: isPlain, pick: pick,
                 isEmpty: day.room.isEmpty && day.agents.isEmpty && day.measures.allSatisfy { $0.points.isEmpty })
    }
}

// Keep the cursor observation below the work that builds the rows.
private struct MacLanes: View {
    // Everything it is made from is held while a replay runs.
    var body: some View { Held(cursor: cursor, value: self) { $0.chart } }
    let f: Finding, m: LaneModel, period: String, cursor: ChartCursor, isNarrow: Bool, isPlain: Bool
    let pick: ((String) -> Void)?, isEmpty: Bool
    @ViewBuilder private var chart: some View {
        let q = W.t("mac.question"), has = { (k: Mark) in m.rows.contains { $0.spans.contains { $0.mark == k } } }
        ChartFrame(question: q, finding: f, reading: cursor.at.map(m.say), isPlain: isPlain) {
            if isEmpty { EmptyPlot(text: W.t(m.length == 86400 ? "mac.empty" : "mac.empty.period", ["period": period]), height: 120) }
            else {
                LaneChart(model: m, cursor: cursor, question: q, finding: f.spoken, isNarrow: isNarrow, pick: pick)
                ChartKey([.init(.room, .mac, W.t("mac.key.room")), has(.tight) ? .init(.tight, .mac, W.t("mac.key.little")) : nil, has(.full) ? .init(.full, .mac, W.t("mac.key.none")) : nil, has(.unknown) ? .init(.unknown, .mac, W.t("mac.key.unread")) : nil])
            }
        } end: { ReplayButton(cursor: cursor).padding(.vertical, -5) }
    }
}
private struct MacLine: View {
    let model: LineModel, cursor: ChartCursor, question: String, finding: Finding, height: CGFloat, isPlain: Bool
    var empty: String?
    @State private var showsTable = false

    var body: some View { Held(cursor: cursor, value: self) { $0.chart } }
    @ViewBuilder private var chart: some View {
        let m = model
        ChartFrame(question: question, finding: finding, reading: cursor.range.map(m.sayRange) ?? cursor.at.map(m.say), isPlain: isPlain) {
            if m.trace.isEmpty, let empty {
                EmptyPlot(text: empty, height: height)
            } else if showsTable && !m.trace.isEmpty {
                ReadingTable(rows: m.macRows).frame(height: height + 19)
            } else {
                LineChart(model: m, cursor: cursor, height: height, question: question, finding: finding.spoken)
            }
        } end: {
            if !showsTable { ReplayButton(cursor: cursor).padding(.vertical, -5) }
            if !m.trace.isEmpty {
                Button { showsTable.toggle() } label: {
                    Label(W.t(showsTable ? "mac.showGraph" : "mac.showTable"), systemImage: showsTable ? "chart.xyaxis.line" : "tablecells")
                }.labelStyle(.iconOnly).controlSize(.small)
            }
        }
    }
}

extension LineModel {
    var macRows: [TimeGraph.Row] {
        let interval = DateIntervalFormatter()
        interval.locale = F.locale
        interval.dateStyle = .short
        interval.timeStyle = .short
        return trace.stretches.reversed().drop(while: { $0.from >= now }).prefix(400).map { stretch in
            let time = interval.string(from: moment(stretch.from), to: moment(min(now, stretch.to)))
            return .init(id: stretch.from, time: time, value: stretch.y.map(unit) ?? W.t("runway.label.noreading"), isGap: stretch.y == nil)
        }
    }
}
/// When does this drive run out of space? The line is the free space there really is; a second one marks what the person wants to keep free. Only what lies under that is a fault.
struct DriveSpace: Equatable {
    var drive = "", keep = 0.0, from = Date.distantPast, now = Date.distantPast, points: [SeriesPoint] = [], ahead: TimeInterval = 0, falls: Double?      // points: free GB above `keep`. falls: GB a second, only from enough readings
    var hold: TimeInterval = 400
    var last: Double? {
        guard let point = points.last, now.timeIntervalSince(point.at) <= hold else { return nil }
        return point.value
    }
    var to: Date { now.addingTimeInterval(ahead) }
    var due: Date? { guard let v = last, v > 0, let f = falls, f > 0 else { return nil }; return now.addingTimeInterval(v / f) }
    var finding: Finding {
        guard let v = last else { return .init(title: W.t("drive.title.unknown", ["drive": drive]), under: "", sign: .unknown) }
        let under = W.t("drive.under", ["drive": drive, "gb": F.bytes(v)])
        if v < 0 { return .init(title: W.t("drive.title.below", ["gb": F.bytes(-v)]), under: drive, sign: .fault) }
        if let t = due, t.timeIntervalSince(now) < 14 * 86400 { let s = t.timeIntervalSince(now); return .init(title: s < 2 * 86400 ? W.t("drive.title.soon", ["span": Figures.span(s), "when": F.when(t, now)]) : W.t("drive.title.date", ["date": F.date(t)]), under: under) }
        guard falls != nil else { return .init(title: W.t("drive.title.noTrend", ["gb": F.bytes(v)]), under: under) }
        return .init(title: W.t("drive.title.steady", ["gb": F.bytes(v)]), under: under)
    }
    var model: LineModel {
        let trace = MacTrace(runs: MacTrace.runs(points.map { .init(at: $0.at, value: $0.value.map { max(0, $0 + keep) }) } + [.init(at: now, value: nil)], from: from, to: to, hold: hold))
        let all = trace.runs.joined().map(\.y), top = TimeGraph.niceTop(max(all.max() ?? 1, keep * 1.3, 1))
        var m = LineModel(from: from, to: to, top: top, hue: .mac, trace: trace, aims: keep > 0 ? [.init(y: keep, label: W.t("drive.label.keep", ["gb": F.bytes(keep)]), isDashed: true)] : [], below: (all.min() ?? keep) < keep, ticks: ChartTicks.at(from, to), unit: F.bytes)
        m.sayAt = { W.t("drive.speak.free", ["time": $0, "gb": $1]) }
        m.sayBetween = { W.t("drive.speak.range", ["from": $0, "to": $1, "a": $2, "b": $3]) }
        m.now = min(1, now.timeIntervalSince(from) / to.timeIntervalSince(from)); m.gaps = m.trace.stretches.filter { $0.y == nil && $0.from < m.now - 1e-6 }.map { $0.from...min(m.now, $0.to) }
        m.axis = [0, top / 2, top].map { ($0, F.bytes($0)) }; m.nowLabel = last.map { W.t("drive.free", ["gb": F.bytes($0 + keep)]) } ?? ""
        if let v = last, v > 0, let t = due, ahead > 0, t <= to { let x = t.timeIntervalSince(from) / to.timeIntervalSince(from), w = x - m.now; m.ahead = .init(y0: v + keep, hitsAt: max(m.now, x - w * 0.25)...min(1, x + w * 0.35), y1: keep, ends: nil, label: "", mid: x); m.flag = (x, t.timeIntervalSince(now) < 2 * 86400 ? F.when(t, now) : F.date(t)) }
        return m
    }
}
struct DriveChart: View {
    let space: DriveSpace, cursor: ChartCursor; var height: CGFloat = 140, isPlain = false
    var body: some View {
        MacLine(model: space.model, cursor: cursor, question: W.t("drive.question"), finding: space.finding,
                height: height, isPlain: isPlain, empty: W.t("drive.empty"))
    }
}
