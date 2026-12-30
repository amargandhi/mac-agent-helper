import SwiftUI
import HelperCore

/// What Look back draws of one answer, worked out once. No figure here is made up of others that are not known: tokens that nobody counted are left out and said.
struct LookPicture: Equatable {
    struct Part: Equatable, Identifiable { var outcome: LookOutcome, chats: Int, tokens: Int?, runs: [String] = []; var id: LookOutcome { outcome } }
    struct Row: Equatable, Identifiable { var id: String, name: String, ink: Color, chats: Int, done: Int, tokens: Int?, facts: String, models: String, parts: [Part], runs: [String] }
    /// The ends of a chat from left to right in every bar: what came to something, what waits, what broke, and what nobody spoke of.
    static let order: [LookOutcome] = [.done, .waiting, .limit, .failed, .ended, .open]
    static let most = 8

    var chats = 0, done = 0, tokens: Int?, dates = "", projects = 0
    var parts: [Part] = [], rows: [Row] = [], left = 0
    var circles: [LookChat] = [], circlesTotal = 0, smooth: [LookChat] = [], smoothTotal = 0
    /// The chats with the most tokens. Empty from a helper that does not send them.
    var largest: [String] = []
    var isEmpty: Bool { chats == 0 }
    /// Of most chats nobody said what came of them, so a large 0 or 2 would say something that is not known.
    var isUntold: Bool { done * 5 < parts.filter { $0.outcome == .ended || $0.outcome == .open }.reduce(0) { $0 + $1.chats } }

    init(_ a: LookAnswer, ink: (String) -> Color, byTokens: Bool = false) {
        var cal = Calendar.current; cal.timeZone = TimeZone(identifier: a.zone) ?? .current
        chats = a.chats; tokens = a.tokens; dates = UsagePicture.dates(a.from, a.to, cal); parts = Self.parts(a.parts ?? [], byTokens); largest = a.largest ?? []; done = parts.first { $0.outcome == .done }?.chats ?? 0
        // A project that only had sub-agents of a chat from another time has tokens, and nothing got done in it.
        let all = (a.projects ?? []).filter { byTokens || $0.chats > 0 }; projects = all.count { !$0.id.isEmpty } + (a.projectsLeftOut ?? 0)
        let sorted = all.enumerated().sorted { x, y in let n = byTokens ? (x.element.tokens ?? -1, y.element.tokens ?? -1) : (x.element.chats, y.element.chats); return n.0 == n.1 ? x.offset < y.offset : n.0 > n.1 }.map(\.element)
        rows = sorted.prefix(Self.most).map { p in
            let parts = Self.parts(p.parts), files = p.filesKnown > 0 ? p.filesChanged.map { say("Look.filesAtLeast", $0) } : nil
            return Row(id: p.id, name: p.id.isEmpty ? LookWords.noProject : HelperCore.Text.safe(p.id, max: 60), ink: p.id.isEmpty ? ProjectInk.others : ink(p.id), chats: p.chats, done: parts.first { $0.outcome == .done }?.chats ?? 0, tokens: p.tokens,
                       facts: PanelWords.join([LookWords.days(p.days), p.activeSeconds.map { say("Look.worked", Figures.span($0)) }, files]), models: PanelWords.join(p.models.prefix(3).map { ChatLine.short(HelperCore.Text.safe($0, max: 40)) }), parts: parts, runs: p.runs)
        }
        left = max(0, all.count - rows.count) + (a.projectsLeftOut ?? 0)
        circles = a.circles ?? []; circlesTotal = a.circlesTotal ?? circles.count; smooth = a.smooth ?? []; smoothTotal = a.smoothTotal ?? smooth.count
    }
    /// One with tokens and no chat is a sub-agent whose chat is not in this time. It stays, or the parts would not make up the whole.
    private static func parts(_ all: [LookPart], _ byTokens: Bool = false) -> [Part] { order.compactMap { o in let p = all.filter { $0.outcome == o }, n = p.reduce(0) { $0 + $1.chats }; guard n > 0 || p.contains(where: { $0.tokens ?? 0 > 0 }) else { return nil }; return Part(outcome: o, chats: n, tokens: p.contains { $0.tokens != nil } ? p.reduce(0) { $0 + ($1.tokens ?? 0) } : nil, runs: p.flatMap { (byTokens ? $0.largest : $0.runs) ?? [] }) } }

    /// The share of the tokens that went into chats that were done, of those whose tokens are known. nil: nothing is known.
    var tokensDone: Double? { let all = parts.reduce(0) { $0 + ($1.tokens ?? 0) }; guard all > 0 else { return nil }; return Double(parts.first { $0.outcome == .done }?.tokens ?? 0) / Double(all) }
    /// The chats of one end, or without one those that the figure counts: the newest that were done, or the largest.
    func chats(of lit: LookOutcome?, byTokens: Bool) -> [String] {
        if let lit { return parts.first { $0.outcome == lit }?.runs ?? [] }
        if !byTokens, isUntold, let ended = parts.first(where: { $0.outcome == .ended })?.runs, !ended.isEmpty { return ended }
        let own = byTokens ? largest : parts.first { $0.outcome == .done }?.runs ?? parts.flatMap(\.runs); return own.isEmpty ? behind() : own
    }
    /// For a helper that does not send them by their end: a few of every project in turn, so that the largest one does not take all the lines.
    func behind(_ most: Int = 8) -> [String] {
        var out: [String] = [], i = 0
        while out.count < most, rows.contains(where: { $0.runs.count > i }) { for r in rows where r.runs.count > i && out.count < most { if !out.contains(r.runs[i]) { out.append(r.runs[i]) } }; i += 1 }
        return out
    }
}

/// A piece of a bar.
/// `calm`: how a chat ended and nothing else, in the inks of What got done. The other two are of Where tokens went, whose one wide bar is about projects.
struct LookSlice: Equatable, Identifiable { enum Ink: Equatable { case project(Color), end(LookOutcome), calm(LookOutcome) }
    var id: String, amount: Double, ink: Ink, outcome: LookOutcome }
extension LookPicture {
    static func slices(_ r: Row, tokens: Bool) -> [LookSlice] { r.parts.compactMap { p in let n = tokens ? Double(p.tokens ?? 0) : Double(p.chats); return n > 0 ? LookSlice(id: p.outcome.rawValue, amount: n, ink: !tokens ? .calm(p.outcome) : p.outcome == .done ? .project(r.ink) : .end(p.outcome), outcome: p.outcome) : nil } }
    /// All of it as one bar. What was done is shown by project, in the projects' own colours; the rest by how it ended.
    func whole(tokens: Bool) -> [LookSlice] {
        parts.flatMap { p -> [LookSlice] in
            let all = tokens ? Double(p.tokens ?? 0) : Double(p.chats); guard all > 0 else { return [] }
            guard p.outcome == .done else { return [LookSlice(id: p.outcome.rawValue, amount: all, ink: .end(p.outcome), outcome: p.outcome)] }
            var rest = all, out: [LookSlice] = []
            for r in rows { guard let d = r.parts.first(where: { $0.outcome == .done }) else { continue }; let n = min(rest, tokens ? Double(d.tokens ?? 0) : Double(d.chats)); if n > 0 { out.append(.init(id: "done/" + r.id, amount: n, ink: .project(r.ink), outcome: .done)); rest -= n } }
            if rest > 0.5 { out.append(.init(id: "done", amount: rest, ink: .project(ProjectInk.others), outcome: .done)) }; return out
        }
    }
}
/// How each end of a chat looks: greys for what nobody spoke of, orange for what waits, and red with light stripes only for what failed, so that a red project beside it is not taken for it. A limit is no fault.
enum LookInk {
    static func end(_ o: LookOutcome) -> Color {
        switch o {
        case .failed: ChartInk.fault
        case .waiting: .orange                                  // as in History: the one that asks something of the person
        case .limit: Look.dynamic(0x6B7480, 0xA6AEB9)
        case .ended: Look.dynamic(0x9AA3AE, 0x6E7682)
        case .open: Look.dynamic(0xC2C8D0, 0x4E545D)
        case .done: ChartInk.aim
        }
    }
    /// What got done: one blue for done in every project, and quiet inks for the rest. Each has 3 to 1 against the page and is apart from every other, also for eyes that see less red or green.
    /// A chat that is not finished has the ink of one that ended, as an outline with nothing in it yet.
    static let calm: [LookOutcome: (light: UInt32, dark: UInt32)] = [
        .done: (0x2A74C9, 0x4591E6), .waiting: (0xBD7F0E, 0xD6A83A), .limit: (0x343D49, 0xA3AFBE), .failed: (0xBA3B52, 0xE87A94), .ended: (0x87909C, 0x6A727D), .open: (0x87909C, 0x6A727D)]
    static func calm(_ o: LookOutcome) -> Color { calm[o].map { Look.dynamic($0.light, $0.dark) } ?? ChartInk.aim }
}
struct LookFill: View {
    let slice: LookSlice.Ink
    /// How round its ends are, for the one that is only an outline.
    var left: CGFloat = 0, right: CGFloat = 0
    var body: some View {
        switch slice {
        // Light stripes in light and dark ones in dark, so they can be seen in both.
        case .calm(.failed): Rectangle().fill(LookInk.calm(.failed)).overlay { Hatch(step: 5).stroke(Look.ground.opacity(0.55), lineWidth: 1.3) }.clipped()
        case .calm(.open): UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left, bottomTrailingRadius: right, topTrailingRadius: right, style: .continuous).strokeBorder(LookInk.calm(.open), lineWidth: 1.5)
        case .calm(let o): Rectangle().fill(LookInk.calm(o))
        case .project(let c): Rectangle().fill(c)
        case .end(.failed): Rectangle().fill(LookInk.end(.failed)).overlay { Hatch(step: 5).stroke(.white.opacity(0.45), lineWidth: 1.2) }.clipped()
        case .end(let o): Rectangle().fill(LookInk.end(o))
        }
    }
}
/// One bar, as long as its share of `of`. The smallest piece can still be seen.
struct LookBar: View {
    let slices: [LookSlice], of: Double; var height: CGFloat = 10
    /// Only this end is lit, and the others step back.
    var lit: LookOutcome?
    static func widths(_ s: [LookSlice], of all: Double, in width: CGFloat, gap: CGFloat = 1.5, least: CGFloat = 3) -> [CGFloat] {
        let sum = s.reduce(0) { $0 + $1.amount }; guard sum > 0, all > 0, width > 0 else { return s.map { _ in 0 } }
        let long = max(CGFloat(s.count) * (least + gap), width * CGFloat(min(1, sum / all))) - gap * CGFloat(s.count - 1); var w = s.map { max(least, long * CGFloat($0.amount / sum)) }
        // What the small ones got too much comes off the largest.
        if let i = w.indices.max(by: { w[$0] < w[$1] }) { w[i] = max(least, w[i] - (w.reduce(0, +) - long)) }; return w
    }
    var body: some View {
        GeometryReader { g in
            let w = Self.widths(slices, of: of, in: g.size.width), round = min(height / 2, 6)
            HStack(spacing: 1.5) { ForEach(Array(zip(slices, w)), id: \.0.id) { s, w in LookFill(slice: s.ink, left: s.id == slices.first?.id ? round : 0, right: s.id == slices.last?.id ? round : 0).frame(width: w).opacity(lit == nil || lit == s.outcome ? 1 : 0.22) } }
                .clipShape(.rect(cornerRadius: round, style: .continuous)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: height).moves(Motion.count, value: slices).moves(Motion.quick, value: lit).accessibilityHidden(true)
    }
}
