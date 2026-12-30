import Foundation
import HelperCore

/// `show apps`: which version of each agent app, command and developer tool is on which Mac. What differs comes first.
enum AppsWords {
    private static func name(_ m: ToolOnMac) -> String { Text.safe(m.title, max: 30) }
    private static func title(_ d: ToolDifference) -> String { Say.name(d.title, max: 40) }
    private static func safe(_ s: String) -> String { Say.name(s, max: 80) }
    private static func with(_ d: ToolDifference) -> String { "\(title(d)) \(safe(d.version ?? "version not known"))" }

    /// `on`: only what is on that Mac, and how the others compare.
    static func lines(_ macs: [MacSnapshot], on: String? = nil, now: Date = Date()) -> [String] {
        let all = ToolDifferences.compare(macs), replied = macs.filter { $0.state == .live && $0.tools != nil }
        if let on, let m = macs.first(where: { $0.id == on }) { return one(m, all, now) }
        var out: [String] = []
        if replied.count > 1 {
            let differ = all.filter { $0.result == .differs }, some = all.filter { $0.result == .some }, same = all.filter { $0.result == .same }
            out.append(differ.isEmpty ? "No version differs between the \(replied.count) Macs that replied." : "Different versions:")
            out += differ.map { d in "  \(title(d)): " + d.macs.filter { $0.state != .unknown || $0.versions.first?.isUnknown == true }.map { "\(name($0)) \(safe(d.words($0)))" }.joined(separator: ", ") + "." }
            if !some.isEmpty { out.append("Not on every Mac:"); out += some.map { d in "  \(with(d)): on \(d.macs.filter { $0.state == .installed }.map(name).joined(separator: ", ")). Not on \(d.missing.map(name).joined(separator: ", "))." } }
            if !same.isEmpty { out.append("Same on all \(replied.count) Macs that replied: \(same.map(with).joined(separator: ", ")).") }
        } else if let m = replied.first {
            out.append("\(Text.safe(m.title, max: 30)): " + list(all.compactMap { d in d.macs.first { $0.mac == m.id && $0.state == .installed }.map { "\(title(d)) \(safe(d.words($0)))" } }))
        }
        // Installed, but one that did not say its version is no difference and must not be passed over.
        let unread = replied.flatMap { m in all.filter { d in d.result != .differs && d.macs.contains { $0.mac == m.id && $0.state == .unknown && !$0.versions.isEmpty } }.map { "\(title($0)) on \(Text.safe(m.title, max: 30))" } }
        if !unread.isEmpty { out.append("Installed, version not known: \(unread.joined(separator: ", ")).") }
        out += macs.compactMap { away($0, now) } + macs.compactMap(ssh)
        return out.isEmpty ? ["No list of apps yet. It is made within a few minutes of a start."] : out
    }
    private static func list(_ s: [String]) -> String { s.isEmpty ? "none of the apps and commands this looks for." : s.joined(separator: ", ") + "." }
    private static func one(_ m: MacSnapshot, _ all: [ToolDifference], _ now: Date) -> [String] {
        let me = Text.safe(m.title, max: 30), mine = all.compactMap { d in d.macs.first { $0.mac == m.id }.map { (d, $0) } }
        if let a = away(m, now) { let old = mine.filter { !$0.1.versions.isEmpty }.map { "\(title($0.0)) \(safe($0.1.versions.map(\.words).joined(separator: ", ")))" }; return [a] + (old.isEmpty ? [] : ["Its last list: \(old.joined(separator: ", ")).", "It is not compared until the Mac replies."]) }
        var out: [String] = []
        for (d, x) in mine where d.isDifferent {
            let rest = d.macs.filter { $0.mac != m.id && $0.state != .unknown }.map { "\(name($0)) \(safe(d.words($0)))" }.joined(separator: ", "); out.append("\(title(d)): \(safe(d.words(x))) here\(rest.isEmpty ? "" : ". \(rest)").")
        }
        let same = mine.filter { !$0.0.isDifferent && $0.1.state == .installed }.map { "\(title($0.0)) \(safe($0.0.words($0.1)))" }, unread = mine.filter { !$0.0.isDifferent && $0.1.state == .unknown && !$0.1.versions.isEmpty }.map { title($0.0) }
        if out.isEmpty { out.append("\(me): \(list(same))") } else { out.insert("\(me), different from another Mac:", at: 0); if !same.isEmpty { out.append("No difference: \(same.joined(separator: ", ")).") } }
        if !unread.isEmpty { out.append("Installed, version not known: \(unread.joined(separator: ", ")).") }
        let others = mine.flatMap { d, x in x.others.map { "\(title(d)) \(safe($0.words))" } }; if !others.isEmpty { out.append("Also installed, not selected: \(others.joined(separator: ", ")).") }
        return out + [ssh(m)].compactMap { $0 }
    }
    /// Why nothing is known of this Mac now.
    private static func away(_ m: MacSnapshot, _ now: Date) -> String? {
        let n = Text.safe(m.title, max: 30)
        if m.state != .live { return "\(n): not known now. \(Say.isHeard(m) ? "Last reply \(Say.age(m.takenAt, now))." : "It has not replied yet.")" }
        return m.tools == nil ? "\(n): it gave no list. It has just started, or runs an older Mac Agent Helper." : nil
    }
    /// Agent commands that are installed and that a command sent over SSH does not find. Only when that was looked at.
    static func ssh(_ m: MacSnapshot) -> String? {
        guard m.state == .live, let t = m.tools else { return nil }
        let lost = missedBySSH(t); guard !lost.isEmpty else { return nil }
        return "\(Text.safe(m.title, max: 30)): SSH does not find \(lost.formatted(.list(type: .or).locale(Locale(identifier: "en_GB")))), though installed. Next: MacAgentHelper can ssh"
    }
    static func missedBySSH(_ t: [ToolVersion]) -> [String] {
        let by = Dictionary(grouping: t.filter { $0.kind == ToolVersion.Kind.command.rawValue }, by: \.product); return AgentTools.commands.map(\.id).filter { c in by[c].map { v in v.allSatisfy { $0.ssh == false } } ?? false }
    }
    static func fact(_ m: MacSnapshot, me: String) -> Fact {
        Fact(what: "apps", id: m.id, state: m.tools == nil ? .unknown : m.state, ageSeconds: m.tools == nil ? nil : Say.secs(m.takenAt), src: m.id == me ? "helper" : "peer", why: m.why ?? (m.tools == nil ? "No list of apps yet, or an older version." : nil), values: ["title": .string(Text.safe(m.title, max: 40)), "ssh_misses": m.tools.map { .array(missedBySSH($0).map { .string($0) }) } ?? .null])
    }
}
