import AppKit
import SwiftUI
import HelperCore
import os

/// Whose colour. A product's own, a step of it for its next accounts, a calm slate for Macs, or ink for what belongs to nobody.
struct Hue: Hashable { var family: Family, step = 0, own: UInt32? = nil        // own: a colour for this account alone
    /// The product: the id of its brand, which for a provider with accounts is `Provider.rawValue`. "mac" and "plain" are the two that are nobody's.
    struct Family: RawRepresentable, Hashable, Sendable { var rawValue: String; init(rawValue: String) { self.rawValue = rawValue }
        static let claude = Family(rawValue: "claude"), codex = Family(rawValue: "codex"), google = Family(rawValue: "antigravity"), grok = Family(rawValue: "grok"), opencode = Family(rawValue: "opencode"), gemini = Family(rawValue: "gemini"), mac = Family(rawValue: "mac"), plain = Family(rawValue: "plain") }
    static let claude = Hue(family: .claude), codex = Hue(family: .codex), google = Hue(family: .google), grok = Hue(family: .grok), mac = Hue(family: .mac), plain = Hue(family: .plain)
    static func of(_ p: Provider, _ step: Int = 0) -> Hue { .init(family: .init(rawValue: p.rawValue), step: step) }
    /// By the id of a brand, for products without an account here: Grok, Gemini and all others. No id is nobody's.
    static func of(brand id: String?, _ step: Int = 0) -> Hue { id.map { .init(family: .init(rawValue: $0), step: step) } ?? .plain }
    /// What was used. Solid always means used.
    var solid: Color { Colours.colour(self) }
    /// What is still there to use.
    var pale: Color { solid.opacity(Self.paleness) }
    static let paleness = 0.28
}
/// Every provider's colour, light and dark, from its own pages or app icon, moved in lightness only until it is readable. The sources are in A2-charts.md.
enum Colours {
    /// Source: what the provider uses. Light and dark: what is drawn.
    static let shipped: [Hue.Family: (source: UInt32, light: UInt32, dark: UInt32)] = [
        .claude: (0xD97757, 0xC6613F, 0xD97757), .codex: (0x505DF7, 0x4B3FE4, 0x8B7DFF), .google: (0x5CC6FC, 0x1B8FC6, 0x5CC6FC), .grok: (0x000000, 0x26272B, 0xE6E7EB), .opencode: (0x211E1E, 0x4B4646, 0xCFC7C7), .gemini: (0x4285F4, 0x4285F4, 0x8AB4F8), .mac: (0x7C8794, 0x64707D, 0x9AA4B0), .plain: (0x555E6B, 0x555E6B, 0xBBC3CE)]     // OpenCode's own marks are black and white only, like Grok's: its grey is a warmer one, so the two are apart. Gemini's blue on a dark ground is Google's own for dark pages, as its usual blue there is a Mac's
    /// The main colour of products that have no account here, and of GitHub Copilot and Muse Code, whose makers' colours are these. Any other product gets a quiet colour made from its id, the same on every Mac.
    static let products: [String: UInt32] = ["openai": 0x10A37F, "copilot": 0x8534F3, "muse": 0x0866FF, "meta": 0x0866FF, "mistral": 0xFA520F, "deepseek": 0x4D6BFE, "qwen": 0x615CED, "perplexity": 0x20808D]
    private static func base(_ f: Hue.Family) -> (light: Lab, dark: Lab) {
        if let s = shipped[f] { return (Lab(s.light), Lab(s.dark)) }
        if let hex = products[f.rawValue] { return (Lab(hex).readable(dark: false), Lab(hex).readable(dark: true)) }
        // From yellow round to violet: never the red of a real fault.
        let n = f.rawValue.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }, turn = (80 + Double((n ^ n >> 32) % 240)) * .pi / 180
        func at(_ l: Double) -> Lab { .init(l: l, a: 0.085 * cos(turn), b: 0.085 * sin(turn)) }
        return (at(0.52).readable(dark: false), at(0.76).readable(dark: true))
    }
    /// What the person picked for a provider, and for one account by its id. In the app this comes from `panel.colours`, which follows to the other Macs.
    static let store = ChartColourStore()
    @MainActor static var picked: [Hue.Family: UInt32] {
        get { store.value.picked }
        set { var next = store.value; next.picked = newValue; store.replace(next) }
    }
    static var accounts: [String: UInt32] { store.value.accounts }
    static func shippedColour(_ h: Hue) -> Color { let f = h.family; return kept(.init(hue: .init(family: f), isShipped: true)) { base(f) } }
    /// A colour for light and dark is made once and kept. Made again it would be the same to the eye and yet not equal, so every picture that holds one would look changed at every reading and be drawn anew.
    private struct Shade: Hashable { var hue: Hue, picked: UInt32? = nil, isShipped = false }
    private static let made = OSAllocatedUnfairLock(initialState: [Shade: Color]())
    private static func kept(_ s: Shade, _ of: () -> (light: Lab, dark: Lab)) -> Color {
        if let c = made.withLock({ $0[s] }) { return c }
        let b = of(), l = b.light.ns, d = b.dark.ns, c = Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
        // Two may have made it at once: the first one counts for both.
        return made.withLock { m in if let c = m[s] { return c }; if m.count >= 500 { m = [:] }; m[s] = c; return c }
    }
    static func colour(_ h: Hue) -> Color { kept(.init(hue: h, picked: store.value.picked[h.family])) { both(h) } }
    static func both(_ h: Hue) -> (light: Lab, dark: Lab) {
        if let own = h.own { return (Lab(own).readable(dark: false), Lab(own).readable(dark: true)) }                      // one account with a colour of its own
        let first = store.value.picked[h.family].map { (light: Lab($0).readable(dark: false), dark: Lab($0).readable(dark: true)) } ?? base(h.family)
        return (step(first.light, h.step, dark: false), step(first.dark, h.step, dark: true))
    }
    /// Four accounts of one provider, all of its family and all readable: the second a little round the wheel, the third deeper, the fourth both. Lightness goes with it, so they are apart for every eye. Never into the red of a fault. A grey has only lightness.
    /// A fifth starts again, and its name stands beside it.
    private static func step(_ c: Lab, _ n: Int, dark: Bool) -> Lab {
        let n = n % 4; guard n > 0 else { return c }
        guard c.chroma >= 0.05 else { return c.lighter((c.l < 0.5 ? 1 : -1) * [0, 0.14, 0.24, 0.07][n]) }
        let turned = c.turned(34), base = n == 2 ? c : turned, ground = Lab(dark ? 0x202124 : 0xF7F7F8), others = (0..<n).map { step(c, $0, dark: dark) }
        let ways: [Double] = switch (n, dark) { case (1, false): [0.1, 0.06, 0.04, -0.05, -0.08, -0.12]; case (1, true): [0.09, 0.06, -0.08, -0.12]; case (2, false): [-0.12, 0.12, 0.16, -0.16]; case (2, true): [-0.13, -0.1, 0.1, 0.13]; case (_, false): [-0.14, 0.16, -0.18, 0.2]; default: [-0.12, 0.12, -0.16, 0.16] }
        for far in [0.08, 0.05] { for w in ways { let l = base.lighter(w); if l.l >= 0.17, l.contrast(ground) >= 3.05, others.allSatisfy({ $0.apart(l) >= far }) { return l } } }
        return c.lighter((dark ? 0.075 : -0.075) * [0, 2, 1, 3][n]).readable(dark: dark)
    }
    /// True when the picked colour had to change to be readable in that appearance.
    static func wasMoved(_ hex: UInt32, dark: Bool) -> Bool { let a = Lab(hex), b = a.readable(dark: dark); return abs(a.l - b.l) > 0.012 }
}
/// OKLab, in which an equal step looks equal. Hue and strength stay, lightness moves.
struct Lab: Equatable { var l: Double, a: Double, b: Double
    /// How much colour there is. Under 0.05 the eye takes it for a grey.
    var chroma: Double { (a * a + b * b).squareRoot() }
    init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }
    init(_ hex: UInt32) {
        func lin(_ v: UInt32) -> Double { let v = Double(v & 255) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = lin(hex >> 16), g = lin(hex >> 8), b = lin(hex), x = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), y = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b), z = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        self.init(l: 0.2104542553 * x + 0.793617785 * y - 0.0040720468 * z, a: 1.9779984951 * x - 2.428592205 * y + 0.4505937099 * z, b: 0.0259040371 * x + 0.7827717662 * y - 0.808675766 * z)
    }
    private var linear: (Double, Double, Double) {
        let x = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3), y = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3), z = pow(l - 0.0894841775 * a - 1.291485548 * b, 3)
        return (4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z, -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z, -0.0041960863 * x - 0.7034186147 * y + 1.707614701 * z)
    }
    private var fits: Bool { let c = linear; return [c.0, c.1, c.2].allSatisfy { $0 > -0.0005 && $0 < 1.0005 } }
    /// Weaker only when no screen could show it.
    private var shown: Lab { var c = self; while !c.fits, abs(c.a) + abs(c.b) > 0.001 { c.a *= 0.97; c.b *= 0.97 }; return c }
    var ns: NSColor { let c = shown.linear; func g(_ v: Double) -> Double { let v = min(1, max(0, v)); return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055 }; return NSColor(srgbRed: g(c.0), green: g(c.1), blue: g(c.2), alpha: 1) }
    var brightness: Double { let c = shown.linear; return 0.2126 * min(1, max(0, c.0)) + 0.7152 * min(1, max(0, c.1)) + 0.0722 * min(1, max(0, c.2)) }
    func contrast(_ o: Lab) -> Double { let x = brightness, y = o.brightness; return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
    func apart(_ o: Lab) -> Double { ((l - o.l) * (l - o.l) + (a - o.a) * (a - o.a) + (b - o.b) * (b - o.b)).squareRoot() }
    /// Round the wheel by so many degrees, or the other way where that would be the red of a fault.
    func turned(_ degrees: Double) -> Lab {
        let h = atan2(b, a) * 180 / .pi, to = (h + degrees + 720).truncatingRemainder(dividingBy: 360), t = (to < 32 || to > 345 ? h - degrees : to) * .pi / 180
        return .init(l: l, a: chroma * cos(t), b: chroma * sin(t))
    }
    func lighter(_ d: Double) -> Lab { .init(l: min(0.97, max(0.12, l + d)), a: a, b: b) }
    /// 3.3 to 1 against the plot: a little over the 3 to 1 that marks need.
    func readable(dark: Bool) -> Lab { let g = Lab(dark ? 0x202124 : 0xF7F7F8); var c = self; for _ in 0..<300 { if c.contrast(g) >= 3.3 { return c }; c.l += dark ? 0.004 : -0.004 }; return c }
}
/// What a mark says. Its form says it too, so nothing depends on the colour:
/// solid was used · pale is still to use · an empty outline was lost · slanted stripes are not known · a line along the middle waits · dots were read again. On a Mac's lane: half height is little room, full height is none.
enum Mark: Int, Hashable, Comparable { case room, pale, again, used, waits, lost, tight, full, fault, unknown
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    func ink(_ h: Hue) -> Color { switch self { case .room: ChartInk.rest; case .pale: h.pale; case .used, .again, .waits, .tight, .full, .lost: h.solid; case .fault: ChartInk.fault; case .unknown: ChartInk.hatch } }
}
enum ChartInk {
    static let aim = DashLook.reference, rest = DashLook.track, ground = DashLook.plot
    static let hatch = Look.dynamic(0x858E9A, 0x7E8895)
    /// Only for a thing that is broken, such as a full disk. Never for an allowance, a chat or an agent.
    static let fault = Look.dynamic(0xB0203F, 0xFF5C78)
}
