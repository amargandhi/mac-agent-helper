import Foundation
import HelperCore

/// `MacAgentHelper usage`, and what the panel and main window draw: tokens, the API estimate and who used them.
extension Router {
    private func counter() throws -> UsageCounting {
        guard let u = s.history as? UsageCounting else { throw Failure(.failed, "Tokens are not counted on this Mac.") }; return u
    }
    func usage(_ args: Args, includeShares: Bool = false) async throws -> Answer {
        var r = try await usageReport(args)
        let now = Date()
        let partial = r.adding != nil || r.total.cost.isFloor || !r.coverage.covers(r.from, r.to, now: now) || r.coverage.macs.contains { $0.state != .live }
        var facts: [Fact] = []
        let q = r.query
        if includeShares, q.mac == nil, q.project == nil, q.app == nil, q.model == nil, q.chat == nil, r.to >= now.addingTimeInterval(-7 * 86400) {
            let f = await hub.fleet()
            var latest = Date.distantPast
            for a in await withPaces(f.accounts, agents: f.macs) where (q.account == nil || q.account == a.id) && (q.selectedProviders?.contains(a.provider) ?? true) {
                for p in a.paces ?? [] {
                    guard let s = p.share?.evidence(from: r.from, to: r.to), let end = s.readAt else { continue }
                    if end > latest {
                        latest = end
                        r.otherLimit = .init(account: a.id, window: p.windowID)
                    }
                    facts.append(Fact(what: "limit_share", id: a.id, state: .live, ageSeconds: Say.secs(end), src: "estimate",
                                      values: ["window": .string(p.windowID), "share": Wire.value(s), "included_in_tokens": false]))
                }
            }
        }
        if !facts.isEmpty { r.excludesOther = true }
        let unknown = r.total.tokens.total == 0 ? await noProject(try args.text("project")) : nil
        let text = (unknown.map { $0 + "\n" } ?? "") + Say.usage(r, me: hub.macID, now: now)
        return Answer(req: "", outcome: partial ? .partial : .complete, text: text, facts: facts, raw: Wire.bytes(r))
    }
    func usageReport(_ args: Args) async throws -> UsageReport {
        let u = try counter(), now = Date(), c = await ctx.config.value, accounts = await hub.mergedAccounts(), titles = Dictionary(c.peers.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let query = try await usageQuery(args, accounts, c, now), q = query, list = await catalogue.value, prices = CataloguePrices(list)
        var r = try await within(9, ends: true) { try await u.usage(query, prices: prices, macs: titles, now: now) }
        r.query.aliases = nil
        // While the part for chats is off nothing new is counted, so what is there is only the last that is known.
        if await chatsAreOff(), let i = r.coverage.macs.firstIndex(where: { $0.id == c.macID }), r.coverage.macs[i].state == .live { r.coverage.macs[i].state = .lastKnown }
        r.unpricedModels = Set(r.unpricedModels.map { Catalogue.usageModel($0, exact: prices.exactModels).id }).sorted()
        // Names are added here, where they are known; the counter keeps only ids.
        for i in r.rows.indices where !r.rows[i].id.isEmpty {
            let id = r.rows[i].id
            switch q.by {
            case .account: r.rows[i].title = accounts.first { $0.id == id }?.displayName ?? "An account no longer listed"
            case .mac: r.rows[i].title = id == c.macID ? c.macTitle : titles[id] ?? "A Mac no longer listed"
            case .model: if let t = list.title(model: id), t != id { r.rows[i].title = t; r.rows[i].detail = id }
            default: break
            }
        }
        // Someone is looking, so read what was written since the last count. The next look has it.
        if let me = r.coverage.macs.first(where: { $0.id == c.macID }), me.to.map({ now.timeIntervalSince($0) > 60 }) ?? true { Task(executorPreference: Lanes.work) { await u.countUsage(deadline: 20) } }
        return r
    }
    /// What was asked, with names turned into ids.
    func usageQuery(_ args: Args, _ accounts: [AccountUsage], _ c: Config, _ now: Date) async throws -> UsageQuery {
        var q = UsageQuery(.days30)
        if let t = try args.text("range") { guard let r = UsageRange(rawValue: t) else { throw Failure(.usage, "\(Say.quote(t, max: 20)) is not a range.", fix: "MacAgentHelper usage --help") }; q.range = r }
        if let t = try args.text("by") { guard let g = UsageGroup(rawValue: t) else { throw Failure(.usage, "Usage cannot be listed by \(Say.quote(t, max: 20)).", fix: "MacAgentHelper usage --help") }; q.by = g }
        if let t = try args.text("provider") { guard let p = Provider(rawValue: t) else { throw Failure(.usage, "provider must be claude, codex or antigravity.") }; q.provider = p }
        if let value = args["providers"], value != .null {
            guard case .array(let list) = value else { throw Failure(.usage, "Enter providers as a list.") }
            q.providers = try list.map {
                guard let name = $0.string, let p = Provider(rawValue: name) else { throw Failure(.usage, "Each provider must be claude, codex or antigravity.") }
                return p
            }
            try q.normaliseProviders()
        }
        func word(_ k: String) throws -> String? { try args.text(k).map { $0 == "unknown" ? "" : $0 } }
        q.from = try args.date("from"); q.to = try args.date("to"); q.zone = try args.text("zone", max: 60); q.compare = try args.flag("compare") ?? true; q.lines = try args.flag("lines") == true ? true : nil
        q.model = try word("model"); q.project = try word("project"); q.chat = try word("chat"); q.app = try word("app")
        if let m = try word("mac"), m != "all" { q.mac = m.isEmpty ? "" : m == "me" ? c.macID : try await resolveMac(m) }
        if let a = try word("account") { q.account = a.isEmpty ? "" : try Self.account(a, in: accounts).id }
        if q.range == .reset { (q.from, q.to) = try Self.window(of: accounts.first { $0.id == q.account }, try args.text("window") ?? "week", now) }
        q.aliases = Accounts.aliases(accounts); return q
    }
    static func account(_ s: String, in all: [AccountUsage]) throws -> AccountUsage {
        let low = s.lowercased()
        if let a = all.first(where: { $0.id == s }) { return a }
        var near = all.filter { $0.displayName.lowercased() == low || $0.email?.lowercased() == low || Plain.account($0).lowercased() == low }      // also as runs, review and export write it
        if near.isEmpty { near = all.filter { $0.displayName.lowercased().contains(low) || $0.email?.lowercased().contains(low) == true } }
        if near.count == 1 { return near[0] }
        throw near.isEmpty ? Failure(.notFound, "No account matches \(Say.quote(s, max: 40)).", fix: "MacAgentHelper show usage") : Failure(.ambiguous, "More than one account matches \(Say.quote(s, max: 40)).", fix: "Use the full name from MacAgentHelper show usage.")
    }
    /// The current limit window: from its last reset to its next one.
    static func window(of a: AccountUsage?, _ name: String, _ now: Date) throws -> (Date, Date) {
        guard let a else { throw Failure(.usage, "Since reset needs one account.", fix: "Add --account NAME.") }
        guard let w = a.limits.value?.first(where: { $0.id == name }), let end = w.resetsAt, let length = w.durationSeconds, length > 0 else { throw Failure(.notFound, "The reset time of that account is not known, so this period cannot be worked out.", fix: "Use another range, such as --range 7d.") }
        // Read before the last reset: windows follow one another only when the account is in use, so the new start is not known.
        guard end > now else { throw Failure(.stale, "Waiting for the next reading. That limit was last read before it reset, so this period cannot be worked out.", fix: "MacAgentHelper show usage", retry: "safe") }
        return (end.addingTimeInterval(-length), end)
    }
    /// The start hook may say which account its session uses. Kept behind the answer, so the hook never waits for it.
    func noteSession(_ args: Args, _ who: Who) {
        guard who.viaPeer == nil, let u = s.history as? UsageCounting, let id = args["session"]?.string, id.utf8.count <= 128, Text.safe(id) == id,
              let account = args["session_account"]?.string, account.hasPrefix("claude/"), account.utf8.count == 17, account.utf8.dropFirst(7).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return }
        let entry = args["session_entry"]?.string.map { Text.safe($0, max: 40) }, now = Date()
        Task(executorPreference: Lanes.work) { try? await u.noteSession(id, account: account, entry: entry, at: now) }
    }
    static let runsOnAPage = 500
    /// The totals are for the whole period. When there are more runs than fit in one answer it says so, and how to go on.
    func runs(_ h: HistoryService, days: Double, after: String?, titles wanted: Bool = true, may: Bool = true) async throws -> Answer {
        let titles = wanted && may
        let from = Date().addingTimeInterval(-days * 86400), span = days == days.rounded() ? Say.n(Int(days), "day") : "\(days) days"
        var p: RunPage = if let h = h as? RunPaging { try await within(9, ends: true) { try await h.runPage(from: from, after: after, limit: Self.runsOnAPage) } }
            else { try await within(6, ends: true) { let r = try await h.runs(from: from, limit: Self.runsOnAPage); return RunPage(runs: r, total: r.count, inputTokens: 0, outputTokens: r.reduce(0) { $0 + $1.outputTokens }, next: nil) } }
        let unread = await !pastRead()
        guard p.total > 0 else { return Answer(req: "", outcome: unread ? .partial : .complete, text: "No runs recorded in that time." + (unread ? "\n" + Say.stillReading : ""), data: .array([])) }
        if !titles { for i in p.runs.indices { p.runs[i].title = ""; p.runs[i].path = ""; p.runs[i].claim = p.runs[i].claim.map { String($0.prefix { $0 != " " }) } } }
        let more = p.next.map { "MacAgentHelper runs --days \(days == days.rounded() ? String(Int(days)) : String(days))\(titles ? "" : " --no-titles") --after \($0)" }, cut = p.next != nil || after != nil
        var lines = ["\(Say.n(p.total, "run")) in the last \(span): \(UsageWords.tokens(p.inputTokens)) input tokens, \(UsageWords.tokens(p.outputTokens)) output tokens."]
        if let c = p.copied, c > 0 { lines.append("Another \(UsageWords.tokens(c)) output tokens ran on other Macs, in chats copied here.") }
        if wanted, !may { lines.append(Who.noTitles) }
        if unread { lines.append(Say.stillReading) }
        if cut { lines.append(p.next == nil ? "This is the last page, with \(Say.n(p.runs.count, "run"))." : "This page has \(p.runs.count) of them, newest first. It is not the whole list.") }
        lines += p.runs.prefix(12).map { r in "\(r.startedAt.map { Say.clock($0) } ?? "time unknown") \(Say.tool(r.tool))\(titles ? " " + Say.quote(r.title, max: 50) : ""), \(r.counted == false ? "tokens not known" : "\(r.outputTokens) output tokens")" + (r.verdict.map { ", verdict \(Say.name($0))" } ?? "") + "." }
        if p.runs.count > 12 { lines.append("+\(p.runs.count - 12) more on this page. Use --json.") }
        let values: [String: JSONValue] = ["total": .number(Double(p.total)), "on_this_page": .number(Double(p.runs.count)), "tokens_in": .number(Double(p.inputTokens)), "tokens_out": .number(Double(p.outputTokens)), "cut_off": .bool(p.next != nil), "after": p.next.map(JSONValue.string) ?? .null]
        return Answer(req: "", outcome: p.next == nil && !unread ? .complete : .partial, text: Say.fit(lines, tokens: 400, more: "Use --json."), facts: [Fact(what: "runs", id: "period", state: .live, ageSeconds: 0, src: "history", values: values)], raw: Wire.bytes(p.runs), next: more.map { [$0] } ?? [])
    }
    /// For the owner's other Macs: keys, numbers, project and model names. No titles and no chat text.
    func usagePage(_ args: Args, _ who: Who) async throws -> Answer {
        let began = ContinuousClock.now, u = try counter(), after = Int(max(0, min(9e15, try args.num("after") ?? 0))), book = try args.text("book", max: 60), n = Int(max(1, min(5000, try args.num("limit") ?? 2000)))
        let totals = try args.num("totals").map { Int(max(0, min(9e15, $0))) }
        let moved = try args.num("moved", accepting: { $0 >= 0 && Int(exactly: $0) != nil }).map { Int($0) }
        var p = try await within(9) { try await u.usagePage(after: after, book: book, limit: n, moved: moved, totals: totals) }
        // Coverage can be saved before reassignment finishes. Confirm only a final
        // page whose cursors still cover every change. Older peers omit this field.
        p.coverage.accountsComplete = try? await ctx.db.reading { [page = p] db in
            try LimitShares.confirmed(page, db)
        }
        // The round of every five minutes asks three things. They come with the first page, so it is one command and not three. One that fails here is left out and asked for by itself.
        // The other Mac waits 30 seconds. On a Mac this busy the counts go alone, so that they arrive, and the rest is asked for after them.
        var also: [(String, Data)] = []; func hasTime() -> Bool { ContinuousClock.now - began < .seconds(6) }
        if hasTime(), let a = args["also"], case .object(let q)? = a["runs"], let r = try? await runPage(q), let d = r.data { also.append(("runs", Wire.bytes(d))) }
        if hasTime(), let a = args["also"], case .object(let q)? = a["organise"], q["nudge"] == nil, let r = try? await organisePage(q, who), let d = r.data { also.append(("organise", Wire.bytes(d))) }
        return Answer(req: "", text: "Token counts of this Mac.", raw: Self.joined(Wire.bytes(p), also))
    }
    /// More fields at the end of a JSON object, as they are.
    static func joined(_ object: Data, _ more: [(String, Data)]) -> Data {
        guard !more.isEmpty, object.last == 125, object.count > 2 else { return object }
        var out = object.dropLast(); for (k, d) in more { out += Data(",\"\(k)\":".utf8) + d }; out.append(125); return Data(out)
    }
}

extension Say {
    static func usage(_ r: UsageReport, me: String, now: Date) -> String {
        let zone = TimeZone(identifier: r.zone) ?? .current
        func at(_ d: Date, _ f: String) -> String { let x = fmt(f); x.timeZone = zone; return x.string(from: d) }
        func when(_ d: Date) -> String { at(d, at(d, "yyyyMMdd") == at(now, "yyyyMMdd") ? "HH:mm" : "d MMM HH:mm") }
        func cost(_ c: UsageCost) -> String { let w = c.words; return w.first?.isLetter == true ? w.prefix(1).lowercased() + w.dropFirst() : w }
        let t = r.total.tokens, c = r.total.cost
        let unlisted = Set(r.unpricedModels.map { $0.lowercased() }.filter { Catalogue.unlisted[$0] != nil })
        let listed = r.unpricedModels.filter { !unlisted.contains($0.lowercased()) }
        let onlyUnlisted = !unlisted.isEmpty && listed.isEmpty
        // Nothing read yet is not nothing used.
        let blank = t.total == 0 && !r.coverage.covers(r.from, r.to, now: now)
        let estimate = onlyUnlisted && c.priced == 0 ? "" : ", API estimate \(cost(c))"
        var lines = [blank ? "Tokens and cost are unknown for \(at(r.from, "d MMM HH:mm")) to \(when(r.to))." : "\(r.query.range == .custom ? "" : r.query.range.title + ", ")\(at(r.from, "d MMM HH:mm")) to \(when(r.to)): \(UsageWords.tokens(t.total)) tokens" + (t.total > 0 ? "\(estimate). \(n(r.total.requests, "request"))\(r.total.chats.map { " in \(n($0, "chat"))" } ?? "")." : ".")]
        if t.total > 0 {
            lines.append(UsageWords.note)        // beside the amount, so it is never what gets cut off
            lines.append("New input \(UsageWords.tokens(t.newInput)), cache read \(UsageWords.tokens(t.cacheRead)), cache write \(UsageWords.tokens(t.cacheWrite)), output \(UsageWords.tokens(t.output))\(t.thinking > 0 ? " (thinking \(UsageWords.tokens(t.thinking)) of it)" : "").")
            if let x = r.change, let p = r.previous { lines.append(abs(x) < 0.005 ? "About the same as the period before." : "\(UsageWords.percent(x)) \(x > 0 ? "more" : "fewer") tokens than \(at(p.from, "d MMM HH:mm")) to \(at(p.to, "d MMM HH:mm")).") }
        }
        if r.excludesOther == true { lines.append("These token totals exclude use elsewhere suggested by the account limits.") }
        if let t = r.t3 {
            if let a = t.from, let b = t.to {
                let start = at(a, "d MMM yyyy"), end = at(b, "d MMM yyyy")
                lines.append("Included from T3 Code for \(start == end ? start : start + " to " + end) · \(UsageWords.tokens(t.tokens)) tokens.")
            }
            if t.skipped > 0 { lines.append("The last T3 Code scan left out \(n(t.skipped, "record")) without a request ID.") }
            if t.failed { lines.append("The helper skipped an unreadable T3 Code usage file.") }
        }
        if let o = r.outside, o.isVisible {
            lines.append("Claude Code use outside chat files: \(UsageWords.tokens(o.figures.tokens.total)) tokens, API estimate \(cost(o.figures.cost)).")
            var notes = ["\(n(o.chats, "Claude Code chat")) compared"]
            if o.searches > 0 { notes.append(o.searches == 1 ? "\(o.searches) web search in these chats" : "\(o.searches) web searches in these chats") }
            if o.edge > 0 { notes.append(o.edge == 1 ? "\(o.edge) chat began before this period, so it is not known how much of its extra work belongs in this period." : "\(o.edge) chats began before this period, so it is not known how much of their extra work belongs in this period.") }
            if o.unread > 0 { notes.append(o.unread == 1 ? "\(o.unread) chat is left out for now because its files are still being read." : "\(o.unread) chats are left out for now because their files are still being read.") }
            notes.append(r.outsideIncluded == true ? "Already included in the total" : "Shown separately from the total")
            lines.append(notes.joined(separator: " · "))
        }
        if let a = r.adding { lines.append("This is partial: \(n(a, "hour")) with new requests \(a == 1 ? "is" : "are") still being added up. Ask again in a minute.") }
        if let o = r.older { lines.append("Another \(UsageWords.tokens(o)) output tokens were counted by an older version and are not in these figures.") }
        let shown = r.query.by == .model ? Set(r.rows.prefix(20).map { $0.id.lowercased() }) : []
        let names = unlisted.subtracting(shown).compactMap { Catalogue.unlisted[$0] }.sorted()
        if !names.isEmpty { lines.append("No public price: " + names.joined(separator: ", ") + ". Their tokens are counted without a cost.") }
        if c.unpriced > 0 && !onlyUnlisted {
            let own = r.unpricedUse?.filter { unlisted.contains($0.model.lowercased()) }.reduce(0) { $0 + $1.tokens } ?? 0
            let count = c.unpriced - own
            lines.append("\(count == 1 ? "1 token has" : "\(UsageWords.tokens(count)) tokens have") no price yet\(listed.isEmpty ? "" : ": " + listed.prefix(4).map { Text.safe($0, max: 40) }.joined(separator: ", ")).")
        }
        if c.fast > 0 { lines.append("\(UsageWords.tokens(c.fast)) tokens were asked for at a faster, dearer speed. Whether it ran is not recorded, so the normal price is used.") }
        lines += reading(r.coverage, me: me, when: when)
        lines += r.rows.prefix(20).map { row in "\(row.id.isEmpty ? row.title : r.query.by == .provider || r.query.by == .day || r.query.by == .hour ? row.title : quote(row.title, max: 60)): \(UsageWords.tokens(row.figures.tokens.total)) tokens, \(r.query.by == .model && row.figures.cost.priced == 0 && Catalogue.unlisted[row.id.lowercased()] != nil ? "no public price" : cost(row.figures.cost)), \(UsageWords.percent(row.share))." }
        if r.query.by == .account, r.rows.contains(where: \.id.isEmpty) { lines.append("The account is not known for older chats, and for Claude desktop app chats that have not said which one they use: the app has its own sign-in, so its limits cannot be asked for here.") }
        if r.rows.count + r.rowsLeftOut > 20 { lines.append("+\(r.rows.count + r.rowsLeftOut - 20) more rows. Use --json.") }
        return fit(lines, tokens: 700, more: "Use --json.")
    }
    /// What is not counted yet, Mac by Mac. Without this a list that is short or empty looks like all there is.
    static func reading(_ c: UsageCoverage, me: String, when: (Date) -> String = { clock($0) }) -> [String] {
        var lines: [String] = []
        for m in c.macs {
            let name = Text.safe(m.title, max: 30)
            if m.state == .unknown || (m.to == nil && !m.complete) { lines.append(m.id == me ? "Chats on this Mac are not counted yet." : "\(name) has sent no figures yet, so its use is missing."); continue }
            if !m.complete { lines.append(m.from.map { "Still reading older chats on \(name): covered from \(when($0)) to \(m.to.map(when) ?? "now"), \(n(m.filesLeft, "file")) left." } ?? "Still reading chats on \(name).") }
            else if m.filesLeft > 0, m.state == .live, let d = m.to { lines.append("Reading new chat lines on \(name): covered to \(when(d)), \(n(m.filesLeft, "file")) left.") }
            if m.state == .lastKnown, let d = m.to { lines.append("\(name) as of \(when(d)).") }
            if let f = m.failed, f > 0 { lines.append("Some chats on \(name) could not be counted. Check that they can be opened, and look again.") }
            else if m.notRead > 0 { lines.append("\(n(m.notRead, "chat file")) on \(name) could not be read.") }
        }
        return lines
    }
}
