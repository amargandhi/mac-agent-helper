import AppKit

/// Every picture the menu bar icon can be.
public enum MenuBarDrawing: Hashable, Sendable {
    case mark(MenuMark)
    /// 0 to 9, and 10 for more than nine.
    case number(Int)
    /// The fullest limit. Nil is unknown.
    case ring(Int?, isPartial: Bool)
}

/// The mark, or one of the two figures an owner can have instead: how many agents are at work, or the fullest limit.
/// All of them sit in a menu bar item that never changes width, so nothing beside it moves. Template images: macOS gives them their colour.
@MainActor public enum MenuBarIcon {
    public static let side: CGFloat = 18
    /// The width of the menu bar item, which leaves the same space on both sides.
    public static let itemWidth: CGFloat = 24
    private static var kept: [MenuBarDrawing: NSImage] = [:]
    /// The ring: its middle line, how wide it is, and the gap of 40 degrees for what is not known.
    static let radius = 6.5, line = 2.5, gap = 40.0 / 360

    public static func image(_ d: MenuBarDrawing) -> NSImage {
        if let i = kept[d] { return i }
        let i = if case .mark(let m) = d { m.image } else { NSImage(size: .init(width: side, height: side), flipped: true) { _ in draw(d); return true } }
        i.isTemplate = true; kept[d] = i; return i
    }
    private static func draw(_ d: MenuBarDrawing) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(.black); c.setStrokeColor(.black)
        switch d {
        case .mark: break   // drawn by FaceMotion
        case .number(let n): text(n > 9 ? "9+" : "\(n)")
        case .ring(let percent, let isPartial):
            guard let percent else { text("?"); return }
            let middle = CGPoint(x: 9, y: 9)
            func at(_ share: Double) -> Double { -.pi / 2 + 2 * .pi * share }
            // One ring for both: one circle, one line, the track a pale one of the same width. Where some limits are not known, one clean gap is left at the top left, and what is filled ends before it.
            // The share is always of the whole circle, and only 100 closes it.
            let end = isPartial ? 1 - gap : 1, share = min(Double(min(100, percent)) / 100, isPartial ? end : percent < 100 ? 0.95 : 1)
            c.setLineCap(.butt); c.setLineWidth(line)
            if share < end { c.saveGState(); c.setAlpha(0.3); c.addArc(center: middle, radius: radius, startAngle: at(share), endAngle: at(end), clockwise: false); c.strokePath(); c.restoreGState() }
            if percent > 0 { c.addArc(center: middle, radius: radius, startAngle: at(0), endAngle: at(share), clockwise: false); c.strokePath() }
        }
    }
    private static func text(_ s: String) {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.black]), f = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        t.draw(at: .init(x: 9 - t.size().width / 2, y: 14 - f.ascender))
    }
}
/// The picture for a state, for every place that shows the icon. `MenuBarState` decides what is said and knows nothing of shapes, so another drawing is put in here and nowhere else.
@MainActor public struct MenuBarIcons {
    public static let current = MenuBarIcons(), width = MenuBarIcon.itemWidth
    public func image(_ s: MenuBarState) -> NSImage { s.face.map { FaceMotion($0).image() } ?? MenuBarIcon.image(s.drawing) }
}
