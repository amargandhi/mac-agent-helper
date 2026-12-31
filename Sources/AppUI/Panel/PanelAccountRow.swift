import SwiftUI
import HelperCore

/// One account. By account: its name, how much is gone, which limit that is and when it starts again, and the Macs it is on. Under a Mac: the same icon, name, limit and figure, and nothing twice.
/// Clicking opens it in place. The compact row and the card's sections follow CodexBar's account menu (MIT, see ThirdPartyNotices.md).
struct PanelAccountRow: View {
    let store: PanelStore, account: PanelPicture.Account
    var mac: String? = nil
    let showsGraphs: Bool
    /// False while the graph above the list has a bar for each account already.
    var hasBar = true
    @Environment(\.panelSizes) private var sizes
    /// Only the row under the pointer looks up when it was checked, so no other is drawn for it.
    @State private var isUnder = false
    private var place: PanelStop { mac.map { .signedIn(mac: $0, account: account.id) } ?? .account(account.id) }
    /// What the owner chose for every row. Nothing chosen: what fits where the row is.
    private var details: [CataloguePanel.Detail]? { store.framePart.layout.details }
    private var bar: Bool { details?.contains(.bar) ?? (mac == nil && hasBar) }
    private var time: Bool { details?.contains(.reset) ?? (mac == nil || isStopped) }
    private var plan: Bool { !account.product.isEmpty && details?.contains(.plan) ?? (mac != nil || !sizes.isCompact) }
    private var places: Bool { details?.contains(.mac) ?? (mac == nil && !sizes.isCompact) }
    private var isOpen: Bool { store.isOpen(account: account.id, under: mac) }
    private var limit: PanelPicture.Meter? { account.shown }
    /// The head of the list has said which limit the figures are of, so no row says it again but one that has to show another.
    private var isHeaded: Bool { store.framePart.list != .first && !account.isOther }
    /// Another limit that counts more than the one in the bar: the one that has stopped the account, or is about to.
    var pressing: PanelPicture.Meter? { account.isOld || limit?.used == nil ? nil : stop.map { $0.id == limit?.id ? nil : $0 } ?? account.pressing }
    private var stop: PanelPicture.Meter? { account.isOld || store.framePart.down ? nil : account.stop }
    /// The reset of its limit was due and no reading has come since. The old figure is gone, and this stands where the next reset would.
    private var due: String? { stop == nil ? limit?.due : nil }
    /// How old the figure of the row is, where that matters: its limit was left out of the last answer, or the account has been used since the reading.
    private var aged: String? { account.isOld || isStopped || due != nil || limit?.used == nil ? nil : limit?.lastRead ?? account.readAt }
    /// That age as the closed row shows it. Under a Mac one line has no room for it beside a second limit, so there it stands in the line under the name.
    var told: String? { below == nil ? aged : nil }
    var below: String? { mac != nil && pressing != nil ? aged : nil }
    /// One word for a limit, which is all a row has room for. Two limits that share it have their whole names in the open account.
    func word(_ m: PanelPicture.Meter) -> String {
        guard m.short == m.title, let one = LimitWindow.only(m.id), !one.isEmpty, one.allSatisfy(\.isLetter) else { return m.short }
        return one.prefix(1).uppercased() + one.dropFirst()
    }
    /// The account's own shade of its maker's colour, the same in every graph.
    private var ink: Color { (account.meters.first?.hue ?? Hue.of(account.provider)).solid }
    /// Under a Mac the product stands behind the name, as far as there is room, and else under it.
    private var fits: Bool {
        guard below == nil else { return false }
        let named = isHeaded ? "" : (limit.map(word) ?? "") + "  "
        var end = ""
        if isStopped { let until = (stop ?? limit)?.until ?? ""; end = PanelWords.usedUp + "   " + (account.isOld ? account.readAt ?? "" : until) }
        else if let due { end = named + due }
        else if limit?.used == nil { end = account.note ?? "" }
        else { end = (told.map { $0 + "   " } ?? "") + named; end += limit?.figure ?? "" }
        if !isStopped, let p = pressing { end += word(p) + " " + p.figure + "  " }
        let iconRoom: CGFloat = isStopped && !account.isOld && (stop ?? limit)?.until != nil ? 14 : 0
        let pencilRoom: CGFloat = OpenAccount.isAccount(account.id) && account.name.count + account.product.count + 2 >= 18 ? 16 : 0
        return ChartType.width(account.name) * 13 / 12 + ChartType.width(account.product + end) * 1.03 + 26 + iconRoom + pencilRoom < store.width - 109
    }
    var body: some View { VStack(alignment: .leading, spacing: 0) { if mac != nil { air }; card; air } }
    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelListRow(store: store, stop: place, name: account.name, spoken: spoken, renames: OpenAccount.isAccount(account.id) ? ("account", account.id) : nil, font: mac == nil ? PanelLook.rowName : PanelLook.innerName, tag: mac != nil && plan && fits ? account.product : nil, lines: mac == nil ? 2 : 1, opens: .init(isOpen: isOpen, isMarked: mac == nil), hasLinks: account.app != nil, leads: account.app == nil ? nil : account.note.map { ($0, .inApp(account.id, mac: mac)) }) {
                ProviderIcon(provider: account.provider, size: mac == nil ? 22 : PanelLook.smallIcon).away(isAway).opacity(isStopped ? 0.55 : 1)
            } under: { if mac == nil || bar || places { second } else if plan || below != nil, !fits { Text(under).monospacedDigit().lineLimit(1).transition(.second) } } end: { end }
                .padding(.leading, mac == nil ? 0 : 30)
                .accessibilityValue(isOpen ? PanelWords.expanded : PanelWords.collapsed).help(isUnder ? [help, PanelFacts.checked(account.id, store.model, now: Date())].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n") : help)
            Unfolds(isOpen: isOpen, ahead: store.ahead(place)) {
                PanelAccountCard(store: store, account: account, under: mac, ink: ink, said: due != nil || bar && time && limit?.used != nil && (isUsedUp || !isStopped) ? limit?.id : nil, named: limit?.used == nil || isStopped ? nil : limit?.id, isAged: aged != nil, history: showsGraphs ? store.accountHistory(of: account.id) : nil).padding(.leading, PanelLook.pad + (mac == nil ? 34 : 64)).padding(.trailing, PanelLook.pad + PanelLook.markRoom).padding(.top, 6).padding(.bottom, 12)
            }
        }
        .background(OpenGround(isOpen: isOpen))
        .geometryGroup()      // its words and its bar are one piece, also while frames are dropped
        .opensAccount(account.id, store, under: mac)
        .onHover { isUnder = $0; if $0 { store.rests(on: place) } else { store.leaves(place) } }
        .transaction { if store.isArriving { $0.animation = nil; $0.disablesAnimations = true } }      // what changed while nobody looked is simply there
    }
    /// The air round the open card. It opens with it, by the same number: as padding it would be there at once and the panel's edge would run ahead by that much.
    private var air: some View { UnfoldingAir(open: isOpen ? 1 : 0).transaction { if Motion.isStill { $0.animation = nil } } }
    private var isAway: Bool { account.isOld || store.framePart.down }
    private var isLeft: Bool { store.framePart.layout.left }
    /// What the picture shows, in words: the limit and what is on its way, the pace, and what the fine line is.
    private var help: String {
        // Under a Mac a long name has one line, and the whole of it is here.
        let whole = mac != nil && account.name.count >= 18 ? account.name : nil
        guard let m = limit, m.used != nil else { return [whole, due.map { PanelWords.join([limit?.title, $0]) }, account.foot].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n") }
        return [whole, PanelWords.join([m.title, m.words]), m.pace, pressing.map { PanelWords.join([$0.title, $0.words]) }, bar && m.isPaced ? PanelWords.evenMark : nil].compactMap(\.self).joined(separator: "\n")
    }
    private var isUsedUp: Bool { (limit?.used ?? 0) >= 100 }
    /// Nothing can be done with it until a limit starts again, whichever that is.
    private var isStopped: Bool { isUsedUp || stop != nil }
    @ViewBuilder private var end: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // Under a Mac the limit is only named, until it is all used: then what counts is when it starts again.
            if mac == nil ? sizes.isCompact : due != nil || time && (isStopped || limit?.used != nil) { reset }
            else if mac != nil {
                if let told { Text(told).font(PanelLook.second).monospacedDigit().foregroundStyle(PanelLook.quiet) }
                if let p = pressing { press(p) } else if !isHeaded, let m = limit, m.used != nil { Text(word(m)).font(PanelLook.second).foregroundStyle(PanelLook.quiet) }
            }
            // The last bit counts up to its words: it was there to be used. What counts now is when it starts again.
            if due != nil { EmptyView() }      // said already, here or in the second line
            else if let m = limit, let u = m.used, !isStopped || isUsedUp { SeenFigure(store: store, account: account.id, mac: mac, meter: m, used: u, words: isStopped ? PanelWords.usedUp : m.figure, colour: ink, isLeft: isLeft, hasStrokes: !bar).away(isAway, to: 0.6) }
            else if isStopped { Text(PanelWords.usedUp).font(.system(size: 13)).away(isAway, to: 0.6) }
            else if mac != nil || sizes.isCompact, account.note != nil { note }
            else if account.note == nil { Text(verbatim: "\u{2013}").font(.system(size: 13)).foregroundStyle(PanelLook.quiet) }      // nobody has a figure, and nothing under it says so
        }
        .fixedSize()
    }
    /// In place of a figure: why there is none, or the way to the app that has it.
    @ViewBuilder private var note: some View {
        if let n = account.note { if account.app != nil { PanelInApp(store: store, stop: .inApp(account.id, mac: mac), text: n) } else { Text(n).font(PanelLook.second).foregroundStyle(PanelLook.quiet).allowsHitTesting(false) } }
    }
    /// Under a Mac: the product when there was no room for it behind the name, and the age of the figure when there was none beside it.
    private var under: String { PanelWords.join([plan && !fits ? account.product : nil, below]) }
    private var isRenaming: Bool { Renaming.shared.open == PanelStore.nameKey(place) }
    /// The bar is as long as the words, so all of them compare at a glance.
    private var second: some View {
        VStack(alignment: .leading, spacing: 5) {
            if bar, let m = limit, let u = m.used { SeenBar(store: store, account: account.id, meter: m, used: u, colour: ink, isLeft: isLeft).away(isAway, to: 0.45).padding(.top, isRenaming ? 5 : 2) }
            if mac == nil ? !sizes.isCompact || plan || places : places || plan && !fits || below != nil {
                ViewThatFits(in: .horizontal) {
                    // The plan stays, because it means the same in every row and tells two of one name apart. The Macs give way: their names down to one, then all but their pictures.
                    ForEach(MacMarks.steps(account.marks), id: \.self) { about($0.most, $0.names) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func about(_ macs: Int, _ names: MacMarks.Names = .whole) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) { if mac != nil, !under.isEmpty { Text(under).truncationMode(.tail) } else if mac == nil, plan { Text(account.product).truncationMode(.tail) }; if places, !account.marks.isEmpty, macs > 0 { MacMarks(marks: account.marks, most: macs, names: names) } }.layoutPriority(1).allowsHitTesting(false)
            Spacer(minLength: 8); if mac == nil, !sizes.isCompact { reset }
        }
        .lineLimit(1)
    }
    /// Which limit the figure is of, a small round arrow and the time. An old reading says instead when it was taken.
    private var reset: some View {
        HStack(spacing: 5) {
            if let s = stop {      // the time it can be used again is what counts now. Which limit that is, only where the list is about another
                if s.id != limit?.id || !isHeaded, mac == nil { Text(word(s)) }
                if time, let r = s.until { ResetTime(r).fontWeight(.medium).foregroundStyle(Color.primary) }
            } else if let due { if !isHeaded, let m = limit { Text(word(m)) }; Text(due) }
            else if let p = pressing { age; press(p); if time, !gives, let r = p.until { ResetTime(r) } }
            else if let m = limit, m.used != nil {
                age
                if !isHeaded, mac == nil || !isUsedUp { Text(word(m)) }      // not where the list is headed by it, and under a Mac there is room for the name or for this
                if account.isOld { if let r = account.readAt { Text(r) } } else if time, !gives, let r = m.until { ResetTime(r).fontWeight(isUsedUp ? .medium : nil).foregroundStyle(isUsedUp ? Color.primary : PanelLook.quiet).modifier(SeenReset(store: store, account: account.id, meter: m.id)) }
            } else if account.note != nil { if !sizes.isCompact { note } }
            else if !isHeaded { if time, let r = account.reset { ResetTime(r) } else if let r = account.readAt { Text(r) } }
        }
        .font(PanelLook.second).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize()
    }
    @ViewBuilder private var age: some View { if let told { Text(told).padding(.trailing, 3) } }
    /// One line has no room for both, so there the time of the reset gives way to the age of the figure. So it does beside a second limit, which would cut the name of the plan.
    private var gives: Bool { told != nil && (sizes.isCompact || pressing != nil) }
    /// The other limit that comes first: "5-hour 92%".
    private func press(_ p: PanelPicture.Meter) -> some View { Text(word(p) + " " + p.figure).font(PanelLook.second).monospacedDigit().foregroundStyle(PanelLook.quiet) }
    /// Under a Mac it ends with that Mac, because the same account can stand under another as well.
    var spoken: String {
        let hasFigure = limit?.current != nil, until = store.framePart.list != .first ? limit?.until : account.reset
        let when = due ?? (time ? until.map(PanelWords.resets) : nil) ?? (aged == nil ? account.readAt : nil)
        let on = places ? PanelWords.list(account.marks.map(\.name)) : mac.flatMap { m in account.marks.first { $0.id == m }?.name ?? store.groups.all.first { $0.id == m }?.mac.title }
        return PanelWords.join([account.provider.title, account.name, hasFigure || due != nil ? limit?.title : nil, hasFigure ? limit?.said : nil, aged, when, pressing.map { PanelWords.join([$0.title, $0.said]) }, plan ? account.product : nil, on])
    }
}
/// The lower edge of what is moving. It is soft at once, whatever animation the change came with, because a fade would come after the lines it is for. It hardens slowly.
struct SoftEdge: View {
    let isSoft: Bool, height: CGFloat
    var body: some View { LinearGradient(colors: [.black, isSoft ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: height).transaction(value: isSoft) { if isSoft { $0.animation = nil; $0.disablesAnimations = true } } }
}
/// A place that opens under a row. How far it is open is one number, and its height is that share of what it holds. So all that stands under it, the footer and the panel's edge go by the same number in every frame: no strip opens between them and nothing runs ahead.
/// What it holds is there whole from the first frame and only uncovered. Nothing in it waits for a clock of its own, which a full Mac would let run late.
struct Unfolds<Content: View>: View {
    let isOpen: Bool; var soft: CGFloat = 24, ahead: Ahead?
    @ViewBuilder let content: () -> Content
    /// What was in it stays until the edge has closed over it.
    @State private var isThere = false
    /// Counts the closings. What is made ahead after one is new: nothing that was kept or played in the last one is in it.
    @State private var turn = 0
    var body: some View {
        Unfolding(open: isOpen ? 1 : 0, soft: soft) {
            if isOpen || isThere || ahead?.isOn == true { content().id(turn).environment(\.isBuiltAhead, !isOpen).opacity(isOpen ? 1 : 0).animation(isOpen || Motion.isStill ? nil : .easeOut(duration: 0.14), value: isOpen).allowsHitTesting(isOpen).accessibilityHidden(!isOpen).transition(.identity) }
        }
        .transaction { if Motion.isStill { $0.animation = nil } }
        .task(id: isOpen) { if isOpen { isThere = true; ahead?.set(false) } else if isThere { try? await Task.sleep(for: .milliseconds(700)); if !Task.isCancelled { isThere = false; turn += 1 } } }
    }
}
/// What a row would open is made while the pointer rests on it, or the keys stand on it. Made with the click it held the first frames of the movement.
/// Each row hears only of its own. `PanelStore.rests` says which one, and never has two.
@MainActor @Observable final class Ahead {
    private(set) var isOn = false
    /// Shorter than a hand needs to press, longer than a pointer needs to pass. `stays`: how long the keys keep one without being used.
    static let rest = 0.07, stays = 2.0
    func set(_ on: Bool) { if isOn != on { isOn = on } }
}
private struct Unfolding<Content: View>: View, @MainActor Animatable {
    var open: Double; let soft: CGFloat
    @ViewBuilder let content: Content
    var animatableData: Double { get { open } set { open = newValue } }
    var body: some View {
        // Its lower edge is soft on the way, so no letter is sliced, and hard when it is there.
        let at = min(1, max(0, open)), way = min(1, (1 - at) * 12)
        UnfoldLayout(open: at) { content }
            .mask {
                // Most places in the panel are shut or wide open, and there are several in each row. Those have nothing to be soft about.
                if at >= 1 { Rectangle() } else if at > 0 { VStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, .black.opacity(1 - way)], startPoint: .top, endPoint: .bottom).frame(height: soft) } }
            }.clipped()
    }
}
/// Nothing but room, which opens by the same number as the place it stands round.
private struct UnfoldingAir: View, @MainActor Animatable {
    var open: Double
    var animatableData: Double { get { open } set { open = newValue } }
    var body: some View { Color.clear.frame(height: 6 * min(1, max(0, open))) }
}
struct UnfoldLayout: Layout {
    var open: Double
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let all = subviews.map { $0.sizeThatFits(.init(width: proposal.width, height: nil)) }, wide = all.map(\.width).max() ?? 0
        return .init(width: max(wide, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0), height: all.map(\.height).reduce(0, +) * CGFloat(open))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY; for v in subviews { let p = ProposedViewSize(width: b.width, height: nil); v.place(at: .init(x: b.minX, y: y), proposal: p); y += v.sizeThatFits(p).height }
    }
}
/// A small round arrow and when a limit starts again.
struct ResetTime: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { HStack(spacing: 3) { Image(systemName: Symbols.refresh).font(.system(size: 9, weight: .medium)); Text(text) } }
}
/// The ground of the account that is open: seen at once in light and in dark, with an edge of its own.
struct OpenGround: View {
    let isOpen: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let isDark = scheme == .dark, shape = RoundedRectangle(cornerRadius: PanelLook.corner, style: .continuous)
        shape.fill(Color.primary.opacity(isDark ? 0.1 : 0.07)).overlay { shape.strokeBorder(Color.primary.opacity(isDark ? 0.12 : 0.08), lineWidth: 1) }.opacity(isOpen ? 1 : 0)
    }
}
/// The Macs of an account: a small sign and the short name of each, and how many more there are. A sign alone would not say which Mac it is.
struct MacMarks: View {
    /// `part`: the one that is left may end early. `none`: only the pictures.
    enum Names { case whole, part, none }
    let marks: [PanelPicture.Mark]; var most = Int.max, names = Names.whole, isPhoto = false
    var body: some View {
        let some = marks.prefix(max(1, most))
        HStack(spacing: 8) {
            ForEach(some) { m in HStack(spacing: 3) {
                MacPicture(code: m.code, symbol: m.symbol, size: isPhoto ? 18 : 15, isPhoto: isPhoto)
                switch names { case .whole: Text(m.name).fixedSize(); case .part: Text(m.name).truncationMode(.tail).lineLimit(1).frame(minWidth: 0, idealWidth: min(58, ChartType.width(m.name)), maxWidth: ChartType.width(m.name), alignment: .leading); case .none: EmptyView() }
            } }
            if some.count < marks.count { Text(verbatim: "+" + Figures.number(marks.count - some.count)).monospacedDigit().fixedSize() }
        }
        .help(PanelWords.list(marks.map(\.name)))
        .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.list(marks.map(\.name)))
    }
    struct Step: Hashable { var most: Int, names: Names }
    /// For `ViewThatFits`, from everything down to nothing: all the names, down to one and how many more, that one cut at its end, then only the pictures.
    static func steps(_ marks: [PanelPicture.Mark]) -> [Step] {
        let down = Array((1...max(1, marks.count)).reversed()); return down.map { .init(most: $0, names: .whole) } + [.init(most: 1, names: .part)] + down.map { .init(most: $0, names: .none) } + [.init(most: 0, names: .none)]
    }
}
/// As many of them as there is room for.
struct FittingMarks: View {
    let marks: [PanelPicture.Mark]; var isPhoto = false
    var body: some View { ViewThatFits(in: .horizontal) { ForEach(MacMarks.steps(marks).dropLast(), id: \.self) { MacMarks(marks: marks, most: $0.most, names: $0.names, isPhoto: isPhoto) } }.lineLimit(1) }
}

/// The open account: its tightest limit as one line from start to reset, the others as bars, and what can be done with it.
struct PanelAccountCard: View {
    let store: PanelStore, account: PanelPicture.Account, under: String?, ink: Color
    /// The limit the row above has said in full, with its bar and its time. It is here again only as a line, which says more.
    var said: String?
    /// The limit the row above has named, so its graph does not say it again.
    var named: String?
    /// The row above has said when the limits were checked.
    var isAged = false
    let history: PanelStore.AccountHistory?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let drawn = history.flatMap { PanelLimit(history: $0, ink: ink, isLeft: store.framePart.layout.left, isNamed: named != nil && $0.meter.id == named) }
            if let drawn { drawn.id(drawn.meter.id) }
            if let reset = account.meters.compactMap(\.weeklyReset).max(by: { $0.observedAt < $1.observedAt }) {
                WeekResetLabel(reset: reset)
            }
            ForEach(account.meters.filter { $0.id != said && (drawn == nil || $0.id != history?.meter.id) }) { PanelMeter(meter: $0, ink: ink, isLeft: store.framePart.layout.left) }
            if !account.foot.isEmpty { Text(account.foot).fixedSize(horizontal: false, vertical: true) }
            VStack(alignment: .leading, spacing: 8) {
                if !isAged { CheckedLine(store: store, id: account.id) }
                if !account.address.isEmpty, account.address != account.name { Text(account.address).lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                PanelOpenButtons(store: store, account: account.id, under: under)
            }
        }
        .font(PanelLook.second).foregroundStyle(PanelLook.quiet)
    }
}
/// When the limits over it were last checked. A view of its own, so that a check draws this line and nothing round it. Where one of them was not in that check it is not there, and that limit says its own time.
private struct CheckedLine: View {
    let store: PanelStore, id: String
    var body: some View { if let t = PanelFacts.checked(id, store.model, now: Date()) { Text(t).monospacedDigit() } }
}
extension PanelStore.AccountHistory {
    /// Use the same provider readings as the large chart. An estimate after the
    /// snapshot can extend the line, but must never go into a saved replay.
    @MainActor var savePick: ReplaySaveButton.Pick? {
        guard let read = meter.allowance?.points.first else { return nil }
        let length = value.length, now = value.now, start = now.addingTimeInterval(-length)
        let points = series?.points ?? [], gaps = series?.gaps ?? []
        let turn = reset.flatMap { $0.readBefore < $0.observedAt && $0.observedAt > start && $0.observedAt <= now ? $0 : nil }
        guard turn != nil || points.contains(where: { $0.at >= start && $0.at < read.at && $0.value != nil }) else { return nil }
        return .init(.usage) {
            try UsageReplay.limit(points.filter { $0.at < read.at } + [read], gaps: gaps, reset: turn, length: length, now: now)
        }
    }
}

/// The tightest limit. Its words are the ones the row has; the line shows how it went and, as dots, where it is going.
private struct PanelLimit: View {
    let it: Allowance, meter: PanelPicture.Meter, ink: Color, isLeft: Bool, isNamed: Bool, line: AllowanceLine
    @State private var cursor = ChartCursor()
    @State private var saver = ReplaySaver()
    private let pick: ReplaySaveButton.Pick?
    /// `isNamed`: the row above has just said which limit it is.
    init?(history: PanelStore.AccountHistory, ink: Color, isLeft: Bool, isNamed: Bool) {
        let it = history.value, meter = history.meter
        guard let l = AllowanceLine(it), AllowanceLine.canReplay(l.points) else { return nil }      // too little to be a line: the bar says it all
        self.it = it; self.meter = meter; self.ink = ink; self.isLeft = isLeft; self.isNamed = isNamed
        line = l.menuHistory(it)
        pick = history.savePick
    }
    private func time(_ d: Date) -> String { it.kind == .fiveHour ? PanelWords.clock(d) : PanelWords.when(d, now: it.now) }
    private func percent(_ y: Double) -> String { PanelWords.percent((isLeft ? 1 - y : y) * 100) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The answer is what is on its way, when that is known, else how much is gone.
            LimitLine(id: "panel." + it.id, title: isAhead ? it.words : meter.said, caption: isNamed ? "" : isAhead ? meter.name + " " + meter.figure : meter.name, colour: ink, points: line.points, forecast: line.forecast, value: meter.figure, start: line.isEnough ? line.began : time(line.from), reset: line.isEnough ? line.ends : time(line.resets), spoken: PanelWords.join([it.finding.spoken, pace]),
                      height: 72, isLeft: isLeft, isQuiet: true, percent: percent, time: { time(line.date($0)) }, cursor: cursor, shortHistory: true,
                      save: pick.map { ReplaySaveButton(picks: [$0], saver: saver) })
                .foregroundStyle(Color.primary).help(pace ?? "")
            SavedGraphLine(saver: saver)
        }
    }
    private var isAhead: Bool { line.isEnough && [.early, .lost, .tooLate].contains(it.situation) }
    /// How fast it goes and what would still use it up: for whoever asks, not on the card.
    private var pace: String? { meter.pace }
}
struct PanelMeter: View {
    let meter: PanelPicture.Meter, ink: Color; var isLeft = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) { Text(meter.name).foregroundStyle(Color.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 8); if meter.used != nil { Text(meter.figure).foregroundStyle(meter.current == nil ? PanelLook.quiet : Color.primary).lineLimit(1).fixedSize() } }
            LimitBar(used: meter.used.map { $0 / 100 }, colour: ink, even: meter.elapsed.map { $0 / 100 }, isLeft: isLeft).opacity(meter.current == nil ? 0.45 : 1)
            HStack { Spacer(minLength: 0); if let r = meter.lastRead { Text(r) } else if let r = meter.until { ResetTime(r) } else if let r = meter.resets { Text(r) } }.foregroundStyle(PanelLook.quiet)
        }
        .font(PanelLook.second).monospacedDigit().help(meter.isPaced ? PanelWords.evenMark : "").accessibilityElement(children: .combine)
    }
}
