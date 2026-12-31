import Darwin
import Foundation
import Testing
import HelperCore
@testable import MacKit

private let start = Date(timeIntervalSince1970: 1_800_000_000)
/// A calm Mac with ten cores, two of them efficiency cores, `s` seconds after the start.
private func look(_ s: Double, busy: Double = 0.1, asleep: Double = 0, _ change: (inout RawLook) -> Void = { _ in }) -> RawLook {
    var r = RawLook(); r.at = start.addingTimeInterval(s); r.awake = 1000 + s - asleep; r.sinceStart = 1000 + s
    let used = UInt32(s * 100 * busy), idle = UInt32(s * 100 * (1 - busy))
    r.cores = Array(repeating: [used, 0, idle, 0], count: 10); r.performance = [false, false] + Array(repeating: true, count: 8)
    r.swapPages = 0; r.compressedBytes = 0; r.swapUsedBytes = 0; r.memoryFreePercent = 70; r.pressure = "normal"; r.load1 = 2; r.heat = "normal"; r.lowPower = false
    r.battery = .init(onBattery: false, percent: nil); r.gpuPercent = 5; r.disks = ["a": .init(operations: 0, bytes: 0, waitNS: 0)]; r.openFilesPercent = 4; r.processesPercent = 10
    change(&r); return r
}
/// Runs looks 15 seconds apart through the same steps the helper uses. `whole`: all cores together, which the helper has from its very first look because it then waits a moment for it.
private struct Bench {
    var maker = ReadingsMaker(), judge = RoomJudge(), last: Date?
    mutating func add(_ raw: RawLook, whole: Double? = 10) -> Room {
        let (r, slept) = maker.make(raw); if slept { judge.forget() }
        defer { last = raw.at }; return judge.judge(r, raw, cores: 10, whole: whole, every: last.map { raw.at.timeIntervalSince($0) } ?? 15)
    }
}

struct SimulatorStartTests {
    @Test func aStartingSimulatorIsSaidAtOnceAndForAFewMinutes() {
        var j = RoomJudge(), m = ReadingsMaker()
        func room(_ s: Double, started: Double?) -> Room { let raw = look(s); var r = m.make(raw).readings; r.simulatorStartedAt = started.map { start.addingTimeInterval($0) }; return j.judge(r, raw, cores: 10, whole: 10, every: 15) }
        #expect(room(0, started: nil).answer == .yes); #expect(room(15, started: 10).answer == .tight && room(30, started: 10).reasons.first?.what == "simulator"); #expect(room(195, started: 10).answer == .tight); #expect(room(260, started: 10).answer == .yes)
    }
}

/// A verdict outlives its cause for a minute. The words must not.
struct PastWarningTests {
    @Test func hotThenNormal() {
        var b = Bench(); #expect(b.add(look(0) { $0.heat = "critical" }).reasons.first?.text == "critically hot and slowed down")
        let r = b.add(look(15)); #expect(r.answer == .no && r.reasons.map(\.text) == ["heat better now, checking for a minute"], "\(r)"); for s in stride(from: 30.0, through: 60, by: 15) { #expect(b.add(look(s)).answer == .no) }; #expect(b.add(look(75)).answer == .yes)
    }
    @Test func lowBatteryThenPluggedIn() {
        var b = Bench(); #expect(b.add(look(0) { $0.battery = .init(onBattery: true, percent: 8) }).reasons.first?.text == "on battery at 8%"); let r = b.add(look(15)); #expect(r.answer == .no && r.reasons.first?.text.contains("on battery") == false, "\(r)")
        var c = Bench(); #expect(c.add(look(0) { $0.battery = .init(onBattery: true, percent: nil) }).answer == .yes)       // not read is not a full battery and not a reason either
    }
    @Test func aReadingThatStopsIsNotZero() {
        var b = Bench(); #expect(b.add(look(0) { $0.battery = .init(onBattery: true, percent: 8) }).reasons.first?.text == "on battery at 8%")
        let r = b.add(look(15) { $0.battery = nil }); #expect(r.answer == .no && r.reasons.map(\.text) == ["the battery was low, current reading unknown"], "\(r)")
    }
    @Test func timeNobodyWatchedIsNotCalm() {
        var b = Bench(); _ = b.add(look(0) { $0.heat = "critical" }); _ = b.add(look(15)); _ = b.add(look(30) { $0.heat = nil }); for s in stride(from: 45.0, through: 90, by: 15) { #expect(b.add(look(s)).answer == .no, "\(s)") }; #expect(b.add(look(105)).answer == .yes)
    }
    @Test func eachLimitIsNamed() {
        var b = Bench(); #expect(b.add(look(0) { $0.openFilesPercent = nil; $0.processesPercent = 95 }).reasons.map(\.text) == ["close to the macOS limit on processes"])
        var c = Bench(); #expect(c.add(look(0) { $0.openFilesPercent = 95; $0.processesPercent = 95 }).reasons.count == 1)
    }
}

struct RateTests {
    @Test func ratesComeFromTwoLooks() {
        var m = ReadingsMaker(); let first = m.make(look(0)).readings
        #expect(first.performanceCorePercent == nil && first.swapBytesPerSecond == nil && first.diskWaitMS == nil && first.memoryFreePercent == 70)
        let r = m.make(look(10) { $0.swapPages = 10_000; $0.disks = ["a": .init(operations: 1000, bytes: 500_000_000, waitNS: 20_000_000_000)]
            for i in 2..<10 { $0.cores![i] = [900, 0, 100, 0] } }).readings
        #expect(r.performanceCorePercent == 90 && r.efficiencyCorePercent == 10)
        #expect(r.swapBytesPerSecond == (10_000 * ReadingsMaker.pageSize / 10 / 1e6).rounded() * 1e6)
        #expect(r.diskWaitMS == 20 && r.diskBytesPerSecond == 50e6)
    }
    @Test func aMissingInterfaceIsUnknownNotZero() {
        var m = ReadingsMaker(); let none: (inout RawLook) -> Void = { $0 = RawLook(at: $0.at, awake: $0.awake) }
        _ = m.make(look(0, none)); let r = m.make(look(15, none)).readings
        #expect(r.performanceCorePercent == nil && r.gpuPercent == nil && r.heat == nil && r.swapBytesPerSecond == nil && r.diskWaitMS == nil && r.memoryFreePercent == nil && r.lowPower == nil)
        #expect(r.unread.contains("graphics") && r.unread.contains("memory pressure"))
    }
    @Test func unknownCoreKindsAreNotGuessed() {
        #expect(Sensors.performanceCores(["E", "E", "P"]) == [false, false, true]); #expect(Sensors.performanceCores(["P", "P"]) == [true, true])
        #expect(Sensors.performanceCores(["E", "Q"]) == nil); #expect(Sensors.performanceCores([]) == nil)
    }
    @Test func sleepGivesNoRates() {
        var m = ReadingsMaker(); _ = m.make(look(0))
        let woke = m.make(look(100, asleep: 90) { $0.swapPages = 1_000_000 }); #expect(woke.slept && woke.readings.swapBytesPerSecond == nil && woke.readings.performanceCorePercent == nil)
        let after = m.make(look(115, asleep: 90) { $0.swapPages = 1_000_000 }); #expect(!after.slept && after.readings.swapBytesPerSecond == 0)
    }
    @Test func aDriveWakingUpIsNotASlowDisk() {
        var m = ReadingsMaker(); _ = m.make(look(0))
        #expect(m.make(look(15) { $0.disks = ["a": .init(operations: 5, bytes: 1000, waitNS: 9_000_000_000)] }).readings.diskWaitMS == 0)
    }
    @Test func diskTrendNeedsASteadyFall() {
        func run(_ spare: (Double) -> Double) -> Date? { var t = DiskTrend(); for i in 0...30 { t.add(Int64(spare(Double(i)) * 1e9), at: start.addingTimeInterval(Double(i) * 60)) }; return t.fullAt(now: start.addingTimeInterval(1800)) }
        let full = run { 60 - $0 }                                                         // a GB a minute, 30 left
        #expect(full.map { abs($0.timeIntervalSince(start) - 3600) <= 600 } == true)
        #expect(run { $0 < 5 ? 60 : 40 } == nil); #expect(run { _ in 60 } == nil); #expect(run { 30 + $0 } == nil)
        var short = DiskTrend(); short.add(9_000_000_000, at: start); short.add(1_000_000_000, at: start.addingTimeInterval(120)); #expect(short.fullAt() == nil)
        var other = DiskTrend(); for i in 0...30 { other.add(Int64((60 - Double(i)) * 1e9), disk: i < 28 ? "a" : "b", at: start.addingTimeInterval(Double(i) * 60)) }
        #expect(other.fullAt(now: start.addingTimeInterval(1800)) == nil, "a new disk starts afresh")
    }
    @Test func theEstimateIsExactAndEnds() {
        var t = DiskTrend(); for i in 0...10 { t.add(Int64((11 - Double(i)) * 1e9), at: start.addingTimeInterval(Double(i) * 60)) }
        #expect(t.fullAt(now: start.addingTimeInterval(600)) == start.addingTimeInterval(660)); #expect(t.fullAt(now: start.addingTimeInterval(615)) == start.addingTimeInterval(660)); #expect(t.fullAt(now: start.addingTimeInterval(660)) == nil)
        var slow = DiskTrend(); for i in 0...10 { slow.add(Int64((70 - Double(i)) * 1e9), at: start.addingTimeInterval(Double(i) * 60)) }
        #expect(slow.fullAt(now: start.addingTimeInterval(900)) != nil && slow.fullAt(now: start.addingTimeInterval(901)) == nil, "too old to say")
        var floor = DiskTrend(); for (i, keep) in [15, 25, 35].enumerated() { floor.add(Int64(50 - keep) * 1_000_000_000, disk: "d \(keep)", at: start.addingTimeInterval(Double(i) * 300)) }; #expect(floor.fullAt(now: start.addingTimeInterval(600)) == nil)
        #expect([45, 60, 119, 5399, 5400].map(RoomJudge.hours) == ["under a minute", "1 min", "1 min", "89 min", "2 h"])
    }
    @Test func aNewDriveIsNotAQuietOne() {
        func look(_ s: Double, _ d: [String: RawLook.DiskCount]) -> RawLook { var r = RawLook(); r.at = start.addingTimeInterval(s); r.awake = 1000 + s; r.sinceStart = r.awake; r.disks = d; return r }
        let one = RawLook.DiskCount(operations: 100, bytes: 100, waitNS: 100); var m = ReadingsMaker(); _ = m.make(look(0, ["a": one])); let r = m.make(look(15, ["b": one])).readings; #expect(r.diskBytesPerSecond == nil && r.diskWaitMS == nil)
        let s = m.make(look(30, ["b": one])).readings; #expect(s.diskBytesPerSecond == 0 && s.diskWaitMS == 0)
    }
    @Test func onlyThisUsersProcessesCountTowardsTheLimit() {
        func count(_ first: Int32, _ answers: [Int32]) -> Int? { var i = 0; return Sensors.processCount { p, n in if p == nil { return first }; defer { i += 1 }; return min(n, answers[min(i, answers.count - 1)]) } }
        #expect(count(7360, [4000]) == 1000); #expect(count(400, [400, 480]) == 120); #expect(count(400, [400, 800]) == 200 && count(400, [400, 800, 1600]) == nil && count(7360, [-1]) == nil && count(0, [0]) == nil && count(7360, [4001]) == nil)
        let share = { (used: Int, most: UInt64?) in Sensors.processShare(used, of: most) }; #expect(share(300, 1000) == 30 && share(0, 1000) == 0 && share(800, 1000) == 80 && share(1, nil) == nil && share(1, 0) == nil && share(1, (1 << 63) - 1) == nil && Sensors.processShare(nil, of: 9) == nil)
        let real = Sensors.processCount { proc_listpids(UInt32(PROC_RUID_ONLY), getuid(), $0, $1) }; #expect((real ?? 0) > 5 && real! <= ProcessTable.read()!.byPID.count + 20)
    }
    @Test func thisMacAnswers() {
        let r = Sensors.look(); #expect(r.cores?.isEmpty == false); #expect((1...Int64(ProcessInfo.processInfo.physicalMemory)).contains(r.memoryAvailableBytes ?? 0)); #expect(r.pressure != nil && r.memoryFreePercent != nil && r.heat != nil && r.swapPages != nil)
        #expect(r.performance == nil || r.performance?.count == r.cores?.count)
    }
}

struct RoomTests {
    @Test func aCalmMacSaysYes() { var b = Bench(); let a = b.add(look(0)); #expect(a.answer == .yes && a.reasons.isEmpty); #expect(b.add(look(15)).answer == .yes) }
    @Test func pressureDecides() {
        var b = Bench(); _ = b.add(look(0))
        #expect(b.add(look(15) { $0.pressure = "warning" }).answer == .yes); let t = b.add(look(30) { $0.pressure = "warning" })
        #expect(t.answer == .tight && t.reasons.map(\.what) == ["memory"])
        #expect(b.add(look(45) { $0.pressure = "critical" }).answer == .no)                 // no waiting when it is critical
    }
    @Test func swapUsedIsNotAProblemButSwappingIs() {
        var b = Bench(); for i in 0..<6 { #expect(b.add(look(Double(i) * 15) { $0.swapUsedBytes = 20_000_000_000 }).answer == .yes) }
        var last: Room?; for i in 6..<20 { let s = Double(i) * 15; last = b.add(look(s) { $0.swapPages = UInt64((s - 75) * 150e6 / ReadingsMaker.pageSize) }) }
        #expect(last?.answer == .no && last?.reasons.first?.what == "swap" && last?.reasons.first?.text.contains("MB a second") == true)
    }
    @Test func heatAndLowPower() {
        var b = Bench(); #expect(b.add(look(0) { $0.heat = "hot"; $0.lowPower = true }).reasons.map(\.what) == ["heat", "power"])
        var c = Bench(); #expect(c.add(look(0) { $0.heat = "warm" }).answer == .yes); #expect(c.add(look(15) { $0.heat = "critical" }).answer == .no)
    }
    @Test func batteryOnlyCountsWhenLowAndUnplugged() {
        for (on, p, want) in [(true, 60, Room.Answer.yes), (true, 18, .tight), (true, 8, .no), (false, 8, .yes)] { var b = Bench(); #expect(b.add(look(0) { $0.battery = .init(onBattery: on, percent: p) }).answer == want) }
    }
    @Test func aLongQueueNeedsFullCores() {
        func run(_ busy: Double) -> Room { var b = Bench(), r: Room?; for i in 0..<12 { r = b.add(look(Double(i) * 15, busy: busy) { $0.load1 = 30 }) }; return r! }
        #expect(run(0.97).answer == .no && run(0.97).reasons.first?.what == "processor"); #expect(run(0.4).answer == .yes)
    }
    @Test func aValueOnTheLineDoesNotFlicker() {
        var b = Bench(), answers: [Room.Answer] = []
        for i in 0..<60 { let f = i < 5 ? 40.0 : i % 2 == 0 ? 81 : 77; answers.append(b.add(look(Double(i) * 15) { $0.openFilesPercent = f }).answer) }
        #expect(zip(answers, answers.dropFirst()).filter { $0 != $1 }.count <= 1)
        var c = Bench(), changes = 0, was = Room.Answer.yes                               // one bad look alone changes nothing
        for i in 0..<20 { let a = c.add(look(Double(i) * 15) { $0.pressure = i == 7 ? "warning" : "normal" }).answer; if a != was { changes += 1; was = a } }
        #expect(changes == 0)
    }
    @Test func itComesDownAfterAQuietMinute() {
        var b = Bench(); _ = b.add(look(0) { $0.heat = "hot" }); var at: Double?
        for i in 1..<12 where at == nil { if b.add(look(Double(i) * 15)).answer == .yes { at = Double(i) * 15 } }
        #expect(at == 75)                                                                   // calm first seen at 15 s
    }
    @Test func aQuietMinuteHasToBeSeen() {
        var b = Bench(); _ = b.add(look(0) { $0.pressure = "critical" }); #expect(b.add(look(15)).reasons.first?.text == "memory was short and is easing")
        let gone = b.add(look(30) { $0.pressure = nil }); #expect(gone.answer == .no && gone.reasons.first?.text == "memory was short, current reading unknown")
        #expect(b.add(look(75)).answer == .no, "15 and 75 are not a minute of calm"); #expect(b.add(look(135)).answer == .yes)
        var c = Bench(); _ = c.add(look(0) { $0.heat = "hot" }); #expect(c.add(look(15) { $0.heat = "hot"; $0.pressure = nil }).answer == .unknown, "tight is a promise too")
    }
    @Test func sleepClearsOldTrouble() {
        var b = Bench(); _ = b.add(look(0) { $0.pressure = "critical" })
        #expect(b.add(look(7200, asleep: 7100)).answer == .yes)
    }
    @Test func aLimitNobodyReadIsNotAZero() {
        var b = Bench(); #expect(b.add(look(0) { $0.openFilesPercent = nil; $0.processesPercent = 91 }).answer == .no); #expect(b.add(look(15) { $0.openFilesPercent = nil; $0.processesPercent = nil }).answer == .no, "unread does not calm it")
        var m = ReadingsMaker(); let r = m.make(look(0) { $0.openFilesPercent = nil; $0.processesPercent = nil }).readings; #expect(r.unread.contains("process count") && r.unread.contains("open files") && r.processesPercent == nil)
    }
    @Test func aServerThatHangsIsUnknownNotAway() async {
        let free = DispatchSemaphore(value: 0), t = Date()
        #expect(await MacEngine.anyAnswers(["a1"]) { _ in false } == false); #expect(await MacEngine.anyAnswers(["hang", "b1"]) { if $0 == "hang" { free.wait() }; return $0 == "b1" } == true)
        #expect(await MacEngine.anyAnswers(["hang", "a1"]) { _ in false } == nil, "still asking"); free.signal(); #expect(Date().timeIntervalSince(t) < 5)
    }
    @Test func workFromBeforeAShortSleepIsNotNow() {
        let a = look(0), b = look(100, asleep: 90); #expect(!b.follows(sinceStart: a.sinceStart, awake: a.awake) && look(100).follows(sinceStart: a.sinceStart, awake: a.awake) && !look(150).follows(sinceStart: a.sinceStart, awake: a.awake))
        var m = ReadingsMaker(); _ = m.make(a); #expect(m.make(b).slept); var set = look(115, asleep: 90); set.at = start.addingTimeInterval(-9000); let r = m.make(set); #expect(!r.slept && r.readings.performanceCorePercent != nil, "setting the clock is not a sleep")
    }
    @Test func yesIsNeverSaidWithoutTheMainReadings() {
        var b = Bench(); let a = b.add(look(0) { $0.pressure = nil }); #expect(a.answer == .unknown && a.reasons.first?.text.contains("could not be read") == true)
        var c = Bench(); #expect(c.add(look(0) { $0.pressure = nil; $0.heat = "critical" }).answer == .no)
        var d = Bench(); #expect(d.add(look(0) { $0.gpuPercent = nil; $0.performance = nil }).answer == .yes)       // all cores together are enough
        var e = Bench(); let none = e.add(look(0) { $0.performance = nil }, whole: nil); #expect(none.answer == .unknown && none.reasons.map(\.what) == ["processor"], "the load alone is not")
        var f = Bench(); #expect(f.add(look(0) { $0.load1 = nil }).answer == .yes, "cores with time to spare have no queue"); var g = Bench(); #expect(g.add(look(0) { $0.load1 = nil }, whole: 95).answer == .unknown, "busy cores may have one")
    }

    // MARK: Ready for agents, 30 December 2026
    @Test func aHighLoadWithIdleCoresIsNotAReason() {
        var b = Bench(); for i in 0..<12 { let a = b.add(look(Double(i) * 15, busy: 0.4) { $0.load1 = 60 }, whole: 40); #expect(a.answer == .yes && a.reasons.isEmpty, "\(i): \(a)") }
        // As it was seen on 30 December: load 24.6 on ten cores, 72% busy.
        var c = Bench(); for i in 0..<12 { #expect(c.add(look(Double(i) * 15, busy: 0.72) { $0.load1 = 24.6 }, whole: 72).answer == .yes) }
    }
    @Test func theFirstLookGoesByAllCoresTogether() {
        var b = Bench(); #expect(b.add(look(0) { $0.load1 = 60 }, whole: 40).answer == .yes, "no figure for the performance cores yet, and all together have time")
        var c = Bench(); let a = c.add(look(0) { $0.load1 = 60 }, whole: 97); #expect(a.answer == .no && a.reasons.first?.what == "processor" && a.isOverloaded)
        var d = Bench(); #expect(d.add(look(0) { $0.load1 = 60 }, whole: nil).answer == .unknown)
    }
    @Test func aLookAfterASleepGoesByAllCoresTogether() {
        var b = Bench(); for i in 0..<4 { _ = b.add(look(Double(i) * 15, busy: 0.4)) }
        let woke = b.add(look(7200, busy: 0.4, asleep: 7100) { $0.load1 = 60 }, whole: 40); #expect(woke.answer == .yes, "\(woke)")
        for i in 1..<6 { #expect(b.add(look(7200 + Double(i) * 15, busy: 0.4, asleep: 7100) { $0.load1 = 60 }, whole: 40).answer == .yes) }
    }
    @Test func busyCoresWithoutAQueueAreFine() {
        func run(_ load: Double) -> Room { var b = Bench(), r: Room?; for i in 0..<12 { r = b.add(look(Double(i) * 15, busy: 0.98) { $0.load1 = load }, whole: 98) }; return r! }
        #expect(run(10).answer == .yes && run(10).reasons.isEmpty); #expect(run(16).answer == .tight && run(16).reasons.map(\.what) == ["processor"] && !run(16).isOverloaded); #expect(run(26).answer == .no && run(26).isOverloaded)
    }
    @Test func graphicsAndTheKernelsLevelNeverDecide() {
        var b = Bench(); for i in 0..<12 { #expect(b.add(look(Double(i) * 15) { $0.gpuPercent = 100; $0.gpuMemoryBytes = 30_000_000_000; $0.memoryFreePercent = 3 }).answer == .yes) }
    }
    @Test func onlyWhatDecidesIsSevere() {
        var b = Bench(); let low = b.add(look(0) { $0.battery = .init(onBattery: true, percent: 10); $0.lowPower = true; $0.pressure = "warning"; $0.heat = "hot" })
        #expect(low.answer == .no && !low.isOverloaded && low.reasons.map(\.severe) == [true, nil] && low.reasons.first?.what == "battery"); #expect(low.more?.map(\.what) == ["heat", "power"], "\(low)")
        for (what, change) in [("memory", { $0.pressure = "critical" }), ("heat", { $0.heat = "critical" }), ("limits", { $0.processesPercent = 95 })] as [(String, (inout RawLook) -> Void)] {
            var c = Bench(); let a = c.add(look(0, change)); #expect(a.answer == .no && a.reasons.first?.what == what && a.isOverloaded == (what == "memory"))
        }
        // A battery that is low while the Mac is busy too, but not too busy: the word is still not overloaded.
        var d = Bench(), last: Room?; for i in 0..<8 { last = d.add(look(Double(i) * 15, busy: 0.95) { $0.load1 = 18; $0.battery = .init(onBattery: true, percent: 5) }, whole: 95) }
        #expect(last?.answer == .no && last?.reasons.map(\.what) == ["battery", "processor"] && last?.isOverloaded == false, "\(String(describing: last))")
    }
    @Test func availableMemoryIsFreePurgeableAndFileBacked() {
        #expect(Sensors.available(free: 1000, speculative: 300, purgeable: 50, fileBacked: 700) == 1450, "pages read ahead are in both, and count once")
        #expect(Sensors.available(free: 100, speculative: 300, purgeable: 0, fileBacked: 400) == 400)
        var m = ReadingsMaker(); let r = m.make(look(0) { $0.memoryAvailableBytes = 4_240_000_000 }).readings
        #expect(r.memoryAvailableBytes == 4_200_000_000 && r.memoryFreePercent == 70 && r.performanceCores == 8 && r.efficiencyCores == 2)
        #expect(m.make(look(15) { $0.memoryAvailableBytes = nil }).readings.memoryAvailableBytes == nil)
    }
    @Test func aReadingSaysWhatIsStillToCome() {
        var m = ReadingsMaker(); let a = m.make(look(0)).readings; #expect(a.warming == true && a.everySeconds == nil)
        let b = m.make(look(15)).readings; #expect(b.warming == nil && b.everySeconds == 15); #expect(m.make(look(7200, asleep: 7100)).readings.warming == true)
        var t = DiskTrend(); #expect(!t.isKnown(now: start)); for i in 0...10 { t.add(60_000_000_000, at: start.addingTimeInterval(Double(i) * 60)); #expect(t.isKnown(now: start.addingTimeInterval(Double(i) * 60)) == (i == 10)) }
        #expect(t.fullAt(now: start.addingTimeInterval(600)) == nil && !t.isKnown(now: start.addingTimeInterval(1000)))
    }
}

struct MeterTests {
    typealias M = AgentMeter
    func p(_ id: Int32, _ up: Int32, _ name: String = "x", born: Double = -5000) -> Proc { Proc(pid: id, parent: up, uid: 501, name: name, started: start.addingTimeInterval(born)) }
    func u(_ cpu: Double, ended: Double = 0, mb: Int64 = 100) -> ProcUse { ProcUse(cpu: cpu, ended: ended, memory: mb * 1_000_000, disk: 0) }
    func at(_ s: Double, _ t: [Proc], _ use: [Int32: ProcUse], gpu: [Int32: UInt64]? = [:], unread: Set<Int32> = [], asleep: Double = 0) -> M.Look { M.Look(at: start.addingTimeInterval(s), awake: 1000 + s - asleep, table: ProcessTable(t), use: use, gpu: gpu.map { .init(used: $0, unread: unread) }) }

    @Test func theWholeTreeCounts() {
        var m = M(); let t = [p(10, 1, "claude"), p(11, 10, "zsh"), p(12, 11, "node"), p(20, 1, "Safari")], roots = [t[0].key: "claude"]
        #expect(m.measure(at(0, t, [10: u(5), 11: u(1), 12: u(50, mb: 900), 20: u(9)]), roots: roots, name: \.name) == nil)
        let r = m.measure(at(10, t, [10: u(6), 11: u(1), 12: u(58, mb: 900), 20: u(14)], gpu: [12: 5_000_000_000]), roots: roots, name: \.name)!, x = r.trees[10]!
        #expect(x.cpu.rounded() == 90 && x.started.rounded() == 80 && x.processes == 3 && x.memory == 1_100_000_000 && x.mostly == "node" && x.gpu == 50)
        #expect(r.others.map(\.name) == ["Safari"] && r.others.first?.cpuPercent == 50)
    }
    @Test func whatCouldNotBeMeasuredIsNotIdle() {
        let start = Date(timeIntervalSince1970: 1_800_000_000), p = Proc(pid: 9, parent: 1, uid: 501, name: "claude", started: start)
        func look(_ t: Double, _ u: ProcUse?) -> AgentMeter.Look { .init(at: start.addingTimeInterval(t), awake: t, table: ProcessTable([p]), use: u.map { [9: $0] } ?? [:], gpu: nil) }
        func known(_ a: ProcUse?, _ b: ProcUse?) -> Bool? { var m = AgentMeter(); _ = m.measure(look(500, a), roots: [p.key: "claude"], name: \.name); return m.measure(look(510, b), roots: [p.key: "claude"], name: \.name)?.trees[9]?.known }
        let u = ProcUse(cpu: 1, ended: 0, memory: 1, disk: 0); #expect(known(u, u) == true && known(nil, u) == false && known(u, nil) == false)
    }
    /// An agent ran /usr/bin/top, which is setuid root, so its counters are closed. The agent and the rest of its tree are still known.
    @Test func oneClosedChildDoesNotHideTheAgent() {
        var m = M(); let t = [p(10, 1, "codex"), p(11, 10, "zsh"), p(12, 11, "top")], roots = [t[0].key: "codex"]
        func look(_ s: Double, _ use: [Int32: ProcUse], _ table: [Proc] = t, closed: Set<Int32> = [12]) -> M.Look { var l = at(s, table, use); l.unread = closed; return l }
        _ = m.measure(look(0, [10: u(5), 11: u(1)]), roots: roots, name: \.name)
        let x = m.measure(look(10, [10: u(6), 11: u(2)]), roots: roots, name: \.name)!.trees[10]!
        #expect(x.known && x.unread == 1 && x.processes == 3 && x.cpu.rounded() == 20 && x.memory == 200_000_000)
        // When top ends, its whole time lands on its parent at once: that one look is not known, the next is again.
        let y = m.measure(look(20, [10: u(7), 11: u(3, ended: 4)], Array(t.prefix(2)), closed: []), roots: roots, name: \.name)!.trees[10]!
        #expect(!y.known && y.unread == 0)
        let z = m.measure(look(30, [10: u(8), 11: u(4, ended: 4)], Array(t.prefix(2)), closed: []), roots: roots, name: \.name)!.trees[10]!
        #expect(z.known && z.cpu.rounded() == 20)
        // A child with no counters that is not known to be closed still makes the figure unknown, and so does a closed agent.
        var n = M(); _ = n.measure(at(0, t, [10: u(5), 11: u(1), 12: u(1)]), roots: roots, name: \.name)
        #expect(n.measure(at(10, t, [10: u(6), 11: u(2)]), roots: roots, name: \.name)!.trees[10]!.known == false)
        var o = M(); _ = o.measure(look(0, [11: u(1)], closed: [10, 12]), roots: roots, name: \.name)
        #expect(o.measure(look(10, [11: u(2)], closed: [10, 12]), roots: roots, name: \.name)!.trees[10]!.known == false)
    }
    @Test func shortJobsThatEndedStillCount() {
        var m = M(); let t = [p(10, 1), p(11, 10)], roots = [t[0].key: "codex"]
        _ = m.measure(at(0, t + [p(12, 11)], [10: u(1), 11: u(1, ended: 100), 12: u(4)]), roots: roots, name: \.name)
        // 12 ended after 2 more seconds, and another job came and went unseen for 7.
        let r = m.measure(at(10, t, [10: u(1), 11: u(1, ended: 113)]), roots: roots, name: \.name)!
        #expect(r.trees[10]!.cpu.rounded() == 90)
    }
    @Test func anAgentInsideAnotherIsCountedOnce() {
        var m = M(); let t = [p(10, 1), p(11, 10), p(12, 11)], roots = [t[0].key: "claude", t[1].key: "codex"]
        _ = m.measure(at(0, t, [10: u(0), 11: u(0), 12: u(0)]), roots: roots, name: \.name)
        let r = m.measure(at(10, t, [10: u(1), 11: u(2), 12: u(3)]), roots: roots, name: \.name)!
        #expect(r.trees[10]!.cpu.rounded() == 10 && r.trees[11]!.cpu.rounded() == 50 && r.trees[10]!.processes == 1)
    }
    @Test func whatAnEndedAgentHadUsedIsNotCountedAgain() {
        var m = M(); let t = [p(10, 1), p(11, 10)], roots = [t[0].key: "claude", t[1].key: "codex"]
        _ = m.measure(at(0, t, [10: u(5), 11: u(80)]), roots: roots, name: \.name)
        let r = m.measure(at(10, [t[0]], [10: u(5, ended: 81)]), roots: [t[0].key: "claude"], name: \.name)!; #expect(r.trees[10]!.cpu.rounded() == 10)
        // A detached child of the ended one is still there, and its number is not mixed up with a new process.
        var n = M(); let free = p(12, 1), all = t + [p(12, 11)]; _ = n.measure(at(0, all, [10: u(5), 11: u(80), 12: u(7)]), roots: roots, name: \.name)
        let s = n.measure(at(10, [t[0], free, p(11, 1, born: 5)], [10: u(5, ended: 81), 12: u(8), 11: u(2)]), roots: [t[0].key: "claude"], name: \.name)!; #expect(s.trees[10]!.cpu.rounded() == 10 && s.leftBehind.first?.cpu == 10)
    }
    @Test func graphicsTimeStaysWithItsOwnProcess() {
        func share(_ born: Double, _ a: [Int32: UInt64], _ b: [Int32: UInt64], bad: Set<Int32> = []) -> Double?? {
            var m = M(); let old = p(12, 1), new = p(12, 1, born: born); _ = m.measure(at(0, [old], [12: u(0)], gpu: a), roots: [old.key: "x"], name: \.name)
            return m.measure(at(10, [new], [12: u(0)], gpu: b, unread: bad), roots: [new.key: "x"], name: \.name).map { $0.trees[12]!.gpu }
        }
        #expect(share(5, [12: 8_000_000_000], [12: 2_000_000_000]) == .some(20)); #expect(share(-5000, [12: 8_000_000_000], [12: 2_000_000_000]) == .some(nil), "a counter that falls is not idle")
        #expect(share(-5000, [12: 1], [9: 1]) == .some(nil)); #expect(share(-5000, [9: 1], [12: 3_000_000_000]) == .some(30)); #expect(share(-5000, [12: 1], [12: 1], bad: [12]) == .some(nil)); #expect(share(-5000, [9: 1], [9: 1]) == .some(0))
        #expect(PrivateGPU.total([]) == nil && PrivateGPU.total([["x": 1]]) == nil && PrivateGPU.total([["accumulatedGPUTime": 2], ["accumulatedGPUTime": 3]]) == 5 && PrivateGPU.total([["accumulatedGPUTime": 2], "x"]) == nil)
    }
    @Test func aSharedServersLeftoverIsGivenNoProject() {
        func left(_ names: [[String?]]) -> String? {
            var m = M(); let a = p(10, 1), s = p(12, 10); for (i, n) in names.enumerated() { _ = m.measure(at(Double(i) * 15, [a, s], [10: u(0), 12: u(0)]), roots: [a.key: "codex"], name: \.name); m.remember(projects: n, of: a.key) }
            var moved = s; moved.parent = 1; let r = m.measure(at(Double(names.count) * 15, [moved], [12: u(0)]), roots: [:], name: \.name)!; #expect(r.leftBehind.first?.tool == "codex"); return r.leftBehind.first?.project
        }
        #expect(left([["Shop", "Docs"]]) == nil && left([["Docs", "Shop"]]) == nil && left([["Shop"], ["Docs"]]) == nil && left([["Shop", nil]]) == nil); #expect(left([["Shop", "Shop"]]) == "Shop" && left([[nil], ["Shop"], [nil]]) == "Shop")
    }
    @Test func whatAnAgentLeftIsTracedToIt() {
        var m = M(); let a = p(10, 1), s = p(12, 11), roots = [a.key: "claude"]
        _ = m.measure(at(0, [a, p(11, 10), s], [10: u(0), 11: u(0), 12: u(0)]), roots: roots, name: \.name); m.remember(projects: ["Shop"], of: a.key)
        var moved = s; moved.parent = 1                                                       // its shell ended, the agent still runs
        let still = m.measure(at(15, [a, moved], [10: u(0), 12: u(3)]), roots: roots, name: \.name)!
        #expect(still.leftBehind.isEmpty && still.trees[10]!.processes == 2 && still.trees[10]!.cpu.rounded() == 20)
        let gone = m.measure(at(30, [moved], [12: u(3)]), roots: [:], name: \.name)!
        #expect(gone.leftBehind.map(\.proc.pid) == [12] && gone.leftBehind.first?.tool == "claude" && gone.leftBehind.first?.project == "Shop" && gone.others.isEmpty)
        let reused = m.measure(at(45, [p(12, 1, born: 40)], [12: u(0)]), roots: [:], name: \.name)!    // the number now belongs to another program
        #expect(reused.leftBehind.isEmpty)
    }
    @Test func missingGraphicsAndSleep() {
        var m = M(); let t = [p(10, 1)], roots = [t[0].key: "claude"]
        _ = m.measure(at(0, t, [10: u(0)], gpu: nil), roots: roots, name: \.name)
        #expect(m.measure(at(15, t, [10: u(1)], gpu: nil), roots: roots, name: \.name)!.trees[10]!.gpu == nil)
        #expect(m.measure(at(3600, t, [10: u(2)], asleep: 3500), roots: roots, name: \.name) == nil)
        #expect(m.measure(at(3615, t, [10: u(5)], asleep: 3500), roots: roots, name: \.name)!.trees[10]!.cpu.rounded() == 20)
        #expect(PrivateGPU.pid(from: "pid 428, WindowServer") == 428); #expect(PrivateGPU.pid(from: "WindowServer") == nil)
    }
    @Test func quietIsSaidOnlyAfterTenMinutesMidTurn() {
        var q = QuietWatch(); func at(_ m: Double) -> Date { start.addingTimeInterval(m * 60) }
        #expect(q.quiet("a", midTurn: true, wrote: at(-60), started: 0, waiting: false, now: at(0)) == nil)
        #expect(q.quiet("a", midTurn: true, wrote: at(-60), started: 0, waiting: false, now: at(9)) == nil)
        #expect(q.quiet("a", midTurn: true, wrote: at(-60), started: 0, waiting: false, now: at(12)) == 720)
        #expect(q.quiet("a", midTurn: true, wrote: at(-60), started: 30, waiting: false, now: at(13)) == nil)       // a build it started is working
        #expect(q.quiet("a", midTurn: true, wrote: at(-60), started: 0, waiting: true, now: at(40)) == nil)
        #expect(q.quiet("a", midTurn: false, wrote: nil, started: 0, waiting: false, now: at(60)) == nil)
    }
    @Test func sleepIsNotQuiet() {
        // The scanner starts the watch afresh when the processor has nothing recent to compare with.
        var q = QuietWatch(); _ = q.quiet("a", midTurn: true, wrote: start, started: 0, waiting: false, now: start); q = QuietWatch()
        #expect(q.quiet("a", midTurn: true, wrote: start, started: 0, waiting: false, now: start.addingTimeInterval(1200)) == nil); #expect(q.quiet("a", midTurn: true, wrote: start, started: 0, waiting: false, now: start.addingTimeInterval(1800)) == 600)
    }
    @Test func aQuietMacIsLookedAtLessOften() {
        let one = ProcKey(pid: 1, started: start), two = ProcKey(pid: 2, started: start)
        var p = Pace(); for i in 0..<5 { p.looked(start.addingTimeInterval(Double(i) * 15), candidates: [one], busy: false) }
        #expect(p.mayWait(start.addingTimeInterval(75), candidates: [one])); #expect(!p.mayWait(start.addingTimeInterval(75), candidates: [one, two])); #expect(!p.mayWait(start.addingTimeInterval(101), candidates: [one]))
        p.looked(start.addingTimeInterval(105), candidates: [one], busy: true); #expect(!p.mayWait(start.addingTimeInterval(120), candidates: [one]))
    }
    @Test func kindsOfLeftovers() {
        #expect(Leftovers.kind(name: "node", path: "/x/node", ports: [3000]) == "server"); #expect(Leftovers.kind(name: "xcodebuild", path: "", ports: []) == "build")
        #expect(!Leftovers.matters(cpu: 0, memory: 5_000_000, ports: [], ended: start, now: start.addingTimeInterval(600))); #expect(!Leftovers.matters(cpu: 90, memory: nil, ports: [], ended: start, now: start.addingTimeInterval(30)))
    }
}
