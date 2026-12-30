import Foundation
import HelperCore

/// A year of days: `usage-year`. Another picture of it, or a line of text, needs no more than this answer.
extension Router {
    func usageYear(_ args: Args) async throws -> Answer {
        guard let u = s.history as? any UsageYears else { throw Failure(.failed, "Tokens are not counted on this Mac.") }
        let now = Date(), c = await ctx.config.value, accounts = await hub.mergedAccounts()
        var q = try await usageQuery(args, accounts, c, now); q.by = .day; q.compare = false
        func whole(_ k: String) throws -> Int? { try args.num(k).map { Int(exactly: $0) ?? 0 } }
        let year = try whole("year"), weeks = try whole("weeks"), range = try args.text("range")
        let dates = ["from", "to"].contains { args[$0] != nil && args[$0] != .null }
        if dates || range != nil {
            guard year == nil, weeks == nil, !dates || range == nil || q.range == .custom else {
                throw Failure(.usage, "Choose dates, a range, a year or weeks separately.")
            }
            if dates { q.range = .custom }
            let period = try UsagePeriod(q, now: now)
            (q.from, q.to) = (period.from, period.to)
        } else {
            var days = try UsagePeriod.calendar(q.zone); days.firstWeekday = min(7, max(1, try whole("first_weekday") ?? Calendar.current.firstWeekday))
            (q.from, q.to) = try UsageYear.dates(year: year, weeks: weeks, now: now, days)
        }
        q.range = .custom
        let query = q, list = await catalogue.value, prices = CataloguePrices(list), titles = Dictionary(c.peers.map { ($0.id, $0.title) }) { a, _ in a }
        var r = try await within(9, ends: true) { try await u.usageYear(query, prices: prices, macs: titles, now: now) }
        r.models = r.models.map { list.title(model: $0) ?? $0 }
        return Answer(req: "", outcome: r.adding == nil && !r.gaps.contains { $0.why == .unknown } ? .complete : .partial, text: Self.text(r), raw: Wire.bytes(r))
    }

    static func text(_ r: UsageYear) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.timeZone = r.calendar.timeZone; f.dateFormat = "d MMM yyyy"
        func day(_ n: Int) -> String { f.string(from: r.start(of: n)) }
        func run(_ x: UsageYear.Run) -> String { "\(Say.n(x.days, "day")), \(x.days == 1 ? day(x.from) : "\(day(x.from)) to \(day(x.to))")" }
        let span = "\(day(0)) to \(day(r.length - 1))", unknown = r.gaps.filter { $0.why == .unknown }.reduce(0) { $0 + $1.to - $1.from + 1 }
        guard !r.days.isEmpty else { return unknown > 0 || r.first == nil ? "No use is recorded for \(span)." : "Nothing was used from \(span)." }
        var out = ["\(span): \(UsageWords.tokens(Int(r.tokens.total ?? 0))) tokens in \(Say.n(r.distinctChats, "chat")) on \(Say.n(r.active, "day"))."]
        if let c = r.cost.total { out.append("API estimate \(r.cost.isFloor == true ? "at least " : "")\(c.formatted(.currency(code: "USD").precision(.fractionLength(2)).locale(Locale(identifier: "en_US")))). Your subscription is billed separately.") }
        if let b = r.tokens.busiest, let d = r.days.first(where: { $0.n == b }) { out.append("Busiest day: \(day(b)), \(UsageWords.tokens(d.tokens)) tokens in \(Say.n(d.chats, "chat")).") }
        if let x = r.longest { out.append("Longest run: \(run(x)).") }
        if let x = r.current { out.append("Current run: \(run(x)).") }
        if let first = r.first, first > r.from { out.append("The first record is from \(f.string(from: first)).") }
        if unknown > 0 { out.append("\(Say.n(unknown, "day")) without a figure \(unknown == 1 ? "has" : "have") not been read in full, so \(unknown == 1 ? "it is" : "they are") not known.") }
        out += r.months.reversed().filter { $0.why == nil }.map { m in f.dateFormat = "MMM yyyy"; return "\(f.string(from: m.start)): \(UsageWords.tokens(m.tokens)) tokens, \(Say.n(m.active, "day"))" }
        if let a = r.adding { out.append("\(Say.n(a, "hour")) with new requests \(a == 1 ? "is" : "are") still being added up. Ask again in a minute.") }
        return out.joined(separator: "\n")
    }
}
