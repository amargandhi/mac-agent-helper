import SwiftUI
import HelperCore

/// Diagonal lines, for "we do not know".
struct Hatch: Shape {
    var step: CGFloat = 5
    func path(in r: CGRect) -> Path {
        var p = Path(), x = r.minX - r.height
        while x < r.maxX { p.move(to: .init(x: x, y: r.maxY)); p.addLine(to: .init(x: x + r.height, y: r.minY)); x += step }
        return p
    }
}
