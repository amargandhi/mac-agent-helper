import Foundation
import HelperCore

/// Only recognised products, plan names and numeric data leave this parser.
/// In particular, T3's account keys, addresses and server messages stay local.
enum AllowanceParser {
    typealias Object = [String: Any]

    private static func object(_ data: Data) -> Object? {
        guard data.count < 1 << 20 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? Object
    }

    private static func plan(_ value: Any?) -> String? {
        guard let name = value as? String else { return nil }
        let known = ["Free", "Basic", "Individual", "Super", "SuperGrok", "SuperGrok Heavy", "Heavy",
                     "Pro", "Pro+", "Ultra", "Plus", "Max", "Team", "Teams", "Business", "Enterprise",
                     "Muse Code Max Usage", "Muse Code Pro", "Go", "OpenCode Go", "Zen", "Student"]
        return known.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func millis(_ value: Any?) -> Date? {
        ClaudeLimits.number(value).flatMap { ClaudeLimits.moment($0 / 1000) }
    }

    private static func window(_ obj: Object, _ kind: String, reset: Date?, seconds: Double? = nil) -> LimitWindow? {
        guard let used = ClaudeLimits.number(obj["usedPercent"]), (0...100).contains(used) else { return nil }
        if let raw = obj["resetsAtMs"] ?? obj["resetsAt"], !(raw is NSNull), reset == nil { return nil }
        var duration = seconds
        if let raw = obj["windowDurationMins"], !(raw is NSNull) {
            guard let minutes = ClaudeLimits.number(raw), (1...525600).contains(minutes) else { return nil }
            duration = minutes * 60
        }
        return LimitWindow(id: kind, title: kind.capitalized, usedPercent: used, resetsAt: reset, durationSeconds: duration)
    }

    static func grok(_ data: Data, now: Date) -> ProviderAllowance? {
        guard let obj = object(data), obj["status"] as? String == "ok", obj["partialFailure"] is NSNull else { return nil }
        let weekly = obj["period"] as? String == "weekly"
        guard let w = window(obj, weekly ? "weekly" : "plan", reset: ClaudeLimits.date(obj["resetsAt"]),
                             seconds: weekly ? 604800 : nil) else { return nil }
        return .init(product: "grok", source: "cli", plan: plan(obj["plan"]), checkedAt: now, windows: [w])
    }

    static func muse(_ data: Data, now: Date) -> ProviderAllowance? {
        guard let obj = object(data), ClaudeLimits.number(obj["schemaVersion"]) == 1,
              obj["reason"] == nil || obj["reason"] is NSNull,
              let a = obj["allowance"] as? Object else { return nil }
        let checked = millis(a["asOfMs"])
        if let raw = a["asOfMs"], !(raw is NSNull), checked == nil { return nil }
        let windows = ["window", "weekly"].compactMap { key -> LimitWindow? in
            guard let w = a[key] as? Object else { return nil }
            return window(w, key == "weekly" ? "weekly" : "session", reset: millis(w["resetsAtMs"]),
                          seconds: key == "weekly" ? 604800 : nil)
        }
        guard !windows.isEmpty else { return nil }
        return .init(product: "muse", source: "cli", plan: plan(a["tier"]), checkedAt: min(checked ?? now, now), windows: windows)
    }

    private static func t3Window(_ w: Object) -> LimitWindow? {
        let kind: String
        switch w["id"] as? String {
        case "totalPercentUsed": kind = "overall"
        case "autoPercentUsed": kind = "auto"
        case "apiPercentUsed": kind = "api"
        case "chat": kind = "chat"
        case "premium_interactions": kind = "premium"
        default:
            guard let period = w["kind"] as? String, ["session", "weekly", "monthly"].contains(period) else { return nil }
            kind = period
        }
        return window(w, kind, reset: ClaudeLimits.date(w["resetsAt"]))
    }

    static func t3(_ data: Data, now: Date) -> [ProviderAllowance] {
        guard let obj = object(data), obj["cached"] as? Bool == true else { return [] }
        var rows: [ProviderAllowance] = [], seen = Set<String>()
        func append(_ a: Object, limits: Object, time: Any?) {
            let product: String
            switch a["driver"] as? String {
            case "cursor", "grok": product = "grok"
            case "muse": product = "muse"
            case "opencode": product = "opencode"
            case "githubCopilot", "copilot": product = "copilot"
            default: return
            }
            guard let checked = ClaudeLimits.date(time), checked <= now.addingTimeInterval(60),
                  let items = limits["windows"] as? [Object] else { return }
            var kinds = Set<String>()
            let windows = items.compactMap(t3Window).filter { kinds.insert($0.id).inserted }
            let slot = rows.filter { $0.product == product }.count + 1
            guard !windows.isEmpty, slot <= 8 else { return }
            if let id = a["id"] as? String, !seen.insert(product + "/" + id).inserted { return }
            rows.append(.init(product: product, slot: slot, source: "t3", plan: plan(a["plan"]),
                              checkedAt: min(now, checked), windows: windows))
        }
        for a in obj["accounts"] as? [Object] ?? [] {
            if let limits = a["limits"] as? Object { append(a, limits: limits, time: limits["checkedAt"]) }
        }
        for source in obj["quotaSources"] as? [Object] ?? [] {
            for a in source["accounts"] as? [Object] ?? [] { append(a, limits: a, time: source["checkedAt"]) }
        }
        return rows
    }
}
