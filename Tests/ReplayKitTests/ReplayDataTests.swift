import CoreGraphics
import Foundation
import HelperCore
import ReplayKit
import Testing

@Suite struct ReplayDataTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)

    private static func makeFact(
        mac: String? = "mac-a",
        run: String = "run-1",
        started: Date? = base,
        ended: Date? = base.addingTimeInterval(600),
        tokens: RunTokens? = RunTokens(input: 800, output: 200),
        usd: Double? = 1.50,
        usdPartial: Bool? = nil,
        subagents: Int? = nil
    ) -> RunFact {
        var fact = RunFact(mac: mac, run: run, provider: .claude, stop: .finished)
        fact.started = started
        fact.lastRequest = ended
        fact.ended = ended
        fact.tokens = tokens
        fact.usd = usd
        fact.usdPartial = usdPartial
        fact.subagents = subagents
        return fact
    }

    private static func makeNode(
        mac: String? = "mac-a",
        run: String,
        parent: String? = nil,
        isLoose: Bool? = nil,
        started: Date?,
        last: Date?,
        tokens: Int = 100,
        notCounted: Int = 0,
        cost: UsageCost? = nil
    ) -> RunBranch.Node {
        let resolvedCost = cost ?? UsageCost(usd: Double(tokens) * 0.001, priced: notCounted == 0 ? tokens : 0)
        var own = RunBranch.Sum(runs: 1, tokens: notCounted == 0 ? tokens : 0, cost: resolvedCost, notCounted: notCounted)
        if notCounted > 0 { own.cost.incomplete = true }
        var node = RunBranch.Node(mac: mac, run: run, provider: .claude, parent: parent, stop: .finished, own: own)
        node.isLoose = isLoose
        node.started = started
        node.last = last
        return node
    }

    // MARK: - Tokens Metric

    @Test func tokensOwnOnlyPreservesGapsAndRelativeSeconds() throws {
        let fact = Self.makeFact(usd: 0.75)
        let line = RunLine(points: [
            .init(at: Self.base.addingTimeInterval(15), tokens: 200),
            .init(at: Self.base.addingTimeInterval(75), tokens: 600),
            // 2-hour idle gap must stay intact in relative seconds
            .init(at: Self.base.addingTimeInterval(7275), tokens: 1000)
        ])

        let card = try ReplayCard.task(fact, line: line, branch: nil, metric: .tokens)
        #expect(card.metric == .tokens)
        #expect(card.duration == 7260)
        #expect(card.samples.map(\.seconds) == [0, 60, 7260])
        #expect(card.samples.map(\.tokens) == [200, 600, 1000])
        #expect(card.samples.allSatisfy { $0.subagents == nil })
        #expect(card.samples.allSatisfy { $0.usd == nil })
        #expect(card.totalTokens == 1000)
        #expect(card.estimatedUSD == 0.75)
        #expect(card.partial == false)
    }

    @Test func tokensWithSubagentsDoesNotDoubleCountAndMatchesBranchScope() throws {
        let fact = Self.makeFact(tokens: RunTokens(input: 1000), usd: 2.0, subagents: 1)
        let line = RunLine(points: [
            .init(at: Self.base, tokens: 300, subagents: 0),
            .init(at: Self.base.addingTimeInterval(120), tokens: 700, subagents: 250),
            .init(at: Self.base.addingTimeInterval(300), tokens: 1000, subagents: 500)
        ])
        let root = Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(300), tokens: 1000, cost: UsageCost(usd: 2.0, priced: 1000))
        let sub = Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(60), last: Self.base.addingTimeInterval(240), tokens: 500, cost: UsageCost(usd: 1.25, priced: 500))
        let branch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost(usd: 3.25, priced: 1500)))

        let card = try ReplayCard.task(fact, line: line, branch: branch, metric: .tokens)
        #expect(card.samples.map(\.tokens) == [300, 700, 1000])
        #expect(card.samples.map(\.subagents) == [0, 250, 500])
        #expect(card.totalTokens == 1500)
        #expect(card.estimatedUSD == 3.25)
        #expect(card.partial == false)
        #expect(card.branches.isEmpty)
    }

    @Test func singlePointSubMinuteTaskUsesFactSpanOrInstantFloor() throws {
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(22), tokens: RunTokens(input: 400), usd: 0.12)
        let onePoint = RunLine(points: [.init(at: Self.base.addingTimeInterval(22), tokens: 400, usd: 0.12)])

        let card = try ReplayCard.task(fact, line: onePoint, branch: nil, metric: .tokens)
        #expect(card.duration == 22)
        #expect(card.samples.count == 1)
        #expect(card.samples[0].seconds == 22)
        #expect(card.totalTokens == 400)
        #expect(card.estimatedUSD == 0.12)

        // Same-instant point with no other dates still yields a positive finite duration.
        let instantFact = Self.makeFact(started: nil, ended: nil, tokens: RunTokens(input: 400), usd: nil)
        let instantCard = try ReplayCard.task(instantFact, line: onePoint, branch: nil, metric: .tokens)
        #expect(instantCard.duration > 0 && instantCard.duration.isFinite)
        #expect(instantCard.samples[0].seconds == 0)
    }

    @Test func emptyOrMissingLineThrowsNoDataForTokensAndSpend() {
        let fact = Self.makeFact()
        for metric in [ReplayMetric.tokens, .spend] {
            #expect(throws: ReplayError.noData) {
                try ReplayCard.task(fact, line: nil, branch: nil, metric: metric)
            }
            #expect(throws: ReplayError.noData) {
                try ReplayCard.task(fact, line: RunLine(), branch: nil, metric: metric)
            }
        }
    }

    // MARK: - Spend Metric & Scope Matching

    @Test func spendUsesGenuineCumulativeUSDSeriesAndKeepsLeadingUnknownAsNil() throws {
        let fact = Self.makeFact(tokens: RunTokens(input: 1000), usd: 0.50, subagents: 1)
        let line = RunLine(points: [
            .init(at: Self.base, tokens: 200, subagents: 0, usd: nil, usdPartial: true),
            .init(at: Self.base.addingTimeInterval(60), tokens: 500, subagents: 300, usd: 0.45, usdPartial: true),
            .init(at: Self.base.addingTimeInterval(180), tokens: 1000, subagents: 600, usd: 1.20, usdPartial: true)
        ])

        let card = try ReplayCard.task(fact, line: line, branch: nil, metric: .spend)
        #expect(card.metric == .spend)
        #expect(card.samples[0].usd == nil) // unknown != zero
        #expect(card.samples[1].usd == 0.45)
        #expect(card.samples[2].usd == 1.20)
        #expect(card.totalTokens == 1600)
        #expect(card.estimatedUSD == 1.20)
        #expect(card.partial == true)
    }

    @Test func spendWithoutUSDSeriesNeverInfersSlopeAndShowsTotalAlongsideMeasuredTokens() throws {
        let fact = Self.makeFact(tokens: RunTokens(input: 1000), usd: 2.0, subagents: 1)
        let line = RunLine(points: [
            .init(at: Self.base, tokens: 100, subagents: 0),
            .init(at: Self.base.addingTimeInterval(120), tokens: 600, subagents: 200),
            .init(at: Self.base.addingTimeInterval(240), tokens: 1000, subagents: 500)
        ])
        let root = Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(240), tokens: 1000, cost: UsageCost(usd: 2.0, priced: 1000))
        let sub = Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(60), last: Self.base.addingTimeInterval(200), tokens: 500, cost: UsageCost(usd: 1.0, priced: 500))
        let branch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost(usd: 3.0, priced: 1500)))

        let card = try ReplayCard.task(fact, line: line, branch: branch, metric: .spend)
        #expect(card.samples.allSatisfy { $0.usd == nil })
        #expect(card.samples.map(\.tokens) == [100, 600, 1000])
        #expect(card.samples.map(\.subagents) == [0, 200, 500])
        #expect(card.totalTokens == 1500)
        #expect(card.estimatedUSD == 3.0)
        #expect(card.partial == false)
    }

    @Test func costScopeMustMatchTokenScopeNeverMixOwnUSDWithSubagentTokens() throws {
        // fact.usd is OWN-ONLY ($2.00), while line includes sub-agents (500 tokens) and branch is absent.
        let fact = Self.makeFact(tokens: RunTokens(input: 1000), usd: 2.0, subagents: 1)
        let lineWithSubsNoUSD = RunLine(points: [
            .init(at: Self.base, tokens: 400, subagents: 100),
            .init(at: Self.base.addingTimeInterval(120), tokens: 1000, subagents: 500)
        ])

        // On .tokens, whole-task token total is 1500 and whole-task USD is unknown (nil), never own-only $2.
        let tokensCard = try ReplayCard.task(fact, line: lineWithSubsNoUSD, branch: nil, metric: .tokens)
        #expect(tokensCard.totalTokens == 1500)
        #expect(tokensCard.estimatedUSD == nil)

        // On .spend, without branch or line USD series, whole-task spend is genuinely unavailable.
        #expect(throws: ReplayError.noData) {
            try ReplayCard.task(fact, line: lineWithSubsNoUSD, branch: nil, metric: .spend)
        }

        // Conversely, when line has NO sub-agents and branch is nil, own tokens and own USD match,
        // and fact.subagents > 0 marks the own-only card as partial.
        let ownOnlyLine = RunLine(points: [
            .init(at: Self.base, tokens: 400),
            .init(at: Self.base.addingTimeInterval(120), tokens: 1000)
        ])
        let ownSpend = try ReplayCard.task(fact, line: ownOnlyLine, branch: nil, metric: .spend)
        #expect(ownSpend.totalTokens == 1000)
        #expect(ownSpend.estimatedUSD == 2.0)
        #expect(ownSpend.partial == true)
        #expect(ownSpend.samples.allSatisfy { $0.usd == nil })
    }

    @Test func unpopulatedDefaultUsageCostIsUnknownNotZeroWhileFreePricedModelIsZero() throws {
        let fact = Self.makeFact(tokens: RunTokens(input: 1000), usd: 2.0, subagents: 1)
        let line = RunLine(points: [
            .init(at: Self.base, tokens: 500, subagents: 100),
            .init(at: Self.base.addingTimeInterval(60), tokens: 1000, subagents: 500)
        ])
        let root = Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(60), tokens: 1000, cost: UsageCost())
        let sub = Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(10), last: Self.base.addingTimeInterval(50), tokens: 500, cost: UsageCost())

        // Default UsageCost() with positive tokens and priced == 0 must resolve to nil, not $0.
        let unpricedBranch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost()))
        let tokensCard = try ReplayCard.task(fact, line: line, branch: unpricedBranch, metric: .tokens)
        #expect(tokensCard.estimatedUSD == nil)
        #expect(throws: ReplayError.noData) {
            try ReplayCard.task(fact, line: line, branch: unpricedBranch, metric: .spend)
        }

        // Genuinely priced $0 model (priced == 1500, usd == 0) keeps $0.0.
        let freeBranch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost(usd: 0, priced: 1500)))
        let freeSpend = try ReplayCard.task(fact, line: line, branch: freeBranch, metric: .spend)
        #expect(freeSpend.estimatedUSD == 0.0)
        #expect(freeSpend.partial == false)
    }

    @Test func liveLineAheadOfStaleBranchNeverShowsTotalBelowPlottedCurve() throws {
        let fact = Self.makeFact(tokens: RunTokens(input: 1000), usd: 2.0, subagents: 1)
        let root = Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(60), tokens: 1000, cost: UsageCost(usd: 2.0, priced: 1000))
        let sub = Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(10), last: Self.base.addingTimeInterval(50), tokens: 500, cost: UsageCost(usd: 1.0, priced: 500))
        let staleBranch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost(usd: 3.0, priced: 1500)))

        let fresherLineWithUSD = RunLine(points: [
            .init(at: Self.base, tokens: 1000, subagents: 500, usd: 3.0),
            .init(at: Self.base.addingTimeInterval(120), tokens: 1200, subagents: 800, usd: 4.1)
        ])
        let card1 = try ReplayCard.task(fact, line: fresherLineWithUSD, branch: staleBranch, metric: .spend)
        #expect(card1.totalTokens == 2000)
        #expect(card1.estimatedUSD == 4.1)
        #expect(card1.partial == false)

        let fresherLineNoUSD = RunLine(points: [
            .init(at: Self.base, tokens: 1000, subagents: 500),
            .init(at: Self.base.addingTimeInterval(120), tokens: 1200, subagents: 800)
        ])
        let card2 = try ReplayCard.task(fact, line: fresherLineNoUSD, branch: staleBranch, metric: .spend)
        #expect(card2.totalTokens == 2000)
        #expect(card2.estimatedUSD == 3.0)
        #expect(card2.partial == true)
    }

    /// One model without a known price: the price is a floor, and every token is still counted.
    @Test(arguments: ReplayMetric.allCases.filter { $0 != .usage }) func aMissingPriceLeavesTheTokensWhole(_ metric: ReplayMetric) throws {
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(120)), line = RunLine(points: [
            .init(at: Self.base, tokens: 0, subagents: 0, usd: 0), .init(at: Self.base.addingTimeInterval(120), tokens: 1000, subagents: 500, usd: 2, usdPartial: true)
        ])
        let root = Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(120), tokens: 1000, cost: UsageCost(usd: 2, priced: 1000))
        let sub = Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(10), last: Self.base.addingTimeInterval(50), tokens: 500, cost: UsageCost(unpriced: 500))
        let card = try ReplayCard.task(fact, line: line, branch: RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost(usd: 2, priced: 1000, unpriced: 500))), metric: metric)
        #expect(card.totalTokens == 1500 && card.estimatedUSD == 2 && card.partial && !card.tokensPartial)
        if metric != .branches { #expect(try ReplayCard.task(fact, line: line, branch: nil, metric: metric).tokensPartial == false) }
    }

    // MARK: - Branches Metric: Topology, Cycles, Missing Parents & Times

    @Test func branchesReordersOutOfOrderNodesPreservesOwnTokensAndUnknownAsNil() throws {
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(600))
        // Deliberately placed out-of-order: grandchild, child, root.
        let grand = Self.makeNode(run: "grand", parent: "mac-a/child", started: Self.base.addingTimeInterval(200), last: Self.base.addingTimeInterval(400), tokens: 0, notCounted: 1)
        var child = Self.makeNode(run: "child", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(100), last: Self.base.addingTimeInterval(500), tokens: 400, cost: UsageCost(usd: 0.4, priced: 400))
        child.whole = RunBranch.Sum(runs: 2, tokens: 9999, cost: UsageCost(usd: 9.9, priced: 9999))
        var root = Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(600), tokens: 1000, cost: UsageCost(usd: 1.0, priced: 1000))
        root.whole = RunBranch.Sum(runs: 3, tokens: 1400, cost: UsageCost(usd: 1.4, priced: 1400))

        var totalCost = UsageCost(usd: 1.4, priced: 1400)
        totalCost.incomplete = true
        let branch = RunBranch(nodes: [grand, child, root], total: .init(runs: 3, tokens: 1400, cost: totalCost, notCounted: 1))

        let card = try ReplayCard.task(fact, line: nil, branch: branch, metric: .branches)
        #expect(card.metric == .branches)
        #expect(card.duration == 600)
        #expect(card.branches.count == 3)
        // Root -> child -> grand, each with own tokens only (no double counts, unknown == nil).
        #expect(card.branches[0] == .init(parent: nil, start: 0, end: 600, tokens: 1000))
        #expect(card.branches[1] == .init(parent: 0, start: 100, end: 500, tokens: 400))
        #expect(card.branches[2] == .init(parent: 1, start: 200, end: 400, tokens: nil))
        #expect(card.totalTokens == 1400)
        #expect(card.estimatedUSD == 1.4)
        #expect(card.partial == true)
        #expect(card.tokensPartial)
    }

    @Test func branchesBreaksCyclesMissingParentsLooseNodesAndDeduplicatesIDs() throws {
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(500))
        // Root points into a cycle; self-loop; 2-cycle (cycA <-> cycB) with earlier tail child; missing parent; loose; duplicate.
        let root = Self.makeNode(run: "run-1", parent: "mac-a/cycA", started: Self.base, last: Self.base.addingTimeInterval(500), tokens: 500)
        let selfLoop = Self.makeNode(run: "self", parent: "mac-a/self", started: Self.base.addingTimeInterval(20), last: Self.base.addingTimeInterval(80), tokens: 50)
        let missingParent = Self.makeNode(run: "orphan", parent: "mac-a/does-not-exist", started: Self.base.addingTimeInterval(30), last: Self.base.addingTimeInterval(90), tokens: 60)
        let loose = Self.makeNode(run: "loose", parent: "mac-a/run-1", isLoose: true, started: Self.base.addingTimeInterval(40), last: Self.base.addingTimeInterval(100), tokens: 70)
        let cycA = Self.makeNode(run: "cycA", parent: "mac-a/cycB", started: Self.base.addingTimeInterval(100), last: Self.base.addingTimeInterval(200), tokens: 80)
        let cycB = Self.makeNode(run: "cycB", parent: "mac-a/cycA", started: Self.base.addingTimeInterval(120), last: Self.base.addingTimeInterval(250), tokens: 90)
        let tail = Self.makeNode(run: "tail", parent: "mac-a/cycB", started: Self.base.addingTimeInterval(90), last: Self.base.addingTimeInterval(300), tokens: 100)
        let duplicate = Self.makeNode(run: "loose", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(45), last: Self.base.addingTimeInterval(105), tokens: 9999)

        let branch = RunBranch(
            nodes: [root, selfLoop, missingParent, loose, cycA, cycB, tail, duplicate],
            total: .init(runs: 7, tokens: 950, cost: UsageCost(usd: 0.95, priced: 950))
        )

        let card = try ReplayCard.task(fact, line: nil, branch: branch, metric: .branches)
        #expect(card.branches.count == 7) // duplicate removed
        #expect(card.branches[0].parent == nil)
        #expect(card.branches[0].tokens == 500)
        for (i, b) in card.branches.enumerated() {
            if let p = b.parent { #expect((0..<i).contains(p)) }
            #expect(b.start >= 0 && b.end >= b.start && b.end <= card.duration)
        }
        // Verify tail preserved its parent link to cycB (not broken by picking tail first).
        let tokensToIndex = Dictionary(uniqueKeysWithValues: card.branches.enumerated().compactMap { i, b in b.tokens.map { ($0, i) } })
        #expect(card.branches[tokensToIndex[80]!].parent == nil) // cycA broke cycle
        #expect(card.branches[tokensToIndex[90]!].parent == tokensToIndex[80]) // cycB -> cycA
        #expect(card.branches[tokensToIndex[100]!].parent == tokensToIndex[90]) // tail -> cycB
        #expect(card.branches[tokensToIndex[70]!].parent == nil) // loose stays detached
        #expect(card.branches[tokensToIndex[50]!].parent == nil) // self-loop broken
        #expect(card.branches[tokensToIndex[60]!].parent == nil) // missing parent detached
    }

    @Test func branchesHandlesMissingTimesAndClockSkew() throws {
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(300))
        // Child started 10s before root (multi-Mac clock skew); another has only start; another has no times at all.
        let root = Self.makeNode(run: "run-1", started: nil, last: nil, tokens: 400) // falls back to fact dates
        let early = Self.makeNode(run: "early", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(-10), last: Self.base.addingTimeInterval(100), tokens: 200)
        let startOnly = Self.makeNode(run: "open", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(50), last: nil, tokens: 100)
        let timeless = Self.makeNode(run: "timeless", parent: "mac-a/early", started: nil, last: nil, tokens: 50)
        let branch = RunBranch(nodes: [root, early, startOnly, timeless], total: .init(runs: 4, tokens: 750, cost: UsageCost(usd: 0.75, priced: 750)))

        let card = try ReplayCard.task(fact, line: nil, branch: branch, metric: .branches)
        #expect(card.duration == 310) // from base-10 to base+300
        #expect(card.partial == true) // missing times on child nodes
        #expect(card.branches[0].start == 10 && card.branches[0].end == 310)
        for (i, b) in card.branches.enumerated() {
            #expect(b.start >= 0 && b.end >= b.start && b.end <= card.duration)
            if let p = b.parent { #expect((0..<i).contains(p)) }
        }
        // Timeless child anchored as zero-width point at its parent's start (0.0).
        let timelessBranch = try #require(card.branches.first { $0.tokens == 50 })
        #expect(timelessBranch.start == 0 && timelessBranch.end == 0)

        // When NO timestamps exist anywhere on fact, branch, or line -> noData.
        let noDateFact = Self.makeFact(started: nil, ended: nil)
        let n1 = Self.makeNode(run: "run-1", started: nil, last: nil, tokens: 100)
        let n2 = Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: nil, last: nil, tokens: 50)
        let noDateBranch = RunBranch(nodes: [n1, n2], total: .init(runs: 2, tokens: 150))
        #expect(throws: ReplayError.noData) {
            try ReplayCard.task(noDateFact, line: nil, branch: noDateBranch, metric: .branches)
        }
    }

    // MARK: - Long Tasks & Contract Caps (≤4096 Samples, ≤512 Nodes)

    @Test func longTaskThinsSamplesTo4096PreservingEndpointsAndMonotonicity() throws {
        let count = 6000
        let points = (0..<count).map { i in
            RunLine.Point(
                at: Self.base.addingTimeInterval(Double(i) * 60), // 100 hours
                tokens: (i + 1) * 100,
                subagents: i >= 1234 ? (i - 1233) * 50 : 0,
                usd: i >= 500 ? Double(i - 499) * 0.01 : nil,
                usdPartial: i < 500 ? true : nil
            )
        }
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(Double(count - 1) * 60), tokens: RunTokens(input: count * 100))
        let line = RunLine(points: points)

        let card = try ReplayCard.task(fact, line: line, branch: nil, metric: .spend)
        #expect(card.samples.count <= 4096)
        #expect(card.samples.count >= 4090)
        #expect(card.duration == Double(count - 1) * 60)
        #expect(card.samples.first?.seconds == 0)
        #expect(card.samples.last?.seconds == card.duration)
        #expect(card.samples.last?.tokens == count * 100)
        #expect(card.samples.last?.subagents == (count - 1234) * 50)
        #expect(card.samples.first?.usd == nil)
        #expect(card.samples.contains { $0.subagents == 50 })
        #expect(card.samples.contains { $0.usd == 0.01 })
        #expect(card.partial == true)
        for pair in zip(card.samples, card.samples.dropFirst()) {
            #expect(pair.1.seconds >= pair.0.seconds)
        }
    }

    @Test func largeBranchCapsAt512ValidNodesAndMarksPartial() throws {
        let fact = Self.makeFact(started: Self.base, ended: Self.base.addingTimeInterval(1000))
        var nodes: [RunBranch.Node] = [
            Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(1000), tokens: 1000)
        ]
        for i in 1..<700 {
            let parentRun = i <= 20 ? "run-1" : "sub-\(i / 2)"
            nodes.append(Self.makeNode(
                run: "sub-\(i)",
                parent: "mac-a/\(parentRun)",
                started: Self.base.addingTimeInterval(Double(i)),
                last: Self.base.addingTimeInterval(Double(i) + 10),
                tokens: 10
            ))
        }
        let branch = RunBranch(nodes: nodes, total: .init(runs: 700, tokens: 7990, cost: UsageCost(usd: 7.99, priced: 7990)))

        let card = try ReplayCard.task(fact, line: nil, branch: branch, metric: .branches)
        #expect(card.branches.count == 512)
        #expect(card.partial == true)
        #expect(card.totalTokens == 7990)
        #expect(card.estimatedUSD == 7.99)
        for (i, node) in card.branches.enumerated() {
            if let p = node.parent { #expect((0..<i).contains(p)) }
            #expect(node.start >= 0 && node.end >= node.start && node.end <= card.duration)
        }
    }

    // MARK: - Adversarial & Malicious Inputs

    @Test func rejectsUsageMetricOversizedAndInvalidInputs() throws {
        let fact = Self.makeFact()
        let goodLine = RunLine(points: [
            .init(at: Self.base, tokens: 10, usd: 0.1),
            .init(at: Self.base.addingTimeInterval(60), tokens: 20, usd: 0.2)
        ])

        // .usage is not a task metric.
        #expect(throws: ReplayError.invalidData) {
            try ReplayCard.task(fact, line: goodLine, branch: nil, metric: .usage)
        }

        // Maliciously oversized line points (> 65,536).
        let hugeLine = RunLine(points: Array(repeating: .init(at: Self.base, tokens: 1), count: 65_537))
        #expect(throws: ReplayError.tooLarge) {
            try ReplayCard.task(fact, line: hugeLine, branch: nil, metric: .tokens)
        }

        // Maliciously oversized branch nodes (> 20,000).
        let hugeNodes = (0..<20_001).map { i in
            Self.makeNode(run: i == 0 ? "run-1" : "s-\(i)", parent: i == 0 ? nil : "mac-a/run-1", started: Self.base, last: Self.base.addingTimeInterval(10))
        }
        let hugeBranch = RunBranch(nodes: hugeNodes, total: .init(runs: 20_001, tokens: 100))
        #expect(throws: ReplayError.tooLarge) {
            try ReplayCard.task(fact, line: nil, branch: hugeBranch, metric: .branches)
        }

        // Mismatched branch (belongs to a different run).
        let otherBranch = RunBranch(
            nodes: [
                Self.makeNode(run: "other-run", started: Self.base, last: Self.base.addingTimeInterval(60)),
                Self.makeNode(run: "other-sub", parent: "mac-a/other-run", started: Self.base.addingTimeInterval(10), last: Self.base.addingTimeInterval(50))
            ],
            total: .init(runs: 2, tokens: 200)
        )
        #expect(throws: ReplayError.invalidData) {
            try ReplayCard.task(fact, line: goodLine, branch: otherBranch, metric: .tokens)
        }

        // Integer overflow in RunTokens (must throw, never trap!).
        let overflowFact = Self.makeFact(tokens: RunTokens(input: .max, output: 1))
        #expect(throws: ReplayError.invalidData) {
            try ReplayCard.task(overflowFact, line: goodLine, branch: nil, metric: .tokens)
        }

        // Integer overflow in RunLine.Point (tokens + subagents).
        let overflowLine = RunLine(points: [.init(at: Self.base, tokens: .max, subagents: 1)])
        #expect(throws: ReplayError.invalidData) {
            try ReplayCard.task(fact, line: overflowLine, branch: nil, metric: .tokens)
        }

        // Invalid prices, NaN/Inf dates, reversed dates, non-monotonic cumulative values, >1e10 span.
        let badFacts: [RunFact] = [
            Self.makeFact(usd: -0.01),
            Self.makeFact(usd: .nan),
            Self.makeFact(usd: .infinity),
            Self.makeFact(usd: 1e13),
            Self.makeFact(started: Date(timeIntervalSince1970: .nan)),
            Self.makeFact(started: Self.base.addingTimeInterval(100), ended: Self.base),
            Self.makeFact(subagents: -1)
        ]
        for bad in badFacts {
            #expect(throws: ReplayError.invalidData) {
                try ReplayCard.task(bad, line: goodLine, branch: nil, metric: .tokens)
            }
        }

        let badLines: [RunLine] = [
            RunLine(points: [.init(at: Date(timeIntervalSince1970: .infinity), tokens: 10)]),
            RunLine(points: [.init(at: Self.base.addingTimeInterval(10), tokens: 10), .init(at: Self.base, tokens: 20)]),
            RunLine(points: [.init(at: Self.base, tokens: 20), .init(at: Self.base.addingTimeInterval(10), tokens: 10)]),
            RunLine(points: [.init(at: Self.base, tokens: 10, subagents: 20), .init(at: Self.base.addingTimeInterval(10), tokens: 10, subagents: 5)]),
            RunLine(points: [.init(at: Self.base, tokens: 10, usd: 2.0), .init(at: Self.base.addingTimeInterval(10), tokens: 20, usd: 1.0)]),
            RunLine(points: [.init(at: Self.base, tokens: -5)]),
            RunLine(points: [.init(at: .distantPast, tokens: 1), .init(at: .distantFuture, tokens: 2)]),
            RunLine(points: [.init(at: Self.base, tokens: 10, usd: .nan)])
        ]
        for bad in badLines {
            #expect(throws: ReplayError.invalidData) {
                try ReplayCard.task(fact, line: bad, branch: nil, metric: .tokens)
            }
        }

        // Branch with reversed node dates.
        let reversedBranch = RunBranch(
            nodes: [
                Self.makeNode(run: "run-1", started: Self.base, last: Self.base.addingTimeInterval(100)),
                Self.makeNode(run: "sub-1", parent: "mac-a/run-1", started: Self.base.addingTimeInterval(80), last: Self.base.addingTimeInterval(20))
            ],
            total: .init(runs: 2, tokens: 200)
        )
        #expect(throws: ReplayError.invalidData) {
            try ReplayCard.task(fact, line: nil, branch: reversedBranch, metric: .branches)
        }
    }

    // MARK: - Privacy & Renderer Contract Proof

    @Test func cardsContainNoPrivateStringsAndRenderThroughReplayArt() throws {
        var fact = Self.makeFact(mac: "sentinel-mac", run: "sentinel-run", usd: 2.0, subagents: 1)
        fact.project = "sentinel-project"
        fact.account = "sentinel-account"
        fact.app = "sentinel-app"
        fact.claim = "sentinel-claim"

        let line = RunLine(points: [
            .init(at: Self.base, tokens: 200, subagents: 0, usd: 0.4),
            .init(at: Self.base.addingTimeInterval(120), tokens: 700, subagents: 200, usd: 1.6),
            .init(at: Self.base.addingTimeInterval(300), tokens: 1000, subagents: 500, usd: 3.0)
        ])
        let root = Self.makeNode(mac: "sentinel-mac", run: "sentinel-run", started: Self.base, last: Self.base.addingTimeInterval(300), tokens: 1000, cost: UsageCost(usd: 2.0, priced: 1000))
        let sub = Self.makeNode(mac: "sentinel-mac", run: "sentinel-sub", parent: "sentinel-mac/sentinel-run", started: Self.base.addingTimeInterval(60), last: Self.base.addingTimeInterval(250), tokens: 500, cost: UsageCost(usd: 1.0, priced: 500))
        let branch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: UsageCost(usd: 3.0, priced: 1500)))

        for metric in [ReplayMetric.tokens, .spend, .branches] {
            let card = try ReplayCard.task(fact, line: metric == .branches ? nil : line, branch: branch, metric: metric)
            #expect(!String(describing: card).lowercased().contains("sentinel"))
            let frame = try ReplayArt.frame(card, progress: 1.0, width: ReplayArt.width, height: ReplayArt.height)
            #expect(frame.width == ReplayArt.width && frame.height == ReplayArt.height)
        }
    }
}
