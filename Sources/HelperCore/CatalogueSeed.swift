import Foundation

/// What the app ships with. Every price was read on the provider's own page on 26 December 2026.
/// Older models came in from the project’s own notes, but only rows with a dated page of their maker. Where a price page has no date, or two pages disagree, there is no price.
/// A price starts on the day an official page says it did, or else on the day it was read, so older use has no price rather than a guess.
/// Token prices exclude fast, batch, priority and regional prices. OpenAI sells cache writes for 30 minutes and 12 hours, not 5 minutes and 1 hour, so those two are left empty.
public extension Catalogue {
    static let seeded = Day("2026-12-26")!
    static let builtIn = Catalogue(models: claudeModels + openAIModels + googleModels, limits: [
        .init("five_hour", "5 hours"), .init("seven_day", "Week"), .init("seven_day_opus", "Week, Opus"), .init("seven_day_sonnet", "Week, Sonnet"),
        .init("5h", "5 hours"), .init("week", "Week"), .init("week-opus", "Week, Opus"), .init("week-sonnet", "Week, Sonnet")
    ], panel: CataloguePanel(), stale: builtInStale, rates: builtInRates)

    static let builtInRates: [UseRate] = {
        let day = Day("2026-12-27")!, page = "https://learn.chatgpt.com/docs/pricing#speed-multipliers"
        let change = Day("2027-03-01")!.start + 28_800, end = Day("2027-01-01")!.start + 28_800
        var a: [UseRate] = []
        for (included, models) in [(2.0, ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol"]), (2.5, ["gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna"])] {
            for m in models {
                a.append(.init(.codex, m, gain: 1.5, included: included, credits: 2, source: page, checked: day))
                // ChatGPT Business (team) does not offer Ultrafast.
                a.append(.init(.codex, m, gain: 1.5, included: 1, credits: 1, plans: ["team"], until: end, source: page, checked: day))
            }
        }
        for m in ["gpt-6.2-astra", "gpt-6.2-sol"] {
            a.append(.init(.codex, m, .ultrafast, gain: 4.5, included: 6, credits: 3, until: change, source: page, checked: day))
            a.append(.init(.codex, m, .ultrafast, gain: 4.5, included: 6, credits: 6, from: change, source: page, checked: day))
        }
        a.append(.init(.codex, "gpt-6-astra", .ultrafast, gain: 8, included: 8, credits: 6, source: page, checked: day))
        a.append(.init(.codex, "gpt-6.1-sol", .ultrafast, included: 8, credits: 6, source: page, checked: day))
        for m in ["claude-opus-5-5", "claude-opus-5", "claude-fable-5-2"] {
            a.append(.init(.claude, m, gain: 2.5, included: 0, credits: 2, source: "https://code.claude.com/docs/en/fast-mode", checked: day))
        }
        a.append(.init(.claude, nil, .any, included: 0.5, credits: nil, plans: ["pro", "max", "ultra", "team", "enterprise"],
                       from: Day("2026-12-21")!.start + 68_400, until: Day("2027-01-04")!.start, mayEndEarly: true,
                       source: "https://support.claude.com/en/articles/19096155-holiday-2026-usage-promotion", checked: day))
        return a
    }()

    /// The page an agent should look at for each provider.
    static func pricePage(_ p: Provider) -> String {
        switch p { case .claude: "https://platform.claude.com/docs/en/about-claude/pricing"; case .codex: "https://developers.openai.com/api/docs/pricing"; case .antigravity, .gemini: "https://aistudio.google.com/docs/pricing"; case .grok: "https://docs.x.ai/docs/models"; case .opencode: "https://opencode.ai/docs/zen"; case .copilot: "https://docs.github.com/en/copilot/concepts/billing/copilot-requests"; case .muse: "https://ai.meta.com" }
    }
    private static func price(_ p: Provider, _ from: String, _ r: TokenRates, above: Int? = nil, _ long: TokenRates? = nil, page: String? = nil) -> ModelPrice {
        ModelPrice(from: Day(from)!, rates: r, above: above.flatMap { n in long.map { LongRates(tokens: n, rates: $0) } }, source: page ?? pricePage(p), checked: seeded)
    }
    private static func model(_ id: String, _ p: Provider, _ name: String, _ prices: [ModelPrice]) -> CatalogueModel { CatalogueModel(id: id, provider: p, name: name, prices: prices) }

    // Several shipped price histories can belong to one row. Never substitute these ids when pricing.
    internal static let usageGroups = [
        "gpt-5.6": "gpt-5.6-sol", "gpt-4o-2024-05-13": "gpt-4o",
        "claude-3-5-sonnet-20240620": "claude-3-5-sonnet", "claude-3-5-sonnet-20241022": "claude-3-5-sonnet"
    ]

    // MARK: Claude. Starting days are from Anthropic's launch posts and release notes.
    private static func c(_ id: String, _ name: String, _ from: String, _ r: TokenRates) -> CatalogueModel { model(id, .claude, name, [price(.claude, from, r)]) }
    private static let claudeModels: [CatalogueModel] = {
        let opus = TokenRates(5, 25, 0.5, 6.25, 10), old = TokenRates(15, 75, 1.5, 18.75, 30), sonnet = TokenRates(3, 15, 0.3, 3.75, 6)
        let fable = TokenRates(10, 50, 1, 12.5, 20), fable1 = TokenRates(10, 50, 0.25, 12.5, 20), fable2 = TokenRates(8, 40, 0.2, 10, 16), opus5 = TokenRates(4, 20, 0.2, 5, 8)
        var o: [CatalogueModel] = []
        o.append(c("claude-fable-5-2", "Claude Fable 5.2", "2026-11-09", fable2)); o.append(c("claude-mythos-5-2", "Claude Mythos 5.2", "2026-11-09", fable2))
        o.append(c("claude-fable-5-1", "Claude Fable 5.1", "2026-09-01", fable1)); o.append(c("claude-mythos-5-1", "Claude Mythos 5.1", "2026-09-01", fable1))
        o.append(c("claude-fable-5", "Claude Fable 5", "2026-06-09", fable)); o.append(c("claude-mythos-5", "Claude Mythos 5", "2026-06-09", fable))
        o.append(c("claude-opus-5-6", "Claude Opus 5.6", "2026-12-21", opus5)); o.append(c("claude-opus-5-5", "Claude Opus 5.5", "2026-09-22", opus5))
        o.append(c("claude-opus-5", "Claude Opus 5", "2026-07-24", opus)); o.append(c("claude-opus-4-8", "Claude Opus 4.8", "2026-05-28", opus)); o.append(c("claude-opus-4-7", "Claude Opus 4.7", "2026-04-16", opus))
        // Long requests cost more until the 1M context became standard on 13 March 2026.
        o.append(model("claude-opus-4-6", .claude, "Claude Opus 4.6", [price(.claude, "2026-02-05", opus, above: 200_000, TokenRates(10, 37.5, 1, 12.5, 20), page: "https://www.anthropic.com/news/claude-opus-4-6"), price(.claude, "2026-03-13", opus)]))
        o.append(c("claude-opus-4-5*", "Claude Opus 4.5", "2025-11-24", opus)); o.append(c("claude-opus-4-1*", "Claude Opus 4.1", "2025-08-05", old)); o.append(c("claude-opus-4-2025*", "Claude Opus 4", "2025-05-22", old))
        o.append(c("claude-sonnet-5-6", "Claude Sonnet 5.6", "2026-12-21", TokenRates(2, 10, 0.1, 2.5, 4)))
        o.append(model("claude-sonnet-5-5", .claude, "Claude Sonnet 5.5", [price(.claude, "2026-09-28", TokenRates(2, 10, 0.2, 2.5, 4)), price(.claude, "2026-10-07", TokenRates(2, 10, 0.1, 2.5, 4))]))
        o.append(c("claude-sonnet-5", "Claude Sonnet 5", "2026-06-30", TokenRates(2, 10, 0.2, 2.5, 4))); o.append(c("claude-sonnet-4-6", "Claude Sonnet 4.6", "2026-02-17", sonnet))
        o.append(c("claude-sonnet-4-5*", "Claude Sonnet 4.5", "2025-09-29", sonnet)); 
        let notes = "https://platform.claude.com/docs/en/release-notes/overview", news = "https://www.anthropic.com/news/"
        o.append(model("claude-sonnet-4-2025*", .claude, "Claude Sonnet 4", [price(.claude, "2025-05-22", sonnet), price(.claude, "2025-08-12", sonnet, above: 200_000, TokenRates(6, 22.5, 0.6, 7.5, 12), page: "https://claude.com/resources/articles/1m-context"), price(.claude, "2026-04-30", sonnet, page: notes)]))
        o.append(model("claude-haiku-5-5", .claude, "Claude Haiku 5.5", [price(.claude, "2026-10-07", TokenRates(0.1, 0.5, 0.01, 0.125, 0.2), above: 100_000, TokenRates(0.5, 2.5, 0.05, 0.625, 1))]))
        o.append(c("claude-haiku-4-5*", "Claude Haiku 4.5", "2025-10-15", TokenRates(1, 5, 0.1, 1.25, 2)))
        // Retired ones. Prompt caching began on 14 August 2024 and one-hour writes on 13 August 2025, so there is no cache price before that.
        let hour = "https://www-cdn.anthropic.com/files/4zrzovbb/website/3684c2faafb97418665782cea0001f439f74b1d2.pdf", family = news + "claude-3-family", s3 = TokenRates(3, 15, 0.3, 3.75)
        func was(_ id: String, _ name: String, _ all: [(String, TokenRates, String)]) { o.append(model(id, .claude, name, all.map { price(.claude, $0.0, $0.1, page: $0.2) })) }
        was("claude-mythos-preview", "Claude Mythos Preview", [("2026-04-07", TokenRates(25, 125), "https://www.anthropic.com/project/glasswing")])
        was("claude-3-7-sonnet-20250219", "Claude 3.7 Sonnet", [("2025-02-24", s3, news + "claude-3-7-sonnet"), ("2025-08-13", sonnet, hour)])
        was("claude-3-5-sonnet-20241022", "Claude 3.5 Sonnet", [("2024-10-22", s3, news + "3-5-models-and-computer-use"), ("2025-08-13", sonnet, hour)])
        was("claude-3-5-sonnet-20240620", "Claude 3.5 Sonnet", [("2024-06-20", TokenRates(3, 15), news + "claude-3-5-sonnet"), ("2024-08-14", s3, notes), ("2025-08-13", sonnet, hour)])
        was("claude-3-5-haiku-20241022", "Claude 3.5 Haiku", [("2024-12-03", TokenRates(0.8, 4, 0.08, 1), "https://claude.com/resources/articles/trainium2-and-distillation"), ("2025-08-13", TokenRates(0.8, 4, 0.08, 1, 1.6), hour)])
        was("claude-3-opus-20240229", "Claude 3 Opus", [("2024-03-04", TokenRates(15, 75), family), ("2024-08-14", TokenRates(15, 75, 1.5, 18.75), notes), ("2025-08-13", old, hour)])
        was("claude-3-sonnet-20240229", "Claude 3 Sonnet", [("2024-03-04", TokenRates(3, 15), family)]); was("claude-3-haiku-20240307", "Claude 3 Haiku", [("2024-03-13", TokenRates(0.25, 1.25), family)])
        return o
    }()

    // MARK: OpenAI. Above 272,000 input tokens the whole request costs twice the input and 1.5 times the output.
    private static func g(_ id: String, _ name: String, _ from: String, _ i: Double, _ out: Double, _ cached: Double?, long: Bool = true, page: String? = nil) -> CatalogueModel {
        model(id, .codex, name, [price(.codex, from, TokenRates(i, out, cached), above: long ? 272_000 : nil, long ? TokenRates(i * 2, (out * 1.5e6).rounded() / 1e6, cached.map { $0 * 2 }) : nil, page: page)])
    }
    private static let openAIModels: [CatalogueModel] = {
        let own = "https://developers.openai.com/api/docs/models/"; var o: [CatalogueModel] = []
        o.append(g("gpt-6.3-astra", "GPT-6.3 Astra", "2026-12-11", 8, 40, 0.4)); o.append(g("gpt-6.2-astra", "GPT-6.2 Astra", "2026-11-17", 8, 40, 0.4)); o.append(g("gpt-6.2-sol", "GPT-6.2 Sol", "2026-11-17", 2, 10, 0.1))
        o.append(g("gpt-6.1-terra", "GPT-6.1 Terra", "2026-10-26", 1, 5, 0.05)); o.append(g("gpt-6.1-sol", "GPT-6.1 Sol", "2026-09-29", 2, 10, 0.1))
        o.append(g("gpt-6-sol", "GPT-6 Sol", "2026-09-22", 2, 10, 0.2)); o.append(g("gpt-6-luna", "GPT-6 Luna", "2026-09-22", 0.1, 0.5, 0.01)); o.append(g("gpt-6-astra", "GPT-6 Astra", "2026-09-03", 10, 50, 1))
        // Cheaper for a while from 21 August 2026. The day that ended is not on any official page, so the price starts on the day it was read.
        o.append(g("gpt-5.6-sol", "GPT-5.6 Sol", "2026-12-26", 5, 30, 0.5)); o.append(g("gpt-5.6", "GPT-5.6 Sol", "2026-12-26", 5, 30, 0.5))
        // Luna cost five times as much before 30 July 2026. That is for the owner to accept, so it is not here.
        o.append(model("gpt-5.6-terra", .codex, "GPT-5.6 Terra", g("", "", "2026-06-26", 2.5, 15, 0.25, page: "https://openai.com/index/previewing-gpt-5-6-sol/").prices + g("", "", "2026-07-30", 2, 12, 0.2).prices)); o.append(g("gpt-5.6-luna", "GPT-5.6 Luna", "2026-07-30", 0.2, 1.2, 0.02))
        o.append(g("gpt-5.5", "GPT-5.5", "2026-04-24", 5, 30, 0.5)); o.append(g("gpt-5.5-pro", "GPT-5.5 Pro", "2026-04-24", 30, 180, nil))
        o.append(g("gpt-5.4", "GPT-5.4", "2026-03-05", 2.5, 15, 0.25)); o.append(g("gpt-5.4-pro", "GPT-5.4 Pro", "2026-03-05", 30, 180, nil))
        o.append(g("gpt-5.4-mini", "GPT-5.4 Mini", "2026-03-17", 0.75, 4.5, 0.075, long: false)); o.append(g("gpt-5.4-nano", "GPT-5.4 Nano", "2026-03-17", 0.2, 1.25, 0.02, long: false))
        o.append(g("gpt-5.3-codex", "GPT-5.3 Codex", "2026-02-24", 1.75, 14, 0.175, long: false, page: own + "gpt-5.3-codex")); o.append(g("gpt-5.2-codex", "GPT-5.2 Codex", "2026-01-14", 1.75, 14, 0.175, long: false, page: own + "gpt-5.2-codex"))
        o.append(g("gpt-5.2", "GPT-5.2", "2025-12-11", 1.75, 14, 0.175, long: false)); o.append(g("gpt-5.2-pro", "GPT-5.2 Pro", "2025-12-11", 21, 168, nil, long: false))
        o.append(g("gpt-5.1", "GPT-5.1", "2025-11-13", 1.25, 10, 0.125, long: false)); o.append(g("gpt-5.1-codex", "GPT-5.1 Codex", "2025-11-13", 1.25, 10, 0.125, long: false, page: own + "gpt-5.1-codex"))
        o.append(g("gpt-5.1-codex-max", "GPT-5.1 Codex Max", "2025-12-04", 1.25, 10, 0.125, long: false, page: own + "gpt-5.1-codex-max")); o.append(g("gpt-5.1-codex-mini", "GPT-5.1 Codex Mini", "2025-11-13", 0.25, 2, 0.025, long: false, page: own + "gpt-5.1-codex-mini"))
        o.append(g("gpt-5-codex", "GPT-5 Codex", "2025-09-23", 1.25, 10, 0.125, long: false, page: own + "gpt-5-codex")); o.append(g("gpt-5", "GPT-5", "2025-08-07", 1.25, 10, 0.125, long: false, page: own + "gpt-5")); o.append(g("gpt-5-mini", "GPT-5 Mini", "2025-08-07", 0.25, 2, 0.025, long: false, page: own + "gpt-5-mini"))
        // For one kind of work each, some only for approved customers
        for (id, name, i, out, cached) in [("gpt-6-cyber", "GPT-6 Cyber", 20, 100, 2), ("gpt-6-rosalind", "GPT-6 Rosalind", 10, 50, 1), ("gpt-6.3-astra-law", "GPT-6.3 Astra Law", 8, 40, 0.4), ("gpt-6.2-astra-law", "GPT-6.2 Astra Law", 8, 40, 0.4), ("gpt-6-astra-law", "GPT-6 Astra Law", 10, 50, 1),
            ("gpt-6.3-astra-healthcare", "GPT-6.3 Astra Healthcare", 8, 40, 0.4), ("gpt-6.2-astra-healthcare", "GPT-6.2 Astra Healthcare", 8, 40, 0.4), ("gpt-6-astra-healthcare", "GPT-6 Astra Healthcare", 10, 50, 1), ("gpt-6.2-sol-healthcare", "GPT-6.2 Sol Healthcare", 2, 10, 0.1),
            ("gpt-6.1-sol-healthcare", "GPT-6.1 Sol Healthcare", 2, 10, 0.1), ("gpt-6.1-terra-healthcare", "GPT-6.1 Terra Healthcare", 1, 5, 0.05), ("gpt-6-luna-healthcare", "GPT-6 Luna Healthcare", 0.1, 0.5, 0.01)] as [(String, String, Double, Double, Double)] { o.append(g(id, name, "2026-12-26", i, out, cached)) }
        o.append(g("gpt-6.2-cyber", "GPT-6.2 Cyber", "2026-12-21", 40, 200, 2)); o.append(g("gpt-rosalind-research", "GPT Rosalind Research", "2026-10-05", 5, 25, 0.5, long: false, page: "https://developers.openai.com/api/docs/changelog"))
        for (id, name, i, out, cached) in [("gpt-5.6-cyber", "GPT-5.6 Cyber", 12.5, 75, 1.25), ("gpt-5.5-cyber-preview", "GPT-5.5 Cyber Preview", 12.5, 75, 1.25), ("gpt-rosalind-discovery", "GPT Rosalind Discovery", 5, 25, 0.5), ("chat-latest", "Chat Latest", 5, 30, 0.5), ("gpt-5-search-api", "GPT-5 Search API", 1.25, 10, 0.125)] as [(String, String, Double, Double, Double)] { o.append(g(id, name, "2026-12-26", i, out, cached, long: false)) }
        // Older ones, from the day of the post that gives the price. A model card without a date is not enough, which leaves out o1, o3-mini, o4-mini and others. Before 10 June 2025 o3 cost five times as much, which is for the owner to accept.
        let post = "https://openai.com/index/", cut = "https://community.openai.com/t/o3-is-80-cheaper-and-introducing-o3-pro/1284925", caching = post + "api-prompt-caching/", tools = post + "function-calling-and-other-api-updates/", devday = post + "new-models-and-developer-products-announced-at-devday/"
        func was(_ id: String, _ name: String, _ all: [(String, TokenRates, String)]) { o.append(model(id, .codex, name, all.map { price(.codex, $0.0, $0.1, page: $0.2) })) }
        was("gpt-5-nano", "GPT-5 Nano", [("2025-08-07", TokenRates(0.05, 0.4, 0.005), post + "introducing-gpt-5-for-developers/")]); was("codex-mini-latest", "Codex Mini", [("2025-05-16", TokenRates(1.5, 6, 0.375), post + "introducing-codex/")])
        was("o3", "o3", [("2025-06-10", TokenRates(2, 8, 0.5), cut)]); was("o3-pro", "o3 Pro", [("2025-06-10", TokenRates(20, 80), cut)]); was("o1-preview", "o1 (preview)", [("2024-10-01", TokenRates(15, 60, 7.5), caching)])
        for (id, name, r) in [("gpt-4.1", "GPT-4.1", TokenRates(2, 8, 0.5)), ("gpt-4.1-mini", "GPT-4.1 Mini", TokenRates(0.4, 1.6, 0.1)), ("gpt-4.1-nano", "GPT-4.1 Nano", TokenRates(0.1, 0.4, 0.025))] { was(id, name, [("2025-04-14", r, post + "gpt-4-1/")]) }
        was("gpt-4o", "GPT-4o", [("2024-08-06", TokenRates(2.5, 10), post + "introducing-structured-outputs-in-the-api/"), ("2024-10-01", TokenRates(2.5, 10, 1.25), caching)]); was("gpt-4o-2024-05-13", "GPT-4o (May 2024)", [("2024-05-13", TokenRates(5, 15), post + "hello-gpt-4o/")])
        was("gpt-4o-mini", "GPT-4o Mini", [("2024-07-18", TokenRates(0.15, 0.6), post + "gpt-4o-mini-advancing-cost-efficient-intelligence/"), ("2024-10-01", TokenRates(0.15, 0.6, 0.075), caching)])
        was("gpt-4-1106-preview", "GPT-4 Turbo Preview (November 2023)", [("2023-11-06", TokenRates(10, 30), devday)]); was("gpt-3.5-turbo-1106", "GPT-3.5 Turbo (November 2023)", [("2023-11-06", TokenRates(1, 2), devday)])
        was("gpt-3.5-turbo-0125", "GPT-3.5 Turbo (February 2024)", [("2024-02-01", TokenRates(0.5, 1.5), post + "new-embedding-models-and-api-updates/")])
        was("gpt-3.5-turbo-0613", "GPT-3.5 Turbo (June 2023)", [("2023-06-13", TokenRates(1.5, 2), tools)]); was("gpt-3.5-turbo-16k-0613", "GPT-3.5 Turbo 16K (June 2023)", [("2023-06-13", TokenRates(3, 4), tools)])
        return o
    }()

    // MARK: Google
    private static func a(_ id: String, _ name: String, _ prices: [ModelPrice]) -> CatalogueModel { model(id, .antigravity, name, prices) }
    /// `at` is the part of Google's documentation that gives the price or its day.
    private static func on(_ from: String, _ r: TokenRates, _ at: String? = nil) -> ModelPrice { price(.antigravity, from, r, page: at.map { "https://aistudio.google.com/docs/" + $0 }) }
    private static let googleModels: [CatalogueModel] = {
        let read = seeded.text, intro = TokenRates(0.75, 3.75, 0.075), flash = TokenRates(1.5, 7.5, 0.15), pro = price(.antigravity, read, TokenRates(2, 12, 0.2), above: 200_000, TokenRates(4, 18, 0.4))
        // From 12 January 2027 Gemini 4 also charges for writing to its 5 minute cache.
        let writes = "caching#gemini-4-caching-pricing-changes", december = "changelog#12-01-2026", full = TokenRates(4, 20, 0.2), paid = TokenRates(4, 20, 0.2, 5), small = TokenRates(1.5, 7.5, 0.075), smallPaid = TokenRates(1.5, 7.5, 0.075, 1.875)
        var o: [CatalogueModel] = []
        o.append(a("gemini-4-carbon", "Gemini Carbon", [on("2026-11-10", TokenRates(2, 10), "changelog#11-10-2026"), on("2026-12-01", full, december), on("2027-01-12", paid, writes)]))
        o.append(a("gemini-4-neon", "Gemini Neon", [on("2026-11-18", TokenRates(3, 15, 0.15)), on("2027-01-12", TokenRates(3, 15, 0.15, 3.75), writes)]))
        o.append(a("gemini-4-hydrogen", "Gemini Hydrogen", [on("2026-11-12", small), on("2027-01-12", smallPaid, writes)])); o.append(a("gemini-helium", "Gemini Helium", [on("2026-12-18", small), on("2027-01-12", smallPaid, writes)]))
        // Existing projects have had Carbon for Argon since 15 December 2026, at the same price. Whether its cache writes will be charged is not said.
        o.append(a("gemini-4-argon", "Gemini Argon", [on("2026-10-13", TokenRates(2, 10, 0.1), "changelog#10-13-2026"), on("2026-12-01", full, december)]))
        o.append(a("gemini-3.8-flash", "Gemini 3.8 Flash", [on("2026-09-02", intro), on("2027-01-01", flash)])); o.append(a("gemini-3.6-flash", "Gemini 3.6 Flash", [on(read, intro), on("2027-01-01", flash)]))
        // Google's API answers with 3.8 since 8 October 2026, at the same price. For 3.5 Flash, 2.5 Pro and 2.5 Flash it also answers with a newer model, but at another price than elsewhere, and a chat does not say which way it went. So those have none.
        o.append(a("gemini-3.7-flash", "Gemini 3.7 Flash", [on("2026-08-13", TokenRates(0.75, 3.75), "changelog#08-13-2026"), on("2026-10-08", intro, "changelog#10-08-2026"), on("2027-01-01", flash)]))
        o.append(a("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite", [on("2026-07-21", TokenRates(0.3, 2.5, 0.03))]))
        o.append(a("gemini-3.1-pro-preview", "Gemini 3.1 Pro (preview)", [pro])); o.append(a("gemini-3.1-pro-preview-customtools", "Gemini 3.1 Pro (preview, custom tools)", [pro]))
        o.append(a("gemini-3.1-flash-lite", "Gemini 3.1 Flash-Lite", [on(read, TokenRates(0.25, 1.5, 0.025))])); o.append(a("gemini-3.1-flash-lite-preview", "Gemini 3.1 Flash-Lite (preview)", [on("2026-03-03", TokenRates(0.25, 1.5), "changelog#03-03-2026")]))
        o.append(a("gemini-3-flash-preview", "Gemini 3 Flash (preview)", [on("2025-12-17", TokenRates(0.5, 3, 0.05), "changelog#12-17-2025")]))
        o.append(a("gemini-2.5-flash-lite", "Gemini 2.5 Flash-Lite", [on("2025-07-22", TokenRates(0.1, 0.4), "changelog#07-22-2025"), on(read, TokenRates(0.1, 0.4, 0.01))]))
        return o
    }()
}
