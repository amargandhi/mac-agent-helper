import Foundation
import Testing
import HelperCore
@testable import UsageKit

extension EngineTests {
    @Test(arguments: [false, true])
    func aChatAlreadyAnsweredTheLiveQuestion(counted: Bool) async throws {
        let account = Identity(provider: .codex, email: "test@example.com", organisationID: "one")
        let end = clock.now + 300_000
        let week = LimitWindow(id: "week", title: "Week", usedPercent: 18, resetsAt: end, durationSeconds: 604_800)
        let p = FakeProbe(account, .read([week], source: "test"), slot: "codex:default")
        p.mark("same")
        let (e, c) = try engine([p])
        await round(e)
        let told = Heard()
        await e.whenChecked { told.add(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent ?? -1) }
        try await c.db.run("CREATE TABLE usage_seen_limit(folder TEXT, name TEXT, resets INTEGER, at REAL, body TEXT, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID")
        clock.pass(200)
        if counted {
            try await c.db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)")
            try await c.db.run("INSERT INTO usage_name VALUES(1,'codex'),(2,?)", [.text(account.id)])
            try await c.db.run("CREATE TABLE usage_request(at REAL, chat INTEGER, provider INTEGER, account INTEGER)")
            try await c.db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
            try await c.db.run("INSERT INTO usage_request VALUES(?,1,1,2)", [.real(clock.now.timeIntervalSince1970 - 1)])
        }
        // HistoryKit allows a little clock skew. A future row cannot be consumed or marked as seen ahead of time.
        let body = #"{"primary":{"usedPercent":8,"windowDurationMins":299,"resetsAt":\#(Int(clock.now.timeIntervalSince1970) + 9000)},"secondary":{"usedPercent":19,"windowDurationMins":10079,"resetsAt":\#(Int(end.timeIntervalSince1970))}}"#
        try await c.db.run("INSERT INTO usage_seen_limit VALUES('codex:default','codex',1,?,?)", [.real(clock.now.timeIntervalSince1970 + 10), .text(body)])
        #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 18)
        clock.pass(10)
        #expect(await !e.askUsed())
        #expect(told.all == [8])
        #expect(await !e.askUsed())
        #expect(told.all == [8] && p.asked == 1 && p.looked == 1)
        await e.whenChecked {}
    }
}
