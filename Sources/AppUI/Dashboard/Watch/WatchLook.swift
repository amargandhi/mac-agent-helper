import AppKit
import SwiftUI
import HelperCore

/// The colours and sizes of Watch. Tokens are sea green, the processor blue and graphics gold, on every Mac and in both appearances. Each has at least 4.5 to 1 against the page.
enum WatchInk {
    static let sea = Look.dynamic(0x007F63, 0x50DFBC), blue = Look.dynamic(0x1266D1, 0x6FAFFF), gold = Look.dynamic(0xB45809, 0xF3A04B), memory = Look.dynamic(0x64707D, 0x9AA4B0)
    /// The main button. White words on it.
    static let button = Look.dynamic(0x007B61, 0x007B61)
    static let ask = Look.dynamic(0xB45809, 0xF7B04A)
    static func color(_ r: WatchReading) -> Color? { switch r { case .tokens: sea; case .cpu: blue; case .gpu: gold; case .memory: memory; default: nil } }
    /// The bar of a limit. There is no violet on this page, so Codex is blue here unless the person picked a colour.
    @MainActor static func limit(_ h: Hue) -> Color { h.family == .codex && h.own == nil && Colours.picked[.codex] == nil ? blue : h.solid }
    /// The signals of each Mac in the entrance. They stand beside their Macs, so the colours only tell neighbours apart.
    static func signal(_ i: Int) -> Color { [sea, blue, gold][i % 3] }
}
/// Where things stand on the page, from its width alone.
struct WatchRoom: Equatable {
    var width: CGFloat, height: CGFloat, lanes: Int
    /// How many rows the agents of each Mac take, the same on all of them, so the lines of two Macs are as high as each other.
    var rows = 1
    var isWide: Bool { width >= 1100 }
    var isSmall: Bool { width < 760 }
    var edge: CGFloat { isSmall ? 16 : DashLook.edge }
    /// The page is never wider than the other pages, and stands in the middle.
    var content: CGFloat { min(width, DashLook.widest) - 2 * edge }
    var left: CGFloat { (width - content) / 2 }
    var machine: CGFloat { isWide ? 164 : isSmall ? 116 : 140 }
    var column: CGFloat { isWide ? 172 : isSmall ? 144 : 150 }
    var plot: CGFloat { max(120, content - machine - column) }
    static let head: CGFloat = 76, bar: CGFloat = 34, ruler: CGFloat = 20, foot: CGFloat = 32
    /// How many accounts stand under the lanes, and the room they take: three lines each in a tall window, two in a lower one.
    static let few = 4
    var accounts: Int { height > 860 ? 5 : Self.few }
    var below: CGFloat { 52 + (accounts > Self.few ? 46 : 34) * CGFloat(accounts) }
    /// Seven readings under each other, with air to those of the next Mac.
    static let air: CGFloat = 6, line: CGFloat = 15
    var least: CGFloat { 7 * Self.line + 2 * Self.air + 2 }
    var lane: CGFloat { WatchRules.lane(lanes, room: height - Self.head - Self.bar - Self.ruler - Self.foot - below, least: least) }
    var chips: CGFloat { 26 * CGFloat(rows) + 4 }
    /// The agents may take up to three rows, as long as the lines keep the height they have in the lowest lane.
    var mostRows: Int { max(1, min(3, Int((lane - (least - 30) - 4) / 26))) }
    var picture: CGFloat { min(isWide ? 74 : isSmall ? 46 : 60, lane - 62) }
}

@MainActor enum WatchWords {
    static let tab = say("Settings.watch"), title = say("Watch.title"), start = say("Watch.start"), stop = say("Watch.stop"), about = say("Watch.about")
    static let rate = say("Watch.rate"), now = say("Watch.now"), back = say("Watch.back"), hint = say("Watch.hint"), replay = say("Watch.replay"), waiting = say("Watch.waiting"), older = say("Watch.noTokens")
    static let awaitingSample = say("Settings.state.waiting")
    static let recovering = PanelWords.join([DashWords.networkUp, awaitingSample])
    static let choose = say("Watch.choose"), own = say("Watch.own"), branch = say("Watch.branch"), agent = say("Watch.detail"), live = say("Live.choice"), readings = say("Watch.askReading")
    static func stopped(_ t: Double) -> String { say("Watch.stoppedAt", clock(t)) }
    static func at(_ t: Double) -> String { say("Watch.at", time(t)) }
    static func until(_ t: Double) -> String { say("Watch.until", time(t)) }
    static func last(_ minutes: Int) -> String { say("Watch.last", Figures.span(Double(minutes) * 60)) }
    /// `isPart`: a Mac is missing in it, so it is said as "at least" and is never rounded up.
    static func perSecond(_ v: Double, isPart: Bool = false) -> String { say("Watch.perSecond", rate(isPart ? floor(v) : v)) }
    /// Down to the last digit that `Figures.tokens` shows.
    static func floor(_ v: Double) -> Double {
        for u in [1e9, 1e6, 1e3] where v >= u { let step = v / u < 9.95 ? u / 10 : u; return (v / step + 1e-9).rounded(.down) * step }
        return v.rounded(.down)
    }
    /// The same for `Figures.dollars`.
    static func floorDollars(_ v: Double) -> Double { v >= 10 ? v.rounded(.down) : (v * 100 + 1e-7).rounded(.down) / 100 }
    /// Tokens per second with as many digits as can be read in passing.
    static func rate(_ v: Double) -> String { v < 1000 ? F.number(v) : Figures.tokens(Int(v)) }
    static func clock(_ t: Double) -> String { PanelWords.clock(Date(timeIntervalSince1970: t)) }
    static func time(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(Date.FormatStyle(locale: Figures.locale).hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits).second(.twoDigits)) }
    static func title(_ r: WatchReading) -> String {
        switch r { case .tokens: rate; case .cpu: DashWords.processor; case .gpu: DashWords.graphics; case .memory: DashWords.memoryColumn; case .temperature: StatsWords.temperature; case .network: DashWords.network; case .cost: DashWords.cost }
    }
    /// Beside its figure, where the unit is said already.
    static func short(_ r: WatchReading) -> String { r == .tokens ? DashWords.tokens : r == .cost ? say("Usage.cost") : title(r) }
    /// A figure, or a dash where nothing was read. Never nought for that.
    static let none = "–"
    static func value(_ r: WatchReading, _ v: Double?, total: Int64? = nil) -> String {
        guard let v else { return none }
        switch r {
        case .tokens: return perSecond(v)
        case .memory: return total.map { Figures.memory(Int64(v / 100 * Double($0))) } ?? DashWords.percent(v)
        case .temperature: return StatsWords.celsius(v)
        case .network: return LiveMetric.network.words(v)
        case .cost: return Figures.dollars(v)
        default: return DashWords.percent(v)
        }
    }
    static func burn(_ points: Double, _ minutes: Double) -> String { say("Watch.burn", DashWords.percent(points), Figures.span(minutes * 60)) }
    static func full(_ from: String, _ to: String?) -> String { to.map { say("Watch.fullBetween", from, $0) } ?? say("Watch.fullFrom", from) }
    static func money(_ u: WatchUse?, isPart: Bool = false) -> String {
        guard let u, let d = u.usd else { return none }
        return u.atLeast == true ? "≥ " + Figures.dollars(floorDollars(d)) : Figures.dollars(isPart ? floorDollars(d) : d)
    }
    static func tokens(_ u: WatchUse?, isPart: Bool = false) -> String { u.map { Figures.tokens(isPart ? Int(floor(Double($0.tokens))) : $0.tokens) } ?? none }
    /// How it was at the moment that is looked at.
    static func state(_ a: WatchAgent, _ m: WatchRules.Moment) -> String {
        switch m { case .before: none; case .asks: say("Chat.askedForYou"); case .ended: say("Chat.stop.finished"); case .works: a.state == .quiet ? state(a) : DashWords.working }
    }
    static func state(_ a: WatchAgent) -> String {
        switch a.state { case .waiting: say("Chat.askedForYou"); case .quiet: DashWords.maybeStuck; case .ended: say("Chat.stop.finished"); case .working: DashWords.working; case .unknown: DashWords.unknown }
    }
}
