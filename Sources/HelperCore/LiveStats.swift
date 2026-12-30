import Foundation

/// One look at the sensors, taken only while somebody watches: the question `live` with `sensors: true`. Everything a screen or a command needs is in here, rounded and in fixed units,
/// so that none of them reads or works out anything by itself. The line of the last minutes is in the points beside it (`LivePoint`).
/// Its parts are read at a pace of their own, as often as they change and as somebody sees them, and each says when. An answer has only the parts read since the last one:
/// a part without its moment is left out, and the reader keeps what it has (`take`). Cores, memory in use and drives come with every reading.
/// What is not known is nil, never 0, and named in `unread`. nil without its name there: this Mac has none, such as a battery in a Mac mini.
public struct LiveStats: Codable, Equatable, Sendable {
    /// Unix seconds by that Mac's clock, as in `LivePoint`.
    public var at: Double
    /// When the other parts were read, by the same clock. `factsAt`: when one of the facts last changed. nil: that part is not in here.
    public var factsAt, sensorsAt, programsAt: Double?
    public enum Part: CaseIterable, Sendable { case facts, sensors, programs }
    /// Temperatures, fans and watts are read with every second reading, the programs with every third. So all of it is slower on a Mac that has little to spare.
    public static let sensorLooks = 2, programLooks = 3
    /// How busy each core is, in percent, and which of them are performance cores.
    public var cores: [Int]?, performanceCores: [Bool]?
    public var performance, efficiency: Int?
    /// normal, warning or critical
    public var pressure: String?
    public var memoryBytes, memoryTotal, swapBytes, compressedBytes: Int64?
    public var temperatures: [Temperature]?
    /// Empty: this Mac has no fan.
    public var fans: [Fan]?
    /// normal, warm, hot or critical, as macOS says it
    public var heat: String?
    /// The whole Mac, in watts.
    public var watts: Double?
    /// Bytes per second on the drives inside and plugged into this Mac.
    public var diskRead, diskWrite: Int?
    /// The programs that use the most, largest first. Only those of this user can be measured. Empty: none uses anything worth a line.
    public var programs: [Program]?
    /// What all the rest uses together, in percent of one core: macOS itself and other users.
    public var others: Int?
    public var unread: [String] = []
    /// The words in `unread`. The temperatures go by their part.
    public enum Reading: String, CaseIterable, Sendable { case cores, pressure, memory, swap, cpu, gpu, ssd, battery, fans, heat, watts, drives, programs }
    public func isUnread(_ r: Reading) -> Bool { unread.contains(r.rawValue) }
    private static func part(_ word: String) -> Part? {
        switch Reading(rawValue: word) {
        case .pressure, .swap, .heat: .facts
        case .cpu, .gpu, .ssd, .battery, .fans, .watts: .sensors
        case .programs: .programs
        case .cores, .memory, .drives, nil: nil
        }
    }
    public func moment(_ p: Part) -> Double? { switch p { case .facts: factsAt; case .sensors: sensorsAt; case .programs: programsAt } }
    public mutating func drop(_ p: Part) {
        switch p {
        case .facts: factsAt = nil; performanceCores = nil; memoryTotal = nil; pressure = nil; swapBytes = nil; heat = nil
        case .sensors: sensorsAt = nil; temperatures = nil; fans = nil; watts = nil
        case .programs: programsAt = nil; programs = nil; others = nil
        }
        unread.removeAll { Self.part($0) == p }
    }
    /// A later look, whole or in parts. What it does not have stays as it was, with the moment it was read.
    public mutating func take(_ new: LiveStats) {
        var out = new
        for p in Part.allCases where new.moment(p) == nil && moment(p) != nil {
            switch p {
            case .facts: out.factsAt = factsAt; out.performanceCores = performanceCores; out.memoryTotal = memoryTotal; out.pressure = pressure; out.swapBytes = swapBytes; out.heat = heat
            case .sensors: out.sensorsAt = sensorsAt; out.temperatures = temperatures; out.fans = fans; out.watts = watts
            case .programs: out.programsAt = programsAt; out.programs = programs; out.others = others
            }
            out.unread += unread.filter { Self.part($0) == p }
        }
        self = out
    }
    /// Only what was read after that moment.
    public func since(_ after: Double) -> LiveStats { var out = self; for p in Part.allCases where moment(p).map({ $0 <= after }) ?? false { out.drop(p) }; return out }
    public func lacks(_ look: LiveLook) -> Bool { factsAt == nil || sensorsAt == nil || (look.contains(.programs) && programsAt == nil) }
    /// All of it at one moment.
    public mutating func move(to t: Double) { move { _ in t } }
    mutating func move(_ to: (Double) -> Double) { at = to(at); factsAt = factsAt.map(to); sensorsAt = sensorsAt.map(to); programsAt = programsAt.map(to) }

    public struct Temperature: Codable, Equatable, Sendable {
        public enum Part: String, Codable, Sendable, CaseIterable { case cpu, gpu, ssd, battery }
        /// A word, so that a part a newer version knows does not make the whole answer unreadable.
        public var what: String, c: Double
        public var part: Part? { Part(rawValue: what) }
        public init(_ part: Part, _ c: Double) { what = part.rawValue; self.c = c }
    }
    public struct Fan: Codable, Equatable, Sendable { public var rpm: Int, most: Int?
        public init(rpm: Int, most: Int?) { self.rpm = rpm; self.most = most } }
    /// `cpu` in percent of one core, as in Activity Monitor. `mostly`: the part of it that uses the most, when that has another name.
    public struct Program: Codable, Equatable, Sendable { public var name: String, mostly: String?, cpu: Int
        public init(name: String, mostly: String? = nil, cpu: Int) { self.name = name; self.mostly = mostly; self.cpu = cpu } }

    public init(at: Date) { self.at = (at.timeIntervalSince1970 * 1000).rounded() / 1000 }
    public func celsius(_ p: Temperature.Part) -> Double? { temperatures?.first { $0.part == p }?.c }
    public static let mostPrograms = 5

    /// Whether what another Mac sent can be shown at all.
    public var isSound: Bool {
        func fits(_ n: Int?) -> Bool { n.map { (0...100).contains($0) } ?? true }
        func counts(_ n: Int64?) -> Bool { n.map { $0 >= 0 } ?? true }
        return (0.0...253402300799).contains(at) && (cores?.count ?? 0) <= 256 && (cores ?? []).allSatisfy { fits($0) } && fits(performance) && fits(efficiency)
            && (performanceCores?.count ?? 0) <= 256 && [factsAt, sensorsAt, programsAt].allSatisfy { $0.map { (0.0...253402300799).contains($0) } ?? true }
            && unread.count <= 64 && unread.allSatisfy { $0.utf8.count <= 32 } && (temperatures?.count ?? 0) <= 16 && (temperatures ?? []).allSatisfy { (-50.0...200).contains($0.c) && $0.what.utf8.count <= 32 }
            && (fans?.count ?? 0) <= 16 && (fans ?? []).allSatisfy { (0...50_000).contains($0.rpm) } && (watts.map { (0.0...5000).contains($0) } ?? true)
            && [memoryBytes, memoryTotal, swapBytes, compressedBytes, diskRead.map(Int64.init), diskWrite.map(Int64.init)].allSatisfy(counts)
            && (programs?.count ?? 0) <= 16 && (programs ?? []).allSatisfy { $0.name.utf8.count <= 256 && ($0.mostly?.utf8.count ?? 0) <= 256 && (0...100_000).contains($0.cpu) } && (others.map { (0...100_000).contains($0) } ?? true)
    }
}

/// What somebody looks at beside the ordinary readings, and so what is read. `fresh`: whoever asks has not all of it yet, and gets every part that is known.
public struct LiveLook: OptionSet, Sendable, Hashable {
    public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
    public static let sensors = Self(rawValue: 1), programs = Self(rawValue: 2), fresh = Self(rawValue: 4)
    /// The agents, tokens, needs and events of `WatchPart`.
    public static let watch = Self(rawValue: 8)
    private static let names: [(Self, String)] = [(.sensors, "sensors"), (.programs, "programs"), (.fresh, "fresh"), (.watch, "watch")]
    /// As words over the line to another Mac, and as the fields of `live`.
    public var words: [String] { Self.names.filter { contains($0.0) }.map(\.1) }
    public init(words: [String]) { self = Self(Self.names.filter { words.contains($0.1) }.map(\.0)) }
}

/// A Mac's own sensors. A look costs a few thousandths of a second and happens only when it is asked for: nothing runs in between.
public protocol LiveStatsReading: Sendable {
    /// `look`: what somebody sees now. `every`: seconds between two readings, which sets the pace of all parts. `at`: the time of the reading these belong to.
    /// All that is known comes back, each part with the moment it was read.
    func liveStats(_ look: LiveLook, every: Int, at: Double) async -> LiveStats
}
