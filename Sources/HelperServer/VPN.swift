import Foundation
import HelperCore

extension Router {
    /// `vpn-state`: everything about this Mac's VPN. Asks nothing outside and is not kept in the request log.
    func vpnState() async -> Answer {
        let st = await s.proxy.status(check: false), me = await hub.me()
        return Answer(req: "", text: Say.vpnLines(st).joined(separator: "\n"), facts: [Say.vpnFact(me, me: hub.macID, now: st)], data: Self.vpnData(st))
    }
    /// The report, with one sentence on what is covered.
    static func vpnData(_ st: ProxyStatus) -> JSONValue {
        guard let v = st.vpn, case .object(var o) = Wire.value(v) else { return Wire.value(st) }
        o["scope"] = .string(st.scope); return .object(o)
    }
    /// `vpn-apps`: every app found on this Mac, each with its yes or no, and the websites.
    func vpnApps(_ args: Args) async throws -> Answer {
        let all = try args.flag("all") ?? false, c = await s.proxy.choices(all: all)
        return Answer(req: "", text: Say.vpnChoices(c).joined(separator: "\n"), data: Wire.value(c))
    }
    /// {"claude": true, "com.google.Chrome": false}
    private static func yesNo(_ args: Args, _ key: String) throws -> [String: Bool] {
        guard let v = args[key], v != .null else { return [:] }
        guard case .object(let o) = v, !o.isEmpty, o.count <= 100 else { throw Failure(.usage, "\(key) names each one with true or false. Nothing was changed.", fix: "MacAgentHelper vpn --help") }
        return try o.mapValues { v in guard let b = v.bool else { throw Failure(.usage, "\(key) takes true or false for each one. Nothing was changed.", fix: "MacAgentHelper vpn --help") }; return b }
    }
    /// A provider by its own name, or by the name of its agent: claude is Anthropic, codex OpenAI and gemini Google.
    static func provider(_ name: String) -> VPNVendor? {
        let n = name.lowercased(); return VPNVendor(rawValue: n) ?? ["claude": .anthropic, "codex": .openai, "chatgpt": .openai, "gemini": .google, "antigravity": .google][n]
    }
    private func vpnChoose(_ args: Args) async throws -> ProxyStatus {
        let apps = try Self.yesNo(args, "apps"), sites = try Self.yesNo(args, "sites"), named = try Self.yesNo(args, "providers")
        var providers: [VPNVendor: Bool] = [:]
        for (n, on) in named { guard let v = Self.provider(n) else { throw Failure(.usage, "Unknown provider. Use anthropic, openai or google. Nothing was changed.", fix: "MacAgentHelper vpn --help") }; providers[v] = on }
        if let only = try args.text("only") { guard only == "claude", apps.isEmpty, sites.isEmpty, providers.isEmpty else { throw Failure(.usage, "only takes claude, and nothing else beside it. Nothing was changed.", fix: "MacAgentHelper vpn --help") }; return try await s.proxy.choose(.claude) }
        guard !apps.isEmpty || !sites.isEmpty || !providers.isEmpty else { throw Failure(.usage, "No known target matched that name. Nothing was changed.", fix: "MacAgentHelper vpn apps") }
        return try await s.proxy.choose(VPNChange(apps: apps, sites: sites, providers: providers))
    }
    private func vpnTest(_ title: String) async -> Answer {
        let t = await s.proxy.test(); await hub.refreshProxy()
        return Answer(req: "", outcome: t.ok ? .complete : .partial, text: (["\(title): \(t.ok ? "every one leaves as chosen." : "not every one leaves as chosen.")"] + t.rows.map { ($0.ok == true ? "Yes. " : $0.ok == false ? "No. " : "Not known. ") + Text.safe($0.text, max: 200) }).joined(separator: "\n  "), data: Wire.value(t))
    }
    /// `vpn`: check, on, off, configure, choose, test, allow and restore.
    func vpn(_ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        let known: Set = ["action", "on", "kind", "title", "endpoint", "secret_file", "by", "apps", "vendors", "domains", "sites", "providers", "only", "all", "block_if_down", "owner", "owner_said", "require_live", "request_id", "timeout_s"]
        if let odd = args.keys.sorted().first(where: { !known.contains($0) }) { throw Failure(.usage, "vpn has no \(Say.quote(odd, max: 30)). Nothing was changed.", fix: "MacAgentHelper vpn --help") }
        let action = try args.text("action") ?? "status", checking = ["check", "status"].contains(action), st: ProxyStatus
        switch action {
        case "apps": var a = try await vpnApps(["all": args["all"] ?? false]); a.text = "\(title):\n" + a.text; return a
        case "test": return await vpnTest(title)
        case "choose": st = try await vpnChoose(args)
        case "allow": st = try await s.proxy.allowSites(true)
        case "restore": st = try await s.proxy.allowSites(false)
        case "check", "status": st = await s.proxy.status(check: true)
        case "on": st = try await s.proxy.set(on: true)
        case "off": st = try await s.proxy.set(on: false)
        case "configure": st = try await s.proxy.configure(try await vpnChange(args))
        default: throw Failure(.usage, "vpn takes apps, check, on, off, choose, test, configure, allow or restore. Nothing was done.")
        }
        await hub.refreshConfig(); await hub.refreshProxy()
        if !checking { await hub.log("vpn", "\(who.owner ? "The owner" : Say.tool(who.agent))\(who.viaPeer.map { " on \($0)" } ?? "") \(action == "configure" ? "changed the VPN set-up" : action == "choose" ? "changed what goes through the VPN" : action == "allow" ? "let browsers use the VPN" : action == "restore" ? "put back the network setting" : action == "on" ? "asked for the VPN" : "turned the VPN off") on \(title).", said: Said("event.vpn.changed", Say.doer(who.owner ? "owner" : who.agent))) }
        let lines = Say.vpnLines(st), text = "\(title): " + (lines + (checking || ["off", "choose", "allow", "restore"].contains(action) ? [] : ["Reopen apps and terminals that were already running."])).joined(separator: "\n  ")
        let v = st.vpn?.state, settles = action == "choose" && st.vpn?.on != true || action == "restore", bad = !checking && (v.map { $0 == .failed } ?? (st.state == .failed)) || action == "on" && st.state == .notConfigured, unproven = v.map { [.connecting, .unknown, .stopped, .direct].contains($0) } ?? (st.state == .starting), facts = [Fact(what: "vpn", id: hub.macID, state: .live, health: Say.vpnHealth(st), ageSeconds: 0, src: "helper", values: Say.vpnValues(st))]
        return Answer(req: "", outcome: bad ? .notDone : unproven && !settles ? .partial : .complete, text: text, facts: facts, data: Self.vpnData(st),
                      next: checking ? [] : action == "on" && !bad ? ["MacAgentHelper vpn check"] : [], error: bad ? Failure(.failed, text, fix: st.vpn?.todo?.what ?? "MacAgentHelper vpn show") : nil)
    }
    /// Only what was asked for. The engine puts it into the settings as they are at that moment.
    private func vpnChange(_ args: Args) async throws -> @Sendable (inout ProxyConfig) throws -> Void {
        func bad(_ m: String) -> Failure { Failure(.usage, m + " Nothing was changed.", fix: "MacAgentHelper vpn --help") }
        let kind = try args.text("kind"), title = try args.text("title", max: 60), end = args["endpoint"].map { $0 == .null } ?? true ? nil : try args.exact("endpoint"), file = try args.text("secret_file"), drop = try args.flag("block_if_down"), named = try args.text("by")   // block_if_down is for a person only: see AccessTable
        if let kind { guard ["none", "wireguard", "socks5", "http", "ssh"].contains(kind) else { throw bad("kind must be wireguard, socks5, http, ssh or none.") } }
        if let file { guard !file.contains("/"), !file.hasPrefix(".") else { throw bad("secret_file is the name of a file already added, not a path.") } }
        if let named { guard ["chosen", "apps", "vendors"].contains(named) else { throw bad("by must be chosen, apps or vendors.") } }
        let vendors = try args.list("vendors").map { try $0.map { n in guard let x = VPNVendor(rawValue: n.lowercased()) else { throw bad("vendors can be \(VPNVendor.allCases.map(\.rawValue).joined(separator: ", ")).") }; return x } }
        let apps = try args.list("apps").map { try $0.map { n in guard let x = VPNApp(rawValue: n.lowercased()), VPNApp.routable.contains(x) else { throw bad("apps can be \(VPNApp.routable.map(\.rawValue).joined(separator: ", ")).") }; return x.rawValue } }
        guard [args["apps"], args["vendors"], args["domains"]].filter({ $0 != nil && $0 != .null }).count < 2 else { throw bad("Choose one of apps, vendors or domains.") }
        let sites = try args.list("domains").map { $0.map { $0.lowercased() } }
        if let d = sites { guard !d.isEmpty, d.count <= 100, d.allSatisfy({ $0.contains(".") && $0.count < 254 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") } }) else { throw bad("domains must be plain names such as openai.com.") } }
        // Another Mac can be named by its title or ssh name too.
        let was = await ctx.config.value.proxy.kind, far: String? = if let e = end, (kind ?? was) == "ssh" { try await peerID(e) } else { nil }
        return { c in
            if let kind { if kind != c.kind { c.endpoint = nil; c.secretFile = nil }; c.kind = kind }
            if let title { c.title = title }; if let e = c.kind == "ssh" ? far : end { c.endpoint = e }; if let file { c.secretFile = file }
            // Choosing one clears the other. Sites added by hand stay.
            if let vendors { c.domains = Self.domains(c.domains, vendors: vendors); c.apps = nil }; if let apps { c.apps = Array(Set(apps)).sorted(); if !apps.isEmpty { c.domains = Self.domains(c.domains, vendors: []) } }
            if let by = named ?? (vendors != nil ? "vendors" : apps != nil ? "apps" : nil) { c.by = by }
            if let sites { c.domains = sites }; if let drop { c.blockIfDown = drop }
        }
    }
    /// The makers' lists are put in or taken out whole. Sites added by hand stay.
    static func domains(_ now: [String], vendors: [VPNVendor]) -> [String] {
        // Only a provider that was chosen whole is taken out. One of its names on its own was added by hand, and stays.
        let whole = VPNVendor.chosen(in: now).flatMap(\.sites), new = VPNVendor.allCases.filter(vendors.contains).flatMap(\.sites); return new + now.filter { !whole.contains($0) && !new.contains($0) }
    }
}

extension Say {
    /// One line for each kind: what goes through, and what does not.
    static func vpnChoices(_ c: VPNChoices) -> [String] {
        func names(_ a: [VPNChoices.App], _ yes: Bool) -> String { let l = a.filter { $0.through == yes }.map { "\(Text.safe($0.title, max: 40)) (\(Text.safe($0.id, max: 80)))" }; return l.isEmpty ? "none" : l.joined(separator: ", ") }
        let agents = c.apps.filter { $0.kind == .agent }, web = c.apps.filter { $0.kind == .browser }, other = c.apps.filter { $0.kind == .other }, sites = c.sites.filter(\.through).map { Text.safe($0.id, max: 80) }
        let pro = c.providers.map { p in let l = p.filter(\.through).map { "\($0.title) (\($0.id))" }; return "Providers using the VPN from every chosen app: \(l.isEmpty ? "none" : l.joined(separator: ", ")). Others go direct." }
        var out = (pro.map { [$0] } ?? []) + ["Apps through the VPN: \(names(agents + other.filter(\.through), true)).", "Apps that go direct: \(names(agents + other.filter { !$0.through }, false)).", "Websites through the VPN in browsers: \(sites.isEmpty ? "none" : sites.joined(separator: ", "))."]
        if !web.isEmpty { out.append("Browsers that use them: \(names(web, true))." + (web.contains { !$0.through } ? " Not: \(names(web, false))." : "")) }
        if c.more > 0 { out.append("\(c.more) more apps: MacAgentHelper vpn apps --all") }
        if let s = setting(c.setting) { out.append(s) }
        return out + ["Change one: MacAgentHelper vpn provider NAME yes|no, MacAgentHelper vpn app ID yes|no, or MacAgentHelper vpn site NAME yes|no."]
    }
    static func setting(_ s: VPNChoices.Setting) -> String? { switch s {
        case .ask: "For the owner: macOS needs an administrator’s yes once before browsers and the Claude app use the VPN. The main window → VPN."
        case .left: "The VPN is not used, and macOS still asks this app first about the chosen websites. They go direct. The owner can put the old setting back in the main window → VPN."
        case .off, .ready: nil
    } }
    static func vpnLines(_ p: ProxyStatus) -> [String] {
        guard let v = p.vpn else { return ["VPN \(p.state.rawValue.replacingOccurrences(of: "_", with: " ")). " + short(p.message, 220)] }
        var out = [v.said + (v.state == .off || v.state == .notSetUp ? "" : p.provider.map { " \(Text.safe($0, max: 40))." } ?? "") + (v.note.map { " " + Text.safe($0, max: 400) + ($0.hasSuffix(".") ? "" : ".") } ?? "")]
        if let t = v.todo, t.what != v.note { out.append((t.who == "person" ? "For the owner: " : "To do: ") + t.what) }
        if v.by == "chosen" { out.append((v.proven ? "" : "When it works: ") + p.scope + " If the VPN drops, they \(v.ifDown == "stop" ? "wait" : "go direct")."); if let t = v.choices.flatMap({ setting($0.setting) }) { out.append(t) } }
        else if v.by == "apps" ? v.apps.contains(where: { $0.chosen && $0.mayChoose }) : !p.domains.isEmpty { out.append((v.proven ? "" : "When it works: ") + p.scope + " If the VPN drops, they are " + (v.ifDown == "stop" ? "blocked." : "sent direct.")) }
        if v.by != "chosen" || v.state == .off || v.state == .notSetUp { out.append("Each app and website has its own yes or no: MacAgentHelper vpn apps.") }
        guard v.state != .off, v.state != .notSetUp else { return out }
        if v.proven, case let left = vpnUnchecked(p), !left.isEmpty { out.append("Not confirmed by the last check: \(left.joined(separator: ", ")).") }
        for a in v.apps where a.chosen && (a.mayChoose || v.by == "chosen") {
            out.append("\(a.title): " + (a.last.map { l in "\(l.vendor?.title ?? "other sites") · \(["vpn": "through VPN", "direct": "direct"][l.route.rawValue] ?? "stopped") · \(clock(l.at)) · \(n(l.count, "connection"))" } ?? (a.mayChoose ? "waiting for a connection. Start it with: MacAgentHelper vpn run \(a.id)" : "waiting for a connection")))
        }
        for c in v.checks {
            let who = c.app.flatMap(VPNApp.init)?.title ?? "Desktop apps", place = [c.country, c.address].compactMap(\.self).joined(separator: " ")
            out.append("Check \(clock(c.at)): \(who) to \(c.vendor.title), " + (c.through ? "through VPN, " + (c.seenBy == "vendor" ? "\(c.vendor.title) saw \(place)" : "leaves from \(place)") : c.route == .vpn ? "through VPN, but the address is \(v.exit?.same == true ? "the same as without it" : "not confirmed")" : c.route == .direct ? "direct" : c.route == .stopped ? "stopped" : "no answer") + ".")
        }
        for l in v.desktop?.left ?? [] { out.append("Desktop apps on \(quote(l.service, max: 40)) do not use this VPN. \(l.why)") }
        return out
    }
    /// Chosen, but no check has come back from there through the VPN.
    static func vpnUnchecked(_ p: ProxyStatus) -> [String] {
        guard let v = p.vpn else { return [] }
        // An app with none of the chosen providers goes direct, so there is nothing of it to confirm.
        if v.by == "chosen" { let pro = Set(v.vendors.filter(\.chosen).map(\.id)); return v.apps.filter { a in a.chosen && VPNApp(rawValue: a.id).map { $0.vendors.contains { pro.contains($0.id) } } != false && !v.checks.contains { $0.app == a.id && $0.through } }.map(\.title) }
        let good = Set(v.checks.filter(\.through).map(\.vendor.id)), makers = VPNVendor.allCases.flatMap(\.sites), whole = v.by == "apps" ? makers : VPNVendor.chosen(in: p.domains).flatMap(\.sites)
        let named = v.vendors.filter { m in (v.by == "apps" || m.chosen) && !good.contains(m.id) }.map(\.title)
        return named + p.domains.filter { d in !whole.contains(d) }.map { d in quote(d, max: 60) }
    }
    static func vpn(_ p: ProxyStatus?) -> String { p.map { vpnLines($0).joined(separator: "\n  ") } ?? "VPN state not known." }
    static func vpnHealth(_ p: ProxyStatus?) -> Health { p.map { $0.state == .failed ? .problem : $0.state == .starting ? .unknown : .ok } ?? .unknown }
    static func vpnFact(_ m: MacSnapshot, me: String, now: ProxyStatus? = nil) -> Fact {
        // Read on its own, so it has its own age.
        let p = now ?? m.proxy, old = p?.takenAt.map { Date().timeIntervalSince($0) > 90 } ?? false, health = vpnHealth(p)
        return Fact(what: "vpn", id: m.id, state: p == nil ? .unknown : m.state == .live || now != nil ? (old ? .lastKnown : .live) : m.state, health: health, ageSeconds: secs(p?.takenAt ?? m.takenAt), src: m.id == me ? "helper" : "peer", values: vpnValues(p))
    }
    /// What was asked for, the last good check and what happens to the chosen traffic now.
    static func vpnValues(_ p: ProxyStatus?) -> [String: JSONValue] {
        guard let p else { return ["state": .null] }; guard let v = p.vpn else { return ["state": .string(p.state.rawValue)] }
        return ["state": .string(v.state.rawValue), "on": .bool(v.on), "proven": .bool(v.proven), "checked": v.checkedAt.map { .string($0.formatted(.iso8601)) } ?? .null, "traffic": .string(v.traffic.now), "text": .string(v.traffic.text), "covers": .string(p.scope), "unconfirmed": .array(v.proven ? vpnUnchecked(p).map(JSONValue.string) : []), "by": .string(v.by), "providers": .array(v.vendors.filter(\.chosen).map { .string($0.id) }), "domains": .array(p.domains.map(JSONValue.string)), "apps": .array(v.by == "apps" ? v.apps.filter { $0.chosen && $0.mayChoose }.map { .string($0.id) } : v.by == "chosen" ? v.apps.filter(\.chosen).map { .string($0.id) } : [])]
    }
}
