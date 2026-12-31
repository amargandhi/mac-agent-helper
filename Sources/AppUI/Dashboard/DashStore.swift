import AppKit
import Observation
import SwiftUI
import HelperCore

/// The ten pages in the sidebar, in the owner's order. Command-1 to Command-9, then Command-0.
enum DashPage: String, CaseIterable, Identifiable { case overview, history, reviews, macs, accounts, vpn, awake, speed, stats, connections
    /// The sidebar's first group is about the agents and what they use. The second is everything else the app does, also while it is off.
    static let main: [DashPage] = PageSpec.main, extras: [DashPage] = PageSpec.extras
    var id: String { rawValue }
    var title: String { PageSpec.page(self).title() }
    var shortcut: String { PageSpec.page(self).shortcut }
    var icon: Part { PageSpec.page(self).icon }
    /// The choices that are the whole page. The other pages have theirs one step deeper: `door`.
    var settings: SettingsTab? { PageSpec.page(self).home.settings }
    /// The choices about this page, opened from its toolbar and left with Back.
    var door: DashPart? { PageSpec.page(self).door?.part }
    /// Where the sidebar leads.
    var home: DashPart { PageSpec.page(self).home.part }
    /// The views of one page, side by side in a switch at its top. A part that is not here is opened from its page and left with Back.
    var tabs: [DashPart] { PageSpec.page(self).tabs }
}
/// What is on screen. Every part belongs to one page, so the page follows from it.
enum DashPart: String, CaseIterable, Identifiable { case now, watch, activity, chats, saved, look, findings, stopped, changed, compare, limits, tokens, vpn, awake, speed, stats, connections, historySettings = "history-settings", macSettings = "macs-settings", providerSettings = "accounts-settings"
    var id: String { rawValue }
    var page: DashPage { PageSpec.destination(self).page }
    var offersUsageRefresh: Bool { self == .now || self == .limits || self == .tokens || self == .watch }
    var title: String { PageSpec.destination(self).title() }
    /// The page of choices that stands here. Settings has none of these.
    var settings: SettingsTab? { PageSpec.destination(self).settings }
    /// Lists have the whole window. The bar over a page is as wide as the page.
    @MainActor var widest: CGFloat { PageSpec.destination(self).fullWidth ? .infinity : DashLook.widest }
    /// The window is called after its page, except in a part that is opened from it.
    var windowTitle: String { PageSpec.destination(self).windowTitle() }
}
enum MacSpan: Double, CaseIterable, Identifiable { case quarter = 6, day = 24, week = 168
    var id: Double { rawValue }; var seconds: TimeInterval { rawValue * 3600 } }
struct UsageFilter: Equatable, Hashable, Identifiable { var group: UsageGroup, id: String, title: String }

/// Everything that decides what a page shows, together, so Back brings all of it back.
struct DashPlace: Equatable {
    var part = DashPart.now
    /// Setting the page goes to its first part.
    var page: DashPage { get { part.page } set { part = newValue.home } }
    var agent: String?                                            // Overview
    var account: String?, meter: String?
    var range = UsageRange.days7, group = UsageGroup.project, filters: [UsageFilter] = [], day: Range<Date>?, dayTitle = ""
    var customDates: UsageDateSelection?
    var shownProviders = Set(Provider.allCases)
    /// nil: all of them, or the only one there is.
    var mac: String?, measure: MacsPicture.Measure?, drive: String?, span = MacSpan.day      // drive: the one whose graph is open
    var chats = ChatQuery(), runs: Set<String> = [], scope = ChatScope.titles, finding: String?      // History and Reviews
    var runsMac: String?, stopDays = RunDays.week, eventDays = RunDays.day
    var review: ModelsPicture.Group?, look = LookPlace()
}

/// What the main window shows and what is picked in it. Each page's picture is worked out here, once per change, and only for
/// the page on screen. While nobody can see the window it reads nothing and works nothing out.
@MainActor @Observable final class DashStore {
    private(set) var place = DashPlace()
    /// A selection inside the page need not invalidate the sidebar or window title.
    private(set) var part = DashPart.now
    private(set) var shell = DashShell()
    private(set) var overview = OverviewPicture()
    /// What Overview adds up, and over which time. nil: today, or the week while today has too little to draw.
    var workSpan: WorkPicture.Span? { didSet { workCursor.replay.stop(); workCursor.clear(); defaults?.set(workSpan?.rawValue, forKey: "overview.span"); draw() } }
    var workMeasure = WorkPicture.Measure.tokens { didSet { workCursor.replay.stop(); workCursor.clear(); draw() } }
    let workCursor = ChartCursor()
    /// The parts of a Mac that are open. All closed at first.
    var openParts: Set<String> = []
    /// The part that was opened from somewhere else on the page, until it has been brought into view.
    var revealed: String?
    private(set) var accounts = AccountsPicture()
    @ObservationIgnored private var drawnTracks: Int?
    var openLimitShare: UsageReport.OtherLimit?
    private(set) var usage = UsagePicture()
    private(set) var macs = MacsPicture()
    private(set) var agents = AgentsPicture()
    private(set) var history = HistoryPicture()
    private(set) var activity = ActivityPicture()
    private(set) var models = ModelsPicture()
    private(set) var detail: RunDetail?
    private(set) var isSeen = false
    private(set) var isFitting = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Goes up each time Command-F is pressed, so the page on screen can take the caret to its search field.
    private(set) var finds = 0
    /// Goes up each time the menu or its key asks for the sidebar, which belongs to the window.
    private(set) var sidebarTurns = 0
    func turnSidebar() { sidebarTurns += 1 }
    var activityMeasure = UsageYear.Measure.tokens { didSet { if activityMeasure != oldValue { heldActivity = nil } } }
    /// The same for the year of All activity, which has a unit of its own.
    @ObservationIgnored private var heldActivity: UsageYear.Measure?
    var activityYear: Int? { didSet { if oldValue != activityYear { updateReading() } } }
    /// The one unit of the Tokens page: its total, graph, providers and shares. It begins as Provider Settings says.
    var measure = UsagePicture.Measure.tokens { didSet { if measure != oldValue { usageCursor.replay.stop(); held = nil } } }
    /// The unit of the page while a way here shows another one. It is back when that visit ends, unless somebody picked one meanwhile.
    @ObservationIgnored private var held: UsagePicture.Measure?
    /// Kept on this Mac. nil or anything unknown: tokens.
    static let usualKey = "usage.measure"
    static func usualMeasure(_ d: UserDefaults?) -> UsagePicture.Measure { d?.string(forKey: usualKey).flatMap(UsagePicture.Measure.init).flatMap { UsagePicture.Measure.headlines.contains($0) ? $0 : nil } ?? .tokens }
    @ObservationIgnored private var usual = UsagePicture.Measure.tokens
    /// A new choice in Settings holds from the next look at the page. Without one, what was picked on the page stays.
    private func takeUsual() { let u = Self.usualMeasure(defaults); if u != usual { usual = u; measure = u } }
    /// Each day for itself instead of the running total.
    var usageWay = UsagePicture.Way.area { didSet { if usageWay != oldValue { usageCursor.replay.stop(); usageCursor.clear(); usageCursor.preview = nil } } }
    /// The search over the pages and settings in the sidebar. The chats have their own.
    var pageSearch = ""
    var search = "" { didSet { if search != oldValue { draw(); if part == .chats { if search.isEmpty, messagesFor != nil { endSearch() } else { chats.searched() } } } } }      // the chats
    private(set) var messagesFor: String? { didSet { if messagesFor != oldValue, hit != nil { hit = nil } } }
    /// The message or saved chat that was picked in what a search found. Its chat stands beside the list, and the search stays.
    private(set) var hit: String?
    var showsIdle = false
    /// The versions of the Macs beside each other, instead of all those of one Mac.
    var showsDifferences = false
    /// Where somebody is looking on each page's plot. Kept while readings come in, and let go when the subject changes.
    let accountCursor = ChartCursor(), usageCursor = ChartCursor(), macCursor = ChartCursor(), driveCursor = ChartCursor(), pastCursor = ChartCursor(), splitCursor = GraphCursor()

    @ObservationIgnored let model: AppModel
    @ObservationIgnored let reads: DashReads
    @ObservationIgnored let actions: PanelActions
    /// The chats of every Mac, and the reviews of them. Made when first looked at.
    @ObservationIgnored private var chatStore: ChatStore?
    var chats: ChatStore {
        if let chatStore { return chatStore }
        let store = ChatStore(self); chatStore = store; return store
    }
    @ObservationIgnored private(set) lazy var reviews = ReviewsStore(self)
    @ObservationIgnored private(set) lazy var look = LookStore(self)
    /// For the pages of choices. Made when one of them is first opened.
    @ObservationIgnored lazy var settings: SettingsStore = {      // the pages with choices, in this window
        let s = SettingsStore(model: model); s.isWindowSeen = { [weak self] in self?.isSeen == true }; return s
    }()
    let extras = SettingsNavigator()
    @ObservationIgnored private var lastUsage: UsageReport?
    private(set) var usageRefresh = 0
    var usageChartProblem: String?
    var showsReleases = true
    @ObservationIgnored private var past: [DashPlace] = []
    @ObservationIgnored private var ahead: [DashPlace] = []
    /// What arrived between two readings while the window was open: new questions.
    @ObservationIgnored private(set) var arrived: Set<String> = []
    @ObservationIgnored var clock: () -> Date = { Date() }

    @ObservationIgnored private let defaults: UserDefaults?
    init(model: AppModel, part: DashPart = .now, defaults: UserDefaults? = .standard) {
        self.defaults = model.isPreview ? nil : defaults
        self.model = model; reads = DashReads(model: model); actions = PanelActions(model: model); self.part = part; place.part = part; isSeen = model.isPreview
        if let defaults = self.defaults { workSpan = defaults.string(forKey: "overview.span").flatMap(WorkPicture.Span.init) }
        takeUsual()
        if model.isPreview { draw() }
    }
    /// Kept between openings, so a window opened again shows its last readings in its first frame.
    static func kept(for model: AppModel) -> DashStore { if let l = last, l.model === model { return l.store }; let s = model.isPreview ? DashPreview.overview.store : DashStore(model: model); last = (model, s); return s }
    /// Made-up data has a store of its own, so the model that asked is kept beside it: a link must reach the window that is open.
    private static var last: (model: AppModel, store: DashStore)?
    /// What History and Reviews read when the store they belong to has gone.
    static let gone = DashStore(model: AppModel(previewFleet: .init(me: "", macs: [], accounts: [], needs: [], events: []), series: [:]))
    var page: DashPage { part.page }

    // MARK: Moving about

    /// A page with views side by side opens at the one that was last seen.
    /// The page's own row leads back from its settings to the tab that was open.
    func go(_ p: DashPage) { let to = tab[p] ?? p.home; if p != page || !p.tabs.contains(part) { go { $0.part = to } } }
    func go(_ p: DashPart) { go { $0.part = p } }
    @ObservationIgnored private var tab: [DashPage: DashPart] = [:]
    /// One move applies the whole destination at once. Asking for the same place twice is not a move.
    func go(_ change: (inout DashPlace) -> Void) {
        var next = place; change(&next); guard next != place else { return }
        var was = place; if was.part != next.part { was.scope = .titles }; past.append(was); if past.count > 50 { past.removeFirst() }; ahead = []; land(next)
    }
    func back() { guard let p = past.popLast() else { return }; ahead.append(place); land(p) }
    func forward() { guard let p = ahead.popLast() else { return }; past.append(place); land(p) }
    /// A change on the same page, such as a longer period. Not a place to come back to.
    private func set(_ change: (inout DashPlace) -> Void) { var next = place; change(&next); guard next != place else { return }; land(next) }
    private func land(_ next: DashPlace) {
        let was = place; place = next
        if part != next.part {
            if part == .changed { reads.stopReview() }
            part = next.part; cancelActions(); workCursor.replay.stop()
            if was.part == .tokens { if let own = held { measure = own }; if let own = heldActivity { activityMeasure = own } }
            if part == .tokens { takeUsual() }
        }
        put(\.canGoBack, !past.isEmpty); put(\.canGoForward, !ahead.isEmpty)
        if isSeen, part == .now, was.part == .now, was.agent != next.agent { drawDetail(); return }
        if next.page.tabs.contains(next.part) { tab[next.page] = next.part }
        if was.part != next.part {
            if reviewed != nil { reviewed = nil }
            actions.forgetUndo(); arrived = []; if !search.isEmpty { search = "" }; messagesFor = nil
            if was.part == .chats, let store = chatStore {
                store.left()
                if isSeen, !model.isPreview, largeHistory(store) {
                    // Drop paged lists and rebuild only the bounded rows. This also invalidates pending sorts.
                    store.reads.rest(); store.draw()
                }
            }
        }
        // Another subject ends a replay. New readings of the same one never do.
        for c in [accountCursor, usageCursor, macCursor, driveCursor, pastCursor] { c.replay.stop() }
        if was.account != next.account || was.meter != next.meter { accountCursor.clear(); pastCursor.clear(); splitCursor.clear() }
        let scopeChanged = was.range != next.range || was.day != next.day || was.customDates != next.customDates
            || was.shownProviders != next.shownProviders
        if scopeChanged { lastUsage = nil }
        if scopeChanged || was.filters != next.filters || was.group != next.group { usageCursor.clear(); usageCursor.preview = nil }
        if was.mac != next.mac { let at = { (id: String?) in id.flatMap { id in self.model.fleet?.macs.firstIndex { $0.id == id } } ?? -1 }; macSide = at(next.mac) >= at(was.mac) ? 1 : -1 }
        if was.span != next.span || was.mac != next.mac { macCursor.clear(); macCursor.preview = nil }
        if was.drive != next.drive || was.span != next.span { driveCursor.clear(); driveCursor.preview = nil }
        // What was clicked in History is seen first, and the list comes in the picture after it.
        if was.part == .chats, next.part == .chats, was.chats != next.chats, isSeen, !model.isPreview {
            chats.picked(); drawing?.cancel(); drawing = Task { [weak self] in try? await Task.sleep(for: .milliseconds(16)); guard !Task.isCancelled else { return }; self?.draw() }; return
        }
        draw()
    }
    @ObservationIgnored private var drawing: Task<Void, Never>?
    /// The agent's own sheet, which stands on Overview.
    func showAgent(_ id: String) { go { $0.part = .now; $0.agent = id } }
    func pick(agent id: String?) { set { $0.agent = id } }
    func show(account id: String, meter: String? = nil) { if part == .limits { set { $0.account = id; $0.meter = meter } } else { go { $0.part = .limits; $0.account = id; $0.meter = meter } } }
    func pick(meter id: String) { set { $0.meter = id } }
    func showUsage(of a: AccountsPicture.Row) { go { $0.part = .tokens; $0.customDates = nil; $0.shownProviders = Set(Provider.allCases); $0.filters = [.init(group: .account, id: a.id, title: a.account.name)]; $0.range = a.week?.to != nil ? .reset : .days7; $0.group = .project; $0.day = nil } }
    /// The tokens of Overview on their own page: the same figure over the same time.
    func showTokens(_ s: WorkPicture.Span) { visitTokens(in: .tokens) { $0.range = s == .today ? .today : .days7; $0.group = .project; $0.filters = []; $0.day = nil } }
    /// The Tokens page in the unit of what was pressed, for this visit only. `activity`: the unit of its year, where that was pressed.
    func visitTokens(in m: UsagePicture.Measure, activity: UsageYear.Measure? = nil, _ change: (inout DashPlace) -> Void) {
        go { $0.part = .tokens; $0.shownProviders = Set(Provider.allCases); change(&$0); if $0.range != .custom { $0.customDates = nil } }
        if let activity, activity != activityMeasure { let own = heldActivity ?? activityMeasure; activityMeasure = activity; heldActivity = own }
        guard measure != m else { return }
        let own = held ?? measure; measure = m; held = own
    }
    /// Where something that happened can be looked at.
    func open(_ e: ActivityPicture.Event) {
        switch e.place { case .mac: open(mac: e.macID); case .account(let id): show(account: id); case .limits: go(.limits); case .saved: go(.saved); case .now: go(.now) }
    }
    /// One Mac, or all of them. A place to come back to, as the views of the other pages are. From another page it starts with the day's work.
    func open(mac id: String?) { go { if $0.part != .compare { $0.part = .compare; $0.measure = nil }; if $0.drive?.hasPrefix("net|") != true || id == nil { $0.drive = nil }; $0.mac = id } }
    /// The next view at the top of this page, round and round: the Macs, or Limits and Tokens.
    func step(_ n: Int) {
        if part == .compare { let all = [nil] + macs.tabs.map { Optional($0.id) }; guard macs.tabs.count > 1, let i = all.firstIndex(of: shownMac) else { return }; open(mac: all[(i + n + all.count) % all.count]) }
        else if let i = page.tabs.firstIndex(of: part) { go(page.tabs[(i + n + page.tabs.count) % page.tabs.count]) }
    }
    /// The first is all of them, then each Mac in the owner's order.
    func show(tab i: Int) {
        if part == .compare { if macs.tabs.count > 1, i <= macs.tabs.count { open(mac: i == 0 ? nil : macs.tabs[i - 1].id) } }
        else if page.tabs.indices.contains(i) { go(page.tabs[i]) }
    }
    /// 1 when the Mac now shown stands after the last one, -1 when before: the page comes in from that side.
    private(set) var macSide = 1
    func pick(measure m: MacsPicture.Measure?) { set { $0.measure = m } }
    func pick(span s: MacSpan) { set { $0.span = s } }
    /// nil closes the graph again.
    func pick(drive id: String?) { set { $0.drive = id } }
    func pick(days d: RunDays) { set { if $0.part == .activity { $0.eventDays = d } else { $0.stopDays = d } } }
    func pick(runsMac id: String?) { let id = id == model.fleet?.me ? nil : id; set { $0.runsMac = id } }
    func review() { go(.changed) }
    func pick(review g: ModelsPicture.Group) { set { $0.review = g } }
    /// The chats of one Mac, account, project or model, for whoever wants to see what is behind a figure.
    func showChats(_ f: ChatField, _ value: String, in s: ChatSpan? = nil, on mac: String? = nil) { go { $0.part = .chats; var q = ChatQuery(); q.span = s ?? $0.chats.span; q.only[f] = value; if let mac { q.only[.mac] = mac }; $0.chats = q; $0.runs = []; $0.scope = .titles } }
    func showRuns(on mac: String) { showChats(.mac, mac) }
    /// The chats something rests on, whenever they ran.
    func showChats(_ ids: [String], called title: String, _ from: Date, _ to: Date) { go { $0.part = .chats; var q = ChatQuery(); q.picked = ids; q.pickedTitle = title; q.pickedSpan = from..<max(to, from.addingTimeInterval(1)); $0.chats = q; $0.runs = ids.count == 1 ? Set(ids) : []; $0.scope = .titles } }
    /// The chats an error came up in.
    func showChats(of s: AgentsPicture.Stop) { showChats(s.chats, called: s.text, s.first, s.last) }
    func showChat(_ id: String) { go { $0.part = .chats; $0.chats = ChatQuery(); $0.runs = [id]; $0.scope = .titles } }
    func narrow(_ change: (inout ChatQuery) -> Void) { set { change(&$0.chats); $0.runs = [] } }
    func choose(_ ids: Set<String>) { set { $0.runs = ids } }
    func pick(finding id: String?) { set { $0.finding = id } }
    func pick(_ change: (inout LookPlace) -> Void) { set { change(&$0.look) } }

    // MARK: Keeping up

    // In the app, AppKit owns visibility. Attaching the host alone is not a reason to start a read.
    @ObservationIgnored private var managed = false
    @ObservationIgnored private var prepared: (part: DashPart, changes: Int)?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var retrying: Task<Void, Never>?
    // The live snapshot can itself change the reading (notably the latest limit time).
    // Only leaving the page or hiding the window should cancel the follow-up.
    private(set) var refreshingUsage: Task<Void, Never>?
    var usageFeedback: String?
    @ObservationIgnored private var refreshingLimits: Reading?
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var fitting: Task<Void, Never>?

    func prepare() {
        managed = true
        guard !isSeen else { return }
        // These two stores can ask for a selected chat as part of drawing. Keep their last picture until visible.
        guard part != .chats, part != .findings else { return }
        draw(force: true); prepared = (part, model.changes)
    }
    func seen(_ yes: Bool) { if !managed { visible(yes) } }
    func visible(_ yes: Bool) {
        guard !model.isPreview, yes != isSeen else { return }
        isSeen = yes
        if yes {
            if prepared?.part == part, prepared?.changes == model.changes { updateReading() } else { draw() }
            prepared = nil
            if let q = messagesFor, part == .chats, (place.scope == .saved ? reads.saved == nil : reads.hits == nil) {
                lookFor(q, in: place.scope)
            }
        } else {
            following?.cancel(); following = nil; cancelActions()
            // Covering a window pauses work. Undo, open rows and unfinished choices belong to the window.
            reads.rest(keeping: reading)
            if part != .now { workInputs = nil }
            if part != .tokens { lastUsage = nil; tokenInputs = nil; usage = UsagePicture() }
            if part != .limits { accounts = AccountsPicture() }
            if part != .compare { macs = MacsPicture() }
            if part != .stopped { agents = AgentsPicture() }
            if part != .activity { activity = ActivityPicture() }
            if part != .chats && part != .saved { history = HistoryPicture() }
            updateReading()
        }
    }
    private func largeHistory(_ store: ChatStore) -> Bool {
        store.rows.count > ChatReads.page || store.reads.lists.values.contains { $0.facts.count > ChatReads.page }
    }
    /// A large History view can still hold its old store. Release the host along with it.
    @discardableResult func closed() -> Bool {
        visible(false)
        if reviewed != nil { reviewed = nil }
        actions.forgetUndo(); look.forget()
        for c in [workCursor, accountCursor, usageCursor, macCursor, driveCursor, pastCursor] { c.replay.stop() }
        if let store = chatStore {
            let large = largeHistory(store), heard = store.reads.hasHeardAway
            store.forget()
            // Overview and the reviews name chats of the other Macs too. Both are drawn anew before they are seen.
            if heard { overview = OverviewPicture(); detail = nil; workInputs = nil; reviews.draw() }
            if messagesFor != nil { history = HistoryPicture() }      // what a search found, in the words of the chats
            if large {
                let fresh = ChatStore(self)
                if fresh.sort != store.sort { fresh.sort = store.sort }
                chatStore = fresh; workInputs = nil
                return false
            }
        }
        return part.settings == nil
    }
    private func cancelActions() {
        refreshingUsage?.cancel(); refreshingUsage = nil; refreshingLimits = nil; usageFeedback = nil
        retrying?.cancel(); searching?.cancel(); fitting?.cancel()
        retrying = nil; searching = nil; fitting = nil
        if isFitting { isFitting = false }
    }
    fileprivate static func discard(_ model: AppModel) {
        if let l = last, l.model === model, !l.store.isSeen || model.isPreview { last = nil }
    }
    func played(_ id: String) { arrived.remove(id) }

    /// The feed observes just this value. A changed point or a new label does not rebuild its task identifier in body.
    struct Reading: Equatable {
        var part: DashPart, isSeen: Bool, visit = 0, usage: UsageQuery? = nil, names: [String] = [], hours: Double = 0
        var year: UsageYear.Ask? = nil
        var hasPast = false, hasAccounts = false
        var limitStarts: [String: Date] = [:]
        var agents = "", chats: ChatQuery? = nil, look: LookPlace? = nil, limitRead: Date? = nil
        var span: WorkPicture.Span? = nil, measure: WorkPicture.Measure? = nil
        /// The limit the split by Mac is about. Choosing another limit asks for its split.
        var split: DashReads.SplitKey? = nil
        /// accounts.shown: another choice there asks again, without the providers now hidden.
        var shown = ProvidersShown()
    }
    private(set) var reading = Reading(part: .now, isSeen: false)
    private func updateReading() {
        var r = Reading(part: part, isSeen: isSeen && shell.hasFleet); r.shown = model.shown
        if r.isSeen {
            switch part {
            case .now: r.span = workSpan; r.measure = workSpan == nil ? workMeasure : nil
            case .tokens: r.usage = query; r.year = activityAsk
            case .limits:
                // List rows need only the current period. The selected limit can also replay the preceding burn.
                r.hours = 170
                r.hasPast = accounts.hasPast; r.hasAccounts = !accounts.rows.isEmpty
                func add(_ id: String, _ meter: PanelPicture.Meter?) {
                    guard let meter, let allowance = meter.allowance else { return }
                    let name = AccountsPicture.series(id, meter.id)
                    let observed = accounts.chosen?.id == id ? reset(account: id, window: meter.id, length: allowance.length) : nil
                    let from = UsageReplay.historyStart(from: allowance.from, length: allowance.length, reset: observed)
                    if r.limitStarts.updateValue(from, forKey: name) == nil { r.names.append(name) }
                }
                for row in accounts.rows {
                    let meter = row.meter
                    add(row.id, meter)
                    if let at = meter?.allowance?.readAt { r.limitRead = max(r.limitRead ?? at, at) }
                }
                if let a = accounts.chosen { for limit in accounts.limits { add(a.id, limit.meter) } }
                if let f = DashFacts(model, now: clock()), let a = accounts.chosen?.id, let m = accounts.meter { r.split = AccountsPicture.splitKey(a, m, f) }
            case .compare:
                let one = shownMac.map { MacsPicture.names(macs.measure, $0) + (macs.storage.chosen.map { [StoragePicture.series($0)] } ?? []) }
                r.names = one ?? (model.fleet?.macs ?? []).map { MacsPicture.name(place.measure, $0.id) }
                r.hours = place.span.rawValue
            case .stopped: r.agents = "\(place.runsMac ?? "")|\(place.stopDays)"
            case .activity: r.agents = "\(place.eventDays)"
            case .chats: r.chats = place.chats
            case .look: r.look = place.look
            default: break
            }
        }
        r.visit = reading.visit
        if reading != r { r.visit += 1; following?.cancel(); retrying?.cancel(); reading = r }
    }
    /// One cancellable job per displayed question. A fast hide and reveal can happen between SwiftUI updates.
    func follow() async {
        let r = reading
        guard r.isSeen, !model.isPreview, r.part.settings == nil, !Task.isCancelled else { return }
        following?.cancel()
        let job = Task { [weak self] in
            var retryGraphs = false
            while !Task.isCancelled, let self, self.reading == r {
                if retryGraphs { await self.readGraphs(r) }
                else if r.part == .limits, let active = self.refreshingUsage,
                        self.refreshingLimits == nil || self.refreshingLimits == r {
                    // The live snapshot can trigger this feed before refreshNow returns.
                    await active.value
                }
                else { await self.read(r) }
                guard !Task.isCancelled, self.reading == r else { return }
                self.draw()
                if r.part == .limits {
                    guard !r.names.isEmpty, self.reads.trackProblem != nil || r.names.contains(where: { self.reads.track($0)?.isPartial ?? true }) else { return }
                    retryGraphs = true
                }
                let wait: Double = switch r.part {
                case .limits: 300  // Retry missing series even if the account reading does not change.
                case .tokens: self.usage.isCounting ? 20 : 60
                case .chats: 30
                case .look, .stopped, .changed: 600
                case .activity: 120
                case .saved: self.reads.copies?.value?.state == "running" ? 5 : 60
                default: 60
                }
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 10))
            }
        }
        following = job
        await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if following == job { following = nil }
    }
    private func readGraphs(_ r: Reading) async {
        let now = clock()
        await reads.load(r.names, from: now.addingTimeInterval(-r.hours * 3600), to: now, starts: r.limitStarts)
    }
    func read(_ r: Reading) async {
        func current() -> Bool { isSeen && r.isSeen && reading == r && !Task.isCancelled }
        guard current(), !model.isPreview else { return }
        switch r.part {
        case .now:
            // Ask for the chosen period first. The other one is needed too: today always stands beside a usual day of this week.
            let first = overview.work.tokens == nil, span = r.span ?? .today
            await reads.loadUsage(span.query); guard current() else { return }
            if first { draw() }
            await chats.readWeek(); guard current() else { return }
            await chats.readNames(); guard current() else { return }
            draw()
            await reads.loadUsage((span == .today ? WorkPicture.Span.week : .today).query); guard current() else { return }
            draw()
            // The overview shows current bars from the snapshot. Only Limits draws recorded series.
            await reads.loadCopies()
        case .limits, .compare:
            guard r.hasAccounts || !r.names.isEmpty else { return }
            await readGraphs(r)
            guard current() else { return }; draw()
            guard current() else { return }
            if r.part == .limits {
                if r.hasPast { await reads.loadPeriods(); guard current() else { return } }
                await reads.loadExtras()
                if current(), let k = r.split, await reads.loadSplit(k), current() { draw() }
            } else { await chats.readNames(); guard current() else { return }; await reads.loadGitHub { [weak self] in self?.draw() } }
        case .tokens:
            if let q = r.usage { await reads.loadUsage(q); if current() { usageRefresh &+= 1 } }
            if current() { draw(); await loadActivity() }
            if place.group == .project, current() { draw(); await model.tones.read(model) }
        case .chats: await reads.loadCopies(); if current() { await chats.read() }
        case .look: await look.read()
        case .findings: await reviews.read()
        case .stopped:
            await reads.loadStops(on: place.runsMac, place.stopDays); guard current() else { return }; draw()
            let q = whyQuery, t = clock(); var all = q; all.only[.stop] = nil
            for x in [q, limitQuery, all] + (q.span == .week ? [ReviewWhy.previous(all, t)] : []) {
                guard current() else { return }
                await chats.reads.count(x, now: t)
                guard current(), x == q || x == limitQuery, (chats.reads.sums[x]?.value.total.chats ?? 0) > 0 else { continue }
                await chats.reads.load(x, now: t)
                // A line needs when each of them was stopped.
                for _ in 0..<4 where chats.reads.lists[x]?.next != nil { guard current(), await chats.reads.more(x, now: t) else { break } }
            }
        case .changed: await reads.loadReview { [weak self] in self?.draw() }
        case .activity: await reads.loadEvents(place.eventDays); if current() { await chats.readNames() }
        case .saved: await reads.loadCopies()      // the rest comes with the live picture, and messages are read when asked for
        case .watch, .vpn, .awake, .speed, .stats, .connections, .historySettings, .macSettings, .providerSettings: break
        }
    }
    /// The chats an error ended, on the Mac and in the days of the page.
    private var whyQuery: ChatQuery { ReviewWhy.query(place.stopDays, mac: place.runsMac ?? model.fleet?.me) }
    private var limitQuery: ChatQuery { ReviewWhy.query(place.stopDays, mac: place.runsMac ?? model.fleet?.me, .limit) }
    /// Toolbar, View menu and Command-R use the same live request. Ordinary
    /// polling and retries of a failed report never start a provider check.
    func refreshPage() {
        guard part.offersUsageRefresh else { retry(); return }
        guard !model.pretends("read again"), isSeen, refreshingUsage == nil else { return }
        let page = part
        usageFeedback = nil
        refreshingUsage = Task {
            defer { if !Task.isCancelled { refreshingLimits = nil; refreshingUsage = nil } }
            guard !Task.isCancelled else { return }
            await model.refreshNow()
            guard !Task.isCancelled, isSeen, part == page else { return }
            // Capture this press's result before a panel refresh can replace it.
            var result = model.usageRefreshNote
            defer { if !Task.isCancelled { usageFeedback = result } }
            draw()
            guard !isDown, reading.isSeen else { return }
            let current = reading
            switch page {
            case .now:
                // Overview compares today with the week. Leave chat and copy
                // status reads on their own cadence.
                let first = overview.work.span
                await reads.loadUsage(first.query)
                guard !Task.isCancelled, current == reading else { return }
                draw()
                let second = (first == .today ? WorkPicture.Span.week : .today).query
                await reads.loadUsage(second)
                if reads.usageProblem(for: first.query) != nil || reads.usageProblem(for: second) != nil { result = DashWords.usageFailed }
            case .tokens:
                guard let query = current.usage else { return }
                await reads.loadUsage(query)
                guard !Task.isCancelled, current == reading else { return }
                if reads.usageProblem(for: query) != nil { result = DashWords.usageFailed }
                usageRefresh &+= 1
                draw(); await loadActivity(after: 0)
            case .limits:
                refreshingLimits = current
                reads.forgetPeriods()
                await read(current)
            case .watch:
                // WatchDoor takes the new accounts from the snapshot. The
                // streaming board is controlled exclusively by Start and Stop.
                return
            default: return
            }
            if !Task.isCancelled, current == reading { draw() }
        }
    }

    func retry() {
        _ = model.pretends("read again")
        guard isSeen, !model.isPreview else { return }
        retrying?.cancel()
        let r = reading
        retrying = Task {
            guard !Task.isCancelled else { return }
            if isDown || ![.look, .changed, .chats, .findings, .stopped, .activity].contains(r.part) { await model.refresh() }
            guard isSeen, !Task.isCancelled, reading == r else { return }
            if r.part == .now || r.part == .limits { refreshPage(); return }
            if part == .look { look.stale() }
            if part == .changed { await reads.loadReview(again: true) { [weak self] in self?.draw() } }
            else if let q = messagesFor { if place.scope == .saved { await reads.searchSaved(q) } else { await reads.search(q, on: place.runsMac) } }
            else { await read(r) }
            if !Task.isCancelled { draw() }
        }
    }

    /// Works the visible page out again. Views hear about it only when something they draw is different.
    func draw(force: Bool = false) {
        guard isSeen || force else { return }
        let t = clock(), f = DashFacts(model, folders: chatStore?.reads.folderNames ?? [:], now: t), p = place
        defer {
            let home = p.part == .now ? overview : nil
            put(\.shell, DashShell(model, f, lines: home == nil ? chatStore?.newestLines() ?? [] : [], now: t, home: home))
            updateReading()
        }
        switch p.part {
        case .now:
            reads.prepareOverview(at: t)
            var n = OverviewPicture(model, f, reads: reads, chats: chats, span: workSpan, measure: workMeasure, now: t)
            let had = Set(overview.alerts.map(\.id))
            // A clock tick can change a relative label without changing the chart's data or its time axis.
            let inputs = WorkInputs(bars: reads.usage(n.work.span.query)?.bars ?? [], chats: chats.reads.stamp,
                                    day: Calendar.current.startOfDay(for: t), zone: TimeZone.current.identifier, colours: Colours.store.value)
            let old = overview.work
            if n.phase == overview.phase, n.work.span == old.span, n.work.measure == old.measure,
               n.work.reading == old.reading, n.work.chats == old.chats, n.work.failed == old.failed, n.work.isRead == old.isRead, n.work.isWaiting == old.isWaiting,
               n.work.canDrawChats == old.canDrawChats, workInputs == inputs {
                // The usual figure by now does follow the clock, but it stands beside the chart.
                let day = n.work.day; n.work = old; n.work.day = day
            }
            workInputs = inputs
            if overview.phase == .ready, !model.isPreview { arrived.formUnion(n.alerts.map(\.id).filter { !had.contains($0) }) }
            put(\.overview, n); drawDetail()
        case .limits:
            let previous = drawnTracks == reads.trackVersion ? accounts : nil
            let n = AccountsPicture(f, chosen: p.account, meter: p.meter, reads: reads, isLeft: model.panel.limits == .left, now: t, previous: previous)
            drawnTracks = reads.trackVersion
            if accounts.chosen?.id != n.chosen?.id || accounts.meter?.id != n.meter?.id || accounts.allowance?.from != n.allowance?.from {
                accountCursor.clear(); accountCursor.preview = nil
            }
            put(\.accounts, n)
        case .tokens: drawUsage(t)
        case .compare:
            var n = MacsPicture(f, chosen: shownMac, measure: p.measure, drive: p.drive, span: p.span, reads: reads, now: t)
            n.isGone = p.mac != nil && f != nil && p.mac != shownMac
            macCursor.shift(by: t.timeIntervalSince(macs.day.to), length: n.day.length)
            if let old = macs.storage.space, let space = n.storage.space {
                driveCursor.shift(by: space.now.timeIntervalSince(old.now), length: space.now.timeIntervalSince(space.from))
            }
            put(\.macs, n)
        case .chats: chats.draw(); put(\.history, HistoryPicture(f, hitsFor: messagesFor, isSaved: p.scope == .saved, mac: p.runsMac, reads: reads, now: t))
        case .stopped:
            var n = AgentsPicture(f, days: p.stopDays, mac: p.runsMac, reads: reads, now: t); let q = whyQuery, s = chats.reads.sums; var all = q; all.only[.stop] = nil
            let b = ReviewWhy.previous(all, t)
            // Limits have the colour of the account that met the most of them.
            let l = limitQuery, held = Dictionary(grouping: chats.reads.lists[l]?.facts ?? [], by: \.provider).max { ($0.value.count, $1.key.rawValue) < ($1.value.count, $0.key.rawValue) }?.key
            n.why = ReviewWhy(q, errors: s[q]?.value, limited: s[l]?.value, before: s[b]?.value, all: s[all]?.value, ended: chats.reads.stops(q), held: chats.reads.stops(l), ink: held.map { ProviderInk.color($0) } ?? ChartInk.aim, now: t)
            put(\.agents, n)
        case .look: look.draw()
        case .findings: reviews.draw()
        case .changed: put(\.models, ModelsPicture(reads.review, f, group: p.review, isScanning: reads.isScanning, problem: reads.reviewProblem, isDown: isDown, shown: model.shown, now: t))
        case .saved: put(\.history, HistoryPicture(f, hitsFor: nil, isSaved: false, mac: nil, reads: reads, now: t))
        case .activity: put(\.activity, ActivityPicture(f, days: p.eventDays, mac: p.runsMac, reads: reads, folders: chatStore?.reads.folderNames ?? [:], now: t))
        case .watch, .vpn, .awake, .speed, .stats, .connections, .historySettings, .macSettings, .providerSettings: break      // these read for themselves
        }
    }
    private struct WorkInputs: Equatable {
        let bars: [UsageBar], chats: Int, day: Date, zone: String, colours: ChartColours
        static func == (a: Self, b: Self) -> Bool {
            guard a.chats == b.chats, a.day == b.day, a.zone == b.zone, a.colours == b.colours else { return false }
            // The last hour's end follows the clock even when the helper has counted no new tokens.
            return a.bars == b.bars || a.bars.elementsEqual(b.bars) { $0.from == $1.from && $0.parts == $1.parts }
        }
    }
    @ObservationIgnored private var workInputs: WorkInputs?
    private func drawDetail() {
        let agent = place.agent.flatMap { id in overview.agents.first { $0.id == id } ?? overview.idle.first { $0.id == id } }
        put(\.detail, agent.map { RunDetail($0) })
    }
    private func put<T: Equatable>(_ k: ReferenceWritableKeyPath<DashStore, T>, _ v: T) { if self[keyPath: k] != v { self[keyPath: k] = v } }
    var isDown: Bool { if case .down = model.connection { true } else { false } }

    // MARK: Usage

    var query: UsageQuery {
        func only(_ g: UsageGroup) -> String? { place.filters.first { $0.group == g }?.id }
        let dates = place.day ?? (place.range == .custom ? place.customDates?.interval(at: clock()) : nil)
        var q = UsageQuery(dates == nil ? place.range : .custom, from: dates?.lowerBound, to: dates?.upperBound, by: place.group == .day ? nil : place.group, account: only(.account), mac: only(.mac), provider: only(.provider).flatMap(Provider.init), model: only(.model), project: only(.project), compare: true, zone: TimeZone.current.identifier)
        // Only those shown in the app can be chosen here. The helper leaves out the hidden ones (`DashReads.loadUsage`).
        let all = model.shown.all, shown = all.filter(place.shownProviders.contains)
        if q.provider == nil, !shown.isEmpty, shown.count < all.count {
            if shown.count == 1 { q.provider = shown.first } else { q.providers = shown }
        }
        q.app = only(.app); q.chat = only(.chat); q.lines = true; return q
    }
    var ranges: [UsageRange] { [.today, .days7, .days30, .days90, .month] + (place.filters.contains { $0.group == .account && !$0.id.isEmpty } ? [.reset] : []) }
    static let groups: [UsageGroup] = [.project, .chat, .account, .provider, .model, .app, .mac]
    /// "Since the reset" is about one account. Without one the period is the usual again.
    private static func fitRange(_ p: inout DashPlace) { if p.range == .reset, !p.filters.contains(where: { $0.group == .account && !$0.id.isEmpty }) { p.range = .days7 } }
    func pick(range r: UsageRange) { guard r != .custom else { return }; set { $0.range = r; $0.day = nil; $0.customDates = nil } }
    func pick(dates: Range<Date>) {
        guard !dates.isEmpty, dates.upperBound.timeIntervalSince(dates.lowerBound) <= 3 * 366 * 86400 else { return }
        set { $0.range = .custom; $0.day = nil; $0.customDates = .dates(dates) }
    }
    func pick(year: Int?) {
        let choice = UsageDateSelection.year(year)
        guard choice.interval(at: clock()) != nil else { return }
        set { $0.range = .custom; $0.day = nil; $0.customDates = choice }
    }
    var visibleProviders: Set<Provider> {
        if let single = query.provider { return [single] }
        let all = Set(model.shown.all), some = place.shownProviders.intersection(all)
        return some.isEmpty ? all : some
    }
    /// The providers the app shows, which are the ones this page can show.
    var allProviders: [Provider] { model.shown.all }
    /// accounts.shown changed: what was read about the others is let go, and the page asks again.
    func providersChanged() { reads.forgetUsage(); draw() }
    func showProviders(_ shown: Set<Provider>) {
        guard !shown.isEmpty else { return }
        set { p in
            p.filters.removeAll { $0.group == .provider }
            p.shownProviders = shown
        }
    }
    func pick(group g: UsageGroup) { set { $0.group = g } }
    /// All of it in the graph, with the period before. Pressed again, the graph that stood there comes back.
    func toggleTotal() {
        if usageWay == .total { (usageBefore ?? .area).choose(in: self) }
        else { usageBefore = usageWay; UsagePicture.Way.total.choose(in: self) }
    }
    @ObservationIgnored private var usageBefore: UsagePicture.Way?
    /// Shows only one row's use, then breaks that down by what is most often asked next.
    func only(_ r: UsagePicture.Row) { only(UsageFilter(group: place.group, id: r.id, title: r.title)) }
    func only(_ filter: UsageFilter) {
        go { p in
            p.filters.removeAll { $0.group == filter.group }; p.filters.append(filter)
            if let next = Self.breakdown(after: filter.group, p.filters) { p.group = next }
        }
    }
    /// A click that waited to learn whether it was the first half of a double-click. What was on screen then can have gone.
    func only(_ filter: UsageFilter, of q: UsageQuery) { if q == query { only(filter) } }
    /// Into a project come its chats, into a chat its models, and into anything else its projects. Never what a filter has taken already.
    static func breakdown(after g: UsageGroup, _ filters: [UsageFilter]) -> UsageGroup? {
        let first: [UsageGroup] = g == .project ? [.chat] : g == .chat ? [.model] : [.project]
        return (first + [.project, .chat, .model, .account, .app, .mac]).first { g in !filters.contains { $0.group == g } }
    }
    /// One day, by the hour, with the filters kept. Back returns to the longer period.
    func only(_ b: UsagePicture.Bar) { open(day: b.from..<b.to, title: b.title) }
    func open(day: Range<Date>, title: String) { go { $0.day = day; $0.dayTitle = title } }
    /// Back along the path to its first steps. What is shown then is what stood there before.
    func keep(first n: Int) { go { p in guard n < p.filters.count || p.day != nil else { return }; if let next = p.filters.dropFirst(n).first { p.group = next.group }; p.filters = Array(p.filters.prefix(n)); p.day = nil; Self.fitRange(&p) } }
    /// The chat behind a figure, on the page where chats are read.
    func openChat(_ f: UsageFilter) { let r = usage.span; showChats([f.id], called: f.title, r.lowerBound, r.upperBound) }
    /// A name changed in the path or in a row. The path says the new one at once.
    func rename(_ f: UsageFilter, _ kind: String, to name: String) async -> Bool {
        guard await model.rename(kind, f.id, to: name) else { return false }
        let shown = name.isEmpty ? f.title : name; set { p in for i in p.filters.indices where p.filters[i].id == f.id && p.filters[i].group == f.group { p.filters[i].title = shown } }
        if isSeen, part == .tokens, !model.isPreview { await reads.loadUsage(query); draw() }; return true
    }
    func remove(_ f: UsageFilter?) { set { p in p.filters.removeAll { f == nil || $0 == f }; Self.fitRange(&p); if f == nil { p.day = nil; p.group = .project; p.shownProviders = Set(Provider.allCases) } } }
    // A fresh CPU or drive sample cannot change a report's hundreds of rows. Age labels still advance.
    private struct TokenInputs: Equatable {
        struct Account: Equatable { let id: String, provider: Provider, name: String }
        let query: UsageQuery, version: Int, problem: String?, down: Bool, me: String?
        let accounts: [Account], colours: ChartColours, tones: Int, halfMinute: Int
    }
    @ObservationIgnored private var tokenInputs: TokenInputs?
    private func drawUsage(_ t: Date) {
        let q = query, exact = reads.usage(q)
        // The same period and filters under another heading already has the total and the bars. Before that, the panel's own 30 days will do.
        let panel = q.range == .days30 && place.filters.isEmpty && place.day == nil && q.provider == nil && q.providers == nil ? model.usage : nil
        let near = exact ?? reads.usage(like: q) ?? panel
        if let near { lastUsage = near }
        let all = model.fleet?.accounts ?? [], problem = reads.usageProblem(for: q)
        if exact != nil {
            let inputs = TokenInputs(query: q, version: reads.usageVersion, problem: problem, down: isDown, me: model.fleet?.me,
                                     accounts: all.map { .init(id: $0.id, provider: $0.provider, name: $0.displayName) },
                                     colours: Colours.store.value, tones: model.tones.turn, halfMinute: Int(t.timeIntervalSince1970 / 30))
            guard inputs != tokenInputs else { return }
            tokenInputs = inputs
        } else { tokenInputs = nil }
        let inks = place.group == .project ? model.tones.colours(of: exact?.rows ?? []) : ChartColours.hues(all, own: Colours.accounts).mapValues(\.solid)
        put(\.usage, UsagePicture(lastUsage, rows: exact?.rows, left: exact?.rowsLeftOut ?? 0, group: place.group, isOld: near == nil, problem: problem, isDown: isDown, me: model.fleet?.me, names: AccountNames.short(all), inks: inks, now: t))
    }

    // MARK: Inside chats

    /// Return in the search field looks through the messages themselves, or the saved copies. Nothing searched for is kept.
    func searchMessages() {
        let q = search.trimmingCharacters(in: .whitespaces), s = place.scope; guard part == .chats, s != .titles, q.count > 1 else { return }
        messagesFor = q; hit = nil; if !place.runs.isEmpty { set { $0.runs = [] } }; reads.clearHits(); draw()
        if isSeen, !model.isPreview { lookFor(q, in: s) }
    }
    private func lookFor(_ q: String, in s: ChatScope) {
        let mac = place.runsMac
        searching?.cancel(); retrying?.cancel()
        searching = Task { if s == .saved { await reads.searchSaved(q) } else { await reads.search(q, on: mac) }; if !Task.isCancelled, messagesFor == q, place.scope == s { draw() } }
    }
    func pick(scope s: ChatScope) { guard s != place.scope else { return }; searching?.cancel(); retrying?.cancel(); messagesFor = nil; set { $0.scope = s; $0.runs = [] }; searchMessages() }
    /// Closes the chat at the right, and with it the message it was opened from.
    func closeChat() { if hit != nil { open(hit: nil) } else { chats.choose([]) } }
    func open(hit h: HistoryPicture.Hit?) { if hit != h?.id { hit = h?.id }; chats.choose(Set([h?.chat].compactMap { $0 })) }
    /// A saved chat is found by the words of its title.
    func showSaved(_ title: String) { if part != .chats { go(.chats) }; set { $0.scope = .saved }; search = title; searchMessages() }
    /// For pictures: the answer is there already.
    func showPreview(messages q: String, saved: Bool = false) { set { $0.scope = saved ? .saved : .messages }; search = q; messagesFor = q; draw() }
    /// Writes a saved chat to a new folder in a place the person chooses, and shows it. The saved one is only read.
    func openCopy(_ id: String, _ title: String) {
        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.message = ChatWords.restoreHelp; p.prompt = DashWords.choose
        guard !model.pretends("choose a folder", ["for": .string(id)]), p.runModal() == .OK, let base = p.url else { return }
        let to = base.appending(path: "\(ChatWords.restoreName) \(Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())) \(id.suffix(6))")
        actions.run("copy/\(id)", "restore", ["id": .string(id), "folder": .string(to.path)], made: { [weak self] _, a in
            if case .array(let l)? = a?.data?["missing"], l.contains(.string("tools")) { self?.actions.say(ChatWords.restoredShort, beside: "copy/\(id)") }
            if let path = a?.data?["path"]?.string { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) } })
    }
    /// Puts a request for a review on the clipboard. The person pastes it into an agent; nothing is sent from here.
    func copyRequest(_ r: ReviewRequest) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.text, forType: .string) }

    // MARK: Copies of chats

    /// Copy now, pause and resume. The owner is the one clicking.
    func copies(_ action: String?) {
        actions.run("copies", "backup", action.map { ["action": .string($0)] } ?? [:]) { [weak self] in
            Task { [weak self] in
                guard let self, self.isSeen, [.now, .chats, .saved].contains(self.part) else { return }
                await self.reads.loadCopies(); self.draw()
            }
        }
    }
    /// Command-F: this page's own search, or the messages when it has none.
    var wantsCaret: Bool { caretFor == finds }
    /// A chat is open beside its list. Where the window is too narrow for both, the sidebar makes room, and comes back when the chat is closed.
    var wantsRoom = false
    @ObservationIgnored private var caretFor = -1
    func find() { if part != .chats { go(.chats); caretFor = finds + 1 }; finds += 1 }
    func endSearch() { searching?.cancel(); retrying?.cancel(); messagesFor = nil; set { $0.scope = .titles }; if search.isEmpty { draw() } else { search = "" } }

    // MARK: Macs

    /// The one picked. nil shows all of them, and where there is only one it is that one.
    var shownMac: String? {
        guard let f = model.fleet else { return nil }
        return place.mac.flatMap { id in f.macs.contains { $0.id == id } ? id : nil } ?? (f.macs.count == 1 ? f.macs[0].id : nil)
    }
    /// Which Mac has room for this much. It books and starts nothing.
    func checkFit(_ gigabytes: Double) {
        guard isSeen, part == .compare, !model.isPreview else { return }
        guard gigabytes > 0, gigabytes.isFinite else { return clearFit() }
        fitting?.cancel(); isFitting = true
        fitting = Task { await reads.loadFit(gigabytes); if !Task.isCancelled { isFitting = false; draw() } }
    }
    func clearFit() { fitting?.cancel(); isFitting = false; reads.keep(fit: nil); draw() }
    /// The given name comes back with an empty one. Every Mac hears of it; an older helper only knows the name of its own Mac.
    func rename(mac id: String, to name: String) async -> Bool {
        if model.isPreview { if let i = model.fleet?.macs.firstIndex(where: { $0.id == id }) { model.fleet!.macs[i].title = name.isEmpty ? model.fleet!.macs[i].model : name }; draw(); return true }
        do { _ = try await model.ask("organise", ["action": "name", "kind": "mac", "id": .string(id), "name": .string(name)]) }
        catch {
            guard id == model.fleet?.me, !name.isEmpty else { return false }
            guard (try? await model.ask("setup-set", ["action": "set", "values": .object(["macs.name": .string(name)])])) != nil else { return false }
        }
        await model.refreshAfterChange(); draw(); return true
    }
    /// Until when a Mac stays where it is. nil takes the word back.
    func stay(mac id: String, until d: Date?) {
        var a: [String: JSONValue] = d.map { ["action": "say", "until": .string($0.ISO8601Format())] } ?? ["action": "end"]
        if id != model.fleet?.me { a["on"] = .string(id); a["on_exact"] = true }
        actions.run("here/\(id)", "here", a)
    }
    func showGitHub(on mac: String) { openParts.insert("github"); if shownMac != mac { open(mac: mac) }; revealed = "github" }
    /// This Mac's own storage settings, or what is on the other Mac's drives.
    func freeSpace(on m: MacNow) { if m.isMe { fix(.freeSpace) } else { openParts.insert("drives"); open(mac: m.id) } }
    func release(_ hold: String) { var a: [String: JSONValue] = ["id": .string(hold)]; if let m = shownMac, m != model.fleet?.me { a["on"] = .string(m) }; actions.run("hold/\(hold)", "release", a) }

    // MARK: What needs the owner

    func open(_ a: DashAgent) { if let pid = a.pid { Task { if await !HoldingApp.open(pid: pid, host: a.host) { failedToOpen = a.host } } } }
    private(set) var failedToOpen: String?
    func fix(_ f: PanelPicture.Fix) {
        switch f {
        case .startHelper: startHelper()
        case .openAgent(let pid, let host): Task { failedToOpen = await HoldingApp.open(pid: pid, host: host) ? nil : host }
        case .settings(let tab): openSettings(tab)
        case .freeSpace: if let u = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { NSWorkspace.shared.open(u) }
        case .linkRemove(let mac): actions.run("link/\(mac)", "link-remove", ["mac": .string(mac)])
        case .linkAllow(let mac): actions.run("link/\(mac)", "link-readd", ["mac": .string(mac)])
        case .dashboard, .read: break
        }
    }
    /// The panel's rule: read again when the reply made no sense, open Login Items when macOS wants approval, else start it.
    func startHelper() { if model.isUnreadable { Task { await model.refresh() } } else if model.needsApproval { if !model.isPreview { HelperApproval.open() } } else { actions.startHelper() } }
    /// The agent or the Mac a problem is about.
    func show(_ a: PanelPicture.Alert) { if let g = a.agent, overview.agents.contains(where: { $0.id == g }) { pick(agent: g) } else if let m = a.mac { open(mac: m) } }
    /// Most of what can be chosen is in this window. The rest is a tab of Settings.
    func openSettings(_ tab: String) {
        if tab == "setup" { SettingsLinker.openSetup(); return }
        let t = SettingsTab.named(tab) ?? .general; if let p = t.home { go(p); extras.part = tab == t.rawValue ? nil : tab } else { _ = SettingsLinker.open(t) }
    }
    func testSpeed(of mac: String?) { extras.mac = mac; go(DashPart.speed) }
    /// What a notification was about: the first that still waits is picked, and what became of the others is said. Kept until the page changes.
    private(set) var reviewed: NoticeReview?
    func show(_ r: NoticeReview) { go(.now); reviewed = r; model.notices.reviewed() }
    /// Those of a notification that were put off stand with the others, each with its own words.
    var reviewSnoozed: [PanelPicture.Item] { guard let r = reviewed else { return [] }; return overview.snoozed.filter { i in r.items.contains { $0.id == i.key } } }
    var reviewNotes: [String] {
        guard let r = reviewed else { return [] }; guard !r.items.isEmpty else { return [DashWords.requestUnknown] }
        let gone = r.items.count { $0.standing == .cleared }; var out = gone == 0 ? [] : [DashWords.requestCleared(gone)]
        for i in r.items { switch i.standing {
        case .unknown(let at): out.append(PanelWords.join([DashWords.requestUnknown, at.map { DashWords.lastChecked(PanelWords.when($0, now: clock())) }]))
        case .due, .cleared, .snoozed: break } }
        var seen: Set<String> = []; return out.filter { seen.insert($0).inserted }
    }
}

/// The sidebar and the line under the window's title.
struct DashShell: Equatable {
    var hasFleet = false, isDown = false, items = 0, subtitle = "", status = PanelWords.reading, macs: [String] = []
    /// In a word, beside its name in the sidebar. nil while it is not known.
    var vpn: String?, awake: String?, vpnPart = Part.vpnOff, awakePart = Part.awakeOff
    var downTitle = PanelWords.helperDown, downButton = PanelWords.startHelper
    init() {}
    @MainActor init(_ m: AppModel, _ f: DashFacts?, lines: [ChatLine], now: Date, home: OverviewPicture? = nil) {
        hasFleet = f != nil; if case .down = m.connection { isDown = true; if m.isUnreadable { downTitle = PanelWords.unreadable; downButton = PanelWords.checkAgain } else if m.needsApproval { downTitle = PanelWords.needsApproval; downButton = PanelWords.openLoginItems } }
        guard let f else { status = isDown ? PanelWords.helperDown : PanelWords.reading; return }
        items = isDown ? 0 : home?.needs.count ?? f.needs(lines).count; macs = MacsIcon.symbols(f.panel.fleet.macs)
        status = isDown ? m.readAt.map { DashWords.lastUpdate(PanelWords.when($0, now: now)) } ?? PanelWords.statusUnknown : DashWords.current
        let v = f.panel.vpn, a = f.panel.awake; vpnPart = v.part; awakePart = a.part
        if !isDown, let p = f.panel.me?.proxy { vpn = p.state == .notConfigured || p.vpn?.state == .notSetUp ? PanelWords.off : v.isOn ? PanelWords.on : v.state == PanelWords.unknown ? nil : v.state }
        if !isDown, f.panel.me?.awake?.report != nil { awake = a.level == .calm && a.isOn ? a.timer ?? PanelWords.on : a.state == PanelWords.unknown ? nil : a.state }
        let up = f.panel.fleet.macs.filter(f.panel.live).count, all = f.panel.fleet.macs.count
        subtitle = isDown ? PanelWords.helperDown : PanelWords.join([up == 0 ? PanelWords.activityUnknown : PanelWords.working((home?.agents ?? f.agents).count { $0.state == .working }), all == 1 ? nil : up == all ? PanelWords.macCount(all) : say("DashStore.ofMacsReplying", up, all)])
    }
}

private extension ChartCursor {
    /// A pinned reading stays at the same time as the window moves forward.
    func shift(by elapsed: TimeInterval, length: TimeInterval) {
        guard length > 0, elapsed != 0 else { return }
        func moved(_ x: Double) -> Double { min(1, max(0, x - elapsed / length)) }
        if let pinned { self.pinned = moved(pinned) }
        if let anchor { self.anchor = moved(anchor) }
    }
}

/// The app knows which window is actually visible. Standalone previews still use WindowSight.
extension AppRoots {
    public static func prepareDashboard(_ model: AppModel) { DashStore.kept(for: model).prepare() }
    public static func dashboardVisible(_ yes: Bool, _ model: AppModel) { DashStore.kept(for: model).visible(yes) }
    /// Settings pages have their own subscriptions to the shared model. Tear those views down on close.
    public static func closeDashboardKeepingHost(_ model: AppModel) -> Bool {
        DashStore.kept(for: model).closed()
    }
    public static func discardDashboard(_ model: AppModel) { DashStore.discard(model) }
}
