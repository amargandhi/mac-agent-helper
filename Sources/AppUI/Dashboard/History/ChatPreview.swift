import Foundation
import HelperCore

/// Made-up chats for pictures, previews and tests. Never used by the running app.
@MainActor enum ChatPreview {
    /// How a chat went over its time, made from what the chat itself says: work with some waits, and a rise that is steep in places.
    static func line(_ f: RunFact, _ now: Date) -> RunLine? {
        guard let a = f.started, let b = f.lastRequest, let t = f.tokens?.total, b > a else { return nil }
        let span = b.timeIntervalSince(a), kids = children(of: f, now); var d = Dice(n: UInt64(f.run.utf8.reduce(7) { $0 &* 31 &+ Int($1) } & 0xFFFF)), all: [(at: Double, tokens: Int, isSub: Bool)] = []
        let waits = span > 3000 ? [(0.3 + d.share() * 0.1, 0.44 + d.share() * 0.1), (0.72, 0.8)] : [], n = max(12, min(140, Int(span / 60)))
        var parts: [(Double, Double)] = []; for i in 0..<n { let x = Double(i) / Double(n - 1); if !waits.contains(where: { x > $0.0 && x < $0.1 }) { parts.append((x, 0.3 + d.share() + (x > 0.5 ? 0.9 : 0))) } }
        let sum = parts.reduce(0) { $0 + $1.1 }; for p in parts { all.append((a.timeIntervalSince1970 + p.0 * span, Int(Double(t) * p.1 / sum), false)) }; all[all.count - 1].tokens += t - all.reduce(0) { $0 + $1.tokens }
        for k in kids { if let s = k.started, let e = k.ended, let n = k.tokens?.total { for i in 0..<10 { all.append((s.timeIntervalSince1970 + e.timeIntervalSince(s) * Double(i) / 9, n / 10, true)) } } }
        return RunLine(all.sorted { $0.at < $1.at }, held: f.stop == .limit ? [.init(at: b, until: nil)] : [])
    }
    /// What a made-up chat began and ended with.
    static func words(_ f: RunFact, _ title: String?) -> RunWords? {
        guard f.mac == "pro", let title else { return nil }
        return RunWords(first: "\(title). Start with the parts people see first, keep what works, and tell me before anything is taken out. The last try changed too much at once, so go page by page and look at each one in light and dark.",
                        last: f.stop == .open ? "The first two pages are drawn again and both read well at the usual size. The third still breaks its line in Japanese, so I am looking at that now." : "All three pages are done and look right in light and dark. Two things are left for you: the name of the second page, and whether the old picture can go.")
    }
    static let project = [("pr_a1", "Agent Helper", "green"), ("pr_b2", "Film Cutter", "teal")]
    /// Two projects somebody made and the folders nobody has sorted, with what the made-up chats used.
    static func fill(projects c: ChatReads, _ all: [RunFact], _ now: Date, many: Bool = false) {
        for span in ChatSpan.allCases {
            var q = ChatQuery(); q.span = span; let r = q.range(now), f = matching(all, q, now)
            func figures(_ who: String?) -> UsageFigures { let m = f.filter { $0.project == who }; return UsageFigures(tokens: .init(cacheRead: m.reduce(0) { $0 + ($1.tokens?.total ?? 0) }), chats: m.count) }
            let folders = Set(f.compactMap(\.project)).subtracting(project.map(\.1)).map { ProjectRow(id: $0, name: $0, isFolder: true, figures: figures($0)) }.sorted { $0.figures.tokens.total > $1.figures.tokens.total }
            var mine = project.map { ProjectRow(id: "project/\($0.0)", name: $0.1, colour: $0.2, figures: figures($0.1)) }, old: [ProjectRow] = []
            // Enough of them that a row has no room, one with a name that is too long for its chip.
            if many { mine = mine.map { var r = $0; r.colour = nil; return r } + ["Colour tests", "Shop", "Price lists for the spring and summer catalogue", "Notes", "Film titles", "Invoices", "Garden", "Photo archive", "Old site", "Maps", "Recipes", "Talks", "Lessons", "Letters"].enumerated().map { ProjectRow(id: "project/m\($0)", name: $1, figures: .init(tokens: .init(cacheRead: 90_000_000 / ($0 + 1)), chats: 40 / ($0 + 1))) }; var o = ProjectRow(id: "project/old", name: "Winter film", figures: .init(tokens: .init(cacheRead: 2_000_000), chats: 3)); o.archived = true; old = [o] }
            c.keep(projects: ProjectList(projects: mine + old, folders: folders, foldersLeftOut: 0, total: .init(), none: figures(nil), from: r.lowerBound, to: r.upperBound, coverage: .init(), stamp: "1"), for: q, now: now)
        }
    }

    /// A number that looks random and is the same every time.
    struct Dice { var n: UInt64; mutating func roll(_ m: Int) -> Int { n = n &* 6364136223846793005 &+ 1442695040888963407; return Int((n >> 33) % UInt64(m)) }; mutating func share() -> Double { Double(roll(10_000)) / 10_000 } }
    static let accounts = ["claude/a", "claude/b", "codex/a"], models = ["claude-opus-5-5", "claude-sonnet-5", "gpt-6.3-astra", "gemini-3.5-pro"]

    /// `n` chats over `days`, the first ones told by hand so every state has its own.
    static func facts(_ now: Date, count n: Int = 160, days: Double = 28, crowd: Bool = false, isFew: Bool = false, isBusy: Bool = false) -> [RunFact] {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        func fact(_ id: String, _ mac: String, _ p: Provider, _ model: String, _ account: String?, _ app: String, _ project: String?, _ from: Double, _ to: Double, _ tokens: Double?, _ stop: RunStop, _ claim: String? = nil, effort: String? = "high", subs: Int = 0) -> RunFact {
            var f = RunFact(mac: mac, run: id, provider: p, models: [RunModel(id: model, requests: 40, tokens: Int(tokens ?? 0))], accountProof: account == nil ? .unknown : .session, stop: stop)
            f.effort = effort; f.app = app; f.toolVersion = p == .claude ? "2.1.358" : p == .codex ? "0.171.0" : nil; f.appVersion = app == "T3 Code" ? "0.0.31" : nil; f.account = account; f.project = project; f.started = ago(from); f.lastRequest = ago(to); f.ended = stop == .open ? nil : ago(to); f.activeSeconds = (from - to) * 3600 * 0.6
            f.ownerPrompts = 1 + Int(from) % 6; f.requests = tokens.map { max(1, Int($0 / 90_000)) }; f.tokens = tokens.map { RunTokens(input: Int($0 * 0.04), cacheRead: Int($0 * 0.88), cacheWrite: Int($0 * 0.06), output: Int($0 * 0.02)) }; f.usd = tokens.map { $0 * 6.6e-7 }
            f.tools = tokens.map { RunTools(used: Int($0 / 60_000), failed: Int($0 / 900_000), filesChanged: Int($0 / 700_000), linesAdded: Int($0 / 9_000), linesRemoved: Int($0 / 22_000)) }; f.claim = claim; f.saved = mac == "pro" ? to > 1 : nil; f.subagents = subs
            return f
        }
        func week(_ f: inout RunFact, _ a: Double?, _ b: Double?, others: Int?, reset: Bool = false, window: String = "week") { guard let who = f.account else { return }; var l = RunLimit(account: who, window: window, before: a, after: b, others: others); l.reset = reset ? true : nil; f.limits.append(l) }
        func load(_ f: inout RunFact, _ cpu: Double, _ most: Double, _ pressure: Double, heat: Double, agents: Int, noRoom: Double, covered: Double = 1) { var m = RunMac(); m.covered = covered; m.cpuAverage = cpu; m.cpuMost = most; m.pressureMost = pressure; m.heatMost = heat; m.swapMostBytes = pressure > 80 ? 45e6 : 0; m.agentsMost = agents; m.noRoomSeconds = noRoom; m.power = "mains"; m.network = "Wi-Fi"; f.load = m }
        var a = fact("5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01", "pro", .claude, "claude-opus-5-5", "claude/a", "Claude Code", "Agent Helper", 1.2, 0.05, 41_000_000, .open, subs: 4); week(&a, 42, 51, others: 3); week(&a, 30, 88, others: 3, window: "5h"); load(&a, 71, 98, 91, heat: 2, agents: 4, noRoom: 1260)
        var b = fact("r1", "pro", .codex, "gpt-6.3-astra", "codex/a", "T3 Code", "Film Cutter", 6.1, 4.9, 18_400_000, .finished, "failed"); b.chosenModel = "gpt-6.3-astra-pro"; week(&b, 61, 69, others: 0); load(&b, 44, 86, 63, heat: 1, agents: 2, noRoom: 0, covered: 0.82)
        var c = fact("6c0a11d2-8e55-4f0b-b0de-1f8c2f8e2b77", "pro", .claude, "claude-opus-5-5", "claude/b", "Claude Code", "Film Cutter", 9.4, 7.2, 52_000_000, .limit, subs: 2); week(&c, 34, 100, others: 2, window: "5h"); week(&c, 71, 79, others: 2); load(&c, 62, 97, 84, heat: 2, agents: 5, noRoom: 2400)
        var d = fact("r3", "mini", .claude, "claude-opus-5-5", "claude/a", "Claude Code", "Agent Helper", 14, 11.2, 33_000_000, .finished, "done", effort: "medium", subs: 7); week(&d, 28, 36, others: 1); load(&d, 38, 90, 52, heat: 0, agents: 3, noRoom: 0)
        var e = fact("9f3d2c11-02aa-4a5e-8a51-0b6f2dcb9a10", "pro", .claude, "claude-sonnet-5", "claude/a", "Claude app", "Website", 16, 15.4, 2_300_000, .finished); e.accountProof = .mixed; e.accounts = [.init(id: "claude/a", requests: 18, tokens: 1_700_000), .init(id: "claude/b", requests: 7, tokens: 600_000)]; e.models.append(.init(id: "claude-opus-5-5", requests: 6, tokens: 400_000)); week(&e, 27, 28, others: 1); e.limits.append(RunLimit(account: "claude/b", window: "week", before: 70, after: 71, others: 2))
        var g = fact("r4", "mini", .codex, "gpt-6.3-astra", "codex/a", "Codex exec", "Renders", 22, 21.7, 3_100_000, .finished, "needs-owner", effort: "medium"); week(&g, 58, 61, others: 0)
        var h = fact("r5", "mini", .claude, "claude-sonnet-5", "claude/b", "Claude Code", "Renders", 30, 27.1, 7_400_000, .finished, "done", effort: "low"); week(&h, 96, 4, others: nil, reset: true); load(&h, 88, 100, 71, heat: 1, agents: 2, noRoom: 900)
        let i = fact("r7", "pro", .antigravity, "gemini-3.5-pro", nil, "Antigravity", "Website", 41, 40.6, nil, .unknown, effort: nil)
        let j = fact("r6", "air", .codex, "gpt-6.3-astra", nil, "Codex app", "Website", 45, 44, 5_200_000, .interrupted)
        var k = fact("r8", "pro", .claude, "claude-opus-5-5", "claude/a", "Claude Code SDK", nil, 47, 46.4, 12_000_000, .error, subs: 1); k.account = nil; k.accountProof = .unknown; k.accounts = [.init(id: "claude/a", requests: 90, tokens: 8_000_000), .init(id: "", requests: 43, tokens: 4_000_000)]
        // The chats of the agents that are at work in the same made-up fleet. One of those has none, as it is in its first minutes.
        let l = fact("n1", "pro", .codex, "gpt-6.3-astra", "codex/a", "T3 Code", "Film Cutter", 0.4, 0.07, 1_900_000, .open), m = fact("n2", "pro", .claude, "claude-opus-5-5", "claude/a", "Claude Code", "Website", 2.6, 0.37, 6_200_000, .open), o = fact("n3", "mini", .claude, "claude-opus-5-5", "claude/b", "Claude Code", "Renders", 5.2, 0.09, 9_800_000, .open)
        var out = [a, b, c, d, e, g, h, i, j, k, l, m, o], r = Dice(n: 77)
        let apps: [(Provider, String, String, String)] = [(.claude, "Claude Code", models[0], accounts[0]), (.claude, "T3 Code", models[0], accounts[1]), (.codex, "T3 Code", models[2], accounts[2]), (.claude, "Claude Code", models[1], accounts[0]), (.codex, "Codex CLI", models[2], accounts[2]), (.claude, "Claude app", models[1], accounts[1]), (.antigravity, "Antigravity", models[3], "")]
        let projects = ["Agent Helper", "Film Cutter", "Website", "Renders"]
        for x in 0..<max(0, n - out.count) {
            let q = apps[min(6, r.roll(20) * 7 / 20)], to = 49 + Double(x) / Double(max(1, n)) * (days * 24 - 52) + r.share() * 3, long = 0.1 + r.share() * r.share() * 5, z = r.roll(100)
            let stop: RunStop = z < 78 ? .finished : z < 84 ? .limit : z < 88 ? .error : z < 93 ? .interrupted : z < 97 ? .open : .unknown
            out.append(fact("x\(x)", ["pro", "pro", "mini", "mini", "air"][r.roll(5)], q.0, q.2, q.3.isEmpty || to > 500 && z % 3 == 0 ? nil : q.3, q.1, projects[r.roll(4)], to + long, to, q.0 == .antigravity ? nil : 4e5 + r.share() * r.share() * 3e7, stop, stop == .finished ? [nil, "done", "done", nil, "failed"][z % 5] : nil, effort: ["high", "medium", "high", "low"][z % 4], subs: q.0 == .claude && z % 6 == 0 ? 1 + z % 5 : 0))
        }
        if isFew { for i in out.indices where out[i].stop == .error && i > 9 { out[i].stop = .finished } }
        // A week with enough of both to have a course.
        if isBusy {
            for (x, h) in [9.0, 26, 31, 54, 75, 80, 101, 126].enumerated() { out.append(fact("e\(x)", "pro", x % 3 == 0 ? .codex : .claude, x % 3 == 0 ? models[2] : models[0], x % 3 == 0 ? accounts[2] : accounts[0], "Claude Code", projects[x % 4], h + 1, h, 2e6, .error)) }
            for (x, h) in [6.0, 8, 30, 33, 52, 56, 78, 99, 103, 122, 147].enumerated() { out.append(fact("l\(x)", "pro", .claude, models[0], accounts[1], "Claude Code", projects[x % 4], h + 1, h, 4e6, .limit)) }
        }
        // As it is on a Mac where agents start agents: many short ones with nearly the same first words.
        if crowd {
            for x in 0..<40 { var f = fact("c\(x)", x % 3 == 0 ? "mini" : "pro", .codex, models[2], accounts[2], "Codex exec", x < 26 ? "Film Cutter" : "Agent Helper", 2 + Double(x) * 0.11 + 0.1, 2 + Double(x) * 0.11, 3e5 + Double(x) * 2e4, x == 7 ? .interrupted : .open, effort: "medium"); f.requests = 6; out.append(f) }
            for x in 0..<12 { out.append(fact("d\(x)", "mini", .claude, models[1], accounts[0], "Claude Code SDK", "Renders", 27 + Double(x) * 0.2, 26.9 + Double(x) * 0.2, 9e5, .finished, "done", effort: "low")) }
        }
        return BrandPreview.mix(out)
    }
    static let told: [String: String] = ["5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01": "Rebuild the main window", "r1": "Fix the colour match on imported clips", "6c0a11d2-8e55-4f0b-b0de-1f8c2f8e2b77": "Make the timeline scroll smoothly with long projects", "9f3d2c11-02aa-4a5e-8a51-0b6f2dcb9a10": "Rewrite the front page in plainer words", "r3": "Draw the usage page again", "r4": "Render the short films", "r5": "Make the renders start by themselves", "r7": "Try the new header on small screens", "r8": "Look for slow tests", "n1": "Make the export start sooner", "n2": "Put the prices on the new page", "n3": "Render the winter trailer"]
    static func crowded(_ id: String) -> String? {
        guard let n = Int(id.dropFirst()) else { return nil }; let pages = ["the overview", "the settings window", "the timeline", "the export sheet", "the colour page", "the welcome screen", "the library"]
        return id.hasPrefix("c") ? "You are a strict reviewer. Look at \(pages[n % 7]) and grade it from 1 to 10" : id.hasPrefix("d") ? "Render take \(n + 1) with the new titles" : nil
    }
    static func titles(_ all: [RunFact]) -> [String: String] {
        let words = ["Tidy the settings window", "Find why the export stops", "Write tests for the caption import", "Shorten the welcome text", "Count tokens for each account", "Check the backup after a restart", "Make the menu open faster", "Update the price list", "Sort the clips by date", "Explain the sync error"]
        return Dictionary(uniqueKeysWithValues: all.filter { $0.mac != "air" }.enumerated().map { i, f in (f.run, told[f.run] ?? crowded(f.run) ?? words[i % words.count]) })
    }
    static func children(of f: RunFact, _ now: Date) -> [RunFact] {
        (0..<(f.subagents ?? 0)).map { i in
            var s = RunFact(mac: f.mac, run: "\(f.run)-s\(i)", provider: f.provider, models: [.init(id: i % 3 == 0 ? "claude-opus-5-5" : "claude-sonnet-5", requests: 12, tokens: 900_000)], accountProof: f.accountProof, stop: i == 1 ? .limit : .finished); s.parent = f.run; s.chat = f.run; s.account = f.account; s.accounts = f.accounts; s.app = f.app; s.project = f.project; s.toolVersion = f.toolVersion; s.effort = "medium"
            s.started = f.started?.addingTimeInterval(Double(i) * 500); s.ended = f.started?.addingTimeInterval(Double(i) * 500 + 900); s.lastRequest = s.ended; s.tokens = RunTokens(input: 40_000, cacheRead: 1_100_000 + i * 210_000, cacheWrite: 60_000, output: 14_000); s.saved = f.saved; return s
        }
    }

    /// The same, as the helper tells what each used and who started whom: of more than two, the last was started by the first, and one of many by nobody knows whom.
    static func branch(_ f: RunFact, _ now: Date) -> RunBranch {
        func node(_ x: RunFact) -> RunBranch.Node {
            var n = RunBranch.Node(mac: x.mac, run: x.run, provider: x.provider, model: x.models.first?.id, models: x.models.count, stop: x.stop); n.effort = x.effort; n.app = x.app; n.claim = x.claim; n.started = x.started; n.last = x.ended ?? x.lastRequest
            if let t = x.tokens?.total { n.own.tokens = t; n.own.cost = UsageCost(usd: Double(t) * 6.6e-7, priced: t) } else { n.own.notCounted = 1; n.own.cost.incomplete = true }; return n
        }
        let kids = children(of: f, now).map(node); var first = node(f), out: [RunBranch.Node] = [], loose: [RunBranch.Node] = [], total = first.own
        for (i, k) in kids.enumerated() where !(kids.count > 2 && i == kids.count - 1) {
            var k = k; if kids.count > 5, i == 4 { k.isLoose = true; loose.append(k); continue }; k.parent = first.id
            if kids.count > 2, i == 0, var last = kids.last { last.parent = k.id; var w = k.own; w += last.own; k.whole = w; out += [k, last] } else { out.append(k) }
        }
        for k in out { total += k.own }; first.whole = kids.isEmpty ? nil : total; for k in loose { total += k.own }
        return RunBranch(nodes: [first] + out + loose, total: total)
    }

    /// A chat with very many agents, or with some that go five deep and two whose starter nobody wrote down.
    static func branch(_ f: RunFact, _ now: Date, like kind: String) -> (RunBranch, [String: String]) {
        let jobs = ["Draw the pages in light and dark", "Check the table with many chats", "Read the plan for this page", "Test the filters", "Look for old words", "Time the list", "Read the pictures"], base = branch(f, now).nodes[0]; var titles: [String: String] = [:], nodes = [base]
        nodes[0].whole = nil
        func add(_ i: Int, under p: Int?, tokens: Int) {
            var n = RunBranch.Node(mac: f.mac, run: "\(f.run)-t\(i)", provider: i % 5 == 3 ? .codex : f.provider, parent: p.map { nodes[$0].id }, model: i % 5 == 3 ? models[2] : models[i % 2], models: 1, stop: i % 9 == 4 ? .error : .finished)
            n.isLoose = p == nil ? true : nil; n.app = f.app; n.started = f.started?.addingTimeInterval(Double(i) * 90); n.last = n.started?.addingTimeInterval(400 + Double(i * 37 % 500)); titles[n.run] = jobs[i % jobs.count]
            n.own.tokens = tokens; n.own.cost = i % 9 == 8 ? UsageCost(unpriced: tokens) : UsageCost(usd: Double(tokens) * 6.6e-7, priced: tokens); nodes.append(n)
        }
        if kind == "many" { for i in 1...34 { add(i, under: 0, tokens: 180_000 + i * 7919 % 23 * 160_000) } }
        else { for (i, p) in [0, 1, 2, 3, 4, 2, 0, 7, 0].enumerated() { add(i + 1, under: p, tokens: 9_000_000 / (i + 2)) }; add(10, under: nil, tokens: 700_000); add(11, under: nil, tokens: 400_000) }
        var total = RunBranch.Sum(), whole = nodes.map(\.own); let place = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.id, $0) })
        for i in nodes.indices.reversed() { if let p = nodes[i].parent.flatMap({ place[$0] }) { whole[p] += whole[i]; nodes[p].whole = whole[p] } else { total += whole[i] } }
        return (RunBranch(nodes: nodes, total: total), titles)
    }

    /// The answer the helper would give, worked out from the made-up chats.
    static func matching(_ all: [RunFact], _ q: ChatQuery, _ now: Date) -> [RunFact] {
        let r = q.range(now); func same(_ v: String?, _ f: ChatField) -> Bool { q.only[f].map { $0 == (v ?? ChatQuery.unknown) } ?? true }
        return all.filter { f in q.picked.map { $0.contains(f.id) } ?? r.contains(f.lastRequest ?? .distantPast) && (f.accounts?.contains { same($0.id.isEmpty ? nil : $0.id, .account) } ?? same(f.account, .account)) && same(f.models.first?.id, .model) && same(f.app, .app) && same(f.project, .project) && same(f.mac, .mac) && same(f.stop.rawValue, .stop) }.sorted { $0.lastRequest! > $1.lastRequest! }
    }
    static func coverage(_ now: Date) -> FactCoverage { var c = FactCoverage(macs: [.init(mac: "pro", title: "Pro", to: now, complete: true), .init(mac: "mini", title: "mini", to: now, complete: true), .init(mac: "air", title: "Air", to: now.addingTimeInterval(-26 * 3600), complete: true)]); c.accountKnown = 0.92; return c }
    static func summary(_ all: [RunFact], _ q: ChatQuery, _ now: Date, only: (RunFact) -> Bool = { _ in true }) -> RunFactSummary {
        let f = matching(all, q, now).filter(only), r = q.range(now), names = ["claude/a": "Team A", "claude/b": "Team B", "codex/a": "Codex"], macs = ["pro": "Pro", "mini": "mini", "air": "Air"]
        func rows(_ by: (RunFact) -> String, _ title: (String) -> String? = { _ in nil }) -> [RunFactSummary.Row] {
            Dictionary(grouping: f, by: by).map { k, v in var t = RunTokens(); for x in v { if let u = x.tokens { t.input += u.input; t.cacheRead += u.cacheRead; t.cacheWrite += u.cacheWrite; t.output += u.output } }; var o = RunFactSummary.Row(id: k, chats: v.count, subagents: v.reduce(0) { $0 + ($1.subagents ?? 0) }, requests: v.contains { $0.tokens != nil } ? v.reduce(0) { $0 + ($1.requests ?? 0) } : nil, tokens: v.contains { $0.tokens != nil } ? t : nil); o.notCounted = v.count { $0.tokens == nil }; if o.notCounted == 0 { o.notCounted = nil }; o.title = title(k); return o }.sorted { $0.chats != $1.chats ? $0.chats > $1.chats : $0.id < $1.id }
        }
        var s = RunFactSummary(from: r.lowerBound, to: r.upperBound, zone: TimeZone.current.identifier, total: rows { _ in "" }.first ?? .init(id: ""), notCounted: f.count { $0.tokens == nil }, coverage: coverage(now))
        s.days = rows { String(Int(Calendar.current.startOfDay(for: $0.lastRequest!).timeIntervalSince1970)) }.sorted { $0.id < $1.id }; s.apps = rows { $0.app ?? "" }; s.models = rows { $0.models.first?.id ?? "" }; s.accounts = rows({ $0.account ?? "" }) { names[$0] }; s.projects = rows { $0.project ?? "" }; s.macs = rows({ $0.mac ?? "" }) { macs[$0] }; s.stops = rows { $0.stop.rawValue }
        return s
    }
    /// Fills everything History can ask for this question.
    static func fill(_ c: ChatReads, _ q: ChatQuery, _ all: [RunFact], _ now: Date) {
        let f = matching(all, q, now); c.keep(RunFactPage(runs: f, next: nil, total: f.count, coverage: coverage(now), titles: titles(all)), for: q, now: now); c.keep(summary(all, q, now), for: q, now: now); c.keep(summary(all, q.whole, now), for: q.whole, now: now); if q.plot != q { fill(c, q.plot, all, now) }
        if let b = q.before(now) { c.keep(summary(all, b, now), for: b, now: now) }
        let named = titles(all); for x in f.prefix(12).reversed() { if let w = words(x, named[x.run]) { c.keep(words: w, of: x.id, now: now) } }
        for x in f.prefix(40) { if let l = line(x, now) { c.keep(line: l, of: x.id, now: now) } }
        for x in f.prefix(12).reversed() { c.keep(branch: branch(x, now), of: x.id, now: now) }
        for x in f.prefix(40) where (x.subagents ?? 0) > 0 { let k = children(of: x, now), jobs = ["Draw the pages in light and dark", "Check the table with many chats", "Read the plan for this page", "Test the filters", "Look for old words", "Time the list", "Read the pictures"]; c.keep(children: k, titles: x.mac != "air" ? Dictionary(uniqueKeysWithValues: k.enumerated().map { ($1.run, jobs[$0 % jobs.count]) }) : [:], of: x.id) }
    }
    static func reviews(_ now: Date) -> [SavedReview] {
        func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86400) }
        var a = SavedReview(id: "v1", at: ago(0.2), title: "Limits and long chats", by: "claude", from: ago(28), to: now, summary: "160 chats on three Macs. Most reported that they were done. Two accounts did nearly all the work, and three long chats stopped at a limit while the third account had room. The account is not known for 4 older chats, so they are left out.", findings: [
            .init(id: "f1", claim: "Three chats stopped at the 5-hour limit of “Team B” while “Codex” was under 40%.", suggestion: "Start long FilmCutter jobs on “Codex” when “Team B” is over 60%.", evidence: facts(now).filter { $0.stop == .limit && $0.account == "claude/b" }.prefix(3).map { "run:\($0.id)" } + ["limit:claude/b/5h/1"]),
            .init(id: "f2", claim: "The MacBook Pro had no room for 40 minutes during two builds, while the mini was idle.", suggestion: "Send builds to the mini first.", evidence: ["run:pro/5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01", "mac:pro", "mac:mini"]),
            .init(id: "f3", claim: "Text changes on Website used claude-opus-5-5 at high effort.", suggestion: "Try claude-sonnet-5 for wording.", evidence: ["run:pro/9f3d2c11-02aa-4a5e-8a51-0b6f2dcb9a10"])])
        a.findings[2].answer = "agreed"
        var b = SavedReview(id: "v2", at: ago(9), title: "Renders in December", by: "codex", from: ago(39), to: ago(9), project: "Renders", findings: [.init(id: "f1", claim: "Four jobs stopped because the share was read only.", suggestion: "Check the share with MacAgentHelper can before a render starts.", evidence: ["run:mini/r4"])]); b.findings[0].answer = "done"
        return [a, b]
    }
}
/// What is open in the page of a chat, for a picture: kept in memory and written nowhere.
final class ChatChoices: UserDefaults, @unchecked Sendable {
    private let lock = NSLock(); private var all: [String: Any] = [:]
    static func open(_ keys: String...) -> ChatChoices { let c = ChatChoices(suiteName: nil)!; c.all = Dictionary(uniqueKeysWithValues: keys.map { ("history." + $0, true) }); return c }
    override func object(forKey k: String) -> Any? { lock.withLock { all[k] } }
    override func set(_ v: Any?, forKey k: String) { willChangeValue(forKey: k); lock.withLock { all[k] = v }; didChangeValue(forKey: k) }
    override func set(_ v: Bool, forKey k: String) { set(v as Any?, forKey: k) }
}
extension ChatStore {
    /// For pictures and tests: the sub-agents of a chat are open under it.
    func showPreview(open id: String) {
        unfold(id, true)
        // `--render … -history.sample many` (or deep), and `-history.wide YES`: the flow of this chat has the page.
        if let kind = UserDefaults.standard.string(forKey: "history.sample"), let f = known(id) { let t = dash.clock(), (b, titles) = ChatPreview.branch(f, t, like: kind); reads.keep(branch: b, titles: titles, of: id, now: t.addingTimeInterval(1)) }
        if UserDefaults.standard.bool(forKey: "history.wide") { choose([id]); widen(true) }
        // `-history.visit 5`: that agent of the sample was opened from this chat, after the page has chosen it.
        let n = UserDefaults.standard.integer(forKey: "history.visit")
        if n > 0, let f = known(id), let b = reads.branches[id]?.value, b.nodes.indices.contains(n) { reads.keep(extra: RunFactPage(runs: [b.nodes[n].fact(under: f)], next: nil, total: 1, coverage: ChatPreview.coverage(dash.clock()), titles: reads.childTitles)); Task { choose([id]); visit(b.nodes[n].id) } }
    }
    /// As if the chats had just been let go on a project.
    func showPreview(moved ids: Set<String>, to name: String) { if let p = projects.first(where: { $0.name == name }) { put(ids, into: p) } }
}
