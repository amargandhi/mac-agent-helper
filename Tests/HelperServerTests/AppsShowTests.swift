import Foundation
import HelperCore
import Testing
@testable import HelperServer

struct AppsShowTests {
    private func t(_ id: String, _ v: String, _ b: String? = nil, _ k: ToolVersion.Kind = .app, ssh: Bool? = nil, selected: Bool? = nil) -> ToolVersion { var t = ToolVersion(id: id, title: AgentTools.title(id) ?? id, version: v, build: b, kind: k, selected: selected); t.ssh = ssh; return t }
    private func mac(_ id: String, _ title: String, _ tools: [ToolVersion]?, _ s: Freshness = .live) -> MacSnapshot { var m = MacSnapshot(id: id, title: title, takenAt: Date().addingTimeInterval(-10800), state: s); m.tools = tools; return m }
    private var macs: [MacSnapshot] { [
        mac("pro", "Pro", [t("com.t3tools.t3code", "0.1.18"), t("com.conductor.app", "0.64.3"), t(AgentTools.xcode, "27.3", "27C47", .developer, selected: true), t("claude", "2.1.358", nil, .command, ssh: false), t("node", "26.8.1", nil, .command, ssh: false), t("node#24.13.0", "24.13.0", nil, .command, ssh: true)]),
        mac("mini", "Mini", [t("com.t3tools.t3code", "0.1.18"), t(AgentTools.xcode, "27.2", "27B52", .developer, selected: true), t(AgentTools.xcode + "#26.4-26E1", "26.4", "26E1", .developer, selected: false), t("claude", "2.1.358", nil, .command, ssh: true), t("codex", "", nil, .command)]),
        mac("air", "Air", [t("com.t3tools.t3code", "0.1.2")], .lastKnown)] }

    @Test func whatDiffersComesFirstAndAMacThatIsAwayIsNotCompared() {
        let l = AppsWords.lines(macs)
        #expect(l == ["Different versions:", "  Xcode: Pro 27.3 (27C47), Mini 27.2 (27B52).", "Not on every Mac:", "  Conductor 0.64.3: on Pro. Not on Mini.", "  Node 26.8.1 and 24.13.0: on Pro. Not on Mini.", "Same on all 2 Macs that replied: T3 Code 0.1.18, Claude Code 2.1.358.",
                      "Installed, version not known: Codex command on Mini.", "Air: not known now. Last reply 3 h ago.", "Pro: SSH does not find claude, though installed. Next: MacAgentHelper can ssh"], "\(l)")
    }
    @Test func oneMacIsShownAgainstTheOthers() {
        #expect(AppsWords.lines(macs, on: "mini") == ["Mini, different from another Mac:", "Xcode: 27.2 (27B52) here. Pro 27.3 (27C47).", "Conductor: not installed here. Pro 0.64.3.", "Node: not installed here. Pro 26.8.1 and 24.13.0.", "No difference: T3 Code 0.1.18, Claude Code 2.1.358.", "Installed, version not known: Codex command.", "Also installed, not selected: Xcode 26.4 (26E1)."], "\(AppsWords.lines(macs, on: "mini"))")
        let a = AppsWords.lines(macs, on: "air"); #expect(a.count == 3 && a[1] == "Its last list: T3 Code 0.1.2.")
        #expect(AppsWords.lines([mac("pro", "Pro", [t("com.t3tools.t3code", "0.1.18")])]) == ["Pro: T3 Code 0.1.18."]); #expect(AppsWords.lines([mac("pro", "Pro", nil)]).first?.contains("gave no list") == true)
    }
    @Test func theListIsInThePictureAndTheCommandAnswers() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); #expect(await r.hub.me().tools == nil)
        let none = await r.ask("show", ["topic": "apps"]); #expect(none.error == nil && none.outcome == .partial, "\(none.text)")
        r.w.tools = [t("com.t3tools.t3code", "0.1.18"), t("claude", "2.1.358", nil, .command, ssh: false)]; await r.hub.refreshTools(); #expect(await r.hub.me().tools?.count == 2)
        let a = await r.ask("show", ["topic": "apps"]); #expect(a.error == nil && a.text.contains("T3 Code 0.1.18") && a.text.contains("SSH does not find claude"), "\(a.text)"); #expect(a.facts.first?.id == "pro" && a.facts.first?.values["ssh_misses"] == .array(["claude"]))
        let d = try #require(a.data?["tools"]), all = try Wire.decode([ToolDifference].self, from: d); #expect(all.map(\.id) == ["com.t3tools.t3code", "claude"])
        #expect(await r.ask("show", ["topic": "apps", "at": "2026-12-26T12:00:00Z"]).error?.code == .usage)
        // A read that fails keeps the last list.
        r.w.tools = nil; await r.hub.refreshTools(); #expect(await r.hub.me().tools?.count == 2)
    }
    @Test func sshIsAskedOnlyByName() async throws {
        let r = try await Rig(); defer { r.done() }; let who = Who(Request(verb: "can", caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent)
        let a = try await r.server.router.can(["topic": "ssh"], who, ssh: { [CanCheck("ssh", "plain", "A command sent over SSH", .no, "Finds gh. Installed but not found: claude.")] }); #expect(a.outcome == .complete && a.text.hasPrefix("No · A command sent over SSH"))
        let b = try await r.server.router.can(["topic": "ssh"], who, ssh: { nil }); #expect(b.outcome == .partial && b.text.hasPrefix("Unknown"))
    }
}
