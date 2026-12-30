import Foundation

public struct ToolTotal: Codable, Sendable, Hashable {
    public struct Model: Codable, Sendable, Hashable {
        public var name: String, tokens: UsageTokens, searches: Int, usd: Double?
        public init(name: String, tokens: UsageTokens, searches: Int = 0, usd: Double? = nil) { self.name = name; self.tokens = tokens; self.searches = searches; self.usd = usd }
    }
    public var chat: String, began: Date, until: Date, models: [Model]
    public init(chat: String, began: Date, until: Date, models: [Model]) { self.chat = chat; self.began = began; self.until = until; self.models = models }

    // The usual wire dates lose the fraction of a second that decides between two exits.
    enum CodingKeys: String, CodingKey { case chat, began, until, models }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        chat = try c.decode(String.self, forKey: .chat); models = try c.decode([Model].self, forKey: .models)
        began = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .began)); until = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .until))
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(chat, forKey: .chat); try c.encode(models, forKey: .models)
        try c.encode(began.timeIntervalSince1970, forKey: .began); try c.encode(until.timeIntervalSince1970, forKey: .until)
    }
}

public struct UsageOutside: Codable, Sendable, Hashable {
    public var chats = 0, total = UsageTokens(), figures = UsageFigures(), models: [UsageRow] = [], apps: [UsageRow] = []
    public var searches = 0, toolUSD: Double?, edge = 0, edgeFigures = UsageFigures(), unread = 0
    public var isVisible: Bool {
        unread > 0 || (chats > 0 || edge > 0) && (figures.tokens.total > 0 || edgeFigures.tokens.total > 0 || searches > 0)
    }
    public init() {}
    enum CodingKeys: String, CodingKey { case chats, total = "tool_total", figures, models, apps, searches, toolUSD = "tool_usd", edge, edgeFigures = "edge_figures", unread }
}
