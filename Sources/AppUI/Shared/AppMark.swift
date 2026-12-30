import SwiftUI

/// The app icon, alive once: the base of the Mac draws itself, the lid lifts, and the agent opens its eyes and blinks.
/// It fills the square it is given. With Reduce Motion, and after it has played, it is a still picture.
/// How to use: `AppMark().frame(width: 96, height: 96)`, or `AppMark(plays: false)` for no movement.
public struct AppMark: View {
    var plays: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var time = 0.0
    public init(plays: Bool = true) { self.plays = plays }

    public var body: some View {
        MarkPicture(time: plays && !reduceMotion ? time : 1, dark: scheme == .dark)
            .aspectRatio(1, contentMode: .fit)
            .onAppear { withAnimation(.linear(duration: MarkMotion.seconds)) { time = 1 } }
            .onChange(of: reduceMotion) { _, now in if now { withTransaction(Transaction(animation: nil)) { time = 1 } } }
            .accessibilityHidden(true)   // the app's name is always beside it
    }
}

/// How wide the base is, how far the lid is up and how open the eyes are, at each moment. It has a real end, so nothing is drawn after it.
struct MarkMotion: Equatable {
    static let seconds = 1.15
    var base = 1.0, lid = 1.0, eyes = 1.0
    init(_ progress: Double) {
        let t = min(max(progress, 0), 1) * Self.seconds
        guard t < Self.seconds else { return }
        func ease(_ from: Double, _ to: Double) -> Double { let p = min(max((t - from) / (to - from), 0), 1); return p * p * (3 - 2 * p) }
        base = ease(0, 0.24)      // short, and the lid is already on its way: the base alone is a sliver that says nothing
        // A spring that passes its height once by a few per cent and is still by the end.
        let p = min(max((t - 0.08) / 0.62, 0), 1)
        lid = p < 1 ? 1 - exp(-7 * p) * cos(p * 2 * .pi) * (1 - p) : 1
        eyes = ease(0.45, 0.62) - ease(0.86, 0.95) + ease(0.97, 1.1)
    }
}

/// The menu bar face at work, in the units of packaging/icons/draw.py at its regular weight, with its middle at nought.
struct MarkShape {
    static let line = 7.0, width = 78.6, height = 55.6, base = 93.4, gap = 6.08, top = 17.5, foot = 12.3, eyes = 29.2, eyeWidth = 8.48, eyeHeight = 17.3
    static let hinge = height - (height + gap + line) / 2   // the lower edge of the lid
    static func foundation(_ amount: Double) -> Path {
        let w = base * max(0, min(amount, 1)); guard w > 0 else { return Path() }
        return Path(roundedRect: .init(x: -w / 2, y: hinge + gap, width: w, height: line), cornerRadius: min(w, line) / 2, style: .circular)
    }
    /// The lid with the eyes left out of it: fill it even-odd. It rises from the hinge.
    static func head(lid: Double, eyes open: Double) -> Path {
        guard lid > 0.01 else { return Path() }
        var p = plate(.init(x: -width / 2, y: hinge - height, width: width, height: height))
        // The eyes of the menu bar, 6.25 times larger, with the same lids: a blink covers them and never squashes them.
        if open > 0 || lid > 0.99 { let eye = Path(EyeInk.small(open)), k = eyeWidth / 2 / EyeInk.halfWidth; for side in [-1.0, 1] { p.addPath(eye, transform: CGAffineTransform(translationX: side * eyes / 2, y: hinge - height / 2).scaledBy(x: k, y: k)) } }
        return p.applying(CGAffineTransform(translationX: 0, y: hinge).scaledBy(x: 1, y: lid).translatedBy(x: 0, y: -hinge))
    }
    /// The corner of draw.py: it starts at 1.28 of the radius and eases in.
    private static func plate(_ r: CGRect) -> Path {
        let a = 1.28 * top, k = 1.063 / 3 * top, b = 1.28 * foot, m = 1.063 / 3 * foot
        return Path { p in
            p.move(to: .init(x: r.minX + a, y: r.minY)); p.addLine(to: .init(x: r.maxX - a, y: r.minY))
            p.addCurve(to: .init(x: r.maxX, y: r.minY + a), control1: .init(x: r.maxX - k, y: r.minY), control2: .init(x: r.maxX, y: r.minY + k)); p.addLine(to: .init(x: r.maxX, y: r.maxY - b))
            p.addCurve(to: .init(x: r.maxX - b, y: r.maxY), control1: .init(x: r.maxX, y: r.maxY - m), control2: .init(x: r.maxX - m, y: r.maxY)); p.addLine(to: .init(x: r.minX + b, y: r.maxY))
            p.addCurve(to: .init(x: r.minX, y: r.maxY - b), control1: .init(x: r.minX + m, y: r.maxY), control2: .init(x: r.minX, y: r.maxY - m)); p.addLine(to: .init(x: r.minX, y: r.minY + a))
            p.addCurve(to: .init(x: r.minX + a, y: r.minY), control1: .init(x: r.minX, y: r.minY + k), control2: .init(x: r.minX + k, y: r.minY)); p.closeSubpath()
        }
    }
}

private struct MarkPicture: View, Animatable {
    var time: Double; var dark: Bool
    var animatableData: Double { get { time } set { time = newValue } }

    var body: some View {
        Canvas { c, size in
            let side = min(size.width, size.height), motion = MarkMotion(time), u = side * 8.45 / 1024
            let tile = Path(roundedRect: .init(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.225, style: .continuous)
            func down(_ top: Double, _ bottom: Double) -> GraphicsContext.Shading { .linearGradient(Gradient(colors: [Color(white: top), Color(white: bottom)]), startPoint: .zero, endPoint: .init(x: 0, y: side)) }
            c.clip(to: tile)
            c.fill(tile, with: dark ? down(0.175, 0.085) : down(1, 0.93))
            c.stroke(tile, with: .color(dark ? .white.opacity(0.14) : .black.opacity(0.07)), lineWidth: max(1, side / 128))
            c.translateBy(x: side / 2, y: side / 2 - 4 * side / 1024); c.scaleBy(x: u, y: u)
            let ink = Color(white: dark ? 0.955 : 0.115)
            c.fill(MarkShape.foundation(motion.base), with: .color(ink))
            c.fill(MarkShape.head(lid: motion.lid, eyes: motion.eyes), with: .color(ink), style: .init(eoFill: true))
        }
    }
}
