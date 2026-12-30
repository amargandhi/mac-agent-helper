import SwiftUI
import HelperCore

/// What is chosen in the flow of one chat, so that it is the same after a look at another one.
struct FlowState: Equatable { var picked: String? = nil, closed: Set<String> = [], more: [String: Int] = [:] }

/// Where each agent stands: under or beside the one that started it. Worked out from the recorded links alone and only while it can be seen.
struct FlowPlan: Equatable {
    enum Kind: Equatable { case agent(Int), more(Int), loose }          // agent: its place among the lines. more: so many are behind it. loose: a heading
    struct Spot: Equatable, Identifiable {
        var id: String, kind: Kind, parent: String? = nil, depth: Int, y = 0.0
        /// How many it started, and whether they are put away.
        var kids = 0, isClosed = false
        /// Its branch as a part of the whole, 0 to 1. nil: not known.
        var share: Double?
    }
    var spots: [Spot] = [], rows = 0.0, depth = 0
    static let most = 8, step = 24, loose = "loose", more = "more/"

    /// `isWide`: the ones that were started stand to the right of the one that did it. Otherwise each has a row of its own.
    init(_ s: ChatSpend, _ state: FlowState, isWide: Bool) {
        let lines = s.lines; guard let root = lines.first else { return }
        var kids: [String: [Int]] = [:]; for (i, l) in lines.enumerated().dropFirst() { kids[l.isLoose ? Self.loose : l.parent ?? Self.loose, default: []].append(i) }
        let all = Double(max(1, s.total.count ?? 0))
        func share(_ l: ChatSpend.Line) -> Double? { (l.whole ?? l.own).count.map { min(1, Double($0) / all) } }
        func used(_ i: Int) -> Int { (lines[i].whole ?? lines[i].own).count ?? -1 }
        // The ones that used the most, in the order they were started.
        func under(_ id: String, _ depth: Int) -> [Spot] {
            guard let k = kids[id], !state.closed.contains(id) else { return [] }; let room = Self.most + (state.more[id] ?? 0)
            let here = k.count <= room + 1 ? k : k.sorted { (used($0), $1) > (used($1), $0) }.prefix(room).sorted()
            var out = here.map { Spot(id: lines[$0].id, kind: .agent($0), parent: id, depth: depth, kids: kids[lines[$0].id]?.count ?? 0, isClosed: state.closed.contains(lines[$0].id), share: share(lines[$0])) }
            if here.count < k.count { out.append(Spot(id: Self.more + id, kind: .more(k.count - here.count), parent: id, depth: depth)) }
            return out
        }
        var left = [Spot(id: root.id, kind: .agent(0), depth: 0, kids: kids[root.id]?.count ?? 0, isClosed: state.closed.contains(root.id), share: share(root))], seen: Set<String> = []
        if let n = kids[Self.loose]?.count { left.insert(Spot(id: Self.loose, kind: .loose, depth: 0, kids: n, isClosed: state.closed.contains(Self.loose)), at: 0) }
        while let x = left.popLast() { guard seen.insert(x.id).inserted else { continue }; spots.append(x); depth = max(depth, x.depth); left += under(x.id, x.depth + 1).reversed() }
        guard isWide else { for i in spots.indices { spots[i].y = Double(i) }; rows = Double(spots.count); return }
        // One that started others stands in the middle of them.
        let place = Dictionary(uniqueKeysWithValues: spots.enumerated().map { ($1.id, $0) }); var ends: [String: (Double, Double)] = [:], leaf = 0.0
        let hasKids = Set(spots.compactMap(\.parent)); for i in spots.indices where !hasKids.contains(spots[i].id) { spots[i].y = leaf; leaf += 1 }
        for i in spots.indices.reversed() {
            if let e = ends[spots[i].id] { spots[i].y = (e.0 + e.1) / 2 }
            if let p = spots[i].parent, place[p] != nil { let y = spots[i].y, e = ends[p]; ends[p] = (min(e?.0 ?? y, y), max(e?.1 ?? y, y)) }
        }
        rows = leaf
    }
    subscript(_ id: String) -> Spot? { spots.first { $0.id == id } }
    /// The chosen one and all that led to it.
    func way(to id: String?) -> Set<String> {
        var out: Set<String> = [], next = id; while let i = next, out.insert(i).inserted { next = self[i]?.parent }; return out
    }
    enum Key { case up, down, left, right, turn }
    enum Step: Equatable { case pick(String), open(String), close(String), stay }
    /// What a key does. Beside each other, up and down go to the next one of the same column, left and right along the branch. `turn` puts what the chosen one started away, and shows it again.
    func step(_ k: Key, from id: String?, isWide: Bool) -> Step {
        guard let i = spots.firstIndex(where: { $0.id == id }) else { return spots.first.map { .pick($0.id) } ?? .stay }; let s = spots[i]
        switch k {
        case .up, .down:
            let on = k == .up ? -1 : 1
            guard isWide else { return spots.indices.contains(i + on) ? .pick(spots[i + on].id) : .stay }
            let same = spots.filter { $0.depth == s.depth }.sorted { $0.y < $1.y }, n = same.firstIndex { $0.id == s.id }! + on; return same.indices.contains(n) ? .pick(same[n].id) : .stay
        case .left: return s.kids > 0 && !s.isClosed && !isWide ? .close(s.id) : s.parent.map { .pick($0) } ?? (s.kids > 0 && !s.isClosed ? .close(s.id) : .stay)
        case .turn: return s.kids == 0 ? .stay : s.isClosed ? .open(s.id) : .close(s.id)
        case .right: return s.kids == 0 ? .stay : s.isClosed ? .open(s.id) : spots.first { $0.parent == s.id }.map { .pick($0.id) } ?? .stay
        }
    }
}

/// The chat, the agents it started, and theirs. A narrow place has a row for each. A wide one has them side by side, and a line is as thick as what went along it.
struct ChatFlowView: View {
    let spend: ChatSpend
    @Binding var state: FlowState
    /// Scrolls the page of the chat by so much.
    let move: (CGFloat) -> Void
    let open: (String) -> Void
    @State private var width: CGFloat = 340
    @State private var along = ScrollPosition(edge: .leading)
    /// What can be seen of the picture, measured from its corner. Only a key asks, so nothing is drawn when it changes.
    private final class Seen { var down: CGRect?, across: ClosedRange<CGFloat>? }
    @State private var seen = Seen()
    @FocusState private var isFocused: Bool
    /// The ring is for the keyboard: a click already says where it was.
    @State private var isClicked = false
    static let widest: CGFloat = 620, beside: CGFloat = 1100, high: CGFloat = 68, gap: CGFloat = 12, row: CGFloat = 42, edge: CGFloat = 3
    private var isWide: Bool { width >= Self.widest }
    private var picked: String { state.picked ?? spend.id }
    var body: some View {
        let p = FlowPlan(spend, state, isWide: isWide), way = p.way(to: picked)
        return Group {
            // What is chosen stands under the picture, or beside it where that takes no room from the names.
            if isWide {
                let all = Self.isBeside(p.depth, width) ? AnyLayout(HStackLayout(alignment: .top, spacing: 24)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                all { ScrollView(.horizontal) { graph(p, way).padding(Self.edge) }.scrollBounceBehavior(.basedOnSize).scrollPosition($along)
                    .onScrollGeometryChange(for: ClosedRange<CGFloat>.self) { $0.contentOffset.x...($0.contentOffset.x + max(0, $0.containerSize.width)) } action: { seen.across = $1 }.padding(-Self.edge).frame(maxWidth: .infinity, alignment: .leading); about(p).frame(width: 300) }
            }
            else { VStack(alignment: .leading, spacing: 14) { graph(p, way); about(p) } }
        }
        .frame(maxWidth: .infinity, alignment: .leading).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    private func at(_ s: FlowPlan.Spot, _ p: FlowPlan) -> CGPoint {
        isWide ? CGPoint(x: CGFloat(s.depth) * (card(p).width + Self.columns(p.depth, width).gap), y: s.y * (Self.high + Self.gap)) : CGPoint(x: CGFloat(s.depth) * inset(p), y: s.y * Self.row)
    }
    /// How far to scroll so that `a` can be seen with some air around it. 0: it can be already.
    static func way(to a: ClosedRange<CGFloat>, in b: ClosedRange<CGFloat>, air: CGFloat = 20) -> CGFloat {
        let room = (b.upperBound - b.lowerBound) - (a.upperBound - a.lowerBound); guard room > 0 else { return a.lowerBound - b.lowerBound }
        let air = min(air, room / 2); return a.lowerBound - air < b.lowerBound ? a.lowerBound - air - b.lowerBound : a.upperBound + air > b.upperBound ? a.upperBound + air - b.upperBound : 0
    }
    /// At once, as a list does it: a key that is held down is not waited for.
    private func reveal(_ id: String, _ p: FlowPlan) {
        guard let s = p[id] else { return }; let o = at(s, p), size = isWide ? card(p) : CGSize(width: 0, height: Self.row)
        if let r = seen.down { let d = Self.way(to: o.y...(o.y + size.height), in: r.minY...r.maxY); if d != 0 { move(d) } }
        if isWide, let r = seen.across { let x = o.x + Self.edge, d = Self.way(to: x...(x + size.width), in: r); if d != 0 { along.scrollTo(x: max(0, r.lowerBound + d)) } }
    }
    /// Where the columns and the facts of the chosen one fit side by side.
    static func isBeside(_ depth: Int, _ width: CGFloat) -> Bool { width >= beside && CGFloat(depth + 1) * 190 + CGFloat(depth) * 28 <= width - 324 }
    /// Cards as wide as all columns leave room for, so that names can be read. The gaps give way first, and only what still does not fit is moved along.
    static func columns(_ depth: Int, _ width: CGFloat) -> (card: CGFloat, gap: CGFloat) {
        let n = CGFloat(depth + 1), room = isBeside(depth, width) ? width - 324 : width, gap = n > 1 ? min(44, max(28, ((room - n * 190) / (n - 1)).rounded(.down))) : 44
        return (min(280, max(190, ((room - (n - 1) * gap) / n).rounded(.down))), gap)
    }
    private func card(_ p: FlowPlan) -> CGSize { CGSize(width: Self.columns(p.depth, width).card, height: Self.high) }
    /// Deep ones go in less, so that every name has room.
    private func inset(_ p: FlowPlan) -> CGFloat { min(20, 100 / CGFloat(max(1, p.depth))) }
    private func graph(_ p: FlowPlan, _ way: Set<String>) -> some View {
        let card = card(p), size = isWide ? CGSize(width: CGFloat(p.depth + 1) * card.width + CGFloat(p.depth) * Self.columns(p.depth, width).gap, height: p.rows * (card.height + Self.gap) - Self.gap) : CGSize(width: width, height: p.rows * Self.row)
        return ZStack(alignment: .topLeading) {
            links(p, way).frame(width: size.width, height: size.height).accessibilityHidden(true)
            ForEach(p.spots) { s in
                let o = at(s, p)
                FlowSpot(spot: s, line: line(s), isWide: isWide, isPicked: s.id == picked, isFocused: isFocused && !isClicked && s.id == picked, mainTitle: s.id == spend.id ? spend.mainTitle : nil, press: { press(s) }, turn: { turn(s.id, !s.isClosed) })
                    .frame(width: isWide ? card.width : max(80, size.width - o.x), height: isWide ? card.height : Self.row).offset(x: o.x, y: o.y)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .onGeometryChange(for: CGRect?.self) { $0.bounds(of: .scrollView(axis: .vertical)) } action: { seen.down = $0 }
        .focusable().focused($isFocused).focusEffectDisabled().onChange(of: isFocused) { if !$1 { isClicked = false } }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .space]) { k in
            guard k.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            isClicked = false
            let key: FlowPlan.Key = switch k.key { case .upArrow: .up; case .downArrow: .down; case .leftArrow: .left; case .space: .turn; default: .right }
            switch p.step(key, from: picked, isWide: isWide) {
            case .pick(let i): state.picked = i; reveal(i, p)
            case .open(let i): turn(i, false); follow()
            case .close(let i): turn(i, true); follow()
            case .stay: break
            }
            return .handled
        }
        .onKeyPress(.return) { guard let s = p[picked] else { return .ignored }; if case .agent(let i) = s.kind { guard i > 0 else { return .ignored }; open(s.id) } else { press(s) }; return .handled }
        .accessibilityElement(children: .contain).accessibilityLabel(say("Chats.flow.flow"))
    }
    /// What was opened or put away moves the chosen one. It is looked for once the picture has its new size.
    private func follow() { Task { reveal(picked, FlowPlan(spend, state, isWide: isWide)) } }
    private func line(_ s: FlowPlan.Spot) -> ChatSpend.Line? { if case .agent(let i) = s.kind { spend.lines[i] } else { nil } }
    private func press(_ s: FlowPlan.Spot) {
        switch s.kind {
        case .agent: isClicked = true; state.picked = s.id; isFocused = true
        case .more: Motion.run(Motion.move) { state.more[s.parent ?? "", default: 0] += FlowPlan.step }
        case .loose: turn(s.id, !s.isClosed)
        }
    }
    private func turn(_ id: String, _ isClosed: Bool) {
        Motion.run(Motion.move) {
            if isClosed { state.closed.insert(id) } else { state.closed.remove(id) }
            // What is chosen never goes out of sight.
            if isClosed, FlowPlan(spend, state, isWide: false)[picked] == nil { state.picked = id == FlowPlan.loose ? nil : id }
        }
    }
    private struct LinkStroke { let path: Path, color: Color, width: CGFloat, isLoose: Bool }
    private func links(_ p: FlowPlan, _ way: Set<String>) -> some View {
        let from = Dictionary(uniqueKeysWithValues: p.spots.map { ($0.id, $0) }), hue = ProviderInk.color(spend.lines.first?.provider), wide = isWide, step = inset(p), card = card(p)
        var drawn: [LinkStroke] = []
        // The chosen way is drawn last, over the others.
        for isOn in [false, true] {
            let colour = isOn ? hue : DashLook.reference.opacity(0.32)
            var stem = Path(), looseStem = Path(), left: [Bool: [String: CGFloat]] = [:]
            for s in p.spots {
                guard let q = s.parent.flatMap({ from[$0] }), way.contains(s.id) == isOn else { continue }
                let a = at(q, p), b = at(s, p), isLoose = s.parent == FlowPlan.loose; var path = Path()
                if wide {
                    let x = CGPoint(x: a.x + card.width, y: a.y + card.height / 2), y = CGPoint(x: b.x, y: b.y + card.height / 2), m = (x.x + y.x) / 2
                    path.move(to: x); path.addCurve(to: y, control1: .init(x: m, y: x.y), control2: .init(x: m, y: y.y))
                    let thick = 1.5 + 4.5 * (s.share ?? 0)
                    drawn.append(LinkStroke(path: path, color: colour, width: isOn ? max(2, thick) : thick, isLoose: isLoose))
                } else {
                    let x = a.x + 8, top = a.y + Self.row / 2 + 11, y = b.y + Self.row / 2, r = min(8, step - 6)
                    // Each goes on where the one before left the stem. Over each other the edges of shapes add up, and a stem of many rows would be thicker than one of a few. A dashed one starts at a dash.
                    let last = left[isLoose]?[q.id] ?? top, start = isLoose ? top + ((last - top) / 7).rounded(.down) * 7 : last; left[isLoose, default: [:]][q.id] = y - r
                    path.move(to: .init(x: x, y: start)); path.addLine(to: .init(x: x, y: y - r)); path.addQuadCurve(to: .init(x: x + r, y: y), control: .init(x: x, y: y)); path.addLine(to: .init(x: b.x + (s.kids > 0 ? 0 : 15), y: y))
                    if isLoose { looseStem.addPath(path) } else { stem.addPath(path) }
                }
            }
            // Rows share a stem. Drawn at once it is as pale at its top as at its end.
            if !wide {
                if !stem.isEmpty { drawn.append(LinkStroke(path: stem, color: colour, width: isOn ? 2 : 1.5, isLoose: false)) }
                if !looseStem.isEmpty { drawn.append(LinkStroke(path: looseStem, color: colour, width: isOn ? 2 : 1.5, isLoose: true)) }
            }
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(drawn.enumerated()), id: \.offset) { _, s in
                s.path.stroke(s.color, style: .init(lineWidth: s.width, lineCap: .round, dash: s.isLoose ? [3, 4] : []))
            }
        }.oneDrawing()
    }
    /// What is known of the chosen one, its own use and that of its whole branch told apart, and the way into its chat.
    @ViewBuilder private func about(_ p: FlowPlan) -> some View {
        if let l = spend.lines.first(where: { $0.id == picked }) {
            let whole = l.id == spend.id && spend.subs > 0 ? spend.total : l.whole
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) { ChatIcon(brands: l.brands, size: 18); Text(l.title).fontWeight(.semibold).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                    // Beside the list, what is known of the chat itself stands below already.
                    if l.id != spend.id || isWide {
                        fact(ChatWords.result, l.result); if !l.model.isEmpty { fact(ChatWords.model, l.model) }
                        if let w = l.when { fact(ChatWords.started, w) }; if let n = l.length { fact(ChatWords.length, n) }
                        GridRow { Rectangle().fill(DashLook.line).frame(height: 1).gridCellColumns(3) }
                    }
                    amount(say("Watch.own"), l.own); if let whole { amount(say("Watch.branch"), whole) }
                }
                if l.id != spend.id { Button(DashWords.openChat) { open(l.id) } }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.035), in: .rect(cornerRadius: DashLook.corner, style: .continuous)).help(PanelWords.costNote)
        }
    }
    private func fact(_ n: String, _ v: String) -> some View { GridRow { Text(n).foregroundStyle(PanelLook.quiet).fixedSize(); Text(v).monospacedDigit().lineLimit(2).gridCellColumns(2).frame(maxWidth: .infinity, alignment: .trailing) }.accessibilityElement(children: .combine) }
    private func amount(_ n: String, _ a: ChatSpend.Amount) -> some View {
        GridRow { Text(n).foregroundStyle(PanelLook.quiet).fixedSize(); Text(a.tokens).monospacedDigit().fixedSize().frame(maxWidth: .infinity, alignment: .trailing); Text(a.price).monospacedDigit().fixedSize().gridColumnAlignment(.trailing) }
            .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([n, a.spoken]))
    }
}
/// One agent. What it used itself is the full part of its bar, and what it started is the pale one.
private struct FlowSpot: View {
    let spot: FlowPlan.Spot, line: ChatSpend.Line?, isWide: Bool, isPicked: Bool, isFocused: Bool, mainTitle: String?, press: () -> Void, turn: () -> Void
    @State private var isUnder = false
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        HStack(spacing: 0) {
            if !isWide { caret.frame(width: 16) }
            Button(action: press) { label.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain).focusable(false).onHover { isUnder = $0 }
                .accessibilityLabel(spoken).accessibilityAddTraits(isPicked ? .isSelected : [])
            if isWide, spot.kids > 0 { caret.frame(width: 24).padding(.trailing, 2) }
        }
        .background { if isWide, line != nil { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Look.ground) } }
        .overlay(alignment: .bottom) { if isWide, let line { bar(line).padding(.horizontal, 10).padding(.bottom, 5) } }
        .background { RoundedRectangle(cornerRadius: isWide ? 10 : PanelLook.corner, style: .continuous).fill(isPicked ? AnyShapeStyle(.tint.opacity(0.13)) : AnyShapeStyle(.primary.opacity(isUnder ? 0.05 : 0))).padding(.leading, isWide ? 0 : 16).padding(.vertical, isWide ? 0 : 1) }
        .overlay { if isWide, line != nil { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(contrast == .increased ? 0.5 : 0.13)), lineWidth: isPicked ? 1.5 : 1) } }
        .overlay { if isFocused { RoundedRectangle(cornerRadius: isWide ? 10 : PanelLook.corner, style: .continuous).strokeBorder(.tint, lineWidth: 2).padding(.leading, isWide ? 0 : 16) } }
    }
    @ViewBuilder private var caret: some View {
        if spot.kids > 0 {
            Button(action: turn) { Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(spot.isClosed ? 0 : isWide ? 180 : 90)).frame(maxWidth: .infinity, minHeight: 28).contentShape(.rect) }
                .buttonStyle(.plain).focusable(false).help(spot.isClosed ? ChatWords.showSub : ChatWords.hideSub).accessibilityLabel(PanelWords.join([spot.isClosed ? ChatWords.showSub : ChatWords.hideSub, mainTitle ?? line?.title]))
        } else { Color.clear.frame(height: 1) }
    }
    @ViewBuilder private var label: some View {
        switch spot.kind {
        case .loose: Text(say("Chats.flow.loose")).font(ChartType.small.weight(.medium)).foregroundStyle(PanelLook.quiet).lineLimit(2).padding(.horizontal, 6)
        case .more(let n): Text(say("Chats.more", n)).font(ChartType.small.weight(.medium)).foregroundStyle(Color.accentColor).padding(.horizontal, isWide ? 10 : 6)
        case .agent: if let l = line { agent(l) }
        }
    }
    /// A closed one stands for all that is behind it.
    private var stands: ChatSpend.Amount? { spot.isClosed ? line?.whole ?? line?.own : line?.own }
    private func agent(_ l: ChatSpend.Line) -> some View {
        let a = stands ?? l.own
        return HStack(spacing: 8) {
            ChatIcon(brands: l.brands, size: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(mainTitle ?? l.title).lineLimit(isWide ? 2 : 1)
                HStack(spacing: 5) { mark(l); Text(spot.isClosed ? say("Watch.branch") : l.result).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) { Text(a.tokens).monospacedDigit(); Text(a.price).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit() }.lineLimit(1).fixedSize()
        }
        .padding(.leading, isWide ? 10 : 6).padding(.trailing, isWide && spot.kids > 0 ? 0 : isWide ? 10 : 6)
        .help(l.title)
    }
    @ViewBuilder private func mark(_ l: ChatSpend.Line) -> some View {
        switch l.mark {
        case .live: LiveDot(size: 6).padding(.leading, 3)
        case .bad: Circle().fill(ChartInk.fault).frame(width: 6, height: 6)
        case .asks: Circle().fill(.orange).frame(width: 6, height: 6)
        default: EmptyView()
        }
    }
    private func bar(_ l: ChatSpend.Line) -> some View {
        let whole = spot.share ?? 0, own = (l.whole?.count).flatMap { w in l.own.count.map { w > 0 ? Double($0) / Double(w) : 1 } } ?? 1, hue = ProviderInk.color(l.provider)
        return GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(hue.opacity(0.35)).frame(width: max(whole > 0 ? 2 : 0, whole * g.size.width)); Capsule().fill(hue).frame(width: max(whole > 0 ? 2 : 0, whole * own * g.size.width)) } }.frame(height: 2).accessibilityHidden(true)
    }
    private var spoken: String {
        switch spot.kind {
        case .loose: say("Chats.flow.loose")
        case .more(let n): say("Chats.more", n)
        case .agent: line.map { l in PanelWords.join([mainTitle, l.title, l.under, say("Watch.own"), l.own.spoken, l.whole == nil ? nil : say("Watch.branch"), l.whole?.spoken]) } ?? ""
        }
    }
}
