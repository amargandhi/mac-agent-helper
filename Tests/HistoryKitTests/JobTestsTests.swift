import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct JobTestsTests {
    private func check(_ text: String, _ family: JobCard.Family, _ passed: Int, _ failed: Int, _ skipped: Int) {
        let t = JobTests.read(text, family: .other, failed: nil)
        #expect(t?.family == family)
        #expect(t?.ran == passed + failed + skipped)
        #expect(t?.passed == passed && t?.failed == failed && t?.skipped == skipped)
        #expect(t?.result == (failed > 0 ? .failed : .passed))
    }

    @Test func swiftCountsTestsAndNotIssues() {
        let pass = "  \u{1B}[32m✔ Test run with 12 tests in 3 suites passed after 0.5 seconds.\u{1B}[0m"
        let fail = "􁁛 Test run with 12 tests in 3 suites failed after 0.1 seconds with 2 issues."
        let one = "✘ Test rolling() failed after 0.1 seconds with 2 issues.\n"
        let xc = "Executed 10 tests, with 1 test skipped and 2 failures (0 unexpected) in 0.05 seconds."
        check(pass, .swiftTesting, 12, 0, 0)
        check("􀢄 Test run with 1 test passed after 0.1 seconds with 2 known issues.", .swiftTesting, 1, 0, 0)
        check(one + fail, .swiftTesting, 11, 1, 0)
        // The two failures could both belong to the same test.
        let cases = "Test Case '-[A a]' failed (0.1 seconds).\nTest Case '-[A b]' failed (0.1 seconds).\n"
        check(cases + xc + "\n" + xc, .xctest, 7, 2, 1)
        check(cases + xc + "\n" + one + fail, .swiftTesting, 18, 3, 1)
        let missing = JobTests.read(xc + "\n" + xc, family: .swiftTesting, failed: true)
        #expect(missing?.result == .failed && missing?.ran == 10 && missing?.skipped == 1)
        #expect(missing?.failed == nil && missing?.passed == nil)
        check("Executed 0 tests, with 0 failures (0 unexpected) in 0 seconds\n" + pass, .swiftTesting, 12, 0, 0)
        let t = JobTests.read(fail, family: .swiftTesting, failed: true)
        #expect(t?.result == .failed && t?.ran == 12 && t?.failed == nil && t?.passed == nil)
    }

    @Test func pythonRustAndGo() {
        check("==== 3 failed, 10 passed, 2 skipped, 1 error in 0.12s ====", .pytest, 10, 4, 2)
        check("10 passed in 0.12s", .pytest, 10, 0, 0)
        check("test result: ok. 10 passed; 0 failed; 1 ignored; 0 measured\n\ntest result: FAILED. 1 passed; 3 failed; 0 ignored; 0 filtered out", .cargo, 11, 3, 1)
        check("Summary [ 0.1s] 10 tests run: 9 passed, 1 failed, 2 skipped", .cargo, 9, 1, 2)
        let go = "ok  \texample.org/one\t0.32s"
        #expect(JobTests.read(go, family: .go, failed: nil)?.result == .passed)
        let t = JobTests.read(go + "\nFAIL\texample.org/two\t0.21s\n" + go, family: .other, failed: nil)
        #expect(t?.family == .go && t?.result == .failed && t?.ran == nil)
    }

    @Test func javascript() {
        check("Tests:       1 failed, 2 skipped, 10 passed, 13 total", .javascript, 10, 1, 2)
        check("Tests  1 failed | 10 passed (11)", .javascript, 10, 1, 0)
        for mark in ["#", "ℹ"] { check("\(mark) tests 10\n\(mark) pass 9\n\(mark) fail 1", .javascript, 9, 1, 0) }
        check("  10 passing (4ms)\n  2 failing\n  1 pending", .javascript, 10, 2, 1)
        check(" 10 pass\n 0 fail", .javascript, 10, 0, 0)
    }

    @Test func unknownIsNotZero() {
        for words in ["I saw 2 passed in 0.12s", "Expected Test run with 2 tests passed after 1 second.", "3 passed in 2s yesterday", "nothing", "test result: ok."] {
            #expect(JobTests.read(words, family: .other, failed: false) == nil)
        }
        let old = "10 passed in 0.12s\n" + String(repeating: "x", count: 17000)
        #expect(JobTests.read(old, family: .other, failed: nil) == nil)
        for exit in [true, false, nil] as [Bool?] {
            let t = JobTests.read(old, family: .pytest, failed: exit)
            #expect(t?.result == (exit == true ? .failed : exit == false ? .passed : .unknown))
            #expect(t?.ran == nil && t?.failed == nil && t?.passed == nil && t?.skipped == nil)
        }
        let t = JobTests.read("2 passed in 0.12s", family: .pytest, failed: true)
        #expect(t?.result == .unknown && t?.ran == nil)
    }

    @Test func programPosition() {
        let groups: [(JobCard.Family, [String])] = [
            (.swiftTesting, ["cd there && X=yes time nice -n 4 caffeinate -i sudo swift test", "xcodebuild -scheme A test"]),
            (.pytest, ["pytest -q", "python -m pytest", "echo ok\n/usr/bin/pytest"]),
            (.cargo, ["cargo test", "cargo nextest run"]), (.go, ["go test ./..."]),
            (.javascript, ["npm test", "yarn test", "bun test", "pnpm test", "node --test", "npx vitest", "jest"]),
            (.other, ["tools/test.sh", "./run-tests", "make test", "rspec"])
        ]
        for (family, scripts) in groups { for s in scripts { #expect(JobState.Open.command(s)?.family == family.rawValue) } }
        for s in ["echo \"swift test\"", "grep test", "echo 'x && pytest'", "cat test.sh", "git commit-graph", "cat file # swift test"] {
            #expect(JobState.Open.command(s) == nil)
        }
        #expect(JobState.Open.command("git -C work commit -m 'add test'")?.what == 2)
        #expect(JobState.Open.command("swift test && git commit")?.what == 3)
    }

    @Test func nothingRuns() {
        for script in ["swift test list", "swift test --list-tests", "swift test -l", "xcodebuild test -dry-run", "xcodebuild test -n",
                       "xcodebuild test -enumerate-tests", "pytest --collect-only", "pytest --co", "pytest --fixtures", "pytest --markers",
                       "python3 -m pytest --co", "cargo test --no-run", "cargo test -- --list", "cargo nextest list", "cargo nextest",
                       "jest --listTests", "jest --showConfig", "jest --init", "npx jest --listTests", "vitest list", "npx vitest list",
                       "go test -c", "go test -list X", "go test -n"] {
            #expect(JobState.Open.command(script) == nil)
        }
        for program in ["swift test", "xcodebuild test", "pytest", "cargo test", "cargo nextest run", "cargo nextest r", "jest", "vitest", "go test"] {
            #expect(JobState.Open.command(program)?.commands == 1)
            for flag in ["--help", "-h", "--version", "-V"] { #expect(JobState.Open.command(program + " " + flag) == nil) }
        }
        let empty = "?   \tpkg\t[no test files]", none = "ok  \tpkg\t0.01s [no tests to run]"
        for text in [empty, none, empty + "\n" + none] { #expect(JobTests.read(text, family: .go, failed: false) == nil) }
        #expect(JobTests.read(empty + "\nok  \tpkg2\t0.01s", family: .go, failed: nil)?.result == .passed)
    }

    @Test func noTestsIsNotAPass() {
        let cargo = "test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured"
        for text in ["Test run with 0 tests in 0 suites passed after 0.1 seconds.", "Executed 0 tests",
                     "Executed 0 tests, with 0 failures (0 unexpected) in 0 seconds", cargo + "\n" + cargo, "no tests ran in 0.01s",
                     "No tests found, exiting with code 1", "No test files found, exiting with code 1"] {
            for failed in [true, false] {
                let t = JobTests.read(text, family: .other, failed: failed)
                #expect(t?.result == .unknown && t?.ran == 0)
            }
        }
    }

    @Test func documentsAreInput() {
        for begin in ["cat > README.md <<'EOF'", "cat <<EOF", "cat <<-\"EOF\""] {
            let body = begin + "\nswift test\ngit commit\n"
            let end = begin.contains("<<-") ? "\tEOF\n" : "EOF\n"
            #expect(JobState.Open.command(body) == nil)
            #expect(JobState.Open.command(body + end) == nil)
            #expect(JobState.Open.command(body + end + "pytest")?.family == JobCard.Family.pytest.rawValue)
            #expect(JobState.Open.command(body + end + "git commit")?.what == 2)
        }
        let two = "cat <<A <<'B'\nswift test\nA\ngit commit\nB\n"
        #expect(JobState.Open.command(two) == nil)
        #expect(JobState.Open.command(two + "swift test")?.commands == 1)
        #expect(JobState.Open.command("cat <<< 'swift test'\ngit commit")?.what == 2)
    }

    @Test func summariesAddAcrossRuns() {
        let pairs = [
            ("2 failed in 1s", "3 passed in 1s"),
            ("Summary [ 0.1s] 2 tests run: 2 failed", "Summary [ 0.2s] 3 tests run: 3 passed"),
            ("Tests: 2 failed, 2 total", "Tests: 3 passed, 3 total"),
            ("Tests  2 failed (2)", "Tests  3 passed (3)"),
            ("0 passing (4ms)\n2 failing", "3 passing (1ms)"),
            ("0 pass\n2 fail", "3 pass\n0 fail"),
            ("# tests 2\n# pass 0\n# fail 2", "# tests 3\n# pass 3\n# fail 0")
        ]
        for (a, b) in pairs {
            let t = JobTests.read(a + "\n" + b, family: .other, failed: nil, commands: 2)
            #expect(t?.result == .failed && t?.ran == 5 && t?.passed == 3 && t?.failed == 2)
        }
    }

    @Test func onlyTheOuterSuiteCounts() {
        let inner = "Executed 1 test, with 2 failures (0 unexpected) in 0.1 seconds"
        let first = "Test Case '-[A a]' failed (0.1 seconds).\n" + inner + "\nTest Suite 'All tests' failed at noon\nExecuted 4 tests, with 1 test skipped and 2 failures (0 unexpected) in 1 second"
        let second = "Test Suite 'Selected tests' passed at noon\nExecuted 3 tests, with 0 failures (0 unexpected) in 1 second"
        let t = JobTests.read(first + "\n" + second, family: .swiftTesting, failed: nil, commands: 2)
        #expect(t?.family == .xctest && t?.ran == 7 && t?.result == .failed)
        #expect(t?.passed == 5 && t?.failed == 1 && t?.skipped == 1)
        let last = JobTests.read(inner + "\n" + inner, family: .swiftTesting, failed: nil, commands: 2)
        #expect(last?.result == .failed && last?.ran == nil && last?.failed == nil)
        let cut = String(repeating: "x", count: JobTests.limit) + "\n"
        for text in [first, "Test rolling() failed after 0.1 seconds.\nTest run with 4 tests failed after 1 second with 2 issues."] {
            let incomplete = JobTests.read(cut + text, family: .swiftTesting, failed: nil)
            #expect(incomplete?.result == .failed && incomplete?.ran == 4 && incomplete?.failed == nil && incomplete?.passed == nil)
        }
    }
}
