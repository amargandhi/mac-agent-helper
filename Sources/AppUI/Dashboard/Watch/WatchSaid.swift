import AppKit
import SwiftUI

/// A part of the page that follows the readings by itself. The board tells it once for each step; it looks whether what it shows is another, and draws only then.
/// So a new figure is one small layer, and SwiftUI lays nothing out for it.
@MainActor protocol WatchFollower: AnyObject { func follow() }

/// The colours of Watch as layers take them, worked out once for each appearance.
struct WatchInks {
    let sea, blue, gold, memory, ask, ground, plain, quiet: CGColor, name: NSAppearance.Name
    @MainActor private static var known: [NSAppearance.Name: WatchInks] = [:]
    @MainActor static func of(_ v: NSView) -> WatchInks {
        let a = v.effectiveAppearance; if let k = known[a.name] { return k }
        var out: WatchInks?
        a.performAsCurrentDrawingAppearance { func ink(_ c: Color) -> CGColor { NSColor(c).cgColor }
            out = WatchInks(sea: ink(WatchInk.sea), blue: ink(WatchInk.blue), gold: ink(WatchInk.gold), memory: ink(WatchInk.memory), ask: ink(WatchInk.ask), ground: ink(Look.ground), plain: ink(.primary), quiet: ink(PanelLook.quiet), name: a.name) }
        known[a.name] = out!; return out!
    }
    func of(_ r: WatchReading) -> CGColor? { switch r { case .tokens: sea; case .cpu: blue; case .gpu: gold; case .memory: memory; default: nil } }
    func of(_ t: WatchTint) -> CGColor { switch t { case .plain: plain; case .quiet: quiet; case .sea: sea } }
}
enum WatchTint { case plain, quiet, sea
    var color: Color { switch self { case .plain: .primary; case .quiet: PanelLook.quiet; case .sea: WatchInk.sea } }
}

/// Words as pictures for layers, with digits that are all equally wide.
@MainActor enum WatchType {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static var fonts: [String: NSFont] = [:]
    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont { let k = "\(size) \(weight.rawValue)"; if let f = fonts[k] { return f }; let f = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight); fonts[k] = f; return f }
    static func line(_ s: String, _ f: NSFont, _ ink: CGColor) -> CTLine { CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink])) }
    static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }
    /// Cut to `most` with a dot-dot-dot, where it is longer.
    static func cut(_ s: String, _ f: NSFont, _ ink: CGColor, most: CGFloat) -> CTLine { let l = line(s, f, ink); return width(l) <= most ? l : CTLineCreateTruncatedLine(l, Double(max(0, most)), .end, line("…", f, ink)) ?? l }
    /// A picture with the origin at the top left, as the views have it.
    static func picture(_ size: CGSize, _ scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up)); guard w > 0, h > 0 else { return nil }
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: scale, y: scale); c.translateBy(x: 0, y: CGFloat(h) / scale); c.scaleBy(x: 1, y: -1); c.setShouldSmoothFonts(false); draw(c); return c.makeImage()
    }
    /// A line of words in such a picture, its baseline at `y`.
    static func put(_ l: CTLine, x: CGFloat, y: CGFloat, _ c: CGContext) { c.saveGState(); c.textMatrix = CGAffineTransform(scaleX: 1, y: -1); c.textPosition = .init(x: x, y: y); CTLineDraw(l, c); c.restoreGState() }
    /// Where the baseline stands in a line of this height, on a whole pixel.
    static func base(_ f: NSFont, in height: CGFloat, _ scale: CGFloat) -> CGFloat { (((height - (f.ascender - f.descender)) / 2 + f.ascender) * scale).rounded() / scale }
}

/// What all following parts have in common: a layer that AppKit leaves alone, and everything anew when the colours or the pixels become others.
class WatchLeaf: NSView, WatchFollower {
    override var isFlipped: Bool { true }
    var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layerContentsRedrawPolicy = .never; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { nil }
    func follow() {}
    /// All of it again: another size, other colours, another screen.
    func renew() {}
    private var size = CGSize.zero
    override func layout() { super.layout(); if size != bounds.size { size = bounds.size; renew() } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); renew() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); renew() }
    /// Changes of layers that are simply there, without a movement.
    static func still(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit() }
}

/// How a following text looks.
struct WatchLetters: Equatable {
    var size: CGFloat, weight = NSFont.Weight.regular, tint = WatchTint.plain, isTrailing = false
    /// How much smaller it may become where the room is short.
    var least: CGFloat = 1
}
/// One text that follows the readings, in a layer of its own.
final class WatchSaidView: WatchLeaf {
    var says: () -> String = { "" }
    var look = WatchLetters(size: 12) { didSet { if look != oldValue { renew() } } }
    /// The form its room was laid out for, and who hears that it needs another.
    var form = "", outgrown: () -> Void = {}
    private(set) var text: String?, draws = 0
    private let ink = CALayer()
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    /// Digits are equally wide, so only another number of them, or another unit, needs another room.
    static func form(_ s: String) -> String { String(s.map { $0.isNumber ? "0" : $0 }) }
    override func follow() { let t = says(); guard t != text else { return }; text = t; if Self.form(t) != form { outgrown() }; renew() }
    override func renew() {
        guard let t = text, let host = layer, bounds.width > 0 || !t.isEmpty else { return }
        draws += 1; let inks = WatchInks.of(self), s = scale
        var f = WatchType.font(look.size, look.weight), l = WatchType.line(t, f, inks.of(look.tint)), wide = WatchType.width(l)
        if look.least < 1, bounds.width > 4, wide > bounds.width + 0.5 { f = WatchType.font((look.size * max(look.least, bounds.width / wide) * 4).rounded(.down) / 4, look.weight); l = WatchType.line(t, f, inks.of(look.tint)); wide = WatchType.width(l) }
        let tall = (f.ascender - f.descender).rounded(.up) + 2, high = bounds.height > 0 ? bounds.height : tall, base = WatchType.base(f, in: high, s), top = ((base - f.ascender - 1) * s).rounded(.down) / s
        let left = look.isTrailing ? ((bounds.width - wide) * s).rounded() / s : 0
        Self.still {
            if ink.superlayer == nil { ink.contentsGravity = .topLeft; host.addSublayer(ink) }
            ink.isHidden = t.isEmpty; guard !t.isEmpty else { return }
            let box = CGSize(width: ((wide + 3) * s).rounded(.up) / s, height: (tall * s).rounded(.up) / s)
            ink.contentsScale = s; ink.contents = WatchType.picture(box, s) { WatchType.put(l, x: 1, y: base - top, $0) }; ink.frame = .init(origin: .init(x: left - 1, y: top), size: box)
        }
    }
}
/// The same on the page. Its room is that of the words with their digits, so a new figure moves nobody, and another digit gives it another room.
struct WatchSaid: View {
    let board: WatchBoard, look: WatchLetters, says: @MainActor () -> String
    init(_ board: WatchBoard, _ look: WatchLetters, says: @escaping @MainActor () -> String) { self.board = board; self.look = look; self.says = says }
    @Observable final class Room { var turn = 0 }
    @State private var room = Room()
    var body: some View {
        let _ = room.turn, form = WatchSaidView.form(says())
        Text(form.isEmpty ? " " : form).font(.system(size: look.size, weight: Self.weight(look.weight))).monospacedDigit().lineLimit(1).minimumScaleFactor(look.least).hidden().accessibilityHidden(true)
            .overlay { WatchInkWell(board: board, look: look, form: form, room: room, says: says) }
    }
    static func weight(_ w: NSFont.Weight) -> Font.Weight { w == .semibold ? .semibold : w == .medium ? .medium : .regular }
}
/// A following text in a room that somebody else gives it.
struct WatchInkWell: NSViewRepresentable {
    let board: WatchBoard, look: WatchLetters; var form = "", room: WatchSaid.Room?
    let says: @MainActor () -> String
    func makeNSView(context: Context) -> WatchSaidView { let v = WatchSaidView(); update(v); board.join(v); return v }
    func updateNSView(_ v: WatchSaidView, context: Context) { update(v) }
    private func update(_ v: WatchSaidView) { v.look = look; v.says = says; v.form = form; v.outgrown = { [weak room] in room?.turn += 1 }; v.follow() }
}

/// The readings of one Mac under each other, in the person's order, all of the same moment. The names stay; the figures are one layer that is drawn when one of them is another.
final class WatchColumnView: WatchLeaf, NSViewToolTipOwner {
    struct Row: Equatable { var reading: WatchReading, value: String, tint: WatchTint }
    var rows: () -> [Row] = { [] }, about: (WatchReading) -> String = { _ in "" }
    var isSmall = false { didSet { if isSmall != oldValue { renew() } } }
    private(set) var draws = 0
    private var shown: [Row] = [], names = CALayer(), values = CALayer(), named: [String] = [], tips: [WatchReading] = []
    override func follow() { let r = rows(); guard r != shown else { return }; shown = r; draw() }
    override func renew() { named = []; draw() }
    private func place(_ i: Int) -> (top: CGFloat, height: CGFloat) { let n = CGFloat(max(1, shown.count)), all = bounds.height - 2 * WatchRoom.air, r = min(24, all / n); return (WatchRoom.air + (all - r * n) / 2 + CGFloat(i) * r, r) }
    private func draw() {
        guard let host = layer, bounds.width > 40, bounds.height > 20, !shown.isEmpty else { return }
        draws += 1; let s = scale, inks = WatchInks.of(self), small = WatchType.font(12, .regular), pad: CGFloat = isSmall ? 11 : 14, start = pad + (isSmall ? 12 : 0), w = bounds.width
        let figures = shown.map { r in WatchType.line(r.value, WatchType.font(13, r.reading == .tokens ? .semibold : .medium), inks.of(r.tint)) }, wides = figures.map(WatchType.width)
        Self.still {
            if names.superlayer == nil { for l in [names, values] { l.contentsGravity = .topLeft; host.addSublayer(l) } }
            // A name is smaller or cut only where the figure beside it needs the room, so it is drawn again only when that changes.
            let words = zip(shown, wides).map { r, wide in let t = WatchWords.short(r.reading), most = w - wide - 10 - start; return ChartType.width(t) <= most ? t : t + " \(Int(most))" }
            if words != named {
                named = words; names.contentsScale = s; names.frame = bounds
                names.contents = WatchType.picture(bounds.size, s) { c in
                    for (i, r) in shown.enumerated() { let p = place(i)
                        if isSmall, let k = inks.of(r.reading) { c.setFillColor(k); c.fillEllipse(in: .init(x: pad, y: p.top + p.height / 2 - 3, width: 6, height: 6)) }
                        let t = WatchWords.short(r.reading), most = w - wides[i] - 10 - start, wide = ChartType.width(t), f = wide <= most ? small : WatchType.font((12 * max(0.8, most / max(1, wide)) * 4).rounded(.down) / 4, .regular)
                        WatchType.put(WatchType.cut(t, f, inks.quiet, most: most), x: start, y: p.top + WatchType.base(small, in: p.height, s), c) }
                }
            }
            let most = ((wides.max() ?? 0) + 3).rounded(.up), box = CGRect(x: w - most, y: 0, width: most, height: bounds.height)
            values.contentsScale = s; values.frame = box
            values.contents = WatchType.picture(box.size, s) { c in for (i, l) in figures.enumerated() { let p = place(i); WatchType.put(l, x: most - ((wides[i]) * s).rounded() / s, y: p.top + WatchType.base(WatchType.font(13, .medium), in: p.height, s), c) } }
        }
        let all = shown.map(\.reading); if tips != all || toolTipSize != bounds.size { tips = all; toolTipSize = bounds.size; removeAllToolTips(); for i in all.indices { let p = place(i); addToolTip(.init(x: 0, y: p.top, width: w, height: p.height), owner: self, userData: nil) } }
    }
    private var toolTipSize = CGSize.zero
    /// Asked when the pointer rests on a row, so it says how it is then.
    func view(_ v: NSView, stringForToolTip t: NSView.ToolTipTag, point p: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        shown.indices.first { let r = place($0); return p.y >= r.top && p.y < r.top + r.height }.map { about(shown[$0].reading) } ?? ""
    }
}
struct WatchFigures: NSViewRepresentable {
    let board: WatchBoard, state: WatchLaneState, isSmall: Bool
    func makeNSView(context: Context) -> WatchColumnView { let v = WatchColumnView(); update(v); board.join(v); return v }
    func updateNSView(_ v: WatchColumnView, context: Context) { update(v) }
    private func update(_ v: WatchColumnView) {
        v.isSmall = isSmall
        v.rows = { [board, state] in board.layout.readings.map { r in let x = Self.said(r, state.lane, board); return .init(reading: r, value: x ?? WatchWords.none, tint: x == nil ? .quiet : r == .tokens ? .sea : .plain) } }
        v.about = { [board, state] r in Self.help(r, state.lane, board) }; v.follow()
    }
    static func help(_ r: WatchReading, _ l: WatchLane, _ b: WatchBoard) -> String {
        if r == .cost { let t = b.cursor ?? b.span.end, isPart = WatchRules.sum(l, b.span, to: t) != nil && !WatchRules.isCounted(l, at: t); return PanelWords.join([WatchWords.title(r), b.cursor.map { WatchWords.until($0) } ?? WatchWords.last(b.layout.minutes), isPart ? DashWords.partCounted : nil]) }
        // Compute age on demand. The board needs no clock while a Mac is away.
        if b.isOn, !b.isBack, !l.isLive {
            guard let at = l.sample.at else { return WatchWords.title(r) }
            let age = Date(timeIntervalSince1970: at).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated).locale(Figures.locale))
            return PanelWords.join([WatchWords.title(r), PanelWords.lastRead(WatchWords.time(at)), age])
        }
        guard r == .network, let p = WatchRules.point(l.points, at: b.cursor ?? b.edge, r), let d = p.down, let u = p.up else { return WatchWords.title(r) }
        return PanelWords.join([say("Live.down", LiveMetric.network.words(Double(d))), say("Live.up", LiveMetric.network.words(Double(u)))])
    }
    /// The words of a reading. nil: it is not known. What a Mac has cost is that of the time on the ruler, and "at least" when it has gone away since.
    static func said(_ r: WatchReading, _ l: WatchLane, _ b: WatchBoard) -> String? {
        guard r == .cost else { return value(r, l, b).map { WatchWords.value(r, $0, total: l.memoryTotal) } }
        let u = WatchRules.sum(l, b.span, to: b.cursor ?? b.span.end); return u?.usd == nil ? nil : WatchWords.money(u)
    }
    /// At the moment somebody looks at, or now. A Mac that does not answer has no reading of now.
    static func value(_ r: WatchReading, _ l: WatchLane, _ b: WatchBoard) -> Double? {
        guard let t = b.cursor ?? (l.isLive ? l.last?.at : b.isOn ? nil : b.edge) else { return nil }
        return r == .tokens ? WatchRules.rate(l, at: t) : WatchRules.value(r, l.points, at: t)
    }
}

/// The tokens of each ten seconds in the head of the page.
final class WatchPulseView: WatchLeaf {
    var bars: () -> [Int] = { [] }
    private var shown: [Int] = []
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func follow() { let b = bars(); guard b != shown else { return }; shown = b; renew() }
    override func renew() {
        guard let host = layer, bounds.width > 4, bounds.height > 4 else { return }
        let all = shown, size = bounds.size, sea = WatchInks.of(self).sea
        Self.still {
            host.contentsScale = scale; host.contentsGravity = .topLeft
            host.contents = all.isEmpty ? nil : WatchType.picture(size, scale) { c in
                let top = Double(max(1, all.max() ?? 1)), step = size.width / Double(max(1, all.count)), wide = max(1.5, step * 0.62)
                for (i, n) in all.enumerated() {
                    let h = n == 0 ? 1.5 : max(3, size.height * Double(n) / top), r = CGRect(x: Double(i) * step, y: size.height - h, width: wide, height: h), round = min(wide, h) / 2
                    c.setFillColor(sea.copy(alpha: 0.25 + 0.75 * Double(i + 1) / Double(all.count))!); c.addPath(CGPath(roundedRect: r, cornerWidth: round, cornerHeight: round, transform: nil)); c.fillPath()
                }
            }
        }
    }
}
struct WatchPulse: NSViewRepresentable {
    let board: WatchBoard
    func makeNSView(context: Context) -> WatchPulseView { let v = WatchPulseView(); v.bars = { [board] in board.summary.pulse }; v.follow(); board.join(v); return v }
    func updateNSView(_ v: WatchPulseView, context: Context) { v.follow() }
}
