import Foundation

/// A plan reported by a local tool without a verified account identity. Never use
/// these readings to join accounts, route work, send alerts or infer a sign-in.
public struct ProviderAllowance: Codable, Sendable, Equatable, Identifiable {
    public var product: String
    public var slot: Int
    public var source: String
    public var plan: String?
    public var checkedAt: Date?
    public var windows: [LimitWindow]
    public var id: String { "\(product)-\(slot)" }

    public init(product: String, slot: Int = 1, source: String, plan: String? = nil,
                checkedAt: Date? = nil, windows: [LimitWindow] = []) {
        self.product = product; self.slot = slot; self.source = source
        self.plan = plan; self.checkedAt = checkedAt; self.windows = windows
    }

    public var title: String {
        switch product {
        case "grok": "Grok Build"
        case "muse": "Meta Muse Code"
        case "opencode": "OpenCode"
        case "copilot": "GitHub Copilot"
        default: "Other"
        }
    }

    public func isCurrent(_ window: LimitWindow, at now: Date) -> Bool {
        guard let checkedAt, let used = window.usedPercent, (0...100).contains(used) else { return false }
        return (-60...1800).contains(now.timeIntervalSince(checkedAt)) && window.isCurrent(at: now)
    }
}
