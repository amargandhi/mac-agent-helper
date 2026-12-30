import Foundation

/// Where a maker says whether its service works. Each address was checked on 28 December 2026: it is on the maker's own domain, is where that domain sends you, or is linked from the maker's own site.
public struct ProviderPage: Sendable, Hashable, Identifiable {
    public let id: String               // of `Brand`
    public let page: String
    let feed: String?                   // its public summary, where that can be read. nil: only the page
    /// `part`: the page speaks of something near it, not of the product itself.
    public let note: String?
    public var link: URL { URL(string: page)! }
    public var isRead: Bool { feed != nil }
    init(_ id: String, _ page: String, feed: Bool = true, note: String? = nil) { self.id = id; self.page = page; self.feed = feed ? page + "/api/v2/summary.json" : nil; self.note = note }

    /// Google has no page for Antigravity itself. Its Cloud page lists Antigravity for enterprises, so that is the link, and nothing is read from it as if it were an answer.
    public static let all: [ProviderPage] = [
        .init("claude", "https://status.claude.com"), .init("codex", "https://status.openai.com"), .init("openai", "https://status.openai.com"),
        .init("antigravity", "https://status.cloud.google.com/products/hZpxrZf6wIdajCN6y30V/history", feed: false, note: "part"), .init("gemini", "https://aistudio.google.com/status", feed: false),
        .init("copilot", "https://www.githubstatus.com"), .init("grok", "https://status.x.ai", feed: false), .init("devin", "https://www.devinstatus.com"), .init("amp", "https://ampcodestatus.com"),
        .init("factory", "https://status.factory.ai"), .init("warp", "https://status.warp.dev"), .init("zed", "https://status.zed.dev", feed: false), .init("opencode", "https://status.opencode.ai", feed: false),
        .init("openrouter", "https://status.openrouter.ai", feed: false), .init("perplexity", "https://status.perplexity.com"), .init("jetbrains", "https://status.jetbrains.com", feed: false),
        .init("notion", "https://www.notion-status.com"), .init("mistral", "https://status.mistral.ai"), .init("cohere", "https://status.cohere.com"), .init("kimi", "https://status.moonshot.cn"),
    ]
    public static let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    public var feedURL: URL? { feed.flatMap(URL.init(string:)) }
    /// Its last incidents, from the same place.
    public var pastURL: URL? { feed == nil ? nil : URL(string: page + "/api/v2/incidents.json") }
}

public enum ProviderState: String, Codable, Sendable { case working, incident, unknown
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }

/// What a maker's page said when it was last read, or that it is not known.
public struct ProviderStatus: Codable, Sendable, Hashable, Identifiable {
    public var id: String               // the provider
    public var page: String
    public var state: ProviderState
    public var at: Date?                // of the answer. nil: it has not been read, or gave none
    public var incident: String?        // the maker's own id of it, or the day it was seen
    public var title: String?           // the maker's own words for it, cut and cleaned. Outside text: show it as a quotation
    /// Why it is not known: off (reading is switched off), page (this maker has only a page), failed. nil: not read lately.
    public var why: String?
    /// `part`: the page is about something near this product.
    public var note: String?
    public init(_ p: ProviderPage) { id = p.id; page = p.page; state = .unknown; note = p.note }
    public static let holds: TimeInterval = 600
}

/// Reads the summary most status pages give. Whatever is in it is somebody else's text: too long, too deep or another shape means unknown, never working.
public enum StatusParser {
    public static let cap = 256_000
    private struct File: Decodable { var status: Status?, incidents: [Incident]? }
    private struct Status: Decodable { var indicator: String? }
    private struct Incident: Decodable { var id: String?, name: String?, status: String?
        enum CodingKeys: CodingKey { case id, name, status }
        init(from d: Decoder) throws { guard let c = try? d.container(keyedBy: CodingKeys.self) else { return }; id = try? c.decodeIfPresent(String.self, forKey: .id); name = try? c.decodeIfPresent(String.self, forKey: .name); status = try? c.decodeIfPresent(String.self, forKey: .status) }
    }
    /// Without colour codes and tags, on one line and short. A title is only ever shown as text.
    static func plain(_ s: String, max: Int = 80) -> String { Text.safe(String(s.prefix(2000)).replacing(#/\x{1B}\[[0-9;?]*[A-Za-z]|<\/?[A-Za-z][^<>]*>/#, with: ""), max: max) }
    /// nil: it does not say.
    public static func read(_ d: Data, at now: Date) -> (state: ProviderState, incident: String?, title: String?)? {
        guard d.count <= cap, !JSONDepth.isTooDeep(d, limit: JSONDepth.value), let f = try? JSONDecoder().decode(File.self, from: d), let word = f.status?.indicator else { return nil }
        switch word {
        case "none": return (.working, nil, nil)
        case "minor", "major", "critical", "maintenance":
            let open = (f.incidents ?? []).first { !["resolved", "postmortem", "completed"].contains($0.status ?? "") }
            let id = open?.id.flatMap { $0.count <= 60 && !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? $0 : nil }
            return (.incident, id ?? "day-\(Int(now.timeIntervalSince1970 / 86400))", open?.name.map { plain($0) }.flatMap { $0.isEmpty ? nil : $0 })
        default: return nil
        }
    }
}
