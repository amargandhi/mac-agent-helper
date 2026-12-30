import Foundation
import HelperCore

/// `MacAgentHelper show macs <mac>`: everything read of one Mac, so an agent can judge its own job. Nothing is measured for it. What is not there says why.
/// Left out on purpose: accounts, addresses, chat titles, chat text and what programs were started with.
struct MacFull: Codable, Sendable {
    struct Verdict: Codable, Sendable { var answer: String, reasons: [Why], since: Date? = nil, stoodSeconds: Int? = nil, overloaded: Bool? = nil, overloadedBy: String? = nil }
    struct Why: Codable, Sendable, Equatable { var what: String, code: String? = nil, text: String, severe: Bool }
    /// `state`: live, stale or none. `everySeconds`: how long lay between the last two looks.
    struct Read: Codable, Sendable { var state: String, at: Date? = nil, ageSeconds: Int? = nil, everySeconds: Double? = nil }
    /// `why`: unavailable (macOS did not give it), warming_up (it needs a second look, or more time), stale (it is from before), not_read (nobody looks at it now, or that Mac has an older version).
    struct Missing: Codable, Sendable, Equatable { var what: String, why: String }
    struct Hardware: Codable, Sendable { var chip: String? = nil, model: String? = nil, modelCode: String? = nil, os: String? = nil, cores: Int? = nil, performanceCores: Int? = nil, efficiencyCores: Int? = nil, memoryBytes: Int64? = nil }
    struct CPU: Codable, Sendable { var wholePercent: Double? = nil, performancePercent: Double? = nil, efficiencyPercent: Double? = nil, load: Double? = nil, loadPerCore: Double? = nil }
    struct Memory: Codable, Sendable { var totalBytes: Int64? = nil, availableBytes: Int64? = nil, availableIsEstimate = true, usedPercent: Double? = nil, pressure: String? = nil, compressedBytes: Int64? = nil, swapUsedBytes: Int64? = nil, swapBytesPerSecond: Double? = nil }
    struct GPU: Codable, Sendable { var percent: Double? = nil, memoryBytes: Int64? = nil }
    /// `usableBytes`: above the minimum, and 0 when it is under it.
    struct Disk: Codable, Sendable { var freeBytes: Int64? = nil, minimumBytes: Int64? = nil, usableBytes: Int64? = nil, belowMinimumBytes: Int64? = nil, totalBytes: Int64? = nil, minimumReachedAt: Date? = nil, isFilling: Bool? = nil, waitMS: Double? = nil, bytesPerSecond: Double? = nil }
    struct Power: Codable, Sendable { var onBattery: Bool? = nil, batteryPercent: Int? = nil, lowPowerMode: Bool? = nil }
    struct Heat: Codable, Sendable { var state: String? = nil, temperatureC: Double? = nil }
    struct Network: Codable, Sendable { var online: Bool? = nil, kind: String? = nil, signal: String? = nil, vpn: Bool? = nil }
    struct Limits: Codable, Sendable { var openFilesPercent: Double? = nil, processesPercent: Double? = nil }
    /// What one agent, or another program, uses. `shared`: it runs in one program with another chat, so its own use cannot be told.
    struct Use: Codable, Sendable { var name: String, kind: String, project: String? = nil, state: String? = nil, cpuPercent: Double? = nil, memoryBytes: Int64? = nil, gpuPercent: Double? = nil, programs: Int? = nil, mostly: String? = nil, shared: Bool? = nil }

    var id: String, title: String, verdict: Verdict, read: Read, missing: [Missing], hardware: Hardware, cpu: CPU, memory: Memory, gpu: GPU, disk: Disk
    var heat: Heat, power: Power, network: Network, limits: Limits, simulators: Int?, simulatorStarting: Bool?, agents: [Use], programs: [Use]

    /// `began`: when this answer began, where the helper keeps count of it itself.
    init(_ m: MacSnapshot, began: Date? = nil, now: Date = Date()) {
        let h = m.host, r = h?.readings, live = m.state == .live, ready = m.readiness, d = m.drives.startupDisk, s = m.spec
        id = m.id; title = Plain.mac(m.title, m.id)
        let since = ready.since ?? began
        let why: [Why] = (ready.reasons + ready.more).map { Why(what: $0.what, code: $0.said?.code, text: Text.safe($0.text, max: 120), severe: $0.severe == true) }
        let stood: Int? = since.map { max(0, Int(now.timeIntervalSince($0))) }
        verdict = Verdict(answer: ready.answer.rawValue, reasons: why, since: since, stoodSeconds: stood, overloaded: live ? h?.isOverloaded : nil, overloadedBy: live ? m.overloadedBy : nil)
        let taken: Date? = m.takenAt.timeIntervalSince1970 > 0 ? m.takenAt : nil, at: Date? = r?.at ?? taken
        let age: Double? = at.map { max(0, now.timeIntervalSince($0)) }, isOld: Bool = !live || (age ?? .infinity) > 150
        read = Read(state: h == nil ? "none" : isOld ? "stale" : "live", at: at, ageSeconds: age.map { Int($0) }, everySeconds: r?.everySeconds)
        func words(_ v: String?, _ max: Int) -> String? { guard let v, !v.isEmpty else { return nil }; return Text.safe(v, max: max) }
        hardware = Hardware(chip: words(s?.chip, 60), model: words(m.model, 40), modelCode: words(m.modelCode ?? s?.modelCode, 40), os: words(m.osVersion, 30) ?? words(s?.os, 30),
                            cores: h?.cores ?? s?.cores, performanceCores: r?.performanceCores, efficiencyCores: r?.efficiencyCores, memoryBytes: s?.memoryBytes)
        let load = h?.knownLoad
        let perCore: Double? = if let h, let load { Self.round(load / Double(max(1, h.cores)), 100) } else { nil }
        cpu = CPU(wholePercent: h?.knownCPU, performancePercent: r?.performanceCorePercent, efficiencyPercent: r?.efficiencyCorePercent, load: load.map { Self.round($0, 100) }, loadPerCore: perCore)
        let pressure: String? = if let p = h?.memoryPressure, ["normal", "warning", "critical"].contains(p) { p } else { nil }
        memory = Memory(totalBytes: s?.memoryBytes, availableBytes: r?.memoryAvailableBytes, usedPercent: h?.knownMemoryUsed, pressure: pressure, compressedBytes: r?.compressedBytes, swapUsedBytes: r?.swapUsedBytes, swapBytesPerSecond: r?.swapBytesPerSecond)
        gpu = .init(percent: r?.gpuPercent, memoryBytes: r?.gpuMemoryBytes)
        let spare: Int64? = d?.knownSpare, filling: Bool? = r?.diskFullAt != nil ? true : r?.diskWatched == true ? false : nil
        let below: Int64? = if let spare, spare < 0 { -spare } else { nil }
        let total: Int64? = if let d, d.spaceKnown != false { d.totalBytes } else { nil }
        disk = Disk(freeBytes: d?.knownFree, minimumBytes: d?.keepFreeBytes, usableBytes: spare.map { max(0, $0) }, belowMinimumBytes: below, totalBytes: total, minimumReachedAt: r?.diskFullAt, isFilling: filling, waitMS: r?.diskWaitMS, bytesPerSecond: r?.diskBytesPerSecond)
        heat = .init(state: r?.heat, temperatureC: r?.temperatureC)
        power = .init(onBattery: h?.knownOnBattery, batteryPercent: h?.knownOnBattery == nil ? nil : h?.batteryPercent, lowPowerMode: r?.lowPower)
        let c = m.network?.connection, kind: String? = c?.kind.rawValue ?? words(m.network?.interface, 20)
        network = Network(online: m.network?.online, kind: kind, signal: c?.signal?.rawValue, vpn: m.network?.vpnActive)
        limits = .init(openFilesPercent: r?.openFilesPercent, processesPercent: r?.processesPercent)
        simulators = r?.simulators; simulatorStarting = r.map { live && $0.isSimulatorStarting(at: now) }
        let heaviest = m.agents.sorted { Self.weight($0.cpuPercent, $0.load?.memoryBytes) > Self.weight($1.cpuPercent, $1.load?.memoryBytes) }
        agents = heaviest.map { a -> Use in
            let l = a.load, state = a.isWorking ? "working" : l?.waiting == true ? "waiting" : a.busy ? "quiet" : "idle"
            return Use(name: Plain.name(a.product ?? a.tool, max: 40) ?? "agent", kind: "agent", project: Plain.word(a.project, max: 60), state: state, cpuPercent: l == nil ? nil : a.cpuPercent,
                       memoryBytes: l?.memoryBytes, gpuPercent: l?.gpuPercent, programs: l?.processes, mostly: Plain.word(l?.mostly, max: 40), shared: l == nil ? true : nil)
        }
        let others: [Use] = (r?.others ?? []).map { o -> Use in Use(name: Plain.name(o.name, max: 40) ?? "a program", kind: "program", cpuPercent: o.cpuKnown == false ? nil : o.cpuPercent, memoryBytes: o.memoryBytes, gpuPercent: o.gpuPercent, programs: o.processes) }
        let left: [Use] = (r?.leftBehind ?? []).map { o -> Use in Use(name: Plain.name(o.name, max: 40) ?? "a program", kind: "left_behind", project: Plain.word(o.project, max: 60), cpuPercent: o.cpuPercent, memoryBytes: o.memoryBytes) }
        programs = others + left
        missing = []; missing = gaps(m, isOld: isOld)
    }
    private static func round(_ v: Double, _ by: Double) -> Double { (v * by).rounded() / by }
    private static func weight(_ cpu: Double, _ mem: Int64?) -> Double { cpu / 100 + Double(mem ?? 0) / 4e9 }

    private func gaps(_ m: MacSnapshot, isOld: Bool) -> [Missing] {
        guard let h = m.host else { return [.init(what: "all", why: m.state == .live ? "warming_up" : "not_read")] }
        let r = h.readings, unread = Set(r?.unread ?? []), warming = r?.warming == true
        // An older version sends none of the newer fields, so nobody here can say what macOS gave it.
        let isEarlier = r == nil || r?.performanceCores == nil && r?.memoryAvailableBytes == nil && r?.everySeconds == nil && r?.warming == nil
        var out: [Missing] = isOld ? [.init(what: "current readings", why: "stale")] : []
        func need(_ what: String, _ isThere: Bool, rate: Bool = false, failed: [String] = [], _ why: String? = nil) {
            guard !isThere else { return }
            out.append(.init(what: what, why: why ?? (r == nil ? "not_read" : !unread.isDisjoint(with: failed) ? "unavailable" : rate && warming ? "warming_up" : "unavailable")))
        }
        need("processor use", cpu.wholePercent != nil, rate: true)
        need("performance core use", cpu.performancePercent != nil, rate: true, failed: ["cores", "core kinds"]); need("efficiency core use", cpu.efficiencyPercent != nil, rate: true, failed: ["cores", "core kinds"])
        need("core counts", hardware.performanceCores != nil, isEarlier ? "not_read" : nil)
        need("load", cpu.load != nil); need("memory pressure", memory.pressure != nil); need("memory in total", memory.totalBytes != nil, "not_read"); need("chip", hardware.chip != nil, "not_read")
        need("available memory", memory.availableBytes != nil, isEarlier ? "not_read" : nil); need("compressed memory", memory.compressedBytes != nil); need("swap in use", memory.swapUsedBytes != nil)
        need("swap rate", memory.swapBytesPerSecond != nil, rate: true, failed: ["swap"])
        need("graphics use", gpu.percent != nil); need("graphics memory", gpu.memoryBytes != nil)
        need("startup disk space", disk.freeBytes != nil, m.drives.isEmpty ? "warming_up" : nil)
        // No date from a disk that was watched long enough means that it is not filling.
        need("disk forecast", disk.isFilling != nil, r?.diskWatched == false ? "warming_up" : "not_read")
        need("disk wait", disk.waitMS != nil, rate: true, failed: ["disk wait"]); need("disk rate", disk.bytesPerSecond != nil, rate: true, failed: ["disk wait"])
        need("heat", heat.state != nil); need("temperature", heat.temperatureC != nil, "not_read"); need("Low Power Mode", power.lowPowerMode != nil); need("battery", power.onBattery != nil)
        need("connection", network.online != nil, "not_read"); need("open file limit", limits.openFilesPercent != nil); need("process limit", limits.processesPercent != nil)
        need("programs", !unread.contains("programs"), warming ? "warming_up" : "stale"); need("simulators", simulators != nil, unread.contains("programs") ? warming ? "warming_up" : "stale" : nil)
        if m.still?.contains(where: { $0.part == "agents" }) == true { out.append(.init(what: "agents", why: "stale")) }
        return out
    }
}

extension Say {
    /// The readings of one Mac in short lines, whole: nobody has to ask twice about it. Who uses what follows in `breakdown`.
    static func full(_ x: MacFull, now: Date = Date()) -> [String] {
        func p(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "unknown" }
        func b(_ v: Int64?) -> String { v.map { Text.bytes($0) } ?? "unknown" }
        func each(_ v: Double?) -> String { v.map { "\(Int($0 / 1e6)) MB/s" } ?? "unknown" }
        func dec(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "unknown" }
        let v = x.verdict
        var out: [String] = v.reasons.map { r -> String in
            let code = r.code.map { " (\($0))" } ?? ""; return "  Reason\(r.severe ? ", decides" : ""): \(r.text)\(code)."
        }
        if let s = v.stoodSeconds { out.append("This answer has stood for \(span(s)).") }
        guard x.read.state != "none" else { return out + missing(x) }
        let age: String = x.read.ageSeconds.map { "\(span($0)) old" } ?? "of an unknown age", then = x.read.state == "stale" ? ", so this was then and not now" : "", every: String = x.read.everySeconds.map { ". Read every \(Int($0)) s" } ?? ""
        out.append("Readings are \(age)\(then)\(every).")
        let h = x.hardware
        var kinds: [String] = []; if let n = h.performanceCores { kinds.append("\(n) performance") }; if let n = h.efficiencyCores { kinds.append("\(n) efficiency") }
        var made: [String] = [h.chip ?? h.model ?? "Chip unknown"]
        if let n = h.cores { made.append("\(n) cores" + (kinds.isEmpty ? "" : " (\(kinds.joined(separator: ", ")))")) }
        if let n = h.memoryBytes { made.append("\(Text.bytes(n)) memory") }
        if let o = h.os { made.append(o) }
        out.append(made.joined(separator: ", ") + ".")
        out.append("Processor \(p(x.cpu.wholePercent)), performance cores \(p(x.cpu.performancePercent)), efficiency cores \(p(x.cpu.efficiencyPercent)). Load \(dec(x.cpu.load)), \(dec(x.cpu.loadPerCore)) for every core.")
        let mem = x.memory
        out.append("Memory: about \(b(mem.availableBytes)) available (estimate), pressure \(mem.pressure ?? "unknown"), compressed \(b(mem.compressedBytes)), swap used \(b(mem.swapUsedBytes)), swapping \(each(mem.swapBytesPerSecond)).")
        out.append("GPU \(p(x.gpu.percent)), GPU memory \(b(x.gpu.memoryBytes)). It never changes the answer.")
        let d = x.disk, room: String = d.belowMinimumBytes.map { "\(Text.bytes($0)) below it" } ?? "\(b(d.usableBytes)) usable above it"
        let forecast: String = d.minimumReachedAt.map { "It may reach the minimum at \(clock($0, now: now))." } ?? (d.isFilling == false ? "It is not filling." : "Forecast unknown.")
        let wait: String = d.waitMS.map { "\(dec($0)) ms" } ?? "unknown"
        out.append("Startup disk: \(b(d.freeBytes)) free, minimum \(b(d.minimumBytes)), \(room). \(forecast) Wait \(wait), \(each(d.bytesPerSecond)) on all local drives.")
        let warm: String = x.heat.temperatureC.map { ", \(Int($0.rounded()))°C" } ?? "", battery: String = x.power.batteryPercent.map { ", \($0)%" } ?? ""
        let power: String = x.power.onBattery.map { $0 ? "On battery\(battery)" : "On mains power" } ?? "Power unknown", low: String = x.power.lowPowerMode.map { $0 ? "on" : "off" } ?? "unknown"
        out.append("Heat \(x.heat.state ?? "unknown")\(warm). \(power), Low Power Mode \(low).")
        let online: String = x.network.online.map { $0 ? "online" : "offline" } ?? "unknown", kind: String = x.network.kind.map { ", \($0)" } ?? "", signal: String = x.network.signal.map { ", \($0) signal" } ?? ""
        out.append("Connection \(online)\(kind)\(signal). Of what macOS allows: open files \(p(x.limits.openFilesPercent)), processes \(p(x.limits.processesPercent)).")
        return out + missing(x)
    }
    private static func missing(_ x: MacFull) -> [String] {
        [("stale", "Only from before"), ("unavailable", "Could not be read"), ("warming_up", "Not there yet, it needs another look"), ("not_read", "Not read now")].compactMap { why, words in
            let all = x.missing.filter { $0.why == why }.map(\.what); return all.isEmpty ? nil : "\(words): \(all.joined(separator: ", "))."
        }
    }
    static func span(_ s: Int) -> String { s < 90 ? "\(s) s" : s < 5400 ? "\(Int((Double(s) / 60).rounded())) min" : s < 172_800 ? "\(s / 3600) h" : "\(s / 86400) days" }
}
