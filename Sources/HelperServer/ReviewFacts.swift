import Foundation
import HelperCore
import Synchronization

/// Where the joined rows come from: this helper's own verbs. Tests give made-up pages.
protocol FactSource: Sendable {
    func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage     // titles: only of chats on this Mac
    func periods(from: Date, to: Date) async throws -> [LimitPeriod]?      // nil: this version does not keep them
    func specs() async throws -> [MacSpec]?
}
extension FactSource { func runs(_ q: RunQuery) async throws -> RunFactPage { try await runs(q, titles: false) } }
/// What a test puts in the place of the real one.
final class FactPlace: Sendable { private let folder = Mutex(NSHomeDirectory()); var home: String { get { folder.withLock { $0 } } set { folder.withLock { $0 = newValue } } }
    private let given = Mutex<(any FactSource)?>(nil); var source: (any FactSource)? { get { given.withLock { $0 } } set { given.withLock { $0 = newValue } } } }

struct HelperFacts: FactSource {
    let router: Router
    func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage {
        let h = try router.facting(), accounts = await router.hub.mergedAccounts(), c = await router.ctx.config.value
        return try await h.runFacts(q, RunFactAsk(aliases: Accounts.aliases(accounts), prices: CataloguePrices(await router.catalogue.value), macs: Dictionary(c.peers.map { ($0.id, $0.title) }) { a, _ in a }, titles: titles))
    }
    /// The same rows as `MacAgentHelper usage --periods`. Nil when no Mac has one yet.
    func periods(from: Date, to: Date) async throws -> [LimitPeriod]? {
        let weeks = max(0.1, Date().timeIntervalSince(from) / 604_800), a = try await router.limitPeriods(["weeks": .number(weeks)], nil); guard let d = a.data else { return nil }
        let p = try Wire.decode(LimitPeriodsPage.self, from: d); return p.since == nil ? nil : p.periods.filter { $0.from <= to && $0.resetsAt.map { $0 > from } ?? true }
    }
    func specs() async throws -> [MacSpec]? { let r = router; return try await r.ctx.db.reading { try LimitLog.specs(nil, $0) } }
}

/// Words that may cross between Macs or go in a file. A name from a chat's folder or an account can be a path or an address.
enum Plain {
    static func word(_ s: String?, max: Int = 60) -> String? {
        guard let s, case let t = Text.safe(s.contains("/") ? s.split(separator: "/").last.map(String.init) ?? "" : s, max: max), !t.isEmpty, !SecretText.found(in: t), !t.contains("@") else { return nil }; return t
    }
    /// An app or a model says its own name, which can have a slash in it.
    static func name(_ s: String?, max: Int = 60) -> String? { s.map { Text.safe($0, max: max) }.flatMap { $0.isEmpty || SecretText.found(in: $0) || $0.contains("@") || $0.split(separator: " ").contains { $0.count > 1 && ($0.hasPrefix("/") || $0.hasPrefix("~")) } ? nil : $0 } }
    /// What a Mac is called. One whose name is a path or an address is called by its ID.
    static func mac(_ title: String?, _ id: String) -> String { name(title, max: 40) ?? id }
    /// The owner's own name for it. One that is an address becomes the provider and the end of its ID.
    static func account(_ a: AccountUsage) -> String { name(a.displayName, max: 40) ?? "\(a.provider.title) \((a.id.split(separator: "/").last ?? "").suffix(4))" }
}

extension Router {
    var source: any FactSource { factPlace.source ?? HelperFacts(router: self) }
    /// The dates of `range`, or of `from` and `to`, by the clock of whoever asks.
    func period(_ args: Args) throws -> (from: Date, to: Date, name: String, zone: String) {
        let from = try args.date("from"), to = try args.date("to"), word = try args.text("range") ?? (from == nil ? "30d" : "custom")
        guard let r = UsageRange(rawValue: word), r != .reset, (r == .custom) == (from != nil) else { throw Failure(.usage, "\(Say.quote(word, max: 20)) is not a range here.", fix: "Use --range today, 7d, 30d, 90d or month.") }
        let zone = try args.text("zone", max: 60), p = try UsagePeriod(UsageQuery(r, from: from, to: to, compare: false, zone: zone), now: Date())
        return (p.from, p.to, word, zone ?? TimeZone.current.identifier)
    }
    /// Every page, one at a time, so a month of chats is never all in memory.
    func eachRun(_ q: RunQuery, most: Int = 1000, _ f: (RunFactPage) async throws -> Void) async throws {
        var q = q; for _ in 0..<most { let p = try await source.runs(q); try await f(p); guard let next = p.next, next != q.after else { return }; q.after = next }
        throw Failure(.limit, "There are too many chats in that time to read at once.", fix: "Use a shorter range.")
    }
    /// What is known of each Mac, with the ones that sent nothing named too: an older version, or one never reached.
    func whole(_ c: FactCoverage) async -> FactCoverage {
        var c = c; let cfg = await ctx.config.value
        for (id, title) in [(cfg.macID, cfg.macTitle)] + cfg.peers.map({ ($0.id, $0.title) }) where !c.macs.contains(where: { $0.mac == id }) { c.macs.append(.init(mac: id, title: title, to: nil, complete: false)) }
        for i in c.macs.indices { c.macs[i].title = Plain.mac(c.macs[i].title, c.macs[i].mac) }
        return c
    }
}
