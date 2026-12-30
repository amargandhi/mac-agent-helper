import Foundation
import HelperCore
import Testing
@testable import agentbar

struct CommandRegistryTests {
    /// Every name there was at b02ccda6, and one that was not. A command that came later needs only its row.
    private static let names = Set(FrozenCommand.verbs)
        .union(["icon", "provider-status", "history-find", "here-set", "install", "uninstall", "unknown-verb"])

    @Test func suggestionsKeepTheirOrderAndAllCommandsReachTheHelper() {
        #expect(Command.verbs.filter(Self.names.contains) == FrozenCommand.verbs)
        #expect(Set(Command.verbs).count == Command.verbs.count)
        let handled = Verbs.reads.union(AccessTable.verbs)
        for name in Command.verbs {
            #expect(handled.contains(name), "\(name) has no helper route, add one row to Verbs.all")
        }
    }

    @Test func argumentsAreStillReadInTheSamePlace() throws {
        let expected = Self.names.filter { FrozenCommand.plainArguments($0) }
        #expect(Verbs.plainArguments.intersection(Self.names) == expected)
        for name in expected {
            var options = try Options([])
            var args: Arguments = ["example": true]
            try options.arguments(name, &args, Date(timeIntervalSince1970: 0))
            #expect(args == ["example": true], "\(name)")
        }
    }

    @Test func helpUsesTheSameWordsAndPages() {
        #expect(verbPage(nil) == FrozenCommand.page(nil))
        let codes: [ErrorCode] = [.usage, .ambiguous, .notFound, .ownerOnly, .notYours, .limit,
                                 .notMet, .stale, .sandboxed, .appDown, .peerDown, .unconfirmed, .failed]
        for name in Self.names {
            #expect(verbPage(name) == FrozenCommand.page(name), "\(name)")
            for code in codes {
                #expect(Command.fix(code, name) == FrozenCommand.fix(code, name), "\(name)")
            }
        }
    }

    @Test func timeoutsAndLostRepliesMatch() {
        let variants: [Arguments] = [
            [:], ["topic": "change"], ["topic": "other"], ["all": true], ["all": false],
            ["up_to_s": -1], ["up_to_s": 1], ["up_to_s": 12.5], ["up_to_s": 14_400], ["up_to_s": 15_000],
            ["action": "show"], ["action": "status"], ["action": "check"], ["action": "list"],
            ["action": "history"], ["action": "other"], ["action": .null], ["action": true]
        ]
        let caller = Caller(agent: "test", pid: 1)
        for name in Self.names {
            for variant in variants {
                for timing: Arguments in [[:], ["on": "mini"], ["timeout_s": 20], ["on": "mini", "timeout_s": 234]] {
                    let args = variant.merging(timing) { _, value in value }
                    let request = Request(id: "test", verb: name, args: args, caller: caller)
                    let command = Command(request: request, json: false, requireLive: false)
                    let original = FrozenCommand(request: request)
                    #expect(command.timeout == original.timeout, "\(name) \(args)")
                    #expect(command.read == original.read, "\(name) \(args)")
                    #expect(command.asksOnly == original.expectedAsksOnly, "\(name) \(args)")
                }
            }
        }
    }
}

/// Frozen from agentbar at b02ccda6.
private struct FrozenCommand {
    let request: Request
    var expectedAsksOnly: Bool { asksOnly }

    /// The answer of the line that made this list then.
    static let ownerVerbs = ["awake-mode", "catalogue-accept", "clear-need", "peer-add", "peer-discover", "peer-remove", "rename-account", "review-answer", "review-delete", "review-restore", "set", "snooze-need", "storage-delete-original", "storage-move", "storage-root-add", "storage-root-remove", "undo-need", "vpn-import"]
    static let verbs = ["live", "now", "show", "snapshot", "series", "fit", "find", "wait", "runs", "week",
                        "config", "hold", "release", "here", "report", "label", "history", "history-set", "chat-ended", "restore", "backup", "sync", "update", "storage-plan", "vpn", "vpn-state", "vpn-apps", "fleet-settings", "catalogue", "usage", "usage-year", "usage-page", "limit-import-old", "limit-periods", "limit-facts", "capacity", "run-facts", "run-summary", "run-line", "run-words", "run-page", "setup-scan", "changes", "switch", "projects", "organise", "organise-page", "can", "blocked", "setup", "setup-set", "awake", "awake-set", "open-account", "review", "reviews", "review-save", "look", "before", "export", "export-file", "speed", "speed-test", "mailbox", "carry", "carry-set", "github"]
        + ownerVerbs

    static func plainArguments(_ verb: String) -> Bool {
        switch verb {
        case "live", "now", "config", "history", "history-set", "chat-ended", "usage-page", "run-facts", "run-summary", "run-line", "run-words", "run-page", "setup", "setup-set", "awake", "awake-set", "vpn-state", "vpn-apps", "fleet-settings", "review", "reviews", "review-save", "look", "before", "export", "export-file", "speed", "speed-test", "projects", "organise", "organise-page", "carry", "carry-set", "github": break
        default: return false
        }
        return true
    }

    static func page(_ name: String?) -> String? {
        func verbPage(_ verb: String?) -> String? { verbHelp[["now": "show", "release": "hold"][verb ?? ""] ?? verb ?? ""] }
        return verbPage(name)
    }

    var timeout: TimeInterval {
        switch request.verb {
        case "wait":
            return min(14_400, max(1, request.args["up_to_s"]?.double ?? 90)) + 10       // the helper waits 4 hours at most
        case "before": return 20
        case "show" where request.args["topic"] == "change": return 15
        case "export": return 30
        case "projects", "organise": return 20
        case "review", "review-save", "look": return 45           // it adds up every chat of the period
        case "runs" where request.args["all"] == true: return 20
        default: return max(request.args["on"] == nil ? 10 : 30, min(170, request.args["timeout_s"]?.double ?? 0) + 2)
        }
    }

    var read: Bool {
        switch request.verb {
        case "live", "now", "show", "snapshot", "series", "fit", "find", "wait", "runs", "week", "history", "config", "usage", "usage-year", "usage-page", "limit-periods", "limit-facts", "capacity", "run-facts", "run-summary", "run-line", "run-words", "run-page", "setup-scan", "changes", "switch", "icon", "setup", "awake", "vpn-state", "fleet-settings", "review", "reviews", "look", "github": true
        case "mailbox": request.args["action"] == "show"
        case "vpn": ["status", "check"].contains(request.args["action"])
        default: false
        }
    }
    /// Questions the recording cannot answer. Losing their reply loses nothing.
    private var asksOnly: Bool {
        switch request.verb {
        case "can", "storage-plan", "before", "export", "speed", "projects", "organise-page", "carry": true
        case "blocked": request.args["action"] == "list"
        case "update": ["check", "status"].contains(request.args["action"]?.string ?? "check")
        case "catalogue": ["show", "check", "history"].contains(request.args["action"]?.string ?? "")
        default: read
        }
    }

    static func fix(_ code: ErrorCode, _ verb: String) -> String? {
        switch code {
        case .usage:
            let word = ["now": "show", "capacity": "show", "before": "history", "organise": "projects", "reviews": "review", "limit-periods": "limits", "limit-facts": "limits", "here-set": "here"][verb] ?? verb.split(separator: "-").first.map(String.init) ?? verb
            return "Run MacAgentHelper \(word) --help."
        case .peerDown: return "MacAgentHelper show macs"
        default: return nil
        }
    }
}
