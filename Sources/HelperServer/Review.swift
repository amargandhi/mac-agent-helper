import Foundation
import HelperCore

/// `MacAgentHelper review`: what was done in one period on every Mac, with the limits and the Macs there were at the time, small enough to read at once.
/// Facts and gaps only. A field that is left out is not known. A count that is known to be none is 0.
struct ReviewSummary: Codable, Sendable, Equatable {
    static let most = 8000                  // bytes of the whole answer, words included
    struct Span: Codable, Sendable, Equatable { var name: String, from: Date, to: Date, zone: String, project: String?, mac: String? }
    struct Coverage: Codable, Sendable, Equatable {
        struct Mac: Codable, Sendable, Equatable { var id: String, title: String, to: Date?, complete: Bool, behind: Bool }
        var macs: [Mac], accountKnown: Double?, stopKnown: Double?, tokensKnown: Double?, limitsSince: Date?, macStateSince: Date?
    }
    struct Tokens: Codable, Sendable, Equatable { var input: Int, cacheRead: Int, cacheWrite: Int, output: Int, total: Int }
    struct Totals: Codable, Sendable, Equatable {
        var chats: Int, subagents: Int, activeH: Double?
        var periodTokens: Tokens?, requests: Int?, apiEstimateUsd: Double?, estimatePartial: Bool?      // inside the period, the same figures as `MacAgentHelper usage`
        var chatTokens: Int?                // whole chats that were at work in the period. What `by` adds up to
        var tools: Int?, toolFailures: Int?
    }
    struct Limit: Codable, Sendable, Equatable { var account: String, name: String, window: String, periods: Int, whole: Int, known: Int, reached: Int, hoursFull: Double?, unusedPct: [Int], evidence: [String] }
    struct Waste: Codable, Sendable, Equatable { var count: Int, tokens: Int? = nil, evidence: [String] }
    struct Wastes: Codable, Sendable, Equatable { var stoppedByLimit = Waste(count: 0, evidence: []), stoppedByError = Waste(count: 0, evidence: []), reportedFailed = Waste(count: 0, evidence: []), manyToolFailures = Waste(count: 0, evidence: []), triedAgain = Waste(count: 0, evidence: [])
        static var all: [WritableKeyPath<Self, Waste>] { [\.stoppedByLimit, \.stoppedByError, \.reportedFailed, \.manyToolFailures, \.triedAgain] }
    }
    struct Row: Codable, Sendable, Equatable { var account: String? = nil, model: String? = nil, effort: String? = nil, app: String? = nil, project: String? = nil, mac: String? = nil; var chats = 0, subagents = 0, tokens: Int? = nil, activeH: Double? = nil, byLimit: Int? = nil }
    struct By: Codable, Sendable, Equatable { var accountModelEffort: [Row] = [], app: [Row] = [], project: [Row] = [], mac: [Row] = [] }
    struct Mac: Codable, Sendable, Equatable { var id: String, title: String, chip: String?, cores: Int?, memoryGb: Int?, os: String?, agentsMost: Int? = nil, noRoomH: Double? = nil, measuredH: Double? = nil }
    struct Earlier: Codable, Sendable, Equatable { var review: String, finding: String, claim: String, answer: String }
    var range: Span, coverage: Coverage, totals: Totals, limits: [Limit], waste: Wastes, by: By, macs: [Mac]
    var adviceLimits: [String], earlierAnswers: [Earlier], leftOut: [String: Int]?, notes: [String]

    static func bytes(_ s: Self) -> Data { let e = Wire.encoder(); e.keyEncodingStrategy = .convertToSnakeCase; return (try? e.encode(s)) ?? Data("null".utf8) }

    /// Makes it shorter by one step, the least useful first, and says what went. False: nothing more may go.
    mutating func shorten() -> Bool {
        for (projects, apps, models, answers, proof) in [(6, 4, 8, 6, 2), (3, 3, 5, 3, 1), (1, 1, 2, 1, 1)] {
            if cut(\.by.project, projects, "project") || cut(\.by.accountModelEffort, models, "account_model_effort") || cut(\.by.app, apps, "app") || cut(\.earlierAnswers, answers, "earlier_answers") { return true }
            var less = false
            for k in Wastes.all where waste[keyPath: k].evidence.count > proof { waste[keyPath: k].evidence.removeLast(); less = true }
            for i in limits.indices { if limits[i].unusedPct.count > proof { limits[i].unusedPct.removeFirst(); less = true }; if limits[i].evidence.count > proof { limits[i].evidence.removeLast(); less = true } }
            if less { return true }
            if cut(\.limits, models, "limits") || cut(\.by.mac, models, "mac") || cut(\.macs, models, "macs") || cut(\.coverage.macs, models, "coverage") || cut(\.notes, 4, "notes") || cut(\.adviceLimits, 6, "advice_limits") { return true }
        }
        return false
    }
    /// Takes at most `step` rows from the end, down to `n`, and counts them.
    private mutating func cut<T>(_ k: WritableKeyPath<Self, [T]>, _ n: Int, _ name: String, step: Int = 2) -> Bool {
        let have = self[keyPath: k].count; guard have > n else { return false }
        let gone = min(step, have - n); self[keyPath: k].removeLast(gone); leftOut = (leftOut ?? [:]).merging([name: gone], uniquingKeysWith: +); return true
    }
    /// Never more rows than somebody would read, whatever the size.
    mutating func dropLong() {
        _ = cut(\.by.accountModelEffort, 14, "account_model_effort", step: .max); _ = cut(\.by.app, 8, "app", step: .max); _ = cut(\.by.project, 12, "project", step: .max); _ = cut(\.by.mac, 12, "mac", step: .max); _ = cut(\.limits, 14, "limits", step: .max)
        _ = cut(\.macs, 12, "macs", step: .max); _ = cut(\.coverage.macs, 12, "coverage", step: .max); _ = cut(\.earlierAnswers, 10, "earlier_answers", step: .max); _ = cut(\.adviceLimits, 12, "advice_limits", step: .max)
    }
}

/// Adds up one page of chats after another.
struct ReviewTally {
    /// A chat that starts in the same project within two hours of one that was stopped is taken as another try at it.
    static let again: TimeInterval = 7200
    private struct Sum { var row: ReviewSummary.Row
        mutating func add(_ r: RunFact, _ t: Int?) {
            if r.parent == nil { row.chats += 1 } else { row.subagents += 1 }
            if let t { row.tokens = (row.tokens ?? 0) + t }; if let a = r.activeSeconds { row.activeH = (row.activeH ?? 0) + a / 3600 }
            if r.stop == .limit { row.byLimit = (row.byLimit ?? 0) + 1 }
        } }
    private struct Bad { var count = 0, tokens: Int?, best: [(tokens: Int, id: String)] = []
        mutating func add(_ r: RunFact, _ t: Int?) { add("run:" + r.id, t) }
        mutating func add(_ id: String, _ t: Int?) { count += 1; if let t { tokens = (tokens ?? 0) + t }; best.append((t ?? -1, id)); if best.count > 24 { trim() } }
        mutating func trim() { best.sort { ($0.tokens, $1.id) > ($1.tokens, $0.id) }; best = Array(best.prefix(3)) }
        var waste: ReviewSummary.Waste { var b = self; b.trim(); return .init(count: count, tokens: tokens, evidence: b.best.map(\.id)) } }
    private struct Try { var id: String, from: Date, to: Date, tokens: Int?, bad: Bool }
    private(set) var chats = 0, subagents = 0, tokens: Int?, active: Double?, tools: Int?, failures: Int?, counted = 0, accountKnown = 0, stopKnown = 0
    private var limit = Bad(), error = Bad(), failed = Bad(), many = Bad(), tries: [String: [Try]] = [:]
    private var models: [String: Sum] = [:], apps: [String: Sum] = [:], projects: [String: Sum] = [:], macs: [String: Sum] = [:]
    var total: Int { chats + subagents }

    private enum Kind { case model, effort, app, project }
    private struct Name: Hashable { let kind: Kind, raw: String }
    private var names: [Name: String?] = [:]
    private(set) var looked = 0

    private mutating func clean(_ kind: Kind, _ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = Name(kind: kind, raw: raw)
        if let kept = names[key] { return kept }
        looked += 1
        let value = switch kind {
        case .model: Plain.name(raw, max: 40)
        case .effort: Plain.name(raw, max: 16)
        case .app: Plain.name(raw, max: 30)
        case .project: Plain.word(raw, max: 40)
        }
        names.updateValue(value, forKey: key)
        return value
    }

    mutating func add(_ r: RunFact) {
        let t = r.tokens?.total; if r.parent == nil { chats += 1 } else { subagents += 1 }
        if let t { tokens = (tokens ?? 0) + t; counted += 1 }; if let a = r.activeSeconds { active = (active ?? 0) + a }
        if let x = r.tools { tools = (tools ?? 0) + x.used; failures = (failures ?? 0) + x.failed; if x.failed >= 5, x.failed * 4 >= x.used { many.add(r, t) } }
        // More than one account is known to be more than one, but not which: it is never put on one of them.
        let account = r.accountProof == .mixed ? "mixed" : r.accountProof == .unknown ? nil : r.account
        if account != nil { accountKnown += 1 }; if r.stop != .unknown { stopKnown += 1 }
        if r.stop == .limit { limit.add(r, t) }; if r.stop == .error { error.add(r, t) }; if r.claim == "failed" { failed.add(r, t) }
        let model = clean(.model, r.models.max { ($0.tokens, $1.id) < ($1.tokens, $0.id) }?.id ?? r.chosenModel)
        let effort = clean(.effort, r.effort), app = clean(.app, r.app), project = clean(.project, r.project)
        func put(_ all: inout [String: Sum], _ key: [String?], _ row: ReviewSummary.Row) { let k = key.map { $0.map { "+" + $0 } ?? "-" }.joined(separator: "\u{1f}"); all[k, default: Sum(row: row)].add(r, t) }
        put(&models, [account, model, effort], .init(account: account, model: model, effort: effort)); put(&apps, [app], .init(app: app)); put(&projects, [project], .init(project: project)); put(&macs, [r.mac], .init(mac: r.mac))
        guard r.parent == nil, let project, let from = r.started else { return }
        tries[project, default: []].append(Try(id: "run:" + r.id, from: from, to: r.ended ?? r.stopAt ?? r.lastRequest ?? from, tokens: t, bad: r.stop == .error || r.claim == "failed"))
    }
    var waste: ReviewSummary.Wastes {
        var again = Bad()
        for all in tries.values {
            let all = all.sorted { $0.from < $1.from }
            for (i, x) in all.enumerated() where x.bad { if let next = all[(i + 1)...].first(where: { $0.from >= x.to }), next.from.timeIntervalSince(x.to) <= Self.again { again.add(x.id, x.tokens) } }
        }
        return .init(stoppedByLimit: limit.waste, stoppedByError: error.waste, reportedFailed: failed.waste, manyToolFailures: many.waste, triedAgain: again.waste)
    }
    var by: ReviewSummary.By {
        func rows(_ all: [String: Sum]) -> [ReviewSummary.Row] {
            all.sorted { a, b in let x = a.value.row, y = b.value.row; return (x.tokens ?? -1, x.chats, b.key) > (y.tokens ?? -1, y.chats, a.key) }.map { var r = $0.value.row; r.activeH = r.activeH.map { ($0 * 10).rounded() / 10 }; return r }
        }
        return .init(accountModelEffort: rows(models), app: rows(apps), project: rows(projects), mac: rows(macs))
    }
}

/// What the person's limits and Macs say about any advice. The rules are fixed, and each line gives the figures it rests on.
enum AdviceLimits {
    static func isWeek(_ w: String) -> Bool { let w = w.lowercased(); return w.contains("week") || w.contains("day") }
    static func lines(limits: [ReviewSummary.Limit], unread: [String], now: [AccountUsage], macs: [ReviewSummary.Mac], coverage: ReviewSummary.Coverage, at: Date) -> [String] {
        var out: [String] = []
        for l in limits where l.reached > 0 {
            // A period that was not read to its end may have reached it unseen, so it counts only when it did.
            let known = l.known
            guard l.reached * 2 > known || !isWeek(l.window) && l.reached >= 3 && l.reached * 4 >= known else { continue }
            out.append("\(l.name) used its \(l.window) allowance in full in \(l.reached) of \(known) known period\(known == 1 ? "" : "s"). Do not advise more agents on it.")
        }
        for a in now where a.limits.state == .live { for w in a.limits.value ?? [] where w.isCurrent(at: at) && w.extra != true && (w.usedPercent ?? 0) >= 99.5 {
            out.append("\(Plain.account(a)) has used \(Int(w.usedPercent!))% of its \(Say.name(w.id, max: 40)) limit now\(w.resetsAt.map { ", which resets \(Say.clock($0, now: at))" } ?? ""). Do not advise more work on it before then.") } }
        for m in macs { if let no = m.noRoomH, let all = m.measuredH, no >= 1, no * 10 >= all { out.append("\(m.title) had no room for another agent for \(no) of \(all) hours measured. Do not advise more agents on it at those times.") } }
        if let k = coverage.accountKnown, k < 0.8 { out.append("The account is not known for \(Int(((1 - k) * 100).rounded()))% of chats. Do not compare accounts by chats.") }
        if let k = coverage.stopKnown, k < 0.8 { out.append("How \(Int(((1 - k) * 100).rounded()))% of chats ended is not known. There can be more stops than are listed.") }
        func some(_ a: [String]) -> String { a.prefix(4).joined(separator: ", ") + (a.count > 4 ? " and \(a.count - 4) more" : "") }
        if !unread.isEmpty { out.append("Past limits are not known for \(some(unread)). Do not say there was room to spare.") }
        let behind = coverage.macs.filter(\.behind).map(\.title); if !behind.isEmpty { out.append("Chats are missing from \(some(behind)). Do not call the totals complete.") }
        return out
    }
}

extension Router {
    /// `shown`: the providers a person or agent here sees (Shown.swift). Their chats, tokens and limits only; the Macs stay whole.
    func review(_ args: Args, shown: Shown = .all) async throws -> Answer { try await within(38, ends: true) { [self] in try await reviewed(args, shown) } }
    private func reviewed(_ args: Args, _ shown: Shown) async throws -> Answer {
        let p = try period(args), now = Date(), cfg = await ctx.config.value, project = try args.text("project", max: 80)
        var mac: String?; if let m = try Self.macName(args, "mac") { mac = m == "me" ? cfg.macID : try await resolveMac(m) }
        let all = await hub.mergedAccounts(), accounts = shown.accounts(all), names = Dictionary(all.map { ($0.id, Plain.account($0)) }) { a, _ in a }
        let hiddenAccounts = Set(all.filter { !shown.shows($0.provider) }.map(\.id))
        var q = RunQuery(from: p.from, to: p.to, subagents: true, limit: 500); q.project = project; q.mac = mac
        var tally = ReviewTally(), cover: FactCoverage?, notes: [String] = []
        try await eachRun(q) { page in if cover == nil { cover = page.coverage }; for r in page.runs where shown.shows(r.provider) { tally.add(r) } }
        var c = await whole(cover ?? .init()); if let mac { c.macs.removeAll { $0.mac != mac } }
        func share(_ n: Int) -> Double? { tally.total == 0 ? nil : (Double(n) / Double(tally.total) * 100).rounded(.down) / 100 }      // 1 means all of them
        let end = min(p.to, now)
        let coverage = ReviewSummary.Coverage(macs: c.macs.map { m in .init(id: m.mac, title: m.title, to: m.to, complete: m.complete, behind: !m.complete || m.to.map { end.timeIntervalSince($0) > UsageCoverage.Mac.delay } ?? true) },
            accountKnown: share(tally.accountKnown), stopKnown: share(tally.stopKnown), tokensKnown: share(tally.counted), limitsSince: c.limitsSince, macStateSince: c.macStateSince)

        // Inside the period only, and priced: the same count as `MacAgentHelper usage`, so the two always agree.
        var count: UsageReport?
        do {
            var a: Args = ["range": "custom", "from": Wire.value(p.from), "to": Wire.value(p.to), "zone": .string(p.zone), "compare": false]
            if let project { a["project"] = .string(project) }; if let mac { a["mac"] = .string(mac) }
            if let only = shown.only { a["provider"] = .string(only.rawValue) } else if let list = shown.providers { a["providers"] = .array(list.map { .string($0.rawValue) }) }
            count = try await usageReport(a)
        } catch { notes.append("Tokens inside the period could not be counted now, so they are left out.") }
        let blank = count.map { $0.total.tokens.total == 0 && !$0.coverage.covers($0.from, $0.to, now: now) } ?? true, u = blank ? nil : count?.total
        let totals = ReviewSummary.Totals(chats: tally.chats, subagents: tally.subagents, activeH: tally.active.map { ($0 / 360).rounded() / 10 },
            periodTokens: u.map { .init(input: $0.tokens.newInput, cacheRead: $0.tokens.cacheRead, cacheWrite: $0.tokens.cacheWrite, output: $0.tokens.output, total: $0.tokens.total) }, requests: u?.requests,
            apiEstimateUsd: u?.cost.usd.map { ($0 * 100).rounded() / 100 }, estimatePartial: u?.cost.isFloor, chatTokens: tally.tokens, tools: tally.tools, toolFailures: tally.failures)

        if tally.total == 0, let unknown = await noProject(project) { notes.insert(unknown, at: 0) }
        // Limits belong to accounts, not to one project or Mac, so they stay whole.
        var periods: [LimitPeriod]?; do { periods = try await source.periods(from: p.from, to: p.to)?.filter { !hiddenAccounts.contains($0.account) && ($0.account != LimitLog.nobody || shown.shows(.codex)) } } catch { notes.append("Past limits could not be read now.") }
        let limits = Self.limits(periods ?? [], names), have = Set(limits.map(\.account)), unread = accounts.filter { !Accounts.isBlank($0) && !have.contains($0.id) }.map(Plain.account).sorted()
        var macs: [ReviewSummary.Mac] = [], specs: [MacSpec]?; do { specs = try await source.specs() } catch { notes.append("What each Mac was could not be read now.") }
        for m in await hub.fleet().macs where mac == nil || m.id == mac { macs.append(try await capacity(m, specs?.filter { $0.mac == m.id }.max { $0.from < $1.from }, p.from, end)) }
        var earlier: [(at: Date, row: ReviewSummary.Earlier)] = []
        for r in try await hub.reviewStore.list(limit: 50) { for f in r.findings { if let a = f.answer { earlier.append((f.answeredAt ?? r.at, .init(review: r.id, finding: f.id, claim: Say.short(f.claim, 120), answer: a))) } } }
        var by = tally.by
        if by.mac.contains(where: { $0.mac == nil }) { notes.append("Some chats have no Mac: two Macs have an equal claim to them. They are counted once.") }
        if count?.adding != nil { notes.append("Chats are still being counted, so tokens can be too low.") }
        if project != nil || mac != nil { notes.append("Limits are for whole accounts, other projects and Macs included.") }
        if earlier.isEmpty { notes.append("No finding of an earlier review on this Mac has been answered.") }
        for i in by.accountModelEffort.indices { if let a = by.accountModelEffort[i].account, a != "mixed" { by.accountModelEffort[i].account = names[a] ?? Plain.name(a, max: 40) ?? "An account no longer listed" } }
        var s = ReviewSummary(range: .init(name: p.name, from: p.from, to: p.to, zone: p.zone, project: project, mac: mac), coverage: coverage, totals: totals, limits: limits, waste: tally.waste, by: by, macs: macs,
            adviceLimits: AdviceLimits.lines(limits: limits, unread: unread, now: accounts, macs: macs, coverage: coverage, at: now), earlierAnswers: earlier.sorted { $0.at > $1.at }.map(\.row), leftOut: nil, notes: notes)
        s.dropLong()
        let partial = coverage.macs.contains(where: \.behind) || blank || periods == nil || [coverage.accountKnown, coverage.stopKnown, coverage.tokensKnown].contains { ($0 ?? 1) < 1 }
        while true {
            let a = Answer(req: "", outcome: partial ? .partial : .complete, text: Say.review(s, now: now), raw: ReviewSummary.bytes(s), next: ["MacAgentHelper runs --all-macs --json"])
            // Room for the request ID, which goes in afterwards.
            if try a.written().count + 130 <= ReviewSummary.most || !s.shorten() { return a }
        }
    }
    static func limits(_ all: [LimitPeriod], _ names: [String: String]) -> [ReviewSummary.Limit] {
        Dictionary(grouping: all) { $0.account + "\u{1f}" + $0.window }.values.map { g in
            let g = g.sorted { $0.from < $1.from }, full = g.filter { ($0.most ?? 0) >= 100 || $0.first100 != nil }, reached = Set(full.map(\.id)), hours = g.compactMap(\.hoursFull)
            return ReviewSummary.Limit(account: g[0].account, name: names[g[0].account] ?? (g[0].account == LimitLog.nobody ? "Codex, account not known" : "An account no longer listed"), window: Say.name(g[0].window, max: 30), periods: g.count, whole: g.filter(\.complete).count, known: g.filter { $0.complete || reached.contains($0.id) }.count, reached: full.count,
                hoursFull: hours.isEmpty ? nil : (hours.reduce(0, +) * 10).rounded() / 10, unusedPct: g.filter(\.complete).compactMap { p in (p.last ?? p.most).map { Int(max(0, 100 - $0).rounded()) } }.suffix(8), evidence: (full.isEmpty ? g : full).suffix(3).map { "limit:" + $0.id })
        }.sorted { ($0.reached, $0.periods, $1.account, $1.window) > ($1.reached, $1.periods, $0.account, $0.window) }
    }
    /// What the Mac was, and how full it was in this time, from the readings this Mac keeps.
    func capacity(_ m: MacSnapshot, _ spec: MacSpec?, _ from: Date, _ to: Date) async throws -> ReviewSummary.Mac {
        var out = ReviewSummary.Mac(id: m.id, title: Plain.name(m.title, max: 40) ?? m.id, chip: Plain.name(spec?.chip, max: 40), cores: spec?.cores ?? m.host?.cores, memoryGb: spec?.memoryBytes.map { Int((Double($0) / 1_073_741_824).rounded()) }, os: Plain.name(spec?.os ?? (m.osVersion.isEmpty ? nil : m.osVersion), max: 30))
        out.agentsMost = try await ctx.db.run("SELECT MAX(value) AS n FROM sample WHERE series=? AND at BETWEEN ? AND ?", [.text("agents/\(m.id)"), .real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)]).first?["n"]?.double.map { Int($0) }
        let room = try await ctx.db.points("room/\(m.id)", from: from, to: to); var no = 0.0, seen = 0.0
        // A reading counts until the next one, for six minutes at most, so a gap is never taken for room or for none.
        for (i, x) in room.enumerated() { guard let v = x.value else { continue }; let held = min(360, max(0, (i + 1 < room.count ? room[i + 1].at : to).timeIntervalSince(x.at))); seen += held; if v >= 2 { no += held } }
        if seen > 0 { out.noRoomH = (no / 360).rounded() / 10; out.measuredH = (seen / 360).rounded() / 10 }
        return out
    }
}
extension Say {
    static func review(_ s: ReviewSummary, now: Date) -> String {
        let t = s.totals; func k(_ n: Int?) -> String { n.map { UsageWords.tokens($0) + " tokens" } ?? "tokens not known" }
        var lines = ["\(clock(s.range.from, now: now)) to \(clock(s.range.to, now: now))\(s.range.project.map { ", project \(quote($0, max: 40))" } ?? ""), \(s.range.mac.map { "only \($0)" } ?? "all Macs"): \(n(t.chats, "chat")), \(n(t.subagents, "sub-agent")), \(k(t.periodTokens?.total))\(t.apiEstimateUsd.map { ", API estimate \(t.estimatePartial == true ? "at least " : "")\(UsageWords.money($0))" } ?? "")."]
        let behind = s.coverage.macs.filter(\.behind); if !behind.isEmpty { lines.append("Not complete: " + behind.map { "\($0.title) " + ($0.to.map { "to \(clock($0, now: now))" } ?? "sent nothing") }.joined(separator: ", ") + ".") }
        lines += s.adviceLimits
        let w = s.waste, bad = [(w.stoppedByLimit, "stopped by a limit"), (w.stoppedByError, "stopped by an error"), (w.reportedFailed, "reported failed"), (w.manyToolFailures, "with many failed tools"), (w.triedAgain, "followed by another try")].filter { $0.0.count > 0 }
        if !bad.isEmpty { lines.append("Chats " + bad.map { "\($0.1): \($0.0.count)" }.joined(separator: "; ") + ".") }
        lines += s.by.accountModelEffort.prefix(4).map { "\($0.account.map { quote($0, max: 40) } ?? "Account not known"), \($0.model ?? "model not known")\($0.effort.map { " " + $0 } ?? ""): \(k($0.tokens)) in \(n($0.chats + $0.subagents, "chat"))." }
        lines += s.notes
        return fit(lines, tokens: 400, more: "Use --json.")
    }
}
