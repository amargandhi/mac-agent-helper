import Foundation
import HelperCore

/// "As it was": rebuilt from recorded samples only. What was not recorded stays unknown.
enum Past {
    static func words(_ at: Date) -> String { "Recorded \(Say.clock(at)), not live" }
    static func line(_ m: MacSnapshot) -> String { "\(Text.safe(m.title, max: 30)): \(m.why ?? "nothing recorded.")" }

    /// Only counts and the space above the minimum were recorded, not agent lists or absolute disk figures.
    struct Picture {
        let fleet: FleetSnapshot
        var working: [String: Int]? = nil
        var spare: [String: [String: Int64]] = [:]

        func drive(_ d: DriveInfo, on m: MacSnapshot, name: String? = nil) -> String {
            let space = spare[m.id]?[d.id].map { "\(Text.bytes(abs($0))) \($0 < 0 ? "below" : "above") its minimum then" }
            return "\(name ?? Say.drive(d)) on \(Text.safe(m.title, max: 30)): \(space ?? "space not recorded"). Write access not recorded."
        }

        func facts(_ rows: [Fact]) -> [Fact] {
            guard let working else { return rows }
            return rows.map { row in
                var row = row
                switch row.what {
                case "mac":
                    row.values["agents_working"] = working[row.id].map { .number(Double($0)) } ?? .null
                    let startup = fleet.macs.first { $0.id == row.id }?.drives.startupDisk
                    row.values["spare_gb"] = Say.gb(startup.flatMap { spare[row.id]?[$0.id] })
                case "drive":
                    let bytes = row.values["on"]?.string.flatMap { spare[$0]?[row.id] }
                    row.values["spare_gb"] = Say.gb(bytes)
                    if let bytes { row.health = bytes < 0 ? .warning : .ok }
                default: return row
                }
                row.values["free_gb"] = .null; row.values["floor_gb"] = .null
                return row
            }
        }
    }

    static func fleet(_ at: Date, now f: FleetSnapshot, db: Database) async throws -> FleetSnapshot {
        try await picture(at, now: f, db: db).fleet
    }

    static func picture(_ at: Date, now f: FleetSnapshot, db: Database) async throws -> Picture {
        guard at <= Date() else { throw Failure(.usage, "Choose a time before now.") }
        let reach: TimeInterval = Date().timeIntervalSince(at) > 14 * 86400 ? 3700 : 260   // older records are hourly. One that stays the same is written again after three minutes
        /// Newest sample before the moment. A recorded gap means unknown.
        func last(_ s: String, within r: TimeInterval) async throws -> SeriesPoint? {
            guard let p = try await db.run("SELECT at,value FROM sample WHERE series=? AND at BETWEEN ? AND ? ORDER BY at DESC,rowid DESC LIMIT 1", [.text(s), .real(at.timeIntervalSince1970 - r), .real(at.timeIntervalSince1970)]).first, let v = p["value"]?.double, let t = p["at"]?.double else { return nil }
            return SeriesPoint(at: Date(timeIntervalSince1970: t), value: v)
        }
        var out = f, working: [String: Int] = [:], spare: [String: [String: Int64]] = [:]; out.macs = []
        for m in f.macs {
            var parts: [String] = []
            let state = try await last("state/\(m.id)", within: reach), busy = try await last("agents/\(m.id)", within: reach), cpu = try await last("cpu/\(m.id)", within: reach), awake = try await last("awake/\(m.id)", within: reach)
            if let s = state?.value { parts.append(["no reply", "idle", "working", "pending items", "fault"][min(4, max(0, Int(s)))]) }
            if let b = busy?.value { working[m.id] = Int(b); parts.append("\(Say.n(Int(b), "agent")) working") }
            if let c = cpu?.value { parts.append("CPU \(Int(c))%") }
            var drives: [DriveInfo] = []
            for var d in m.drives {
                guard let p = try await last("disk/\(m.id)/\(d.id)", within: reach)?.value else { continue }
                let bytes = Int64(p * 1e9); spare[m.id, default: [:]][d.id] = bytes
                d.readOnly = nil; d.spaceKnown = false; d.freeBytes = 0; d.keepFreeBytes = 0; drives.append(d)
                if d.id == m.drives.startupDisk?.id { parts.append("startup disk \(Text.bytes(abs(bytes))) \(p < 0 ? "below" : "above") its minimum") }
            }
            var x = MacSnapshot(id: m.id, title: m.title, model: m.model, osVersion: m.osVersion, appVersion: m.appVersion, takenAt: state?.at ?? at, state: parts.isEmpty ? .unknown : .lastKnown, why: parts.isEmpty ? "nothing recorded then." : parts.joined(separator: ", ") + ".", drives: drives)
            if let a = awake?.value { x.awake = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: a > 0, note: "From the record. The mode and holds then are not in it.") }
            out.macs.append(x)
        }
        out.accounts = []
        for var a in f.accounts {
            var w: [LimitWindow] = [], newest: Date?
            for l in a.limits.value ?? [] {
                guard let p = try await last("usage/\(a.id)/\(l.id)", within: max(reach, 6 * 3600)) else { continue }
                var l = l; l.usedPercent = p.value; l.readAt = nil
                if let r = l.resetsAt, let d = l.durationSeconds, r.addingTimeInterval(-d) > at { l.resetsAt = nil }   // that reset belongs to a later window
                w.append(l); newest = max(newest ?? .distantPast, p.at)
            }
            a.forecasts = []; a.paidAfterLimit = nil; a.ordinaryUsageAllowed = nil; a.permissionAt = nil; a.limits = w.isEmpty ? .unknown("Nothing recorded then.", source: "record") : Reading(w, state: .lastKnown, at: newest, source: "record"); out.accounts.append(a)
        }
        out.needs = try await NeedStore(db: db, mac: f.me, source: f.macs.first?.desk?.source ?? "").asItWas(at)
        out.events = try await db.events(from: at.addingTimeInterval(-86400), to: at, limit: 60)
        if !out.macs.isEmpty { out.macs[0].needs = out.needs; out.macs[0].accounts = out.accounts.filter { $0.signedInOn.contains(f.me) } }
        return Picture(fleet: out, working: working, spare: spare)
    }
}
