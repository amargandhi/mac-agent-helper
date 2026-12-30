import CryptoKit
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct JobEvidenceTests {
    private let start = "2026-05-01T10:00:00Z", later = "2026-05-01T10:04:00Z"
    private let first = "0b6f1c1e-0000-4000-8000-0000000000a1", second = "0b6f1c1e-0000-4000-8000-0000000000b2"
    private var call: Int { Int(at(later).timeIntervalSince1970 * 1000) * 8 }
    private func quoted(_ text: String) -> String { String(decoding: try! JSONEncoder().encode(text), as: UTF8.self) }
    private func ask(_ id: String, _ command: String, chat: String = "s1", agent: String? = nil, time: String? = nil) -> String {
        let side = agent.map { #""isSidechain":true,"agentId":"\#($0)","# } ?? ""
        return #"{"type":"assistant","sessionId":"\#(chat)",\#(side)"gitBranch":"topic","timestamp":"\#(time ?? start)","message":{"id":"m\#(id)","role":"assistant","model":"amber","stop_reason":"tool_use","usage":{"input_tokens":12,"output_tokens":5},"content":[{"type":"tool_use","name":"Bash","id":"\#(id)","input":{"command":\#(quoted(command))}}]}}"#
    }
    private func back(_ id: String, _ output: String, bad: Bool = false, chat: String = "s1") -> String {
        #"{"type":"user","sessionId":"\#(chat)","timestamp":"\#(later)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":\#(quoted(output)),"is_error":\#(bad)}]}}"#
    }
    private func step(_ payload: String) -> String { #"{"timestamp":"\#(later)","type":"response_item","payload":{\#(payload)}}"# }
    private func item(_ script: String, _ output: String, code: Int = 0) -> String {
        #"{"timestamp":"\#(later)","type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","command":["/bin/zsh","-lc",\#(quoted(script))],"aggregated_output":\#(quoted(output)),"exit_code":\#(code),"status":"completed"}}}"#
    }

    private func parser(_ path: String = "a.jsonl") -> UsageParser {
        UsageParser(state: UsageState(tally: RunTally(whole: true)), path: path, places: UsagePlaces(home: "/made-up"))
    }
    private func read(_ lines: [String], _ parser: inout UsageParser) {
        var bytes = Array((lines.joined(separator: "\n") + "\n").utf8)
        bytes.withUnsafeMutableBufferPointer { buf in
            let p = buf.baseAddress!; var from = 0
            while let l = parser.next(UnsafePointer(p), from: from, buf.count), let e = l.end {
                if let b = UsageBytes.scrub(p + l.start, e - l.start) { parser.line(b) }
                from = e + 1
            }
        }
    }

    @Test func appendAndReread() async throws {
        let m = try await UsageMac(), db = m.context.db
        let key = "sk-ant-madeup0123456789", rule = "Keep this private " + key
        let attachment = #"{"type":"attachment","sessionId":"s1","timestamp":"\#(later)","attachment":{"type":"instructions","files":[{"type":"Project","path":"/private/example.md","content":"\#(rule)"}]}}"#
        let lines = [ask("a", "pytest /private/example.py --value " + key), ask("b", "git commit -m 'add test'"), attachment, attachment]
        let answers = [back("a", "unpublished output " + key + "\n10 passed in 0.1s"), back("b", "[topic 1A2b3c4] unpublished subject\n 1 file changed, 1 insertion(+)")]
        try m.write(lines); try await m.count()
        func mark() async throws -> UsageState {
            let rows = try await db.run("SELECT CAST(mark AS TEXT) m FROM usage_file")
            let text = try #require(rows.first?["m"]?.string)
            #expect(!text.contains(key) && !text.contains("private") && !text.contains("pytest") && !text.contains("unpublished"))
            return try JSONDecoder().decode(UsageMark.self, from: Data(text.utf8)).state
        }
        var before = try await mark()
        #expect(before.job?.open?.count == 2)
        try m.append(answers.joined(separator: "\n") + "\n"); try await m.count()
        var after = try await mark()
        #expect(after.job?.open == nil && after.job?.calls == call)
        before.job = nil; after.job = nil
        #expect(before == after && before.tally?.outcome == after.tally?.outcome)
        let total = try await m.report().total.tokens
        #expect(total.input == 24 && total.output == 10)
        // A new reading of the same commands numbers the same rows.
        try m.write(lines + answers, "again.jsonl"); try await m.count()
        for table in JobTables.names {
            let rows = try await db.run("SELECT * FROM \(table)")
            #expect(rows.count == 1)
            for row in rows { for value in row.values {
                let word: String
                if case .blob(let bytes) = value { word = String(decoding: bytes, as: UTF8.self) } else { word = value.string ?? "" }
                #expect(![key, "example.", "/private", "pytest", "git commit", "unpublished", "passed in"].contains(where: { word.contains($0) }))
            } }
        }
        let starts = try await db.run("SELECT * FROM job_start"), tests = try await db.run("SELECT * FROM job_test")
        #expect(starts.first?["branch"]?.string == "topic")
        #expect(tests.first?["call"]?.int == Int64(call) && tests.first?["passed"]?.int == 10)
        let commits = try await db.run("SELECT * FROM job_commit"), rules = try await db.run("SELECT * FROM job_rules")
        #expect(commits.first?["sha"]?.string == "1a2b3c4" && commits.first?["files"]?.int == 1)
        #expect(commits.first?["added"]?.int == 1 && commits.first?["removed"]?.int == 0)
        guard case .blob(let hash)? = rules.first?["hash"] else { Issue.record("Missing rule fingerprint."); return }
        #expect(hash == Data(SHA256.hash(data: Data(rule.utf8)).prefix(16)))
    }

    @Test func aWholeReadingPutsTheNumbersOfAnOlderChatRight() async throws {
        let m = try await UsageMac(), db = m.context.db
        let middle = "2026-05-01T10:02:00Z"
        let firstHalf = [ask("a", "pytest"), back("a", "2 passed in 1s").replacingOccurrences(of: later, with: start),
                         ask("b", "pytest"), back("b", "Exit code 1\n1 failed in 1s", bad: true).replacingOccurrences(of: later, with: middle)]
        let rest = [ask("c", "pytest", time: later), back("c", "7 passed in 1s"),
                    ask("d", "swift test", time: later), back("d", "Test run with 9 tests passed after 1 second.")]
        try m.write(firstHalf); try await m.count()
        // The old helper counted the first two commands but left no card or test number.
        try await db.run("DELETE FROM job_test"); try await db.run("DELETE FROM job_start")
        try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.job') AS BLOB)")
        try m.append(rest.joined(separator: "\n") + "\n"); try await m.count()
        let tail = try await db.run("SELECT * FROM job_test ORDER BY call")
        let numbers = [Int64(call), Int64(call + 1)]
        #expect(tail.compactMap { $0["call"]?.int } == numbers)
        #expect(tail.compactMap { $0["ran"]?.int } == [7, 9])
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)
        // A whole reading must fill the earlier gap without doubling the two answers at the same time.
        try await db.run("INSERT INTO run_again SELECT path,modified FROM usage_file")
        try await m.count()
        let all = try await db.run("SELECT * FROM job_test ORDER BY call")
        let earlier = [start, middle].map { Int64(at($0).timeIntervalSince1970 * 1000) * 8 }
        #expect(all.compactMap { $0["call"]?.int } == earlier + numbers)
        #expect(all.compactMap { $0["ran"]?.int } == [2, 1, 7, 9])
        #expect(all.compactMap { $0["result"]?.int } == [1, 2, 1, 1])
        #expect(all.compactMap { $0["family"]?.int } == [3, 3, 3, 1])
        #expect(all.compactMap { $0["at"]?.double } == [start, middle, later, later].map { at($0).timeIntervalSince1970 })
        #expect(try await db.run("SELECT json_extract(CAST(mark AS TEXT),'$.state.job.calls') n FROM usage_file").first?["n"]?.int == Int64(call + 1))
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)
    }

    @Test func openingTheCardAndCountingAgainReadNoMoreBytes() async throws {
        let m = try await UsageMac(), db = m.context.db, counter = await m.engine.usageCounter()
        let text = [ask("a", "pytest"), back("a", "3 passed in 1s")].joined(separator: "\n") + "\n"
        try m.write([text], end: ""); try await m.count()
        let bytes = await counter.bytesRead
        #expect(bytes == Int64(text.utf8.count))
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)
        await m.engine.joinRuns(nil, deadline: 20)
        #expect(try await m.engine.jobCard("s1")?.tests.first?.passed == 3)
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)
        try await m.count()
        #expect(await counter.bytesRead == bytes)
        #expect(try await db.run("SELECT * FROM run_again").isEmpty)
    }

    @Test func cardOnlyLinesLeaveTheReadingAlone() {
        var p = parser(), q = parser()
        let a = ask("t", "swift test")
        let files = #"{"type":"attachment","sessionId":"s1","timestamp":"\#(later)","attachment":{"type":"instructions","files":[{"type":"User","content":"one"},{"type":"AutoMem","content":"two"},{"type":"Local","content":"three"}]}}"#
        read([a, files, files, back("t", "Test run with 2 tests passed after 1 second.")], &p); read([a], &q)
        let found = p.takeJob()
        #expect(found.rules.map(\.kind) == [.user, .memory, .other] && found.tests.first?.passed == 2)
        p.state.job = nil; q.state.job = nil
        #expect(p.state == q.state && p.items.mapValues(\.tokens) == q.items.mapValues(\.tokens))
        let skill = #"{"type":"user","isMeta":true,"sessionId":"s1","timestamp":"\#(later)","message":{"content":[{"type":"text","text":"Base directory for this skill: /private/tools/Check\nWords"}]}}"#
        read([skill, skill], &p)
        let skills = p.takeJob()
        #expect(skills.rules.map(\.name) == ["Check"])
    }

    @Test func waitingHasABoundAndAnAnswerHasAnOwner() {
        var p = parser()
        read((0...8).map { ask("c\($0)", "pytest") }, &p)
        #expect(p.state.job?.open?.count == 8 && p.job.flags.contains(.lostTest))
        read([back("c0", "99 passed in 1s"), back("c1", "11 passed in 1s", chat: "another"),
              back("c1", "running in background with ID 3"), back("c2", "Exit code 1\n2 failed in 1s", bad: true)], &p)
        #expect(p.job.tests.map(\.result) == [.unknown, .failed])
        #expect(p.job.tests.map(\.call) == [call, call + 1] && p.tally.failed == 1)
        var q = parser()
        read([ask("a", "git commit"), back("a", "quiet")], &q)
        #expect(q.job.flags.contains(.lostCommit) && q.state.job == nil)
    }

    @Test func copiesHelpersAndClearedLines() {
        var p = parser(second + ".jsonl")
        read([ask("a", "swift test", chat: first), ask("b", "pytest", chat: second, time: later)], &p)
        let own = p.takeJob()
        #expect(own.start?.at == at(later).timeIntervalSince1970 && own.run == second && own.parent == nil)
        #expect(p.state.job?.open?.map(\.id) == ["b"])
        var q = parser(first + "/subagents/agent-h1.jsonl")
        read([ask("a", "swift test", chat: first), ask("b", "pytest", chat: first, agent: "h1")], &q)
        let sub = q.takeJob()
        #expect(sub.run == "h1" && sub.parent == first && q.state.job?.open?.map(\.id) == ["b"])
        var cleared = parser(); cleared.gone = at(start).timeIntervalSince1970
        read([ask("x", "pytest")], &cleared)
        let empty = cleared.takeJob()
        #expect(empty == JobEvidence() && cleared.state.job == nil)
        read([ask("y", "pytest", time: later), back("x", "9 passed in 1s"), back("y", "2 passed in 1s")], &cleared)
        #expect(cleared.job.start == nil)
        #expect(cleared.job.tests.map(\.ran) == [2])
    }

    @Test func codexStepsAndRules() {
        var p = parser(), baseline = parser()
        let head = String(repeating: "ab", count: 32)
        let firstLine = #"{"timestamp":"\#(start)","type":"session_meta","payload":{"id":"c1","cwd":"/work/a","git":{"commit_hash":"\#(head)","branch":"next"}}}"#
        let rules = step(##""type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions for /work/a\nplease"}]"##)
        read([firstLine, rules, rules], &p); read([firstLine], &baseline)
        var state = p.state; state.job = nil
        #expect(state == baseline.state)
        let long = String(repeating: "z", count: 50000)
        read([meta("other", later), item("cat test.sh", "10 passed in 1s"), item("grep test", "3 passed in 1s"),
              item("swift test", "3 passed in 1s"), item("tools/test.sh", "nothing"),
              item("cargo test", long + "\ntest result: ok. 1 passed; 0 failed; 0 ignored; ..."),
              item("git commit", "[next 12aBC89] title\n note\n 3 files changed, 10 insertions(+), 2 deletions(-)\n" + long + "\n[next abcdef1] second")], &p)
        let e = p.takeJob()
        #expect(e.start?.head == head && e.start?.branch == "next" && e.folder == "/work/a" && e.flags.contains(.told))
        #expect(e.rules.map(\.kind) == [.agents])
        #expect(e.tests.count == 2 && e.tests.first?.ran == nil && e.tests.last?.ran == 1 && e.flags.contains(.lostTest))
        #expect(e.commits.map(\.sha) == ["12abc89", "abcdef1"] && e.commits.first?.removed == 2 && e.commits.last?.files == nil)
    }

    @Test func olderCodexFollowsTheSession() throws {
        var p = parser()
        read([meta("c1", start), step(#""type":"function_call","name":"exec_command","call_id":"a","arguments":"{\"cmd\":\"python -m pytest\"}""#),
              step(#""type":"function_call_output","call_id":"a","output":"Process running with session ID 321\nOutput:\n""#)], &p)
        #expect(p.state.job?.open?.first?.session == 321 && p.job.tests.isEmpty)
        var all = p.takeJob()
        p.state = try JSONDecoder().decode(UsageState.self, from: JSONEncoder().encode(p.state))
        read([step(#""type":"function_call","name":"write_stdin","call_id":"b","arguments":"{\"session_id\":321}""#),
              step(#""type":"function_call_output","call_id":"b","output":"Process exited with code 0\nOutput:\n10 passed in 0.1s""#),
              step(#""type":"custom_tool_call","call_id":"c","input":"go test ./...""#),
              step(#""type":"custom_tool_call_output","call_id":"c","output":"Exit code: 1\nOutput:\nno summary""#)], &p)
        all.add(p.takeJob())
        #expect(all.run == "c1" && all.tests.map(\.call) == [call, call + 1] && all.tests.map(\.result) == [.passed, .failed])
        #expect(all.tests.first?.ran == 10 && p.state.job?.open == nil)
    }

    private func codex(_ script: String, _ output: String = "", _ code: Int = 0) -> JobEvidence.Test? {
        var p = parser()
        read([meta("c1", start), item(script, output, code: code)], &p)
        return p.job.tests.first
    }

    @Test func whatTheExitProves() {
        for script in ["swift test 2>&1 | tail -3", "xcodebuild test | tail", "npm test || true", "swift test; echo done",
                       "swift test & wait", "swift test && echo done", "echo done\nswift test", "swift test\necho done", "echo x | cat && swift test"] {
            #expect(codex(script)?.result == .unknown)
            #expect(codex(script, "", 1)?.result == .unknown)
        }
        for script in ["swift test", "cd DIR && swift test", "pushd DIR && export X=yes && X=yes && set -e && swift test",
                       "swift test 2>&1", "swift test &> log", "swift test >&2", "swift test > log"] {
            #expect(codex(script)?.result == .passed)
            #expect(codex(script, "", 1)?.result == .failed)
        }
        let build = "swift build && swift test", pass = "Test run with 3 tests passed after 1 second."
        #expect(codex(build)?.result == .passed)
        #expect(codex(build, "", 1)?.result == .unknown)
        #expect(codex(build, pass, 1)?.passed == 3)
        #expect(codex("swift test 2>&1 | tail -3", pass)?.passed == 3)
        let fail = "Test a() failed after 0.1 seconds.\nTest run with 3 tests failed after 1 second with 2 issues."
        let piped = codex("swift test 2>&1 | tail -3", fail)
        #expect(piped?.result == .failed && piped?.ran == 3 && piped?.passed == nil && piped?.failed == nil)
        for t in [codex(build, fail), codex("swift test", fail), codex("swift test", pass, 1)] {
            #expect(t?.result == .unknown && t?.ran == nil && t?.failed == nil)
        }
        for line in ["** TEST FAILED **", "** TEST SUCCEEDED **", "error: test failed"] {
            let script = line.hasPrefix("error") ? "cargo test | tail" : "xcodebuild test | tail"
            let t = codex(script, line)
            #expect(t?.result == (line.contains("SUCCEEDED") ? .passed : .failed) && t?.ran == nil)
            #expect(codex(script, "I saw " + line)?.result == .unknown)
        }
    }

    @Test func repeatedAndMixedRuns() {
        let both = "swift test --filter A; swift test --filter B", mixed = "swift test; pytest"
        let a = "Test a() failed after 0.1 seconds.\nTest run with 2 tests failed after 1 second with 2 issues."
        let b = "Test run with 3 tests passed after 1 second."
        let t = codex(both, a + "\n" + b)
        #expect(t?.result == .failed && t?.ran == 5 && t?.passed == 4 && t?.failed == 1)
        let partial = codex(both, a), other = codex(both, b)
        #expect(partial?.result == .failed && partial?.ran == nil && partial?.passed == nil)
        #expect(other?.result == .unknown && other?.ran == nil)
        let pair = codex(mixed, a + "\n3 passed in 0.1s"), empty = codex(mixed)
        #expect(pair?.family == .other && pair?.result == .failed && pair?.ran == 5 && pair?.failed == 1)
        #expect(empty?.family == .other && empty?.result == .unknown && empty?.ran == nil)
    }

    @Test func refusedCommandsNeverRan() {
        for text in ["The user doesn't want to proceed with this tool use", "Permission to use Bash with command ... has been denied",
                     "Claude requested permissions to use Bash", "This command requires approval", "<tool_use_error>denied",
                     "PreToolUse hook error", "Bash blocked by a hook"] {
            var p = parser()
            read([ask("a", "swift test && git commit"), back("a", text, bad: true)], &p)
            #expect(p.job.tests.isEmpty && p.state.job?.open == nil)
            #expect(p.job.flags.intersection([.lostCommit, .lostTest]).isEmpty)
        }
        var p = parser()
        read([meta("c1", start), item("swift test && git commit", "").replacingOccurrences(of: #""status":"completed""#, with: #""status":"declined""#)], &p)
        #expect(p.job.tests.isEmpty && p.job.flags.intersection([.lostCommit, .lostTest]).isEmpty)
    }

    @Test func unfinishedIsUnknown() {
        for text in ["Command timed out after 30s", "did not complete within its limit", "moved to the background", "running in background with ID 3",
                     "[Request interrupted by user", "Exit code 124", "Exit code 126", "Exit code 127", "Exit code 130", "Exit code 137", "Exit code 143", "no exit code"] {
            var p = parser()
            read([ask("a", "swift test && git commit"), back("a", text, bad: text.hasPrefix("Exit") || text == "no exit code")], &p)
            #expect(p.job.tests.map(\.result) == [.unknown] && p.job.flags.contains([.lostTest, .lostCommit]))
        }
        var p = parser()
        read([ask("a", "pytest"), back("a", "Exit code 1\nno summary", bad: true),
              ask("b", "pytest"), back("b", "other Exit code 1", bad: true)], &p)
        #expect(p.job.tests.map(\.result) == [.failed, .unknown] && p.job.flags.contains(.lostTest))
        var q = parser()
        read([meta("c1", start), item("swift test", "", code: 137), item("swift test", "").replacingOccurrences(of: #""exit_code":0"#, with: #""exit_code":null"#)], &q)
        #expect(q.job.tests.map(\.result) == [.unknown, .unknown] && q.job.flags.contains(.lostTest))
    }

    @Test func copiesInTwoFoldersShareOnlyTheCommonAnswers() async throws {
        let m = try await UsageMac(), db = m.context.db
        let common = [ask("a", "pytest"), back("a", "2 passed in 1s").replacingOccurrences(of: later, with: start)]
        try m.write(common, "one/a.jsonl")
        try m.write(common + [ask("b", "pytest", time: later), back("b", "3 passed in 1s")], "two/a.jsonl")
        try await m.count()
        let rows = try await db.run("SELECT * FROM job_test ORDER BY call")
        #expect(rows.compactMap { $0["ran"]?.int } == [2, 3])
        #expect(rows.last?["call"]?.int == Int64(call))
    }

    @Test func aCopyOnlyChangesTheEvidenceThatDiffers() async throws {
        let m = try await UsageMac(), db = m.context.db
        let lines = [ask("a", "pytest"), back("a", "2 passed in 1s")]
        try m.write(lines); try await m.count()
        // Leave the time alone when everything the test said is already there.
        try await db.run("UPDATE job_test SET at=at+0.0001")
        try m.write(lines, "again.jsonl"); try await m.count()
        let same = try await db.run("SELECT at FROM job_test")
        #expect(same.first?["at"]?.double == at(later).timeIntervalSince1970 + 0.0001)
        try await db.run("UPDATE job_test SET passed=NULL")
        try m.write(lines, "counts.jsonl"); try await m.count()
        let counts = try await db.run("SELECT passed FROM job_test")
        #expect(counts.first?["passed"]?.int == 2)
        try await db.run("UPDATE job_test SET family=0")
        try m.write(lines, "family.jsonl"); try await m.count()
        let family = try await db.run("SELECT family FROM job_test")
        #expect(family.first?["family"]?.int == Int64(JobCard.Family.pytest.rawValue))
    }

    @Test func oneMillisecondHasEightPlaces() {
        var p = parser()
        read([meta("c1", start)] + Array(repeating: item("pytest", ""), count: 9), &p)
        #expect(p.job.tests.map(\.call) == (0..<8).map { call + $0 })
        #expect(p.job.flags.contains(.lostTest))
        var q = parser()
        let undated = item("pytest", "").replacingOccurrences(of: #""timestamp":"\#(later)","#, with: "")
        read([meta("c1", start), undated, undated], &q)
        #expect(q.job.tests.map(\.call) == [0, 1])
    }

    @Test func losingTheMarkBetweenAppendsKeepsEarlierAnswers() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([ask("a", "pytest")]); try await m.count()
        try m.append(back("a", "2 passed in 1s").replacingOccurrences(of: later, with: start) + "\n"); try await m.count()
        try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.job') AS BLOB)")
        try m.append([ask("b", "pytest", time: later), back("b", "3 passed in 1s")].joined(separator: "\n") + "\n"); try await m.count()
        let rows = try await db.run("SELECT * FROM job_test ORDER BY call")
        #expect(rows.compactMap { $0["ran"]?.int } == [2, 3])
        #expect(rows.last?["call"]?.int == Int64(call))
    }
}
