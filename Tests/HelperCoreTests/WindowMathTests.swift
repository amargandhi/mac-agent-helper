import Foundation
import HelperCore
import Testing

@Suite struct WindowMathTests {
    private let now = Date(timeIntervalSince1970: 1_735_689_600)
    private let job = JobSize(kind: "chat", provider: .claude, model: "m", effort: nil, speed: "standard", count: 20, tokens: .init(newInput: 2, cacheRead: 6, cacheWrite: 2, output: 4), mean: 10, low: 4, middle: 9, high: 16, spread: 5, hour: nil)
    private func sample(_ work: Double, _ account: String = "a") -> WindowSample {
        .init(resetsAt: now, hitAt: now, low: work * 2, high: work * 2, offer: 0.5, account: account)
    }

    @Test func cleanAndMedian() throws {
        var edge = sample(50); edge.low = 85
        #expect(edge.isClean)
        edge.low = 84
        #expect(!edge.isClean && !sample(0).isClean)
        var a = [10,75,90,100,100].map { sample($0) } + [edge]
        #expect(WindowMath.size(a, account: "a") == nil)
        a += [sample(110,"b"),sample(120,"b")]
        let all = try #require(WindowMath.size(a, account: "a"))
        #expect(all.basis == .allAccounts && all.windows == 6 && all.missing == 1 && all.work == 100)
        #expect(all.low == 82.5 && all.high == 115)
        a.append(sample(110))
        let own = try #require(WindowMath.size(a, account: "a"))
        #expect(own.basis == .account && own.windows == 5 && own.missing == 1 && own.work == 100)
        let narrow = try #require(WindowMath.size(Array(repeating: sample(100), count: 5), account: nil))
        #expect(narrow.low == 90 && narrow.high >= 110)
    }

    @Test func fit() {
        let size = Capacity.Size(work: 100, low: 80, high: 120, windows: 5, basis: .account)
        #expect(WindowMath.fit(full: size, share: 0.5, offer: 0.5, job: job) == .init(middle: 10, low: 6, high: 13))
        var wide = job; wide.middle = 15; wide.spread = 80
        #expect(WindowMath.fit(full: size, share: 1, offer: 1, job: wide).high == 10)
        var even = job; even.spread = 0
        #expect(WindowMath.fit(full: size, share: 0.25, offer: 1, job: even) == .init(middle: 2, low: 2, high: 3))
    }

    @Test func takes() {
        let size = Capacity.Size(work: 100, low: 80, high: 120, windows: 5, basis: .account)
        let r = WindowMath.takes(jobs: 4, job: job, size: size, offer: 0.5)
        #expect(r.middle == 0.2 && abs(r.low - 13.6 / 120) < 1e-10 && abs(r.high - 0.33) < 1e-10)
        var wide = job; wide.spread = 10
        #expect(WindowMath.takes(jobs: 1, job: wide, size: size, offer: 1).low == 0)
    }

    @Test func cachedShare() throws {
        let data = try JSONEncoder().encode(job.tokens)
        #expect(try JSONDecoder().decode([String: Double].self, from: data)["cachedShare"] == 0.6)
        #expect(JobSize.Tokens(newInput: 0, cacheRead: 0, cacheWrite: 0, output: 4).cachedShare == nil)
    }

    @Test func missingResetKeepsOnlyTheMeasuredRemainder() {
        let size = Capacity.Size(work: 120, low: 100, high: 140, windows: 5, basis: .account)
        var a = WindowMath.Slot(account: "a", size: size, offer: 1, left: 0, resetsAt: nil, length: 18000)
        #expect(WindowMath.split(jobs: 8, accounts: [a], job: job, now: now).parts.isEmpty)
        a.left = 0.5
        let plan = WindowMath.split(jobs: 8, accounts: [a], job: job, now: now)
        #expect(plan.parts.map(\.jobs) == [5] && plan.notPlaced == 3)
    }

    @Test func exhaustedWeekNeedsAResetEvenWithoutARate() {
        let size = Capacity.Size(work: 120, low: 100, high: 140, windows: 5, basis: .account)
        for rate in [Double?.none, 0] {
            var a = WindowMath.Slot(account: "a", size: size, offer: 1, left: 1, resetsAt: now + 200, length: 18000, weekLeft: 0, weekPerWindow: rate)
            #expect(WindowMath.split(jobs: 1, accounts: [a], job: job, now: now).notPlaced == 1)
            a.weekResetsAt = now + 100
            #expect(WindowMath.split(jobs: 1, accounts: [a], job: job, now: now).parts.first?.from == now + 100)
        }
    }

    @Test func anOfferThatEndsWhileTheWeekIsWaitedForIsNotSpent() {
        let size = Capacity.Size(work: 10, low: 10, high: 10, windows: 5, basis: .account)
        var a = WindowMath.Slot(account: "a", size: size, offer: 0.5, left: 1, resetsAt: now + 14400, length: 18000, offerEnds: now + 3600)
        a.modelWeeks = [.init(left: 0, perWindow: nil, resetsAt: now + 7200)]
        #expect(WindowMath.split(jobs: 2, accounts: [a], job: job, now: now).parts == [.init(account: "a", from: now + 7200, until: now + 14400, jobs: 1), .init(account: "a", from: now + 14400, until: now + 32400, jobs: 1)])
        a.offerEnds = now + 10800
        #expect(WindowMath.split(jobs: 2, accounts: [a], job: job, now: now).parts.map(\.jobs) == [2])
    }

    @Test func thePlanIsDoneWithItsLastPartNotTheOneAddedLast() {
        let size = Capacity.Size(work: 10, low: 10, high: 10, windows: 5, basis: .account)
        let a = WindowMath.Slot(account: "a", size: size, offer: 1, left: 1, resetsAt: now + 7200, length: 18000)
        var b = WindowMath.Slot(account: "b", size: size, offer: 1, left: 1, resetsAt: now + 14400, length: 18000)
        b.modelWeeks = [.init(left: 100, perWindow: 10, resetsAt: now + 3600)]
        let plan = WindowMath.split(jobs: 2, accounts: [a, b], job: job, now: now)
        #expect(plan.parts.map(\.until) == [now + 7200, now + 3600] && plan.doneBy == now + 7200)
    }

    @Test func split() {
        let size = Capacity.Size(work: 120, low: 100, high: 140, windows: 5, basis: .account)
        let a = WindowMath.Slot(account: "a", size: size, offer: 0.5, left: 0.5, resetsAt: now + 200, length: 18000, offerEnds: now + 150)
        let b = WindowMath.Slot(account: "b", size: size, offer: 1, left: 1, resetsAt: now + 100, length: 18000, weekLeft: 4, weekPerWindow: 20, weekResetsAt: now + 18100)
        let plan = WindowMath.split(jobs: 25, accounts: [a,b], job: job, now: now)
        #expect(plan.parts.map(\.account) == ["b","a","a","b"])
        #expect(plan.parts.map(\.jobs) == [2,10,10,3])
        #expect(plan.doneBy == now + 36100 && plan.notPlaced == 0)
        var blocked = b; blocked.weekResetsAt = nil
        let short = WindowMath.split(jobs: 10, accounts: [blocked], job: job, now: now)
        #expect(short.notPlaced == 8 && short.doneBy == now + 100)
        blocked.weekLeft = 6
        let exact = WindowMath.split(jobs: 3, accounts: [blocked], job: job, now: now)
        #expect(exact.parts.map(\.jobs) == [3])
    }
}
