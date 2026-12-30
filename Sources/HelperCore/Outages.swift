import Foundation

/// One incident as a provider's own status page tells of it. Its words are outside text: show them as a quotation.
public struct ProviderOutage: Codable, Sendable, Hashable, Identifiable {
    public var id: String { provider + "/" + incident }
    public var provider: String, incident: String
    public var title: String
    public var impact: String           // none, minor, major, critical, maintenance or unknown, as the page has it
    public var state: String            // investigating, identified, monitoring, resolved, postmortem or unknown
    public var parts: [String]          // what the page says was affected. Empty: it does not say
    public var from: Date, until: Date? // nil: not over yet, or the page does not say
    public init(provider: String, incident: String, title: String, impact: String, state: String, parts: [String] = [], from: Date, until: Date? = nil) {
        self.provider = provider; self.incident = incident; self.title = title; self.impact = impact; self.state = state; self.parts = parts; self.from = from; self.until = until
    }
}

/// What status pages said of the past, kept for good. A page lists its last 25 or 50 incidents, so a few reads a day miss nothing.
public enum Outages {
    public static let cap = 1_000_000, every: TimeInterval = 6 * 3600, again: TimeInterval = 3600
    static let schema = "CREATE TABLE IF NOT EXISTS provider_outage(provider TEXT NOT NULL, incident TEXT NOT NULL, began REAL NOT NULL, ended REAL, impact TEXT NOT NULL, state TEXT NOT NULL, title TEXT NOT NULL, parts TEXT NOT NULL, PRIMARY KEY(provider,incident)) WITHOUT ROWID"
    static let key = "outages.next"

    /// The pages of the providers whose chats are read here. One that has no list of incidents is left out.
    public static var pages: [ProviderPage] { Provider.allCases.compactMap { ProviderPage.byID[$0.rawValue] }.filter(\.isRead) }

    private struct File: Decodable { var incidents: [Lossy] }
    /// One that makes no sense is left out, not the whole page.
    private struct Lossy: Decodable { var value: Incident?; init(from d: Decoder) throws { value = try? Incident(from: d) } }
    private struct Incident: Decodable { var id: String, name: String?, status: String?, impact: String?, created_at: String?, started_at: String?, resolved_at: String?, components: [Part]? }
    private struct Part: Decodable { var name: String? }
    private static func date(_ s: String?) -> Date? {
        guard let s, s.utf8.count <= 40 else { return nil }
        let d = (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))) ?? (try? Date(s, strategy: .iso8601))
        return d.flatMap { (1_400_000_000...4_000_000_000).contains($0.timeIntervalSince1970) ? $0 : nil }
    }
    private static func word(_ s: String?, _ known: Set<String>) -> String { s.flatMap { known.contains($0) ? $0 : nil } ?? "unknown" }

    /// nil: this is no list of incidents. An empty list is one.
    public static func read(_ d: Data, provider: String) -> [ProviderOutage]? {
        guard d.count <= cap, !JSONDepth.isTooDeep(d, limit: JSONDepth.value), let f = try? JSONDecoder().decode(File.self, from: d) else { return nil }
        return f.incidents.prefix(200).compactMap(\.value).compactMap { i in
            guard !i.id.isEmpty, i.id.utf8.count <= 60, i.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }), let from = date(i.started_at) ?? date(i.created_at) else { return nil }
            let end = date(i.resolved_at).flatMap { $0 >= from ? $0 : nil }
            return ProviderOutage(provider: provider, incident: i.id, title: StatusParser.plain(i.name ?? "", max: 160), impact: word(i.impact, ["none", "minor", "major", "critical", "maintenance"]),
                                  state: word(i.status, ["investigating", "identified", "monitoring", "resolved", "postmortem"]),
                                  parts: (i.components ?? []).prefix(12).compactMap(\.name).map { StatusParser.plain($0, max: 60) }.filter { !$0.isEmpty }, from: from, until: end)
        }
    }

    public static func isDue(_ now: Date, _ db: isolated Database) throws -> Bool {
        guard try SavedPart.outages.isOn(db) else { return false }
        guard let next = try db.get(key).flatMap(Double.init) else { return true }
        let left = next - now.timeIntervalSince1970; return left <= 0 || left > every        // the clock may have been put back
    }
    /// `all`: what each page said. nil for one that gave no answer: what was known of it stays, and it is asked again sooner.
    public static func save(_ all: [[ProviderOutage]?], now: Date, _ db: isolated Database) throws {
        try db.set(key, String(now.timeIntervalSince1970 + (all.contains { $0 == nil } ? again : every)))
        guard try SavedPart.outages.isOn(db) else { return }
        try db.run(schema)
        for o in all.compactMap({ $0 }).joined() {
            // What an incident once hit is not lost when the page is tidied later.
            try db.run("""
                INSERT INTO provider_outage VALUES(?1,?2,?3,?4,?5,?6,?7,?8) ON CONFLICT(provider,incident) DO UPDATE SET began=excluded.began,ended=coalesce(excluded.ended,ended),
                impact=excluded.impact,state=excluded.state,title=excluded.title,parts=iif(excluded.parts='[]',parts,excluded.parts)
                WHERE began<>excluded.began OR ended IS NOT coalesce(excluded.ended,ended) OR impact<>excluded.impact OR state<>excluded.state OR title<>excluded.title OR excluded.parts NOT IN (parts,'[]')
                """, [.text(o.provider), .text(o.incident), .real(o.from.timeIntervalSince1970), o.until.map { .real($0.timeIntervalSince1970) } ?? .null, .text(o.impact), .text(o.state), .text(o.title),
                      .text(String(decoding: try JSONEncoder().encode(o.parts), as: UTF8.self))])
        }
    }
    /// Those that touch this time, newest first. nil: no page was ever read, which is not the same as no outage.
    public static func list(from: Date, to: Date, _ db: isolated Database) throws -> [ProviderOutage]? {
        guard try !db.run("SELECT 1 x FROM sqlite_master WHERE name='provider_outage'").isEmpty else { return nil }
        return try db.run("SELECT * FROM provider_outage WHERE began<=?2 AND (ended IS NULL OR ended>=?1) ORDER BY began DESC,provider,incident", [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)]).compactMap { r in
            guard let p = r["provider"]?.string, let i = r["incident"]?.string, let began = r["began"]?.double else { return nil }
            return ProviderOutage(provider: p, incident: i, title: r["title"]?.string ?? "", impact: r["impact"]?.string ?? "unknown", state: r["state"]?.string ?? "unknown",
                                  parts: (r["parts"]?.string).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [], from: Date(timeIntervalSince1970: began), until: r["ended"]?.double.map(Date.init(timeIntervalSince1970:)))
        }
    }
}
