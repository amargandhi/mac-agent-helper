import SwiftUI

/// Six short strokes that spring from the end of a bar that has just become full, and are gone. Drawn like the lines of our icons. It plays once when it comes in and then draws nothing.
/// Lay it over the bar, at the end that the bar runs to. It takes no room of its own, and all of it stays within 10 points of that end, where the row is cut.
struct BarStrokes: View {
    let colour: Color
    /// The bar shows what is left, so it empties, and they stand at its other end, a point closer because the picture of the account is there.
    var isLeft = false
    /// The bar is on its way for so long.
    static let after = 0.34, seconds = 0.36
    @State private var at = 0.0
    @State private var isDone = false
    var body: some View {
        ZStack { if !isDone { Rays(at: at, isLeft: isLeft).fill(colour) } }
            .frame(width: 24, height: 24).offset(x: isLeft ? 3 : -2).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { withAnimation(.linear(duration: Self.seconds).delay(Self.after)) { at = 1 } completion: { isDone = true } }
    }
    /// The strokes at one moment, 0 to 1. Each grows to its whole length, goes a little further out, and is eaten up from the inside.
    struct Rays: Shape {
        var at: Double; let isLeft: Bool
        var animatableData: Double { get { at } set { at = newValue } }
        static let count = 6, apart = 25.0, near = 5.0, long = 5.0, way = 2.0, wide = 1.5
        /// From the middle of the bar's round end to where a stroke begins and ends.
        static func ends(_ t: Double) -> (from: Double, to: Double) {
            func out(_ p: Double) -> Double { let p = min(max(p, 0), 1); return 1 - pow(1 - p, 3) }
            func turn(_ p: Double) -> Double { let p = min(max(p, 0), 1); return p * p * (3 - 2 * p) }
            return (near + (long + way) * turn((t - 0.22) / 0.78), near + long * out(t / 0.2) + way * out((t - 0.1) / 0.5))
        }
        func path(in r: CGRect) -> Path {
            let (from, to) = Self.ends(at), long = to - from; guard at > 0, at < 1, long > 0.2 else { return Path() }
            let wide = min(Self.wide, long), c = CGPoint(x: r.midX, y: r.midY); var p = Path()
            for k in 0..<Self.count {
                let a = (Double(k) - Double(Self.count - 1) / 2) * Self.apart * .pi / 180, x = (isLeft ? -1 : 1) * cos(a), y = sin(a)
                p.move(to: .init(x: c.x + x * (from + wide / 2), y: c.y + y * (from + wide / 2))); p.addLine(to: .init(x: c.x + x * max(from + wide / 2, to - wide / 2), y: c.y + y * max(from + wide / 2, to - wide / 2)))
            }
            return p.strokedPath(.init(lineWidth: wide, lineCap: .round))
        }
    }
}
