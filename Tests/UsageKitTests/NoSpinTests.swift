import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// The helper asks for the list again each time it is told that a check ended. Nothing may go round by itself that way, and no Mac may keep another from asking. All figures are made up.
extension EngineTests {
    /// Wired as Hub.followAccounts does it. How many checks were told of in half a second of the real clock, with the made-up one standing still.
    private func ends(_ e: UsageEngine, _ act: () async -> Void) async throws -> Int {
        let n = Heard(); await e.whenChecked { n.add(1); _ = await e.accounts(fresh: false) }
        await act(); _ = await e.accounts(fresh: false); try await Task.sleep(for: .milliseconds(500)); await e.whenChecked {}; return n.all.count
    }
    private func codex() throws -> (FakeProbe, UsageEngine, HelperContext) {
        let sam = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro")
        let p = FakeProbe(sam, .read([.init(id: "5h", title: "5 hours", usedPercent: 10, resetsAt: clock.now + 9000, durationSeconds: 18_000), .init(id: "week", title: "Week", usedPercent: 30, resetsAt: clock.now + 300_000, durationSeconds: 604_800)], source: "codex app-server"), slot: "codex:default")
        p.mark("a"); let (e, c) = try engine([p]); return (p, e, c)
    }
    private var seenTable: String { "CREATE TABLE usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID" }
    private func covered(_ c: HelperContext, _ account: String? = nil) async throws {
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)"); try await c.db.run("INSERT OR IGNORE INTO usage_name VALUES(0,''),(1,'claude')")
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_request(at REAL,chat INTEGER,provider INTEGER,account INTEGER)"); try await c.db.run("CREATE INDEX IF NOT EXISTS usage_request_at ON usage_request(at,chat)")
        try await c.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, to: clock.now)), as: UTF8.self))
        if let account { try await c.db.run("INSERT OR IGNORE INTO usage_name VALUES(2,?)", [.text(account)]); try await c.db.run("INSERT INTO usage_request VALUES(?,1,1,2)", [.real(clock.now.timeIntervalSince1970 - 1)]) }
    }
    private func snap(_ accounts: [AccountUsage], _ id: String) -> MacSnapshot { MacSnapshot(id: id, title: id, takenAt: clock.now, accounts: accounts.map { var a = $0; a.signedInOn = [id]; return a }) }

    @Test func signingOutOfCodexIsSeenOnce() async throws {
        let (p, e, c) = try codex(); await round(e); try await c.db.run(seenTable); clock.pass(60)
        let n = try await ends(e) { p.mark(nil); p.set(.signedOut(why: "Codex is signed out on this Mac.", worthShowing: false)) }      // auth.json is gone
        #expect(n == 1 && p.looked == 2, "\(n) \(p.looked)"); #expect(await e.accounts(fresh: false).first?.signedInOn == []); #expect(await e.heldBack == 0)
        // And signing in again, seen on the ordinary round.
        p.mark("b"); p.set(.account(Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro")))
        await round(e, 300); #expect(await e.accounts(fresh: false).first?.signedInOn.isEmpty == false)
    }
    @Test func anotherCodexSignInIsSeenOnce() async throws {
        let (p, e, c) = try codex(); await round(e); try await c.db.run(seenTable); clock.pass(60)
        let n = try await ends(e) { p.mark("b") }; #expect(n == 1 && p.looked == 2, "\(n) \(p.looked)"); #expect(await e.heldBack == 0)
    }
    /// An account nobody works with, one that is used up and one in heavy use, each last asked a while ago.
    @Test(arguments: [(10.0, false, 1), (100, true, 1), (90, true, 2)]) func watchingStartsNoRound(_ used: Double, works: Bool, asked: Int) async throws {
        let p = FakeProbe(who, read(used, resetIn: 9000)); p.mark("1"); let (e, c) = try engine([p]); await round(e); clock.pass(200); try await covered(c, works ? who.id : nil)
        let n = try await ends(e) { await e.watch(until: clock.now + 900) }
        #expect(p.asked == asked && n == asked - 1, "\(p.asked) \(n)"); #expect(await e.heldBack == 0)
        // The window asks for the list as often as it likes.
        let looks = Heard(); await e.whenChecked { looks.add(1) }; for _ in 0..<200 { await round(e, 0.1) }; #expect(p.asked == asked && looks.all.isEmpty); #expect(await e.heldBack == 0)
        await e.watch(until: .distantPast); await e.whenChecked {}
    }
    /// The guard under all of it: something that asks for a look each time gets one in two seconds.
    @Test func onePlaceIsLookedAtOnceInTwoSecondsAtMost() async throws {
        let (p, e, c) = try codex(); await round(e); try await c.db.run(seenTable); clock.pass(10)
        for i in 0..<100 { p.mark("m\(i)"); await round(e, 0.1) }
        #expect((4...7).contains(p.looked), "ten seconds: \(p.looked)"); #expect(await e.heldBack > 50)
    }

    /// Two Macs side by side for a day, one account. The first never gets an answer, the second always would.
    private func day(_ answer: LimitsResult) async throws -> (asked: Int, oldest: Double, after: Double, live: Int, why: Set<String>) {
        let bad = FakeProbe(who, answer), good = FakeProbe(who, read(10, resetIn: 800_000)), (x, _) = try engine([bad]), (y, _) = try engine([good]); bad.mark("1"); good.mark("1")
        var b = await round(y); clock.pass(130); var a = await round(x), oldest = 0.0, after = 0.0, live = 0, why = Set<String>()
        for m in 0..<1440 {
            clock.pass(60); await y.heard([snap(a, "bad")]); await x.heard([snap(b, "good")]); a = await round(x); b = await round(y)
            let old = clock.now.timeIntervalSince(try #require(b.first?.limits.at)) / 60; oldest = max(oldest, old); if m > 60 { after = max(after, old) }
            if b.first?.limits.state == .live { live += 1 } else if let w = b.first?.limits.why { why.insert(w) }
        }
        print("a healthy Mac beside one without an answer, a day: asked \(good.asked), oldest figure \(Int(oldest)) min, after the first hour \(Int(after)), live \(live) of 1440"); return (good.asked, oldest, after, live, why)
    }
    @Test func aMacThatGetsNoLimitsHoldsNobodyBack() async throws {
        let d = try await day(.refused(Refusal.noLimits)); #expect(d.oldest < 20 && d.live == 1440 && d.asked > 90, "\(d)")
    }
    /// A real refusal holds here for the wait first heard, not for each later one of the same Mac.
    @Test func aMacThatIsAlwaysRefusedHoldsTheOthersBackOnce() async throws {
        let d = try await day(.refused(Refusal.claude)); #expect(d.oldest < 50 && d.after < 20 && d.asked > 85, "\(d)")
        #expect(d.why.contains { $0.contains("Another Mac was told to ask later") } && d.why.allSatisfy { Refusal.wait($0) == nil }, "says why, and in words that hold no third Mac back: \(d.why)")
    }
    @Test func anAnswerToAnyMacEndsTheWait() async throws {
        let p = FakeProbe(who, read(10)), (e, _) = try engine([p]); var other = try #require(await round(e).first); let fine = other
        clock.pass(600); other.limits.state = .lastKnown; other.limits.why = "Claude refused the check: asked too often. Next try in 240 min."; await e.heard([snap([other], "mini")])
        clock.pass(400); await round(e); #expect(p.asked == 1)
        var third = fine; third.limits.at = clock.now; await e.heard([snap([other], "mini"), snap([third], "air")]); await round(e, 910); await e.heard([snap([other], "mini")]); await round(e, 300)
        #expect(p.asked == 2, "\(p.asked)")
    }
}
