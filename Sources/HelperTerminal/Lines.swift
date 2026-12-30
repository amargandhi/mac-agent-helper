import Foundation
import HelperLink

private func identifier(_ id: String, _ kind: String, _ index: Int) -> String {
    guard (1...64).contains(id.utf8.count), !id.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 || $0 == 58 }), id.utf8.allSatisfy({
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [46, 95, 47, 45].contains($0)
    }) else { return "\(kind)-\(index + 1)" }
    return id
}

func lines(_ summary: Summary) -> [String] {
    var out = ["Mac\tStatus\tAgents\tWorking\tRoom"]
    for (i, m) in summary.macs.enumerated() {
        let state = m.state == .unknown ? "?" : m.state.rawValue
        let room = m.room.flatMap { ["yes", "tight", "no"].contains($0) ? $0 : nil } ?? "?"
        out.append([identifier(m.id, "mac", i), state, m.agents.map(String.init) ?? "?", m.working.map(String.init) ?? "?", room].joined(separator: "\t"))
    }
    out.append("Account\tPeriod\tStatus\tUsed\tResets (UTC)")
    for (i, a) in summary.allowances.enumerated() {
        let id = identifier(a.id, "account", i), state = a.state == .unknown ? "?" : a.state.rawValue
        if a.windows.isEmpty { out.append(id + "\t?\t\(state)\t?\t?") }
        for (j, w) in a.windows.enumerated() {
            let freshness = w.readAt == nil ? state : Freshness.lastKnown.rawValue
            let percent = w.used.flatMap { n -> String? in
                guard n.isFinite else { return nil }
                let s = String(n); return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "%"
            }
            out.append([id, identifier(w.id, "window", j), freshness, percent ?? "?", w.resetsAt?.ISO8601Format() ?? "?"].joined(separator: "\t"))
        }
    }
    return out
}
