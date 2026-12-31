import Foundation
import HelperCore

/// One reading as the menu bar draws it. Two that are equal are the same picture, so nothing is drawn again.
struct StripCell: Equatable, Identifiable {
    /// What says whose reading it is. A product stands with its own mark, made in one colour; `hasPicture` is part of it because the mark is found a moment later.
    enum Sign: Equatable { case none, symbol(String), text(String), brand(String, hasPicture: Bool) }
    var item: StripItem, sign = Sign.none
    /// Small, before the figure: which Mac, which account or which limit, where the sign alone leaves that open.
    var note = ""
    var value = "", valueSymbol: String?
    /// The widest this reading can ever be. The room is made for these, so a new figure never moves anything.
    var widest: [String] = []
    /// 0 to 1, in steps that can be told apart. nil: not known, or drawn as text.
    var share: Double?
    /// Off: there, and faint.
    var isFaint = false
    var hue: Hue?
    /// For VoiceOver and under the pointer.
    var spoken = ""
    var id: String { item.id }
    /// It takes the whole height, also where the others stand in two lines.
    var isTall: Bool { item.isFace || item.look == .ring }
    static let dash = "–"
}
struct StripPicture: Equatable {
    var cells: [StripCell] = [], twoLines = false, coloured = false
    var isPlain: Bool { cells.allSatisfy(\.item.isFace) }
    var hasFace: Bool { cells.contains(where: \.item.isFace) }
    /// Everything but the face, which says its own words first.
    var spoken: String { cells.filter { !$0.item.isFace }.map(\.spoken).joined(separator: ", ") }
}

/// Words, signs and widths for the readings that `StripReader` makes. It reads nothing.
@MainActor struct StripFacts {
    let model: AppModel, strip: MenuStrip, now: Date
    private let reader: StripReader, names: [String: String], hues: [String: Hue]
    init(_ m: AppModel, strip: MenuStrip? = nil, now: Date = Date()) {
        model = m; let strip = strip ?? m.panel.menuStrip; self.strip = strip; self.now = now; reader = m.stripReader(now: now)
        let needsNames = strip.items.contains { $0.kind.about == .limit }
        names = needsNames ? AccountNames.short(m.fleet?.accounts ?? []) : [:]
        hues = needsNames && strip.coloured == true ? ChartColours.hues(m.fleet?.accounts ?? [], own: Colours.accounts) : [:]
    }
    var picture: StripPicture {
        // A limit of a provider that is hidden takes no room in the menu bar (accounts.shown). It stays chosen, for when it is shown again.
        let all = strip.items.filter { $0.kind.about != .limit || model.shown.shows(id: $0.of) }, items = all.isEmpty ? [StripItem(.face)] : all
        return StripPicture(cells: items.map { cell($0, among: items) }, twoLines: strip.twoLines == true, coloured: strip.coloured == true)
    }
    private func cell(_ i: StripItem, among all: [StripItem]) -> StripCell {
        var c = StripCell(item: i); guard !i.isFace else { return c }
        let r = reader.reading(i); var who: [String?] = []
        switch i.kind.about {
        case .all: c.sign = i.kind == .cost ? .none : .symbol(StripWords.symbol(i.kind))      // its figure begins with the dollar sign
        case .limit: who = limit(i, r, &c, among: all)
        case .mac: who = mac(i, r, &c)
        }
        c.widest = StripWords.widest(i.kind)
        let said = value(r, &c)
        // A share is only kept where it is drawn, in steps of half a point, so that text and small movements draw nothing.
        if i.look == .text { c.share = nil } else { c.share = r.share.map { ($0 * 48).rounded() / 48 }; c.value = ""; c.valueSymbol = nil; c.widest = [] }
        let named = who.compactMap(\.self).filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        // A limit says itself what it is, "38% used". Everything else is called by its name first.
        let isWhole = i.kind.about == .limit && r.isKnown
        c.spoken = say("Strip.spoken", (named + (isWhole ? [] : [StripWords.kind(i.kind)])).joined(separator: ", "), said); return c
    }
    /// The figure, and the same in words.
    private func value(_ r: StripReading, _ c: inout StripCell) -> String {
        let kind = c.item.kind
        switch r.value {
        case .unknown: c.value = (kind == .cost ? "$ " : "") + StripCell.dash; return PanelWords.unknown
        case .percent(let v):
            c.value = PanelWords.percent(kind.about == .limit ? v : v.rounded())
            return kind == .used ? PanelWords.used(c.value) : kind == .left ? PanelWords.left(c.value) : c.value
        case .until(let d): let s = d.timeIntervalSince(now); c.value = StripWords.span(s); return PanelWords.resetsIn(Figures.span(max(60, s), spoken: true))
        case .onTrack: c.valueSymbol = Symbols.chosen; return say("Accounts.row.onTrack")
        case .unused(let n): c.value = "↓" + PanelWords.percent(n); return say("Accounts.unused", PanelWords.percent(n))
        case .tokens(let n): c.value = Figures.tokens(n); return c.value
        case .cost(let v): c.value = StripWords.cost(v); return PanelWords.costWords(v)
        case .count(let n): c.value = Figures.number(n); return c.value
        case .bytes(let free, _): c.value = Figures.bytes(free); return c.value
        case .celsius(let v): c.value = StatsWords.celsius(v); return c.value
        case .state(let s):
            c.isFaint = s == .off || s == .starting
            if kind == .awake { c.sign = .symbol(s == .on ? Part.awake.name : Part.awakeOff.name) } else { c.sign = .symbol(s == .on ? Part.vpn.name : s == .failed ? Part.vpnProblem.name : Part.vpnOff.name) }
            return switch s { case .on: PanelWords.on; case .off: PanelWords.off; case .starting: PanelWords.connecting; case .failed: PanelWords.failed }
        }
    }
    private func limit(_ i: StripItem, _ r: StripReading, _ c: inout StripCell, among all: [StripItem]) -> [String?] {
        let provider = r.provider.flatMap(Provider.init)
        if let provider { let b = Brand.icon(of: provider); c.sign = .brand(b.id, hasPicture: StripMark.has(b)) } else { c.sign = .symbol(Part.limits.name) }
        if strip.coloured == true { c.hue = r.account.flatMap { hues[$0] } ?? provider.map { Hue.of($0) } }
        // Two accounts of one provider in the row need a name each, and two limits of one account need theirs.
        func isBeside(_ o: StripItem) -> Bool { o.kind.about == .limit && o.of != i.of && o.of.contains("/") && model.fleet?.accounts.first { $0.id == o.of }?.provider == provider }
        if provider != nil, i.of.contains("/"), all.contains(where: isBeside) { c.note = StripWords.cut(names[i.of] ?? "") }
        if i.window != .most { c.note = [c.note, StripWords.short(i.window)].filter { !$0.isEmpty }.joined(separator: " ") }
        return [provider?.title, i.of == provider?.rawValue ? nil : names[r.account ?? i.of], i.window == .most ? nil : StripWords.window(i.window)]
    }
    private func mac(_ i: StripItem, _ r: StripReading, _ c: inout StripCell) -> [String?] {
        c.sign = switch i.kind { case .cpu: .text("CPU"); case .gpu: .text("GPU"); case .memory: .text("RAM"); case .temperature: .symbol(Part.stats.name); case .battery: .symbol("battery.100percent"); case .free: .symbol(Symbols.internalDrive); case .awake: .symbol(Part.awake.name); default: .symbol(Part.vpnOff.name) }
        guard i.of != StripItem.me, r.mac == nil || r.mac != model.fleet?.me else { return [] }
        let title = HelperCore.Text.safe(reader.mac(of: i)?.title ?? i.of, max: 40)
        c.note = StripWords.cut(model.fleet.map { PanelFacts($0).short(i.of) } ?? title); return [title]
    }
}
extension AppModel {
    /// Everything the readings need, from what the app has. As old as the icon allows: after that nothing is known, and never is the last figure shown.
    func stripReader(now: Date = Date()) -> StripReader {
        var r = StripReader(fleet, now: now)
        r.isCurrent = connection == .live && lastGoodRead.map { now.timeIntervalSince($0) < Self.oldAfter } == true
        r.tokens = today?.tokensToday(now: now); r.cost = today?.costToday(now: now); r.hidden = Set(panel.hidden["usage"] ?? []); r.paces = paces(at: now)
        return r
    }
}

enum StripWords {
    static func kind(_ k: StripItem.Kind) -> String {
        switch k {
        case .face: say("Strip.kind.face"); case .used: PanelWords.usedColumn; case .left: PanelWords.leftColumn; case .reset: say("Strip.kind.reset"); case .pace: say("Strip.kind.pace")
        case .tokens: say("Settings.menu.tokens"); case .cost: DashWords.cost; case .agents: say("Strip.kind.agents"); case .cpu: "CPU"; case .gpu: "GPU"; case .memory: say("Strip.kind.memory"); case .temperature: say("Stats.temperature"); case .free: say("Strip.kind.free"); case .battery: say("Strip.kind.battery")
        case .awake: say("Settings.tab.awake"); case .vpn: say("Settings.tab.vpn")
        }
    }
    static func look(_ l: StripItem.Look) -> String { switch l { case .text: say("Strip.look.text"); case .bar: say("Strip.look.bar"); case .ring: say("Strip.look.ring") } }
    static func window(_ w: StripItem.Window) -> String { switch w { case .most: say("Strip.window.most"); case .hours: say("Strip.window.hours"); case .week: say("Strip.window.week") } }
    /// The same three signs in every language, as the providers write them.
    static func short(_ w: StripItem.Window) -> String { switch w { case .most: ""; case .hours: "5h"; case .week: "7d" } }
    /// A name in the menu bar is a hint. The whole one is under the pointer.
    static func cut(_ s: String) -> String { s.count > 7 ? s.prefix(6).trimmingCharacters(in: .whitespaces) + "…" : s }
    /// One unit, so its width is known: 6d, 31h, 45m.
    static func span(_ s: TimeInterval) -> String {
        let s = max(0, s), unit: (Duration.UnitsFormatStyle.Unit, Double) = s >= 48 * 3600 ? (.days, 86400) : s >= 5400 ? (.hours, 3600) : (.minutes, 60)
        return Duration.seconds((s / unit.1).rounded(.down) * unit.1).formatted(.units(allowed: [unit.0], width: .narrow, zeroValueUnits: .show(length: 1)).locale(Figures.locale))
    }
    /// As in Watch: the sign stands for "at least". A part of less than a cent is at least nothing.
    static func cost(_ c: UsageCost) -> String { guard c.isFloor, let v = c.usd else { return PanelWords.money(c) }; return "≥ " + (v < 0.01 ? Figures.dollars(0) : PanelWords.money(c)) }
    /// The widest that each kind can be. All figures are as wide as each other.
    static func widest(_ k: StripItem.Kind) -> [String] {
        switch k {
        case .face, .awake, .vpn: []
        case .used, .left, .cpu, .gpu, .memory, .battery: percent
        case .reset: spans
        case .pace: ["↓88%"]
        case .tokens: ["888M", "8.8B"]
        case .cost: costs
        case .agents: ["88"]
        case .free: sizes
        case .temperature: [StatsWords.celsius(108)]
        }
    }
    private static let percent = [PanelWords.percent(100)], spans = [span(28 * 86400), span(38 * 3600), span(58 * 60)], sizes = [Figures.bytes(888e9), Figures.bytes(8.8e12), Figures.bytes(8.8e9)], costs = [8.88, 8888].map { "≥ " + Figures.dollars($0) }
}
