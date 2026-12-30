import Foundation
import HelperCore

extension HistoryEngine: RunLining {
    public func runLine(_ name: String) async throws -> RunLine { try await runLine(name, prices: CataloguePrices(await context.catalogue.value)) }
    func runLine(_ name: String, prices: PriceBook?) async throws -> RunLine {
        let store = await usageCounter().store
        let slash = name.firstIndex(of: "/"), mac = slash.map { String(name[..<$0]) }
        let run = slash.map { String(name[name.index(after: $0)...]) } ?? name
        return try await store.side.open(store.db).reading { db in
            guard let id = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(run)]).first?["id"]?.int, id != 0 else { return RunLine() }
            let visible = try RunTables.visible("r.", db)
            let roots = try db.run("SELECT f.id,f.chat,m.text mac FROM run_fact f JOIN usage_name m ON m.id=f.mac WHERE f.run=?", [.int(id)])
            let source: String, filter: String; var isMissing = false
            if let chat = roots.first?["chat"]?.int {
                let (rows, items) = try UsageStore.tree(id, chat, db)
                var facts = Set<Int64>()
                for r in roots where mac == nil || (r["mac"]?.string == "" ? "unknown" : r["mac"]?.string) == mac {
                    guard let root = items.first(where: { $0.fact == r["id"]?.int }) else { continue }
                    facts.formUnion(RunTree.places(root, items).map(\.fact))
                }
                guard !facts.isEmpty else { return RunLine() }
                // As in the branch of the same chat: a run nobody could count makes the whole a least.
                isMissing = rows.contains { r in r["requests"]?.int == nil && r["id"]?.int.map(facts.contains) == true }
                source = "run_fact f CROSS JOIN usage_request r INDEXED BY usage_request_run ON r.run=f.run"
                // The same assignment of requests of unknown origin as in run-summary.
                filter = """
                    f.id IN (\(facts.map(String.init).joined(separator: ",")))
                    AND (r.mac=f.mac OR r.mac=0 AND NOT EXISTS (SELECT 1 FROM run_fact g WHERE g.run=r.run AND g.mac=0))
                    """
            } else {
                // A bare id can be asked for before the first join.
                guard mac == nil else { return RunLine() }
                source = "usage_request r"; filter = "(r.run=?1 OR r.chat=?1)"
            }
            // Keep the last answer too. Only very long series need coarser groups to bound the rows returned.
            // Each answer is priced by itself, at its own model, size and day, before a minute is added up.
            let rows = try db.run("""
                WITH rate(model,provider,fast,band,since,until,\(Rates.columns.joined(separator: ",")),quick) AS MATERIALIZED (\(try Rates.list("\(source) WHERE \(filter) AND \(visible)", roots.isEmpty ? [.int(id)] : [], prices, db))),
                minutes AS (
                  SELECT max(r.at) at,r.run<>?1 sub,sum(r.new_input+r.cache_read+r.write_5m+r.write_1h+r.output) n,sum(\(Rates.usd)) usd,sum(\(Rates.priced)) priced,sum(iif(p.quick,\(Rates.priced),0)) fast
                  FROM \(source) LEFT JOIN rate p ON p.model=r.model AND p.provider=r.provider AND p.fast=r.fast AND p.band=r.band AND r.at>=p.since AND r.at<p.until
                  WHERE \(filter) AND \(visible) GROUP BY cast(r.at/60 AS INTEGER),sub
                ), numbered AS (
                  SELECT *,row_number() OVER (ORDER BY at,sub)-1 i,count(*) OVER () size FROM minutes
                )
                SELECT max(at) at,sub,sum(n) n,sum(usd) usd,sum(priced) priced,sum(fast) fast,max(size) size FROM numbered
                GROUP BY CASE WHEN size<=50000 OR i=0 THEN i ELSE 1+(i-1)/((size+24998)/24999) END,sub ORDER BY 1,2
                """, [.int(id)])
            func date(_ v: Database.Value?) -> Date? { v?.double.map { Date(timeIntervalSince1970: $0) } }
            // Kept by another part, and not there before the first stop.
            let held = ((try? db.run("SELECT at,went_on FROM limit_stop WHERE run=? ORDER BY at LIMIT 50", [.text(run)])) ?? []).compactMap { r in date(r["at"]).map { RunLine.Held(at: $0, until: date(r["went_on"])) } }
            func count(_ r: [String: Database.Value], _ k: String) -> Int { Int(r[k]?.int ?? 0) }
            var costs = rows.map { r in UsageCost(usd: r["usd"]?.double ?? 0, priced: count(r, "priced"), unpriced: count(r, "n") - count(r, "priced"), fast: count(r, "fast")) }
            if isMissing, !costs.isEmpty { costs[0].incomplete = true }
            var line = RunLine(rows.map { r in (r["at"]?.double ?? 0, count(r, "n"), r["sub"]?.int != 0) }, held: held, costs: prices == nil ? [] : costs)
            // Sampling includes the first and the final answer. Keep both within the wire limit.
            if line.points.count > 160 { line.points.removeSubrange(159..<(line.points.count - 1)) }
            if (rows.first?["size"]?.int ?? 0) > 50_000 {
                // Work ends at ten-minute gaps in the original minutes, even on a coarser line.
                line.work = try db.run("""
                    WITH minutes AS (SELECT max(r.at) at FROM \(source) WHERE \(filter) AND \(visible) AND r.run=?1 GROUP BY cast(r.at/60 AS INTEGER)),
                    gaps AS (SELECT at,at-lag(at) OVER (ORDER BY at)>\(RunLine.gap) gap FROM minutes),
                    spells AS (SELECT at,sum(coalesce(gap,0)) OVER (ORDER BY at) spell FROM gaps)
                    SELECT min(at) a,max(at) b FROM spells GROUP BY spell ORDER BY 1 LIMIT 50000
                    """, [.int(id)]).compactMap { r in
                        guard let a = date(r["a"]), let b = date(r["b"]) else { return nil }
                        return RunLine.Stretch(from: a, to: b)
                    }
            }
            return line
        }
    }
}

/// The prices one chat needs, as rows for SQL: one for each model, speed and prompt size in it, and one more where a price changed meanwhile.
private enum Rates {
    static let kinds = ["new_input", "cache_read", "write_5m", "write_1h", "output"]        // in the order of TokenKind.allCases
    static let columns = kinds.map { "p_" + $0 }
    static let usd = "(" + kinds.map { "coalesce(p.p_\($0),0)*r.\($0)" }.joined(separator: "+") + ")/1e6"
    static let priced = "(" + kinds.map { "iif(p.p_\($0) IS NULL,0,r.\($0))" }.joined(separator: "+") + ")"

    static func list(_ source: String, _ values: [Database.Value], _ prices: PriceBook?, _ db: isolated Database) throws -> String {
        let price = Pricer(prices), words = UsageStore.Lookup(prices)
        let used = try db.run("""
            SELECT x.*,m.text model_text,v.text provider_text FROM (SELECT r.model,r.provider,r.fast,r.band,min(r.at) a,max(r.at) b FROM \(source) GROUP BY 1,2,3,4) x
            LEFT JOIN usage_name m ON m.id=x.model LEFT JOIN usage_name v ON v.id=x.provider
            """, values)
        var out: [String] = []
        for r in used {
            func n(_ k: String) -> Int64 { r[k]?.int ?? 0 }
            guard let a = r["a"]?.double, let b = r["b"]?.double else { continue }
            let model = r["model_text"]?.string ?? "", provider = r["provider_text"]?.string.flatMap(Provider.init(rawValue:)), fast = n("fast") != 0 || words.model(model).fast
            // A change at the very moment of the last answer counts for it.
            let changes = Set(prices?.changes(from: Date(timeIntervalSince1970: a), to: Date(timeIntervalSince1970: b.nextUp)).map(\.timeIntervalSince1970) ?? []).sorted()
            var spans: [(since: Double, rates: String)] = []
            for since in [a] + changes {
                // A million of one kind costs its price, by the same rules as everywhere else.
                let each = TokenKind.allCases.map { price.cost(million($0), model: model, provider: provider, at: Date(timeIntervalSince1970: since), band: Int(n("band")), fast: fast) }
                let rates = each.map { $0.usd.map { "\($0)" } ?? "NULL" }.joined(separator: ",") + (each.contains { $0.fast > 0 } ? ",1" : ",0")
                if spans.last?.rates != rates { spans.append((since, rates)) }
            }
            // The first has no beginning: a fraction of a second written out and read again need not be the same.
            for (i, s) in spans.enumerated() { out.append("(\(n("model")),\(n("provider")),\(n("fast")),\(n("band")),\(i == 0 ? -1e15 : s.since),\(i + 1 < spans.count ? spans[i + 1].since : 1e15),\(s.rates))") }
        }
        return out.isEmpty ? "SELECT \(Array(repeating: "NULL", count: 7 + kinds.count).joined(separator: ",")) WHERE 0" : "VALUES " + out.joined(separator: ",")
    }
    private static func million(_ k: TokenKind) -> UsageTokens {
        let n = 1_000_000
        return switch k { case .newInput: .init(newInput: n); case .cacheRead: .init(cacheRead: n); case .cacheWrite5m: .init(cacheWrite5m: n); case .cacheWrite1h: .init(cacheWrite1h: n); case .output: .init(output: n) }
    }
}
