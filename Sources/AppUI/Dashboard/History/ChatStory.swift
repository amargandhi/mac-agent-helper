import SwiftUI
import HelperCore

/// One chat over its own time: its tokens adding up, when it was at work, when it waited or was held, and the sub-agents it had beside it.
struct ChatStory: Equatable {
    struct Lane: Equatable, Identifiable { var id: String, title: String, from: Double, to: Double, row: Int, tokens: String? }
    enum Mark: Equatable { case start, held, on, waited, subs, asks, bad, end, open, live }      // open: its record just ends. live: an agent is on it now
    struct Event: Equatable, Identifiable { var id: String { "\(at.timeIntervalSince1970)\(mark)" }; var at: Date, mark: Mark, words: String, when: String, x = 0.0 }
    var start: Date, length: Double, isOpen: Bool
    var lines: [RunningLine] = [], work: [ClosedRange<Double>] = [], held: [ClosedRange<Double>] = [], subs: [Lane] = [], rows = 0
    var ticks: [RunningChart.Tick] = [], events: [Event] = []
    var worked: String?, total: Int?, caption = ""
    /// What stands under the figures: the files it changed and how long it worked.
    var more = ""

    /// Under this a wait is only somebody reading the answer.
    static let wait = 1200.0
    static let mostRows = 5

    /// `line`: what the helper counted over the time. Without it only the ends of the chat and what stopped it are told.
    init?(_ f: RunFact, line: RunLine?, subs all: [RunFact], called: [String: String], hue: Color, isLive: Bool = false, now: Date) {
        let firsts = [f.started, line?.points.first?.at, line?.work.first?.from].compactMap(\.self), lasts = ([f.ended ?? f.lastRequest, line?.points.last?.at, line?.work.last?.to] + all.map { $0.ended ?? $0.lastRequest }).compactMap(\.self)
        guard let a = firsts.min(), let b = lasts.max(), b > a else { return nil }
        let span = b.timeIntervalSince(a), x = { (d: Date) in min(1, max(0, d.timeIntervalSince(a) / span)) }; start = a; length = span; isOpen = f.stop == .open
        total = f.tokens?.total; caption = PanelWords.join([ChatWords.tokens, f.usd.map { ChatWords.estimate($0, partial: f.usdPartial == true) }, f.tools?.filesChanged.flatMap { $0 > 0 ? say("Count.files", $0) : nil }])

        if let p = line?.points, p.count >= 3 {
            // Every answer is a reading, and there can be hundreds: as a line that is a staircase. Its shape is kept by the ends of each wait.
            let waits = zip(line?.work ?? [], (line?.work ?? []).dropFirst()).filter { $1.from.timeIntervalSince($0.to) > span * 0.04 }.sorted { $0.1.from.timeIntervalSince($0.0.to) > $1.1.from.timeIntervalSince($1.0.to) }.prefix(10).flatMap { [x($0.to), x($1.from)] }
            // About 24 points apart: closer ones would only bend the line.
            func few(_ p: [UnitPoint2]) -> [UnitPoint2]? { let f = RunningLine.thin(p, most: 16, keep: waits); return f.count < p.count ? f : nil }
            func add(_ v: (RunLine.Point) -> Int) -> [UnitPoint2] { var o = p.map { UnitPoint2(x: x($0.at), y: Double(v($0))) }; if let q = o.first, q.x > 0 { o.insert(.init(x: 0, y: 0), at: 0) }; return o }
            // The figure is what this chat used itself, as in its row and in its price. Its sub-agents have rows of their own.
            lines = [.init(id: "own", name: say("Chats.story.own"), colour: hue, points: add(\.tokens), few: few(add(\.tokens)))]
            if let t = p.last?.subagents, t > 0 { lines.append(.init(id: "subs", name: say("Chats.story.subs"), colour: hue, points: add(\.subagents), role: .compare, few: few(add(\.subagents)))) }
        }
        let stretches = line?.work ?? []
        work = stretches.map { x($0.from)...x($0.to) }
        worked = f.activeSeconds.flatMap { $0 >= 60 ? $0 : nil }.map(PanelWords.span)
        more = PanelWords.join([f.tools?.filesChanged.flatMap { $0 > 0 ? say("Count.files", $0) : nil }, worked.map { say("Chats.story.work", $0) }])

        // Side by side only while they ran at the same time. What does not fit is in the list below.
        var ends: [Double] = []
        for s in all.sorted(by: { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) }) {
            guard let q = s.started else { continue }; let from = x(q), to = max(from + 0.012, x(s.ended ?? s.lastRequest ?? q))
            let r = ends.firstIndex { $0 <= from + 0.002 } ?? ends.count; guard r < Self.mostRows else { continue }
            if r == ends.count { ends.append(to) } else { ends[r] = to }
            subs.append(.init(id: s.id, title: Text.safe(called[s.run] ?? "", max: 80), from: from, to: min(1, to), row: r, tokens: s.tokens.map { PanelWords.tokens($0.total) }))
        }
        rows = ends.count

        // What happened, in order. Few enough to be read at a glance.
        let day = !Calendar.current.isDate(a, inSameDayAs: b), clock = { (d: Date) in day ? PanelWords.when(d, now: now) : PanelWords.clock(d) }
        var out = [Event(at: a, mark: .start, words: ChatWords.started, when: clock(a))]
        var stops = line?.held ?? []; if f.stop == .limit, let s = f.stopAt ?? f.ended ?? f.lastRequest, !stops.contains(where: { abs($0.at.timeIntervalSince(s)) < 900 }) { stops.append(.init(at: s, until: nil)) }
        held = stops.map { x($0.at)...max(x($0.at), $0.until.map(x) ?? x($0.at)) }
        let isLast = { (s: RunLine.Held) in s.until == nil && f.stop == .limit }
        for s in stops.sorted(by: { $0.at < $1.at }).suffix(2) where !isLast(s) {
            out.append(.init(at: s.at, mark: .held, words: ChatWords.stop(.limit), when: clock(s.at)))
            if let u = s.until { out.append(.init(at: u, mark: .on, words: say("Chats.event.wentOn"), when: clock(u))) }
        }
        let waits = zip(stretches, stretches.dropFirst()).map { (from: $0.to, to: $1.from) }.filter { w in w.to.timeIntervalSince(w.from) >= Self.wait && !stops.contains { $0.at > w.from.addingTimeInterval(-900) && $0.at < w.to } }
        for w in waits.sorted(by: { $0.to.timeIntervalSince($0.from) > $1.to.timeIntervalSince($1.from) }).prefix(2) { out.append(.init(at: w.from, mark: .waited, words: say("Chats.event.waited", PanelWords.span(w.to.timeIntervalSince(w.from))), when: clock(w.from))) }
        if let s = all.compactMap(\.started).min() { out.append(.init(at: s, mark: .subs, words: say("Chats.event.subs", all.count), when: clock(s))) }
        let last = f.ended ?? f.lastRequest ?? b, r = ChatLine.result(f)
        out.append(.init(at: max(last, out.map(\.at).max() ?? last), mark: isLive ? .live : isOpen ? .open : r.1 == .bad ? .bad : r.1 == .asks ? .asks : f.stop == .limit ? .held : .end, words: isLive ? say("Dash.working") : ChatLine.reason(f), when: clock(last)))
        events = out.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map { var e = $0.element; e.x = x(e.at); return e }
        // After its last answer the total stands still, up to the end that is told: the last dot is on the line.
        if let end = events.last?.x { for i in lines.indices { if let q = lines[i].points.last, end - q.x > 0.002 { lines[i].points.append(.init(x: end, y: q.y)); lines[i].few?.append(.init(x: end, y: q.y)) } } }

        let marks = TimeGraph.ticks(a, b).reduce(into: [TimeGraph.Tick]()) { if $1.id - ($0.last?.id ?? -1) >= (span > 90000 ? 0.3 : 0.2) { $0.append($1) } }
        ticks = marks.count < 2 ? [.init(x: 0, text: PanelWords.clock(a)), .init(x: 1, text: PanelWords.clock(b))] : marks.map { .init(x: $0.id, text: $0.label) }
    }
    /// What the bar or the gap under the pointer is. `row`: nil for the chat itself, else the row of its sub-agents.
    func words(at x: Double, row: Int?) -> String? {
        if let row { return subs.first { $0.row == row && $0.from <= x && x <= $0.to }.flatMap { PanelWords.join([$0.title.isEmpty ? say("Chats.story.subs") : $0.title, $0.tokens]) } }
        func span(_ a: Double, _ b: Double) -> String { PanelWords.span((b - a) * length) }
        if let w = work.first(where: { $0.contains(x) }) { return (w.upperBound - w.lowerBound) * length < 60 ? nil : say("Chats.story.work", span(w.lowerBound, w.upperBound)) }
        guard let a = work.last(where: { $0.upperBound < x })?.upperBound, let b = work.first(where: { $0.lowerBound > x })?.lowerBound, (b - a) * length >= 60 else { return nil }
        return held.contains { $0.lowerBound >= a - 0.005 && $0.lowerBound < b } ? ChatWords.stop(.limit) : say("Chats.event.waited", span(a, b))
    }
    func time(_ x: Double) -> String { let d = start.addingTimeInterval(x * length); return length > 90000 ? PanelWords.when(d, now: start.addingTimeInterval(length)) : PanelWords.clock(d) }
}

/// One picture: the line, under it when it worked and what its sub-agents did, and the times of both. What happened stands on the line, and each of them points at the other.
struct ChatStoryView: View {
    let story: ChatStory, hue: Color, title: String, cursor: ChartCursor, point: StoryPoint, open: (String) -> Void
    @State private var width: CGFloat = 340
    @Environment(\.colorScheme) private var scheme
    /// The sub-agents in the picture: the chat's own colour, paler, and still at least three to one against the ground.
    private var pale: Color { hue.opacity(scheme == .dark ? 0.75 : 0.7) }
    private var lines: [RunningLine] { story.lines.map { var l = $0; if l.role == .compare { l.colour = pale }; return l } }
    var body: some View { Held(cursor: cursor, value: self) { $0.whole } }
    /// How far a replay is. nil without one.
    private var reached: Double? { cursor.replay.isOn ? cursor.at : nil }
    private var whole: some View {
        let s = story, figure = { (v: Double) in Figures.tokens(Int(v)) }, hasLanes = !s.work.isEmpty || s.rows > 0
        return VStack(alignment: .leading, spacing: 12) {
            if RunningChart.isEnough(s.lines) {
                // One line needs no name: the figures above say whose it is.
                let rows = s.lines.count < 2 ? 0 : RunningChart.nameRows(s.lines, figure, in: width)
                RunningChart(id: "chat." + title, lines: lines, caption: s.caption, ticks: s.ticks, question: say("Chats.story.question"), finding: s.total.map(PanelWords.tokens) ?? "", height: 140 + (rows > 0 ? 22 * CGFloat(rows) + RunningChart.underNames : 0), showsFigure: false, showsReplay: false, nameLines: rows, figure: figure, time: s.time,
                             marks: s.events.map { e in .init(x: e.x, dot: AnyView(StoryDot(mark: e.mark, hue: hue).overlay { Circle().stroke(Look.ground, lineWidth: 1).padding(-0.5) })) }, under: hasLanes ? .init(height: high) { w, at in AnyView(lanes(w, at)) } : nil, cursor: cursor)
            } else if hasLanes {
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { g in lanes(g.size.width, cursor.at) }.frame(height: high)
                    GeometryReader { g in ForEach(s.ticks, id: \.x) { t in let w = ChartType.width(t.text); Text(t.text).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().offset(x: min(max(0, t.x * g.size.width - w / 2), max(0, g.size.width - w))) } }.frame(height: 16).accessibilityHidden(true)
                }
            }
            events
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    /// Over the bars, so that nobody has to guess what they are.
    private static let heading: CGFloat = 18
    private var high: CGFloat { Self.heading + 10 + (story.rows > 0 ? 6 + CGFloat(story.rows) * 12 - 3 : 0) }
    private func lanes(_ w: CGFloat, _ at: Double?) -> some View {
        let s = story, top = Self.heading
        return ZStack(alignment: .topLeading) {
            Color.clear.contentShape(.rect)
            Text(say("Chats.story.when")).font(ChartType.axis).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize().clearsHead(cursor).frame(height: 14)
            Capsule().fill(ChartInk.rest.opacity(0.6)).frame(width: w, height: 2).offset(y: top + 4)      // the waits
            ForEach(Array(s.work.enumerated()), id: \.offset) { _, r in RoundedRectangle(cornerRadius: 3).fill(hue).frame(width: max(3, (r.upperBound - r.lowerBound) * w), height: 10).offset(x: min(r.lowerBound * w, w - 3), y: top) }
            ForEach(Array(s.held.enumerated()), id: \.offset) { _, r in Capsule().fill(.primary).stroke(Look.ground, lineWidth: 2).frame(width: 3, height: 16).offset(x: min(max(0, r.lowerBound * w - 1.5), w - 3), y: top - 3) }
            ForEach(s.subs) { l in SubLane(lane: l, hue: hue, pale: pale) { open(l.id) }.frame(width: max(5, (l.to - l.from) * w), height: 9).offset(x: min(l.from * w, w - 5), y: top + 16 + CGFloat(l.row) * 12) }
            // The thread of the plot goes on through here.
            if let at { Rectangle().fill(ChartInk.aim.opacity(0.5)).frame(width: 1, height: high + 8).offset(x: at * w - 0.5, y: -8).allowsHitTesting(false) }
        }
        .frame(width: w, height: high, alignment: .topLeading).headRoom()
        // What was at work comes with the line above it.
        .mask(alignment: .topLeading) { Rectangle().frame(width: 4 + (reached.map { $0 * w } ?? w + 4)).offset(x: -4).padding(.vertical, -10).animation(reached == nil ? nil : Motion.quick, value: reached) }
        .onContinuousHover { h in
            guard !cursor.replay.isOn else { return }; var x: Double?, said: String?
            if case .active(let p) = h {
                let at = min(1, max(0, p.x / w)), y = p.y - top; x = at
                // The space between two rows belongs to the one above it.
                if y >= -4, y < 14 { said = s.words(at: at, row: nil) } else if y >= 14, s.rows > 0 { said = s.words(at: at, row: min(s.rows - 1, Int((y - 14) / 12))) }
            }
            if cursor.preview != x { cursor.preview = x }; if point.bar != said { point.bar = said }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([s.worked.map { say("Chats.story.work", $0) }, s.subs.isEmpty ? nil : ChatWords.subagents(s.subs.count)]))
    }
    private var events: some View {
        // The one the pointer is at, on the line or in this list.
        let near = cursor.at.flatMap { x in story.events.min { abs($0.x - x) < abs($1.x - x) }.flatMap { abs($0.x - x) < 0.015 ? $0.id : nil } }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(story.events.enumerated()), id: \.element.id) { i, e in
                let isLast = i == story.events.count - 1, isAhead = reached.map { e.at.timeIntervalSince(story.start) > $0 * story.length + 1 } ?? false
                HStack(alignment: .top, spacing: 10) {
                    ZStack(alignment: .top) {
                        if !isLast { Rectangle().fill(ChartInk.rest).frame(width: 1.5).frame(maxHeight: .infinity).padding(.top, 15).padding(.bottom, -2) }
                        StoryDot(mark: e.mark, hue: hue).padding(.top, 4)
                    }
                    .frame(width: 12)
                    Text(e.words).fontWeight(isLast || near == e.id ? .medium : .regular).fixedSize(horizontal: false, vertical: true).padding(.bottom, isLast ? 0 : 9); Spacer(minLength: 8)
                    Text(e.when).foregroundStyle(near == e.id ? .primary : PanelLook.quiet).monospacedDigit().fixedSize()
                }
                .fixedSize(horizontal: false, vertical: true).opacity(isAhead ? 0.25 : 1).animation(Motion.fade, value: isAhead).contentShape(.rect)
                .onHover { h in guard !cursor.replay.isOn else { return }; if h { cursor.preview = e.x } else if cursor.preview == e.x { cursor.preview = nil } }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
/// The same dot in the list and on the line. A ring is something that did not end or only waited.
private struct StoryDot: View {
    let mark: ChatStory.Mark, hue: Color
    var body: some View {
        Group {
            switch mark {
            case .waited, .on: Circle().fill(Look.ground).strokeBorder(ChartInk.aim.opacity(0.7), lineWidth: 1.5)
            case .open: Circle().fill(Look.ground).strokeBorder(hue, lineWidth: 2)
            case .held: Circle().fill(.primary)
            case .asks: Circle().fill(.orange)
            case .bad: Circle().fill(ChartInk.fault)
            case .live: LiveDot(size: 9)
            case .subs: Circle().fill(Look.ground).overlay { Circle().fill(hue.opacity(0.7)) }
            case .start, .end: Circle().fill(hue)
            }
        }
        .frame(width: 9, height: 9)
    }
}
private struct SubLane: View {
    let lane: ChatStory.Lane, hue: Color, pale: Color, press: () -> Void
    @State private var isUnder = false
    var body: some View { Button(action: press) { RoundedRectangle(cornerRadius: 3).fill(isUnder ? hue : pale).contentShape(.rect) }.buttonStyle(.plain).onHover { isUnder = $0 }.help(lane.title) }
}
