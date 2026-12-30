import Foundation
import HelperCore
import HelperFacts
import Testing
@testable import AppUI

// Frozen screen calculations. Only the inputs and the unformatted results cross the test boundary.
private enum OriginalSeries {
    enum Measure: String, CaseIterable, Identifiable {
        case cpu, pcores, gpu, pressure, swap, heat
        static let rows: [Self] = [.pressure, .swap, .pcores, .heat]
        var id: String { switch self { case .pressure: "memory"; case .pcores: "processor"; default: rawValue } }
        var limits: (tight: Double, full: Double) {
            switch self {
            case .pressure: (85, 94)
            case .swap: (20, 100)
            case .pcores: (85, .infinity)
            case .heat: (2, 3)
            case .cpu, .gpu: (.infinity, .infinity)
            }
        }
        init(reason: String?) { self = Self.rows.first { $0.id == reason } ?? .pcores }
        func live(_ m: MacSnapshot) -> Double? {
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

    static func name(_ m: Measure?, _ mac: String) -> String { "\(m?.rawValue ?? "agents")/\(mac)" }
    static func names(_ m: Measure, _ mac: String) -> [String] {
        var rows = Measure.rows
        if !rows.contains(m) { rows.append(m) }
        return (["room", "agents"] + rows.map(\.rawValue)).map { "\($0)/\(mac)" }
    }

    static func room(_ m: MacSnapshot, isLive: Bool, now: Date) -> (MailNote?, Room.Answer, Int?) {
        // Since 30 December 2026 this is the answer that the menu and MacAgentHelper give, and a note in iCloud is only told with its date.
        let note = isLive ? nil : m.mail.flatMap { $0.isCurrent(at: now) ? $0.note : nil }
        let answer = isLive ? m.readiness.answer : .unknown
        let steps: Int? = switch answer { case .yes: 1; case .tight: 2; case .no: 3; case .unknown: nil }
        return (note, answer, steps)
    }

    static func choice(_ all: [(live: Bool, steps: Int?)]) -> SeriesRules.RoomChoice? {
        let live = all.enumerated().filter { $0.element.live && $0.element.steps != nil }
        guard all.count > 1, let best = live.first else { return nil }
        return best.element.steps == 3 ? (live.count == all.count ? .allFull : nil) : live.count > 1 ? .mostRoom(best.offset) : nil
    }

    static func bestFit(_ answers: [Room.Answer?]) -> (Int?, Bool) {
        let known = answers.indices.filter { i in answers[i].map { $0 != .unknown } ?? false }
        return (known.first { answers[$0] != .no }, !known.isEmpty)
    }

    static func suspect(_ all: [(String, Double, Int64)], why: String) -> SeriesRules.RoomLoad? {
        if why == "memory" || why == "swap", let t = all.max(by: { $0.2 < $1.2 }), t.2 > 0 { return .memory(t.0, t.2) }
        else if why == "processor" || why == "heat", let t = all.max(by: { $0.1 < $1.1 }), t.1 > 0 { return .processor(t.0, t.1) }
        return nil
    }

    static func connection(_ m: MacSnapshot, _ live: Bool) -> (word: String, level: PanelPicture.Level) {
        guard live, let n = m.network else { return (DashWords.unknown, .old) }
        if n.online, let c = n.connection, c.kind != .unknown, c.kind != .none { return (c.kind.words, .calm) }
        return n.online ? (n.interface.isEmpty ? DashWords.networkUp : Text.safe(n.interface, max: 30), .calm) : (DashWords.networkDown, .critical)
    }

    static func window(_ points: [SeriesPoint], _ start: Date, _ end: Date) -> [SeriesPoint] {
        let first = points.lastIndex { $0.at <= start } ?? points.startIndex
        return Array(points[first...].prefix { $0.at <= end })
    }

    static func points(_ input: [SeriesPoint], at: Date?, value: Double?, now: Date) -> [SeriesPoint] {
        var points = input
        if let at, min(at, now) > (points.last?.at ?? .distantPast) {
            points.append(.init(at: min(at, now), value: value))
        }
        return points
    }

    enum LiveMetric: CaseIterable, Hashable {
        case working, cpu, memory, gpu, network
        init(_ m: Measure?) {
            self = switch m { case .cpu: .cpu; case .pressure: .memory; case .gpu: .gpu; default: .working }
        }
        var measure: Measure? {
            switch self { case .cpu: .cpu; case .memory: .pressure; case .gpu: .gpu; default: nil }
        }
        func read(_ p: LivePoint) -> Double? {
            switch self {
            case .working: p.working.map(Double.init)
            case .cpu: p.cpu.map(Double.init)
            case .memory: p.memory.map(Double.init)
            case .gpu: p.gpu.map(Double.init)
            case .network: p.down.flatMap { d in p.up.map { Double(d) + Double($0) } }
            }
        }
    }

    static func joins(_ a: LivePoint, _ b: LivePoint) -> Bool {
        let gap = b.at - a.at
        guard gap > 0 else { return false }
        // Ordinary readings can be a minute apart. Once live, leave a break for a missed ask.
        guard let step = a.step else { return gap <= 65 }
        return gap <= 1.6 * Double(max(step, b.step ?? step))
    }

    static func runs(_ w: [LivePoint], _ metric: LiveMetric) -> [[SeriesRules.SeriesSample]] {
        var runs: [[SeriesRules.SeriesSample]] = []
        var previous: LivePoint?
        for p in w {
            guard let n = metric.read(p) else { previous = nil; continue }
            if previous.map({ Self.joins($0, p) }) != true { runs.append([]) }
            runs[runs.count - 1].append(SeriesRules.SeriesSample(at: p.at, value: n))
            previous = p
        }
        return runs
    }

    static func merged(_ window: LiveWindow?, mac: String, part: LiveWindow) -> LiveWindow {
        var next = window ?? LiveWindow(mac: mac)
        next.merge(part)
        return next
    }

    static let places = 96
    /// When nothing was read of any of them, before, between and after. A line that is not there says nothing about how busy it was.
    static func silences(_ all: [DayLine]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], x = 0.0
        for s in all.flatMap(\.spans).sorted(by: { $0.lowerBound < $1.lowerBound }) { if s.lowerBound > x { out.append(x...s.lowerBound) }; x = max(x, s.upperBound) }
        if x < 1 { out.append(x...1) }; return out.filter { $0.upperBound - $0.lowerBound > 1.5 / Double(places) }
    }

    static func gaps(_ spans: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], x = 0.0
        for s in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) { if s.lowerBound > x { out.append(x...s.lowerBound) }; x = max(x, s.upperBound) }
        if x < 1 { out.append(x...1) }; return out.filter { $0.upperBound - $0.lowerBound > 1.5 / Double(places) }
    }

    static func counts(_ all: [MacTrace.Stretch], from: Date, to: Date, calendar: Calendar,
                       x0: Double, x1: Double, fallback: Double) -> [CountLevel] {
        let length = to.timeIntervalSince(from), step = length <= 90000 ? 3600 : length / 42
        let lead = length <= 90000 ? (calendar.dateInterval(of: .hour, for: from)?.end ?? from).timeIntervalSince(from) : step
        var hours: [CountLevel] = [], from = x0
        while from < x1 - 1e-9 {
            let n = ((from * length - lead) / step + 1e-6).rounded(.down) + 1, end = min(x1, (lead + n * step) / length)
            let most = all.filter { $0.from < end - 1e-9 && $0.to > from + 1e-9 }.compactMap(\.y).max() ?? fallback
            hours.append(.init(from: from, to: end, value: most.rounded())); from = end
        }
        return hours
    }

    static func joined(_ hours: [CountLevel]) -> [CountLevel] {
        return hours.reduce(into: []) { out, h in if let l = out.last, l.value == h.value { out[out.count - 1].to = h.to } else { out.append(h) } }
    }
}

private struct SeriesSeed {
    var state: UInt64 = 0x982f_d39a_275a_b45c

    mutating func int(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 32) % UInt64(bound))
    }
    mutating func pick<T>(_ values: [T]) -> T { values[int(values.count)] }
    mutating func reading() -> Double? { int(4) == 0 ? nil : Double(int(101)) }
}

@Suite @MainActor struct FactParityTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_123)
    private let answers: [Room.Answer?] = [nil, .yes, .tight, .no, .unknown]

    @Test func measurementsAndRoom() {
        var seed = SeriesSeed()
        let reasons = ["memory", "processor", "heat", "swap", "space", "disk", "diskWait", "cpu", "gpu", "other"]
        let measures = MacsPicture.Measure.allCases
        #expect(measures.map(\.rawValue) == OriginalSeries.Measure.allCases.map(\.rawValue))
        #expect(MacsPicture.name(nil, "a") == OriginalSeries.name(nil, "a"))
        for (k, old) in zip(measures, OriginalSeries.Measure.allCases) {
            #expect(k.id == old.id)
            #expect(k.limits.tight == old.limits.tight)
            #expect(k.limits.full == old.limits.full)
            #expect(MacsPicture.names(k, "a") == OriginalSeries.names(old, "a"))
            #expect(MacsPicture.name(k, "a") == OriginalSeries.name(old, "a"))
            #expect(LiveMetric(k).measure?.rawValue == OriginalSeries.LiveMetric(old).measure?.rawValue)
        }
        for i in 0..<180 {
            let at = now.addingTimeInterval(-Double(seed.pick([0, 75, 360, 5700, 86400])))
            let why = (0..<(i % 4)).map { _ in Room.Reason(what: seed.pick(reasons), text: "example") }
            let room = seed.pick(answers).map { Room(answer: $0, reasons: why, since: at) }
            var r = MacReadings(at: at, room: room)
            r.performanceCorePercent = seed.reading()
            r.gpuPercent = seed.reading()
            r.memoryFreePercent = seed.reading()
            r.swapBytesPerSecond = seed.reading().map { $0 * 1_250_000 }
            r.heat = seed.pick([nil, "normal", "warm", "hot", "critical", "other"])
            var h = HostStats(cpuPercent: Double(i), load1: 1, cores: 8, memoryUsedPercent: 60, memoryPressure: "normal",
                              onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil)
            h.readings = i % 7 == 0 ? nil : r
            if i % 4 == 0 { h.unread = ["processor"] }
            var m = MacSnapshot(id: "a", title: "A", takenAt: now, host: i % 11 == 0 ? nil : h)
            var note = MailNote(at: at)
            note.room = seed.pick(answers)
            if i % 3 != 0 { m.mail = MailSeen(note: note, arrived: now) }
            var network = NetworkInfo(online: i % 4 != 0, interface: i % 2 == 0 ? "" : "wired", vpnActive: false, unasReachable: nil)
            if i % 3 != 0 { network.connection = Connection(seed.pick([.none, .unknown, .ethernet, .wifi])) }
            if i % 5 != 0 { m.network = network }
            for live in [true, false] {
                m.state = live ? .live : .lastKnown
                let expected = OriginalSeries.room(m, isLive: live, now: now)
                let result = SeriesRules.roomNow(m, live: live, now: now)
                #expect(result.note == expected.0)
                #expect(result.ready.answer == expected.1)
                #expect(result.steps == expected.2)
                let network = OriginalSeries.connection(m, live), current = MacsPicture.connection(m, live)
                #expect(network.word == current.word)
                #expect(network.level == current.level)
                let readings = live ? m.host?.readings : nil
                let reason = readings?.room?.answer == .yes ? nil : readings?.room?.reasons.first?.what
                let selected = MacsPicture.Measure(reason: SeriesRules.reasons(readings?.room)?.first?.what)
                #expect(selected.rawValue == OriginalSeries.Measure(reason: reason).rawValue)
                let value: Double? = readings?.room.flatMap { [.yes: 0.0, .tight: 1, .no: 2][$0.answer] }
                #expect(SeriesRules.roomValue(readings?.room) == value)
                let expectedReasons = readings?.room.map { $0.answer == .yes ? [] : $0.reasons }
                #expect(SeriesRules.reasons(readings?.room) == expectedReasons)
                for (k, old) in zip(measures, OriginalSeries.Measure.allCases) {
                    let sample = k.sample(m, live: live)
                    let stamp = old == .cpu ? (live ? m.takenAt : nil) : readings?.at
                    #expect(sample.at == stamp)
                    #expect(sample.value == (live ? old.live(m) : nil))
                    let gauge = k.gauge(m), value = old.live(m)
                    #expect(gauge.value == value)
                    #expect(gauge.known == (value != nil))
                }
            }
        }
    }

    @Test func comparingMacs() {
        var seed = SeriesSeed()
        for raw: String? in [nil, "unknown", "yes", "no", "tight", "other"] {
            #expect(SeriesRules.fitAnswer(raw) == (raw.flatMap(Room.Answer.init(rawValue:)) ?? .unknown))
        }
        for i in 0..<200 {
            let n = i % 10
            var rows: [(live: Bool, steps: Int?)] = [], fits: [Room.Answer?] = []
            var loads: [(String, Double, Int64)] = []
            for j in 0..<n {
                rows.append((seed.int(3) != 0, seed.pick([nil, 1, 2, 3])))
                fits.append(seed.pick(answers))
                loads.append(("job\(j)", Double(seed.int(4)), Int64(seed.int(4))))
            }
            #expect(SeriesRules.roomChoice(rows) == OriginalSeries.choice(rows))
            let fit = SeriesRules.bestFit(fits), expected = OriginalSeries.bestFit(fits)
            #expect(fit.first == expected.0)
            #expect(fit.known == expected.1)
            for why in ["processor", "memory", "heat", "swap", "space"] {
                #expect(SeriesRules.suspect(loads, why: why) == OriginalSeries.suspect(loads, why: why))
            }
            var drive = DriveInfo(id: "d", name: "D", kind: .internal, mountPath: nil,
                                  totalBytes: Int64(seed.int(5)), freeBytes: Int64(seed.int(6)), keepFreeBytes: 1)
            drive.spaceKnown = seed.pick([true, false, nil])
            let d = i % 7 == 0 ? nil : drive
            let used = d.flatMap { d in d.knownFree.flatMap { d.totalBytes > 0 ? min(1, max(0, 1 - Double($0) / Double(d.totalBytes))) : nil } }
            #expect(SeriesRules.usedShare(d) == used)
        }
    }

    @Test func recordedWindows() {
        var seed = SeriesSeed()
        let start = now.addingTimeInterval(-3600)
        for i in 0..<160 {
            var input: [SeriesPoint] = []
            for _ in 0..<(i % 45) {
                let randomAge = seed.int(8000)
                let age = seed.pick([-60, 0, 60, 3599, 3600, 3601, 86400, randomAge])
                input.append(.init(at: now.addingTimeInterval(-Double(age)), value: seed.reading()))
            }
            input.sort { $0.at < $1.at }
            let track = DashReads.Track(points: input, from: start, to: now)
            let old = OriginalSeries.window(input, start, now)
            var points = track.window(start, now)
            #expect(points == old)
            let at: Date? = seed.pick([nil, now, start, now.addingTimeInterval(1), now.addingTimeInterval(-60)])
            let value = seed.reading()
            SeriesRules.append(&points, at: at, value: value, now: now)
            #expect(points == OriginalSeries.points(old, at: at, value: value, now: now))
            let free = points.map { SeriesPoint(at: $0.at, value: $0.value.map { 2 - $0 }) }
            #expect(SeriesRules.freeRoom(points) == free)
        }
    }

    @Test func liveReadingsAndBreaks() {
        var seed = SeriesSeed()
        let m = MacSnapshot(id: "a", title: "A", takenAt: now)
        let fleet = FleetSnapshot(me: "a", macs: [m], accounts: [], needs: [], events: [])
        let row = MacNow(m, DashFacts(PanelFacts(fleet, now: now)))
        for i in 0..<90 {
            var points: [LivePoint] = [], window = LiveWindow(mac: m.id)
            var at = now.addingTimeInterval(-1800)
            for _ in 0..<(i % 40) {
                at = at.addingTimeInterval(seed.pick([-1.0, 0, 1, 3.2, 3.201, 6.4, 8, 8.001, 65, 65.001, 600]))
                var p = LivePoint(at: at, cpu: seed.reading(), memory: seed.reading(), gpu: seed.reading(),
                                  working: seed.pick([0, 1, nil, 3]))
                p.step = seed.pick([nil, 2, 4, 5])
                p.up = seed.pick([nil, 0, 500])
                p.down = seed.pick([nil, 0, 2000])
                if let a = points.last { #expect(LiveTrace.joins(a, p) == OriginalSeries.joins(a, p)) }
                points.append(p)
                window.add(p)
            }
            for (metric, old) in zip(LiveMetric.allCases, OriginalSeries.LiveMetric.allCases) {
                #expect(metric.measure?.rawValue == old.measure?.rawValue)
                #expect(SeriesRules.liveRuns(points, metric) == OriginalSeries.runs(points, old))
                let trace = LiveTrace(0, row, window, metric)
                #expect(trace.runs == OriginalSeries.runs(window.points, old))
            }
        }
    }

    @Test func mergingLiveWindows() {
        var seed = SeriesSeed()
        var old: LiveWindow?, current: LiveWindow?
        for i in 0..<60 {
            var part = LiveWindow(mac: i % 11 == 10 ? "b" : "a")
            let start = now.addingTimeInterval(Double(i * 80 - 4800))
            for j in 0..<(i < 2 ? i : 100) {
                part.add(.init(at: start.addingTimeInterval(Double(j)), cpu: seed.reading(), memory: nil, gpu: nil, working: nil))
            }
            if i == 20 { part.reset = true }
            if i == 30 { part.lastKnownAt = start.timeIntervalSince1970 }
            if i == 40 { part = part.moved(by: -600) }
            old = OriginalSeries.merged(old, mac: "a", part: part)
            current = SeriesRules.merged(current, mac: "a", part: part)
            #expect(current == old)
        }
    }

    @Test func gapsBetweenStretches() {
        var seed = SeriesSeed()
        let cut = 1.5 / 96.0
        for gap in [cut.nextDown, cut, cut.nextUp] {
            let spans = [gap...1.0]
            #expect(SeriesRules.silences(spans, places: 96) == OriginalSeries.gaps(spans))
        }
        for i in 0..<160 {
            var spans: [ClosedRange<Double>] = []
            for _ in 0..<(i % 16) {
                let a = seed.int(97), b = min(96, a + seed.int(28))
                spans.append((Double(a) / 96)...(Double(b) / 96))
            }
            #expect(SeriesRules.silences(spans, places: 96) == OriginalSeries.gaps(spans))
        }
        let from = now.addingTimeInterval(-7200)
        for i in 0..<16 {
            var lines: [DayLine] = []
            for j in 0..<(i % 4) {
                var points: [SeriesPoint] = []
                for k in 0..<40 {
                    let t = from.addingTimeInterval(Double(k * 180))
                    points.append(.init(at: t, value: seed.reading()))
                }
                lines.append(DayLine(id: "\(j)", points: points, from: from, to: now, isCount: j == 1))
            }
            #expect(DayLine.silences(lines) == OriginalSeries.silences(lines))
        }
    }

    @Test func hourlyCountsAndThinning() {
        var seed = SeriesSeed(), calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for i in 0..<150 {
            let length = seed.pick([3600.0, 21600, 86400, 90000, 90001, 604800])
            let from = now.addingTimeInterval(-length)
            var all: [MacTrace.Stretch] = []
            let n = i % 42
            for j in 0..<n {
                all.append(.init(from: Double(j) / Double(n), to: Double(j + 1) / Double(n), y: seed.reading()))
            }
            let x0 = i % 3 == 0 ? 0 : Double(seed.int(30)) / 100
            let x1 = i % 2 == 0 ? 1 : 1 - Double(seed.int(30)) / 100
            let old = OriginalSeries.counts(all, from: from, to: now, calendar: calendar, x0: x0, x1: x1, fallback: 2.5)
            let periods = SeriesRules.hours(from: from, to: now, calendar: calendar)
            let readings = all.lazy.map { (from: $0.from, to: $0.to, value: $0.y) }
            let hours = SeriesRules.counts(readings, from: x0, to: x1, hours: periods, fallback: 2.5)
            let levels = hours.map { CountLevel(from: $0.from, to: $0.to, value: $0.value) }
            #expect(levels == old)
            let joined = SeriesRules.joined(hours, make: CountLevel.init)
            #expect(joined == OriginalSeries.joined(old))
            let input = all.prefix(8).compactMap(\.y), v = input.sorted()
            let middle = v.count >= 4 ? v[(v.count - 1) / 2] : nil
            #expect(SeriesRules.middle(input) == middle)
            if let high = all.compactMap(\.y).max(), let low = all.compactMap(\.y).min(), !v.isEmpty {
                let y = v.contains(high) ? high : v.contains(low) ? low : v[(v.count - 1) / 2]
                #expect(SeriesRules.representative(input, high: high, low: low) == y)
            }
        }
    }
}
