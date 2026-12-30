import Foundation
import HelperCore

/// `run-facts` and `run-summary`: what agents did, on every Mac this one knows, joined with the account, model, app, limits and Mac.
extension Router {
    func facting() throws -> RunFacting {
        guard let h = s.history as? RunFacting else { throw Failure(.failed, "Runs are not joined on this Mac.") }; return h
    }
    /// The fields of a RunQuery, as they are. `days` may stand for `from`, and an account or a Mac may be named as the person names it.
    func runQuery(_ args: Args) async throws -> (RunQuery, RunFactAsk) {
        try await runQuery(args, accounts: hub.mergedAccounts())
    }
    /// Export labels and aliases must come from the same account list.
    func runQuery(_ args: Args, accounts: [AccountUsage]) async throws -> (RunQuery, RunFactAsk) {
        let now = Date(), c = await ctx.config.value, to = try args.date("to") ?? now
        var q = RunQuery(from: try args.date("from") ?? to.addingTimeInterval(-86400 * min(36_500, max(0.01, try args.num("days") ?? 30))), to: to, subagents: try args.flag("subagents") ?? false, limit: Int(min(1000, max(1, try args.num("limit") ?? 200))))
        guard q.from < q.to else { throw Failure(.usage, "The end must be after the start.") }
        q.model = try args.text("model"); q.app = try args.text("app"); q.project = try args.text("project"); q.parent = try args.text("parent"); q.startedBy = try args.text("started_by"); q.after = try args.text("after"); q.runs = try args.list("runs")
        q.branch = try args.flag("branch")
        if let p = try args.text("provider") { guard Provider(rawValue: p) != nil else { throw Failure(.usage, "provider must be claude, codex or antigravity.") }; q.provider = p }
        if let t = try args.text("stop") { guard ["finished", "limit", "error", "interrupted", "open", "unknown"].contains(t) else { throw Failure(.usage, "stop must be finished, limit, error, interrupted, open or unknown.") }; q.stop = t }
        if let m = try args.text("mac"), m != "all" { q.mac = m == "unknown" ? "" : m == "me" ? c.macID : try await resolveMac(m) }
        if let a = try args.text("account") { q.account = a == "unknown" ? "" : try Self.account(a, in: accounts).id }
        return (q, RunFactAsk(aliases: Accounts.aliases(accounts), prices: CataloguePrices(await catalogue.value), macs: Dictionary(c.peers.map { ($0.id, Plain.mac($0.title, $0.id)) }, uniquingKeysWith: { a, _ in a }), zone: try args.text("zone", max: 60)))
    }
    func runFacts(_ args: Args, _ who: Who, _ peer: PeerInfo) async throws -> Answer {
        let h = try facting(), asked = try await runQuery(args), q = asked.0; var ask = asked.1
        // No other Mac knows more of this Mac's own chats.
        let mine = hub.macID + "/"; if who.viaPeer == nil, q.after == nil, q.mac != hub.macID, q.runs.map({ !$0.allSatisfy { $0.hasPrefix(mine) } }) ?? true { await hearOthers(waits: !peer.isApp) }
        // Titles are often the first words of a prompt. They leave this Mac only for the app of its owner on another one, which `handled` has checked.
        ask.titles = try args.flag("titles") == true && who.mayReadTitles; let with = ask
        var p = try await within(9, ends: true) { try await h.runFacts(q, with) }; clean(&p.coverage)
        if try args.text("only") == "titles" { p.runs = []; p.next = nil }      // whoever asks has the runs already
        let total = p.total ?? p.runs.count, missing = p.coverage.macs.filter { $0.to == nil }
        var lines = [total == 0 ? "No runs recorded in that time." : "\(Say.n(total, "run")), \(p.runs.count == total ? "all of them here" : "\(p.runs.count) on this page")."]
        lines += missing.map { "\(Say.quote($0.title, max: 30)) has not sent its runs, so what is known of them is incomplete." }
        return Answer(req: "", outcome: p.next != nil || p.coverage.macs.contains { !$0.complete } ? .partial : .complete, text: Say.fit(lines, tokens: 200, more: "Use --json."), raw: Wire.bytes(p))
    }
    /// What another Mac says of its runs, with its titles made safe again here. They go to whoever asked, and nowhere else.
    static func cleaned(_ a: Answer, titles: Bool) -> Answer {
        guard let d = a.data, var p = try? Wire.decode(RunFactPage.self, from: d), p.titles != nil else { return a }
        var a = a; p.titles = titles ? p.titles?.filter { $0.key.count <= 160 && Text.safe($0.key, max: 160) == $0.key && !SecretText.found(in: $0.value) }.mapValues { Text.safe($0, max: 160) } : nil; a.data = Wire.value(p); return a
    }
    private func clean(_ c: inout FactCoverage) { for i in c.macs.indices { c.macs[i].title = Plain.mac(c.macs[i].title, c.macs[i].mac) } }
    /// The one place here where an account has the name its owner gave it, an email too, as in `show usage`. Reviews, exports and `run-facts` have none.
    func runSummary(_ args: Args) async throws -> Answer {
        let h = try facting(), (q, ask) = try await runQuery(args), accounts = await hub.mergedAccounts(), c = await ctx.config.value
        var r = try await within(9, ends: true) { try await h.runFactSummary(q, ask) }; clean(&r.coverage)
        for i in r.accounts.indices where !r.accounts[i].id.isEmpty { r.accounts[i].title = accounts.first { $0.id == r.accounts[i].id }.map { Text.safe($0.displayName, max: 80) } }
        for i in r.macs.indices where !r.macs[i].id.isEmpty { r.macs[i].title = r.macs[i].id == c.macID ? Plain.mac(c.macTitle, c.macID) : ask.macs[r.macs[i].id] }
        let t = "\(Say.n(r.total.chats, "chat")) and \(Say.n(r.total.subagents, "sub-agent"))" + (r.total.tokens.map { ", \(UsageWords.tokens($0.total)) tokens" } ?? "") + "." + (r.notCounted > 0 ? " Tokens are not known for \(r.notCounted) of them." : "")
        return Answer(req: "", outcome: r.coverage.macs.contains { !$0.complete } ? .partial : .complete, text: t, raw: Wire.bytes(r))
    }
    /// One chat over its own time. `id` is as in `run-facts`: MAC/RUN, or the run alone.
    func runLine(_ args: Args) async throws -> Answer {
        guard let h = s.history as? RunLining else { throw Failure(.failed, "Runs are not joined on this Mac.") }
        let id = try args.need("id", max: 200)
        let l = try await within(9, ends: true) { try await h.runLine(id) }, t = l.points.last
        return Answer(req: "", text: t.map { "\(UsageWords.tokens($0.tokens)) tokens, \(UsageWords.tokens($0.subagents)) by sub-agents, in \(Say.n(l.work.count, "spell")) of work." } ?? "Nothing was counted for that chat.", raw: Wire.bytes(l))
    }
    /// The first thing asked in a chat and the last thing answered. Words stay on the Mac that has the chat, by the same rule as titles.
    func runWords(_ args: Args, _ who: Who) async throws -> Answer {
        guard who.viaPeer == nil, who.mayReadTitles else { throw Failure(.usage, Who.noTitles) }
        guard let h = s.history as? RunWording else { throw Failure(.failed, "Chats are not read on this Mac.") }
        let id = try args.need("id", max: 200), w = try await within(9, ends: true) { try await h.runWords(id.firstIndex(of: "/").map { String(id[id.index(after: $0)...]) } ?? id) }
        let t = [w.first.map { "Asked: \($0)" }, w.last.map { "Answered: \($0)" }].compactMap(\.self).joined(separator: "\n")
        return Answer(req: "", text: t.isEmpty ? "This Mac has no words of that chat." : t, raw: Wire.bytes(w))
    }
    /// For the owner's other Macs: ids, names and numbers of this Mac's own runs. The chats that ended a moment ago are in it. `looks`: somebody there looks, so those at work too, as they stand now.
    func runPage(_ args: Args) async throws -> Answer {
        let h = try facting(), after = Int(max(0, min(9e15, try args.num("after") ?? 0))), book = try args.text("book", max: 60), n = Int(max(1, min(1000, try args.num("limit") ?? 500)))
        // After three bad starts the chats are left alone, whoever asks.
        let all = try args.flag("looks") == true; if await !chatsAreOff() { _ = try? await within(2) { await h.joinForOthers(all: all) } }
        let p = try await within(9, ends: true) { try await h.runNotes(after: after, book: book, limit: n) }
        return Answer(req: "", text: "Runs of this Mac.", raw: Wire.bytes(p))
    }
}

/// The other Macs tell of their runs every five minutes, which is enough when nobody looks. While somebody does, those with agents are asked for what is new.
extension Router {
    /// `waits`: the answer has what they say, for somebody who asks only once. A window never waits: it asks again, and its next picture has it.
    func hearOthers(waits: Bool) async {
        guard let f = s.history as? any RunFacting else { return }
        let looks = RunLooks.of(hub), macs = await hub.peers
        guard macs.fresh(240) else { return }
        for m in macs.value ?? [] where m.state == .live {
            // The round may have brought all of it a moment ago. One that has not told all of it yet since this helper began is left to the round.
            guard let heard = await f.runsHeard(of: m.id), heard >= RunLooks.every else { continue }
            looks.ask(m.id, isBusy: !m.agents.isEmpty, .now) { [self] in Task { try? await hear(m.id, f); looks.isOver(m.id) } }
        }
        guard waits, case let (work, left) = looks.work(.now), !work.isEmpty else { return }
        _ = try? await within(left) { for t in work { await t.value } }
    }
    private func hear(_ peer: String, _ f: any RunFacting) async throws {
        for _ in 0..<4 {
            // The first pages of a Mac, and those of one that begins anew, are many. They come with the round.
            let (book, cursor) = try await f.runNotesCursor(of: peer); guard let book else { return }
            let a = try await s.sync.call(peer: peer, verb: "run-page", args: ["after": .number(Double(cursor)), "limit": 500, "book": .string(book), "looks": true], caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: 10)
            guard a.error == nil, let d = a.data else { return }
            let p = try Wire.decoder().decode(RunNotePage.self, from: Wire.encoder().encode(d)); guard p.book == book, p.next > cursor || !p.more else { return }
            try await f.addRunNotes(p, from: peer, now: Date()); guard p.more else { return }
        }
    }
}
/// When each other Mac was last asked for its runs because somebody here looks at them.
final class RunLooks: @unchecked Sendable {
    /// In seconds: how often a Mac is asked, and how long answers wait for it.
    static let every = 50.0, patience = 1.5
    private static let lock = NSLock(); private nonisolated(unsafe) static let all = NSMapTable<AnyObject, RunLooks>.weakToStrongObjects()
    /// One for each helper, for as long as it runs.
    static func of(_ hub: Hub) -> RunLooks { lock.withLock { if let l = all.object(forKey: hub) { return l }; let l = RunLooks(); all.setObject(l, forKey: hub); return l } }
    private let l = NSLock(); private var asked: [String: (at: ContinuousClock.Instant, busy: Bool)] = [:], tasks: [String: Task<Void, Never>] = [:]
    /// Starts it unless it runs, or ran a moment ago. A Mac without agents has nothing new but what its last ones did, so it is asked once more after they are gone.
    func ask(_ mac: String, isBusy: Bool, _ now: ContinuousClock.Instant, _ start: () -> Task<Void, Never>) {
        l.withLock {
            guard tasks[mac] == nil, asked[mac].map({ now - $0.at >= .seconds(Self.every) && (isBusy || $0.busy) }) ?? true else { return }
            asked[mac] = (now, isBusy); tasks[mac] = start()
        }
    }
    func isOver(_ mac: String) { l.withLock { tasks[mac] = nil } }
    /// What is under way, and how much longer an answer waits for it. The time counts from when the Mac was asked, so one that is slow or gone holds up only the first answers.
    func work(_ now: ContinuousClock.Instant) -> (tasks: [Task<Void, Never>], seconds: Double) {
        l.withLock {
            let left = tasks.compactMap { mac, t in asked[mac].map { (t, Self.patience - (now - $0.at) / .seconds(1)) } }.filter { $0.1 > 0 }
            return (left.map(\.0), left.map(\.1).max() ?? 0)
        }
    }
}
