import Foundation
import HelperCore
import Testing
@testable import agentbar

struct ParsingTests {
    @Test func firstCommandAndIdentity() throws {
        for argv in [[], ["now"], ["show"]] {
            let r = try Command.parse(argv, environment: [:]).request
            #expect(r.verb == "now")
            #expect(r.caller.agent == "unknown")
            #expect(r.caller.run == nil)
        }
        let c = try Command.parse(["show", "--json", "--id", "r_2"], environment: ["CODEX_THREAD_ID": "t2"])
        #expect(c.json && c.request.id == "r_2")
        #expect(c.request.caller.agent == "codex" && c.request.caller.run == "t2")
        let claude = callerFrom(["CLAUDE_CODE_SESSION_ID": "abc", "CLAUDE_PID": "55", "CLAUDECODE": "1"])
        #expect(claude.agent == "claude" && claude.run == "abc")
        #expect(callerFrom(["CLAUDE_PID": "55"]).run == "55")
        #expect(callerFrom(["CLAUDECODE": "1"]).agent == "claude")
    }

    @Test func parseReadForms() throws {
        let fit = try Command.parse(["fit", "--for", "ios-build", "--disk", "8GB"]).request
        #expect(fit.args == ["for": "ios-build", "disk_gb": 8])
        func disk(_ s: String) throws -> JSONValue? { try Command.parse(["fit", "--disk", s, "--drive", "net:nas/Share"], environment: [:]).request.args["disk_gb"] }
        #expect(try disk("1.000000001") == .number(1.000000001) && disk("12.5GB") == 12.5 && disk("9000000.000000001") == "9000000.000000001"); #expect(Text.gigabytes("1.000000001") == 1_000_000_001 && Text.gigabytes("0.0000000001") == 1 && Text.gigabytes(".5") == 500_000_000 && Text.gigabytes("9223372036.854775807") == .max && ["9223372037", ".", "", "1.2.3", "-1", "1e3"].allSatisfy { Text.gigabytes($0) == nil })
        let show = try Command.parse(["show", "request", "r_15", "--on", "mini"]).request
        #expect(show.args == ["topic": "request", "id": "r_15", "mac": "mini"])
        let wait = try Command.parse(["wait", "drive", "Claude SSD", "--on", "pro"])
        #expect(wait.request.args == ["what": "drive", "id": "Claude SSD", "on": "pro", "up_to_s": 90])
        #expect(wait.timeout > 90)
        let long = try Command.parse(["wait", "mac", "mini", "--up-to", "1h30m"])
        #expect(long.request.args["up_to_s"] == 5400)
        #expect(long.timeout > 5400)
        let find = try Command.parse(["find", "Claude SSD", "--limit", "2"]).request
        #expect(find.args == ["q": "Claude SSD", "limit": 2])
        let iso = "2026-12-25T15:00:00Z"
        let series = try Command.parse(["series", "--names", "cpu/mini,cpu/pro", "--from", iso]).request
        #expect(series.args["names"] == .array(["cpu/mini", "cpu/pro"]))
        #expect(try Command.parse(["runs", "--days", "14"]).request.args == ["days": 14])
        #expect(try Command.parse(["week", "--ending", iso]).request.args == ["ending": .string(iso)])
        #expect(try Command.parse(["config"]).request.verb == "config")
    }

    @Test func quotedArgumentsStayOneValue() throws {
        let reason = #"build "a" && echo $(whoami)"#
        let hold = try Command.parse(["hold", "--reason", reason, "--pid", "30", "--for", "2h", "--on", "mini"])
        #expect(hold.request.args == ["for_s": 7200, "reason": .string(reason), "pid": 30, "on": "mini"])
        let label = try Command.parse(["label", "Claude SSD", "--as", "External SSD", "--for", "Claude project",
                                       "--keep-free", "50GB"])
        #expect(label.request.args == ["drive": "Claude SSD", "label": "External SSD", "purpose": "Claude project", "keep_free_gb": 50])
        let report = try Command.parse(["report", "needs-owner", reason, "--ref", "d1"])
        #expect(report.request.args == ["kind": "needs-owner", "text": .string(reason), "ref": "d1"])
        #expect(try Command.parse(["release", "h_52"]).request.args == ["id": "h_52"])
    }

    @Test func rejectsBadInputsBeforeSending() throws {
        for argv in [["hold", "--for", "10m", "--reason", "ok", "--", "date"], ["show", "raw"],
                     ["hold", "--for", "2h", "--reason", "build", "--pid", "-1"],
                     ["find", "a", "--limit", "0"], ["show", "--on", "pro", "--on", "air"],
                     ["fit", "--disk", "nanGB"], ["backup", "--on", "mini", "--all"],
                     ["vpn", "configure", "--endpoint", "user@host"], ["vpn", "status", "--action", "on"],
                     ["vpn", "configure", "--secret-file", "../file"], ["wait", "mac", "pro", "--up-to", "0s"],
                     ["hold", "--for", "4h1s", "--reason", "test"], ["vpn", "configure", "--endpoint", "bad:port"]] {
            #expect(throws: Failure.self) { try Command.parse(argv, environment: [:]) }
        }
        for duration in ["1", "1h30", "1s30m", "-2s", "99999999999999999999h", "4h4h"] {
            #expect(throws: Failure.self) { try seconds(duration) }
        }
        do {
            _ = try Command.parse(["shwo"])
            Issue.record("Typo accepted")
        } catch let e as Failure {
            #expect(e.code == .usage && e.fix == "Did you mean MacAgentHelper show?")
        }
    }

    @Test func timesRollBackToMostRecentClockTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-26T02:45:00Z"))
        #expect(try isoTime("03:00", now: now, calendar: calendar) == "2026-12-25T03:00:00Z")
        #expect(try isoTime("03:00", now: now, calendar: calendar, next: true) > "2026-12-26T02")
        #expect(try isoTime("02:45", now: now, calendar: calendar) == "2026-12-26T02:45:00Z")
        #expect(try isoTime("03:00", now: now.addingTimeInterval(899.5), calendar: calendar) == "2026-12-25T03:00:00Z")
        #expect(try isoTime("2026-01-05T12:00:00+01:00", now: now) == "2026-01-05T11:00:00Z")
        #expect(throws: Failure.self) { try isoTime("24:01", now: now) }
    }

    @Test func relayAndOwnerBoundaries() throws {
        let move = ["storage", "move", "codex-sessions", "--to", "original"]
        let relayed = try Command.parse(move + ["--owner-said", "Put my sessions back"], environment: ["CLAUDECODE": "1"])
        #expect(relayed.request.verb == "storage-move")
        #expect(relayed.request.args == ["store": "codex-sessions", "root": "original", "owner_said": "Put my sessions back"])
        #expect(try Command.parse(move).request.args["owner_said"] == nil)       // the helper says what is missing
        #expect(throws: Failure.self) { try Command.parse(move + ["--owner"], environment: ["CLAUDECODE": "1"]) }
        #expect(throws: Failure.self) { try Command.parse(["storage-delete-original", "s", "--owner-said", "delete"]) }
        let owner = try Command.parse(move + ["--owner"], environment: [:])
        #expect(owner.request.caller.agent == "owner" && !owner.request.caller.isApp)
        #expect(try Command.parse(["storage", "show"]).request.args["topic"] == "storage")
        #expect(try Command.parse(["storage", "plan", "s", "root"]).request.args["root"] == "root")
        #expect(try Command.parse(["storage-delete-original", "s", "/x/s.original", "--owner"], environment: [:]).request.args["path"] == "/x/s.original")
        // What was not said is not sent, so nothing starts copying by itself.
        #expect(try Command.parse(["peer-add", "Air", "--hosts", "air"]).request.args == ["title": "Air", "hosts": .array(["air"])])
        #expect(try Command.parse(["peer-add", "--edit", "air", "--test-only"]).request.args == ["id": "air", "test_only": true]); #expect(throws: Failure.self) { try Command.parse(["peer-add", "Air"]) }
        for old in ["macID", "awakeMode", "awakeUntil"] { #expect(throws: Failure.self) { try Command.parse(["set", old, "on"]) } }
        let ownerForms = [
            ["storage-root-add", "/tmp/example", "--title", "example", "--kind", "local"],
            ["storage-root-remove", "x"], ["storage-delete-original", "x"], ["storage-move", "store", "root"],
            ["peer-add", "Air", "--hosts", "air,air.local", "--sync-chats", "false"],
            ["peer-remove", "air"], ["peer-discover"], ["awake-mode", "auto"], ["clear-need", "n"],
            ["snooze-need", "n", "5"], ["undo-need", "r_1"], ["rename-account", "a", "Account B"],
            ["set", "notify", "false"], ["vpn-import", "/tmp/example"],
            ["catalogue-accept", "p_1"], ["review-answer", "v1", "f1", "agreed"], ["review-delete", "v1"], ["review-restore", "v1"]
        ]
        #expect(Set(ownerForms.map { $0[0] }) == Set(Command.ownerVerbs))
        for form in ownerForms {
            let request = try Command.parse(form + ["--owner"], environment: [:]).request
            #expect(request.verb == form[0] && request.args["owner"] == true)
            // Without --owner the helper decides, at the level a person chose. What is only a person's is never sent.
            if AccessTable.need(form[0]) == .person { #expect(throws: Failure.self) { try Command.parse(form, environment: [:]) } }
            else { #expect(try Command.parse(form, environment: [:]).request.args["owner"] == nil) }
        }
    }

    @Test func fleetAndVPN() throws {
        #expect(try Command.parse(["backup", "--all"]).request.args == ["on": "all"])
        #expect(try Command.parse(["sync", "--force", "--on", "mini"]).request.args == ["force": true, "on": "mini"])
        let vpn = try Command.parse(["vpn", "configure", "--kind", "ssh", "--endpoint", "mini", "--all",
                                     "--domains", "example.org,example.com", "--block-if-down=false"])
        #expect(vpn.request.args == ["action": "configure", "kind": "ssh", "endpoint": "mini", "on": "all",
                                      "domains": .array(["example.org", "example.com"]), "block_if_down": false])
    }

    /// The help names five fields. A request made from it alone is understood.
    @Test func aRequestTypedByHandIsUnderstood() throws {
        for body in [#"{"schema":"agentbar/1","id":"r_1","verb":"now"}"#, #"{"schema":"agentbar/1","id":"r_1","verb":"now","args":{},"caller":{"agent":"unknown"}}"#] {
            let c = try Command.parse(["raw"]) { Data(body.utf8) }
            #expect(c.request.verb == "now" && c.request.caller.agent == "unknown" && !c.request.caller.isApp && c.request.caller.proof == "claimed")
        }
        for body in [#"{"schema":"agentbar/1","id":"r_1"}"#, #"{"schema":"agentbar/1","id":"r_1","verb":"now","caller":3}"#] { #expect(throws: Failure.self) { try Command.parse(["raw"]) { Data(body.utf8) } } }
        // Saying that it is the owner is refused as before.
        #expect(throws: Failure.self) { try Command.parse(["raw"]) { Data(#"{"schema":"agentbar/1","id":"r_1","verb":"set","caller":{"agent":"owner"}}"#.utf8) } }
    }

    @Test func wordsNeedNoQuotationMarks() throws {
        #expect(try Command.parse(["history", "before", "signing", "fails", "over", "ssh", "--project", "a"]).request.args["q"] == "signing fails over ssh")
        #expect(try Command.parse(["find", "signing", "fails", "--limit", "2"]).request.args["q"] == "signing fails")
        #expect(try Command.parse(["report", "done", "Built", "the", "part"]).request.args["text"] == "Built the part")
        #expect(throws: Failure.self) { try Command.parse(["report", "done"]) }; #expect(throws: Failure.self) { try Command.parse(["find", "a", "--nonsense", "b"]) }
        #expect(throws: Failure.self) { try Command.parse(["report", "done", "key", "sk-ant-api03-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"]) }
        // More than one drive or hold is still an error.
        #expect(throws: Failure.self) { try Command.parse(["release", "h_1", "h_2"]) }
    }

    @Test func aRefusalNamesThePageOfItsCommand() {
        #expect(pointed(usage("x"), "hold").fix == "Run MacAgentHelper hold --help."); #expect(pointed(usage("x"), nil).fix == "Run MacAgentHelper --help.")
        #expect(pointed(usage("x"), "nonsense").fix == "Run MacAgentHelper --help."); #expect(pointed(usage("x", "Choose a or b."), "hold").fix == "Choose a or b.")
        for v in ["hold", "find", "runs", "label", "wait", "series", "speed", "review", "history", "usage", "setup", "vpn", "catalogue", "report"] { #expect(verbPage(v) != nil || ["speed", "review", "history", "usage", "setup", "vpn", "catalogue"].contains(v)) }
    }

    /// The Mac that asks says which Mac it means. On any other one the request is not even read.
    @Test func rawAnswersOnlyOnTheMacThatWasMeant() throws {
        let q = Request(id: "r_9", verb: "show", args: ["topic": "usage"], caller: Caller(agent: "codex", pid: 1)); var id = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 2, tv_nsec: 0)
        try #require(gethostuuid(&id, &wait) == 0); let me = UUID(uuid: id.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }).uuidString
        #expect(try Command.parse(["--only-on", me, "--json", "--peer", "air", "raw"]) { try Wire.encoder().encode(q) }.request.id == "r_9")
        #expect(try Command.parse(["--only-on", me.lowercased(), "raw"]) { try Wire.encoder().encode(q) }.request.id == "r_9")
        for other in ["00000000-0000-0000-0000-000000000000", "air"] { #expect(throws: OtherMac.self) { try Command.parse(["--only-on", other, "--json", "--peer", "air", "raw"]) { Issue.record("read on another Mac"); return Data() } } }
        #expect(throws: Failure.self) { try Command.parse(["show", "--only-on", me]) }          // only for `raw`
    }
    @Test func rawUsesWireAndNeverClaimsToBeApp() throws {
        let request = Request(id: "r_9", verb: "show", args: ["topic": "usage"],
                              caller: Caller(agent: "codex", run: "abc", pid: 1, proof: "process", isApp: true))
        let c = try Command.parse(["--json", "--peer", "air", "raw"]) { try Wire.encoder().encode(request) }
        #expect(c.json && c.request.id == "r_9" && c.request.caller.viaPeer == "air")
        #expect(!c.request.caller.isApp && c.request.caller.proof == "claimed")
        #expect(c.request.args == request.args && c.request.caller.run == "abc")
        #expect(throws: Failure.self) { try Command.parse(["raw"]) { Data("{}\n{}".utf8) } }
        // What another Mac's helper really sends: the owner's name, the first id and a time limit.
        let far = Request(id: "r_2", verb: "vpn", args: ["action": "on", "request_id": "r_1", "timeout_s": 40], caller: Caller(agent: "owner", pid: 1, proof: "owner"))
        let f = try Command.parse(["--json", "--peer", "air", "raw"]) { try Wire.encoder().encode(far) }
        #expect(f.request.id == "r_1" && f.timeout >= 42 && f.request.caller.proof == "claimed")
        #expect(throws: Failure.self) { try Command.parse(["raw"]) { try Wire.encoder().encode(far) } }
        for verb in ["storage-delete-original", "storage-move", "set", "vpn-import"] {
            #expect(throws: Failure.self) { try Command.parse(["--peer", "air", "raw"]) { try Wire.encoder().encode(Request(verb: verb, caller: far.caller)) } }
        }
        #expect(throws: Failure.self) { try Command.parse(["--owner", "verdict", "run", "good"]) }
        #expect(throws: Failure.self) { try Command.parse(["report", "done", "Ready", "--owner-said", "good"]) }
        let rate: Arguments = ["values": .object(["a": "good"])]
        #expect(throws: Failure.self) { try Command.parse(["--peer", "air", "raw"]) { try Wire.encoder().encode(Request(verb: "verdict", args: rate, caller: far.caller)) } }
        for (args, who) in [(["run": "a", "value": "good"], far.caller), (rate, request.caller)] as [(Arguments, Caller)] { #expect(throws: Failure.self) { try Command.parse(["--peer", "air", "raw"]) { try Wire.encoder().encode(Request(verb: "verdict", args: args, caller: who)) } } }
        #expect(throws: Failure.self) { try Command.parse(["raw"]) { try Wire.encoder().encode(Request(verb: "verdict", args: rate, caller: far.caller)) } }
        #expect(try Command.parse(["show", "--at", "03:00"]).request.args["at"] != nil)
        #expect(try Command.parse(["wait", "sync"]).request.args["id"] == "sync")
        let owner = Request(verb: "storage-delete-original", caller: Caller(agent: "owner", pid: 1))
        #expect(throws: Failure.self) { try Command.parse(["raw"]) { try Wire.encoder().encode(owner) } }
        #expect(throws: Failure.self) { try Command.parse(["raw", "--owner"], environment: ["CLAUDECODE": "1"]) {
            try Wire.encoder().encode(owner)
        } }
    }
}
