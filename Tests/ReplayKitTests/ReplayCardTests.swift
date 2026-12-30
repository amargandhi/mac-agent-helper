import Testing
import ReplayKit

struct ReplayCardTests {
    @Test func unknownIsNotZero() throws {
        #expect(throws: ReplayError.noData) {
            try ReplayCard(metric: .usage, samples: [.init(seconds: 1)], duration: 1)
        }
        let known = try ReplayCard(metric: .usage, samples: [
            .init(seconds: 0, used: 97), .init(seconds: 1, used: 0, reset: true)
        ], duration: 1)
        #expect(known.samples.last?.reset == true)
        #expect(known.estimatedUSD == nil)
        #expect(known.totalTokens == nil)
        #expect(known.showsMascot)
    }

    @Test func noSyntheticPriceHistory() throws {
        let samples: [ReplayCard.Sample] = [.init(seconds: 0, tokens: 10), .init(seconds: 1, tokens: 40)]
        #expect(throws: ReplayError.noData) {
            try ReplayCard(metric: .spend, samples: samples, duration: 1)
        }
        let old = try ReplayCard(metric: .spend, samples: samples, estimatedUSD: 1, partial: true, duration: 1)
        #expect(old.samples.allSatisfy { $0.usd == nil })
        #expect(old.partial && old.estimatedUSD == 1)
    }

    @Test func rejectBadGeometryAndUnsafeCounts() {
        let malformed: [[ReplayCard.Sample]] = [
            [.init(seconds: .nan, tokens: 2)], [.init(seconds: 2, tokens: 2)],
            [.init(seconds: 1, tokens: 2), .init(seconds: 0, tokens: 1)],
            [.init(seconds: 0, tokens: .max, subagents: 1)], [.init(seconds: 0, tokens: -1)],
            [.init(seconds: 0, tokens: 0, usd: .infinity)], [.init(seconds: 0, tokens: 1, used: .nan)],
            [.init(seconds: 0, tokens: 0, used: 100.01)]
        ]
        for samples in malformed {
            #expect(throws: ReplayError.invalidData) { try ReplayCard(metric: .tokens, samples: samples, duration: 1) }
        }
        #expect(throws: ReplayError.tooLarge) {
            try ReplayCard(metric: .tokens, samples: Array(repeating: .init(seconds: 0, tokens: 1), count: 4097), duration: 1)
        }
    }

    @Test func onlyEarlierBranchesMayBeParents() throws {
        let first = ReplayCard.Branch(parent: nil, start: 0, end: 5)
        for parent in [-1, 1, 2, .max] {
            #expect(throws: ReplayError.invalidData) {
                try ReplayCard(metric: .branches, samples: [], branches: [first, .init(parent: parent, start: 1, end: 2)], duration: 5)
            }
        }
        let flow = try ReplayCard(metric: .branches, samples: [], branches: [first, .init(parent: 0, start: 1, end: 2)], duration: 5)
        #expect(flow.branches[1].parent == 0)
    }
}
