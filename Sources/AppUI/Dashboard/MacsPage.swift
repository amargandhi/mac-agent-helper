import SwiftUI
import HelperCore

/// All the Macs beside each other first, then each by itself. With one Mac there is nothing to choose, so it is simply there.
struct MacsPage: View {
    let store: DashStore
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var isStill
    var body: some View {
        let p = store.macs, key = p.look?.id ?? ""
        ZStack {
            ScrollViewReader { reader in
                DashScroll {
                    if p.isGone { GoneNote() }
                    if let m = p.look { OneMac(store: store, picture: p, mac: m) } else { AllMacs(store: store, picture: p) }
                }
                // Once the part is there: what a press opened must be seen.
                .task(id: store.revealed) { guard !store.model.isPreview, let r = store.revealed, p.look != nil else { return }; try? await Task.sleep(for: .milliseconds(60)); Motion.run(Motion.move) { reader.scrollTo("part.\(r)", anchor: .center) }; store.revealed = nil }
            }
            // It comes from the side its name stands on. With Reduce Motion it only fades.
            .id(key).transition(store.model.isPreview ? .identity : isStill ? .opacity : .asymmetric(insertion: .offset(x: 32 * CGFloat(store.macSide)).combined(with: .opacity), removal: .opacity))
        }
        .moves(Motion.move, value: key)
        .transaction { if store.model.isPreview { $0.animation = nil; $0.disablesAnimations = true } }
        .focusable(p.tabs.count > 1).focused($isFocused).focusEffectDisabled()
        // A chart or a field that is in use keeps its own arrows.
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { k in guard isFocused, p.tabs.count > 1 else { return .ignored }; store.step(k.key == .rightArrow ? 1 : -1); return .handled }
        .onAppear { isFocused = true }
    }
}
/// All, then a view for each Mac, in the look of the other pages. At most six stand side by side, as Apple advises for tabs, and fewer in a small window; the others are in a menu beside them, and the one that is open always stands in the row.
struct MacTabs: View {
    let store: DashStore
    private static let most = 5
    var body: some View {
        let t = store.macs.tabs, at = store.macs.look?.id
        ViewThatFits(in: .horizontal) { ForEach(Array((1...min(Self.most, t.count)).reversed()), id: \.self) { n in row(t, at, n) } }
            .modifier(PageWidth()).padding(.vertical, 12)
        Divider()
    }
    private func row(_ t: [MacsPicture.Tab], _ at: String?, _ n: Int) -> some View {
        var shown = Array(t.prefix(n)); if let at, !shown.contains(where: { $0.id == at }), let me = t.first(where: { $0.id == at }) { shown[n - 1] = me }
        let rest = t.filter { x in !shown.contains(x) }
        return HStack(spacing: 8) {
            Picker(DashWords.macs, selection: Binding(get: { at ?? "" }, set: { store.open(mac: $0.isEmpty ? nil : $0) })) {
                Text(say("Dash.all")).tag("")
                ForEach(shown) { Text(Self.short($0.title)).tag($0.id).help($0.title).accessibilityLabel($0.title) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if !rest.isEmpty { Menu(MacsWords.more(rest.count)) { ForEach(rest) { m in Button(m.title) { store.open(mac: m.id) } } }.menuStyle(.button).fixedSize() }
        }
    }
    static func short(_ s: String) -> String { s.count > 18 ? s.prefix(16).trimmingCharacters(in: .whitespaces) + "\u{2026}" : s }
}
/// One Mac: what it is and who works there beside how busy its day was, and the rest one step deeper over the whole width.
private struct OneMac: View {
    let store: DashStore, picture: MacsPicture, mac: MacNow
    var body: some View {
        let p = picture
        VStack(alignment: .leading, spacing: 12) {
            TwoParts(least: 720, share: 0.45, gap: 12) { MacHead(store: store, picture: p, mac: mac); BusyCard(store: store, picture: p).id("part.busy") }.environment(\.cardFills, true)
            MacParts(store: store, picture: p)
            if p.tabs.count == 1 { HStack(spacing: 6) { Text(DashWords.onlyThisMac).foregroundStyle(PanelLook.quiet); SmallLink(PanelWords.showMacs) { store.openSettings("macs") } }.font(ChartType.small).padding(.horizontal, 16) }
        }
    }
}
/// Where can the next job go: every Mac on the same scale, and one chart of their day.
private struct AllMacs: View {
    let store: DashStore, picture: MacsPicture
    var body: some View {
        // One that is away has nothing to show but since when, so it is a line and the others have its place.
        let p = picture, isAny = p.sums.contains(where: \.now.isLive), cards = isAny ? p.sums.filter(\.now.isLive) : p.sums, away = isAny ? p.sums.filter { !$0.now.isLive } : [], n = CGFloat(max(1, cards.count)), low = p.macs.filter { $0.low != nil }
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { title; clear; Spacer(minLength: 0); find }
                VStack(alignment: .leading, spacing: 8) { title.fixedSize(horizontal: false, vertical: true); HStack(spacing: 8) { find; clear } }
            }
            .padding(.bottom, 4)
            if let e = p.fitProblem { PanelNoteLine(text: PanelWords.join([DashWords.fitFailed, e]), level: .old) }
            // Beside each other while all of them fit in one row, so none is left alone in a second one. Else the same facts in columns.
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 12) {
                    TileRow(least: 212, gap: 12) { ForEach(cards) { MacTile(store: store, sum: $0) } }
                    if !away.isEmpty { Card { VStack(spacing: 2) { ForEach(away) { AwayRow(store: store, sum: $0) } }.padding(.horizontal, -8).padding(.vertical, -8) } }
                }.frame(minWidth: n * 212 + (n - 1) * 12, idealWidth: n * 212 + (n - 1) * 12, maxWidth: .infinity)
                MacColumns(store: store, sums: p.sums)
            }
            if !low.isEmpty { Card { VStack(spacing: 0) { ForEach(low) { LowSpaceLine(store: store, mac: $0) } }.padding(.horizontal, -8).padding(.vertical, -6) } }
            BusyCard(store: store, picture: p)
            if !p.github.isEmpty { Card(MacsWords.github) { VStack(spacing: 0) { ForEach(p.github) { g in let m = p.macs.first { $0.id == g.id }; GitHubLine(picture: g, mac: m, isLive: m?.isLive ?? false) { store.showGitHub(on: g.id) } } }.padding(.horizontal, -8).padding(.bottom, -6) } }
        }
    }
    @State private var isAsking = false
    private var title: some View { Text(picture.answer ?? MacsWords.allMacs).font(ChartType.figure).accessibilityAddTraits(.isHeader) }
    /// The answer is the headline, so what takes it away stands beside it.
    @ViewBuilder private var clear: some View { if picture.fitFor != nil { Button(DashWords.clear) { store.clearFit() }.controlSize(.small).fixedSize() } }
    private var find: some View {
        Button(store.isFitting ? DashWords.checkingMacs : MacsWords.findRoom) { isAsking = true }.disabled(store.isFitting).fixedSize().help(DashWords.fitHelp)
            .popover(isPresented: $isAsking, arrowEdge: .bottom) { FitField(store: store, asked: picture.fitFor, clears: false) { isAsking = false }.padding(12) }
    }
}
/// A Mac that is not there now: its name, and since when.
private struct AwayRow: View {
    let store: DashStore, sum: MacsPicture.Sum
    var body: some View {
        let m = sum.now, key = "macs.\(m.id)"
        ListRow(spoken: sum.spoken) { store.open(mac: m.id) } icon: { MacPicture(code: m.code, symbol: m.symbol, size: 28).away(true) } name: {
            NameLabel(name: m.title, key: key, given: m.given, keep: { await store.rename(mac: m.id, to: $0) }, failed: say("Home.renameFailed")) { store.open(mac: m.id) }
        } under: { Text(PanelWords.join([m.way, m.working > 0 ? PanelWords.working(m.working) : nil])).lineLimit(1) } end: {
            if let f = sum.fit { Text(f.words).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1) }
            else { ReadyMark(answer: m.answer, word: m.word) }
        }
        .contextMenu { MacActs(store: store, mac: m, key: key) }
    }
}
/// What can be done with a Mac, the same wherever it stands.
private struct MacActs: View {
    let store: DashStore, mac: MacNow, key: String
    var body: some View {
        Button(say("Home.rename")) { Renaming.shared.open = key }
        if mac.isLive {
            Menu(say("Here.set")) { ForEach(HereSaid.choices(), id: \.self) { d in Button(PanelWords.when(d, now: Date())) { store.stay(mac: mac.id, until: d) } } }
            if mac.until != nil { Button(say("Here.end")) { store.stay(mac: mac.id, until: nil) } }
        }
        Divider()
        Button(PanelWords.showMacs) { store.openSettings("macs") }
    }
}
/// Whether the job that was asked about fits here. A plain yes or no, and why not.
private struct FitLine: View {
    let fit: MacsPicture.Sum.Fit; var lines: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: fit.answer == .no ? "minus.circle" : fit.answer == .unknown ? Symbols.unknown : Symbols.confirmed).foregroundStyle(fit.answer == .no || fit.answer == .unknown ? PanelLook.quiet : Color.accentColor).accessibilityHidden(true)
                Text(fit.words).font(.system(size: 13, weight: .medium)).foregroundStyle(fit.answer == .unknown ? PanelLook.quiet : .primary)
            }
            if !fit.reason.isEmpty { Text(fit.reason).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(lines).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
/// The ground of a Mac's card: all of it is one target.
private struct TileGround: ButtonStyle {
    let isUnder: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration c: Configuration) -> some View {
        let r = RoundedRectangle(cornerRadius: 12, style: .continuous)
        r.fill(Look.ground).overlay { r.fill(.primary.opacity(c.isPressed ? 0.08 : isUnder ? 0.04 : 0)) }.overlay { r.strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.09)) }.contentShape(r)
    }
}
private struct MacTile: View {
    let store: DashStore, sum: MacsPicture.Sum
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        let m = sum.now, key = "macs.\(m.id)", groups = sum.groups, shown = groups.count > 3 ? 2 : 3
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                MacPicture(code: m.code, symbol: m.symbol, size: 48).away(!m.isLive).answers(store, m.id)
                VStack(alignment: .leading, spacing: 3) {
                    NameLabel(name: m.title, key: key, given: m.given, font: ChartType.answer, keep: { await store.rename(mac: m.id, to: $0) }, failed: say("Home.renameFailed")) { store.open(mac: m.id) }.help(m.title)
                    ReadyMark(answer: m.answer, word: m.word)
                    if let why = m.why { Text(why).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2).help(m.reason ?? why) }
                }
                Spacer(minLength: 0)
            }
            if let f = sum.fit { FitLine(fit: f).allowsHitTesting(false) }
            if !sum.bars.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) { ForEach(sum.bars) { b in GridRow {
                    Text(b.name).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize()
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 10) { LimitBar(used: b.share, colour: sum.ink, height: 6); Text(b.value).monospacedDigit().lineLimit(1).fixedSize().frame(width: 32, alignment: .trailing) }
                        if let u = b.under { Text(u).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1) }
                    }
                } } }.font(ChartType.small).allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !m.isLive { Text(PanelWords.join([m.way, m.working > 0 ? PanelWords.working(m.working) : nil])).foregroundStyle(PanelLook.quiet) }
                else if sum.agents.isEmpty { Text(say("Home.hereNone")).foregroundStyle(PanelLook.quiet) }
                ForEach(groups.prefix(shown)) { a in HStack(spacing: 8) { HStack(spacing: 3) { ForEach(a.all.prefix(4)) { u in if let b = u.brands { ChatIcon(brands: b, size: 18) } } }; Text(a.name).foregroundStyle(a.isWorking ? .primary : PanelLook.quiet).lineLimit(1).layoutPriority(1); if let u = a.quiet, let q = u.quiet { Spacer(minLength: 0); ViewThatFits(in: .horizontal) { Text(q).fixedSize(); Text(u.short ?? q).lineLimit(1) }.foregroundStyle(PanelLook.quiet) } } }
                if groups.count > shown { Text("+\(groups.dropFirst(shown).reduce(0) { $0 + $1.all.count })").monospacedDigit().foregroundStyle(PanelLook.quiet) }
            }.font(ChartType.small).allowsHitTesting(false)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { Button { store.open(mac: m.id) } label: { Color.clear }.buttonStyle(TileGround(isUnder: isUnder)).focused($isFocused).focusEffectDisabled().accessibilityLabel(sum.spoken).accessibilityHint(say("Macs.opens")) }
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        // What a right-click offers can be seen too, as on the Mac's own page.
        .overlay(alignment: .topTrailing) {
            Menu { MacActs(store: store, mac: m, key: key) } label: { MoreDots() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(say("Settings.more.moreFor", m.title)).help(PanelWords.more).padding(10)
                .opacity(Renaming.shared.open == key ? 0 : isUnder || isFocused ? 1 : 0.55).allowsHitTesting(Renaming.shared.open != key)
        }
        .onHover { isUnder = $0 }.contextMenu { MacActs(store: store, mac: m, key: key) }
    }
}
/// As many whole names as there is room for, and how many more there are. No name is ever cut in two.
private struct ProjectNames: View {
    let names: [String]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(PanelWords.list(names)).fixedSize()
            ForEach((1..<max(2, names.count)).reversed(), id: \.self) { n in if n < names.count { Text("\(names.prefix(n).joined(separator: ", ")) +\(names.count - n)").monospacedDigit().fixedSize() } }
            Text(names.first ?? "").lineLimit(1)
        }.help(PanelWords.list(names))
    }
}
/// Many Macs, or a small window: a row for each, with the same bars under each other.
private struct MacColumns: View {
    let store: DashStore, sums: [MacsPicture.Sum]
    private static let gap: CGFloat = 16
    @State private var width: CGFloat = 0
    /// The readings have most of the width, so that no eye has to cross an empty middle.
    private var cell: CGFloat { max(80, ((width - 8) * 0.16).rounded()) }
    private var state: CGFloat { max(70, ((width - 8) * 0.13).rounded()) }
    /// Whether a job fits is asked in GB, so the free space is here too: behind the share, or in its place where the column is narrow.
    private func figure(_ b: MacsPicture.Sum.Bar) -> some View {
        HStack(spacing: 6) {
            if let u = b.under, let s = b.short {
                if cell < 150 { ViewThatFits(in: .horizontal) { Text(u).fixedSize(); Text(s).lineLimit(1).minimumScaleFactor(0.8) } }
                else { Text(b.value); Spacer(minLength: 0); Text(u).font(ChartType.axis).foregroundStyle(PanelLook.quiet).lineLimit(1) }
            } else { Text(b.value) }
        }.font(ChartType.small).monospacedDigit().frame(height: 15)
    }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 2) {
                if let heads = sums.first(where: { !$0.bars.isEmpty })?.bars { HStack(spacing: Self.gap) {
                    Spacer(minLength: 0)
                    // Wider than its column in a small window: then it goes on to the left, where nothing stands.
                    Text(PanelWords.roomForAnother).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize().frame(width: state, alignment: state < 120 ? .trailing : .leading).accessibilityHidden(true)
                    ForEach(heads) { ColumnName($0.name, width: cell, alignment: .leading) } }.padding(.trailing, 8) }
                ForEach(sums) { s in
                    let m = s.now, key = "macs.\(m.id)"
                    ListRow(spoken: s.spoken) { store.open(mac: m.id) } icon: { MacPicture(code: m.code, symbol: m.symbol, size: 28).away(!m.isLive).answers(store, m.id) } name: {
                        VStack(alignment: .leading, spacing: 3) {
                            NameLabel(name: m.title, key: key, given: m.given, keep: { await store.rename(mac: m.id, to: $0) }, failed: say("Home.renameFailed")) { store.open(mac: m.id) }.help(m.title)
                            if let why = m.why { Text(why).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).help(m.reason ?? why) }
                            if let f = s.fit { FitLine(fit: f, lines: 2) }
                            else { HStack(spacing: 5) {
                                ForEach(s.agents.prefix(4)) { a in if let b = a.brands { ChatIcon(brands: b, size: 14) } }
                                if m.isLive, !s.agents.isEmpty { ProjectNames(names: s.groups.map(\.name)) }
                                else { Text(m.isLive ? say("Home.hereNone") : PanelWords.join([m.way, m.working > 0 ? PanelWords.working(m.working) : nil])).lineLimit(1) }
                            }.font(ChartType.small).foregroundStyle(PanelLook.quiet) }
                        }
                    } under: { EmptyView() } end: {
                        HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
                            ReadyMark(answer: m.answer, word: m.word).frame(minWidth: state, alignment: .leading)
                            ForEach(s.bars) { b in VStack(alignment: .leading, spacing: 7) { figure(b); LimitBar(used: b.share, colour: s.ink, height: 6) }.frame(width: cell).contentShape(.rect).help(b.spoken) }
                            if s.bars.isEmpty { Color.clear.frame(width: cell * 3 + Self.gap * 2, height: 1) }
                        }
                    }
                    .contextMenu { MacActs(store: store, mac: m, key: key) }
                }
            }
            .padding(.horizontal, -8).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}
/// Separate choices for All and each Mac. A historical period still drives the existing replay.
private struct BusyCard: View {
    let store: DashStore, picture: MacsPicture
    @State private var live: Bool
    init(store: DashStore, picture: MacsPicture) {
        self.store = store; self.picture = picture
        _live = State(initialValue: store.model.busyPeriods[picture.look?.id ?? ""] == 0)
    }
    var body: some View {
        let key = picture.look?.id ?? ""
        let picker = BusyPicker(store: store, key: key, live: $live)
        Group {
            if live {
                let macs = picture.look.map { [$0] } ?? picture.tabs.compactMap { tab in picture.macs.first { $0.id == tab.id } }
                LiveDay(store: store, macs: macs, period: picker)
                    .background { LiveWatch(store: store, macs: macs, part: .compare) }
            } else if picture.look == nil { AllDay(period: picker, store: store, picture: picture) }
            else { DayCard(period: picker, store: store, picture: picture) }
        }
        // Heat, swapping and the fast cores are only kept over time.
        .onChange(of: picture.picked) { if live, let m = picture.picked, LiveMetric(m) == .working { live = false; store.model.rememberBusy(store.place.span.rawValue, for: key) } }
        .onAppear {
            if !live, let hours = store.model.busyPeriods[key], let span = MacSpan(rawValue: hours) { store.pick(span: span) }
        }
    }
}

private struct BusyPicker: View {
    let store: DashStore, key: String
    @Binding var live: Bool
    var body: some View {
        HStack(spacing: 8) {
            if !live { ReplayButton(cursor: store.macCursor).padding(.vertical, -4) }
            Picker(DashWords.period, selection: Binding(get: { live ? 0.0 : store.place.span.rawValue }, set: { hours in
                store.macCursor.replay.stop(); store.macCursor.clear()
                store.model.rememberBusy(hours, for: key)
                live = hours == 0
                if let span = MacSpan(rawValue: hours) { store.pick(span: span) }
            })) {
                Text(say("Live.choice")).tag(0.0)
                ForEach(MacSpan.allCases) { Text(DashWords.span($0.rawValue)).tag($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
        }
    }
}

private struct LiveDay: View {
    let store: DashStore, macs: [MacNow], period: BusyPicker
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.cardFills) private var fills
    @State private var network = false
    var body: some View {
        let feeds = store.model.liveWindows
        let hasNetwork = macs.contains { m in feeds[m.id]?.points.contains { $0.down != nil && $0.up != nil } == true }
        let metric = network && hasNetwork ? LiveMetric.network : LiveMetric(store.macs.picked)
        let lines = macs.map { m in
            LiveTrace(store.macs.tabs.firstIndex { $0.id == m.id } ?? 0, m, feeds[m.id], metric)
        }
        let now = store.clock(), height: CGFloat = macs.count > 1 ? 158 : 170
        Group {
        if macs.count == 1, let line = lines.first {
            // One Mac keeps its figures above the line, live as over a day, so that only the line changes with the period.
            Card(say("Home.day")) {
                HStack(spacing: 4) {
                    ForEach(LiveMetric.allCases.filter { $0 != .network || hasNetwork }, id: \.self) { k in
                        MeasureTile(name: k.measure?.title ?? k.title, value: feeds[line.id]?.points.last.flatMap(k.read).map(k.words) ?? "\u{2013}", isOn: k == metric) { choose(k) }
                    }
                }
                .padding(.horizontal, -8)
                graph(lines, metric, now, height)
                Text(PanelWords.join([say("Live.recent"), line.note])).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit()
            } end: { period }
        } else {
        Card {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { head; measures(metric, hasNetwork).pickerStyle(.segmented); Spacer(minLength: 0); period }
                VStack(alignment: .leading, spacing: 10) { HStack { head; Spacer(minLength: 0); period }; measures(metric, hasNetwork).pickerStyle(.segmented) }
                VStack(alignment: .leading, spacing: 10) { HStack { head; Spacer(); measures(metric, hasNetwork).pickerStyle(.menu) }; period }
            }
            graph(lines, metric, now, height)
            Flow(gap: 14) {
                Text(say("Live.recent")).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                ForEach(lines) { line in
                    Button { store.open(mac: line.id) } label: { legend(line).frame(minHeight: 28).contentShape(.rect) }.buttonStyle(.plain).padding(.vertical, -6).help(say("Macs.opens"))
                }
            }
        }
        }
        }
        .transaction { $0.animation = nil }
        .onAppear {
            if store.model.isPreview, store.model.liveWindows.isEmpty, let fleet = store.model.fleet {
                store.model.liveWindows = LivePictures.windows(fleet, store.clock())
            }
        }
    }
    private var head: some View {
        Text(say("Home.day")).font(.system(size: 13, weight: .semibold)).fixedSize().accessibilityAddTraits(.isHeader)
    }
    private func choose(_ choice: LiveMetric) {
        network = choice == .network
        if !network { store.pick(measure: choice.measure) }
    }
    @ViewBuilder private func graph(_ lines: [LiveTrace], _ metric: LiveMetric, _ now: Date, _ height: CGFloat) -> some View {
        if lines.contains(where: { !$0.runs.isEmpty }) {
            LivePlot(lines: lines, metric: metric, now: now,
                     moves: !still && !store.model.isPreview && store.isSeen && store.part == .compare)
                .frame(minHeight: height, idealHeight: height, maxHeight: fills ? 340 : height)
                .help(metric == .network ? say("Live.combined") : say("Live.recent"))
        } else { TileNote(lines.contains { $0.loading } ? DashWords.readingGraph : MacsWords.noReadings) }
    }
    private func measures(_ metric: LiveMetric, _ hasNetwork: Bool) -> some View {
        Picker(DashWords.show, selection: Binding(get: { metric }, set: choose)) {
            ForEach(LiveMetric.allCases.filter { $0 != .network || hasNetwork }, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden().fixedSize().controlSize(.small)
    }
    private func legend(_ line: LiveTrace) -> some View {
        HStack(spacing: 6) {
            Circle().fill(line.runs.isEmpty ? Color.secondary : line.ink).frame(width: 8, height: 8)
            Text(line.name).lineLimit(1)
            Text(line.value).monospacedDigit().fontWeight(.medium)
            if !line.note.isEmpty { Text(line.note).foregroundStyle(PanelLook.quiet).lineLimit(1) }
        }
        .font(ChartType.small).accessibilityElement(children: .combine)
        .accessibilityLabel(PanelWords.join([line.name, line.spoken, line.note]))
    }
}

/// The day of all Macs in one chart, one line for each, by the measure that is picked. A name at the end of a line opens its Mac.
private struct AllDay: View {
    let period: BusyPicker
    let store: DashStore, picture: MacsPicture
    private static let shown: [MacsPicture.Measure?] = [nil, .cpu, .pressure, .gpu]
    private var span: some View { period }
    var body: some View {
        let p = picture, all = Self.shown + (Self.shown.contains(p.picked) ? [] : [p.picked])
        Card {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { head; measures(all).pickerStyle(.segmented); Spacer(minLength: 0); span }
                VStack(alignment: .leading, spacing: 10) { HStack { head; Spacer(minLength: 0); span }; measures(all).pickerStyle(.segmented) }
                VStack(alignment: .leading, spacing: 10) { HStack { head; Spacer(minLength: 0); measures(all).pickerStyle(.menu) }; span }
            }
            if p.sumLines.isEmpty { TileNote(DashWords.unknown) } else { DayLineChart(lines: p.sumLines, name: say("Macs.question"), cursor: store.macCursor) { store.open(mac: $0) } }
            if p.isPartial { TileNote(DashWords.partLeftOut) }
            if let e = p.problem { PanelNoteLine(text: PanelWords.join([DashWords.graphFailed, e]), level: .old) }
        }
    }
    private var head: some View { Text(say("Home.day")).font(.system(size: 13, weight: .semibold)).fixedSize().accessibilityAddTraits(.isHeader) }
    private func measures(_ all: [MacsPicture.Measure?]) -> some View {
        Picker(DashWords.show, selection: Binding(get: { picture.picked }, set: { store.pick(measure: $0) })) { ForEach(all, id: \.self) { k in Text(k.map { $0 == .pressure ? DashWords.memoryColumn : $0.title } ?? DashWords.working).tag(k) } }.labelsHidden().fixedSize().controlSize(.small)
    }
}
/// The picked Mac: what it is, how it is reached, until when, who works there and with which accounts.
private struct MacHead: View {
    let store: DashStore, picture: MacsPicture, mac: MacNow
    @State private var isAsking = false
    private var key: String { "macs.head.\(mac.id)" }
    var body: some View {
        let p = picture, m = mac
        Card {
            HStack(alignment: .center, spacing: 16) {
                MacPicture(code: m.code, symbol: m.symbol, size: 72).away(!m.isLive)
                VStack(alignment: .leading, spacing: 4) {
                    NameLabel(name: m.title, key: key, given: m.given, font: ChartType.answer, keep: { await store.rename(mac: m.id, to: $0) }, failed: say("Home.renameFailed")).help(m.title)
                    ReadyMark(answer: m.answer, word: m.word)
                    if let reason = m.reason ?? m.why { Text(reason).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                    Text(route).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true).changesWords(route)
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    // With one Mac there is no page of all of them to ask on.
                    if p.tabs.count == 1 { IconButton(DashWords.spaceNeeded, symbol: Symbols.internalDrive) { isAsking = true }.popover(isPresented: $isAsking, arrowEdge: .bottom) { FitField(store: store, asked: p.fitFor) { isAsking = false }.padding(12) } }
                    Menu { MacActs(store: store, mac: m, key: key) } label: { MoreDots() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(say("Settings.more.moreFor", m.title)).help(PanelWords.more)
                }.frame(maxHeight: .infinity, alignment: .top).fixedSize(horizontal: true, vertical: false)
            }.fixedSize(horizontal: false, vertical: true)
            if let f = p.fit { FitLine(fit: f) }
            if let e = p.fitProblem, p.tabs.count == 1 { PanelNoteLine(text: PanelWords.join([DashWords.fitFailed, e]), level: .old) }
            if let s = p.suspect { Text(s).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2) }
            if m.low != nil { LowSpaceLine(store: store, mac: m).padding(.horizontal, -8) }
            if let e = store.actions.problem["here/\(m.id)"] { PanelNoteLine(text: e, level: .fast) }
            if p.isLive {
                VStack(alignment: .leading, spacing: 4) {
                    Text(say(p.agents.isEmpty ? "Home.hereNone" : "Home.here")).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                    VStack(alignment: .leading, spacing: 2) { ForEach(p.agents) { a in
                        ListRow(spoken: PanelWords.join([a.name, a.detail, a.memory])) { store.showAgent("\(m.id)/\(a.id)") } icon: { if let b = a.brands { ChatIcon(brands: b, size: 22) } }
                            name: { Text(a.name).font(.system(size: 13, weight: .medium)).lineLimit(1) } under: { Text(a.detail).lineLimit(1) }
                            end: { Text(a.memory).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit() }
                            .opacity(a.isWorking ? 1 : 0.7)
                    }.transition(.row) }.moves(Motion.move, value: p.agents.map(\.id)).padding(.horizontal, -8)
                }
            }
            if !p.accounts.isEmpty || p.signInAgain != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(MacsWords.signedIn(on: m.title)).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                    Flow(gap: 8) { ForEach(p.accounts) { a in AccountChip(account: a, mac: m.title) { store.show(account: a.id, meter: a.meter?.id) } } }
                    if let s = p.signInAgain { PanelNoteLine(text: s, level: .fast) }
                }
            }
        }
    }
    private var route: String {
        PanelWords.join([mac.isMe ? say("Settings.thisMac") : mac.isLive ? (mac.way.isEmpty ? say("Home.wayHome") : mac.way) : mac.way, mac.until])
    }
}
/// A provider signed in on this Mac: which one, whose account, and how much of its limit is used. Pressing it opens that account on the Providers page.
private struct AccountChip: View {
    let account: MacsPicture.Account, mac: String, press: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: press) {
            HStack(spacing: 8) {
                ProviderIcon(provider: account.provider, size: 20)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) { Text(account.provider.title).font(.system(size: 13, weight: .medium)); if let m = account.meter, m.current != nil { Text(m.said).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit() } }
                    if let w = account.whose { Text(w).font(ChartType.small).foregroundStyle(PanelLook.quiet).truncationMode(.middle).frame(maxWidth: 220, alignment: .leading).fixedSize() }
                }.lineLimit(1)
            }
                .padding(.horizontal, 10).frame(minHeight: 40).background(.primary.opacity(isUnder ? 0.1 : 0.05), in: .rect(cornerRadius: 8, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isUnder = $0 }.help(MacsWords.opensAccount(account.provider.title, mac) + "\n" + PanelWords.join([account.whose, account.line])).accessibilityHint(MacsWords.opensAccount(account.provider.title, mac))
    }
}
/// How busy it was: a figure for each measure, and the picked one along the period.
private struct DayCard: View {
    let period: BusyPicker
    let store: DashStore, picture: MacsPicture
    private static let shown: [MacsPicture.Measure] = [.cpu, .pressure, .gpu]
    var body: some View {
        let p = picture, extra = p.picked.flatMap { Self.shown.contains($0) ? nil : $0 }
        // Of a Mac that is away and left no readings, four dashes would say nothing.
        let hasFigures = p.isLive || p.line.isEnough || !p.dayRows.isEmpty
        Card(say("Home.day")) {
            if hasFigures { HStack(spacing: 4) {
                DayFigure(name: DashWords.working, value: p.isLive ? Figures.number(p.look?.working ?? 0) : "\u{2013}", isOn: p.picked == nil, line: p.line, cursor: store.macCursor) { store.pick(measure: nil) }
                ForEach(Self.shown + (extra.map { [$0] } ?? [])) { k in
                    let g = p.gauges.first { $0.id == k }
                    DayFigure(name: k.title, value: g?.known == true ? g!.value : "\u{2013}", isOn: p.picked == k, line: p.line, cursor: store.macCursor) { store.pick(measure: k) }.help(k.help)
                }
            }
            .padding(.horizontal, -8) }
            if p.line.isEnough { DayLineChart(line: p.line, name: p.picked?.title ?? DashWords.working, cursor: store.macCursor, height: 170) }
            else if p.problem == nil, !p.isLive { TileNote(MacsWords.noReadings) }
            if p.isPartial { TileNote(DashWords.partLeftOut) }
            if let e = p.problem { PanelNoteLine(text: PanelWords.join([DashWords.graphFailed, e]), level: .old) }
        } end: { period }
    }
}
/// The picked one follows the pointer along the chart.
private struct DayFigure: View {
    let name: String, value: String, isOn: Bool, line: DayLine, cursor: ChartCursor, press: () -> Void
    var body: some View {
        let at = isOn && line.isEnough ? cursor.at : nil
        MeasureTile(name: name, value: value, isOn: isOn, atPointer: at.map { (line.value(at: $0).map(line.words) ?? DashWords.notRead, line.time($0)) }, press: press)
    }
}
/// A measure with its figure. The one that is on is what the line shows.
private struct MeasureTile: View {
    let name: String, value: String, isOn: Bool; var atPointer: (value: String, time: String)?
    let press: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: press) {
            VStack(alignment: .leading, spacing: 1) {
                Text(atPointer?.value ?? value).font(ChartType.answer).monospacedDigit().foregroundStyle(isOn ? .primary : PanelLook.quiet)
                Text(atPointer?.time ?? name).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit()
            }
            .lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(isOn ? 0.07 : isUnder ? 0.04 : 0), in: .rect(cornerRadius: 8, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isUnder = $0 }.moves(Motion.quick, value: isOn)
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(value).accessibilityHint(DashWords.showsGraph).accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}
/// The rest of the Mac, one step deeper. All closed until somebody asks.
private struct MacParts: View {
    let store: DashStore, picture: MacsPicture
    var body: some View {
        let p = picture
        Card {
            VStack(alignment: .leading, spacing: 2) {
                part("drives", MacsWords.drives, Symbols.internalDrive, note: p.isLive ? p.lines.first { $0.id == p.look?.id }.map { MacsWords.freeOf($0.free) } : nil, isForced: store.place.drive != nil) {
                    if !p.storage.drives.isEmpty { DrivesTile(store: store, title: MacsWords.drives, drives: p.storage.drives, picture: p.storage, places: p.storage.places).id(p.look?.id) }
                    if !p.storage.shared.isEmpty { DrivesTile(store: store, title: MacsWords.network, drives: p.storage.shared, picture: p.storage) }
                }
                if p.isLive, !p.agents.isEmpty || !p.others.isEmpty || !p.left.isEmpty || !p.dayRows.isEmpty {
                    part("using", DashWords.using, "gauge.with.dots.needle.33percent", note: p.left.isEmpty ? nil : PanelWords.join([DashWords.leftGroup, p.leftMemory])) {
                        if !p.agents.isEmpty || !p.others.isEmpty { UsesTile(picture: p) }
                        if !p.left.isEmpty { Divider(); LeftTile(picture: p) }
                        if !p.dayRows.isEmpty {
                            Divider()
                            DayRows(finding: p.day.ready.finding, question: W.t("mac.question"), rows: p.dayRows, cursor: store.macCursor, picked: p.picked?.id ?? "agents", canPick: { $0 != "room" }) { id in
                                // The chart it opens in is far above, so the page goes there.
                                store.pick(measure: MacsPicture.Measure.rows.first { $0.id == id }); store.revealed = "busy"
                            }
                        }
                    }
                }
                part("tools", MacsWords.tools, "square.grid.2x2", note: p.tools.canCompare && !p.tools.differences.isEmpty ? MacsWords.differs(p.tools.differences.count) : nil, isForced: store.showsDifferences) { ToolsTile(store: store, picture: p.tools, mac: p.look?.title ?? MacsWords.everything) }
                if let g = p.github.first { part("github", MacsWords.github, Symbols.repository, note: PanelWords.join([g.who == MacsWords.github ? nil : g.who, g.fact]), needsPerson: g.needsPerson) { GitHubTile(picture: g) } }
                if p.isLive {
                    part("network", MacsWords.connection, "wifi", note: p.lines.first { $0.id == p.look?.id }?.connection) { ConnectionTile(store: store, picture: p.connection) }
                    part("works", DashWords.works, Symbols.confirmed, note: p.passes.isEmpty ? nil : DashWords.passes(p.passes.count)) { WorksTile(picture: p) }
                    part("about", DashWords.thisMac, "info.circle", note: nil) {
                        FactsTile(facts: p.facts)
                        if let a = p.awake { Divider(); AwakeTile(store: store, awake: a) }
                    }
                }
            }
            .padding(.horizontal, -8).padding(.vertical, -8)
        }
    }
    private func part<C: View>(_ id: String, _ title: String, _ symbol: String, note: String?, isForced: Bool = false, needsPerson: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        let isOpen = store.openParts.contains(id) || isForced
        return VStack(alignment: .leading, spacing: 0) {
            ListRow(spoken: PanelWords.join([title, note, isOpen ? DashWords.shownNow : DashWords.hiddenNow])) {
                Motion.run(Motion.move) { if isOpen { store.openParts.remove(id); if id == "drives" { store.pick(drive: nil) }; if id == "tools" { store.showsDifferences = false } } else { store.openParts.insert(id) } }
            } icon: { Image(systemName: symbol).foregroundStyle(PanelLook.quiet) } name: { Text(title) } under: { EmptyView() } end: {
                HStack(spacing: 8) { if let note { Text(note).font(ChartType.small).foregroundStyle(needsPerson ? PanelLook.text(.fast) : PanelLook.quiet).monospacedDigit().lineLimit(1) }; Image(systemName: Symbols.disclosure).imageScale(.small).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)) }
            }
            if isOpen { VStack(alignment: .leading, spacing: 14) { content() }.environment(\.openedPart, title).padding(.leading, 42).padding(.trailing, 8).padding(.top, 4).padding(.bottom, 14).transition(.opacity) }
        }
        // What was opened from elsewhere stays open when what opened it is changed inside.
        .onChange(of: isForced, initial: true) { if isForced { store.openParts.insert(id) } }
        .id("part.\(id)")
    }
}
/// How much disk a job needs. The helper answers for every Mac, and nothing is started.
private struct FitField: View {
    /// `clears`: whether it takes its answer away too. Not where that stands beside the answer.
    let store: DashStore, asked: Double?; var clears = true; let done: () -> Void
    @State private var text = ""
    private var value: Double? { Double(text.replacingOccurrences(of: ",", with: ".")).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
    var body: some View {
        HStack(spacing: 6) {
            Text(DashWords.spaceNeeded).foregroundStyle(PanelLook.quiet)
            TextField(DashWords.spaceNeeded, text: $text, prompt: Text("0")).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64).onSubmit(ask).accessibilityLabel(DashWords.spaceNeededSpoken)
            Text(say("MacsPage.gb")).foregroundStyle(PanelLook.quiet)
            Button(store.isFitting ? DashWords.checkingMacs : DashWords.checkMacs, action: ask).disabled(value == nil || store.isFitting)
            if asked != nil, clears { Button(DashWords.clear) { text = ""; store.clearFit(); done() } }
        }
        .font(PanelLook.note).controlSize(.small).help(DashWords.fitHelp).onAppear { if let asked { text = asked.formatted(.number.grouping(.never)) } }
    }
    private func ask() { if let value { store.checkFit(value); done() } }
}
private struct UsesTile: View {
    let picture: MacsPicture
    var body: some View {
        Tile(DashWords.using) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow { Text(DashWords.program); Text(DashWords.processor).gridColumnAlignment(.trailing).help(DashWords.oneCoreHelp); Text(DashWords.memoryColumn).gridColumnAlignment(.trailing); Text(DashWords.graphics).gridColumnAlignment(.trailing) }.font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                ForEach(picture.agents + picture.others) { UseRow(use: $0) }
            }
        }
    }
}
private struct UseRow: View {
    let use: MacsPicture.Use
    var body: some View {
        GridRow(alignment: .center) {
            HStack(spacing: 8) {
                if let b = use.brands { ChatIcon(brands: b, size: 20) }
                VStack(alignment: .leading, spacing: 1) { Text(use.name).lineLimit(1).truncationMode(.middle); if !use.detail.isEmpty { Text(use.detail).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1) } }
                Spacer(minLength: 0)
            }
            figure(use.cpu); figure(use.memory); figure(use.gpu)
        }
        .accessibilityElement(children: .combine)
    }
    private func figure(_ s: String) -> some View { Text(s).foregroundStyle(s == DashWords.unknown ? PanelLook.quiet : .primary).fixedSize() }
}
private struct FactsTile: View {
    let facts: [MacsPicture.Fact]
    var body: some View {
        Tile(DashWords.thisMac) {
            ForEach(facts) { f in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) { Text(f.id).foregroundStyle(PanelLook.quiet); Spacer(minLength: 8); Text(f.value).foregroundStyle(f.level > .calm ? PanelLook.text(f.level) : f.level == .old ? PanelLook.quiet : .primary).multilineTextAlignment(.trailing) }
                    if let d = f.detail { Text(d).font(PanelLook.note).foregroundStyle(f.level > .calm ? PanelLook.text(f.level) : PanelLook.quiet).frame(maxWidth: .infinity, alignment: .trailing).multilineTextAlignment(.trailing) }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
private struct LeftTile: View {
    let picture: MacsPicture
    var body: some View {
        Tile(DashWords.leftGroup, note: picture.leftMemory) {
            ForEach(picture.left) { l in
                HStack(spacing: 10) {
                    if let b = l.brands { ChatIcon(brands: b, size: 20) } else { Image(systemName: Symbols.settings).frame(width: 20) }
                    VStack(alignment: .leading, spacing: 1) { Text(l.name).lineLimit(1); Text(l.detail).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1) }
                    Spacer(minLength: 8); Text(l.memory).foregroundStyle(l.memory == DashWords.unknown ? PanelLook.quiet : .primary)
                }
                .accessibilityElement(children: .combine)
            }
        } end: { CopyText(title: DashWords.copyForAgent, help: DashWords.copyForAgentHelp, text: picture.leftRequest) }
    }
}
/// Says "Copied" for a moment, in the same width, so nothing beside it moves.
struct CopyText: View {
    let title: String, help: String, text: String; var isSmall = true
    @State private var copied: Task<Void, Never>?
    @State private var worked: Bool?
    var body: some View {
        Button {
            NSPasteboard.general.clearContents(); worked = NSPasteboard.general.setString(text, forType: .string); copied?.cancel()
            copied = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { worked = nil } }
        } label: { ZStack { Text(title).opacity(worked == nil ? 1 : 0); Label(DashWords.copied, systemImage: Symbols.chosen).opacity(worked == true ? 1 : 0); Text(DashWords.copyFailed).opacity(worked == false ? 1 : 0) } }
            .controlSize(isSmall ? .small : .regular).help(help).accessibilityLabel(worked.map { $0 ? DashWords.copied : DashWords.copyFailed } ?? title)
    }
}
private struct AwakeTile: View {
    let store: DashStore, awake: MacsPicture.Awake
    var body: some View {
        Tile(DashWords.keptAwake, part: awake.isAwake ? .awake : .awakeOff, note: awake.isAwake ? DashWords.awakeOn : DashWords.awakeOff) {
            ForEach(awake.rows) { r in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) { Text(r.title).lineLimit(2); Text(r.detail).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                    if r.canEnd { Button(DashWords.endRequest) { store.release(r.id) }.controlSize(.small).disabled(store.actions.busy.contains("hold/\(r.id)")).accessibilityLabel("\(DashWords.endRequest), \(r.title)").help(DashWords.endRequestHelp) }
                }
                if let e = store.actions.problem["hold/\(r.id)"] { PanelNoteLine(text: e, level: .fast) }
            }
            if let n = awake.note { PanelNoteLine(text: n, level: .fast) }
        } end: { SmallLink(PanelWords.settings) { store.openSettings("awake") } }
    }
}
/// What an agent can and cannot do on this Mac, with what to do about each no.
private struct WorksTile: View {
    let picture: MacsPicture
    @State private var showsAll = false
    var body: some View {
        let p = picture
        Tile(DashWords.works, note: p.checkedAt.map(DashWords.checked)) {
            if p.fails.isEmpty, p.passes.isEmpty { TileNote(DashWords.notChecked) }
            else if p.fails.isEmpty { TileNote(DashWords.allWork) }
            ForEach(p.fails) { CheckRow(check: $0) }
            if !p.passes.isEmpty { Disclosure(title: DashWords.passes(p.passes.count), isOpen: $showsAll); if showsAll { ForEach(p.passes) { CheckRow(check: $0) }.transition(.row) } }
        }
        .help(DashWords.worksNote)
    }
}
private struct CheckRow: View {
    let check: MacsPicture.Check
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: check.answer == .yes ? Symbols.confirmed : check.answer == .no ? Symbols.warning : Symbols.unknown).foregroundStyle(check.answer == .no ? Color.orange : PanelLook.quiet).frame(width: 20, height: 18)
                .accessibilityLabel(check.answer == .yes ? DashWords.worksHere : check.answer == .no ? DashWords.doesNotWork : DashWords.notConfirmed)
            VStack(alignment: .leading, spacing: 1) {
                Text(check.title); Text(check.why).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                if let n = check.next { Text(n).font(PanelLook.note).textSelection(.enabled) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
