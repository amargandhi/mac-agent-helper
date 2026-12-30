import SwiftUI

/// The small picture over a page that is there only when it is needed: him, and the one thing the page is about. It stands still.
enum SetupStill: Hashable {
    case agent, network, noMac, drive, driveGone, driveShut, far(SetupFilmFacts.Shape), alone, asleep
}
struct SetupStillPicture: View {
    let still: SetupStill, unit: CGFloat, scale: CGFloat
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { c, size in
            c.translateBy(x: size.width / 2, y: size.height - 2); c.scaleBy(x: unit * scale, y: unit * scale)
            let d = SetupProps(c: c, isDark: scheme == .dark)
            switch still {
            case .agent: d.window(-86); d.mah(92)
            case .network: d.mah(-160); d.mini(28); d.book(168, awake: false)
            case .noMac: d.mah(-74); d.mini(76)
            case .drive: d.mah(-84); d.drive(74)
            case .driveGone: d.mah(-84); d.drive(74, isThere: false); d.sign(74, "questionmark")
            case .driveShut: d.mah(-84); d.drive(74, isThere: false); d.sign(74, "lock.fill")
            case .far(let s): d.mac(s, -172); d.mah(-12); d.drive(150)
            case .alone: d.mah(0)
            case .asleep: d.mah(0, isAwake: false)
            }
        }
        .frame(width: 700 * unit, height: 170 * unit * scale + 4).accessibilityHidden(true)
    }
}
/// The things of the films, standing on one line. x is the middle, in the units of the drawing. Everything is a little smaller than in the films.
private struct SetupProps {
    let c: GraphicsContext, isDark: Bool
    private func grey(_ light: Double, _ dark: Double) -> GraphicsContext.Shading { .color(Color(white: isDark ? dark : light)) }
    private var ink: GraphicsContext.Shading { grey(0.07, 0.96) }
    private var pale: GraphicsContext.Shading { grey(0.885, 0.40) }
    private var shade: GraphicsContext.Shading { grey(0.81, 0.30) }
    private var deep: GraphicsContext.Shading { grey(0.49, 0.62) }
    private var glass: GraphicsContext.Shading { grey(0.985, 0.90) }
    private func at(_ x: Double, _ s: Double, _ w: Double, _ h: Double) -> GraphicsContext { var g = c; g.translateBy(x: x, y: 0); g.scaleBy(x: s, y: s); g.translateBy(x: -w / 2, y: -h); return g }
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> Path { Path(roundedRect: .init(x: x, y: y, width: w, height: h), cornerRadius: r, style: .continuous) }
    private func dot(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: .init(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }

    /// The mark of the app, exactly as it is everywhere.
    func mah(_ x: Double, isAwake: Bool = true) {
        var g = c; g.translateBy(x: x, y: 0); g.scaleBy(x: 1.42, y: 1.42); g.translateBy(x: 0, y: -(MarkShape.hinge + MarkShape.gap + MarkShape.line))
        g.fill(MarkShape.head(lid: 1, eyes: isAwake ? 1 : 0), with: ink, style: .init(eoFill: true)); g.fill(MarkShape.foundation(1), with: ink)
    }
    func drive(_ x: Double, isThere: Bool = true) {
        var g = at(x, 0.76, 200, 118); g.opacity = isThere ? 1 : 0.4
        var lid = Path(); lid.move(to: .init(x: 6, y: 62)); lid.addLine(to: .init(x: 35, y: 17)); lid.addCurve(to: .init(x: 64, y: 0), control1: .init(x: 43, y: 4), control2: .init(x: 51, y: 0)); lid.addLine(to: .init(x: 136, y: 0)); lid.addCurve(to: .init(x: 165, y: 17), control1: .init(x: 149, y: 0), control2: .init(x: 157, y: 4)); lid.addLine(to: .init(x: 194, y: 62)); lid.closeSubpath()
        g.fill(lid, with: shade); g.fill(box(0, 48, 200, 70, 32), with: pale); g.fill(box(124, 79, 24, 10, 5), with: deep); g.fill(dot(168, 84, 9), with: ink)
    }
    /// What is the matter with it, on it.
    func sign(_ x: Double, _ symbol: String) {
        c.fill(dot(x, -44, 25), with: ink); var t = c.resolve(Image(systemName: symbol)); t.shading = grey(0.97, 0.12)
        let s = t.size, k = 24 / max(s.height, 1); c.draw(t, in: .init(x: x - s.width * k / 2, y: -44 - 12, width: s.width * k, height: 24))
    }
    func mini(_ x: Double, awake: Bool = false) {
        let g = at(x, 0.72, 176, 78); g.fill(box(37, 60, 102, 18, 8), with: deep)
        var top = Path(); top.move(to: .init(x: 0, y: 42)); top.addCurve(to: .init(x: 8, y: 16), control1: .init(x: 0, y: 32), control2: .init(x: 3, y: 25)); top.addLine(to: .init(x: 12, y: 9)); top.addCurve(to: .init(x: 32, y: 0), control1: .init(x: 16, y: 2), control2: .init(x: 22, y: 0)); top.addLine(to: .init(x: 144, y: 0)); top.addCurve(to: .init(x: 164, y: 9), control1: .init(x: 154, y: 0), control2: .init(x: 160, y: 2)); top.addLine(to: .init(x: 168, y: 16)); top.addCurve(to: .init(x: 176, y: 42), control1: .init(x: 173, y: 25), control2: .init(x: 176, y: 32)); top.closeSubpath()
        g.fill(top, with: shade); g.fill(box(0, 20, 176, 52, 17), with: pale); g.fill(box(24, 38, 6, 16, 3), with: deep); g.fill(box(38, 38, 6, 16, 3), with: deep); g.fill(dot(149, 46, 8.5), with: deep); if awake { g.fill(dot(149, 46, 5.8), with: glass) }
    }
    func book(_ x: Double, awake: Bool) {
        let g = at(x, 0.62, 236, 140); g.fill(box(25, 0, 186, 136, 17), with: shade); g.fill(box(35, 10, 166, 112, 8), with: awake ? glass : deep); g.fill(box(97, 9, 42, 11, 5), with: shade); g.fill(box(0, 122, 236, 18, 9), with: pale)
    }
    func mac(_ s: SetupFilmFacts.Shape, _ x: Double) { if s == .macBook { book(x, awake: true) } else { mini(x, awake: true) } }
    /// An agent's own window, waiting to be asked.
    func window(_ x: Double) {
        let g = at(x, 0.72, 236, 160); g.fill(box(0, 0, 236, 160, 22), with: pale); for v in [20.0, 37, 54] { g.fill(dot(v, 19, 5.5), with: deep) }
        g.fill(box(18, 46, 120, 10, 5), with: deep); g.fill(box(18, 66, 84, 10, 5), with: shade); g.fill(box(18, 110, 200, 34, 17), with: glass); g.fill(box(34, 122, 74, 10, 5), with: shade); g.fill(dot(201, 127, 12), with: grey(0.07, 0.12))
        var up = Path(); up.move(to: .init(x: 201, y: 133)); up.addLine(to: .init(x: 201, y: 122)); up.move(to: .init(x: 196, y: 126.5)); up.addLine(to: .init(x: 201, y: 121.5)); up.addLine(to: .init(x: 206, y: 126.5)); g.stroke(up, with: grey(0.97, 0.97), style: .init(lineWidth: 3, lineCap: .round, lineJoin: .round))
    }
}
