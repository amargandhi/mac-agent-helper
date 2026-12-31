import Foundation
import HelperCore

/// accounts.shown (`Config.hiddenProviders`): which providers an answer for a person or an agent on this Mac shows.
/// Hiding changes only what is shown. Limits are still read, chats saved and history kept, and the other Macs are sent everything: each hides by its own setting.
/// The app hides by itself, so it is sent everything too. A provider asked for by name is shown, hidden or not.
struct Shown: Sendable, Equatable {
    /// Asked for by name: only this one.
    var only: Provider? = nil
    var hidden: Set<String> = []
    static let all = Shown()

    var hidesAny: Bool { only != nil || Provider.allCases.contains { hidden.contains($0.rawValue) } }
    func shows(_ p: Provider) -> Bool { only.map { $0 == p } ?? !hidden.contains(p.rawValue) }
    /// A provider by its word, as an allowance names it. A word this version does not know is shown, unless one provider was asked for.
    func shows(word: String) -> Bool { Provider(rawValue: word).map(shows) ?? (only == nil) }

    /// The providers shown, for a usage question. nil: every one, or one asked for by name, which the question says itself.
    /// Also nil when every provider is hidden: an empty list means every one to the counter, so that answer is not filtered.
    var providers: [Provider]? {
        guard only == nil, hidesAny else { return nil }
        let list = Provider.allCases.filter(shows); return list.isEmpty ? nil : list
    }

    func accounts(_ a: [AccountUsage]) -> [AccountUsage] { hidesAny ? a.filter { shows($0.provider) } : a }
    func mac(_ m: MacSnapshot) -> MacSnapshot {
        guard hidesAny else { return m }
        var m = m; m.accounts = accounts(m.accounts); m.allowances = m.allowances?.filter { shows(word: $0.product) }; return m
    }
    func fleet(_ f: FleetSnapshot) -> FleetSnapshot {
        guard hidesAny else { return f }
        var f = f; f.accounts = accounts(f.accounts); f.macs = f.macs.map(mac); return f
    }
    func picture(_ p: Past.Picture) -> Past.Picture { hidesAny ? Past.Picture(fleet: fleet(p.fleet), working: p.working, spare: p.spare) : p }
}

/// STUB, until Neon writes it (listed for Neon in the report of branch providers/compat): the line under `show`, `show limits` and `show fleet`
/// that says which providers are left out, and how to see one. Draft words only.
enum ShownWords {
    static func hidden(_ p: [Provider]) -> String { "Hidden: \(p.map(\.title).joined(separator: ", ")). Run MacAgentHelper show --provider NAME to view one." }
}

extension Router {
    /// `show` asks for one account by its ID only in `show limits`. Elsewhere an ID is a Mac, a drive or a hold.
    static func showNames(_ args: Args) -> [String] { (args["topic"]?.string ?? "now") == "usage" ? ["account", "id"] : ["account"] }
    /// Says, under a person's or agent's answer, which providers it leaves out. Nothing when none are, or one was asked for by name.
    static func sayingHidden(_ a: Answer, _ s: Shown) -> Answer {
        guard s.only == nil, case let gone = Provider.allCases.filter({ !s.shows($0) }), !gone.isEmpty, a.error == nil else { return a }
        var b = a; b.text += (b.text.isEmpty ? "" : "\n") + ShownWords.hidden(gone); return b
    }
    /// What this answer shows. `names`: the arguments that ask for one account by name, which is then shown whatever its provider.
    func shown(_ args: Args, _ who: Who, names: [String] = ["account"]) async throws -> Shown {
        guard who.viaPeer == nil, !who.app else { return .all }
        if let t = try args.text("provider", max: 20) {
            guard let p = Provider(rawValue: t) else { throw Failure(.usage, "provider must be \(Provider.idList).") }
            return Shown(only: p)
        }
        if (names + ["providers"]).contains(where: { (args[$0] ?? .null) != .null }) { return .all }
        return Shown(hidden: Set(await ctx.config.value.hiddenProviders ?? []))
    }
    /// The facts file agents read: only what is shown, as `MacAgentHelper show` is.
    static func shownToAgents(_ hidden: [String]?) -> @Sendable (FleetSnapshot) -> FleetSnapshot {
        let s = Shown(hidden: Set(hidden ?? []))
        return { s.fleet(Hub.forAnyReader($0)) }
    }
}
