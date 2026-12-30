import Foundation
import CryptoKit

/// The graph above the list in the menu bar panel. It is part of the panel's layout, so the owner and an agent choose it the same way, and it is the same on every Mac.
public struct PanelChart: Codable, Sendable, Equatable {
    /// `week` and `hours`: that limit of every account side by side. `tokens` and `cost`: a running total, the cost at API prices.
    public enum Kind: String, Codable, Sendable, CaseIterable { case off, week, hours, tokens, cost, cpu
        public var isLimit: Bool { self == .week || self == .hours }
        public var isTotal: Bool { self == .tokens || self == .cost } }
    public enum Period: String, Codable, Sendable, CaseIterable { case today, days7 = "7d", days30 = "30d"
        public var range: UsageRange { switch self { case .today: .today; case .days7: .days7; case .days30: .days30 } } }
    /// `total` is one line with the period before it. The others are a line for each of the largest.
    public enum Split: String, Codable, Sendable, CaseIterable { case total, provider, account, project, model, mac
        public var group: UsageGroup? { switch self { case .total: nil; case .provider: .provider; case .account: .account; case .project: .project; case .model: .model; case .mac: .mac } } }
    /// `this` is the Mac whose panel is open, so the same choice is right on each.
    public enum Macs: String, Codable, Sendable, CaseIterable { case all, this }
    /// The limit the list under the graphs shows of every account. `first`: of each the one that will be used up first, so two rows can be about two limits.
    public enum List: String, Codable, Sendable, CaseIterable { case week, hours, first }
    /// In which order the accounts stand. `own`: as the owner put them. `closest`: the one that has used the largest share of the limit the list shows. `reset`: the one whose limit starts again soonest.
    public enum Sort: String, Codable, Sendable, CaseIterable { case own, closest, reset }
    public enum Style: String, Codable, Sendable, CaseIterable { case running, lines, stacked, bars, rings, year }
    public var styles: [Style] {
        switch kind {
        case .off: return []
        case .week: return [.bars, .rings, .lines]
        case .hours: return [.bars, .rings]
        case .cpu: return [.bars]
        case .tokens, .cost:
            var choices: [Style] = by == .total || period == .today ? [.running, .lines, .bars] : [.running, .lines, .stacked, .bars]
            if by != .project && by != .model { choices.append(.year) }
            return choices
        }
    }
    public var weeklyLines: Bool { kind == .week && drawing == .lines }
    public var drawing: Style { style ?? styles.first ?? .bars }
    public var style: Style?
    /// Nil means all. An id belongs to the split, or to an account for limits and a Mac for CPU.
    public var only: [String]?
    public var kind: Kind, period: Period, by: Split, macs: Macs
    public init(_ kind: Kind = .tokens, _ period: Period = .days7, by: Split = .provider, macs: Macs = .all, style: Style? = nil, only: [String]? = nil) { self.style = style; self.only = only; self.kind = kind; self.period = period; self.by = by; self.macs = macs }
    /// These optional fields travel beside the old entry in CatalogueStore, so older versions can still read the layout.
    var more: [PanelChart]?
    var details: [CataloguePanel.Detail]?
    var beside: String?
    var list: List?
    var strip: MenuStrip?
    var sort: Sort?
    var celebrates: Bool?
    var single: Self { var c = self; c.more = nil; c.details = nil; c.beside = nil; c.list = nil; c.strip = nil; c.sort = nil; c.celebrates = nil; return c }

    public mutating func select(_ k: Kind) {
        if k != kind && !(kind.isTotal && k.isTotal) && !(kind.isLimit && k.isLimit) { only = nil; style = nil }
        kind = k; if let style, !styles.contains(style) { self.style = nil }
    }
    public mutating func split(_ b: Split) {
        if kind.isTotal && by != b { only = nil }; by = b
        if let style, !styles.contains(style) { self.style = nil }
    }
    public mutating func draw(_ style: Style) {
        self.style = style
        if style == .year, let first = only?.first { only = [first] }
    }
    /// As many squares across as the panel has room for. The figure beside the title is about the same weeks.
    public static let weeks = 24
    public var yearAsk: UsageYear.Ask? {
        guard drawing == .year, styles.contains(.year) else { return nil }
        let id = only?.first
        return .init(weeks: Self.weeks, account: by == .account ? id : nil, mac: macs == .this ? "me" : by == .mac ? id : nil,
                     provider: by == .provider ? id.flatMap(Provider.init(rawValue:)) : nil)
    }
    /// The one question that brings the lines of a running total. Nil: nothing has to be asked, the limits are in every snapshot.
    public func query(zone: String?) -> UsageQuery? {
        guard kind.isTotal, drawing != .year else { return nil }
        var q = UsageQuery(period.range, by: by.group, mac: macs == .this ? "me" : nil, compare: by == .total && drawing == .running, zone: zone); q.lines = true; return q
    }
    /// Only the fields that were sent change. Null gives one its first value back.
    func changed(by v: JSONValue, had: [String] = []) throws -> PanelChart {
        guard v != .null else { return .init() }
        let o = try CatalogueRules.fields(v, ["kind", "period", "by", "macs", "style", "only", "more", "details", "beside", "list", "strip", "sort", "celebrates"], "The panel's graph"), first = PanelChart(); var c = self
        func take<T: RawRepresentable & CaseIterable & Decodable>(_ k: String, _ first: T, _ to: inout T) throws where T.RawValue == String {
            guard let w = o[k] else { return }
            to = w == .null ? first : try CatalogueRules.typed(T.self, w, "The panel's graph, \(k) (\(T.allCases.map(\.rawValue).joined(separator: ", ")))")
        }
        guard !o.isEmpty else { throw CatalogueRules.no("The panel's graph has nothing to change.") }
        var k = kind, b = by
        try take("kind", first.kind, &k); try take("by", first.by, &b)
        try take("period", first.period, &c.period); try take("macs", first.macs, &c.macs)
        c.select(k); c.split(b)
        if c.macs == .this && (c.kind == .cpu || c.kind.isTotal && c.by == .mac) { c.only = nil }
        if let w = o["style"] { c.style = try CatalogueRules.typed(Style?.self, w, "The graph style") }
        if let w = o["only"] { c.only = try CatalogueRules.typed([String]?.self, w, "The graph selection") }
        else if c.style == .year { c.draw(.year) }
        if c.kind.isTotal && (c.by == .project || c.by == .model), let ids = c.only {
            c.only = ids.map(c.by.selectionID)
        }
        if let w = o["more"] {
            if w == .null { c.more = nil }
            else {
                guard case .array(let a) = w, a.count <= 2 else { throw CatalogueRules.no("Choose up to two more graphs.") }
                let extra = try a.map { v in
                    _ = try CatalogueRules.fields(v, ["kind", "period", "by", "macs", "style", "only"], "A graph")
                    return try PanelChart().changed(by: v)
                }
                c.more = extra.isEmpty ? nil : extra
            }
        }
        if let w = o["details"] { c.details = try CatalogueRules.typed([CataloguePanel.Detail]?.self, w, "Account row details") }
        if let w = o["beside"] { c.beside = try CatalogueRules.typed(String?.self, w, "The figure beside the icon") }
        // A figure beside the icon that is chosen the old way takes the place of the row of readings.
        if let b = o["beside"], b != .null { c.strip = nil }
        if let w = o["strip"] {
            c.strip = try CatalogueRules.typed(MenuStrip?.self, w, "The row of readings in the menu bar (items, two_lines, coloured)")
            if let s = c.strip { try MenuStrip.check(s, isOwn: true, had: had + (strip?.words ?? [])); c.beside = nil }
        }
        if let w = o["list"] { c.list = w == .null || w == "auto" ? nil : try CatalogueRules.typed(List.self, w, "The panel's graph, list (week, hours, first, or auto for the week where every account has one)") }
        if let w = o["sort"] { c.sort = w == .null || w == "auto" ? nil : try CatalogueRules.typed(Sort.self, w, "The panel's graph, sort (own, closest, reset, or auto)") }
        if let w = o["celebrates"] { c.celebrates = try CatalogueRules.typed(Bool?.self, w, "Celebrate resets") == true ? true : nil }
        if c.kind == .off, o["more"] == nil { c.more = nil }
        return c
    }
}

/// Keep paths out of the shared catalogue. Match them locally against the report's rows.
extension PanelChart.Split {
    public func selectionID(_ id: String) -> String {
        guard self == .project || self == .model && !CatalogueRules.panelID(id) else { return id }
        if self == .project, id.hasPrefix("project:"), id.utf8.count == 40, id.dropFirst(8).allSatisfy({ $0.isHexDigit }) { return id }
        return rawValue + ":" + SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
