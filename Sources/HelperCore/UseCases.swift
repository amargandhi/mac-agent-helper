import Foundation

private extension UseCase {
    mutating func put(_ name: String, _ value: JSONValue?) {
        if let value, value != .null { values[name] = value } else { unknown.append(name) }
    }
}

public enum UseCases {
    private static func finite(_ n: Double?) -> Double? { n.flatMap { $0.isFinite ? $0 : nil } }
    private static func number(_ n: Double?) -> JSONValue? { finite(n).map(JSONValue.number) }
    private static func pct(_ n: Double?) -> JSONValue? { finite(n).map { .number((min(100, max(0, $0)) * 10).rounded() / 10) } }
    private static func date(_ d: Date?) -> Date? { d.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil } }
    private static func stamp(_ d: Date?) -> JSONValue? { date(d).map { Wire.value($0) } }
    private static func length(_ w: LimitWindow) -> Double? { finite(w.durationSeconds).flatMap { $0 > 0 ? $0 : nil } }
    private static func size(_ w: LimitWindow, _ facts: [PaceFacts]) -> Double? {
        finite(facts.first { $0.windowID == w.id }?.size).flatMap { $0 > 0 ? $0 : nil }
    }
    private static func exhausted(_ windows: [LimitWindow], _ paces: [LimitPace]) -> Bool {
        windows.contains { w in
            finite(w.usedPercent).map { $0 >= 100 } == true || paces.contains { $0.windowID == w.id && ($0.code == .usedUp || $0.left == 0 || $0.usedNow == 100) }
        }
    }
    private static func paid(_ on: Bool?, now: Date, used: Bool, fast: Bool = false) -> UseCase {
        var c = UseCase(.paidUse, at: now, sure: .official, money: on.map { $0 ? .charged : .none } ?? .unknown)
        c.values = ["state": on.map { $0 ? "on" : "off" } ?? "unknown", "begins": used ? "now" : "atLimit", "what": fast ? "fastMode" : "overLimit"]
        c.unknown = ["balance"]; return c
    }

    private static func weekLeft(_ shared: [LimitWindow], _ paces: [LimitPace]) -> Double {
        paces.filter { p in shared.contains { $0.id == p.windowID && (length($0) ?? 0) >= 6 * 86400 } }.map { finite($0.leftAtReset) ?? 0 }.min() ?? 0
    }
    private static func mayLose(_ p: LimitPace, _ shared: [LimitWindow], _ paces: [LimitPace]) -> Bool {
        guard shared.contains(where: { $0.id == p.windowID }) else { return false }
        let long = shared.filter { (length($0) ?? 0) >= 6 * 86400 }.map(\.id)
        return long.contains(p.windowID) || long.allSatisfy { id in finite(paces.first { $0.windowID == id }?.leftAtReset).map { $0 >= 10 } == true }
    }

    public static func work(_ f: UseCaseFacts, now: Date) -> [UseCase] {
        guard date(now) != nil else { return [] }
        let a = f.account, windows = a.limits.value ?? [], ordinary = windows.filter(\.isShared)
        let ids = Set(ordinary.map(\.id)), used = exhausted(ordinary, f.paces)
        let first = f.paces.filter { ids.contains($0.windowID) }.compactMap { p in
            date(p.allUsedAt).map { (p, $0) }
        }.min { $0.1 < $1.1 }
        var result: [UseCase] = []
        let charge = paid(a.paidAfterLimit, now: now, used: used)
        if used || first != nil || a.paidAfterLimit == true { result.append(charge) }
        if let (p, at) = first {
            let reset = date(p.resetsAt) ?? date(ordinary.first { $0.id == p.windowID }?.resetsAt)
            func bound(_ rate: Double?) -> JSONValue? {
                guard let reset, let left = finite(p.left), let rate = finite(rate), rate > 0,
                      p.turnsAt.map({ $0 < at }) != true else { return nil }
                let end = now.addingTimeInterval(left / rate * 3600)
                guard end <= reset, p.turnsAt.map({ $0 < end }) != true else { return nil }
                return stamp(end)
            }
            var c = UseCase(.stopsFirst, at: now, sure: .estimate, money: charge.money)
            c.windowID = p.windowID; c.put("stops", stamp(at)); c.put("stops_low", bound(p.paceHigh)); c.put("stops_high", bound(p.paceLow))
            c.put("resets", stamp(reset)); c.put("stopped_s", number(reset?.timeIntervalSince(at))); result.append(c)
        }

        let rate = f.facts.lazy.compactMap { $0.speed?.rate }.first
        let included = finite(rate?.included), spent = exhausted(windows, f.paces)
        var options: [JSONValue] = [.object(["kind": "moreWork", "money": "none"])]
        if a.provider == .codex, !spent, let code = f.speed?.code, [SpeedAdvice.Code.fits, .fitsPart, .sameRate].contains(code), let included, included > 0 {
            options.append(.object(["kind": "codexFast", "factor": .number(included), "money": "none"]))
        }
        func reset(_ id: String) -> Date? {
            date(f.paces.first { $0.windowID == id }?.resetsAt) ?? date(windows.first { $0.id == id }?.resetsAt)
        }
        // A limit for one model is a part of the week, not something extra: unused, nothing of it is lost. And what is left of 5 hours is only lost
        // when the week has room for it as well.
        let losses = f.paces.filter { finite($0.leftAtReset).map { $0 >= 10 } == true && mayLose($0, ordinary, f.paces) }
        for p in losses.sorted(by: { (reset($0.windowID) ?? .distantFuture) < (reset($1.windowID) ?? .distantFuture) }) {
            let end = reset(p.windowID)
            if let cap = p.cappedBy, let later = reset(cap), let end, later > end { continue }
            var c = UseCase(.willExpire, at: now, sure: .estimate, money: .none)
            c.windowID = p.windowID; c.values = ["window": .string(p.windowID), "options": .array(options)]
            c.put("resets", stamp(end)); c.put("left_pct", pct(p.left)); c.put("lost_pct", pct(p.leftAtReset))
            c.put("lost_low", pct(p.leftLow)); c.put("lost_high", pct(p.leftHigh))
            c.put("needed_pct_h", number(p.needed.map { ($0 * 10).rounded() / 10 })); c.put("times", number(p.times)); result.append(c)
        }
        if let offer = f.offer, let end = date(offer.until), end > now {
            var c = UseCase(.offerEnds, at: now, sure: .official, money: .none)
            c.source = offer.source; c.until = end
            // AccountUsage has no creation date to establish eligibility.
            c.values = ["applies": "unknown"]
            c.put("ends", stamp(end)); c.put("factor_now", number(offer.included)); c.put("factor_after", number(f.offerAfter))
            c.put("may_end_early", offer.mayEndEarly.map(JSONValue.bool))
            c.put("windows", a.limits.value.map { ws in .array(ws.compactMap { w in date(w.resetsAt).map { $0 > end } == true ? .string(w.id) : nil }) })
            result.append(c)
        }
        if let speed = f.speed {
            if a.provider == .codex {
                let learned = speed.gain?.isLearned == true
                let money: UseCase.Money = included == 0 ? .credits : (included.map { $0 > 0 } == true && !spent ? .none : .unknown)
                var c = UseCase(.codexSpeed, at: now, sure: learned ? .measured : .official, money: money)
                c.until = date(speed.until); c.values = ["speed": "fast"]
                if Wire.value(speed) != .null { c.speed = speed } else { c.unknown.append("speed_advice") }
                c.put("model", rate?.model.map(JSONValue.string)); c.put("plan_factor", number(included))
                c.put("credit_factor", number(rate?.credits)); c.put("speed_factor", number(rate?.gain))
                func measured(_ gain: Double?) -> JSONValue? {
                    guard learned, let gain, let included else { return nil }
                    return number(gain * included)
                }
                c.put("hour_factor", measured(speed.gain?.middle)); c.put("hour_low", measured(speed.gain?.low))
                c.put("hour_high", measured(speed.gain?.high)); c.put("until", stamp(c.until)); result.append(c)
            } else if a.provider == .claude, let share = finite(speed.fastShare), share > 0 {
                result.append(paid(true, now: now, used: true, fast: true))
            }
        }
        let week = ordinary.compactMap { w in length(w).map { (w, $0) } }.max { $0.1 < $1.1 }?.0
        if a.provider == .codex, let count = f.resetsAvailable?.available, count > 0 {
            let expires = f.resets.filter { $0.state == "available" }.compactMap { date($0.expiresAt) }.filter { $0 > now }.min()
            // The count is official. The gain is arithmetic, in signed percentage points.
            var c = UseCase(.savedReset, at: now, sure: .official, money: .none)
            c.values = ["count": .number(Double(count)), "moves_week": true]; c.put("expires", stamp(expires))
            c.put("new_week_ends", stamp(week.flatMap(length).map { now.addingTimeInterval($0) }))
            if let week, let used = finite(week.usedPercent), date(week.resetsAt) != nil, let passed = week.elapsedPercent(at: now) {
                c.put("gain_pct", number(((used - passed) * 10).rounded() / 10))
                if used > 20 || used <= 0 || expires != nil {
                    let can = used > 20 || (used > 0 && expires.map { $0.timeIntervalSince(now) <= 48 * 3600 } == true)
                    c.values["can_use"] = .bool(can)
                    if !can { c.values["why_not"] = "notNeeded" }
                } else { c.unknown.append("can_use") }
            } else { c.unknown += ["gain_pct", "can_use"] }
            result.append(c)
        }
        if let cold = f.cold, cold.cold > 0 {
            var c = UseCase(.coldChats, at: now, sure: .measured, money: .none)
            c.values = ["cold": .number(Double(cold.cold)), "warm": .number(Double(cold.warm)), "tokens": .number(Double(cold.tokens))]
            c.put("cold_at", cold.coldAt.allSatisfy { date($0) != nil } ? Wire.value(cold.coldAt) : nil)
            let unit = week.flatMap { size($0, f.facts) }
            c.put("week_pct", pct(unit.flatMap { unit in cold.work.map { $0 / unit } })); result.append(c)
        }
        if let c = ceiling(ordinary, facts: f.facts, now: now) { result.append(c) }
        return result
    }

    private static func ceiling(_ windows: [LimitWindow], facts: [PaceFacts], now: Date) -> UseCase? {
        struct Meter { let seconds: Double, reset: Date, used: Double, size: Double }
        let known = windows.compactMap { w -> Meter? in
            guard let seconds = length(w), let reset = date(w.resetsAt), let used = finite(w.usedPercent), let unit = size(w, facts) else { return nil }
            return Meter(seconds: seconds, reset: reset, used: used, size: unit)
        }
        guard let short = known.min(by: { $0.seconds < $1.seconds }), short.seconds <= 6 * 3600,
              let week = known.max(by: { $0.seconds < $1.seconds }), week.seconds >= 6 * 86400 else { return nil }
        let per = short.size / week.size * 100, count = max(0, ceil(week.reset.timeIntervalSince(short.reset) / short.seconds))
        let most = per * (min(1, max(0, 1 - short.used / 100)) + count), left = 100 - week.used
        guard most.isFinite, most < left + 5 else { return nil }
        var c = UseCase(.weekCeiling, at: now, sure: .estimate, money: .none)
        c.values = ["learned_from": "own", "windows_left": .number(count)]
        c.put("pct_per_window", pct(per)); c.put("most_pct", pct(most)); c.put("left_pct", pct(left)); return c
    }

    private struct Row {
        let id: String, left: Double?, reset: Date?, lost: Double?, money: UseCase.Money
        static func before(_ a: Row, _ b: Row) -> Bool {
            if a.lost != b.lost { return (a.lost ?? -.infinity) > (b.lost ?? -.infinity) }
            return (a.reset ?? .distantFuture) < (b.reset ?? .distantFuture)
        }
    }

    public static func fleet(_ all: [(AccountUsage, [LimitPace])], macs: [MacSnapshot], now: Date) -> [UseCase] {
        guard date(now) != nil else { return [] }
        var result: [UseCase] = []
        for provider in Provider.allCases {
            var rows: [Row] = []
            for (a, paces) in all where a.provider == provider && a.limits.state == .live {
                let windows = (a.limits.value ?? []).filter(\.isShared)
                let money: UseCase.Money = a.paidAfterLimit == false || !exhausted(windows, paces) ? .none : .unknown
                let choices = paces.filter { p in windows.contains { $0.id == p.windowID } }.map { p in
                    let w = windows.first { $0.id == p.windowID }
                    return Row(id: a.id, left: finite(p.left) ?? finite(w?.usedPercent).map { 100 - $0 },
                               reset: date(p.resetsAt) ?? date(w?.resetsAt), lost: finite(p.leftAtReset).map { mayLose(p, windows, paces) ? $0 : min($0, weekLeft(windows, paces)) }, money: money)
                }
                let only = windows.count == 1 ? windows.first : nil
                rows.append(choices.min(by: Row.before) ?? Row(id: a.id, left: finite(only?.usedPercent).map { 100 - $0 },
                                                              reset: date(only?.resetsAt), lost: nil, money: money))
            }
            guard rows.count >= 2, rows.contains(where: { $0.lost.map { $0 >= 10 } == true }) else { continue }
            let unsure = rows.contains { $0.lost == nil || $0.money == .unknown }
            var c = UseCase(.accountOrder, at: now, sure: .estimate, money: rows.contains { $0.money == .unknown } ? .unknown : .none)
            var accounts: [JSONValue] = []
            for row in rows.sorted(by: Row.before) {
                var fields: [String: JSONValue] = ["id": .string(row.id), "money": .string(row.money.rawValue)]
                fields["left_pct"] = pct(row.left); fields["resets"] = stamp(row.reset); fields["lost_pct"] = pct(row.lost)
                for key in ["left_pct", "resets", "lost_pct"] where fields[key] == nil && !c.unknown.contains(key) { c.unknown.append(key) }
                accounts.append(.object(fields))
            }
            c.values = ["accounts": .array(accounts), "unsure": .bool(unsure)]; result.append(c)
        }
        var list: [JSONValue] = []
        for mac in macs {
            let why: String
            if mac.state == .lastKnown { why = "noReply" }
            else {
                guard mac.state == .live, case let room = mac.readiness, room.answer == .no else { return result }
                switch room.reasons.first?.what {
                case "memory", "swap", "processor", "simulator", "limits": why = "full"
                case "disk", "disk_space": why = "disk"
                case "heat": why = "hot"
                case "battery", "power": why = "battery"
                case "offline": why = "asleep"
                default: why = "unknown"
                }
            }
            list.append(.object(["id": .string(mac.id), "why": .string(why)]))
        }
        if !list.isEmpty {
            var c = UseCase(.noRoom, at: now, sure: .measured, money: .none)
            c.values["macs"] = .array(list); result.append(c)
        }
        return result
    }
}
