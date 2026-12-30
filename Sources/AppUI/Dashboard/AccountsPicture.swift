import Foundation
import HelperCore
import HelperFacts

/// Every account with the limit that decides, as one line from its start to its reset, and the chosen one in full.
struct AccountsPicture: Equatable {
    /// `line`: the week, thinned for a row. Nine accounts compare only when all of them are drawn over the same length of time; five hours stand in where there is no week.
    struct Row: Equatable, Identifiable { var id: String { account.id }; var account: PanelPicture.Account, line: AllowanceLine?
        var meter: PanelPicture.Meter? { Self.main(account) }
        static func main(_ a: PanelPicture.Account) -> PanelPicture.Meter? { a.meters.first { $0.id == "week" } ?? a.graph ?? a.tightest ?? a.meters.first }
        /// The column is about weeks. A row about another limit says so itself.
        var own: String? { meter.flatMap { $0.id == "week" ? nil : $0.title } }
        /// Another limit that is all used stops the account for now, whatever its week says.
        var stop: PanelPicture.Meter? { meter?.allowance?.isAllUsed == true ? nil : account.meters.first { $0.id != meter?.id && $0.allowance?.isAllUsed == true } }
        /// When its limit starts again, in the fewest words. nil while its reading is old.
        var resets: String? { meter?.allowance.flatMap { $0.isOld ? nil : line?.when($0.resets) } }
        var week: PanelPicture.Meter? { account.meters.first { $0.id == "week" } }
        /// The answer of the row, in the fewest words: what will go unused and on which day, by when all of it is used, or when it is back. Where none of it is known, when it starts again.
        var outcome: String? {
            guard let a = meter?.allowance, let l = line, !a.isOld else { return resets.map(PanelWords.resets) }
            if a.isAllUsed { return say("Accounts.row.back", l.when(a.resets)) }
            guard l.isEnough, let f = l.forecast else { return resets.map(PanelWords.resets) }
            if f.y >= 0.995, f.x < 0.995, a.situation == .early { return say("Accounts.row.early", l.day(l.date(f.x))) }
            return 1 - f.y > 0.005 && a.situation != .onTrack ? say("Accounts.row.unused", F.percent((1 - f.y) * 100), l.day(a.resets)) : say("Accounts.row.onTrack")
        }
        /// How it will end, only where that is known.
        var words: String? { AccountsPicture.words(meter, line) } }
    /// One limit of the chosen account.
    struct Limit: Equatable, Identifiable { var id: String { meter.id }; var meter: PanelPicture.Meter, allowance: Allowance?, line: AllowanceLine?, share: LimitShare? = nil
        var words: String? { AccountsPicture.words(meter, line) }
        /// The quiet line under what it comes to: which limit, when it was read if the last answer left it out, how much is used, when it starts again. What the answer has told is not told twice.
        func under(_ answer: String?) -> String {
            let t = line.flatMap { l in l.isOld ? nil : l.when(l.resets) }, isTold = t.map { t in answer.map { AccountsWords.has($0, t) } ?? false } ?? true
            return PanelWords.join([meter.title, read(beside: answer), answer == nil || meter.said.isEmpty || allowance?.isAllUsed == true ? nil : meter.said, isTold ? nil : t.map(PanelWords.resets)])
        }
        /// When it was read, if the last answer of the provider left it out. Nil when the words beside it have told the time.
        func read(beside answer: String?) -> String? {
            if let answer, let at = meter.allowance?.readAt, AccountsWords.has(answer, PanelWords.clock(at)) { return nil }; return meter.lastRead
        }
        /// Some of it goes unused, so its chart needs room for that at the right.
        var hasUnused: Bool { line.flatMap { l in l.isEnough ? l.forecast.map { 1 - $0.y > 0.005 } : nil } ?? false } }
    /// What is said of a limit beside its figure. How it will end is only said when there are enough readings for its line. Without them this is nil, and the figure alone speaks.
    static func words(_ m: PanelPicture.Meter?, _ l: AllowanceLine?) -> String? {
        guard let m else { return nil }; guard l?.isEnough != true, let a = m.allowance else { return m.words }
        return [.early, .lost, .tooLate, .onTrack].contains(a.situation) ? nil : a.words
    }
    var phase = OverviewPicture.Phase.reading
    var answer = "", under = ""
    /// The line on top, when it speaks of, and the account and the limit it is about. nil: of all of them.
    /// `saysUnused`: it tells what will go unused, so the card of that limit need not say it a second time.
    struct Answer: Equatable { var text: String, under = "", account: String? = nil, meter: String? = nil, saysUnused = false }
    var rows: [Row] = [], chosen: Row?, limits: [Limit] = [], limit: Limit?
    /// The line on top has said already what this limit comes to.
    var isSaid = false
    var plan: String?, extras: String?, isLeft = false
    var problem: String?, isGone = false
    var past = PastPeriods(), pastProblem: String?, pastNote: String?, hasPast = false
    /// The recorded readings are still on their way, so nothing is said yet about how a week will end.
    var isWaiting = false
    var isEmpty: Bool { rows.isEmpty }
    var meter: PanelPicture.Meter? { limit?.meter }
    var allowance: Allowance? { limit?.allowance }
    var split = SplitPicture(), splitProblem: String?, isReadingSplit = false, hasSplit = false

    init() {}
    @MainActor init(_ f: DashFacts?, chosen id: String?, meter picked: String?, reads: DashReads, isLeft: Bool, now: Date, previous: AccountsPicture? = nil) {
        guard let f else { return }
        let p = f.panel, all = AllowanceFacts.ordered(p.accounts); phase = !all.isEmpty ? .ready : p.down ? .down : p.fleet.isLookingForAccounts ? .reading : .ready; self.isLeft = isLeft
        // The caller supplies the last picture only while recorded points are unchanged.
        // Compare the short snapshot allowance, never the week of points added to the chart.
        let oldRows = previous?.rows ?? []
        rows = all.enumerated().map { index, a in
            if index < oldRows.count, oldRows[index].id == a.id, let meter = Row.main(a), let prior = oldRows[index].meter,
               meter.id == prior.id, meter.allowance == prior.allowance {
                return Row(account: a, line: oldRows[index].line)
            }
            return Row(account: a, line: Self.line(a, reads))
        }
        let byID = Dictionary(rows.indices.map { (rows[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        isWaiting = Self.isWaiting(all, reads)
        let said = isWaiting ? Answer(text: "") : Self.answer(all, now: now) { account in byID[account.id].flatMap { rows[$0].line } }
        (answer, under) = (said.text, said.under)
        isGone = id != nil && !all.contains { $0.id == id }
        guard let a = all.first(where: { $0.id == id }) ?? all.first(where: { id == nil && $0.id == said.account }) ?? all.first, let index = byID[a.id] else { return }
        let row = rows[index], real = p.fleet.accounts.first { $0.id == a.id }
        chosen = row
        limits = a.meters.map { m in
            let it: Allowance?, line: AllowanceLine?
            if previous?.chosen?.id == a.id, let old = previous?.limits.first(where: { $0.id == m.id }), old.meter.allowance == m.allowance {
                it = old.allowance; line = old.line
            } else {
                it = Self.whole(a, m, reads); line = it.flatMap { AllowanceLine($0) }
            }
            var share = real?.paces?.first { $0.windowID == m.id }?.share
            if share != nil, p.down || a.isOld || it?.isOld == true { share = .init(why: .oldReading) }
            if let parts = share?.byMac {
                share?.byMac = parts.map { part in
                    var named = part
                    named.name = p.fleet.macs.first { $0.id == part.name }?.title ?? part.name
                    return named
                }
            }
            return .init(meter: m, allowance: it, line: line, share: share)
        }
        // Nobody picked one: the limit its row in the list shows, which is also the one the line on top speaks of.
        limit = limits.first { $0.id == picked } ?? limits.first { $0.id == row.meter?.id }; isSaid = said.saysUnused && said.account == a.id && said.meter == limit?.id; problem = reads.trackProblem
        plan = real.flatMap { PanelWords.accountPlan($0) }.map(PanelWords.plan)
        let saved = reads.extras.filter { $0.account == a.id && $0.state == "available" && ($0.expiresAt ?? .distantFuture) > now }
        if !saved.isEmpty { let by = saved.compactMap(\.expiresAt).min().map { F.when($0, now) }; extras = W.n(by == nil ? "plan.row.extra.nodate" : "plan.row.extra", saved.count, ["date": by ?? ""]) }
        guard let m = limit?.meter else { return }
        // The past is told in weeks: what is left of five hours comes back the same day. A weekly limit for one model keeps its own weeks.
        let weekly = (real?.limits.value ?? []).filter(\.isWeek), mine = weekly.first { $0.id == m.id } ?? weekly.first { $0.id == "week" } ?? weekly.first
        hasPast = mine != nil; if let mine { past = PastPeriods(reads.periods ?? [], account: a.id, name: mine.id == "week" ? a.name : PanelWords.join([a.name, mine.title]), provider: a.provider, window: mine.id, seconds: mine.durationSeconds, now: now) }
        pastProblem = reads.periodsProblem; pastNote = reads.periodsWithout.isEmpty ? nil : AccountsWords.without(PanelWords.list(reads.periodsWithout))
        if !reads.splitUnknown, let key = Self.splitKey(a.id, m, f) {
            hasSplit = true; isReadingSplit = reads.split(key) == nil; splitProblem = reads.splitProblem
            let limit = (real?.limits.value ?? []).first { $0.id == m.id }?.title ?? m.title
            if let s = reads.split(key) { split = SplitPicture(s, order: p.fleet.macs.map(\.id), name: a.name, limit: Text.safe(limit, max: 40), short: { p.short($0) }, now: now) }
        }
    }
    @MainActor private static func whole(_ a: PanelPicture.Account, _ m: PanelPicture.Meter, _ reads: DashReads) -> Allowance? { m.allowance.map { AllowanceFacts.history($0, points: reads.track(series(a.id, m.id))?.points ?? []) } }
    /// The limit that decides, as a line from what was recorded. The one source for every page that says how it will end.
    @MainActor static func line(_ a: PanelPicture.Account, _ reads: DashReads) -> AllowanceLine? { Row.main(a).flatMap { whole(a, $0, reads) }.flatMap { AllowanceLine($0, step: 0.012) } }
    /// The recorded lines of the limits that decide.
    static func names(_ all: [PanelPicture.Account]) -> [String] { all.compactMap { a in Row.main(a).flatMap { $0.allowance == nil ? nil : series(a.id, $0.id) } } }
    @MainActor static func isWaiting(_ all: [PanelPicture.Account], _ reads: DashReads) -> Bool { reads.trackProblem == nil && !reads.model.isPreview && names(all).contains { reads.track($0) == nil } }
    /// What may go unused, and by when. Only the limit that decides is spoken of: five hours come back the same day, so they are a headline only for an account without a week. Without a forecast: who has the most left.
    /// An account counts as known only when its line has enough readings. "Every" is only said when every account in the list is known. Otherwise those that are known are counted.
    static func answer(_ all: [PanelPicture.Account], now: Date, line: (PanelPicture.Account) -> AllowanceLine?) -> Answer {
        struct One { var name: String, it: Allowance, account: String, meter: String, isEnough: Bool }
        func resets(_ d: Date) -> String { PanelWords.resets(PanelWords.when(d, now: now)) }
        let read = all.compactMap { a -> One? in
            guard let m = Row.main(a), let it = m.allowance, !it.isOld, it.used != nil else { return nil }
            // Do not scan history for an account that cannot contribute a forecast.
            let eligible = !it.isAllUsed && !it.isCapped && it.rate != nil && it.elapsed >= 0.1 && it.lost != nil
            return One(name: a.name, it: it, account: a.id, meter: m.id, isEnough: eligible && line(a)?.isEnough == true)
        }
        let isWhole = read.count == all.count
        guard !read.isEmpty else { return .init(text: PanelWords.noReading) }
        if isWhole, read.allSatisfy(\.it.isAllUsed) { return .init(text: AccountsWords.allFull, under: read.min { $0.it.resets < $1.it.resets }.map { AccountsWords.firstBack($0.name, PanelWords.when($0.it.resets, now: now)) } ?? "") }
        // The first to end that leaves something worth using. Otherwise the most.
        let known = read.filter(\.isEnough)
        if let most = known.filter({ $0.it.lost! >= 10 }).min(by: { $0.it.resets < $1.it.resets }) ?? known.max(by: { $0.it.lost! < $1.it.lost! }), most.it.lost! >= 3 {
            let share = F.percent(most.it.lost!); return .init(text: most.it.kind == .fiveHour ? AccountsWords.hours(share, most.name) : AccountsWords.lost(share, most.name), under: resets(most.it.resets), account: most.account, meter: most.meter, saysUnused: true)
        }
        if !known.isEmpty {
            let ids = Set(known.map(\.account))
            let sure = read.filter { $0.it.isAllUsed || ids.contains($0.account) }
            if isWhole, sure.count == read.count { return .init(text: AccountsWords.allOnTrack) }
            let weeks = sure.filter { $0.it.kind == .week }
            if weeks.count == 1 { return .init(text: AccountsWords.oneOnTrack(weeks[0].name), under: resets(weeks[0].it.resets)) }
            if weeks.count > 1 { return .init(text: AccountsWords.someOnTrack(weeks.count), under: PanelWords.list(weeks.map(\.name))) }
        }
        guard let most = read.filter({ !$0.it.isAllUsed }).max(by: { $0.it.left < $1.it.left }) else { return .init(text: isWhole ? AccountsWords.allFull : PanelWords.noReading) }
        return .init(text: AccountsWords.most(most.name), under: resets(most.it.resets), account: most.account, meter: most.meter)
    }
    static func series(_ account: String, _ meter: String) -> String { "usage/\(account)/\(meter)" }
    /// The split follows the chosen limit: a week by day, anything shorter by hour over the last day.
    @MainActor static func splitKey(_ account: String, _ m: PanelPicture.Meter, _ f: DashFacts) -> DashReads.SplitKey? {
        guard let w = (f.panel.fleet.accounts.first { $0.id == account }?.limits.value ?? []).first(where: { $0.id == m.id }) else { return nil }
        return .init(account: account, window: w.id, hourly: (w.durationSeconds ?? 0) < 6 * 86400)
    }
}

extension AccountsPicture {
    static func wholeShares(_ points: [Double], subtotal: Double? = nil) -> [Double] {
        ReportRules.wholeShares(points, subtotal: subtotal)
    }

    static func detailRows(_ parts: [LimitShare.Part]) -> [LimitShare.Part] {
        ReportRules.detailRows(parts, restName: say("Usage.others"))
    }
}
