import Testing
@testable import HelperCore
@testable import HelperServer

extension FakeHistory: RunWording { public func runWords(_ run: String) async throws -> RunWords { RunWords(first: "A made-up prompt", last: "A made-up reply") } }

/// The words of a chat are read on the Mac that has it, and never sent to another.
@Suite struct RunWordsRefusedTests {
    @Test func anotherMacNeverGetsTheWordsOfAChat() async throws {
        let r = try await Rig(); defer { r.done() }
        // Here they are there to be read.
        #expect(await r.ask("run-words", ["id": "r1"], as: Rig.app).text.contains("made-up prompt"))
        #expect(await r.ask("run-words", ["id": "r1"], as: Rig.far).error != nil)
        for c in [Caller(agent: "claude", run: "s1", pid: 1, proof: "process", viaPeer: "pro"), Caller(agent: "owner", run: "s9", pid: 1, proof: "owner", viaPeer: "pro", isApp: true)] {
            let a = await r.server.router.answer(Request(verb: "run-words", args: ["id": "r1"], caller: c), peer: Rig.far); #expect(a.error != nil && a.data == nil)
        }
    }
}
