import Foundation
import HelperCore

/// Who started whom among the runs of one chat. Links that are missing or go round in a circle end nothing: every run is taken once.
struct RunTree {
    struct Item: Equatable { var fact: Int64, run: Int64, mac: Int64, chat: Int64, parent: Int64 }      // parent 0: not known
    struct Place: Equatable { var fact: Int64, parent: Int64? = nil, isLoose = false }

    /// `all`: in the order they began. The first place is that of `root`.
    static func places(_ root: Item, _ all: [Item]) -> [Place] {
        // A chat that went on on another Mac has a part on each. What a Mac with its own part did belongs to that part.
        let elsewhere = Set(all.filter { $0.run == root.run && $0.fact != root.fact }.map(\.mac))
        let items = all.filter { $0.run != root.run && ($0.mac == root.mac || !elsewhere.contains($0.mac)) }
        let byRun = Dictionary(grouping: items, by: \.run)
        func starter(_ i: Item) -> Int64? {
            guard i.parent != 0, i.parent != i.run else { return nil }; if i.parent == root.run { return root.fact }
            guard let candidates = byRun[i.parent] else { return nil }
            if candidates.count == 1 { return candidates.first?.fact }
            // A split run needs a known Mac in common to identify the right part.
            guard i.mac != 0 else { return nil }
            return candidates.first { $0.mac == i.mac }?.fact
        }
        let from = Dictionary(items.map { ($0.fact, starter($0)) }) { a, _ in a }, under = Dictionary(grouping: items.filter { from[$0.fact]! != nil }) { from[$0.fact]!! }
        var out = [Place(fact: root.fact)], seen: Set<Int64> = [root.fact]
        func walk(_ start: Int64) {
            var left = (under[start] ?? []).reversed().map { ($0, start) }
            while let (i, p) = left.popLast() { guard seen.insert(i.fact).inserted else { continue }; out.append(.init(fact: i.fact, parent: p)); left += (under[i.fact] ?? []).reversed().map { ($0, i.fact) } }
        }
        walk(root.fact)
        if seen.count == items.count + 1 { return out }
        // The rest of what the chat itself names as its own.
        let byChat = Dictionary(grouping: items, by: \.chat)
        var chats: Set<Int64> = [root.run], next = [root.run], mine: Set<Int64> = []
        while let c = next.popLast() { for i in byChat[c] ?? [] { mine.insert(i.fact); if chats.insert(i.run).inserted { next.append(i.run) } } }
        let rest = items.filter { mine.contains($0.fact) && !seen.contains($0.fact) }
        for i in rest where from[i.fact]! == nil && seen.insert(i.fact).inserted { out.append(.init(fact: i.fact, parent: nil, isLoose: true)); walk(i.fact) }
        for i in rest where seen.insert(i.fact).inserted { out.append(.init(fact: i.fact, parent: nil, isLoose: true)); walk(i.fact) }      // a circle
        return out
    }
}

extension UsageStore {
    static let mostInBranch = 20_000
    /// Shared by the price breakdown and the timeline. Both must follow the same nested and loose links.
    static func tree(_ run: Int64, _ chat: Int64, _ db: isolated Database) throws -> (rows: [[String: Database.Value]], items: [RunTree.Item]) {
        // Claude Code writes beside a sub-agent what it was for, and who started it unless that was the chat. Where that was looked for and is not there, the chat in its place is a guess.
        let rows = try db.run("""
            WITH RECURSIVE b(run) AS MATERIALIZED (SELECT ?1 UNION SELECT ?2 UNION SELECT f.run FROM b CROSS JOIN run_fact f INDEXED BY run_fact_chat ON f.chat=b.run LIMIT \(Self.mostInBranch + 1))
            SELECT f.id,b.run,f.mac,f.chat,iif(f.parent=f.chat AND p.text='claude' AND EXISTS(SELECT 1 FROM usage_name n JOIN run_title w ON w.run=n.text WHERE n.id=f.run AND w.parent IS NULL AND w.title IS NULL),0,f.parent) parent,
              f.first,f.last,f.requests,p.text provider FROM b LEFT JOIN run_fact f ON f.run=b.run LEFT JOIN usage_name p ON p.id=f.provider
            WHERE (SELECT count(*) FROM b)<=\(Self.mostInBranch) ORDER BY f.first,f.id
            """, [.int(run), .int(chat)])
        // Count distinct IDs before joining Macs. The seeds and left joins guarantee
        // a row even for a missing chat. Only the extra ID suppresses the whole result.
        // Neither a timeline nor a branch has a field for incomplete traversal.
        if rows.isEmpty {
            throw Failure(.limit, "More than \(Self.mostInBranch) run IDs are linked to this chat. The full tree could not be counted.",
                          fix: "Ask for run facts without the branch to see individual runs.")
        }
        let items = rows.compactMap { r -> RunTree.Item? in guard let i = r["id"]?.int, let run = r["run"]?.int else { return nil }; return .init(fact: i, run: run, mac: r["mac"]?.int ?? 0, chat: r["chat"]?.int ?? 0, parent: r["parent"]?.int ?? 0) }
        return (rows, items)
    }

    /// One run with everything it started. Found over the index of the chats, so it reads this chat and nothing else.
    func branch(of fact: Int64, _ run: Int64, _ chat: Int64, _ ask: RunFactAsk, _ words: Lookup, most: Int = RunBranch.most, _ db: isolated Database) throws -> RunBranch? {
        let (rows, items) = try Self.tree(run, chat, db)
        guard let root = items.first(where: { $0.fact == fact }) else { return nil }
        let places = RunTree.places(root, items), of = Dictionary(rows.compactMap { r in r["id"]?.int.map { ($0, r) } }) { a, _ in a }
        var own: [Int64: RunBranch.Sum] = [:], models: [Int64: [String: Int]] = [:]
        for p in places {
            var s = RunBranch.Sum(runs: 1); if of[p.fact]?["requests"]?.int == nil { s.notCounted = 1; s.cost.incomplete = true }; own[p.fact] = s
        }
        let price = Pricer(ask.prices), here = places.compactMap { of[$0.fact] }
        let changes = (ask.prices?.changes(from: Date(timeIntervalSince1970: here.compactMap { $0["first"]?.double }.min() ?? 0), to: Date(timeIntervalSince1970: here.compactMap { $0["last"]?.double }.max().map { $0.nextUp } ?? 0)) ?? []).map(\.timeIntervalSince1970).sorted()
        let age = changes.isEmpty ? "p.fact" : "(" + changes.map { "(p.q>=\($0))" }.joined(separator: "+") + ")"
        for start in stride(from: 0, to: places.count, by: 500) {
            let ids = places[start..<min(start + 500, places.count)].map { String($0.fact) }.joined(separator: ",")
            for r in try db.run("""
                SELECT x.*,m.text model FROM (SELECT p.fact,p.model model_id,p.fast,p.band,min(p.q) at,\(RunTables.sums) FROM run_part p WHERE p.fact IN (\(ids)) GROUP BY p.fact,p.model,p.fast,p.band,\(age)) x JOIN usage_name m ON m.id=x.model_id
                """) {
                func n(_ k: String) -> Int { Int(r[k]?.int ?? 0) }
                guard let id = r["fact"]?.int else { continue }
                let t = UsageTokens(newInput: n("new_input"), cacheRead: n("cache_read"), cacheWrite5m: n("write_5m"), cacheWrite1h: n("write_1h"), output: n("output"), thinking: n("thinking")), model = r["model"]?.string ?? ""
                own[id]!.tokens += t.total; models[id, default: [:]][ClaudeModel.resolve(model)?.name ?? model, default: 0] += t.total
                own[id]!.cost += price.cost(t, model: model, provider: of[id]?["provider"]?.string.flatMap(Provider.init(rawValue:)), at: Date(timeIntervalSince1970: r["at"]?.double ?? 0), band: n("band"), fast: n("fast") != 0 || words.model(model).fast)
            }
        }
        // From the last one up: each one's own is complete before it goes into the one that started it.
        var whole = own, has: Set<Int64> = [], total = RunBranch.Sum()
        for p in places.reversed() { if let up = p.parent { whole[up]! += whole[p.fact]!; has.insert(up) } else { total += whole[p.fact]! } }

        let shown = Array(places.prefix(max(1, most))); var about: [Int64: [String: Database.Value]] = [:]
        for start in stride(from: 0, to: shown.count, by: 500) {
            let ids = shown[start..<min(start + 500, shown.count)].map { String($0.fact) }.joined(separator: ",")
            func told(_ k: String) -> String { "CASE WHEN json_valid(n.body) THEN json_extract(n.body,'$.\(k)') END \(k)" }
            for r in try db.run("""
                SELECT f.id,r.text run_text,m.text mac_text,a.text app,f.stop,\(told("claim")),\(told("asked")),\(told("effort")) FROM run_fact f JOIN usage_name r ON r.id=f.run JOIN usage_name m ON m.id=f.mac JOIN usage_name a ON a.id=f.app
                LEFT JOIN run_note n ON n.run=f.run AND n.mac=f.note WHERE f.id IN (\(ids))
                """) { if let i = r["id"]?.int { about[i] = r } }
        }
        var names: [Int64: String] = [:]
        let nodes = shown.compactMap { p -> RunBranch.Node? in
            guard let r = about[p.fact], let f = of[p.fact], let run = r["run_text"]?.string, let provider = f["provider"]?.string.flatMap(Provider.init(rawValue:)) else { return nil }
            func word(_ k: String) -> String? { r[k]?.string.flatMap { $0.isEmpty ? nil : $0 } }
            let used = (models[p.fact] ?? [:]).filter { !$0.key.isEmpty }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            var n = RunBranch.Node(mac: word("mac_text"), run: run, provider: provider, parent: p.parent.flatMap { names[$0] }, model: used.first?.key ?? word("asked"), models: used.count, stop: r["stop"]?.string.flatMap(RunStop.init(rawValue:)) ?? .unknown, own: own[p.fact]!)
            n.isLoose = p.isLoose || p.parent != nil && n.parent == nil ? true : nil; n.effort = word("effort"); n.app = word("app"); n.claim = word("claim")
            n.started = f["first"]?.double.map { Date(timeIntervalSince1970: $0) }; n.last = f["last"]?.double.map { Date(timeIntervalSince1970: $0) }
            n.whole = has.contains(p.fact) ? whole[p.fact] : nil; names[p.fact] = n.id; return n
        }
        return RunBranch(nodes: nodes, total: total, left: places.count > nodes.count ? places.count - nodes.count : nil)
    }
}
