import Foundation
import Testing
import HelperCore
@testable import UsageKit

final class Clock: @unchecked Sendable {
    private let lock = NSLock(); private var t = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { t } }
    func pass(_ s: TimeInterval) { lock.withLock { t += s } }
}
final class FakeProbe: UsageProbe, @unchecked Sendable {
    let provider: Provider, slot: String
    private let lock = NSLock(); private var _signIn: SignIn, _limits: LimitsResult, _asked = 0, _looked = 0, _mark: String?
    let delay: Duration
    init(_ who: Identity, _ limits: LimitsResult, slot: String = "a", delay: Duration = .zero) { provider = who.provider; self.slot = slot; _signIn = .account(who); _limits = limits; self.delay = delay }
    var asked: Int { lock.withLock { _asked } }
    /// Every time the provider's program would have been started.
    var looked: Int { lock.withLock { _looked } }
    var mark: String? { lock.withLock { _mark } }
    func mark(_ m: String?) { lock.withLock { _mark = m } }
    func set(_ l: LimitsResult) { lock.withLock { _limits = l } }
    func set(_ s: SignIn) { lock.withLock { _signIn = s } }
    func read(_ ask: Ask) async -> ProbeResult {
        try? await Task.sleep(for: delay)
        return lock.withLock {
            _looked += 1
            guard case .account(let who) = _signIn, ask.due(who.id) else { return .init(signIn: _signIn, limits: .notAsked) }
            _asked += 1; return .init(signIn: _signIn, limits: _limits)
        }
    }
}

@Suite struct EngineTests {
    let clock = Clock()
    let who = Identity(provider: .claude, email: "sam@example.com", organisationID: "o1", organisation: "Studio", plan: "team")
    func read(_ p: Double, resetIn: TimeInterval = 9000) -> LimitsResult { .read([.init(id: "5h", title: "5 hours", usedPercent: p, resetsAt: clock.now.addingTimeInterval(resetIn), durationSeconds: 18_000)], source: "test") }
    func engine(_ probes: [FakeProbe], _ folder: URL? = nil) throws -> (UsageEngine, HelperContext) {
        let dir = folder ?? FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: dir.appending(path: "t.sqlite").path))
        let clock = clock
        return (UsageEngine(c, probes: { _ in probes }, clock: { clock.now }), c)
    }

    @Test func keepsToTheScheduleAndSharesOneRead() async throws {
        let p = FakeProbe(who, read(10), delay: .milliseconds(50)); let (e, _) = try engine([p])
        await withTaskGroup(of: Void.self) { g in for _ in 0..<10 { g.addTask { _ = await e.accounts(fresh: true) } } }
        #expect(p.asked == 1)
        _ = await e.accounts(fresh: true); #expect(p.asked == 1, "not twice within a minute")
        clock.pass(61); _ = await e.accounts(fresh: true); #expect(p.asked == 2)
    }
    @Test func whoeverListensHearsWhenACheckEnds() async throws {
        let p = FakeProbe(who, read(10), delay: .milliseconds(300)); let (e, _) = try engine([p]); _ = await e.accounts(fresh: true); let got = Heard()
        let service: any UsageService = e        // as the helper holds it
        await service.whenChecked { got.add(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent ?? -1) }
        clock.pass(1000); p.set(read(97)); #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 10, "answered before the check ends")
        for _ in 0..<40 where got.all.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200)); #expect(got.all == [97], "\(got.all) \(p.asked): once, with the new figure, and listening starts no new check")
    }
    @Test func oneAccountInTwoPlacesIsAskedOnce() async throws {
        let a = FakeProbe(who, read(10)), b = FakeProbe(who, read(10), slot: "b"); let (e, _) = try engine([a, b])
        #expect(await e.accounts(fresh: true).count == 1)
        #expect(a.asked + b.asked == 1)
    }
    @Test func refusalKeepsTheOldFigureAndBacksOff() async throws {
        let p = FakeProbe(who, read(10)); let (e, c) = try engine([p])
        #expect(await e.accounts(fresh: true).first?.limits.state == .live)
        p.set(.refused("Asked too often.")); clock.pass(1000)
        let a = try #require(await e.accounts(fresh: true).first)
        #expect(a.limits.state == .lastKnown && a.limits.value?.first?.usedPercent == 10)
        #expect(a.limits.why?.contains("Next try in 30 min") == true)
        clock.pass(1000); _ = await e.accounts(fresh: true); #expect(p.asked == 2)
        clock.pass(900); _ = await e.accounts(fresh: true); #expect(p.asked == 3)
        #expect([1, 2, 3, 4, 9].map { Schedule.backOff(refusals: $0) / 60 } == [30, 60, 120, 240, 240])
        let points = try await c.db.points("usage/\(who.id)/5h", from: clock.now.addingTimeInterval(-9000), to: clock.now)
        #expect(points.map(\.value) == [10, nil, nil], "a failed read is a gap, not a figure")
    }
    @Test func passedResetIsNeverZero() async throws {
        let p = FakeProbe(who, read(70, resetIn: 600)); let (e, _) = try engine([p])
        _ = await e.accounts(fresh: true); clock.pass(700); p.set(.failed("No answer."))
        let a = try #require(await e.accounts(fresh: true).first)
        #expect(a.limits.state == .lastKnown && a.limits.value?.first?.usedPercent == 70)
        #expect(a.limits.why?.contains("old figure is kept") == true && a.forecasts.isEmpty)
    }
    @Test func signedOutAccountStaysInTheList() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString)
        let p = FakeProbe(who, read(10)); let (e, _) = try engine([p], dir)
        #expect(await e.accounts(fresh: true).first?.signedInOn.count == 1)
        p.set(.signedOut(why: "Claude is signed out on this Mac.", worthShowing: false)); clock.pass(200)
        let (again, _) = try engine([p], dir)          // and across a restart
        let a = try #require(await again.accounts(fresh: true).first)
        #expect(a.signedInOn.isEmpty && a.limits.state == .lastKnown && a.limits.why == "Claude is signed out on this Mac.")
        #expect(a.limits.value?.first?.usedPercent == 10)
    }
    /// A stand-in for the maker's command, which notes how it was called. The names in its answer are invented.
    private func agy(_ dir: URL, status: Int, _ json: String, says: String = "", named: String = "agy") throws -> String {
        let f = dir.appending(path: named); try Data("#!/bin/sh\necho \"$*\" >> '\(dir.path)/calls'\n[ \"$1\" = login ] && echo '\(says)' && exit \(status)\ncat <<'E'\n\(json)\nE\n".utf8).write(to: f); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path); return f.path
    }
    /// The answer of version 1.5.31, with invented figures.
    private func usage(_ left: Double, week: String, short: String, fiveHourLeft: Double = 0.5) -> String {
        #"{"conversation_id":"","status":"SUCCESS","response":"x","usage":{"input_tokens":0},"command":{"name":"usage","data":{"description":"d","groups":[{"name":"Gemini Models","description":"Models within this group: A, B","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"d","window":"weekly","remaining_fraction":\#(left),"reset_time":"\#(week)"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":\#(fiveHourLeft),"reset_time":"\#(short)"}]},{"name":"Claude and GPT models","description":"d","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#
    }
    private func box() throws -> (dir: URL, context: HelperContext, calls: () -> [String]) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "agy-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let c = HelperContext(config: try ConfigStore(url: dir.appending(path: "config.json")), db: try Database(path: dir.appending(path: "t.sqlite").path))
        return (dir, c, { ((try? String(contentsOf: dir.appending(path: "calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) })
    }
    @Test func antigravitySaysWhoseItsLimitsAre() async throws {
        let (dir, c, calls) = try box(), clock = clock; defer { try? FileManager.default.removeItem(at: dir) }
        let week = clock.now.addingTimeInterval(500_000).ISO8601Format(), short = clock.now.addingTimeInterval(9000).ISO8601Format()
        let tool = try agy(dir, status: 0, usage(0.9, week: week, short: short), says: "Signed in as ana.b@example.com (Google OAuth).")
        // What an older version had put down, with the address of another tool, goes once.
        try await c.db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try await c.db.run("INSERT INTO usage_signin VALUES('antigravity:default','antigravity/x',1,NULL)")
        func engine() -> UsageEngine { UsageEngine(c, probes: { _ in [GoogleProbe(tool: tool, app: false, proxy: ProxyConfig())] }, clock: { clock.now }) }
        let a = try #require(await engine().accounts(fresh: true).first), w = try #require(a.limits.value)
        #expect(a.id == Identity(provider: .antigravity, email: "ana.b@example.com").id && a.email == "ana.b@example.com" && a.displayName == "ana.b@example.com" && a.signedInOn.count == 1 && a.limits.state == .live)
        #expect(w.map(\.id) == ["5h", "week", "5h-claude", "week-claude"] && w.map(\.title) == ["5 hours", "Week", "5 hours, Claude and GPT", "Week, Claude and GPT"] && w.map(\.usedPercent) == [50, 10, 0, 0])
        #expect(w.map(\.durationSeconds) == [18_000, 604_800, 18_000, 604_800] && w.map(\.extra) == [nil, nil, true, true] && w.map { $0.resetsAt?.ISO8601Format() } == [short, week, nil, nil])
        #expect(calls() == ["login --status", "usage --json", "login --status"]); #expect(try await signIns(c).map { $0.split(separator: " ")[1] } == [Substring(a.id)])
        // The sign-in outlives a restart of the helper: it is what gives new work to the account and lets it be opened.
        clock.pass(100); _ = await engine().accounts(fresh: false); #expect(try await signIns(c).count == 1)
        _ = try agy(dir, status: 1, "{}", says: "Not signed in."); clock.pass(1000); let b = try #require(await engine().accounts(fresh: true).first)
        #expect(b.signedInOn.isEmpty && b.limits.state == .lastKnown && b.limits.value?.count == 4 && b.limits.why == "Antigravity is signed out on this Mac."); #expect(calls().last == "login --status")
    }
    @Test func antigravityFiguresWithoutAnOwnerStayWithTheMac() async throws {
        let (dir, c, calls) = try box(), clock = clock; defer { try? FileManager.default.removeItem(at: dir) }
        let later = clock.now.addingTimeInterval(9000).ISO8601Format()
        let tool = try agy(dir, status: 0, #"{"groups":[{"name":"Sky","limits":[{"name":"Weekly","remaining_fraction":0.2,"reset_time":"\#(later)"},{"name":"Daily","remaining_amount":20}]}]}"#, says: "Signed in with a key.")
        let e = UsageEngine(c, probes: { _ in [GoogleProbe(tool: tool, app: false, proxy: ProxyConfig())] }, clock: { clock.now })
        let a = try #require(await e.accounts(fresh: true).first); #expect(a.id.hasPrefix("antigravity/unnamed-") && a.email == nil && a.signedInOn.isEmpty && a.forecasts.isEmpty && a.limits.state == .live)
        #expect(a.limits.value?.map(\.usedPercent) == [80, nil] && a.limits.value?.map(\.title) == ["Sky, Weekly", "Sky, Daily: 20 left"] && a.limits.value?[0].resetsAt?.ISO8601Format() == later && a.limits.value?[1].resetsAt == nil)
        #expect(try await signIns(c).isEmpty); #expect(try await c.db.run("SELECT 1 x FROM usage_account").isEmpty)
        clock.pass(100); _ = await e.accounts(fresh: false); #expect(!calls().dropFirst(2).contains("usage --json"), "not due, not asked")
        let app = await GoogleProbe(tool: nil, app: true, proxy: ProxyConfig()).read(Ask(last: nil, due: { _ in true })); guard case .signedOut(GoogleProbe.askApp, true) = app.signIn else { Issue.record("\(app)"); return }
    }
    /// A version before 1.5.28 refuses the first question, and says that nothing is left when it does not know.
    @Test func anOlderAntigravityIsAskedButNotBelievedAtZero() async throws {
        let (dir, _, _) = try box(); defer { try? FileManager.default.removeItem(at: dir) }; let ask = Ask(last: nil, due: { _ in true }), t = "2027-06-01T00:00:00Z"
        let old = try agy(dir, status: 2, usage(0, week: t, short: t)), r = await GoogleProbe(tool: old, app: false, proxy: ProxyConfig()).read(ask)
        guard case .unnamed = r.signIn, case .read(let w, _, _) = r.limits else { Issue.record("\(r)"); return }; #expect(w.map(\.usedPercent) == [50, nil, 0, 0])
        // The newer copy in the Gemini app is asked when the owner's own one is signed out.
        let out = try agy(dir, status: 1, "{}", named: "out"), new = try agy(dir, status: 0, usage(0.9, week: t, short: t), says: "Signed in as ana@example.com (Google OAuth).", named: "new")
        guard case .account(let who) = await GoogleProbe(tools: [out, new], app: false, proxy: ProxyConfig()).read(ask).signIn else { Issue.record("nobody"); return }; #expect(who.email == "ana@example.com")
        for s in ["Signed in as Ana (Google OAuth).", "Signed in as @ (x).", "", "Signed in as an API key."] { #expect(GoogleProbe.email(s) == nil) }
    }
    @Test func antigravityOverfillReplacesOldUsageWithoutInventingAReset() throws {
        let week = clock.now.addingTimeInterval(7000).ISO8601Format()
        let short = clock.now.addingTimeInterval(900).ISO8601Format()
        func buckets(_ left: Double) -> [LimitWindow] {
            let json = usage(left, week: week, short: short, fiveHourLeft: 1.0032832622528076)
            return GoogleLimits.windows(Data(json.utf8))
        }
        let initial = GoogleLimits.windows(Data(usage(0.786, week: week, short: short).utf8))
        let next = Schedule.merge(initial, from: clock.now, buckets(1.0083208084106445), now: clock.now + 120)
        #expect(next.map(\.usedPercent) == [0, 0, 0, 0])
        #expect(next.allSatisfy { $0.readAt == nil })
        #expect(next.map { $0.resetsAt?.ISO8601Format() } == [short, week, nil, nil])
        #expect(buckets(20).first { $0.id == "week" }?.usedPercent == nil)
        #expect(buckets(-0.1).first { $0.id == "week" }?.usedPercent == nil)
    }
    @Test func antigravityAmountsAreNeverGuessed() {
        func w(_ s: String) -> [LimitWindow] { GoogleLimits.windows(Data(s.utf8)) }
        #expect(w("").isEmpty && w("quota info unavailable").isEmpty && w(#"{"error":"authentication required"}"#).isEmpty && w(#"[{"name":"A"}]"#).isEmpty && w(#"[{"name":"A","remaining_fraction":true}]"#).isEmpty && w(#"[{"name":"A","remaining_fraction":20}]"#).isEmpty)
        #expect(w(#"[{"remaining_fraction":1},{"remaining_fraction":0}]"#).map(\.usedPercent) == [0, 100] && w(#"[{"remaining_fraction":1},{"remaining_fraction":0}]"#).map(\.title) == ["Limit 1", "Limit 2"])
        #expect(Set(w(#"[{"name":"A","remaining_fraction":1},{"name":"A","remaining_fraction":0}]"#).map(\.id)).count == 2 && w(#"[{"name":"A","remaining_fraction":0.5,"reset_time":"soon"}]"#)[0].resetsAt == nil)
    }
    private func signIns(_ c: HelperContext) async throws -> [String] {
        let start = 1_800_000_000.0
        return try await c.db.run("SELECT * FROM usage_signin ORDER BY since,folder").map { r in "\(r["folder"]!.string!) \(r["account"]!.string!) \(Int(r["since"]!.double! - start))-\(r["until"]?.double.map { String(Int($0 - start)) } ?? "")" }
    }
    @Test func twoAccountsInTwoFoldersAreKeptApart() async throws {
        let other = Identity(provider: .claude, email: "ana@example.com", organisationID: "o2", organisation: "Home")
        let (e, c) = try engine([FakeProbe(who, read(1), slot: "claude:default"), FakeProbe(other, read(2), slot: "claude:/work")])
        _ = await e.accounts(fresh: true); clock.pass(400); _ = await e.accounts(fresh: true)
        #expect(try await signIns(c) == ["claude:/work \(other.id) 0-", "claude:default \(who.id) 0-"], "one row each, however often it is checked")
        #expect(try await signIns(c).allSatisfy { !$0.contains("@") })
    }
    @Test func aSwitchOfAccountInOneFolderIsRecorded() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString), other = Identity(provider: .claude, email: "ana@example.com", organisationID: "o2", organisation: "Home")
        let p = FakeProbe(who, read(1), slot: "claude:default"); let (e, c) = try engine([p], dir)
        _ = await e.accounts(fresh: true); clock.pass(400); _ = await e.accounts(fresh: true)
        // A failed check says nothing about who is signed in. A login that no longer works does: from there on it is nobody's.
        clock.pass(400); p.set(.couldNotCheck("No answer.")); _ = await e.accounts(fresh: true); #expect(try await signIns(c) == ["claude:default \(who.id) 0-"])
        clock.pass(400); p.set(.signedOut(why: "Sign in again.", worthShowing: true)); _ = await e.accounts(fresh: true)
        #expect(try await signIns(c) == ["claude:default \(who.id) 0-400"])
        clock.pass(400); p.set(.account(other)); _ = await e.accounts(fresh: true)
        #expect(try await signIns(c) == ["claude:default \(who.id) 0-400", "claude:default \(other.id) 1600-"])
        clock.pass(400); p.set(.signedOut(why: "Signed out.", worthShowing: false))
        let (again, _) = try engine([p], dir); _ = await again.accounts(fresh: true)          // and across a restart
        #expect(try await signIns(c).last == "claude:default \(other.id) 1600-1600")
    }
    @Test func namesAreUniqueAndTheOwnersWins() async throws {
        let other = Identity(provider: .codex, email: "sam@example.com", organisationID: "o2", organisation: "Studio")
        let (e, _) = try engine([FakeProbe(who, read(1)), FakeProbe(other, read(2), slot: "b")])
        #expect(Set(await e.accounts(fresh: true).map(\.displayName)) == ["sam@example.com"])
        try await e.rename(who.id, to: "Main")
        #expect(Set(await e.accounts(fresh: false).map(\.displayName)) == ["Main", "sam@example.com"])
        await #expect(throws: Failure.self) { try await e.rename(other.id, to: "main") }
        await #expect(throws: Failure.self) { try await e.rename("nonsense", to: "x") }
    }
}
final class Heard: @unchecked Sendable { private let lock = NSLock(); private var v: [Double] = []; var all: [Double] { lock.withLock { v } }; func add(_ x: Double) { lock.withLock { v.append(x) } } }
