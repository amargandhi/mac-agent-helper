import Foundation
import HelperCore

enum RunDays: Int, CaseIterable, Identifiable { case day = 1, week = 7, month = 30, quarter = 90
    var id: Int { rawValue } }

/// Everything the window asks the helper for besides the live snapshot. Each answer is kept, and only what is newer is asked for.
@MainActor final class DashReads {
    /// One recorded line. `isPartial` when a piece of it could not be read: that piece is a gap.
    struct Track: Sendable {
        var points: [SeriesPoint], from: Date, to: Date, missingHistory = false, askedAt = Date.distantPast
        // An unanswered update can be retried from the same cursor without reloading a week.
        var missingTail = false
        var isPartial: Bool { missingHistory || missingTail }
    }

    let model: AppModel
    /// Stands in for the helper in tests. nil: the helper is asked, and its answer is read straight into its type.
    var request: (@MainActor (String, [String: JSONValue], TimeInterval) async throws -> Answer)?
    init(model: AppModel) { self.model = model }
    private func ask(_ verb: String, _ args: [String: JSONValue], timeout: TimeInterval = 20) async throws -> Answer {
        try Task.checkCancellation()
        let answer = if let request { try await request(verb, args, timeout) } else { try await model.ask(verb, args, timeout: timeout) }
        try Task.checkCancellation()
        return answer
    }
    /// Without a tree of values in between. A report of 30 days is large, and a series larger.
    private func ask<T: Decodable & Sendable>(_ type: T.Type, _ verb: String, _ args: [String: JSONValue]) async throws -> (answer: Answer, data: T?) {
        if request != nil {
            let a = try await ask(verb, args)
            guard let d = a.data else { return (a, nil) }
            return (a, try await decode(type, d))
        }
        try Task.checkCancellation()
        let a = try await model.typedAnswer(type, verb, args)
        try Task.checkCancellation()
        return a
    }
    private func decode<T: Decodable & Sendable>(_ type: T.Type, _ data: JSONValue) async throws -> T {
        let value = try await AppModel.offMain { try Wire.decode(type, from: data) }
        try Task.checkCancellation()
        return value
    }
    /// Keep the selected page's inputs. Inactive graphs, reports and past searches are cheap to ask for again.
    func rest(keeping r: DashStore.Reading) {
        stopReview(); slices = []; pendingUsage = [:]
        let names = Set(r.names)
        if tracks.keys.contains(where: { !names.contains($0) }) {
            tracks = tracks.filter { names.contains($0.key) }
            trackVersion += 1
        }
        order.removeAll { q in
            if r.part == .now { return q != WorkPicture.Span.today.query && q != WorkPicture.Span.week.query }
            return q != r.usage
        }
        reports = reports.filter { order.contains($0.key) }; usageProblems = usageProblems.filter { order.contains($0.key) }
        if r.part != .limits { periods = nil; periodsWithout = []; periodsAt = .distantPast; extras = []; extrasAt = .distantPast }
        if r.part != .chats { clearHits() }
        if r.part != .stopped { stops = [:] }
        if r.part != .activity { events = [:] }
    }
    private(set) var trackProblem: String?
    // A correction can replace a point without moving either end of its track.
    private(set) var trackVersion = 0
    private var usageProblems: [UsageQuery: String] = [:]
    private var tracks: [String: Track] = [:], reports: [UsageQuery: UsageReport] = [:], order: [UsageQuery] = []

    // MARK: Graphs

    /// The helper shortens an answer of more than 600 readings and keeps only the highest of each stretch, which would lose a drive's lowest point.
    /// So a long period is asked for in pieces short enough to come back whole.
    static let piece = 8 * 3600.0, lead = 360.0
    static func pieces(_ from: Date, _ to: Date) -> [(from: Date, to: Date)] {
        var out: [(Date, Date)] = [], a = from; while a < to { let b = min(to, a.addingTimeInterval(piece)); out.append((a, b)); a = b }; return out
    }
    func track(_ name: String) -> Track? { tracks[name] }
    func hasRead(_ names: [String], since: Date) -> Bool {
        if names.isEmpty { return periodsAt >= since }
        return names.allSatisfy { name in tracks[name].map { !$0.isPartial && $0.to >= since } ?? false }
    }
    func points(for names: [String]) -> [String: [SeriesPoint]] {
        var out: [String: [SeriesPoint]] = [:]
        for name in names { out[name] = tracks[name]?.points }
        return out
    }
    private struct Batch: Sendable {
        let names: [String], parts: [(from: Date, to: Date)], incremental: Bool
    }
    private typealias Lines = [String: [SeriesPoint]]

    /// The wire uses whole seconds. Use the same boundaries for the overlap, joins and gap markers.
    private static func second(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
    private static func batches(_ names: [String], from: Date, to: Date, incremental: Bool) -> [Batch] {
        guard !names.isEmpty else { return [] }
        let parts = pieces(from, to)
        return stride(from: 0, to: names.count, by: 60).map { i in
            Batch(names: Array(names[i..<min(i + 60, names.count)]), parts: parts, incremental: incremental)
        }
    }

    /// After the first read, ask only for the tail with a minute of overlap.
    func load(_ names: [String], from: Date, to end: Date = Date(), starts: [String: Date] = [:]) async {
        let to = Self.second(end)
        guard !names.isEmpty, Self.second(from.addingTimeInterval(-Self.lead)) < to, !Task.isCancelled else { return }
        let wanted = Set(names)
        var fresh: [String] = [], old: [String] = [], since = to, earliest = to
        for name in wanted.sorted() {
            let required = max(from, min(starts[name] ?? from, to))
            if let t = tracks[name], t.from <= required, t.to <= to, to.timeIntervalSince(t.to) <= Self.piece - 60,
               !t.missingHistory || to.timeIntervalSince(t.askedAt) < 300 {
                old.append(name); since = min(since, t.to)
            } else { fresh.append(name); earliest = min(earliest, required) }
        }
        // A week already on screen must not turn opening one five-hour line into another week of reads.
        let start = Self.second(earliest.addingTimeInterval(-Self.lead))
        let batches = Self.batches(old, from: Self.second(since.addingTimeInterval(-60)), to: to, incremental: true)
            + Self.batches(fresh, from: start, to: to, incremental: false)
        do {
            let joined = try await readSeries(batches, from: earliest, to: to, previous: tracks)
            try Task.checkCancellation()
            tracks.merge(joined) { $0.to > $1.to ? $0 : $1 }
            trackVersion += 1
            trackProblem = nil
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { trackProblem = AppModel.words(error) } }
        if !Task.isCancelled, tracks.count > 40, tracks.keys.contains(where: { !wanted.contains($0) }) {
            tracks = tracks.filter { wanted.contains($0.key) }
            trackVersion += 1
        }
    }

    /// One queue for both dimensions. Every answer goes back in request order, regardless of arrival order.
    private func readSeries(_ batches: [Batch], from: Date, to: Date, previous: [String: Track]) async throws -> [String: Track] {
        let jobs = batches.flatMap { batch in batch.parts.map { (names: batch.names, from: $0.from, to: $0.to) } }
        var replies = [Lines?](repeating: nil, count: jobs.count), failure: (any Error)?
        try await withThrowingTaskGroup(of: (Int, Result<Lines, any Error>).self) { group in
            var next = 0, running = 0
            while next < jobs.count || running > 0 {
                try Task.checkCancellation()
                while running < 3 && next < jobs.count {
                    let i = next, job = jobs[i]
                    group.addTask { await self.reply(i, job) }
                    next += 1; running += 1
                }
                guard let (i, result) = try await group.next() else { break }
                running -= 1
                switch result {
                case .success(let lines): replies[i] = lines
                case .failure(is CancellationError): throw CancellationError()
                case .failure(let error): failure = error
                }
            }
        }
        try Task.checkCancellation()
        if let failure, replies.allSatisfy({ $0 == nil }) { throw failure }
        return try await Self.join(batches, replies, from: from, to: to, previous: previous)
    }
    private func reply(_ i: Int, _ job: (names: [String], from: Date, to: Date)) async -> (Int, Result<Lines, any Error>) {
        do {
            try Task.checkCancellation()
            let args: [String: JSONValue] = ["names": .array(job.names.map { .string($0) }), "from": Wire.value(job.from), "to": Wire.value(job.to)]
            guard let all = try await ask([Series].self, "series", args).data else { throw Failure(.failed, DashWords.noReadingsSent) }
            var lines: Lines = [:]
            for line in all where lines[line.id] == nil { lines[line.id] = line.points }
            return (i, .success(lines))
        } catch { return (i, .failure(error)) }
    }

    @concurrent private static func join(_ batches: [Batch], _ replies: [Lines?], from: Date, to: Date, previous: [String: Track]) async throws -> [String: Track] {
        var out: [String: Track] = [:], offset = 0
        let cut = to.addingTimeInterval(-8 * 86400)
        for batch in batches {
            for name in batch.names {
                try Task.checkCancellation()
                if batch.incremental, var t = previous[name] {
                    if let tail = replies[offset]?[name] {
                        let begin = batch.parts[0].from
                        t.points = t.points.filter { $0.at < begin && $0.at > cut } + tail
                        t.to = to; t.missingTail = false
                    } else {
                        if !t.missingTail, let last = t.points.last, last.value != nil, t.to < to {
                            t.points.append(.init(at: max(t.to, last.at.addingTimeInterval(1)), value: nil))
                        }
                        t.missingTail = true
                    }
                    out[name] = t
                    continue
                }
                var points: [SeriesPoint] = [], partial = false, answered = false
                for (k, part) in batch.parts.enumerated() {
                    guard let line = replies[offset + k]?[name] else {
                        partial = true
                        // A reading on the shared boundary still counts. Break the line immediately after it.
                        let gap = points.last?.at == part.from ? part.from.addingTimeInterval(1) : part.from
                        points.append(.init(at: gap, value: nil))
                        continue
                    }
                    answered = true
                    for point in line where points.last.map({ point.at > $0.at }) ?? true { points.append(point) }
                }
                if !answered, var prior = previous[name] {
                    prior.missingHistory = true; prior.askedAt = to
                    out[name] = prior
                } else {
                    out[name] = Track(points: answered ? points : [], from: from, to: to, missingHistory: partial, askedAt: to)
                }
            }
            offset += batch.parts.count
        }
        return out
    }
    func keep(_ p: [SeriesPoint], for name: String, from: Date, to: Date, isPartial: Bool = false) {
        tracks[name] = Track(points: p, from: from, to: to, missingHistory: isPartial, askedAt: to)
        trackVersion += 1
    }

    /// A finished stretch has no way to show incomplete coverage. Cache only complete answers.
    private struct SliceKey: Equatable { let names: [String], from: Date, to: Date }
    private var slices: [(key: SliceKey, points: Lines)] = []
    func slice(_ names: [String], from: Date, to: Date) async -> [String: [SeriesPoint]]? {
        let key = SliceKey(names: Set(names).sorted(), from: Self.second(from), to: Self.second(to))
        guard !model.isPreview, !names.isEmpty, key.to > key.from, !Task.isCancelled else { return nil }
        if let s = slices.first(where: { $0.key == key }) { return s.points }
        let batches = Self.batches(key.names, from: key.from, to: key.to, incremental: false)
        guard let lines = try? await readSeries(batches, from: key.from, to: key.to, previous: [:]),
              !Task.isCancelled, !lines.values.contains(where: { $0.isPartial }) else { return nil }
        let points = lines.mapValues { $0.points }
        slices.append((key, points)); if slices.count > 8 { slices.removeFirst() }; return points
    }

    // MARK: Past periods of the limits

    /// Finished and running periods of every account, as the helper wrote them down. nil until the first answer.
    private(set) var periods: [LimitPeriod]?, periodsProblem: String?
    /// The Macs whose own readings are not in there yet.
    private(set) var periodsWithout: [String] = []
    private var periodsAt = Date.distantPast
    /// They only grow at a reset, so a look every five minutes is plenty.
    func loadPeriods() async {
        guard Date().timeIntervalSince(periodsAt) > 300 else { return }
        do {
            guard let p = try await ask(LimitPeriodsPage.self, "limit-periods", ["weeks": .number(13)]).data else { throw Failure(.failed, DashWords.noReadingsSent) }
            periods = p.periods; periodsWithout = p.macs.filter { !$0.complete }.map { Text.safe($0.title, max: 40) }; periodsProblem = nil; periodsAt = Date()
        } catch { if !Task.isCancelled { periodsProblem = AppModel.words(error) } }
    }
    /// For Refresh, so that the next look reads both again. What is on the page stays until then.
    func forgetPeriods() { periodsAt = .distantPast; extrasAt = .distantPast }
    func keep(periods p: [LimitPeriod], without: [String] = []) { periods = p; periodsWithout = without }

    /// Saved one-off resets that a provider lists with their end, as the helper keeps them. Only what this page draws is read.
    struct Extras: Decodable, Sendable { struct One: Decodable, Sendable { var account: String, expiresAt: Date?, state: String }; var credits: [One]? }
    private(set) var extras: [Extras.One] = []
    private var extrasAt = Date.distantPast
    func loadExtras() async {
        guard Date().timeIntervalSince(extrasAt) > 300, !Task.isCancelled else { return }
        defer { if !Task.isCancelled { extrasAt = Date() } }
        // An older helper does not know the question. Then none are drawn, and nothing is said about them.
        guard let e = try? await ask(Extras.self, "limit-facts", ["weeks": .number(1)]).data else { return }
        extras = e.credits ?? []
    }
    func keep(extras e: [Extras.One]) { extras = e; extrasAt = Date() }

    // MARK: Where a limit was used

    struct SplitKey: Hashable, Sendable { var account: String, window: String, hourly: Bool }
    /// What each Mac explains of one limit, and the rest. nil until the first answer.
    private(set) var splits: [SplitKey: UsageSplit] = [:], splitProblem: String?
    /// An older helper does not know the question. Then the tile is not drawn, and nothing is said about it.
    private(set) var splitUnknown = false
    private var splitAt: [SplitKey: Date] = [:]
    func split(_ k: SplitKey) -> UsageSplit? { splits[k] }
    /// Readings come every few minutes, so a look every two minutes is plenty. True when there is something new to draw.
    @discardableResult func loadSplit(_ k: SplitKey) async -> Bool {
        guard !splitUnknown, Date().timeIntervalSince(splitAt[k] ?? .distantPast) > 120 else { return false }; splitAt[k] = Date()
        let a: [String: JSONValue] = ["account": .string(k.account), "window": .string(k.window), "range": .string(k.hourly ? "24h" : "7d"), "by": .string(k.hourly ? "hour" : "day"), "zone": .string(TimeZone.current.identifier)]
        do {
            let r = try await model.ask("usage-split", a); guard let d = r.data else { throw Failure(.failed, DashWords.noReadingsSent) }
            splits[k] = try await AppModel.offMain { try Wire.decode(UsageSplit.self, from: d) }; splitProblem = nil
        } catch let f as Failure where Self.isOlderHelper(f) { splitUnknown = true }
        catch { if !Task.isCancelled { splitProblem = AppModel.words(error) } }
        return true
    }
    func keep(split s: UsageSplit, for k: SplitKey) { splits[k] = s; splitAt[k] = Date() }
    /// The answer of a helper that has no such command. The one from before the split was called MacAgentHelper.
    nonisolated static func isOlderHelper(_ f: Failure) -> Bool { f.code == .usage && (f.fix == "agentbar --help" || f.fix == "MacAgentHelper --help") }

    // MARK: Tokens

    private(set) var usageVersion = 0
    /// The providers shown when the reports here were asked for.
    private var usageShown = ProvidersShown()
    private var pendingUsage: [UsageQuery: Int] = [:], nextUsage = 0

    /// These two queries move at local midnight, even when no fresh reply arrives.
    func prepareOverview(at now: Date) {
        let calendar = Calendar.current, day = calendar.startOfDay(for: now)
        for span in WorkPicture.Span.allCases {
            let q = span.query
            guard let r = reports[q] else { continue }
            let start = span == .today ? day : calendar.date(byAdding: .day, value: -6, to: day)
            guard r.query.range != q.range || r.zone != q.zone || r.from != start || r.to < day || r.to > now else { continue }
            reports[q] = nil; order.removeAll { $0 == q }; usageVersion += 1
        }
        // The panel's unfiltered hourly bars have the same provider split. The fuller reply adds the comparison.
        // They never stand in for a question that has just failed.
        let q = WorkPicture.Span.today.query
        if reports[q] == nil, usageProblems[q] == nil, let today = model.today, today.hourly, today.from == day, today.to >= day, today.to <= now,
           PanelFacts.isToday(today, now) { keep(today, for: q) }
    }
    func usageProblem(for q: UsageQuery) -> String? { usageProblems[q] }
    func usage(_ q: UsageQuery) -> UsageReport? { reports[q] }
    /// The same period and filters, broken down some other way.
    func usage(like q: UsageQuery) -> UsageReport? {
        // The overview forces hourly bars even for a week. Those cannot stand in for daily bars.
        func period(_ query: UsageQuery) -> UsageQuery {
            var p = query
            if p.by != .hour && p.by != .day { p.by = nil }
            p.lines = nil
            return p
        }
        let wanted = period(q)
        return order.last { reports[$0] != nil && period($0) == wanted }.flatMap { reports[$0] }
    }
    func loadUsage(_ asked: UsageQuery) async {
        guard !Task.isCancelled else { return }
        // Kept by the question as the page asks it. The helper is asked it without the providers that are hidden.
        if model.shown != usageShown { forgetUsage(); usageShown = model.shown }
        let q = asked, wire = model.shown.usage(asked)
        nextUsage += 1
        let ticket = nextUsage
        pendingUsage[q] = ticket
        defer { if pendingUsage[q] == ticket { pendingUsage[q] = nil } }
        var a: [String: JSONValue] = ["range": .string(q.range.rawValue), "compare": .bool(q.compare)]
        if let g = q.by { a["by"] = .string(g.rawValue) }; if let z = q.zone { a["zone"] = .string(z) }
        if q.range == .custom { if let f = q.from { a["from"] = Wire.value(f) }; if let t = q.to { a["to"] = Wire.value(t) } }
        if q.lines == true { a["lines"] = true }
        if let providers = wire.providers { a["providers"] = .array(providers.map { .string($0.rawValue) }) }
        for (k, v) in [("account", q.account), ("mac", q.mac), ("model", q.model), ("app", q.app), ("project", q.project), ("chat", q.chat), ("provider", wire.provider?.rawValue)] { if let v { a[k] = .string(v.isEmpty ? "unknown" : v) } }
        do {
            let (answer, got) = try await ask(UsageReport.self, "usage", a)
            guard pendingUsage[q] == ticket else { return }
            guard usageShown == model.shown else { return }      // asked about other providers than are shown now
            guard let got, got.query.providers == wire.providers else { throw Failure(.failed, say("DashReads.theHelperSentNo")) }
            keep(Self.whole(got, answer: answer), for: q)
        } catch { if !Task.isCancelled, pendingUsage[q] == ticket { failedUsage(q, problem: AppModel.words(error)) } }
    }
    nonisolated static func report(_ data: JSONValue, answer: Answer) throws -> UsageReport { whole(try Wire.decode(UsageReport.self, from: data), answer: answer) }
    /// Older helpers omit adding from the encoded report. Their partial reply has one
    /// dedicated line for pending hours. Missing prices alone also give a partial reply.
    nonisolated static func whole(_ read: UsageReport, answer: Answer) -> UsageReport {
        var report = read
        if report.adding == nil, answer.outcome == .partial,
           let line = answer.text.firstMatch(of: #/(?m)^This is partial: ([0-9]+) hours? with new requests (?:is|are) still being added up\./#) {
            report.adding = Int(line.1)
        }
        return report
    }
    func failedUsage(_ q: UsageQuery, problem: String) {
        usageVersion += 1; reports[q] = nil; usageProblems[q] = problem; remember(q)
    }
    /// `isWanted`: whether nobody has asked the same again while this answer was read.
    func takeUsage(_ answer: Answer, for q: UsageQuery, if isWanted: () -> Bool = { true }) async throws {
        guard let d = answer.data else { throw Failure(.failed, say("DashReads.theHelperSentNo")) }
        let report = try await AppModel.offMain { try Self.report(d, answer: answer) }
        try Task.checkCancellation()
        if isWanted() { keep(report, for: q) }
    }
    /// Chats were put in another project, so every breakdown can be different.
    func forgetUsage() { usageVersion += 1; reports = [:]; usageProblems = [:]; order = []; pendingUsage = [:] }
    func keep(_ r: UsageReport, for q: UsageQuery) { usageVersion += 1; reports[q] = r; usageProblems[q] = nil; remember(q) }
    private func remember(_ q: UsageQuery) {
        order.removeAll { $0 == q }; order.append(q)
        if order.count > 24 { let old = order.removeFirst(); reports[old] = nil; usageProblems[old] = nil }
    }

    private static func key(_ mac: String?, _ days: RunDays) -> String { "\(days.rawValue)|\(mac ?? "")" }

    // MARK: What stopped agents, what happened, and messages

    struct Told<T> { var value: T?, problem: String?, at: Date? }
    private(set) var stops: [String: Told<[BlockedGroup]>] = [:], events: [String: Told<[EventItem]>] = [:], hits: Told<[SearchHit]>?, isPartialSearch = false
    func loadStops(on mac: String?, _ days: RunDays) async { let r = await told(stops[Self.key(mac, days)], "blocked", ["action": "list", "since": .string("\(days.rawValue)d")], on: mac); if !Task.isCancelled { stops[Self.key(mac, days)] = r } }
    func stops(on mac: String?, _ days: RunDays) -> Told<[BlockedGroup]>? { stops[Self.key(mac, days)] }
    func loadEvents(_ days: RunDays) async { let r = await told(events["\(days.rawValue)"], "show", ["topic": "history", "since": .string("\(days.rawValue)d")], on: nil); if !Task.isCancelled { events["\(days.rawValue)"] = r } }
    func events(_ days: RunDays) -> Told<[EventItem]>? { events["\(days.rawValue)"] }
    func keep(stops g: [BlockedGroup], on mac: String?, _ days: RunDays) { stops[Self.key(mac, days)] = .init(value: g, at: Date()) }
    func keep(events e: [EventItem], _ days: RunDays) { events["\(days.rawValue)"] = .init(value: e, at: Date()) }
    static let mostHits = 40
    /// Looks through chat messages on one Mac. An answer that is not whole never means there are none.
    func search(_ q: String, on mac: String?) async {
        var a: [String: JSONValue] = ["q": .string(q), "limit": .number(Double(Self.mostHits))]; if let mac { a["on"] = .string(mac) }
        do { let r = try await ask([SearchHit].self, "find", a); guard let values = r.data else { throw Failure(.failed, DashWords.noReadingsSent) }; isPartialSearch = r.answer.outcome == .partial; hits = .init(value: values, at: Date()) }
        catch { if !Task.isCancelled { hits = .init(problem: AppModel.words(error)) } }
    }
    func clearHits() { hits = nil; saved = nil; isPartialSearch = false }

    // MARK: Copies of chats

    /// What this Mac's copies are doing, and the saved chats somebody looked for. Saved ones are found when the original has gone.
    private(set) var copies: Told<HistoryReport>?, saved: Told<HistoryFound>?
    func loadCopies() async {
        var r = await told(copies, "history", [:], on: nil)
        guard !Task.isCancelled else { return }
        if let i = r.value?.problems.firstIndex(where: { $0.id == "counts" }) {
            let words = say("Helper.hist.counts")
            if words != "Helper.hist.counts" { r.value?.problems[i].text = words }
        }
        copies = r
    }
    func searchSaved(_ q: String) async { let r: Told<HistoryFound> = await told(nil, "find", ["saved": true, "q": .string(q), "limit": .number(Double(Self.mostHits))], on: nil); if !Task.isCancelled { saved = r } }
    func keep(copies r: HistoryReport?) { copies = r.map { .init(value: $0, at: Date()) } }
    func keep(saved f: HistoryFound) { saved = .init(value: f, at: Date()) }
    func keep(hits h: [SearchHit], isPartial: Bool = false) { hits = .init(value: h, at: Date()); isPartialSearch = isPartial }
    /// What was there stays beside the reason a newer answer did not come.
    private func told<T: Decodable & Sendable>(_ old: Told<T>?, _ verb: String, _ args: [String: JSONValue], on mac: String?) async -> Told<T> {
        var a = args; if let mac { a["on"] = .string(mac) }
        do { guard let v = try await ask(T.self, verb, a).data else { throw Failure(.failed, DashWords.noReadingsSent) }; return .init(value: v, at: Date()) }
        catch { return .init(value: old?.value, problem: Task.isCancelled ? old?.problem : AppModel.words(error), at: old?.at) }
    }

    // MARK: GitHub

    struct GitHubTold: Decodable, Sendable { var macs: [GitHubMac] }
    private(set) var github: Told<GitHubTold>?
    /// What was known comes at once. Then every Mac looks for itself, which takes a while and is not done again for 5 minutes.
    func loadGitHub(again: Bool = false, changed: @MainActor () -> Void) async {
        if github == nil { let r = await told(github, "github", ["known": true], on: nil); guard !Task.isCancelled else { return }; github = r; github?.at = nil; changed() }
        guard again || github?.at.map({ Date().timeIntervalSince($0) > 300 }) ?? true else { return }
        var n = await told(github, "github", [:], on: nil); guard !Task.isCancelled else { return }
        if n.problem != nil { n.at = Date() }; github = n       // an older helper does not know the question. It is asked again as seldom
    }
    func keep(github m: [GitHubMac]) { github = .init(value: .init(macs: m), at: Date()) }

    // MARK: Room for a job

    struct Fit: Equatable { var gigabytes: Double, answers: [String: String], reasons: [String: [String]]; var problem: String? = nil }
    private(set) var fit: Fit?
    /// The same question `MacAgentHelper fit` answers. It starts nothing.
    func loadFit(_ gigabytes: Double) async {
        do {
            let r = try await ask("fit", ["disk_gb": .number(gigabytes)]), f = r.facts.filter { $0.values["answer"] != nil }
            fit = Fit(gigabytes: gigabytes, answers: Dictionary(f.map { ($0.id, $0.values["answer"]?.string ?? "unknown") }) { a, _ in a }, reasons: Dictionary(f.map { ($0.id, Self.strings($0.values["reasons"])) }) { a, _ in a })
        } catch { guard !Task.isCancelled else { return }; fit = Fit(gigabytes: gigabytes, answers: [:], reasons: [:], problem: AppModel.words(error)) }
    }
    func keep(fit f: Fit?) { fit = f }
    private static func strings(_ v: JSONValue?) -> [String] { if case .array(let a) = v { a.compactMap(\.string) } else { [] } }

    // MARK: New models

    private(set) var review: SetupReview?, reviewProblem: String?, isScanning = false
    private var scan = 0
    func stopReview() { scan += 1; isScanning = false }
    /// Reads every instruction file, which takes seconds, so it runs when the page is first seen, once an hour after that, or when asked.
    func loadReview(again: Bool = false, changed: @MainActor () -> Void) async {
        guard !Task.isCancelled, !isScanning, again || review?.scan == nil || Date().timeIntervalSince(review?.readAt ?? .distantPast) > 3600 else { return }
        scan += 1; let turn = scan
        isScanning = true; changed()
        defer { if scan == turn { isScanning = false; if !Task.isCancelled { changed() } } }
        var r = review ?? SetupReview()
        do {
            let a = try await ask("switch", ["timeout_s": 60], timeout: 65); guard let d = a.data else { throw Failure(.failed, say("DashReads.theHelperSentNo2")) }
            let s = try await decode(SetupReview.Switch.self, d)
            guard scan == turn else { return }; r.logs = s.changes; r.notes = s.notes; r.tools = s.tools; r.missing = a.outcome == .partial; review = r; changed()
            let b = try await ask("setup-scan", ["full": true, "timeout_s": 60], timeout: 65); guard let d = b.data else { throw Failure(.failed, say("DashReads.theHelperSentNo3")) }
            r.scan = try await decode(SetupReview.Scan.self, d); guard scan == turn else { return }; r.readAt = Date(); review = r; reviewProblem = nil
        } catch { if !Task.isCancelled, scan == turn { reviewProblem = AppModel.words(error) } }
    }
    func keep(_ r: SetupReview) { review = r }
}
