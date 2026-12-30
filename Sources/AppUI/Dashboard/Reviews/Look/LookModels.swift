import SwiftUI
import HelperCore

/// What the figures of two models look like, worked out once. It says where they lie and how sure that is, and never which of the two is good.
struct LookMeasures: Equatable {
    /// One side of a row. Everything is nil where it is not known, and what is not known is not drawn and never nought.
    struct Side: Equatable { var known: Int, words: String?, at: Double?, low: Double?, high: Double? }
    struct Row: Equatable, Identifiable {
        var id: LookMeasure.Kind, name: String, old: Side, new: Side, sure: LookMeasure.Sure, sureWords: String
        /// How many known chats each side needs before anything is said of it, and how far the smaller side is, 0 to 1.
        var need: Int, filled: Double
        var isFew: Bool { sure == .few }
        func spoken(_ a: String, _ b: String) -> String {
            func side(_ n: String, _ s: Side) -> String { PanelWords.join([n, s.words, DashWords.chats(s.known)]) }
            return [name, side(a, old), side(b, new), sureWords].joined(separator: ". ")
        }
    }
    var rows: [Row]
    var isAllFew: Bool { !rows.isEmpty && rows.allSatisfy(\.isFew) }

    /// What can be judged comes first.
    init(_ m: LookModels) { let all = m.measures.prefix(LookMeasure.Kind.allCases.count).map(Self.row); rows = all.filter { !$0.isFew } + all.filter(\.isFew) }
    /// The answer in one line: each clear difference by name. No winner is named.
    var clear: [String] { let c = rows.filter { $0.sure == .lower || $0.sure == .higher }.map { "\($0.name): \($0.sureWords)" }; return !c.isEmpty ? c : isAllFew || rows.isEmpty ? [] : [say("Look.models.unclear")] }

    static let shares: Set<LookMeasure.Kind> = [.stoppedByError, .triedAgain, .reportedDone]
    static func row(_ m: LookMeasure) -> Row {
        let isShare = shares.contains(m.id), few = m.sure == .few, need = isShare ? 20 : 10
        // A share has the whole of 0 to 100 as its scale, so a small difference looks small.
        // Everything else goes from nothing to the end of the longer band.
        let top = isShare ? 1 : max([m.old.value, m.old.high, m.new.value, m.new.high].compactMap(\.self).max() ?? 0, 0) * 1.04
        func place(_ v: Double?) -> Double? { v.flatMap { top > 0 ? min(1, max(0, $0 / top)) : $0 == 0 ? 0 : nil } }
        func side(_ s: LookMeasure.Side) -> Side {
            // Of too few no figure is shown and no half is drawn: it would look like an answer.
            .init(known: s.known, words: few ? nil : s.value.map { words(m.id, $0) }, at: place(s.value), low: few || isShare ? nil : place(s.low), high: few || isShare ? nil : place(s.high))
        }
        return .init(id: m.id, name: name(m.id), old: side(m.old), new: side(m.new), sure: m.sure, sureWords: sureWords(m.sure), need: need, filled: min(1, Double(min(m.old.known, m.new.known)) / Double(need)))
    }
    static func words(_ k: LookMeasure.Kind, _ v: Double) -> String {
        switch k {
        case .tokens: Figures.tokens(Int(v.rounded()))
        case .cost: Figures.dollars(v)
        case .active: Figures.span(v)
        case .prompts: v.formatted(.number.precision(.fractionLength(0...1)).locale(Figures.locale))
        case .toolsFailed: Figures.percent(v, digits: v < 0.0995 && abs(v * 100 - (v * 100).rounded()) > 0.05 ? 1 : 0)       // the middle chat's own share, often a few in a hundred
        case .stoppedByError, .triedAgain, .reportedDone: Figures.percent(v)
        }
    }
    static func name(_ k: LookMeasure.Kind) -> String {
        switch k {
        case .tokens: DashWords.tokens
        case .cost: DashWords.estimate
        case .active: say("Look.models.active")
        case .prompts: ChatWords.prompts
        case .toolsFailed: say("Look.models.toolsFailed")
        case .stoppedByError: ChatWords.stop(.error)
        case .triedAgain: say("Look.models.triedAgain")
        case .reportedDone: ChatWords.reportedDone
        }
    }
    static func sureWords(_ s: LookMeasure.Sure) -> String {
        switch s { case .few: say("Look.models.few"); case .unclear: say("Look.models.unclear"); case .lower: say("Look.models.lower"); case .higher: say("Look.models.higher") }
    }
    /// The effort most chats of a side were set to. nil where most did not say, or no one effort has more than half.
    static func effort(_ s: LookModels.Side) -> String? {
        let all = s.efforts.values.reduce(0, +); guard all > 0, let m = s.efforts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), !m.key.isEmpty, m.value * 2 > all else { return nil }
        return HelperCore.Text.safe(m.key, max: 20)
    }
    /// Something besides the model is different, so nothing here can say what made the difference.
    static func causeUnknown(_ m: LookModels) -> Bool { !m.alsoChanged.isEmpty || effortsDiffer(m) }
    /// The share of any effort is another one by a tenth of the chats or more. The helper's words for agents go by the same rule.
    static func effortsDiffer(_ m: LookModels) -> Bool {
        guard m.old.chats > 0, m.new.chats > 0 else { return false }
        return Set(m.old.efforts.keys).union(m.new.efforts.keys).contains { abs(Double(m.old.efforts[$0] ?? 0) / Double(m.old.chats) - Double(m.new.efforts[$0] ?? 0) / Double(m.new.chats)) >= 0.1 }
    }
    /// "tool.com.microsoft.VSCode" is an app and has its own name. The rest are the settings and versions of the maker's tools.
    private static func title(_ key: String) -> String { key.hasPrefix("tool.") ? AgentTools.title(String(key.dropFirst(5))) ?? "" : ModelsPicture.title(key) }
    /// What else changed, by name and each once. At most three, and how many more there are.
    static func changed(_ keys: [String]) -> String? {
        var seen: Set<String> = []; let all = keys.map { HelperCore.Text.safe(title($0), max: 40) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !all.isEmpty else { return nil }; return all.count <= 3 ? PanelWords.list(all) : PanelWords.join([PanelWords.list(Array(all.prefix(3))), say("Chats.more", all.count - 3)])
    }
}

/// The old model and the new one: how much each was used over 90 days, and up to eight figures of their chats on one scale each.
struct LookModelsView: View {
    let store: DashStore, answer: LookAnswer, usage: UsageReport?
    @State private var width: CGFloat = 900
    init(store: DashStore, answer: LookAnswer, usage: UsageReport?) { self.store = store; self.answer = answer; self.usage = usage }

    var body: some View {
        Group { if let m = answer.models { compared(m) } else { LookOneModel(store: store, answer: answer, usage: usage) } }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    private func provider(_ id: String, _ m: LookModels) -> Provider? { m.choices.first { $0.id == id }?.provider ?? usage?.rows.first { $0.id == id }?.provider }
    private func choose(_ old: String, _ new: String) { store.look.pick(old: old, new: new) }

    /// The words at the left and the figures at the right.
    private var isTwo: Bool { width >= 860 - 2 * DashLook.edge }
    @ViewBuilder private func compared(_ m: LookModels) -> some View {
        let a = provider(m.old.model, m), b = provider(m.new.model, m), inks = LookInks(old: a, new: b), span = LookSpan(usage, old: m.old.model, new: m.new.model, first: m.new.from), q = LookMeasures(m)
        VStack(alignment: .leading, spacing: 18) {
            LookFrame(store) {
                LookFigure(value: LookModels.name(m.new.model), title: say("Look.models.against", LookModels.name(m.old.model)), detail: q.clear, note: m.projects.isEmpty ? nil : say("Dash.readFiles.projects", m.projects.count))
                    .help(PanelWords.list(m.projects.prefix(12).map { HelperCore.Text.safe($0, max: 40) }))
                // Where the chart comes under the words, the two stand side by side, so that it is still in the window.
                let sides = !isTwo ? AnyLayout(HStackLayout(alignment: .top, spacing: 32)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                sides {
                    side(m.old, isNew: false, a, inks.oldMark, m) { choose($0, m.new.model) }
                    side(m.new, isNew: true, b, inks.new, m) { choose(m.old.model, $0) }
                }
                notes([say("Look.models.notSame"), LookMeasures.causeUnknown(m) ? say("Look.models.cause") : nil, LookMeasures.changed(m.alsoChanged).map { say("Look.models.changed", $0) }])
            } picture: {
                // The comparison is the answer, so it stands first. How much each was used comes under it.
                if !q.rows.isEmpty { LookMeasureList(picture: q, models: m, inks: inks, isNarrow: (isTwo ? (width - 32) * 0.67 : width) < 760) { open($0) } }
                if let span { LookSpanView(span: span, inks: inks).padding(.top, q.rows.isEmpty ? 0 : 14) }
                notes([m.limitStops > 0 ? say("Look.models.limits", m.limitStops) : nil, m.leftOut > 0 ? say("Look.models.leftOut", m.leftOut) : nil])
            }
        }
    }
    /// One of the two: its mark, a menu to choose another, its chats, and under it from when to when.
    private func side(_ s: LookModels.Side, isNew: Bool, _ p: Provider?, _ ink: Color, _ m: LookModels, _ choose: @escaping (String) -> Void) -> some View {
        let other = isNew ? m.old.model : m.new.model, listed = m.choices.filter { $0.id != other }, choices = listed.contains { $0.id == s.model } ? listed.map(\.id) : [s.model] + listed.map(\.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                SideMark(isNew: isNew, ink: ink)
                if let p { ProviderIcon(provider: p).accessibilityHidden(true) }
                Picker(say(isNew ? "Look.models.new" : "Look.models.old"), selection: Binding(get: { s.model }, set: { if $0 != s.model { choose($0) } })) {
                    ForEach(choices, id: \.self) { Text(LookModels.name($0)).tag($0) }
                }.pickerStyle(.menu).labelsHidden().menuStyle(.borderlessButton).font(.headline).fixedSize().help(say(isNew ? "Look.models.new" : "Look.models.old"))
                Spacer(minLength: 2)
                SideChats(count: s.chats, shown: s.runs.count) { open(s) }
            }
            Text(PanelWords.join([LookSpan.days(s.from, s.to), LookMeasures.effort(s).map(DashWords.effortOf)])).foregroundStyle(PanelLook.quiet).padding(.leading, 15)
        }.monospacedDigit().accessibilityElement(children: .contain)
    }
    /// Never the same jobs, always said. The other lines only where they are true, and what was left out at the foot.
    private func notes(_ all: [String?]) -> some View {
        VStack(alignment: .leading, spacing: 5) { ForEach(all.compactMap(\.self), id: \.self) { Text($0) } }
        .font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
    private func open(_ s: LookModels.Side) {
        if s.runs.count == 1 { store.showChat(s.runs[0]) } else if !s.runs.isEmpty { store.showChats(s.runs, called: LookModels.name(s.model), s.from, s.to) }
    }
}
/// The old one is a ring and the new one a full dot, everywhere on this page, so that they are told apart without their colours.
struct SideMark: View {
    let isNew: Bool, ink: Color; var size: CGFloat = 10
    var body: some View { ZStack { Circle().fill(isNew ? ink : Look.ground); if !isNew { Circle().strokeBorder(ink, lineWidth: 2.5) } }.frame(width: size, height: size).accessibilityHidden(true) }
}
/// How many chats, and the way to them.
private struct SideChats: View {
    let count: Int, shown: Int, open: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: open) { HStack(spacing: 4) { Text(DashWords.chats(count)).font(.headline); if shown > 0 { Image(systemName: Symbols.disclosure).font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelLook.quiet).accessibilityHidden(true) } }.opacity(isUnder && shown > 0 ? 0.65 : 1).frame(minHeight: 28).contentShape(.rect) }
            .buttonStyle(.plain).disabled(shown == 0).fixedSize().onHover { isUnder = $0 }
            .help(shown == 0 ? "" : shown < count ? DashWords.shown(shown, count) : ChatWords.showChats(shown))
    }
}

/// Up to nine figures. Each has the old one over the new one on one scale, so the eye compares and nobody has to be told.
private struct LookMeasureList: View {
    let picture: LookMeasures, models: LookModels, inks: LookInks, isNarrow: Bool, open: (LookModels.Side) -> Void
    private var figure: CGFloat { isNarrow ? 82 : 96 }
    var body: some View {
        let old = LookModels.name(models.old.model), new = LookModels.name(models.new.model)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(say("Look.models.oneChat")).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(say(picture.isAllFew ? "Look.models.needMore" : "Look.models.howToRead")).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                head(old, isNew: false, inks.oldMark, models.old); head(new, isNew: true, inks.new, models.new)
                if !isNarrow { Color.clear.frame(width: 150, height: 1) }
            }.padding(.bottom, 8)
            // Of too few there is nothing to draw: how far it is, once, and no empty rows.
            if picture.isAllFew, let r = picture.rows.first { HStack(spacing: 8) { FillingRing(share: r.filled, size: 22); Text(LookWords.of(min(r.old.known, r.new.known, r.need), r.need)).font(.headline) }.padding(.vertical, 6).accessibilityElement(children: .combine) }
            else { ForEach(picture.rows) { r in
                Rectangle().fill(DashLook.line).frame(height: 1)
                row(r).accessibilityElement(children: .ignore).accessibilityLabel(r.spoken(old, new))
            } }
        }
    }
    private func head(_ name: String, isNew: Bool, _ ink: Color, _ s: LookModels.Side) -> some View {
        Button { open(s) } label: { HStack(spacing: 5) { SideMark(isNew: isNew, ink: ink, size: 8); Text(name).lineLimit(1).truncationMode(.middle) }.font(ChartType.small).foregroundStyle(PanelLook.quiet).frame(width: figure, alignment: .trailing).frame(minHeight: 24).contentShape(.rect) }
            .buttonStyle(.plain).disabled(s.runs.isEmpty).help(PanelWords.join([name, DashWords.chats(s.chats)])).accessibilityLabel(PanelWords.join([name, ChatWords.showChats(s.runs.count)]))
    }
    private func row(_ r: LookMeasures.Row) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) { Text(r.name).lineLimit(2).fixedSize(horizontal: false, vertical: true); if isNarrow { sure(r) } }.frame(width: isNarrow ? 164 : 176, alignment: .leading)
            Group { if r.isFew { Color.clear } else { LookTwoLanes(row: r, inks: inks) } }.frame(height: 34).frame(maxWidth: .infinity)
            value(r.old); value(r.new)
            if !isNarrow { sure(r).frame(width: 150, alignment: .leading) }
        }.frame(minHeight: 58).monospacedDigit()
    }
    /// The figure and of how many chats. Without a figure only how many there are.
    private func value(_ s: LookMeasures.Side) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let w = s.words { Text(w).font(.headline) }
            Text(DashWords.chats(s.known)).font(ChartType.small).foregroundStyle(PanelLook.quiet)
        }.lineLimit(1).frame(width: figure, alignment: .trailing)
    }
    private func sure(_ r: LookMeasures.Row) -> some View {
        HStack(spacing: 6) {
            if r.isFew { FillingRing(share: r.filled) }
            Text(r.sureWords).font(r.sure == .lower || r.sure == .higher ? ChartType.small.weight(.semibold) : ChartType.small).foregroundStyle(r.sure == .lower || r.sure == .higher ? .primary : PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
        }.help(r.isFew && r.filled < 1 ? say("Look.models.need", r.need) : "")
    }
}
/// A ring that closes as chats come in. Open: too few to judge.
private struct FillingRing: View {
    let share: Double; var size: CGFloat = 12
    var body: some View {
        ZStack { Circle().stroke(ChartInk.rest, lineWidth: 2); Circle().trim(from: 0, to: min(0.94, share)).stroke(DashLook.reference, style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)) }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
/// The old one over the new one: the middle half as a soft band, the middle value as a mark. Where a difference is sure a thin line leads from one to the other.
/// Of too few there is only an open ring on a dotted line.
struct LookTwoLanes: View {
    let row: LookMeasures.Row, inks: LookInks
    private static let mark: CGFloat = 12
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - Self.mark, y = [g.size.height * 0.26, g.size.height * 0.74]
            let x = { (v: Double) -> CGFloat in Self.mark / 2 + v * w }
            ForEach([0, 1], id: \.self) { i in
                Path { p in p.move(to: .init(x: 0, y: y[i])); p.addLine(to: .init(x: g.size.width, y: y[i])) }.stroke(ChartInk.rest, style: row.isFew ? .init(lineWidth: 1.5, lineCap: .round, dash: [0.1, 5]) : .init(lineWidth: 1))
            }
            if row.sure == .lower || row.sure == .higher, let a = row.old.at, let b = row.new.at {
                Path { p in p.move(to: .init(x: x(a), y: y[0])); p.addLine(to: .init(x: x(b), y: y[1])) }.stroke(ChartInk.aim.opacity(0.55), lineWidth: 1.5)
            }
            ForEach([0, 1], id: \.self) { i in
                let s = i == 0 ? row.old : row.new, ink = i == 0 ? inks.old : inks.new, mark = i == 0 ? inks.oldMark : inks.new
                if let a = s.low, let b = s.high { Capsule().fill(ink.opacity(i == 0 ? 0.4 : 0.26)).frame(width: max(Self.mark, x(b) - x(a)), height: Self.mark).position(x: (x(a) + x(b)) / 2, y: y[i]) }
                if let v = s.at {
                    if row.isFew { ZStack { Circle().fill(Look.ground); Circle().strokeBorder(mark, style: .init(lineWidth: 1.5, dash: [2.6, 2])) }.frame(width: Self.mark, height: Self.mark).position(x: x(v), y: y[i]) }
                    else { SideMark(isNew: i == 1, ink: mark, size: Self.mark).background { Circle().fill(Look.ground).padding(-1.5) }.position(x: x(v), y: y[i]) }
                }
            }
        }.accessibilityHidden(true)
    }
}
/// Only one model has been used: nothing to compare, and the use so far is still worth a look.
private struct LookOneModel: View {
    let store: DashStore, answer: LookAnswer, usage: UsageReport?
    /// While a Mac still reads its chats nobody knows whether there is only one.
    private var detail: String { answer.coverage.macs.first { !$0.complete }.map { ChatWords.macPartly(HelperCore.Text.safe($0.title, max: 24)) } ?? say("Look.models.one.detail") }
    var body: some View {
        let row = usage?.rows.first { !$0.id.isEmpty && $0.figures.tokens.total > 0 }, span = LookSpan(usage, old: nil, new: row?.id)
        if let span, let row {
            LookFrame(store) { LookFigure(value: LookModels.name(row.id), title: say("Look.models.one"), line: detail) } picture: { LookSpanView(span: span, inks: .init(old: nil, new: row.provider)) }
        } else { PageNote(title: say("Look.models.one"), detail: detail, face: .noChats) }
    }
}
