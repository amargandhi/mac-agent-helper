import Foundation

/// THE SWITCH for a VPN provider's (WireGuard) file. While `tested` is false nobody can turn that kind on, not even the owner, and the engine is never started. Other kinds of VPN are not affected.
/// On since 27 December 2026: the owner asked to use it in place of the provider's own app. It stays off until a person adds a file and turns it on, and every failure leaves the chosen apps and sites waiting. `unproven` is what no test here can show.
public enum VPNFileKind {
    public static let tested = true
    /// Without it the app does not offer a VPN at all: no page in Settings, no step in set-up, no switch to put in the menu. A Mac that already has one set up is still shown honestly, and MacAgentHelper vpn works.
    public static let shown = tested
    /// Nil when it may be used. The app and MacAgentHelper show this as it is.
    public static let why: String? = tested ? nil : off
    public static let off = "VPN files are switched off in this version."
    public static let unproven = ["sleep", "a Wi-Fi change during an upload", "a quiet reply of ten minutes through a real router and VPN provider", "the key in the signed app’s Keychain"]
}

/// The makers whose sites can be sent through the VPN. The site lists live here and nowhere else.
public enum VPNVendor: String, Codable, Sendable, CaseIterable, Identifiable {
    case openai, anthropic, google
    public var id: String { rawValue }
    public var title: String { switch self { case .openai: "OpenAI"; case .anthropic: "Anthropic"; case .google: "Google" } }
    /// Each name covers itself and everything under it. Sign-in pages shared with other products are not listed.
    public var sites: [String] { switch self {
        case .openai: ["openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com"]
        case .anthropic: ["anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com"]
        case .google: ["daily-cloudcode-pa.googleapis.com", "cloudcode-pa.googleapis.com", "aicode.googleapis.com", "generativelanguage.googleapis.com"]
    } }
    /// A page on the maker's own address that says which address and country it was asked from. Google has none.
    public var mirror: URL? { switch self {
        case .openai: URL(string: "https://api.openai.com/cdn-cgi/trace"); case .anthropic: URL(string: "https://api.anthropic.com/cdn-cgi/trace"); case .google: nil
    } }
    public var terms: [VPNLink] { switch self {
        case .openai: [.init("OpenAI terms", "https://openai.com/en-GB/policies/eu-terms-of-use/"), .init("OpenAI countries", "https://help.openai.com/en/articles/9131992-chatgpt-and-api-services-in-unsupported-countries-and-territories")]
        case .anthropic: [.init("Anthropic terms", "https://www.anthropic.com/legal/consumer-terms"), .init("Anthropic countries", "https://www.anthropic.com/legal/supported-regions")]
        case .google: [.init("Google Antigravity terms", "https://antigravity.google/terms"), .init("Gemini countries", "https://ai.google.dev/gemini-api/docs/available-regions")]
    } }
    public static func of(_ host: String) -> VPNVendor? { allCases.first { v in v.sites.contains { host == $0 || host.hasSuffix("." + $0) } } }
    /// The vendors whose whole list is in these sites.
    public static func chosen(in sites: [String]) -> [VPNVendor] { allCases.filter { $0.sites.allSatisfy(sites.contains) } }
}
public struct VPNLink: Codable, Sendable, Hashable { public var title: String, url: String
    public init(_ title: String, _ url: String) { self.title = title; self.url = url } }

/// What each app really does. `tested` is only filled in after a run with the real tool; the rest is from its maker's pages.
public enum VPNApp: String, Codable, Sendable, CaseIterable, Identifiable {
    case codex, claude, t3, antigravity, claudeApp = "claude-app", chatgptApp = "chatgpt-app"
    public var id: String { rawValue }
    public var title: String { switch self { case .codex: "Codex"; case .claude: "Claude Code"; case .t3: "T3 Code"; case .antigravity: "Antigravity"; case .claudeApp: "Claude app"; case .chatgptApp: "ChatGPT app" } }
    /// Has its own port, and takes its proxy from the environment it is started with. The desktop apps ask macOS instead, so only vendors can be chosen for them.
    public var takesVariables: Bool { [.codex, .claude, .t3].contains(self) }
    public static let routable = allCases.filter(\.takesVariables)
    /// Its own port on this Mac, always the same distance from the first. Nil: it uses the first one, for desktop apps.
    public func port(from first: Int) -> Int? { Self.routable.firstIndex(of: self).map { first + 1 + $0 } }
    /// The Mac app itself. Nil: a command.
    public var bundles: [String] { switch self { case .claudeApp: ["com.anthropic.claudefordesktop"]; case .chatgptApp: ["com.openai.codex", "com.openai.chat"]; case .t3: ["com.t3tools.t3code"]; case .antigravity: ["com.google.antigravity"]; default: [] } }
    /// Asks macOS for a proxy, so it can be told apart when it comes to the desktop port.
    public static func ofBundle(_ id: String) -> VPNApp? { allCases.first { !$0.takesVariables && $0.bundles.contains(id) } }
    public var command: String? { switch self { case .codex: "codex"; case .claude: "claude"; case .t3: "t3"; default: nil } }
    /// Whose sites it is known to use, for the checks.
    public var vendors: [VPNVendor] { switch self { case .codex, .chatgptApp: [.openai]; case .claude, .claudeApp: [.anthropic]; case .t3: [.openai, .anthropic]; case .antigravity: [.google] } }
    public var covers: String { switch self {
        case .codex: "Codex started with the VPN variables: its connections to the makers’ sites."
        case .claude: "Claude Code started with the VPN variables: its connections to the makers’ sites."
        case .t3: "Agents that T3 Code starts on this Mac, once the variables are in its provider settings."
        case .antigravity: "The Antigravity app, by provider only, where it follows the macOS proxy setting."
        case .claudeApp: "The Claude app, by provider only, through the macOS proxy setting."
        case .chatgptApp: "The ChatGPT app and Codex in it, by provider only, where it follows the macOS proxy setting."
    } }
    public var leaves: String { switch self {
        case .codex, .claude: "Sessions started without the variables, and other sites such as GitHub or error reports, which go direct."
        case .t3: "T3 Code's own window, its updates, and agents on other Macs. Restart the provider after a change."
        case .antigravity: "The agy command, and anything the app sends without asking macOS for a proxy."
        case .claudeApp: "Anything the app sends without asking macOS for a proxy."
        case .chatgptApp: "Voice and anything else sent over UDP."
    } }
    public var tested: String? { switch self {
        case .codex: "Codex 0.177.4 on 26 December 2026: with direct access blocked it still reached OpenAI."
        case .claude: "Claude Code 2.1.358 on 26 December 2026: with direct access blocked it still reached Anthropic."
        default: nil
    } }
    public var source: String { switch self {
        case .codex: "https://github.com/openai/codex/blob/main/codex-rs/http-client/README.md"
        case .claude: "https://code.claude.com/docs/en/network-config"
        case .t3: "https://github.com/pingdotgg/t3code/blob/main/docs/user/providers-codex.md"
        case .antigravity: "https://antigravity.google/docs/ide/extensions/vscode/"
        case .claudeApp: "https://code.claude.com/docs/en/network-config#set-a-proxy-or-no-proxy-for-claude-desktop-local-sessions"
        case .chatgptApp: "https://help.openai.com/en/articles/9247338-network-recommendations-for-chatgpt-errors-on-web-and-apps"
    } }
}

public enum VPNRoute: String, Codable, Sendable { case vpn, direct, stopped, failed }
public struct VPNReport: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case notSetUp = "not_set_up", off, connecting, on, unknown, stopped, direct, failed
        public var word: String { switch self { case .notSetUp: "Not set up"; case .off: "Off"; case .connecting: "Connecting…"; case .on: "On"; case .unknown: "VPN status unknown"; case .stopped, .direct, .failed: "VPN failed" } }
        /// For screens older than this report.
        public var older: ProxyStatus.State { switch self { case .notSetUp: .notConfigured; case .off: .off; case .connecting, .unknown: .starting; case .on: .on; case .stopped, .direct, .failed: .failed } }
    }
    public struct Todo: Codable, Sendable, Equatable { public var id: String, who: String, what: String, button: String?
        public init(_ id: String, _ who: String, _ what: String, button: String? = nil) { self.id = id; self.who = who; self.what = what; self.button = button } }
    public struct Seen: Codable, Sendable, Equatable { public var vendor: VPNVendor?, route: VPNRoute, at: Date, count: Int, bytes: Int
        public init(vendor: VPNVendor?, route: VPNRoute, at: Date, count: Int, bytes: Int) { self.vendor = vendor; self.route = route; self.at = at; self.count = count; self.bytes = bytes } }
    public struct App: Codable, Sendable, Identifiable, Equatable { public var id: String, title: String, mayChoose: Bool, chosen: Bool, state: String, port: Int?, covers: String, leaves: String, tested: String?, source: String, last: Seen?
        public init(_ a: VPNApp, chosen: Bool, state: String, port: Int?, last: Seen?) { self.port = port; id = a.id; title = a.title; mayChoose = a.takesVariables; self.chosen = chosen; self.state = state; covers = a.covers; leaves = a.leaves; tested = a.tested; source = a.source; self.last = last } }
    public struct Vendor: Codable, Sendable, Identifiable, Equatable { public var id: String, title: String, chosen: Bool
        public init(_ v: VPNVendor, chosen: Bool) { id = v.id; title = v.title; self.chosen = chosen } }
    /// What the latest check saw. Nil once a check fails or the way changes: an old address is never shown as the exit.
    public struct Exit: Codable, Sendable, Equatable { public var address: String?, country: String?, code: String?, at: Date, same: Bool?
        public init(address: String?, code: String?, at: Date, same: Bool?) { self.address = address; self.code = code; country = Self.country(code); self.at = at; self.same = same }
        public static func country(_ code: String?) -> String? { code.flatMap { c in c.count == 2 ? Locale(identifier: "en_GB").localizedString(forRegionCode: c) : nil } } }
    public struct Check: Codable, Sendable, Equatable { public var app: String?, vendor: VPNVendor, route: VPNRoute, through: Bool, address: String?, country: String?, code: String?, at: Date, seenBy: String
        public init(app: String?, vendor: VPNVendor, route: VPNRoute, through: Bool, address: String?, code: String?, at: Date, seenBy: String) { self.app = app; self.vendor = vendor; self.route = route; self.through = through; self.address = address; self.code = code; country = Exit.country(code); self.at = at; self.seenBy = seenBy } }
    public struct Desktop: Codable, Sendable, Equatable { public struct Left: Codable, Sendable, Equatable { public var service: String, why: String; public init(_ service: String, _ why: String) { self.service = service; self.why = why } }
        public var on: [String], left: [Left]; public init(on: [String] = [], left: [Left] = []) { self.on = on; self.left = left } }
    public struct Engine: Codable, Sendable, Equatable { public var state: String, name: String, note: String?
        public init(_ state: String, note: String? = nil) { self.state = state; name = "WireGuard engine"; self.note = note } }
    public struct Outage: Codable, Sendable, Equatable { public var id: String, at: Date, title: String, body: String
        public init(at: Date, direct: Bool) { id = "o_" + UUID().uuidString.prefix(6).lowercased(); self.at = at; title = "VPN failed"; body = direct ? "Selected sites go direct." : "Selected sites blocked." } }
    /// What happens to the chosen traffic now. `now`: off, waiting, vpn, blocked, direct or unconfirmed.
    public struct Traffic: Codable, Sendable, Equatable { public var now: String, text: String
        public init(_ now: String, _ text: String) { self.now = now; self.text = text } }
    public struct Terms: Codable, Sendable, Equatable { public var text = "A VPN does not change the makers’ rules on supported countries and accounts."; public var links = VPNVendor.allCases.flatMap(\.terms); public init() {} }

    /// `on`: asked for, even when it has dropped. `proven`: the latest check left through the VPN, and nothing has failed since. Only this earns a tick. `checkedAt`: the last check that did, which can be old. `listening`: every port it needs is open. `returned`: the last reply that came back to an app through the VPN.
    public var on: Bool, proven: Bool, checkedAt: Date?, traffic: Traffic, listening: Bool, returned: Seen?, state: State, word: String, note: String?, todo: Todo?, by: String, ifDown: String
    public var apps: [App], vendors: [Vendor], exit: Exit?, checks: [Check], desktop: Desktop?, engine: Engine, outage: Outage?, terms = Terms()
    /// Each app's and each website's own yes or no. Nil: a helper from before there was one.
    public var choices: VPNChoices? = nil
    /// The VPN file in use, without anything that is in it.
    public var file: VPNFile? = nil
    /// The other Mac it goes through, by its id. nil for every other kind, or an older version.
    public var server: String? = nil
    public init(on: Bool, proven: Bool, checkedAt: Date?, traffic: Traffic, listening: Bool, returned: Seen?, state: State, note: String?, todo: Todo?, by: String, ifDown: String, apps: [App], vendors: [Vendor], exit: Exit?, checks: [Check], desktop: Desktop?, engine: Engine, outage: Outage?) {
        self.on = on; self.proven = proven; self.checkedAt = checkedAt; self.traffic = traffic; self.listening = listening; self.returned = returned; self.state = state; word = state.word; self.note = note; self.todo = todo; self.by = by; self.ifDown = ifDown; self.apps = apps; self.vendors = vendors; self.exit = exit; self.checks = checks; self.desktop = desktop; self.engine = engine; self.outage = outage
    }
    /// The state as a sentence.
    public var said: String { word.hasPrefix("VPN") ? word + "." : "VPN: \(word)." }
    public static let covers = "Only connections using this proxy are covered."
    public static let asks = "A check asks pages of OpenAI, Anthropic and Cloudflare which address they see, through the VPN and without it."
    /// For files that agents in a sandbox can read.
    public func withoutAddresses() -> VPNReport { var r = self; r.exit?.address = nil; for i in r.checks.indices { r.checks[i].address = nil }; if r.exit != nil { r.note = nil }; return r }
}

/// What a person or an agent chose: one yes or no for each app, and for each website in browsers. `MacAgentHelper vpn apps` and Settings draw this list.
public struct VPNChoices: Codable, Sendable, Equatable {
    public struct App: Codable, Sendable, Equatable, Identifiable {
        public enum Kind: String, Codable, Sendable { case agent, browser, other }       // agent: an AI app or command. Its yes covers its maker's sites and the websites below. The others: the websites only
        /// `id`: a VPNApp, or the app's bundle id. `path`: for its icon. `start`: "command" goes through only when it is started with `MacAgentHelper vpn run`, "app" by itself.
        public var id: String, title: String, kind: Kind, through: Bool, start: String, path: String?, state: String, last: VPNReport.Seen?
        public init(id: String, title: String, kind: Kind, through: Bool, start: String, path: String?, state: String = "off", last: VPNReport.Seen? = nil) { self.id = id; self.title = title; self.kind = kind; self.through = through; self.start = start; self.path = path; self.state = state; self.last = last }
    }
    public struct Site: Codable, Sendable, Equatable, Identifiable { public var id: String, through: Bool; public init(_ id: String, through: Bool) { self.id = id; self.through = through } }
    /// How macOS is told to ask us about the websites. `ready`: it does. `ask`: macOS needs an administrator to say yes once, with `vpn` {action: allow}. `off`: nothing chosen needs it, or the VPN was never on.
    /// `left`: the VPN is off or needs it no more, and the setting is still ours. Everything goes direct. `vpn` {action: restore} puts the old one back.
    public enum Setting: String, Codable, Sendable { case off, ask, ready, left }
    /// `active`: this is what decides. False: an older choice by app or by maker is still in use, and the first yes or no here replaces it.
    public var active: Bool, apps: [App], sites: [Site], setting: Setting, more: Int             // more: other apps found that are not in this short list. `vpn-apps` has them
    /// By destination: each provider's yes or no, for every chosen app. Nil: a helper from before 1.0.1, where an app's yes took all its providers.
    public var providers: [Provider]? = nil
    public struct Provider: Codable, Sendable, Equatable, Identifiable { public var id: String, title: String, through: Bool
        public init(_ v: VPNVendor, through: Bool) { id = v.id; title = v.title; self.through = through } }
    public init(active: Bool, apps: [App], sites: [Site], setting: Setting, more: Int) { self.active = active; self.apps = apps; self.sites = sites; self.setting = setting; self.more = more }
    /// Offered as a website before anybody added one.
    public static let offered = ["claude.ai", "claude.com", "anthropic.com"]
}
public struct VPNFile: Codable, Sendable, Equatable { public var provider: String, code: String?, country: String?
    public init(provider: String, code: String?) { self.provider = provider; self.code = code; country = VPNReport.Exit.country(code) } }
/// What a file that was just chosen turned out to be. Nothing that is in it.
public struct VPNFileCheck: Codable, Sendable, Equatable {
    /// works: the server answered, and `exit` is what a website saw. silent: it did not answer, as with a file that was replaced or has ended. refused: the engine did not take it. unchecked: there was no way to try.
    public enum Answer: String, Codable, Sendable { case works, silent, refused, unchecked }
    public var name: String, file: VPNFile, answer: Answer, exit: VPNReport.Exit?, text: String
    public init(name: String, file: VPNFile, answer: Answer, exit: VPNReport.Exit?, text: String) { self.name = name; self.file = file; self.answer = answer; self.exit = exit; self.text = text }
}
/// "Which way does each one leave?" in plain answers, from a real look at each.
public struct VPNTest: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable, Identifiable {
        /// `kind`: app, site or rest. `should`: what was chosen. `route`: the way it went. `ok`: as chosen. Nil: it could not be told.
        public var id: String, title: String, kind: String, should: VPNRoute, route: VPNRoute, code: String?, country: String?, ok: Bool?, text: String
        public init(id: String, title: String, kind: String, should: VPNRoute, route: VPNRoute, code: String?, ok: Bool?, text: String) { self.id = id; self.title = title; self.kind = kind; self.should = should; self.route = route; self.code = code; country = VPNReport.Exit.country(code); self.ok = ok; self.text = text }
    }
    public var at: Date, ok: Bool, rows: [Row], here: String?, vpn: String?         // here and vpn: the two countries, as two letters
    public init(at: Date = Date(), ok: Bool, rows: [Row], here: String?, vpn: String?) { self.at = at; self.ok = ok; self.rows = rows; self.here = here; self.vpn = vpn }
}
/// A yes or no for some apps and websites. The others stay as they are.
public struct VPNChange: Sendable, Equatable {
    /// providers: by destination. A provider's sites go through the VPN from every chosen app, and the others' sites go direct, so one app can send Anthropic through and OpenAI direct.
    public var apps: [String: Bool], sites: [String: Bool], providers: [VPNVendor: Bool], only: Bool          // only: everything that is not named here is no
    public init(apps: [String: Bool] = [:], sites: [String: Bool] = [:], providers: [VPNVendor: Bool] = [:], only: Bool = false) { self.apps = apps; self.sites = sites; self.providers = providers; self.only = only }
    /// Claude Code, the Claude app, Anthropic's sites and Claude's websites in browsers, and nothing else.
    public static let claude = VPNChange(apps: ["claude": true, "claude-app": true], sites: Dictionary(uniqueKeysWithValues: VPNVendor.anthropic.sites.map { ($0, true) }), providers: [.anthropic: true], only: true)
    /// `browsers`: the ids of the browsers here, which are yes unless they are named.
    public func apply(to c: inout ProxyConfig, browsers: Set<String>) {
        if !c.isChosen {       // the first yes or no replaces the older way of choosing, and starts from what it covered. An even earlier list of apps does not come back
            c.without = nil
            if c.routesByApp { c.through = only ? [] : c.apps ?? []; c.web = []; c.providers = only ? [] : VPNVendor.allCases.map(\.id) }      // by app, every maker's sites counted
            else { c.through = only ? [] : VPNApp.allCases.filter { a in a.vendors.contains { VPNVendor.chosen(in: c.domains).contains($0) } }.map(\.id); c.web = only ? [] : c.domains; c.providers = only ? [] : VPNVendor.chosen(in: c.domains).map(\.id) }
            if c.kind == "none", !only { c.through = []; c.web = []; c.providers = [] }
            c.by = "chosen"
        }
        // Settings from 1.0.0 get their list here, from the apps as they were before this change.
        var pro = only ? [] : Set(c.chosenProviders)
        var yes = only ? [] : Set(c.through ?? []), no = only ? [] : Set(c.without ?? []), web = only ? [] : c.web ?? []
        for (id, on) in apps { if browsers.contains(id) { if on { no.remove(id) } else { no.insert(id) } } else if on { yes.insert(id) } else { yes.remove(id) } }
        for (s, on) in sites.sorted(by: { $0.key < $1.key }) { if !on { web.removeAll { $0 == s } } else if !web.contains(s) { web.append(s) } }
        for (v, on) in providers { if on { pro.insert(v) } else { pro.remove(v) } }
        // The first app chosen while no provider is brings its own, so that a first yes is not a yes to nothing.
        if pro.isEmpty, providers.isEmpty { pro = Set(apps.filter(\.value).keys.compactMap(VPNApp.init).flatMap(\.vendors)) }
        c.through = yes.sorted(); c.without = no.isEmpty ? nil : no.sorted(); c.web = web; c.providers = VPNVendor.allCases.filter(pro.contains).map(\.id)
    }
}
/// Starting an app so that its traffic goes through the VPN. Changes no settings of any app.
public enum VPNLaunch {
    public static let names = ["HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy"]
    /// Both spellings, because a lower-case one that is already set would win.
    public static func variables(port: Int) -> [String: String] {
        let at = "http://127.0.0.1:\(port)", here = "localhost,127.0.0.1,::1"
        return Dictionary(uniqueKeysWithValues: names.map { ($0, $0.lowercased() == "no_proxy" ? here : at) })
    }
    /// What to add to the environment of an app you are about to start on that Mac, for example in a new Terminal window.
    /// Empty when the VPN is off or not set up there, or does not cover this app. `vpn` is `macs[].proxy.vpn` of a live snapshot.
    /// Throws when the helper does not hold every port: another program could be answering there.
    public static func environment(for app: String, _ vpn: VPNReport?) throws -> [String: String] {
        guard let vpn, vpn.on, ![.off, .notSetUp].contains(vpn.state), let a = vpn.apps.first(where: { $0.id == app }), a.chosen, let port = a.port else { return [:] }
        guard vpn.listening else { throw Failure(.notMet, "The VPN’s port for \(a.title) is not open. Nothing was started.", fix: "MacAgentHelper vpn show") }
        return variables(port: port)
    }
    /// The same, asking this Mac's helper first. Throws when it cannot be asked: do not start the app then, because its traffic could go direct.
    public static func environment(for app: String, ask: (Request) throws -> Answer = { try HelperClient.send($0) }) throws -> [String: String] {
        let a = try ask(Request(verb: "vpn-state", caller: Caller(agent: "agent-helper", pid: getpid())))
        if let e = a.error { throw e }
        guard let d = a.data, let r = try? Wire.decode(VPNReport.self, from: d) else { throw Failure(.failed, "The VPN’s state could not be read.", retry: "safe") }
        return try environment(for: app, r)
    }
}
extension ProxyStatus {
    /// Which connections the choice covers, exactly as the proxy decides it. The one place this sentence is made.
    public var scope: String {
        let quoted = { (d: String) in "“\(Text.safe(d, max: 60))”" }, vendors = VPNVendor.chosen(in: domains), listed = VPNVendor.allCases.flatMap(\.sites)
        func list(_ a: [String]) -> String { a.count < 2 ? a.joined() : a.dropLast().joined(separator: ", ") + " and " + a.last! }
        let own = domains.filter { d in !vendors.contains { $0.sites.contains(d) } }, names = vendors.map(\.title) + (own.count > 5 ? own.prefix(4).map(quoted) + ["\(own.count - 4) more sites"] : own.map(quoted))
        if let c = vpn?.choices, c.active {
            let apps = c.apps.filter { $0.through && $0.kind != .browser }.map(\.title), sites = c.sites.filter(\.through).map(\.id), browsers = c.apps.filter { $0.kind == .browser }
            let off = browsers.filter { !$0.through }.map(\.title), web = sites.isEmpty || !browsers.isEmpty && off.count == browsers.count ? nil : "\(list(sites)) in browsers" + (off.isEmpty ? "" : ", but not in \(list(off))")
            let to = c.providers.map { p in p.filter(\.through).map(\.title) }.map { $0.isEmpty ? " to chosen websites only" : " to \(list($0))" } ?? ""
            return apps.isEmpty && web == nil ? "Nothing chosen." : "Covers \([apps.isEmpty ? nil : list(apps) + to, web].compactMap(\.self).joined(separator: ", and ")). Everything else goes direct."
        }
        guard let v = vpn, v.by == "apps" else { return names.isEmpty ? "No provider chosen." : "Covers \(list(names))\(own.isEmpty ? "" : ", with everything under \(own.count == 1 ? "it" : "them")"), for apps that use this proxy." }
        let apps = v.apps.filter { $0.chosen && $0.mayChoose }.map(\.title), extra = domains.filter { !listed.contains($0) }.map(quoted)
        return apps.isEmpty ? "No app chosen." : "Covers \(list(apps)) only, and only their connections to \(list(VPNVendor.allCases.map(\.title) + extra.prefix(5))).".replacingOccurrences(of: "only their", with: apps.count == 1 ? "only its" : "only their")
    }
    /// For files that agents in a sandbox can read.
    public func withoutAddresses() -> ProxyStatus { var p = self; p.exitIP = nil; p.vpn = vpn?.withoutAddresses(); if let v = p.vpn, v.exit != nil { p.message = "" }; return p }
}
