import Foundation
import HelperCore

/// Whether facts.json still says all that a reader has to know at once, told from the readings themselves: nothing is encoded and nothing is cleaned for it.
/// It goes by the rules of `FactsWord`. What may move there is evened out here, and any other difference, also in a field this does not know, means that the file is worked out again.
struct FactsLook: Sendable {
    private var even: FleetSnapshot, figures: [Double] = [], steps: [Double] = [], words: [String] = []
    let times: [Date]
    private static let then = Date(timeIntervalSince1970: 0)

    init(_ f: FleetSnapshot) {
        even = f; times = Self.times(f.macs.first { $0.id == f.me }); var f = f
        for i in f.macs.indices { evenOut(&f.macs[i]) }
        for i in f.accounts.indices { Self.evenOut(&f.accounts[i]) }
        even = f
    }
    /// When this Mac was looked at, and when each thing that agents may ask about was: `CanCheck.counts` goes by these.
    static func times(_ me: MacSnapshot?) -> [Date] { me.map { [$0.takenAt] + ($0.can ?? []).map(\.at) } ?? [] }
    /// Nothing in `new` that somebody who reads the file made from this one would have to know at once.
    func covers(_ new: FactsLook) -> Bool {
        figures.count == new.figures.count && words == new.words && zip(zip(figures, new.figures), steps).allSatisfy { abs($0.0 - $0.1) < $1 } && even == new.even
    }

    private mutating func take(_ v: inout Double, _ step: Double) { figures.append(v); steps.append(step); v = 0 }
    private mutating func take(_ v: inout Double?, _ step: Double) { if let x = v { figures.append(x); steps.append(step); v = 0 } }
    private mutating func take(_ v: inout Int64?, _ step: Double) { if let x = v { figures.append(Double(x)); steps.append(step); v = 0 } }
    private static func zero<T: Numeric>(_ v: inout T?) { if v != nil { v = 0 } }
    private static func pass(_ d: inout Date?) { if d != nil { d = then } }
    private static func bare(_ s: inout String) { if s.utf8.contains(where: { (48...57).contains($0) || $0 == 46 }) { s = String(decoding: s.utf8.filter { !(48...57).contains($0) && $0 != 46 }, as: UTF8.self) } }

    private mutating func evenOut(_ m: inout MacSnapshot) {
        words.append(m.host?.busyWord ?? ""); m.takenAt = Self.then; m.setup = nil; m.speeds = nil; m.blocked = nil      // none of these three is in the file
        if var h = m.host {
            take(&h.cpuPercent, 25); h.load1 = 0; take(&h.memoryUsedPercent, 10); Self.zero(&h.ownerIdleSeconds)
            if var r = h.readings {
                r.at = Self.then; r.everySeconds = nil; r.others = nil; r.leftBehind = nil; Self.pass(&r.diskFullAt)
                take(&r.performanceCorePercent, 25); Self.zero(&r.efficiencyCorePercent); take(&r.gpuPercent, 25); Self.zero(&r.gpuMemoryBytes); take(&r.memoryFreePercent, 10); Self.zero(&r.swapBytesPerSecond); Self.zero(&r.memoryAvailableBytes)
                take(&r.swapUsedBytes, 1e9); Self.zero(&r.compressedBytes); take(&r.temperatureC, 10); Self.zero(&r.diskWaitMS); Self.zero(&r.diskBytesPerSecond); take(&r.openFilesPercent, 10); take(&r.processesPercent, 10)
                if var room = r.room { func even(_ x: inout Room.Reason) { Self.bare(&x.text); x.said = x.said.map(Self.bare) }; for i in room.reasons.indices { even(&room.reasons[i]) }; if room.more != nil { for i in room.more!.indices { even(&room.more![i]) } }; r.room = room }
                h.readings = r
            }
            m.host = h
        }
        for i in m.agents.indices {
            m.agents[i].cpuPercent = 0; m.agents[i].checkout = nil; guard var l = m.agents[i].load else { continue }
            take(&l.memoryBytes, 4e9); take(&l.gpuPercent, 25); Self.zero(&l.diskBytesPerSecond); l.processes = 0; Self.zero(&l.quietSeconds); if l.mostly != nil { l.mostly = "" }; m.agents[i].load = l
        }
        for i in m.drives.indices {
            words.append(m.drives[i].knownSpare.map { $0 < 0 ? "low" : $0 == 0 ? "floor" : "ok" } ?? "unknown")
            figures.append(Double(m.drives[i].freeBytes)); steps.append(1e9); m.drives[i].freeBytes = 0
        }
        Self.zero(&m.network.connectionSpeed)
        if var a = m.awake {
            a.otherHolders = []
            if var r = a.report { words.append(r.others.map { $0.isEmpty ? "none" : $0.contains { $0.display } ? "display" : "mac" } ?? "unknown"); r.at = Self.then; if r.others != nil { r.others = [] }; a.report = r }
            m.awake = a
        }
        if var s = m.storage {
            for i in s.stores.indices { s.stores[i].bytes = 0; s.stores[i].files = 0 }
            m.storage = s
        }
        if var p = m.proxy {
            Self.pass(&p.takenAt)
            if var r = p.vpn?.returned { r.at = Self.then; r.bytes = 0; r.count = 0; p.vpn!.returned = r }
            m.proxy = p
        }
        for i in m.accounts.indices { Self.evenOut(&m.accounts[i]) }
        if m.can != nil { for i in m.can!.indices { m.can![i].at = Self.then; Self.bare(&m.can![i].why) } }
        if let d = m.desk { m.desk = NeedDesk(source: "", state: d.state, at: d.at.map { _ in Self.then }) }
    }
    private static func evenOut(_ a: inout AccountUsage) {
        pass(&a.limits.at); pass(&a.permissionAt)
        for i in a.forecasts.indices { pass(&a.forecasts[i].earliest); pass(&a.forecasts[i].latest); bare(&a.forecasts[i].note) }
    }
    private static func bare(_ s: Said) -> Said {
        var s = s; s.values = s.values.map { switch $0 { case .percent: .percent(0); case .decimal: .decimal(0); case .count: .count(0); case .bytes: .bytes(0); default: $0 } }; return s
    }
}
private extension Optional where Wrapped == NetworkInfo {
    var connectionSpeed: Double? { get { self?.connection?.linkMbps } set { self?.connection?.linkMbps = newValue } }
}
