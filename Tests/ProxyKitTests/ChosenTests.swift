import CFNetwork
import Foundation
import HelperCore
import Testing
@testable import ProxyKit

private let claudeApp = "com.anthropic.claudefordesktop", safari = "com.apple.Safari", chrome = "com.google.Chrome"
/// Who macOS says is asking on the desktop port.
private final class Who: @unchecked Sendable { private let lock = NSLock(); private var id: String?
    var now: String? { get { lock.lock(); defer { lock.unlock() }; return id } set { lock.lock(); id = newValue; lock.unlock() } } }

private final class Open: @unchecked Sendable { private let lock = NSLock(); private var all: [OpenApp] = []
    var now: [OpenApp] { get { lock.lock(); defer { lock.unlock() }; return all } set { lock.lock(); all = newValue; lock.unlock() } } }

/// A yes or no for each app and each website.
@Suite(.serialized) struct ChosenTests {
    /// Made-up apps: a browser, one other, and Claude's.
    private static func apps(_ at: URL) throws -> AppFinder {
        for (name, id, web) in [("Safari", safari, true), ("Google Chrome", chrome, true), ("Claude", claudeApp, false), ("Editor", "com.example.editor", false)] {
            let c = at.appending(path: "\(name).app/Contents"); try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
            var i: [String: Any] = ["CFBundleIdentifier": id]; if web { i["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["http", "https"]]] }
            try PropertyListSerialization.data(fromPropertyList: i, format: .xml, options: 0).write(to: c.appending(path: "Info.plist"))
        }
        let bin = at.appending(path: "bin"); try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true); try Data("#!/bin/sh\n".utf8).write(to: bin.appending(path: "claude")); chmod(bin.appending(path: "claude").path, 0o755)
        return AppFinder(folders: [at.path], commands: [bin.path])
    }
    private func world(_ who: Who, locked: Bool = false, says: Bool = true, _ change: (inout ProxyConfig) -> Void = { _ in }) async throws -> World {
        let w = try await World(change); _ = await w.vpn.stop(); w.parts.finder = try Self.apps(w.folder.appending(path: "apps")); w.parts.asker = { _ in who.now }; let d = w.direct
        w.parts.sites.web = { URL(string: "http://\($0):443/close")! }; w.parts.sites.own = URL(string: "http://127.0.0.1:\(d.port)/close")!
        if locked { await w.desktop.lock(says: says) }; _ = await w.restart(); return w
    }
    private func pac(_ w: World) async throws -> String { String(decoding: try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(w.base)/proxy.pac")!).0, as: UTF8.self) }
    /// What an app of macOS does with that file, asked of macOS itself.
    private func way(_ script: String, _ url: String) -> String {
        var e: Unmanaged<CFError>?; let a = CFNetworkCopyProxiesForAutoConfigurationScript(script as CFString, URL(string: url)! as CFURL, &e)?.takeRetainedValue() as? [[String: Any]]
        let p = a?.first; return (p?[kCFProxyTypeKey as String] as? String) == (kCFProxyTypeNone as String) ? "direct" : "\(p?[kCFProxyHostNameKey as String] ?? "?"):\(p?[kCFProxyPortNumberKey as String] ?? "?")"
    }

    /// The owner's wish: Claude Code, the Claude app and Claude's websites, and nothing else.
    @Test func onlyClaude() async throws {
        let who = Who(), w = try await world(who); var s = try await w.vpn.choose(.claude); #expect(s.vpn?.by == "chosen" && s.vpn?.choices?.active == true)
        s = try await w.vpn.set(on: true); let r = try #require(s.vpn); #expect(r.state == .on && r.exit?.code == "NL" && s.scope == "Covers Claude Code and Claude app to Anthropic, and anthropic.com, claude.ai, claude.com and claudeusercontent.com in browsers. Everything else goes direct.", "\(s.scope)")
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP); #expect(try Visit(w.port(.claude), "github.com:443").ask() == homeIP)
        #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP); #expect(try Visit(w.port(.t3), "api.anthropic.com:443").ask() == homeIP)
        for b in [claudeApp, safari, chrome, nil] { who.now = b; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP, "\(b ?? "nobody known")"); #expect(try Visit(w.port(nil), "www.claude.com:443").ask() == vpnIP) }
        who.now = "com.example.editor"; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == homeIP)            // another app that asks for the same site
        who.now = safari; #expect(try Visit(w.port(nil), "chatgpt.com:443").ask() == homeIP); #expect(try Visit(w.port(nil), "example.com:443").ask() == homeIP)
        // macOS itself reads the file the same way.
        let p = try await pac(w), us = "127.0.0.1:\(w.base)"; for u in ["https://claude.ai/", "https://claude.com/explore", "https://www.anthropic.com/", "https://api.anthropic.com/v1"] { #expect(way(p, u) == us, "\(u)") }
        for u in ["https://apple.com/", "https://notclaude.ai/", "https://claude.ai.example.com/", "https://chatgpt.com/", "https://github.com/"] { #expect(way(p, u) == "direct", "\(u)") }
        let c = try #require(await w.report.choices); #expect(c.setting == .ready && c.apps.map(\.id) == ["claude", "claude-app", chrome, safari] && c.apps.allSatisfy(\.through) && c.more == 1 && c.sites.map(\.id) == ["anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com"], "\(c)")
        #expect(c.apps.first { $0.id == chrome }?.state == "through" && c.apps.first { $0.id == "claude" }?.start == "command"); await w.end()
    }
    /// The owner's case, 30 December 2026: T3 Code carries Claude and Codex. By destination its Claude goes through the VPN and its Codex goes direct, and Gemini can be added on its own.
    @Test func byDestinationNotByApp() async throws {
        let who = Who(), w = try await world(who)
        _ = try await w.vpn.choose(VPNChange(apps: ["t3": true, "claude": true], providers: [.anthropic: true], only: true)); _ = try await w.vpn.set(on: true)
        #expect(try Visit(w.port(.t3), "api.anthropic.com:443").ask() == vpnIP); #expect(try Visit(w.port(.t3), "api.openai.com:443").ask() == homeIP); #expect(try Visit(w.port(.t3), "chatgpt.com:443").ask() == homeIP)
        _ = try await w.vpn.choose(VPNChange(providers: [.google: true]))
        #expect(try Visit(w.port(.t3), "generativelanguage.googleapis.com:443").ask() == vpnIP); #expect(try Visit(w.port(.claude), "cloudcode-pa.googleapis.com:443").ask() == vpnIP)
        #expect(try Visit(w.port(.t3), "api.openai.com:443").ask() == homeIP); #expect(try Visit(w.port(.codex), "generativelanguage.googleapis.com:443").ask() == homeIP)      // an app that is not chosen stays direct
        _ = try await w.vpn.choose(VPNChange(providers: [.anthropic: false]))
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == homeIP); #expect(try Visit(w.port(.t3), "generativelanguage.googleapis.com:443").ask() == vpnIP)
        let k = await w.context.config.value.proxy; #expect(k.providers == ["google"] && k.through == ["claude", "t3"])
        let r = await w.report; #expect(r.choices?.providers?.filter(\.through).map(\.id) == ["google"] && r.vendors.filter(\.chosen).map(\.id) == ["google"], "\(String(describing: r.choices?.providers))")
        // Ticking another app adds no destination: it only sends what is chosen.
        _ = try await w.vpn.choose(VPNChange(apps: ["codex": true])); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP); #expect(await w.context.config.value.proxy.providers == ["google"])
        await w.end()
    }
    /// Found in review: a provider turned off goes direct from every chosen app, even while its sites are also ticked as websites. Browsers keep their websites as ticked.
    @Test func aProviderOffWinsForApps() async throws {
        let who = Who(), w = try await world(who)
        _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP)
        _ = try await w.vpn.choose(VPNChange(providers: [.anthropic: false]))
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == homeIP); #expect(try Visit(w.port(.claude), "claude.ai:443").ask() == homeIP)
        _ = try await w.vpn.choose(VPNChange(apps: ["codex": true], sites: ["chatgpt.com": true], providers: [.google: true]))
        #expect(try Visit(w.port(.codex), "chatgpt.com:443").ask() == homeIP); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP)
        who.now = safari; #expect(try Visit(w.port(nil), "chatgpt.com:443").ask() == vpnIP)
        // An app chosen by its bundle ID alone follows the provider's no as well.
        _ = try await w.vpn.choose(VPNChange(apps: ["com.example.editor": true]))
        who.now = "com.example.editor"; #expect(try Visit(w.port(nil), "chatgpt.com:443").ask() == homeIP); #expect(try Visit(w.port(nil), "anthropic.com:443").ask() == homeIP)
        await w.end()
    }
    /// Somebody on "Claude only" in 1.0.0 arrives with Anthropic chosen, and nothing else changed: not the file, not a single route.
    @Test func claudeOnlyFrom100() async throws {
        let who = Who(), w = try await world(who) { $0.by = "chosen"; $0.through = ["claude", "claude-app"]; $0.web = VPNVendor.anthropic.sites; $0.without = nil; $0.apps = nil }
        _ = try await w.vpn.set(on: true); let before = await w.context.config.value.proxy
        #expect(before.providers == nil && before.chosenProviders == [.anthropic])
        let r = await w.report; #expect(r.choices?.providers?.filter(\.through).map(\.id) == ["anthropic"] && r.vendors.filter(\.chosen).map(\.id) == ["anthropic"])
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP); #expect(try Visit(w.port(.t3), "api.anthropic.com:443").ask() == homeIP)
        who.now = claudeApp; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); #expect(try Visit(w.port(nil), "api.openai.com:443").ask() == homeIP)
        let p = try await pac(w), us = "127.0.0.1:\(w.base)"; #expect(way(p, "https://api.anthropic.com/v1") == us && way(p, "https://api.openai.com/v1") == "direct" && way(p, "https://generativelanguage.googleapis.com/") == "direct")
        // The first change keeps Anthropic, written down, and adds no provider for the new app.
        _ = try await w.vpn.choose(VPNChange(apps: ["t3": true])); let after = await w.context.config.value.proxy
        #expect(after.providers == ["anthropic"] && after.through == ["claude", "claude-app", "t3"] && after.web == before.web)
        #expect(try Visit(w.port(.t3), "api.anthropic.com:443").ask() == vpnIP); #expect(try Visit(w.port(.t3), "api.openai.com:443").ask() == homeIP)
        await w.end()
    }
    @Test func oneYesAndOneNo() async throws {
        let who = Who(), w = try await world(who); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true)
        who.now = chrome; let open = try Visit(w.port(nil), "claude.ai:443"); #expect(open.ask() == vpnIP)
        _ = try await w.vpn.choose(VPNChange(apps: [chrome: false], sites: ["https://www.example.com/page": true])); #expect(open.ask() == nil)
        #expect(try Visit(w.port(nil), "claude.ai:443").ask() == homeIP); who.now = safari; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); #expect(try Visit(w.port(nil), "example.com:443").ask() == vpnIP)
        let k = await w.context.config.value.proxy; #expect(k.through == ["claude", "claude-app"] && k.without == [chrome] && k.web?.last == "example.com")
        // The app says no, the website stays for browsers.
        _ = try await w.vpn.choose(VPNChange(apps: ["claude-app": false])); who.now = claudeApp; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == homeIP); #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP)
        // One that was told of a site before goes on asking here, and gets it direct.
        _ = try await w.vpn.choose(VPNChange(sites: ["example.com": false])); who.now = safari; #expect(try Visit(w.port(nil), "example.com:443").ask() == homeIP)
        for bad in [VPNChange(apps: ["com.nobody.here": true]), VPNChange(sites: ["co.uk": true]), VPNChange(sites: ["localhost": true]), VPNChange(sites: ["ftp://claude.ai": true]), VPNChange(sites: ["a@claude.ai": true]), VPNChange()] { await #expect(throws: Failure.self) { _ = try await w.vpn.choose(bad) } }
        #expect(await w.context.config.value.proxy.through == ["claude"]); await w.end()
    }
    /// Only the Claude app, and no website. A program macOS cannot name may be it, so it does not go direct. Going back to an older way takes effect at once.
    @Test func whoCannotBeNamedLeaksNothing() async throws {
        let who = Who(), w = try await world(who); _ = try await w.vpn.choose(VPNChange(apps: ["claude-app": true], only: true)); _ = try await w.vpn.set(on: true)
        for b in [claudeApp, nil] { who.now = b; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP, "\(b ?? "nobody known")") }; who.now = safari; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == homeIP)
        _ = try await w.vpn.choose(.claude); #expect(try Visit(w.port(.claude), "api.openai.com:443").ask() == homeIP); #expect(try await w.vpn.configure { $0.apps = ["claude"]; $0.by = "apps" }.vpn?.by == "apps"); #expect(try Visit(w.port(.claude), "api.openai.com:443").ask() == vpnIP)
        _ = try await w.vpn.configure { $0.by = "chosen" }; #expect(try Visit(w.port(.claude), "api.openai.com:443").ask() == homeIP); await w.end()
    }
    /// A browser put on this Mac while the VPN is on.
    @Test func aNewBrowserLeaksNothing() async throws {
        let who = Who(), w = try await world(who); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); who.now = "org.example.browser"; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP)
        let c = w.folder.appending(path: "apps/New.app/Contents"); try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true); let i: [String: Any] = ["CFBundleIdentifier": "org.example.browser", "CFBundleURLTypes": [["CFBundleURLSchemes": ["https"]]]]
        try PropertyListSerialization.data(fromPropertyList: i, format: .xml, options: 0).write(to: c.appending(path: "Info.plist")); #expect(await w.vpn.choices(all: false).apps.first { $0.id == "org.example.browser" }?.through == true); #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); await w.end()
    }
    /// macOS's window can stay open while somebody thinks. The VPN can still be turned off, and then nothing is changed after it.
    @Test func theQuestionHoldsNothingUp() async throws {
        let w = try await world(Who(), locked: true); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); await w.desktop.think(true)
        let asked = Task { try await w.vpn.allowSites(true) }; #expect(await w.until { await w.desktop.isAsking }); await #expect(throws: Failure.self) { _ = try await w.vpn.allowSites(true) }
        #expect(try await w.vpn.set(on: false).vpn?.state == .off); await w.desktop.think(false); await #expect(throws: Failure.self) { _ = try await asked.value }; #expect(await w.desktop.events.isEmpty); await w.end()
    }
    /// When the VPN goes, chosen apps and websites wait. Nothing of theirs is seen outside.
    @Test func aDropLeaksNothing() async throws {
        let who = Who(), w = try await world(who); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); who.now = safari; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP)
        w.far.drop(); w.direct.forget(); #expect(try Visit(w.port(.claude), "api.anthropic.com:443").status == "503")
        let port = w.port(nil), held = Task.detached { try Visit(port, "claude.ai:443").ask() }                    // a browser's connection waits
        #expect(await w.until { await w.report.state == .stopped }); #expect(try Visit(w.port(.claude), "github.com:443").ask() == homeIP); try await Task.sleep(for: .seconds(2))
        #expect(!w.direct.asked.contains { $0.contains("claude") || $0.contains("anthropic") }); w.far.comeBack(); #expect(await w.until(20) { await w.report.state == .on }); #expect(try await held.value == vpnIP)
        #expect(!w.direct.asked.contains { $0.contains("claude") || $0.contains("anthropic") }); await w.end()
    }
    /// macOS wants an administrator at every change of a network setting, so it is asked once and the address of the file never changes.
    @Test func macOSIsAskedOnce() async throws {
        let who = Who(), w = try await world(who, locked: true); _ = try await w.vpn.choose(.claude); var r = try #require(try await w.vpn.set(on: true).vpn)
        // Browsers still go round it, so it is not said to be on. Claude Code, started with it, does go through.
        #expect(r.on && r.state == .unknown && !r.proven && r.choices?.setting == .ask && r.traffic.now == "unconfirmed" && r.note?.contains("Needs permission") == true, "\(r.state) \(String(describing: r.note))"); #expect(await w.desktop.asked == 0)
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP)
        r = try #require(try await w.vpn.allowSites(true).vpn); #expect(r.state == .on && r.proven && r.traffic.now == "vpn" && r.choices?.setting == .ready); #expect(await w.desktop.asked == 1); let first = await w.desktop.urls.last
        _ = try await w.vpn.set(on: false); r = await w.report; #expect(r.state == .off && r.choices?.setting == .left, "\(r.state) \(String(describing: r.note))"); who.now = safari; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == homeIP)
        #expect(try await pac(w).contains("claude.ai")); #expect(try await w.vpn.allowSites(false).vpn?.choices?.setting == .off); #expect(await w.desktop.events.last == "off"); #expect(first?.query == nil); await w.end()
    }
    /// Claude Code inside the Claude app is given the desktop port for nearly every site, on or off. Its makers' sites go through, and git, npm and the rest still work.
    @Test func claudeCodeInsideTheClaudeApp() async throws {
        let who = Who(), w = try await world(who), inside = "com.anthropic.claude-code"; who.now = inside
        for id in ["claude-app", "claude"] {
            _ = try await w.vpn.choose(VPNChange(apps: [id: true], only: true)); _ = try await w.vpn.set(on: true)
            #expect(try Visit(w.port(nil), "api.anthropic.com:443").ask() == vpnIP, "\(id)"); #expect(try Visit(w.port(nil), "github.com:443").ask() == homeIP, "\(id)")
        }
        _ = try await w.vpn.set(on: false); for h in ["api.anthropic.com:443", "github.com:443"] { #expect(try Visit(w.port(nil), h).ask() == homeIP) }
        _ = try await w.vpn.choose(VPNChange(apps: ["codex": true], only: true)); _ = try await w.vpn.set(on: true); #expect(try Visit(w.port(nil), "api.anthropic.com:443").ask() == homeIP); await w.end()
    }
    /// The setting is there, but the connection in use has another, or another VPN app is on. Browsers go round us then, and it does not say that the VPN is on.
    @Test func anotherConnectionIsInUse() async throws {
        let w = try await world(Who()); _ = try await w.vpn.choose(.claude); #expect(try await w.vpn.set(on: true).vpn?.proven == true)
        w.desktop.told = false; var r = await w.report; #expect(r.state == .unknown && !r.proven && r.traffic.now == "unconfirmed" && r.note?.hasPrefix("Route unconfirmed. ") == true, "\(String(describing: r.note))")
        w.desktop.told = true; r = await w.report; #expect(r.state == .on && r.proven); w.desktop.told = false; #expect(try await w.vpn.choose(VPNChange(apps: ["claude": true], only: true)).vpn != nil); #expect(await w.until { await w.report.proven }); await w.end()
    }
    /// Chrome looks for the proxy file when it is opened. When nobody was here then, it goes direct for as long as it runs, so the VPN is not said to be on until it came to us or was closed.
    @Test func aBrowserOpenedWhileNobodyWasHere() async throws {
        let who = Who(), w = try await world(who), left = Date(timeIntervalSinceNow: -30), apps = Open(); _ = try await w.vpn.choose(.claude); #expect(try await w.vpn.set(on: true).vpn?.proven == true)
        w.parts.lastHere = { left }; w.parts.open = OpenApps(all: { apps.now }, isOpen: { apps.now.contains($0) })
        let old = OpenApp(id: "org.example.old", pid: 1, since: left - 3600), new = OpenApp(id: chrome, pid: 2, since: left + 10), other = OpenApp(id: "com.example.editor", pid: 3, since: left + 10)
        // Open since before, or not chosen: nothing to say.
        apps.now = [OpenApp(id: chrome, pid: 1, since: left - 3600), other]; _ = await w.restart(); #expect(await w.until { await w.report.proven })
        apps.now = [old, new, other]; _ = await w.restart(); #expect(await w.until { await w.report.state == .unknown })
        var r = await w.report; #expect(r.on && r.state == .unknown && !r.proven && r.traffic.now == "unconfirmed" && r.todo?.id == "reopen" && r.todo?.who == "person" && r.todo?.what.hasPrefix("Quit and reopen Google Chrome, ") == true && r.note?.hasPrefix("Route unconfirmed.") == true && r.note?.contains("address") == false, "\(r.state) \(r.traffic.now) \(r.note ?? "") \(String(describing: r.todo))")
        who.now = safari; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); #expect(await w.report.proven == false, "Safari says nothing about Chrome")
        who.now = chrome; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); #expect(await w.until { r = await w.report; return r.proven && r.todo == nil }, "\(r.state)")
        // Closed is as good, and so is asking for the proxy file.
        _ = await w.restart(); #expect(await !w.until(1) { await w.report.proven }); apps.now = [other]; #expect(await w.until { await w.report.proven })
        apps.now = [new]; _ = await w.restart(); #expect(await !w.until(1) { await w.report.proven }); _ = try await pac(w); #expect(await w.until { await w.report.proven }); await w.end()
    }
    /// This program is no app with a window, so it is not on the list. Every one on it is open now.
    @Test func theAppsThatAreOpen() { let o = OpenApps(), all = o.all(); #expect(!all.contains { $0.pid == getpid() || $0.id.hasPrefix("com.apple.") || $0.since > Date() }); #expect(!o.isOpen(OpenApp(id: "x", pid: getpid(), since: .distantPast))) }
    /// Only a command was chosen: nothing goes to macOS, so nothing is missing.
    @Test func aCommandAloneNeedsNoQuestion() async throws {
        let w = try await world(Who(), locked: true); _ = try await w.vpn.choose(VPNChange(apps: ["claude": true], only: true)); let r = try #require(try await w.vpn.set(on: true).vpn); #expect(r.state == .on && r.proven && r.choices?.setting == .off, "\(r)"); await w.end()
    }
    /// macOS keeps asking at the address an administrator said yes to, so another port will not do for longer than it must.
    @Test func theDesktopPortIsTakenBack() async throws {
        let who = Who(), w = try await world(who); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); who.now = safari; var other: Socket?
        _ = try await w.restart { for _ in 0..<40 where other == nil { other = try? Socket.listener(w.port(nil)).0; if other == nil { usleep(50_000) } } }; try #require(other != nil); #expect(await w.desktop.urls.last?.port != w.base)
        _ = await w.vpn.status(check: false); #expect(await w.desktop.urls.last?.port != w.base); other?.interrupt(); other = nil
        #expect(await w.until { _ = await w.vpn.status(check: false); return await w.desktop.urls.last?.port == w.base }); #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); await w.end()
    }
    /// A web page can load any address on this Mac as a script. The proxy file names the chosen websites, so a browser is told not to hand it over.
    @Test func aWebPageCannotReadTheList() async throws {
        let w = try await world(Who()); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); let h = try #require(try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(w.base)/proxy.pac")!).1 as? HTTPURLResponse)
        #expect(h.value(forHTTPHeaderField: "X-Content-Type-Options") == "nosniff" && h.value(forHTTPHeaderField: "Cross-Origin-Resource-Policy") == "same-origin" && h.value(forHTTPHeaderField: "Access-Control-Allow-Origin") == nil && h.value(forHTTPHeaderField: "Content-Type") == "application/x-ns-proxy-autoconfig"); await w.end()
    }
    /// A website that Safari put in the Dock is an app of its own. It is a browser for its website, so it does not go round the VPN.
    @Test func aWebsiteInTheDockIsABrowser() async throws {
        let who = Who(), w = try await world(who), id = "com.apple.Safari.WebApp.0F0F", c = w.folder.appending(path: "apps/Claude Web.app/Contents"); try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0).write(to: c.appending(path: "Info.plist")); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true)
        who.now = id; #expect(try Visit(w.port(nil), "claude.ai:443").ask() == vpnIP); #expect(await w.vpn.choices(all: true).apps.first { $0.id == id }.map { $0.kind == .browser && $0.through } == true); await w.end()
    }
    @Test func theAdministratorSaysNo() async throws {
        let w = try await world(Who(), locked: true, says: false); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true)
        await #expect(throws: Failure.self) { _ = try await w.vpn.allowSites(true) }; let r = await w.report; #expect(r.on && r.state == .unknown && !r.proven && r.choices?.setting == .ask); #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == vpnIP)
        // The self-test says so, and does not call it a success.
        let t = await w.vpn.test(); #expect(!t.ok && t.rows.first { $0.id == "claude" }?.ok == true && t.rows.first { $0.id == "claude.ai" }?.ok == false && t.rows.first { $0.id == "claude.ai" }?.route == .direct, "\(t)"); await w.end()
    }
    @Test func theSelfTestIsPlain() async throws {
        let w = try await world(Who()); _ = try await w.vpn.choose(.claude); _ = try await w.vpn.set(on: true); var t = await w.vpn.test()
        #expect(t.ok && t.here == "GB" && t.vpn == "NL" && t.rows.map(\.id) == ["claude", "claude-app", "anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com", "rest"], "\(t)")
        #expect(t.rows.first { $0.id == "claude-app" }?.text == "Claude app leaves through the VPN, from Netherlands." && t.rows.last?.text == "Everything else goes direct, from United Kingdom.", "\(t.rows.map(\.text))")
        w.far.drop(); w.direct.forget(); t = await w.vpn.test(); #expect(!t.ok && t.rows.first?.route == .stopped && t.rows.last?.ok == true, "\(t)"); #expect(!w.direct.asked.contains { $0.contains("claude") || $0.contains("anthropic") }); await w.end()
    }
    /// An older choice stays in use until the first yes or no, which starts from what it covered.
    @Test func fromTheOlderWays() {
        var c = ProxyConfig(kind: "http"); c.by = "apps"; c.apps = ["codex"]; VPNChange(apps: ["claude": true]).apply(to: &c, browsers: []); #expect(c.through == ["claude", "codex"] && c.web == [] && c.by == "chosen")
        c = ProxyConfig(kind: "http", domains: VPNVendor.anthropic.sites + ["example.com"]); c.by = "vendors"; VPNChange(sites: ["example.com": false]).apply(to: &c, browsers: []); #expect(c.through == ["claude", "claude-app", "t3"] || c.through == ["claude", "claude-app"], "\(c.through ?? [])"); #expect(c.web == VPNVendor.anthropic.sites)
        // What was chosen before that older way does not come back with it.
        c = ProxyConfig(kind: "http"); VPNChange.claude.apply(to: &c, browsers: []); c.by = "apps"; c.apps = ["codex"]; VPNChange(sites: ["example.com": true]).apply(to: &c, browsers: []); #expect(c.through == ["codex"] && c.web == ["example.com"])
        c = ProxyConfig(); VPNChange(apps: ["claude": true]).apply(to: &c, browsers: []); #expect(c.through == ["claude"] && c.web == [])
    }
    /// macOS really says which app a connection comes from: a made-up app connects, and the same program outside one does not count as it.
    @Test func aRealAppIsKnownByItsConnection() async throws {
        let at = FileManager.default.temporaryDirectory.appending(path: "vpn-asker-" + UUID().uuidString.prefix(6)); defer { try? FileManager.default.removeItem(at: at) }
        let c = at.appending(path: "Outer.app/Contents/Frameworks/Inner Helper.app/Contents/MacOS"); try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.outer"], format: .xml, options: 0).write(to: at.appending(path: "Outer.app/Contents/Info.plist"))
        let source = at.appending(path: "a.c"); try Data("#include <sys/socket.h>\n#include <netinet/in.h>\n#include <arpa/inet.h>\n#include <stdlib.h>\n#include <unistd.h>\nint main(int n, char **v) { struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons(atoi(v[1])); a.sin_addr.s_addr = inet_addr(\"127.0.0.1\"); int s = socket(AF_INET, SOCK_STREAM, 0); if (connect(s, (void *)&a, sizeof a)) return 1; char b; read(s, &b, 1); return 0; }\n".utf8).write(to: source)
        let inside = c.appending(path: "tool"); let cc = Process(); cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc"); cc.arguments = ["-o", inside.path, source.path]; try cc.run(); cc.waitUntilExit(); try #require(cc.terminationStatus == 0)
        let outside = at.appending(path: "tool"); try FileManager.default.copyItem(at: inside, to: outside)
        for (tool, id) in [(inside, "com.example.outer" as String?), (outside, nil)] {
            let (l, port) = try Socket.listener(0), p = Process(); p.executableURL = tool; p.arguments = ["\(port)"]; try p.run(); let s = try Socket(accept(l.fd, nil, nil)), pid = try #require(s.program)
            #expect(pid == p.processIdentifier); let got = Asker.bundle(pid); if let id { #expect(got == id) } else { #expect(got != "com.example.outer") }; s.interrupt(); p.waitUntilExit()
        }
        #expect(Asker.outermost("/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper") == "/Applications/Claude.app" && Asker.outermost("/usr/bin/curl") == nil)
    }
}
/// A file a person chose: what it is, at once, and nothing of what is in it.
@Suite(.serialized) struct FileTests {
    private static let us = conf.replacingOccurrences(of: "127.0.0.1:51820", with: "us-nyc.prod.surfshark.com:51820")
    /// A way out that behaves like the real one, without a program.
    private final class Way: VPNExit, @unchecked Sendable { let place: Place?, no: Failure?; init(_ p: Place?, no: Failure? = nil) { place = p; self.no = no }
        func start(_ m: @escaping @Sendable () -> Void) {}; func stop() {}; func refresh() {}; var ready: Bool { no == nil && place != nil }; var fault: Failure? { no }; var lost: Bool { false }; var places: Int? { nil }
        func connect(_ t: Destination) throws -> Socket { guard let place else { throw ProxyError.unavailable }; let s = try Socket.dial(Destination("127.0.0.1", place.port)); try Ask.http(s, t, nil); return s } }
    @Test func itSaysWhatIsWrong() throws {
        let k = Keys(keeper: FakeKeys()), at = FileManager.default.temporaryDirectory.appending(path: "vpn-file-" + UUID().uuidString.prefix(6) + ".conf"); defer { try? FileManager.default.removeItem(at: at) }
        func why(_ s: String) throws -> String { try Data(s.utf8).write(to: at); do { _ = try k.add(at); return "good" } catch let f as Failure { #expect(!f.message.contains(madeUpKey) && !(f.fix ?? "").contains(madeUpKey)); return f.message } }
        #expect(try why(Self.us) == "good"); #expect(try why("client\ndev tun\nremote us-nyc.prod.surfshark.com 1194\n<ca>\nx\n</ca>") == "That is an OpenVPN file. Nothing was added.")
        #expect(try why(Self.us.replacingOccurrences(of: "PrivateKey = \(madeUpKey)", with: "PrivateKey = <insert_your_private_key_here>")) == "The file has no key in it. Nothing was added.")
        #expect(try why(Self.us + "PresharedKey = \(madeUpKey)\n") == "good"); #expect(try why(Self.us.replacingOccurrences(of: "0.0.0.0/0", with: "10.0.0.0/8")).hasPrefix("The file covers only part")); #expect(try why(Self.us.replacingOccurrences(of: "192.0.2.53, 192.0.2.54", with: "2001:db8::53")).hasPrefix("That is not a VPN file")); #expect(try why("hello").hasPrefix("That is not a WireGuard file"))
    }
    /// The app reads the file and sends its bytes; the command line's path is opened here, and macOS refusing that is said apart from a file that cannot be read.
    @Test func itComesAsBytesOrAsAPathMacOSMayRefuse() throws {
        let k = Keys(keeper: FakeKeys())
        #expect(try k.add(Data(Self.us.utf8), kind: "conf").hasPrefix("wireguard-"))
        #expect(throws: Failure.self) { try k.add(Data(count: 65537), kind: "conf") }
        let at = FileManager.default.temporaryDirectory.appending(path: "vpn-shut-" + UUID().uuidString.prefix(6) + ".conf"); defer { try? FileManager.default.removeItem(at: at) }
        try Data(Self.us.utf8).write(to: at); try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: at.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: at.path) }
        do { _ = try k.add(at); Issue.record("a file nobody may read was read") } catch let f as Failure { #expect(f.code == .notMet && f.fix == Keys.notAllowed.fix && f.message == Keys.notAllowed.message) }
        // The helper speaks English only: its line is Neon's en-GB text, word for word.
        let catalogue = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/AppUI/Languages/en-GB.xcstrings")
        let all = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogue)) as? [String: Any], unit = ((((all?["strings"] as? [String: Any])?["VPN.import.osRefused"] as? [String: Any])?["localizations"] as? [String: Any])?["en-GB"] as? [String: Any])?["stringUnit"] as? [String: Any]
        #expect(Keys.notAllowed.message == unit?["value"] as? String && Keys.notAllowed.message == "macOS did not let the helper open the VPN file. Nothing was added.")
        do { _ = try k.add(at.appendingPathExtension("gone")); Issue.record("a missing file was read") } catch let f as Failure { #expect(f.code == .usage && f.message == Keys.unopened.message) }
    }
    @Test func theCountryInItsName() throws {
        func from(_ h: String) throws -> VPNFile { try WireGuardFile(Data(conf.replacingOccurrences(of: "127.0.0.1", with: h).utf8)).from }
        #expect(try from("us-nyc.prod.surfshark.com") == VPNFile(provider: "Surfshark", code: "US") && from("us-nyc.prod.surfshark.com").country == "United States"); #expect(try from("uk-lon.prod.surfshark.com").code == "GB")
        #expect(try from("192.0.2.1") == VPNFile(provider: "WireGuard", code: nil)); #expect(try from("zz-top.example.com").code == nil && from("vpn.example.com").code == nil)
    }
    @Test func itIsTriedWithoutTouchingWhatIsInUse() async throws {
        let w = try await World(), at = w.folder.appending(path: "a.conf"), us = try Place("203.0.113.77", "US"); defer { us.close() }
        let shared = Data(repeating: 9, count: 32).base64EncodedString()
        try Data((Self.us + "PresharedKey = \(shared)\n").utf8).write(to: at)
        w.parts.pace = 0.05; for (way, answer) in [(Way(us), VPNFileCheck.Answer.works), (Way(nil), .silent), (Way(nil, no: Failure(.usage, "no")), .refused)] {
            w.parts.trial = { _ in way }; _ = await w.restart(); let name = try await w.vpn.importSecret(from: at), c = await w.vpn.tryFile(name)
            #expect(c.answer == answer && c.file == VPNFile(provider: "Surfshark", code: "US") && (c.exit?.code == "US") == (answer == .works), "\(c)"); #expect(!String(describing: c).contains(madeUpKey))
            let report = await w.report
            #expect(!String(describing: c).contains(shared) && !String(describing: report).contains(shared))
        }
        #expect(await w.report.state == .off); #expect(await w.desktop.events.isEmpty); let r = try await w.on(); #expect(r.exit?.code == "NL"); await w.end()
    }
}
