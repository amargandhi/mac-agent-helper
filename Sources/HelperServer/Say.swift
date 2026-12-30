import Foundation
import HelperCore
import Synchronization

/// Short plain English for agents. Outside text is always quoted.
enum Say {
    static let stillReading = "This Mac is still reading its chats, so there may be more. Ask again later."
    /// Said where nothing was found: what an agent says between its calls is not looked through, as the index would grow by more than half.
    static let searched = "In chats, search covers prompts and final answers, not tool results or what agents say between tool calls."
    /// Why past work may hold more than was found.
    static func gaps(_ g: [PastGap]) -> [String] { g.map { $0.kind == .reading ? stillReading : $0.words + " There may be more in \($0.count == 1 ? "it" : "them")." } }
    static func fmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "en_GB"); d.dateFormat = f; return d }
    /// Making one takes far longer than using it. They are only ever read, and a new time zone gets new ones.
    private static func kept(_ f: String) -> DateFormatter {
        let zone = TimeZone.current; return formats.withLock { k in if k.zone != zone { k = (zone, [:]) }; if let d = k.all[f] { return d }; let d = fmt(f); d.timeZone = zone; k.all[f] = d; return d }
    }
    private static let formats = Mutex<(zone: TimeZone?, all: [String: DateFormatter])>((nil, [:]))
    static func clock(_ d: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(d, inSameDayAs: now) { return kept("HH:mm").string(from: d) }
        // Readings brought in from other programs can be a year old: a day alone would then name the wrong one.
        if abs(d.timeIntervalSince(now)) > 300 * 86400 { return kept("d MMM yyyy HH:mm").string(from: d) }
        return abs(d.timeIntervalSince(now)) < 6 * 86400 ? kept("EEE HH:mm").string(from: d) : kept("d MMM HH:mm").string(from: d)
    }
    static func quote(_ s: String, max: Int = 80) -> String { "\"" + Text.safe(s, max: max).replacingOccurrences(of: "\"", with: "'") + "\"" }
    static func tool(_ t: String) -> String { Provider(rawValue: t)?.title ?? (t == "owner" ? "The owner" : t == "unknown" ? "Something unidentified" : name(t)) }
    /// "Codex CLI in T3 Code, project "x"". The Codex app is its own host, so it is not named twice.
    static func agent(_ a: AgentRun) -> String { (a.product.map { name($0) } ?? tool(a.tool)) + inHost(a) }
    static func inHost(_ a: AgentRun) -> String { (a.host == "unknown" || a.product == "Codex app" ? "" : " in \(name(a.host))") + (a.project.map { ", project \(quote($0, max: 40))" } ?? "") }
    /// Who did something, as a fact. The owner has no name of their own here: the app says it in its language.
    static func doer(_ t: String) -> Said.Value { .text(t == "owner" ? "owner" : tool(t)) }
    static func said(_ what: String, _ a: AgentRun) -> Said {
        let name = Said.Value.text(a.product.map { self.name($0) } ?? tool(a.tool)); return a.project.map { Said("event.agent.\(what)", name, .text(Text.safe($0, max: 40))) } ?? Said("event.agent.\(what)Alone", name)
    }
    static func drive(_ d: DriveInfo) -> String { "Drive " + quote(d.label ?? d.name, max: 40) }
    static func pct(_ p: Double?) -> String { p.map { "\($0 < 100 ? min(99, Int($0.rounded())) : Int($0.rounded()))% used" } ?? "unknown" }      // nearly full is not full
    /// Cut at a word, and shown to be cut.
    static func short(_ s: String, _ max: Int) -> String {
        let t = Text.safe(s, max: 2000); guard t.count > max else { return t }
        let cut = t.prefix(max - 1); return (cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut) + "…"
    }
    static func n(_ c: Int, _ one: String) -> String { "\(c) \(one)\(c == 1 ? "" : "s")" }

    static func limits(_ a: AccountUsage, now: Date = Date()) -> String {
        guard let w = a.limits.value, !w.isEmpty, a.limits.state != .unknown else { return "limits unknown. " + short(a.limits.why ?? "No reading yet.", 200) }
        let parts = w.map { l in l.resetPassed(at: now) ? "\(name(l.title, max: 40)) unknown since its reset at \(clock(l.resetsAt!, now: now))" : "\(name(l.title, max: 40)) \(pct(l.usedPercent))" + (l.readAt.map { ", read \(age($0, now))" } ?? "") + (l.resetsAt.map { ", resets \(clock($0, now: now))" } ?? "") }
        return parts.joined(separator: "; ") + (a.limits.state == .live ? read(a.limits.at, now) : ", last known \(age(a.limits.at, now))") + "." + (w.contains { ($0.usedPercent ?? 0) >= 80 && !$0.resetPassed(at: now) } ? paid(a) : "") + (a.ordinaryUsageAllowed == false ? permission(a) : "")
    }
    /// When a figure was read, once that is more than a minute and a half ago. A provider is asked every few minutes at most, so its figure can be behind.
    static func read(_ at: Date?, _ now: Date = Date()) -> String { at.map { now.timeIntervalSince($0) <= 90 } == true ? "" : ", read \(age(at, now))" }
    /// What Codex says about going on, when that is not a plain yes.
    static func permission(_ a: AccountUsage) -> String {
        guard !a.mayWork, a.limits.value?.isEmpty == false else { return "" }
        return a.ordinaryUsageAllowed == false ? " Codex says ordinary usage is unavailable. Check your plan in Codex." : " Codex has not confirmed whether you can continue."
    }
    /// An agent should know this before it starts spending the owner's money.
    static func paid(_ a: AccountUsage) -> String { a.paidAfterLimit == true ? " Past the limit it spends paid credits." : "" }
    static func age(_ d: Date?, _ now: Date = Date()) -> String { guard let d, d.timeIntervalSince1970 > 0 else { return "never" }; return Text.age(max(0, now.timeIntervalSince(d))) }

    /// A Mac that never replied has no time of its own. On its way through a file that becomes 1970, which is not a time either.
    static func isHeard(_ m: MacSnapshot) -> Bool { m.takenAt.timeIntervalSince1970 > 0 }

    static func free(_ d: DriveInfo) -> String { d.knownFree.map { Text.bytes($0) + " free" } ?? "free space unknown" }
    static func hostLine(_ m: MacSnapshot) -> String {
        guard let h = m.host else { return "Load unknown." }
        let i = m.drives.startupDisk
        let load = h.readings?.room == nil || m.state != .live ? nil : "Room for another agent: \(words(verdict(m)))."
        let by = m.overloadedBy.map { " Overloaded, mostly by \(name($0, max: 60, words: 3))." } ?? ""
        return (load ?? "CPU \(h.busyWord), memory \(h.memoryPressure == "normal" ? "ok" : name(h.memoryPressure, max: 12)).") + by + (h.onBattery ? " On battery\(h.batteryPercent.map { ", \($0)%" } ?? "")." : "") + (i.map { " Startup disk \(free($0)), minimum \(Text.bytes($0.keepFreeBytes))." } ?? " Startup disk unknown.")
    }
    /// "40 s", "3 min": a short age in full, where "just now" would hide it.
    static func howOld(_ at: Date) -> String { let s = max(0, Date().timeIntervalSince(at)); return s < 90 ? "\(Int(s)) s" : s < 5400 ? "\(Int((s / 60).rounded())) min" : s < 172_800 ? "\(Int(s / 3600)) h" : "\(Int(s / 86400)) days" }
    static func macLine(_ m: MacSnapshot, isMe: Bool = false) -> String {
        let t = Text.safe(m.title, max: 30)
        switch m.state {
        case .unknown: return "\(t) unknown: \(Text.safe(m.why ?? "no reply yet.", max: 80))"
        case .lastKnown: return "\(t) no reply. Last known \(age(m.takenAt))" + (m.host.map { ": \($0.busyWord)\(m.overloadedBy.map { ", mostly by " + name($0, max: 60, words: 3) } ?? "")." } ?? ".")
        case .live:
            let busy = m.agents.filter(\.isWorking).count, i = m.drives.startupDisk
            let load = m.host?.readings?.room == nil ? m.host?.busyWord ?? "load unknown" : "room for another agent: \(words(verdict(m)))" + (m.overloadedBy.map { ", overloaded mostly by " + name($0, max: 60, words: 3) } ?? "")
            // Another Mac's readings are only as new as its last answer, so their age is always there.
            return "\(t) live\(isMe ? "" : ", read \(howOld(m.takenAt)) ago")\(way(m)), \(load), \(n(busy, "agent")) working" + (i.map { ", \(free($0)), minimum \(Text.bytes($0.keepFreeBytes))" } ?? ", disk unknown") + here(m) + "."
        }
    }
    static func awake(_ m: MacSnapshot) -> String {
        guard let a = m.awake else { return "Awake: unknown." }
        // What is really so, from the same moment as the figures beside it, or with its own time.
        if let r = a.report { let old = m.takenAt.timeIntervalSince(r.at) > 120; return awake(r) + (old ? " As of \(clock(r.at))." : "") }
        if a.mode == .off { return "Awake: turned off by the owner. This Mac may sleep\(a.holds.isEmpty ? "" : " despite \(n(a.holds.count, "hold"))")." }
        if let h = a.holds.max(by: { $0.until < $1.until }) { return "Awake: \(n(a.holds.count, "hold")), last ends \(clock(h.until))." + (a.awake ? "" : " This Mac may still sleep.") }
        if a.awake { return "Awake: " + (a.mode == .on ? "always on." : a.mode == .timed ? "on until \(a.modeUntil.map { clock($0) } ?? "the set time")." : a.otherHolders.isEmpty ? "kept awake while agents work." : "another app is keeping it awake.") }
        return "Awake: no hold. This Mac may sleep when idle."
    }

    /// Cuts whole rows, never part of one, and says how many.
    static func fit(_ lines: [String], tokens: Int, more: String) -> String {
        let room = tokens * 38 / 10; var used = 0, out: [String] = []
        for (i, l) in lines.enumerated() {
            let left = lines.count - i
            if used + l.count + 1 > room - (left > 1 ? 60 : 0), !out.isEmpty { out.append("+\(left) more row\(left == 1 ? "" : "s"). \(more)"); break }
            out.append(l); used += l.count + 1
        }
        return out.joined(separator: "\n")
    }

    // MARK: Facts
    static func secs(_ d: Date?) -> Int? { d.flatMap { $0.timeIntervalSince1970 > 0 ? Int(max(0, Date().timeIntervalSince($0))) : nil } }
    static func fact(_ m: MacSnapshot, me: String) -> Fact {
        var v: [String: JSONValue] = ["title": .string(Text.safe(m.title, max: 40))]
        if let h = m.host { v["load"] = .string(h.busyWord); v["cpu_pct"] = h.knownCPU.map { .number($0.rounded()) } ?? .null; v["memory"] = .string(h.memoryPressure); if let by = m.overloadedBy { v["overloaded_by"] = .string(by) } }
        if m.host?.readings?.room != nil { v["room"] = .string(verdict(m).answer.rawValue) }
        if m.state != .unknown, m.still?.contains(where: { $0.part == "agents" }) != true { v["agents_working"] = .number(Double(m.agents.filter(\.isWorking).count)) }
        if let d = m.drives.startupDisk { v["free_gb"] = gb(d.knownFree); v["floor_gb"] = gb(d.keepFreeBytes) }
        if let w = m.way { v["way"] = .string(w.kind.rawValue) }; if let t = m.tailnet { v["tailscale"] = .string(t.state.rawValue) }; if let h = m.here, h.holds() { v["here_until"] = Wire.value(h.until); v["here_by"] = .string(h.by) }
        if let s = m.still, !s.isEmpty { v["stands_still"] = .array(s.map { .object(["part": .string($0.part), "up_to": Wire.value($0.upTo), "off": .bool($0.off == true)]) }) }
        return Fact(what: "mac", id: m.id, state: m.state, health: m.state != .live || m.host == nil ? .unknown : [.yes: .ok, .unknown: .unknown][verdict(m).answer] ?? .warning, ageSeconds: secs(m.takenAt), src: m.id == me ? "macos" : "peer", why: m.why, values: v)
    }
    static func gb(_ b: Int64?) -> JSONValue { b.map { .number((Double($0) / 1e8).rounded() / 10) } ?? .null }
    /// An ordinary limit is missing from the last answer, or empty in it. What is left can warn, but it cannot give the all-clear.
    static func isDated(_ a: AccountUsage) -> Bool { a.limits.value?.contains { $0.extra != true && ($0.usedPercent == nil || !$0.isCurrent()) } == true }
    static func fact(_ a: AccountUsage) -> Fact {
        let w = a.limits.value ?? [], worst = a.mayWork ? w.filter { $0.isCurrent() && $0.extra != true }.compactMap(\.usedPercent).max() : nil, whole = !isDated(a)
        return Fact(what: "usage", id: a.id, state: a.limits.state, health: a.limits.state == .unknown ? .unknown : a.ordinaryUsageAllowed == false ? .problem : worst.map { $0 >= 95 ? .problem : $0 >= 80 ? .warning : whole ? .ok : .unknown } ?? .unknown, ageSeconds: secs(a.limits.at), src: Text.safe(a.limits.source, max: 40), why: a.limits.why.map { Text.safe($0, max: 120) }, values: [
            "name": .string(Text.safe(a.displayName, max: 64)), "provider": .string(a.provider.rawValue), "paid_after_limit": a.paidAfterLimit.map { .bool($0) } ?? .null, "allowed": a.ordinaryUsageAllowed.map { .bool($0) } ?? .null, "signed_in_on": .array(a.signedInOn.map { .string($0) }),
            "limits": .array(w.map { l in
                var row: [String: JSONValue] = ["window": .string(l.id), "used_pct": l.usedPercent.map { .number($0) } ?? .null, "resets": Wire.value(l.resetsAt)]
                if let at = l.readAt ?? a.limits.at { row["read_at"] = Wire.value(at) }
                if let x = a.forecasts.first(where: { $0.windowID == l.id && $0.earliest != nil }) { row["earliest"] = Wire.value(x.earliest); row["latest"] = Wire.value(x.latest) }
                if let p = a.paces?.first(where: { $0.windowID == l.id }) { row["pace"] = pace(p); if let share = p.share { row["share"] = Wire.value(share) } }
                return .object(row)
            }), "cases": a.cases.map { .array($0.map(useCase)) } ?? .null])
    }
    /// The values lie beside the code, so an agent reads one flat object. Codes and numbers only.
    static func useCase(_ c: UseCase) -> JSONValue {
        var row = c.values
        row["code"] = .string(c.code.rawValue); row["at"] = Wire.value(c.at); row["sure"] = Wire.value(c.sure); row["money"] = Wire.value(c.money)
        if let w = c.windowID { row["window"] = .string(w) }; if let u = c.until { row["until"] = Wire.value(u) }; if let s = c.source { row["source"] = .string(s) }
        if !c.unknown.isEmpty { row["unknown"] = .array(c.unknown.map { .string($0) }) }
        guard let s = c.speed else { return .object(row) }
        func n(_ d: Double?) -> JSONValue? { d.flatMap { $0.isFinite ? .number(($0 * 100).rounded() / 100) : nil } }
        var a: [String: JSONValue?] = ["code": .string(s.code.rawValue), "why": s.why.map(Wire.value), "saves": s.savesID.map { .string($0) }, "limited_by": s.limitID.map { .string($0) },
            "hours": n(s.hours), "hours_low": n(s.hoursLow), "hours_high": n(s.hoursHigh), "fast_share": n(s.fastShare), "agents_first": s.agentsFirst.map { .bool($0) }, "confidence": s.confidence.map(Wire.value),
            "work_per_hour": n(s.gain?.middle), "work_per_hour_low": n(s.gain?.low), "work_per_hour_high": n(s.gain?.high)]
        a["limits"] = .array(s.limits.map { l in
            .object((["window": .string(l.id), "now_pct_h": n(l.now), "all_fast_pct_h": n(l.allFast), "all_fast_low": n(l.allFastLow), "all_fast_high": n(l.allFastHigh), "all_ordinary_pct_h": n(l.allOrdinary), "hours": n(l.hours)] as [String: JSONValue?]).compactMapValues { $0 })
        })
        row["advice"] = .object(a.compactMapValues { $0 }); return .object(row)
    }
    private static func pace(_ p: LimitPace) -> JSONValue {
        func number(_ n: Double?, _ scale: Double = 10) -> JSONValue {
            guard let n, (n * scale).isFinite else { return .null }; return .number((n * scale).rounded() / scale)
        }
        var row: [String: JSONValue] = [
            "code": .string(p.code.rawValue), "why": Wire.value(p.why), "at": Wire.value(p.at), "read_at": Wire.value(p.readAt),
            "left_pct": number(p.left), "pace_pct_h": number(p.pace), "pace_low": number(p.paceLow), "pace_high": number(p.paceHigh),
            "needed_pct_h": number(p.needed), "times": number(p.times, 100), "left_at_reset": number(p.leftAtReset), "left_low": number(p.leftLow), "left_high": number(p.leftHigh),
            "all_used_at": Wire.value(p.allUsedAt), "settles_at": Wire.value(p.settlesAt), "basis": Wire.value(p.basis), "source": Wire.value(p.source),
            "confidence": Wire.value(p.confidence), "capped_by": Wire.value(p.cappedBy), "age_s": number(p.readAt.map { max(0, Date().timeIntervalSince($0)) })]
        row["unknown"] = .array(row.keys.filter { row[$0] == .null }.sorted().map { .string($0) })
        return .object(row)
    }
    static func fact(_ d: DriveInfo, on m: MacSnapshot, me: String) -> Fact {
        Fact(what: "drive", id: d.id, state: m.state, health: d.knownSpare.map { $0 < 0 ? .warning : .ok } ?? .unknown, ageSeconds: secs(m.takenAt), src: m.id == me ? "macos" : "peer", values: ["name": .string(Text.safe(d.name, max: 60)), "label": d.label.map { .string(Text.safe($0)) } ?? .null, "label_by": d.labelBy.map { .string(Text.safe($0, max: 20)) } ?? .null, "on": .string(m.id), "kind": .string(d.kind.rawValue), "read_only": d.readOnly.map(JSONValue.bool) ?? .null, "free_gb": gb(d.knownFree), "spare_gb": gb(d.knownSpare)].merging(d.kind != .network ? [:] : ["answers": check(of: d, on: m).map { .string($0.answer.rawValue) } ?? "unknown", "answers_age_s": check(of: d, on: m).flatMap { secs($0.at) }.map { .number(Double($0)) } ?? .null]) { a, _ in a })
    }
    /// `at`: when that Mac was last heard, if it is not this one.
    static func fact(_ h: Hold, on mac: String, state: Freshness = .live, at: Date? = nil) -> Fact {
        Fact(what: "hold", id: h.id, state: state, ageSeconds: at.map(secs) ?? 0, src: at == nil ? "helper" : "peer", values: ["on": .string(mac), "until": Wire.value(h.until), "by": .string(Text.safe(h.by, max: 24)), "proof": .string(h.proof), "reason": .string(Text.safe(h.reason))])
    }
}
