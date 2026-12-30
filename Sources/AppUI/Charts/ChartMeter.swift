import SwiftUI

/// One bar for one allowance: solid was used, pale is still to use, and the empty outline at its end is what will be lost at this pace.
struct MeterBar: View {
    let used: Double?, hue: Hue; var lost = 0.0, height: CGFloat = 7, before: Double?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            if let used {
                let u = min(100, used) / 100, l = min(1 - u, lost / 100), end: CGFloat = w * l < 12 ? 0 : 3      // a small round piece reads as a letter D
                ZStack(alignment: .leading) {
                    Rectangle().fill(hue.pale).frame(width: w * (1 - l))
                    Rectangle().fill(hue.solid).frame(width: u > 0 ? max(1.5, w * u) : 0)
                    if let b = before { Look.ground.opacity(0.6).frame(width: w * b / 100) }        // there before the chat: the same colour, weaker
                }
                .frame(width: w, height: height, alignment: .leading).clipShape(.rect(topLeadingRadius: min(3, height / 2), bottomLeadingRadius: min(3, height / 2), bottomTrailingRadius: l > 0 ? end : min(3, height / 2), topTrailingRadius: l > 0 ? end : min(3, height / 2)))
                .overlay { if l > 0 { UnevenRoundedRectangle(bottomTrailingRadius: end, topTrailingRadius: end).strokeBorder(hue.solid, style: .init(lineWidth: 1)).frame(width: max(3, w * l)).frame(maxWidth: .infinity, alignment: .trailing) } }
            } else { ZStack { Stripes(boxes: [.init(x0: 0, x1: 1)], step: 4).stroke(ChartInk.hatch, lineWidth: 1); RoundedRectangle(cornerRadius: 3).strokeBorder(ChartInk.hatch, lineWidth: 1) }.clipShape(.rect(cornerRadius: 3)) }
        }.frame(height: height).accessibilityHidden(true)
    }
}
/// Bars side by side from one line, longest first, with the period before as a mark.
struct RankChart: View {
    struct Row: Equatable, Identifiable { var id: String, name: String, value: Double, before: Double?, words: String, mark = Mark.used, hue = Hue.plain, solid: Double? = nil }
    let rows: [Row], beforeName: String?
    var body: some View {
        let most = max(1, rows.map { max($0.value, $0.before ?? 0) }.max() ?? 1) * 1.02
        VStack(alignment: .leading, spacing: 9) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) { ForEach(rows) { r in
                GridRow {
                    Text(r.name).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 220, alignment: .leading)
                    GeometryReader { g in
                        let w = r.value > 0 ? max(2, g.size.width * r.value / most) : 0
                        ZStack(alignment: .leading) {
                            if r.mark == .unknown { Stripes(boxes: [.init(x0: 0, x1: r.value / most)], step: 4).stroke(ChartInk.hatch, lineWidth: 1); Boxes(boxes: [.init(x0: 0, x1: r.value / most)]).stroke(ChartInk.hatch, lineWidth: 1) }
                            else if r.mark == .lost { Rectangle().strokeBorder(r.hue.solid, lineWidth: 1.5).frame(width: w) }
                            else { if r.solid == nil { Rectangle().fill(r.hue.solid).frame(width: w) } else { MarkFill(mark: .again, hue: r.hue, boxes: [.init(x0: 0, x1: 1)]).frame(width: w) }; if let q = r.solid { Rectangle().fill(r.hue.solid).frame(width: g.size.width * q / most) } }
                            Rectangle().fill(ChartInk.aim).frame(width: 1)
                            if let b = r.before { Capsule().fill(.primary).stroke(Look.ground, lineWidth: 1).frame(width: 3, height: 20).offset(x: max(0, g.size.width * b / most - 1.5)) }
                        }
                    }.frame(height: 14)
                    Text(r.words).monospacedDigit().fixedSize()
                }.accessibilityElement(children: .ignore).accessibilityLabel(r.name).accessibilityValue(r.words)
            } }
            if let n = beforeName { HStack(spacing: 6) { Capsule().fill(.primary).frame(width: 3, height: 12); Text(n) }.font(PanelLook.note).foregroundStyle(PanelLook.quiet).accessibilityHidden(true) }
        }
    }
}
