import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// Whole days with a set clock: the real engine, and stand-ins that answer with the true figure of that moment. What was used is written into `usage_request` as the counter does it:
/// new lines at once, and every five minutes the word up to when it has looked at everything. The table that comes out says what a rule costs and how late its figures are. All figures are made up.
@Suite struct DayTests {
    /// Processor seconds of one program with its children, measured on Desk on 29 December 2026 (median of 3 to 5).
    static let whoCost = 0.106, limitsCost = 0.254

    private final class Hands: @unchecked Sendable {
        private let lock = NSLock(); private var t = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { t } }
        func pass(_ s: TimeInterval) { lock.withLock { t += s } }
    }
    /// What the provider knows of the account: five hours that begin with the first use, and a week.
    private final class Truth: @unchecked Sendable {
        private let lock = NSLock(); private var used = 0.0, week = 20.0, reset: Date?, total = 0.0, weekEnds: Date
        init(week: Date, began: Date? = nil) { weekEnds = week; reset = began.map { $0 + 18_000 } }
        /// A minute goes by. How much of it could be used.
        func use(_ points: Double, _ now: Date) -> Double { lock.withLock {
            if let r = reset, now >= r { reset = nil; used = 0 }
            guard points > 0, used < 100 else { return 0 }
            if reset == nil { reset = now + 18_000 }
            let got = min(points, 100 - used); used += got; week += got / 8; total += got; return got
        } }
        var all: (used: Double, reset: Date?, total: Double) { lock.withLock { (used, reset, total) } }
        func limits(_ now: Date) -> [LimitWindow] { lock.withLock {
            let over = reset.map { now >= $0 } ?? false
            return [.init(id: "5h", title: "5 hours", usedPercent: over ? 0 : (used * 10).rounded() / 10, resetsAt: over ? nil : reset, durationSeconds: 18_000),
                    .init(id: "week", title: "Week", usedPercent: (week * 10).rounded() / 10, resetsAt: weekEnds, durationSeconds: 604_800)]
        } }
    }
    /// Like ClaudeProbe: only who, with a program of its own, when the limits are not wanted. Its limits check writes the file the mark comes from, and so does Claude Code while it works.
    private final class Stand: UsageProbe, @unchecked Sendable {
        let provider = Provider.claude, slot = "claude:default", who: Identity, truth: Truth, clock: Hands
        private let lock = NSLock(); private var _mark = 0, _refused: Date?, _who: [Date] = [], _limits: [Date] = []
        init(_ who: Identity, _ truth: Truth, _ clock: Hands) { self.who = who; self.truth = truth; self.clock = clock }
        var mark: String? { lock.withLock { "claude \(_mark)" } }
        func works() { lock.withLock { _mark += 1 } }
        func refuse(until: Date) { lock.withLock { _refused = until } }
        var asked: (who: [Date], limits: [Date]) { lock.withLock { (_who, _limits) } }
        func read(_ ask: Ask) async -> ProbeResult {
            let now = clock.now
            if let last = ask.last, !ask.due(last) { lock.withLock { _who.append(now) }; return .init(signIn: .account(who), limits: .notAsked) }
            guard ask.due(who.id) else { lock.withLock { _who.append(now) }; return .init(signIn: .account(who), limits: .notAsked) }
            let no = lock.withLock { _limits.append(now); _mark += 1; return _refused.map { now < $0 } ?? false }
            return .init(signIn: .account(who), limits: no ? .refused("Claude refused the check: asked too often.") : .read(truth.limits(now), source: "claude get_usage"))
        }
    }
    /// One Mac with its helper.
    private struct Mac {
        let id: String, probe: Stand, engine: UsageEngine, context: HelperContext
        init(_ id: String, _ who: Identity, _ truth: Truth, _ clock: Hands, between: Bool) async throws {
            let dir = FileManager.default.temporaryDirectory.appending(path: "day-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: dir.appending(path: "t.sqlite").path)), p = Stand(who, truth, clock)
            self.id = id; probe = p; context = c; engine = UsageEngine(c, probes: { _ in [p] }, clock: { clock.now }, between: between)
            try await c.db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT NOT NULL UNIQUE)"); try await c.db.run("INSERT INTO usage_name VALUES(0,''),(1,'claude'),(2,?),(3,'m')", [.text(who.id)])
            try await c.db.run("""
                CREATE TABLE usage_request(key INTEGER PRIMARY KEY, at REAL NOT NULL, provider INTEGER NOT NULL, model INTEGER NOT NULL, project INTEGER NOT NULL, chat INTEGER NOT NULL, run INTEGER NOT NULL,
                account INTEGER NOT NULL, mac INTEGER NOT NULL, fast INTEGER NOT NULL, band INTEGER NOT NULL, new_input INTEGER NOT NULL,cache_read INTEGER NOT NULL,write_5m INTEGER NOT NULL,write_1h INTEGER NOT NULL,output INTEGER NOT NULL,thinking INTEGER NOT NULL)
                """)
            try await c.db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
        }
        /// The new requests are in. After a whole round the counter also says up to when it looked.
        func count(_ new: [(at: Date, points: Double)], account: Int64, _ now: Date, whole: Bool = true) async throws {
            let cover = UsageCoverage.Mac(id: "m", title: "m", complete: true, to: now), said = String(decoding: try Wire.encoder().encode(cover), as: UTF8.self)
            try await context.db.transaction { db in
                for r in new {
                    // The same work is not always worth the same: up to a fifth more or less.
                    let n = Int64(r.at.timeIntervalSince1970), size = 20_000 * (0.8 + 0.4 * Double((n / 60 * 7919) % 100) / 100)
                    try db.run("INSERT INTO usage_request(at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) VALUES(?,1,0,0,1,1,?,3,0,0,?,?,?,0,?,0)",
                               [.real(r.at.timeIntervalSince1970), .int(account), .int(Int64(r.points * size * 0.2)), .int(Int64(r.points * size * 20)), .int(Int64(r.points * size)), .int(Int64(r.points * size * 0.6))])
                }
                if whole { try db.set("usage_coverage", said) }
            }
        }
        func round() async {
            _ = await engine.accounts(fresh: false)
            for _ in 0..<2000 { if await !engine.isChecking { break }; try? await Task.sleep(for: .microseconds(200)) }
        }
    }

    /// `use`: points of the five hours in a minute, if any are left. `from`: the first minute that counts for the table; what was before only makes it an ordinary day.
    struct Pattern: Sendable {
        var name: String, minutes: Int, from = 0, macs = 1, unknown = false, began = false, clock = 0
        var use: @Sendable (Int) -> Double
        var watched: Range<Int>? = nil, asleep: Range<Int>? = nil, refusedAt: Int? = nil
    }
    struct Row: CustomStringConvertible, Sendable {
        var name = "", limits = 0, who = 0, ages: [Double] = [], behind: [Double] = [], mostInADay = 0, mostStartsInADay = 0, mostSecondsInADay = 0.0, closest = Double.infinity
        var seconds: Double { Double(limits) * DayTests.limitsCost + Double(who) * DayTests.whoCost }
        static func at(_ a: [Double], _ share: Double) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * share))] }
        func f(_ x: Double) -> String { String(format: "%.1f", x) }
        var description: String {
            "\(name) | limits \(limits) who \(who) starts \(limits + who) | \(f(seconds)) s | age min \(f(Self.at(ages, 0.5))) / \(f(Self.at(ages, 0.95))) / \(f(ages.max() ?? 0)) | behind \(f(Self.at(behind, 0.5))) / \(f(Self.at(behind, 0.95))) / \(f(behind.max() ?? 0)) | in 24 h: \(mostInADay) limits, \(mostStartsInADay) starts, \(f(mostSecondsInADay)) s | closest \(closest == .infinity ? "-" : "\(Int(closest))") s | used minutes \(ages.count)"
        }
        /// `resets`: two questions with one of them in between are not counted as close, as a reset is looked at a minute after it.
        mutating func count(limits l: [Date], who w: [Date], from: Date, resets: [Date] = []) {
            limits = l.filter { $0 >= from }.count; who = w.filter { $0 >= from }.count
            let all = (l.map { ($0, DayTests.limitsCost) } + w.map { ($0, DayTests.whoCost) }).sorted { $0.0 < $1.0 }, sorted = l.sorted()
            var a = 0, sum = 0.0; for b in all.indices { sum += all[b].1; while all[b].0.timeIntervalSince(all[a].0) >= 86400 { sum -= all[a].1; a += 1 }; mostSecondsInADay = max(mostSecondsInADay, sum); mostStartsInADay = max(mostStartsInADay, b - a + 1) }
            a = 0; for b in sorted.indices { while sorted[b].timeIntervalSince(sorted[a]) >= 86400 { a += 1 }; mostInADay = max(mostInADay, b - a + 1) }
            for (x, y) in zip(sorted, sorted.dropFirst()) where !resets.contains(where: { x < $0 + 60 && $0 <= y }) { closest = min(closest, y.timeIntervalSince(x)) }
        }
    }

    /// The day with the real engine. One row for each Mac: the one that works comes first. `between: false` is the rule of 9422b8a6. `writes`: whether Claude Code rewrites the file
    /// of the sign-in with every minute of work. It does so at times, so this is the dearest case and the other the cheapest.
    static func run(_ p: Pattern, between: Bool = true, writes: Bool = true) async throws -> [Row] {
        let clock = Hands(), who = Identity(provider: .claude, email: "sam@example.com", organisationID: "o1", organisation: "Studio", plan: "team"), start = clock.now
        let truth = Truth(week: start + 500_000, began: p.began ? start - 240 : nil)
        var macs: [Mac] = []; for i in 0..<p.macs { macs.append(try await Mac("mac\(i)", who, truth, clock, between: between)) }
        var rows = macs.map { _ in Row(name: p.name) }, waiting: [(at: Date, points: Double)] = [], shared: [(at: Date, points: Double)] = [], heard: [(at: Date, points: Double)] = [], totals: [(at: Date, total: Double)] = [(start, 0)], resets: [Date] = [], lists: [[AccountUsage]] = macs.map { _ in [] }
        for m in macs { try await m.count([], account: 2, clock.now); await m.round() }
        func total(at d: Date) -> Double {
            var a = 0, b = totals.count; while a < b { let i = (a + b) / 2; if totals[i].at <= d { a = i + 1 } else { b = i } }; return a == 0 ? 0 : totals[a - 1].total
        }
        for minute in 1...p.minutes {
            clock.pass(60); let now = clock.now
            let got = truth.use(p.use(minute), now); if got > 0 { waiting.append((now - 5, got)); if writes { macs[0].probe.works() } }
            totals.append((now, truth.all.total)); if let r = truth.all.reset, resets.last != r { resets.append(r) }
            if p.refusedAt == minute { macs[0].probe.refuse(until: now + 60 * 29) }
            if let a = p.asleep, a.contains(minute) { continue }
            let whole = minute % 5 == 1
            if whole || !waiting.isEmpty { try await macs[0].count(waiting, account: p.unknown ? 0 : 2, now, whole: whole); shared += waiting; waiting = [] }
            if whole { for m in macs.dropFirst() { try await m.count(heard, account: p.unknown ? 0 : 2, now) }; heard = shared; shared = [] }      // another Mac hears of it a round later
            for (i, m) in macs.enumerated() {
                if let w = p.watched { await (m.engine as Any as? any LimitWatching)?.watch(until: w.contains(minute) ? now + 90 : .distantPast) }
                if macs.count > 1 { await (m.engine as any UsageService).heard(macs.indices.filter { $0 != i && !lists[$0].isEmpty }.map { j in MacSnapshot(id: macs[j].id, title: macs[j].id, takenAt: now, accounts: lists[j].map { var a = $0; a.signedInOn = [macs[j].id]; return a }) }) }
                await m.round(); lists[i] = await m.engine.accounts(fresh: false)
                guard minute >= p.from, let a = lists[i].first, let at = a.limits.at, truth.all.total - total(at: at) > 0.0001 else { continue }
                rows[i].ages.append(now.timeIntervalSince(at) / 60); let true5 = truth.all
                if let w = a.limits.value?.first(where: { $0.id == "5h" }), w.resetsAt.map({ $0 > now }) ?? true, let shown = w.usedPercent { rows[i].behind.append(max(0, true5.used - shown)) }
            }
        }
        for (i, m) in macs.enumerated() { await (m.engine as Any as? any LimitWatching)?.watch(until: .distantPast); let a = m.probe.asked; rows[i].count(limits: a.limits, who: a.who, from: start + Double(p.from) * 60, resets: resets) }
        if macs.count > 1 {
            // All Macs together are what the provider sees and what the setting stands for.
            var all = Row(name: p.name + ", all Macs"); all.count(limits: macs.flatMap { $0.probe.asked.limits }, who: macs.flatMap { $0.probe.asked.who }, from: start + Double(p.from) * 60); rows.append(all)
            rows[0].name += ", the one that works"; for i in 1..<macs.count { rows[i].name += ", another" }
        }
        return rows
    }
    /// A rule that only knows when somebody last opened the menu: two minutes for the first five, five for the hour after that, fifteen up to four hours, then thirty.
    static func byOpening(_ p: Pattern, opened: [Int]) -> Row {
        let clock = Hands(), start = clock.now, truth = Truth(week: start + 500_000, began: p.began ? start - 240 : nil)
        var row = Row(name: p.name + ", by opening the menu"), last = 0, shown = truth.limits(start)[0], total = 0.0, asked = [start]
        for minute in 1...p.minutes {
            clock.pass(60); _ = truth.use(p.use(minute), clock.now)
            let day = (minute + p.clock) % 1440, since = opened.map { (day - $0 + 1440) % 1440 }.min()!, every = since < 5 ? 2 : since < 65 ? 5 : since < 240 ? 15 : 30
            if minute - last >= every { last = minute; shown = truth.limits(clock.now)[0]; total = truth.all.total; asked.append(clock.now) }
            if minute >= p.from, truth.all.total - total > 0.0001 { row.ages.append(Double(minute - last)); if shown.resetsAt.map({ $0 > clock.now }) ?? true { row.behind.append(max(0, truth.all.used - (shown.usedPercent ?? 0))) } }
        }
        row.count(limits: asked, who: [], from: start + Double(p.from) * 60); return row
    }

    // MARK: The days
    /// The recorded morning: 0 % at the first reading, 7.4 % 1,105 s later, 7.5 more in the next 650 s, and on to the full limit. The five hours had begun four minutes before.
    static let morning = Pattern(name: "a morning of the evidence", minutes: 420, began: true, clock: 364) { m in m >= 8 ? 7.5 / 650 * 60 : 0 }
    static let afterReset = Pattern(name: "b first burst after a reset", minutes: 480, clock: 360) { m in m < 180 ? 20.0 / 60 : (311..<400).contains(m) ? 0.7 : 0 }
    /// Ten hours at about 8 points an hour, with an hour at noon and ten minutes in each ninety.
    @Sendable static func office(_ m: Int) -> Double { let d = m % 1440; return (540..<1140).contains(d) && !(780..<840).contains(d) && d % 90 >= 10 ? 0.17 : 0 }
    static let ordinary = Pattern(name: "c ordinary day", minutes: 2880, from: 1440, use: office)
    /// Two whole limits of five hours, one after the other.
    @Sendable static func heavy(_ m: Int) -> Double { let d = m % 1440; return (540..<1140).contains(d) ? 0.48 : 0 }
    static let hard = Pattern(name: "d heavy day", minutes: 2880, from: 1440, use: heavy)
    static let oneBurst = Pattern(name: "e quiet day, one burst", minutes: 1440) { m in (900..<920).contains(m) ? 0.67 : 0 }
    static let nothing = Pattern(name: "f nothing used", minutes: 1440) { _ in 0 }
    static let nobodys = Pattern(name: "g account not known", minutes: 1440, unknown: true) { m in office(m) + ((600..<630).contains(m) ? 0.5 : 0) }
    static let threeMacs = Pattern(name: "h three Macs", minutes: 1440, macs: 3) { m in office(m) + ((600..<660).contains(m) ? 0.5 : 0) }
    static let refused = Pattern(name: "i refused in a burst", minutes: 420, began: true, clock: 364, use: { m in m >= 8 ? 0.69 : 0 }, refusedAt: 60)
    static let onShow = Pattern(name: "j Watch open for an hour", minutes: 300, began: true, clock: 364, use: { m in m >= 8 ? 0.69 : 0 }, watched: 30..<90)
    static let slept = Pattern(name: "k asleep across a reset", minutes: 960, clock: 480, use: { m in (60..<180).contains(m) || (425..<520).contains(m) ? 0.4 : 0 }, asleep: 210..<420)
    /// Sixteen hours at ten points an hour, and the same day and night: there are few quiet hours, or none, to pay for a look.
    static let long = Pattern(name: "l sixteen hours", minutes: 2880, from: 1440) { m in m % 1440 >= 480 ? 0.17 : 0 }
    static let always = Pattern(name: "m day and night", minutes: 2880, from: 1440) { _ in 0.17 }
    static let all = [morning, afterReset, ordinary, hard, oneBurst, nothing, nobodys, threeMacs, refused, onShow, slept, long, always]

    @Test(arguments: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]) func table(_ i: Int) async throws {
        let p = Self.all[i], began = Date()
        for (writes, word) in [(true, "file rewritten"), (false, "file left alone")] {
            let old = try await Self.run(p, between: false, writes: writes), new = try await Self.run(p, writes: writes)
            for r in old { print("DAY old, \(word): \(r)") }; for r in new { print("DAY new, \(word): \(r)") }
            // All Macs together where there are several: that is what the provider sees and what is paid for.
            let was = old.last!, now = new.last!, first = new[0], before = old[0]
            // No day costs more than it did, or than the setting stands for: 96 checks in any 24 hours. Neither in programs nor in processor time.
            // Where hardly an hour is quiet, one look that came early can move the others by a few minutes, and that is one check at the most.
            let moved = i >= 11 ? 1 : 0
            #expect(now.mostSecondsInADay <= max(was.mostSecondsInADay, 96 * Self.limitsCost) + Double(moved) * Self.limitsCost + 0.05, "\(now)"); #expect(now.mostStartsInADay <= max(was.mostStartsInADay, 96) + moved, "\(now)")
            // At least three minutes between two questions. Only a reset is looked at sooner, a minute after it.
            #expect(first.closest >= 180, "\(first)")
            // Never later than it was, and in a burst not more than a few points behind. A refusal costs half an hour, and a few minutes more when it comes just after a look.
            let more = p.refusedAt == nil ? 0.0 : 5
            #expect(Row.at(first.ages, 0.95) <= Row.at(before.ages, 0.95) + more && Row.at(first.behind, 0.95) <= Row.at(before.behind, 0.95) + more + 0.05, "\(first)")
            if [0, 1, 4, 9, 10].contains(i) { #expect(Row.at(first.behind, 0.95) <= 5, "\(first)") }
        }
        print("DAY \(Self.byOpening(p, opened: [540, 780, 1080]))"); print("TOOK \(p.name) \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
    }
}
