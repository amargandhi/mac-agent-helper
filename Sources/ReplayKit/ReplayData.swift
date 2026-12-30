import Foundation
import HelperCore

public extension ReplayCard {
    /// Builds an anonymous replay card for one task from genuine recorded measurements.
    ///
    /// Supports `.tokens`, `.spend` and `.branches` (rejects `.usage` as `.invalidData`).
    /// Never invents token counts, USD curves or timestamps, never double-counts sub-agents
    /// into the main run, keeps unknown values as `nil` rather than zero, and ensures
    /// `estimatedUSD` always matches the scope of `totalTokens`.
    static func task(
        _ fact: RunFact,
        line: RunLine?,
        branch: RunBranch?,
        metric: ReplayMetric = .tokens
    ) throws -> ReplayCard {
        guard metric != .usage else { throw ReplayError.invalidData }

        let validFact = try ReplayData.validate(fact)
        let validBranch = try branch.flatMap { try ReplayData.validate($0, for: fact) }
        let validLine = try line.map { try ReplayData.validate($0) }

        switch metric {
        case .tokens, .spend:
            return try ReplayData.makeLineCard(
                fact: validFact,
                line: validLine,
                branch: validBranch,
                metric: metric
            )
        case .branches:
            return try ReplayData.makeBranchCard(
                fact: validFact,
                line: validLine,
                branch: validBranch
            )
        case .usage:
            throw ReplayError.invalidData
        }
    }
}

private enum ReplayData {
    static let maxSamples = 4096
    static let maxBranches = 512
    static let maxAcceptedLinePoints = 65_536
    static let maxAcceptedBranchNodes = 20_000
    static let maxDuration = 1e10
    static let maxPrice = 1e12
    static let minimumInstantDuration = 1.0
    static let usdMonotonicTolerance = 1e-9

    struct ValidatedFact {
        let id: String
        let started: Double?
        let ended: Double?
        let lastRequest: Double?
        let activeSeconds: Double?
        let ownTokens: Int?
        let ownUSD: Double?
        let ownUSDPartial: Bool
        let hasKnownSubagents: Bool

        var latestEnd: Double? { ended ?? lastRequest }
    }

    struct ValidatedSum {
        let runs: Int
        let notCounted: Int
        let knownTokens: Int?
        let usd: Double?
        let costIncomplete: Bool
        let costIsFloor: Bool
        let costIsDefaultUnpopulated: Bool
    }

    struct ValidatedNode {
        let id: String
        let parentID: String?
        let isLoose: Bool
        let started: Double?
        let last: Double?
        let own: ValidatedSum
    }

    struct ValidatedBranch {
        let nodes: [ValidatedNode]
        let rootIndex: Int
        let total: ValidatedSum
        let left: Int
    }

    struct ValidatedPoint {
        let epoch: Double
        let tokens: Int
        let subagents: Int
        let usd: Double?
        let usdPartial: Bool
    }

    struct ValidatedLine {
        let points: [ValidatedPoint]
        let hasSubagentSeries: Bool
        let hasUSDSeries: Bool
        let lastUSD: Double?
        let usdPartial: Bool
    }

    // MARK: - Primitive Validators

    static func finiteEpoch(_ date: Date?) throws -> Double? {
        guard let date else { return nil }
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { throw ReplayError.invalidData }
        return seconds
    }

    static func validPrice(_ price: Double?) throws -> Double? {
        guard let price else { return nil }
        guard price.isFinite, (0...maxPrice).contains(price) else { throw ReplayError.invalidData }
        return price == 0 ? 0.0 : price
    }

    static func safeAdd(_ lhs: Int, _ rhs: Int) throws -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw ReplayError.invalidData }
        return sum
    }

    static func validatedTokens(_ tokens: RunTokens?) throws -> Int? {
        guard let tokens else { return nil }
        guard tokens.input >= 0, tokens.cacheRead >= 0, tokens.cacheWrite >= 0, tokens.output >= 0,
              (tokens.thinking ?? 0) >= 0
        else { throw ReplayError.invalidData }
        let a = try safeAdd(tokens.input, tokens.cacheRead)
        let b = try safeAdd(a, tokens.cacheWrite)
        return try safeAdd(b, tokens.output)
    }

    static func validate(_ sum: RunBranch.Sum) throws -> ValidatedSum {
        guard sum.runs >= 0, sum.tokens >= 0, sum.notCounted >= 0, sum.notCounted <= sum.runs,
              sum.cost.priced >= 0, sum.cost.unpriced >= 0, sum.cost.fast >= 0
        else { throw ReplayError.invalidData }

        let knownTokens = sum.known
        let rawUSD = try validPrice(sum.cost.usd)
        let isDefaultUnpopulated = (rawUSD == 0 && sum.cost.priced == 0 && sum.cost.unpriced == 0 && !sum.cost.incomplete)

        let resolvedUSD: Double?
        if knownTokens == nil {
            resolvedUSD = nil
        } else if let rawUSD {
            // Unknown != zero: default unpopulated UsageCost() with positive tokens is unpriced, not $0.
            if rawUSD == 0 && sum.cost.priced == 0 && (sum.tokens > 0 || sum.notCounted > 0) {
                resolvedUSD = nil
            } else {
                resolvedUSD = rawUSD
            }
        } else {
            resolvedUSD = nil
        }

        return ValidatedSum(
            runs: sum.runs,
            notCounted: sum.notCounted,
            knownTokens: knownTokens,
            usd: resolvedUSD,
            costIncomplete: sum.cost.incomplete,
            costIsFloor: sum.cost.isFloor,
            costIsDefaultUnpopulated: isDefaultUnpopulated
        )
    }

    static func validate(_ fact: RunFact) throws -> ValidatedFact {
        let started = try finiteEpoch(fact.started)
        let ended = try finiteEpoch(fact.ended)
        let lastRequest = try finiteEpoch(fact.lastRequest)
        _ = try finiteEpoch(fact.stopAt)

        if let started, let ended, ended < started { throw ReplayError.invalidData }
        if let started, let lastRequest, lastRequest < started { throw ReplayError.invalidData }

        let activeSeconds: Double?
        if let active = fact.activeSeconds {
            guard active.isFinite, active >= 0, active <= maxDuration else { throw ReplayError.invalidData }
            activeSeconds = active == 0 ? 0.0 : active
        } else {
            activeSeconds = nil
        }

        if let subagents = fact.subagents, subagents < 0 {
            throw ReplayError.invalidData
        }

        return ValidatedFact(
            id: fact.id,
            started: started,
            ended: ended,
            lastRequest: lastRequest,
            activeSeconds: activeSeconds,
            ownTokens: try validatedTokens(fact.tokens),
            ownUSD: try validPrice(fact.usd),
            ownUSDPartial: fact.usdPartial == true,
            hasKnownSubagents: (fact.subagents ?? 0) > 0
        )
    }

    static func validate(_ branch: RunBranch, for fact: RunFact) throws -> ValidatedBranch? {
        guard branch.nodes.count <= maxAcceptedBranchNodes else { throw ReplayError.tooLarge }
        let left = branch.left ?? 0
        guard left >= 0 else { throw ReplayError.invalidData }

        let total = try validate(branch.total)

        if branch.nodes.isEmpty {
            if total.runs > 0 || left > 0 { throw ReplayError.invalidData }
            return nil
        }

        var uniqueNodes: [ValidatedNode] = []
        uniqueNodes.reserveCapacity(branch.nodes.count)
        var seenIDs = Set<String>()
        seenIDs.reserveCapacity(branch.nodes.count)
        var rootIndex: Int?

        for node in branch.nodes {
            let started = try finiteEpoch(node.started)
            let last = try finiteEpoch(node.last)
            if let started, let last, last < started { throw ReplayError.invalidData }
            let own = try validate(node.own)
            if let whole = node.whole { _ = try validate(whole) }

            let nodeID = node.id
            guard seenIDs.insert(nodeID).inserted else { continue }
            if nodeID == fact.id { rootIndex = uniqueNodes.count }
            uniqueNodes.append(ValidatedNode(
                id: nodeID,
                parentID: node.parent,
                isLoose: node.isLoose == true,
                started: started,
                last: last,
                own: own
            ))
        }

        guard let rootIndex else { throw ReplayError.invalidData }

        return ValidatedBranch(
            nodes: uniqueNodes,
            rootIndex: rootIndex,
            total: total,
            left: left
        )
    }

    static func validate(_ line: RunLine) throws -> ValidatedLine {
        guard line.points.count <= maxAcceptedLinePoints else { throw ReplayError.tooLarge }

        for stretch in line.work {
            guard let from = try finiteEpoch(stretch.from), let to = try finiteEpoch(stretch.to), to >= from else {
                throw ReplayError.invalidData
            }
        }
        for stop in line.held {
            guard let at = try finiteEpoch(stop.at) else { throw ReplayError.invalidData }
            if let until = try finiteEpoch(stop.until), until < at { throw ReplayError.invalidData }
        }

        var validated: [ValidatedPoint] = []
        validated.reserveCapacity(line.points.count)

        var prevEpoch = -Double.infinity
        var prevTokens = 0
        var prevSubagents = 0
        var prevUSD: Double?
        var hasSubagentSeries = false
        var hasUSDSeries = false
        var anyUSDPartial = false
        var anyUnpricedPointWithTokens = false
        var sawNilUSDAfterKnownUSD = false

        for point in line.points {
            guard let epoch = try finiteEpoch(point.at) else { throw ReplayError.invalidData }
            guard point.tokens >= 0, point.subagents >= 0 else { throw ReplayError.invalidData }
            let total = try safeAdd(point.tokens, point.subagents)

            if !validated.isEmpty {
                guard epoch >= prevEpoch, point.tokens >= prevTokens, point.subagents >= prevSubagents else {
                    throw ReplayError.invalidData
                }
            }

            let rawUSD = try validPrice(point.usd)
            let normalizedUSD: Double?
            if let rawUSD {
                if let prevUSD {
                    guard rawUSD + usdMonotonicTolerance >= prevUSD else { throw ReplayError.invalidData }
                    normalizedUSD = max(prevUSD, rawUSD)
                } else {
                    normalizedUSD = rawUSD
                }
                prevUSD = normalizedUSD
                hasUSDSeries = true
            } else {
                normalizedUSD = nil
                if total > 0 { anyUnpricedPointWithTokens = true }
                if hasUSDSeries { sawNilUSDAfterKnownUSD = true }
            }

            if point.subagents > 0 { hasSubagentSeries = true }
            if point.usdPartial == true { anyUSDPartial = true }

            validated.append(ValidatedPoint(
                epoch: epoch,
                tokens: point.tokens,
                subagents: point.subagents,
                usd: normalizedUSD,
                usdPartial: point.usdPartial == true
            ))

            prevEpoch = epoch
            prevTokens = point.tokens
            prevSubagents = point.subagents
        }

        let usdPartial = anyUSDPartial || (hasUSDSeries && (anyUnpricedPointWithTokens || sawNilUSDAfterKnownUSD))

        return ValidatedLine(
            points: validated,
            hasSubagentSeries: hasSubagentSeries,
            hasUSDSeries: hasUSDSeries,
            lastUSD: prevUSD,
            usdPartial: usdPartial
        )
    }

    // MARK: - Tokens & Spend Cards

    static func makeLineCard(
        fact: ValidatedFact,
        line: ValidatedLine?,
        branch: ValidatedBranch?,
        metric: ReplayMetric
    ) throws -> ReplayCard {
        guard let line, !line.points.isEmpty else { throw ReplayError.noData }

        let firstEpoch = line.points.first!.epoch
        let lastEpoch = line.points.last!.epoch
        let (origin, duration) = try lineOriginAndDuration(
            firstEpoch: firstEpoch,
            lastEpoch: lastEpoch,
            fact: fact
        )

        let selected = thinPoints(
            line.points,
            maxCount: maxSamples,
            hasSubagents: line.hasSubagentSeries,
            hasUSD: line.hasUSDSeries
        )

        var samples: [ReplayCard.Sample] = []
        samples.reserveCapacity(selected.count)
        var lastSeconds = 0.0
        for point in selected {
            let rawSeconds = point.epoch - origin
            guard rawSeconds.isFinite else { throw ReplayError.invalidData }
            let clamped = min(duration, max(lastSeconds, rawSeconds))
            let seconds = clamped == 0 ? 0.0 : clamped
            samples.append(ReplayCard.Sample(
                seconds: seconds,
                tokens: point.tokens,
                subagents: line.hasSubagentSeries ? point.subagents : nil,
                usd: point.usd
            ))
            lastSeconds = seconds
        }

        let lastPoint = line.points.last!
        let lineTotal = try safeAdd(lastPoint.tokens, lastPoint.subagents)

        let totalTokens: Int?
        let estimatedUSD: Double?
        let partial: Bool
        let tokensPartial: Bool

        if let branch {
            // Whole-task scope from RunBranch (own + all sub-agents).
            let branchTokens = branch.total.knownTokens
            let lineExceedsBranch = branchTokens.map { lineTotal > $0 } ?? false
            let tokens = lineExceedsBranch ? lineTotal : (branchTokens ?? lineTotal)
            let hasIncompleteTokenCoverage = branch.total.notCounted > 0 || branch.total.costIncomplete
            let canUseFactOwnUSD = branch.total.runs == 1
                && branch.total.notCounted == 0
                && branch.total.costIsDefaultUnpopulated
                && !line.hasSubagentSeries
                && !fact.hasKnownSubagents

            let usd: Double?
            if lineExceedsBranch {
                // RunLine is fresher than RunBranch: prefer line's matching USD series;
                // otherwise branch's USD is only a partial floor for the smaller subset.
                usd = line.hasUSDSeries ? line.lastUSD : branch.total.usd
            } else if let branchUSD = branch.total.usd {
                usd = branchUSD
            } else if line.hasUSDSeries {
                usd = line.lastUSD
            } else if canUseFactOwnUSD {
                usd = fact.ownUSD
            } else {
                usd = nil
            }

            let hasCostPartial = (usd != nil || line.hasUSDSeries)
                && (branch.total.costIsFloor || line.usdPartial || fact.ownUSDPartial || (lineExceedsBranch && !line.hasUSDSeries))

            totalTokens = tokens
            estimatedUSD = usd
            tokensPartial = hasIncompleteTokenCoverage
            partial = hasIncompleteTokenCoverage || hasCostPartial
        } else if line.hasSubagentSeries {
            // Whole-task scope from RunLine (own + sub-agents).
            // Never substitute fact.usd (own-only) for whole-task spend.
            let usd = line.hasUSDSeries ? line.lastUSD : nil
            let hasCostPartial = (usd != nil || line.hasUSDSeries) && (line.usdPartial || fact.ownUSDPartial)
            totalTokens = lineTotal
            estimatedUSD = usd
            tokensPartial = false
            partial = hasCostPartial
        } else {
            // Own-only scope: token scope and cost scope both cover the main run alone.
            let usd = line.hasUSDSeries ? line.lastUSD : fact.ownUSD
            let hasCostPartial = (usd != nil || line.hasUSDSeries) && (line.usdPartial || fact.ownUSDPartial)
            totalTokens = lastPoint.tokens
            estimatedUSD = usd
            tokensPartial = fact.hasKnownSubagents
            partial = fact.hasKnownSubagents || hasCostPartial
        }

        return try ReplayCard(
            metric: metric,
            samples: samples,
            branches: [],
            totalTokens: totalTokens,
            estimatedUSD: estimatedUSD,
            partial: partial,
            tokensPartial: tokensPartial,
            duration: duration
        )
    }

    static func lineOriginAndDuration(
        firstEpoch: Double,
        lastEpoch: Double,
        fact: ValidatedFact
    ) throws -> (origin: Double, duration: Double) {
        if lastEpoch > firstEpoch {
            let span = lastEpoch - firstEpoch
            guard span.isFinite, span > 0, span <= maxDuration else { throw ReplayError.invalidData }
            return (firstEpoch, span)
        }

        // Single-point or same-second line: try genuine task bounds before falling back to minimum instant span.
        if let factStart = fact.started, factStart < firstEpoch {
            let end = max(firstEpoch, fact.latestEnd ?? firstEpoch)
            let span = end - factStart
            guard span.isFinite, span > 0, span <= maxDuration else { throw ReplayError.invalidData }
            return (factStart, span)
        }
        if let factEnd = fact.latestEnd, factEnd > firstEpoch {
            let span = factEnd - firstEpoch
            guard span.isFinite, span > 0, span <= maxDuration else { throw ReplayError.invalidData }
            return (firstEpoch, span)
        }
        if let active = fact.activeSeconds, active > 0 {
            return (firstEpoch, active)
        }
        return (firstEpoch, minimumInstantDuration)
    }

    static func thinPoints(
        _ points: [ValidatedPoint],
        maxCount: Int,
        hasSubagents: Bool,
        hasUSD: Bool
    ) -> [ValidatedPoint] {
        guard points.count > maxCount else { return points }
        guard maxCount >= 2 else { return Array(points.prefix(maxCount)) }

        var chosen = Set<Int>()
        chosen.reserveCapacity(maxCount)
        let lastIndex = points.count - 1
        chosen.insert(0)
        chosen.insert(lastIndex)

        if hasSubagents, let firstSub = points.firstIndex(where: { $0.subagents > 0 }) {
            chosen.insert(firstSub)
        }
        if hasUSD, let firstUSD = points.firstIndex(where: { $0.usd != nil }) {
            chosen.insert(firstUSD)
        }

        let remainingSlots = maxCount - chosen.count
        if remainingSlots > 0 {
            let span = Double(lastIndex)
            let denom = Double(remainingSlots + 1)
            for step in 1...remainingSlots {
                let idx = min(lastIndex - 1, max(1, Int((Double(step) * span / denom).rounded())))
                chosen.insert(idx)
            }
        }

        return chosen.sorted().map { points[$0] }
    }

    // MARK: - Branches Card

    static func makeBranchCard(
        fact: ValidatedFact,
        line: ValidatedLine?,
        branch: ValidatedBranch?
    ) throws -> ReplayCard {
        guard let branch, branch.nodes.count >= 2 else { throw ReplayError.noData }

        let count = branch.nodes.count
        var idToIndex: [String: Int] = [:]
        idToIndex.reserveCapacity(count)
        for (i, node) in branch.nodes.enumerated() {
            idToIndex[node.id] = i
        }

        // Resolve genuine per-node start/end epochs (root may fall back to its own RunFact dates).
        var rawStarts: [Double?] = Array(repeating: nil, count: count)
        var rawEnds: [Double?] = Array(repeating: nil, count: count)
        var sortTimes: [Double] = Array(repeating: .infinity, count: count)

        for (i, node) in branch.nodes.enumerated() {
            var s = node.started
            var e = node.last
            if i == branch.rootIndex {
                if s == nil, let fs = fact.started, e == nil || fs <= e! { s = fs }
                if e == nil, let fe = fact.latestEnd, s == nil || fe >= s! { e = fe }
            }
            rawStarts[i] = s
            rawEnds[i] = e
            sortTimes[i] = s ?? e ?? .infinity
        }

        // Build cleaned parent links: root always nil, loose/missing/self -> nil.
        var cleanedParent: [Int?] = Array(repeating: nil, count: count)
        var children: [[Int]] = Array(repeating: [], count: count)
        for (i, node) in branch.nodes.enumerated() where i != branch.rootIndex {
            guard !node.isLoose, let pID = node.parentID, let pIdx = idToIndex[pID], pIdx != i else {
                continue
            }
            cleanedParent[i] = pIdx
            children[pIdx].append(i)
        }
        for i in 0..<count where children[i].count > 1 {
            children[i].sort { (sortTimes[$0], $0) < (sortTimes[$1], $1) }
        }

        // Emit nodes in guaranteed parent-before-child topological order, breaking cycles safely and capping at 512.
        var emitted: [(uniqueIndex: Int, parentOutIndex: Int?)] = []
        emitted.reserveCapacity(min(count, maxBranches))
        var visited = Array(repeating: false, count: count)

        func bfs(from start: Int) {
            guard !visited[start], emitted.count < maxBranches else { return }
            visited[start] = true
            let startOut = emitted.count
            emitted.append((start, nil))
            var queue: [(u: Int, outIdx: Int)] = [(start, startOut)]
            var head = 0
            while head < queue.count, emitted.count < maxBranches {
                let current = queue[head]
                head += 1
                for child in children[current.u] {
                    guard emitted.count < maxBranches else { break }
                    guard !visited[child] else { continue }
                    visited[child] = true
                    let childOut = emitted.count
                    emitted.append((child, current.outIdx))
                    queue.append((child, childOut))
                }
            }
        }

        // 1. Root and its reachable tree.
        bfs(from: branch.rootIndex)

        // 2. Detached / loose roots and their reachable subtrees, oldest first.
        if emitted.count < maxBranches {
            let detachedRoots = (0..<count)
                .filter { !visited[$0] && cleanedParent[$0] == nil }
                .sorted { (sortTimes[$0], $0) < (sortTimes[$1], $1) }
            for root in detachedRoots {
                guard emitted.count < maxBranches else { break }
                bfs(from: root)
            }
        }

        // 3. Any remaining unvisited nodes belong to or descend from cycles.
        //    Walk up parent pointers to isolate each cycle, break at its earliest node, and BFS.
        if emitted.count < maxBranches {
            let remaining = (0..<count)
                .filter { !visited[$0] }
                .sorted { (sortTimes[$0], $0) < (sortTimes[$1], $1) }
            for candidate in remaining {
                guard emitted.count < maxBranches else { break }
                guard !visited[candidate] else { continue }
                var path: [Int] = []
                var pos: [Int: Int] = [:]
                var current = candidate
                while pos[current] == nil, !visited[current] {
                    pos[current] = path.count
                    path.append(current)
                    guard let next = cleanedParent[current] else { break }
                    current = next
                }
                let cycleRoot: Int
                if let cycleStart = pos[current] {
                    cycleRoot = path[cycleStart...].min { (sortTimes[$0], $0) < (sortTimes[$1], $1) } ?? current
                } else {
                    cycleRoot = path.last ?? candidate
                }
                bfs(from: cycleRoot)
            }
        }

        guard emitted.count >= 2 else { throw ReplayError.noData }

        // Determine genuine time bounds across emitted nodes (with line fallback if all nodes lack timestamps).
        var minEpoch = Double.infinity
        var maxEpoch = -Double.infinity
        for item in emitted {
            if let s = rawStarts[item.uniqueIndex] {
                minEpoch = min(minEpoch, s)
                maxEpoch = max(maxEpoch, s)
            }
            if let e = rawEnds[item.uniqueIndex] {
                minEpoch = min(minEpoch, e)
                maxEpoch = max(maxEpoch, e)
            }
        }
        if !minEpoch.isFinite, let line, let first = line.points.first?.epoch, let last = line.points.last?.epoch {
            minEpoch = first
            maxEpoch = last
        }
        guard minEpoch.isFinite, maxEpoch.isFinite else { throw ReplayError.noData }

        let rawSpan = maxEpoch - minEpoch
        guard rawSpan.isFinite, rawSpan >= 0, rawSpan <= maxDuration else { throw ReplayError.invalidData }
        let duration: Double
        if rawSpan > 0 {
            duration = rawSpan
        } else if let active = fact.activeSeconds, active > 0 {
            duration = active
        } else {
            duration = minimumInstantDuration
        }

        var branches: [ReplayCard.Branch] = []
        branches.reserveCapacity(emitted.count)
        var hasMissingTimes = false

        for item in emitted {
            let u = item.uniqueIndex
            let s = rawStarts[u]
            let e = rawEnds[u]
            let start: Double
            let end: Double
            if let s, let e {
                let relStart = min(duration, max(0.0, s - minEpoch))
                let relEnd = min(duration, max(relStart, e - minEpoch))
                start = relStart == 0 ? 0.0 : relStart
                end = relEnd == 0 ? 0.0 : relEnd
            } else if let only = s ?? e {
                let rel = min(duration, max(0.0, only - minEpoch))
                let clamped = rel == 0 ? 0.0 : rel
                start = clamped
                end = clamped
                hasMissingTimes = true
            } else {
                let anchor = item.parentOutIndex.map { branches[$0].start } ?? 0.0
                start = anchor
                end = anchor
                hasMissingTimes = true
            }

            // Each node reports ONLY its own counted tokens (nil when unknown; never double-counts children).
            let nodeTokens = branch.nodes[u].own.knownTokens
            branches.append(ReplayCard.Branch(
                parent: item.parentOutIndex,
                start: start,
                end: end,
                tokens: nodeTokens
            ))
        }

        let truncated = emitted.count < count || branch.left > 0
        let totalTokens = branch.total.knownTokens
        let estimatedUSD = branch.total.usd
        let hasTokenIncomplete = branch.total.runs == 0 || branch.total.notCounted > 0 || branch.total.costIncomplete
        let hasCostPartial = estimatedUSD != nil && (branch.total.costIsFloor || fact.ownUSDPartial)
        let partial = truncated || hasMissingTimes || hasTokenIncomplete || hasCostPartial

        return try ReplayCard(
            metric: .branches,
            samples: [],
            branches: branches,
            totalTokens: totalTokens,
            estimatedUSD: estimatedUSD,
            partial: partial,
            tokensPartial: truncated || hasTokenIncomplete,
            duration: duration
        )
    }
}
