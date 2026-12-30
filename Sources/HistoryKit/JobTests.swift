import Foundation
import HelperCore

/// Read only the end of a test command's answer. The line at the cut may have begun in the middle of a sentence.
enum JobTests {
    static let limit = 16 << 10
    typealias Row = JobEvidence.Test
    typealias Family = JobCard.Family

    static func read(_ output: String, family: Family, failed: Bool?, commands: Int = 1, whole: Bool = true) -> Row? {
        var tail = output
        let cut = output.utf8.count > limit
        if cut {
            let bytes = output.utf8.suffix(limit)
            tail = String(decoding: bytes.drop(while: { $0 != 10 }), as: UTF8.self)
        }
        if tail.utf8.contains(27) { tail = tail.replacing(#/\x1B\[[0-9;:]*m/#, with: "") }
        var summaries = Summaries(whole: whole && !cut)
        for raw in tail.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces).drop(while: { $0.isWhitespace || "✔✘􀢄􁁛􀟈ℹ✓✗".contains($0) })
            if !line.isEmpty { summaries.line(line, family) }
        }
        guard let row = summaries.result(family, commands) else {
            if family == .go && summaries.emptyGo || family == .other && commands == 1 { return nil }
            return Row(call: 0, family: family, result: commands > 1 ? .unknown : failed.map { $0 ? .failed : .passed } ?? .unknown)
        }
        if failed == true && row.result == .passed || failed == false && row.result == .failed {
            return Row(call: 0, family: row.family, result: .unknown)
        }
        return row
    }

    private static func counts(_ family: Family, _ passed: Int, _ failed: Int, _ skipped: Int) -> Row {
        guard min(passed, failed, skipped) >= 0 else { return Row(call: 0, family: family, result: .unknown) }
        let n = passed + failed + skipped
        return Row(call: 0, family: family, result: n == 0 ? .unknown : failed > 0 ? .failed : .passed, ran: n, passed: passed, failed: failed, skipped: skipped)
    }

    private struct Summaries {
        let whole: Bool
        var total: Row? = nil, reports = 0, swift = 0, suites = 0
        var failures = 0, cases = 0, outer = false, lastSuite: Row? = nil
        var go: JobCard.Result? = nil, emptyGo = false, verdict: Row? = nil
        var node: [String: Int] = [:], js: [String: Int] = [:]

        mutating func add(_ row: Row) {
            switch row.family {
            case .swiftTesting: swift += 1
            case .xctest: suites += 1
            default: reports += 1
            }
            guard var t = total else { total = row; return }
            func sum(_ a: Int?, _ b: Int?) -> Int? { a.flatMap { x in b.map { x + $0 } } }
            if t.family != row.family {
                if [t.family, row.family].allSatisfy({ $0 == .swiftTesting || $0 == .xctest }) {
                    if row.ran != 0 { t.family = row.family == .swiftTesting || t.ran == 0 ? row.family : t.family }
                } else { t.family = .other }
            }
            if t.result == .failed || row.result == .failed { t.result = .failed }
            else if t.ran == 0 { t.result = row.result }
            else if row.ran != 0, row.result == .unknown { t.result = .unknown }
            t.ran = sum(t.ran, row.ran); t.passed = sum(t.passed, row.passed)
            t.failed = sum(t.failed, row.failed); t.skipped = sum(t.skipped, row.skipped)
            total = t
        }

        mutating func result(_ family: Family, _ commands: Int) -> Row? {
            flushJS()
            if let go { add(Row(call: 0, family: .go, result: go)) }
            let unlabelled = suites == 0 && lastSuite != nil
            if unlabelled, let lastSuite { add(lastSuite) }
            guard var row = total ?? verdict else { return nil }
            if family == .other, commands > 1 { row.family = .other }
            // One swift test can report both XCTest and Swift Testing. Nested suites never prove a second run.
            if commands > 1, unlabelled || reports + max(swift, suites) < commands {
                return Row(call: 0, family: row.family, result: row.result == .failed || verdict?.result == .failed ? .failed : .unknown)
            }
            if verdict?.result == .failed, row.result != .failed { return Row(call: 0, family: row.family, result: .failed) }
            if row.ran == 0 || row.family == .cargo && row.passed == 0 && row.failed == 0 {
                return Row(call: 0, family: row.family, result: .unknown, ran: 0)
            }
            return row
        }

        mutating func line(_ s: Substring, _ family: Family) {
            if family == .other || family == .swiftTesting || family == .xctest {
                if s.hasPrefix("** TEST FAILED **") { verdict = Row(call: 0, family: .xctest, result: .failed); return }
                if s.hasPrefix("** TEST SUCCEEDED **"), verdict == nil { verdict = Row(call: 0, family: .xctest, result: .passed); return }
                if s.hasPrefix("Test ") { testing(s); return }
                if s.hasPrefix("Executed ") {
                    let row: Row
                    if s == "Executed 0 tests" { row = counts(.xctest, 0, 0, 0) }
                    else if let m = s.wholeMatch(of: #/Executed ([0-9]{1,9}) tests?, with (?:([0-9]{1,9}) tests? skipped and )?([0-9]{1,9}) failures? \([0-9]+ unexpected\) in .+/#),
                            let n = Int(m.1), let f = Int(m.3) {
                        row = swiftCounts(.xctest, n, m.2.flatMap { Int($0) } ?? 0, f > 0, cases)
                    } else { return }
                    if outer { add(row); cases = 0; outer = false }
                    else { lastSuite = row }
                    return
                }
            }
            if family == .other || family == .cargo {
                if s.hasPrefix("error: test failed") { verdict = Row(call: 0, family: .cargo, result: .failed); return }
                if s.hasPrefix("test result: "), let m = s.wholeMatch(of: #/test result: (ok|FAILED)\. ([0-9]{1,9}) passed; ([0-9]{1,9}) failed; ([0-9]{1,9}) ignored(?:;.*)?/#),
                   let p = Int(m.2), let f = Int(m.3), let k = Int(m.4) {
                    var row = counts(.cargo, p, f, k)
                    if m.1 == "FAILED" { row.result = .failed }
                    add(row); return
                }
                if s.hasPrefix("Summary"), let m = s.wholeMatch(of: #/Summary\s+\[\s*[0-9.]+s\]\s+([0-9]{1,9}) tests? run:\s+(.+)/#), let n = Int(m.1) {
                    if let row = list(m.2, family: .cargo, ran: n) { add(row) }
                    return
                }
            }
            if family == .other || family == .go {
                if s.hasPrefix("?"), s.hasSuffix("[no test files]") { emptyGo = true; return }
                if s.hasPrefix("ok"), s.hasSuffix("[no tests to run]") { emptyGo = true; return }
                if s.hasPrefix("ok") || s.hasPrefix("FAIL"), let m = s.wholeMatch(of: #/(ok|FAIL)(?:\t|  )\s*([^\s]+)(?:\s+(?:[0-9.]+s|\(cached\))(?:\s+.*)?)?/#) {
                    if m.1 == "FAIL" { go = .failed } else if go == nil { go = .passed }
                    return
                }
            }
            if family == .other || family == .javascript {
                if s.hasPrefix("No tests found") || s.hasPrefix("No test files found") { add(counts(.javascript, 0, 0, 0)); return }
                if s.hasPrefix("Tests") {
                    if let m = s.wholeMatch(of: #/Tests:\s+(.+),\s+([0-9]{1,9}) total/#), let n = Int(m.2), let row = list(m.1, family: .javascript, ran: n) { add(row) }
                    else if let m = s.wholeMatch(of: #/Tests\s+(.+)\s+\(([0-9]{1,9})\)/#), let n = Int(m.2), let row = list(m.1, family: .javascript, ran: n) { add(row) }
                    return
                }
                if let m = s.wholeMatch(of: #/(?:#\s+)?(tests|pass|fail|skipped)\s+([0-9]{1,9})/#), let n = Int(m.2) {
                    if m.1 == "tests" { flushJS() }
                    node[String(m.1)] = n; return
                }
                if let m = s.wholeMatch(of: #/([0-9]{1,9}) (passing|failing|pending|pass|fail|skip)(?: \([0-9.]+[a-z]+\))?/#), let n = Int(m.1) {
                    if m.2 == "passing" || m.2 == "pass" { flushJS() }
                    js[String(m.2)] = n; return
                }
            }
            if family == .other || family == .pytest {
                if s.first == "=" || s.first == "n", s.wholeMatch(of: #/=*\s*no tests ran in [0-9.]+s\s*=*/#) != nil { add(counts(.pytest, 0, 0, 0)); return }
                if s.first == "=" || s.first?.isNumber == true,
                   let m = s.wholeMatch(of: #/=*\s*([0-9][a-z0-9, ]*) in [0-9]+(?:\.[0-9]+)?s(?: \([0-9:]+\))?\s*=*/#),
                   let row = list(m.1, family: .pytest) { add(row) }
            }
        }

        mutating func flushJS() {
            if let n = node["tests"], let p = node["pass"], let f = node["fail"] {
                if n < p + f || node["skipped"].map({ $0 != n - p - f }) == true { add(Row(call: 0, family: .javascript, result: .unknown)) }
                else { add(counts(.javascript, p, f, n - p - f)) }
            }
            if let p = js["passing"] { add(counts(.javascript, p, js["failing"] ?? 0, js["pending"] ?? 0)) }
            if let p = js["pass"], let f = js["fail"] { add(counts(.javascript, p, f, js["skip"] ?? 0)) }
            node.removeAll(); js.removeAll()
        }

        /// One failed test may report several issues. Only the lines for individual tests count them.
        func swiftCounts(_ family: Family, _ n: Int, _ skipped: Int, _ failed: Bool, _ seen: Int) -> Row {
            if !failed { return counts(family, n - skipped, 0, skipped) }
            if whole, seen > 0, seen <= n - skipped { return counts(family, n - skipped - seen, seen, skipped) }
            return Row(call: 0, family: family, result: .failed, ran: n, skipped: skipped)
        }

        mutating func testing(_ s: Substring) {
            if s.hasPrefix("Test Suite ") {
                outer = (s.hasPrefix("Test Suite 'All tests'") || s.hasPrefix("Test Suite 'Selected tests'")) && !s.contains(" started")
            } else if s.hasPrefix("Test Case ") {
                if s.contains(" failed (") { cases += 1 }
            } else if let m = s.wholeMatch(of: #/Test run with ([0-9]{1,9}) tests?(?: in [0-9]+ suites?)? (passed|failed) after [0-9.]+ seconds?(?: with [0-9]+ (?:known )?issues?)?\.?/#), let n = Int(m.1) {
                add(swiftCounts(.swiftTesting, n, 0, m.2 == "failed", failures)); failures = 0
            } else if !s.hasPrefix("Test run "), s.contains(#/ failed after [0-9.]+ seconds?\b/#) { failures += 1 }
        }

        /// pytest, nextest, jest and vitest omit categories with none in them. nextest gives the number run before skips are added.
        func list(_ body: Substring, family: Family, ran: Int? = nil) -> Row? {
            var passed = 0, failed = 0, skipped = 0, any = false
            for part in body.split(whereSeparator: { $0 == "," || $0 == "|" }) {
                guard let m = part.wholeMatch(of: #/\s*([0-9]{1,9}) ([a-z]+)\s*/#), let n = Int(m.1) else { return nil }
                switch m.2 {
                case "passed": passed += n
                case "failed": failed += n
                case "error", "errors": guard family == .pytest else { return nil }; failed += n
                case "skipped", "pending", "todo", "xfailed": skipped += n
                case "warning", "warnings", "deselected": guard family == .pytest else { return nil }; continue
                default: return nil
                }
                any = true
            }
            guard any else { return nil }
            if let ran, passed + failed + (family == .cargo ? 0 : skipped) != ran { return Row(call: 0, family: family, result: .unknown) }
            return counts(family, passed, failed, skipped)
        }
    }
}
