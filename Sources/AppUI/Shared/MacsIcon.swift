import SwiftUI
import AppKit
import HelperCore

/// The icon for "Macs" is the person's own: their Mac, or two or three of them, set out like Apple's "desktopcomputer.and.macbook".
///
/// The places are worked out from the shapes, for any mix:
/// - A is the tallest and stands at the back. B stands in front of its right corner. C, when there is one, stands in front of its left corner.
/// - Macs that lie flat hide each other in a row, so they are a pile instead, each a step to the side and still showing its lights.
/// - What is behind is cut back by one line's width round what is in front. All of it then fits one box, so every mix has the weight of the other icons.
/// Three are too small to tell apart beside a line of text, so a small icon shows two.
enum MacsIcon {
    /// Tallest first, and the same on every Mac.
    private static let order = [Symbols.macPro, Symbols.otherMac, Symbols.laptop, Symbols.macStudio, Symbols.macMini]
    private static let flat: Set = [Symbols.macStudio, Symbols.macMini]

    /// The symbols to show, for this Mac first and then the others: different kinds before a second of the same. Empty until the Macs are known.
    @MainActor static func symbols(_ macs: [MacSnapshot], most: Int = 2) -> [String] {
        let all = macs.map { MacLook.symbol($0.title, $0.model) }
        var kinds: [String] = [], rest: [String] = []
        for s in all { if kinds.contains(s) { rest.append(s) } else { kinds.append(s) } }
        return (kinds + rest).prefix(most).sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }
    }
    @MainActor static func image(_ symbols: [String], size: CGFloat = 16) -> Image {
        // Nobody has said what kind it is: some Macs, and no guess at a desk display.
        if symbols.allSatisfy({ $0 == Symbols.otherMac }) { return Image(part: .macs) }
        if symbols.count == 1 { return Image(systemName: symbols[0]) }
        return group(symbols, size: size).map { Image(nsImage: $0) } ?? Image(part: .macs)
    }

    struct Place: Equatable { var symbol: String, frame: CGRect }
    /// Back to front, in any unit, for symbols in `order`. `shape` is each symbol's height over its width.
    static func places(_ symbols: [String], shape: (String) -> CGFloat) -> [Place] {
        func at(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> Place { Place(symbol: s, frame: CGRect(x: x, y: y, width: w, height: w * shape(s))) }
        guard let back = symbols.first else { return [] }
        if flat.contains(back) {
            var pile: [Place] = [], y: CGFloat = 0; let step = symbols.count > 2 ? 0.19 : 0.28
            for (i, s) in symbols.enumerated().reversed() { let p = at(s, step * CGFloat(i), y, 1); pile.insert(p, at: 0); y += p.frame.height * (symbols.count > 2 ? 0.92 : 0.84) }
            return pile
        }
        // A tower is narrow, so what stands in front of it is measured against a wider one, and further out: its middle is the Apple logo.
        let isTower = back == Symbols.macPro, wide: CGFloat = isTower ? 1.2 : 1, isThree = symbols.count > 2, over: CGFloat = isTower ? 0.32 : isThree ? 0.48 : 0.54
        func width(_ s: String) -> CGFloat { wide * (isThree ? (flat.contains(s) ? 0.58 : 0.62) : flat.contains(s) ? 0.68 : back == Symbols.laptop ? 0.76 : 0.88) }
        guard symbols.count > 1 else { return [at(back, 0, 0, 1)] }
        let b = width(symbols[1]), c = isThree ? width(symbols[2]) : 0, left = isThree ? c * (1 - over) : 0
        var all = [at(back, left, 0, 1), at(symbols[1], left + 1 - b * over, 0, b)]
        if isThree { all.append(at(symbols[2], 0, 0, c)) }
        return all
    }

    private struct Key: Hashable { var symbols: [String], size: CGFloat }
    @MainActor private static var made: [Key: NSImage] = [:]
    /// Two or three Macs as one template image, in a box as wide as Apple's own pair at this size.
    @MainActor static func group(_ symbols: [String], size: CGFloat = 16) -> NSImage? {
        let key = Key(symbols: symbols, size: size); if let done = made[key] { return done }
        var shapes: [String: CGFloat] = [:]
        for s in symbols { guard let d = Drawn(s, 20) else { return nil }; shapes[s] = d.ink.height / d.ink.width }
        let places = places(symbols) { shapes[$0] ?? 1 }, all = places.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        guard places.count > 1, all.width > 0 else { return nil }
        let scale = min(size * 1.7 / all.width, size / all.height), gap = size * 0.075
        var pieces: [(drawn: Drawn, solid: Drawn, at: CGPoint)] = []
        for p in places {
            guard let one = Drawn(p.symbol, 20), let d = Drawn(p.symbol, 20 * p.frame.width * scale / one.ink.width), let solid = Drawn(flat.contains(p.symbol) || p.symbol == Symbols.macPro ? p.symbol + ".fill" : p.symbol, d.size) else { return nil }
            pieces.append((d, solid, CGPoint(x: (p.frame.minX - all.minX) * scale, y: (p.frame.minY - all.minY) * scale)))
        }
        // A symbol's own sizes go in small steps, so the picture is as big as what was really drawn.
        let whole = pieces.map { CGRect(origin: $0.at, size: $0.drawn.ink.size) }.reduce(CGRect.null) { $0.union($1) }
        let image = NSImage(size: CGSize(width: whole.maxX, height: whole.maxY), flipped: false) { [pieces] _ in
            for p in pieces {
                for a in stride(from: 0.0, to: 2 * .pi, by: .pi / 12) { for _ in 0..<3 { p.solid.draw(at: CGPoint(x: p.at.x + gap * cos(a), y: p.at.y + gap * sin(a)), .destinationOut) } }
                for _ in 0..<5 { p.solid.draw(at: p.at, .destinationOut) }       // a screen is half clear, so once does not empty it
                p.drawn.draw(at: p.at, .sourceOver)
            }
            return true
        }
        image.isTemplate = true; made[key] = image
        return image
    }

    /// A symbol and where its drawing really is: an image of one has space round it that differs from symbol to symbol.
    private struct Drawn {
        let image: NSImage, ink: CGRect, size: CGFloat
        @MainActor init?(_ name: String, _ size: CGFloat) {
            guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular)) else { return nil }
            let k: CGFloat = 8, w = Int(i.size.width * k), h = Int(i.size.height * k)
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.scaleBy(x: k, y: k)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            i.draw(in: CGRect(origin: .zero, size: i.size)); NSGraphicsContext.restoreGraphicsState()
            guard let pixels = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var left = w, right = -1, top = h, bottom = -1
            for y in 0..<h { for x in 0..<w where pixels[(y * w + x) * 4 + 3] > 60 { left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y) } }
            guard right >= 0 else { return nil }
            image = i; self.size = size
            ink = CGRect(x: CGFloat(left) / k, y: CGFloat(h - 1 - bottom) / k, width: CGFloat(right - left + 1) / k, height: CGFloat(bottom - top + 1) / k)
        }
        func draw(at p: CGPoint, _ how: NSCompositingOperation) { image.draw(at: CGPoint(x: p.x - ink.minX, y: p.y - ink.minY), from: .zero, operation: how, fraction: 1) }
    }
}
