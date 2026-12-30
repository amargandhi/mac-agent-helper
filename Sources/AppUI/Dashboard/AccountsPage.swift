import SwiftUI
import HelperCore

/// Every account at the left with its limit as a line, the chosen one at the right in full. Built like Stocks: the small lines compare, the large one is read.
struct AccountsPage: View {
    let store: DashStore
    @State private var width: CGFloat = 0
    var body: some View {
        let p = store.accounts
        let down = if case .down = store.model.connection { true } else { false }
        let extra = AllowanceRow.rows(store.model.fleet, down: down, now: store.clock())
        if p.isEmpty, !extra.isEmpty {
            DashScroll {
                ProviderAllowances(rows: extra, left: p.isLeft)
                Button(DashWords.openAccounts) { store.openSettings("accounts") }
            }
        }
        else if p.isEmpty, p.phase == .reading { PageNote(title: PanelWords.checkingAccounts) }
        else if p.isEmpty, p.phase == .down { PageNote(title: PanelWords.helperDown) }
        else if p.isEmpty { PageNote(title: PanelWords.noAccounts, detail: PanelWords.signInFirst, button: DashWords.openAccounts, face: .noAccounts) { store.openSettings("accounts") } }
        else {
            DashScroll {
                VStack(alignment: .leading, spacing: 2) {
                    // Its place is kept while the recorded readings come.
                    Text(p.answer.isEmpty ? " " : p.answer).font(ChartType.figure).monospacedDigit().fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    if !p.under.isEmpty { Text(p.under).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit() }
                }
                .padding(.bottom, 4)
                if p.isGone { GoneNote() }
                ProviderAllowances(rows: extra, left: p.isLeft)
                // One account needs no list to be chosen from.
                if p.rows.count == 1 { AccountDetail(store: store, picture: p) }
                else {
                    let room = width - 2 * DashLook.edge
                    HStack(alignment: .top, spacing: 12) {
                        AccountList(store: store, picture: p).frame(width: min(460, max(300, room * 0.42)))
                        AccountDetail(store: store, picture: p)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}
struct AccountList: View {
    let store: DashStore, picture: AccountsPicture
    @State private var width: CGFloat = 0
    var body: some View {
        let p = picture
        VStack(alignment: .leading, spacing: 6) {
            // Said once for the whole column, so that a figure alone is never guessed at.
            HStack { Spacer(); Text(p.isLeft ? AccountsWords.weekLeft : AccountsWords.weekUsed) }.font(ChartType.small).foregroundStyle(PanelLook.quiet).padding(.horizontal, 8).accessibilityHidden(true)
            // One width for all, so that every line starts and ends at the same place.
            let isWide = width > 380, side = p.rows.flatMap { [$0.meter?.figure, isWide ? $0.outcome : nil].compactMap(\.self) }.map { (ChartType.width($0) * 1.12).rounded(.up) }.max() ?? 0
            ChosenRows(chosen: p.chosen?.id) { ForEach(p.rows) { AccountListRow(store: store, row: $0, isChosen: $0.id == p.chosen?.id, isWide: isWide, side: max(isWide ? 52 : 40, side), isLeft: p.isLeft) } }
        }
        .padding(8).background(Look.ground, in: .rect(cornerRadius: 12, style: .continuous)).overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.09)) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
/// Its name, its line, its figure, and under the figure what it comes to. A narrow list says that under the name, where its plan stands otherwise. The whole row chooses it, and its name can be changed where it stands.
private struct AccountListRow: View {
    let store: DashStore, row: AccountsPicture.Row, isChosen: Bool, isWide: Bool, side: CGFloat, isLeft: Bool
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        let a = row.account, m = row.meter, key = "accounts.list." + a.id
        HStack(spacing: 10) {
            ProviderIcon(provider: a.provider, size: 24).opacity(a.isOld ? 0.55 : 1).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 3) {
                NameLabel(name: a.name, key: key, given: a.provider.title, keep: { await store.model.rename("account", a.id, to: $0) }, failed: PanelWords.nameNotKept) { store.show(account: a.id) }
                under.font(ChartType.small).foregroundStyle(PanelLook.quiet).allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LimitSpark(line: row.line, isLeft: isLeft).frame(width: isWide ? 96 : 46).allowsHitTesting(false)
            VStack(alignment: .trailing, spacing: 3) {
                if let m, let u = m.used { CountingText(m.figure, value: u).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize().foregroundStyle(a.isOld ? PanelLook.quiet : .primary) } else { Text(verbatim: "–").foregroundStyle(PanelLook.quiet) }
                if isWide, let t = row.outcome { Text(t).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).fixedSize() }
            }
            .frame(width: side, alignment: .trailing).allowsHitTesting(false)
        }
        .padding(.horizontal, 8).padding(.vertical, 8).frame(minHeight: 52)
        .background { Button { store.show(account: a.id) } label: { RowGround(isChosen: isChosen, isUnder: isUnder).contentShape(.rect) }.buttonStyle(.plain).focused($isFocused).focusEffectDisabled().help([resets, isUnder ? PanelFacts.checked(a.id, store.model, now: store.clock()) : nil].compactMap(\.self).joined(separator: "\n")).accessibilityLabel(spoken).accessibilityAddTraits(isChosen ? .isSelected : []) }
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        .onHover { isUnder = $0 }
        .contextMenu {
            Button(PanelWords.rename) { Renaming.shared.open = key }
            if let account = store.model.fleet?.accounts.first(where: { $0.id == a.id }), let label = PanelWords.ultraKey(account) {
                Toggle(say("Accounts.showUltra"), isOn: Binding(get: { UserDefaults.standard.bool(forKey: label) }, set: { on in
                    guard !store.model.isPreview else { return }
                    if on { UserDefaults.standard.set(true, forKey: label) } else { UserDefaults.standard.removeObject(forKey: label) }
                    store.draw(force: true)
                }))
            }
            Button(DashWords.showUsage) { store.showUsage(of: row) }
            if ProviderPage.byID[row.account.provider.rawValue] != nil { Button(say("Status.page")) { StatusPages.open(row.account.provider.rawValue) } }
        }
    }
    /// What it is, unless something about it is news: a limit that stops it, or a reading that is old.
    @ViewBuilder private var under: some View {
        let a = row.account
        if let s = row.stop { Text(PanelWords.join([s.title, s.figure])).lineLimit(1).monospacedDigit() }
        else if a.isOld, let t = a.readAt {
            Text(t).lineLimit(1).minimumScaleFactor(0.85).monospacedDigit()
        }
        else if !isWide, let t = row.outcome { Text(t).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit() }
        else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { if !kind.isEmpty { Text(kind).fixedSize() }; FittingMarks(marks: a.marks) }
                Text(kind.isEmpty ? " " : kind).lineLimit(1)
                Text(row.own ?? " ").lineLimit(1)
            }
        }
    }
    private var kind: String { PanelWords.join([row.own, row.account.product]) }
    private var resets: String? { row.resets.map(PanelWords.resets) }
    private var spoken: String { let a = row.account; return PanelWords.join([a.provider.title, a.name, row.meter?.title, row.meter?.said, row.words, resets]) }
}
/// The chosen account: what its limit is coming to, how it went, its other limits, its past weeks. What is seldom asked for is closed.
struct AccountDetail: View {
    let store: DashStore, picture: AccountsPicture
    var body: some View {
        if let r = picture.chosen {
            VStack(alignment: .leading, spacing: 12) {
                head(r)
                if let w = r.account.warning { PanelNoteLine(text: w, level: .fast) }
                // Room for what goes unused beside every plot of the account, or beside none, so that their right edges agree.
                let hasSide = picture.limits.contains(where: \.hasUnused)
                if let l = picture.limit { MainLimit(store: store, limit: l, hasSide: hasSide, isSaid: picture.isSaid, isLeft: picture.isLeft, problem: picture.problem) }
                else { Card { Text(DashWords.notReported).foregroundStyle(PanelLook.quiet) } }
                let others = picture.limits.filter { $0.id != picture.limit?.id }
                // Two weekday dates, the percentage scale and the card padding need room together.
                if !others.isEmpty { TileRow(least: 260, gap: 12, fills: true) { ForEach(others) { l in SmallLimit(limit: l, hasSide: hasSide, isLeft: picture.isLeft) { store.pick(meter: l.id) } } } }
                CheckedLine(store: store, id: r.id)
                if picture.hasPast { PastWeeks(picture: picture.past, hue: r.week?.hue ?? picture.meter?.hue ?? .plain, cursor: store.pastCursor, problem: picture.pastProblem, note: picture.pastNote, hasSide: hasSide) }
                if picture.hasSplit, let m = picture.meter { SplitTile(picture: picture.split, hue: m.hue, cursor: store.splitCursor, isReading: picture.isReadingSplit, problem: picture.splitProblem).id(r.id + "/" + m.id) }
                AccountMore(picture: picture)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func head(_ r: AccountsPicture.Row) -> some View {
        let a = r.account
        return HStack(alignment: .center, spacing: 12) {
            ProviderIcon(provider: a.provider, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                NameLabel(name: a.name, key: "accounts.page." + a.id, given: a.provider.title, font: ChartType.answer, keep: { await store.model.rename("account", a.id, to: $0) }, failed: PanelWords.nameNotKept).id(a.id)
                    .contextMenu { Button(PanelWords.rename) { Renaming.shared.open = "accounts.page." + a.id } }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { if !a.product.isEmpty { Text(a.product).fixedSize() }; FittingMarks(marks: a.marks) }
                    Text(a.product).truncationMode(.middle)
                }
                .font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1)
            }
            Spacer(minLength: 8)
            IconButton(PanelWords.rename, symbol: Symbols.rename) { Renaming.shared.open = "accounts.page." + a.id }
            Button(DashWords.showUsage) { store.showUsage(of: r) }
        }
        .padding(.horizontal, 4).frame(minHeight: 44)
    }
}
/// Under the limits: when they were last checked. A view of its own, so that a check draws this line and nothing round it.
private struct CheckedLine: View {
    let store: DashStore, id: String
    var body: some View {
        if let t = PanelFacts.checked(id, store.model, now: store.clock()) { Text(t).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().padding(.horizontal, 4) }
    }
}
private struct MainLimit: View {
    let store: DashStore, limit: AccountsPicture.Limit, hasSide: Bool, isSaid: Bool, isLeft: Bool, problem: String?
    @State private var saver = ReplaySaver()
    private var save: ReplaySaveButton? {
        guard let id = store.accounts.chosen?.id, store.canReplay(account: id, limit) else { return nil }
        return ReplaySaveButton(picks: [.init(.usage) { try store.replay(account: id, limit) }], saver: saver)
    }
    var body: some View {
        let m = limit.meter
        Card {
            if let l = limit.line, let it = limit.allowance {
                // Without enough readings the figure is the answer, and nothing is said about how it will end. The time of the reset is told once.
                // The line on top has told the share and the day of this one: here the share is enough.
                let answer = isSaid ? l.forecast.map { AccountsWords.unused(F.percent((1 - $0.y) * 100)) } ?? limit.words : limit.words
                LimitLine(id: "accounts.limit", title: answer ?? m.said, caption: limit.under(answer), colour: l.hue.solid, points: l.points, forecast: l.forecast, value: m.figure, start: l.began, reset: l.ends, spoken: PanelWords.join([l.isEnough ? it.finding.spoken : PanelWords.join([m.title, m.said, PanelWords.resets(l.when(l.resets))]), m.lastRead]),
                          height: 188, isLeft: isLeft, hasSide: hasSide, name: m.title, percent: { PanelWords.percent((isLeft ? 1 - $0 : $0) * 100) }, time: { l.when(l.date($0)) }, cursor: store.accountCursor, save: save)
                    .opacity(l.isOld ? 0.6 : 1)
                SavedGraphLine(saver: saver)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(m.said.isEmpty ? PanelWords.noReading : m.said).font(ChartType.answer); Text(PanelWords.join([m.title, m.lastRead])).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                    if let u = m.used { LimitBar(used: u / 100, colour: m.hue.solid, height: 6, isLeft: isLeft) }
                }
            }
            if let e = problem { PanelNoteLine(text: PanelWords.join([DashWords.graphFailed, e]), level: .fast) }
            if let share = limit.share, share.hasOther || share.byMac?.isEmpty == false,
               let id = store.accounts.chosen?.id {
                let target = UsageReport.OtherLimit(account: id, window: m.id)
                LimitBreakdown(share: share, hue: m.hue, open: Binding(
                    get: { store.openLimitShare == target },
                    set: { store.openLimitShare = $0 ? target : nil }))
            }
        }
    }
}
/// Another limit of the same account, in the same frame and small. Pressing it brings it up into the large one.
private struct SmallLimit: View {
    let limit: AccountsPicture.Limit, hasSide: Bool, isLeft: Bool, pick: () -> Void
    @State private var isUnder = false
    @State private var cursor = ChartCursor()
    var body: some View {
        let m = limit.meter
        Button(action: pick) {
            Group {
                // The same card as the large one, one size down: what it comes to, then what it is and how much is used.
                if let l = limit.line, l.isEnough {
                    LimitLine(id: "accounts.small." + limit.id, title: limit.words ?? m.said, caption: limit.under(limit.words), colour: l.hue.solid, points: l.points, forecast: l.forecast, value: m.figure, start: l.began, reset: l.ends, spoken: "", height: 100, isLeft: isLeft, isSmall: true, hasSide: hasSide, isBare: true, percent: { PanelWords.percent((isLeft ? 1 - $0 : $0) * 100) }, time: { l.when(l.date($0)) }, cursor: cursor)
                        .opacity(l.isOld ? 0.6 : 1).allowsHitTesting(false)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(limit.words ?? m.said).font(.system(size: 13, weight: .semibold)); Text(limit.under(limit.words)).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                        LimitBar(used: m.used.map { $0 / 100 }, colour: m.hue.solid, height: 6, isLeft: isLeft).padding(.vertical, 20)
                    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            .padding(16).background(isUnder ? AnyShapeStyle(.primary.opacity(0.04)) : AnyShapeStyle(.clear)).background(Look.ground).clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.09)) }.contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isUnder = $0 }.accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([m.title, m.said, limit.words, limit.read(beside: limit.words)])).accessibilityAddTraits(.isButton)
    }
}
/// The address, the plan and saved resets, one step in.
private struct AccountMore: View {
    let picture: AccountsPicture
    @State private var isOpen = false
    var body: some View {
        let address = picture.chosen?.account.address ?? ""
        let share = picture.limit?.share
        let hasBasis = share?.why != nil || share?.cleanWindows != nil
        if !address.isEmpty || picture.plan != nil || picture.extras != nil || hasBasis {
            VStack(alignment: .leading, spacing: 10) {
                Disclosure(title: AccountsWords.details, isOpen: $isOpen).frame(minHeight: 28)
                if isOpen {
                    if !address.isEmpty { HStack(spacing: 12) { Text(AccountsWords.address).foregroundStyle(PanelLook.quiet); Text(address).textSelection(.enabled).lineLimit(1).truncationMode(.middle) } }
                    if let t = picture.plan { Text(t) }
                    if let e = picture.extras { Text(e).monospacedDigit() }
                    if hasBasis, let share {
                        if share.why != nil {
                            Text(PanelWords.join([picture.meter?.title, say("Accounts.share.unknown")])).fontWeight(.medium)
                        }
                        ShareBasis(share: share)
                    }
                }
            }
            .font(.system(size: 13)).padding(.horizontal, 4).moves(Motion.move, value: isOpen)
        }
    }
}

/// The strip represents the full allowance, even when the chart above shows what is left.
private struct LimitBreakdown: View {
    let share: LimitShare, hue: Hue
    @Binding var open: Bool

    private struct Slice {
        let name: String, value: String, points: Double, colour: Color, range: String?
    }
    private func slices(_ amounts: [Double]) -> [Slice] {
        var rows = (share.byMac ?? []).enumerated().map { i, part in
            let colour = hue.solid.opacity(max(0.38, 1 - Double(i) * 0.24))
            return Slice(name: part.name.isEmpty ? DashWords.unknown : Text.safe(part.name, max: 80),
                         value: say("Accounts.share.aboutPercent", percent(amounts[i], part.points)),
                         points: part.points.middle, colour: colour, range: range(part.points))
        }
        if let other = share.other {
            rows.append(Slice(name: say("Accounts.share.other"), value: say("Accounts.share.aboutPercent", percent(amounts[rows.count], other)),
                              points: other.middle, colour: .gray, range: range(other)))
        } else if let points = share.otherMinimum {
            rows.append(Slice(name: say("Accounts.share.other"), value: minimum(points), points: points, colour: .gray, range: nil))
        }
        return rows
    }
    private func minimum(_ points: Double) -> String {
        let digits = points < 1 ? 2 : 0
        let percent = (points / 100).formatted(.percent.precision(.fractionLength(digits)).rounded(rule: .down).locale(Figures.locale))
        return say("Accounts.share.minimum", percent)
    }

    var body: some View {
        let macs = (share.byMac ?? []).map(\.points.middle)
        let amounts = AccountsPicture.wholeShares(macs + [share.other?.middle ?? 0])
        let rows = slices(amounts)
        let known = rows.reduce(0) { $0 + $1.points }
        VStack(alignment: .leading, spacing: 8) {
            Button { Motion.run(Motion.move) { open.toggle() } } label: {
                VStack(alignment: .leading, spacing: 8) {
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            ForEach(rows.indices, id: \.self) { i in
                                Rectangle().fill(rows[i].colour).frame(width: g.size.width * rows[i].points / 100)
                            }
                        }
                        if let used = share.used, used > known + 0.01 {
                            Stripes(boxes: [.init(x0: known / 100, x1: used / 100)]).stroke(.secondary, lineWidth: 1)
                        }
                    }
                    .frame(height: 7).background(.primary.opacity(0.07)).clipShape(Capsule()).accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 18) { labels(rows) }.fixedSize()
                            VStack(alignment: .leading, spacing: 6) { labels(rows) }
                        }
                        Spacer(minLength: 6)
                        Image(systemName: Symbols.disclosure).rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                    }
                }.contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel(PanelWords.join(rows.map { PanelWords.join([$0.name, $0.value, $0.range]) }))
            .accessibilityValue(open ? DashWords.shownNow : DashWords.hiddenNow)
            if open {
                if share.hasOther {
                    ForEach(share.quietRises ?? [], id: \.self) { rise in
                        Text(say("Accounts.share.rise", PanelWords.percent(rise.points), time(rise.from), time(rise.to)))
                    }
                    Text(say("Accounts.share.about"))
                }
                let local = amounts.dropLast().reduce(0, +)
                parts(say("Chat.field.project"), share.byProject, local)
                parts(DashWords.model, share.byModel, local)
            }
        }
        .font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
    private func labels(_ rows: [Slice]) -> some View {
        ForEach(rows.indices, id: \.self) { i in
            HStack(spacing: 5) {
                Circle().fill(rows[i].colour).frame(width: 8, height: 8)
                Text(rows[i].name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Text(rows[i].value).fixedSize()
            }.help(rows[i].range ?? rows[i].value)
        }
    }
    private func time(_ date: Date) -> String { Figures.when(date, now: Date()) }
    private func percent(_ whole: Double, _ points: Capacity.Range) -> String {
        PanelWords.percent(whole == 0 && points.middle > 0 ? points.middle : whole)
    }
    private func range(_ points: Capacity.Range) -> String {
        "\(PanelWords.percent(points.low))–\(PanelWords.percent(ceil(points.high)))"
    }
    @ViewBuilder private func parts(_ title: String, _ parts: [LimitShare.Part]?, _ local: Double) -> some View {
        if let parts, !parts.isEmpty {
            let rows = AccountsPicture.detailRows(parts)
            let amounts = AccountsPicture.wholeShares(rows.map(\.points.middle), subtotal: local)
            Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader).padding(.top, 3)
            ForEach(rows.indices, id: \.self) { i in
                let row = rows[i], name = row.name.isEmpty ? DashWords.unknown : Text.safe(row.name, max: 160)
                let value = percent(amounts[i], row.points), bounds = range(row.points)
                HStack {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(value).fixedSize()
                }
                .contentShape(.rect).help(bounds)
                .accessibilityElement(children: .ignore).accessibilityLabel(name)
                .accessibilityValue(PanelWords.join([value, bounds]))
            }
        }
    }
}

private struct ShareBasis: View {
    let share: LimitShare
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let why = share.why { Text(reason(why)) }
            if let count = share.cleanWindows {
                Text(say("Accounts.share.basis", count, share.cleanPairs ?? 0))
            }
        }.font(ChartType.small).foregroundStyle(PanelLook.quiet)
    }
    private func reason(_ why: LimitShare.Why) -> String {
        switch why {
        case .oldReading, .unavailable: PanelWords.noReading
        case .macAway: say("Accounts.share.away")
        case .countBehind: say("Accounts.share.count")
        case .unknownAccount: say("Accounts.share.account")
        case .changed: say("Accounts.share.changed")
        case .notLearned, .noPrice: say("Accounts.share.learning")
        case .withinDoubt: say("Accounts.share.doubt")
        }
    }
}

/// Last row of the Mac split. It has no token figure and never enters the sort.
@MainActor @ViewBuilder
func otherUsageRow(_ store: DashStore) -> some View {
    if store.query.by == .mac, !store.usageCursor.replay.isOn,
       let source = store.reads.usage(store.query)?.otherLimit {
        Button {
            store.show(account: source.account, meter: source.window)
            store.openLimitShare = source
        } label: {
            HStack(spacing: 8) {
                Circle().fill(Color.gray).frame(width: 8, height: 8)
                Text(say("Accounts.share.other"))
                Spacer()
                Image(systemName: Symbols.disclosure).imageScale(.small).accessibilityHidden(true)
            }.frame(minHeight: 28).contentShape(.rect)
        }.buttonStyle(.plain).foregroundStyle(PanelLook.quiet).help(say("Accounts.share.excluded"))
    }
}
