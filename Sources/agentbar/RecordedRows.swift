import Foundation
import HelperCore

struct RecordedRows {
    let now: Date
    var facts = [Fact]()
    var lines = [String]()
    private var ranks = [Int]()      // beside `lines`: 0 can stop work, 1 is not known, 2 is a Mac, 3 the rest

    func age(_ at: Date) -> Int { max(0, Int(now.timeIntervalSince(at))) }

    /// A cut never hides the reading that matters.
    mutating func worstFirst() {
        guard ranks.count == lines.count else { return }
        lines = lines.indices.sorted { (ranks[$0], $0) < (ranks[$1], $1) }.map { lines[$0] }
    }

    mutating func limitText(to characters: Int) {
        var remaining = characters
        for (index, line) in lines.enumerated() {
            remaining -= line.count + 1
            if index > 0 && remaining < 0 {
                let omitted = lines.count - index
                lines.removeSubrange(index...)
                lines.append("\(omitted) more readings. Repeat with --json for all facts.")
                return
            }
        }
    }

    mutating func add(_ what: String, _ id: String, at: Date, _ text: String, _ values: Arguments,
                      why: String? = nil, health: Health? = nil, rank: Int = 3) {
        ranks.append(rank)
        // A Mac that was never heard has no time of its own, and no age to give.
        let isNever = at.timeIntervalSince1970 <= 0, seconds = age(at)
        facts.append(Fact(what: what, id: id, state: isNever ? .unknown : .lastKnown, health: health, ageSeconds: isNever ? nil : seconds,
                          src: "facts.json", why: why, values: values))
        lines.append(isNever ? "No reading yet · \(text)" : "Recorded \(seconds / 60) min ago · \(text)")
    }

    mutating func mac(_ m: MacSnapshot) {
        let status = m.host.map { "CPU \($0.busyWord), memory \(quoted($0.memoryPressure))" }
        let why = status == nil ? "No host reading." : nil
        add("mac", m.id, at: m.takenAt, "\(quoted(m.title)) · \(status ?? "load unknown, no host reading")",
            ["host": Wire.value(m.host)], why: why, rank: m.host?.busyWord == "overloaded" ? 0 : 2)
    }

    mutating func drives(_ m: MacSnapshot, topic: String, args: Arguments) {
        let query = args["q"]?.string
        for d in m.drives {
            if topic == "fit", args["drive"]?.string.map({ $0 != d.id && $0 != d.label && $0 != d.name }) ?? (d.id != m.drives.startupDisk?.id) { continue }
            if let id = args["id"]?.string, id != d.id && id != d.label && id != d.name { continue }
            if let query {
                let names = [d.id, d.name, d.label, d.purpose].compactMap { $0 }
                if !names.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { continue }
                if Double(facts.count) >= (args["limit"]?.double ?? .infinity) { break }
            }
            var text = "\(quoted(m.title)) · \(quoted(d.label ?? d.name)) \(d.knownFree.map { Text.bytes($0) + " free" } ?? "free space unknown"), minimum \(Text.bytes(d.keepFreeBytes))"
            var values: Arguments = ["on": .string(m.id), "name": .string(Text.safe(d.name)),
                                     "free_gb": d.knownFree.map { .number(Double($0) / 1e9) } ?? .null, "spare_gb": d.knownSpare.map { .number(Double($0) / 1e9) } ?? .null,
                                     "floor_gb": .number(Double(d.keepFreeBytes) / 1e9)]
            values["read_only"] = d.readOnly.map(JSONValue.bool) ?? .null
            if d.readOnly != false { text += d.readOnly == true ? ", read-only" : ", write access unknown" }
            if let label = d.label { values["label"] = .string(Text.safe(label)) }
            if let needed = args["disk_gb"].flatMap({ $0.string ?? $0.double.map { "\($0)" } }).flatMap(Text.gigabytes), let spare = d.knownSpare {
                values["space_at_recording"] = .bool(spare >= needed)
                text += spare >= needed ? ", enough space then" : ", too little space then"
            }
            add("drive", d.id, at: m.takenAt, text, values, rank: d.id == m.drives.startupDisk?.id && d.knownSpare.map { $0 <= 0 } == true ? 0 : 3)
        }
    }

    /// Ids, states and times, without anybody's words. It was so when it was recorded, which is not a promise about now.
    mutating func awake(_ m: MacSnapshot) {
        guard let r = m.awake?.report else { return holds(m, id: nil) }
        let active = r.reasons.filter { $0.state == .active }.count, saved = r.reasons.count - active
        let what = r.state == .unknown ? "unknown whether it stayed awake" : r.mac ? "was kept awake, \(active) \(active == 1 ? "reason" : "reasons")" : r.mode == .off ? "Keep awake was off" : r.others == nil ? "not kept awake by Mac Agent Helper, other apps unknown" : r.others!.isEmpty ? "nothing kept it awake" : "another app kept it awake"
        add("awake", m.id, at: r.at, "\(quoted(m.title)) · \(what)\(saved == 0 ? "" : ", \(saved) saved but not in force")", ["awake": r.state == .unknown || !r.mac && r.others == nil ? .null : .bool(r.mac || r.others?.isEmpty == false), "active": r.state == .unknown ? .null : .number(Double(active)), "saved": .number(Double(r.reasons.count)), "mode": .string(r.mode.rawValue)])
    }
    mutating func holds(_ m: MacSnapshot, id: String?) {
        guard let awake = m.awake, awake.report?.listRead != false else {
            add("holds", m.id, at: m.takenAt, "\(quoted(m.title)) · holds unknown, no reading", ["active": .null, "saved": .null], why: "No awake reading.")
            return
        }
        let holds = awake.holds.filter { id == nil || $0.id == id }
        let ids = holds.map { quoted($0.id) }.joined(separator: ", ")
        let at = awake.report?.at ?? m.takenAt
        let states = holds.compactMap { h in awake.report?.reasons.first { $0.id == h.id }?.state }
        let known = awake.report != nil && states.count == holds.count && !states.contains(.unconfirmed) && holds.allSatisfy { $0.until > at }
        let active = known ? states.filter { $0 == .active }.count : nil
        let force = active.map { "\($0) active" } ?? "active count unknown"
        add("holds", m.id, at: at, "\(quoted(m.title)) · \(holds.count) \(holds.count == 1 ? "hold" : "holds") saved, \(force)\(awake.mode == .off && !holds.isEmpty ? ", Keep awake is off" : "") \(ids)".trimmingCharacters(in: .whitespaces),
            // Saved is not the same as in force. An older helper does not say which are.
            ["active": active.map { .number(Double($0)) } ?? .null, "saved": .number(Double(holds.count)), "ids": Wire.value(holds.map(\.id)), "awake": awake.awake ? .bool(true) : awake.report.map { $0.others == nil || $0.state == .unknown } == true ? .null : .bool(false)])
    }

    mutating func usage(_ account: AccountUsage, at: Date, on macs: [String] = []) {
        let limits = account.limits
        let windows = limits.value ?? []
        let description = windows.map { window in
            if window.resetPassed(at: now) { return "\(quoted(window.title)) unknown, reset since" }
            let used = window.usedPercent.map { String(format: "%.0f%% used", $0 < 100 ? min(99, $0.rounded()) : $0) } ?? "unknown"
            let dated = window.readAt.map { ", last read \(age($0) / 60) min ago" } ?? ""
            return "\(quoted(window.title)) \(used)" + dated + (window.resetsAt.map { ", resets \(clock($0))" } ?? "")
        }.joined(separator: ", ")
        let why = windows.isEmpty ? Text.safe(limits.why ?? "No limit reading.") : nil
        let text = "\(account.provider.title) \(quoted(account.displayName)) · " +
            (why.map { "unknown, \(quoted($0))" } ?? description) + (macs.isEmpty ? "" : ", on \(macs.map { Text.safe($0, max: 30) }.joined(separator: ", "))")
        let high = windows.contains { $0.isCurrent(at: now) && ($0.usedPercent ?? 0) >= 90 }, known = windows.contains { $0.isCurrent(at: now) && $0.usedPercent != nil }
        let latest = windows.allSatisfy { $0.readAt != nil } ? windows.compactMap(\.readAt).max() : nil
        add("usage", account.id, at: latest ?? limits.at ?? at, text, ["limits": Wire.value(limits.value), "signed_in_on": Wire.value(account.signedInOn)], why: why, rank: high ? 0 : known ? 3 : 1)
    }
    /// The day as well, when it is not today.
    func clock(_ at: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB")
        f.dateFormat = Calendar.current.isDate(at, inSameDayAs: now) ? "HH:mm" : abs(at.timeIntervalSince(now)) < 6 * 86400 ? "EEE HH:mm" : "d MMM HH:mm"
        return f.string(from: at)
    }

    mutating func status(_ m: MacSnapshot, topic: String, id: String? = nil) {
        var text: String?
        var value = JSONValue.null
        var health: Health?
        switch topic {
        case "network":
            if let n = m.network {
                text = "\(n.online ? "online" : "offline")\(n.connection.map { [.none, .unknown].contains($0.kind) ? "" : " by " + $0.words } ?? ""), UNAS " + (n.unasReachable.map { $0 ? "reachable" : "unreachable" } ?? "unknown")
                value = Wire.value(n)
            }
        case "state":
            if let c = m.condition {
                text = MacCondition.Part.allCases.filter { c.word($0) != nil }.map { MacCondition.words($0, c.word($0)) }.joined(separator: ", ")
                value = Wire.value(c); health = c.concerns.isEmpty ? nil : .warning
            }
        case "storage":
            if var s = m.storage {
                if let id { s.stores = s.stores.filter { $0.spec.id == id || $0.spec.tool.rawValue == id } }
                text = s.stores.map { "\(quoted($0.spec.title)) \($0.phase.rawValue)" }.joined(separator: ", ")
                if s.stores.isEmpty { text = id.map { "nothing recorded for \(quoted($0))" } ?? "no stores recorded" }
                value = Wire.value(s)
            }
        case "vpn":
            text = m.proxy.map { $0.vpn?.traffic.text ?? $0.state.rawValue }
            value = Wire.value(m.proxy)
        case "backup":
            if let b = m.backup {
                text = "\(b.running ? "running" : "stopped"), \(b.health.rawValue)"
                value = Wire.value(b)
                health = b.health
            }
        case "sync":
            if let s = m.sync {
                text = "\(s.running ? "running" : "stopped"), \(s.perPeer.filter(\.reachable).count) peers reachable"
                value = Wire.value(s)
            }
        default: break
        }
        add(topic, m.id, at: topic == "vpn" ? m.proxy?.takenAt ?? m.takenAt : m.takenAt, "\(quoted(m.title)) · \(topic) \(text ?? "unknown, no reading")",
            [topic: value], why: text == nil ? "No reading recorded." : nil, health: health)
    }
}
