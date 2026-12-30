import Foundation
import HelperCore

/// The first answer: which Mac this is, whether it can take more work, and what could stop the job. What is fine stays in its own topic.
extension Router {
    static let nowRoom = 798                 // characters, about 210 tokens

    /// Who else works in the checkout of the agent that asks. `maybe`: its own program has several chats there, and which one asks is not known, or this Mac was too busy to look.
    enum Sharing: Equatable { case other, maybe }
    /// nil when nobody was seen there, or when it cannot be known. That is never told as an all-clear.
    func sharing(_ who: Who) async -> Sharing? {
        guard let pid = who.pid, !who.line.isEmpty, case let seen = await hub.agents, seen.fresh(30), let runs = seen.value, runs.contains(where: { $0.checkout != nil }) else { return nil }
        // A busy Mac takes a moment to look. When that is too long, and somebody else works in some checkout, it may be this one.
        do { return try await within(await hub.desk.checkoutPatience, on: Lanes.look) { WorkFolder.of(pid).flatMap { WorkFolder.checkout($0)?.id } }.flatMap { Self.sharing($0, who, runs) } }
        catch { return runs.contains { r in r.checkout != nil && !who.line.contains { $0.pid == r.pid } } ? .maybe : nil }
    }
    static func sharing(_ here: Checkout, _ who: Who, _ runs: [AgentRun]) -> Sharing? {
        let there = runs.filter { $0.checkout == here }
        // The agent that asks, and one that started it, are not somebody else. A number that is used again is a program that has ended.
        if there.contains(where: { r in !who.line.contains { $0.pid == r.pid } }) { return .other }
        return there.filter { r in r.pid == who.agentPid && who.line.contains { p in p.pid == r.pid && r.startedAt.map { abs($0.timeIntervalSince1970 - p.started) < 1 } == true } }.count > 1 ? .maybe : nil
    }

    /// The status comes from the writers themselves. A full disk or a blocked database
    /// must not prevent the two short status commands from explaining the problem.
    static func saveWarning(_ failures: Set<SaveHealth.Part>, mac: String) -> Fact? {
        guard !failures.isEmpty else { return nil }
        var areas: [String] = []
        if !failures.isDisjoint(with: [.history, .recentChats]) { areas.append("chat search") }
        if !failures.isDisjoint(with: [.usageCount, .recentUsage]) { areas.append("usage totals") }
        if failures.contains(.accountLimits) { areas.append("account limits") }
        let why = "Could not update " + areas.joined(separator: ", ") + ". Check free space and try again."
        let parts = SaveHealth.Part.allCases.filter(failures.contains).map { JSONValue.string($0.rawValue) }
        return Fact(what: "saving", id: mac, state: .live, health: .problem, ageSeconds: 0, src: "helper", why: why, values: ["failed": .array(parts)])
    }

    static func today(_ f: FleetSnapshot, note: String?, shared: Sharing? = nil, now: Date = Date(), failed: Set<SaveHealth.Part> = []) -> Answer {
        let me = f.macs[0], title = "This Mac \(Say.quote(me.title, max: 30))"
        var lines: [String] = []
        if me.state == .live {
            lines.append(title + " · room for another agent: " + Say.words(Say.verdict(me)) + ".")
        } else { lines.append(title + " · its readings are \(me.state == .unknown ? "not in yet" : "old").\(me.why.map { " " + Text.safe($0, max: 160) } ?? "")") }
        // Below its minimum is already the reason above.
        if me.state != .live || (me.drives.startupDisk?.knownSpare ?? 0) >= 0 { lines.append("Startup disk · " + space(me.drives.startupDisk) + ".") }
        // In this order, so that what is cut off is what matters least.
        let risks = f.accounts.compactMap { a in risk(a, f, now).map { (a, $0) } }.sorted { $0.1.used > $1.1.used }
        var warnings = me.drives.filter { $0.id != me.drives.startupDisk?.id }.compactMap { drive($0, me) } + risks.map(\.1.words) + sleep(me)
        if let shared { warnings.insert(shared == .other ? "Another agent was seen here. Use a separate worktree." : "Checkout may be shared. Check recent changes.", at: 0) }
        let saving = saveWarning(failed, mac: me.id)
        if let reason = saving?.why { warnings.insert(reason, at: 0) }
        warnings += StillWords.lines(me)
        if me.proxy?.state == .failed { warnings.append("The VPN is not working\(me.proxy?.blockIfDown == true ? ", so what goes through it is blocked" : "") · MacAgentHelper show vpn") }
        if me.backup?.health == .problem { warnings.append("Saving chats has a problem · MacAgentHelper show backup") }
        if me.storage?.stores.contains(where: { $0.phase == .needsAttention || $0.health == .problem }) == true { warnings.append("Storage needs attention · MacAgentHelper show storage") }
        let open = RequestList(f, now: now).pending.count, dark = f.accounts.filter { $0.limits.state == .unknown || $0.limits.value?.isEmpty != false }.count
        if open > 0 { warnings.append("\(Say.n(open, "pending item")) · MacAgentHelper show needs") }
        if dark > 0 { warnings.append("Limits unknown for \(Say.n(dark, "account")) · MacAgentHelper show limits") }
        warnings += f.macs.dropFirst().filter { $0.state != .live }.map { Say.macLine($0) }
        var room = nowRoom - lines.reduce(0) { $0 + $1.count + 1 } - (note.map { $0.count + 1 } ?? 0), shown = 0
        for (i, w) in warnings.enumerated() {
            let left = warnings.count - i, more = left > 1 ? 48 : 0
            guard w.count + 1 + more <= room else { lines.append("\(Say.n(left, "more warning")) · MacAgentHelper show --json"); break }
            lines.append(w); room -= w.count + 1; shown += 1
        }
        if me.backup?.message == BackupStatus.never, warnings.count == shown { lines.append("History not saved · MacAgentHelper history") }
        if let note { lines.append(note) }
        // Last of all, and only where it takes nothing away.
        let all = "All readings · MacAgentHelper show macs \(me.id)"
        if warnings.count == shown, lines.reduce(all.count, { $0 + $1.count + 1 }) <= nowRoom { lines.append(all) }
        let partial = saving != nil || f.macs.contains { $0.state != .live } || f.accounts.contains { $0.limits.state != .live }
        let extra = warnings.isEmpty ? [] : [Fact(what: "warnings", id: me.id, state: me.state, health: .warning, ageSeconds: Say.secs(me.takenAt), src: "helper", values: ["all": .array(warnings.map { .string($0) }), "waiting_for_owner": .number(Double(open))])]
        return Answer(req: "", outcome: partial ? .partial : .complete, text: lines.joined(separator: "\n"), facts: nowFacts(f) + extra + [saving].compactMap { $0 }, data: .object(["shell_mac": .string(f.me), "checkout_shared": shared == .other ? true : .null]))
    }
    static func nowFacts(_ f: FleetSnapshot) -> [Fact] {
        let me = f.macs[0]
        return f.macs.map { Say.fact($0, me: f.me) } + f.accounts.map(Say.fact) + me.drives.filter { $0.kind != .internal }.map { Say.fact($0, on: me, me: f.me) }
    }

    private static func space(_ d: DriveInfo?) -> String {
        guard let d, let free = d.knownFree, let spare = d.knownSpare else { return "space unknown" }
        return spare >= 0 ? "\(Text.bytes(spare)) above its minimum" : "\(Text.bytes(free)) free, minimum \(Text.bytes(d.keepFreeBytes))"
    }
    private static func drive(_ d: DriveInfo, _ me: MacSnapshot) -> String? {
        let name = Say.ownDrive(d)
        if d.kind == .network, Say.check(of: d, on: me)?.answer == .no { return "\(name) · mounted, but no reply" }
        guard let spare = d.knownSpare else { return "\(name) · could not be read" }
        return spare < 0 ? "\(name) · \(space(d))" : nil
    }
    /// A limit that is reached, nearly reached, or on course to run out before it resets.
    private static func risk(_ a: AccountUsage, _ f: FleetSnapshot, _ now: Date) -> (used: Double, words: String)? {
        let open = (a.limits.state == .unknown ? [] : a.limits.value ?? []).filter { !$0.resetPassed(at: now) }
        let soon = Dictionary(a.forecasts.compactMap { x in x.earliest.map { (x.windowID, $0) } }, uniquingKeysWith: min)
        func early(_ w: LimitWindow) -> Date? { soon[w.id].flatMap { t in t > now && t < w.resetsAt ?? .distantFuture ? t : nil } }
        // One that is used up comes first, then the one that may run out soonest, then the fullest.
        func rank(_ w: LimitWindow) -> (Int, Double) { let p = w.usedPercent ?? 0; return p >= 100 ? (2, p) : early(w).map { (1, -$0.timeIntervalSince(now)) } ?? (0, p) }
        let w = open.filter { ($0.usedPercent ?? 0) >= 95 || early($0) != nil }.max { rank($0) < rank($1) }
        guard w != nil || a.ordinaryUsageAllowed == false else { return nil }
        let on = a.signedInOn.map { id in f.macs.first { $0.id == id }?.title ?? id }.map { Text.safe($0, max: 30) }.joined(separator: ", ")
        var t = "\(a.provider.title) \(Say.quote(a.displayName, max: 64))\(on.isEmpty ? "" : " on \(on)")"
        if let w { t += " · \(Say.name(w.title, max: 40)) " + ((w.usedPercent ?? 0) >= 100 ? "used in full" : Say.pct(w.usedPercent)) + (w.readAt.map { ", read \(Say.age($0, now))" } ?? "") + (early(w).map { ", may run out \(Say.clock($0, now: now))" } ?? "") + (w.resetsAt.map { ", resets \(Say.clock($0, now: now))" } ?? "") }
        if a.limits.state != .live { t += ", last known \(Say.age(a.limits.at, now))" } else if let w, w.readAt == nil { t += Say.read(a.limits.at, now) }
        return (w?.usedPercent ?? 100, t + "." + (a.ordinaryUsageAllowed == false ? Say.permission(a) : "") + Say.paid(a))
    }
    private static func sleep(_ me: MacSnapshot) -> [String] {
        var out: [String] = []
        if let a = me.awake {
            let idle = a.report.map { r in a.holds.contains { h in r.reasons.first { $0.id == h.id }?.state != .active } } ?? !a.awake
            let rest = a.report.map(Say.rest) ?? "This Mac may sleep."
            if a.mode == .off { out.append("Keep awake is off. " + rest) }
            else if let p = a.report?.pause { out.append("\(p.word). " + rest) }
            else if !a.holds.isEmpty, idle { out.append("A hold is saved, but not in force. \(rest.dropLast()) · MacAgentHelper show holds") }
        }
        if let h = me.host, h.onBattery, let p = h.batteryPercent, p <= 20 { out.append("Battery \(p)% · connect power") }
        return out
    }
}
extension Say {
    /// A drive can be named by anyone, so an answer nobody asked a drive for shows only the owner's own label.
    static func ownDrive(_ d: DriveInfo) -> String { (d.labelBy == "owner" ? d.label.map { "Drive " + quote($0, max: 40) } : nil) ?? "\(d.kind.rawValue.capitalized) drive with no label yet" }
}
