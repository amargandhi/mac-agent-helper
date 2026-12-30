import Foundation
import Testing
@testable import HelperServer
import HelperCore

@Suite struct VPNTests {
    @Test func readingLeavesNoTraceAndKnowsItsAge() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        #expect(await r.ask("vpn-state", id: "r_look").error == nil && r.w.acts.isEmpty); #expect(await r.ask("show", ["topic": "request", "id": "r_look"]).error?.code == .notFound)
        var m = MacSnapshot(id: "pro", title: "Pro"); m.state = .live; m.proxy = ProxyStatus(state: .on, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: "")
        m.proxy!.takenAt = Date().addingTimeInterval(-300); let old = Say.vpnFact(m, me: "pro"); #expect(old.state == .lastKnown && (299...302).contains(old.ageSeconds ?? 0))
        m.proxy!.takenAt = Date(); #expect(Say.vpnFact(m, me: "pro").state == .live); m.proxy = nil; #expect(Say.vpnFact(m, me: "pro").state == .unknown)
    }
    /// The words say what the proxy does with each site, no more.
    @Test func theWordsMatchTheRules() throws {
        func status(_ by: String, _ apps: [VPNApp], _ d: [String], _ down: String = "stop") -> ProxyStatus {
            var p = ProxyStatus(state: .on, provider: nil, domains: d, exitIP: nil, checkedAt: nil, blockIfDown: down == "stop", covers: [], message: "")
            p.vpn = VPNReport(on: true, proven: true, checkedAt: Date(), traffic: .init("vpn", "x"), listening: true, returned: nil, state: .on, note: nil, todo: nil, by: by, ifDown: down, apps: VPNApp.allCases.map { .init($0, chosen: apps.contains($0), state: "waiting", port: nil, last: nil) }, vendors: VPNVendor.allCases.map { .init($0, chosen: VPNVendor.chosen(in: d).contains($0)) }, exit: nil, checks: [], desktop: nil, engine: .init("not_needed"), outage: nil); return p }
        let one = status("vendors", [], ["openai.com"]); #expect(one.scope == "Covers “openai.com”, with everything under it, for apps that use this proxy."); #expect(!Say.vpn(one).contains("Anthropic") && !Say.vpn(one).contains("Claude")); #expect(Say.vpnValues(one)["domains"] == .array(["openai.com"]) && Say.vpnValues(one)["covers"] == .string(one.scope))
        #expect(status("vendors", [], VPNVendor.openai.sites + ["a.example", "b.example"], "direct").scope == "Covers OpenAI, “a.example” and “b.example”, with everything under them, for apps that use this proxy."); #expect(Say.vpn(status("vendors", [], ["openai.com"], "direct")).contains("If the VPN drops, they are sent direct."))
        let codex = status("apps", [.codex], []); #expect(codex.scope == "Covers Codex only, and only its connections to OpenAI, Anthropic and Google." && Say.vpnValues(codex)["apps"] == .array(["codex"]) && !Say.vpn(codex).contains("Claude Code")); #expect(status("apps", [.codex, .claude], ["a.example"]).scope == "Covers Codex and Claude Code only, and only their connections to OpenAI, Anthropic, Google and “a.example”.")
        #expect(Router.vpnData(codex)["scope"] == .string(codex.scope) && Router.vpnData(codex)["proven"] == true)
        // Nothing is claimed beyond what a check saw, and that each app can be chosen alone is always explained.
        var some = status("vendors", [], VPNVendor.openai.sites + VPNVendor.google.sites + ["a.example"]); some.vpn!.checks = [.init(app: nil, vendor: .openai, route: .vpn, through: true, address: nil, code: nil, at: Date(), seenBy: "vendor")]; #expect(Say.vpn(some).contains("Not confirmed by the last check: Google, \"a.example\".") && Say.vpnValues(some)["unconfirmed"] == .array(["Google", "\"a.example\""]), "\(Say.vpn(some))"); #expect(Say.vpn(some).contains("MacAgentHelper vpn apps") && Say.vpn(codex).contains("MacAgentHelper vpn apps"))
        some.vpn!.proven = false; some.vpn!.state = .connecting; #expect(Say.vpn(some).contains("When it works: Covers OpenAI"))
        #expect(status("apps", [], []).scope == "No app chosen." && status("vendors", [], []).scope == "No provider chosen.")
    }
    @Test func whatIsRefused() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let before = await r.config.proxy
        for bad: [String: JSONValue] in [["speed": "fast"], ["kind": "magic"], ["apps": .array(["claude-app"])], ["apps": .array(["antigravity"])], ["vendors": .array(["cursor"])], ["apps": .array(["codex"]), "vendors": .array(["openai"])], ["secret_file": "/etc/x"]] {
            #expect(await r.ask("vpn", ["action": "configure"].merging(bad) { $1 }).error?.code == .usage, "\(bad)")
        }
        for d in [true, false] { #expect(await r.ask("vpn", ["action": "configure", "block_if_down": .bool(d)]).error?.code == .ownerOnly); #expect(await r.set(["vpn.if_down": d ? "stop" : "direct"]).error?.code == .ownerOnly) }; #expect(await r.ask("vpn-import", ["path": "/tmp/x"]).error?.code == .ownerOnly); #expect(await r.config.proxy == before)
    }
    /// One scope at a time, by either way in.
    @Test func choosingOneClearsTheOther() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let sites = (VPNVendor.openai.sites + ["extra.example"]).map { JSONValue.string($0) }
        #expect(await r.ask("vpn", ["action": "configure", "domains": .array(sites)]).error == nil)
        #expect(await r.ask("vpn", ["action": "configure", "apps": .array(["codex"])]).error == nil); var p = await r.config.proxy; #expect(p.routesByApp && p.apps == ["codex"] && p.domains == ["extra.example"])
        #expect(await r.ask("vpn", ["action": "configure", "vendors": .array(["anthropic"])]).error == nil); p = await r.config.proxy; #expect(!p.routesByApp && p.apps == nil && p.domains == VPNVendor.anthropic.sites + ["extra.example"])
        #expect(await r.set(["vpn.apps": "claude"]).error == nil); p = await r.config.proxy; #expect(p.routesByApp && p.apps == ["claude"] && p.domains == ["extra.example"])
        #expect(await r.set(["vpn.vendors": "openai", "vpn.apps": "claude"]).error?.code == .usage)
        // Another kind with the same server, in one go.
        #expect(await r.set(["vpn.kind": "http", "vpn.server": "vpn.example:1080"]).error == nil); #expect(await r.set(["vpn.kind": "socks5", "vpn.server": "vpn.example:1080"]).error == nil); p = await r.config.proxy; #expect(p.kind == "socks5" && p.endpoint == "vpn.example:1080"); #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(await r.ask("setup-set", ["action": "undo"]).error == nil)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); p = await r.config.proxy; #expect(!p.routesByApp && p.apps == nil && p.domains == VPNVendor.anthropic.sites + ["extra.example"])
    }
}
