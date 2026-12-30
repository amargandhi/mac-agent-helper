import SwiftUI
import HelperCore

/// What a chat used, alone and with every agent it started. Each of them is counted once, and nothing is rounded before it is added up.
struct ChatSpend: Equatable {
    struct Amount: Equatable {
        /// nil: not known, which is never 0.
        var count: Int?, cost: UsageCost
        init(_ s: RunBranch.Sum) { count = s.known; cost = s.cost }
        init(count: Int?, cost: UsageCost) { self.count = count; self.cost = cost }
        var tokens: String { count.map(Figures.tokens) ?? ChatWords.dash }
        var price: String { cost.usd.map { ChatWords.estimate($0, partial: cost.isFloor) } ?? ChatWords.dash }
        var spoken: String { PanelWords.join([count.map(PanelWords.tokens) ?? ChatWords.tokensNotKnown, PanelWords.cost(cost)]) }
    }
    struct Line: Equatable, Identifiable {
        var id: String, parent: String?, isLoose: Bool, brands: ChatBrands, provider: Provider, title: String
        var result: String, mark: ChatLine.Mark, model: String, when: String?, length: String?
        var own: Amount, whole: Amount?          // whole: with everything it started. nil: it started none
        /// "Done · Sonnet 5".
        var under: String { PanelWords.join([result, model]) }
    }
    var id: String, isSub: Bool
    var lines: [Line], total: Amount, subs: Int
    /// `left`: in the total and not in the list. `missing`: chats whose tokens are not known.
    var left = 0, missing = 0
    /// It started some, and what they used has not come yet or is not known. The figures are its own alone, and say so.
    var isOwnOnly = false

    /// `branch`: nil until it has been read, or from an older helper. Then the chat stands for itself alone.
    init(_ f: RunFact, _ branch: RunBranch?, title: String, called: (RunFact) -> String?, names: ChatLine.Names, now: Date) {
        id = f.id; isSub = f.parent != nil
        func line(_ x: RunFact, _ n: RunBranch.Node?, _ own: Amount) -> Line {
            let l = ChatLine(x, title: x.id == f.id ? title : called(x), names: names, now: now), model = PanelWords.join([(n?.models ?? 0) > 1 ? ChatWords.more(l.short, n!.models - 1) : l.short, l.strength])
            let a = x.started, b = x.ended ?? x.lastRequest
            return Line(id: x.id, parent: n?.parent, isLoose: n?.isLoose == true, brands: l.brands, provider: x.provider, title: x.id == f.id ? title : l.isUntitled ? model : l.title, result: l.result, mark: l.mark, model: l.isUntitled && x.id != f.id ? "" : model,
                        when: a.map { PanelWords.when($0, now: now) }, length: a.flatMap { a in b.flatMap { let s = $0.timeIntervalSince(a); return s >= 1 ? PanelWords.span(s) : nil } }, own: own, whole: n?.whole.map(Amount.init))
        }
        if let b = branch, let first = b.nodes.first, first.id == f.id {
            lines = [line(f, first, Amount(first.own))] + b.nodes.dropFirst().map { line($0.fact(under: f), $0, Amount($0.own)) }
            total = Amount(b.total); subs = b.total.runs - 1; left = b.left ?? 0; missing = b.total.runs > 1 ? b.total.notCounted : 0
        } else {
            let n = f.tokens?.total; var c = UsageCost(usd: f.usd ?? 0, priced: f.usd == nil ? 0 : max(1, n ?? 0), unpriced: f.usd == nil ? max(1, n ?? 0) : f.usdPartial == true ? 1 : 0); if n == nil { c.incomplete = true }
            total = Amount(count: n, cost: c); subs = 0; isOwnOnly = (f.subagents ?? 0) > 0; lines = [line(f, nil, total)]
        }
    }
    /// For the list: the chat itself, then the agents that used the most.
    var ranked: [Line] { Array(lines.prefix(1)) + lines.dropFirst().sorted { ($0.own.count ?? -1, $1.title, $1.id) > ($1.own.count ?? -1, $0.title, $0.id) } }
    /// Files and working time are those of this chat alone. Beside sub-agents they come after them and say whose they are, never right under figures that hold the sub-agents too.
    func own(_ more: String?) -> (figures: String?, last: String?) { guard let more, !more.isEmpty else { return (nil, nil) }; return subs > 0 ? (nil, PanelWords.join([say("Chats.story.own"), more])) : (more, nil) }
    var mainTitle: String { isSub ? say("Chats.story.own") : say("Chats.spend.main") }
}
extension RunBranch.Node {
    /// As a chat of its own, with what a list or the timeline needs of it.
    func fact(under f: RunFact) -> RunFact {
        var x = RunFact(mac: mac, run: run, provider: provider, models: model.map { [RunModel(id: $0, requests: 0, tokens: own.tokens)] } ?? [], stop: stop)
        x.chat = f.chat ?? f.run; x.parent = parent.flatMap { $0.firstIndex(of: "/").map { i in String(parent![parent!.index(after: i)...]) } } ?? f.run
        x.effort = effort; x.app = app; x.claim = claim; x.started = started; x.lastRequest = last; x.ended = stop == .open ? nil : last; x.project = f.project
        x.tokens = own.known.map { RunTokens(input: $0) }; x.usd = own.cost.usd; x.usdPartial = own.cost.isFloor ? true : nil; return x
    }
}
/// What the pointer is on in the bars under the line, for the words beside the figure.
@MainActor @Observable final class StoryPoint { var bar: String? }

/// Tokens and what they would cost, side by side. While somebody points at the line, how far it had come there.
struct SpendFigure: View {
    let spend: ChatSpend, story: ChatStory?, cursor: ChartCursor, point: StoryPoint
    /// The name of the chat, and whether its line is there to be played again.
    var of = "", hasReplay = false
    var body: some View { Held(cursor: cursor, value: self) { $0.whole } }
    private var whole: some View {
        let lines = story?.lines ?? [], at = hasReplay && !lines.isEmpty ? cursor.at : nil, t = spend.total
        return VStack(alignment: .leading, spacing: 4) {
            if let at, let story {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Figures.tokens(lines.reduce(0) { $0 + Int($1.reading(at: at)) })).font(ChartType.figure).monospacedDigit()
                    label(PanelWords.join([point.bar, story.time(at)]))
                }
            } else {
                HStack(alignment: .top, spacing: 26) {
                    VStack(alignment: .leading, spacing: 2) { figure(t.tokens, t.count.map(Double.init)); label(t.count == nil ? ChatWords.tokensNotKnown : spend.isOwnOnly ? say("Watch.own") : ChatWords.tokens) }.layoutPriority(1)
                    VStack(alignment: .leading, spacing: 2) { figure(t.price, t.cost.usd); label(t.cost.usd == nil ? PanelWords.cost(t.cost) : DashWords.cost) }.help(PanelWords.costNote)
                }
            }
            if let m = spend.own(story?.more).figures { label(m) }
        }
        .accessibilityElement(children: .combine).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomTrailing) { if hasReplay, RunningChart.isEnough(lines) { ReplayButton(cursor: cursor, of: of).offset(y: 6) } }
    }
    @ViewBuilder private func figure(_ text: String, _ v: Double?) -> some View {
        Group { if let v { CountingText(text, value: v) } else { Text(text).foregroundStyle(PanelLook.quiet) } }.font(ChartType.figure).lineLimit(1).minimumScaleFactor(0.7)
    }
    private func label(_ s: String) -> some View { Text(s).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9) }
}
/// Which agent used how much. Every row but the first opens its chat.
struct SpendList: View {
    let spend: ChatSpend, open: (String) -> Void
    @AppStorage("history.breakdown") private var isOpen = false
    /// The first ones used the most. The timeline and the flow stay near below them.
    @State private var shown = 12
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Disclosure(title: say("Chats.spend.includes", spend.subs), isOpen: $isOpen)
            if isOpen { rows }
            if spend.missing > 0 { Text(ChatWords.notCounted(spend.missing)).font(ChartType.small).foregroundStyle(PanelLook.quiet) }
        }
    }
    @ViewBuilder private var rows: some View {
        let all = spend.ranked, few = Array(all.prefix(shown)), tokens = Self.widest(few.map(\.own.tokens)), price = Self.widest(few.map(\.own.price))
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(few) { l in
                if l.id == spend.id { row(l, tokens, price) } else { TileButton { open(l.id) } label: { row(l, tokens, price) }.help(l.title) }
            }
        }
        if all.count > shown { Button(say("Chats.more", all.count - shown + spend.left)) { shown += 100 }.buttonStyle(.link) } else if spend.left > 0 { Text(say("Chats.more", spend.left)).foregroundStyle(PanelLook.quiet) }
        Text(PanelWords.costNote).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
    }
    private func row(_ l: ChatSpend.Line, _ tokens: CGFloat, _ price: CGFloat) -> some View {
        let isMain = l.id == spend.id
        return HStack(spacing: 10) {
            ChatIcon(brands: l.brands, size: 16)
            VStack(alignment: .leading, spacing: 1) { Text(isMain ? spend.mainTitle : l.title).lineLimit(1); Text(l.under).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1) }
            Spacer(minLength: 4)
            Text(l.own.tokens).monospacedDigit().lineLimit(1).frame(width: tokens, alignment: .trailing)
            Text(l.own.price).monospacedDigit().foregroundStyle(PanelLook.quiet).lineLimit(1).frame(width: price, alignment: .trailing)
        }
        .padding(.vertical, 5).accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([isMain ? spend.mainTitle : l.title, l.under, l.own.spoken]))
    }
    private static func widest(_ t: [String]) -> CGFloat { (t.map { ChartType.width($0, size: 13) }.max() ?? 0).rounded(.up) + 2 }
}
