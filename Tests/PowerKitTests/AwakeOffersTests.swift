import Foundation
import os
import Testing
import HelperCore
@testable import PowerKit

/// The list of what a rule can wait for. A page asks for it every few seconds, and making it is dear.
@Suite(.serialized) struct AwakeOffersTests {
    let watch = FakeWatch(), time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    private func engine(_ w: AwakeWatching) throws -> PowerEngine {
        let d = FileManager.default.temporaryDirectory.appending(path: "offers-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); let time = time
        return PowerEngine(HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path)), watch: w, clock: { time.withLock { $0 } })
    }
    private func pass(_ s: Double) { time.withLock { $0 += s } }

    @Test func aHundredQuestionsMakeTheListOnce() async throws {
        let e = try engine(watch), first = await e.choices(fresh: false); #expect(watch.made == 1 && first.count > 5)
        for _ in 0..<99 { #expect(await e.choices(fresh: false) == first) }; #expect(watch.made == 1)
        // An agent that begins or stops work is in the list at once, without making it anew.
        let busy = AwakeFeed(working: ["codex"], readAt: time.withLock { $0 }, drives: nil, jobs: []); await e.feed(busy)
        let now = await e.choices(fresh: false); #expect(now.first { $0.id == "agent:codex" }?.now == .yes && now != first && AwakeChoice.mark(now) != AwakeChoice.mark(first)); #expect(watch.made == 1)
    }
    @Test func aChangeAMinuteOrSomebodyWhoChoosesMakesItAnew() async throws {
        let e = try engine(watch); _ = await e.choices(fresh: false); #expect(watch.made == 1)
        watch.moved += 1; _ = await e.choices(fresh: false); #expect(watch.made == 2, "something came or went"); _ = await e.choices(fresh: false); #expect(watch.made == 2)
        pass(59); _ = await e.choices(fresh: false); #expect(watch.made == 2); pass(1); _ = await e.choices(fresh: false); #expect(watch.made == 3, "a minute old")
        pass(-3600); _ = await e.choices(fresh: false); #expect(watch.made == 4, "a clock that was set back does not keep it for an hour")
        _ = await e.choices(fresh: true); _ = await e.choices(); #expect(watch.made == 6, "the command and an open sheet always get it anew"); _ = await e.choices(fresh: false); #expect(watch.made == 6)
    }
    /// How full a drive is changes all the time and is in nobody's list. A drive or a job of ours that comes or goes is.
    @Test func onlyWhatIsInTheListCounts() {
        let w = AwakeWatch(); func ssd(_ free: Int64, _ name: String = "SSD") -> DriveInfo { DriveInfo(id: "D1", name: name, kind: .external, mountPath: "/Volumes/SSD", totalBytes: 9, freeBytes: free, keepFreeBytes: 0) }
        func moves(_ f: AwakeFeed) -> Bool { let was = w.moved; w.feed(f); return w.moved != was }
        #expect(moves(AwakeFeed(working: nil, readAt: nil, drives: [ssd(5)], jobs: []))); #expect(!moves(AwakeFeed(working: ["codex"], readAt: Date(), drives: [ssd(4)], jobs: [])))
        #expect(moves(AwakeFeed(working: nil, readAt: nil, drives: [ssd(4, "Disk")], jobs: []))); #expect(moves(AwakeFeed(working: nil, readAt: nil, drives: [ssd(4, "Disk")], jobs: [.init(id: "backup", title: "Saving chats")])))
        #expect(moves(AwakeFeed(working: nil, readAt: nil, drives: nil, jobs: [])), "not read is not the same as none"); #expect(moves(AwakeFeed(working: nil, readAt: nil, drives: [], jobs: [])))
    }
    /// Kept or made anew, on this Mac as it is: the same choices, and only what nobody announces is read again.
    @Test func theKeptListIsTheSameList() {
        let w = AwakeWatch(), made = w.choices(), kept = w.again(made); #expect(kept.map(\.id) == made.map(\.id) && kept.map(\.title) == made.map(\.title))
        for (a, b) in zip(made, kept) where a.kind != "idle" { #expect(a == b) }
    }
    /// Processor time of this program for one question of the open page, as the helper answers it.
    @Test func whatOneQuestionCosts() async throws {
        let e = try engine(AwakeWatch()); _ = await e.report(); _ = await e.choices()
        func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000 + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000 }
        func one(_ have: String?) async throws -> (Double, Int, String) {
            let t = cpu(); var r = await e.report(); let list = await e.choices(fresh: have == nil), mark = AwakeChoice.mark(list); r.choicesMark = mark; if mark != have { r.choices = list }
            let n = try Wire.encoder().encode(Wire.value(r)).count; return (cpu() - t, n, mark)
        }
        var all: [Double] = [], kept: [Double] = [], bytes = (0, 0), mark = ""
        for _ in 0..<11 { let a = try await one(nil); all.append(a.0); bytes.0 = a.1; mark = a.2 }
        for _ in 0..<11 { let b = try await one(mark); kept.append(b.0); bytes.1 = b.1; mark = b.2 }
        print("awake: made anew \(all.sorted()[5]) ms, \(bytes.0) bytes. Kept \(kept.sorted()[5]) ms, \(bytes.1) bytes"); #expect(bytes.1 < bytes.0)
    }
}
