import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

/// Made-up runs. `look` with done, tokens and circles: the project’s own notes, points 1 to 3.
struct LookTests {
    static let now = Date()
    static func run(_ i: Int, hoursAgo: Double = 10, _ change: (inout RunFact) -> Void = { _ in }) -> RunFact {
        MadeUp.run(i) { r in r.started = now.addingTimeInterval(-hoursAgo * 3600); r.ended = r.started!.addingTimeInterval(600); r.lastRequest = r.ended; r.ownerPrompts = 1; r.tools = RunTools(used: 10, failed: 0); change(&r) }
    }
    static func sub(_ i: Int, of parent: String, tokens: Int = 10, _ change: (inout RunFact) -> Void = { _ in }) -> RunFact { run(i) { $0.parent = parent; $0.tokens = RunTokens(input: tokens); $0.ownerPrompts = nil; $0.tools = nil; change(&$0) } }
    func rig(_ m: any FactSource) async throws -> Rig { let r = try await Rig(); await r.fill(); r.server.router.factPlace.source = m; return r }
    func look(_ r: Rig, _ q: String, _ args: Args = [:]) async throws -> (a: Answer, look: LookAnswer) { let a = await r.ask("look", ["question": .string(q)].merging(args) { $1 }); #expect(a.error == nil, "\(a.text)"); return (a, try Wire.decode(LookAnswer.self, from: #require(a.data))) }
    func one(_ all: [RunFact], _ q: LookQuestion = .done) -> LookAnswer { var t = LookTally(from: Self.now.addingTimeInterval(-7 * 86400), to: Self.now, zone: .gmt, now: Self.now); for r in all { t.add(r) }; return t.whole(.init(), project: nil).answering(q) }

    // MARK: What came of it
    @Test func everyOutcomeInItsOrder() {
        func o(_ stop: RunStop, claim: String? = nil, verdict: String? = nil) -> LookOutcome { LookTally.outcome(Self.run(1) { $0.stop = stop; $0.claim = claim; $0.verdict = verdict }) }
        // The person's word comes before the agent's, and that before the record's.
        #expect(o(.finished, claim: "done", verdict: "wasted") == .done); #expect(o(.error, claim: "failed", verdict: "good") == .failed); #expect(o(.limit, verdict: "fixed") == .limit); #expect(o(.error, claim: "done") == .done)
        #expect(o(.finished, claim: "failed") == .failed); #expect(o(.error) == .failed); #expect(o(.error, claim: "needs-owner") == .failed); #expect(o(.limit) == .limit); #expect(o(.limit, claim: "needs-owner") == .limit); #expect(o(.finished, claim: "needs-owner") == .waiting)
        #expect(o(.finished) == .ended); #expect(o(.open) == .open && o(.interrupted) == .open && o(.unknown) == .open)
    }
    @Test func everyChatIsInOnePartAndTheTokensAddUp() async throws {
        let ends: [(RunStop, String?, String?)] = [(.finished, "done", nil), (.finished, nil, nil), (.finished, nil, "wasted"), (.error, nil, nil), (.limit, nil, nil), (.finished, "needs-owner", nil), (.open, nil, nil), (.finished, nil, "good")]
        var all = ends.enumerated().map { i, e in Self.run(i) { $0.stop = e.0; $0.claim = e.1; $0.verdict = e.2; $0.project = i < 5 ? "alpha" : "beta" } }; all.append(Self.sub(50, of: "run-0", tokens: 40)); all.append(Self.sub(51, of: "elsewhere", tokens: 7) { $0.claim = "failed"; $0.stop = .finished; $0.project = "gamma" })
        let r = try await rig(MadeUp(all)); defer { r.done() }; let (a, l) = try await look(r, "done"); #expect(l.chats == 8 && l.subagents == 2 && l.tokens == 847 && l.notCounted == 0)
        let p = try #require(l.parts); #expect(p.map(\.outcome) == LookOutcome.allCases && p.map(\.chats) == [1, 1, 1, 1, 3, 1] && p.reduce(0) { $0 + $1.chats } == l.chats && p.compactMap(\.tokens).reduce(0, +) == l.tokens)
        #expect(p[0].tokens == 140, "the sub-agent goes with its chat"); #expect(p[1].tokens == 107, "a sub-agent without its chat counts by its own record, and is no chat")
        let j = try #require(l.projects); #expect(j.map(\.id) == ["alpha", "beta", "gamma"] && j[0].chats == 5 && j[0].subagents == 1 && j[0].tokens == 540 && j[2].chats == 0 && j[2].subagents == 1 && j[2].runs.isEmpty && j[0].days == 1 && l.projectsLeftOut == 0)
        #expect(j[0].runs.first == "pro/run-0" && j[0].parts.reduce(0) { $0 + $1.chats } == 5); #expect(a.outcome == .complete && a.text.hasPrefix("1 of 8 chats done") && a.next.first?.hasPrefix("MacAgentHelper review tokens --range 7d") == true, "\(a.text) \(a.next)")
    }
    @Test func aSubAgentBeforeItsChatInThePagesIsStillJoined() {
        let l = one([Self.sub(1, of: "pro/run-9", tokens: 5), Self.run(9), Self.sub(2, of: "run-1", tokens: 6) { $0.chat = "run-9" }]); #expect(l.chats == 1 && l.subagents == 2 && l.tokens == 111 && l.projects?.count == 1 && l.projects?[0].subagents == 2)
    }
    @Test func aChatOnTwoMacsKeepsItsOwnSubAgents() {
        let l = one([Self.run(1), Self.run(1) { $0.mac = "mini"; $0.project = "beta" }, Self.sub(2, of: "run-1", tokens: 30) { $0.mac = "mini" }]); #expect(l.chats == 2 && l.projects?.first { $0.id == "beta" }?.tokens == 130 && l.projects?.first { $0.id == "alpha" }?.tokens == 100)
    }
    /// A chat that began last month counts whole: the sub-agents it had then are asked for by the chat.
    @Test func subAgentsFromBeforeThePeriodCountToo() async throws {
        final class Early: FactSource, @unchecked Sendable { let made: MadeUp; let early: [RunFact]; var asked: [RunQuery] = []; init(_ m: MadeUp, _ e: [RunFact]) { made = m; early = e }
            func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage { asked.append(q); return q.parent == nil ? try await made.runs(q, titles: titles) : RunFactPage(runs: early) }
            func periods(from: Date, to: Date) async throws -> [LimitPeriod]? { nil }
            func specs() async throws -> [MacSpec]? { nil } }
        let s = Early(MadeUp([Self.run(1, hoursAgo: 900) { $0.subagents = 2; $0.lastRequest = Self.now }, Self.sub(2, of: "run-1", tokens: 5)]), [Self.sub(2, of: "run-1", tokens: 5), Self.sub(3, of: "run-1", tokens: 1000)]), r = try await rig(s); defer { r.done() }
        let (a, l) = try await look(r, "tokens"); #expect(l.tokens == 1105 && l.subagents == 2 && l.notCounted == 0 && s.asked.count == 2 && s.asked[1].parent == "run-1" && s.asked[1].mac == "pro" && a.outcome == .complete)
        #expect(one([Self.run(1) { $0.subagents = 3 }]).notCounted == 3, "known of, and not found")
    }

    // MARK: Round in circles
    @Test func twoSignsMakeACircleAndOneDoesNot() {
        var all = (0..<6).map { Self.run($0, hoursAgo: 100 + Double($0) * 5) { $0.claim = "done"; $0.ownerPrompts = 2 } }
        all.append(Self.run(10, hoursAgo: 50) { $0.tools = RunTools(used: 20, failed: 5); $0.ownerPrompts = 6 })                                        // tools, prompts
        all.append(Self.run(11, hoursAgo: 40) { $0.stop = .error; $0.project = "beta"; $0.tools = RunTools(used: 10, failed: 6) }); all.append(Self.run(12, hoursAgo: 39) { $0.project = "beta" })   // failed and tried again are one sign, the tools another
        all.append(Self.run(17, hoursAgo: 40) { $0.stop = .error; $0.project = "gamma" }); all.append(Self.run(18, hoursAgo: 39) { $0.project = "gamma" })   // one error, and the next chat: no circle
        all.append(Self.run(13, hoursAgo: 30) { $0.tools = RunTools(used: 21, failed: 5); $0.verdict = "wasted" })                                       // under a quarter, an old rating does not count
        all.append(Self.run(14, hoursAgo: 20) { $0.stop = .limit; $0.ownerPrompts = 9 }); all.append(Self.run(15, hoursAgo: 19) { $0.stop = .interrupted; $0.ownerPrompts = 9 })      // a limit or a stop by hand is no sign
        all.append(Self.run(16, hoursAgo: 0.2) { $0.stop = .open; $0.claim = "failed"; $0.verdict = "wasted" })                                          // still at work
        let l = one(all, .circles); #expect(l.circles?.map(\.id) == ["pro/run-10", "pro/run-11"] && l.circlesTotal == 2, "\(l.circles ?? [])")
        #expect(l.circles?[0].signs == [.init(.tools, count: 5, of: 20), .init(.prompts, count: 6, of: 2)] && l.circles?[1].signs == [.init(.tools, count: 6, of: 10), .init(.again, count: 1), .init(.failed)])
        #expect(l.smoothTotal == 6 && l.smooth?.allSatisfy { $0.signs.isEmpty } == true)
    }
    @Test func filesAreNeverAddedUp() {
        let l = one([Self.run(1) { $0.tools = RunTools(used: 1, failed: 0, filesChanged: 4) }, Self.run(2) { $0.tools = RunTools(used: 1, failed: 0, filesChanged: 7) }, Self.sub(3, of: "run-2") { $0.tools = RunTools(used: 1, failed: 0, filesChanged: 2) }])
        #expect(l.projects?[0].filesChanged == 7, "the same file can be in all three, so seven is all that is certain")
    }
    @Test func manyPromptsAreMeasuredByTheMiddle() {
        func signs(_ p: Int, _ others: Int) -> [LookSign] { one((0..<9).map { Self.run($0, hoursAgo: 100) { $0.ownerPrompts = others; $0.project = nil } } + [Self.run(20) { $0.ownerPrompts = p; $0.claim = "failed" }], .circles).circles?.first?.signs ?? [] }
        #expect(signs(6, 3).count == 2 && signs(5, 1).isEmpty && signs(6, 4).isEmpty)
    }
    @Test func anotherTryIsWithinTwoHoursInTheSameProject() {
        func circled(_ hours: Double, _ project: String?) -> Bool { one([Self.run(1, hoursAgo: 20) { $0.claim = "failed"; $0.tools = RunTools(used: 10, failed: 5) }, Self.run(2, hoursAgo: 20 - 1.0 / 6 - hours) { $0.project = project }]).circles?.first?.signs.contains { $0.kind == .again } == true }
        #expect(circled(1.9, "alpha") && !circled(2.1, "alpha") && !circled(1, "beta") && !circled(1, nil))
        #expect(one([Self.run(1, hoursAgo: 20) { $0.project = nil; $0.claim = "failed"; $0.tools = RunTools(used: 10, failed: 5) }, Self.run(2, hoursAgo: 19) { $0.project = nil }]).circles?.first?.signs.contains { $0.kind == .again } == false, "no project known is not one project")
    }
    @Test func theMostTellingComeFirstAndOnlyTwelve() {
        let all = (0..<30).map { i in Self.run(i, hoursAgo: 100) { $0.tools = RunTools(used: 10, failed: 5); $0.claim = "failed"; $0.project = "p\(i)"; $0.tokens = RunTokens(input: i); if i == 3 { $0.ownerPrompts = 100 } } }, l = one(all, .circles)
        #expect(l.circles?.count == 12 && l.circlesTotal == 30 && l.circles?.first?.id == "pro/run-3" && l.circles?[1].id == "pro/run-29"); #expect(l.projects?.count == 12 && l.projectsLeftOut == 18)
    }

    // MARK: What is not known
    @Test func unknownIsNeverZero() async throws {
        let bare = Self.run(1) { $0.tokens = nil; $0.activeSeconds = nil; $0.tools = nil; $0.project = nil; $0.models = []; $0.ownerPrompts = nil; $0.claim = "done" }
        let r = try await rig(MadeUp([bare])); defer { r.done() }; let (a, l) = try await look(r, "tokens"); #expect(l.tokens == nil && l.notCounted == 1 && l.parts?[0].tokens == nil && a.outcome == .partial && a.text.hasPrefix("Tokens are not known for 1 run."), "\(a.text)")
        let p = try #require(l.projects?.first); #expect(p.id == "" && p.tokens == nil && p.activeSeconds == nil && p.filesChanged == nil && p.filesKnown == 0 && p.models.isEmpty && l.smoothTotal == 0)
    }
    @Test func aMacThatSentNothingIsSaidFirst() async throws {
        let m = MadeUp([Self.run(1)], coverage: .init(macs: [.init(mac: "pro", title: "Pro", to: Date(), complete: true)])), r = try await rig(m); defer { r.done() }
        for q in ["done", "tokens", "circles"] { let (a, l) = try await look(r, q); #expect(a.outcome == .partial && a.text.hasPrefix("Not complete: \"Mini\" sent nothing.") && l.coverage.macs.contains { $0.mac == "mini" && $0.to == nil }, "\(a.text)") }
    }
    @Test func nothingInThatTime() async throws {
        let r = try await rig(MadeUp()); defer { r.done() }; for q in ["done", "tokens", "circles"] { let (a, l) = try await look(r, q); #expect(l.chats == 0 && l.tokens == nil && l.parts == [] && l.projects == [] && l.circles == [] && a.outcome == .complete && a.text.hasPrefix("No chats recorded"), "\(a.text)") }
    }

    // MARK: Asking
    @Test func theThreeQuestionsShareOneWalkUntilSomethingChanges() async throws {
        let m = MadeUp([Self.run(1), Self.run(2) { $0.project = "beta" }]), r = try await rig(m); defer { r.done() }
        for q in ["done", "tokens", "circles", "done"] { _ = try await look(r, q) }; #expect(m.asked.count == 1 && m.asked[0].subagents)
        let (_, one) = try await look(r, "done", ["project": "beta"]); #expect(one.chats == 1 && one.project == "beta" && m.asked.count == 2 && m.asked[1].project == "beta"); _ = try await look(r, "done", ["range": "30d"]); #expect(m.asked.count == 3)
        try await r.ctx.db.set("records.change", "cleared"); _ = try await look(r, "done"); #expect(m.asked.count == 4)
    }
    /// The chats are still being read: the next question gets what has been counted since.
    @Test func anAnswerFromAHalfReadRecordIsNotKept() async throws {
        let m = MadeUp(coverage: .init(macs: [.init(mac: "pro", title: "Pro", to: nil, complete: false), .init(mac: "mini", title: "Mini", to: Date(), complete: true)])), r = try await rig(m); defer { r.done() }
        let me = await r.ctx.config.value.macID, (a, l) = try await look(r, "done"); #expect(l.chats == 0 && a.outcome == .partial && !l.isSettled); if me == "pro" { #expect(a.text.hasPrefix(Say.stillReading), "\(a.text)") }
        m.all = [Self.run(1)]; try await Task.sleep(for: .seconds(LookKept.soon + 0.3)); #expect(try await look(r, "done").look.chats == 1)
    }
    @Test func aWrongQuestionIsRefused() async throws {
        let r = try await rig(MadeUp()); defer { r.done() }; #expect(await r.ask("look").error?.code == .usage); #expect(await r.ask("look", ["question": "best"]).error?.code == .usage); #expect(await r.ask("look", ["question": "done", "range": "9y"]).error?.code == .usage); #expect(await r.ask("look", ["question": "done", "zone": "Nowhere"]).error?.code == .usage)
    }
    @Test func nothingPrivateComesOut() async throws {
        let bad = Self.run(1) { $0.project = "/Users/person/Secret plan/alpha"; $0.app = "person@example.com"; $0.models = [RunModel(id: "/Users/person/model", requests: 1, tokens: 1)]; $0.claim = "failed"; $0.verdict = "wasted" }
        let r = try await rig(MadeUp([bad])); defer { r.done() }
        for q in ["done", "tokens", "circles"] { let s = String(decoding: try await r.ask("look", ["question": .string(q)], as: Rig.app).written(), as: UTF8.self); #expect(!s.contains("/Users") && !s.contains("Secret plan") && !s.contains("example.com") && !s.contains("Title of") && s.contains("alpha"), "\(s)") }
    }
    @Test(arguments: [("7d", 1.0), ("90d", 5.0)]) func fiveThousandRunsAreQuick(_ range: String, _ most: Double) async throws {
        let all = (0..<5000).map { i in i % 3 == 0 ? Self.sub(i, of: "run-\(i + 1)") : Self.run(i, hoursAgo: Double(i % 160)) { $0.project = "p\(i % 40)"; $0.stop = [.finished, .error, .limit, .interrupted][i % 4]; $0.claim = i % 5 == 0 ? "done" : nil } }
        let r = try await rig(MadeUp(all)); defer { r.done() }; let t = ContinuousClock.now, l = try await look(r, "done", ["range": .string(range)]).look, took = ContinuousClock.now - t
        #expect(l.chats + l.subagents == 5000); #expect(took < .seconds(most), "\(took)")
    }
}
