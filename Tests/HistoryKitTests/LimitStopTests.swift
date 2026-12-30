import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private func notice(_ time: String, session: String = "s1") -> String {
    #"{"parentUuid":"x","isSidechain":false,"type":"assistant","uuid":"n\#(time)","timestamp":"\#(time)","message":{"id":"n\#(time)","model":"<synthetic>","role":"assistant","stop_reason":"stop_sequence","type":"message","usage":{"input_tokens":0,"output_tokens":0},"content":[{"type":"text","text":"You've hit your session limit · resets 3pm"}]},"error":"rate_limit","isApiErrorMessage":true,"sessionId":"\#(session)"}"#
}

@Suite struct LimitStopTests {
    private func read(_ m: UsageMac, _ account: String, _ window: String, _ used: Double, _ time: String, resets: String? = nil, seconds: Double = 18_000) async throws {
        try await m.context.db.transaction { d in try d.record("usage/\(account)/\(window)", used, at: at(time), src: "x")
            try LimitLog.note(account, [LimitWindow(id: window, title: "", usedPercent: used, resetsAt: resets.map(at), durationSeconds: seconds)], at: at(time), d) }
    }
    private func stops(_ m: UsageMac) async throws -> [LimitStop] { try await m.context.db.atomically { try LimitFacts.stops(from: .distantPast, mac: "one", $0) }.map { LimitFacts.settle($0, [:]) } }
    /// The chat's requests are given to an account, as a sign-in would.
    private func give(_ m: UsageMac, _ account: String) async throws {
        try await m.context.db.transaction { d in try d.run("INSERT OR IGNORE INTO usage_name(text) VALUES(?)", [.text(account)]); try d.run("UPDATE usage_request SET account=(SELECT id FROM usage_name WHERE text=?)", [.text(account)]) }
        _ = await m.engine.joinRuns(nil, deadline: 20)
    }

    @Test func aStopAndGoingOnAreTwoTimesAndOldReadingsKeepTheirAge() async throws {
        let m = try await UsageMac(); _ = try await m.count()
        // Claude is full. One other account was read a minute before, one five days before, and one has been reset since it was read.
        try await read(m, "claude/a", "5h", 100, "2026-05-01T10:04:00Z", resets: "2026-05-01T12:00:00Z")
        try await read(m, "codex/new", "week", 30, "2026-05-01T10:04:00Z", resets: "2026-05-04T00:00:00Z", seconds: 604_800)
        try await read(m, "codex/old", "week", 40, "2026-04-26T10:05:00Z", resets: "2026-05-02T00:00:00Z", seconds: 604_800)
        try await read(m, "claude/b", "5h", 90, "2026-05-01T08:00:00Z", resets: "2026-05-01T09:00:00Z")
        try m.write([reply("1", "2026-05-01T10:00:00Z"), notice("2026-05-01T10:05:00Z")]); try await m.count(); try await give(m, "claude/a"); _ = try await m.facts()
        var s = try #require(try await stops(m).first)
        #expect(s.run == "s1" && s.at == at("2026-05-01T10:05:00Z") && s.source == "chat_record" && s.account == "claude/a" && s.window == "5h" && s.used == 100 && s.resetsAt == at("2026-05-01T12:00:00Z"))
        #expect(s.wentOnAt == nil && s.accountWentOnAt == nil, "nothing says that it went on")
        #expect(s.others.map(\.account) == ["claude/b", "codex/new", "codex/old"], "never the account itself")
        #expect(s.others[0].state == .resetSince && s.others[0].left == nil, "what was left before a reset says nothing"); #expect(s.others[1].left == 70 && s.others[1].ageSeconds == 60)
        #expect(s.others[2].left == 60 && s.others[2].ageSeconds == 5 * 86400, "an old 60% comes with its age")
        // Another try that was stopped too is the same stop. Then it goes on.
        try m.append([notice("2026-05-01T10:06:00Z"), reply("2", "2026-05-01T12:01:00Z"), reply("3", "2026-05-01T12:02:00Z")].joined(separator: "\n") + "\n"); try await m.count(); try await give(m, "claude/a"); _ = try await m.facts()
        let all = try await stops(m); s = try #require(all.first); #expect(all.count == 1 && s.wentOnAt == at("2026-05-01T12:01:00Z") && s.accountWentOnAt == at("2026-05-01T12:01:00Z"))
        // Later readings change nothing of what was known at that moment.
        try await read(m, "codex/old", "week", 41, "2026-05-01T10:04:30Z", resets: "2026-05-02T00:00:00Z", seconds: 604_800); try m.append(notice("2026-05-01T15:00:00Z") + "\n"); try await m.count(); try await give(m, "claude/a"); _ = try await m.facts()
        let two = try await stops(m); #expect(two.map(\.at) == [at("2026-05-01T15:00:00Z"), at("2026-05-01T10:05:00Z")] && two[1].others == s.others && two[0].wentOnAt == nil && two[0].window == nil, "nothing was read as full then")
    }
    @Test func withoutAnAccountOrAReadingNothingIsGuessed() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z"), notice("2026-05-01T10:05:00Z")]); try await m.count(); _ = try await m.facts()
        let s = try #require(try await stops(m).first); #expect(s.account == nil && s.window == nil && s.used == nil && s.others.isEmpty && s.accountWentOnAt == nil)
        // An ordinary error or end is no stop at a limit.
        let n = try await UsageMac(); try n.write([reply("1", "2026-05-01T10:00:00Z"), reply("2", "2026-05-01T10:01:00Z")]); try await n.count(); _ = try await n.facts(); #expect(try await stops(n).isEmpty)
    }
    /// The work that shows it can be joined before the stop or after it, and be far from it.
    @Test func anotherChatShowsThatTheAccountWentOn() async throws {
        for stoppedFirst in [true, false] {
            let m = try await UsageMac(); let chats = [("s1.jsonl", [reply("1", "2026-05-01T10:00:00Z"), notice("2026-05-01T10:05:00Z")]),
                ("s2.jsonl", [reply("2", "2026-05-01T10:07:00Z", session: "s2"), reply("3", "2026-05-03T09:01:00Z", session: "s2"), reply("4", "2026-05-03T09:02:00Z", session: "s2")])]
            for (name, lines) in stoppedFirst ? chats : chats.reversed() { try m.write(lines, name); try await m.count(); try await give(m, "claude/a"); _ = try await m.facts() }
            let s = try #require(try await stops(m).first); #expect(s.accountWentOnAt == at("2026-05-03T09:01:00Z") && s.wentOnAt == nil, "not what was on its way when the limit was reached")
        }
    }
    /// The newest chats are joined first. The stopped one went on days later itself, and an older one that shows the account was back long before comes after it.
    @Test func theAccountWentOnWhenItDidAndNotWhenANewerChatDid() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z"), notice("2026-05-01T10:05:00Z"), reply("5", "2026-05-10T08:00:00Z"), notice("2026-05-10T08:05:00Z"), reply("6", "2026-05-12T08:00:00Z")])
        try m.write([reply("2", "2026-05-01T10:07:00Z", session: "s2"), reply("3", "2026-05-03T09:01:00Z", session: "s2")], "s2.jsonl"); try await m.count(); try await give(m, "claude/a"); _ = try await m.facts()
        let s = try await stops(m).sorted { $0.at < $1.at }; #expect(s.map(\.accountWentOnAt) == [at("2026-05-03T09:01:00Z"), at("2026-05-12T08:00:00Z")])
    }
    /// An account that waits for its reset has open stops for days. A run on it that is joined again must not go through all that other accounts did since.
    @Test func runsAreJoinedQuicklyWhileAnAccountWaits() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); try await give(m, "claude/a"); _ = try await m.facts()
        try await m.context.db.transaction { d in
            let cut = at("2026-05-01T10:05:00Z").timeIntervalSince1970
            try d.run("INSERT OR IGNORE INTO usage_name(text) VALUES('claude/b')")
            try d.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<150000) INSERT INTO usage_request SELECT -i-1000,?+i,0,0,0,0,0,(SELECT id FROM usage_name WHERE text='claude/b'),0,0,0,1,0,0,0,1,0 FROM n", [.real(cut)])
            try d.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<200) INSERT INTO limit_stop(run,at,seen,source,account,readings) SELECT 'x'||i,?+i,?,'chat_record','claude/a','[]' FROM n", [.real(cut), .real(cut)])
            try d.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text='s1' ON CONFLICT(run) DO UPDATE SET n=n+1")
        }
        let began = ContinuousClock.now; _ = await m.engine.joinRuns(nil, deadline: 60); let took = ContinuousClock.now - began
        #expect(try await m.context.db.run("SELECT 1 FROM run_dirty").isEmpty); #expect(took < .seconds(1), "\(took)")
    }
    /// Runs joined by a version that kept no stops.
    @Test func stopsFromBeforeTheUpdateAreFound() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z"), notice("2026-05-01T10:05:00Z")]); try await m.count(); _ = try await m.facts(); let was = try await stops(m); #expect(was.count == 1)
        try await m.context.db.run("DELETE FROM limit_stop"); try await m.context.db.run("DELETE FROM kv WHERE k='run_stops'"); try await m.context.db.run("DELETE FROM run_dirty")
        try await m.context.db.transaction { try RunTables.prepare($0) }; #expect(try await m.context.db.run("SELECT run FROM run_dirty").count == 1)
        _ = await m.engine.joinRuns(nil, deadline: 20); #expect(try await stops(m).map(\.at) == was.map(\.at))
        try await m.context.db.transaction { try RunTables.prepare($0) }; #expect(try await m.context.db.run("SELECT run FROM run_dirty").isEmpty, "only once")
    }
    @Test func aStateSavedBeforeStopsWereKeptStillKnowsItsLastOne() {
        var t = RunTally(); t.stop = .limit; t.stopAt = 100; #expect(t.outcome.stops == [[100]]); t.end(.open, nil); t.wentOn(900); t.end(.finished, 900); #expect(t.outcome.stops == [[100, 900]] && t.stop == .finished)
        t.end(.limit, 1000); t.end(.limit, 1010); #expect(t.outcome.stops == [[100, 900], [1000]])
    }
}
