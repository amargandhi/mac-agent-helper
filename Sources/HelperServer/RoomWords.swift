import HelperIntelligence
import Foundation
import HelperCore

/// Can this Mac take another agent, and what is making it slow. The Mac itself decides (MacKit.RoomJudge); this adds disk space and puts it in words.
extension Say {
    typealias Verdict = MachineFit.Verdict
    typealias Job = MachineFit.Job

    static func verdict(_ m: MacSnapshot, wantGB: Double = 0, bytes: Int64? = nil) -> Verdict {
        MachineFit.verdict(m, wantGB: wantGB, bytes: bytes)
    }

    static func short(_ d: DriveInfo, _ want: Int64) -> Bool { MachineFit.short(d, want) }

    /// For a job that writes to another drive as well. `answers`: whether a network drive did just now. nil: not known.
    static func verdict(_ d: DriveInfo?, _ named: String, bytes want: Int64, answers: Bool?, _ m: MacSnapshot, _ room: Verdict) -> Verdict {
        guard m.state == .live else { return room }
        let stop: String? = d.map { d in
            d.readOnly == true ? "\(drive(d)) can only be read" : d.kind == .network && answers == false ? "\(drive(d)) does not answer"
                : d.spaceKnown != false && short(d, want) ? d.spareBytes < 0 ? "\(drive(d)) is \(Text.bytes(max(1_000_000, -d.spareBytes))) below its minimum of \(Text.bytes(d.keepFreeBytes))" : "\(drive(d)) has only \(Text.bytes(d.spareBytes)) usable above its minimum" : nil
        } ?? "\(quote(named, max: 40)) is not connected to it"
        if let stop { return .init(answer: .no, why: Array(([stop] + (room.answer == .no ? room.why : [])).prefix(2))) }
        if room.answer == .no { return room }
        guard let d, d.spaceKnown != false, d.readOnly != nil, d.kind != .network || answers == true else { return .init(answer: .unknown, why: ["\(d.map(drive) ?? "that drive") could not be checked"]) }
        return room
    }
    static func words(_ v: Verdict) -> String { v.answer.word.lowercased() + (v.why.isEmpty ? "" : ", " + v.why.joined(separator: " and ")) }

    /// One row of `fit`. The number puts yes first, then tight, unknown, no.
    static func fitRow(_ m: MacSnapshot, wantGB: Double = 0, bytes: Int64? = nil, job: Job? = nil, to: (drive: DriveInfo?, name: String, bytes: Int64, answers: Bool?)? = nil, end: Date? = nil, now: Date = Date()) -> (Int, String, Room.Answer, [String]) {
        let t = Text.safe(m.title, max: 30); var v = verdict(m, wantGB: wantGB, bytes: bytes); if let job, m.state == .live { v = job.verdict(m, v, now) }
        if let to { v = verdict(to.drive, to.name, bytes: to.bytes, answers: to.answers, m, v) }
        if let end, let u = m.here, u.holds(at: now), u.until < end, m.state == .live, v.answer == .yes || v.answer == .tight { v = .init(answer: .tight, why: Array((["it is only here until \(clock(u.until, now: now))"] + v.why).prefix(2))) }
        if let word = lastWord(m.life, now: now) { return (2, "\(t) unknown: \(word). Wait, or use another Mac.", .unknown, []) }
        guard m.state == .live, m.host != nil else { return (2, "\(t) unknown: no current reading. \(isHeard(m) ? "Last known \(age(m.takenAt))." : "It has not replied yet.")", .unknown, []) }
        let rank = [Room.Answer.yes: 0, .tight: 1, .unknown: 2, .no: 3][v.answer]!
        guard let d = m.drives.startupDisk, d.spaceKnown != false else { return (rank, "\(t): \(words(v)).", v.answer, v.why) }
        let tail = " \(Text.bytes(d.freeBytes)) free, \(Text.bytes(max(0, d.spareBytes))) usable, \(n(m.agents.filter(\.isWorking).count, "agent")) working\(here(m, now: now))\(way(m))." + (m.host?.readings == nil ? " It runs an older version, so less was checked." : "") + (to?.drive.map { d in " \(drive(d)): \(free(d))" + (d.knownSpare.map { $0 >= to!.bytes ? ", \(Text.bytes($0 - to!.bytes)) above its minimum afterwards." : "." } ?? ".") } ?? "")
        return (rank, "\(t): \(words(v))." + tail, v.answer, v.why)
    }

    // MARK: Readings
    static func share(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "unknown" }
    /// "What is making this Mac slow": who uses what, biggest first. The reasons and the readings stand before it, in `full`.
    static func breakdown(_ m: MacSnapshot) -> [String] {
        guard m.state == .live, let h = m.host else { return [] }
        guard let r = h.readings else { return ["This Mac runs an older version, so what each agent uses is unknown."] }
        func size(_ b: Int64?) -> String { b.map { Text.bytes($0) } ?? "memory unknown" }
        func use(_ cpu: Double, _ mem: Int64?, _ gpu: Double?) -> String { "\(Int(cpu))% of a core, \(size(mem))" + (gpu.map { $0 >= 1 ? ", GPU \(Int($0))%" : "" } ?? "") }
        func weight(_ cpu: Double, _ mem: Int64?) -> Double { cpu / 100 + Double(mem ?? 0) / 4e9 }
        var out: [String] = []
        let agents = m.agents.sorted { weight($0.cpuPercent, $0.load?.memoryBytes) > weight($1.cpuPercent, $1.load?.memoryBytes) }
        let v = verdict(m)
        if v.answer == .yes { out.append("Nothing read here is holding it back.") }
        else {
            let byMemory = ["memory", "swap"].contains(r.room?.reasons.first?.what ?? "")
            var users = agents.map { (agent($0), byMemory ? Double($0.load?.memoryBytes ?? 0) : $0.cpuPercent) }
            users += (r.others ?? []).map { (quote($0.name, max: 32) + ($0.isStarting(at: r.at) ? ", starting" : ""), byMemory ? Double($0.memoryBytes ?? 0) : $0.cpuPercent) }
            users += (r.leftBehind ?? []).map { ("\(quote($0.name, max: 32)), left behind by \(tool($0.tool))", byMemory ? Double($0.memoryBytes ?? 0) : $0.cpuPercent ?? 0) }
            let top = users.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil }
            if let top, ["memory", "swap", "processor", "heat", "battery"].contains(r.room?.reasons.first?.what ?? "") { out.append("Biggest user of \(byMemory ? "memory" : "the processor"): \(top).") }
        }
        for a in agents {
            var t = "\(agent(a)): "
            if let l = a.load {
                t += use(a.cpuPercent, l.memoryBytes, l.gpuPercent) + ", \(n(l.processes, "program"))" + (l.mostly.map { ", mostly \(quote($0, max: 32))" } ?? "") + "."
                if l.waiting == true { t += " It waits for an answer from a person." }
                if let q = l.quietSeconds { t += " Mid-turn, but quiet for \(Int(q / 60)) min. It may be stuck, or waiting for another computer." }
            } else { t += "use unknown, it shares a program with another chat." }
            out.append(t)
        }
        for o in r.others ?? [] { out.append("Not an agent, \(quote(o.name, max: 32)): \(use(o.cpuPercent, o.memoryBytes, o.gpuPercent)).") }
        for l in (r.leftBehind ?? []).prefix(3) {
            let what = ["server": "a server", "build": "a build", "simulator": "a simulator"][l.kind] ?? "a program"
            out.append("Left behind by \(tool(l.tool))\(l.project.map { ", project \(quote($0, max: 40))" } ?? ""), which ended \(clock(l.agentEndedAt)): \(quote(l.name, max: 32)), \(what)" + (l.ports.isEmpty ? "" : " on port \(l.ports.prefix(3).map(String.init).joined(separator: ", "))") + ", \(size(l.memoryBytes)).")
        }
        if r.leftBehind?.isEmpty == false { out.append("\((r.leftBehind?.count ?? 0) > 3 ? "+\(r.leftBehind!.count - 3) more left behind. " : "")Leave what you did not start running, and tell the owner.") }
        if let s = r.simulators, s > 0 { out.append("\(n(s, "simulator")) running.") }
        out.append("Programs macOS runs for itself are not counted.")
        return out
    }
}

/// What is kept for the graphs. In each one a higher figure is worse, so thinning, which keeps the highest, keeps what matters.
enum RoomSeries {
    static let names = ["pcores", "gpu", "pressure", "swap", "heat", "room"]
    static let still: TimeInterval = 270          // written again after this long. A reader lets one stand for 360 seconds, and a look at rest comes once a minute
    /// Name, value, and the smallest change worth a new row. nil for a Mac on an older version.
    static func rows(_ m: MacSnapshot) -> [(name: String, value: Double?, step: Double)]? {
        guard m.state == .live else { return names.map { ("\($0)/\(m.id)", nil, 0) } }
        guard let r = m.host?.readings else { return nil }
        let values: [String: Double?] = [
            "pcores": r.performanceCorePercent, "gpu": r.gpuPercent, "pressure": r.memoryFreePercent.map { 100 - $0 }, "swap": r.swapBytesPerSecond.map { $0 / 1e6 },
            "heat": r.heat.flatMap { ["normal": 0, "warm": 1, "hot": 2, "critical": 3][$0] }, "room": r.room.flatMap { [.yes: 0, .tight: 1, .no: 2][$0.answer] },
        ]
        return names.map { ("\($0)/\(m.id)", values[$0] ?? nil, $0 == "heat" || $0 == "room" ? 1 : $0 == "pressure" ? 2 : 5) }
    }
}
