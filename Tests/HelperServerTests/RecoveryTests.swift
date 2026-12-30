import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

/// While something has gone wrong an answer says what is not known.
@Suite struct RecoveryAnswerTests {
    /// The helper ended three times in a row, so the part that reads chats stays off for a quarter of an hour. What agents write meanwhile is in no index:
    /// "nothing found" is then not the whole answer, neither here nor for another Mac that asks.
    @Test func nothingFoundIsNotTheWholeAnswerWhileChatsStayUnread() async throws {
        let r = try await PastWorkTests.rig(PastWorkTests.Index("pro", [])) { q in Answer(req: q.id, text: "", data: Wire.value(PastAnswer(chats: []))) }; defer { r.done() }
        let file = r.folder.appending(path: "start"); for _ in 0..<3 { StartLog.open(file).begin(.chats) }
        let starts = StartLog.open(file), s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: starts); defer { s.stop() }
        s.every("index", 1) { .well }; await s.round()
        #expect(await r.hub.me().still?.contains(StandsStill(part: "chats", off: true)) == true)
        for verb in ["before", "find"] { let a = await r.ask(verb, ["q": "signing"]); #expect(a.outcome == .partial, "\(verb) says it is all: \(a.text)") }
        starts.turnOn(); await s.round()
        for verb in ["before", "find"] { let a = await r.ask(verb, ["q": "signing"]); #expect(a.outcome == .complete, "\(verb): \(a.text)") }
    }
}
