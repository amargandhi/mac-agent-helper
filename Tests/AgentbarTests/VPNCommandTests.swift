import Foundation
import HelperCore
import Testing
@testable import agentbar

struct VPNCommandTests {
    private func parse(_ a: String...) throws -> Request { try Command.parse(a, environment: [:]).request }
    private func report(_ state: VPNReport.State, _ chosen: [VPNApp], listening: Bool = true) -> VPNReport {
        VPNReport(on: state != .off, proven: state == .on, checkedAt: nil, traffic: .init("vpn", ""), listening: listening, returned: nil, state: state, note: nil, todo: nil, by: "apps", ifDown: "stop", apps: VPNApp.allCases.map { .init($0, chosen: chosen.contains($0), state: "waiting", port: $0.port(from: 48731), last: nil) }, vendors: [], exit: nil, checks: [], desktop: nil, engine: .init("not_needed"), outage: nil)
    }
    @Test func readsAndChanges() throws {
        for words in [["vpn"], ["vpn", "show"]] { #expect(try Command.parse(words, environment: [:]).request.verb == "vpn-state") }
        let far = try parse("vpn", "show", "--on", "mini"); #expect(far.verb == "show" && far.args["topic"] == "vpn" && far.args["mac"] == "mini")
        #expect(try parse("vpn", "off", "--all").args["on"] == "all" && parse("vpn", "check").args["action"] == "check")
        let c = try parse("vpn", "configure", "--apps", "codex,claude"); #expect(c.args == ["action": "configure", "apps": .array(["codex", "claude"])])
        #expect(try parse("vpn", "configure", "--vendors", "openai", "--on", "mini").args == ["action": "configure", "vendors": .array(["openai"]), "on": "mini"])
        let long = "a-rather-long-name.of-a-proxy-server.example-company-network.example:1080"; #expect(try parse("vpn", "configure", "--kind", "socks5", "--endpoint", long).args["endpoint"] == .string(long))
        for bad in [["vpn", "configure"], ["vpn", "configure", "--by", "luck"], ["vpn", "run", "codex", "exec"], ["vpn", "show", "extra"]] { #expect(throws: Failure.self, "\(bad)") { if try vpnStart(bad) == nil { _ = try Command.parse(bad, environment: [:]) } } }
    }
    /// One yes or no in a few words.
    @Test func aYesOrNo() throws {
        #expect(try parse("vpn", "app", "claude-app", "yes").args == ["action": "choose", "apps": .object(["claude-app": true]), "timeout_s": 30]); #expect(try parse("vpn", "site", "claude.ai", "no", "--on", "mini").args == ["action": "choose", "sites": .object(["claude.ai": false]), "on": "mini", "timeout_s": 30])
        #expect(try parse("vpn", "provider", "gemini", "yes").args == ["action": "choose", "providers": .object(["gemini": true]), "timeout_s": 30]); #expect(try parse("vpn", "provider", "openai", "off", "--all").args["providers"] == .object(["openai": false]))
        #expect(throws: (any Error).self) { try parse("vpn", "provider") }; #expect(throws: (any Error).self) { try parse("vpn", "provider", "google", "maybe") }
        #expect(try parse("vpn", "only", "claude", "--all").args == ["action": "choose", "only": "claude", "on": "all", "timeout_s": 30]); #expect(try parse("vpn", "test").args["action"] == "test"); #expect(try parse("vpn", "apps").verb == "vpn-apps" && parse("vpn", "apps", "--all").args == ["all": true])
        let far = try parse("vpn", "apps", "--on", "mini"); #expect(far.verb == "vpn" && far.args["action"] == "apps" && far.args["on"] == "mini")
        for bad in [["vpn", "app", "claude"], ["vpn", "app", "claude", "perhaps"], ["vpn", "site"], ["vpn", "only", "codex"], ["vpn", "app", "claude", "yes", "now"]] { #expect(throws: Failure.self, "\(bad)") { _ = try Command.parse(bad, environment: [:]) } }
    }
    /// One, a few or all of them. What several Macs may be sent is the helper's to say.
    @Test func severalMacs() throws {
        #expect(try parse("vpn", "on", "--on", "mini, air").args["on"] == .array(["mini", "air"])); #expect(try parse("awake", "mode", "auto", "--on", "all").args["on"] == "all"); #expect(try parse("awake", "set", "display", "on", "--on", "mini,air").args["on"] == .array(["mini", "air"]))
        let all = try parse("awake", "--on", "all"); #expect(all.verb == "fleet-settings" && all.args["about"] == "awake" && all.args["on"] == nil); #expect(try parse("awake", "--on", "mini").verb == "awake")
        for bad in [["vpn", "on", "--on", "mini,"], ["vpn", "on", "--on", "mini,all"]] { #expect(throws: Failure.self, "\(bad)") { _ = try Command.parse(bad, environment: [:]) } }
    }
    /// The app gets both spellings, and is not started at all when that cannot be done.
    @Test func startingAnApp() throws {
        var started: [(words: [String], add: [String: String])] = []; func start(_ w: [String], _ a: [String: String]) { started.append((w, a)) }
        func said(_ r: VPNReport) -> (Request) throws -> Answer { { q in #expect(q.verb == "vpn-state"); return Answer(req: q.id, text: "", data: Wire.value(r)) } }
        #expect(try vpnStart(["vpn", "run", "codex", "--", "exec", "--help"], ask: said(report(.on, [.codex])), start: start) == "")
        #expect(started.count == 1 && started[0].words == ["codex", "exec", "--help"] && started[0].add["https_proxy"] == "http://127.0.0.1:48732" && started[0].add["HTTPS_PROXY"] == "http://127.0.0.1:48732" && started[0].add["NO_PROXY"] == "localhost,127.0.0.1,::1")
        #expect(try vpnStart(["vpn", "env", "claude"], ask: said(report(.stopped, [.claude])), start: start)?.contains("export HTTPS_PROXY='http://127.0.0.1:48733'") == true)      // still its way when the VPN has dropped
        for (r, app) in [(report(.off, [.codex]), "codex"), (report(.on, [.claude]), "codex"), (report(.on, []), "antigravity")] { #expect(throws: Failure.self) { try vpnStart(["vpn", "run", app], ask: said(r), start: start) } }
        #expect(throws: Failure.self) { try vpnStart(["vpn", "run", "codex"], ask: said(report(.failed, [.codex], listening: false)), start: start) }          // somebody else may be answering on that port
        #expect(throws: Failure.self) { try vpnStart(["vpn", "run", "codex"], ask: { _ in throw Failure(.appDown, "No helper.") }, start: start) }; #expect(started.count == 1)
        #expect(try vpnStart(["vpn", "on"], start: start) == nil)
        // For an alias: also started when the VPN is off, never when it is on and cannot be used.
        #expect(try vpnStart(["vpn", "run", "claude", "--if-on", "--", "-p"], ask: said(report(.off, [.claude])), start: start) == ""); #expect(started.last?.words == ["claude", "-p"] && started.last?.add.isEmpty == true)
        #expect(throws: Failure.self) { try vpnStart(["vpn", "run", "claude", "--if-on"], ask: said(report(.failed, [.claude], listening: false)), start: start) }; #expect(throws: Failure.self) { try vpnStart(["vpn", "run", "claude", "--if-on"], ask: { _ in throw Failure(.appDown, "No helper.") }, start: start) }; #expect(started.count == 2)
    }
}
