import Testing
import Foundation
import HelperCore
@testable import AppUI

@MainActor @Suite struct SplitPictureTests {
    private let t0 = Date(timeIntervalSince1970: 1_798_761_600)
    private func part(_ day: Int, rose: Double?, macs: [String: Double]? = nil, unassigned: Double? = nil, other: Double? = nil, low: Double? = nil, why: UsageSplit.Why? = nil) -> UsageSplit.Part {
        var p = UsageSplit.Part(from: t0.addingTimeInterval(Double(day) * 86400), to: t0.addingTimeInterval(Double(day + 1) * 86400))
        p.rose = rose; p.macs = macs; p.unassigned = unassigned; p.other = other; p.otherLow = low; p.why = why; return p
    }
    private func split(_ parts: [UsageSplit.Part], total: UsageSplit.Part) -> UsageSplit {
        var s = UsageSplit(account: "claude/a", window: "week", from: t0, to: t0.addingTimeInterval(Double(parts.count) * 86400), step: 86400, parts: parts, total: total, at: t0)
        s.titles = ["pro": "Pro", "mini": "Mini"]; return s
    }

    @Test func eachMacKeepsItsShadeAndTheRestIsGrey() {
        let parts = [part(0, rose: 10, macs: ["mini": 2, "pro": 4], unassigned: 1, other: 3), part(1, rose: 0, macs: [:], unassigned: 0, other: 0), part(2, rose: nil, why: .noReading)]
        var total = part(0, rose: 10, macs: ["mini": 2, "pro": 4], unassigned: 1, other: 3); total.why = .noReading
        let p = SplitPicture(split(parts, total: total), order: ["pro", "mini"], name: "A", limit: "Week", short: { $0.capitalized }, now: t0)
        // The fleet's order, not the size of each share.
        #expect(p.macs == ["pro", "mini"] && p.top == 10 && p.bars.count == 3)
        let first = p.pieces(.claude).filter { $0.column == 0 }
        #expect(first.map(\.from) == [0, 4, 6, 7] && first.map(\.to) == [4, 6, 7, 10])
        #expect(first.map(\.style) == [.solid, .solid, .pale, .solid])
        // Not used: a tick on the line. Not read: stripes all the way up, never zero.
        #expect(p.pieces(.claude).filter { $0.column == 1 }.map(\.style) == [.tick])
        #expect(p.pieces(.claude).filter { $0.column == 2 }.map(\.style) == [.stripes])
        #expect(p.keys(.claude).count == 5 && p.hasOther && p.hasUnassigned && p.hasUnread)
    }

    @Test func whatIsNotKnownIsStriped() {
        let parts = [part(0, rose: 8, macs: ["pro": 3], unassigned: 0, why: .macsUnread), part(1, rose: 5, low: 2, why: .notLearned)]
        var total = part(0, rose: 13); total.why = .macsUnread
        let p = SplitPicture(split(parts, total: total), order: ["pro"], name: "A", limit: "Week", short: { $0 }, now: t0)
        #expect(p.pieces(.claude).filter { $0.column == 0 }.map(\.style) == [.solid, .stripes])
        // Without the size, what no Mac touched is sure to be elsewhere, and the rest is not known.
        let second = p.pieces(.claude).filter { $0.column == 1 }
        #expect(second.map(\.style) == [.solid, .stripes] && second.map(\.to) == [2, 5])
        #expect(p.hasUnread && p.note != nil)
    }
}

/// The helper from before the split answers an unknown command with its own name in the fix.
@Suite struct OlderHelperSplitTests {
    @Test func bothNamesMeanAnOlderHelper() {
        #expect(DashReads.isOlderHelper(Failure(.usage, "No such command.", fix: "agentbar --help")))
        #expect(DashReads.isOlderHelper(Failure(.usage, "No such command.", fix: "MacAgentHelper --help")))
        #expect(!DashReads.isOlderHelper(Failure(.failed, "No such command.", fix: "MacAgentHelper --help")))
        #expect(!DashReads.isOlderHelper(Failure(.usage, "Name the account.", fix: "MacAgentHelper usage split --account NAME")))
    }
}
