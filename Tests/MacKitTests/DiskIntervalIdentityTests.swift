import Foundation
import HelperCore
import Testing
@testable import MacKit

// Earlier single-drive fixtures use one pair of totals. Give them a stable identity and one direction.
extension Dictionary where Key == UInt64, Value == DiskPair {
    init(read: UInt64, written: UInt64) { self = [1: .init(read: read, written: written)] }
}

extension RawLook.DiskCount {
    init(operations: UInt64, bytes: UInt64, waitNS: UInt64) {
        self.init(operations: .init(read: operations, written: 0), bytes: .init(read: bytes, written: 0), waitNS: .init(read: waitNS, written: 0))
    }
}

@Suite struct DiskIntervalIdentityTests {
    private typealias Drives = StatsReader.Counters.Disks
    private func live(_ a: Drives?, _ b: Drives?, sleep: Double = 0) -> LiveStats {
        let old = StatsReader.Counters(sinceStart: 100, awake: 100, disks: a)
        let now = StatsReader.Counters(sinceStart: 102 + sleep, awake: 102, disks: b)
        return StatsReader.quick(now, after: old, at: 102 + sleep, kinds: nil, memory: nil)
    }

    @Test func attachRemovalAndReplacementLeaveOneGap() {
        let a: Drives = [1: .init(read: 100_000_000, written: 0)]
        let joined: Drives = [1: .init(read: 104_000_000, written: 0), 2: .init(read: 1_000_000_000, written: 20)]
        let next: Drives = [2: .init(read: 1_000_000_000, written: 24), 1: .init(read: 108_000_000, written: 6)]
        let removed: Drives = [1: .init(read: 2_000_000_000, written: 100)]
        var swapped = removed
        swapped[3] = .init(read: 3_000_000_000, written: 300)
        for s in [live(a, joined), live(next, removed), live(next, swapped)] {
            #expect(s.isUnread(.drives) && s.diskRead == nil && s.diskWrite == nil)
        }
        let valid = live(joined, next)
        #expect(valid.diskRead == 2_000_000 && valid.diskWrite == 5 && !valid.isUnread(.drives))
        let idle = live(removed, removed)
        #expect(idle.diskRead == 0 && idle.diskWrite == 0 && !idle.isUnread(.drives))
    }

    @Test func partialStatisticsResetsAndSleepCannotLookIdleOrBusy() {
        let a: Drives = [1: .init(read: 100, written: 100), 2: .init(read: 100, written: 100)]
        let b: Drives = [1: .init(read: 500, written: 500), 2: .init(read: 99, written: 100)]
        let c: Drives = [1: .init(read: 500, written: 500), 2: .init(read: 100, written: 99)]
        for s in [live(a, b), live(a, c), live(a, nil), live(nil, a), live([:], [:]), live(a, a, sleep: 30)] {
            #expect(s.diskRead == nil && s.diskWrite == nil && s.isUnread(.drives))
        }
        let partial: [String: Any] = ["Bytes (Read)": NSNumber(value: 100)]
        #expect(DiskPair.bytes(partial) == nil)
        let bytes: [String: Any] = ["Bytes (Read)": NSNumber(value: 100), "Bytes (Write)": NSNumber(value: 0)]
        #expect(DiskPair.bytes(bytes) == DiskPair(read: 100, written: 0))
        #expect(RawLook.DiskCount.read(bytes) == nil)
    }

    @Test func aResetInOneDirectionCannotBeHiddenByTheOther() {
        let stats: [String: NSNumber] = [
            "Bytes (Read)": 100, "Bytes (Write)": 100, "Operations (Read)": 40, "Operations (Write)": 50,
            "Total Time (Read)": 120, "Total Time (Write)": 90
        ]
        for field in ["Bytes", "Operations", "Total Time"] {
            var changed = stats
            changed[field + " (Read)"] = 500
            changed[field + " (Write)"] = 1
            let a = RawLook.DiskCount.read(stats), b = RawLook.DiskCount.read(changed)
            #expect(a != nil && b != nil)
            var maker = ReadingsMaker()
            _ = maker.make(RawLook(awake: 1, sinceStart: 1, disks: a.map { ["a": $0] }))
            let r = maker.make(RawLook(awake: 3, sinceStart: 3, disks: b.map { ["a": $0] })).readings
            #expect(r.diskWaitMS == nil && r.diskBytesPerSecond == nil)
        }
    }

    @Test func largeHistoricCountersAreSubtractedBeforeAdding() {
        let a: Drives = [1: .init(read: .max - 4, written: 1), 2: .init(read: 3, written: 2)]
        let b: Drives = [1: .init(read: .max, written: 1), 2: .init(read: 5, written: 2)]
        let s = live(a, b)
        #expect(s.diskRead == 3 && s.diskWrite == 0)
    }

    @Test func ordinaryRatesRequireTheSameCompleteDrivesAndRecoverOnTheNextPair() {
        var maker = ReadingsMaker()
        func sample(_ t: Double, _ drives: [String: RawLook.DiskCount]?) -> MacReadings {
            maker.make(RawLook(awake: t, sinceStart: t, disks: drives)).readings
        }
        let a = RawLook.DiskCount(operations: 100, bytes: 100_000_000, waitNS: 100)
        let b = RawLook.DiskCount(operations: 200, bytes: 104_000_000, waitNS: 200_000_100)
        let c = RawLook.DiskCount(operations: 300, bytes: 110_000_000, waitNS: 500_000_100)
        _ = sample(0, ["a": a])
        let added = sample(2, ["a": b, "b": a])
        let valid = sample(4, ["b": b, "a": c])
        #expect(valid.diskBytesPerSecond == 5_000_000 && valid.diskWaitMS == 3)
        let swapped = sample(6, ["a": c, "c": a])
        let removed = sample(8, ["a": c])
        var reset = c
        reset.bytes = .init(read: 1, written: 200_000_000)
        let restarted = sample(10, ["a": reset])
        let missing = sample(12, nil)
        let first = sample(14, ["a": a])
        for r in [added, swapped, removed, restarted, missing, first] {
            #expect(r.diskBytesPerSecond == nil && r.diskWaitMS == nil && r.unread.contains("disk wait"))
        }
        let idle = sample(16, ["a": a])
        #expect(idle.diskBytesPerSecond == 0 && idle.diskWaitMS == 0 && !idle.unread.contains("disk wait"))
    }
}
