import Foundation
import HelperCore
import HelperFacts

/// The last result of each distinct question. An answer belongs to a query, never to a graph position.
struct GraphReading: Sendable {
    var query: UsageQuery, report: UsageReport?, at: Date
    var others: [UsageQuery: GraphReading] = [:]
    var failed = false
    // Only on the selected copy. The main report still owns the headline figure.
    var seriesEnd: [String: Date] = [:]
    var prices: [String: [UsageCost]] = [:]
    var incompleteSeries = false
    func needsRefresh(after age: TimeInterval, now: Date) -> Bool {
        if failed { return now.timeIntervalSince(at) >= 60 }
        guard let report, Calendar.current.isDate(report.to, inSameDayAs: now) else { return true }
        return now.timeIntervalSince(at) >= age
    }

    func result(_ q: UsageQuery) -> Self? { query == q ? self : others[q] }

    private func providerPrices(_ row: UsageRow, in report: UsageReport) -> [UsageCost]? {
        ReportRules.providerPrices(row, in: report, query: query)
    }

    func missing(_ c: PanelChart) -> [(String, UsageQuery)] {
        ReportRules.missing(c, query: query, report: report)
    }

    func selected(_ c: PanelChart, now: Date = .now) -> Self? {
        guard let q = c.query(zone: TimeZone.current.identifier), var read = result(q) else { return nil }
        let selection = ReportSelection(report: read.report, failed: read.failed, seriesEnd: read.seriesEnd,
                                        prices: read.prices, incompleteSeries: read.incompleteSeries)
        guard let picked = ReportRules.selected(c, query: read.query, reading: selection, now: now, result: { q in
            result(q).map { ($0.report, $0.failed) }
        }) else { return nil }
        read.report = picked.report
        read.failed = picked.failed
        read.seriesEnd = picked.seriesEnd
        read.prices = picked.prices
        read.incompleteSeries = picked.incompleteSeries
        return read
    }
}

extension UsageQuery {
    var graphArgs: [String: JSONValue] {
        var a: [String: JSONValue] = ["range": .string(range.rawValue), "compare": .bool(compare)]
        if lines == true { a["lines"] = true }
        if let providers { a["providers"] = .array(providers.map { .string($0.rawValue) }) }
        for (key, value) in [("by", by?.rawValue), ("mac", mac), ("zone", zone), ("account", account), ("provider", provider?.rawValue), ("model", model), ("project", project)] {
            if let value { a[key] = .string(value) }
        }
        return a
    }
}
/// Settings can be visible behind the open panel. Join its in-flight read and publish it once.
@MainActor enum PanelRequests {
    struct Key: Hashable, Sendable { let model: ObjectIdentifier, query: UsageQuery }
    private struct Flight {
        let task: Task<UsageReport?, Never>
        var readers: Set<UUID> = []
    }
    private static var pending: [Key: Flight] = [:]

    static func readers(_ key: Key) -> Int { pending[key]?.readers.count ?? 0 }

    private static func release(_ key: Key, _ reader: UUID) {
        guard pending[key]?.readers.remove(reader) != nil, readers(key) == 0 else { return }
        pending.removeValue(forKey: key)?.task.cancel()
    }

    static func read(_ key: Key, operation: @escaping @MainActor @Sendable () async -> UsageReport?) async -> UsageReport? {
        guard !Task.isCancelled else { return nil }
        let reader = UUID()
        let task = pending[key]?.task ?? Task { await operation() }
        if pending[key] == nil { pending[key] = Flight(task: task) }
        pending[key]?.readers.insert(reader)
        return await withTaskCancellationHandler {
            defer { release(key, reader) }
            return await task.value
        } onCancel: {
            Task { @MainActor in release(key, reader) }
        }
    }
}

extension AppModel {
    var graphProvidesToday: Bool {
        panel.charts.contains { $0.kind.isTotal && $0.drawing != .year && $0.period == .today && $0.macs == .all }
    }
    var graphQueries: [UsageQuery] {
        var all: [UsageQuery] = []
        for c in panel.charts {
            guard let q = c.query(zone: TimeZone.current.identifier) else { continue }
            if !all.contains(q) { all.append(q) }
            for (_, more) in graph?.result(q)?.missing(c) ?? [] where !all.contains(more) { all.append(more) }
        }
        return all
    }

    /// Kept by the question as the panel asks it. The helper is asked it without the providers that are hidden.
    private func panelReport(_ q: UsageQuery) async -> UsageReport? {
        let wire = shown.usage(q)
        return await PanelRequests.read(.init(model: ObjectIdentifier(self), query: wire)) { [self] in
            guard !Task.isCancelled, let report = try? await typedAnswer(UsageReport.self, "usage", wire.graphArgs, timeout: 12).data, !Task.isCancelled else { return nil }
            return report
        }
    }

    func loadPanelToday() async -> Bool {
        let asked = shown
        guard !isPreview, let report = await panelReport(UsageQuery(.today, compare: false, zone: TimeZone.current.identifier)),
              !Task.isCancelled, asked == shown, PanelFacts.isToday(report, .now) else { return false }
        if (today?.to ?? .distantPast) < report.to { today = report; onRefresh?() }
        return true
    }

    func loadGraph(_ q: UsageQuery) async {
        guard !isPreview, !Task.isCancelled, graphQueries.contains(q) else { return }
        if q.by == .project { await tones.read(self) }
        let started = Date(), asked = shown, report = await panelReport(q)
        guard !Task.isCancelled, asked == shown, graphQueries.contains(q), (graph?.result(q)?.at ?? .distantPast) < started else { return }
        var cache = graph?.others ?? [:]
        if var last = graph { last.others = [:]; cache[last.query] = last }
        let old = cache.removeValue(forKey: q)
        if cache.count >= 15 {
            let keep = Set(graphQueries)
            if let key = cache.filter({ !keep.contains($0.key) }).min(by: { $0.value.at < $1.value.at })?.key { cache[key] = nil }
        }
        let now = Date()
        // A read begun yesterday can finish today. Retry once, then back off if even a new request gives yesterday.
        let stale = report.map { !Calendar.current.isDate($0.to, inSameDayAs: now) } ?? false
        let failed = report == nil || (stale && Calendar.current.isDate(started, inSameDayAs: now))
        graph = GraphReading(query: q, report: failed ? old?.report : report, at: now, others: cache, failed: failed)
        if q.range == .today, q.mac == nil, q.lines == true, let report, !stale, (today?.to ?? .distantPast) < report.to { today = report }
        onRefresh?()
    }
}
