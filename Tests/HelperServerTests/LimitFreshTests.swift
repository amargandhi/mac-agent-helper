import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// How old a limit's figure is, in every answer that has one. All figures are made up.
@Suite struct LimitFreshTests {
    private static func account(_ used: Double, ago: TimeInterval) -> AccountUsage {
        AccountUsage(id: "claude/a", provider: .claude, email: "ana@example.com", displayName: "Studio", signedInOn: ["pro"],
                     limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: Date() + 9000, durationSeconds: 18_000)], state: .live, at: Date() - ago, source: "claude get_usage"))
    }
    private func fact(_ a: Answer) throws -> Fact { try #require(a.facts.first { $0.what == "usage" }) }

    @Test func aFigureSaysWhenItWasRead() {
        #expect(!Say.limits(Self.account(20, ago: 30)).contains("read")); #expect(Say.limits(Self.account(20, ago: 300)).contains(", read 5 min ago."), "\(Say.limits(Self.account(20, ago: 300)))")
        var old = Self.account(20, ago: 300); old.limits.state = .lastKnown; #expect(Say.limits(old).contains(", last known 5 min ago.") && !Say.limits(old).contains("read"))
        // JSON has the time for each limit.
        guard case .array(let rows)? = Say.fact(Self.account(20, ago: 300)).values["limits"], case .object(let row)? = rows.first else { Issue.record("no limits"); return }; #expect(row["read_at"]?.string != nil)
    }

    /// Used since it was read and older than five minutes: the figure is behind, and its facts do not say live.
    @Test func aFigureThatIsBehindIsNotCalledLive() async throws {
        let r = try await Rig(); defer { r.done() }; let used = UsedHere.of(r.w)
        r.w.accounts = [Self.account(7, ago: 700)]; await r.fill(); var a = await r.ask("show", ["topic": "usage"]); #expect(try fact(a).state == .live, "nobody used it since, so it holds"); #expect(a.text.contains("read 11 min ago") || a.text.contains("read 12 min ago"), "\(a.text)")
        used.last = ["claude/a": Date() - 60]; a = await r.ask("show", ["topic": "usage"]); #expect(try fact(a).state == .lastKnown && fact(a).why == "Used since this was read." && fact(a).ageSeconds ?? 0 >= 700)
        r.w.accounts = [Self.account(7, ago: 200)]; await r.hub.refreshAccounts(); a = await r.ask("show", ["topic": "usage"]); #expect(try fact(a).state == .live && a.text.contains("read 3 min ago"), "\(a.text)")
        // The list itself keeps its word, as older versions, forecasts and `fit` go by it.
        #expect(await r.hub.fleet().accounts.first?.limits.state == .live)
    }

    /// The data, the facts, the text and the outcome of one answer say the same of a figure that is behind.
    @Test func oneAnswerSaysOneThingOfAFigureThatIsBehind() async throws {
        let r = try await Rig(); defer { r.done() }; let used = UsedHere.of(r.w)
        func state(_ a: Answer) -> String? { guard case .array(let rows)? = a.data?["accounts"] else { return nil }; return rows.first?["state"]?.string }
        r.w.accounts = [Self.account(40, ago: 700)]; await r.fill(); var a = await r.ask("show", ["topic": "fleet"])
        #expect(state(a) == "live" && a.text.contains("40% used") && (a.text.contains("read 11 min ago") || a.text.contains("read 12 min ago")), "\(a.text)"); #expect(await r.ask("show", ["topic": "usage"]).outcome == .complete)
        used.last = ["claude/a": Date() - 60]; a = await r.ask("show", ["topic": "fleet"])
        #expect(try state(a) == "last_known" && fact(a).state == .lastKnown && fact(a).why == "Used since this was read." && a.outcome == .partial && a.text.contains("last known 1"), "\(a.text)")
        a = await r.ask("show", ["topic": "usage"]); #expect(try a.outcome == .partial && fact(a).state == .lastKnown); a = await r.ask("now"); #expect(try a.outcome == .partial && fact(a).state == .lastKnown)
        // A limit that is used in full stays full until its reset. That figure is one of now.
        r.w.accounts = [Self.account(100, ago: 700)]; await r.hub.refreshAccounts()
        a = await r.ask("show", ["topic": "usage"]); #expect(try a.outcome == .complete && fact(a).state == .live, "\(a.text)"); a = await r.ask("show", ["topic": "fleet"]); #expect(state(a) == "live")
    }

    /// `now` names a limit that is nearly full with the age of its figure.
    @Test func aWarningSaysWhenItWasRead() {
        func words(_ ago: TimeInterval, _ state: Freshness = .live) -> String { var a = Self.account(97, ago: ago); a.limits.state = state; return Router.today(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [a], needs: [], events: []), note: nil).text }
        #expect(words(30).contains("97% used") && !words(30).contains(", read")); #expect(words(310).contains(", read 5 min ago."), "\(words(310))"); #expect(words(310, .lastKnown).contains(", last known 5 min ago.") && !words(310, .lastKnown).contains(", read"))
    }

    /// The longer of the two is all there is to wait, and an answer about another Mac starts no provider here.
    @Test func theOtherMacsAreAskedMeanwhile() async throws {
        let r = try await Rig(); defer { r.done() }; let used = UsedHere.of(r.w), w = r.w; w.peers = [MacSnapshot(id: "mini", title: "Mini", takenAt: Date(), state: .live)]; w.accounts = [Self.account(7, ago: 700)]; await r.fill()
        _ = await r.ask("show", ["topic": "usage", "mac": "mini", "require_live": true]); #expect(used.asked == 0, "about another Mac")
        await r.hub.forgetHeard(); let before = w.lifeCalls.count
        // The stand-in for the provider answers when the other Mac was asked, or gives up.
        used.meanwhile = { for _ in 0..<300 where w.lifeCalls.count == before { try? await Task.sleep(for: .milliseconds(10)) }; return w.lifeCalls.count > before }
        _ = await r.ask("show", ["topic": "usage", "require_live": true]); #expect(used.asked == 1 && used.saw == true, "one after the other"); _ = await r.ask("show", ["topic": "usage", "mac": "pro", "require_live": true]); #expect(used.asked == 2)
    }

    @Test func requireLiveAsksOnceForWhatWasUsed() async throws {
        let r = try await Rig(); defer { r.done() }; let used = UsedHere.of(r.w)
        r.w.accounts = [Self.account(7, ago: 700)]; used.last = ["claude/a": Date() - 60]; await r.fill()
        _ = await r.ask("show", ["topic": "usage"]); _ = await r.ask("show", ["topic": "drives", "mac": "pro", "require_live": true]); #expect(used.asked == 0, "only for limits, and only when now is asked for")
        used.next = [Self.account(15, ago: 1)]; let a = await r.ask("show", ["topic": "usage", "require_live": true]); #expect(used.asked == 1 && a.text.contains("15% used") && !a.text.contains("read "), "\(a.text)"); #expect(try fact(a).state == .live)
        // A Mac that is only asked over a link starts nothing for it.
        _ = await r.ask("show", ["topic": "usage", "require_live": true], as: Rig.far, via: "mini"); #expect(used.asked == 1)
        // A screen of the app that is open counts as somebody who looks, the menu bar's own round does not.
        _ = await r.ask("snapshot", ["scope": "fleet", "background": true], as: Rig.app); #expect(used.looked == 0); _ = await r.ask("snapshot", ["scope": "fleet"], as: Rig.app); #expect(used.looked == 1)
    }
}

/// What the stand-in service knows of use, kept beside its world so that no other test changes.
private final class UsedHere: @unchecked Sendable {
    private static let lock = NSLock(); nonisolated(unsafe) private static var all: [ObjectIdentifier: UsedHere] = [:]
    static func of(_ w: World) -> UsedHere { lock.withLock { let id = ObjectIdentifier(w); if let u = all[id] { return u }; let u = UsedHere(w); all[id] = u; return u } }
    private let world: World; private init(_ w: World) { world = w }          // held, so its place is not given to another one
    private let mine = NSLock(); private var _last: [String: Date] = [:], _asked = 0, _looked = 0, _next: [AccountUsage]?
    var last: [String: Date] { get { mine.withLock { _last } } set { mine.withLock { _last = newValue } } }
    var next: [AccountUsage]? { get { mine.withLock { _next } } set { mine.withLock { _next = newValue } } }
    var asked: Int { mine.withLock { _asked } }; var looked: Int { mine.withLock { _looked } }
    func ask() -> Bool { mine.withLock { _asked += 1; guard let n = _next else { return false }; world.accounts = n; return true } }
    func look() { mine.withLock { _looked += 1 } }
    /// What the provider waits for, and whether it came.
    private var _meanwhile: (@Sendable () async -> Bool)?, _saw: Bool?
    var meanwhile: (@Sendable () async -> Bool)? { get { mine.withLock { _meanwhile } } set { mine.withLock { _meanwhile = newValue } } }
    var saw: Bool? { get { mine.withLock { _saw } } set { mine.withLock { _saw = newValue } } }
}
extension FakeUsage: LimitWatchUse {
    func lastUse() async -> [String: Date] { UsedHere.of(w).last }
    func looked() async { UsedHere.of(w).look() }
    func askUsed() async -> Bool { let u = UsedHere.of(w); if let wait = u.meanwhile { u.saw = await wait() }; return u.ask() }
}
