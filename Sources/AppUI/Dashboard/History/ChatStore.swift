import AppKit
import Observation
import SwiftUI
import HelperCore

/// What History shows and what is chosen in it. Rows are made once for each page that arrives, away from the main thread when there are many.
@MainActor @Observable final class ChatStore {
    /// One choice in a filter's menu.
    struct Choice: Equatable, Identifiable { var id: String, title: String }
    struct Menu: Equatable, Identifiable { var id: ChatField, choices: [Choice], chosen: String?, title: String? }
    /// `gap`: what is missing from the list, in a few words. `notes`: all of it, for whoever asks.
    struct Foot: Equatable { var words = "", gap: String?, notes: [String] = [], isLoading = false }

    private(set) var rows: [ChatLine] = []
    /// The same rows under their days. Empty in any order but the one by time.
    private(set) var groups: [ChatRows.Day] = []
    /// What the rows answer, and whether they still answer the question before this one: then they stand there quietly until the new ones are here, so that nothing jumps.
    private(set) var rowsOf: ChatQuery?
    private(set) var isWaiting = false
    /// The rows that are chosen. Kept for itself: the list hears of a choice, and not of every step on this page.
    private(set) var selected: Set<String> = []
    private(set) var menus: [Menu] = []
    private(set) var foot = Foot()
    private(set) var days: ChatDays?
    /// The head still says how many there were before.
    private(set) var isHeadOld = false
    @ObservationIgnored private var daysOf: ChatQuery?
    let dayCursor = ChartCursor(), storyCursor = ChartCursor()
    private(set) var projects: [ChatProject] = []
    private(set) var archived: [ChatProject] = []
    /// False once it is known that there are none, also none that was put away.
    private(set) var hasProjects = true
    /// The chats that go into the project whose name is being written. nil: none is.
    var newWith: Set<String>?
    /// What the chats in no project used. nil: there are none, or it is not known yet.
    private(set) var noProject: Int?
    /// False while the helper is too old to keep projects: then they are only names to look by.
    private(set) var canSort = false
    var moved: ChatMoved?
    /// The question that is open, and what was cleared last.
    var clearing: ChatClear?
    var cleared: ChatCleared?
    @ObservationIgnored var dragging: Set<String> = []
    private(set) var detail: ChatDetail? {
        didSet {
            guard detail?.id != oldValue?.id else { return }
            storyCursor.replay.stop(); storyCursor.clear(); storyCursor.preview = nil; storyPoint.bar = nil
        }
    }
    private(set) var story: ChatStory?
    /// What the chosen chat used, with everything it started.
    private(set) var spend: ChatSpend?
    let storyPoint = StoryPoint()
    /// Where the page of a chat keeps what somebody opened in it: the breakdown, the flow, the rest of its facts. A picture has its own.
    @ObservationIgnored var choices = UserDefaults.standard
    /// What is chosen in the flow of each chat that was looked at.
    var flows: [String: FlowState] = [:]
    /// The chat whose flow has the width of the page. Another one opened from it stands beside the list as always, and the way back leads here again.
    private var wideID: String?
    var isWide: Bool { wideID != nil && wideID == detail?.id && (spend?.subs ?? 0) > 0 }
    /// How far each chat was read, so that the way back leads to the same place.
    @ObservationIgnored let seat = ChatSeat()
    /// The chats one came through to the one that is open, the first one first. A choice made anywhere else ends it.
    private struct Trail: Equatable { var to: String, from: [String] }
    private var trail: Trail?
    private var trailed: [String] { trail.flatMap { $0.to == detail?.id ? $0.from : nil } ?? [] }
    /// The chat from which the open one was opened. It need not be the one that started it.
    var cameFrom: String? { trailed.last }
    func widen(_ yes: Bool) { let id = detail?.id; Motion.run(Motion.move) { wideID = yes ? id : nil } }
    /// What the chosen chat began and ended with. nil: not known here, and then nothing is said of it.
    private(set) var said: RunWords?
    private(set) var card: JobCard?
    private(set) var group: ChatGroup?
    private(set) var saving: SavingLine?
    private(set) var phase = OverviewPicture.Phase.reading
    private(set) var problem: String?
    /// The question has been answered, so an empty list really is empty.
    private(set) var isAnswered = false
    private(set) var hasAny = true
    private(set) var open: Set<String> = []                      // chats whose sub-agents are listed under them, and folds whose chats are
    /// Of those, the ones that show all of a long list.
    private(set) var whole: Set<String> = []
    /// What is known of the chats a search found, by their ids.
    private(set) var found: [String: ChatLine] = [:]
    var sort = [KeyPathComparator(\ChatLine.date, order: .reverse)] { didSet { arrange(); fill() } }


    @ObservationIgnored private weak var owner: DashStore?
    /// The window's store. A view can be drawn once more after its window has gone: then this is an empty one that asks nobody anything.
    var dash: DashStore { owner ?? .gone }
    @ObservationIgnored let reads: ChatReads
    @ObservationIgnored private var lines: [ChatLine] = []
    @ObservationIgnored private var kids: [String: [ChatLine]] = [:]
    @ObservationIgnored private var made: (query: ChatQuery, stamp: Int, names: ChatLine.Names, day: Date)?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var making = 0
    @ObservationIgnored private var filling: Task<Void, Never>?

    init(_ d: DashStore) { owner = d; reads = ChatReads(model: d.model) }
    var query: ChatQuery { dash.place.chats }
    var chosen: Set<String> { dash.place.runs }
    private var now: Date { dash.clock() }
    var names: ChatLine.Names { var n = calledNames; n.working = working(dash.model.fleet); return n }
    /// Without who is at work, which has to be looked for.
    private var calledNames: ChatLine.Names {
        let f = dash.model.fleet; return .init(accounts: Dictionary((f?.accounts ?? []).map { ($0.id, Text.safe($0.displayName, max: 40)) }) { a, _ in a }, macs: Dictionary((f?.macs ?? []).map { ($0.id, Text.safe($0.title, max: 24)) }) { a, _ in a }, me: f?.me ?? "", named: reads.named)
    }
    /// A chat is at work when its record goes on, it was used in the last minutes, and its tool is busy on that Mac: as many of them as agents are, the newest first.
    private func working(_ f: FleetSnapshot?) -> Set<String> {
        guard let f, let all = reads.lists[query]?.facts else { return [] }; var out: Set<String> = []; let since = now.addingTimeInterval(-900)
        let near = all.prefix(400).filter { $0.parent == nil && $0.stop == .open && $0.lastRequest ?? .distantPast > since }; guard !near.isEmpty else { return [] }
        for m in f.macs where m.state == .live || m.id == f.me {
            for (tool, agents) in Dictionary(grouping: m.agents.filter(\.busy), by: \.tool) {
                let mine = near.filter { $0.mac == m.id && $0.provider.rawValue == tool }.sorted { a, b in let x = agents.contains { $0.project == a.project }, y = agents.contains { $0.project == b.project }; return x == y ? a.lastRequest! > b.lastRequest! : x }
                out.formUnion(mine.prefix(agents.count).map(\.id))
            }
        }
        return out
    }

    /// The window's store stays until this is done, because the work looks at it afterwards.
    func later(_ work: @escaping @MainActor () async -> Void) { let d = dash; Task { await work(); withExtendedLifetime(d) {} } }

    // MARK: Reading. Only while the page can be seen

    func read() async {
        let q = query, t = now
        if reads.lists[q].map({ t.timeIntervalSince($0.readAt) > 25 }) ?? true { await reads.load(q, now: t); guard !Task.isCancelled else { return }; draw() }; nameAway()
        await reads.count(q, now: t); guard !Task.isCancelled else { return }; draw()
        if q.whole != q { await reads.count(q.whole, now: t); guard !Task.isCancelled else { return }; draw() }
        await reads.loadProjects(q.whole, now: t); guard !Task.isCancelled else { return }; draw()
        if q.plot != q { await reads.count(q.plot, now: t); guard !Task.isCancelled else { return }; draw() }
        if let b = q.before(t) { await reads.count(b, now: t); guard !Task.isCancelled else { return }; draw() }
        fill()
    }
    /// The words of chats on the other Macs, for what the list has. Nothing waits for them.
    private func nameAway() { if let l = reads.lists[query] { nameAway(l.facts, own: l.titles) } }
    private func nameAway(_ f: [RunFact], own: [String: String]) { guard !dash.model.isPreview, dash.isSeen else { return }; later { [self] in if await reads.nameAway(f, own: own, now: now) { if dash.part == .chats { draw() } else { dash.draw() } } } }
    /// What Overview says about the week, and the projects a review can be about. Asked again after two minutes.
    static let week = ChatQuery()
    /// What the projects are called, for the pages that name one and list none.
    func readNames() async { await reads.loadProjects(Self.week, now: now) }
    func readWeek() async {
        let q = Self.week, t = now; if reads.lists[q].map({ t.timeIntervalSince($0.readAt) > 120 }) ?? true { await reads.load(q, now: t) }; guard !Task.isCancelled else { return }
        await reads.count(q, now: t)
    }
    /// Only the unanswered questions currently shown on Overview need remote titles.
    func nameQuestions(_ visible: Set<String>) async {
        guard !visible.isEmpty, !Task.isCancelled, dash.isSeen, dash.part == .now, !dash.model.isPreview,
              let list = reads.lists[Self.week] else { return }
        let questions = Self.look(list).filter { visible.contains($0.id) }
        if await reads.nameAway(questions, own: list.titles, now: now), !Task.isCancelled, dash.isSeen, dash.part == .now { dash.draw() }
    }
    private static func look(_ l: ChatReads.List) -> [RunFact] {
        // One that asked and has no word from the person yet stays in sight, however many came after it.
        let roots = l.facts.lazy.filter { $0.parent == nil }.prefix(40)
        return roots.enumerated().compactMap { i, f in
            i < 8 || ChatLine.result(f).1 == .asks ? f : nil
        }
    }
    /// The week for Overview: its newest chats, and when each began and was last used.
    struct Newest { struct Start { var id: String, provider: Provider, began: Date, last: Date }
        /// `open`: all that have no end yet, however many came after them. An agent at work is looked for among these.
        var lines: [ChatLine], open: [ChatLine] = [], starts: [Start], week: Int?, whole: Bool
        /// Whether every chat since then is among them.
        func reaches(_ d: Date) -> Bool { whole || starts.contains { $0.last < d } }
    }
    func newest() -> Newest? {
        guard let l = reads.lists[Self.week] else { return nil }; let n = calledNames, t = now       // Overview says who is at work from the agents themselves
        let starts = l.facts.compactMap { f -> Newest.Start? in guard f.parent == nil, let last = f.lastRequest ?? f.ended ?? f.started else { return nil }; return .init(id: f.id, provider: f.provider, began: f.started ?? last, last: last) }
        func line(_ f: RunFact) -> ChatLine { ChatLine(f, title: reads.title(f, l.titles), names: n, now: t) }
        return .init(lines: Self.look(l).map(line), open: l.facts.lazy.filter { $0.parent == nil && $0.stop == .open }.prefix(60).map(line), starts: starts, week: reads.sums[Self.week]?.value.total.chats ?? l.total ?? (l.next == nil ? starts.count : nil), whole: l.next == nil)
    }
    /// The same newest chats for the number in the sidebar, on every page and at every reading. It asks how they ended and never when, so they are made anew only when a chat or a name has changed.
    func newestLines() -> [ChatLine] {
        guard let l = reads.lists[Self.week] else { return [] }; let n = calledNames
        if let k = keptNewest, k.stamp == reads.stamp, k.names == n { return k.lines }
        let t = now, lines = Self.look(l).map { ChatLine($0, title: reads.title($0, l.titles), names: n, now: t) }; keptNewest = (reads.stamp, n, lines); return lines
    }
    @ObservationIgnored private var keptNewest: (stamp: Int, names: ChatLine.Names, lines: [ChatLine])?
    /// What a review can be about.
    var projectNames: [String] { (reads.sums[query.whole] ?? reads.sums[Self.week])?.value.projects.filter { !$0.id.isEmpty }.prefix(20).map { Text.safe($0.id, max: 60) } ?? [] }
    func known(_ id: String) -> RunFact? { reads.fact(id, in: query) ?? extra[id] }
    func colour(of project: String) -> Color { dash.model.tones[project] }
    /// About these chats and no others, in a period that reaches back to the oldest.
    func request(_ ids: Set<String>) -> ReviewRequest { .chats(ids.sorted(), from: ids.compactMap { (reads.fact($0, in: query) ?? extra[$0]).flatMap { $0.lastRequest ?? $0.started } }.min()) }
    /// A request for a review of what the list shows.
    var request: ReviewRequest { .shown(query.span, only: ChatField.allCases.compactMap { f in query.only[f].map { say("ChatStore.is", ChatWords.field(f), choiceTitle(f, $0)) } }) }
    /// Near the end of what is here, the next page is read.
    func reached(_ id: String) { if let i = rows.suffix(40).first?.id, i == id || rows.last?.id == id { later { [self] in if await reads.more(query, now: now) { draw(); nameAway() } } } }
    /// Any order but newest first, or a title looked for, needs every chat of the question and not only the newest.
    private var needsAll: Bool { !dash.search.isEmpty && dash.place.scope == .titles || sort.first.map { $0.keyPath != \ChatLine.date || $0.order == .forward } ?? false }
    private func fill() {
        guard needsAll, filling == nil, !dash.model.isPreview, dash.isSeen, let list = reads.lists[query], list.next != nil, list.facts.count < ChatReads.most else { return }
        let d = dash; filling = Task { while needsAll, !Task.isCancelled, dash.isSeen, dash.part == .chats, await reads.more(query, now: now) { draw(); nameAway() }; filling = nil; draw(); withExtendedLifetime(d) {} }
    }
    func searched() { arrange(); fill() }

    // MARK: Drawing

    func draw() {
        let q = query, t = now, n = names, l = reads.lists[q]
        phase = dash.model.fleet == nil ? .reading : l != nil ? .ready : reads.problem != nil ? .down : .reading
        put(\.problem, reads.problem)
        let day = Calendar.current.startOfDay(for: t), same = made?.query == q      // the bars of another question never stand over these chats
        // The answer to another question stays until this one is answered. It is told apart by how it looks, and nothing in it can be clicked.
        let waits = l == nil && reads.problem == nil && !rows.isEmpty && dash.part == .chats && (!same || isWaiting)
        if l == nil, !waits { put(\.isAnswered, false) }
        if made.map({ $0.query != q || $0.stamp != reads.stamp || $0.names != n || $0.day != day }) ?? true {
            made = (q, reads.stamp, n, day); if !same, !waits { open = []; whole = [] }
            if waits { drawFoot() } else { make(l, n, t) }
        } else if l == nil, isWaiting, !waits { make(nil, n, t) } else { drawFoot() }
        if waits { put(\.isWaiting, true) }
        drawMenus(n); drawProjects(); drawDays(q, t, waits); drawDetail()
        let left = !dash.model.isPreview && SetupGuide.isLeft(done: dash.model.me?.setup?.done); put(\.saving, dash.reads.copies.map { SavingLine($0.value, problem: $0.problem, now: t, setupLeft: left) })
        // Nothing at all, in the longest look taken so far.
        put(\.hasAny, l.map { !$0.facts.isEmpty || q.isNarrowed || (reads.sums[q.whole]?.value.total.chats ?? 0) > 0 } ?? true)
    }
    private func put<T: Equatable>(_ k: ReferenceWritableKeyPath<ChatStore, T>, _ v: T) { if self[keyPath: k] != v { self[keyPath: k] = v } }
    /// The bars of before stand only over the rows of before. Once the new rows are here, their place is empty until they are counted.
    private func drawDays(_ q: ChatQuery, _ t: Date, _ waits: Bool) {
        if let d = ChatDays(q, reads, now: t) { daysOf = q; put(\.isHeadOld, false); return put(\.days, d) }
        let stays = daysOf == q || waits; if !stays { put(\.days, nil) }; put(\.isHeadOld, stays && daysOf != q && days != nil)
    }
    /// The choice itself, before anything is worked out for it: what was clicked says so in the next picture.
    func picked() { drawMenus(names); if reads.lists[query] == nil, !rows.isEmpty { put(\.isWaiting, true) } }
    /// New lines for what arrived. A few are made at once, and thousands somewhere else.
    private func make(_ l: ChatReads.List?, _ n: ChatLine.Names, _ t: Date) {
        making += 1; guard let l else { lines = []; kids = [:]; return arrange() }
        let picked = query.picked != nil, all = l.facts, titles = l.titles, under = reads.children, called = reads.childTitles, away = reads.away, isOpen = open
        let work = { @Sendable () -> ([ChatLine], [String: [ChatLine]]) in
            (all.filter { picked || $0.parent == nil }.map { ChatLine($0, title: titles[$0.run] ?? away[$0.id], names: n, now: t) }, under.filter { isOpen.contains($0.key) }.mapValues { $0.map { ChatLine($0, title: called[$0.run] ?? away[$0.id], names: n, now: t) } })
        }
        guard all.count > 1200, !dash.model.isPreview else { (lines, kids) = work(); return arrange() }
        let mine = making
        later { [self] in if let r = try? await AppModel.offMain(work), mine == making { (lines, kids) = r; arrange() } }
    }
    private func arrange() {
        var r = ChatRows(); r.search = dash.place.scope == .titles ? dash.search : ""; r.children = kids; r.isUp = sort.first?.order == .forward
        r.key = switch sort.first?.keyPath { case \ChatLine.title: .title; case \ChatLine.result: .result; case \ChatLine.account: .account; case \ChatLine.model: .model; case \ChatLine.app: .app; case \ChatLine.mac: .mac; case \ChatLine.count: .tokens; case \ChatLine.projectName: .project; default: .when }
        let all = lines; turn += 1
        // Looked for by its words, or picked by a review, every chat stands for itself.
        r.folds = r.search.isEmpty && query.picked == nil ? open : nil; r.whole = whole; r.isWhole = reads.lists[query]?.next == nil; let t = now
        let work = { @Sendable [r] () -> ([ChatLine], [ChatRows.Day]) in let d = r.days(all, now: t); return (r.key == .when ? d.flatMap(\.rows) : r(all), d) }
        guard all.count > 1200, !dash.model.isPreview else { let (v, d) = work(); return show(v, d) }
        let mine = turn
        later { [self] in if let (v, d) = try? await AppModel.offMain(work), mine == turn { show(v, d) } }
    }
    private func show(_ v: [ChatLine], _ d: [ChatRows.Day]) {
        let isHere = reads.lists[query] != nil
        put(\.rows, v); put(\.groups, d); if isHere { put(\.rowsOf, query); put(\.isAnswered, true) }; if isHere || v.isEmpty { put(\.isWaiting, false) }
        put(\.selected, chosenRows); drawFoot()
    }
    private func drawFoot() {
        guard let l = reads.lists[query] else { return put(\.foot, .init()) }
        let s = reads.sums[query]?.value, total = s?.total.chats ?? l.total ?? l.facts.count, isAll = l.next == nil, search = !dash.search.isEmpty && dash.place.scope == .titles
        var f = Foot(); f.isLoading = filling != nil
        // The head has the number and the tokens. Here is only what it does not say.
        f.words = f.isLoading ? ChatWords.loading(lines.count, max(total, lines.count)) : search ? ChatWords.chats(rows.count { !$0.isSub && $0.fold.isEmpty && $0.rest == 0 }) : ""; var short: [String] = []      // the same causes in a few words, for the one line
        if needsAll, !isAll, !f.isLoading, l.facts.count >= ChatReads.most { f.notes.append(ChatWords.onlyFirst(ChatReads.most)); short.append(ChatWords.onlyFirst(ChatReads.most)) }
        let c = s?.coverage ?? l.coverage, n = names
        for m in c.macs { let title = n.macs[m.mac] ?? Text.safe(m.title, max: 24), isBehind = dash.model.fleet?.macs.first { $0.id == m.mac }?.state != .live && m.mac != n.me
            if isBehind { let at = m.to.map { PanelWords.when($0, now: now) }; f.notes.append(ChatWords.macBehind(title, at)); short.append(at.map { say("Chats.foot.last", title, $0) } ?? ChatWords.macBehind(title, nil)) } else if !m.complete { f.notes.append(ChatWords.macPartly(title)); short.append(say("Chats.foot.partly", title)) } }
        if let k = c.accountKnown, k < 0.995, total > 0 { f.notes.append(ChatWords.accountsPartly(DashWords.share(k))); short.append(say("Chats.foot.accounts")) }
        if let s, s.notCounted > 0 { f.notes.append(ChatWords.notCounted(s.notCounted)); short.append(say("Chats.foot.counting", s.notCounted)) }
        // The first cause is said in the line, and how many more there are. All of them stand behind it.
        f.gap = short.first.map { PanelWords.join([$0, short.count > 1 ? say("Chats.more", short.count - 1) : nil]) }
        put(\.foot, f)
    }
    /// What a project used, of the chats the list is about. nil when only the list of one project was asked for with other filters: the whole period's figure would say something else.
    /// Nothing used is no figure: a row of dashes tells nobody anything.
    func tokens(of p: ChatProject) -> Int? { some(under(p.name) ?? (query.isFiltered ? nil : p.tokens)) }
    func tokens(none n: Int) -> Int? { some(under("") ?? (query.isFiltered ? nil : n)) }
    private func some(_ n: Int?) -> Int? { n == 0 ? nil : n }
    private func under(_ name: String) -> Int? { guard query.isFiltered, query.only[.project] == nil, let s = reads.sums[query]?.value else { return nil }; return s.projects.first { $0.id == name }?.tokens?.total ?? 0 }
    /// The chosen period's projects. The last ones stay while another period is read, so nothing jumps.
    private func drawProjects() {
        let w = query.whole; put(\.canSort, reads.knowsProjects)
        var rows: [ChatProject], none = 0, old: [ChatProject] = []
        if let l = reads.projects[w]?.value {
            rows = l.projects.filter { !$0.archived }.map { .init(id: $0.id, name: Text.safe($0.name, max: 60), tone: $0.colour, isFolder: false, tokens: $0.figures.tokens.total, chats: $0.figures.chats ?? 0) }
            rows.sort { ($1.tokens, $0.name) < ($0.tokens, $1.name) }      // the ones with the most use have a chip
            old = l.projects.filter(\.archived).map { .init(id: $0.id, name: Text.safe($0.name, max: 60), tone: $0.colour, isFolder: false, tokens: $0.figures.tokens.total, chats: $0.figures.chats ?? 0) }
            rows += l.folders.map { .init(id: $0.id, name: Text.safe($0.name, max: 60), tone: $0.colour, isFolder: true, tokens: $0.figures.tokens.total, chats: $0.figures.chats ?? 0) }; none = l.none.tokens.total
        } else if let s = reads.sums[w]?.value, reads.projects.isEmpty {
            rows = s.projects.filter { !$0.id.isEmpty && $0.chats > 0 }.map { .init(id: $0.id, name: Text.safe($0.id, max: 60), tone: nil, isFolder: true, tokens: $0.tokens?.total ?? 0, chats: $0.chats) }; none = s.projects.first { $0.id.isEmpty }?.tokens?.total ?? 0
            // The counts know the names alone, and not what was chosen for them.
            dash.model.tones.hear(rows.map(\.name))
        } else { return }
        put(\.archived, old); put(\.projects, rows); put(\.hasProjects, !rows.isEmpty || !old.isEmpty); put(\.noProject, none > 0 || query.only[.project] == ChatQuery.unknown ? none : nil)
    }

    /// What a value of a filter is called.
    func title(_ f: ChatField, _ id: String) -> String {
        if id.isEmpty || id == ChatQuery.unknown && f != .stop { return ChatWords.unknown(f) }
        switch f {
        case .account: return names.accounts[id] ?? Text.safe(id, max: 40)
        case .mac: return names.macs[id] ?? Text.safe(id, max: 24)
        case .stop: return RunStop(rawValue: id).map(ChatWords.stop) ?? Text.safe(id, max: 30)
        default: return Text.safe(id, max: 60)
        }
    }
    /// As a filter, "unknown" also finds the chats whose account is known for only a part, which the table calls "Partly Team A".
    private func choiceTitle(_ f: ChatField, _ id: String) -> String { f == .account && (id.isEmpty || id == ChatQuery.unknown) ? ChatWords.accountNotWhole : title(f, id) }
    /// The choices come from the whole period, so choosing one never takes the others away.
    private func drawMenus(_ n: ChatLine.Names) {
        let s = (reads.sums[query.whole] ?? reads.sums[query])?.value
        put(\.menus, ChatField.allCases.map { f in
            let rows: [RunFactSummary.Row] = switch f { case .account: s?.accounts ?? []; case .model: s?.models ?? []; case .app: s?.apps ?? []; case .project: s?.projects ?? []; case .mac: s?.macs ?? []; case .stop: s?.stops ?? [] }
            // An account of a provider that is hidden is not offered (accounts.shown).
            var c = rows.filter { ($0.chats > 0 || f == .model && $0.requests ?? 0 > 0) && (f != .account || dash.model.shown.shows(id: $0.id)) }.prefix(40).map { r in Choice(id: r.id.isEmpty ? ChatQuery.unknown : r.id, title: ChatWords.choice(r.title.map { Text.safe($0, max: 40) } ?? choiceTitle(f, r.id), r.chats)) }
            let v = query.only[f]; if let v, !c.contains(where: { $0.id == v }) { c.append(.init(id: v, title: choiceTitle(f, v))) }
            return Menu(id: f, choices: c, chosen: v, title: v.map { choiceTitle(f, $0) })
        })
    }
    // A reading can end the task that asked. Its answer is kept all the same and nobody asks again for a while, so it is drawn whoever asked.

    /// How the chosen chat went over its time. Asked for once, and again while it is still at work.
    func readStory() async {
        guard dash.isSeen, dash.part == .chats, let id = detail?.id, chosen == [id], !dash.model.isPreview, let f = known(id) else { return }
        if await reads.loadLine(of: f, now: now), chosen == [id] { drawDetail() }
    }
    /// The words and the card come beside the line, so neither waits for the other.
    func readCard() async {
        guard dash.isSeen, dash.part == .chats, let id = detail?.id, chosen == [id], !dash.model.isPreview, let f = known(id) else { return }
        if await reads.loadWords(of: f, now: now), chosen == [id] { drawDetail() }
    }
    /// What it started, and what each of them used: one question for the chat that is open, asked again only while something in it goes on.
    func readBranch() async {
        guard dash.isSeen, dash.part == .chats, let id = detail?.id, chosen == [id], !dash.model.isPreview, let f = known(id) else { return }
        guard await reads.loadBranch(of: f, now: now) else { return }
        if chosen == [id] { drawDetail() }
        if let b = reads.branches[id]?.value, b.nodes.count > 1 { nameAway(b.nodes.dropFirst().map { $0.fact(under: f) }, own: reads.childTitles) }
    }
    @ObservationIgnored private var spent: (fact: RunFact, title: String, readAt: Date?, stamp: Int, names: ChatLine.Names, value: ChatSpend, facts: [RunFact])?
    /// Every reading draws the page, and a chat can have a thousand agents: their lines are made again only when something in them changed.
    private func spending(of f: RunFact, title: String) -> (ChatSpend, [RunFact]) {
        let b = reads.branches[f.id], n = names
        if let k = spent, k.fact == f, k.title == title, k.readAt == b?.readAt, k.stamp == reads.stamp, k.names == n { return (k.value, k.facts) }
        let v = ChatSpend(f, b?.value, title: title, called: { [reads] in reads.title($0, reads.childTitles) }, names: n, now: now), facts = b?.value.nodes.dropFirst().map { $0.fact(under: f) } ?? []
        spent = (f, title, b?.readAt, reads.stamp, n, v, facts); return (v, facts)
    }
    private func drawDetail() {
        let all = chosen; pointed.only = all.count == 1 ? all.first : nil; put(\.selected, chosenRows)
        guard dash.part == .chats, !all.isEmpty else { put(\.detail, nil); put(\.story, nil); put(\.spend, nil); put(\.said, nil); put(\.card, nil); return put(\.group, nil) }
        // One that is not in the list was opened from somewhere else, and is asked for by its own id.
        let away = all.filter { reads.fact($0, in: query) == nil && extra[$0] == nil && !asked.contains($0) }
        if !away.isEmpty, !dash.model.isPreview { asked.formUnion(away); later { [self] in if let p = await reads.some(away.sorted()) { reads.keep(extra: p); extraTitles.merge(p.titles ?? [:]) { $1 }; drawDetail(); nameAway(p.runs, own: extraTitles) } } }
        let f = all.compactMap { reads.fact($0, in: query) ?? extra[$0] }.sorted { ($0.lastRequest ?? .distantPast) > ($1.lastRequest ?? .distantPast) }
        if f.count == 1, let one = f.first {
            let me = dash.model.fleet?.macs.first { $0.id == names.me }
            let hasBranch = reads.branches[one.id] != nil
            put(\.detail, ChatDetail(one, title: reads.lists[query]?.titles[one.run] ?? extraTitles[one.run] ?? reads.title(one, reads.childTitles), names: names, subs: hasBranch ? nil : reads.children[one.id], called: called(one.id), live: me?.agents ?? [], accounts: dash.model.fleet?.accounts ?? [], copies: dash.reads.copies?.value, now: now)); put(\.group, nil)
            put(\.card, reads.cards[one.id])
            put(\.said, reads.words[one.id].flatMap { $0.value == RunWords() ? nil : $0.value })
            let (spend, under) = spending(of: one, title: detail?.title ?? ""), subs = hasBranch ? under : (reads.children[one.id] ?? []).filter { $0.id != one.id }
            put(\.spend, spend)
            put(\.story, ChatStory(one, line: reads.lines[one.id]?.value, subs: subs, called: hasBranch ? Dictionary(spend.lines.dropFirst().map { ($0.id.split(separator: "/", maxSplits: 1).last.map(String.init) ?? $0.id, $0.title) }) { a, _ in a } : called(one.id), hue: ProviderInk.color(one.provider), isLive: names.working.contains(one.id), now: now))
            if one.parent == nil, reads.hasNoBranches || open.contains(one.id), reads.wantsChildren(of: one) { later { [self] in await reads.loadChildren(of: one); if chosen == all { drawDetail() }; nameAway(reads.children[one.id] ?? [], own: reads.childTitles) } }
        } else { put(\.detail, nil); put(\.story, nil); put(\.spend, nil); put(\.said, nil); put(\.card, nil); put(\.group, f.isEmpty ? nil : ChatGroup(f, title: { [reads, extraTitles] in reads.lists[query]?.titles[$0.run] ?? extraTitles[$0.run] ?? reads.title($0, [:]) }, names: names, now: now)) }
    }
    /// The name of a chat, everywhere it stands on this page.
    func named(_ run: String, _ t: String?) { reads.rename(chat: run, to: t); if extraTitles[run] != nil || t != nil { extraTitles[run] = t }; draw() }
    private func called(_ id: String) -> [String: String] { Dictionary((reads.children[id] ?? []).compactMap { c in reads.title(c, reads.childTitles).map { (c.run, $0) } }) { a, _ in a } }
    /// A chat that was opened from another one, and is not in the list.
    private var extra: [String: RunFact] { reads.extra }
    @ObservationIgnored private var extraTitles: [String: String] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    // MARK: Choosing

    /// The row the pointer is on. Only the pencils look at it.
    let pointed = PointedRow()
    func choose(_ ids: Set<String>) { if let t = trail, ids != [t.to] { trail = nil }; dash.choose(ids); drawDetail() }
    /// The rows that are chosen: a fold is, when all it stands for are.
    var chosenRows: Set<String> {
        let c = chosen; guard !c.isEmpty else { return [] }; var out = c
        let all = rows      // looked at in place: a line is large, and there can be thousands
        for i in all.indices where !all[i].fold.isEmpty && all[i].fold.allSatisfy(c.contains) { out.insert(all[i].id); if !open.contains(all[i].id) { out.subtract(all[i].fold) } }
        return out
    }
    func choose(rows ids: Set<String>) {
        // The row that says how many more there are is no chat: it shows them, and what was chosen stays.
        if let m = ids.first(where: Self.isMore) { showRest(under: m); if ids.count == 1 { return } }
        choose(chats(ids))
    }
    private static func isMore(_ id: String) -> Bool { id.hasPrefix("more/") }
    func showRest(under row: String) { whole.insert(String(row.dropFirst("more/".count))); arrange() }
    /// A fold is all the chats it stands for.
    func chats(_ all: Set<String>) -> Set<String> { let ids = all.filter { !Self.isMore($0) }; return ids.contains { $0.hasPrefix("fold/") } ? Set(rows.filter { ids.contains($0.id) }.flatMap { $0.fold.isEmpty ? [$0.id] : $0.fold }) : ids }
    /// Asks for what is known of chats that a search found, so each has its icon and its project, and opens beside the list at once.
    func look(for ids: [String]) async {
        let want = ids.filter { known($0) == nil }
        if !want.isEmpty, let p = await reads.some(Array(want.prefix(200))) { reads.keep(extra: p); extraTitles.merge(p.titles ?? [:]) { $1 } }
        let n = names, t = now; put(\.found, Dictionary(ids.compactMap { id in known(id).map { (id, ChatLine($0, title: extraTitles[$0.run] ?? reads.title($0, reads.lists[query]?.titles ?? [:]), names: n, now: t)) } }) { a, _ in a })
    }
    func choose(parentOf d: ChatDetail) {
        guard let id = d.starter else { return }; go(to: id, from: trailed)
    }
    /// One that is not known yet is asked for first, so that the page beside the list stays until its place is taken.
    func visit(_ id: String) { go(to: id, from: trailed + [detail?.id].compactMap { $0 }) }
    /// Back to where this one was opened, whoever started it. The flow there, what was chosen in it and how far it was read are as they were.
    func goBack() { if let id = cameFrom { go(to: id, from: trailed) } }
    /// One step out of the chat that is open. `isPage`: it covers the list, so the chat it was opened from comes first.
    func leave(isPage: Bool) { if isWide { widen(false) } else if isPage, cameFrom != nil { goBack() } else { dash.closeChat() } }
    private func go(to id: String, from all: [String]) {
        // One that was passed already is gone back to.
        let from = Array(all.prefix { $0 != id })
        func arrive() { trail = from.isEmpty ? nil : Trail(to: id, from: from); choose([id]) }
        guard known(id) == nil, !dash.model.isPreview else { return arrive() }
        let was = chosen
        later { [self] in if let p = await reads.some([id]) { reads.keep(extra: p); extraTitles.merge(p.titles ?? [:]) { $1 } }; if chosen == was { arrive() } }
    }
    /// Lists a chat's sub-agents under it, or puts them away.
    func unfold(_ id: String, _ yes: Bool? = nil) {
        let want = yes ?? !open.contains(id)
        if !want { whole.remove(id) }
        if id.hasPrefix("fold/") { guard want != open.contains(id), rows.contains(where: { $0.id == id }) else { return }; if want { open.insert(id) } else { open.remove(id) }; return arrange() }
        guard want != open.contains(id), let f = reads.fact(id, in: query), f.parent == nil else { return }
        if want { open.insert(id) } else { open.remove(id) }
        let show = { [self] in let n = names, t = now; kids = reads.children.filter { open.contains($0.key) }.mapValues { [reads] in $0.map { ChatLine($0, title: reads.title($0, reads.childTitles), names: n, now: t) } }; arrange() }
        if want, reads.children[id] == nil { later { [self] in await reads.loadChildren(of: f); show(); nameAway(reads.children[id] ?? [], own: reads.childTitles) } } else { show() }
    }
    /// A click on the name of the one chat that was chosen already, and no second one after it, writes its name, as in the Finder.
    func slowClick(on id: String) { guard chosen == [id], canName(id), Renaming.shared.open == nil else { return }; Renaming.shared.open = Self.rowKey(id) }
    static func rowKey(_ id: String) -> String { "chats.row." + id }
    /// A sub-agent has the name of its job, and a chat that is only listed by a fold is named there.
    func canName(_ id: String) -> Bool { canSort && known(id).map { $0.parent == nil } == true }
    func isNamed(_ id: String) -> Bool { known(id).map { reads.named.contains($0.run) } ?? false }
    /// The lines of these chats, also of those a closed fold stands for.
    func lines(_ ids: Set<String>) -> [ChatLine] { let shown = rows.filter { ids.contains($0.id) }; guard shown.count != ids.count else { return shown }; let left = ids.subtracting(shown.map(\.id)); return shown + lines.filter { left.contains($0.id) } }
    func subs(of id: String) -> Int? { reads.children[id]?.count ?? reads.fact(id, in: query)?.subagents }
    func only(_ f: ChatField, _ v: String?) { dash.narrow { $0.only[f] = v } }
    func day(_ b: ChatDays.Bar?) { dash.narrow { $0.day = b.map { $0.from..<$0.to }; $0.picked = nil; $0.pickedSpan = nil } }
    func span(_ s: ChatSpan) { dash.narrow { $0.span = s; $0.day = nil } }
    func clear() { dash.narrow { $0 = $0.whole } }
    /// Back to what was shown before, as a whole.
    func show(_ q: ChatQuery) { dash.narrow { $0 = q } }

    func forgetUndo() { if moved != nil { moved = nil } }

    // MARK: Going to it

    private(set) var note: String?
    func open(_ w: ChatDetail.Way) {
        put(\.note, nil)
        Task {
            if let p = w.pid, await HoldingApp.open(pid: p) { return }
            guard let b = w.bundle, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) else { return put(\.note, PanelWords.appNotOpened(w.app ?? "")) }
            if (try? await NSWorkspace.shared.openApplication(at: u, configuration: .init())) == nil { put(\.note, PanelWords.appNotOpened(w.app ?? "")) }
        }
    }
    /// Looks for its copies by its own title, because a saved chat is found by its words.
    func showCopy(of d: ChatDetail) { dash.showSaved(d.title) }
    /// The window was closed. The titles of the other Macs go, and so does all that was made with them: the rows are made again without them, and the chat that was open is looked up when somebody looks.
    func forget() {
        let heard = reads.hasHeardAway; reads.closed(); drop()
        if heard { make(reads.lists[query], names, now); put(\.detail, nil); put(\.story, nil); put(\.spend, nil); put(\.group, nil) }
    }
    private func drop() { flows = [:]; trail = nil; seat.at = [:]; wideID = nil; spent = nil; filling?.cancel(); filling = nil; extraTitles = [:]; asked = []; made = nil; keptNewest = nil; open = []; whole = []; said = nil; card = nil; found = [:]; newWith = nil; moved = nil; clearing = nil; cleared = nil }
    func left() { forgetUndo(); dash.actions.clear("project"); put(\.note, nil); reads.left() }
}
/// Where the page of a chat is scrolled to. A part of it can ask for a little more or less.
@MainActor @Observable final class ChatSeat {
    struct Wish: Equatable { var y: CGFloat, n: Int }
    @ObservationIgnored var at: [String: CGFloat] = [:]
    private(set) var wish: Wish?
    func move(_ id: String, by d: CGFloat) { wish = Wish(y: max(0, (at[id] ?? 0) + d), n: (wish?.n ?? 0) + 1) }
}
