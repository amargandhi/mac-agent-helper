import Foundation
import HelperCore

let reviewHelp = """
MacAgentHelper review [--range today|7d|30d|90d|month] [--project NAME] [--on MAC] [--provider NAME] [--json]
  What agents did on every Mac: tokens, limits reached, stopped chats, who used which model, and how full each Mac was.
  It gives facts and gaps, under 8 KB. Read coverage first. What is left out is not known, and is never 0.
  Keep to advice_limits: they follow from this person's own limits and Macs. earlier_answers says what the person thought of older advice.
\(lookHelp)
MacAgentHelper review save --title TEXT --range 30d [--project NAME] < review.json
  {"summary": "Two sentences.", "findings": [{"claim": "What you saw.", "suggestion": "What to try.", "evidence": ["run:MAC/ID", "limit:ID", "mac:ID"]}]}
  Every finding needs evidence IDs from MacAgentHelper review, runs or export. Up to 20 findings, 400 characters for each claim or suggestion.
  Leave out paths, file names, addresses and logins. Use the same --range as the review it is about.
MacAgentHelper review list    review show ID    saved on this Mac only
MacAgentHelper review answer ID FINDING agreed|not-useful|done|none --owner-said "THEIR WORDS"
  The answer is the person's. Pass it on only when they gave it. none takes it back.
In the owner's terminal: MacAgentHelper review delete ID --owner, and review restore ID --owner for 30 days after.
"""

extension Options {
    /// The dates are worked out by this Mac's clock, in the zone of whoever asks.
    mutating func rangeArguments(_ a: inout Arguments, otherwise: String? = nil) throws {
        let word = take("range") ?? otherwise; if let word { guard ["today", "7d", "30d", "90d", "month"].contains(word) else { throw usage("Unknown range.", "Choose today, 7d, 30d, 90d or month.") }; a["range"] = .string(word) }
        a["zone"] = .string(TimeZone.current.identifier); a["project"] = take("project").map(JSONValue.string)
    }
    mutating func reviewCommand(_ input: () throws -> Data) throws -> (verb: String, args: Arguments) {
        var a = Arguments()
        guard let word = pop() else {
            try rangeArguments(&a, otherwise: "30d"); a["mac"] = take("on").map(JSONValue.string)
            // One provider asked for by name: only that one, shown even when it is hidden (accounts.shown).
            if let p = take("provider") { guard Provider(rawValue: p) != nil else { throw usage("Unknown provider.", "Choose \(Provider.idList).") }; a["provider"] = .string(p) }
            return ("review", a)
        }
        func id(_ o: inout Options) throws -> JSONValue { let s = try o.required("review ID", positional: true); guard safeID(s) else { throw usage("Invalid review ID.", "MacAgentHelper review list") }; return .string(s) }
        if let q = LookQuestion(rawValue: word) { return try lookArguments(q) }
        switch word {
        case "list": if let n = take("limit") { a["limit"] = .number(Double(try positive(n))) }; return ("reviews", a)
        case "show": return ("reviews", ["id": try id(&self)])
        case "save":
            a["title"] = .string(try required("title")); guard has("range") else { throw usage("Missing --range.", "Use the range of the review it is about, such as --range 30d.") }
            try rangeArguments(&a); let data = try input()
            guard data.count <= 128_000, let v = try? Wire.decoder().decode(JSONValue.self, from: data), case .object = v else { throw usage("Expected one JSON object on standard input, 128 KB at most. Nothing was saved.", "MacAgentHelper review --help shows an example.") }
            a["review"] = v; a["timeout_s"] = 40; return ("review-save", a)
        case "answer":
            return ("review-answer", ["id": try id(&self)])          // the rest is read with the other owner commands
        case "delete", "restore": return ("review-" + word, ["id": try id(&self)])
        default: throw usage("There is no review command called \"\(Text.safe(word, max: 30))\".", "Did you mean MacAgentHelper review \(nearest(word, in: ["save", "list", "show", "answer", "delete", "restore"] + LookQuestion.allCases.map(\.rawValue)))?")
        }
    }
}

extension Options {
    /// `runs --all-macs`, and any filter that needs the joined record. --on is then which Mac it ran on, not which helper is asked.
    mutating func chatFilters(_ a: inout Arguments) throws {
        if try flag("no-titles") { a["titles"] = false }
        var all = try flag("all-macs") || has("limit"); if try flag("subagents") { a["subagents"] = true; all = true }
        for k in ["account", "provider", "model", "app", "project", "stop", "parent"] { if let v = take(k) { a[k] = .string(v); all = true } }
        if let v = take("started-by") { a["started_by"] = .string(v); all = true }
        if let p = a["provider"]?.string, Provider(rawValue: p) == nil { throw usage("Unknown provider.", "Choose \(Provider.idList).") }
        if let s = a["stop"]?.string, !["finished", "limit", "error", "interrupted", "open", "unknown"].contains(s) { throw usage("Unknown --stop.", "Choose finished, limit, error, interrupted, open or unknown.") }
        if has("range") { all = true; let project = a["project"]; try rangeArguments(&a); a["project"] = project }
        guard all else { return }
        a["all"] = true; a["mac"] = take("on").map(JSONValue.string); if let n = take("limit") { a["limit"] = .number(Double(try positive(n, max: 500))) }
    }
}
