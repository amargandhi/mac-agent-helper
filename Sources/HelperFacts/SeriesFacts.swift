import Foundation
import HelperCore

public enum SeriesRules: Sendable {
    public enum MacMeasure: String, CaseIterable, Identifiable, Sendable {
        case cpu, pcores, gpu, pressure, swap, heat
        public static let rows: [Self] = [.pressure, .swap, .pcores, .heat]
        public var id: String { switch self { case .pressure: "memory"; case .pcores: "processor"; default: rawValue } }
        public var limits: (tight: Double, full: Double) {
            switch self {
            case .pressure: (85, 94)
            case .swap: (20, 100)
            case .pcores: (85, .infinity)
            case .heat: (2, 3)
            case .cpu, .gpu: (.infinity, .infinity)
            }
        }
        public init(reason: String?) { self = Self.rows.first { $0.id == reason } ?? .pcores }

        public func gauge(_ m: MacSnapshot) -> (value: Double?, known: Bool) {
            let value = live(m)
            return (value, value != nil)
        }

        /// The whole processor is read with the snapshot. Other readings have their own time.
        public func sample(_ m: MacSnapshot, live isLive: Bool) -> (at: Date?, value: Double?) {
            guard isLive else { return (nil, nil) }
            return (self == .cpu ? m.takenAt : m.host?.readings?.at, live(m))
        }

        public func live(_ m: MacSnapshot) -> Double? {
            let r = m.host?.readings
            return switch self {
            case .cpu: m.host?.knownCPU
            case .pcores: r?.performanceCorePercent
            case .gpu: r?.gpuPercent
            case .pressure: r?.memoryFreePercent.map { 100 - $0 }
            case .swap: r?.swapBytesPerSecond.map { $0 / 1e6 }
            case .heat: r?.heat.flatMap { ["normal": 0.0, "warm": 1, "hot": 2, "critical": 3][$0] }
            }
        }
    }

    public static func reasons(_ room: Room?) -> [Room.Reason]? {
        room.map { $0.answer == .yes ? [] : $0.reasons }
    }

    public static func roomValue(_ room: Room?) -> Double? {
        room.flatMap { [.yes: 0.0, .tight: 1, .no: 2][$0.answer] }
    }

    /// The answer that the menu, `show` and `fit` give too. One that left a note in iCloud is away: the note says how it was, and with its date, never how it is.
    public static func roomNow(_ m: MacSnapshot, live isLive: Bool, now: Date) -> (note: MailNote?, ready: Readiness, steps: Int?) {
        let note = isLive ? nil : m.mail.flatMap { $0.isCurrent(at: now) ? $0.note : nil }
        let ready = isLive ? m.readiness : Readiness(.unknown)
        let steps: Int? = switch ready.answer { case .yes: 1; case .tight: 2; case .no: 3; case .unknown: nil }
        return (note, ready, steps)
    }

    public enum RoomChoice: Equatable, Sendable {
        case allFull, mostRoom(Int)
    }

    /// Macs are already ordered by room and then by how much work they have.
    public static func roomChoice(_ rows: some Sequence<(live: Bool, steps: Int?)>) -> RoomChoice? {
        var count = 0, live = 0, first = 0, full = false
        for row in rows {
            if row.live, let steps = row.steps {
                if live == 0 { first = count; full = steps == 3 }
                live += 1
            }
            count += 1
        }
        guard count > 1, live > 0 else { return nil }
        return full ? (live == count ? .allFull : nil) : live > 1 ? .mostRoom(first) : nil
    }

    public static func fitAnswer(_ raw: String?) -> Room.Answer {
        raw.flatMap(Room.Answer.init(rawValue:)) ?? .unknown
    }

    /// The first Mac with room, or whether any Mac gave a definite answer.
    public static func bestFit(_ answers: some Sequence<Room.Answer?>) -> (first: Int?, known: Bool) {
        var known = false
        for (i, answer) in answers.enumerated() {
            guard let answer, answer != .unknown else { continue }
            if answer != .no { return (i, true) }
            known = true
        }
        return (nil, known)
    }

    public enum RoomLoad: Equatable, Sendable {
        case memory(String, Int64)
        case processor(String, Double)
    }

    // Only named when something is slowing the Mac: the program with the most memory, or the most processor.
    public static func suspect(_ all: [(String, Double, Int64)], why: String) -> RoomLoad? {
        if why == "memory" || why == "swap", let t = all.max(by: { $0.2 < $1.2 }), t.2 > 0 { return .memory(t.0, t.2) }
        else if why == "processor" || why == "heat", let t = all.max(by: { $0.1 < $1.1 }), t.1 > 0 { return .processor(t.0, t.1) }
        return nil
    }

    public static func usedShare(_ drive: DriveInfo?) -> Double? {
        drive.flatMap { d in d.knownFree.flatMap { d.totalBytes > 0 ? min(1, max(0, 1 - Double($0) / Double(d.totalBytes))) : nil } }
    }

    public enum SeriesConnection: Equatable, Sendable {
        case unknown, offline, online(String), connected(Connection.Kind)
    }

    /// Told by the Mac itself. One that is silent, or an older version, is unknown and never "not connected".
    public static func connection(_ m: MacSnapshot, _ live: Bool) -> SeriesConnection {
        guard live, let n = m.network else { return .unknown }
        if n.online, let c = n.connection, c.kind != .unknown, c.kind != .none { return .connected(c.kind) }
        return n.online ? .online(n.interface) : .offline
    }

    public static func name(_ m: MacMeasure?, _ mac: String) -> String { "\(m?.rawValue ?? "agents")/\(mac)" }
    public static func names(_ m: MacMeasure, _ mac: String) -> [String] {
        var rows = MacMeasure.rows
        if !rows.contains(m) { rows.append(m) }
        return (["room", "agents"] + rows.map(\.rawValue)).map { "\($0)/\(mac)" }
    }

    // The cache can still contain a week when the user moves back to six hours.
    // Keep one preceding sample so a step can cross the left edge.
    public static func window(_ points: [SeriesPoint], _ start: Date, _ end: Date) -> [SeriesPoint] {
        let first = points.lastIndex { $0.at <= start } ?? points.startIndex
        return Array(points[first...].prefix { $0.at <= end })
    }

    public static func append(_ points: inout [SeriesPoint], at: Date?, value: Double?, now: Date) {
        if let at, min(at, now) > (points.last?.at ?? .distantPast) {
            points.append(.init(at: min(at, now), value: value))
        }
    }

    // More room is higher here, as its name says.
    public static func freeRoom(_ room: [SeriesPoint]) -> [SeriesPoint] {
        room.map { .init(at: $0.at, value: $0.value.map { 2 - $0 }) }
    }

    // MARK: Live readings

    public enum LiveField: CaseIterable, Hashable, Sendable {
        case working, cpu, memory, gpu, network
        public init(_ m: MacMeasure?) {
            self = switch m { case .cpu: .cpu; case .pressure: .memory; case .gpu: .gpu; default: .working }
        }
        public var measure: MacMeasure? {
            switch self { case .cpu: .cpu; case .memory: .pressure; case .gpu: .gpu; default: nil }
        }
        public func read(_ p: LivePoint) -> Double? {
            switch self {
            case .working: p.working.map(Double.init)
            case .cpu: p.cpu.map(Double.init)
            case .memory: p.memory.map(Double.init)
            case .gpu: p.gpu.map(Double.init)
            case .network: p.down.flatMap { d in p.up.map { Double(d) + Double($0) } }
            }
        }
    }

    public struct SeriesSample: Equatable, Sendable {
        public let at: Double, value: Double
        public init(at: Double, value: Double) { self.at = at; self.value = value }
    }

    public static func merged(_ window: LiveWindow?, mac: String, part: LiveWindow) -> LiveWindow {
        var next = window ?? LiveWindow(mac: mac)
        next.merge(part)
        return next
    }

    public static func liveRuns(_ points: [LivePoint], _ metric: LiveField) -> [[SeriesSample]] {
        var runs: [[SeriesSample]] = []
        var previous: LivePoint?
        for p in points {
            guard let n = metric.read(p) else { previous = nil; continue }
            if previous.map({ Self.joins($0, p) }) != true { runs.append([]) }
            runs[runs.count - 1].append(SeriesSample(at: p.at, value: n))
            previous = p
        }
        return runs
    }

    public static func joins(_ a: LivePoint, _ b: LivePoint) -> Bool {
        let gap = b.at - a.at
        guard gap > 0 else { return false }
        // Ordinary readings can be a minute apart. Once live, leave a break for a missed ask.
        guard let step = a.step else { return gap <= 65 }
        return gap <= 1.6 * Double(max(step, b.step ?? step))
    }

    // MARK: Readings over a day

    /// When nothing was read of any of them, before, between and after. A line that is not there says nothing about how busy it was.
    public static func silences(_ spans: [ClosedRange<Double>], places: Int) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], x = 0.0
        for s in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) { if s.lowerBound > x { out.append(x...s.lowerBound) }; x = max(x, s.upperBound) }
        if x < 1 { out.append(x...1) }; return out.filter { $0.upperBound - $0.lowerBound > 1.5 / Double(places) }
    }

    /// Each place is the middle reading of its stretch, so a spike of a second does not make a comb of the day, and what the pointer says is a reading that was made and lies on the line.
    public static func middle(_ readings: [Double]) -> Double? {
        let v = readings.sorted()
        return v.count >= 4 ? v[(v.count - 1) / 2] : nil
    }

    /// The middle reading of each three quarters of an hour or so of a day, with the highest and the lowest of all kept. The stretches are the same for every line, so the pointer is at one time in all of them.
    public static func representative(_ readings: [Double], high: Double, low: Double) -> Double? {
        let y = readings.sorted()
        guard !y.isEmpty else { return nil }
        return y.contains(high) ? high : y.contains(low) ? low : y[(y.count - 1) / 2]
    }

    public typealias CountInterval = (from: Double, to: Double, value: Double)
    public typealias ReadingInterval = (from: Double, to: Double, value: Double?)

    public static func hours(from: Date, to: Date, calendar: Calendar) -> (length: Double, step: Double, lead: Double) {
        let length = to.timeIntervalSince(from), step = length <= 90000 ? 3600 : length / 42
        let lead = length <= 90000 ? (calendar.dateInterval(of: .hour, for: from)?.end ?? from).timeIntervalSince(from) : step
        return (length, step, lead)
    }

    /// The most at work in each hour. A longer period has 42 equal parts.
    public static func counts(_ all: some Collection<ReadingInterval>, from start: Double, to end: Double,
                              hours: (length: Double, step: Double, lead: Double), fallback: Double) -> [CountInterval] {
        let (length, step, lead) = hours
        var result: [CountInterval] = [], from = start
        while from < end - 1e-9 {
            let n = ((from * length - lead) / step + 1e-6).rounded(.down) + 1, stop = min(end, (lead + n * step) / length)
            var most: Double?
            for s in all where s.from < stop - 1e-9 && s.to > from + 1e-9 {
                if let value = s.value, most.map({ $0 < value }) ?? true { most = value }
            }
            result.append((from, stop, (most ?? fallback).rounded()))
            from = stop
        }
        return result
    }

    /// Consecutive hours with the same count form one stretch.
    public static func joined<Level: Sendable>(_ hours: [CountInterval], make: (Double, Double, Double) -> Level) -> [Level] {
        guard var last = hours.first else { return [] }
        var out: [Level] = []
        for h in hours.dropFirst() {
            if last.value == h.value { last.to = h.to }
            else { out.append(make(last.from, last.to, last.value)); last = h }
        }
        out.append(make(last.from, last.to, last.value))
        return out
    }
}
