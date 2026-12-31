import Foundation
import HelperCore

let usageHelp = """
MacAgentHelper usage [--range 24h|today|7d|30d|90d|month|reset] [--by account|mac|provider|model|app|project|chat|day|hour]
  [--since 2026-12-01] [--until 2026-12-26] [--account NAME] [--mac all|MAC] [--provider claude|codex|antigravity]
  [--model ID] [--app NAME] [--project NAME] [--json]
MacAgentHelper usage year [2026] [--weeks 24] [--account NAME] [--mac MAC] [--provider NAME] [--model ID] [--json]
Tokens, and an API estimate: what they would cost at API prices. Your subscription is billed separately.
--until includes that whole day. reset needs --account, and counts from its last weekly reset, or 5 hours with --window 5h.
usage year: twelve months, or one calendar year. Total, days with use, busiest day, longest and current run of days, and each month.
With --json every day, how strong it is among your own days from 1 to 4, and why an empty day is empty.
Other use of a limit adds no tokens. See MacAgentHelper limits --json for the estimate.
Use unknown for what could not be told, such as --account unknown.

MacAgentHelper usage split --account NAME [--window ID] [--range today|7d|30d|90d|month] [--since DATE] [--until DATE] [--by hour|day] [--json]
\(SplitHelp.text)
"""

let limitsHelp = """
MacAgentHelper limits [--json]
MacAgentHelper limits --import-old [--json]  \(OldReadingText.help)
MacAgentHelper limits --import-old --from FILE [--json]  \(OldCopyWords.help)
MacAgentHelper limits --periods [--weeks 8] [--account NAME] [--json]
MacAgentHelper limits --facts [--weeks 8] [--account NAME] [--json]
How much of each limit is used now, or how high each one went in every past period: the highest use, when 80, 95 and 100% were
passed, and how long it was full. All your Macs are put together, and one account read by two Macs counts once.
Other estimates the share these Macs cannot explain, in points of the whole limit. --json gives the range and basis.
--facts: Limit facts that cannot be worked out later: when a chat stopped at a full limit and resumed, what other accounts had
left and how old that reading was, what expired unused, expiring extra resets, and why a Mac had no room. Unknown is shown as
unknown.
"""

extension Options {
    /// `MacAgentHelper limits` alone is `MacAgentHelper show limits`.
    mutating func limitsCommand() throws -> String { if try flag("import-old") { return "limit-import-old" }; if try flag("periods") { return "limit-periods" }; if try flag("facts") { return "limit-facts" }; words = ["limits"] + words; return "show" }
    mutating func limitPeriodArguments(_ a: inout Arguments) throws {
        if let w = take("weeks") { guard let n = Double(w), n >= 1, n <= 520 else { throw usage("Invalid number of weeks.", "Use --weeks 8.") }; a["weeks"] = .number(n) }
        a["account"] = take("account").map(JSONValue.string)
    }
    mutating func usageArguments(_ a: inout Arguments, _ now: Date, zone: TimeZone = .current) throws {
        // Days are the viewer's days, wherever the figures come from.
        a["zone"] = .string(zone.identifier)
        let since = take("since"), until = take("until"), range = take("range") ?? pop()
        if since != nil || until != nil {
            guard range == nil else { throw usage("Use --range or --since, not both.") }
            guard let since else { throw usage("--until needs --since.") }
            a["range"] = "custom"; a["from"] = .string(try day(since, zone, now, end: false))
            if let until { a["to"] = .string(try day(until, zone, now, end: true)) }
            // The API's own whole-second times, so they sort as they are written.
            if let from = a["from"]?.string, from >= a["to"]?.string ?? ISO8601DateFormatter().string(from: now) { throw usage("The start is not before the end.", "Use --since with an earlier date than --until.") }
        } else {
            let names = UsageRange.allCases.filter { $0 != .custom }.map(\.rawValue), r = range ?? UsageRange.days7.rawValue
            guard names.contains(r) else { throw usage("Unknown range.", "Choose \(names.joined(separator: ", ")).") }
            a["range"] = .string(r)
        }
        if let by = take("by") {
            guard UsageGroup(rawValue: by) != nil else { throw usage("Unknown --by.", "Choose \(UsageGroup.allCases.map(\.rawValue).joined(separator: ", ")).") }
            a["by"] = .string(by)
        }
        if a["by"] == "hour", ["30d", "90d", "month"].contains(a["range"]?.string ?? "") { throw usage("That is too long to list by hour.", "Use --range 7d or shorter, or --by day.") }
        for k in ["account", "mac", "provider", "model", "app", "project", "chat", "window"] { a[k] = take(k).map(JSONValue.string) }
        if let p = a["provider"]?.string, Provider(rawValue: p) == nil { throw usage("Unknown provider.", "Choose claude, codex or antigravity.") }
        if a["window"] == "true" { throw usage("Missing option value.", "Choose week or 5h.") }
        if a["range"] == "reset" {
            guard let name = a["account"]?.string, name != "unknown" else { throw usage("A reset belongs to one account.", "Add --account NAME. MacAgentHelper show limits lists them.") }
        } else if a["window"] != nil { throw usage("--window goes with --range reset.", "MacAgentHelper usage --range reset --account NAME --window 5h") }
    }
    /// `usage year` is the twelve months up to today, `usage year 2026` that calendar year.
    mutating func usageYearArguments(_ a: inout Arguments, zone: TimeZone = .current) throws {
        a["zone"] = .string(zone.identifier)
        if let y = take("year") ?? pop() { guard let n = Int(y), (2000...9999).contains(n) else { throw usage("Unknown year.", "MacAgentHelper usage year 2026") }; a["year"] = .number(Double(n)) }
        if let w = take("weeks") { guard let n = Int(w), (1...53).contains(n), a["year"] == nil else { throw usage("Weeks go from 1 to 53, without a year.", "MacAgentHelper usage year --weeks 24") }; a["weeks"] = .number(Double(n)); a["first_weekday"] = .number(Double(Calendar.current.firstWeekday)) }
        for k in ["account", "mac", "provider", "model", "app", "project", "chat"] { a[k] = take(k).map(JSONValue.string) }
        if let p = a["provider"]?.string, Provider(rawValue: p) == nil { throw usage("Unknown provider.", "Choose claude, codex or antigravity.") }
    }
    /// `agentbar usage split`: one account, one limit, a range of at most 92 days.
    mutating func splitArguments(_ a: inout Arguments, _ now: Date, zone: TimeZone = .current) throws {
        a["zone"] = .string(zone.identifier)
        guard let account = take("account"), account != "true", !Text.safe(account).isEmpty else { throw usage(SplitHelp.needAccount, "MacAgentHelper usage split --account NAME") }
        a["account"] = .string(account)
        if let w = take("window") { guard w != "true", !Text.safe(w).isEmpty else { throw usage(SplitHelp.needWindow, "MacAgentHelper show usage --json") }; a["window"] = .string(w) }
        if let by = take("by") { guard ["hour", "day"].contains(by) else { throw usage(SplitHelp.badStep, "Use --by hour or --by day.") }; a["by"] = .string(by) }
        let since = take("since"), until = take("until"), range = take("range") ?? pop()
        if since != nil || until != nil {
            guard range == nil else { throw usage("Use --range or --since, not both.") }
            guard let since else { throw usage("--until needs --since.") }
            a["range"] = "custom"; a["from"] = .string(try day(since, zone, now, end: false))
            if let until { a["to"] = .string(try day(until, zone, now, end: true)) }
            if let from = a["from"]?.string, from >= a["to"]?.string ?? ISO8601DateFormatter().string(from: now) { throw usage("The start is not before the end.", "Use --since with an earlier date than --until.") }
        } else {
            let names = UsageRange.allCases.filter { $0 != .custom && $0 != .reset }.map(\.rawValue), r = range ?? UsageRange.days7.rawValue
            guard names.contains(r) else { throw usage("Unknown range.", "Choose \(names.joined(separator: ", ")).") }
            a["range"] = .string(r)
        }
    }
    /// A plain date is that whole day where the viewer is.
    private func day(_ s: String, _ zone: TimeZone, _ now: Date, end: Bool) throws -> String {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard s.count == 10, p.count == 3 else { return try isoTime(s, now: now) }
        var c = Calendar(identifier: .gregorian); c.timeZone = zone
        let parts = DateComponents(year: p[0], month: p[1], day: p[2])
        guard parts.isValidDate(in: c), let d = c.date(from: parts), let t = end ? c.date(byAdding: .day, value: 1, to: d) : d else { throw usage("Invalid date.", "Use a date such as 2026-12-01.") }
        return ISO8601DateFormatter().string(from: t)
    }
}
