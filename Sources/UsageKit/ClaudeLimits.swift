import Foundation
import HelperCore

/// Turns Claude Code's `rate_limits` object into windows. Seen on 2.1.358, both from `get_usage` and from `/usage`.
enum ClaudeLimits {
    static func windows(_ limits: [String: Any]) -> [LimitWindow] {
        var out: [LimitWindow] = []
        for item in limits["limits"] as? [[String: Any]] ?? [] {
            guard let kind = item["kind"] as? String else { continue }
            let weekly = (item["group"] as? String) == "weekly" || kind.hasPrefix("weekly")
            var id = weekly ? "week" : "5h", title = weekly ? "Week" : "5 hours"
            if kind != "session" && kind != "weekly_all" {
                let (model, surface) = scope(item)
                // One model can have a limit of its own in each place it is used.
                let name = model.map { m in surface.map { "\(m) on \($0)" } ?? m } ?? surface ?? (item["scope_key"] as? String).map { Text.safe($0, max: 40) } ?? Text.safe(kind.replacingOccurrences(of: "_", with: " "), max: 40)
                id = weekly ? "week-" + Text.slug(name) : Text.slug(name)
                title = weekly ? "Week, \(name)" : name
            }
            let known = weekly || kind == "session"
            var used = percent(item["percent_precise"]) ?? percent(item["percent"]), reset = date(item["resets_at"])
            // A placeholder in the list must not hide a figure in the same reply. Only the two
            // shared windows have exact equivalents, and two different periods cannot be combined.
            if used == nil, kind == (weekly ? "weekly_all" : "session"), item["scope"] == nil || item["scope"] is NSNull,
               let other = limits[kind == "session" ? "five_hour" : "seven_day"] as? [String: Any],
               let value = percent(other["utilization_precise"]) ?? percent(other["utilization"]) {
                let otherReset = date(other["resets_at"])
                if reset == nil || reset == otherReset { used = value; reset = otherReset }
            }
            append(.init(id: id, title: title, usedPercent: used, resetsAt: reset, durationSeconds: known ? (weekly ? 604_800 : 18_000) : nil), to: &out)
        }
        // Older shape: one named object per window. Both shapes can come together, each with something the other lacks.
        for (key, id, title, seconds) in [("five_hour", "5h", "5 hours", 18_000.0), ("seven_day", "week", "Week", 604_800), ("seven_day_opus", "week-opus", "Week, Opus", 604_800), ("seven_day_sonnet", "week-sonnet", "Week, Sonnet", 604_800)] {
            guard let w = limits[key] as? [String: Any], !out.contains(where: { $0.id == id || (id.hasPrefix("week-") && $0.id.hasPrefix(id)) }) else { continue }
            if !(limits["limits"] as? [Any] ?? []).isEmpty, id.hasPrefix("week-"), percent(w["utilization_precise"]) ?? percent(w["utilization"]) == nil { continue }
            append(.init(id: id, title: title, usedPercent: percent(w["utilization_precise"]) ?? percent(w["utilization"]), resetsAt: date(w["resets_at"]), durationSeconds: seconds), to: &out)
        }
        // Some versions give the limits of single models only in a list of their own.
        for m in limits["model_scoped"] as? [[String: Any]] ?? [] {
            guard let name = (m["display_name"] as? String).map({ Text.safe($0, max: 40) }), !name.isEmpty, let used = percent(m["utilization"]) else { continue }
            let id = "week-" + Text.slug(name)
            if !out.contains(where: { $0.id == id && $0.usedPercent != nil || $0.id.hasPrefix(id + "-") }) { out.removeAll { $0.id == id }; append(.init(id: id, title: "Week, \(name)", usedPercent: used, resetsAt: date(m["resets_at"]), durationSeconds: 604_800), to: &out) }
        }
        return out
    }
    /// Some company accounts have a budget in money and neither of the two limits: both are there and empty.
    static func hasOnlyBudget(_ limits: [String: Any]) -> Bool {
        let budget = (limits["spend"] as? [String: Any])?["enabled"] as? Bool == true || (limits["extra_usage"] as? [String: Any])?["is_enabled"] as? Bool == true
        return budget && limits["five_hour"] is NSNull && limits["seven_day"] is NSNull && (limits["limits"] as? [Any] ?? []).isEmpty
    }

    private static func append(_ w: LimitWindow, to list: inout [LimitWindow]) {
        if !list.contains(where: { $0.id == w.id }) { list.append(w) }
    }
    private static func scope(_ item: [String: Any]) -> (model: String?, surface: String?) {
        let scope = item["scope"] as? [String: Any]
        func word(_ s: String?) -> String? { s.map { Text.safe($0, max: 40) }.flatMap { $0.isEmpty ? nil : $0 } }
        return (word((scope?["model"] as? [String: Any])?["display_name"] as? String), word((scope?["surface"] as? [String: Any])?["display_name"] as? String ?? scope?["surface"] as? String))
    }
    /// Seconds since 1970. A time in thousandths, or one from another century, is no reset.
    static func moment(_ seconds: Double) -> Date? { (1_500_000_000..<4_100_000_000).contains(seconds) ? Date(timeIntervalSince1970: seconds) : nil }
    /// A little over 100 is a limit gone past, so it is full. Far over is not a percentage.
    static func percent(_ v: Any?) -> Double? { number(v).flatMap { (0...1000).contains($0) ? min(100, $0) : nil } }
    /// true and false also arrive as numbers. They are not figures: false is not 0 %.
    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }
    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}
