import Foundation

// Tokens and what they would cost, as the panel, the main window and `MacAgentHelper usage` show them.
// Tokens are stored; cost is worked out when asked, so a corrected price needs no recount.

/// The five kinds that are billed. Thinking is already inside output and is never added to it.
public enum TokenKind: String, Codable, Sendable, CaseIterable { case newInput = "new_input", cacheRead = "cache_read", cacheWrite5m = "cache_write_5m", cacheWrite1h = "cache_write_1h", output }

public struct UsageTokens: Codable, Sendable, Hashable {
    public var newInput = 0, cacheRead = 0, cacheWrite5m = 0, cacheWrite1h = 0, output = 0
    public var thinking = 0               // part of output
    public init(newInput: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, output: Int = 0, thinking: Int = 0) { self.newInput = newInput; self.cacheRead = cacheRead; self.cacheWrite5m = cacheWrite5m; self.cacheWrite1h = cacheWrite1h; self.output = output; self.thinking = thinking }
    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    public var input: Int { newInput + cacheRead + cacheWrite }
    public var total: Int { input + output }
    /// Share of all input that came from the cache, 0...1.
    public var cacheHit: Double? { input > 0 ? Double(cacheRead) / Double(input) : nil }
    public subscript(_ k: TokenKind) -> Int { switch k { case .newInput: newInput; case .cacheRead: cacheRead; case .cacheWrite5m: cacheWrite5m; case .cacheWrite1h: cacheWrite1h; case .output: output } }
    public static func += (a: inout Self, b: Self) { a.newInput += b.newInput; a.cacheRead += b.cacheRead; a.cacheWrite5m += b.cacheWrite5m; a.cacheWrite1h += b.cacheWrite1h; a.output += b.output; a.thinking += b.thinking }
    enum CodingKeys: String, CodingKey { case newInput = "new_input", cacheRead = "cache_read", cacheWrite5m = "cache_write_5m", cacheWrite1h = "cache_write_1h", output, thinking }
}

/// Always an "API estimate", never money spent: a subscription is billed separately.
public struct UsageCost: Codable, Sendable, Hashable {
    public var priced = 0, unpriced = 0   // tokens with and without a price
    public var fast = 0                   // priced tokens that ran at a faster, dearer setting; the normal price is used
    public var savedByCache: Double?      // cache reads at the new-input price, less what they and the cache writes cost
    private var dollars = 0.0
    public var incomplete = false         // known requests are missing, even if every visible token has a price
    public init(usd: Double = 0, priced: Int = 0, unpriced: Int = 0, fast: Int = 0, savedByCache: Double? = nil) { dollars = usd; self.priced = priced; self.unpriced = unpriced; self.fast = fast; self.savedByCache = savedByCache }
    /// The priced tokens only. nil when there are tokens and none of them has a price: that is not $0.
    public var usd: Double? { priced == 0 && (unpriced > 0 || incomplete) ? nil : dollars }
    public var isFloor: Bool { incomplete || unpriced > 0 || fast > 0 }
    /// "$31", "At least $31" or "No price yet". What is known is never rounded up to more than is known, nor down to nothing.
    public var words: String { usd.map { !isFloor ? UsageWords.money($0) : $0 > 0 && $0 < 0.01 ? "Under $0.01 · partial" : "At least " + UsageWords.money($0 >= 10 ? $0.rounded(.down) : (($0 * 100 + 1e-7).rounded(.down) / 100)) } ?? "No price yet" }
    public static func += (a: inout Self, b: Self) {
        // A saving that is not known makes the sum not known: the missing part could cancel the rest.
        if a.priced + a.unpriced == 0 { a.savedByCache = b.savedByCache } else if b.priced + b.unpriced > 0 { a.savedByCache = a.savedByCache.flatMap { x in b.savedByCache.map { x + $0 } } }
        a.incomplete = a.incomplete || b.incomplete
        a.dollars += b.dollars; a.priced += b.priced; a.unpriced += b.unpriced; a.fast += b.fast
    }
    enum CodingKeys: String, CodingKey { case usd, words, incomplete, priced = "priced_tokens", unpriced = "unpriced_tokens", fast = "fast_tokens", savedByCache = "saved_by_cache_usd" }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); dollars = try c.decodeIfPresent(Double.self, forKey: .usd) ?? 0
        incomplete = try c.decodeIfPresent(Bool.self, forKey: .incomplete) ?? false
        priced = try c.decode(Int.self, forKey: .priced); unpriced = try c.decode(Int.self, forKey: .unpriced); fast = try c.decode(Int.self, forKey: .fast); savedByCache = try c.decodeIfPresent(Double.self, forKey: .savedByCache)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self); try c.encode(usd, forKey: .usd); try c.encode(words, forKey: .words)
        if incomplete { try c.encode(true, forKey: .incomplete) }
        try c.encode(priced, forKey: .priced); try c.encode(unpriced, forKey: .unpriced); try c.encode(fast, forKey: .fast); try c.encodeIfPresent(savedByCache, forKey: .savedByCache)
    }
}

public struct UsageFigures: Codable, Sendable, Hashable {
    public var tokens = UsageTokens(), cost = UsageCost(), requests = 0
    public var chats: Int?                // subagents belong to their parent chat. Only counted for a whole period
    /// How long agents worked: the time between two requests of one chat, unless it is over ten minutes. Two chats side by side count twice. nil: not asked for.
    public var seconds: Double? = nil
    public init(tokens: UsageTokens = .init(), cost: UsageCost = .init(), requests: Int = 0, chats: Int? = nil) { self.tokens = tokens; self.cost = cost; self.requests = requests; self.chats = chats }
    public static func += (a: inout Self, b: Self) { a.tokens += b.tokens; a.cost += b.cost; a.requests += b.requests; if let s = b.seconds { a.seconds = (a.seconds ?? 0) + s } }
}

public enum UsageRange: String, Codable, Sendable, CaseIterable { case last24h = "24h", today, days7 = "7d", days30 = "30d", days90 = "90d", month, reset, custom
    public var title: String { switch self { case .last24h: "Last 24 hours"; case .today: "Today"; case .days7: "Last 7 days"; case .days30: "Last 30 days"; case .days90: "Last 90 days"; case .month: "This month"; case .reset: "Since reset"; case .custom: "Custom" } } }
public enum UsageGroup: String, Codable, Sendable, CaseIterable { case account, mac, provider, model, app, project, chat, day, hour
    public var title: String { self == .mac ? "Mac" : rawValue.capitalized } }

public struct UsageQuery: Codable, Sendable, Hashable {
    public var range: UsageRange
    public var from: Date?, to: Date?     // custom; for `reset` the start of the window
    public var by: UsageGroup?
    public var account: String?, mac: String?, provider: Provider?, model: String?, project: String?, chat: String?
    public var providers: [Provider]? = nil
    public var app: String? = nil         // the app that ran the agent, by its one name: "T3 Code"
    public var compare: Bool              // with the equal period before
    public var lines: Bool? = nil         // also what each of the first rows used in each bar, for the lines of a chart
    public var aliases: [UsageAlias]? = nil   // filled in by the helper, never part of an answer
    public var zone: String?              // the viewer's time zone; nil = this Mac's
    public init(_ range: UsageRange = .days30, from: Date? = nil, to: Date? = nil, by: UsageGroup? = nil, account: String? = nil, mac: String? = nil, provider: Provider? = nil, model: String? = nil, project: String? = nil, chat: String? = nil, compare: Bool = true, zone: String? = nil) { self.range = range; self.from = from; self.to = to; self.by = by; self.account = account; self.mac = mac; self.provider = provider; self.model = model; self.project = project; self.chat = chat; self.compare = compare; self.zone = zone }
    /// Keep the single-provider wire format and one order for equivalent selections.
    package mutating func normaliseProviders() throws {
        guard let providers else { return }
        guard provider == nil, !providers.isEmpty else { throw Failure(.usage, "Choose one provider or a non-empty list of providers.") }
        let ordered = Provider.allCases.filter(providers.contains)
        if ordered.count == 1 { provider = ordered.first; self.providers = nil }
        else { self.providers = ordered }
    }
    package var selectedProviders: [Provider]? { provider.map { [$0] } ?? providers }

    /// What the panel asks for each time it opens: daily bars for 30 days. Today is the last bar.
    public static let panel = UsageQuery(.days30, compare: false)
}

/// One account can have another id on another Mac, and two accounts the same one: each Mac makes it from what the tool said there.
public struct UsageAlias: Codable, Sendable, Hashable { public var mac: String, id: String, account: String
    public init(mac: String, id: String, account: String) { self.mac = mac; self.id = id; self.account = account } }

/// One bar of the chart, stacked by provider.
public struct UsageBar: Codable, Sendable, Identifiable, Hashable {
    public struct Part: Codable, Sendable, Hashable { public var provider: Provider, figures: UsageFigures
        public init(provider: Provider, figures: UsageFigures) { self.provider = provider; self.figures = figures } }
    public var from: Date, to: Date, figures: UsageFigures, parts: [Part]
    public var counted: Bool              // false: not read yet on every Mac, so an empty bar is not "nothing used"
    public var id: Date { from }
    public init(from: Date, to: Date, figures: UsageFigures = .init(), parts: [Part] = [], counted: Bool = true) { self.from = from; self.to = to; self.figures = figures; self.parts = parts; self.counted = counted }
}
/// One line of a breakdown. An empty id is what could not be told: "Account not known".
public struct UsageRow: Codable, Sendable, Identifiable, Hashable {
    public var id: String, title: String, detail: String?, provider: Provider?, figures: UsageFigures, share: Double   // of all tokens, 0...1
    public var variants: [UsageVariant]?     // by model only. Already included in figures. Older helpers omit this.
    public var noPublicPrice: Bool?, variantsIncomplete: Bool?
    public init(id: String, title: String, detail: String? = nil, provider: Provider? = nil, figures: UsageFigures, share: Double) { self.id = id; self.title = title; self.detail = detail; self.provider = provider; self.figures = figures; self.share = share }
}
public struct UsageVariant: Codable, Sendable, Hashable {
    public var effort: String?, fast: Bool?, ids: [String], figures: UsageFigures
    public init(effort: String?, fast: Bool?, ids: [String], figures: UsageFigures) { self.effort = effort; self.fast = fast; self.ids = ids; self.figures = figures }
}
/// What one row used in each bar of the period, only when `lines` was asked for. The tokens read again from the cache stand apart: they are most of all tokens and little of the cost.
public struct UsageLine: Codable, Sendable, Hashable, Identifiable { public var id: String, new: [Int], cached: [Int], usd: [Double]
    public init(id: String, bars: Int) { self.id = id; new = Array(repeating: 0, count: bars); cached = new; usd = Array(repeating: 0, count: bars) }
    public mutating func add(_ f: UsageFigures, at i: Int) { guard new.indices.contains(i) else { return }; cached[i] += f.tokens.cacheRead; new[i] += f.tokens.total - f.tokens.cacheRead; usd[i] += f.cost.usd ?? 0 }
    /// How many rows get one.
    public static let most = 6
}
public struct UsagePrevious: Codable, Sendable, Hashable { public var from: Date, to: Date, figures: UsageFigures
    public var line: UsageLine? = nil     // the whole of that period, bar by bar
    public init(from: Date, to: Date, figures: UsageFigures) { self.from = from; self.to = to; self.figures = figures } }

/// How far back the chats on each Mac have been read. The newest are read first.
public struct UsageCoverage: Codable, Sendable, Hashable {
    public struct Mac: Codable, Sendable, Identifiable, Hashable {
        public var id: String, title: String
        public var complete: Bool         // every chat on it has been read
        public var from: Date?, to: Date? // read so far. from is nil once complete, and while nothing has been read
        public var state: Freshness       // last_known: the Mac is offline and these are its figures as of `to`
        public var filesLeft: Int, notRead: Int, files: Int?
        public var accountsComplete: Bool?    // peer confirmed that the last page includes account corrections
        public var reading: Backlog?      // this Mac only: how far the first reading is. nil once it is done
        public var removed: Bool?         // no longer in the list of Macs. It owes no figures after `to`
        public var failed: Int?           // of notRead, those that should have been read. Without them the figures have a gap
        public init(id: String, title: String, complete: Bool = false, from: Date? = nil, to: Date? = nil, state: Freshness = .unknown, filesLeft: Int = 0, notRead: Int = 0) { self.id = id; self.title = title; self.complete = complete; self.from = from; self.to = to; self.state = state; self.filesLeft = filesLeft; self.notRead = notRead }
        /// A Mac counts every few minutes, so what it wrote last may be this late without being missing.
        public static let delay: TimeInterval = 1200
        /// Whether everything in this time has been read. Up to now counts as read while the Mac is live.
        public func covers(_ start: Date, _ end: Date, now: Date) -> Bool {
            if removed == true, to.map({ start >= $0 }) ?? true { return true }
            guard let to, isWhole || from.map({ $0 <= start }) ?? false else { return false }
            // With files known to be waiting, what is missing is not only the last few minutes' lateness.
            let end = min(end, removed == true ? to : now); return to >= end || state == .live && filesLeft == 0 && end.timeIntervalSince(to) < Self.delay
        }
        /// Whether it has been read back to this moment, however long ago that was. Callers check `state` for the rest.
        public func covers(_ d: Date) -> Bool { to != nil && (isWhole || from.map { $0 <= d } ?? false) }
        /// Something that could not be read leaves a gap, also when the rest was read long ago. `from` then says where that gap ends.
        private var isWhole: Bool { complete && (failed ?? 0) == 0 }
        public var t3Skipped: Int?, t3Failed: Bool?
        enum CodingKeys: String, CodingKey { case id, title, complete, from, to, state, failed, removed, files, reading, t3Skipped, t3Failed, accountsComplete = "accounts_complete", filesLeft = "files_left", notRead = "not_read" }
    }
    public var macs: [Mac]
    public init(_ macs: [Mac] = []) { self.macs = macs }
    public func covers(_ d: Date) -> Bool { !macs.isEmpty && macs.allSatisfy { $0.covers(d) } }
    public func covers(_ start: Date, _ end: Date, now: Date) -> Bool { !macs.isEmpty && macs.allSatisfy { $0.covers(start, end, now: now) } }
}

public struct T3Use: Codable, Sendable {
    public var tokens: Int, from: Date?, to: Date?, skipped: Int, failed: Bool
    public init(tokens: Int, from: Date?, to: Date?, skipped: Int, failed: Bool) {
        self.tokens = tokens; self.from = from; self.to = to; self.skipped = skipped; self.failed = failed
    }
}

public struct UsageReport: Codable, Sendable {
    public var t3: T3Use?
    public var query: UsageQuery, from: Date, to: Date, zone: String, hourly: Bool
    public var total: UsageFigures
    public var outside: UsageOutside?
    public var outsideIncluded: Bool?    // absent on older helpers, which show the difference separately
    public var previous: UsagePrevious?   // nil when either period is not fully read
    public var bars: [UsageBar]
    public var rows: [UsageRow], rowsLeftOut: Int
    public var coverage: UsageCoverage
    public struct OtherLimit: Codable, Sendable, Equatable {
        public var account: String, window: String
        public init(account: String, window: String) { self.account = account; self.window = window }
    }
    public var excludesOther: Bool?, otherLimit: OtherLimit?
    public var unpricedModels: [String], prices: String?   // which price list was used
    public var unpricedUse: [UnpricedUse]?                 // the same models, with what of their use has no price
    public var lines: [UsageLine]?                         // the first rows bar by bar, in their order. nil: not asked for
    /// Output an older version counted in chats that have not been counted again, or have gone. It is in none of the figures above, as its model, price and Mac are not known well enough.
    public var older: Int?
    /// Hours with new requests that are not added up yet and were too many to read for this answer: their figures are the ones from before. nil: everything counted is in it.
    public var adding: Int?
    public init(query: UsageQuery, from: Date, to: Date, zone: String, hourly: Bool, total: UsageFigures, previous: UsagePrevious? = nil, bars: [UsageBar] = [], rows: [UsageRow] = [], rowsLeftOut: Int = 0, coverage: UsageCoverage = .init(), unpricedModels: [String] = [], prices: String? = nil) { self.query = query; self.from = from; self.to = to; self.zone = zone; self.hourly = hourly; self.total = total; self.previous = previous; self.bars = bars; self.rows = rows; self.rowsLeftOut = rowsLeftOut; self.coverage = coverage; self.unpricedModels = unpricedModels; self.prices = prices
        if coverage.macs.contains(where: { ($0.failed ?? 0) > 0 && !($0.removed == true && ($0.to.map { from >= $0 } ?? true)) }) {
            self.total.cost.incomplete = true
            for i in self.rows.indices { self.rows[i].figures.cost.incomplete = true }
            for i in self.bars.indices where !self.bars[i].counted { self.bars[i].figures.cost.incomplete = true }
        }
    }
    /// The last day of a daily report. For the panel this is today.
    public var today: UsageFigures? { hourly ? nil : bars.last?.figures }
    /// How total tokens moved against the period before: 0.2 is 20 % more.
    public var change: Double? { previous.flatMap { $0.figures.tokens.total > 0 ? Double(total.tokens.total) / Double($0.figures.tokens.total) - 1 : nil } }
    enum CodingKeys: String, CodingKey { case query, from, to, zone, hourly, total, t3, outside, outsideIncluded = "outside_included", previous, bars, rows, rowsLeftOut = "rows_left_out", coverage, excludesOther = "excludes_other", otherLimit = "other_limit", unpricedModels = "unpriced_models", unpricedUse = "unpriced_use", prices, lines, adding, older = "older_output" }
}

/// Use that got no price: which kinds of tokens, and the days it is from.
public struct UnpricedUse: Codable, Sendable, Equatable {
    public var model: String, provider: Provider?, kinds: [TokenKind], from: Date, to: Date, tokens: Int
    public init(model: String, provider: Provider?, kinds: [TokenKind], from: Date, to: Date, tokens: Int) { self.model = model; self.provider = provider; self.kinds = kinds; self.from = from; self.to = to; self.tokens = tokens }
}

/// Where prices come from. The counter knows nothing about where they are kept.
public protocol PriceBook: Sendable {
    /// US dollars per million tokens. nil means nobody has confirmed one, and is never treated as 0.
    /// `inputTokens` is the size of the whole prompt, because some models cost more above a size.
    func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double?
    /// The same for every kind, in the order of `TokenKind.allCases`, from one look at the list.
    func rates(model: String, provider: Provider, at: Date, inputTokens: Int) -> [Double?]
    /// The moments strictly between two dates at which any price changes.
    func changes(from: Date, to: Date) -> [Date]
    /// Every prompt size above which some model costs more.
    var sizeSteps: [Int] { get }
    var version: String { get }
}
public extension PriceBook {
    func rates(model: String, provider: Provider, at: Date, inputTokens: Int) -> [Double?] { TokenKind.allCases.map { price($0, model: model, provider: provider, at: at, inputTokens: inputTokens) } }
}
/// Kept apart from HistoryService so that a history without a counter still works.
public protocol UsageCounting: Sendable {
    /// Reads what is new in the chats on this Mac. True when there is more to read.
    @discardableResult func countUsage(deadline: TimeInterval) async -> Bool
    /// `macs` are the titles of the other Macs by id, so one that has sent nothing yet is listed and not silently left out.
    func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport
    /// Request keys and numbers of this Mac after `cursor`, for another Mac. Never any chat text.
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage
    func usageMoved(of mac: String, book: String?) async throws -> Int
    /// What `usagePage` should be asked next for this Mac.
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int)
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws
    /// Full pages of that Mac may be kept until all are here. No more come for now, so they are counted.
    func settleUsage(from mac: String, now: Date) async throws
    /// A Claude session on this Mac says which account it uses. A claim about usage only, never proof of who is asking.
    func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws
}
extension UsageCounting {
    public func settleUsage(from mac: String, now: Date) async throws {}
    public func usageMoved(of mac: String, book: String?) async throws -> Int { 0 }
}
/// Counts a new line in a chat when it is written, instead of at the next look. Runs until it is cancelled.
public protocol ChatWatching: Sendable {
    func watchChats() async
    /// Before an answer is read from what was counted: lines that wait are counted now. `isOnShow`: the figures stay on a screen, so new lines are read every few seconds for the next two minutes.
    func readWaiting(isOnShow: Bool) async
}
extension ChatWatching { public func readWaiting(isOnShow: Bool) async {} }
/// One page of the runs in a period, with totals for the whole of it.
public struct RunPage: Codable, Sendable {
    public var runs: [RunRecord], total: Int, inputTokens: Int, outputTokens: Int   // tokens used in the period on this Mac, not only by the runs on this page
    public var copied: Int?               // output of chats that are here as copies and ran on another Mac. Not in the figures above
    public var next: String?              // where the next page starts. nil: this is the last
    public init(runs: [RunRecord], total: Int, inputTokens: Int, outputTokens: Int, next: String?, copied: Int? = nil) { self.copied = copied; self.runs = runs; self.total = total; self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.next = next }
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol RunPaging: Sendable { func runPage(from: Date, after: String?, limit: Int) async throws -> RunPage }

/// The first time a model answered on this Mac, for one version of its tool. Advice from a second model is not an answer.
public struct FirstUse: Codable, Sendable, Equatable {
    public var tool: Provider, model: String
    public var version: String?           // the last one that wrote in the run the reply is in; nil: not said
    public var at: Date                   // an older chat that is read later can move it back, never forward
    public var reported: Bool?            // the reply named the model. false: it was asked for, or carried on from before. nil: counted before this was kept
    public init(tool: Provider, model: String, version: String?, at: Date, reported: Bool?) { self.tool = tool; self.model = model; self.version = version; self.at = at; self.reported = reported }
}
/// Kept apart from HistoryService for the same reason as UsageCounting.
public protocol ModelUses: Sendable { func firstUses() async throws -> [FirstUse] }

/// Requests one Mac tells another about. `rows` is one line for each, numbers only; words are looked up in `names`.
public struct UsagePage: Codable, Sendable {
    public var book: String               // changes when that Mac's records were started afresh
    public var names: [String], rows: String, next: Int, more: Bool, coverage: UsageCoverage.Mac
    public var totals: [ToolTotal]?, totalsNext: Int?
    public var moved: String?, movedNext: Int?
    public var t3: [Int]?                // one per row, 0 ordinary, 1 recovered, 2 recovered without a request id
    public var withdrawn: [String]?       // obsolete request keys, only for copies supplied by this Mac
    public var proof: String?             // for each line of `rows`, when its figures were written and how sure they are. nil: an older version
    public init(book: String, names: [String], rows: String, next: Int, more: Bool, coverage: UsageCoverage.Mac) { self.book = book; self.names = names; self.rows = rows; self.next = next; self.more = more; self.coverage = coverage }
}

/// The exact dates of a range, its bars, and the equal period before it, in the viewer's time zone.
public struct UsagePeriod: Sendable, Equatable {
    public var from: Date, to: Date, before: DateInterval?, bars: [DateInterval] = [], hourly = false

    public init(_ q: UsageQuery, now: Date) throws {
        let c = try Self.calendar(q.zone), today = c.startOfDay(for: now)
        func day(_ n: Int, _ d: Date) -> Date { c.date(byAdding: .day, value: n, to: d) ?? d.addingTimeInterval(Double(n) * 86400) }
        var rolling = false; from = today; to = now
        switch q.range {
        case .last24h: to = now; from = now.addingTimeInterval(-86400); before = DateInterval(start: now.addingTimeInterval(-172_800), end: from); hourly = true; rolling = true
        case .today: from = today; to = now; before = Self.span(day(-1, today), day(-1, now)); hourly = true
        case .days7, .days30, .days90:
            let n = q.range == .days7 ? 7 : q.range == .days30 ? 30 : 90
            from = c.startOfDay(for: day(1 - n, today)); to = now; before = Self.span(c.startOfDay(for: day(-n, from)), day(-n, now))
        case .month:
            from = c.dateInterval(of: .month, for: now)?.start ?? today; to = now
            // 31 March has no equal in February, so there is nothing fair to compare with.
            let then = c.date(byAdding: .month, value: -1, to: now)
            before = then.flatMap { c.component(.day, from: $0) == c.component(.day, from: now) ? Self.span(c.date(byAdding: .month, value: -1, to: from) ?? $0, $0) : nil }
        case .reset:
            guard let f = q.from, f < now else { throw Failure(.usage, "There is no reset time for that account, so this period cannot be worked out.", fix: "Name an account with --account, or use another range.") }
            from = f; to = now; let length = now.timeIntervalSince(f); hourly = length <= 86400
            let window = q.to.map { $0.timeIntervalSince(f) } ?? length
            before = DateInterval(start: f.addingTimeInterval(-window), end: now.addingTimeInterval(-window))
        case .custom:
            guard let f = q.from else { throw Failure(.usage, "A custom range needs a start.", fix: "Use --since 2026-12-01.") }
            let t = min(q.to ?? now, now)
            guard f < t else { throw Failure(.usage, "The range is empty or in the future.", fix: "--since must be before --until and before now.") }
            guard t.timeIntervalSince(f) <= 3 * 366 * 86400 else { throw Failure(.usage, "The range is longer than three years.", fix: "Use a shorter range.") }
            from = f; to = t; hourly = t.timeIntervalSince(f) <= 2 * 86400
            if c.startOfDay(for: f) == f {
                let days = (c.dateComponents([.day], from: f, to: c.startOfDay(for: t)).day ?? 0) + (c.startOfDay(for: t) == t ? 0 : 1)
                before = Self.span(c.startOfDay(for: day(-days, f)), day(-days, t))
            } else { let s = t.timeIntervalSince(f); before = DateInterval(start: f.addingTimeInterval(-s), end: f) }
        }
        if q.by == .day { hourly = false }
        if q.by == .hour, !hourly { guard to.timeIntervalSince(from) <= 8 * 86400 else { throw Failure(.usage, "Hours can be listed for up to 8 days.", fix: "Use --by day.") }; hourly = true }
        if !q.compare { before = nil }
        // Hours are real hours, so the day the clocks change has 23 or 25 of them. Days are calendar days.
        var a = from
        while a < to {
            var b = hourly ? (rolling ? a : c.dateInterval(of: .hour, for: a)?.start ?? a).addingTimeInterval(3600) : c.startOfDay(for: day(1, c.startOfDay(for: a)))
            if b <= a { b = a.addingTimeInterval(3600) }
            bars.append(DateInterval(start: a, end: min(b, to))); a = b
        }
    }
    private static func span(_ a: Date, _ b: Date) -> DateInterval? { a < b ? DateInterval(start: a, end: b) : nil }
    public static func calendar(_ zone: String?) throws -> Calendar {
        var c = Calendar(identifier: .gregorian)
        guard let zone else { c.timeZone = .autoupdatingCurrent; return c }
        guard let z = TimeZone(identifier: zone) else { throw Failure(.usage, "\(Text.safe(zone, max: 40)) is not a time zone.") }
        c.timeZone = z; return c
    }
}

public enum UsageWords {
    /// 950, 12K, 4.2M, 1.3B.
    public static func tokens(_ n: Int) -> String {
        for (size, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where Double(n) >= size * 0.9995 { let v = Double(n) / size; return String(format: v < 9.95 ? "%.1f" : "%.0f", v).replacingOccurrences(of: ".0", with: "") + unit }
        return "\(n)"
    }
    public static func money(_ d: Double) -> String {
        if d < 0 { return "-" + money(-d) }
        return d == 0 ? "$0" : d < 0.01 ? "under $0.01" : d < 9.995 ? String(format: "$%.2f", d) : "$" + Int(d.rounded()).formatted(.number.locale(Locale(identifier: "en_GB")))
    }
    public static func percent(_ d: Double) -> String { "\(Int((abs(d) * 100).rounded()))%" }
    public static let note = "What these tokens would cost at API prices. Your subscription is billed separately."
}

/// The catalogue as a price book. A model it has no price for on that day, or a kind of token it has none for, stays without one.
public struct CataloguePrices: PriceBook, RateBook {
    private let catalogue: Catalogue
    public let exactModels: Set<String>
    public let rateMark: String
    public let version: String, sizeSteps: [Int]
    public init(_ c: Catalogue) {
        exactModels = Set(c.models.lazy.map(\.id).filter { !$0.hasSuffix("*") })
        catalogue = c; sizeSteps = Set(c.models.flatMap { $0.prices.compactMap { $0.above?.tokens } }).sorted()
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys; version = Text.shortHash(String(decoding: (try? e.encode(c.models)) ?? Data(), as: UTF8.self) + Catalogue.namesMark)
        let rates = c.rates.sorted { $0.id < $1.id }.map { r -> JSONValue in
            guard case .object(var o) = Wire.value(r) else { return .null }
            o["source"] = ""; o["checked"] = ""; return .object(o)
        }
        rateMark = Text.shortHash(String(decoding: Wire.bytes(rates), as: UTF8.self))
    }
    public func rate(_ speed: UseRate.Speed, model: String, provider: Provider, plan: String?, at: Date) -> UseRate? { catalogue.rate(speed, model: model, provider: provider, plan: plan, at: at) }
    public func offer(_ provider: Provider, plan: String?, at: Date) -> UseRate? { catalogue.offer(provider, plan: plan, at: at) }
    public func rateChanges(from: Date, to: Date) -> [Date] {
        Set(catalogue.rates.filter { $0.off != true }.flatMap { [$0.from, $0.until].compactMap { $0 } }).filter { $0 > from && $0 < to }.sorted()
    }
    // The model decides the price list. The tool that ran it does not: Antigravity runs Claude models too.
    public func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? {
        catalogue.price(model: model, at: at).flatMap { Self.rate(kind, $0.rates(inputTokens: inputTokens)) }
    }
    public func rates(model: String, provider: Provider, at: Date, inputTokens: Int) -> [Double?] {
        let r = catalogue.price(model: model, at: at)?.rates(inputTokens: inputTokens); return TokenKind.allCases.map { k in r.flatMap { Self.rate(k, $0) } }
    }
    private static func rate(_ kind: TokenKind, _ r: TokenRates) -> Double? {
        switch kind { case .newInput: r.input; case .cacheRead: r.cacheRead; case .cacheWrite5m: r.cacheWrite5m; case .cacheWrite1h: r.cacheWrite1h; case .output: r.output }
    }
    public func changes(from: Date, to: Date) -> [Date] { Set(catalogue.models.flatMap { $0.prices.map(\.from.start) }).filter { $0 > from && $0 < to }.sorted() }
}
