import SwiftUI

// MARK: Shapes. Plain ones only: the first Canvas in the app costs about 65 MB, and these about 1 MB.

extension View {
    /// Several shapes that stand for one drawing, where a `Canvas` stood before. A change of them is there at once and as a whole, also inside an animation of what is around them. They still move along with it.
    func oneDrawing() -> some View { transaction { $0.animation = nil }.geometryGroup() }
}

/// A box in shares of the plot, with y upwards.
struct UnitBox: Equatable { var x0: Double, x1: Double, y0 = 0.0, y1 = 1.0
    func inset(_ dx: Double, _ dy: Double) -> Self { .init(x0: x0 + dx, x1: max(x0 + dx, x1 - dx), y0: y0 + dy, y1: max(y0 + dy, y1 - dy)) } }
struct Boxes: Shape {
    var boxes: [UnitBox], least: CGFloat = 0, corner: CGFloat = 0
    func path(in r: CGRect) -> Path {
        Path { p in for b in boxes {
            let q = CGRect(x: r.minX + b.x0 * r.width, y: r.maxY - b.y1 * r.height, width: max(least, (b.x1 - b.x0) * r.width), height: (b.y1 - b.y0) * r.height)
            if corner > 0 { p.addRoundedRect(in: q, cornerSize: .init(width: min(corner, q.width / 3), height: min(corner, q.width / 3))) } else { p.addRect(q) }
        } }
    }
}
/// Slanted lines that keep to their boxes without a clip.
struct Stripes: Shape {
    var boxes: [UnitBox], step: CGFloat = 5
    func path(in r: CGRect) -> Path {
        Path { p in for b in boxes {
            let x0 = r.minX + b.x0 * r.width, x1 = max(x0 + 1.5, r.minX + b.x1 * r.width), y0 = r.maxY - b.y0 * r.height, h = (b.y1 - b.y0) * r.height; guard h > 0 else { continue }
            var x = ((x0 - h) / step).rounded(.down) * step
            while x < x1 { let a = max(0, (x0 - x) / h), z = min(1, (x1 - x) / h); if a < z { p.move(to: .init(x: x + a * h, y: y0 - a * h)); p.addLine(to: .init(x: x + z * h, y: y0 - z * h)) }; x += step }
        } }
    }
}
/// Dots that keep to their boxes: what was read again, not new.
struct Dots: Shape {
    var boxes: [UnitBox], step: CGFloat = 4, size: CGFloat = 1.6
    func path(in r: CGRect) -> Path {
        Path { p in for b in boxes {
            let x0 = r.minX + b.x0 * r.width, x1 = r.minX + b.x1 * r.width, y0 = r.maxY - b.y1 * r.height, y1 = r.maxY - b.y0 * r.height
            var y = y0 + 1; while y + size <= y1 { var x = x0 + 1; while x + size <= x1 { p.addEllipse(in: .init(x: x, y: y, width: size, height: size)); x += step }; y += step }
        } }
    }
}
/// A line along the middle of each box: time in which something waits.
struct Middles: Shape {
    var boxes: [UnitBox], thick: CGFloat = 2
    func path(in r: CGRect) -> Path { Path { p in for b in boxes { p.addRect(.init(x: r.minX + b.x0 * r.width, y: r.maxY - (b.y0 + b.y1) / 2 * r.height - thick / 2, width: max(1.5, (b.x1 - b.x0) * r.width), height: thick)) } } }
}
/// Any mark in its boxes, in the one form that means it.
struct MarkFill: View { let mark: Mark, hue: Hue, boxes: [UnitBox]; var least: CGFloat = 0
    var body: some View {
        switch mark {
        case .unknown: ZStack { Stripes(boxes: boxes, step: 4).stroke(ChartInk.hatch, lineWidth: 1); Boxes(boxes: boxes).stroke(ChartInk.hatch, lineWidth: 1) }
        case .lost: Boxes(boxes: boxes).stroke(hue.solid, lineWidth: 1.25)
        case .again: ZStack { Dots(boxes: boxes).fill(hue.solid); Boxes(boxes: boxes).stroke(hue.pale, lineWidth: 1) }
        case .waits: Middles(boxes: boxes).fill(hue.solid)
        default: Boxes(boxes: boxes, least: least).fill(mark.ink(hue))
        }
    }
}
struct UnitPoint2: Equatable { var x: Double, y: Double }
/// Lines through points, each run by itself, so nothing is drawn across a gap. Closed, it is filled down to `floor`.
struct Runs: Shape {
    var runs: [[UnitPoint2]], floor: Double? = nil
    func path(in r: CGRect) -> Path {
        func at(_ q: UnitPoint2) -> CGPoint { .init(x: r.minX + q.x * r.width, y: r.maxY - q.y * r.height) }
        return Path { p in for run in runs where !run.isEmpty {
            if run.count == 1 { let c = at(run[0]); if floor == nil { p.addEllipse(in: .init(x: c.x - 1, y: c.y - 1, width: 2, height: 2)) }; continue }
            p.move(to: at(run[0])); for q in run.dropFirst() { p.addLine(to: at(q)) }
            if let floor { p.addLine(to: at(.init(x: run[run.count - 1].x, y: floor))); p.addLine(to: at(.init(x: run[0].x, y: floor))); p.closeSubpath() }
        } }
    }
}
/// Straight lines across or up the plot, one hair wide.
struct Rules: Shape {
    var across: [Double] = [], up: [Double] = []
    func path(in r: CGRect) -> Path { Path { p in
        for y in across { let v = min(r.maxY - 0.5, max(r.minY + 0.5, r.maxY - y * r.height)); p.move(to: .init(x: r.minX, y: v)); p.addLine(to: .init(x: r.maxX, y: v)) }
        for x in up { let v = r.minX + x * r.width; p.move(to: .init(x: v, y: r.minY)); p.addLine(to: .init(x: v, y: r.maxY)) }
    } }
}
extension View {
    /// Words over a plot: the ground shows behind them, so a line never runs through a letter.
    func onPlot(_ ink: Color = PanelLook.quiet) -> some View { font(PanelLook.note).foregroundStyle(ink).monospacedDigit().lineLimit(1).fixedSize().padding(.horizontal, 3).background(ChartInk.ground.opacity(0.86), in: .rect(cornerRadius: 3)) }
}
