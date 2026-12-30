import HelperCore
import ReplayKit
import SwiftUI

/// What became of a saved graph, under its heading. Until somebody saves one it is not there at all, so nothing else moves.
struct SavedGraphLine: View {
    let saver: ReplaySaver
    var body: some View { if saver.phase != .idle { ReplaySaveStatus(saver: saver).frame(maxWidth: .infinity, alignment: .trailing) } }
}

extension UsagePicture {
    /// New and cached tokens alone have no card of their own. All tokens in their place would not be the graph on the page.
    func canSave(_ m: Measure) -> Bool {
        phase == .ready && !isUncounted && !isEmpty && (m == .tokens || m == .cost) && bars.contains { ($0.tokens ?? 0) > 0 && (m == .tokens || $0.usd != nil) }
    }
    /// What is on the page comes first, so one click saves that. The other one is a choice in the menu.
    func picks(_ m: Measure) -> [ReplaySaveButton.Pick] {
        guard canSave(m) else { return [] }
        return [m, m == .cost ? .tokens : .cost].filter(canSave).map { m in .init(m == .cost ? .spend : .tokens) { try replay(m) } }
    }
    /// The page's period as it added up, whichever way its graph is drawn.
    func replay(_ m: Measure) throws -> ReplayCard {
        guard canSave(m) else { throw ReplayError.noData }
        let slots = bars.filter { !$0.isAhead }.map { UsageReplay.Slot(from: $0.from, to: $0.to, value: m == .cost && $0.tokens != nil ? $0.usd : $0.tokens) }
        // A card says "partial" of all its figures at once. Where only the price lacks something, tokens and price are not on one card.
        let isAlone = !isPartial && price.isFloor
        return try UsageReplay.totals(slots, metric: m == .cost ? .spend : .tokens, tokens: isAlone ? nil : counts.total, usd: isAlone && m == .tokens ? nil : price.usd,
                                      partial: isPartial || m == .cost && price.isFloor)
    }
}

extension PanelPicture.Graph.Total {
    func replay(_ kind: PanelChart.Kind) throws -> ReplayCard {
        let p = whole.points
        // The line starts with a nothing, then has one point for each day or hour.
        guard kind.isTotal, p.count == starts.count + 1, p.count > 1 else { throw ReplayError.noData }
        let slots = starts.indices.map { i in
            UsageReplay.Slot(from: starts[i], to: date(p[i + 1].x), value: gaps.contains(i) ? nil : p[i + 1].y - p[i].y)
        }
        let isCost = kind == .cost
        return try UsageReplay.totals(slots, metric: isCost ? .spend : .tokens, tokens: isCost ? nil : Int(whole.total.rounded()), usd: isCost ? whole.total : nil,
                                      partial: keepHeadline || prices["all"]?.contains(where: \.isFloor) == true)
    }
}

extension DashStore {
    /// The reset the helper saw in this limit, if it is recent enough to be in the graph.
    func reset(account id: String, window: String, length: TimeInterval) -> LimitReset? {
        guard length.isFinite, length > 0 else { return nil }
        return model.fleet?.accounts.first { $0.id == id }?.paces?.first { $0.windowID == window }?.reset
            .flatMap { $0.window == window && $0.account == id && (0..<length).contains(clock().timeIntervalSince($0.observedAt)) ? $0 : nil }
    }
    /// Only what is read already: the page's own line, what the menu bar kept, and the last answer. Nothing is asked for.
    func replay(account id: String, _ limit: AccountsPicture.Limit) throws -> ReplayCard {
        guard let it = limit.allowance else { throw ReplayError.noData }
        let name = AccountsPicture.series(id, limit.id), kept = model.series[name], own = reads.track(name)?.points ?? []
        // The selected graph can have pre-reset history. Use the menu bar only for earlier readings.
        let earlier = (kept?.points ?? []).filter { p in own.first.map { p.at < $0.at } ?? true }
        // The first point of the short allowance is the provider's. One after it is worked out from tokens, and is no reading.
        let read = limit.meter.allowance?.points.first.map { [$0] } ?? []
        return try UsageReplay.limit(earlier + own + read, gaps: kept?.gaps ?? [],
                                     reset: reset(account: id, window: limit.id, length: it.length), length: it.length, now: clock())
    }
    func canReplay(account id: String, _ limit: AccountsPicture.Limit) -> Bool {
        guard let it = limit.allowance else { return false }
        return it.points.count > 1 || reset(account: id, window: limit.id, length: it.length) != nil
    }
}

extension PanelStore {
    /// What the graph above the list can save. Several accounts, a year, processors and rings have no card.
    func picks(_ g: PanelPicture.Graph) -> [ReplaySaveButton.Pick] {
        if let t = g.total, !t.lines.isEmpty, t.whole.total > 0 { return [.init(g.chart.kind == .cost ? .spend : .tokens) { try t.replay(g.chart.kind) }] }
        return g.chart.weeklyLines ? weekReplay(g.bars).map { [.init(.usage, card: $0)] } ?? [] : []
    }
    /// The seven days of one account, as the menu bar draws them. nil where the graph is about several: the card has no names to tell them apart.
    func weekReplay(_ bars: [PanelPicture.Graph.Bar], now: @escaping @MainActor () -> Date = { Date() }) -> (@MainActor () throws -> ReplayCard)? {
        guard bars.count == 1, let bar = bars.first, let name = bar.seriesName, let samples = weeklySamples(name), samples.points.count > 1 else { return nil }
        return {
            try UsageReplay.limit(samples.points + (bar.lastPoint.map { [$0] } ?? []), gaps: samples.gaps ?? [], reset: bar.weeklyReset, length: WeekTrace.span, now: now())
        }
    }
}
