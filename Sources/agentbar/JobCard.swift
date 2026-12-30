import Foundation
import HelperCore

let jobCardHelp = """
MacAgentHelper job-card MAC/RUN [--json] [--limit N]
  Choose a chat on this Mac listed by MacAgentHelper runs. Its first request, changes, commits, tests and rules are never sent to other Macs.
  The latest 50 test runs are shown, oldest first. Use --limit to show 1 to 200. Pass and fail counts cover the whole chat.
  MacAgentHelper job-card pro/r1 --limit 10
"""

extension Options {
    mutating func jobCardArguments() throws -> Arguments {
        guard let id = pop(), !id.isEmpty, id == Text.safe(id, max: 200), !id.hasPrefix("/"), !id.hasSuffix("/") else {
            throw usage("Choose a chat on this Mac.", "MacAgentHelper job-card MAC/RUN")
        }
        var args: Arguments = ["id": .string(id)]
        if let s = take("limit") {
            guard let n = Int(s), (1...200).contains(n) else { throw usage("Use --limit with a whole number from 1 to 200.") }
            args["limit"] = .number(Double(n))
        }
        return args
    }
}

extension Command {
    static func jobCardText(_ card: JobCard) -> String {
        func count(_ n: Int?) -> String { n.map { String($0) } ?? "unknown" }
        func change(_ files: Int?, _ added: Int?, _ removed: Int?) -> String {
            "files \(count(files)), lines added \(count(added)), removed \(count(removed))"
        }
        func result(_ r: JobCard.Result) -> String { switch r { case .passed: "passed"; case .failed: "failed"; case .unknown: "unknown" } }
        func family(_ f: JobCard.Family) -> String {
            switch f { case .swiftTesting: "Swift Testing"; case .xctest: "XCTest"; case .pytest: "pytest"; case .cargo: "Cargo"; case .javascript: "JavaScript"; case .go: "Go"; case .other: "Other" }
        }
        let s = card.start
        var lines = ["Start · commit \(s?.head.map(quoted) ?? "unknown"), branch \(s?.branch.map(quoted) ?? "unknown"), uncommitted files \(count(s?.uncommitted))"]
        if let first = card.words?.first { lines.append("Asked \(quoted(first))") } else { lines.append("First request unknown.") }
        if let last = card.words?.last { lines.append("Answered \(quoted(last))") }
        if let c = card.changes { lines.append("Changes · \(change(c.files, c.added, c.removed)), uncommitted files \(count(c.uncommitted))") }
        else { lines.append("Changes unknown.") }
        lines.append(card.commits.isEmpty ? "No commits recorded." : "Commits")
        for c in card.commits {
            lines.append("  \(quoted(c.sha)) · \(change(c.files, c.added, c.removed))")
            for path in c.paths ?? [] { lines.append("    " + quoted(path)) }
        }
        if card.testsInAll > 0 {
            lines.append("Test runs · \(card.testsInAll) total, \(card.testsPassed) passed, \(card.testsFailed) failed")
            for t in card.tests {
                let details = [t.ran.map { "\($0) run" }, t.passed.map { "\($0) passed" }, t.failed.map { "\($0) failed" }, t.skipped.map { "\($0) skipped" }]
                lines.append((["  \(t.id) · \(family(t.family))", result(t.result)] + details.compactMap { $0 }).joined(separator: ", "))
            }
            if card.next != nil { lines.append("Earlier test runs are not shown. Use --limit to show up to 200.") }
        } else { lines.append("No test runs recorded.") }
        lines.append(card.rules.isEmpty ? "No rules recorded." : "Rules")
        for r in card.rules { lines.append("  \(r.kind)" + (r.name.map { " · " + quoted($0) } ?? "")) }
        return (lines + card.gaps.map(reason)).joined(separator: "\n")
    }

    private static func reason(_ gap: JobCard.Gap) -> String {
        switch gap {
        case .start: "The project folder was not checked at the start."
        case .dirtyStart: "The project folder already had uncommitted changes when first checked, so changes can't be told apart."
        case .shared: "Another agent may have changed the same files."
        case .unwatched: "Changes aren't shown: the app wasn't always running or the chat moved to another project folder."
        case .parentCheckout: "Changes are counted with the parent chat."
        case .end: "The project folder was not checked at the end."
        case .followed: "Another chat started in the project folder before the final check, so changes can't be told apart."
        case .wentOn: "This chat continued after the last check. Later changes aren't counted yet."
        case .compare: "Git could not compare the start and end."
        case .noFolder: "No project folder was available to check."
        case .commits: "An unidentified commit may not be listed."
        case .tests: "Some test results are missing."
        case .older: "An older version of the app read the start of this chat, so earlier commits and tests may be missing."
        }
    }
}
