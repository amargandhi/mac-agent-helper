import Foundation
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore
import HelperFacts

struct ReportParityTests {
    @Test func panelWorkAndFaults() {
        var samples = ReportSamples()
        for i in 0..<180 {
            let macs = (0..<(i % 6)).map { samples.mac("m\($0)") }
            let fleet = FleetSnapshot(me: "m0", macs: macs, accounts: [], needs: [], events: [])
            for down in [false, true] {
                let old = FrozenPanel(down: down), current = PanelFacts(fleet, down: down, now: reportTime)
                #expect(current.workingRuns(macs) == old.workingRuns(macs))
                #expect(current.work(macs) == old.work(macs))
            }
            for m in macs {
                for run in m.agents { #expect(PanelFacts.state(run) == FrozenPanel.state(run)) }
                #expect(PanelRules.lowDisk(m) == FrozenPanel.lowDisk(m))
                #expect(PanelRules.fullDisk(m) == FrozenPanel.fullDisk(m))
                #expect(PanelRules.badStores(m).map(\.id) == FrozenPanel.badStores(m).map(\.id))
                #expect(PanelFacts.badBackup(m) == FrozenPanel.badBackup(m))
                if let b = m.backup { #expect(PanelFacts.notCopied(b) == FrozenPanel.notCopied(b)) }
            }
        }
    }

    @Test func accountRoundingAndCombinedRanges() {
        var samples = ReportSamples()
        for i in 0..<150 {
            var parts: [LimitShare.Part] = []
            for j in 0..<(i % 15) {
                let point = Double(samples.number(8)) + samples.pick([0, 0.5, 0.4999999, 0.999999999, 0.125])
                parts.append(.init(name: "part\(j)", points: .init(middle: point, low: point * 0.7, high: point * 1.2)))
            }
            let points = parts.map(\.points.middle)
            let subtotal: Double? = samples.pick([nil, 0, points.reduce(0, +).rounded(), 200])
            #expect(AccountsPicture.wholeShares(points, subtotal: subtotal) == FrozenAccounts.wholeShares(points, subtotal: subtotal))
            let expected = FrozenAccounts.detailRows(parts)
            #expect(AccountsPicture.detailRows(parts) == expected)
            var renamed = expected
            if parts.count > 5 { renamed[4].name = "remaining" }
            #expect(ReportRules.detailRows(parts, restName: "remaining") == renamed)
        }
    }

    @Test func graphQuestionsAndSelections() throws {
        var samples = ReportSamples()
        for i in 0..<240 {
            let split = samples.pick(PanelChart.Split.allCases)
            var chart = PanelChart(samples.pick([.tokens, .cost]), samples.pick(PanelChart.Period.allCases),
                                   by: split, macs: samples.pick([.all, .this]), style: samples.pick([.running, .bars, .lines]))
            let q = try #require(chart.query(zone: TimeZone.current.identifier))
            var r = samples.report(q, sample: i)
            // A cached answer keeps the question it was filed under.
            if i % 4 == 1 { r.query.by = q.by == .provider ? .account : .provider }
            #expect(r.countedThroughEnd(reportTime) == r.frozenCountedThroughEnd(reportTime))
            let ids = r.rows.map { split.selectionID($0.id) }
            chart.only = samples.pick([nil, [], ids, Array(ids.prefix(1)), ids + ["unknown"]])
            let report = i % 17 == 0 ? nil : r
            var old = FrozenGraph(query: q, report: report, at: reportTime)
            var current = GraphReading(query: q, report: report, at: reportTime)
            for row in r.rows {
                let prices = ReportRules.providerPrices(row, in: r, query: q)
                #expect(prices == old.providerPrices(row, in: r))
            }
            let extra = old.missing(chart), actual = current.missing(chart)
            #expect(actual.map(\.0) == extra.map(\.0))
            #expect(actual.map(\.1) == extra.map(\.1))
            for (_, query) in extra {
                let option = samples.number(6)
                if option == 0 { continue }
                var more = r
                more.query = query
                if option == 1, !more.bars.isEmpty { more.bars[0].from = reportTime }
                if option == 2 { more.to = reportTime.addingTimeInterval(-1800) }
                let answer = option == 3 ? nil : more
                old.others[query] = FrozenGraph(query: query, report: answer, at: reportTime, failed: option == 4)
                current.others[query] = GraphReading(query: query, report: answer, at: reportTime, failed: option == 4)
            }
            let expected = old.selected(chart, now: reportTime), picked = current.selected(chart, now: reportTime)
            #expect((picked == nil) == (expected == nil))
            #expect(picked?.report?.rows == expected?.report?.rows)
            #expect(picked?.report?.lines == expected?.report?.lines)
            #expect(picked?.report?.total == expected?.report?.total)
            #expect(picked?.report?.bars == expected?.report?.bars)
            #expect(picked?.failed == expected?.failed)
            #expect(picked?.prices == expected?.prices)
            #expect(picked?.seriesEnd == expected?.seriesEnd)
            #expect(picked?.incompleteSeries == expected?.incompleteSeries)
        }
    }

    @Test @MainActor func usageRowsLinesAndBars() {
        var samples = ReportSamples()
        for i in 0..<60 {
            let group = samples.pick([UsageGroup.project, .chat, .provider, .account])
            let r = samples.report(UsageQuery(.today, by: group, zone: "UTC"), sample: i)
            let picture = UsagePicture(r, rows: i % 13 == 0 ? nil : r.rows, left: r.rowsLeftOut, group: group,
                                       isOld: i % 2 == 0, problem: nil, isDown: false, me: nil, now: reportTime)
            let old = FrozenUsage(picture)
            #expect(picture.providers == FrozenUsage.sources(r))
            #expect(picture.segments == old.segments)
            let t = r.total.tokens
            for n in [t.newInput, t.cacheRead, t.cacheWrite, t.output, t.thinking] {
                let expected = t.total > 0 ? Double(n) / Double(t.total) : nil
                #expect(ReportRules.tokenShare(n, of: t.total) == expected)
            }
            for row in r.rows {
                for m in UsagePicture.Measure.allCases {
                    #expect(m.of(row.figures) == FrozenUsage.of(m, row.figures))
                }
            }
            let saving = FrozenUsage.Saving(r, incomplete: picture.isPartial)
            #expect(picture.savings?.amount == saving?.amount)
            #expect(picture.savings?.partial == saving?.partial)
            for (bar, original) in zip(picture.bars, r.bars) {
                let parts = FrozenUsage.parts(original)
                #expect(bar.parts == parts)
                for m in UsagePicture.Measure.allCases {
                    let sum = parts.reduce(0.0) { $0 + FrozenUsage.partValue($1, m) }
                    #expect(bar.value(m) == sum)
                }
            }
            let x = samples.pick([0, 0.5, 1, 0.4999999999, 0.7])
            let cost = ReportRules.cost(ends: picture.ends, count: picture.bars.count, at: x) { picture.bars[$0].cost }
            #expect(cost == old.cost(at: x))
            for m in UsagePicture.Measure.allCases {
                #expect(picture.values[m] == FrozenUsage.of(m, r.total))
                #expect(picture.rows(by: m) == old.rows(by: m))
                #expect(picture.rows(by: m, at: x) == old.rows(by: m, at: x))
                #expect(picture.value(m, at: x) == old.value(m, at: x))
                let lines = picture.breakdown(m), original = old.breakdown(m)
                #expect(lines.map(\.id) == original.map(\.id))
                for (line, before) in zip(lines, original) {
                    #expect(line.new == before.new)
                    #expect(line.cached == before.cached)
                    #expect(line.usd == before.usd)
                    #expect(line.used(m) == before.used(m))
                    #expect(line.total(m) == before.total(m))
                }
            }
        }
    }
}

private let reportTime = Date(timeIntervalSince1970: 1_798_300_000)

private struct ReportSamples {
    private var seed: UInt64 = 0xF17E_6A95

    mutating func number(_ limit: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(seed >> 32) % limit
    }

    mutating func pick<T>(_ choices: [T]) -> T { choices[number(choices.count)] }

    mutating func mac(_ id: String) -> MacSnapshot {
        let state = pick(Freshness.allCases)
        let taken = state == .live ? reportTime : reportTime.addingTimeInterval(-86_400)
        var m = MacSnapshot(id: id, title: id, takenAt: taken, state: state)
        for i in 0..<number(6) {
            var run = AgentRun(id: "\(id)-\(i)", pid: Int32(i), tool: "codex", host: "sample",
                               project: nil, startedAt: taken, cpuPercent: 0, busy: number(2) == 0)
            if number(4) > 0 {
                run.load = AgentLoad(waiting: pick([nil, true, false]), quietSeconds: pick([nil, 0, 600]))
            }
            m.agents.append(run)
        }
        for i in 0..<number(4) {
            let free: Int64 = pick([0, 4_999_999_999, 5_000_000_000, 5_000_000_001, 9_000_000_000])
            var disk = DriveInfo(id: "\(i)", name: "sample", kind: pick([.internal, .internal, .external]),
                                 mountPath: pick(["/", "/", nil]), totalBytes: 10_000_000_000, freeBytes: free,
                                 keepFreeBytes: pick([0, 5_000_000_000, 8_000_000_000]))
            disk.spaceKnown = pick([nil, false, true])
            m.drives.append(disk)
        }
        var stores: [StoreStatus] = []
        for i in 0..<number(4) {
            let spec = StoreSpec(id: "\(i)", tool: .codex, title: "", path: "/sample")
            stores.append(.init(spec: spec, phase: pick([.original, .away, .needsAttention]), rootID: nil,
                                resolvedPath: "", bytes: 0, files: 0, keptOriginal: nil, progress: nil,
                                health: pick([.warning, .problem, .unknown, .ok]), message: ""))
        }
        if number(3) > 0 { m.storage = .init(roots: [], stores: stores) }
        if number(5) > 0 {
            var sources: [BackupSource] = []
            for i in 0..<number(5) {
                sources.append(.init(id: "\(i)", title: "", found: number(12), saved: number(12), skipped: 0,
                                     oldestUnprotected: nil, verifiedTo: nil, error: pick([nil, nil, "fault"])))
            }
            m.backup = .init(running: number(3) == 0, destination: pick([nil, "sample"]),
                             lastFinished: pick([nil, taken]), sources: sources,
                             health: pick([.ok, .warning, .problem, .unknown]), message: "")
        }
        return m
    }

    mutating func figures() -> UsageFigures {
        let t = UsageTokens(newInput: number(200), cacheRead: number(300), cacheWrite5m: number(40),
                            cacheWrite1h: number(20), output: number(80), thinking: number(5))
        let priced = pick([0, t.total, t.total, t.total / 2])
        let cost = UsageCost(usd: Double(priced) / 713, priced: priced, unpriced: t.total - priced,
                             fast: number(5) == 0 ? priced : 0, savedByCache: pick([nil, 0.25, -0.125]))
        var f = UsageFigures(tokens: t, cost: cost, requests: number(30))
        f.seconds = pick([nil, 0, 30.5])
        return f
    }

    mutating func report(_ query: UsageQuery, sample: Int) -> UsageReport {
        let n = sample % 9, start = reportTime.addingTimeInterval(-Double(n) * 3600)
        let providers = Provider.allCases
        let count = query.by == .provider ? sample % 5 : (sample / 2) % 10
        var rows: [UsageRow] = [], lines: [UsageLine] = [], bars: [UsageBar] = []
        for i in 0..<count {
            let provider = providers[i % providers.count]
            let id = query.by == .provider && i < providers.count ? provider.rawValue : i == 0 ? "others" : "r\(i)"
            let key = i == count - 1 && sample % 7 == 0 ? "" : id
            rows.append(.init(id: key, title: id, provider: provider, figures: .init(), share: 0))
            lines.append(.init(id: key, bars: n))
        }
        var total = UsageFigures()
        for i in 0..<n {
            let from = start.addingTimeInterval(Double(i) * 3600)
            var bar = UsageBar(from: from, to: from.addingTimeInterval(3600), counted: number(5) != 0)
            if bar.counted || number(2) == 0 {
                for j in rows.indices {
                    let f = figures()
                    rows[j].figures += f
                    lines[j].add(f, at: i)
                    bar.figures += f
                    if sample % 4 != 0 || number(2) == 0 {
                        bar.parts.append(.init(provider: providers[j % providers.count], figures: f))
                    }
                }
                if sample % 3 == 0 { bar.figures += figures() }
            }
            total += bar.figures
            bars.append(bar)
        }
        total.chats = count
        for i in rows.indices { rows[i].figures.chats = i + 1 }
        let lag: Double? = pick([nil, 0, 1199, 1200, 86_400])
        var mac = UsageCoverage.Mac(id: "m", title: "M", complete: true, to: lag.map { reportTime.addingTimeInterval(-$0) },
                                    state: pick(Freshness.allCases), filesLeft: number(2))
        if sample % 3 == 1 { mac.to = reportTime; mac.state = .live }
        if sample % 13 == 0 { mac.failed = 1 }
        let coverage = UsageCoverage(sample % 11 == 0 ? [] : [mac])
        var r = UsageReport(query: query, from: start, to: reportTime, zone: "UTC", hourly: true, total: total,
                            bars: bars, rows: rows, rowsLeftOut: number(4) == 0 ? 2 : 0, coverage: coverage)
        if sample % 8 == 0 { r.adding = 1 }
        if sample % 6 != 0 {
            r.lines = Array(lines.prefix(sample % 3 == 0 ? 1 : UsageLine.most))
            if sample % 10 == 1, r.lines?.isEmpty == false { r.lines?[0].cached.append(1) }
        }
        return r
    }
}

// Frozen AppUI calculations. Keep them independent of the shared rules.
private struct FrozenPanel {
    let down: Bool
    static let veryLowDisk: Int64 = 5_000_000_000
    func live(_ m: MacSnapshot) -> Bool { !down && m.state == .live }
    static func state(_ r: AgentRun) -> PanelPicture.Agent.State? { r.load?.waiting == true ? .waiting : !r.busy ? nil : r.load?.quietSeconds != nil ? .quiet : .working }
    /// Runs at work: not stopped at a question, and not quiet for ten minutes.
    func workingRuns(_ macs: [MacSnapshot]) -> [AgentRun] { macs.filter(live).flatMap { $0.agents.filter { Self.state($0) == .working } } }
    /// Silence is unknown, never idle. No Macs on one side is no work there.
    func work(_ macs: [MacSnapshot]) -> MenuBarState.Work { !workingRuns(macs).isEmpty ? .work : macs.allSatisfy(live) ? .idle : .unknown }
    static func badStores(_ m: MacSnapshot) -> [StoreStatus] { m.storage?.stores.filter { $0.phase == .needsAttention || $0.health == .problem } ?? [] }
    /// A backup that was chosen and has a fault, whether or not one has ever finished. With no place chosen there is nothing to fail.
    static func badBackup(_ m: MacSnapshot) -> Bool { m.backup.map { !$0.running && ($0.destination != nil || $0.lastFinished != nil) && ($0.health == .problem || $0.sources.contains { $0.error != nil }) } ?? false }
    static func notCopied(_ b: BackupStatus) -> Int { b.sources.reduce(0) { $0 + max(0, $1.found - $1.saved) } }
    /// The disk macOS runs from, once it is under the minimum the owner set. Another disk inside the Mac may fill up without stopping anything.
    static func lowDisk(_ m: MacSnapshot) -> DriveInfo? { m.drives.startupDisk.flatMap { ($0.knownSpare ?? 0) < 0 ? $0 : nil } }

    /// So little space that work may stop or be lost. Being under the owner's own minimum is only a full Mac, and that is a normal day.
    static func fullDisk(_ m: MacSnapshot) -> DriveInfo? { m.drives.startupDisk.flatMap { d in d.knownFree.flatMap { $0 < veryLowDisk ? d : nil } } }
}

private extension UsageReport {
    func frozenCountedThroughEnd(_ now: Date) -> Bool {
        (adding ?? 0) == 0 && coverage.covers(from, to, now: now) && coverage.macs.allSatisfy { $0.state == .live }
    }
}

private struct FrozenGraph {
    var query: UsageQuery, report: UsageReport?, at: Date
    var others: [UsageQuery: FrozenGraph] = [:]
    var failed = false
    // Only on the selected copy. The main report still owns the headline figure.
    var seriesEnd: [String: Date] = [:]
    var prices: [String: [UsageCost]] = [:]
    var incompleteSeries = false
    func result(_ q: UsageQuery) -> Self? { query == q ? self : others[q] }

    /// Provider parts carry price coverage even when the compact lines do not.
    func providerPrices(_ row: UsageRow, in report: UsageReport) -> [UsageCost]? {
        guard query.by == .provider, let provider = Provider(rawValue: row.id) else { return nil }
        let costs = report.bars.map { $0.parts.first { $0.provider == provider }?.figures.cost ?? UsageCost() }
        let total = costs.reduce(into: UsageCost()) { $0 += $1 }, expected = row.figures.cost
        guard total.priced == expected.priced, total.unpriced == expected.unpriced, total.fast == expected.fast else { return nil }
        return costs
    }

    /// Usage returns points for the largest six. Only ask for a further row when it was explicitly picked.
    func missing(_ c: PanelChart) -> [(String, UsageQuery)] {
        guard let report, let ids = c.only, let by = query.by else { return [] }
        let lines = Set((report.lines ?? []).map(\.id))
        return report.rows.compactMap { row in
            guard !row.id.isEmpty, ids.contains(c.by.selectionID(row.id)) else { return nil }
            let cost = row.figures.cost
            if c.kind == .cost && cost.isFloor && c.drawing == .running { return nil }
            if lines.contains(row.id) {
                guard c.kind == .cost, cost.isFloor, cost.priced > 0, providerPrices(row, in: report) == nil else { return nil }
            }
            var q = UsageQuery(query.range, mac: query.mac, compare: false, zone: query.zone)
            switch by {
            case .project: q.project = row.id
            case .model: q.model = row.id
            case .mac: q.mac = row.id
            case .account: q.account = row.id
            case .provider: guard let p = Provider(rawValue: row.id) else { return nil }; q.provider = p
            default: return nil
            }
            return (row.id, q)
        }
    }
    /// All views of the same unit use the same figures. Never include the rest of a report in a selection.
    func selected(_ c: PanelChart, now: Date) -> Self? {
        guard let q = c.query(zone: TimeZone.current.identifier), var read = result(q) else { return nil }
        guard let ids = c.only, var r = read.report else { return read }
        let extra = read.missing(c)
        r.rows = r.rows.filter { !$0.id.isEmpty && ids.contains(c.by.selectionID($0.id)) }
        let keys = Set(r.rows.map(\.id))
        if keys.count < ids.count && (r.rowsLeftOut > 0 || !r.frozenCountedThroughEnd(now)) { read.report = nil; return read }
        r.total = .init()
        for row in r.rows { r.total += row.figures }
        var lines = (r.lines ?? []).filter { keys.contains($0.id) }
        for (id, query) in extra {
            guard let more = result(query) else { return nil }
            guard let report = more.report, report.bars.map(\.from) == r.bars.map(\.from) else {
                read.incompleteSeries = true; continue
            }
            var l = UsageLine(id: id, bars: r.bars.count)
            for i in report.bars.indices { l.add(report.bars[i].figures, at: i) }
            lines.removeAll { $0.id == id }; lines.append(l)
            read.seriesEnd[id] = report.to
            read.prices[id] = report.bars.map(\.figures.cost)
            read.failed = read.failed || more.failed
            if !report.frozenCountedThroughEnd(now) { read.incompleteSeries = true }
        }
        for i in r.bars.indices { r.bars[i].figures = .init() }
        for line in lines {
            guard let row = r.rows.first(where: { $0.id == line.id }),
                  [line.new.count, line.cached.count, line.usd.count].allSatisfy({ $0 == r.bars.count }) else {
                read.incompleteSeries = true; continue
            }
            if c.kind == .cost, row.figures.cost.isFloor, read.prices[line.id] == nil {
                read.prices[line.id] = read.providerPrices(row, in: r)
            }
            let exact = read.prices[line.id]
            for i in r.bars.indices {
                let n = line.new[i], cache = line.cached[i], count = n + cache
                let cost = exact?[i] ?? (row.figures.cost.isFloor ? UsageCost(unpriced: count) : UsageCost(usd: line.usd[i], priced: count))
                r.bars[i].figures += UsageFigures(tokens: .init(newInput: n, cacheRead: cache), cost: cost)
            }
        }
        r.lines = lines; read.report = r; return read
    }
}

private enum FrozenAccounts {
    /// Round the sum down like the meter, then give the spare points to the
    /// largest fractions. Only the displayed shares take part, so an unknown
    /// gap never goes to a Mac. Each list uses the Macs' displayed subtotal.
    static func wholeShares(_ points: [Double], subtotal: Double? = nil) -> [Double] {
        let total = subtotal ?? ((points.reduce(0, +) * 1e6).rounded() / 1e6).rounded(.down)
        var whole = points.map { $0.rounded(.down) }
        let extra = total - whole.reduce(0, +)
        guard extra > 0, extra <= Double(points.count) else { return whole }
        let fractions = zip(points, whole).map { (($0 - $1) * 1e6).rounded() }
        let order = points.indices.sorted { (fractions[$0], -$0) > (fractions[$1], -$1) }
        for i in order.prefix(Int(extra)) { whole[i] += 1 }
        return whole
    }

    /// Already ordered by share. The ranges have the same underlying scale,
    /// so the low and high ends of the combined row add independently.
    static func detailRows(_ parts: [LimitShare.Part]) -> [LimitShare.Part] {
        guard parts.count > 5 else { return parts }
        var rest = parts[4]
        rest.name = say("Usage.others")
        for part in parts.dropFirst(5) {
            rest.points.middle += part.points.middle
            rest.points.low += part.points.low
            rest.points.high += part.points.high
        }
        return Array(parts.prefix(4)) + [rest]
    }
}

private struct FrozenUsage {
    typealias Kind = UsagePicture.Kind
    typealias Row = UsagePicture.Row
    typealias Measure = UsagePicture.Measure
    typealias Source = UsagePicture.Source
    typealias Bar = UsagePicture.Bar

    let counts: UsageTokens, kinds: [Kind]
    let rows: [Row]?, left: Int, values: [Measure: Double]
    let whole: Line?, parts: [Line], ends: [Double], bars: [Bar]

    init(_ picture: UsagePicture) {
        func copy(_ l: UsagePicture.Line) -> Line {
            Line(id: l.id, title: l.title, ink: l.ink, new: l.new, cached: l.cached, usd: l.usd)
        }
        counts = picture.counts
        kinds = picture.kinds
        rows = picture.rows
        left = picture.left
        values = picture.values
        whole = picture.whole.map(copy)
        parts = picture.parts.map(copy)
        ends = picture.ends
        bars = picture.bars
    }

    /// Thinking is part of output. Only split it out when the report supplies a usable count.
    var segments: [Kind] {
        let t = counts
        guard t.thinking > 0, t.thinking <= t.output else { return kinds.filter { !$0.isPart } }
        let rest = t.output - t.thinking
        var out = kinds.filter { $0.id != DashWords.output }
        out.append(.init(id: say("Usage.otherOutput"), tokens: Figures.tokens(rest), share: Double(rest) / Double(t.total)))
        return out
    }

    static func of(_ m: Measure, _ f: UsageFigures) -> Double {
        switch m { case .tokens: Double(f.tokens.total); case .new: Double(f.tokens.total - f.tokens.cacheRead); case .cached: Double(f.tokens.cacheRead); case .cost: f.cost.usd ?? 0 }
    }

    struct Line: Equatable, Identifiable { var id: String, title: String, ink: Color, new: [Double], cached: [Double], usd: [Double]
        func used(_ m: Measure) -> [Double] { switch m { case .tokens: zip(new, cached).map(+); case .new: new; case .cached: cached; case .cost: usd } }
        func total(_ m: Measure) -> Double { m == .tokens ? new.reduce(0, +) + cached.reduce(0, +) : used(m).reduce(0, +) } }

    /// What has a line of its own: the largest few of the chosen figure. The rest is one grey, in the chart and in the table.
    func drawn(_ m: Measure) -> [Line] {
        guard let whole else { return [] }
        let threshold = whole.total(m) * 0.004
        return Array(parts.filter { $0.total(m) > threshold }.sorted { $0.total(m) > $1.total(m) }.prefix(4))
    }
    /// The same parts feed the stacked bars, running lines and legend. Only a complete remainder can be named.
    func breakdown(_ m: Measure) -> [Line] {
        guard let whole else { return [] }
        let some = drawn(m)
        guard !some.isEmpty else { return [] }
        var rest = Line(id: "others", title: say("Usage.others"), ink: ProjectInk.others,
                        new: remains(\.new, whole, some), cached: remains(\.cached, whole, some), usd: remains(\.usd, whole, some))
        let amount = rest.total(m)
        guard amount > 0 else { return some }
        let named = Set(some.map(\.id))
        let other = (rows ?? []).filter { !named.contains($0.id) && ($0.values[m] ?? 0) > 0 }
        if left == 0, other.isEmpty, amount < whole.total(m) * 0.004 { return some }
        if left == 0, other.count == 1, let row = other.first, let value = row.values[m],
           abs(amount - value) <= (m == .cost ? max(1, amount) * 1e-9 : 0) {
            rest.id = row.id; rest.title = row.title; rest.ink = row.ink
        } else {
            // A real project can itself be called "others".
            while rows?.contains(where: { $0.id == rest.id }) == true { rest.id += "/" }
        }
        return some + [rest]
    }
    private func remains(_ k: KeyPath<Line, [Double]>, _ whole: Line, _ some: [Line]) -> [Double] { whole[keyPath: k].indices.map { i in max(0, whole[keyPath: k][i] - some.reduce(0) { $0 + ($1[keyPath: k].indices.contains(i) ? $1[keyPath: k][i] : 0) }) } }
    /// The rows as the chosen figure sees them: the largest of it first, each with its share of it.
    func rows(by m: Measure) -> [Row]? {
        guard let rows else { return nil }; let whole = max(values[m] ?? 0, rows.reduce(0) { $0 + ($1.values[m] ?? 0) })
        return rows.map { r in var r = r; r.share = whole > 0 ? (r.values[m] ?? 0) / whole : 0; r.percent = DashWords.share(r.share); return r }
            .enumerated().sorted { ($0.element.values[m] ?? 0, -$0.offset) > ($1.element.values[m] ?? 0, -$1.offset) }.map(\.element)
    }
    /// The same rows as they were at a place in the period, each in the place it has at the end: figures and bars move, names never do. A row without a line of its own was only counted as a whole: its past is not known, so it says nothing.
    func rows(by m: Measure, at x: Double?) -> [Row]? {
        guard let x, let rows = rows(by: m) else { return rows(by: m) }
        let lines = Dictionary(parts.map { ($0.id, $0) }) { a, _ in a }, n = ends.count { $0 <= x + 1e-9 }, all = value(m, at: x)
        return rows.map { r -> Row in
            var r = r; guard let l = lines[r.id] else { r.values = [:]; (r.new, r.cached, r.cost, r.percent, r.share) = ("–", "–", "–", "–", 0); return r }
            for k in Measure.allCases { r.values[k] = l.used(k).prefix(n).reduce(0, +) }
            r.new = Measure.new.text(r.values[.new]!); r.cached = Measure.cached.text(r.values[.cached]!); r.cost = r.costIncomplete ? "–" : Measure.cost.text(r.values[.cost]!)
            r.share = all > 0 ? min(1, r.values[m]! / all) : 0; r.percent = DashWords.share(r.share); return r
        }
    }
    func value(_ m: Measure, at x: Double) -> Double { whole.map { w in zip(ends, w.used(m)).reduce(0) { $1.0 <= x + 1e-9 ? $0 + $1.1 : $0 } } ?? 0 }
    func cost(at x: Double) -> UsageCost { zip(ends, bars).reduce(into: UsageCost()) { if $1.0 <= x + 1e-9 { $0 += $1.1.cost } } }

    static func partValue(_ part: Bar.Part, _ m: Measure) -> Double {
        switch m { case .tokens: part.new + part.cached; case .new: part.new; case .cached: part.cached; case .cost: part.usd }
    }

    static func parts(_ b: UsageBar) -> [Bar.Part] {
        func part(_ p: Provider?, _ f: UsageFigures) -> Bar.Part { .init(provider: p, new: of(.new, f), cached: of(.cached, f), usd: f.cost.usd ?? 0, unpriced: f.cost.usd == nil) }
        var out = Provider.allCases.compactMap { p in b.parts.first { $0.provider == p && $0.figures.tokens.total > 0 }.map { part(p, $0.figures) } }
        let all = part(nil, b.figures)
        let priced = b.parts.reduce(0) { $0 + $1.figures.cost.priced }
        let rest = Bar.Part(provider: nil, new: all.new - out.reduce(0) { $0 + $1.new }, cached: all.cached - out.reduce(0) { $0 + $1.cached },
                            usd: max(0, all.usd - out.reduce(0) { $0 + $1.usd }), unpriced: b.figures.cost.priced == priced)
        if rest.new > 0.5 || rest.cached > 0.5 { out.append(rest) }
        return out
    }

    /// The breakdown may be truncated or cover a completely different dimension. Every bar still has all its providers.
    static func sources(_ report: UsageReport) -> [Source] {
        var sums: [Provider: UsageFigures] = [:], known = UsageFigures()
        for bar in report.bars {
            for part in bar.parts {
                sums[part.provider, default: .init()] += part.figures
                known += part.figures
            }
        }
        let total = report.total
        // A complete chat breakdown is already a distinct count, unless a chat spans providers.
        let completeChats = report.query.by == .chat && report.rowsLeftOut == 0 && total.chats == report.rows.count && known.tokens == total.tokens
            && report.rows.allSatisfy { $0.provider != nil && !$0.id.isEmpty }
        var result = Provider.allCases.compactMap { p -> Source? in
            guard var f = sums[p], f.tokens.total > 0 else { return nil }
            if report.query.provider == p || sums.count == 1 && f.tokens == total.tokens { f.chats = total.chats }
            else if completeChats { f.chats = report.rows.count { $0.provider == p } }
            else if report.query.by == .provider { f.chats = report.rows.first { $0.id == p.rawValue }?.figures.chats }
            return .init(provider: p, figures: f)
        }
        if known.tokens.total < total.tokens.total {
            let t = total.tokens, k = known.tokens
            let tokens = UsageTokens(newInput: t.newInput - k.newInput, cacheRead: t.cacheRead - k.cacheRead,
                                     cacheWrite5m: t.cacheWrite5m - k.cacheWrite5m, cacheWrite1h: t.cacheWrite1h - k.cacheWrite1h,
                                     output: t.output - k.output, thinking: t.thinking - k.thinking)
            let cost = UsageCost(usd: max(0, (total.cost.usd ?? 0) - (known.cost.usd ?? 0)), priced: max(0, total.cost.priced - known.cost.priced),
                                 unpriced: max(0, total.cost.unpriced - known.cost.unpriced), fast: max(0, total.cost.fast - known.cost.fast))
            result.append(.init(provider: nil, figures: .init(tokens: tokens, cost: cost)))
        }
        return result.sorted { $0.figures.tokens.total > $1.figures.tokens.total }
    }

    struct Saving: Equatable {
        let amount: Double, partial: Bool
        init?(_ report: UsageReport, incomplete: Bool) {
            let c = report.total.cost
            if let saved = c.savedByCache { amount = saved; partial = incomplete || c.isFloor; return }
            // Only show a subtotal if a priced part actually used the cache. A missing part could even be negative.
            guard c.unpriced > 0 else { return nil }
            let known = report.bars.flatMap(\.parts).compactMap { p -> Double? in
                let t = p.figures.tokens
                return t.cacheRead + t.cacheWrite > 0 ? p.figures.cost.savedByCache : nil
            }
            guard !known.isEmpty else { return nil }
            amount = known.reduce(0, +); partial = true
        }
    }
}
