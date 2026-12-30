import Foundation

/// Unix seconds, including fractions, so two reads in the same second can be told apart.
public struct LivePoint: Codable, Equatable, Sendable {
    public var at: Double
    public var cpu, memory, gpu: Int?
    public var working: Int?
    public var step: Int?         // expected spacing for a live sample, nil on the ordinary beat
    public var down, up: Int?     // bytes per second on the physical interface
    /// Only for whoever asked for the sensors, and only of the last five minutes: degrees Celsius and watts to one decimal, bytes per second on the drives.
    /// The first three are on the points they were read with, `LiveStats.sensorLooks` apart, and are never repeated on those between.
    public var cpuC, gpuC, watts: Double?, read, write: Int?
    public mutating func take(_ s: LiveStats?) { let new = s?.sensorsAt == s?.at ? s : nil; cpuC = new?.celsius(.cpu); gpuC = new?.celsius(.gpu); watts = new?.watts; read = s?.diskRead; write = s?.diskWrite }
    fileprivate var isSound: Bool { [cpuC, gpuC].allSatisfy { $0.map { (-50.0...200).contains($0) } ?? true } && (watts.map { (0.0...5000).contains($0) } ?? true) && [read, write].allSatisfy { ($0 ?? 0) >= 0 } }
    public init(at: Date, cpu: Double?, memory: Double?, gpu: Double?, working: Int?) {
        func percent(_ v: Double?) -> Int? { v.flatMap { $0.isFinite ? Int(min(100, max(0, $0)).rounded()) : nil } }
        self.at = (at.timeIntervalSince1970 * 1000).rounded() / 1000
        self.cpu = percent(cpu); self.memory = percent(memory); self.gpu = percent(gpu); self.working = working
    }
}

public struct LiveDetail: Codable, Equatable, Sendable {
    public struct Work: Codable, Equatable, Sendable {
        public var tool: String, program: String?, run: String?
        public init(_ a: AgentRun) {
            run = Text.shortHash(a.id)
            tool = Text.safe(a.product ?? a.tool, max: 32)
            program = a.load?.mostly.map { Text.safe($0, max: 32) }
        }
    }
    /// Free space in steps of 100 MB, so a drive that is written to a little is not news each time.
    public struct Drive: Codable, Equatable, Sendable {
        public var id: String, free: Int64
        public init(id: String, free: Int64) { self.id = id; self.free = free / 100_000_000 * 100_000_000 }
    }
    public var work: [Work]?, connection: Connection?, drives: [Drive]?
    /// Every agent of this look, for the helper that took it. Never sent: `work` names eight at most, and Watch has a list of its own (`WatchPart`).
    public var runs: [AgentRun]?
    enum CodingKeys: String, CodingKey { case work, connection, drives }
    public static func == (a: Self, b: Self) -> Bool { a.work == b.work && a.connection == b.connection && a.drives == b.drives }
    public init(_ runs: [AgentRun]?, connection: Connection?, drives: [Drive]? = nil) {
        work = runs.map { Array($0.lazy.filter(\.isWorking).prefix(8)).map(Work.init) }
        self.connection = connection; self.drives = drives; self.runs = runs
    }
}

/// Which chat each agent has open: `AgentRun.id` to `RunFact.run`. Only where the tool itself says so, from the ordinary look at the agents. An agent that is not in it has a chat nobody knows.
public protocol OpenChats: Sendable { func openChats() async -> [String: String] }

/// A short look at local counters only. No network or chat probes, and no drive is asked: macOS already knows how full those here are.
public protocol LiveReading: Sendable {
    func live(known: [AgentRun]?, drives: [DriveInfo]?) async -> (LivePoint, LiveDetail)
}
/// One connection to another Mac that stays open while somebody looks. `take` gets what is new, as it comes, by that Mac's clock.
/// It goes on until it is cancelled, and throws when the connection ends or is silent.
public protocol LiveFollowing: Sendable {
    func follow(peer: String, after: Double?, take: @escaping @Sendable (LiveWindow) async -> Void) async throws
    /// `look` says at any moment what somebody here looks at beside the ordinary readings. A Mac with an older version sends none.
    func follow(peer: String, after: Double?, look: @escaping @Sendable () async -> LiveLook, take: @escaping @Sendable (LiveWindow) async -> Void) async throws
}
public extension LiveFollowing {
    func follow(peer: String, after: Double?, look: @escaping @Sendable () async -> LiveLook, take: @escaping @Sendable (LiveWindow) async -> Void) async throws { try await follow(peer: peer, after: after, take: take) }
}

/// What the Mac that looks says over the line to the one it follows. Said again after each reading, because what was wanted runs out there.
public enum LiveWord {
    public static let noSensors = "no-sensors", lasts = 20.0
    /// Nobody looks any more. The other end lets go at once instead of finding out. An older version there does nothing with it, and ends with its input.
    public static let stop = "stop"
    /// One line says all that is looked at: `sensors`, `sensors programs`, `sensors programs fresh`, with `watch` at the end or that alone, or `no-sensors`.
    public static func line(_ l: LiveLook) -> String { l.isDisjoint(with: [.sensors, .watch]) ? noSensors : l.words.joined(separator: " ") }
    /// nil for a line that is not about this.
    public static func look(_ line: String) -> LiveLook? { if line == noSensors { return [] }; let l = LiveLook(words: line.split(separator: " ").map(String.init)); return l.isDisjoint(with: [.sensors, .watch]) ? nil : l }
}

/// First reply contains the window. Later replies omit earlier points and unchanged detail.
public struct LiveWindow: Codable, Equatable, Sendable {
    public static let capacity = 320, seconds = 600.0, sensorSeconds = 300.0, maxBytes = 48 * 1024
    public var mac: String
    public private(set) var points: [LivePoint] = []
    public private(set) var detail: LiveDetail?
    public private(set) var changedAt: Double?
    /// The newest look at the sensors, only for whoever asked for it. nil: not asked, or an older version there.
    public var stats: LiveStats?
    /// True for whoever asked for the sensors of a Mac whose version has none to give. Its other readings go on.
    public var noSensors: Bool?
    /// Agents, tokens, needs and events, only for whoever watches this Mac.
    public var watch: WatchPart?
    /// True for whoever asked for that of a Mac whose version has none to give. Its other readings go on.
    public var noWatch: Bool?
    public var every = 2, stale = false
    public var spacing: [Double]?
    public var reset: Bool?, retryAfter: Int?, lastKnownAt: Double?
    /// The sender's own clock as it sent this, only on the connection between two Macs. Their clocks can be seconds apart.
    public var sentAt: Double?
    /// The same moment by the sender's clock that nobody can set and that goes on in sleep. With it a line that comes late is not taken for a clock that was set.
    public var sentUp: Double?
    public init(mac: String) { self.mac = mac }
    /// The time of day, and a clock that nobody can set and that goes on in sleep.
    public static func clocks() -> (wall: Double, steady: Double) { (Date().timeIntervalSince1970, Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9) }
    /// Whether what another Mac sent can be used at all.
    public var isSound: Bool {
        let times = 0.0...253402300799
        return points.count <= Self.capacity && (2...8).contains(every) && (detail?.work?.count ?? 0) <= 8 && (detail?.drives?.count ?? 0) <= 8 && stats?.isSound ?? true && watch?.isSound ?? true
            && ([lastKnownAt, changedAt, sentAt, sentUp].compactMap { $0 } + points.map(\.at)).allSatisfy(times.contains) && points.allSatisfy(\.isSound)
    }
    /// The sensors that were read with the newest reading. They get its time, so that both are news together.
    public mutating func take(_ s: LiveStats) {
        guard !points.isEmpty else { return }
        points[points.count - 1].take(s); add(s)
    }
    private mutating func add(_ s: LiveStats) { if stats == nil { stats = s } else { stats?.take(s) } }
    /// Whether a reader with this window has to ask for all parts, because one of them never came or was let go.
    public func lacks(_ look: LiveLook) -> Bool { look.contains(.sensors) && stats?.lacks(look) ?? true }
    /// The same without the sensors: for a reader that did not ask, and when nobody looks at them any more.
    public mutating func dropSensors() {
        stats = nil; noSensors = nil
        for i in points.indices where points[i].cpuC != nil || points[i].gpuC != nil || points[i].watts != nil || points[i].read != nil || points[i].write != nil { points[i].take(nil) }
    }
    public var cursor: Double? { points.last?.at }

    public mutating func add(_ p: LivePoint, detail new: LiveDetail? = nil) {
        if let cursor {
            if p.at == cursor { return }
            if p.at < cursor { let kept = watch; self = Self(mac: mac); watch = kept }
        }
        lastKnownAt = nil
        if let new, new != detail { detail = new; changedAt = p.at }
        points.append(p)
        let expired = points.prefix { $0.at < p.at - Self.seconds }.count
        points.removeFirst(max(expired, points.count - Self.capacity))
    }

    /// The same readings by a clock that is `seconds` ahead of this one.
    public func moved(by seconds: Double) -> Self {
        func to(_ at: Double) -> Double { ((at + seconds) * 1000).rounded() / 1000 }
        var out = self; out.points = points.map { var p = $0; p.at = to(p.at); return p }
        out.changedAt = changedAt.map(to); out.lastKnownAt = lastKnownAt.map(to); out.stats?.move(to); return out
    }

    public mutating func merge(_ more: LiveWindow) {
        guard more.mac == mac else { return }
        if more.reset == true || more.lastKnownAt != nil || (more.cursor ?? .infinity) < (cursor ?? -.infinity) {
            let kept = watch; self = Self(mac: mac); watch = kept          // it has a mark of its own, which no clock changes
        }
        for p in more.points where p.at > (cursor ?? -.infinity) { add(p) }
        lastKnownAt = more.lastKnownAt; retryAfter = more.retryAfter
        if let d = more.detail, d != detail { detail = d; changedAt = more.changedAt }
        if let s = more.stats { add(s); noSensors = nil } else if more.noSensors == true { noSensors = true }
        if let w = more.watch { watch = WatchPart.joined(watch, w); noWatch = nil } else if more.noWatch == true { noWatch = true }
        every = more.every; stale = more.stale; spacing = more.spacing
    }

    /// `fresh`: every part of the sensors, whatever was sent before.
    public func since(_ after: Double?, now: Double, fresh: Bool = false) -> Self {
        var out = self
        out.points.removeAll { $0.at < now - Self.seconds }
        if out.points.isEmpty {
            out.lastKnownAt = cursor ?? lastKnownAt
            out.detail = nil; out.changedAt = nil
        }
        let gaps: [Double] = zip(out.points, out.points.dropFirst()).map { a, b in
            ((b.at - a.at) * 10).rounded() / 10
        }
        if let lo = gaps.min(), let hi = gaps.max() { out.spacing = [lo, hi] } else { out.spacing = nil }
        // Each part of the sensors is said once for each time it was read, and one from before somebody last looked is not news.
        for i in out.points.indices where out.points[i].at < now - Self.sensorSeconds { out.points[i].take(nil) }
        if let s = stats {
            if abs(now - s.at) > 20 { out.stats = nil } else if !fresh, let after, after <= (cursor ?? 0) { out.stats = s.at <= after ? nil : s.since(after) }
        }
        // A future cursor belongs to the clock before it was corrected. Send the whole new window.
        if let after, let cursor, after > cursor { out.reset = true }
        else if let after {
            out.points.removeAll { $0.at <= after }
            if let changedAt, changedAt <= after { out.detail = nil; out.changedAt = nil }
        }
        return out
    }
}
