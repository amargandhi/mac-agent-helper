import Foundation
import HelperCore

extension Router {
    func withPaces(_ list: [AccountUsage], agents: [MacSnapshot]) async -> [AccountUsage] {
        let live = agents.filter { $0.state == .live }, working = live.flatMap(\.agents).filter(\.isWorking), aliases = Accounts.aliases(list)
        let asks = list.compactMap { a -> PaceAsk? in
            guard !Accounts.isBlank(a), a.limits.state == .live, let windows = a.limits.value else { return nil }
            let count = live.isEmpty ? nil : working.count { $0.tool == a.provider.rawValue }
            return PaceAsk(account: a.id, aliases: aliases, provider: a.provider, plan: a.plan, windows: windows, readAt: a.limits.at, agentsWorking: count)
        }
        let rooms = live.compactMap { $0.host?.readings?.room?.answer }
        let room: Bool? = rooms.contains(.yes) ? true : !rooms.isEmpty && rooms.count == live.count && rooms.allSatisfy { $0 == .no } ? false : nil
        let ids = Set(live.map(\.id))
        let heard = live.count == agents.count && agents.allSatisfy { $0.accountsUnread != true } && list.allSatisfy { ids.isSuperset(of: $0.signedInOn) }
        let macs: Set<String> = heard ? ids : []
        let answers = await PaceCache.shared.read(self, asks, Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), room, macs)
        let now = Date()
        return list.map { a in
            var a = a; a.paces = nil; a.cases = nil
            guard !Accounts.isBlank(a), let windows = a.limits.value else { return a }
            a.paces = windows.map { w in
                if a.limits.state == .live, w.isCurrent(at: now), let p = answers[a.id]?.paces.first(where: { $0.windowID == w.id }) { return p }
                var p = LimitPace(windowID: w.id, code: .unknown, at: now); p.why = .oldReading; p.share = .init(why: heard ? .oldReading : .macAway); p.readAt = w.readAt ?? a.limits.at; return p
            }
            if a.limits.state == .live { a.cases = answers[a.id]?.cases }
            return a
        }
    }
    static func cases(_ accounts: [AccountUsage], _ macs: [MacSnapshot]) -> [UseCase] {
        UseCases.fleet(accounts.filter { !Accounts.isBlank($0) }.map { ($0, $0.paces ?? []) }, macs: macs, now: Date())
    }
}

extension Hub {
    func pendingAgents(_ macs: Set<String>, to: Date) -> [String: [SeriesPoint]] {
        Dictionary(uniqueKeysWithValues: macs.map { ($0, recorder.tail("agents/\($0)", from: .distantPast, to: to)) })
    }
}

actor PaceCache {
    static let shared = PaceCache()
    struct Found: Sendable { var paces: [LimitPace], cases: [UseCase] }
    typealias Result = [String: Found]
    private struct Entry {
        weak var owner: Router?
        let asks: [PaceAsk], room: Bool?, macs: Set<String>, until: ContinuousClock.Instant, task: Task<Result, Never>
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private struct Reader { weak var hub: Hub? }
    private var readers: [ObjectIdentifier: Reader] = [:]
    func follow(_ hub: Hub, db: Database) {
        readers = readers.filter { $0.value.hub != nil }
        readers[ObjectIdentifier(db)] = Reader(hub: hub)
    }
    func forget(_ group: RecordGroup, db: Database) async {
        entries.removeAll()
        if group == .limits { await readers[ObjectIdentifier(db)]?.hub?.reloadForecasts() }
    }

    func read(_ router: Router, _ asks: [PaceAsk], _ accounts: [String: AccountUsage], _ room: Bool?, _ macs: Set<String>) async -> Result {
        guard !asks.isEmpty else { return [:] }
        let id = ObjectIdentifier(router)
        entries = entries.filter { $0.value.owner != nil && $0.value.until > .now }
        if let last = entries[id], last.room == room, last.macs == macs, last.asks.elementsEqual(asks, by: { a, b in
            a.account == b.account && a.provider == b.provider && a.plan == b.plan && a.readAt == b.readAt &&
            a.agentsWorking == b.agentsWorking && a.windows == b.windows && a.aliases == b.aliases
        }) {
            var result = await last.task.value
            // A correction can arrive within the 15 seconds while the provider's
            // reading stays the same. Never serve the old attribution over it.
            guard result.values.contains(where: { $0.paces.contains { $0.share?.explained != nil || $0.share?.hasOther == true } }) else { return result }
            let me = router.hub.macID
            let ready = try? await router.ctx.db.reading { try LimitShares.ready(me, macs, Date(), $0) != nil }
            if ready != true {
                for id in Array(result.keys) {
                    guard var found = result[id] else { continue }
                    for i in found.paces.indices { found.paces[i].share = .init(why: .countBehind) }
                    result[id] = found
                }
                if entries[id]?.task == last.task { entries[id] = nil }
            }
            return result
        }
        // Share the work before yielding. Only the paces belong to this cache, never the rest of the answer.
        let next = Task { await Self.work(router, asks, accounts, room, macs) }
        entries[id] = Entry(owner: router, asks: asks, room: room, macs: macs, until: .now + .seconds(15), task: next)
        return await next.value
    }

    private static func work(_ router: Router, _ asks: [PaceAsk], _ accounts: [String: AccountUsage], _ room: Bool?, _ macs: Set<String>) async -> Result {
        let now = Date()
        var facts: [String: [PaceFacts]] = [:]
        let prices = CataloguePrices(await router.catalogue.value)
        if let h = router.s.history as? any PaceReading {
            do { facts = try await within(2) { try await h.paceFacts(asks, prices: prices, now: now) } }
            catch { facts = [:] } // The provider's reading alone still gives left and needed.
        }
        let cold = await ColdCache.shared.read(router, asks, prices, now)
        // What this Mac's own answer said. An older figure of another Mac is in `limit-facts`.
        let saved = try? await within(2) { [db = router.ctx.db] in try await db.atomically { try LimitFacts.credits(from: now.addingTimeInterval(-60 * 86400), now: now, $0) } }
        let shares: LimitShares.Result
        do {
            shares = try await within(1, ends: true) { [db = router.ctx.db, hub = router.hub] in
                let pending = await hub.pendingAgents(macs, to: now)
                let reader = try await db.reader() ?? db
                return try await reader.reading { try LimitShares.read(asks, me: hub.macID, macs: macs, prices: prices, now: now, pending: pending, $0) }
            }
        } catch { shares = [:] } // The reading and pace still stand. Attribution explicitly reports unavailable.
        var result: Result = [:]
        var seen: [String: LimitPeriodsSeen] = [:]
        do {
            seen = try await within(1, ends: true) { [db = router.ctx.db] () async throws -> [String: LimitPeriodsSeen] in
                let reader = try await db.reader() ?? db
                return try await reader.reading { try LimitPeriodsSeen.read(asks, now: now, $0) }
            }
        } catch {} // Without them nothing is said of a new period or of what was just used.
        for a in asks {
            let own = Set([a.account] + (a.aliases ?? []).filter { $0.account == a.account }.map(\.id))
            let read = a.windows.filter { $0.isCurrent(at: now) }.map { w in facts[a.account]?.first { $0.windowID == w.id } ?? PaceFacts(windowID: w.id, used: w.usedPercent, readAt: a.readAt, resetsAt: w.resetsAt, length: w.durationSeconds, noTokens: .noTokens, agentsWorking: a.agentsWorking) }
            let extra = Set(a.windows.filter { $0.extra == true }.map(\.id))
            var paces = PaceMath.capped(read.map { PaceMath.work($0, now: now) }, extra: extra)
            for i in paces.indices {
                let id = paces[i].windowID
                paces[i].share = shares[a.account]?[id] ?? .init(why: .unavailable)
                paces[i].reset = seen[a.account]?.resets[id]; paces[i].burn = seen[a.account]?.burns[id]
            }
            guard let account = accounts[a.account] else { result[a.account] = Found(paces: paces, cases: []); continue }
            var f = UseCaseFacts(account: account); f.paces = paces; f.facts = read; f.room = room; f.cold = cold[a.account]
            // An allowance of its own beside the ordinary one says nothing here. A limit whose figure is out of date may be nearly full, so nothing can be said to fit beside it.
            let old = a.windows.filter { !$0.isCurrent(at: now) }.map { w -> LimitPace in var p = LimitPace(windowID: w.id, code: .unknown, at: now); p.why = .oldReading; return p }
            f.speed = SpeedAdvice.work((paces + old).filter { !extra.contains($0.windowID) }, facts: read, room: room, now: now)
            f.offer = prices.offer(a.provider, plan: a.plan, at: now); f.offerAfter = f.offer?.until.map { prices.offer(a.provider, plan: a.plan, at: $0)?.included ?? 1 } ?? 1
            f.resetsAvailable = saved?.counts.filter { own.contains($0.account) }.max { $0.readAt < $1.readAt }; f.resets = saved?.all.filter { own.contains($0.account) } ?? []
            result[a.account] = Found(paces: paces, cases: UseCases.work(f, now: now))
        }
        return result
    }
}

/// The last new period of each limit, and what the last readings say was used between them.
struct LimitPeriodsSeen: Sendable {
    var resets: [String: LimitReset] = [:], burns: [String: LimitBurn] = [:]
    static func read(_ asks: [PaceAsk], now: Date, _ db: isolated Database) throws -> [String: Self] {
        var out: [String: Self] = [:]
        for a in asks {
            // The readings are under the name this Mac had for the account when they came.
            let ids = [a.account] + Set((a.aliases ?? []).filter { $0.account == a.account }.map(\.id)).subtracting([a.account]).sorted()
            var one = Self(); let found = try LimitReset.latest(ids, db)
            for w in a.windows where w.isCurrent(at: now) {
                let new = try a.readAt.flatMap { try LimitReset.unwritten(ids, w, at: $0, known: found, db) }
                if var r = new ?? found.first(where: { $0.window == w.id }), r.observedAt <= now, w.resetsAt.map({ $0 > r.expectedAt }) ?? true { r.account = a.account; one.resets[w.id] = r }
                guard let at = a.readAt else { continue }
                let points = try ids.map { try db.points("usage/\($0)/\(w.id)", from: at.addingTimeInterval(-3600), to: at) }.max { ($0.last?.at ?? .distantPast) < ($1.last?.at ?? .distantPast) } ?? []
                one.burns[w.id] = LimitBurn.work(w, readAt: at, points: points, now: now)
            }
            out[a.account] = one
        }
        return out
    }
}

/// Chats go cold over minutes, not seconds, so this is read again at most every two minutes, and only while somebody looks.
private actor ColdCache {
    static let shared = ColdCache()
    private var kept: [ObjectIdentifier: (owner: Weak, until: ContinuousClock.Instant, asks: [String], facts: [String: ColdFacts])] = [:]
    private struct Weak { weak var it: Router? }
    func read(_ router: Router, _ asks: [PaceAsk], _ prices: CataloguePrices, _ now: Date) async -> [String: ColdFacts] {
        guard let h = router.s.history as? any ColdReading else { return [:] }
        let id = ObjectIdentifier(router), names = asks.map(\.account); kept = kept.filter { $0.value.owner.it != nil }
        if let k = kept[id], k.until > .now, k.asks == names { return k.facts }
        let facts = (try? await within(2) { try await h.coldChats(asks, prices: prices, now: now) }) ?? [:]
        kept[id] = (Weak(it: router), .now + .seconds(120), names, facts); return facts
    }
}
