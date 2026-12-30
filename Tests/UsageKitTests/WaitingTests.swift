import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// Waiting for a provider, a check or a command: no longer than needed, and nothing left running after it. All figures are made up.
extension EngineTests {
    /// The counter has looked just now and found nothing new.
    private func counted(_ c: HelperContext) async throws {
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)"); try await c.db.run("INSERT OR IGNORE INTO usage_name VALUES(0,'')")
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_request(at REAL,chat INTEGER,provider INTEGER,account INTEGER)"); try await c.db.run("CREATE INDEX IF NOT EXISTS usage_request_at ON usage_request(at,chat)")
        try await c.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, from: nil, to: clock.now, filesLeft: 0)), as: UTF8.self))
    }

    // MARK: After a reset
    /// A provider can be late itself: asked after the reset it still gives the period before. Those figures are not true for an hour only because nobody works.
    @Test func figuresFromBeforeAResetAreNotTrustedForAnHour() {
        let t = clock.now, rest = Schedule.Work(lastAt: t - 4000, isWorking: false)
        func row(readAfter s: TimeInterval) -> AccountRow { AccountRow(id: "codex/a", provider: .codex, windows: [.init(id: "5h", title: "", usedPercent: 90, resetsAt: t, durationSeconds: 18_000)], readAt: t + s, askedAt: t + s, firstSeen: t) }
        #expect(!Schedule.isQuiet(row(readAfter: 200), rest, now: t + 1200) && !Schedule.isQuiet(row(readAfter: 3500), rest, now: t + 3599))
        #expect(Schedule.isQuiet(row(readAfter: 200), rest, now: t + 3600), "an hour later it is as before: no more questions than that"); #expect(Schedule.isQuiet(row(readAfter: -500), rest, now: t - 1), "nor before the reset")
        for m in 3..<55 { #expect(!Schedule.due(row(readAfter: -300), fresh: false, every: 15, now: t + Double(m) * 60, work: rest, heard: t + 180), "minute \(m): another Mac has read the new period, so nobody is asked again for the old figures here") }
        var refused = row(readAfter: 200); refused.failures = 1; #expect(!Schedule.isQuiet(refused, rest, now: t + 1200)); refused.failures = 0
        for m in 5..<18 { #expect(!Schedule.due(refused, fresh: false, every: 15, now: t + Double(m) * 60, work: rest), "minute \(m): the usual interval stays, it is not asked faster") }
    }
    @Test func theNewPeriodIsSeenWithinTheUsualIntervalOfTheProvidersOwnAnswer() async throws {
        let p = FakeProbe(who, read(90, resetIn: 1000)); p.mark("a"); let (e, c) = try engine([p]); try await counted(c); await round(e)
        p.set(LimitsResult.read([.init(id: "5h", title: "5 hours", usedPercent: 90, resetsAt: clock.now + 1000, durationSeconds: 18_000)], source: "test"))
        var asked: [Int] = []
        for m in 1...180 {
            clock.pass(60); if m == 40 { p.set(read(0, resetIn: 16_000)) }
            try await counted(c); let was = p.asked, a = await round(e); if p.asked > was { asked.append(m) }
            if m == 56 { #expect(a.first?.limits.value?.first?.usedPercent == 0, "\(asked)") }
        }
        #expect(asked.count <= 6, "three hours: \(asked)")
    }

    // MARK: A check
    @Test func aCheckThatEndedLeavesNoAlarmBehind() async throws {
        let stopped = Heard(), t = Date()
        await UsageEngine.wait(for: Task {}, upTo: 30) { s in do { try await Task.sleep(for: .seconds(s)) } catch { stopped.add(s) } }
        for _ in 0..<400 where stopped.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(stopped.all == [30] && Date().timeIntervalSince(t) < 10, "or it wakes the Mac half a minute later for nothing")
        let long = Task { try? await Task.sleep(for: .seconds(30)) }; defer { long.cancel() }
        await UsageEngine.wait(for: Task { await long.value }, upTo: 0.05); #expect(Date().timeIntervalSince(t) < 20, "a check that takes long is still not waited for")
    }

    // MARK: A command's answer
    @Test func aCommandIsHeardWhateverComesFirst() throws {
        func ask(_ script: String, _ limit: Double = 20) throws -> (text: String, code: Int32?, took: Double) { let t = Date(), a = try Capture.answer("/bin/sh", ["-c", script], env: [:], cwd: "/", timeout: limit); return (String(decoding: a.text, as: UTF8.self), a.code, Date().timeIntervalSince(t)) }
        for (script, text, code) in [("echo a; exit 3", "a\n", 3), ("exit 0", "", 0), ("sleep 0.3; echo late", "late\n", 0), ("echo a; sleep 0.2; echo b; exit 1", "a\nb\n", 1), ("kill -9 $$", "", -1), ("exec >&-; sleep 0.3; exit 4", "", 4)] as [(String, String, Int32)] {
            let a = try ask(script); #expect(a.text == text && a.code == code, "\(script): \(a)")
        }
        let kept = try ask("sleep 6 & echo a; exit 2"); #expect(kept.text == "a\n" && kept.code == 2 && kept.took < 5, "a child of its own keeps the output open: \(kept)")
        let stays = try ask("echo a; exec >&-; sleep 6", 0.5); #expect(stays.text == "a\n" && stays.code == nil && stays.took < 5, "it said everything and did not end: \(stays)")
        #expect(throws: LineProcess.Problem.self) { try ask("echo a; sleep 6", 0.3) }
        #expect(throws: LineProcess.Problem.self, "more than the largest answer allowed") { try ask("head -c 2000000 /dev/zero") }
    }
    @Test func aThousandLinesInOneGoAreReadWhole() throws {
        for _ in 0..<5 { #expect(try Capture.answer("/bin/sh", ["-c", "i=0; while [ $i -lt 1000 ]; do echo 0123456789012345678901234567890123456789012345678901234567890123456789; i=$((i+1)); done; exit 5"], env: [:], cwd: "/", timeout: 20) == (Data(String(repeating: String(repeating: "0123456789", count: 7) + "\n", count: 1000).utf8), 5)) }
    }
}
