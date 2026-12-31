import Foundation

/// Something a maker removed, renamed, retired or now advises against, with the page that says so.
/// Data like the prices: agents correct it with `MacAgentHelper catalogue set`, and every change has a revision and an undo.
public struct StaleItem: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case model                        // a model id, or a prefix ending in *, that has gone or will go
        case command                      // a command, option or parameter written in instructions
        case setting                      // a key in a tool's own settings file. Only the keys the scan reads can match
        case advice                       // words the maker says to look at again
        case size                         // the most a tool loads, in `bytes`
        case note                         // the maker's page about a model, shown by `MacAgentHelper switch`
        case tool                         // the maker's own check to run by hand. `match` is what to type
        case scoped                       // true only for one product, sign-in, version or set of models, as `scope` says. A Mac with an older app skips it whole, so it can never read it as true for everybody
    }
    public var id: String, kind: Kind, provider: Provider
    public var match: [String]
    public var why: String
    public var instead: String?
    public var removed: Bool?             // true: it has gone, or will on `from`. Otherwise it still works, but the maker advises against it
    public var from: Day?                 // the day the maker gave, if any
    public var bytes: Int?
    public var source: String, checked: Day
    public var off: Bool?                 // true hides one the app shipped
    public var scope: Scope?
    public init(_ id: String, _ kind: Kind, _ provider: Provider, _ match: [String], _ why: String, instead: String? = nil, removed: Bool? = nil, from: String? = nil, bytes: Int? = nil, source: String, checked: Day = Catalogue.seeded, scope: Scope? = nil) {
        self.id = id; self.kind = kind; self.provider = provider; self.match = match; self.why = why; self.instead = instead; self.removed = removed; self.from = from.flatMap { Day($0) }; self.bytes = bytes; self.source = source; self.checked = checked; self.scope = scope
    }
    public func gone(on day: Day) -> Bool { removed == true && from.map { $0 <= day } ?? true }
    /// For models: the exact id or the prefix.
    public func covers(_ model: String) -> Bool { match.contains { $0 == model || $0.hasSuffix("*") && model.hasPrefix($0.dropLast()) } }
    /// Word for word as the app shipped it. Only these may be shown as the maker's words or as something to type: anybody's agent can add or change the others.
    public var shipped: Bool { Catalogue.shippedStale[id] == self }

    /// Where a fact holds. What is not said here is not known, and is asked rather than assumed.
    public struct Scope: Codable, Sendable, Equatable {
        public enum Subject: String, Codable, Sendable, CaseIterable { case model, command, setting }
        public enum Effect: String, Codable, Sendable, CaseIterable { case removed, retiring, redirected, ignored, defaultChanged = "default_changed", advice }
        public enum Access: String, Codable, Sendable, CaseIterable { case chatgpt, apiKey = "api-key" }
        public var product: ToolProduct, subject: Subject, effect: Effect
        public var access: Access?        // only with this sign-in
        public var version: String?       // from this version of the product, compared number by number
        public var models: [String]?      // only with these models. "claude-opus-5-5+" is that one and newer Opus models
        public init(_ product: ToolProduct, _ subject: Subject, _ effect: Effect, access: Access? = nil, version: String? = nil, models: [String]? = nil) { self.product = product; self.subject = subject; self.effect = effect; self.access = access; self.version = version; self.models = models }
        /// Nil when a model name does not settle it, such as "opus" on its own.
        public func holds(for model: String) -> Bool? {
            guard let models else { return true }; guard let m = ModelName(model) else { return nil }
            return models.contains { t in t.hasSuffix("+") ? ModelName(String(t.dropLast())).map { $0.maker == m.maker && $0.family == m.family && !m.isOlder(than: $0) } ?? false : t == model }
        }
    }
}

/// The product a fact is about. A tool and the service behind it can differ on the same model.
public enum ToolProduct: String, Codable, Sendable, CaseIterable {
    case claudeCode = "claude-code", claudeAPI = "claude-api", codex, openaiAPI = "openai-api", antigravity, geminiAPI = "gemini-api"
    public var provider: Provider { switch self { case .claudeCode, .claudeAPI: .claude; case .codex, .openaiAPI: .codex; case .antigravity, .geminiAPI: .antigravity } }
    public var title: String { switch self { case .claudeCode: "Claude Code"; case .claudeAPI: "Claude API"; case .codex: "Codex"; case .openaiAPI: "OpenAI API"; case .antigravity: "Antigravity"; case .geminiAPI: "Gemini API" } }
}

/// The parts of an exact model id. Nil for an alias, which only the tool can settle.
public struct ModelName: Sendable, Equatable {
    public var maker: String, family: String, version: [Int]
    public init?(_ id: String) {
        let bits = id.lowercased().replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "[1m]", with: "").split(separator: "-").map(String.init); guard bits.count > 1 else { return nil }
        func numbers(_ s: some Sequence<String>) -> [Int] { s.flatMap { $0.split(separator: ".") }.compactMap { Int($0) }.filter { $0 < 1000 } }
        switch bits[0] {
        case "claude": family = bits.dropFirst().first { Int($0) == nil } ?? ""; version = numbers(bits.dropFirst())
        case "gpt": family = bits.dropFirst(2).filter { !($0.count > 1 && Int($0) != nil) }.joined(separator: "-"); version = numbers([bits[1]])
        case "gemini": family = bits.dropFirst().filter { Double($0) == nil && $0 != "preview" }.joined(separator: "-"); version = numbers(bits.dropFirst().filter { Double($0) != nil })
        default: return nil
        }
        maker = bits[0]; guard !version.isEmpty else { return nil }
    }
    /// 5 is older than 5.5, and 5.10 is newer than 5.9.
    public func isOlder(than o: ModelName) -> Bool { version.lexicographicallyPrecedes(o.version) }
    /// "0.175.0" against "0.174.3", number by number. Nil when either is not a plain version.
    public static func atLeast(_ have: String, _ want: String) -> Bool? {
        func n(_ s: String) -> [Int]? { let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }; return p.isEmpty || p.contains(nil) ? nil : p.compactMap { $0 } }
        guard var a = n(have), var b = n(want) else { return nil }
        while a.count < b.count { a.append(0) }; while b.count < a.count { b.append(0) }; return !a.lexicographicallyPrecedes(b)
    }
}

extension CatalogueRules {
    public static let maxStale = 300
    static func stale(_ v: JSONValue, source: String?, today: Day) throws -> StaleItem {
        var o = try fields(v, ["id", "kind", "provider", "match", "why", "instead", "removed", "from", "bytes", "source", "checked", "off", "scope"], "A stale item")
        if case .object(let sc)? = o["scope"], let k = sc.keys.sorted().first(where: { !["product", "subject", "effect", "access", "version", "models"].contains($0) }) { throw no("A stale item's scope cannot have \(Text.safe(k, max: 30)).") }
        if o["source"] == nil { o["source"] = source.map { .string($0) } }
        guard o["source"] != nil else { throw no("A stale item needs the maker's page that says so.", fix: "Add --source https://… with the maker's own page.") }
        if o["checked"] == nil { o["checked"] = .string(today.text) }
        do { return try Wire.decode(StaleItem.self, from: .object(o)) } catch {
            throw no("A stale item needs id, kind (\(StaleItem.Kind.allCases.map(\.rawValue).joined(separator: ", "))), provider (\(Provider.idList)), match (a list), why and source. Days look like 2026-12-26. A scoped one also needs scope with product (\(ToolProduct.allCases.map(\.rawValue).joined(separator: ", "))), subject and effect.")
        }
    }
    static func check(_ s: StaleItem, today: Day) throws {
        func plain(_ t: String, _ most: Int, _ extra: String) -> Bool { !t.isEmpty && t.utf8.count <= most && t == Text.safe(t, max: most) && t.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || extra.utf8.contains($0) } }
        guard plain(s.id, 60, "-."), s.id == s.id.lowercased() else { throw no("A stale item's id can only have small letters, digits, dots and dashes in it, 60 at most.") }
        guard (1...16).contains(s.match.count), Set(s.match).count == s.match.count else { throw no("A stale item needs 1 to 16 different things to match.") }
        guard (s.kind == .scoped) == (s.scope != nil) else { throw no("A scoped stale item needs a scope, and only a scoped one can have it.") }
        if let c = s.scope {
            guard c.product.provider == s.provider else { throw no("The product and the provider of a stale item must be the same maker's.") }
            guard c.version.map({ $0.utf8.count <= 20 && ModelName.atLeast($0, "0") != nil }) ?? true else { throw no("A version must be numbers and dots, such as 0.175.0.") }
            guard c.models.map({ (1...16).contains($0.count) && $0.allSatisfy { isID($0.hasSuffix("+") ? String($0.dropLast()) : $0) } }) ?? true else { throw no("The models of a scope must be 1 to 16 model ids. One ending in + means that version and newer.") }
        }
        for m in s.match {
            if [.model, .note].contains(s.kind) || s.scope?.subject == .model { guard isID(m) || m.hasSuffix("*") && plain(m, 60, "-.*") && m.dropLast().utf8.count >= 5 && !m.dropLast().contains("*") else { throw no("A stale item's model must be an id, or the start of one ending in *.") } }
            else { guard m.utf8.count >= 4, plain(m, 80, " -_./$=:'\"[]") else { throw no("What a stale item matches must be 4 to 80 plain characters.") } }
        }
        // Shown to agents, so it can hold a reason but not a link or a command line of its own.
        for t in [s.why, s.instead].compactMap({ $0 }) { guard plain(t, 220, " .,()+-&'/:$%_=;"), !t.contains("://") else { throw no("The words of a stale item must be plain text without links, 220 characters at most.") } }
        guard s.checked <= today.adding(1) else { throw no("A page cannot have been checked in the future.") }
        guard s.from.map({ $0 >= Day("2020-01-01")! && $0 <= today.adding(1100) }) ?? true else { throw no("The day of a stale item is too far away.") }
        guard s.kind == .size ? (1000...10_000_000).contains(s.bytes ?? 0) : s.bytes == nil else { throw no("Only a size has bytes, from 1,000 to 10 million.") }
        try notePage(s.source, provider: s.provider)
    }
    /// The makers' own pages and code. Only ever shown: nothing in the app opens or fetches it.
    static func notePage(_ s: String, provider: Provider) throws {
        let (sites, code): ([String], [String]) = switch provider {
        case .claude: (["anthropic.com", "claude.com", "claude.dev"], ["/anthropics/"]); case .codex: (["openai.com", "chatgpt.com"], ["/openai/"])
        case .antigravity, .gemini: (["google.dev", "google.com", "googleblog.com", "antigravity.google"], ["/google/", "/google-gemini/"])
        case .grok: (["x.ai", "grok.com"], ["/xai-org/"]); case .opencode: (["opencode.ai"], ["/sst/", "/anomalyco/"]); case .copilot: (["github.com", "github.blog"], ["/github/"]); case .muse: (["meta.com"], ["/facebookresearch/", "/meta-llama/"])
        }
        guard s.utf8.count <= 300, s.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-._~/:#%".utf8.contains($0) }), let u = URLComponents(string: s), u.scheme == "https", let host = u.host, u.user == nil, u.password == nil, u.port == nil, u.query == nil, !u.path.contains(".."),
              sites.contains(where: { host == $0 || host.hasSuffix("." + $0) }) || host == "github.com" && code.contains(where: u.path.hasPrefix) else { throw no("The source must be an https page of the maker: \(sites.joined(separator: ", ")), or its own code on github.com.") }
    }
}

// MARK: What the app ships with. Read on the makers' pages on 26 December 2026.
public extension Catalogue {
    static let shippedStale = Dictionary(builtInStale.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    static let builtInStale: [StaleItem] = {
        let retired = "https://platform.claude.com/docs/en/about-claude/model-deprecations", codexModels = "https://learn.chatgpt.com/docs/models", api = "https://developers.openai.com/api/docs/deprecations"
        let guide = "https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-", latest = "https://developers.openai.com/api/docs/guides/latest-model/"
        let commands = "https://code.claude.com/docs/en/commands.md", changes = "https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md", codexConfig = "https://learn.chatgpt.com/docs/config-file/config-reference", news = "https://platform.claude.com/docs/en/release-notes/overview"
        var o: [StaleItem] = []
        // A new id for each fact that used to be true for everybody, so a changed copy of the old one from another Mac cannot take its place.
        func model(_ id: String, _ m: [String], _ p: ToolProduct, _ e: StaleItem.Scope.Effect, _ from: String?, _ instead: String?, _ why: String, _ page: String, access: StaleItem.Scope.Access? = nil) {
            o.append(.init(id, .scoped, p.provider, m, why, instead: instead, removed: from == nil || e == .redirected ? nil : true, from: from, source: page, scope: .init(p, .model, e, access: access)))
        }
        // Claude. Anthropic's own services: Amazon Bedrock and Google Cloud set their own days.
        func early(_ id: String, _ m: [String], _ from: String, _ instead: String) { model("claude-api-" + id, m, .claudeAPI, .removed, from, instead, "Retired on Anthropic's own services.", retired) }
        early("1", ["claude-1", "claude-1.0", "claude-1.1", "claude-1.2", "claude-1.3", "claude-instant-1", "claude-instant-1.0", "claude-instant-1.1", "claude-instant-1.2"], "2024-11-06", "claude-haiku-4-5")
        early("2", ["claude-2", "claude-2.0", "claude-2.1"], "2025-07-21", "claude-opus-4-8"); early("3-sonnet", ["claude-3-sonnet*"], "2025-07-21", "claude-sonnet-5-5")
        early("3-5-sonnet", ["claude-3-5-sonnet*"], "2025-10-28", "claude-sonnet-5-5"); early("3-opus", ["claude-3-opus*"], "2026-01-05", "claude-opus-4-8")
        early("3-5-haiku", ["claude-3-5-haiku*"], "2026-02-19", "claude-haiku-4-5"); early("3-7-sonnet", ["claude-3-7-sonnet*"], "2026-02-19", "claude-sonnet-5-5"); early("3-haiku", ["claude-3-haiku*"], "2026-04-20", "claude-haiku-4-5")
        model("claude-api-mythos-preview", ["claude-mythos-preview"], .claudeAPI, .retiring, nil, nil, "Deprecated on 9 June 2026. No retirement date has been announced.", retired)
        model("claude-api-opus-4", ["claude-opus-4", "claude-opus-4-0", "claude-opus-4-20250514"], .claudeAPI, .removed, "2026-06-15", "claude-opus-4-8 or newer", "Retired on Anthropic's own services.", retired)
        model("claude-api-sonnet-4", ["claude-sonnet-4", "claude-sonnet-4-0", "claude-sonnet-4-20250514"], .claudeAPI, .removed, "2026-06-15", "claude-sonnet-5-5 or newer", "Retired on Anthropic's own services.", retired)
        model("claude-api-opus-4-1", ["claude-opus-4-1", "claude-opus-4-1-20250805"], .claudeAPI, .removed, "2026-08-05", "claude-opus-4-8 or newer", "Retired on Anthropic's own services.", retired)
        model("claude-api-sonnet-4-5", ["claude-sonnet-4-5", "claude-sonnet-4-5-20250929"], .claudeAPI, .removed, "2026-11-30", "claude-sonnet-5-6", "Retired on Anthropic's own services.", retired)
        model("claude-api-opus-4-5", ["claude-opus-4-5", "claude-opus-4-5-20251101"], .claudeAPI, .removed, "2027-01-22", "claude-opus-5-6 or claude-opus-5-5", "It is being retired on Anthropic's own services.", retired)
        // Codex. Most of these end only the ChatGPT sign-in.
        let signIn = "Retired with ChatGPT sign-in. API access depends on your project."
        model("codex-chatgpt-5-2", ["gpt-5.2", "gpt-5.3-codex"], .codex, .retiring, nil, nil, "Deprecated in Codex with ChatGPT sign-in.", codexModels, access: .chatgpt)
        model("codex-5-3-spark", ["gpt-5.3-codex-spark"], .codex, .removed, "2026-09-14", nil, "Retired from the Codex app, CLI and IDE extension.", codexModels)
        model("codex-chatgpt-5-4", ["gpt-5.4", "gpt-5.4-mini"], .codex, .removed, "2026-08-31", nil, signIn, codexModels, access: .chatgpt)
        model("codex-chatgpt-5-5", ["gpt-5.5"], .codex, .removed, "2026-10-14", nil, signIn, codexModels, access: .chatgpt)
        model("codex-5-6-sol", ["gpt-5.6-sol"], .codex, .redirected, "2026-12-23", nil, "The next message in Codex may change the model to GPT-6.2 Sol. Some workspaces keep it.", codexModels)
        model("codex-5-6-terra", ["gpt-5.6-terra"], .codex, .redirected, "2026-12-23", nil, "The next message in Codex may change the model to GPT-6.1 Terra. Some workspaces keep it.", codexModels)
        // The OpenAI API. The ids are exactly those on its page.
        func gone(_ id: String, _ m: [String], _ from: String, _ instead: String?) { model("openai-api-" + id, m, .openaiAPI, .removed, from, instead, from <= "2026-12-26" ? "Gone from the OpenAI API." : "It is leaving the OpenAI API.", api) }
        gone("gpt-4-5", ["gpt-4.5-preview"], "2025-07-14", nil); gone("o1-preview", ["o1-preview"], "2025-07-28", nil); gone("o1-mini", ["o1-mini"], "2025-10-27", nil)
        gone("codex-mini", ["codex-mini-latest"], "2026-02-12", nil); gone("chatgpt-4o", ["chatgpt-4o-latest"], "2026-02-17", nil)
        gone("codex-models", ["gpt-5-codex", "gpt-5.1-codex", "gpt-5.1-codex-max", "gpt-5.2-codex", "gpt-5-chat-latest", "gpt-5.1-chat-latest", "o3-deep-research", "o3-deep-research-2025-06-26", "o4-mini-deep-research", "o4-mini-deep-research-2025-06-26"], "2026-07-23", "gpt-5.6-sol")
        gone("codex-minis", ["gpt-5.1-codex-mini", "computer-use-preview", "computer-use-preview-2025-03-11", "gpt-4o-search-preview-2025-03-11", "gpt-4o-mini-search-preview-2025-03-11"], "2026-07-23", "gpt-5.6-terra")
        gone("chat-latest", ["gpt-5.2-chat-latest", "gpt-5.3-chat-latest"], "2026-08-10", "gpt-5.6-sol"); gone("5-4-cyber", ["gpt-5.4-cyber"], "2026-10-01", nil); gone("5-5-cyber", ["gpt-5.5-cyber-preview"], "2027-02-01", nil)
        gone("gpt-3-5", ["gpt-3.5-turbo", "gpt-3.5-turbo-0125"], "2026-10-23", "gpt-5.6-terra")
        gone("gpt-4", ["gpt-4", "gpt-4-0613", "gpt-4-1106-preview", "gpt-4-turbo", "gpt-4-turbo-2024-04-09", "gpt-4o-2024-05-13", "o1", "o1-2024-12-17", "o1-pro", "o1-pro-2025-03-19", "o3-mini", "o3-mini-2025-01-31"], "2026-10-23", "gpt-5.6-sol")
        gone("nano-4-1", ["gpt-4.1-nano", "gpt-4.1-nano-2025-04-14"], "2026-10-23", "gpt-5.6-luna"); gone("o4-mini", ["o4-mini", "o4-mini-2025-04-16"], "2026-10-23", "gpt-5.6-terra")
        gone("gpt-5-o3", ["gpt-5", "gpt-5-2025-08-07", "gpt-5-pro", "gpt-5-pro-2025-10-06", "o3", "o3-2025-04-16", "o3-pro", "o3-pro-2025-06-10"], "2026-12-11", "gpt-6.2-sol")
        gone("gpt-5-mini", ["gpt-5-mini", "gpt-5-mini-2025-08-07"], "2026-12-11", "gpt-6.1-terra"); gone("gpt-5-nano", ["gpt-5-nano", "gpt-5-nano-2025-08-07"], "2026-12-11", "gpt-6-luna")
        gone("speech", ["tts-1", "tts-1-hd", "gpt-4o-mini-tts", "gpt-4o-mini-tts-2025-03-20", "gpt-4o-mini-tts-2025-12-15"], "2027-01-06", "gpt-realtime-2.1-mini")
        gone("text-4", ["gpt-4o", "gpt-4o-2024-08-06", "gpt-4o-2024-11-20", "gpt-4o-mini", "gpt-4o-mini-2024-07-18", "gpt-4.1", "gpt-4.1-2025-04-14", "gpt-4.1-mini", "gpt-4.1-mini-2025-04-14"], "2027-01-14", "gpt-6-luna")
        gone("audio-4", ["gpt-4o-audio", "gpt-4o-mini-audio", "gpt-audio", "gpt-audio-2025-08-28", "gpt-audio-mini", "gpt-audio-mini-2025-12-15"], "2027-01-20", "gpt-audio-1.5"); gone("realtime-4", ["gpt-4o-realtime", "gpt-realtime", "gpt-realtime-2025-08-28"], "2027-01-20", "gpt-realtime-2.1")
        gone("realtime-mini", ["gpt-4o-mini-realtime", "gpt-realtime-mini", "gpt-realtime-mini-2025-12-15"], "2027-01-20", "gpt-realtime-2.1-mini")
        gone("transcribe", ["whisper-1", "gpt-4o-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-mini-transcribe-2025-12-15", "gpt-4o-transcribe-diarize"], "2027-02-26", "gpt-live-transcribe or gpt-transcribe")
        gone("5-1", ["gpt-5.1", "gpt-5.1-2025-11-13", "gpt-5.3-codex"], "2027-04-01", "gpt-6.2-sol"); gone("5-4-nano", ["gpt-5.4-nano", "gpt-5.4-nano-2026-03-17"], "2027-04-01", "gpt-6-luna")
        // The Gemini API
        let gemini = "https://ai.google.dev/gemini-api/docs/deprecations"
        func google(_ id: String, _ m: [String], _ e: StaleItem.Scope.Effect, _ from: String?, _ instead: String?, _ why: String) { model("gemini-api-" + id, m, .geminiAPI, e, from, instead, why, gemini) }
        google("3-pro", ["gemini-3-pro-preview"], .removed, "2026-03-09", "gemini-3.1-pro-preview", "Gone from the Gemini API."); google("3-1-lite-preview", ["gemini-3.1-flash-lite-preview"], .removed, "2026-05-25", "gemini-3.1-flash-lite", "Gone from the Gemini API.")
        google("2-5-computer", ["gemini-2.5-computer-use-preview-10-2025"], .removed, "2026-07-28", "gemini-3.8-flash", "Gone from the Gemini API."); google("3-1-lite", ["gemini-3.1-flash-lite"], .removed, "2027-05-07", "gemini-3.5-flash-lite", "It is leaving the Gemini API.")
        google("2-5-pro", ["gemini-2.5-pro"], .redirected, "2026-12-01", nil, "The Gemini API answers with Gemini 3.8 Flash instead, at its price."); google("2-5-flash", ["gemini-2.5-flash"], .redirected, "2026-12-01", nil, "The Gemini API answers with Gemini 3.5 Flash-Lite instead, at its price.")
        google("4-argon", ["gemini-4-argon"], .redirected, "2026-12-15", nil, "The Gemini API answers with Gemini Carbon instead, and new projects cannot call it.")
        google("3-7-flash", ["gemini-3.7-flash"], .redirected, nil, nil, "The Gemini API answers with Gemini 3.8 Flash instead."); google("3-5-flash", ["gemini-3.5-flash"], .redirected, nil, nil, "The Gemini API answers with Gemini 3.6 Flash instead.")
        // Commands and options
        o.append(.init("codex-mcp-server", .command, .codex, ["codex mcp-server", "codex-mcp-server"], "Removed from Codex.", instead: "the Codex app server", removed: true, from: "2026-09-09", source: "https://learn.chatgpt.com/docs/mcp-server"))
        let r175 = "https://github.com/openai/codex/releases/tag/rust-v0.175.0"
        o.append(.init("codex-0-175-cloud", .scoped, .codex, ["codex cloud"], "Removed in Codex 0.175.0.", instead: "codex exec --cloud, which only does cloud runs without questions", removed: true, from: "2026-12-09", source: r175, scope: .init(.codex, .command, .removed, version: "0.175.0")))
        o.append(.init("codex-0-175-apply", .scoped, .codex, ["codex apply"], "Removed in Codex 0.175.0. The maker names no replacement for a local patch.", removed: true, from: "2026-12-09", source: r175, scope: .init(.codex, .command, .removed, version: "0.175.0")))
        // No replacement is offered for an approval policy: every other one lets more run without asking.
        o.append(.init("codex-policy-untrusted", .command, .codex, ["approval_policy=untrusted", "approval_policy = \"untrusted\"", "--ask-for-approval untrusted", "-a untrusted"], "Codex dropped this option. Ask before changing the policy.", removed: true, source: codexConfig))
        o.append(.init("codex-policy-on-failure", .command, .codex, ["approval_policy = \"on-failure\"", "approval_policy=on-failure", "--ask-for-approval on-failure", "-a on-failure"], "Codex advises against this option. Ask before changing the policy.", source: codexConfig))
        o.append(.init("openai-cache-retention", .command, .codex, ["prompt_cache_retention"], "Replaced in the API from GPT-5.6.", instead: "prompt_cache_options.ttl", source: "https://developers.openai.com/api/docs/guides/prompt-caching"))
        o.append(.init("claude-removed-commands", .command, .claude, ["/pr-comments", "/vim", "/tag", "/ultraplan", "/design-login"], "Removed from Claude Code.", removed: true, source: commands))
        o.append(.init("claude-agents-wizard", .command, .claude, ["/agents"], "The wizard was removed. Ask Claude to manage subagents, or edit .claude/agents.", source: changes))
        let advisor = "Advisor is being phased out, on 5 or 20 January 2027. Check your service and version.", advisorPage = "https://code.claude.com/docs/en/advisor.md"
        o.append(.init("claude-code-advisor", .scoped, .claude, ["/advisor", "claude --advisor"], advisor, from: "2027-01-05", source: advisorPage, scope: .init(.claudeCode, .command, .retiring)))
        o.append(.init("claude-code-advisor-model", .scoped, .claude, ["claude.advisorModel"], advisor, from: "2027-01-05", source: advisorPage, scope: .init(.claudeCode, .setting, .retiring)))
        o.append(.init("claude-task-output", .command, .claude, ["TaskOutput"], "The TaskOutput tool was removed in 2.1.277.", instead: "Read, on the task's output file", removed: true, source: changes))
        o.append(.init("claude-task-output-size", .command, .claude, ["TASK_MAX_OUTPUT_LENGTH", "taskOutputMaxChars"], "Has no effect from Claude Code 2.1.277.", source: changes))
        o.append(.init("claude-budget-tokens", .command, .claude, ["budget_tokens"], "Refused by Opus 4.7, Sonnet 5, Haiku 5.5 and newer. Older models still take it.", instead: "effort", source: news))
        o.append(.init("gemini-cli", .command, .antigravity, ["gemini -p", "gemini -m", "gemini --prompt", "gemini --model"], "Access changed on 18 June 2026: it stopped for consumer plans, and paid API keys still work. Check your plan.", instead: "Antigravity CLI", source: "https://developers.googleblog.com/an-important-update-transitioning-gemini-cli-to-antigravity-cli/"))
        o.append(.init("gemini-thinking-budget", .command, .antigravity, ["thinking_budget"], "Deprecated for Gemini 3, and refused by Gemini Argon and later.", instead: "thinking_level", source: "https://docs.cloud.google.com/gemini/platform/models/migrate"))
        // Settings the scan reads by name
        o.append(.init("claude-code-user-effort", .scoped, .claude, ["claude.user.effortLevel"], "Opus 5.5, Sonnet 5.5, Haiku 5.5, Fable 5.2 and newer ignore this in user settings.", instead: "/effort in Claude Code, which saves a level for each model", source: "https://code.claude.com/docs/en/model-config",
                       scope: .init(.claudeCode, .setting, .ignored, models: ["claude-opus-5-5+", "claude-sonnet-5-5+", "claude-haiku-5-5+", "claude-fable-5-2+"])))
        o.append(.init("codex-old-profiles", .scoped, .codex, ["codex.profiles"], "From Codex 0.134.0, --profile reads NAME.config.toml and not this table.", source: "https://learn.chatgpt.com/docs/config-file/config-advanced", scope: .init(.codex, .setting, .ignored, version: "0.134.0")))
        // What changed with a release, for a review of that move
        func change(_ id: String, _ m: String, _ p: ToolProduct, _ e: StaleItem.Scope.Effect, _ why: String, _ page: String) { o.append(.init(id, .scoped, p.provider, [m], why, source: page, scope: .init(p, .model, e))) }
        change("api-opus-5-5-thinking", "claude-opus-5-5", .claudeAPI, .advice, "Thinking cannot be turned off, and forcing a tool with tool_choice any or tool fails. Use auto, and check that the call was made.", news)
        change("claude-code-opus-5-5-effort", "claude-opus-5-5", .claudeCode, .defaultChanged, "Claude Code's default effort is medium from Opus 5.5. It was high on Opus 5 and xhigh on Opus 4.7.", "https://code.claude.com/docs/en/model-config")
        change("api-sonnet-5-6-effort", "claude-sonnet-5-6", .claudeAPI, .defaultChanged, "The API's default effort is medium. It was high on Sonnet 5.5. Thinking is always on.", news)
        change("api-gpt-6-3-astra-modes", "gpt-6.3-astra", .openaiAPI, .advice, "Pro mode and the ultrafast service tier are not supported. Remove both before changing the model.", latest + "gpt-6.3-astra.md")
        // Advice that reversed or changed
        o.append(.init("self-check", .advice, .claude, ["double-check", "double check", "re-verify", "final verification step", "subagent to verify", "verify your own work"], "This may repeat a check. Opus 5 and newer check their own work. Fable 5.1 still needs it.", source: guide + "opus-5"))
        o.append(.init("delegate", .advice, .claude, ["always delegate", "delegate everything", "delegate by default", "always use subagents", "always use a subagent", "use subagents for everything", "delegate aggressively", "proactively delegate"], "Newer models delegate readily, and each subagent costs. Say when it is worth it.", source: guide + "fable-5-2"))
        o.append(.init("think-less", .advice, .claude, ["think step by step", "think harder", "think hard", "think less", "ultrathink", "without deliberating", "use pro mode"], "Effort now controls thinking. Fable 5.2 thinks at medium and above whatever a prompt says.", instead: "an effort level", source: guide + "fable-5-2"))
        o.append(.init("terse-style", .advice, .claude, ["sacrifice grammar", "drop articles", "omit articles", "telegraphic"], "Old rules that drop grammar make Opus 5.6 hard to follow.", source: guide + "opus-5-6"))
        o.append(.init("few-findings", .advice, .claude, ["only report high-severity", "only report serious", "only high-severity", "only flag critical", "be conservative"], "Newer models follow this to the letter and report less. Ask for everything, then filter.", source: guide + "opus-5"))
        o.append(.init("write-reasoning", .advice, .claude, ["show your reasoning", "write out your reasoning", "output your reasoning", "explain your thinking step by step"], "Newer models can refuse to write out their reasoning.", instead: "a short explanation of the answer", source: guide + "fable-5-2"))
        o.append(.init("stop-first-error", .advice, .claude, ["stop at the first error", "stop on the first error", "stop and review at the first", "never retry"], "Fable 5.2 keeps to old stopping rules and leaves work unfinished.", source: guide + "fable-5-2"))
        o.append(.init("absolute-rules", .advice, .claude, ["never", "always", "must"], "Fable 5.2 takes these words as absolute. Check the reason still holds, and say when it applies.", source: guide + "fable-5-2"))
        o.append(.init("ask-first", .advice, .codex, ["ask first", "ask before", "wait for approval", "do not mutate"], "Said several times, this makes newer models ask about safe steps too. Say it once and name the safe steps.", source: latest + "gpt-5.6.md"))
        o.append(.init("be-brief", .advice, .codex, ["be concise", "keep it short", "be brief"], "Newer models are already short, and can now leave too much out.", source: latest + "gpt-5.6.md"))
        o.append(.init("fixed-ending", .advice, .codex, ["always include a summary", "summary and next steps", "always end with"], "OpenAI advises taking out broad formatting rules one at a time and comparing.", source: latest + "gpt-6.3-astra.md"))
        o.append(.init("codex-rules-size", .size, .codex, ["AGENTS.md"], "Codex stops loading AGENTS.md files once they total this much.", bytes: 32_768, source: "https://learn.chatgpt.com/docs/agent-configuration/agents-md"))
        // Pages and tools for a switch
        func note(_ id: String, _ p: Provider, _ m: String, _ why: String, _ page: String) { o.append(.init(id, .note, p, [m], why, source: page)) }
        note("notes-opus-5-6", .claude, "claude-opus-5-6", "Prompting Claude Opus 5.6", guide + "opus-5-6"); note("notes-sonnet-5-6", .claude, "claude-sonnet-5-6", "Prompting Claude Sonnet 5.6", guide + "sonnet-5-6")
        note("notes-fable-5-2", .claude, "claude-fable-5-2", "Prompting Claude Fable 5.2", guide + "fable-5-2"); note("notes-opus-5-5", .claude, "claude-opus-5-5", "Prompting Claude Opus 5.5", guide + "opus-5-5")
        note("notes-gpt-6-3-astra", .codex, "gpt-6.3-astra", "Using GPT-6.3 Astra", latest + "gpt-6.3-astra.md"); note("notes-gpt-6-2", .codex, "gpt-6.2*", "Using GPT-6.2", latest + "gpt-6.2-astra.md"); note("notes-gpt-6", .codex, "gpt-6-astra", "Using GPT-6", latest + "gpt-6-astra.md")
        note("notes-gemini-4", .antigravity, "gemini-4*", "Moving to Gemini 4", "https://docs.cloud.google.com/gemini/platform/models/migrate"); note("notes-gemini-helium", .antigravity, "gemini-helium*", "Moving to Gemini Helium", "https://docs.cloud.google.com/gemini/platform/models/migrate")
        o.append(.init("claude-prompt-audit", .tool, .claude, ["/doctor prompt-audit"], "Needs Claude Code 2.1.283 or later. Checks instructions, skills and agents, and shows its changes before making any.", source: "https://code.claude.com/docs/en/memory"))
        o.append(.init("codex-docs-migrate", .tool, .codex, ["$openai-docs migrate this project to"], "OpenAI's own skill for moving prompts to a named model.", source: latest + "gpt-6.3-astra.md"))
        return o
    }()
}
