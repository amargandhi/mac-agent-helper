import SwiftUI
import HelperCore
@testable import AppUI
struct OldLimitLine: View {
    let id: String, title: String, caption: String, colour: Color
    /// 0 to 1 both ways, as shares used.
    let points: [UnitPoint2]; var forecast: UnitPoint2?
    let value: String, start: String, reset: String, spoken: String
    var height: CGFloat = 96, isLeft = false
    /// Under a row that has said the figure and the time already: a smaller title, and no values on the plot until somebody points at it.
    var isQuiet = false
    /// In a small card: the same words, one size down.
    var isSmall = false
    /// Room at the right for what goes unused. Decided once for all limits of an account, so that their edges agree. Without any the plot goes to the edge of its card.
    var hasSide = true
    /// In a card that is one target: nothing in it is pressed or pointed at by itself.
    var isBare = false
    /// Which limit, for the button of its replay.
    var name = ""
    /// `percent` is given the share used and says it as the owner wants it.
    let percent: (Double) -> String, time: (Double) -> String, cursor: ChartCursor
    @Environment(\.accessibilityReduceMotion) private var isStill
    /// Even use at the time of the last reading, as a share used.
    private var even: Double? { points.last.flatMap { $0.y < 0.995 && $0.x > 0.01 && $0.x < 0.99 ? $0.x : nil } }
    private var isEnough: Bool { points.count >= 3 && (points.last?.x ?? 0) - (points.first?.x ?? 0) >= 0.1 }
    var body: some View { Held(cursor: cursor, value: self) { $0.chart } }
    private var track: ReplayTrack? { isEnough ? .init(stops: points.map(\.x), fills: true) : nil }
    /// How high a share used stands on the plot.
    private func up(_ p: UnitPoint2) -> UnitPoint2 { isLeft ? .init(x: p.x, y: 1 - p.y) : p }
    @ViewBuilder private var chart: some View {
        let at = cursor.at.flatMap { x in points.last { $0.x <= x + 1e-9 } }
        VStack(alignment: .leading, spacing: isQuiet || isSmall ? 14 : 18) {
            head(at)
            if isEnough {
                let marks = [0, 0.5, 1].map { PlotMark(y: $0, text: percent(isLeft ? 1 - $0 : $0)) }, gutter = PlotRules.gutter(marks)
                Opens(id: id) { o in GeometryReader { all in
                    let room = Self.room(all.size.width, isQuiet: isQuiet, hasSide: hasSide)
                    VStack(spacing: 6) {
                        GeometryReader { g in ZStack { PlotRules(marks: marks, gutter: gutter); plot(g.size, at, room, o) } }.frame(height: height).modifier(Input(line: self, isOn: !isBare)).zIndex(1)
                        HStack { Text(start).clearsHead(cursor); Spacer(); Text(reset).clearsHead(cursor) }.font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).frame(height: 16).headRoom()
                    }
                    .padding(.leading, gutter).padding(.trailing, room.side)
                } }.frame(height: height + 22).zIndex(1)
            } else { LimitBar(used: points.last?.y, colour: colour, height: 6, isLeft: isLeft) }
        }
        .moves(value: points)
    }
    private struct Input: ViewModifier {
        let line: OldLimitLine, isOn: Bool
        func body(content: Content) -> some View {
            let l = line
            if isOn { content.modifier(ChartInput(cursor: l.cursor, stops: l.points.map(\.x), marks: [], question: l.caption, finding: l.spoken, say: { x in "\(l.time(x)), \(l.percent(l.points.last { $0.x <= x + 1e-9 }?.y ?? 0))" }, sayRange: nil, track: l.track)) } else { content }
        }
    }
    @ViewBuilder private func head(_ at: UnitPoint2?) -> some View {
        // In a replay the time is that of the head, as in its pill. Pointed at, it is that of the reading.
        let when = at.map { time(cursor.replay.isOn ? cursor.at ?? $0.x : $0.x) }
        // The row above has named the limit: there is one line, and it changes while somebody points.
        let isAlone = isQuiet && caption.isEmpty
        VStack(alignment: .leading, spacing: isQuiet ? 1 : 2) {
            // The title is about now and what comes. A past moment has its own figure in its place.
            Text(cursor.replay.isOn ? percent(at?.y ?? 0) : isAlone ? at.map { PanelWords.join([when, percent($0.y)]) } ?? title : title).font(isQuiet ? ChartType.quiet : isSmall ? .system(size: 13, weight: .semibold) : ChartType.answer).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).padding(.trailing, isBare ? 0 : 34)
            if !isAlone { Text(when ?? caption).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .topTrailing) { if !isBare { ReplayButton(cursor: cursor, of: name).offset(x: 6, y: isQuiet ? -5 : -2) } }      // its picture ends where the plot does
    }

    // MARK: What will be left

    /// Right of the plot. The same for every limit in a place of the same width, whether it has a forecast or not, so two under each other share both edges.
    struct Room: Equatable { var side: CGFloat, isBeside: Bool }
    /// The word stands beside its bracket where there is room for it, else inside the plot.
    static func room(_ width: CGFloat, isQuiet: Bool = false, hasSide: Bool = true) -> Room {
        let word = ChartType.width(say("Accounts.unused", F.percent(88))) + 18
        return isQuiet || !hasSide ? .init(side: 0, isBeside: false) : word < width * 0.2 ? .init(side: word, isBeside: true) : .init(side: 8, isBeside: false)
    }
    /// Under this a bracket would be a blob: the words alone say it.
    static let least = 0.12
    /// All of it is used before the reset, so the forecast ends inside the plot.
    private var isEarly: Bool { forecast.map { $0.y >= 0.995 && $0.x < 0.995 } ?? false }
    /// What nobody will have used at the reset, in words. nil: nothing, or not known.
    private var unused: String? { forecast.flatMap { f in 1 - f.y > 0.005 ? say("Accounts.unused", F.percent((1 - f.y) * 100)) : nil } }
    /// The figure of the dot goes under a rising line and over a falling one. Too near an edge it goes to the other side, or the dots would run through it.
    static func beside(_ y: CGFloat, in h: CGFloat, isLeft: Bool) -> CGFloat { isLeft ? (y - 14 < 6 ? y + 14 : y - 14) : y + 14 > h - 6 ? y - 14 : y + 14 }
    /// The end of the forecast, so that it and what is unused are a hundred together.
    static func whole(_ y: Double) -> Double { 1 - (100 * (1 - y)).rounded() / 100 }
    private func plot(_ z: CGSize, _ at: UnitPoint2?, _ side: Room, _ o: Opening) -> some View {
        let shown = points.map(up), end = up(points.last ?? .init(x: 0, y: 0)), isReplay = cursor.replay.isOn, here = at.map(up) ?? end, room = z.width * (1 - here.x) > 44, head = ReplayHead(runs: [shown], colour: colour)
        return ZStack {
            if let even, !isReplay {
                if at == nil { evenTick(up(.init(x: even, y: even)), from: side.isBeside || forecast == nil ? end.y : nil, z).follows(o) } else { evenLine(z).transition(.opacity) }
            }
            // What may still come is not part of what was, so a replay is without it, and it comes only when the line is there.
            if let f = forecast, !isReplay { ZStack { coming(f, from: end, z, side); if !isQuiet { words(f, z, side) } }.follows(o) }
            // The line and what is under it have one edge, and its dot rides on it.
            ReplayPlot(cursor: cursor, heads: { [head] }, label: time) { ZStack {
                SmoothLine(shown, isArea: true).fill(LinearGradient(colors: [colour.opacity(0.2), colour.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                SmoothLine(shown).stroke(colour, style: .init(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
            }.modifier(Uncovered(o: o, to: end.x)) }
            if !o.isThere, !isReplay { Riding(o: o, to: end.x, heads: [head]).transition(.identity) }
            if at != nil, !isReplay { Rules(up: [here.x]).stroke(ChartInk.aim.opacity(0.5), lineWidth: 1) }
            if !isReplay { ZStack {
                Circle().fill(colour).stroke(Look.ground, lineWidth: 2).frame(width: 9, height: 9).position(x: here.x * z.width, y: (1 - here.y) * z.height).takesOver(o)
                // Beside the dot and a little under the line, where the dots do not run.
                if at != nil || !isQuiet { Text(at.map { percent($0.y) } ?? value).contentTransition(isStill ? .opacity : .numericText(value: here.y)).font(.system(size: 11, weight: .semibold)).monospacedDigit().fixedSize().modifier(Clear(y: Self.beside((1 - here.y) * z.height, in: z.height, isLeft: isLeft), height: z.height)).geometryGroup()      // it travels as one word, not digit by digit
                    .position(x: room ? here.x * z.width + 24 : here.x * z.width - 24, y: Self.beside((1 - here.y) * z.height, in: z.height, isLeft: isLeft)).follows(o) }
            } }
        }
    }
    /// Where it is going: to its value at the reset, with a bracket over the share nobody will have used, or to the moment it is all used.
    @ViewBuilder private func coming(_ use: UnitPoint2, from end: UnitPoint2, _ z: CGSize, _ side: Room) -> some View {
        let f = up(use)
        if isEarly { Rules(up: [f.x]).stroke(colour.opacity(0.6), lineWidth: 1) } else if 1 - use.y >= Self.least { Bracket(share: f.y, edge: isLeft ? 0 : 1, out: isQuiet ? 0 : 7).stroke(PanelLook.quiet, lineWidth: 1) }
        Segment(a: end, b: f).stroke(colour, style: .init(lineWidth: 2, lineCap: .round, dash: [0.5, 5]))
        Circle().fill(Look.ground).strokeBorder(colour, lineWidth: 2).frame(width: 7, height: 7).position(x: f.x * z.width, y: (1 - f.y) * z.height)
    }
    /// Where use would be now if it went evenly: the tick of `LimitBar`, held by a hairline to the dot of now, so that it is seen how far the two are apart. `from`: nil where the word about the unused stands inside the plot, which it would run through.
    private func evenTick(_ p: UnitPoint2, from y: Double?, _ z: CGSize) -> some View {
        ZStack {
            if let y { Runs(runs: [[.init(x: p.x, y: y), p]]).stroke(Color.primary.opacity(0.18), lineWidth: 1) }
            Capsule().fill(Color.primary.opacity(0.55)).frame(width: 9, height: 1.5).position(x: p.x * z.width, y: (1 - p.y) * z.height)
        }
    }
    /// Inside the plot the word goes under the tick of even use, or over it, where the two would touch.
    private func clear(_ y: CGFloat, from x: CGFloat, isInside: Bool, _ z: CGSize) -> CGFloat {
        guard isInside, let even, even * z.width + 8 > x else { return y }; let t = (isLeft ? even : 1 - even) * z.height
        return abs(t - y) >= 14 ? y : isLeft ? t - 14 : t + 14
    }
    /// The whole of even use with its name at the upper end, for who looks closer. Over the plot, where no figure is.
    private func evenLine(_ z: CGSize) -> some View {
        let t = say("Charts.even"), w = ChartType.small(t), isTaken = !isLeft && !isQuiet && (forecast.map { 1 - $0.y > 0.005 && 1 - $0.y < Self.least } ?? false)
        return ZStack {
            Runs(runs: [[up(.init(x: 0, y: 0)), up(.init(x: 1, y: 1))]]).stroke(ChartInk.aim.opacity(0.7), style: .init(lineWidth: 1, dash: [3, 4]))
            Text(t).font(ChartType.axis).foregroundStyle(PanelLook.quiet).fixedSize().position(x: isLeft ? w / 2 : z.width - w / 2 - (isTaken ? unused.map { ChartType.width($0) + 12 } ?? 0 : 0), y: -8)
        }
    }
    /// The ground of the card behind a figure, only where a rule of the plot would run through it.
    private struct Clear: ViewModifier {
        let y: CGFloat, height: CGFloat
        func body(content: Content) -> some View { content.padding(.horizontal, 3).background { if [0, 0.5, 1].contains(where: { abs($0 * height - y) < 8 }) { RoundedRectangle(cornerRadius: 3).fill(Look.ground) } } }
    }
    /// A word on the plot, on the ground of the card, so no line runs through it.
    private func word(_ t: String, _ size: CGFloat = 11) -> some View { Text(t).font(.system(size: size, weight: .medium)).monospacedDigit().fixedSize().padding(.horizontal, 2).background(Look.ground.opacity(0.85), in: .rect(cornerRadius: 3)) }
    @ViewBuilder private func words(_ use: UnitPoint2, _ z: CGSize, _ side: Room) -> some View {
        let f = up(use), at = CGPoint(x: f.x * z.width, y: (1 - f.y) * z.height)
        if isEarly {
            let t = time(f.x), w = ChartType.width(t), isRight = at.x + w + 12 < z.width
            Text(t).font(ChartType.axis).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().padding(.horizontal, 2).background(Look.ground.opacity(0.85), in: .rect(cornerRadius: 3)).position(x: isRight ? at.x + w / 2 + 7 : at.x - w / 2 - 7, y: isLeft ? 12 : z.height - 12)
        } else if let unused {
            let w = ChartType.width(unused), p = percent(Self.whole(use.y)), mid = clear((at.y + (isLeft ? z.height : 0)) / 2, from: z.width - 4 - w, isInside: !side.isBeside, z)
            if 1 - use.y >= Self.least {
                word(unused, 12).position(x: side.isBeside ? z.width + 14 + w / 2 : z.width - 2 - w / 2, y: mid)
                // Where the line says what is left, one figure is both of them. Else its own stands over its end, or under it where the bracket's word is too near.
                if !isLeft { let isUnder = side.isBeside ? at.y < 24 : at.y - mid < 24; word(p).foregroundStyle(PanelLook.quiet).position(x: z.width - ChartType.width(p) / 2, y: isUnder ? min(z.height - 7, at.y + 13) : at.y - 13) }
            }
            // Next to nothing is left: only the words, over the plot and clear of both lines.
            else if !isLeft { word(unused, 12).position(x: z.width - w / 2, y: -9) }
            else if side.isBeside { word(unused, 12).position(x: z.width + 8 + w / 2, y: min(z.height - 7, at.y)) } else { word(unused, 12).position(x: z.width - w / 2, y: at.y - 14) }
        }
    }
    /// What will not have been used: at the reset, from where the line will be to where all of it is used. `edge`: the top or, for what is left, the bottom. `out`: how far right of the plot.
    private struct Bracket: Shape {
        var share: Double, edge: Double, out: CGFloat
        var animatableData: Double { get { share } set { share = newValue } }
        func path(in r: CGRect) -> Path {
            let x = r.maxX + out - 0.5, a = r.maxY - share * r.height, b = edge == 1 ? r.minY + 0.5 : r.maxY - 0.5
            return Path { p in p.move(to: .init(x: x - 5, y: a)); p.addLine(to: .init(x: x, y: a)); p.addLine(to: .init(x: x, y: b)); p.addLine(to: .init(x: x - 5, y: b)) }
        }
    }
    /// From one point to another. It can move at both ends.
    private struct Segment: Shape {
        var a: UnitPoint2, b: UnitPoint2
        var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> { get { .init(.init(a.x, a.y), .init(b.x, b.y)) } set { a = .init(x: newValue.first.first, y: newValue.first.second); b = .init(x: newValue.second.first, y: newValue.second.second) } }
        func path(in r: CGRect) -> Path { Path { p in p.move(to: .init(x: r.minX + a.x * r.width, y: r.maxY - a.y * r.height)); p.addLine(to: .init(x: r.minX + b.x * r.width, y: r.maxY - b.y * r.height)) } }
    }
}
