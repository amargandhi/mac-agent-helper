import SwiftUI
import AppKit
import HelperCore

/// Colours, spacing and corners for every screen. Light and dark come from the system appearance.
public enum Look {
    // Series colours, always used in this order.
    public static let blue = dynamic(0x006fff, 0x5b9dff)
    public static let purple = dynamic(0x7a2fb8, 0x9a48d8)
    public static let cyan = dynamic(0x16a3b8, 0x27a08f)
    public static let series: [Color] = [blue, purple, cyan]
    public static func series(_ i: Int) -> Color { series[((i % series.count) + series.count) % series.count] }

    // State fills, for strips and marks.
    public static let working = dynamic(0x4d97ff, 0x4797ff)
    public static let idle = dynamic(0xd5d9de, 0x454a51)
    public static let ask = dynamic(0xf0a020, 0xf5a623)
    public static let fault = dynamic(0xd93a40, 0xee6367)
    public static let good = dynamic(0x1b7a3d, 0x4fd07a)
    public static let gone = dynamic(0xa6adb6, 0x6a717b)

    // Text colours that stay readable on the background.
    public static let warnText = dynamic(0x9a4d00, 0xf7b04a)
    public static let badText = dynamic(0xb3242b, 0xff8a8d)
    public static let link = dynamic(0x0a62e0, 0x7db2ff)

    // Surfaces.
    public static let ground = dynamic(0xffffff, 0x1c1e21)
    public static let side = dynamic(0xf9fafa, 0x161719)
    public static let header = dynamic(0xf4f5f6, 0x282b2f)
    public static let hairline = dynamic(0xe3e5e8, 0x34383d)
    public static let track = dynamic(0xe9ebee, 0x34383d)

    // Spacing and corners.
    public static let edge: CGFloat = 13
    public static let row: CGFloat = 9
    public static let gap: CGFloat = 5
    public static let corner: CGFloat = 5
    public static let cardCorner: CGFloat = 6
    public static let barCorner: CGFloat = 2

    // SF at 12 to 13 points, as the approved drawing.
    public static let body = Font.system(size: 12.5)
    public static let strong = Font.system(size: 12.5, weight: .semibold)
    public static let title = Font.system(size: 14, weight: .semibold)
    public static let small = Font.system(size: 11.5)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? colour(dark) : colour(light) })
    }
    private static func colour(_ h: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
    }
}

/// What a value means, said in colour. The words always say it too.
public enum Tone: Sendable { case normal, secondary, good, warn, bad, link
    public var color: Color {
        switch self { case .normal: .primary; case .secondary: .secondary; case .good: Look.good; case .warn: Look.warnText; case .bad: Look.badText; case .link: Look.link }
    }
}
extension Tone {
    public init(_ h: Health) { switch h { case .ok: self = .good; case .warning: self = .warn; case .problem: self = .bad; case .unknown: self = .secondary } }
}
