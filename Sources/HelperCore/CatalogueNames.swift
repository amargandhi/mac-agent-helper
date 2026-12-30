import Foundation

/// Names that tools record for a model that is on a price list under a shorter one. Each is written out, as its maker lists it.
/// An ending nobody has looked up gives no price: a new name can be a new model at another price.
public extension Catalogue {
    static let names: [String: String] = {
        var o: [String: String] = [:]
        // OpenAI's dated versions, from each model's own page
        for (day, ids) in [
            "2024-07-18": ["gpt-4o-mini"], "2024-08-06": ["gpt-4o"], "2024-09-12": ["o1-mini", "o1-preview"], "2024-11-20": ["gpt-4o"], "2024-12-17": ["o1"], "2025-01-31": ["o3-mini"], "2025-02-27": ["gpt-4.5-preview"],
            "2025-03-11": ["gpt-4o-search-preview", "gpt-4o-mini-search-preview", "computer-use-preview"], "2025-03-19": ["o1-pro"], "2025-04-14": ["gpt-4.1", "gpt-4.1-mini", "gpt-4.1-nano"], "2025-04-16": ["o3", "o4-mini"], "2025-06-10": ["o3-pro"],
            "2025-06-26": ["o3-deep-research", "o4-mini-deep-research"], "2025-08-07": ["gpt-5", "gpt-5-mini", "gpt-5-nano"], "2025-10-06": ["gpt-5-pro"], "2025-11-13": ["gpt-5.1"], "2025-12-11": ["gpt-5.2", "gpt-5.2-pro"],
            "2026-03-05": ["gpt-5.4", "gpt-5.4-pro"], "2026-03-17": ["gpt-5.4-mini", "gpt-5.4-nano"], "2026-04-23": ["gpt-5.5", "gpt-5.5-pro"]
        ] { for id in ids { o["\(id)-\(day)"] = id } }
        // Antigravity adds how hard the model thinks. The price is the same.
        for (ids, efforts) in [
            (["gemini-4-carbon"], ["low", "medium", "high"]), (["gemini-4-neon", "gemini-4-hydrogen", "gemini-helium"], ["low", "medium", "high", "xhigh"]),
            (["gemini-4-argon"], ["medium", "high"]), (["gemini-3.8-flash", "gemini-3.7-flash", "gemini-3.6-flash"], ["low", "medium", "high"]),
            (["claude-opus-5-5", "claude-sonnet-5-5", "claude-opus-5-6", "claude-sonnet-5-6", "claude-fable-5-2", "claude-mythos-5-2"], ["low", "medium", "high", "max"])
        ] { for id in ids { for e in efforts { o["\(id)-\(e)"] = id } } }
        for id in ["claude-fable-5-2", "claude-mythos-5-2", "claude-opus-5-5"] {
            o[id + "-fast"] = id
            for effort in ["low", "medium", "high", "max"] {
                o[id + "-" + effort + "-fast"] = id
                o[id + "-fast-" + effort] = id
            }
        }
        o["claude-opus-4-6-thinking"] = "claude-opus-4-6"
        for name in ["neon", "carbon", "argon", "hydrogen"] {
            let id = "gemini-4-" + name
            o["gemini-" + name] = id
            for e in ["low", "medium", "high", "xhigh"] where o[id + "-" + e] == id { o["gemini-\(name)-\(e)"] = id }
        }
        // Names Antigravity records for models that Google's price list has under another one, as CodexBar and ccusage read them too.
        for (to, ids) in ["gemini-helium": ["gemini-4-helium", "gemini-4-helium-low", "gemini-4-helium-medium", "gemini-4-helium-high", "gemini-4-helium-xhigh"], "gemini-3.7-flash": ["gemini-3.7-flash-safety-le"],
                          "gemini-3.1-pro-preview": ["gemini-3.1-pro", "gemini-3.1-pro-low", "gemini-3.1-pro-high", "gemini-pro-agent", "gemini-pro-default"]] { for id in ids { o[id] = to } }
        return o
    }()
    /// The six ids the app ships with a * on the end, and all that each stands for. Kept in this form so that saved changes to them still fit.
    static let versions: [String: Set<String>] = [
        "claude-opus-4-5*": ["claude-opus-4-5", "claude-opus-4-5-20251101"], "claude-opus-4-1*": ["claude-opus-4-1", "claude-opus-4-1-20250805"], "claude-opus-4-2025*": ["claude-opus-4-20250514"],
        "claude-sonnet-4-5*": ["claude-sonnet-4-5", "claude-sonnet-4-5-20250929"], "claude-sonnet-4-2025*": ["claude-sonnet-4-20250514"], "claude-haiku-4-5*": ["claude-haiku-4-5", "claude-haiku-4-5-20251001"]
    ]
    /// Work a maker does under a name of its own and gives no price for. It is counted and shown without a cost, and nobody is asked to look one up.
    static let unlisted = ["codex-auto-review": "Codex auto-review", "gpt-5.3-codex-spark": "GPT-5.3 Codex Spark"]
    private static let known = Set(builtIn.models.map(\.id)).union(names.keys).union(names.values)
        .union(unlisted.keys).union(versions.values.joined()).union(usageGroups.values)

    /// Only unwrap a known deployment of a known model. In particular a new date, version or arbitrary path stays intact.
    internal static func routed(_ id: String) -> String {
        if known.contains(id) { return id }
        var s = id
        if let prefix = ["bedrock/", "bedrock:", "vertex_ai/", "vertex/", "vertex:", "vertexai/"].first(where: s.hasPrefix) { s.removeFirst(prefix.count) }
        if s.hasSuffix("[1m]") && s.contains("claude-") { s.removeLast(4) }
        if s.hasPrefix("publishers/google/models/gemini-") { s.removeFirst("publishers/google/models/".count) }
        if s.hasPrefix("publishers/anthropic/models/claude-") { s.removeFirst("publishers/anthropic/models/".count) }
        if let prefix = ["anthropic.", "us.anthropic.", "eu.anthropic.", "apac.anthropic.", "global.anthropic.", "au.anthropic.", "jp.anthropic."].first(where: s.hasPrefix) {
            s.removeFirst(prefix.count)
            guard s.hasPrefix("claude-") else { return id }
            if s.hasSuffix("-v1:0") || s == "claude-3-5-sonnet-20241022-v2:0" { s.removeLast(5) }
        }
        if s.hasPrefix("claude-"), s.dropLast(8).last == "@", s.suffix(8).allSatisfy(\.isNumber) {
            s = String(s.dropLast(9)) + "-" + String(s.suffix(8))
        }
        if s.hasPrefix("gemini-"), let tier = s.range(of: "-tiered"), known.contains(String(s[..<tier.lowerBound])),
           tier.upperBound == s.endIndex || s[tier.upperBound] == "-" { s.removeSubrange(tier) }
        guard s.hasPrefix("claude-") || s.hasPrefix("gemini-") else { return id }
        return known.contains(s) ? s : id
    }

    /// The id used to group and select use. This is deliberately separate from price lookup:
    /// dated releases and exact overrides can have different prices within one row.
    private static let groups: [String: String] = {
        var ids = usageGroups
        for (key, spellings) in versions {
            let base = spellings.min { $0.count < $1.count }!
            for s in spellings { ids[s] = base }
            ids[key] = base; ids[String(key.dropLast())] = base
        }
        return ids
    }()
    typealias UsageModel = (id: String, effort: String?, fast: Bool, known: Bool)
    static func usageModel(_ raw: String, exact: Set<String> = []) -> UsageModel {
        let s = routed(plain(raw)), base = names[s] ?? s
        guard known.contains(s) || groups[s] != nil || exact.contains(s) else { return (raw, nil, false, false) }
        let fast = base != s && (s.hasSuffix("-fast") || s.hasPrefix(base + "-fast-"))
        let suffix = String((s.hasSuffix("-fast") ? s.dropLast(5) : s[...]).split(separator: "-").last ?? "")
        let effort = base != s && ["minimal", "low", "medium", "high", "xhigh", "max", "ultra", "thinking"].contains(suffix) ? suffix : nil
        return (groups[base] ?? base, effort, fast, true)
    }
    /// Part of the price list's version, because a new name here changes what past use costs.
    internal static let namesMark = "routed-2 " + names.sorted { $0.key < $1.key }.map { $0.key + ">" + $0.value }.joined(separator: " ") + versions.sorted { $0.key < $1.key }.map { $0.key + ">" + $0.value.sorted().joined(separator: ",") }.joined(separator: " ")
}
