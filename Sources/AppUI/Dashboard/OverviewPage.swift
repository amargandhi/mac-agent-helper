import SwiftUI
import HelperCore

/// A request comes before live work and limits. The only history here is the context for today’s count.
struct OverviewPage: View {
    @Bindable var store: DashStore
    @State private var allAgents = false
    var body: some View {
        let p = store.overview
        VStack(spacing: 0) {
            if allAgents {
                DashScroll(widest: 900) {
                    Button(DashWords.overview, systemImage: "chevron.backward") { allAgents = false }.buttonStyle(.plain)
                    LiveAgents(store: store, picture: p, showAll: nil)
                }.background(Look.ground)
            } else {
                ScrollViewReader { reader in
                    DashScroll { OverviewContent(store: store, picture: p) { allAgents = true } }
                        .background(Look.ground)
                        .onChange(of: store.reviewed, initial: true) { if let k = store.reviewed?.first { reader.scrollTo(k, anchor: .center) } }
                        // Opened from the panel, the agent is brought into sight with what is known of it.
                        .onChange(of: store.place.agent, initial: true) { if let a = $1 { withAnimation(Motion.move) { reader.scrollTo(a) } } }
                }
            }
        }
        .monospacedDigit()
        .background { LiveWatch(store: store, macs: p.macs, part: .now) }
        .transaction { if store.model.isPreview { $0.animation = nil; $0.disablesAnimations = true } }
        .onExitCommand { if store.detail != nil { store.pick(agent: nil) } else { allAgents = false } }
        .onChange(of: store.reviewed) { if store.reviewed != nil { allAgents = false } }
        .onChange(of: store.model.panel) { store.draw() }
        .onChange(of: store.model.notices.review, initial: true) { if let r = store.model.notices.review { store.show(r) } }
    }
}

struct OverviewContent: View {
    let store: DashStore, picture: OverviewPicture
    let showAgents: () -> Void
    var body: some View {
        let p = picture
        VStack(alignment: .leading, spacing: 16) {
            if !p.needs.isEmpty || !store.reviewSnoozed.isEmpty {
                NeedsCard(store: store, needs: p.needs, snoozed: p.snoozed)
                Divider()
            }
            TwoParts(least: 615, share: 0.38, gap: 32, isEven: false) {
                LiveAgents(store: store, picture: p, showAll: showAgents)
                LiveLimits(store: store, picture: p)
            }
            if p.needs.isEmpty, store.reviewSnoozed.isEmpty {
                if !p.snoozed.isEmpty { NeedsCard(store: store, needs: [], snoozed: p.snoozed) }
                if !store.reviewNotes.isEmpty { QuietLine(text: PanelWords.join([DashWords.fromNotification] + store.reviewNotes)) }
            }
            if !p.unread.isEmpty { QuietLine(text: p.unread) }
            if let u = store.actions.undo { UndoLine(store: store, undo: u) }
            Divider()
            Held(cursor: store.workCursor, value: p.work) { work in
                OverviewUsage(store: store, work: work)
            }
            Divider()
            OverviewMacs(store: store, picture: p)
            if let l = p.saving { SavingStrip(store: store, line: l, isPlain: false).font(ChartType.small).padding(.horizontal, 8) }
        }
        .moves(Motion.move, value: p.needs.map(\.id))
    }
}

private struct QuietLine: View {
    let text: String
    var body: some View { Text(text).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8) }
}
private struct UndoLine: View {
    let store: DashStore, undo: PanelActions.Undo
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(undo.words).foregroundStyle(PanelLook.quiet)
                if undo.request != nil { Button(PanelWords.undo) { store.actions.undoLast() }.controlSize(.small).disabled(store.actions.busy.contains("undo")) }
            }
            if let e = store.actions.problem["undo"] { PanelNoteLine(text: e, level: .fast) }
        }
        .padding(.horizontal, 2)
    }
}
/// One question in full, with what can be done about it. The one a notification was about is picked.
private struct RequestRow: View {
    let store: DashStore, item: PanelPicture.Item
    var body: some View {
        let i = item, isPicked = store.reviewed?.first == i.key && !i.key.isEmpty
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    OverviewLabel("request/\(i.row)", i.text, .body.weight(.medium)).textSelection(.enabled)
                    Text(PanelWords.join([i.head, i.until])).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                }
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    // Where it was asked is where it is answered. Without a place to open there is only Clear.
                    let opens = opens(i)
                    if let opens { Button(opens.title, action: opens.go) } else { Button(PanelWords.clearItem) { store.actions.clear(i) }.help(DashWords.clearHelp) }
                    Menu {
                        if opens != nil { Button(PanelWords.clearItem) { store.actions.clear(i) } }
                        Button(PanelWords.snooze) { store.actions.snooze(i) }
                        if let m = i.mac { Button(DashWords.showMac(store.overview.macs.first { $0.id == m }?.title ?? m)) { store.open(mac: m) } }
                    } label: { MoreDots() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(say("Settings.more.moreFor", i.text)).help(PanelWords.more)
                }
                .disabled(store.actions.busy.contains(i.row))
            }
            if let e = store.actions.problem[i.row] { PanelNoteLine(text: e, level: .fast) }
        }
        .padding(8).background { if isPicked { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.tint.opacity(0.14)).padding(.leading, -34) } }.padding(-8).zIndex(-1)
        .accessibilityElement(children: .contain).accessibilityAddTraits(isPicked ? .isSelected : []).id(i.key.isEmpty ? i.row : i.key)
    }
    private func opens(_ i: PanelPicture.Item) -> (title: String, go: () -> Void)? {
        if case .openAgent(_, let host)? = i.app { return (PanelWords.openApp(host), { store.fix(i.app!) }) }
        return i.chat.map { id in (DashWords.openChat, { store.showChat(id) }) }
    }
}
struct MoreDots: View {
    @State private var isUnder = false
    var body: some View { Image(systemName: "ellipsis").font(.system(size: 14)).foregroundStyle(isUnder ? .primary : PanelLook.quiet).frame(width: 28, height: 28).background(.primary.opacity(isUnder ? 0.08 : 0), in: .rect(cornerRadius: 7, style: .continuous)).contentShape(.rect).onHover { isUnder = $0 } }
}

/// The first thing that needs the person. The others wait behind one button, and what was put off behind another.
struct NeedsCard: View {
    let store: DashStore, needs: [OverviewPicture.Need], snoozed: [PanelPicture.Item]
    @State private var isOpen = false
    @State private var showsLater = false
    var body: some View {
        let picked = store.reviewed?.first, first = needs.first { $0.item?.key == picked && picked != nil } ?? needs.first, rest = needs.filter { $0.id != first?.id }
        // One that a notification was about is there at once.
        let near = store.reviewSnoozed, later = snoozed.filter { s in !near.contains { $0.row == s.row } }, notes = store.reviewNotes
        let questions = Self.questions(needs, first: first, expanded: isOpen, visible: store.isSeen)
        if first == nil, near.isEmpty {
            VStack(alignment: .leading, spacing: 8) { laterButton(later); if showsLater { VStack(alignment: .leading, spacing: 16) { ForEach(later, id: \.row, content: put) }.transition(.row) } }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 16) {
                    if let first { row(first) }
                    ForEach(near, id: \.row, content: put)
                    if isOpen { ForEach(rest) { row($0) }.transition(.row) }
                    if showsLater { ForEach(later, id: \.row, content: put).transition(.row) }
                    if !rest.isEmpty || !later.isEmpty {
                        HStack(spacing: 16) {
                            if !rest.isEmpty { SmallLink(isOpen ? say("Home.needsLess") : say("Home.needs", rest.count)) { Motion.run(Motion.move) { isOpen.toggle() } } }
                            if !later.isEmpty { laterButton(later) }
                        }
                        .padding(.leading, 34)
                    }
                    if !notes.isEmpty { Text(PanelWords.join([DashWords.fromNotification] + notes)).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.leading, 34) }
                }
                if let h = store.failedToOpen { PanelNoteLine(text: "\(PanelWords.appNotOpened(h)). \(DashWords.chooseChat)", level: .fast) }
            }
            .task(id: questions) { await store.chats.nameQuestions(questions) }
        }
    }
    static func questions(_ needs: [OverviewPicture.Need], first: OverviewPicture.Need?, expanded: Bool, visible: Bool) -> Set<String> {
        guard visible else { return [] }
        return Set(needs.compactMap { need in
            guard expanded || need.id == first?.id, let chat = need.chat, chat.isAsking, chat.isUntitled else { return nil }
            return chat.id
        })
    }
    private func laterButton(_ l: [PanelPicture.Item]) -> some View { SmallLink(showsLater ? PanelWords.hideSnoozed : PanelWords.showSnoozed(l.count)) { Motion.run(Motion.move) { showsLater.toggle() } } }
    private func sign(_ i: Image, _ c: Color) -> some View { i.font(.system(size: 15)).foregroundStyle(c).frame(width: 24, height: 18).accessibilityHidden(true) }
    private func put(_ i: PanelPicture.Item) -> some View { HStack(alignment: .top, spacing: 10) { sign(Image(systemName: "moon.zzz"), PanelLook.quiet); RequestRow(store: store, item: i) }.accessibilityElement(children: .contain) }
    private func row(_ o: OverviewPicture.Need) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let a = o.alert {
                sign(a.part.map { Image(part: $0) } ?? Image(symbol: a.symbol), a.level == .critical ? .red : .orange).modifier(Arriving(isNew: store.arrived.contains(a.id)) { store.played(a.id) })
                if let i = o.item { RequestRow(store: store, item: i) } else {
                    VStack(alignment: .leading, spacing: 4) { Text(a.title).font(.system(size: 13, weight: .medium)); ForEach(a.lines, id: \.self) { Text($0).font(ChartType.small).foregroundStyle(PanelLook.quiet) } }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    if a.fix == .dashboard { if a.mac != nil { Button(a.button) { store.show(a) } } } else if a.fix != .read { Button(a.button) { store.fix(a.fix) } }
                }
            } else if let l = o.chat {
                sign(Image(symbol: Symbols.question), .orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(l.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    Text(PanelWords.join([l.result, l.isUntitled ? nil : l.project, l.mac, l.when])).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit()
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(DashWords.openChat) { store.showChat(l.id) }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct OverviewLink: View {
    let title: String, action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                OverviewLabel("heading/\(title)", title, .headline)
                Image(systemName: "chevron.forward").font(ChartType.small).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
            }.frame(minHeight: 32).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(.isHeader)
    }
}

#if DEBUG
/// Only a layout test installs this. A scrolling page's own size cannot reveal a clipped label.
@MainActor final class OverviewProbe {
    var labels: [String: (frame: CGRect, value: String, font: Font)] = [:]
}
extension EnvironmentValues { @Entry var overviewProbe: OverviewProbe? = nil }
#endif

private struct OverviewLabel: View {
    let value: String, font: Font
    #if DEBUG
    let id: String
    @Environment(\.overviewProbe) private var probe
    #endif
    init(_ id: @autoclosure () -> String, _ value: String, _ font: Font = ChartType.small) {
        self.value = value; self.font = font
        #if DEBUG
        self.id = id()
        #endif
    }
    var body: some View {
        let label = Text(value).font(font).fixedSize(horizontal: false, vertical: true)
        #if DEBUG
        if let probe {
            label.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("overview")) }) {
                probe.labels[id] = ($0, value, font)
            }
        } else { label }
        #else
        label
        #endif
    }
}

private struct LiveAgents: View {
    @Bindable var store: DashStore
    let picture: OverviewPicture
    let showAll: (() -> Void)?
    var body: some View {
        let p = picture, roster = LiveRoster(p, store.model.liveWork, selected: store.place.agent)
        let all = roster.active + (store.showsIdle ? roster.idle : [])
        let rows = showAll == nil ? all : Self.first(4, of: all, with: store.place.agent)
        // What has only just started has no project yet, and takes the room that is left.
        let new = showAll == nil ? roster.new : Array(roster.new.prefix(4 - rows.count))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let showAll { OverviewLink(title: PanelWords.agents, action: showAll) }
                else { Text(PanelWords.agents).font(.headline).accessibilityAddTraits(.isHeader) }
                Spacer()
                Menu {
                    Button(ChatWords.openHistory) { store.go(.chats) }
                    Button(DashWords.allActivity) { store.go(.activity) }
                    if !roster.idle.isEmpty { Toggle(DashWords.showIdle(roster.idle.count), isOn: $store.showsIdle) }
                } label: { MoreDots() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(say("Settings.more.moreFor", PanelWords.agents)).help(PanelWords.more)
            }.frame(height: 32)
            if rows.isEmpty, new.isEmpty {
                Button(p.knowsAgents && p.macs.allSatisfy(\.isLive) ? DashWords.noAgents : PanelWords.activityUnknown) { store.go(.chats) }
                    .buttonStyle(QuietPress())
            }
            ChosenRows(chosen: store.place.agent, spacing: 4) {
                ForEach(rows) { a in
                    let chosen = store.place.agent == a.id
                    let project = a.project.map { Text.safe($0, max: 60) }
                    VStack(alignment: .leading, spacing: 0) {
                        ListRow(isChosen: chosen, spoken: PanelWords.join([a.name, a.doing, project, a.route, a.mac, a.time.isEmpty ? nil : say("Home.runningFor", a.time)])) {
                            store.pick(agent: chosen ? nil : a.id)
                        } icon: { ChatIcon(brands: a.brands, size: 20) }
                        name: { OverviewLabel("agent/\(a.id)", a.name, .body.weight(.medium)) }
                        under: { OverviewLabel("doing/\(a.id)", PanelWords.join([project, a.doing, p.macs.count > 1 ? a.mac : nil])).foregroundStyle(a.state == .waiting ? Look.warnText : PanelLook.quiet) }
                        end: { OverviewLabel("time/\(a.id)", a.time).foregroundStyle(PanelLook.quiet).fixedSize() }
                        .help(PanelWords.join([a.route, a.doing, a.mac]))
                        if let d = store.detail, d.id == a.id { RunMore(store: store, detail: d).transition(.opacity) }
                    }.id(a.id)
                }
            }.padding(.horizontal, -8).moves(Motion.move, value: rows.map(\.id) + [store.detail?.id ?? ""])
            ForEach(new) { a in
                HStack(spacing: 8) {
                    Image(systemName: "terminal").frame(width: 20).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        OverviewLabel("agent/\(a.id)", a.name, .body.weight(.medium))
                        if p.macs.count > 1 { OverviewLabel("doing/\(a.id)", a.mac).foregroundStyle(PanelLook.quiet) }
                    }
                }.frame(minHeight: 40).accessibilityElement(children: .combine)
            }
            if let showAll, all.count + roster.new.count > rows.count + new.count {
                SmallLink(PanelWords.showAll(all.count + roster.new.count, PanelWords.allAgents), action: showAll)
            }
        }
    }
}

extension LiveAgents {
    /// The first few. The one that is picked is always among them, since what is known of it opens under its row.
    static func first(_ n: Int, of all: [DashAgent], with picked: String?) -> [DashAgent] {
        guard let i = all.firstIndex(where: { $0.id == picked }), i >= n else { return Array(all.prefix(n)) }
        return all.prefix(n - 1) + [all[i]]
    }
}

/// Use the full list from the panel, before either view applies a row limit.
enum OverviewLimits {
    /// Used, or left when the person chose that: the same direction as the menu and the page of the accounts.
    static func words(_ used: Double?, isLeft: Bool) -> String {
        used.map { isLeft ? PanelWords.left(PanelWords.percent(100 - $0)) : PanelWords.used(PanelWords.percent($0)) } ?? DashWords.unknown
    }
    /// When live figures were read that the account has been used since. An old reading says its time at every limit.
    static func aged(_ a: PanelPicture.Account) -> String? { a.isOld ? nil : a.readAt }
    /// What stands where an account has no figure. The time of an old reading says why; a live one has a time as well while it is behind, and that does not.
    static func missing(_ a: PanelPicture.Account) -> String { (a.isOld ? a.readAt : nil) ?? a.note ?? PanelWords.limitsUnknown }
    /// Either ordinary limit can stop work. An extra allowance cannot.
    static func ordered(_ rows: [PanelPicture.Account]) -> [PanelPicture.Account] {
        func rank(_ row: PanelPicture.Account) -> (Double, Date) {
            let ordinary = row.meters.filter { $0.id == "5h" || $0.id == "week" }
            let limits = ordinary.isEmpty ? row.meters : ordinary
            guard let used = limits.compactMap(\.current).max() else { return (.infinity, .distantFuture) }
            return (used, limits.filter { $0.current == used }.compactMap(\.to).min() ?? .distantFuture)
        }
        return rows.map { (rank($0), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }
    static func meters(_ account: PanelPicture.Account) -> [PanelPicture.Meter] {
        let row = AccountsPicture.Row(account: account, line: nil)
        guard let main = row.meter else { return [] }
        let others = account.meters.filter { $0.id != main.id }
        let second = others.first(where: { $0.id == "5h" }) ?? row.stop ?? others.first
        let pair: [PanelPicture.Meter?] = main.id == "5h" ? [main, second] : [second, main]
        let meters = pair.compactMap { $0 }
        return meters.contains { $0.current != nil } ? meters : []
    }
}

private struct LiveLimits: View {
    let store: DashStore, picture: OverviewPicture
    var body: some View {
        let rows = store.isSeen ? picture.limitRows : [], isLeft = picture.isLeft
        VStack(alignment: .leading, spacing: 8) {
            OverviewLink(title: PanelWords.accounts) { store.go(.limits) }.help(DashWords.showAccounts)
            if rows.isEmpty {
                let phase = picture.accounts
                Button(phase == .reading ? PanelWords.checkingAccounts : phase == .noAccounts ? PanelWords.noAccounts : PanelWords.statusUnknown) { store.go(.limits) }
                    .buttonStyle(QuietPress())
            }
            ForEach(rows.prefix(4)) { a in
                let meters = OverviewLimits.meters(a)
                if meters.isEmpty {
                    TileButton(action: { store.show(account: a.id) }) {
                        HStack(spacing: 7) {
                            ProviderIcon(provider: a.provider).accessibilityHidden(true)
                            OverviewLabel("account/\(a.id)", a.name, .body.weight(.medium))
                            Spacer(minLength: 4)
                            OverviewLabel("unknown/\(a.id)", OverviewLimits.missing(a))
                        }.foregroundStyle(PanelLook.quiet).frame(minHeight: 32)
                    }.accessibilityLabel(PanelWords.join([a.provider.title, a.name, OverviewLimits.missing(a)]))
                } else {
                    TwoParts(least: 315, share: 0.31, gap: 12, isEven: false) {
                        TileButton(action: { store.show(account: a.id) }) {
                            HStack(spacing: 7) {
                                ProviderIcon(provider: a.provider).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 1) {
                                    OverviewLabel("account/\(a.id)", a.name, .body.weight(.medium))
                                    if let aged = OverviewLimits.aged(a) { OverviewLabel("aged/\(a.id)", aged).foregroundStyle(PanelLook.quiet) }
                                }
                            }.frame(minHeight: 40)
                        }.accessibilityLabel(PanelWords.join([a.provider.title, a.name, OverviewLimits.aged(a)])).help(a.name)
                        HStack(spacing: 18) {
                            ForEach(meters) { m in
                                LimitReading(account: a, meter: m, isLeft: isLeft) { store.show(account: a.id, meter: m.id) }
                            }
                        }
                    }
                }
            }
            if rows.count > 4 {
                SmallLink(PanelWords.showAll(rows.count, PanelWords.allAccounts)) { store.go(.limits) }
            }
        }
    }
}

private struct LimitReading: View {
    /// `isLeft`: the person chose to see what is left. The same everywhere.
    let account: PanelPicture.Account, meter: PanelPicture.Meter, isLeft: Bool, action: () -> Void
    var body: some View {
        let m = meter, used = m.current
        let amount = OverviewLimits.words(used, isLeft: isLeft)
        let reset = m.lastRead ?? (account.isOld ? account.readAt : nil) ?? m.resets ?? say("Dash.resetUnknown")
        TileButton(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    OverviewLabel("period/\(account.id)/\(m.id)", m.name).foregroundStyle(PanelLook.quiet)
                    Spacer(minLength: 0)
                    OverviewLabel("share/\(account.id)/\(m.id)", amount, ChartType.small.weight(.medium)).fixedSize()
                }
                if let used { LimitBar(used: used / 100, colour: m.hue.solid, even: m.elapsed.map { $0 / 100 }, isLeft: isLeft) }
                OverviewLabel("reset/\(account.id)/\(m.id)", reset).foregroundStyle(PanelLook.quiet)
            }.font(ChartType.small).frame(minHeight: 40)
        }.accessibilityLabel(PanelWords.join([account.name, m.title, amount, reset]))
    }
}

/// A count may still be useful while hours are missing. A flat line would imply no work.
struct OverviewTokens: Equatable {
    var total: Int?, partial = false, canPlot = false
    init() {}
    init(_ report: UsageReport?, now: Date, calendar: Calendar = .current) {
        guard let report, calendar.isDate(report.to, inSameDayAs: now),
              report.query.range != .today || report.from == calendar.startOfDay(for: now) else {
            return
        }
        var next = report.from
        let covered = report.bars.allSatisfy { bar in
            defer { next = bar.to }
            return bar.counted && bar.from == next && bar.to > bar.from
        }
        partial = (report.adding ?? 0) > 0 || !covered || report.bars.isEmpty || next < report.to
        let n = report.total.tokens.total
        total = n > 0 || !partial ? n : nil
        canPlot = !partial && report.bars.allSatisfy { bar in
            bar.parts.reduce(0) { $0 + $1.figures.tokens.total } == bar.figures.tokens.total
        }
    }
    var label: String? { total.map { PanelWords.join([PanelWords.tokens($0), partial ? DashWords.partCounted : nil]) } }
}

/// Match the local clock, even on a 23 or 25 hour day. Only the current hour
/// is estimated, in proportion to the part of it that has elapsed.
struct OverviewDay: Equatable {
    var tokens = OverviewTokens()
    init() {}
    var today: Int? { tokens.total }
    var partial: Bool { tokens.partial }
    var usual: Int?, byNow = false, estimated = false

    init(today report: UsageReport?, week: UsageReport?, now: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: now)
        tokens = OverviewTokens(report, now: now, calendar: calendar)
        guard let week, (week.adding ?? 0) == 0, (report?.adding ?? 0) == 0,
              calendar.isDate(week.to, inSameDayAs: now) else { return }
        let at = tokens.total == nil ? now : report?.to ?? now
        let hour = calendar.component(.hour, from: at)
        let elapsed = calendar.dateInterval(of: .hour, for: at).map { at.timeIntervalSince($0.start) } ?? 0
        var days: [Int] = [], matches: [Int] = []
        var day: DateInterval?, next = week.from, sum = 0, complete = true, matched = false
        for bar in week.bars where bar.to <= start {
            if bar.from >= (day?.end ?? .distantPast) {
                day = calendar.dateInterval(of: .day, for: bar.from)
                complete = day?.start == bar.from; sum = 0; next = bar.from; matched = false
            }
            guard complete, bar.from == next, bar.to > bar.from else { complete = false; continue }
            let n = bar.figures.tokens.total
            if week.hourly, !matched, calendar.component(.hour, from: bar.from) == hour,
               bar.to.timeIntervalSince(bar.from) == 3600, bar.counted || elapsed == 0 {
                matches.append(sum + Int((Double(n) * (elapsed / 3600)).rounded()))
                matched = true
            }
            guard bar.counted else { complete = false; continue }
            next = bar.to; sum += n
            if next == day?.end { days.append(sum) }
        }
        byNow = matches.count >= 3
        estimated = byNow && elapsed > 0
        var totals = byNow ? matches : days
        guard totals.count >= 3 else { return }
        totals.sort()
        let low = totals[(totals.count - 1) / 2], high = totals[totals.count / 2]
        usual = low + (high - low) / 2
    }
}

private struct OverviewUsage: View {
    let store: DashStore, work: WorkPicture
    var body: some View {
        let day = work.day, tokens = work.reading, failed = work.failed
        let chart = (work.measure == .chats || tokens.canPlot) && RunningChart.isEnough(work.lines)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                OverviewLink(title: DashWords.usage) { usage(work.span) }
                Spacer(minLength: 0)
                if chart { ReplayButton(cursor: store.workCursor) }
                if work.chats != nil || work.isRead {
                    if work.canDrawChats {
                        Picker(DashWords.measure, selection: Binding(get: { work.measure }, set: { store.workMeasure = $0 })) {
                            Text(DashWords.tokens).tag(WorkPicture.Measure.tokens)
                            Text(say("Chat.chatsMeasure")).tag(WorkPicture.Measure.chats)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Picker(DashWords.period, selection: Binding(get: { work.span }, set: { store.workSpan = $0 })) {
                        ForEach(WorkPicture.Span.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }.controlSize(.small)
            if !failed.isEmpty { QuietLine(text: PanelWords.join([DashWords.usageFailed, PanelWords.list(failed.map(\.title))])) }
            TwoParts(least: 580, share: 0.31, gap: 32, isEven: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if !work.isRead, work.chats == nil {
                        if work.isWaiting { Text(DashWords.counting).foregroundStyle(PanelLook.quiet) }
                        else if failed.isEmpty {
                            Button(PanelWords.noReadings) { usage(.today) }.buttonStyle(QuietPress())
                        }
                    } else {
                        WorkFigure(work: work, open: { usage($0) }, history: history)
                    }
                    if tokens.total != nil || work.chats != nil {
                        WorkLegend(work: work, cursor: store.workCursor, chart: chart, tokens: tokens,
                                   open: { usage(work.span, provider: $0) }, history: history)
                    }
                }
                if chart {
                    OverviewGraph(work: work, cursor: store.workCursor, finding: finding)
                } else if work.isWaiting {
                    // The page does not move when the first answer comes.
                    PlotRules(marks: [.init(y: 0), .init(y: 0.5), .init(y: 1)]).frame(height: OverviewGraph.height).padding(.bottom, 22).accessibilityHidden(true)
                }
            }
        }
    }

    private var finding: String {
        let values = work.lines.map { "\($0.name) \(work.figure($0.total))" }.joined(separator: ", ")
        return PanelWords.join([work.span.title, values])
    }

    private func usage(_ span: WorkPicture.Span, provider: RunningLine? = nil) {
        store.go { p in
            p.part = .tokens; p.range = span == .today ? .today : .days7; p.day = nil
            p.group = provider == nil ? .provider : .project
            p.filters = provider.map { [UsageFilter(group: .provider, id: $0.id, title: $0.name)] } ?? []
        }
    }
    private func history() {
        store.go { p in p.part = .chats; p.scope = .titles; p.runs = []; p.chats = ChatQuery(span: work.span == .today ? .day : .week) }
    }
}

/// A small running chart with its key in the left column. Only name a line
/// beside its true end, never move a label towards a neighbouring line.
struct OverviewGraph: View {
    let work: WorkPicture, cursor: ChartCursor, finding: String
    static let height: CGFloat = 156
    private var height: CGFloat { Self.height }
    @Environment(\.displayScale) private var displayScale

    static func clearEnds(_ y: [CGFloat]) -> [Int] {
        y.indices.filter { i in !y.indices.contains { j in i != j && abs(y[i] - y[j]) < 20 } }
    }

    var body: some View {
        let lines = work.lines, counts = work.measure == .chats
        let scale = RunningChart.scale(lines.map(\.total).max() ?? 1, height: height, isCount: counts)
        let rules = (0...scale.steps).map { k in
            let y = Double(k) / Double(scale.steps)
            return PlotMark(y: y, text: work.figure(scale.top * y))
        }
        let gutter = PlotRules.gutter(rules)
        let y = lines.map { CGFloat(1 - $0.total / scale.top) * height }
        let ends = Self.clearEnds(y)
        let room = (ends.map { ChartType.width(lines[$0].name) }.max() ?? 0) + 14
        GeometryReader { g in
            let names = !ends.isEmpty && g.size.width - gutter - room >= 320
            let width = max(1, g.size.width - gutter - (names ? room : 0))
            VStack(spacing: 6) {
                plot(rules, top: scale.top, width: width, gutter: gutter)
                    .overlay(alignment: .topLeading) {
                        if names, !cursor.replay.isOn {
                            ForEach(ends, id: \.self) { i in
                                OverviewLabel("end/\(lines[i].id)", lines[i].name)
                                    .foregroundStyle(PanelLook.quiet).fixedSize()
                                    .offset(x: width + 12, y: y[i] - 7).accessibilityHidden(true)
                            }
                        }
                    }
                axis(width)
            }.padding(.leading, gutter)
        }.frame(height: height + 22)
    }

    private func plot(_ rules: [PlotMark], top: Double, width: CGFloat, gutter: CGFloat) -> some View {
        let lines = work.lines, stops = Set(lines.flatMap { $0.points.map(\.x) }).sorted()
        let runs = lines.map { line in line.drawn.map { UnitPoint2(x: $0.x, y: $0.y / top) } }
        return ZStack(alignment: .topLeading) {
            ForEach(rules.indices, id: \.self) { i in
                let mark = rules[i], y = PlotRules.top(mark.y, in: height, scale: displayScale)
                Rectangle().fill(.primary.opacity(mark.y == 0 ? 0.16 : 0.09))
                    .frame(width: width, height: 1 / displayScale).offset(y: y)
                Text(mark.text).font(ChartType.axis).foregroundStyle(PanelLook.quiet).fixedSize()
                    .offset(x: -gutter, y: y - 7)
            }
            ReplayPlot(cursor: cursor, heads: {
                lines.indices.map { ReplayHead(runs: [runs[$0]], colour: lines[$0].colour) }
            }, label: work.time) {
                ZStack {
                    ForEach(lines.indices, id: \.self) { i in
                        let ink = lines[i].colour
                        SmoothLine(runs[i], isArea: true)
                            .fill(LinearGradient(colors: [ink.opacity(0.16), ink.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    }
                    ForEach(lines.indices.reversed(), id: \.self) { i in
                        SmoothLine(runs[i]).stroke(lines[i].colour, style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    }
                }.modifier(Uncovers(id: "home.work"))
            }
            OverviewPoints(lines: lines, cursor: cursor, top: top)
        }
        .frame(width: width, height: height)
        .modifier(ChartInput(cursor: cursor, stops: stops, marks: work.ticks.map(\.x),
                             question: say(work.measure == .tokens ? "Home.question" : "Home.questionChats"),
                             finding: finding, say: { x in
            PanelWords.join([work.time(x)] + lines.map { "\($0.name) \(work.figure($0.reading(at: x)))" })
        }, sayRange: nil, track: ReplayTrack(stops: stops)))
        .moves(value: lines)
    }

    private func axis(_ width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(work.ticks, id: \.x) { tick in
                let w = ChartType.width(tick.text), x = min(max(0, tick.x * width - w / 2), max(0, width - w))
                Text(tick.text).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize().clearsHead(cursor).offset(x: x)
            }
        }.frame(width: width, height: 16, alignment: .topLeading).headRoom().accessibilityHidden(true)
    }
}

/// Hover moves just the points and the key. The curves do not depend on the pointer.
private struct OverviewPoints: View {
    let lines: [RunningLine], cursor: ChartCursor, top: Double
    var body: some View {
        GeometryReader { g in
            if !cursor.replay.isOn {
                let at = cursor.pointed ?? 1
                let points = lines.map { $0.points.last { $0.x <= at + 1e-9 } }
                let rings = EndDot.rings(points.map { $0.map { (1 - $0.y / top) * g.size.height } })
                if cursor.pointed != nil, let x = points.compactMap({ $0?.x }).max() {
                    Rectangle().fill(ChartInk.aim.opacity(0.5)).frame(width: 1).offset(x: x * g.size.width)
                }
                ForEach(EndDot.order(rings), id: \.self) { i in
                    if let p = points[i] {
                        EndDot(colour: lines[i].colour, ring: rings[i])
                            .position(x: p.x * g.size.width, y: (1 - p.y / top) * g.size.height)
                    }
                }
            }
        }.allowsHitTesting(false)
    }
}

/// Words that lead somewhere without looking like a link.
private struct QuietPress: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.foregroundStyle(c.isPressed ? .primary : PanelLook.quiet).frame(minHeight: 28).contentShape(.rect) }
}

/// The large figure is what is picked: its period and its measure, the same as the lines beside it add up to. A usual day stands beside today's tokens, which it is about.
private struct WorkFigure: View {
    let work: WorkPicture, open: (WorkPicture.Span) -> Void, history: () -> Void
    var body: some View {
        let isChats = work.measure == .chats, day = work.day, said = work.headline
        let label = day.byNow ? say("Home.usualNow") : say("Home.usualDay")
        let help = day.byNow ? say("Home.usualNowHelp") : say("Home.usualHelp")
        let usual = day.usual.map(Figures.tokens) ?? "\u{2013}", isPart = !isChats && work.reading.partial
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Button { if isChats { history() } else { open(work.span) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    OverviewLabel(work.span.rawValue, said.figure, ChartType.figure).fixedSize()
                    OverviewLabel("figureLabel", said.label).foregroundStyle(PanelLook.quiet)
                    if isPart { Text(DashWords.partCounted).foregroundStyle(PanelLook.quiet) }
                }.contentShape(.rect)
            }
            .accessibilityLabel(PanelWords.join([work.span.title, said.spoken, isPart ? DashWords.partCounted : nil]))
            // A usual day that has nothing by now is no comparison.
            if !isChats, work.span == .today, day.usual != 0 { Button { open(.week) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    OverviewLabel("usualValue", day.estimated ? "\u{2248}" + usual : usual, .body.weight(.semibold)).fixedSize()
                    OverviewLabel("usual", label).foregroundStyle(PanelLook.quiet)
                }.contentShape(.rect)
            }
            .accessibilityLabel(PanelWords.join([label, day.usual.map { (day.estimated ? "\u{2248}" : "") + PanelWords.tokens($0) } ?? DashWords.unknown]))
            .accessibilityHint(help).help(help) }
        }.buttonStyle(.plain).font(ChartType.small)
    }
}

/// Only the legend follows the pointer. The figure of the whole period stays put.
private struct WorkLegend: View {
    let work: WorkPicture, cursor: ChartCursor, chart: Bool, tokens: OverviewTokens, open: (RunningLine) -> Void, history: () -> Void
    var body: some View {
        let at = chart ? cursor.at : nil
        let count = at.map { x in Int(work.lines.reduce(0) { $0 + $1.reading(at: x) }) }
        // The large figure is one of the two, and the other stands here.
        let other = work.measure == .chats ? tokens.label : work.chats.map(DashWords.chats)
        let reading = count.map { work.measure == .chats ? DashWords.chats($0) : PanelWords.tokens($0) }
        VStack(alignment: .leading, spacing: 12) {
            let title = PanelWords.join([at.map(work.time), at == nil ? other : reading])
            if !title.isEmpty { Text(title).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(tokens.total != nil || work.measure == .chats ? work.lines : []) { line in
                    let value = work.figure(at.map(line.reading) ?? line.total)
                    let row = HStack(spacing: 8) {
                        Circle().fill(line.colour).frame(width: 7, height: 7).accessibilityHidden(true)
                        OverviewLabel("provider/\(line.id)", line.name, .body)
                        Spacer(minLength: 0)
                        OverviewLabel("amount/\(line.id)", value, .body.weight(.medium)).fixedSize()
                    }.frame(minHeight: 24)
                    if work.measure == .chats {
                        row.accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([line.name, value, say("Chat.chatsMeasure")]))
                    } else {
                        TileButton(action: { open(line) }) { row }
                            .accessibilityLabel(PanelWords.join([line.name, value, DashWords.tokens, tokens.partial ? DashWords.partCounted : nil]))
                    }
                }
            }
            if work.measure == .chats { SmallLink(ChatWords.openHistory, action: history) }
        }
    }
}

/// What a Mac does now, always on one line, so a new reading never moves the row. What has no room is left out from the end and stays in the tooltip.
private struct MacFacts: View {
    let facts: [String]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((1...facts.count).reversed(), id: \.self) { n in Text(PanelWords.join(Array(facts.prefix(n)))).lineLimit(1).fixedSize() }
            Text(facts[0]).lineLimit(1)
        }
        .font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity, alignment: .leading)
    }
}
private struct OverviewMacs: View {
    let store: DashStore, picture: OverviewPicture
    private func reading(_ m: MacNow) -> LivePoint? {
        guard m.canAskLive, let w = store.model.liveWindows[m.id], !w.stale else { return nil }
        return w.points.last
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            OverviewLink(title: DashWords.macs) { store.open(mac: nil) }
            TileRow(least: 196, gap: 24, fills: true) {
                ForEach(picture.macs) { m in
                    let state = m.word.isEmpty ? DashWords.unknown : m.word, now = reading(m), working = now?.working ?? m.working
                    let cpu = now?.cpu.map { "\(DashWords.processor)\u{A0}\(DashWords.percent(Double($0)))" }
                    let facts = [m.why, working > 0 ? PanelWords.working(working) : nil, cpu, !m.isLive && now != nil ? nil : m.way, m.until].compactMap(\.self).filter { !$0.isEmpty }, detail = PanelWords.join(facts)
                    TileButton(action: { store.open(mac: m.id) }) {
                        HStack(spacing: 8) {
                            MacPicture(code: m.code, symbol: m.symbol, size: 24).away(!m.isLive).answers(store, m.id)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    OverviewLabel("mac/\(m.id)", m.title, .body.weight(.medium))
                                    Spacer(minLength: 0)
                                    ReadyMark(answer: m.answer, word: state)
                                }
                                if !facts.isEmpty { MacFacts(facts: facts) }
                            }
                        }.frame(minHeight: 40)
                    }.accessibilityLabel(PanelWords.join([m.title, state, detail])).help(m.spoken)
                }
            }.frame(maxWidth: picture.macs.count == 1 ? 420 : nil, alignment: .leading)
        }
    }
}
