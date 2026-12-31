import Accessibility
import AppKit
import Observation
import SwiftUI
import HelperCore

/// One thing the keys can stop on.
enum PanelStop: Hashable { case alert, app, clear, snooze, less, review, undo, snoozed, clearLater(String), snoozeLater(String), setUp, addGraph, addAnotherGraph, graphMenu, graph, otherMenu(Int), otherGraph(Int), replay(Int), arrange, weekly, column, account(String), signedIn(mac: String, account: String), inApp(String, mac: String?), signIn(Provider, mac: String), agent(String), mac(String), showMac(String), macOptions(String), history, all(CataloguePanel.List), today, storage, backups, awake, vpn, sync, update, refreshUsage, window, settings, more, quit }
extension PanelStop { var isRow: Bool { switch self { case .column, .inApp, .replay, .macOptions: false; default: true } } }
public enum PanelKey: Sendable { case up, down, left, right, activate, next, previous, refreshUsage }

/// What the panel shows and what is picked in it. It copies from the model only while the panel is open, so a closed
/// panel does no work when the facts change.
@MainActor @Observable public final class PanelStore {
    @ObservationIgnored private var drawnPicture = PanelPicture()
    /// The picture in parts that change apart. A view that needs only one reads that one, and is not drawn again for the others.
    private(set) var accountsPart = PanelPicture().accountsPart
    private(set) var alertPart = PanelPicture().alertPart
    private(set) var controlsPart = PanelPicture().controlsPart
    private(set) var framePart = PanelPicture().framePart
    /// Goes up when something in none of the parts changes.
    private var restTurn = 0
    /// The whole picture. A view that reads it is drawn again for any change in it.
    private(set) var picture: PanelPicture {
        get { _ = accountsPart; _ = alertPart; _ = controlsPart; _ = framePart; _ = restTurn; return drawnPicture }
        set {
            let old = drawnPicture; drawnPicture = newValue
            if old.accountsPart != newValue.accountsPart { accountsPart = newValue.accountsPart }
            if old.alertPart != newValue.alertPart { alertPart = newValue.alertPart }
            if old.controlsPart != newValue.controlsPart { controlsPart = newValue.controlsPart }
            if old.framePart != newValue.framePart { framePart = newValue.framePart }
            if old.restPart != newValue.restPart { restTurn &+= 1 }
        }
    }
    private(set) var openAccount: String?
    /// The Mac the open account is under, by Mac. The same account under another Mac stays closed.
    private(set) var openPlace: String?
    /// The Mac whose agents are on show, by Mac.
    private(set) var openMac: String?
    private(set) var cursor: PanelStop?
    /// Lists shown whole for now, though the layout cuts them short.
    private(set) var whole: Set<CataloguePanel.List> = []
    private(set) var showsItems = false
    /// For pictures: the row the pointer would be on.
    @ObservationIgnored var aimed: PanelStop?
    private(set) var showsSnoozed = false
    /// The eye was open while somebody looked. Shut, it stays in its place until the panel closes, and one press opens it again.
    private(set) var hadEye = false
    /// The way back from the last change to Keep awake that was made here: the change to undo, or a timer to start again.
    @ObservationIgnored private var awakeBack: (change: String?, isTimer: Bool)?
    private(set) var isOpening = false
    /// A request that came in since the panel was last seen. Its bubble grows into place once.
    private(set) var arrived: String?
    /// The helper has just answered again while somebody looked: its place stays a moment longer, for the face that wakes in it.
    private(set) var awoken: PanelPicture.Alert?
    /// Something that went well since the panel was last open, said once and gone when it closes. Never while something needs the person.
    private(set) var news: GoodNews?
    /// A limit that started again, for whoever has "Celebrate resets" on. It has the place of the news.
    private(set) var reset: ResetPlay?
    @ObservationIgnored private(set) var resetFrame: Double?
    /// The face beside the news stands at the end of its act: something else had the stage, or a click came in between.
    private(set) var isNewsStill = false
    /// The row that starts from what was last seen. At most one for each opening.
    private(set) var since: SinceYouLooked.Play?
    @ObservationIgnored lazy var past = SinceYouLooked()
    @ObservationIgnored var stage = MomentStage.shared
    @ObservationIgnored private var beat: Task<Void, Never>?
    /// Until when a moment plays here, and how often one has started from what was last seen.
    @ObservationIgnored private var playsUntil = 0.0
    @ObservationIgnored private var runs = 0
    @ObservationIgnored private var opened = -1.0
    /// Goes up each time the panel opens, so the pages of the week go back to their first.
    private(set) var openings = 0
    @ObservationIgnored private var isWatching = false
    /// The first frames of an opening. What changed while nobody looked is simply there in them.
    var isArriving: Bool { CACurrentMediaTime() - opened < 0.15 }
    @ObservationIgnored var desk = GoodNewsDesk()
    /// The pointer is on the button that starts the helper.
    var isAtStart = false
    @ObservationIgnored private var waking: Task<Void, Never>?
    /// The most the panel may be, set from the screen it opens on.
    public private(set) var room: CGFloat = 2000

    /// Goes up each time an account is asked for from somewhere else, so the list scrolls to it even when it is open already.
    private(set) var reveals = 0

    @ObservationIgnored let model: AppModel
    @ObservationIgnored let links: PanelLinks
    @ObservationIgnored let actions: PanelActions
    private var isOpen = false
    @ObservationIgnored private var history: Task<Void, Never>?
    @ObservationIgnored private var reads: Task<Void, Never>?
    /// What the picture was last worked out from. Nothing is worked out again until one of them moves.
    @ObservationIgnored private var drawn: (changes: Int, tones: Int, minute: Int, years: Int)?
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var todayRead: Task<Void, Never>?
    @ObservationIgnored private var retryToday = Date.distantPast
    @ObservationIgnored private var reading: UsageQuery?
    @ObservationIgnored private var readingYear: UsageYear.Ask?
    /// Where the pointer is on the graph: a time on a running total, or an account.
    let cursors = [ChartCursor(), ChartCursor(), ChartCursor()]
    let weekPagers = [WeekPager(), WeekPager(), WeekPager()]
    var graphCursor: ChartCursor { cursors[0] }
    var graphSlot = 0
    var graphBar: String?
    private(set) var weekSeries: [String: Series] = [:]
    @ObservationIgnored private var weekRead: Task<Void, Never>?
    @ObservationIgnored private var weekNames: Set<String> = []
    @ObservationIgnored private var weekReadIsSubset = false
    @ObservationIgnored private var weekReadAt = Date.distantPast
    @ObservationIgnored private var retryWeeks = Date.distantPast
    @ObservationIgnored private var graphRead: Task<Void, Never>?
    @ObservationIgnored private var isRead = false
    /// A picture for Settings: it can be scrolled and opened, and it does nothing else.
    @ObservationIgnored let isInert: Bool
    /// Where each control is, for the menu under it.
    @ObservationIgnored var places: [PanelStop: CGRect] = [:]
    /// Where each name is. Kept only for a panel of made-up data.
    @ObservationIgnored var names: [PanelStop: CGRect] = [:]
    /// Where the three dots inside the list are. Kept only for a panel of made-up data.
    @ObservationIgnored var spots: [String: CGRect] = [:]
    /// With made-up data only, for the run that presses: what was pressed last.
    @ObservationIgnored var pressed: PanelStop?
    @ObservationIgnored public weak var host: NSView?

    public nonisolated static let width: CGFloat = 348
    /// Only a picture is drawn at any other width.
    public let width: CGFloat
    var isShort: Bool { room < 480 }

    public init(model: AppModel, links: PanelLinks = .none, width: CGFloat = PanelStore.width) { self.model = model; self.links = links; self.width = width; isInert = false; actions = PanelActions(model: model); seen = model.knownNeeds; picture = PanelFacts.picture(model) }
    /// For a picture of the panel beside the choices that shape it.
    init(picture model: AppModel) { self.model = model; links = .none; width = Self.width; isInert = true; actions = PanelActions(model: model); isOpen = true; update() }

    // MARK: Opening and keeping up

    /// Called before the panel is put on screen, so its first frame is already current. The layout and today's tokens are then read once.
    public func willOpen(room: CGFloat = 2000) {
        isRead = false; opened = CACurrentMediaTime(); openings &+= 1; settle(room: room); isRead = true; readGraph(after: 60); readWeeks()
        guard !model.isPreview else { return }
        if isInert { readToday(after: 60); return }
        tellNews()
        reads?.cancel()
        reads = Task { [weak self, model] in
            guard !Task.isCancelled else { return }
            async let icons: Void = ProviderIcons.shared.prepare()
            await model.checkApproval()
            await model.loadPanelLayout(); await model.readShown()
            await icons; guard !Task.isCancelled else { return }
            self?.reads = nil; self?.readToday(after: 60)
        }
        if openAccount != nil { loadHistory() }
    }
    /// The layout alone, with nothing read. Used to have the first opening ready.
    public func settle(room: CGFloat = 2000) { isOpen = true; if self.room != room { self.room = room }; if cursor != nil { cursor = nil }; update(animated: false) }
    public func didClose() {
        finish(); beat?.cancel(); beat = nil; if since != nil { since = nil }; if isNewsStill { isNewsStill = false }
        if isRead, let now = seenNow { past.closes(now) }      // not when it was only laid out: nobody has seen that
        isWatching = false; leaves(); stood = nil
        panelRefresh?.cancel(); panelRefresh = nil
        todayRead?.cancel(); todayRead = nil
        weekRead?.cancel(); weekRead = nil
        isOpen = false; isRead = false; unfolds?.cancel(); unfolds = nil; if isUnfolding { isUnfolding = false }; graphRead?.cancel(); graphRead = nil; reading = nil; readingYear = nil; for c in cursors { c.replay.stop(); c.clear(); c.preview = nil }; if graphBar != nil { graphBar = nil }; if Renaming.shared.open?.hasPrefix("panel.") == true { Renaming.shared.open = nil }; history?.cancel(); history = nil; reads?.cancel(); reads = nil
        waking?.cancel(); waking = nil; if awoken != nil { awoken = nil }; if news != nil { news = nil }; if reset != nil { reset = nil }; if isAtStart { isAtStart = false }
        awakeBack = nil; if hadEye { hadEye = false }; actions.forgetUndo(); if showsSnoozed { showsSnoozed = false }; if showsItems { showsItems = false }; if !whole.isEmpty { whole = [] }; if arrived != nil { arrived = nil }; if openMac != nil { openMac = nil }; if openAccount != nil { openAccount = nil; openPlace = nil; drawn = nil }   // a hidden account that was on show goes back
    }
    /// Only when the closed host goes. The icon still needs the store for actions, news and today's caption.
    /// Rebuild even on a same-minute reopen with an unchanged fleet.
    public func discardClosedPicture() {
        guard !isOpen, !isInert, host == nil else { return }
        weekSeries = [:]; weekNames = []; weekReadAt = .distantPast; retryWeeks = .distantPast
        drawn = nil; picture = PanelPicture()
        places = [:]; names = [:]; spots = [:]; aheads = [:]; before = nil
        for c in cursors { c.replay.track = nil; c.replay.owner = nil }
    }
    /// The news and the row that starts from what was last seen share one stage. Settled before the panel is on screen, so the line is there from the first frame and stays until it closes. What comes while somebody looks waits for the next opening: a list never makes room for good news.
    private func tellNews() {
        let isCalm = isOpen && alertPart.alert == nil && framePart.phase == .ready && awoken == nil
        var isNew = false; if isCalm, news == nil, let n = desk.take() { isNew = true; news = n }
        celebrate(isCalm); lookBack(isCalm)
        guard isNew, case .keptAwake? = news else { return }
        if stage.begin(.nightShift, seen: true) { playsUntil = CACurrentMediaTime() + Moment.nightShift.seconds } else { isNewsStill = true }
    }
    // MARK: Since you looked

    /// The long limits by what is live now. Nil when the helper is silent: then nothing is known, and nothing is kept.
    private var seenNow: [String: SinceYouLooked.Seen]? { !isInert && !model.isPreview && model.connection == .live ? model.fleet.map { SinceYouLooked.facts($0) } : nil }
    /// The accounts as they stand in the panel, from the top. With a bar for each of them above the list none starts from an older figure: the two would say different things.
    private var limitRows: [SinceYouLooked.Row] {
        if picture.graphs.contains(where: { $0.chart.kind.isLimit && !$0.bars.isEmpty }) { return [] }
        func row(_ a: PanelPicture.Account, _ mac: String? = nil) -> SinceYouLooked.Row? { a.shown.map { .init(account: a.id, meter: $0.id, mac: mac) } }
        guard isByMac else { return parts.contains(.usage) ? accounts.shown(whole.contains(.usage)).compactMap { row($0) } : [] }
        return groups.shown(whole.contains(.macs)).filter { !isFolded($0) }.flatMap { g in g.accounts.compactMap { row($0, g.id) } } + accountsPart.others.compactMap { row($0) }
    }
    private func told(_ m: Moment, _ fact: String) -> Bool { stage.wasTold(m, fact) }
    /// At the opening: the last bit goes with its own news or alone, a fresh week only when nothing else is told.
    private func lookBack(_ isCalm: Bool) {
        guard let now = seenNow else { return }; isWatching = true
        // One that is on show stands for the fresh week of the same limit too, and so does one that was told while the new week had no end yet: that comes with its first use.
        var only: [Moment] = switch news { case nil: [.lastBit, .freshWeek]; case .usedUp, .keptAwake: [.lastBit]; default: [] }; if reset != nil { only = [] }
        var rows = isCalm ? limitRows : []; if case .usedUp? = news, let a = desk.about { rows = rows.filter { $0.account == a } + rows.filter { $0.account != a } }
        let isTold = toldAsWind
        guard var p = past.opens(now, rows: rows, only: only, told: { m, fact in told(m, fact) || m == .freshWeek && isTold.contains { fact.hasPrefix($0 + "/") } }), stage.begin(p.moment, seen: true, once: p.fact) else { return }
        runs += 1; p.run = runs; p.isHeld = true; play(p)
    }
    /// The limits last seen in a period whose end was already told as a second wind.
    private var toldAsWind: [String] {
        (model.fleet?.accounts ?? []).flatMap { ($0.paces ?? []).compactMap(\.reset) }.compactMap { r in
            let key = SinceYouLooked.key(r.account, r.window); guard stage.wasTold(.secondWind, r.id), let was = past.last[key], was.reset < r.expectedAt.addingTimeInterval(3600) else { return nil }; return key
        }
    }
    /// While somebody looks: the bar runs to its end by itself, and the strokes come with it.
    private func lookOn() {
        guard isWatching, let now = seenNow, let p = past.changes(now, rows: alertPart.alert == nil && awoken == nil ? limitRows : [], told: told), stage.begin(p.moment, seen: true, once: p.fact) else { return }; play(p)
    }
    /// A limit started again. Only from what the helper has seen, only at an opening, and after everything that needs the person. A whole set that came together is one scene.
    private func celebrate(_ isCalm: Bool) {
        guard model.panel.celebrates, isCalm, news == nil, reset == nil, since == nil, !isInert, !model.isPreview, model.connection == .live, let f = model.fleet else { return }
        // A week that was already told as a fresh week, at this opening or an earlier one, is not told again.
        let all = ResetSeen.all(f), stage = stage, told = { (r: ResetSeen, end: Date?) in stage.wasTold(.secondWind, r.id) || end.map { SinceYouLooked.fact(SinceYouLooked.key(r.account, r.window), $0).near.contains { stage.wasTold(.freshWeek, $0) } } == true }
        guard let p = ResetPlay.pick(all, in: picture, isLeft: model.panel.limits == .left, told: told) else { return }
        let plays = stage.begin(.secondWind, seen: true, once: p.fact.id); guard plays || stage.wasTold(.secondWind, p.fact.id) else { return }      // the stage is taken: at the next look
        stage.pass(.secondWind, all.map(\.id)); reset = p; isNewsStill = !plays; if plays { playsUntil = CACurrentMediaTime() + Moment.secondWind.seconds }
    }
    /// The eye arrives, then the row goes to its true figure.
    static let holds = 0.2
    private func play(_ p: SinceYouLooked.Play) {
        since = p; playsUntil = CACurrentMediaTime() + p.moment.seconds; beat?.cancel(); beat = nil; guard p.isHeld else { return }
        beat = Task { [weak self] in try? await Task.sleep(for: .seconds(Self.holds), tolerance: .milliseconds(10)); guard !Task.isCancelled else { return }; self?.since?.isHeld = false
            try? await Task.sleep(for: .seconds(p.moment.seconds - Self.holds), tolerance: .milliseconds(100)); guard !Task.isCancelled, let self else { return }; since?.isDone = true; beat = nil }
    }
    /// A click, a key or a need: every figure is the true one at once, and the face stands.
    private func finish() {
        guard CACurrentMediaTime() < playsUntil else { return }; playsUntil = 0; stage.end(); beat?.cancel(); beat = nil
        if since != nil { since = nil }; if news != nil || reset != nil, !isNewsStill { isNewsStill = true }
    }
    /// For films of made-up data: the panel opens, and a row starts from a figure that was never true.
    func showPreviewOpening() { opened = CACurrentMediaTime(); settle(room: room) }
    func showPreview(since p: SinceYouLooked.Play) { var p = p; if p.isHeld { runs += 1; p.run = runs }; play(p) }
    func stopPreview() { finish() }
    /// One glad blink in the menu bar, for the same.
    public func whenGladdened(_ f: @escaping () -> Void) { desk.came = f }
    func showPreview(news n: GoodNews?, isStill: Bool = false) { news = n; isNewsStill = isStill; if case .keptAwake? = n, !isStill { playsUntil = CACurrentMediaTime() + Moment.nightShift.seconds } }
    /// `at`: a picture of this moment of it. Nil plays it.
    func showPreview(reset r: ResetPlay?, at t: Double? = nil) { reset = r; resetFrame = t; isNewsStill = false; if r != nil, t == nil { playsUntil = CACurrentMediaTime() + Moment.secondWind.seconds } }
    func showPreview(graph: PanelPicture.Graph) { if model.isPreview { picture.graphs = [graph] } }
    /// Called after each read of the helper. Does nothing unless the panel is open, and works nothing out until a fact or the minute has changed.
    public func update(animated: Bool = true) {
        if !isInert { desk.look(model) }
        guard isOpen || model.isPreview || isInert else { return }
        let now = Date(), key = (changes: model.changes, tones: model.tones.turn, minute: Int(now.timeIntervalSince1970 / 60), years: model.years.revision)
        if let drawn, drawn == key { return }
        drawn = key; readGraph(after: 300)
        var new = PanelFacts.picture(model, now: now)
        if !isInert { new.update = UpdateFlow.line(model.me, others: (model.fleet?.macs ?? []).filter { $0.id != model.fleet?.me }, phase: .idle); new.updateProblem = UpdateFlow.one.problem(model) }
        if isInert { new.snoozed = []; if new.alert?.issue == .request { new.alert = nil } }   // nobody's question is shown in Settings
        if !isInert { if let i = new.alert?.items.first, !seen.contains("\(i.mac ?? model.me?.id ?? "")/\(i.id)") { arrived = i.id }; seen = model.knownNeeds }
        readToday(after: 300)
        if let a = openAccount { reveal(a, in: &new) }
        if isOpen, new.awakeHeld, !hadEye { hadEye = true }
        guard new != picture else { return }
        defer { if reset == nil { lookOn() } }; if new.alert != nil { finish() }
        let isOther = alertPart.alert?.asks != new.alert?.asks
        let previous = openMeter
        if animated, framePart.down, !new.down, isOpen, !isInert { wake(new) } else if new.alert != nil, awoken != nil { awoken = nil }      // what needs the person comes first
        // While somebody looks, a row that comes or goes opens its place, and the panel's edge goes with it. Figures move by themselves.
        if animated, isOpen, !isInert, new.rows != picture.rows || framePart.down != new.down { change { picture = new } } else { picture = new }
        readWeeks()
        if isOther { if showsItems { showsItems = false }; if [.alert, .app, .clear, .snooze, .less].contains(cursor) { cursor = nil } }   // a press meant for the old one does nothing to the new one
        if new.snoozed.isEmpty, showsSnoozed { showsSnoozed = false }
        if let a = openAccount { if !new.accounts.all.contains(where: { $0.id == a }) { openAccount = nil; openPlace = nil } else if !isPlaced(a, under: openPlace, in: new) { openPlace = home(of: a, in: new) } }
        if previous?.id != openMeter?.id || previous?.allowance?.from != openMeter?.allowance?.from { loadHistory() }
        if let m = openMac, new.layout.group != .mac || !new.groups.all.contains(where: { $0.id == m }) { openMac = nil }
        if let c = cursor, !stops.contains(c) { cursor = nil }
    }

    // The snapshot may trigger update() before refreshNow returns. Let this one pass own the
    // visible reports, so automatic reads cannot race it or reissue the same questions.
    private var panelRefresh: Task<Void, Never>?
    var refreshingUsage: Bool { panelRefresh != nil || model.isRefreshingUsage }
    private func refreshUsage() {
        guard isOpen, isRead, !isInert, !model.isPreview, !refreshingUsage else { return }
        panelRefresh = Task { [weak self, model] in
            guard !Task.isCancelled else { return }
            await model.refreshNow()
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.panelRefresh = nil
                    if let note = model.usageRefreshNote { AccessibilityNotification.Announcement(note).post() }
                }
            }
            self.update(animated: false)
            guard model.connection == .live, model.fleet != nil else { return }
            self.readToday(after: 0, forced: true)
            self.readWeeks(forced: true)
            // Reuse any outstanding reads. A graph covering today also supplies today's total.
            var tried = Set<UsageQuery>()
            if let query = self.reading { tried.insert(query) }
            let year = self.readingYear
            await self.graphRead?.value
            while !Task.isCancelled, self.framePart.phase != .noAccounts,
                  let query = model.graphQueries.first(where: { !tried.contains($0) }) {
                tried.insert(query)
                await model.loadGraph(query)
            }
            for ask in Set(self.graphsAbove.compactMap { $0.graph.chart.yearAsk }) where ask != year {
                guard !Task.isCancelled else { return }
                await model.years.load(ask, after: 0, model: model)
            }
            guard !Task.isCancelled else { return }
            await self.todayRead?.value
            await self.weekRead?.value
            if !Task.isCancelled { self.update(animated: false) }
        }
    }

    private func readToday(after age: TimeInterval, forced: Bool = false) {
        guard isRead, !model.isPreview, forced || (panelRefresh == nil && reads == nil), model.connection == .live else { return }
        let graphShowsToday = model.graphProvidesToday && (!forced || framePart.phase != .noAccounts)
        guard model.panel.needsToday, !graphShowsToday else { todayRead?.cancel(); todayRead = nil; return }
        let now = Date()
        guard todayRead == nil, forced || now >= retryToday else { return }
        if !forced, let r = model.today, PanelFacts.isToday(r, now), now.timeIntervalSince(r.to) < age { return }
        todayRead = Task { [weak self, model] in
            let ok = await model.loadPanelToday()
            guard !Task.isCancelled, let self else { return }
            self.todayRead = nil
            if !ok { self.retryToday = Date().addingTimeInterval(60) }
        }
    }

    /// How old the figure beside the icon gets before it is read again. After six minutes it says nothing any more, and the icon looks about once a minute.
    static let captionAge: TimeInterval = 270
    /// While the panel is open it keeps today's tokens itself. Closed, this does, for as long as the icon can be seen and has them beside it.
    public func keepCaption() {
        guard !isOpen, !isInert, !model.isPreview, model.panel.menuStrip.needsToday, model.connection == .live, captionRead == nil else { return }
        let now = Date(); guard now >= retryToday else { return }
        if let r = model.today, PanelFacts.isToday(r, now), now.timeIntervalSince(r.to) < Self.captionAge { return }
        captionRead = Task { [weak self, model] in
            let ok = await model.loadPanelToday()
            guard let self else { return }
            captionRead = nil; if !ok { retryToday = Date().addingTimeInterval(60) }
        }
    }
    @ObservationIgnored private var captionRead: Task<Void, Never>?

    /// A retained host can outlive its window being visible. Only observe the dashboard's
    /// fallback history when needed, and reconnect on opening even with the same picture.
    func weeklySamples(_ name: String) -> Series? {
        if let samples = weekSeries[name] { return samples }
        guard isOpen || model.isPreview else { return nil }
        return model.series[name]
    }

    // A change to the account list need not fetch seven days again for every unchanged row.
    // Retained samples keep their original age. A manual refresh always asks for the whole set.
    static func weeksNeeded(_ names: Set<String>, cached: [String: Series], at: Date, now: Date, forced: Bool) -> Set<String> {
        guard !forced, (0..<300).contains(now.timeIntervalSince(at)) else { return names }
        return names.filter { cached[$0] == nil }
    }

    private enum WeekReadError: Error { case incomplete }

    /// One request for the visible weekly rows. Opening Settings or hovering the icon
    /// must not start it. Further snapshots supply the last point without a timer.
    private func readWeeks(forced: Bool = false) {
        guard isRead, isOpen, !isInert, !model.isPreview, model.connection == .live, forced || panelRefresh == nil else { return }
        let names = Set(graphsAbove.filter { $0.graph.chart.kind == .week }.flatMap { $0.graph.bars.compactMap(\.seriesName) })
        let now = Date()
        if names == weekNames {
            // A manual refresh can join a full read, but a read of just the new rows is not enough.
            if weekRead != nil, !forced || !weekReadIsSubset { return }
            if !forced, now < retryWeeks || (weekSeries.count == names.count && (0..<300).contains(now.timeIntervalSince(weekReadAt))) { return }
        }
        weekRead?.cancel(); weekRead = nil
        if names != weekNames {
            weekNames = names; retryWeeks = .distantPast
            weekSeries = weekSeries.filter { names.contains($0.key) }
        }
        guard !names.isEmpty else { weekReadAt = .distantPast; return }
        let needed = Self.weeksNeeded(names, cached: weekSeries, at: weekReadAt, now: now, forced: forced)
        guard !needed.isEmpty else { return }
        weekReadIsSubset = needed.count != names.count
        let oldest = weekReadIsSubset ? weekReadAt : now
        weekRead = Task { [weak self, model] in
            let from = now.addingTimeInterval(-WeekTrace.span)
            do {
                var readings: [String: Series] = [:]
                for chunk in Self.weekBatches(needed) {
                    try Task.checkCancellation()
                    let args: [String: JSONValue] = ["names": .array(chunk.map(JSONValue.string)), "from": Wire.value(from), "to": Wire.value(now)]
                    guard let rows = try await model.typed([Series].self, "series", args) else { throw WeekReadError.incomplete }
                    for row in rows where needed.contains(row.id) { readings[row.id] = row }
                }
                guard !Task.isCancelled else { return }
                guard readings.count == needed.count else { throw WeekReadError.incomplete }
                if needed.count == names.count { self?.weekSeries = readings }
                else { self?.weekSeries.merge(readings) { _, new in new } }
            } catch {
                guard !Task.isCancelled else { return }
                // Preserve the last dated samples. Never turn a failed read into zero.
                self?.weekReadAt = .distantPast
                self?.retryWeeks = now.addingTimeInterval(60)
                self?.weekRead = nil
                return
            }
            self?.weekReadAt = oldest; self?.retryWeeks = .distantPast; self?.weekRead = nil
        }
    }

    static func weekBatches(_ names: Set<String>) -> [[String]] {
        let sorted = names.sorted()
        return stride(from: 0, to: sorted.count, by: 60).map { Array(sorted[$0...].prefix(60)) }
    }

    /// Read serially, once per distinct question, driven by existing updates. Reordering or changing the drawing costs nothing.
    private func readGraph(after age: TimeInterval, tried: Set<UsageYear.Ask> = []) {
        guard isRead, !model.isPreview, model.fleet != nil, model.connection == .live, panelRefresh == nil else { return }
        let wanted = model.graphQueries
        let years: [UsageYear.Ask] = isInert ? [] : model.panel.charts.compactMap(\.yearAsk)
        if let readingYear {
            if years.contains(readingYear) { return }
            graphRead?.cancel(); self.readingYear = nil; graphRead = nil
        }
        if let reading {
            if wanted.contains(reading) { return }
            graphRead?.cancel(); self.reading = nil; graphRead = nil
        }
        guard let q = wanted.first(where: { q in
            guard let last = model.graph?.result(q) else { return true }
            return last.needsRefresh(after: age, now: .now)
        }) else {
            guard let ask = years.first(where: { !tried.contains($0) && model.years.needs($0, after: 300) }) else { return }
            readingYear = ask
            graphRead = Task { [weak self, model] in
                await model.years.load(ask, after: 300, model: model)
                guard !Task.isCancelled, let self else { return }
                self.update(animated: false)
                self.readingYear = nil; self.graphRead = nil
                self.readGraph(after: 300, tried: tried.union([ask]))
            }
            return
        }
        reading = q
        graphRead = Task { [weak self, model] in
            await model.loadGraph(q)
            guard !Task.isCancelled, let self else { return }
            self.reading = nil; self.graphRead = nil
            self.readGraph(after: 300, tried: tried)
        }
    }
    /// Seen at once and kept as the owner's choice, on every Mac. Put back when the helper does not take it.
    func choose(chart c: PanelChart, at slot: Int = 0) {
        var next = model.panel, charts = next.charts
        guard slot >= 0, slot <= charts.count, slot < 3 else { return }
        if c.kind == .off { guard charts.indices.contains(slot) else { return }; charts.remove(at: slot) }
        else if charts.indices.contains(slot) { charts[slot] = c } else { charts.append(c) }
        next.charts = charts; choose(next)
    }
    private func choose(_ next: CataloguePanel) {
        let was = model.panel; guard !isInert, next != was, !actions.busy.contains("graph") else { return }
        let edit = next.changes(from: was)
        change { model.panel = next; update() }
        guard !model.pretends("catalogue", ["panel": edit]) else { return }
        actions.attempt("graph", "catalogue", ["action": "set", "entries": .object(["panel": edit])], then: { [model] in Task { await model.loadPanelLayout() } }, failed: { [weak self, model] in self?.change { model.panel.chart = was.chart; self?.update() }; Task { await model.loadPanelLayout() } })
    }
    /// Which limit the rows are about. Where one limit of every account was chosen as the graph, the list is that graph, and both change together.
    func choose(list l: PanelChart.List) { choose(model.panel.listing(l, macs: model.fleet?.macs.count ?? 0)) }
    /// What is ticked: the graph that is the list says it first.
    var listLimit: PanelChart.List { framePart.list }
    /// Used or left, everywhere the same. Kept like the graph.
    func choose(limits l: CataloguePanel.Limits) {
        let was = model.panel.limits; guard !isInert, l != was, !actions.busy.contains("graph") else { return }
        change { model.panel.limits = l; update() }
        guard !model.pretends("catalogue", ["limits": .string(l.rawValue)]) else { return }
        actions.attempt("graph", "catalogue", ["action": "set", "entries": .object(["panel": .object(["limits": .string(l.rawValue)])])], then: { [model] in Task { await model.loadPanelLayout() } }, failed: { [weak self, model] in self?.change { model.panel.limits = was; self?.update() }; Task { await model.loadPanelLayout() } })
    }
    /// How long the woken face stays once its card is one line: a blink, and it goes.
    static let wakes = 1.1
    private func wake(_ new: PanelPicture) {
        guard new.alert == nil, var a = alertPart.alert, a.issue == .helper else { return }
        a.title = PanelWords.helperBack; a.lines = []; a.button = ""; awoken = a
        waking?.cancel(); waking = Task { [weak self] in try? await Task.sleep(for: .seconds(Self.wakes)); guard !Task.isCancelled, let self else { return }; change { awoken = nil } }
    }
    /// Only opening and closing an account moves, and the window with it.
    public var isMoving: Bool { CACurrentMediaTime() - moved < 0.1 }
    /// Between by account and by Mac the lists change at once, so the edge has nothing to go along with and only has to get there.
    public var isTurning: Bool { CACurrentMediaTime() - turned < 0.4 }
    @ObservationIgnored private var turned = 0.0
    @ObservationIgnored private var moved = 0.0
    /// Counts the changes that may move the panel's lower edge.
    private(set) var moves = 0
    private func change(_ f: () -> Void) {
        moved = CACurrentMediaTime(); moves &+= 1
        if isOpen { Motion.run(Motion.move, f) } else { f() }
    }

    /// A place in the list is opening or closing. Its height is one number that the rows under it, the footer and the window's edge go by, so for that long the edge has no spring of its own.
    public private(set) var isUnfolding = false
    @ObservationIgnored private var unfolds: Task<Void, Never>?
    private func unfold(_ f: () -> Void) {
        guard isOpen, !Motion.isStill else { return change(f) }
        if !isUnfolding { isUnfolding = true }; Motion.run(Motion.move, f)
        unfolds?.cancel(); unfolds = Task { [weak self] in try? await Task.sleep(for: .milliseconds(700)); if !Task.isCancelled { self?.isUnfolding = false } }
    }

    // MARK: What is on show

    /// On a short screen one agent is named, so the Macs still fit.
    private func cut<T>(_ r: PanelPicture.Rows<T>, _ most: Int) -> PanelPicture.Rows<T> { var r = r; if isShort { r.most = min(r.most, most) }; return r }
    var accounts: PanelPicture.Rows<PanelPicture.Account> { accountsPart.accounts }
    /// Without the one the card at the top is about: it would say the same thing twice.
    var agents: PanelPicture.Rows<PanelPicture.Agent> { var r = picture.agents; if let a = alertPart.alert?.agent { r.all.removeAll { $0.id == a } }; return cut(r, 1) }
    var macs: PanelPicture.Rows<PanelPicture.Mac> { cut(picture.macs, 3) }
    var groups: PanelPicture.Rows<PanelPicture.MacGroup> { picture.groups }
    func shownAccounts(_ g: PanelPicture.MacGroup) -> ArraySlice<PanelPicture.Account> {
        g.accounts.prefix(whole.contains(.usage) ? g.accounts.count : accounts.most)
    }
    var groupedAccountCount: Int {
        let visible = groups.shown(whole.contains(.macs)).filter { !isFolded($0) }
        guard visible.contains(where: { $0.accounts.count > accounts.most }) else { return 0 }
        return Set(visible.flatMap { $0.accounts.map(\.id) }).count
    }
    /// With four Macs or more the others are a row each, until one is opened or an account under it is.
    func isFolded(_ g: PanelPicture.MacGroup) -> Bool { groups.all.count > 3 && !g.mac.isMine && openMac != g.id && openPlace != g.id }
    var isByMac: Bool { framePart.layout.group == .mac }
    private func has(_ s: CataloguePanel.Section) -> Bool { framePart.layout.middle.contains(s) }
    /// The parts with something to show, so an empty one leaves no gap.
    var parts: [CataloguePanel.Section] {
        framePart.layout.middle.filter { s in
            switch s {
            case .usage: framePart.phase != .ready || !accounts.all.isEmpty || !accountsPart.signIns.isEmpty || !accountsPart.allowances.isEmpty
            case .agents: framePart.phase != .noAccounts && !agents.all.isEmpty
            case .macs: isByMac ? !groups.all.isEmpty || !accountsPart.others.isEmpty : framePart.phase != .noAccounts && !framePart.down && !macs.all.isEmpty
            case .history: picture.history != nil
            case .today: controlsPart.spend != nil
            default: true
            }
        }
    }
    /// The part that has the switch between its two sides. Nil with one Mac, or when one of the two lists is not shown.
    var arranged: CataloguePanel.Section? { !framePart.layout.isChoice || framePart.phase != .ready ? nil : isByMac ? .macs : .usage }
    /// What the figures are, said once for the list. Nil when there are none.
    var column: String? {
        if let limitList { return limitList.title }
        guard (isByMac ? groups.all.flatMap(\.accounts) + accountsPart.others : accounts.all).contains(where: { $0.shown?.used != nil }) else { return nil }
        return framePart.list == .first ? framePart.layout.left ? PanelWords.leftColumn : PanelWords.usedColumn : GraphWords.column(framePart.list == .week ? .week : .hours, isLeft: framePart.layout.left)
    }
    /// A graph of one limit of every account is the list itself: the list has a bar and a figure for each of them already, so it shows that limit, and nothing stands twice.
    /// By Mac, or for this Mac alone, the graph has rows of its own above the list.
    var limitList: PanelPicture.Graph? { listSlot.map { picture.graphs[$0] } }
    /// Which of the chosen graphs that is.
    var listSlot: Int? { framePart.phase != .ready ? nil : framePart.layout.listSlot.flatMap { picture.graphs.indices.contains($0) && !picture.graphs[$0].bars.isEmpty ? $0 : nil } }
    /// That limit as short as the rows say it.
    var limitShort: String? { framePart.list == .first ? nil : accounts.all.first { !$0.isOther && $0.shown?.used != nil }?.shown?.short }
    /// The graphs that stand above the list, each with its place among those that were chosen.
    var graphsAbove: [(slot: Int, graph: PanelPicture.Graph)] { let list = listSlot; return picture.graphs.enumerated().filter { $0.offset != list && !$0.element.isOut }.map { ($0.offset, $0.element) } }
    var graph: PanelPicture.Graph? { graphsAbove.first?.graph }
    static func nameKey(_ s: PanelStop) -> String { "panel.\(s)" }
    /// Where the graph stands: over the list of accounts or Macs, or first when neither is shown.
    var graphPlace: CataloguePanel.Section? { parts.first { $0 == .usage || $0 == .macs } }
    /// True when the owner's layout leaves nothing to look at just now.
    var isBare: Bool { alertPart.alert == nil && !picture.graphs.contains { !$0.isOut } && parts.isEmpty && alertPart.snoozed.isEmpty }
    /// The switches the owner put in the footer. The others are extras: Keep awake and the VPN are there while they are on, and the VPN or sync when it has failed, unless that is what the alert is about.
    /// Sync by itself is always on between Macs that share, so that alone does not put it there.
    var switches: [PanelStop] {
        let on = framePart.layout.controls.map { $0 == .awake ? PanelStop.awake : $0 == .vpn ? .vpn : .sync }
        guard !framePart.down else { return on.filter { $0 == .awake } }
        let isAwake = !on.contains(.awake) && (controlsPart.awakeHeld || hadEye), badVPN = controlsPart.vpn.level >= .fast && alertPart.alert?.issue != .vpn && alertPart.alert?.issue != .route
        return on + (isAwake ? [.awake] : []) + (!on.contains(.vpn) && (controlsPart.vpn.isOn || badVPN) ? [.vpn] : []) + (!on.contains(.sync) && controlsPart.syncFailed && alertPart.alert?.issue != .sync ? [.sync] : [])
    }

    /// Which rows have what they would open ready. Each row holds its own until the host goes.
    @ObservationIgnored private var aheads: [PanelStop: Ahead] = [:]
    @ObservationIgnored private var rested: (stop: PanelStop, byKeys: Bool, turn: Task<Void, Never>)?
    func ahead(_ s: PanelStop) -> Ahead { if let a = aheads[s] { return a }; let a = Ahead(); aheads[s] = a; return a }
    /// The pointer or the keys came to an account that is shut. One card at most is made for it, after a moment, and only for the row they came to last.
    func rests(on s: PanelStop, byKeys: Bool = false) {
        leaves(); guard !isInert, openStop != s else { return }
        rested = (s, byKeys, Task { [weak self] in
            try? await Task.sleep(for: .seconds(Ahead.rest)); guard !Task.isCancelled, let self, openStop != s else { return }; ahead(s).set(true)
            guard byKeys else { return }; try? await Task.sleep(for: .seconds(Ahead.stays)); if !Task.isCancelled { leaves() }      // nobody is at the keys any more
        })
    }
    func leaves(_ s: PanelStop? = nil) { guard let r = rested, s == nil || s == r.stop else { return }; r.turn.cancel(); rested = nil; ahead(r.stop).set(false) }
    func isOpen(account id: String, under mac: String? = nil) -> Bool { openAccount == id && openPlace == mac }
    func toggle(account id: String, under mac: String? = nil) { if openAccount == id, mac == nil || mac == openPlace { show(account: nil) } else { show(account: id, under: mac) } }
    /// A click on a name does at once what its row does. When a second click makes it a double-click, the name is to be written, so the row goes back to how it was, at once and without a move.
    func press(name s: PanelStop) { before = (openAccount, openPlace, openMac, CACurrentMediaTime()); activate(s) }
    func unpress() {
        guard let b = before, CACurrentMediaTime() - b.at < 1.5 else { return }; before = nil
        guard openAccount != b.account || openPlace != b.place || openMac != b.mac else { return }
        moved = 0; openAccount = b.account; openPlace = b.place; openMac = b.mac; loadHistory()
    }
    @ObservationIgnored private var before: (account: String?, place: String?, mac: String?, at: Double)?
    func toggle(mac id: String) { unfold { openMac = openMac == id ? nil : id } }
    /// Where an account is by Mac: the first Mac it is under, or none, at the end.
    private func home(of id: String, in p: PanelPicture) -> String? { p.layout.group != .mac ? nil : p.groups.all.first { $0.accounts.contains { $0.id == id } }?.id }
    private func isPlaced(_ id: String, under mac: String?, in p: PanelPicture) -> Bool {
        p.layout.group != .mac ? mac == nil : mac.map { m in p.groups.all.contains { $0.id == m && $0.accounts.contains { $0.id == id } } } ?? p.others.contains { $0.id == id }
    }
    /// The row of an account: under its first Mac, where the list is by Mac.
    func stop(of id: String) -> PanelStop { home(of: id, in: picture).map { .signedIn(mac: $0, account: id) } ?? .account(id) }
    /// The row of the open account.
    var openStop: PanelStop? { openAccount.map { id in openPlace.map { .signedIn(mac: $0, account: id) } ?? .account(id) } }
    func show(account id: String?, under mac: String? = nil) {
        finish()
        unfold {
            if let id { reveal(id, in: &picture) }
            let place = id.flatMap { mac ?? home(of: $0, in: picture) }
            if isByMac {
                if let id, let g = groups.all.first(where: { $0.id == place }), let j = g.accounts.firstIndex(where: { $0.id == id }), j >= accounts.most { whole.insert(.usage) }
                if let i = picture.groups.all.firstIndex(where: { $0.id == place }), i >= picture.groups.most { whole.insert(.macs) } }
            else if let id, let i = accountsPart.accounts.all.firstIndex(where: { $0.id == id }), i >= accountsPart.accounts.most { whole.insert(.usage) }
            openAccount = id; openPlace = place
        }
        if id == nil { drawn = nil; update() }   // one that was shown only while it was open goes
        loadHistory()
    }
    /// A hidden account stays on show for as long as it is open.
    private func reveal(_ id: String, in p: inout PanelPicture) {
        let isByMac = p.layout.group == .mac
        if !isByMac, !p.layout.middle.contains(.usage) { p.layout.middle.insert(.usage, at: 0) }
        if !p.accounts.all.contains(where: { $0.id == id }) {
            guard let fleet = model.fleet, let a = PanelFacts(fleet, down: p.down, readAt: model.readAt, panel: model.panel).accounts.first(where: { $0.id == id }) else { return }
            p.accounts.all.insert(a, at: 0)
        }
        if isByMac, home(of: id, in: p) == nil, !p.others.contains(where: { $0.id == id }), let a = p.accounts.all.first(where: { $0.id == id }) { p.others.insert(a, at: 0) }
    }
    private var openMeter: PanelPicture.Meter? {
        guard framePart.layout.showsGraphs, let id = openAccount else { return nil }
        return accountsPart.accounts.all.first { $0.id == id }?.graph
    }
    var allowance: Allowance? { openAccount.flatMap { accountHistory(of: $0)?.value } }
    struct AccountHistory {
        let meter: PanelPicture.Meter, value: Allowance, series: Series?, reset: LimitReset?
        var canReplay: Bool {
            guard let last = value.points.last?.at else { return false }
            return value.points.contains { $0.at < last && $0.value != nil }
        }
    }

    /// Keep the label and its samples together. A freshly reset five-hour meter
    /// can have just one reading while the same account has days of weekly data.
    func accountHistory(of id: String) -> AccountHistory? {
        guard framePart.layout.showsGraphs, let account = accountsPart.accounts.all.first(where: { $0.id == id }),
              let primary = account.graph else { return nil }
        func history(_ meter: PanelPicture.Meter) -> AccountHistory? {
            guard let it = meter.allowance else { return nil }
            let name = AccountsPicture.series(id, meter.id)
            let series = [weekSeries[name], model.series[name]].compactMap { $0 }.max {
                ($0.points.last?.at ?? .distantPast) < ($1.points.last?.at ?? .distantPast)
            }
            let reset = model.fleet?.accounts.first { $0.id == id }?.paces?.first { $0.windowID == meter.id }?.reset
                .flatMap { $0.account == id && $0.window == meter.id ? $0 : nil }
            return AccountHistory(meter: meter, value: AllowanceFacts.history(it, points: series?.points ?? []), series: series, reset: reset)
        }
        let first = history(primary)
        if first?.canReplay != true, primary.id != "week",
           let week = account.meters.first(where: { $0.id == "week" && $0.current != nil }),
           let other = history(week), other.canReplay { return other }
        return first
    }
    /// Read once on opening or changing period. Snapshot updates supply the current endpoint.
    private func loadHistory() {
        history?.cancel(); history = nil
        guard isOpen, !isInert, !model.isPreview, let id = openAccount, let m = openMeter, let it = m.allowance else { return }
        let name = AccountsPicture.series(id, m.id)
        if weekSeries[name] != nil, Date().timeIntervalSince(weekReadAt) < 300 { return }
        history = Task { [weak self, model] in
            guard !Task.isCancelled else { return }
            await model.loadSeries(prefix: name, hours: it.length / 3600)
            guard !Task.isCancelled, let self, self.openAccount == id, m.id != "week",
                  self.accountHistory(of: id)?.canReplay != true,
                  let account = self.accountsPart.accounts.all.first(where: { $0.id == id }),
                  let week = account.meters.first(where: { $0.id == "week" && $0.current != nil })?.allowance else { return }
            let fallback = AccountsPicture.series(id, "week")
            guard !self.weekNames.contains(fallback) else { return }
            await model.loadSeries(prefix: fallback, hours: week.length / 3600)
        }
    }

    // MARK: By Mac or by account

    /// Seen at once and saved as the owner's choice, on every Mac. Put back when the helper does not take it.
    var arrangement: CataloguePanel.Group { get { framePart.layout.side } set { arrange(newValue) } }
    /// The week as lines or as rings, in one click. Nil is neither.
    var weekStyle: PanelChart.Style? {
        get { framePart.layout.weekStyle }
        set {
            guard !isInert, let s = newValue, s != model.panel.weekStyle else { return }
            // Three other graphs were chosen: which of them makes room is not for this switch to say.
            if let next = model.panel.drawingWeek(s) { choose(next) } else { MenuGraphs.edit(0); links.openSettings("menubar") }
        }
    }
    private func arrange(_ g: CataloguePanel.Group) {
        guard !isInert, framePart.layout.isOffered, g != framePart.layout.side, !actions.busy.contains("arrange") else { return }
        let was = model.panel, next = was.turned(to: g), edit = next.changes(from: was); guard case .object(let sent) = edit else { return }
        turned = CACurrentMediaTime(); change { model.panel = next; update() }
        guard !model.pretends("catalogue", sent) else { return }
        actions.attempt("arrange", "catalogue", ["action": "set", "entries": .object(["panel": edit])], then: { [model] in Task { await model.loadPanelLayout() } }, failed: { [weak self, model] in self?.change { model.panel.group = was.group; model.panel.sections = was.sections; self?.update() }; Task { await model.loadPanelLayout() } })
    }

    // MARK: Doing things

    public func openDashboard() { links.openDashboard() }
    /// The main window at the very thing that was picked, even when it is open at another page.
    private func window(_ go: (DashStore) -> Void) { if !model.isPreview || AppModel.heard != nil { let d = DashStore.kept(for: model); go(d); if model.isPreview { _ = model.pretends("main window", ["page": .string(d.part.rawValue)]) } }; links.openDashboard() }
    public func openSettings() { links.openSettings("") }
    public func quit() { links.quit() }
    /// The window at what needs the owner, for a click on a notification.
    public func review() { activate(.review) }
    public func choose(account id: String) { show(account: id); reveals += 1 }

    func toggleItems() { change { showsItems.toggle() } }
    func fix(_ f: PanelPicture.Fix) {
        switch f {
        case .startHelper: if model.isUnreadable { Task { await model.refresh() } } else if model.needsApproval { if !model.pretends("login items") { HelperApproval.open() } } else { actions.startHelper() }
        case .read: let hadKeys = cursor == .alert; toggleItems(); if hadKeys, showsItems { cursor = alertPart.alert?.app == nil ? .clear : .app }   // the button that was ringed has gone
        case .openAgent(let pid, let host): open(pid: pid, host: host)
        case .settings where [.storage, .backup].contains(alertPart.alert?.issue): window { $0.go(.saved) }      // the button says "Open saved chats"
        case .settings(let tab): links.openSettings(tab)
        case .dashboard:
            let a = alertPart.alert, id = a?.agent.flatMap { id in picture.agents.all.contains { $0.id == id } ? PanelStop.agent(id) : nil }
            activate(id ?? a?.mac.map(PanelStop.showMac) ?? .window)
        case .freeSpace: if let u = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { links.close(); NSWorkspace.shared.open(u) }
        case .linkRemove(let mac): actions.run("link/\(mac)", "link-remove", ["mac": .string(mac)])
        case .linkAllow(let mac): actions.run("link/\(mac)", "link-readd", ["mac": .string(mac)])
        }
    }
    private func open(pid: Int32, host: String) {
        guard !isOpening else { return }; isOpening = true; actions.clear("open")
        Task { let ok = await HoldingApp.open(pid: pid); isOpening = false; if ok { links.close() } else { actions.say(PanelWords.appNotOpened(Text.safe(host, max: 24)), beside: "open") } }
    }
    /// The keys go on to Undo, because the button they were on has gone.
    func clear(_ i: PanelPicture.Item) { let c = cursor; actions.clear(i) { [weak self] in self?.follow(c) } }
    func snooze(_ i: PanelPicture.Item) { let c = cursor; actions.snooze(i) { [weak self] in self?.follow(c) } }
    private func follow(_ was: PanelStop?) { if was != nil, cursor == nil || cursor == was, stops.contains(.undo) { cursor = .undo } }
    private func snoozed(_ row: String) -> PanelPicture.Item? { alertPart.snoozed.first { $0.row == row } }
    /// A while awake, or the end of the one that is running. No rule is changed. It is made with the words of the button and does what they say, however late the click:
    /// a timer that has just ended is not started again, and a newer one is not ended.
    static func timer(_ r: AwakeReport) -> [String: JSONValue] { r.preset.map { ["action": "end", "id": .string($0)] } ?? ["action": "start", "preset": true] }
    var isDown: Bool { if case .down = model.connection { true } else { false } }
    /// Every change to Keep awake made here, so that the eye it shuts can be opened again with one press.
    func awake(_ x: [String: JSONValue]) {
        let isEnd = x["action"] == "end"
        actions.run("awake", "awake-set", x, made: { [weak self] _, a in self?.awakeBack = (a?.data?["change"]?.string, isEnd) })
    }
    /// The eye that was shut here just now. Nil: a press opens its menu, as always.
    var reopensEye: [String: JSONValue]? {
        guard hadEye, !controlsPart.awakeHeld, !framePart.down, let b = awakeBack else { return nil }
        return b.change.map { ["action": "undo", "id": .string($0)] } ?? (b.isTimer && model.me?.awake?.report?.mode == .auto ? ["action": "start", "preset": true] : nil)
    }
    /// For pictures and tests: shut a moment ago.
    func shutsEye(change: String?, isTimer: Bool) { hadEye = true; awakeBack = (change, isTimer) }

    /// A Keep awake shortcut: timer, display or rules. What it could not do is said beside Keep awake.
    public func shortcut(_ name: String) { actions.run("awake", "awake-set", ["action": "toggle", "what": .string(name)]) }
    public func shortcutTaken() { actions.say(PanelWords.shortcutTaken, beside: "awake") }

    // MARK: Keys

    /// Tab moves from the scrolling rows to the fixed header and footer. Arrows keep their existing list order.
    var stops: [PanelStop] { rows + (isInert ? [] : (offersArrange && arranged == nil ? [.arrange] : []) + (offersWeek && arranged == nil ? [.weekly] : [])) + bar }
    /// Both are in the fixed header, so they are there whatever the list shows and however far it is scrolled. With a list the arrows still meet the switch at its head.
    var offersArrange: Bool { framePart.layout.isOffered && framePart.phase != .noAccounts }
    var offersWeek: Bool { framePart.phase != .noAccounts }
    private var rows: [PanelStop] {
        // In the order they stand: the switch and what the figures are at the top, the parts, then over the footer what asks for the person.
        let p = picture; var out: [PanelStop] = []
        if arranged != nil, p.phase == .ready { out.append(.arrange); if column != nil { out.append(.column) } }
        var asks: [PanelStop] = p.alert == nil ? [] : [.alert]
        if showsItems, let a = p.alert, !a.items.isEmpty { asks = (a.app == nil ? [] : [.app]) + [.less, .clear, .snooze] }
        if p.alerts > 1, !showsItems { asks.append(.review) }
        if actions.undo?.request != nil { asks.append(.undo) }
        func add<T>(_ r: PanelPicture.Rows<T>, _ l: CataloguePanel.List, _ stop: (T) -> PanelStop) { out += r.shown(whole.contains(l)).map(stop) + (r.all.count > r.most ? [.all(l)] : []) }
        var graphStops = graphsAbove.flatMap { g in [PanelStop.menu(g.slot)] + (canReplay(g.slot, g.graph) ? [.replay(g.slot)] : []) + [.plot(g.slot)] }
        if offersAnotherGraph { graphStops.append(.addAnotherGraph) }
        let list = graph == nil ? nil : graphPlace; if list == nil { out += graphStops }
        for s in p.layout.middle {
            if s == list { out += graphStops }
            switch s {
            case .usage: if p.phase == .noAccounts { out.append(.setUp) } else if p.phase == .ready { if arranged == nil, column != nil { out.append(.column) }; add(accounts, .usage) { .account($0.id) }; out = inApps(out); out += p.signIns.map(\.stop) }
            case .agents: if p.phase != .noAccounts { add(agents, .agents) { .agent($0.id) } }
            case .macs where isByMac:
                for g in groups.shown(whole.contains(.macs)) {
                    out.append(.mac(g.id)); if openMac == g.id { add(cut(g.agents, 1), .agents) { .agent($0.id) } }
                    if !isFolded(g) { out += shownAccounts(g).map { .signedIn(mac: g.id, account: $0.id) } }; out += g.signIns.map(\.stop); if openMac == g.id { out += [.showMac(g.id), .macOptions(g.id)] }
                }
                if groupedAccountCount > accounts.most { out.append(.all(.usage)) }
                if groups.all.count > groups.most { out.append(.all(.macs)) }; out += p.others.map { .account($0.id) }; out = inApps(out)
            case .macs: if !p.down, p.phase != .noAccounts { add(macs, .macs) { .mac($0.id) } }
            case .history: break
            case .today: if p.spend != nil { out.append(.today) }
            case .storage: out.append(.storage)
            case .backups: out.append(.backups)
            default: break
            }
        }
        if !p.snoozed.isEmpty { out.append(.snoozed); if showsSnoozed { out += p.snoozed.flatMap { [.clearLater($0.row), .snoozeLater($0.row)] } } }
        out += asks
        if p.layout.middle.contains(.history), p.history != nil { out.append(.history) }
        if offersGraph { out.append(.addGraph) }
        return out
    }
    /// The button that plays a graph is there: the graph has lines, and has said over which time.
    private func canReplay(_ slot: Int, _ g: PanelPicture.Graph) -> Bool { g.total?.lines.isEmpty == false && (cursors[slot].replay.isOn || cursors[slot].replay.track != nil) }
    var offersAnotherGraph: Bool { !isInert && graph != nil && picture.graphs.count < 3 }
    var offersGraph: Bool { picture.graphs.isEmpty && framePart.phase != .reading && !framePart.down }
    /// After each account that has a way into its maker's app, that way.
    private func inApps(_ all: [PanelStop]) -> [PanelStop] {
        let ids = Set(accountsPart.accounts.all.filter { $0.app != nil }.map(\.id)); guard !ids.isEmpty else { return all }
        return all.flatMap { s -> [PanelStop] in switch s { case .account(let id) where ids.contains(id): [s, .inApp(id, mac: nil)]; case .signedIn(let mac, let id) where ids.contains(id): [s, .inApp(id, mac: mac)]; default: [s] } }
    }
    private var bar: [PanelStop] { (updateLine.map { $0.act != .none } == true ? [.update] : []) + [.window] + switches + (isInert ? [] : [.refreshUsage]) + [.settings, .more, .quit] }
    /// While a click is at work, that is what the line says. Otherwise it is part of the picture like everything else.
    var updateLine: UpdateFlow.Line? { let f = UpdateFlow.one; return f.phase == .idle ? controlsPart.update : UpdateFlow.line(model.me, others: [], phase: f.phase) }
    /// Up and down go through the rows, past what only stands beside one, and stop once in the footer. Left and right move along the footer. Tab goes through everything.
    public func press(_ k: PanelKey) {
        finish()
        let bar = bar, all = k == .next || k == .previous ? stops : rows.filter(\.isRow) + [bar[0]], at = cursor.map { c in k != .next && k != .previous && bar.contains(c) ? bar[0] : c }.flatMap { all.firstIndex(of: $0) }
        switch k {
        case .down: cursor = at.map { all[min($0 + 1, all.count - 1)] } ?? all.first
        case .up: cursor = at.map { all[max($0 - 1, 0)] } ?? all.last
        case .next: cursor = at.map { all[($0 + 1) % all.count] } ?? all.first
        case .previous: cursor = at.map { all[($0 + all.count - 1) % all.count] } ?? all.last
        case .left, .right:
            if let c = cursor, let i = bar.firstIndex(of: c) { cursor = bar[min(max(i + (k == .right ? 1 : -1), 0), bar.count - 1)] }
            else if let g = graphsAbove.first(where: { cursor == .plot($0.slot) }), PanelGraph.pages(g.graph.chart), !g.graph.bars.isEmpty {
                weekPagers[g.slot].step(k == .right ? 1 : -1)
            }
            else if cursor == .arrange { arrangement = k == .left ? .account : .mac; if stops.contains(.arrange) { cursor = .arrange } }
            else if cursor == .weekly { weekStyle = k == .left ? .lines : .rings; if stops.contains(.weekly) { cursor = .weekly } }
            else if case .account(let id)? = cursor, isOpen(account: id) != (k == .right) { toggle(account: id) }
            else if case .signedIn(let mac, let id)? = cursor, isOpen(account: id, under: mac) != (k == .right) { toggle(account: id, under: mac) }
            else if case .mac(let id)? = cursor, isByMac, (openMac == id) != (k == .right) { toggle(mac: id) }
            else if cursor == .alert, k == .right, !showsItems, alertPart.alert?.items.isEmpty == false { toggleItems(); cursor = .clear }
            else if [.app, .clear, .snooze, .less].contains(cursor), k == .left { toggleItems(); cursor = .alert }
        case .refreshUsage: activate(.refreshUsage)
        case .activate: if let c = cursor { activate(c) }
        }
        if let c = cursor, c != stood { stood = c; switch c { case .account, .signedIn: rests(on: c, byKeys: true); default: leaves() } }
    }
    /// Where the keys stood last.
    @ObservationIgnored private var stood: PanelStop?
    func pointerMoved() { if cursor != nil { cursor = nil }; stood = nil; if rested?.byKeys == true { leaves() } }      // the keys are done with that row
    func activate(_ s: PanelStop) {
        if model.isPreview { pressed = s }
        finish()
        switch s {
        case .account(let id): return toggle(account: id)
        case .signedIn(let mac, let id): return toggle(account: id, under: mac)
        case .mac(let id) where isByMac: return toggle(mac: id)
        case .arrange: arrangement = arrangement == .mac ? .account : .mac; return
        case .weekly: weekStyle = weekStyle == .lines ? .rings : .lines; return
        case .all(let l): change { if whole.contains(l) { whole.remove(l) } else { whole.insert(l) } }; return
        default: break
        }
        guard !isInert else { return }
        switch s {
        case .alert: if let a = alertPart.alert { fix(a.fix) }
        case .app: if let f = alertPart.alert?.app { fix(f) }
        case .clear: if let i = alertPart.alert?.items.first { clear(i) }
        case .snooze: if let i = alertPart.alert?.items.first { snooze(i) }
        case .undo: actions.undoLast()
        case .snoozed: change { showsSnoozed.toggle() }
        case .clearLater(let r): if let i = snoozed(r) { clear(i) }
        case .snoozeLater(let r): if let i = snoozed(r) { snooze(i) }
        case .less: toggleItems(); if cursor != nil { cursor = .alert }
        case .refreshUsage: refreshUsage()
        case .window: links.openDashboard()
        case .settings: links.openSettings("")
        case .today: window { $0.go(.tokens) }
        case .graph: showGraph()
        case .otherGraph(let i): showGraph(at: i)
        case .replay(let i): let r = cursors[i].replay; if r.isOn { r.stop() } else { r.begin() }      // from here on the keys are the replay's
        case .update: UpdateFlow.one.click(model)
        case .review: window { $0.go(.overview) }
        case .mac(let id), .showMac(let id): window { $0.open(mac: id) }
        case .history: if picture.history?.isSetupLeft == true { links.openSettings("setup") } else { window { $0.go(.history) } }
        case .agent(let id): if let a = picture.agents.all.first(where: { $0.id == id }) { if let pid = a.pid { open(pid: pid, host: a.host) } else { window { $0.go { $0.page = .overview; $0.agent = id } } } }
        case .setUp: links.openSettings("accounts")
        case .storage: links.openSettings("storage")
        case .backups: links.openSettings("backups")
        case .awake: if let x = reopensEye { awakeBack = nil; awake(x) } else { popMenu(s) }
        case .vpn, .more, .graphMenu, .otherMenu, .addGraph, .addAnotherGraph, .column, .macOptions: popMenu(s)
        case .inApp(let id, _): if !model.pretends("open an account", ["id": .string(id)]), let app = accountsPart.accounts.all.first(where: { $0.id == id })?.app { OpenAccountStore.shared.open(app: app, for: id, self) }
        case .signIn(let p, let mac): signIn(p, on: mac)
        case .quit: quit()
        case .sync: if model.fleet.map({ $0.macs.count < 2 }) ?? true { links.openSettings("macs") } else { popMenu(.sync) }
        case .account, .signedIn, .arrange, .weekly, .all: break
        }
    }
    /// The maker's own command in a terminal, for this Mac or one that answers. A Mac that is away, or has no such command, opens in the window.
    private func signIn(_ p: Provider, on mac: String) {
        let isUp = !framePart.down && model.fleet?.macs.first { $0.id == mac }?.state == .live
        guard isUp || mac == model.fleet?.me, p.signIn(far: false) != nil else { return activate(.showMac(mac)) }
        if !model.pretends("sign in", ["provider": .string(p.rawValue)]) { OpenAccountStore.shared.signIn(p, on: mac, self) }
    }
    /// Tokens has one filter per group. A graph it can show as it stands opens at once, in the graph's own unit and for this visit only. Any other offers what comes nearest.
    struct GraphDestination {
        let title: String, measure: UsagePicture.Measure, filters: [UsageFilter]
        let range: UsageRange, group: UsageGroup?, wider: Bool
        @MainActor func open(_ s: DashStore) {
            s.visitTokens(in: measure) { p in
                p.range = range; p.day = nil; p.filters = filters
                // A breakdown by what is filtered already would be one row, and the picker does not offer it.
                let by = group ?? p.group; p.group = filters.contains { $0.group == by } ? DashStore.breakdown(after: by, filters) ?? by : by
            }
        }
    }

    func destinations(_ c: PanelChart) -> [GraphDestination] {
        guard let q = c.query(zone: TimeZone.current.identifier) else { return [] }
        var scope: [UsageFilter] = []
        if c.macs == .this {
            guard let me = model.me else { return [] }
            scope.append(.init(group: .mac, id: me.id, title: Text.safe(me.title, max: 40)))
        }
        var selected: [UsageFilter] = []
        if let ids = c.only, let by = c.by.group, let rows = model.graph?.result(q)?.report?.rows {
            selected = rows.filter { ids.contains(c.by.selectionID($0.id)) }.map {
                .init(group: by, id: $0.id, title: Text.safe($0.title, max: 40))
            }
        }
        let measures: [UsagePicture.Measure] = [c.kind == .cost ? .cost : .tokens]
        func choices(_ title: String, _ filters: [UsageFilter], wider: Bool = false) -> [GraphDestination] {
            measures.map { GraphDestination(title: PanelWords.join([title, $0.title]), measure: $0,
                                           filters: scope + filters, range: c.period.range, group: c.by.group, wider: wider) }
        }
        if c.only == nil { return choices(DashWords.showUsage, []) }
        if c.only?.count == 1, let row = selected.first { return choices(row.title, [row]) }
        return choices(say("Panel.graph.fullReport"), [], wider: true) + selected.flatMap { choices($0.title, [$0]) }
    }

    func showGraph(at slot: Int = 0, account: PanelPicture.Graph.Bar? = nil) {
        guard !isInert, picture.graphs.indices.contains(slot) else { return }
        let c = picture.graphs[slot].chart
        if let ask = c.yearAsk {
            var filters: [UsageFilter] = []
            if let mac = ask.mac {
                let id = mac == "me" ? model.fleet?.me ?? mac : mac
                let name = model.fleet?.macs.first { $0.id == id }?.title ?? (mac == "me" ? GraphWords.thisMac : PanelWords.unknown)
                filters.append(.init(group: .mac, id: id, title: Text.safe(name, max: 40)))
            }
            if let id = ask.account {
                let name = model.fleet?.accounts.first { $0.id == id }?.displayName ?? PanelWords.unknown
                filters.append(.init(group: .account, id: id, title: Text.safe(name, max: 40)))
            }
            if let p = ask.provider { filters.append(.init(group: .provider, id: p.rawValue, title: p.title)) }
            window { s in
                s.activityYear = nil
                s.visitTokens(in: c.kind == .cost ? .cost : .tokens, activity: c.kind == .cost ? .cost : .tokens) { p in
                    p.day = nil; p.filters = filters; p.group = .project
                    if p.range == .reset && ask.account == nil { p.range = .days7 }
                }
            }
            return
        }
        if c.kind == .cpu { window { $0.open(mac: c.macs == .this ? model.me?.id : nil) }; return }
        if c.kind.isLimit {
            window { s in if let a = account { s.show(account: a.id, meter: a.meter) } else { s.go(.limits) } }
            return
        }
        let options = destinations(c)
        if options.count == 1, !options[0].wider {
            window { options[0].open($0) }; return
        }
        guard !options.isEmpty, let host, let r = places[.menu(slot)] else { return }
        let menu = PanelMenu()
        for option in options { menu.add(option.title) { [weak self] in self?.window { option.open($0) } } }
        menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: host.isFlipped ? r.maxY + 4 : host.bounds.height - r.maxY - 4), in: host)
    }
    /// The same menu from the icon itself, for a right click.
    public func appMenu() -> NSMenu { PanelMenus.more(self, fromIcon: true) }
    func popMenu(_ s: PanelStop) {
        guard let host, let r = places[s] else { return }
        let menu = switch s { case .awake: PanelMenus.awake(self); case .vpn: PanelMenus.vpn(self); case .sync: PanelMenus.sync(self); case .graphMenu, .addGraph: PanelMenus.graph(self); case .addAnotherGraph: PanelMenus.graph(self, at: model.panel.charts.count); case .otherMenu(let i): PanelMenus.graph(self, at: i); case .column: PanelMenus.column(self); case .macOptions(let id): PanelMenus.mac(self, id); default: PanelMenus.more(self) }
        menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: host.isFlipped ? r.maxY + 4 : host.bounds.height - r.maxY - 4), in: host)
    }
}


extension PanelStop {
    static func menu(_ i: Int) -> Self { i == 0 ? .graphMenu : .otherMenu(i) }
    static func plot(_ i: Int) -> Self { i == 0 ? .graph : .otherGraph(i) }
}
