import Foundation
import HelperCore

extension HistoryEngine: ColdReading {
    public func coldChats(_ asks: [PaceAsk], prices: any PriceBook, now: Date) async throws -> [String: ColdFacts] {
        let supported = asks.filter { $0.provider == .claude || $0.provider == .codex }
        guard !supported.isEmpty else { return [:] }
        try await prepare()
        return try await context.db.reading { db in
            let t = now.timeIntervalSince1970, price = Pricer(prices)
            var result: [String: ColdFacts] = [:]
            for ask in supported {
                let claude = ask.provider == .claude
                var values: [Database.Value] = [.real(t - 86400), .real(t), .text(ask.provider.rawValue), .text(ask.account)]
                // UsageStore.account's CASE, binding names in the same statement even for an account known only by an alias.
                let aliases = ask.aliases ?? []
                func name(_ s: String) -> String { values.append(.text(s)); return "(SELECT id FROM usage_name WHERE text=?\(values.count))" }
                var who = "account=(SELECT id FROM usage_name WHERE text=?4)"
                if !aliases.isEmpty {
                    var cases = ""
                    for a in aliases { cases += " WHEN mac=\(name(a.mac)) AND account=\(name(a.id)) THEN \(a.account == ask.account ? 1 : 0)" }
                    for (id, group) in Dictionary(grouping: aliases, by: \.id) {
                        let matches = group.allSatisfy { $0.account == ask.account } && !aliases.contains { $0.account == id }
                        cases += " WHEN mac=0 AND account=\(name(id)) THEN \(matches ? 1 : 0)"
                    }
                    who = "(CASE\(cases) ELSE \(who) END)"
                }
                // As in the run reports, a sub-agent has its own run under its parent's chat.
                let filter = "run=chat AND chat<>0 AND provider=(SELECT id FROM usage_name WHERE text=?3) AND account<>0 AND \(who)"
                // A read can follow the last write, even across the start of the day.
                let lifetime = claude ? """
                    CASE WHEN coalesce(last.hourly, (SELECT write_1h>write_5m FROM usage_request INDEXED BY usage_request_chat
                      WHERE chat=last.run AND at<=last.at AND (write_1h>0 OR write_5m>0) AND \(filter)
                      ORDER BY at DESC,key DESC LIMIT 1)) THEN 3600 ELSE 300 END
                    """ : "1800"
                let rows = try db.run("""
                    WITH last AS (
                      SELECT run,at,model,fast,new_input+cache_read+write_5m+write_1h+output size,
                        CASE WHEN write_1h>0 OR write_5m>0 THEN write_1h>write_5m END hourly,
                        row_number() OVER (PARTITION BY run ORDER BY at DESC,key DESC) n
                      FROM usage_request INDEXED BY usage_request_at WHERE at>=?1 AND at<=?2 AND \(filter))
                    SELECT at+(\(lifetime)) expiry,size,fast,m.text model FROM last LEFT JOIN usage_name m ON m.id=last.model
                    WHERE n=1 AND size>=20000 ORDER BY expiry
                    """, values)
                var facts = ColdFacts(cold: 0, warm: 0, tokens: 0, work: 0, coldAt: [])
                for r in rows {
                    guard let expiry = r["expiry"]?.double, let count = r["size"]?.int else { continue }
                    if expiry >= t {
                        facts.warm += 1
                        if facts.coldAt.count < 20 { facts.coldAt.append(Date(timeIntervalSince1970: expiry)) }
                        continue
                    }
                    let size = Int(count); facts.cold += 1; facts.tokens += size
                    let tokens = claude ? UsageTokens(cacheWrite1h: size) : UsageTokens(newInput: size)
                    let band = prices.sizeSteps.filter { $0 < size }.max() ?? 0
                    guard let work = facts.work, let model = r["model"]?.string, let fast = r["fast"]?.int,
                          let usd = price.cost(tokens, model: model, provider: ask.provider, at: now, band: band, fast: false).usd,
                          let use = prices.use(fast: fast != 0, model: model, provider: ask.provider, plan: ask.plan, at: now) else { facts.work = nil; continue }
                    facts.work = work + usd * use
                }
                result[ask.account] = facts
            }
            return result
        }
    }
}
