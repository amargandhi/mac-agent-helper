import Foundation
import HelperCore

/// Decides whether this Mac can take another agent. Each rule has one line to go up and a lower one to come down,
/// two looks to go up and a quiet minute to come down, so the answer does not flicker.
struct RoomJudge: Sendable {
    /// 0 fine, 1 tight, 2 no.
    private struct Mark: Sendable { var level = 0; var rising = 0; var calmSince: Date?; var missingSince: Date? }
    private var marks: [String: Mark] = [:], smooth: [String: Double] = [:], seen: [String: Int] = [:], started = false
    private var answer: Room.Answer?, since = Date.distantPast
    static let calm: TimeInterval = 60, settle: TimeInterval = 60, missingFor: TimeInterval = 120

    /// A sleep or long gap: what was true before it says nothing about now.
    mutating func forget() { marks = [:]; smooth = [:]; seen = [:]; started = false }

    mutating func judge(_ r: MacReadings, _ raw: RawLook, cores: Int, whole: Double? = nil, every: TimeInterval) -> Room {
        let now = r.at
        func gb(_ b: Double) -> String { b >= 1e9 ? String(format: "%.1f GB", b / 1e9) : "\(Int(b / 1e6)) MB" }
        let load = raw.load1.map { $0 / Double(max(1, cores)) }
        // The performance cores do the work. Where they cannot be told apart, or not yet, all cores together stand in for them. Each has its own average.
        let cpu = r.performanceCorePercent != nil ? ease("performance", r.performanceCorePercent, every) : ease("whole", whole, every), swap = ease("swap", r.swapBytesPerSecond, every), wait = ease("wait", r.diskWaitMS, every)
        // In the order they are named when two are equally bad.
        rule("memory", now, raw.pressure.map { $0 == "critical" ? 2 : $0 == "warning" ? 1 : 0 }, at: 1, 2, below: 0.5, 1.5, urgent: raw.pressure == "critical")
        rule("swap", now, swap, at: 20e6, 100e6, below: 8e6, 60e6)
        rule("heat", now, r.heat.map { ["normal": 0, "warm": 0, "hot": 1, "critical": 2][$0] ?? 0 }, at: 1, 2, below: 0.5, 1.5, urgent: r.heat == "critical")
        // It takes both: a queue, and cores too busy to get through it. Never a long queue alone, and never busy cores alone.
        let queue = cpu.flatMap { $0 >= 85 ? load : min(load ?? 0, 1) }
        rule("queue", now, queue, at: 1.5, 2.5, below: 1.1, 1.8)
        rule("start", now, r.isSimulatorStarting(at: now) ? 1 : 0, at: 1, .infinity, below: 0.5, .infinity, urgent: true)
        rule("battery", now, raw.battery.flatMap { b in b.onBattery ? b.percent.map { -Double($0) } : -1000 }, at: -20, -10, below: -25, -15)
        rule("power", now, r.lowPower.map { $0 ? 1 : 0 }, at: 1, .infinity, below: 0.5, .infinity)
        rule("full", now, r.diskFullAt.map { -$0.timeIntervalSince(now) / 3600 } ?? -1000, at: -2, .infinity, below: -3, .infinity)
        rule("wait", now, wait, at: 15, .infinity, below: 8, .infinity)
        rule("files", now, r.openFilesPercent, at: 80, 90, below: 75, 85)
        rule("processes", now, r.processesPercent, at: 80, 90, below: 75, 85)
        started = true

        // A warning that stands because nothing newer could be read says so.
        func still(_ k: String, _ now: String, _ then: String) -> String { marks[k]?.missingSince == nil ? now : then + ", current reading unknown" }
        func said(_ k: String, _ now: Said, _ then: String) -> Said { marks[k]?.missingSince == nil ? now : Said(then) }
        let percent = raw.battery?.percent, untilFull = r.diskFullAt.map { $0.timeIntervalSince(now) }
        let words: [(String, String, String, Said)] = [   // rule, kind, text, the same as a code
            ("memory", "memory", raw.pressure == "normal" ? "memory was short and is easing" : still("memory", level("memory") == 2 ? "macOS says memory is critically short" : "macOS says memory is short", "memory was short"),
             raw.pressure == "normal" ? Said("room.memory.easing") : said("memory", Said(level("memory") == 2 ? "room.memory.critical" : "room.memory.short"), "room.memory.was")),
            ("swap", "swap", "swapping \(gb(smooth["swap"] ?? 0)) a second", Said("room.swap", .bytes(Int64(smooth["swap"] ?? 0)))),
            ("heat", "heat", level("heat") == 2 ? "critically hot and slowed down" : "hot, so macOS is slowing it down", Said(level("heat") == 2 ? "room.heat.critical" : "room.heat.hot")),
            ("queue", "processor", still("queue", "about \(String(format: "%.1f", load ?? 0)) jobs for every core", "too many jobs were waiting"), said("queue", Said("room.queue", .decimal(load ?? 0)), "room.queue.was")),
            ("start", "simulator", "a simulator is starting", Said("room.simulator.starting")),
            ("battery", "battery", still("battery", "on battery at \(percent.map(String.init) ?? "an unknown ")%", "the battery was low"), said("battery", percent.map { Said("room.battery", .percent(Double($0))) } ?? Said("room.battery.unknown"), "room.battery.was")),
            ("full", "disk", untilFull.map { "disk space may reach the minimum in \(Self.hours($0))" } ?? "disk filling", untilFull.map { Said("room.disk.filling", .seconds(max(0, $0))) } ?? Said("room.disk.filling.soon")),
            ("wait", "disk", "disk slow to answer, \(Int(smooth["wait"] ?? 0)) ms each time", Said("room.disk.slow", .count(Int(smooth["wait"] ?? 0)))),
            ("files", "limits", "close to the macOS limit on open files", Said("room.files")),
            ("processes", "limits", "close to the macOS limit on processes", Said("room.processes")),
            ("power", "power", "Low Power Mode is on", Said("room.power")),
        ]
        var worst = words.filter { level($0.0) > 0 }.enumerated().sorted { (level($0.element.0), -$0.offset) > (level($1.element.0), -$1.offset) }.map(\.element)
        var kinds: Set<String> = []; worst = worst.filter { kinds.insert($0.1).inserted }     // one reason of each kind
        let top = words.map { level($0.0) }.max() ?? 0
        let all = worst.map { w in var r = instead(w.0, w.1) ?? .init(what: w.1, text: w.2, said: w.3); if level(w.0) == 2 { r.severe = true }; return r }
        var reasons = Array(all.prefix(2)), more = Array(all.dropFirst(2))
        var a: Room.Answer = top == 2 ? .no : top == 1 ? .tight : .yes
        // Anything better than no needs the two readings that matter most. Without them the answer is not known, whatever else is fine.
        let missing: Room.Reason? = raw.pressure == nil ? .init(what: "memory", text: "memory pressure could not be read", said: Said("room.memory.unread"))
            : cpu == nil ? .init(what: "processor", text: "processor use could not be read", said: Said("room.processor.unread"))
            : queue == nil ? .init(what: "processor", text: "how many jobs wait for the processor could not be read", said: Said("room.load.unread")) : nil
        if a != .no, let missing { a = .unknown; more = reasons + more; reasons = [missing] }
        if a != answer { answer = a; since = now }
        var room = Room(answer: a, reasons: reasons, since: since); room.more = more.isEmpty ? nil : more; return room
    }
    /// A verdict is kept for a while after its cause has gone or can no longer be read. Then the old cause is not said as if it were still so.
    private func instead(_ rule: String, _ kind: String) -> Room.Reason? {
        let m = marks[rule]; if rule == "memory" || m?.missingSince != nil && ["queue", "battery"].contains(rule) { return nil }      // these have words of their own above
        let name = ["swap": "swapping", "processor": "processor use", "limits": "open files and processes"][kind] ?? kind
        if m?.missingSince != nil { return .init(what: kind, text: "no current reading for \(name)", said: Said("room.noReading.\(kind)")) }
        return m?.calmSince == nil ? nil : kind == "simulator" ? .init(what: kind, text: "a simulator has just started, checking for a minute", said: Said("room.simulator.started")) : .init(what: kind, text: "\(name) better now, checking for a minute", said: Said("room.better.\(kind)"))
    }
    static func hours(_ s: TimeInterval) -> String { s < 60 ? "under a minute" : s < 5400 ? "\(Int(s / 60)) min" : "\(Int((s / 3600).rounded())) h" }

    private func level(_ k: String) -> Int { marks[k]?.level ?? 0 }
    private mutating func ease(_ k: String, _ v: Double?, _ every: TimeInterval) -> Double? {
        guard let v else { return nil }
        // The first few looks are averaged evenly, so one burst right after a start or a wake does not decide.
        let count = (seen[k] ?? 0) + 1; seen[k] = count
        let w = max(1 - exp(-max(1, every) / Self.settle), 1 / Double(count)), n = smooth[k].map { $0 + (v - $0) * w } ?? v
        smooth[k] = n; return n
    }
    private mutating func rule(_ k: String, _ now: Date, _ v: Double?, at tight: Double, _ no: Double, below calmTight: Double, _ calmNo: Double, urgent: Bool = false) {
        var m = marks[k] ?? Mark(); defer { marks[k] = m }
        guard let v else {   // not read: keep the last verdict for two minutes, then stop claiming it
            let from = m.missingSince ?? now; m.missingSince = from; m.rising = 0; m.calmSince = nil      // a quiet minute has to be seen, all of it
            if now.timeIntervalSince(from) >= Self.missingFor { m.level = 0 }; return
        }
        m.missingSince = nil
        let up = v >= no ? 2 : v >= tight ? 1 : 0, down = v >= calmNo ? 2 : v >= calmTight ? 1 : 0
        if up > m.level {
            m.calmSince = nil; m.rising += 1
            if urgent || !started || m.rising >= 2 { m.level = up; m.rising = 0 }
        } else if min(down, m.level) < m.level {
            m.rising = 0; let from = m.calmSince ?? now; m.calmSince = from
            if now.timeIntervalSince(from) >= Self.calm { m.level = down; m.calmSince = nil }
        } else { m.rising = 0; m.calmSince = nil }
    }
}
