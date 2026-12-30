import Foundation
import Testing
import HelperCore
@testable import MacKit

/// The sensors without any screen: what is unknown stays unknown, and nothing is read in between.
@Suite struct StatsReaderTests {
    /// A controller that answers what a test says.
    private struct Desk: PrivateSensors.Source {
        var all: [String: PrivateSensors.Answer] = [:], other = PrivateSensors.Answer.missing
        func number(_ key: String) -> PrivateSensors.Answer { all[key] ?? other }
        func names(from: String) -> [String] { all.keys.filter { $0.hasPrefix(from) }.sorted() }
    }
    private func look(_ all: [String: PrivateSensors.Answer], other: PrivateSensors.Answer = .missing, elsewhere: Double? = nil) -> PrivateSensors.Look { PrivateSensors(Desk(all: all, other: other), cpuElsewhere: { elsewhere }).look() }

    /// Every part, as the reader puts them together.
    private static func whole(_ now: StatsReader.Counters, after old: StatsReader.Counters?, _ eye: PrivateSensors.Look, kinds: [Bool]? = nil, hasBattery: Bool? = nil) -> LiveStats {
        var s = StatsReader.quick(now, after: old, at: 100, kinds: kinds); StatsReader.facts(&s, at: 100, before: nil, kinds: kinds); StatsReader.sensors(&s, eye, at: 100, hasBattery: hasBattery); StatsReader.busiest(&s, now, after: old, at: 100); return s
    }

    @Test func aMacThatSaysNothingIsUnknownAndNeverZero() throws {
        let silent = look([:], other: .silent)
        #expect(silent == PrivateSensors.Look())
        let s = Self.whole(.init(), after: nil, silent, hasBattery: false)
        #expect(s.temperatures == nil && s.fans == nil && s.watts == nil && s.cores == nil && s.programs == nil && s.others == nil && s.diskRead == nil)
        for r in [LiveStats.Reading.cpu, .gpu, .ssd, .fans, .watts, .cores, .programs, .drives] { #expect(s.isUnread(r), "\(r)") }
        #expect(!s.isUnread(.battery))                       // a Mac mini has none, and lacks nothing
        #expect(Self.whole(.init(), after: nil, silent, hasBattery: true).isUnread(.battery))
        let said = String(decoding: try Wire.encoder().encode(s), as: UTF8.self); #expect(!said.contains("\"watts\":") && !said.contains("temperatures"))
    }
    @Test func aMacWithoutAFanIsNotOneThatDoesNotSay() {
        #expect(look(["#KEY": .value(1369)]).fans == [])
        #expect(look([:]).fans == nil)                        // it does not even say how much it knows
        #expect(look(["FNum": .value(2), "F0Ac": .value(2798.3), "F0Mx": .value(5779), "F1Ac": .value(0)]).fans == [.init(rpm: 2798, most: 5779), .init(rpm: 0, most: nil)])
        #expect(look(["FNum": .value(1)]).fans == nil && look(["FNum": .value(99)]).fans == nil)
    }
    @Test func figuresThatCannotBeAreLeftOut() {
        // The graphics processor of a quiet Mac mini is switched off and says -4.5 and 0.8 degrees.
        #expect(look(["Tg0C": .value(-4.5), "Tg0D": .value(0.8)]).gpu == nil)
        #expect(look(["Tg0C": .value(30.06), "Tg0D": .value(34.66), "TCMb": .value(59.78)]).gpu == 34.7)
        #expect(look(["TCMb": .value(300)], elsewhere: 48.2).cpu == 48.2 && look(["TCMb": .value(59.78)], elsewhere: 48.2).cpu == 59.8)
        #expect(look(["PSTR": .value(0)]).watts == nil && look(["PSTR": .value(33.67)]).watts == 33.7)
        #expect(look(["TB0T": .value(32.1), "TB1T": .value(32.5)]).battery == 32.5)
    }
    @Test func ratesNeedTwoLooksCloseTogether() throws {
        let k = ProcKey(pid: 5, started: Date(timeIntervalSinceNow: -900)), n = ProcKey(pid: 6, started: Date(timeIntervalSinceNow: -1)), odd = ProcKey(pid: 7, started: Date(timeIntervalSinceNow: -900))
        var a = StatsReader.Counters(), b = a; a.awake = 100; a.sinceStart = 100; b.awake = 102; b.sinceStart = 102
        a.cores = [[0, 0, 0, 0], [0, 0, 0, 0]]; b.cores = [[100, 50, 50, 0], [20, 0, 180, 0]]
        a.disks = .init(read: 10, written: 10); b.disks = .init(read: 4_000_010, written: 10)
        a.programs = [k: .init(cpu: 1, name: "node", family: "Terminal", head: 2)]
        b.programs = [k: .init(cpu: 2, name: "node", family: "Terminal", head: 2), n: .init(cpu: 0.1, name: "ls", family: "Terminal", head: 2), odd: .init(cpu: 500, name: "old", family: "Old", head: 7)]
        let s = Self.whole(b, after: a, .init(), kinds: [true, false])
        #expect(s.cores == [75, 10] && s.performance == 75 && s.efficiency == 10 && s.diskRead == 2_000_000 && s.diskWrite == 0)
        #expect(s.programs == [.init(name: "Terminal", mostly: "node", cpu: 55)] && s.others == 30)
        // After a sleep, or a long time without a question, a rate would tell of the past.
        var late = b; late.sinceStart = 160; #expect(Self.whole(late, after: a, .init(), kinds: nil).cores == nil)
        late.awake = 160; #expect(Self.whole(late, after: a, .init(), kinds: nil).programs == nil && Self.whole(late, after: a, .init()).isUnread(.programs))
        // A drive that was pulled out takes its count along: that is not known, and not nothing.
        var out = b; out.disks = .init(read: 1, written: 1); #expect(Self.whole(out, after: a, .init()).isUnread(.drives))
    }

    @Test func aFamilyIsNamedAfterWhatItsProgramsUseTogether() {
        let old = Date(timeIntervalSinceNow: -900); var a: [ProcKey: StatsReader.Counters.Use] = [:], b = a
        for (i, n) in (["nettop"] + Array(repeating: "swift-frontend", count: 5)).enumerated() {
            let k = ProcKey(pid: Int32(i + 10), started: old); a[k] = .init(cpu: 0, name: n, family: "zsh", head: 2); b[k] = .init(cpu: i == 0 ? 2 : 1.5, name: n, family: "zsh", head: 2)
        }
        #expect(StatsReader.programs(a, b, over: 2, name: { _ in nil }).top == [.init(name: "zsh", mostly: "swift-frontend", cpu: 475)])
    }

    private final class Opened: @unchecked Sendable { private let l = NSLock(); private var n = 0, c = 0; var times: Int { l.withLock { n } }; var counts: Int { l.withLock { c } }; func open() { l.withLock { n += 1 } }; func count() { l.withLock { c += 1 } } }
    @Test func nothingIsReadOrOpenWithoutAQuestion() async throws {
        let o = Opened(), r = StatsReader(open: { o.open(); return PrivateSensors(Desk(all: ["TCMb": .value(61.4)]), cpuElsewhere: { nil }) }, count: { o.count(); return StatsReader.counters() }, programs: { o.count(); return StatsReader.programCounters() })
        // The beat asks each time, and gets nothing and starts nothing.
        for _ in 0..<5 { #expect(await r.temperature(always: false) == nil) }
        #expect(o.times == 0 && o.counts == 0)
        #expect(await !r.isOpen)
        // With the flag of the menu bar it is one question, and no program or core is counted.
        #expect(await r.temperature(always: true) == 61)
        #expect(o.times == 1 && o.counts == 0)
        #expect(await r.temperature(always: false) == nil)
        #expect(await !r.isOpen)
        // While somebody watches, the beat has what they read.
        let s = await r.liveStats([.sensors, .programs], every: 2, at: 100); #expect(s.celsius(.cpu) == 61.4 && s.cores != nil && s.programs != nil)
        #expect(await r.temperature(always: false) == 61)
        let n = o.counts; try await Task.sleep(for: .seconds(1)); #expect(o.counts == n)
    }
    private final class Hand: @unchecked Sendable { private let l = NSLock(); private var t = 1000.0; var time: Double { get { l.withLock { t } } set { l.withLock { t = newValue } } } }
    private func counted(_ h: Hand) -> StatsReader.Counters { var c = StatsReader.Counters(); c.sinceStart = h.time; c.awake = h.time; let n = UInt32(h.time * 100); c.cores = [[n, 0, n, 0]]; c.programs = [:]; return c }
    /// Cores with every look, temperatures with each second, programs with each third and only for whoever sees them. At half the pace all of it is half as often.
    @Test(arguments: [2, 4]) func eachPartHasItsOwnPace(every: Int) async {
        let h = Hand()
        let r = StatsReader(open: { PrivateSensors(Desk(all: ["TCMb": .value(50)]), cpuElsewhere: { nil }) }, count: { counted(h) }, programs: { counted(h) }, clock: { h.time })
        var facts: [Double?] = [], sensors: [Double?] = [], programs: [Double?] = [], at: [Double] = []
        for _ in 0..<7 {
            let s = await r.liveStats([.sensors, .programs], every: every, at: h.time); at.append(s.at); facts.append(s.factsAt); sensors.append(s.sensorsAt); programs.append(s.programsAt)
            #expect(s.celsius(.cpu) == 50)          // an older part is still there, with its older moment
            h.time += Double(every)
        }
        let t = at; #expect(sensors == [t[0], t[0], t[2], t[2], t[4], t[4], t[6]] && programs == [t[0], t[0], t[0], t[3], t[3], t[3], t[6]])
        #expect(await r.looks == 7); #expect(await r.sensorLooks == 4); #expect(await r.programLooks == 3); #expect(facts.first == t[0])
        // Nobody sees the programs any more: not one more is counted, and the rest goes on.
        for _ in 0..<6 { let s = await r.liveStats(.sensors, every: every, at: h.time); #expect(s.programs == nil && s.programsAt == nil && !s.isUnread(.programs)); h.time += Double(every) }
        #expect(await r.programLooks == 3); #expect(await r.sensorLooks == 7)
        // Who sees them again gets new ones at once.
        #expect(await r.liveStats([.sensors, .programs], every: every, at: h.time).programsAt == h.time)
    }
    /// The real thing, on whatever Mac runs the tests: it may know little, but what it says is possible.
    @Test func thisMacsOwnSensorsArePossible() async {
        let s = await StatsReader().liveStats([.sensors, .programs], every: 2, at: 100); print("REAL", String(decoding: (try? Wire.encoder().encode(s)) ?? Data(), as: UTF8.self))
        #expect(s.isSound && s.cores?.count == ProcessInfo.processInfo.activeProcessorCount && (s.programs?.count ?? 0) <= LiveStats.mostPrograms)
        for t in s.temperatures ?? [] { #expect((10.0...130).contains(t.c), "\(t)") }
    }
}
