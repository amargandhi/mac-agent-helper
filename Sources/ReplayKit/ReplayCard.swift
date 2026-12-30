import Foundation

public enum ReplayFormat: String, Sendable, CaseIterable { case gif, png }
public enum ReplayMetric: String, Sendable, CaseIterable { case tokens, spend, branches, usage }

/// The renderer receives only relative time, counts and prices. It never needs
/// a conversation, account, machine identifier or a user-provided title.
public struct ReplayCard: Sendable, Equatable {
    public struct Sample: Sendable, Equatable {
        public let seconds: Double
        public let tokens: Int?
        public let subagents: Int?
        public let usd: Double?
        public let used: Double?
        public let reset: Bool
        public init(seconds: Double, tokens: Int? = nil, subagents: Int? = nil, usd: Double? = nil,
                    used: Double? = nil, reset: Bool = false) {
            self.seconds = seconds
            self.tokens = tokens
            self.subagents = subagents
            self.usd = usd
            self.used = used
            self.reset = reset
        }
    }

    public struct Branch: Sendable, Equatable {
        public let parent: Int?
        public let start, end: Double
        public let tokens: Int?
        public init(parent: Int?, start: Double, end: Double, tokens: Int? = nil) {
            self.parent = parent
            self.start = start
            self.end = end
            self.tokens = tokens
        }
    }

    public let metric: ReplayMetric
    public let samples: [Sample]
    public let branches: [Branch]
    public let totalTokens: Int?
    public let estimatedUSD: Double?
    public let partial: Bool
    /// Tokens themselves are missing. A price that is only partly known leaves the tokens whole.
    public let tokensPartial: Bool
    public let duration: Double
    /// Whether the app's character is in the picture. The app's name always is.
    public var showsMascot = true
    public init(metric: ReplayMetric, samples: [Sample], branches: [Branch] = [], totalTokens: Int? = nil,
                estimatedUSD: Double? = nil, partial: Bool = false, tokensPartial: Bool? = nil, duration: Double) throws {
        // Bound work and numeric conversion before allocating a single frame.
        guard duration.isFinite, duration > 0, duration <= 1e10 else { throw ReplayError.invalidData }
        guard samples.count <= 4096, branches.count <= 512 else { throw ReplayError.tooLarge }
        func validPrice(_ price: Double?) -> Bool {
            guard let price else { return true }
            return price.isFinite && (0...1e12).contains(price)
        }
        guard (totalTokens ?? 0) >= 0, validPrice(estimatedUSD) else { throw ReplayError.invalidData }
        var last = 0.0
        for point in samples {
            let tokens = point.tokens ?? 0, subs = point.subagents ?? 0
            guard point.seconds.isFinite, (last...duration).contains(point.seconds),
                  tokens >= 0, subs >= 0, !tokens.addingReportingOverflow(subs).overflow,
                  validPrice(point.usd), (0...100).contains(point.used ?? 0)
            else { throw ReplayError.invalidData }
            last = point.seconds
        }
        for (index, node) in branches.enumerated() {
            guard node.start.isFinite, node.end.isFinite, node.start >= 0,
                  node.end >= node.start, node.end <= duration, (node.tokens ?? 0) >= 0,
                  node.parent.map({ (0..<index).contains($0) }) ?? true
            else { throw ReplayError.invalidData }
        }
        switch metric {
        case .branches:
            guard branches.count >= 2 else { throw ReplayError.noData }
        case .tokens:
            guard samples.contains(where: { $0.tokens != nil || $0.subagents != nil }) else { throw ReplayError.noData }
        case .usage:
            guard samples.contains(where: { $0.used != nil }) else { throw ReplayError.noData }
        case .spend:
            guard samples.contains(where: { $0.usd != nil }) ||
                  (estimatedUSD != nil && samples.contains(where: { $0.tokens != nil || $0.subagents != nil }))
            else { throw ReplayError.noData }
        }
        self.metric = metric
        self.samples = samples
        self.branches = branches
        self.totalTokens = totalTokens
        self.estimatedUSD = estimatedUSD
        self.partial = partial || tokensPartial == true
        self.tokensPartial = tokensPartial ?? partial
        self.duration = duration
    }
}

public enum ReplayError: Error, Equatable, Sendable {
    case noData, invalidData, renderFailed, encodingFailed, tooLarge, fileExists
}
