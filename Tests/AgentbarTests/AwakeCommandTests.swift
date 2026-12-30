import Foundation
import Testing
@testable import agentbar
import HelperCore

@Suite struct AwakeCommandTests {
    private func ask(_ words: String...) throws -> Request { try Command.parse(["awake"] + words, environment: [:], now: Date(timeIntervalSince1970: 1_800_000_000)).request }

    @Test func theRecordedFactsTellSavedFromInForce() throws {
        let h = Hold(id: "h_1", reason: "", by: "codex", proof: "process", pid: nil, startedAt: .now, until: .now + 60)
        var m = MacSnapshot(id: "pro", title: "Pro", takenAt: .now, state: .live, why: nil), s = AwakeStatus(mode: .off, modeUntil: nil, holds: [h], otherHolders: [], awake: false, note: nil)
        func facts() -> [String: JSONValue] { m.awake = s; var r = RecordedRows(now: .now); r.holds(m, id: nil); return r.facts[0].values }
        #expect(facts()["active"] == .null); #expect(facts()["awake"] == false)      // an older helper
        let why = AwakeReason(id: "h_1", kind: "request", title: "", quoted: true, by: "codex", proof: "process", display: false, state: .off)
        s.report = AwakeReport(at: .now, state: .off, word: "Off", until: nil, mac: false, display: false, mode: .off, pause: nil, rulesPaused: false, reasons: [why], others: [], rules: [], settings: AwakeSettings(), preset: nil, hasBattery: false)
        #expect(facts()["active"] == 0); #expect(facts()["saved"] == 1); s.report!.others = nil; #expect(facts()["awake"] == .null); s.report!.reasons[0].state = .active; s.awake = true; #expect(facts()["active"] == 1); #expect(facts()["awake"] == true)
        s.report!.reasons[0].state = .unconfirmed; #expect(facts()["active"] == .null)
        s.report!.listRead = false; #expect(facts()["saved"] == .null)
    }
    @Test func reading() throws {
        #expect(try ask().verb == "awake"); #expect(try ask("choices").args["choices"] == true); #expect(try ask("find", "ffmpeg").args["find"] == "ffmpeg"); #expect(try ask("transfers", "--folder", "/x").args["folder"] == "/x"); #expect(try ask("--on", "air").args["on"] == "air")
    }
    @Test func sessions() throws {
        let s = try ask("start", "--for", "1h30m", "--reason", "Export", "--display", "on"); #expect(s.verb == "awake-set"); #expect(s.args == ["action": "start", "for_s": 5400, "reason": "Export", "display": true])
        #expect(try ask("start", "--until-stopped").args["indefinite"] == true); #expect(try ask("start", "--while", "drive:SSD").args["while"] == "drive:SSD"); #expect(try ask("start", "--one-click").args["preset"] == true)
        let u = try #require(try ask("start", "--until", "23:00").args["until"]?.string), d = try #require(ISO8601DateFormatter().date(from: u)); #expect(d > Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try ask("edit", "s_1", "--display", "as-set").args == ["action": "edit", "id": "s_1", "display": .null]); #expect(try ask("extend", "s_1", "--for", "30m").args["for_s"] == 1800); #expect(try ask("extend", "s_1", "30m").args["for_s"] == 1800); #expect(try ask("pause", "rules").args["id"] == "rules")
    }
    @Test func rulesTakeSeveralConditions() throws {
        let r = try ask("rule", "add", "Studio", "--when", "days:Mon,Fri@22:00-08:00", "--when", "net:My Wi-Fi"); #expect(r.args == ["action": "rule-add", "name": "Studio", "when": .array(["days:Mon,Fri@22:00-08:00", "net:My Wi-Fi"])])
        #expect(try ask("rule", "remove", "r_1").args["id"] == "r_1"); #expect(throws: Failure.self) { try ask("rule", "add", "Studio") }
    }
    @Test func settings() throws {
        #expect(try ask("set", "battery", "20%").args["value"] == 20); #expect(try ask("set", "battery", "off").args["value"] == .null); #expect(try ask("set", "low-power", "on").args["name"] == "low_power"); #expect(try ask("set", "duration", "2h").args["value"] == 7200)
        #expect(try ask("shortcut", "timer", "ctrl+opt+k").args["value"] == "ctrl+opt+k"); #expect(try ask("shortcut", "timer", "none").args["value"] == .null); #expect(try ask("undo", "a_1").args["id"] == "a_1"); #expect(try ask("mode", "off", "--owner").args["owner"] == true)
    }
    @Test func closedLidChangesNeverLeaveTheCommand() {
        for value in ["on", "off", "work", "always"] {
            #expect(throws: Failure.self) { try ask("set", "lid", value) }
        }
        #expect(throws: Failure.self) { try ask("set", "lid-battery", "on") }
    }
    @Test func automaticWorkAndScreen() throws {
        #expect(try ask("set", "after", "10m").args["value"] == 600)
        #expect(try ask("set", "answer", "1h").args["value"] == 3600)
        #expect(try ask("set", "answer", "off").args["value"] == 0)
        #expect(try ask("set", "quiet", "4h").args["value"] == 14400)
        for name in ["commands", "remote", "builds", "strong", "mains-only", "disks"] {
            #expect(try ask("set", name, "on").args == ["action": "set", "name": .string(name.replacingOccurrences(of: "-", with: "_")), "value": true])
        }
        #expect(try ask("saver", "now").args == ["action": "saver"]); #expect(try ask("lock").args == ["action": "lock"])
        #expect(try ask("sleeps").args == ["sleeps": true]); #expect(try ask("sleeps").verb == "awake")
    }
    @Test func mistakesAreRefused() { for w in [["stort"], ["start", "--whilst", "x"], ["mode", "timed"], ["set", "colour", "red"], ["set", "display", "maybe"], ["start", "--display", "x"], ["end"], ["extend", "s_1"], ["start", "--for", "1h", "--for", "2h"]] { #expect(throws: Failure.self) { try Command.parse(["awake"] + w, environment: [:]) } } }
    @Test func onlyAPersonOpensTheScreenSaverSettings() throws {
        nonisolated(unsafe) var opened = 0; let open: (String) throws -> Int32 = { #expect($0 == AwakeSaver.link); opened += 1; return 0 }
        #expect(throws: Failure.self) { try AwakeSaver.answer(["awake", "saver"], environment: ["CLAUDE_PID": "7"], open: open) }; #expect(opened == 0)
        #expect(try AwakeSaver.answer(["awake", "saver"], environment: [:], open: open) != nil); #expect(opened == 1); #expect(try AwakeSaver.answer(["awake", "start"], environment: [:], open: open) == nil)
    }
    @Test func aTimeForAnotherMacIsReadThere() throws {
        let a = try ask("start", "--until", "23:30", "--on", "mini").args; #expect(a["until_local"] == "23:30"); #expect(a["until"] == nil); #expect(a["on"] == "mini"); #expect(throws: Failure.self) { try ask("start", "--until", "25:30", "--on", "mini") }
        #expect(try ask("start", "--until", "2027-01-15T10:00:00Z", "--on", "mini").args["until_local"] == nil); #expect(try ask("start", "--until", "23:30").args["until_local"] == nil)
    }
    @Test func aBlockedReaderGetsTheRecordedAnswer() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000), film = AwakeReason(id: "s_1", kind: "session", title: "Secret film", quoted: true, by: "owner", proof: "owner", until: now + 60, while: AwakeMatch(id: "drive:D9", kind: "drive", title: "Client SSD", match: .yes), display: false, state: .active)
        var m = MacSnapshot(id: "pro", title: "Pro", takenAt: now, state: .live, why: nil), other = MacSnapshot(id: "mini", title: "Mini", takenAt: now, state: .live, why: nil); m.awake = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: true, note: nil)
        m.awake!.report = AwakeReport(at: now - 180, state: .active, word: "“Secret film”", until: nil, mac: true, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [film], others: [], rules: [], settings: AwakeSettings(), preset: nil, hasBattery: false); other.awake = nil
        let r = Recorded(snapshot: FleetSnapshot(me: "pro", macs: [m, other], accounts: [], needs: [], events: []), now: now)
        func answer(_ a: [String: JSONValue]) -> Answer { r.answer(Request(verb: "awake", args: a, caller: Caller(agent: "codex", pid: 1))) }
        let a = answer([:]), all = a.text + String(decoding: try Wire.encoder().encode(a), as: UTF8.self); #expect(a.outcome == .partial); #expect(a.text == "Recorded 3 min ago · \"Pro\" · was kept awake, 1 reason"); #expect(a.data != nil && a.facts.count == 1); for w in ["Secret", "Client", "D9"] { #expect(!all.contains(w)) }
        #expect(answer(["choices": true]).text.contains("needs the live helper")); #expect(answer(["on": "mini"]).text.contains("holds unknown"))
    }
}
