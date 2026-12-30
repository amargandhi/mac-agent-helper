import Foundation
import HelperCore
import Testing
@testable import agentbar

@Suite struct JobCardTests {
    @Test func oneQuestionAndItsHelp() throws {
        let c = try Command.parse(["job-card", "pro/r1", "--json", "--limit", "10"], environment: [:])
        #expect(c.read && c.json && c.request.verb == "job-card" && c.request.args == ["id": "pro/r1", "limit": 10])
        #expect(firstPage.contains("job-card MAC/RUN") && verbPage("job-card")?.contains("job-card pro/r1 --limit 10") == true)
        for a in [[], ["r", "s"], ["r", "--limit", "0"], ["r", "--limit", "201"], ["r", "--limit", "1.5"]] {
            #expect(throws: Failure.self) { try Command.parse(["job-card"] + a, environment: [:]) }
        }
    }
    @Test func outsideWordsStayOnTheirLineAndMissingNumbersStayUnknown() throws {
        var c = JobCard(id: "pro/r1")
        c.start = .init(at: Date(), head: "abcdef1", branch: "main", uncommitted: 0)
        c.words = .init(first: "Check\nthis\u{1b}", last: "Done")
        c.changes = .init(at: Date(), files: 3, added: 2)
        c.commits = [.init(sha: "abcdef2", paths: ["one\nfile"])]
        c.tests = [.init(id: 1, at: nil, family: .swiftTesting, result: .passed)]
        c.testsInAll = 1; c.testsPassed = 1; c.rules = [.init(mark: "ab", kind: .skill, name: "Maps", bytes: 12, at: Date())]; c.gaps = [.shared]
        let cmd = try Command.parse(["job-card", "r1"], environment: [:])
        let text = cmd.run(send: { r, _ in Answer(req: r.id, raw: Wire.bytes(c)) }).human
        for word in ["abcdef1", "main", "uncommitted files 0", "Check this", "Done", "files 3", "removed unknown", "abcdef2", "one file", "Swift Testing", "1 passed", "Maps", "Another agent may have changed the same files."] { #expect(text.contains(word), "Missing \(word)") }
        #expect(!text.contains("\u{1b}") && !text.contains("one\nfile"))
    }
}
