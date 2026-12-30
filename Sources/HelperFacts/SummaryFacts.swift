import Foundation
import HelperCore
import HelperLink

public enum SummaryFacts {
    /// Cut first: a name of any length then costs the same.
    private static func short(_ s: String) -> String { Text.safe(String(s.prefix(80)), max: 40) }
    public static func summary(_ f: FleetSnapshot, now: Date) -> Summary {
        let macs = f.macs.map { m -> Summary.Mac in
            let counted = m.state == .live || (m.state != .unknown && !m.agents.isEmpty)
            let awake = m.state != .unknown && m.still?.contains(where: { $0.part == "awake" }) != true
            let title = m.title.contains("@") ? (m.id.contains("@") ? "" : m.id) : m.title
            var health = Health.unknown
            if m.state == .live {
                let all = (m.storage?.stores.map(\.health) ?? []) + [m.backup?.health].compactMap { $0 }
                health = [.problem, .warning, .ok].first { all.contains($0) } ?? .unknown
            }
            return .init(id: m.id, title: short(title), state: m.state, takenAt: m.takenAt,
                         agents: counted ? m.agents.count : nil, working: counted ? m.agents.filter(\.isWorking).count : nil,
                         room: m.host?.readings?.room?.answer.rawValue, awake: awake ? m.awake?.awake : nil, health: health)
        }
        let allowances = f.accounts.map { a in
            Summary.Allowance(id: a.id, provider: a.provider.rawValue, name: a.displayName.contains("@") ? nil : short(a.displayName),
                              state: a.limits.state, at: a.limits.at, windows: (a.limits.value ?? []).map {
                .init(id: $0.id, used: $0.usedPercent, resetsAt: $0.resetsAt, extra: $0.extra == true ? true : nil, readAt: $0.readAt)
            })
        }
        let list = RequestList(f, now: now)
        return Summary(me: f.me, macs: macs, allowances: allowances, needs: .init(pending: list.pending.count, snoozed: list.snoozed.count, lastKnown: list.lastKnown.count, silent: list.silent))
    }
}
