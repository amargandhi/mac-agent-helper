import Foundation
import HelperCore

/// A helper of 1.0.1 or older reads `Provider` as a closed list of three, and one provider it does not know makes it drop a whole answer:
/// the fleet, accounts, limits, run and organise pages, forwarded answers. So whatever this Mac answers another Mac's helper leaves out
/// every row of a provider that Mac's version cannot read (`Provider.isKnownTo`).
///
/// Every answer to another Mac passes through `Router.answer`, so that is the one place. What it knows of that Mac's version is what that Mac
/// last said of itself (`MacSnapshot.appVersion`, `HelperServer.version` there). A Mac it has not heard from is taken as old.
///
/// Not here, because no `Provider` is in them: the live feed (`LiveWindow`: tools are words), the mailbox, link cards and the chat sync.
/// Token rows in a usage page are words in a line, and a 1.0.1 helper already passes over a tool it does not know and asks for it again after an update.
enum OlderMacs {
    /// The providers a helper of `version` cannot read. Empty for one that reads them all.
    static func unknown(to version: String?) -> Set<String> { Set(Provider.allCases.filter { !$0.isKnownTo(version: version) }.map(\.rawValue)) }

    /// `v` without any row whose provider is one of `drop`, and without those in a list of providers. nil: nothing to take out.
    /// A row is an object with a `provider`; in a list it is left out, as the value of a field the field goes. The whole answer stays, even if it is one.
    static func without(_ drop: Set<String>, in v: JSONValue) -> JSONValue? {
        guard !drop.isEmpty else { return nil }
        func isRow(_ x: JSONValue) -> Bool { x["provider"]?.string.map(drop.contains) == true }
        func clean(_ x: JSONValue) -> JSONValue? {
            switch x {
            case .array(let a):
                var changed = false
                let kept = a.compactMap { e -> JSONValue? in
                    if isRow(e) { changed = true; return nil }
                    if let c = clean(e) { changed = true; return c }
                    return e
                }
                return changed ? .array(kept) : nil
            case .object(let o):
                var out = o, changed = false
                for (k, e) in o {
                    if k == "providers", case .array(let list) = e {
                        let kept = list.filter { $0.string.map(drop.contains) != true }
                        if kept.count != list.count { out[k] = .array(kept); changed = true }
                    } else if isRow(e) { out[k] = nil; changed = true }
                    else if let c = clean(e) { out[k] = c; changed = true }
                }
                return changed ? .object(out) : nil
            default: return nil
            }
        }
        return clean(v)
    }
}

extension Router {
    /// What another Mac's helper is answered: rows its version cannot read are left out.
    func forMac(_ mac: String, _ a: Answer) async -> Answer {
        let version = await hub.peers.value?.first { $0.id == mac }?.appVersion
        let drop = OlderMacs.unknown(to: version.flatMap { $0.isEmpty ? nil : $0 })
        guard !drop.isEmpty, let d = a.data, let clean = OlderMacs.without(drop, in: d) else { return a }
        var b = a; b.data = clean; return b
    }
}
