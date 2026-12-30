import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// A yes or no for each app and website, asked for by an agent and by a person.
@Suite struct VPNChosenTests {
    private func proxy(_ r: SetupRig) async -> ProxyConfig { await r.config.proxy }
    /// An agent that may only run tasks may say which app goes through the VPN. It is on the list with its name, and it can be taken back.
    @Test func anAgentMayChooseAndItIsListed() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }
        let a = await r.ask("vpn", ["action": "choose", "apps": .object(["claude": true, "claude-app": true]), "sites": .object(["claude.ai": true])]); #expect(a.error == nil, "\(String(describing: a.error))")
        let p1 = await proxy(r); #expect(p1.through == ["claude", "claude-app"] && p1.web == ["claude.ai"] && p1.by == "chosen" && !p1.enabled)
        let c = try #require(try await r.report().changes.first); #expect(!c.person && c.what == "vpn" && Set(c.fields.map(\.field)).isSuperset(of: ["vpn.through", "vpn.sites"]) && c.undo == "MacAgentHelper setup undo \(c.id)", "\(c)")
        #expect(await r.ask("vpn", ["action": "choose", "apps": .object(["claude-app": false])]).error == nil); let p2 = await proxy(r); #expect(p2.through == ["claude"])
        let last = try #require(try await r.report().changes.first?.id), back = await r.ask("setup-set", ["action": "undo", "id": .string(last)]); #expect(back.error == nil, "\(String(describing: back.error))"); let p3 = await proxy(r); #expect(p3.through == ["claude", "claude-app"])
        // The switch, the file and what macOS asks an administrator for are not part of it.
        #expect(await r.ask("vpn", ["action": "on"]).error?.code == .ownerOnly); for x in ["allow", "restore", " allow", "restore\n"] { #expect(await r.ask("vpn", ["action": .string(x)]).error?.code == .ownerOnly, "\(x)") }; #expect(await r.ask("vpn-import", ["path": "/x.conf", "use": true]).error?.code == .ownerOnly)
        let low = try await SetupRig(.read); defer { low.done() }; #expect(await low.ask("vpn", ["action": "choose", "only": "claude"]).error?.code == .ownerOnly); #expect(await low.ask("vpn-apps").error == nil); #expect(await low.ask("vpn", ["action": "test"]).error == nil)
    }
    @Test func onlyClaudeAndWhatIsNotAChoice() async throws {
        let r = try await SetupRig(.today); defer { r.done() }; #expect(await r.ask("vpn", ["action": "choose", "only": "claude"]).error == nil); let p4 = await proxy(r); #expect(p4.through == ["claude", "claude-app"] && p4.web?.sorted() == VPNVendor.anthropic.sites.sorted())
        for bad: [String: JSONValue] in [[:], ["apps": .object([:])], ["apps": .array(["claude"])], ["apps": .object(["claude": "yes"])], ["only": "codex"], ["only": "claude", "apps": .object(["codex": true])]] { #expect(await r.ask("vpn", ["action": "choose"].merging(bad) { $1 }).error?.code == .usage, "\(bad)") }
        // The older ways still work, and each replaces the other.
        #expect(await r.ask("vpn", ["action": "configure", "vendors": .array(["openai"])]).error == nil); let p5 = await proxy(r); #expect(p5.by == "vendors")
    }
    /// The same choices in the list of all settings.
    @Test func throughTheSettings() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let a = await r.set(["vpn.through": .array(["claude", "com.example.editor"]), "vpn.sites": .array(["Claude.ai"])]); #expect(a.error == nil, "\(String(describing: a.error))")
        let p6 = await proxy(r); #expect(p6.by == "chosen" && p6.through == ["claude", "com.example.editor"] && p6.web == ["claude.ai"]); #expect(try await r.value("vpn.by") == "chosen")
        #expect(await r.set(["vpn.sites": .array(["not a site"])]).error?.code == .usage); #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); let p7 = await proxy(r); #expect(p7.web == [] || p7.web == nil)
    }
    /// One step for the owner: added, chosen and tried. For a Mac where nothing was chosen it is Claude, and nothing else.
    @Test func aFileInOneStep() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let a = await r.ask("vpn-import", ["path": "/x/us.conf", "use": true], as: Rig.app); #expect(a.error == nil && a.data?["answer"] == "unchecked" && a.data?["secret_file"] == "x.conf", "\(a)")
        let p = await proxy(r); #expect(p.kind == "wireguard" && p.secretFile == "x.conf" && p.isChosen && p.through == ["claude", "claude-app"] && !p.enabled)
        #expect(await r.ask("vpn", ["action": "choose", "only": "claude"], as: Rig.app).error == nil); _ = await r.ask("vpn", ["action": "choose", "apps": .object(["codex": true])], as: Rig.app); _ = await r.ask("vpn-import", ["path": "/x/uk.conf", "use": true], as: Rig.app); let p8 = await proxy(r); #expect(p8.through == ["claude", "claude-app", "codex"])      // another file changes no choice
    }
    @Test func theWords() {
        let apps = [VPNChoices.App(id: "claude", title: "Claude Code", kind: .agent, through: true, start: "command", path: nil), .init(id: "codex", title: "Codex", kind: .agent, through: false, start: "command", path: nil), .init(id: "com.apple.Safari", title: "Safari", kind: .browser, through: true, start: "app", path: nil), .init(id: "com.google.Chrome", title: "Google Chrome", kind: .browser, through: false, start: "app", path: nil)]
        let c = VPNChoices(active: true, apps: apps, sites: [.init("claude.ai", through: true), .init("claude.com", through: false)], setting: .ask, more: 3), t = Say.vpnChoices(c)
        #expect(t.contains("Apps through the VPN: Claude Code (claude).") && t.contains("Websites through the VPN in browsers: claude.ai.") && t.contains { $0.hasPrefix("3 more apps") } && t.contains { $0.contains("administrator") }, "\(t)")
        var s = ProxyStatus(state: .on, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: ""); s.vpn = VPNReport(on: true, proven: true, checkedAt: nil, traffic: .init("vpn", ""), listening: true, returned: nil, state: .on, note: nil, todo: nil, by: "chosen", ifDown: "stop", apps: [], vendors: [], exit: nil, checks: [], desktop: nil, engine: .init("ready"), outage: nil); s.vpn?.choices = c
        #expect(s.scope == "Covers Claude Code, and claude.ai in browsers, but not in Google Chrome. Everything else goes direct.", "\(s.scope)")
    }
}
