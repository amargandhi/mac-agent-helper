import Foundation
import Testing
@testable import agentbar
import HelperCore

struct UsageCommandTests {
    private func args(_ s: String...) throws -> [String: JSONValue] { var a = try Command.parse(["usage"] + s, environment: [:]).request.args; #expect(a["zone"]?.string == TimeZone.current.identifier); a["zone"] = nil; return a }
    @Test func theFormsAnAgentUses() throws {
        #expect(try args() == ["range": "7d"])
        #expect(try args("--range", "30d", "--by", "model", "--mac", "all") == ["range": "30d", "by": "model", "mac": "all"])
        #expect(try args("--account", "Work", "--range", "reset", "--project", "Park", "--model", "amber") == ["range": "reset", "account": "Work", "project": "Park", "model": "amber"])
        #expect(throws: Failure.self) { try args("--range", "fortnight") }; #expect(throws: Failure.self) { try args("--by", "colour") }
        #expect(throws: Failure.self) { try args("--range", "7d", "--since", "2026-12-01") }; #expect(throws: Failure.self) { try args("--until", "2026-12-01") }; #expect(throws: Failure.self) { try args("--since", "2026-02-30") }
    }
    @Test func aYearOfDays() throws {
        func year(_ s: String...) throws -> Request { try Command.parse(["usage", "year"] + s, environment: [:]).request }
        #expect(try year().verb == "usage-year" && year().args == ["zone": .string(TimeZone.current.identifier)])
        #expect(try year("2025", "--provider", "codex", "--mac", "mini").args["year"] == 2025 && year("--account", "Work").args["account"] == "Work")
        for bad in [["soon"], ["2025", "--by", "day"], ["--provider", "other"], ["2025", "2026"], ["2025", "--weeks", "4"], ["--weeks", "60"]] { #expect(throws: Failure.self, "\(bad)") { try Command.parse(["usage", "year"] + bad, environment: [:]) } }
        #expect(try Command.parse(["usage"], environment: [:]).request.verb == "usage")
    }
    @Test func theHookReadsFourNamesAndSendsNoEmail() {
        let all = ["CLAUDE_CODE_SESSION_ID": "s-1", "CLAUDE_CODE_ENTRYPOINT": "claude-desktop", "CLAUDE_CODE_USER_EMAIL": "Sam@Example.com", "CLAUDE_CODE_ORGANIZATION_UUID": "o1"]
        var asked: [String] = []; let a = StartupHook.session { asked.append($0); return all[$0] }
        #expect(Set(asked) == Set(all.keys) && a == ["session": "s-1", "session_entry": "claude-desktop", "session_account": .string("claude/" + Text.shortHash("sam@example.com|o1"))])
        #expect(!"\(a)".lowercased().contains("example.com"))
        for k in ["CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_USER_EMAIL", "CLAUDE_CODE_ORGANIZATION_UUID"] { #expect(StartupHook.session { $0 == k ? nil : all[$0] }.isEmpty, "without \(k) nothing is claimed") }
    }
    @Test func aDateIsThatWholeDayWhereTheViewerIs() throws {
        var o = try Options(["--since", "2026-10-25", "--until", "2026-10-25"]), a: Arguments = [:]
        try o.usageArguments(&a, Date(), zone: TimeZone(identifier: "Europe/London")!)
        #expect(a["from"] == "2026-10-24T23:00:00Z" && a["to"] == "2026-10-26T00:00:00Z" && a["range"] == "custom", "25 hours, the day the clocks go back")
    }
}
