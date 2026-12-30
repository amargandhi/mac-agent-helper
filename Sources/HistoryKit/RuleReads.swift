import Foundation
import HelperCore

extension HistoryEngine: RuleListing {
    public func ruleFiles(_ part: String?, limit: Int) async throws -> RuleFiles {
        try await prepare(); return try await context.db.reading { try RuleTexts.files(part, limit: min(RuleFile.most, max(1, limit)), $0) }
    }
    public func ruleWords(_ mark: String) async throws -> RuleWords? { try await prepare(); return try await context.db.reading { try RuleTexts.words(mark, $0) } }
}

extension RuleTexts {
    private typealias Row = [String: Database.Value]
    private static func date(_ r: Row, _ k: String) -> Date { Date(timeIntervalSince1970: r[k]?.double ?? 0) }
    private static func hex(_ r: Row) -> String { if case .blob(let d)? = r["hash"] { JobTables.hex(d) } else { "" } }
    private static func kind(_ r: Row) -> JobCard.Rule.Kind { r["kind"]?.int.flatMap { JobCard.Rule.Kind(rawValue: Int($0)) } ?? .other }

    static func files(_ part: String?, limit: Int, _ d: isolated Database) throws -> RuleFiles {
        let isPart = part == nil ? "" : "WHERE instr(lower(place),lower(?))>0", a: [Database.Value] = part.map { [.text($0)] } ?? []
        let total = Int(try d.run("SELECT count(DISTINCT place) n FROM rule_place \(isPart)", a).first?["n"]?.int ?? 0)
        let shown = try d.run("SELECT place,max(last) t FROM rule_place \(isPart) GROUP BY place ORDER BY t DESC,place LIMIT ?", a + [.int(Int64(limit))]).compactMap { $0["place"]?.string }
        guard !shown.isEmpty else { return RuleFiles(files: [], total: total, isReading: try RulePast.isLeft(d)) }
        let list = String(decoding: try JSONEncoder().encode(shown), as: UTF8.self), chosen = "p.place IN (SELECT value FROM json_each(?))"
        var chats: [Int64: Int] = [:], all: [String: Int] = [:], projects: [String: [RuleFile.Use]] = [:], out: [String: RuleFile] = [:]
        for r in try d.run("SELECT rule,count(DISTINCT run) n FROM job_rule_use WHERE rule IN (SELECT p.rule FROM rule_place p WHERE \(chosen)) GROUP BY rule", [.text(list)]) { if let i = r["rule"]?.int { chats[i] = Int(r["n"]?.int ?? 0) } }
        for r in try d.run("SELECT p.place,count(DISTINCT u.run) n FROM rule_place p JOIN job_rule_use u ON u.rule=p.rule WHERE \(chosen) GROUP BY p.place", [.text(list)]) { if let p = r["place"]?.string { all[p] = Int(r["n"]?.int ?? 0) } }
        for r in try d.run("""
            SELECT p.place,n.text name,count(DISTINCT u.run) c FROM rule_place p JOIN job_rule_use u ON u.rule=p.rule JOIN run_fact f ON f.run=u.run AND f.mac=u.mac JOIN usage_name n ON n.id=f.project
            WHERE \(chosen) AND n.text<>'' GROUP BY p.place,f.project ORDER BY c DESC,name
            """, [.text(list)]) { if let p = r["place"]?.string, let n = r["name"]?.string, projects[p, default: []].count < RuleFile.usesShown { projects[p, default: []].append(.init(name: n, chats: Int(r["c"]?.int ?? 0))) } }
        for r in try d.run("""
            SELECT p.place,p.kind,p.rule,p.first,p.last,j.hash,j.name,j.bytes,t.rule IS NOT NULL saved FROM rule_place p JOIN job_rules j ON j.id=p.rule LEFT JOIN rule_text t ON t.rule=p.rule
            WHERE \(chosen) ORDER BY p.last DESC,p.first DESC,p.rule DESC
            """, [.text(list)]) {
            guard let p = r["place"]?.string, let rule = r["rule"]?.int else { continue }
            var f = out[p] ?? RuleFile(place: p, kind: kind(r), name: r["name"]?.string, versions: [], inAll: 0, chats: all[p] ?? 0, projects: projects[p] ?? [])
            f.inAll += 1; if f.versions.count < RuleFile.versionsShown { f.versions.append(.init(mark: hex(r), bytes: Int(r["bytes"]?.int ?? 0), first: date(r, "first"), last: date(r, "last"), chats: chats[rule] ?? 0, saved: r["saved"]?.int == 1)) }
            out[p] = f
        }
        return RuleFiles(files: shown.compactMap { out[$0] }, total: total, isReading: try RulePast.isLeft(d))
    }

    static func words(_ mark: String, _ d: isolated Database) throws -> RuleWords? {
        let m = mark.lowercased(); guard (6...32).contains(m.utf8.count), m.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        let found = try d.run("SELECT j.*,t.body FROM job_rules j LEFT JOIN rule_text t ON t.rule=j.id WHERE substr(lower(hex(j.hash)),1,?)=? LIMIT 2", [.int(Int64(m.utf8.count)), .text(m)])
        guard found.count == 1, let r = found.first, let id = r["id"]?.int else { return nil }
        func uses(_ column: String) throws -> [RuleFile.Use] {
            try d.run("SELECT n.text name,count(DISTINCT u.run) c FROM job_rule_use u JOIN run_fact f ON f.run=u.run AND f.mac=u.mac JOIN usage_name n ON n.id=f.\(column) WHERE u.rule=? AND n.text<>'' GROUP BY f.\(column) ORDER BY c DESC,name LIMIT 100", [.int(id)])
                .compactMap { r in r["name"]?.string.map { .init(name: $0, chats: Int(r["c"]?.int ?? 0)) } }
        }
        return RuleWords(mark: hex(r), kind: kind(r), name: r["name"]?.string, bytes: Int(r["bytes"]?.int ?? 0), chats: Int(try d.run("SELECT count(DISTINCT run) n FROM job_rule_use WHERE rule=?", [.int(id)]).first?["n"]?.int ?? 0),
                         places: try d.run("SELECT place,first,last FROM rule_place WHERE rule=? ORDER BY last DESC,place LIMIT 200", [.int(id)]).compactMap { p in p["place"]?.string.map { .init(place: $0, first: date(p, "first"), last: date(p, "last")) } },
                         projects: try uses("project"), providers: try uses("provider"), text: r["body"]?.string)
    }
}
