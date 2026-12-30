import Foundation
import HelperCore
import Testing
@testable import AppUI

@Suite @MainActor struct DashSeriesCoverageTests {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private func names(_ count: Int) -> [String] { (0..<count).map { "disk/test/\($0)" }.sorted() }
    private func answer(_ lines: [Series]) -> Answer { Answer(req: "test", data: Wire.value(lines)) }
    private func line(_ id: String, _ points: [SeriesPoint] = []) -> Series {
        Series(id: id, title: "", unit: "GB", points: points)
    }

    @Test(arguments: [0, 60, 61, 121])
    func boundedColdAndWarmReads(_ count: Int) async throws {
        let reads = DashReads(model: AppModel(socket: "")), all = names(count)
        let input = Array(all.reversed()) + all.prefix(2), from = now.addingTimeInterval(-3600)
        var requests: [[String]] = [], starts: [Date] = [], ends: [Date] = []
        reads.request = { verb, args, _ in
            #expect(verb == "series")
            let ids = try #require(args["names"]).items.compactMap(\.string)
            requests.append(ids)
            starts.append(try #require(args["from"]?.date)); ends.append(try #require(args["to"]?.date))
            return answer(ids.reversed().map { line($0) })
        }
        for step in [0.0, 65.0] {
            requests = []; starts = []; ends = []
            let end = now.addingTimeInterval(step)
            await reads.load(input, from: from, to: end.addingTimeInterval(0.75))
            #expect(requests.count == (count + 59) / 60)
            #expect(requests.allSatisfy { (1...60).contains($0.count) && $0 == $0.sorted() })
            #expect(requests.flatMap { $0 }.sorted() == all)
            let start = step == 0 ? from.addingTimeInterval(-360) : now.addingTimeInterval(-60)
            #expect(starts.allSatisfy { $0 == start } && ends.allSatisfy { $0 == end })
            #expect(all.allSatisfy { reads.track($0)?.isPartial == false && reads.track($0)?.points == [] && reads.track($0)?.to == end })
        }
    }

    @Test func outOfOrderPiecesKeepMinimaAndOnlyMissingNamesHaveGaps() async throws {
        let reads = DashReads(model: AppModel(socket: "")), all = names(121)
        let from = now.addingTimeInterval(-17 * 3600), start = from.addingTimeInterval(-360)
        let middle = start.addingTimeInterval(DashReads.piece), last = middle.addingTimeInterval(DashReads.piece)
        var active = 0, peak = 0, calls = 0
        reads.request = { _, args, _ in
            let ids = try #require(args["names"]).items.compactMap(\.string)
            let a = try #require(args["from"]?.date), b = try #require(args["to"]?.date)
            active += 1; calls += 1; peak = max(peak, active)
            defer { active -= 1 }
            if a == start { try await Task.sleep(for: .milliseconds(20)) }
            if a == middle && ids.contains(all[120]) { throw Failure(.failed, "Test failure") }
            let lines = ids.reversed().compactMap { id -> Series? in
                if a == middle && id == all[0] { return nil }
                if id == all[1] { return line(id) }
                return line(id, [.init(at: a, value: 8), .init(at: a.addingTimeInterval(5), value: a == last ? 1 : 7), .init(at: b, value: 8)])
            }
            return answer(lines + [line("unrequested")])
        }
        await reads.load(all, from: from, to: now)
        #expect(calls == 9 && peak <= 3)
        #expect(reads.track("unrequested") == nil)
        #expect(all.filter { reads.track($0)?.isPartial == true } == [all[0], all[120]])
        #expect(reads.track(all[1])?.points == [])
        let whole = try #require(reads.track(all[60])?.points)
        #expect(whole.count == 7 && whole.compactMap(\.value).min() == 1)
        #expect(zip(whole, whole.dropFirst()).allSatisfy { $0.at < $1.at })
        for id in [all[0], all[120]] {
            let points = try #require(reads.track(id)?.points)
            #expect(points.map(\.value) == [8, 7, 8, nil, 8, 1, 8])
            let gap = try #require(points.first { $0.value == nil })
            #expect(gap.at > middle && gap.at < last)
        }
    }

    @Test func aMissingUpdatePreservesTheCursorUntilRecovery() async throws {
        let reads = DashReads(model: AppModel(socket: "")), all = names(61)
        let from = now.addingTimeInterval(-3600), missing = all[60]
        let before = SeriesPoint(at: now.addingTimeInterval(-20), value: 2)
        for id in all { reads.keep([before], for: id, from: from, to: now) }
        var omit = true
        reads.request = { _, args, _ in
            let ids = try #require(args["names"]).items.compactMap(\.string)
            if ids.contains(missing) {
                #expect(args["from"]?.date == now.addingTimeInterval(-60))
                if omit { return answer([]) }
            }
            return answer(ids.map { line($0, [before, .init(at: now, value: nil), .init(at: now.addingTimeInterval(10), value: 0)]) })
        }
        await reads.load(all, from: from, to: now.addingTimeInterval(65))
        let stale = try #require(reads.track(missing))
        #expect(stale.isPartial && stale.to == now && stale.points.first == before)
        #expect(stale.points.map(\.value) == [2, nil])
        #expect(reads.track(all[0])?.isPartial == false)
        omit = false
        await reads.load(all, from: from, to: now.addingTimeInterval(130))
        let recovered = try #require(reads.track(missing))
        #expect(!recovered.isPartial && recovered.to == now.addingTimeInterval(130))
        #expect(recovered.points.map(\.value) == [2, nil, 0])
    }

    @Test func incompleteHistoryRetriesAndFinishedSlicesNeverCacheOmissions() async {
        let reads = DashReads(model: AppModel(socket: "")), from = now.addingTimeInterval(-3600)
        var omit = true, calls = 0
        reads.request = { _, args, _ in
            calls += 1
            let ids = try #require(args["names"]).items.compactMap(\.string)
            return answer(ids.filter { !omit || $0 != "missing" }.map { line($0) })
        }
        let ids = ["empty", "missing"]
        await reads.load(ids, from: from, to: now)
        #expect(reads.track("missing")?.isPartial == true && reads.track("empty")?.isPartial == false)
        #expect(!reads.hasRead(ids, since: now))
        let first = await reads.slice(ids, from: from, to: now)
        #expect(first == nil)
        omit = false
        await reads.load(ids, from: from, to: now.addingTimeInterval(301))
        #expect(reads.track("missing")?.isPartial == false && calls == 4)
        let complete = await reads.slice(ids, from: from, to: now)
        let cached = await reads.slice(Array(ids.reversed()), from: from, to: now)
        #expect(complete?.count == 2 && cached == complete && calls == 5)
    }

    @Test(arguments: [5.0, 65.0, 605.0])
    func reopeningKeepsOnlyTheSelectedGraphs(_ delay: Double) async {
        let reads = DashReads(model: AppModel(socket: "")), all = names(61)
        let from = now.addingTimeInterval(-3600), end = now.addingTimeInterval(delay)
        for id in all + ["hidden"] { reads.keep([], for: id, from: from, to: now) }
        var calls = 0
        reads.request = { _, args, _ in
            calls += 1
            let ids = try #require(args["names"]).items.compactMap(\.string)
            #expect(args["from"]?.date == now.addingTimeInterval(-60))
            #expect(args["to"]?.date == end && !ids.contains("hidden"))
            return answer(ids.map { line($0) })
        }
        reads.rest(keeping: .init(part: .compare, isSeen: true, names: all))
        #expect(calls == 0 && reads.track("hidden") == nil)
        await reads.load(all, from: from.addingTimeInterval(delay), to: end)
        #expect(calls == 2 && reads.hasRead(all, since: end))
    }

    @Test func cancellationStopsTheQueueBeforePublishing() async {
        let reads = DashReads(model: AppModel(socket: "")), all = names(121)
        let from = now.addingTimeInterval(-170 * 3600)
        var task: Task<Void, Never>?, calls = 0
        reads.request = { _, _, _ in
            calls += 1; task?.cancel()
            await Task.yield()
            return answer([])
        }
        task = Task { await reads.load(all, from: from, to: now) }
        await task?.value
        #expect((1...3).contains(calls) && reads.trackProblem == nil)
        #expect(reads.points(for: all).isEmpty)
    }
}
