import SwiftUI
import HelperCore

/// One Mac on the ruler: what it is, its lines with its agents under them, and how it is now or was at the moment somebody looks at.
/// It is laid out from what stands still (`WatchLaneFace`). Its lines, its figures and the rates of its agents follow the readings by themselves.
struct WatchLaneView: View {
    let store: DashStore, board: WatchBoard, state: WatchLaneState, room: WatchRoom
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isStillPicture) private var isPicture
    var body: some View {
        let f = state.face; let _ = board.hear()
        HStack(spacing: 0) {
            machine(f).frame(width: room.machine, height: room.lane, alignment: .leading).overlay(alignment: .topTrailing) { scale(f) }
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    WatchPlot(board: board, state: state, isLoud: contrast == .increased, moves: !isStill && !isPicture)
                        .opacity(f.isOther && contrast != .increased ? 0.6 : 1)
                    if let n = note(f) { Text(n).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2).padding(.top, 8).padding(.leading, 2).padding(.trailing, 12) }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { board.look(at: $0.location.x / room.plot) })
                .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([f.title, f.said, f.reach == .recovering ? WatchWords.recovering : nil])).accessibilityValue(spoken)
                .accessibilityAdjustableAction { board.step($0 == .increment ? 10 : -10) }
                WatchChips(board: board, state: state, room: room).frame(height: room.chips).opacity(f.isLive || !board.isOn ? 1 : 0.6)
            }
            .frame(width: room.plot)
            WatchFigures(board: board, state: state, isSmall: room.isSmall).frame(width: room.column, height: room.lane).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain).accessibilityLabel(PanelWords.join([f.title, f.transport]))
    }
    private func machine(_ f: WatchLaneFace) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            WatchMacView(symbol: f.symbol, answers: f.reach.answers, works: f.isLive ? (f.chips.first { $0.then == .works && !$0.isChild } ?? f.chips.first { $0.then == .works })?.brands.app : nil, size: min(64, room.picture))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(WatchPage.space)) } action: { [id = state.id] in WatchPlaces.of(board).rows[id] = $0 }
            Text(f.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(PanelWords.join([f.title, f.transport]))
            if let s = f.said {
                // The short one where the whole one would break: in Japanese it breaks inside a word.
                ViewThatFits(in: .horizontal) {
                    Text(s).lineLimit(1).fixedSize()
                    if let b = f.brief { Text(b).lineLimit(1).fixedSize() }
                    Text(s).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .font(ChartType.small).foregroundStyle(PanelLook.quiet)
            }
        }
        .padding(.trailing, 10).accessibilityHidden(true)
    }
    /// What the upper edge of each band stands for. The same on every Mac.
    private func scale(_ f: WatchLaneFace) -> some View {
        let shown = board.layout.readings.filter(\.hasLine), tall = shown.contains(.tokens) && f.counts, load = shown.contains { $0 != .tokens }, h = room.lane - room.chips
        return ZStack(alignment: .topTrailing) {
            if tall { Text(WatchWords.perSecond(board.top)) }
            if load, f.hasPoints { Text(DashWords.percent(100)).padding(.top, tall ? h * 0.52 + 1 : 0) }
        }
        .font(ChartType.axis).foregroundStyle(PanelLook.quiet).padding(.trailing, 6).fixedSize().accessibilityHidden(true)
    }
    /// What stands where the lines would be.
    private func note(_ f: WatchLaneFace) -> String? {
        if f.reach == .waiting { return WatchWords.waiting }
        if f.reach == .recovering { return WatchWords.recovering }
        return f.hasPoints && f.isOlder && board.layout.readings.contains(.tokens) ? WatchWords.older : nil
    }
    private var spoken: String { let l = state.lane; return PanelWords.join(board.layout.readings.map { r in WatchWords.title(r) + " " + (WatchFigures.said(r, l, board) ?? DashWords.unknown) }) }
}

/// The agents of one Mac in up to three rows: whoever asks, whoever works, and what has just finished. The rest is behind a figure.
private struct WatchChips: View {
    let board: WatchBoard, state: WatchLaneState, room: WatchRoom
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isStillPicture) private var isPicture
    var body: some View {
        let f = state.face, all = f.chips, (rows, most) = WatchChip.rows(f, picked: board.picked, room), n = rows.reduce(0) { $0 + $1.count }, last = rows.count < room.rows && n < all.count ? rows.count : rows.count - 1, asks = WatchChip.asks(behind: rows, f)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<max(rows.count, last + 1), id: \.self) { k in
                HStack(spacing: 6) {
                    ForEach(rows.indices.contains(k) ? rows[k].map { all[$0] } : []) { c in
                        WatchChip(board: board, state: state, face: c, hasRate: f.hasRates, most: most, least: WatchChip.least(room.isSmall)).transition(isStill || isPicture ? .identity : .scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
                    }
                    if k == last, n < all.count {
                        // Somebody behind it waits for a person: then it has the colour of a question.
                        Button { isOpen = true } label: { Text("+" + Figures.number(all.count - n)).font(ChartType.small.weight(.medium)).foregroundStyle(asks ? WatchInk.ask : .primary).padding(.horizontal, 8).frame(height: 22).background(asks ? WatchInk.ask.opacity(0.14) : .primary.opacity(0.06), in: .capsule).overlay { Capsule().strokeBorder(WatchInk.ask.opacity(asks ? 0.7 : 0)) } }.buttonStyle(.plain)
                            .accessibilityLabel(PanelWords.join([say("Panel.showAll.agents", all.count), asks ? say("Chat.askedForYou") : nil]))
                            .popover(isPresented: $isOpen, arrowEdge: .bottom) { WatchAll(board: board, state: state, title: f.title) { isOpen = false } }
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 22)
            }
        }
        // Right under the lines, also where the agents of this Mac need fewer rows than there is room for.
        .padding(.top, 4).frame(height: room.chips, alignment: .top)
        // Only an agent that came, went or asks moves the chips. Another name of one, or room for one more, does not.
        .animation(isStill || isPicture || !board.isOn ? nil : Motion.flip, value: Set(all.map(\.id)))
    }
}

/// What an agent uses at a moment, from its own chat alone.
enum WatchLive {
    /// A moment, and up to when that Mac had counted.
    struct Time: Equatable { var at: Double, known: Double }
    /// The moment its figures are of. nil: what this Mac's agents use is not known then.
    @MainActor static func time(_ l: WatchLane, _ b: WatchBoard) -> Time? {
        guard let t = b.cursor ?? (l.isLive ? l.last?.at : b.isOn ? nil : b.edge), WatchRules.rate(l, at: t) != nil, let known = WatchRules.counted(l) else { return nil }
        return Time(at: min(t, known), known: known)
    }
    /// Nothing where it is not known, and nothing where it used nothing: then the chip says that it works, and no nought.
    @MainActor static func figure(_ r: WatchRow, _ m: WatchRules.Moment, at t: Time?) -> String? {
        guard m == .works, let t, let v = r.agent.bars.map({ WatchRules.perSecond($0, at: t.at, known: t.known) }), v >= 0.5 else { return nil }
        return WatchWords.perSecond(v)
    }
    /// What it uses now. Nothing while somebody looks back: the lanes stand still then, and what they have is not of now.
    @MainActor static func now(_ r: WatchRow, _ l: WatchLane, _ b: WatchBoard) -> String? { b.isBack ? nil : figure(r, WatchRules.moment(r, l.part, at: nil), at: time(l, b)) }
    /// The place it takes, so nothing moves when it changes.
    @MainActor static var room: CGFloat { ceil(max(ChartType.width(WatchWords.perSecond(888)), ChartType.width(WatchWords.perSecond(888_000)))) + 1 }
}

struct WatchChip: View {
    let board: WatchBoard, state: WatchLaneState, face: WatchChipFace, hasRate: Bool
    /// The longest a name may be, and how long the place is of one that changes.
    let most: CGFloat, least: CGFloat
    @State private var isUnder = false
    @Environment(\.accessibilityReduceMotion) private var isStill
    /// How long names may be: longer where all of them have room anyway.
    static let sizes: [CGFloat] = [260, 210, 170, 150], small: [CGFloat] = [210, 170, 130, 100]
    static func least(_ isSmall: Bool) -> CGFloat { (isSmall ? small : sizes).last! }
    /// How many rows the agents of this Mac need, so that all of them are named. Reckoned from who is there and what they are called, each with the widest that ever stands after a name.
    /// So the lines keep their height when an agent asks, ends or runs another program, when its Mac does not answer, and while somebody looks back.
    @MainActor static func needs(_ f: WatchLaneFace, _ room: WatchRoom) -> Int {
        let l = least(room.isSmall), w = f.chips.map { front($0, most: l, least: l) + tail }
        return (1...room.mostRows).first { WatchRules.flow(w, in: room.plot - 8, gap: 6, more: 44, rows: $0).reduce(0, +) == w.count } ?? room.mostRows
    }
    /// Which of them stand in each row, and how long their names may be.
    @MainActor static func rows(_ f: WatchLaneFace, picked: String?, _ room: WatchRoom) -> (rows: [[Int]], most: CGFloat) {
        // Whoever waits for a person keeps his place, and so does the chosen one. Then those it started, then the others. Where not all of these fit, at least one who asks and the chosen one do.
        let asks = f.chips.indices.filter { f.chips[$0].then == .asks }, chosen = Set(f.chips.indices.filter { f.chips[$0].id == picked }), kin = Set(f.chips.indices.filter { f.chips[$0].isKin }), both = chosen.union(asks.prefix(1)), all = room.isSmall ? small : sizes, l = least(room.isSmall)
        func put(_ m: CGFloat) -> [[Int]] {
            let w = f.chips.map { width($0, hasRate: f.hasRates, most: m, least: l) }; func placed(_ must: Set<Int>) -> [[Int]] { WatchRules.placed(w, must: must, in: room.plot - 8, gap: 6, more: 44, rows: room.rows) }
            var r = placed(chosen.union(asks).union(kin)); for must in [chosen.union(asks), both] where !must.isSubset(of: r.joined()) { r = placed(must) }; return r
        }
        for m in all.dropLast() { let r = put(m); if r.reduce(0, { $0 + $1.count }) == f.chips.count { return (r, m) } }
        let r = put(all.last!); if room.isSmall || both.isSubset(of: r.joined()) { return (r, all.last!) }
        let s = put(small.last!); return both.isSubset(of: s.joined()) ? (s, small.last!) : (r, all.last!)      // shorter names rather than one of the two
    }
    /// Whether somebody who asks is not in these rows.
    static func asks(behind rows: [[Int]], _ f: WatchLaneFace) -> Bool { let on = Set(rows.joined()); return f.chips.indices.contains { !on.contains($0) && f.chips[$0].then == .asks } }
    @MainActor static func figure(_ r: WatchRow, _ m: WatchRules.Moment) -> String? { m == .ended ? r.agent.own.map { Figures.tokens($0.tokens) } : nil }
    @MainActor static func width(_ r: WatchRow, _ m: WatchRules.Moment, at t: WatchLive.Time?, isSmall: Bool) -> Double { width(WatchChipFace(id: r.id, name: r.name, brands: r.brands, isChild: r.parent != nil, then: m, own: figure(r, m)), hasRate: t != nil, most: least(isSmall), least: least(isSmall)) }
    @MainActor static func width(_ f: WatchChipFace, hasRate: Bool, most: CGFloat, least: CGFloat) -> Double {
        let mark: CGFloat = f.then == .ended || f.then == .asks ? 15 : 0, own = f.own.map { ceil(ChartType.width($0)) + 6 } ?? (f.then == .works && hasRate ? WatchLive.room + 5 : 0)
        return front(f, most: most, least: least) + Double(mark + own)
    }
    /// As far as its name, with both ends. That is the same at every moment.
    @MainActor private static func front(_ f: WatchChipFace, most: CGFloat, least: CGFloat) -> Double {
        let name: CGFloat = f.isNamed ? min(most, ceil(ChartType.width(f.name)) + 2) : least, child: CGFloat = f.isChild ? 13 : 0
        return Double(child + 16 + 5 + name + 16)
    }
    /// The widest that stands after a name: the rate of one at work, or the sign and the tokens of one that has ended.
    @MainActor private static var tail: Double { let own: CGFloat = ceil(ChartType.width(Figures.tokens(888_000_000))) + 6; return Double(max(WatchLive.room + 5, 15 + own)) }
    /// What it uses at the moment that is shown.
    private var live: String? { state.lane.rows.first { $0.id == face.id }.flatMap { WatchLive.figure($0, face.then, at: WatchLive.time(state.lane, board)) } }
    var body: some View {
        let f = face, isPicked = board.picked == f.id, isOver = f.then == .ended, asks = f.then == .asks; let _ = board.hear()
        Button { board.pick(f.id) } label: {
            HStack(spacing: 5) {
                if f.isChild { Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelLook.quiet).frame(width: 8) }
                ChatIcon(brands: f.brands, size: 16).frame(width: 16)
                Text(f.name).font(ChartType.small.weight(isOver ? .regular : .medium)).lineLimit(1).truncationMode(f.isAlike ? .middle : .tail).frame(minWidth: f.isNamed ? nil : least, maxWidth: f.isNamed ? most : least, alignment: .leading).fixedSize()
                if isOver { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(WatchInk.sea).frame(width: 10) }
                if asks { Image(systemName: "questionmark.circle.fill").font(.system(size: 11)).foregroundStyle(WatchInk.ask).frame(width: 10) }
                if let own = f.own { Text(own).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize() }
                // The place stays while it uses nothing, so the chips after it do not move.
                if f.then == .works, hasRate { WatchInkWell(board: board, look: .init(size: 12, weight: .medium, tint: .sea, isTrailing: true)) { live ?? "" }.frame(width: WatchLive.room, height: 15).accessibilityHidden(true) }
            }
            .padding(.horizontal, 8).frame(height: 22)
            .background { Capsule().fill(asks ? WatchInk.ask.opacity(0.14) : .primary.opacity(isPicked ? 0.1 : isUnder ? 0.08 : isOver ? 0 : 0.05)) }
            .overlay { Capsule().strokeBorder(isPicked ? WatchInk.sea : asks ? WatchInk.ask.opacity(0.7) : f.isKin ? WatchInk.sea.opacity(0.5) : .primary.opacity(isOver ? 0.14 : 0), lineWidth: isPicked ? 1.5 : 1) }
            .opacity(f.then == .before ? 0.4 : 1).contentShape(.capsule)
        }
        .buttonStyle(.plain).onHover { isUnder = $0 }
        // Once, when the question comes. After that the colour alone says it.
        .keyframeAnimator(initialValue: 0.0, trigger: isStill ? nil : f.asked) { v, k in
            v.background { Capsule().strokeBorder(WatchInk.ask, lineWidth: 2).scaleEffect(x: 1 + 0.14 * k, y: 1 + 0.7 * k).opacity(k == 0 ? 0 : 1 - k) }
        } keyframes: { _ in LinearKeyframe(0.001, duration: 0.01); CubicKeyframe(1.0, duration: 0.8); LinearKeyframe(0, duration: 0.01) }
        .help(PanelWords.join([f.name, f.project, f.state, live]))          // asked for anew as the pointer comes
        .accessibilityLabel(PanelWords.join([f.name, f.isChild ? say("Count.subagents", 1) : nil, f.state, live])).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// All agents of one Mac, each under the one that started it.
private struct WatchAll: View {
    let board: WatchBoard, state: WatchLaneState, title: String, close: () -> Void
    var body: some View {
        // It is open for a moment only, and new at every step while it is.
        let _ = board.beat, l = state.lane, rows = WatchRules.kept(l.rows, since: board.span.start), at = WatchLive.time(l, board)
        let ids = Dictionary(rows.map { ($0.id, $0) }) { a, _ in a }
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).lineLimit(1)
            ScrollView { VStack(spacing: 0) { ForEach(rows) { r in line(r, l.part, at, depth: depth(r, ids)) } } }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 380)
        }
        .padding(14).frame(width: 440).monospacedDigit()
    }
    private func depth(_ r: WatchRow, _ all: [String: WatchRow]) -> Int { var n = 0, p = r.parent; while let q = p, let a = all[q], n < 3 { n += 1; p = a.parent }; return n }
    private func line(_ r: WatchRow, _ part: WatchPart?, _ at: WatchLive.Time?, depth: Int) -> some View {
        let then = WatchRules.moment(r, part, at: board.cursor)
        return Button { if board.picked != r.id { board.pick(r.id) }; close() } label: {
            HStack(spacing: 7) {
                ChatIcon(brands: r.brands, size: 16)
                Text(r.name).lineLimit(1)
                Spacer(minLength: 8)
                if let f = WatchLive.figure(r, then, at: at) { Text(f).font(ChartType.small.weight(.medium)).foregroundStyle(WatchInk.sea).fixedSize() }
                Text(WatchWords.state(r.agent, then)).font(ChartType.small).foregroundStyle(then == .asks ? AnyShapeStyle(WatchInk.ask) : AnyShapeStyle(PanelLook.quiet)).lineLimit(1)
                Text(board.isBack && then != .ended ? WatchWords.none : WatchWords.tokens(r.agent.own)).font(ChartType.small).frame(width: 52, alignment: .trailing)
                Text(board.isBack && then != .ended ? WatchWords.none : WatchWords.money(r.agent.own)).font(ChartType.small).foregroundStyle(PanelLook.quiet).frame(width: 56, alignment: .trailing)
            }
            .padding(.leading, CGFloat(depth) * 16).frame(height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).help(PanelWords.join([r.name, r.agent.project.map { Text.safe($0, max: 60) }, board.account(r), r.agent.model.map { Text.safe($0, max: 48) }]))
    }
}

/// The agent that was picked, or the first at work: what it used alone, what with those it started, and the way to its chat.
struct WatchDetail: View {
    let store: DashStore, board: WatchBoard; var isSmall = false
    @State private var isOpen = false
    var body: some View {
        if let r = board.detail {
            let _ = board.hear()
            VStack(alignment: .leading, spacing: 9) {
                // From one that another agent started, the way back to that one.
                if let p = r.parent { SmallLink(p.name) { board.pick(p.id) }.lineLimit(1) }
                HStack(spacing: 8) {
                    ChatIcon(brands: r.brands, size: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.name).font(.system(size: 14, weight: .semibold)).lineLimit(isSmall ? 2 : 1).truncationMode(.tail).help(r.name)
                        Text(PanelWords.join([r.project, r.account, r.model, r.macTitle])).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).help(PanelWords.join([r.project, r.account, r.modelID, r.macTitle]))
                    }
                    if !isSmall { Spacer(minLength: 8); state(r) }
                }
                // Under the name in a small window, which then has the whole width.
                if isSmall { HStack(spacing: 8) { state(r); Spacer(minLength: 0) } }
                HStack(alignment: .top, spacing: 26) {
                    figure(WatchWords.own, r.row, isRated: r.isRated) { $0.own }
                    if r.hasBranch { figure(WatchWords.branch, r.row, isRated: false) { $0.branch } }
                    if !r.kids.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(r.kids) { k in
                                Button { board.pick(k.id) } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelLook.quiet)
                                        Text(k.name).lineLimit(1); Spacer(minLength: 6)
                                        if k.isOver { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(WatchInk.sea) }
                                        WatchSaid(board, .init(size: 12, tint: .quiet, isTrailing: true)) { WatchWords.tokens(board.row(k.id)?.agent.own) }.fixedSize().frame(minWidth: 32, alignment: .trailing)
                                        WatchSaid(board, .init(size: 12, tint: .quiet, isTrailing: true)) { WatchWords.money(board.row(k.id)?.agent.own) }.fixedSize().frame(minWidth: 38, alignment: .trailing)
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain).accessibilityLabel(PanelWords.join([k.name, WatchWords.tokens(board.row(k.id)?.agent.own), WatchWords.money(board.row(k.id)?.agent.own)]))
                            }
                            // The others are in the list of their Mac.
                            if r.more > 0, let l = board.lanes.first(where: { $0.id == r.mac }) {
                                SmallLink("+" + Figures.number(r.more)) { isOpen = true }.accessibilityLabel(say("Count.subagents", r.more))
                                    .popover(isPresented: $isOpen, arrowEdge: .bottom) { WatchAll(board: board, state: l, title: l.face.title) { isOpen = false } }
                            }
                        }
                        .font(ChartType.small).frame(maxWidth: 320).layoutPriority(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .accessibilityElement(children: .contain).accessibilityLabel(WatchWords.agent)
        } else {
            Text(emptyDetail).font(ChartType.small).foregroundStyle(PanelLook.quiet)
        }
    }
    private var emptyDetail: String {
        guard board.isOn else { return DashWords.noAgents }
        if board.lanes.contains(where: { $0.face.reach == .recovering }) { return WatchWords.awaitingSample }
        if board.lanes.contains(where: { $0.face.reach == .waiting }) { return WatchWords.waiting }
        return board.lanes.allSatisfy { $0.face.isLive } ? DashWords.noAgents : DashWords.unknown
    }
    @ViewBuilder private func state(_ r: WatchDetailFace) -> some View {
        Text(r.state).font(ChartType.small.weight(.medium)).foregroundStyle(r.asks ? AnyShapeStyle(WatchInk.ask) : AnyShapeStyle(PanelLook.quiet)).lineLimit(1).fixedSize()
        if let c = r.chat { Button(DashWords.openChat) { store.showChat(r.mac + "/" + c) }.controlSize(.small).fixedSize() }
    }
    private func rate(_ id: String) -> String? { board.row(id).flatMap { r in board.lanes.first { $0.id == r.mac }.flatMap { WatchLive.now(r, $0.lane, board) } } }
    private func figure(_ name: String, _ id: String, isRated: Bool, _ use: @escaping (WatchAgent) -> WatchUse?) -> some View {
        let now = board.row(id).flatMap { use($0.agent) }
        return VStack(alignment: .leading, spacing: 1) {
            Text(name).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                WatchSaid(board, .init(size: 20, weight: .semibold)) { WatchWords.tokens(board.row(id).flatMap { use($0.agent) }) }
                if isRated { WatchSaid(board, .init(size: 12, weight: .medium, tint: .sea)) { rate(id) ?? "" }.help(WatchWords.rate) }
            }
            WatchSaid(board, .init(size: 12, tint: .quiet)) { WatchWords.money(board.row(id).flatMap { use($0.agent) }) }.help(DashWords.cost)
        }
        .fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(PanelWords.join([DashWords.tokens + " " + WatchWords.tokens(now), isRated ? rate(id) : nil, DashWords.cost + " " + WatchWords.money(now)]))
    }
}

/// One limit of an account in words. The percent and what was used between two readings are the provider's; when it is full is an estimate, and says so.
struct WatchLimit: Equatable {
    /// The limit's name, where the account does not have the one that was chosen.
    var other: String?, said: String, burn: String?, full: String?, resets: String?, read: String?
    /// A reading older than this says nothing about now.
    static let fresh = 1200.0
    @MainActor init(_ a: PanelPicture.Account, _ m: PanelPicture.Meter, chosen id: String, burn b: LimitBurn?, isLeft: Bool, now: Date) {
        other = m.id == id ? nil : m.name; said = OverviewLimits.words(m.current, isLeft: isLeft); resets = m.resets
        read = m.lastRead ?? (a.isOld ? a.readAt : nil) ?? m.allowance?.readAt.map { PanelWords.lastRead(PanelWords.when($0, now: now)) }
        guard let used = m.current, used < 100, m.lastRead == nil, let b, b.points >= 0.5, b.minutes >= 1, b.to <= now.addingTimeInterval(60), now.timeIntervalSince(b.to) <= Self.fresh else { return }
        burn = WatchWords.burn(b.points, b.minutes)
        guard let from = b.fullEarliest, from > now, from < m.to ?? .distantPast else { return }
        full = WatchWords.full(PanelWords.when(from, now: now), b.fullLatest.map { PanelWords.when($0, now: now) })
    }
    /// All of it, for the help and for VoiceOver.
    @MainActor var all: String { PanelWords.join([other, said, burn, full, resets, read]) }
    /// A line in its parts, as only the estimate is in the colour of one.
    struct Line: Hashable { var reading: String?, estimate: String? }
    /// What stands beside the percent where a row has two lines: the first of these that fits. The estimate is the last to go.
    @MainActor var short: [Line] {
        let all: [Line] = if let full { [Line(reading: burn, estimate: full), Line(estimate: full)] }
            else if let burn { [Line(reading: PanelWords.join([burn, resets])), Line(reading: burn)] }
            else { [Line(reading: PanelWords.join([resets, read])), Line(reading: resets ?? read)] }
        return all.reduce(into: []) { if $1.estimate != nil || $1.reading?.isEmpty == false, !$0.contains($1) { $0.append($1) } }
    }
}

/// The limits of the accounts, each with the time it was read. They are no task and stand apart from them.
struct WatchLimits: View {
    let store: DashStore, board: WatchBoard, most: Int
    var body: some View {
        let id = board.layout.isWeek ? "week" : "5h", rows = OverviewLimits.ordered(board.accounts.filter { !$0.meters.isEmpty })
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(DashWords.limits).font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if rows.count > most { SmallLink(PanelWords.showAll(rows.count, PanelWords.allAccounts)) { store.go(.limits) }.lineLimit(1) }
                if let five = name("5h"), let week = name("week") {
                    Picker(DashWords.limits, selection: Binding { board.layout.isWeek } set: { board.layout.isWeek = $0 }) { Text(five).tag(false); Text(week).tag(true) }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                }
            }
            if rows.isEmpty { Text(PanelWords.statusUnknown).font(ChartType.small).foregroundStyle(PanelLook.quiet) }
            ForEach(rows.prefix(most)) { a in let m = a.meters.first { $0.id == id } ?? a.meters.first!; line(a, m, WatchLimit(a, m, chosen: id, burn: board.burns[Self.key(a.id, m.id)], isLeft: board.isLeft, now: store.clock())) }
        }
    }
    nonisolated static func key(_ account: String, _ window: String) -> String { account + "/" + window }
    /// What was used between the last readings of each limit, as far as it says something about now. An estimate whose time has come says nothing any more.
    /// `kept`: the last paces of each account. An answer from while the window was covered has none.
    static func burns(_ f: FleetSnapshot?, kept: [String: (at: Date, paces: [LimitPace])] = [:], now: Date) -> [String: LimitBurn] {
        var out: [String: LimitBurn] = [:]
        for a in f?.accounts ?? [] where a.limits.state == .live {
            for p in a.paces ?? kept[a.id]?.paces ?? [] {
                // Less used than at its last reading, or a period that began after it: that was the period before.
                guard var b = p.burn, now.timeIntervalSince(b.to) <= WatchLimit.fresh, let w = a.limits.value?.first(where: { $0.id == p.windowID }), let used = w.usedPercent, b.readings.last!.used <= used + 1.5 else { continue }
                if let r = w.resetsAt, let d = w.durationSeconds, b.to < r.addingTimeInterval(-d) { continue }
                if let t = b.fullEarliest, t <= now { b.fullEarliest = nil; b.fullLatest = nil }
                out[key(a.id, p.windowID)] = b
            }
        }
        return out
    }
    private func name(_ id: String) -> String? { board.accounts.lazy.flatMap(\.meters).first { $0.id == id }?.name }
    private func line(_ a: PanelPicture.Account, _ m: PanelPicture.Meter, _ w: WatchLimit) -> some View {
        let isTall = most > WatchRoom.few
        return Button { store.show(account: a.id, meter: m.id) } label: {
            HStack(spacing: 8) {
                ProviderIcon(provider: a.provider, size: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(a.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        if let o = w.other { Text(o).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize() }
                        Spacer(minLength: 6)
                        if isTall { if let b = w.burn { Text(b).font(ChartType.axis).foregroundStyle(PanelLook.quiet).lineLimit(1) } }
                        else if !w.short.isEmpty { ViewThatFits(in: .horizontal) {
                            ForEach(w.short, id: \.self) { s in
                                HStack(spacing: 8) {
                                    if let r = s.reading { Text(r).foregroundStyle(PanelLook.quiet).lineLimit(1) }
                                    if let f = s.estimate { Text(f).foregroundStyle(WatchInk.ask).lineLimit(1) }
                                }
                            }
                        }.font(ChartType.axis) }
                        Text(w.said).font(ChartType.small.weight(.medium)).lineLimit(1).fixedSize()
                    }
                    LimitBar(used: m.current.map { $0 / 100 }, colour: WatchInk.limit(m.hue), even: m.elapsed.map { $0 / 100 }, isLeft: board.isLeft)
                    if isTall {
                        HStack(spacing: 6) {
                            if let f = w.full { Text(f).foregroundStyle(WatchInk.ask).lineLimit(1) } else { Text(w.resets ?? "").lineLimit(1) }
                            Spacer(minLength: 6)
                            if let read = w.read { Text(read).lineLimit(1).layoutPriority(1) }
                        }
                        .font(ChartType.axis).foregroundStyle(PanelLook.quiet)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(PanelWords.join([a.name, w.all])).accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([a.name, m.title, w.all])).accessibilityAddTraits(.isButton)
    }
}
