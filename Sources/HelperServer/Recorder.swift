import Darwin
import Foundation
import HelperCore

/// Three clocks read together. `all` goes on in sleep and `awake` stands still in it. Neither moves when somebody sets the time, which moves `wall`.
struct Moment: Sendable {
    var wall: Date, all: TimeInterval, awake: TimeInterval
    static func now() -> Moment { Moment(wall: Date(), all: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9, awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9) }
}

/// Why a save failed, because each needs something else: a full disk needs room, a busy file only a moment.
enum SaveTrouble: String, Sendable {
    case full, busy, io, other
    static func of(_ e: any Error) -> SaveTrouble { switch (e as? Database.SQLError).map({ $0.code & 0xff }) { case 13: .full; case 5, 6: .busy; case 10: .io; default: .other } }
    /// Seconds until it is worth another try. A disk that fails is asked less and less often.
    func pause(_ failures: Int) -> TimeInterval { switch self { case .busy: 10; case .full: 120; case .io, .other: min(900, 30 * pow(2, Double(min(failures, 6) - 1))) } }
}

/// What was read and is not in the database yet, and what was written last, so that only news is written.
/// Nothing leaves the memory before the database has it. It does no reading and no writing itself.
struct Recorder: Sendable {
    struct Row: Sendable { var series: String, value: Double?, at: Date, src: String }
    struct Far: Sendable { var account: String, windows: [LimitWindow], at: Date, plan: String? }
    struct Batch: Sendable {
        var rows: [Row] = [], limits: [Far] = [], specs: [(spec: MacSpec, at: Date)] = [], gaps: [ReadingGap] = [], seen: Date?
        var isEmpty: Bool { rows.isEmpty && limits.isEmpty && specs.isEmpty && gaps.isEmpty }
        func then(_ b: Batch) -> Batch { Batch(rows: rows + b.rows, limits: limits + b.limits, specs: specs + b.specs, gaps: gaps + b.gaps, seen: b.seen ?? seen) }
    }
    /// A rate added up over the time it was really measured. It counts from where the first look of it began, not from when it was read.
    private struct Stretch { var from: Date, sum: Double, over: TimeInterval, src: String, step: Double; var value: Double { (sum / over).rounded() } }
    private struct Kept { var value: Double?, at: Date, seen: Date }

    /// A value that stays is written again after this long, so what is drawn from it never looks like a gap: a value counts for 200 seconds there.
    static let still: TimeInterval = 150, once: TimeInterval = 50
    static let agentsSave: TimeInterval = 50, restSave: TimeInterval = 270      // once a minute and once in five, a little less so that the beat before is not just too early
    /// About a day of three Macs. More than that is thinned, never the newest first.
    var most = 20_000
    private(set) var waiting = Batch(), saving: Batch?, last: Moment?, trouble: SaveTrouble?, failures = 0
    private var kept: [String: Kept] = [:], stretches: [String: Stretch] = [:], failing: [String: Date] = [:]
    private var lastDue: TimeInterval?, lastSave: TimeInterval?, nextTry: TimeInterval = 0

    // MARK: Looking
    /// Begins one look. True when the slow part, once a minute, is due. After a sleep, a pause or a new time on the clock everything starts afresh.
    mutating func begin(_ now: Moment, series: [String]) -> Bool {
        if let l = last {
            let passed = now.all - l.all, slept = passed - (now.awake - l.awake), moved = now.wall.timeIntervalSince(l.wall) - passed
            if abs(moved) > 5 { gap(from: l.wall, to: now.wall, .clock, series) } else if slept > 10 { gap(from: l.wall, to: now.wall, .sleep, series) } else if passed > 180 { gap(from: l.wall, to: now.wall, .late, series) }
        }
        last = now; let due = lastDue.map { now.all - $0 >= Self.once } ?? true; if due { lastDue = now.all }; return due
    }
    /// Every series ends where it was last known. A clock that was put back leaves no time between, only a new start.
    mutating func gap(from: Date, to: Date, _ why: ReadingGap.Why, _ series: [String]) {
        close(); kept = [:]; failing = [:]; lastDue = nil
        waiting.rows += series.map { Row(series: $0, value: nil, at: from, src: "gap") }; waiting.gaps.append(ReadingGap(from: min(from, to), to: to, why: why))
    }
    /// One reading. It is only kept when it says something new: another value, unknown after known, a warning line passed, or long enough since the last.
    mutating func put(_ name: String, _ v: Double?, at: Date, src: String, step: Double = 0, until: Date? = nil, still: TimeInterval = Recorder.still, firstUnknown: Bool = true) {
        if let k = kept[name] {
            kept[name]!.seen = max(k.seen, until ?? at)
            guard Self.isNews(v, k.value, name, step: step) || v != nil && at.timeIntervalSince(k.at) >= still else { return }
        } else if v == nil, !firstUnknown { return }
        kept[name] = Kept(value: v, at: at, seen: until ?? at); waiting.rows.append(Row(series: name, value: v, at: at, src: src))
    }
    static func isNews(_ v: Double?, _ old: Double?, _ name: String, step: Double) -> Bool {
        guard let v, let old else { return (v == nil) != (old == nil) }; return step == 0 ? v != old : abs(v - old) >= step || crosses(old, v, name)
    }
    /// Where a reading starts to mean something else. The same figures as the judge of room, plus 95 % and the minimum of a drive.
    static func lines(_ name: String) -> [Double] {
        switch name.prefix(while: { $0 != "/" }) { case "cpu": [85, 95]; case "pcores": [70, 85, 95]; case "gpu": [90]; case "pressure": [80, 85, 90, 94]; case "swap": [8, 20, 60, 100]; case "disk": [0]; default: [] }
    }
    static func crosses(_ a: Double, _ b: Double, _ name: String) -> Bool { lines(name).contains { (a >= $0) != (b >= $0) } }

    /// A rate measured over `over` seconds up to `at`. A look that failed, or one on the other side of a warning line, ends the stretch before it.
    mutating func rate(_ name: String, _ v: Double?, at: Date, over: TimeInterval?, src: String, step: Double, firstUnknown: Bool = true) {
        guard let v else { close(name); put(name, nil, at: at, src: src, firstUnknown: firstUnknown); return }
        let start = at.addingTimeInterval(-(over ?? 0)), over = max(over ?? 0, 0.01)
        if let s = stretches[name], !Self.crosses(s.value, v.rounded(), name) { stretches[name]!.sum += v * over; stretches[name]!.over += over; return }
        close(name); stretches[name] = Stretch(from: start, sum: v * over, over: over, src: src, step: step)
    }
    mutating func close(_ name: String) { if let s = stretches.removeValue(forKey: name) { put(name, s.value, at: s.from, src: s.src, step: s.step, until: s.from.addingTimeInterval(s.over)) } }
    mutating func close() { for n in stretches.keys.sorted() { close(n) } }

    /// Whether one of the looks failed. The time is written down once it is over, or when the helper stops.
    mutating func part(_ name: String, failed: Bool, at: Date) {
        if failed { if failing[name] == nil { failing[name] = at } } else if let a = failing.removeValue(forKey: name) { waiting.gaps.append(ReadingGap(from: min(a, at), to: at, why: .failed, part: name)) }
    }
    /// Between two slow looks: unknown after known or the other way round, or on the other side of a warning line.
    func isTurn(_ name: String, _ v: Double?) -> Bool { guard let k = kept[name] else { return v != nil }; return Self.isNews(v, k.value, name, step: .infinity) }
    mutating func add(_ r: Row) { waiting.rows.append(r) }
    mutating func add(_ f: Far) { waiting.limits.append(f) }
    mutating func add(_ s: MacSpec, at: Date) { waiting.specs.append((s, at)) }
    /// Before a sleep or a stop: what was measured so far counts too.
    mutating func settle() { close(); if let l = last { for p in failing.keys.sorted() { part(p, failed: false, at: l.wall) } } }

    // MARK: Saving
    func isSaveDue(_ now: TimeInterval, resting: Bool) -> Bool { now >= nextTry && lastSave.map { now - $0 >= (resting ? Self.restSave : Self.agentsSave) } ?? true }
    func mayTry(_ now: TimeInterval) -> Bool { now >= nextTry }
    /// The batch stays here, apart, until `ended` says how it went. What is read meanwhile goes into the next one.
    mutating func take() -> Batch? {
        guard saving == nil, !waiting.isEmpty || last != nil else { return nil }; waiting.seen = last?.wall; saving = waiting; waiting = Batch(); return saving
    }
    mutating func ended(_ t: SaveTrouble?, now: TimeInterval) {
        guard let b = saving else { return }; saving = nil; trouble = t
        if let t { failures += 1; nextTry = now + t.pause(failures); waiting = b.then(waiting); bound() } else { failures = 0; nextTry = 0; lastSave = now }
    }
    /// Keeps the memory bounded when nothing can be saved for long. The oldest half shrinks to where each series became unknown and how it was at the end of that time.
    mutating func bound() {
        if waiting.limits.count > most / 10 { waiting.limits.removeFirst(waiting.limits.count - most / 10) }
        if waiting.gaps.count > most / 10 { waiting.gaps.removeFirst(waiting.gaps.count - most / 10) }
        guard waiting.rows.count > most else { return }
        let old = waiting.rows.prefix(most / 2), from = old.map(\.at).min() ?? .distantPast, to = old.map(\.at).max() ?? .distantPast
        var end: [String: Row] = [:]; for r in old { end[r.series] = r }; let names = end.keys.sorted()
        waiting.rows = names.map { Row(series: $0, value: nil, at: from, src: "gap") } + names.compactMap { n in end[n].flatMap { $0.value == nil ? nil : Row(series: n, value: $0.value, at: to, src: $0.src) } } + waiting.rows.dropFirst(most / 2)
        waiting.gaps.append(ReadingGap(from: from, to: to, why: .lost))
    }

    // MARK: Answering
    var names: Set<String> { Set((saving?.rows ?? []).map(\.series) + waiting.rows.map(\.series) + stretches.keys) }
    func holds(_ name: String) -> Bool { (saving?.rows ?? []).contains { $0.series == name } || waiting.rows.contains { $0.series == name } }
    var gaps: [ReadingGap] { (saving?.gaps ?? []) + waiting.gaps + failing.map { ReadingGap(from: $0.value, to: last?.wall ?? $0.value, why: .failed, part: $0.key) } }
    /// What the database does not know yet of one series, and how far its last value is known to have stood.
    func tail(_ name: String, from: Date, to: Date) -> [SeriesPoint] {
        var p = ((saving?.rows ?? []) + waiting.rows).filter { $0.series == name }.map { SeriesPoint(at: $0.at, value: $0.value) }
        if let s = stretches[name] { p.append(SeriesPoint(at: s.from, value: s.value)); if let l = last?.wall, l > s.from { p.append(SeriesPoint(at: l, value: s.value)) } }
        else if let k = kept[name], let v = k.value, k.seen > k.at { p.append(SeriesPoint(at: k.seen, value: v)) }
        return p.filter { $0.at >= from && $0.at <= to }.sorted { $0.at < $1.at }
    }
    /// The database's points and those from memory. One that was saved while both were read is there once.
    static func joined(_ saved: [SeriesPoint], _ tail: [SeriesPoint]) -> [SeriesPoint] {
        guard let a = tail.first?.at.addingTimeInterval(-1) else { return saved }; let near = saved.suffix(200).filter { $0.at >= a }
        let new = tail.filter { t in !near.contains { abs($0.at.timeIntervalSince(t.at)) < 0.001 && $0.value == t.value } }
        return new.isEmpty ? saved : (saved + new).enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }
}
/// The table of gaps. An older helper does not know it and leaves it alone.
enum GapLog {
    static func prepare(_ d: isolated Database) throws {
        try d.run("CREATE TABLE IF NOT EXISTS server_gap(began REAL NOT NULL, ended REAL NOT NULL, why TEXT NOT NULL, part TEXT)"); try d.run("CREATE INDEX IF NOT EXISTS server_gap_i ON server_gap(ended)")
    }
    static func add(_ g: ReadingGap, _ d: isolated Database) throws { try d.run("INSERT INTO server_gap VALUES(?,?,?,?)", [.real(g.from.timeIntervalSince1970), .real(g.to.timeIntervalSince1970), .text(g.why), g.part.map { .text($0) } ?? .null]) }
    static func all(from: Date, to: Date, _ d: isolated Database) throws -> [ReadingGap] {
        try d.run("SELECT * FROM server_gap WHERE ended>=? AND began<=? ORDER BY began LIMIT 2000", [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)]).compactMap { r in
            guard let a = r["began"]?.double, let b = r["ended"]?.double, let w = r["why"]?.string else { return nil }
            var g = ReadingGap(from: Date(timeIntervalSince1970: a), to: Date(timeIntervalSince1970: b), why: .failed, part: r["part"]?.string); g.why = w; return g }
    }
    /// Those that say something about this series: the whole helper's, and on this Mac those of the look it comes from.
    static func about(_ name: String, mac: String, _ all: [ReadingGap]) -> [ReadingGap] {
        let kind = name.prefix { $0 != "/" }, mine = name.split(separator: "/", omittingEmptySubsequences: false).dropFirst().first.map(String.init) == mac
        let part: String? = switch kind { case _ where !mine: nil; case "cpu", "pcores", "gpu", "pressure", "swap", "heat", "room", "power": "host"; case "agents": "agents"; case "disk": "drives"; case "net", "signal", "link": "network"; default: nil }
        return all.filter { $0.part == nil || $0.part == part }
    }
}
