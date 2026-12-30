import Foundation
import HelperCore

/// `agentbar usage split`: how one account's limit rose, and how much of it each Mac explains. The rest was used somewhere none of them saw.
extension Router {
    func usageSplit(_ args: Args, _ who: Who) async throws -> Answer {
        guard let h = s.history as? any UsageSplitting else { throw Failure(.notMet, SplitWords.noHistory) }
        guard let name = try args.text("account", max: 120) else { throw Failure(.usage, SplitWords.needAccount, fix: "MacAgentHelper usage split --account NAME") }
        let accounts = await hub.mergedAccounts(), a = try Self.account(name, in: accounts)
        guard let windows = a.limits.value, !windows.isEmpty else { throw Failure(.notFound, SplitWords.noLimits, fix: "MacAgentHelper show usage") }
        let w: LimitWindow
        if let id = try args.text("window", max: 60) {
            guard let found = windows.first(where: { $0.id == id }) else { throw Failure(.notFound, SplitWords.noWindow, fix: "MacAgentHelper show usage --json") }
            w = found
        } else { w = Self.splitWindow(windows) }
        let p = try period(args), now = Date()
        let length = p.to.timeIntervalSince(p.from)
        guard length > 0, length <= 92 * 86400 else { throw Failure(.usage, SplitWords.tooLong, fix: "Use --range today, 7d, 30d or 90d.") }
        let by = try args.text("by", max: 10)
        guard by == nil || by == "hour" || by == "day" else { throw Failure(.usage, SplitWords.badStep, fix: "Use --by hour or --by day.") }
        let step: Double = by == "hour" ? 3600 : by == "day" ? 86400 : length <= 2 * 86400 ? 3600 : 86400
        guard length / step <= 2300 else { throw Failure(.usage, SplitWords.tooMany, fix: "Use --by day.") }
        let c = await ctx.config.value
        let pace = PaceAsk(account: a.id, aliases: Accounts.aliases(accounts), provider: a.provider, plan: a.plan, windows: windows, readAt: a.limits.at, agentsWorking: nil)
        let ask = SplitAsk(pace: pace, window: w.id, from: p.from, to: p.to, step: step, macs: Dictionary(c.peers.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }))
        let split = try await within(8) { try await h.usageSplit(ask, prices: CataloguePrices(await self.catalogue.value), now: now) }
        return Answer(req: "", outcome: split.total.why == nil ? .complete : .partial, text: SplitWords.text(split, account: a, window: w), raw: Wire.bytes(split))
    }
    /// For `week`: each account's weekly limit over the same days, totals only. An account that cannot be split is left out, never shown as nothing.
    func weekSplits(from: Date, to: Date) async -> [(account: AccountUsage, split: UsageSplit)] {
        guard let h = s.history as? any UsageSplitting else { return [] }
        let accounts = await hub.mergedAccounts(), aliases = Accounts.aliases(accounts), c = await ctx.config.value, now = Date()
        let prices = CataloguePrices(await catalogue.value), macs = Dictionary(c.peers.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        var out: [(AccountUsage, UsageSplit)] = []
        for a in accounts where !Accounts.isBlank(a) {
            guard let windows = a.limits.value, let w = Self.weekWindow(windows) else { continue }      // the line says weekly, so only a weekly limit
            let pace = PaceAsk(account: a.id, aliases: aliases, provider: a.provider, plan: a.plan, windows: windows, readAt: a.limits.at, agentsWorking: nil)
            let ask = SplitAsk(pace: pace, window: w.id, from: from, to: to, step: 86400, macs: macs)
            guard var split = try? await within(3, { try await h.usageSplit(ask, prices: prices, now: now) }), split.total.rose != nil else { continue }
            split.parts = []; out.append((a, split))
        }
        return out
    }
    /// The limit a split is about when none is named: the weekly one all work counts in, else the first all work counts in.
    static func splitWindow(_ windows: [LimitWindow]) -> LimitWindow {
        weekWindow(windows) ?? windows.first(where: \.isShared) ?? windows[0]
    }
    /// The weekly limit all work counts in, if the account has one.
    static func weekWindow(_ windows: [LimitWindow]) -> LimitWindow? { windows.first { $0.isShared && ($0.durationSeconds ?? 0) >= 6 * 86400 } }
}
