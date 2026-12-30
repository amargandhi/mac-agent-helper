import Foundation
import HelperCore

/// What History asks the helper for. Pages of chats, counts for the whole period, and the sub-agents of one chat. A few answers are kept, and none is read while nobody looks.
@MainActor final class ChatReads {
    struct List {
        var facts: [RunFact], titles: [String: String], total: Int?, next: String?, coverage: FactCoverage, readAt: Date
        mutating func trimTitles() {
            guard !titles.isEmpty else { return }
            let runs = Set(facts.map(\.run))
            titles = titles.filter { runs.contains($0.key) }
        }
    }
    struct Sum { var value: RunFactSummary, readAt: Date }

    let model: AppModel
    init(model: AppModel) { self.model = model }
    static let page = 200, most = 10_000
    private(set) var problem: String?
    private(set) var lists: [ChatQuery: List] = [:]
    private(set) var sums: [ChatQuery: Sum] = [:]
    /// The projects of a whole period, with what each used in it.
    private(set) var projects: [ChatQuery: (value: ProjectList, readAt: Date)] = [:]
    private(set) var knowsProjects = false
    /// How a chat went over its time, for the few that were looked at last.
    private(set) var lines: [String: (value: RunLine, readAt: Date)] = [:]
    /// The first prompt and the last reply of the few that were looked at last. In memory while the window is open, never in the pictures of the page, and only for chats of this Mac.
    private(set) var words: [String: (value: RunWords, readAt: Date)] = [:]
    private(set) var cards: [String: JobCard] = [:]
    /// What the few that were looked at last started, and what each of those used.
    private(set) var branches: [String: (value: RunBranch, readAt: Date)] = [:]
    /// An older helper does not know the question.
    private(set) var hasNoBranches = false
    /// When each was last answered, or not answered. One that is still on its way is in `branchAsking`.
    @ObservationIgnored private var branchAsked: [String: (at: Date, tokens: Int?)] = [:]
    @ObservationIgnored private var branchAsking: Set<String> = []
    private var wordsOnly = false, opening: Set<String> = []
    private(set) var children: [String: [RunFact]] = [:]
    /// Chats opened separately, for instance from search. Their names stay available until the window closes.
    private(set) var extra: [String: RunFact] = [:]
    /// When each chat's sub-agents were asked for, so a failed answer is not asked for in a circle.
    @ObservationIgnored private var childrenAt: [String: Date] = [:]
    /// What each sub-agent was started for, by its run.
    private(set) var childTitles: [String: String] = [:]
    /// Titles of chats on the person's other Macs, by the whole ID of the chat. In memory while the window is open, and nowhere else.
    private(set) var away: [String: String] = [:]
    /// Some came since the window was opened, so what was made from the chats can hold one of them.
    private(set) var hasHeardAway = false
    /// The runs whose title was given by the person or an agent, and can be taken back.
    private(set) var named: Set<String> = []
    /// When each chat's title was last asked for, and how often.
    @ObservationIgnored private var askedFor: [String: (at: Date, times: Int)] = [:]
    @ObservationIgnored private var silent: Set<String> = []
    @ObservationIgnored private var visit = 0
    private var order: [ChatQuery] = [], isPaging = false
    /// Goes up whenever a kept list or its sub-agents change.
    private(set) var stamp = 0

    // MARK: Asking

    private func arguments(_ q: RunQuery, summary: Bool) throws -> [String: JSONValue] {
        guard case .object(var a) = Wire.value(q) else { throw Failure(.failed, DashWords.noReadingsSent) }
        if summary { a["zone"] = .string(TimeZone.current.identifier) } else { a["titles"] = true }
        return a
    }
    private func pages(_ q: RunQuery) async throws -> RunFactPage {
        let args = try arguments(q, summary: false)
        guard let p = try await model.typed(RunFactPage.self, "run-facts", args, timeout: 20) else { throw Failure(.failed, DashWords.noReadingsSent) }
        named.formUnion(p.named ?? []); return p
    }

    /// The newest page. Keep earlier pages only where they still join it.
    func load(_ q: ChatQuery, now: Date) async {
        guard !model.isPreview else { return }
        do {
            let p = try await pages(q.asked(now, limit: Self.page)); keep(p, for: q, now: now); problem = nil
        } catch { if !Task.isCancelled { problem = AppModel.words(error) } }
    }
    /// The next page. False when there is none, or it did not come.
    func more(_ q: ChatQuery, now: Date) async -> Bool {
        guard !isPaging, let l = lists[q], let after = l.next, l.facts.count < Self.most else { return false }
        isPaging = true; defer { isPaging = false }
        do {
            let p = try await pages(q.asked(now, limit: 500, after: after))
            return append(p, for: q, after: after)
        } catch { if !Task.isCancelled { problem = AppModel.words(error) }; return false }
    }
    func append(_ p: RunFactPage, for q: ChatQuery, after: String) -> Bool {
        guard var o = lists[q], o.next == after, o.facts.count < Self.most else { return false }
        let had = Set(o.facts.map(\.id)), new = p.runs.filter { !had.contains($0.id) }, room = Self.most - o.facts.count
        let added = Array(new.prefix(room)); o.facts += added
        for f in added { if let title = p.titles?[f.run] { o.titles[f.run] = title } }
        // Keep the start of a partly used page in case a later edit makes room for the rest.
        o.next = new.count > room ? after : p.next; o.total = p.total ?? o.total
        lists[q] = o; stamp += 1; problem = nil; return true
    }
    /// Counts of every chat the question is about, whether or not it is in the list yet.
    func count(_ q: ChatQuery, now: Date, every seconds: Double = 120) async {
        guard !model.isPreview, sums[q].map({ now.timeIntervalSince($0.readAt) > seconds }) ?? true else { return }
        if let s = await sum(q.asked(now)) { sums[q] = .init(value: s, readAt: now) }
    }
    private var askedRanges: [Range<Date>: Date] = [:]
    func count(from: Date, to: Date, now: Date) async {
        guard from < to, !model.isPreview, !Task.isCancelled else { return }
        let range = from..<to
        askedRanges = askedRanges.filter { now.timeIntervalSince($0.value) < 120 }
        guard askedRanges[range] == nil else { return }
        askedRanges[range] = now
        await count(ChatQuery(day: range), now: now, every: 0)
    }
    /// An older helper does not know the question. Then the names in the counts are all there is, and nothing can be moved.
    func loadProjects(_ q: ChatQuery, now: Date) async {
        guard !model.isPreview, projects[q].map({ now.timeIntervalSince($0.readAt) > 60 }) ?? true else { return }
        let r = q.range(now)
        guard let d = try? await model.ask("projects", ["what": "list", "from": Wire.value(r.lowerBound), "to": Wire.value(r.upperBound), "zone": .string(TimeZone.current.identifier)]).data, let l = try? await AppModel.offMain({ try Wire.decode(ProjectList.self, from: d) }) else { return }
        keep(projects: l, for: q, now: now)
    }
    func keep(projects l: ProjectList, for q: ChatQuery, now: Date) { projects[q] = (l, now); knowsProjects = true; model.tones.learn(l) }
    /// What a folder is called: the project it was put in, by the name it has now. An agent at work only knows its folder.
    var folderNames: [String: String] {
        guard let l = projects.values.max(by: { $0.readAt < $1.readAt })?.value else { return [:] }
        return Dictionary(l.projects.flatMap { p in p.folders.map { ($0, p.name) } }) { a, _ in a }
    }
    /// True when something new came.
    func loadLine(of f: RunFact, now: Date) async -> Bool {
        let last = f.ended ?? f.lastRequest ?? .distantPast; if let had = lines[f.id], had.readAt > last || now.timeIntervalSince(had.readAt) < 60 { return false }
        guard !model.isPreview, let d = try? await model.ask("run-line", ["id": .string(f.id)]).data, let l = try? await AppModel.offMain({ try Wire.decode(RunLine.self, from: d) }) else { return false }
        keep(line: l, of: f.id, now: now); return true
    }
    func keep(line l: RunLine, of id: String, now: Date) { lines[id] = (l, now); if lines.count > 40, let old = lines.min(by: { $0.value.readAt < $1.value.readAt })?.key, old != id { lines[old] = nil } }
    /// True when something new came. A helper that does not know the question, and a chat of another Mac, have none.
    func loadWords(of f: RunFact, now: Date) async -> Bool {
        let last = f.ended ?? f.lastRequest ?? .distantPast; // What was not there yet is asked for again: a chat that just ended is read a little later.
        if let had = words[f.id] {
            // The last answer and the look at the checkout come some minutes after the end. What is not there after half an hour does not come.
            let isWhole = had.readAt >= last.addingTimeInterval(1800) || had.value.first != nil && had.value.last != nil && cards[f.id]?.gaps.contains(where: { $0 == .end || $0 == .wentOn }) != true
            if had.readAt > last && isWhole || now.timeIntervalSince(had.readAt) < 60 { return false }
        }
        let id = f.id, mine = visit
        guard !model.isPreview, let mac = f.mac, mac == model.fleet?.me, opening.insert(id).inserted else { return false }
        defer { if mine == visit { opening.remove(id) } }
        // Only an unknown command means an older helper. A refusal or a lost answer must not start a second read.
        let args: [String: JSONValue] = ["id": .string(id)]
        if !wordsOnly {
            do {
                guard let card = try await model.typed(JobCard.self, "job-card", args), card.id == id, mine == visit else { return false }
                let changed = cards[id] != card
                keep(words: card.words ?? RunWords(), of: id, now: now, card: card); return changed
            } catch let e as Failure where e.code == .usage && e.message.contains("no command called") {
                guard mine == visit else { return false }; wordsOnly = true
            } catch { return false }
        }
        guard !Task.isCancelled, let w = try? await model.typed(RunWords.self, "run-words", args), mine == visit else { return false }
        let was = words[id]?.value; keep(words: w, of: id, now: now); return was != w
    }
    /// Asked for once, again when the chat itself has used more, and each minute while one of its agents goes on. Nobody asks unless the chat is open.
    func wantsBranch(of f: RunFact, now: Date) -> Bool {
        guard !hasNoBranches, !branchAsking.contains(f.id) else { return false }; guard let was = branchAsked[f.id] else { return true }
        let since = now.timeIntervalSince(was.at); guard since >= 20 else { return false }
        if branches[f.id] == nil || was.tokens != f.tokens?.total || f.lastRequest ?? .distantPast > was.at { return true }
        return since > 60 && branches[f.id]!.value.nodes.contains { $0.stop == .open && now.timeIntervalSince($0.last ?? .distantPast) < 3600 }
    }
    /// True when something new came.
    func loadBranch(of f: RunFact, now: Date) async -> Bool {
        guard !model.isPreview, wantsBranch(of: f, now: now) else { return false }; let mine = visit; branchAsking.insert(f.id)
        defer { if mine == visit { branchAsking.remove(f.id); branchAsked[f.id] = (now, f.tokens?.total) } }
        var q = RunQuery(from: Date(timeIntervalSince1970: 0), to: Date().addingTimeInterval(60), subagents: true, limit: 1); q.runs = [f.id]; q.branch = true
        guard let p = try? await pages(q), mine == visit else { return false }
        guard let b = p.branch else { if !p.runs.isEmpty { hasNoBranches = true }; return !p.runs.isEmpty }
        let isNew = branches[f.id]?.value != b || (p.titles ?? [:]).contains { childTitles[$0.key] != $0.value }
        keep(branch: b, titles: p.titles ?? [:], of: f.id, now: now); return isNew
    }
    func keep(branch b: RunBranch, titles: [String: String] = [:], of id: String, now: Date) {
        childTitles.merge(titles) { $1 }; branches[id] = (b, now)
        if branches.count > 12, let old = branches.keys.filter({ $0 != id }).min(by: { branches[$0]!.readAt < branches[$1]!.readAt }) { branches[old] = nil; branchAsked[old] = nil }
    }
    func keep(words w: RunWords, of id: String, now: Date, card: JobCard? = nil) {
        words[id] = (w, now); cards[id] = card
        if words.count > 12, let old = words.keys.filter({ $0 != id }).min(by: { words[$0]!.readAt < words[$1]!.readAt }) { words[old] = nil; cards[old] = nil }
    }
    /// Everything here is still shown and is asked for again at the next reading.
    func stale() {
        for k in lists.keys { lists[k]!.readAt = .distantPast }; for k in sums.keys { sums[k]!.readAt = .distantPast }; for k in projects.keys { projects[k]!.readAt = .distantPast }; stamp += 1
    }
    /// What the person just did with these chats, shown before the helper's own figures are here.
    func note(project name: String?, of ids: Set<String>) {
        var tokens: [String: (from: String?, count: Int)] = [:]
        for k in lists.keys {
            for i in lists[k]!.facts.indices where ids.contains(lists[k]!.facts[i].id) { let f = lists[k]!.facts[i]; if f.project != name { tokens[f.id] = (f.project, (f.tokens?.total ?? 0) + (children[f.id] ?? []).reduce(0) { $0 + ($1.tokens?.total ?? 0) }) }; lists[k]!.facts[i].project = name }
            if let only = k.only[.project], only != name ?? ChatQuery.unknown { let was = lists[k]!.facts.count; lists[k]!.facts.removeAll { ids.contains($0.id) }; lists[k]!.trimTitles(); lists[k]!.total = lists[k]!.total.map { max(0, $0 - was + lists[k]!.facts.count) } }
        }
        for k in projects.keys {
            func add(_ who: String?, _ n: Int, _ chats: Int) {
                func change(_ f: inout UsageFigures) { f.tokens.add(n); f.chats = f.chats.map { max(0, $0 + chats) } }
                if let i = projects[k]!.value.projects.firstIndex(where: { $0.name == who }) { change(&projects[k]!.value.projects[i].figures) } else if let i = projects[k]!.value.folders.firstIndex(where: { $0.name == who }) { change(&projects[k]!.value.folders[i].figures) } else if who == nil { change(&projects[k]!.value.none) }
            }
            for t in tokens.values { add(t.from, -t.count, -1); add(name, t.count, 1) }
        }
        stamp += 1
    }
    /// A new name for a chat, seen at once wherever it stands. nil: its first title comes with the next reading.
    func rename(chat run: String, to t: String?) {
        if t != nil { named.insert(run) } else { named.remove(run) }
        for k in lists.keys where lists[k]!.titles[run] != nil || lists[k]!.facts.contains(where: { $0.run == run }) { lists[k]!.titles[run] = t }
        if childTitles[run] != nil { childTitles[run] = t }; stamp += 1
    }
    func rename(project a: String, to b: String) {
        model.tones.rename(a, to: b)
        for k in lists.keys { for i in lists[k]!.facts.indices where lists[k]!.facts[i].project == a { lists[k]!.facts[i].project = b } }
        for k in projects.keys { for i in projects[k]!.value.projects.indices where projects[k]!.value.projects[i].name == a { projects[k]!.value.projects[i].name = b }; for i in projects[k]!.value.folders.indices where projects[k]!.value.folders[i].name == a { projects[k]!.value.folders[i].name = b } }
        stamp += 1
    }
    private func sum(_ q: RunQuery) async -> RunFactSummary? {
        do {
            let args = try arguments(q, summary: true)
            guard let s = try await model.typed(RunFactSummary.self, "run-summary", args, timeout: 20) else { throw Failure(.failed, DashWords.noReadingsSent) }
            return s
        } catch { if !Task.isCancelled { problem = AppModel.words(error) }; return nil }
    }
    /// Not asked yet, or it has worked since: then there can be new ones, and the old ones can have ended.
    func wantsChildren(of f: RunFact) -> Bool { guard !model.isPreview else { return false }; guard let at = childrenAt[f.id] else { return true }; return Date().timeIntervalSince(at) > 60 && (children[f.id] == nil || f.stop == .open || f.lastRequest ?? .distantPast > at) }
    /// The sub-agents a chat started, oldest first.
    func loadChildren(of f: RunFact) async {
        guard wantsChildren(of: f) else { return }; childrenAt[f.id] = Date()
        var q = RunQuery(from: (f.started ?? .distantPast).addingTimeInterval(-60), to: Date().addingTimeInterval(60), subagents: true, limit: 200); q.parent = f.run; q.mac = f.mac
        if let p = try? await pages(q) { keep(children: p.runs, titles: p.titles ?? [:], of: f.id) }
    }
    /// Chats by their own ids, whenever they ran: the one a sub-agent was started by, or one opened from another page.
    func some(_ ids: [String]) async -> RunFactPage? {
        guard !model.isPreview else { return nil }
        var q = RunQuery(from: Date(timeIntervalSince1970: 0), to: Date().addingTimeInterval(60), subagents: true, limit: 200); q.runs = ids; return try? await pages(q)
    }

    func title(_ f: RunFact, _ own: [String: String]) -> String? { own[f.run] ?? away[f.id] }
    /// A title can come after its chat: it is made from the first request, which its own Mac reads a little later. So a chat that had none yet is asked for again after a minute, five and thirty, and from then on only when it has gone on since.
    private func wantsName(_ f: RunFact, now: Date) -> Bool {
        guard let was = askedFor[f.id] else { return true }; let since = now.timeIntervalSince(was.at), waits = [60.0, 300, 1800]
        return was.times <= waits.count ? since >= waits[was.times - 1] : since >= 1800 && f.lastRequest ?? .distantPast > was.at
    }
    /// Asks each other Mac that replies for the titles of its own chats among these, in one request, and for none that it has. One that is silent, or runs an older version, is left alone until the page is opened again. True when some came.
    func nameAway(_ f: [RunFact], own: [String: String], now: Date = Date()) async -> Bool {
        guard !Task.isCancelled, !model.isPreview, let fleet = model.fleet else { return false }
        let live = Set(fleet.macs.filter { $0.state == .live && $0.id != fleet.me }.map(\.id)).subtracting(silent); var want: [String: [String]] = [:], before: [String: (at: Date, times: Int)] = [:]
        for x in f { if let m = x.mac, live.contains(m), own[x.run] == nil, away[x.id] == nil, wantsName(x, now: now), want[m, default: []].count < 500 { want[m, default: []].append(x.run); before[x.id] = askedFor[x.id]; askedFor[x.id] = (now, (askedFor[x.id]?.times ?? 0) + 1) } }
        guard !want.isEmpty else { return false }
        let mine = visit, all = want
        func unasked(_ m: String) { for r in all[m]! { let id = "\(m)/\(r)"; if askedFor[id] != nil { askedFor[id] = before[id] } } }
        let got = await withTaskGroup(of: (String, [String: String]?).self) { g in
            for (m, runs) in all { g.addTask { [model] in
                guard !Task.isCancelled else { return (m, nil) }
                let a: [String: JSONValue] = ["on": .string(m), "titles": true, "only": "titles", "subagents": true, "from": 0, "limit": 1000, "runs": .array(runs.map(JSONValue.string))]
                guard let d = try? await model.ask("run-facts", a).data, let p = try? await AppModel.offMain({ try Wire.decode(RunFactPage.self, from: d) }) else { return (m, nil) }
                return (m, p.titles ?? (p.total == 0 ? [:] : nil))      // a Mac that knows none of these chats yet answers without titles: it is not silent
            } }
            var out: [(String, [String: String]?)] = []; for await x in g { out.append(x) }; return out
        }
        guard mine == visit else { return false }     // the window was closed meanwhile
        if Task.isCancelled { all.keys.forEach(unasked); return false }
        var new = false
        for (m, t) in got { guard let t else { silent.insert(m); unasked(m); continue }; for r in all[m]! where askedFor["\(m)/\(r)"] != nil { if let w = t[r] { away["\(m)/\(r)"] = w; new = true } } }
        if new { stamp += 1; hasHeardAway = true }; return new
    }
    /// The page was left: a Mac that was silent is asked again the next time.
    func left() { silent = [] }

    // MARK: Keeping

    func keep(_ p: RunFactPage, for q: ChatQuery, now: Date) {
        let first = Array(p.runs.prefix(Self.most))
        let previous = lists[q].flatMap { q.range($0.readAt) == q.range(now) ? $0 : nil }
        if var old = previous, old.total == p.total, first == Array(old.facts.prefix(first.count)),
           (old.facts.count == first.count ? old.next == p.next : p.next != nil && (old.next != nil || p.total == old.facts.count)),
           p.titles == nil || first.allSatisfy({ old.titles[$0.run] == p.titles?[$0.run] }) {
            old.readAt = now; old.coverage = p.coverage; lists[q] = old; return
        }
        var list = List(facts: first, titles: p.titles ?? [:], total: p.total, next: p.next, coverage: p.coverage, readAt: now)
        list.trimTitles()
        var dropped = lists[q] != nil
        if let old = previous, p.next != nil, let overlap = Self.overlap(first, p.total, old) {
            let tail = old.facts.dropFirst(overlap), room = Self.most - first.count
            dropped = tail.count > room
            for f in tail.prefix(room) {
                list.facts.append(f)
                if let title = old.titles[f.run], list.titles[f.run] == nil { list.titles[f.run] = title }
            }
            // Cursors belong to the helper. After trimming, resume from the new page and skip duplicates.
            if !dropped, list.facts.count > first.count, old.next != nil || p.total == list.facts.count { list.next = old.next }
        }
        lists[q] = list
        order.removeAll { $0 == q }; order.append(q); while order.count > 6 { lists[order.removeFirst()] = nil; dropped = true }
        if dropped { trimNames() }
        if sums.count > 12 { sums = sums.filter { order.contains($0.key) || $0.key == q.whole } }
        stamp += 1
    }
    /// A fresh prefix must join the start of the old list and account for the change in its total.
    /// Otherwise we could skip a burst of new chats, or put a chat that left a filter back into it.
    private static func overlap(_ first: [RunFact], _ total: Int?, _ old: List) -> Int? {
        let ids = Set(first.map(\.id)), common = old.facts.prefix { ids.contains($0.id) }
        // Active chats can change order within the page without breaking the join.
        guard let last = first.last, common.contains(where: { $0.id == last.id }) else { return nil }
        let added = first.count - common.count
        if added > 0, old.facts.dropFirst(common.count).contains(where: { ids.contains($0.id) }) { return nil }
        if let total, let before = old.total {
            guard total >= before, before >= 0, total - before == added else { return nil }
        }
        return common.count
    }
    func keep(extra page: RunFactPage) {
        for f in page.runs { extra[f.id] = f }
        named.formUnion(page.named ?? [])
    }
    private func trimNames() {
        guard !askedFor.isEmpty || !named.isEmpty else { return }
        var ids = Set<String>(), runs = Set<String>()
        for f in extra.values { ids.insert(f.id); runs.insert(f.run) }
        for facts in lists.values.map(\.facts) + Array(children.values) {
            for f in facts { ids.insert(f.id); runs.insert(f.run) }
        }
        for n in branches.values.flatMap(\.value.nodes) { ids.insert(n.id); runs.insert(n.run) }
        askedFor = askedFor.filter { ids.contains($0.key) }; away = away.filter { ids.contains($0.key) }; named.formIntersection(runs)
    }
    /// When each chat of a list was stopped, once every page of it is here.
    func stops(_ q: ChatQuery) -> [Date]? { lists[q].flatMap { l in l.next == nil ? l.facts.filter { $0.parent == nil }.compactMap { $0.stopAt ?? $0.ended ?? $0.lastRequest } : nil } }
    func keep(_ s: RunFactSummary, for q: ChatQuery, now: Date) { sums[q] = .init(value: s, readAt: now) }
    func keep(children c: [RunFact], titles: [String: String] = [:], of id: String) { childTitles.merge(titles) { $1 }; children[id] = c.sorted { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) }; stamp += 1 }
    /// Every row on screen asks for its chat, some of them several times, and an id is made anew each time it is read. So the places are worked out once for each change.
    func fact(_ id: String, in q: ChatQuery) -> RunFact? {
        if places?.query != q || places?.stamp != stamp { places = Places(query: q, stamp: stamp, lists[q]?.facts ?? [], children.values) }
        return places!.list[id].map { lists[q]!.facts[$0] } ?? places!.under[id]
    }
    private struct Places {
        var query: ChatQuery, stamp: Int, list: [String: Int], under: [String: RunFact] = [:]
        init(query: ChatQuery, stamp: Int, _ facts: [RunFact], _ children: Dictionary<String, [RunFact]>.Values) {
            self.query = query; self.stamp = stamp; list = Dictionary(minimumCapacity: facts.count)
            for (i, f) in facts.enumerated() where list[f.id] == nil { list[f.id] = i }      // the first of two counts, as in the list
            for f in children.joined() where under[f.id] == nil { under[f.id] = f }
        }
    }
    @ObservationIgnored private var places: Places?
    /// The window was closed.
    func closed() { rest(); hasHeardAway = false }
    /// While the window is closed only the newest page is held.
    func rest() { for k in lists.keys where lists[k]!.facts.count > Self.page { lists[k] = nil }; order = order.filter { lists[$0] != nil }; children = [:]; extra = [:]; childrenAt = [:]; childTitles = [:]; branches = [:]; branchAsked = [:]; branchAsking = []; hasNoBranches = false; lines = [:]; words = [:]; cards = [:]; opening = []; wordsOnly = false; away = [:]; askedFor = [:]; silent = []; trimNames(); visit += 1; stamp += 1 }
}
private extension UsageTokens {
    /// Only the total is shown until the helper's own figures come, so it does not matter which kind the difference is.
    mutating func add(_ n: Int) {
        if n >= 0 { cacheRead += n; return }
        var left = -n; for k in [\Self.cacheRead, \.newInput, \.output, \.cacheWrite5m, \.cacheWrite1h] as [WritableKeyPath<Self, Int>] { let t = min(left, self[keyPath: k]); self[keyPath: k] -= t; left -= t }
    }
}
