import Foundation
import HelperCore

/// What came of the chats on this Mac. Read when somebody asks: the chats' own files, then git here, then GitHub about the pull requests that were not finished.
actor WorkDesk {
    private var pulls: [String: WorkPull] = [:], refused: Date?
    /// A merged or closed one does not change any more. An open one is asked about again after a minute.
    func asked(_ all: [WorkPull], _ reader: any WorkReading, known: Set<String>, now: Date = Date()) async -> [String: WorkPull] {
        let due = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }).values.filter { p in guard known.contains(p.host) else { return false }; guard let was = pulls[p.id], let at = was.at else { return true }; return !(was.state == .merged || was.state == .closed) && now.timeIntervalSince(at) > 60 }.sorted { $0.number > $1.number }
        if !due.isEmpty, refused.map({ now.timeIntervalSince($0) > 60 }) ?? true {
            for host in Set(due.map(\.host)).sorted() { let a = await reader.pulls(host: host, Array(due.filter { $0.host == host }.prefix(50)), known: known); if a.why != nil { refused = now }; for p in a.pulls { pulls[p.id] = p }; if let w = a.why { for p in due where p.host == host && pulls[p.id] == nil { var p = p; p.why = w; pulls[p.id] = p } } }
        }
        let got = pulls; pulls = pulls.filter { $0.value.at != nil }; if pulls.count > 2000 { pulls = [:] }; return got
    }
}

extension Router {
    static func workAsked(_ args: Args) throws -> (days: Double, runs: Set<String>?) {
        let days = try args.num("days") ?? 7; guard (0.04...31).contains(days) else { throw Failure(.usage, "Choose 1 to 31 days.", fix: "MacAgentHelper github work --days 7") }
        let r = try args.text("run", max: 200).map { Set([$0]) }; return (r != nil && args["days"] == nil ? 31 : days, r)
    }
    func githubWork(_ args: Args) async throws -> Answer {
        let (days, runs) = try Self.workAsked(args), now = Date(), since = now.addingTimeInterval(-days * 86400), c = await ctx.config.value
        guard let chats = s.history as? any ChatMadeReading, let git = s.mac as? any WorkReading else { throw Failure(.notMet, "This helper cannot read what came of chats.") }
        // The chats that made nothing count too: their tokens are the other half of the answer.
        let facts = try await factsOfWork(since, now, runs), read = await chats.made(since: since, runs: runs, seconds: 9), end = now.addingTimeInterval(17)
        var byRun = Dictionary(facts.map { ($0.run, $0) }, uniquingKeysWith: { a, _ in a }); byRun = byRun.filter { $0.value.mac == nil || $0.value.mac == c.macID }
        let some = read.chats.filter { !$0.commits.isEmpty || !$0.quiet.isEmpty || !$0.pulls.isEmpty }.sorted { ($0.started ?? .distantFuture) < ($1.started ?? .distantFuture) }
        var all: [ChatWork] = [], late = 0
        await withTaskGroup(of: (Int, (commits: [WorkCommit], isWhole: Bool)).self) { g in
            var next = 0, got: [Int: [WorkCommit]] = [:]
            func start() { guard next < some.count, Date() < end else { return }; let i = next; next += 1; g.addTask { (i, await git.commits(some[i], until: end)) } }
            for _ in 0..<3 { start() }; for await (i, l) in g { got[i] = l.commits; if !l.isWhole { late += 1 }; start() }; late += some.count - got.count
            // A chat that was carried on in another file has the older one's lines too. A commit is the first one's, and a sure link beats a guess.
            var whose: [String: (Int, WorkLink)] = [:]
            for (i, l) in got.sorted(by: { $0.key < $1.key }) { for x in l { if let w = whose[x.sha], w.1 == .named || x.link == .time { continue }; whose[x.sha] = (i, x.link) } }
            for (i, l) in got.sorted(by: { $0.key < $1.key }) { var w = ChatWork(run: some[i].run); w.started = some[i].started; w.commits = l.filter { whose[$0.sha]?.0 == i }; w.pulls = some[i].pulls; all.append(w) }
        }
        var seen: Set<String> = []; for i in all.indices { all[i].pulls = all[i].pulls.filter { seen.insert($0.id).inserted } }
        // Anything can stand in a chat, also the address of somebody's own server. It is only a pull request on GitHub, or on a server `gh` is signed in to.
        var mine = await github.known(c.macID, c.macTitle); if mine.triedAt == nil, all.contains(where: { !$0.pulls.isEmpty }) { mine = await ownGitHub(GitHubAsked(), c, wait: 8) }
        let known = Set(mine.logins.filter(\.active).map(\.host)); for i in all.indices { all[i].pulls = all[i].pulls.filter { known.contains($0.host) || GitHubName.remote("https://\($0.host)/\($0.repo)") != nil } }
        let said = await work.asked(all.flatMap(\.pulls), git, known: known); for i in all.indices { all[i].pulls = all[i].pulls.map { var p = said[$0.id] ?? $0; if !known.contains(p.host), p.at == nil { p.why = mine.why ?? .noLogin }; return p } }
        for i in all.indices { if let f = byRun[all[i].run] { all[i].parent = f.parent; all[i].project = f.project; all[i].tokens = f.tokens?.total; all[i].usd = f.usd; all[i].verdict = f.verdict; all[i].started = f.started ?? all[i].started } }
        return Self.workAnswer(all.filter { !$0.isEmpty }, read: read.chats.count, unread: read.unread + late, tokens: read.chats.compactMap { byRun[$0.run]?.tokens?.total }.reduce(0, +), mac: c.macID, days: days, now: now)
    }
    private func factsOfWork(_ from: Date, _ to: Date, _ runs: Set<String>?) async throws -> [RunFact] {
        guard let h = s.history as? any RunFacting else { return [] }; var q = RunQuery(from: from, to: to, subagents: true, limit: 500), out: [RunFact] = []; q.runs = runs.map(Array.init)
        for _ in 0..<20 { let p = try await h.runFacts(q); out += p.runs; guard let n = p.next else { break }; q.after = n }; return out
    }
    static func workAnswer(_ all: [ChatWork], read: Int, unread: Int, tokens: Int, mac: String, days: Double, now: Date = Date()) -> Answer {
        let commits = all.flatMap(\.commits), sure = commits.filter { $0.link == .named }, guess = commits.count - sure.count, pulls = all.flatMap(\.pulls)
        func n(_ s: WorkPull.State) -> Int { pulls.filter { $0.state == s }.count }; func c(_ s: WorkPull.Checks) -> Int { pulls.filter { $0.checks == s }.count }
        let used = all.compactMap(\.tokens).reduce(0, +), merged = all.filter { $0.pulls.contains { $0.state == .merged } }.compactMap(\.tokens).reduce(0, +), sent = sure.filter { $0.sent == true }.count
        var d: [String: JSONValue] = ["mac": .string(mac), "days": .number(days), "chats": Wire.value(all), "read": .number(Double(read)), "unread": .number(Double(unread))]
        d["total"] = .object(["commits": .number(Double(sure.count)), "commits_guessed": .number(Double(guess)), "commits_sent": .number(Double(sent)), "lines_added": .number(Double(sure.compactMap(\.added).reduce(0, +))), "lines_removed": .number(Double(sure.compactMap(\.removed).reduce(0, +))),
            "pulls": .number(Double(pulls.count)), "merged": .number(Double(n(.merged))), "open": .number(Double(n(.open))), "closed": .number(Double(n(.closed))), "checks_failed": .number(Double(c(.failed))), "tokens": .number(Double(tokens)), "tokens_with_result": .number(Double(used)), "tokens_merged": .number(Double(merged))])
        var lines: [String] = []
        if read == 0 { lines.append("No readable chats were found on this Mac for this period.") }
        else {
            lines.append("\(all.count) of \(Say.n(read, "chat")) made a commit or pull request. Those chats used \(UsageWords.tokens(used)) of \(UsageWords.tokens(tokens)) tokens.")
            if !sure.isEmpty { lines.append("Commits: \(sure.count) (\(sure.compactMap(\.added).reduce(0, +)) lines added, \(sure.compactMap(\.removed).reduce(0, +)) removed). \(Say.n(sent, "commit")) \(sent == 1 ? "was" : "were") uploaded.") }
            if guess > 0 { lines.append(guess == 1 ? "1 more commit is a guess, based on when it was made." : "\(guess) more commits are a guess, based on when they were made.") }
            if !pulls.isEmpty { lines.append("Pull requests: \(pulls.count). " + [(n(.merged), "merged"), (n(.open), "still open"), (n(.closed), "closed"), (n(.unknown), "not known")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + "." + (c(.failed) > 0 ? " Checks failed on \(c(.failed)) of them." : "")) }
            if let w = pulls.lazy.compactMap(\.why).first(where: { $0 != .noAccess }) { lines.append("GitHub details are not known because \(because(w)).") }
            for x in all.sorted(by: { ($0.tokens ?? 0) > ($1.tokens ?? 0) }).prefix(5) {
                lines.append("  \(Text.safe(String(x.run.prefix(8)), max: 8))\(x.project.map { " " + Say.quote($0, max: 30) } ?? ""): \(x.tokens.map { UsageWords.tokens($0) + " tokens" } ?? "tokens not known"), \(Say.n(x.commits.count, "commit"))" + (x.pulls.isEmpty ? "" : ", " + x.pulls.prefix(3).map { "\($0.repo)#\($0.number) \($0.state == .unknown ? "not known" : $0.state.rawValue)" }.joined(separator: ", ")) + ".")
            }
        }
        if unread > 0 { lines.append("\(Say.n(unread, "chat")) could not be read, so \(unread == 1 ? "its" : "their") work is not known.") }
        lines.append("Commits do not show how good the work is.")
        let facts = all.map { x in Fact(what: "chat-work", id: mac + "/" + x.run, state: .live, ageSeconds: 0, src: "git", values: ["commits": .number(Double(x.commits.filter { $0.link == .named }.count)), "commits_guessed": .number(Double(x.commits.filter { $0.link == .time }.count)), "merged": .number(Double(x.pulls.filter { $0.state == .merged }.count)), "tokens": x.tokens.map { .number(Double($0)) } ?? .null]) }
        return Answer(req: "", outcome: unread == 0 && !pulls.contains { $0.state == .unknown } ? .complete : .partial, text: Say.fit(lines, tokens: 500, more: "Add --json for all of it."), facts: facts, data: .object(d))
    }
}
