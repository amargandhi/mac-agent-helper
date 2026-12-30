import Foundation
import HelperCore

enum Names {
    /// The owner's name wins. Otherwise the account's email, in full. The product's icon or name is always shown beside it.
    /// Only when one email has two accounts at the same provider is the workspace or a number added.
    static func all(_ rows: [AccountRow], owner: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (_, group) in Dictionary(grouping: rows, by: \.provider) {
            var used: Set<String> = []
            for a in group { if let n = owner[a.id], !n.isEmpty { out[a.id] = n; used.insert(n.lowercased()) } }
            for a in group where out[a.id] == nil {
                let base = plain(a); var choices = [base]
                if let org = a.organisation, !org.isEmpty, !org.contains("@"), org != base { choices.append("\(base), \(Text.safe(org, max: 30))") }
                var name = choices.first { !used.contains($0.lowercased()) }, n = 2
                while name == nil { let c = "\(base) \(n)"; if !used.contains(c.lowercased()) { name = c }; n += 1 }
                out[a.id] = name!; used.insert(name!.lowercased())
            }
        }
        return out
    }
    private static func plain(_ a: AccountRow) -> String {
        if let e = a.email, !e.isEmpty { return Text.safe(e, max: 320) }          // as long as an address can be
        if let o = a.organisation, !o.isEmpty { return Text.safe(o, max: 40) }
        return a.provider.title
    }
}
