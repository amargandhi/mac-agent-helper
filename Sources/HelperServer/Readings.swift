import Foundation
import HelperCore

/// When each part was last really read. An answer with old or missing parts must never look like a current one.
extension Hub {
    /// This Mac's own reading of one topic. The limits are a few times the time between looks.
    func reading(_ topic: String) -> Fact {
        func fact<T>(_ c: Cell<T>, _ limit: TimeInterval, _ health: (T) -> Health? = { _ in nil }) -> Fact {
            Fact(what: topic, id: macID, state: c.value == nil ? .unknown : c.fresh(limit) ? .live : .lastKnown, health: c.value.flatMap(health), ageSeconds: Say.secs(c.at), src: "helper", why: c.fresh(limit) ? nil : c.why ?? "Not read yet.")
        }
        switch topic {
        case "network": return fact(network, 150)
        case "state": return fact(condition, 900)
        case "holds": return fact(awake, 90)
        case "storage": return fact(storage, 150) { $0.stores.contains { $0.phase == .needsAttention || $0.health == .problem } ? .problem : .ok }
        case "sync": return fact(sync, 90)
        default: return fact(backup, 90) { $0.health }
        }
    }
    /// Can this drive be used now: a network drive can stay mounted long after it stopped answering.
    /// nil: not checked lately enough to say.
    func answers(_ d: DriveInfo, on m: MacSnapshot, within limit: TimeInterval) -> Bool? {
        if d.spaceKnown == false { return nil }          // listed, but it could not be read
        guard d.kind == .network else { return true }
        guard let c = Say.check(of: d, on: m), Date().timeIntervalSince(c.at) < limit else { return nil }
        return c.answer == .unknown ? nil : c.answer == .yes
    }
}
extension Say {
    /// The `MacAgentHelper can` check of a network drive, found by the whole folder it is mounted at. The last part of that is not enough
    /// when two drives have the same: then it is not known, because the answer could be the other one's.
    static func check(of d: DriveInfo, on m: MacSnapshot) -> CanCheck? {
        func key(_ d: DriveInfo) -> String { "drives/" + Text.safe(((d.mountPath ?? d.name) as NSString).lastPathComponent, max: 60) }
        let all = (m.can ?? []).filter { $0.topic == "drives" }
        if let p = d.mountPath { let own = all.filter { $0.place == p }; if !own.isEmpty { return own.count == 1 ? own[0] : nil } }
        let near = all.filter { $0.id == key(d) }
        return near.count == 1 && near[0].place == nil && m.drives.filter { key($0) == key(d) }.count == 1 ? near[0] : nil
    }
}
extension Router {
    func readings(_ topic: String, _ macs: [MacSnapshot], now: Date = Date()) async -> [Fact] {
        var out: [Fact] = []
        for m in macs {
            if m.id == hub.macID { out.append(await hub.reading(topic)); continue }
            let known: Bool, health: Health?
            switch topic {
            case "network": known = m.network != nil; health = nil
            case "state": known = m.condition != nil; health = nil
            case "holds": known = m.awake != nil; health = nil
            case "storage": known = m.storage != nil; health = m.storage.map { $0.stores.contains { $0.phase == .needsAttention || $0.health == .problem } ? .problem : .ok }
            case "sync": known = m.sync != nil; health = nil
            default: known = m.backup != nil; health = m.backup?.health
            }
            out.append(Fact(what: topic, id: m.id, state: known ? m.state : .unknown, health: health, ageSeconds: known ? Say.secs(m.takenAt) : nil, src: "peer", why: known ? m.why : m.why ?? "No reading."))
        }
        if topic == "network" { for i in out.indices { out[i].values["connection"] = macs[i].network?.connection.map { Wire.value($0) } ?? .null; if let t = macs[i].tailnet { out[i].values["tailscale"] = Wire.value(t.bare) }; if let w = macs[i].way { out[i].values["way"] = Wire.value(w) } } }
        if topic == "state" { for i in out.indices { guard let c = macs[i].condition else { continue }; out[i].values = ["state": Wire.value(c), "concerns": Wire.value(c.concerns), "restart_waiting": .null]; if !c.concerns.isEmpty { out[i].health = .warning } } }
        if topic == "holds" { for i in out.indices { Say.holds(macs[i], reading: &out[i], now: now) } }
        return out
    }
}

extension Say {
    /// Older local services have a dated helper cell but no report. Peers need their own timestamp.
    static func holdsCurrent(_ m: MacSnapshot, local: Bool, now: Date = Date()) -> Bool {
        guard local || m.state == .live, let a = m.awake, m.still?.contains(where: { $0.part == "awake" }) != true else { return false }
        guard let r = a.report else { return local }
        return r.listRead != false && (0..<90).contains(now.timeIntervalSince(r.at))
    }

    /// An awake Mac can owe that to another app or a rule. Only the hold's own reason counts.
    static func active(_ h: Hold, _ a: AwakeStatus, now: Date) -> Bool? {
        guard h.until > now else { return nil }
        if a.mode == .off { return false }
        guard let reason = a.report?.reasons.first(where: { $0.id == h.id }), reason.state != .unconfirmed else { return nil }
        if let until = reason.until, until < h.until { return nil }
        return reason.state == .active
    }

    static func holds(_ m: MacSnapshot, reading: inout Fact, now: Date) {
        let a = m.awake, report = a?.report
        reading.values["saved"] = report?.listRead == false ? .null : a.map { .number(Double($0.holds.count)) } ?? .null
        reading.values["active"] = .null
        guard let a else { reading.state = .unknown; return }
        if let report { reading.ageSeconds = secs(report.at) }
        guard reading.state == .live else { return }
        guard holdsCurrent(m, local: reading.src == "helper", now: now) else {
            reading.state = .lastKnown; reading.why = "The hold list is not current."; return
        }
        guard report != nil else { return }
        let confirmed = a.holds.compactMap { active($0, a, now: now) }
        if confirmed.count == a.holds.count { reading.values["active"] = .number(Double(confirmed.filter { $0 }.count)) }
    }

    static func holdFact(_ h: Hold, on m: MacSnapshot, list: Fact, now: Date) -> Fact {
        let on = list.state == .live ? m.awake.flatMap { active(h, $0, now: now) } : nil
        var row = fact(h, on: m.id, state: on == nil && list.state == .live ? (h.until <= now ? .lastKnown : .unknown) : list.state)
        row.src = list.src; row.ageSeconds = list.ageSeconds; row.why = list.why
        row.values["active"] = on.map(JSONValue.bool) ?? .null
        return row
    }
}
