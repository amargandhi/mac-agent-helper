import SwiftUI
import HelperCore

/// Where one limit was used: each Mac's share of every day or hour, and what none of them saw. Read from `usage-split`; the helper does the arithmetic.
struct SplitPicture: Equatable {
    struct Slice: Equatable { var mac: String, points: Double }
    struct Bar: Equatable, Identifiable {
        var id: Int, label: String, title: String
        var rose: Double?, macs: [Slice], unassigned: Double, other: Double?, sure: Double, isKnown: Bool, spoken: String
    }
    var bars: [Bar] = [], macs: [String] = [], names: [String: String] = [:], top = 10.0
    var title = "", under = "", note: String?, isHourly = false
    var isEmpty: Bool { bars.isEmpty }
    var hasUnassigned: Bool { bars.contains { $0.unassigned > 0 } }
    var hasOther: Bool { bars.contains { ($0.other ?? 0) > 0 || $0.sure > 0 } }
    var hasUnread: Bool { bars.contains { !$0.isKnown || $0.rose == nil } }

    init() {}
    /// `order`: the Macs as the fleet lists them, so each keeps its shade from one day to the next.
    init(_ s: UsageSplit, order: [String], name: String, limit: String, short: (String) -> String, now: Date) {
        isHourly = s.step < 86400
        let seen = Set(s.parts.flatMap { ($0.macs ?? [:]).filter { $0.value > 0 }.map(\.key) })
        macs = order.filter(seen.contains) + seen.subtracting(order).sorted()
        names = Dictionary(uniqueKeysWithValues: macs.map { ($0, $0.isEmpty ? say("Split.key.someMac") : short($0)) })
        let p = PanelWords.percent
        bars = s.parts.enumerated().map { i, part in
            let label = isHourly ? part.from.formatted(.dateTime.hour().locale(Figures.locale)) : part.from.formatted(.dateTime.weekday(.abbreviated).locale(Figures.locale))
            let title = isHourly ? part.from.formatted(.dateTime.weekday(.abbreviated).hour().minute().locale(Figures.locale)) : part.from.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).locale(Figures.locale))
            let slices = macs.compactMap { m in (part.macs?[m]).flatMap { $0 > 0 ? Slice(mac: m, points: $0) : nil } }
            let known = part.why == nil || part.why == .noReading && part.rose == nil
            // With nothing learned yet, only what no Mac touched is sure to be elsewhere.
            let sure = part.why == .notLearned ? part.otherLow ?? 0 : 0
            var words: [String] = slices.map { say("Split.speak.mac", names[$0.mac] ?? $0.mac, p($0.points)) }
            if let u = part.unassigned, u > 0 { words.append(say("Split.speak.unassigned", p(u))) }
            if let o = part.other, o > 0 { words.append(say("Split.speak.other", p(o))) } else if sure > 0 { words.append(say("Split.speak.atLeast", p(sure))) }
            let spoken: String
            if part.rose == nil { spoken = say("Split.speak.notRead", title) }
            else if part.rose == 0 { spoken = say("Split.speak.nothing", title) }
            else if part.why == nil { spoken = say("Split.speak.bar", title, p(part.rose!), PanelWords.list(words)) }
            else { spoken = say("Split.speak.part", title, p(part.rose!), PanelWords.list(words)) }
            return Bar(id: i, label: label, title: title, rose: part.rose, macs: slices, unassigned: part.unassigned ?? 0, other: part.other, sure: sure, isKnown: known && part.why != .notLearned, spoken: spoken)
        }
        let most = bars.compactMap(\.rose).max() ?? 0
        top = [1.0, 2, 5, 10, 20, 50, 100].first { $0 >= most } ?? 100
        let t = s.total
        if t.rose == nil { title = say("Split.title.notRead") }
        else if t.rose == 0 { title = say("Split.title.nothing") }
        else if t.why == nil, let o = t.other { title = o == 0 ? say("Split.title.none") : say("Split.title.other", p(o), p(t.rose!)) }
        else if let low = t.why == .notLearned ? t.otherLow : t.other, low > 0 { title = say("Split.title.atLeast", p(low)) }
        else { title = say("Split.title.unknown") }
        under = isHourly ? say("Split.under.hours", name, limit) : say("Split.under.days", name, limit)
        let unread = (s.unread ?? []).map { short($0) }
        note = switch t.why {
        case .macsUnread?: unread.isEmpty ? say("Split.why.macsUnread.some") : say("Split.why.macsUnread", PanelWords.list(unread))
        case .notLearned?: say("Split.why.notLearned")
        case .reset?: say("Split.why.reset")
        case .unpriced?: say("Split.why.unpriced")
        case .noReading?: t.rose == nil ? nil : say("Split.why.noReading")
        case nil: nil
        }
        // Chats a Mac could not read: their work, if any, is drawn as other.
        let missed = (s.missed ?? []).map { short($0) }
        if !missed.isEmpty { note = PanelWords.join([note, say("Split.why.missed", PanelWords.list(missed))]) }
    }

    /// Each Mac a shade of the account's own colour, what no Mac saw in grey, an account not known pale, and stripes on what is not known.
    func pieces(_ hue: Hue) -> [PastColumns.Piece] {
        var n = 0; let grey = DashLook.reference.opacity(0.7)
        return bars.flatMap { b -> [PastColumns.Piece] in
            func piece(_ a: Double, _ c: Double, _ i: Color, _ s: PastColumns.Piece.Style = .solid) -> PastColumns.Piece { n += 1; return .init(id: n, column: b.id, from: a, to: c, ink: i, style: s) }
            guard let rose = b.rose else { return [piece(0, top, grey.opacity(0.6), .stripes)] }
            guard rose > 0 else { return [piece(0, top * 0.012, grey, .tick)] }
            var at = 0.0, out: [PastColumns.Piece] = []
            for s in b.macs { out.append(piece(at, at + s.points, Self.ink(hue, macs.firstIndex(of: s.mac) ?? 0))); at += s.points }
            if b.unassigned > 0 { out.append(piece(at, at + b.unassigned, hue.solid, .pale)); at += b.unassigned }
            let elsewhere = b.other ?? b.sure
            if elsewhere > 0 { out.append(piece(at, at + elsewhere, DashLook.reference)); at += elsewhere }
            if !b.isKnown, rose > at { out.append(piece(at, rose, grey, .stripes)) }
            return out
        }
    }
    func keys(_ hue: Hue) -> [PastKey.Item] {
        macs.enumerated().map { PastKey.Item(id: names[$0.element] ?? $0.element, ink: Self.ink(hue, $0.offset)) }
            + (hasUnassigned ? [.init(id: say("Split.key.unassigned"), ink: hue.solid, mark: .pale)] : [])
            + (hasOther ? [.init(id: say("Split.key.other"), ink: DashLook.reference)] : [])
            + (hasUnread ? [.init(id: say("Split.key.unread"), ink: DashLook.reference, mark: .stripes)] : [])
    }
    /// The first Mac takes the account's own colour, each further one the next step of its provider's.
    static func ink(_ hue: Hue, _ i: Int) -> Color { guard i > 0 else { return hue.solid }; var h = hue; h.own = nil; h.step = hue.step + i; return h.solid }
}

struct SplitTile: View {
    let picture: SplitPicture, hue: Hue, cursor: GraphCursor, isReading: Bool, problem: String?
    @State private var showsTable = false
    private static let height: CGFloat = 132
    var body: some View {
        let p = picture, n = p.bars.count, question = say("Split.question")
        Tile {
            if p.isEmpty { if let problem { TileNote(AccountsWords.failed, problem) } else if isReading { TileNote(AccountsWords.reading) } else { TileNote(question, say("Split.title.notRead")) } }
            else {
                HStack(alignment: .top, spacing: 12) {
                    ChartHead(question: question, answer: p.title, under: p.under, reading: cursor.at.map { p.bars[PastCursor.index($0, n)].spoken })
                    Spacer(minLength: 0); Button(showsTable ? DashWords.showGraph : DashWords.showTable) { showsTable.toggle() }.buttonStyle(.link).font(PanelLook.note)
                }
                if showsTable { ReadingTable(rows: p.bars.reversed().map { .init(id: Double($0.id), time: $0.title, value: $0.spoken, isGap: $0.rose == nil) }).frame(height: Self.height + 18) }
                else {
                    let wide = CGFloat(max(n, 6)) * (p.isHourly ? 34 : 96), half = p.top / 2
                    HStack(alignment: .top, spacing: 8) {
                        VStack(spacing: 4) {
                            WhileSeen(height: Self.height) { ZStack { PastColumns(count: n, bottom: 0, top: p.top, lines: [0, half, p.top], pieces: p.pieces(hue), widest: p.isHourly ? 18 : 46).equatable(); PastCursor(count: n, cursor: cursor) } }
                                .modifier(PlotInput(cursor: cursor, stops: PastCursor.stops(n), label: question, say: { p.bars[PastCursor.index($0, n)].spoken }, summary: PanelWords.join([p.title, p.under])))
                                .accessibilityChartDescriptor(PastSound(title: question, answer: p.title, names: p.bars.map(\.title), values: p.bars.map(\.rose), top: p.top, say: { PanelWords.percent($0) }))
                            AxisLabels(ticks: p.bars.enumerated().compactMap { i, b in p.isHourly && i % 3 != 0 ? nil : .init(id: (Double(b.id) + 0.5) / Double(n), label: b.label) })
                        }
                        .frame(maxWidth: wide)
                        VStack(alignment: .leading) { Text(PanelWords.percent(p.top)); Spacer(); Text(PanelWords.percent(half)); Spacer(); Text(PanelWords.percent(0)) }.font(PanelLook.note).foregroundStyle(PanelLook.quiet).frame(width: 40, height: Self.height + 8, alignment: .leading).offset(y: -4).accessibilityHidden(true)
                    }
                    PastKey(items: p.keys(hue))
                }
                if let note = p.note { Text(note).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
            }
        }
    }
}
