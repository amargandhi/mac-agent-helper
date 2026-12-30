import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Two Macs set up by one agent, with every service simulated. The second one has no helper until the app is installed there.
@Suite struct SetupWholeTests {
    private let said: [String: JSONValue] = ["owner_said": "Set up this Mac and the studio one for me"]

    @Test func onlyTheOwnerOrAnAgentAtManageMayInstallOnAnotherMac() async throws {
        for l in AgentAccess.allCases {
            let r = try await SetupRig(l); defer { r.done() }
            let a = await r.ask("install", ["on": "studio.local"].merging(said) { $1 })
            if l == .manage { #expect(a.error == nil && a.data?["allowed"] == true, "\(a.error?.message ?? "")") } else { #expect(a.error?.code == .ownerOnly && a.data == nil && a.error?.message.hasPrefix("Manage access required") == true, "\(l)") }
            #expect(await r.ask("install", ["on": "studio.local"]).error?.code == .ownerOnly); #expect(await r.ask("install", ["on": "studio.local", "owner_said": " "]).error?.code == .ownerOnly)
            #expect(await r.ask("install", ["on": "studio.local", "installed": true].merging(l == .manage ? [:] : said) { $1 }).error?.code == .ownerOnly)
            #expect(await r.ask("install", ["on": "studio.local"], as: Rig.app).data?["allowed"] == true)
            for f in [["on": "studio.local"], ["on": "studio.local", "owner": true]] as [[String: JSONValue]] { #expect(await r.ask("install", f.merging(said) { $1 }, as: Rig.far, via: "mini").error?.code == .ownerOnly, "\(l)") }     // never through another Mac
            #expect(await r.config.peers.map(\.id) == ["mini"])
        }
    }
    /// Removing the app is for a person alone: whatever the level, whatever the agent says the owner said, and never through another Mac.
    @Test func onlyAPersonMayRemoveTheApp() async throws {
        func from(_ app: Bool) -> PeerInfo { var p = PeerInfo(pid: 1); p.fromApp = app; return p }
        let window = PeerInfo(pid: 1, hasTerminal: true), me: [String: JSONValue] = ["owner": true]
        for l in AgentAccess.allCases {
            let r = try await SetupRig(l); defer { r.done() }
            for a in [[:], said, me, said.merging(me) { $1 }] as [[String: JSONValue]] {
                #expect(await r.ask("uninstall", a).error?.code == .ownerOnly); #expect(await r.ask("uninstall", a, as: Rig.far, via: "mini").error?.code == .ownerOnly); #expect(await r.ask("uninstall", a, as: from(false)).error?.code == .ownerOnly)
            }
            for who in [Rig.app, window, from(true)] { #expect(await r.ask("uninstall", me, as: who).data?["allowed"] == true) }
            #expect(await r.ask("uninstall", as: window).error?.code == .ownerOnly); #expect(await r.ask("uninstall", as: from(true)).error?.code == .ownerOnly)
            #expect(await r.ask("uninstall", ["on": "mini"], as: Rig.app).error != nil); #expect(await r.ask("uninstall", ["force": true], as: Rig.app).error?.code == .usage)
            // The remover the app started can also switch the VPN off, and nothing else.
            #expect(await r.ask("vpn", ["action": "off", "owner": true], as: from(true)).error == nil)
            #expect(await r.ask("vpn", ["action": "on", "owner": true], as: from(true)).error?.code == .ownerOnly); #expect(await r.ask("set", ["usageMinutes": 20, "owner": true], as: from(true)).error?.code == .ownerOnly)
        }
    }
    @Test func theQuestionChangesNothingAndIsNeverSentOn() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let was = Wire.value(await r.config), calls = r.w.acts.filter { $0.hasPrefix("call") }.count
        #expect(await r.ask("install", ["on": "mini", "replace_newer": true].merging(said) { $1 }).data?["allowed"] == true)      // one on the list is asked about here too
        #expect(Wire.value(await r.config) == was && r.w.acts.filter { $0.hasPrefix("call") }.count == calls)
        for bad in ["-oProxyCommand=x", "a b", "a;b", "a/b", "$(x)", "pro", ""] { #expect(await r.ask("install", ["on": .string(bad)].merging(said) { $1 }).error?.code == .usage, "\(bad)") }
        #expect(await r.ask("install", ["on": "studio", "force": true].merging(said) { $1 }).error?.code == .usage); #expect(await r.ask("install", said).error?.code == .usage)
        // Installed again on one that is there: nothing on the list changes.
        let done = await r.ask("install", ["on": "mini", "installed": true].merging(said) { $1 })
        #expect(done.error == nil && done.text == "\"Mini\" is on the list."); #expect(Wire.value(await r.config) == was)
    }

    /// No step may wait for a time to pass. A busy Mac can be slow once, a step that waits is slow each time.
    @Test func anAgentSetsUpTwoMacsInOneGo() async throws {
        var took: [Duration] = []; repeat { took.append(try await setUpTwo()) } while took.last! >= .seconds(5) && took.count < 5
        #expect(took.last! < .seconds(5), "\(took)")
    }
    private func setUpTwo() async throws -> Duration {
        let clock = ContinuousClock(), from = clock.now; var at: [(String, Duration)] = []; func lap(_ s: String) { at.append((s, clock.now - from)) }
        let a = try await SetupRig(new: true, .manage); defer { a.w.link = nil; a.done() }          // the person chose Manage here, once
        a.w.accounts = [AccountUsage(id: "claude/a1", provider: .claude, email: "a1@example.com", displayName: "Work", signedInOn: ["pro"], limits: Reading([], state: .live, source: "test"))]; await a.server.hub.refreshAccounts()
        a.w.link = { _ in Answer(req: "x", outcome: .notDone, text: "", error: Failure(.peerDown, "There is no helper there.")) }
        #expect(await a.ask("setup", ["on": "studio"]).error != nil)

        // 1. What is here.
        let first = try await a.report()
        #expect(first.fields.contains { $0.id == "accounts.names" } && first.fields.contains { $0.id == "drives.names" }); #expect(await !a.config.setupDone); lap("looked")
        #expect(await a.ask("setup-set", ["action": "step", "text": "Installing on the other Mac"]).error == nil)

        // 2. May it install there? Then the installer runs, which is simulated: a new helper starts on the other Mac.
        #expect(await a.ask("install", ["on": "studio"].merging(said) { $1 }).data?["allowed"] == true)
        let b = try await SetupRig(new: true); defer { b.done() }
        a.w.link = { q in await b.server.router.answer(q, peer: Rig.far) }
        let i = await a.ask("install", ["on": "studio", "installed": true].merging(said) { $1 }); #expect(i.error == nil && i.next == ["MacAgentHelper setup --on studio"], "\(i.error?.message ?? "")"); lap("installed")
        let mac = try #require(await a.config.peers.first); #expect(mac.id == "studio" && !mac.syncChats)
        guard case .array(let list)? = try await a.value("macs.others") else { Issue.record("no list of Macs"); return .zero }; #expect(list.count == 1 && list[0]["shareChats"] == false)

        // 3. Everything else on this Mac, in one go.
        let s = await a.set(["accounts.names": .object(["claude/a1": "Work"]), "drives.names.d1": "Work SSD", "macs.share_chats": false, "awake.mode": "auto", "history.on": false, "prices.auto": true, "access.level": "manage"], said)
        #expect(s.error == nil, "\(s.error?.message ?? "")"); #expect(await a.config.driveLabels["d1"]?.label == "Work SSD"); #expect(try await a.report().access.level == "manage"); lap("chose")

        // 4. The new Mac starts at Run tasks. An agent can look, and only a person there can allow it more.
        let there = try Wire.decode(SetupReport.self, from: #require(await a.ask("setup", ["on": "studio"]).data)); #expect(there.access.level == "tasks" && there.fields.filter { $0.level == "manage" }.allSatisfy { !$0.mayChange })
        #expect(await a.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage"]), "on": "studio"].merging(said) { $1 }).error?.code == .ownerOnly)
        #expect(await a.ask("setup-set", ["action": "set", "values": .object(["prices.auto": true]), "on": "studio"].merging(said) { $1 }).error?.code == .ownerOnly); #expect(try await b.report().access.level == "tasks"); lap("other Mac")
        // Once a person has, the same agent finishes it from here.
        #expect(await b.set(["access.level": "manage"], as: Rig.app).error == nil)
        let far = await a.ask("setup-set", ["action": "set", "values": .object(["prices.auto": false, "awake.mode": "on"]), "on": "studio"]); #expect(far.error == nil, "\(far.error?.message ?? "")"); #expect(await b.config.awakeMode == .on)

        // 5. Finished, with what is left for the person.
        let d = await a.ask("setup-set", ["action": "done"]); #expect(d.error == nil, "\(d.error?.message ?? "")")
        let end = try await a.report(), p = try #require(end.progress); #expect(await a.config.setupDone); #expect(p.finishedAt != nil && p.failed == nil)
        #expect(p.left.contains { $0.what.contains("Studio") } && p.left.allSatisfy { $0.who == "person" }, "\(p.left.map(\.what))"); #expect(!end.changes.isEmpty); lap("finished")
        // One step back takes the Mac off the list and touches nothing there.
        print("Set-up of two simulated Macs: " + at.map { "\($0.0) \(Int($0.1 / .milliseconds(1))) ms" }.joined(separator: ", "))
        return clock.now - from
    }
}
