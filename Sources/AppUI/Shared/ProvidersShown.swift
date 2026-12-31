import Foundation
import HelperCore

/// The setting `accounts.shown` in the app. A hidden provider is not drawn anywhere and takes no room: no account, limit, agent,
/// graph, chart line or choice of it. Hiding changes only what is drawn. The helper still reads and keeps all of it (`Config.shows`).
struct ProvidersShown: Equatable, Sendable {
    private(set) var hidden: Set<Provider> = []
    init(hidden: Set<Provider> = []) { self.hidden = hidden }
    /// As the helper keeps it: the ones not shown, by name. A name this app does not know is left out.
    init(_ config: Config?) { hidden = Set((config?.hiddenProviders ?? []).compactMap(Provider.init(rawValue:))) }
    /// From the field's value, which lists the ones shown. Anything else than a list shows them all, as the helper reads it.
    init(shownValue v: JSONValue?) {
        guard case .array(let list)? = v else { return }
        let shown = Set(list.compactMap { $0.string.flatMap(Provider.init(rawValue:)) }); hidden = Set(Provider.allCases).subtracting(shown)
    }

    /// Every provider shown, in the usual order.
    var all: [Provider] { Provider.allCases.filter(shows) }
    var hidesAny: Bool { !hidden.isEmpty }
    func shows(_ p: Provider) -> Bool { !hidden.contains(p) }
    /// An account, a run or a chat by its id, "claude/…". An id that names no provider is shown.
    func shows(id: String) -> Bool { Self.provider(of: id).map(shows) ?? true }
    static func provider(of id: String) -> Provider? { id.split(separator: "/", maxSplits: 1).first.flatMap { Provider(rawValue: String($0)) } }

    /// What is drawn of a snapshot. The helper's own stays as it was, so showing a provider again needs no new reading.
    func fleet(_ f: FleetSnapshot) -> FleetSnapshot {
        guard hidesAny else { return f }
        var f = f; f.accounts.removeAll { !shows($0.provider) }
        for i in f.macs.indices {
            f.macs[i].accounts.removeAll { !shows($0.provider) }
            f.macs[i].agents.removeAll { Provider(rawValue: $0.tool).map { !shows($0) } ?? false }
            f.macs[i].allowances?.removeAll { a in AllowanceRow.provider(of: a.product).map { !shows($0) } ?? false }
        }
        return f
    }
    /// A question about tokens and cost, narrowed to the providers shown. One asked for by name is asked for as it is.
    /// With every one hidden it is asked for as it was: the helper takes no empty list.
    func usage(_ q: UsageQuery) -> UsageQuery {
        guard hidesAny, q.provider == nil else { return q }
        let wanted = (q.providers ?? Provider.allCases).filter(shows); guard !wanted.isEmpty else { return q }
        var n = q
        if wanted.count == 1 { n.provider = wanted[0]; n.providers = nil } else { n.providers = wanted.count == Provider.allCases.count ? nil : wanted }
        return n
    }
}
