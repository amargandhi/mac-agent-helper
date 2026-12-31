import Foundation
import HelperCore

let vpnHelp = """
MacAgentHelper vpn show    what is set up, which apps are covered and what each last did
MacAgentHelper vpn check    connects now, and says which address and country each provider saw
MacAgentHelper vpn on|off
MacAgentHelper vpn apps [--all]    every app found on this Mac, and the websites: through the VPN, yes or no
MacAgentHelper vpn provider NAME yes|no  Turn the VPN on or off for a provider (anthropic, openai, google, or claude, codex, gemini, chatgpt, antigravity).
MacAgentHelper vpn app ID yes|no    one app, such as claude, claude-app, codex, t3 or com.google.Chrome. Only its traffic to the chosen providers and websites goes through
MacAgentHelper vpn site NAME yes|no    one website, such as claude.ai, in browsers. Everything else goes direct
MacAgentHelper vpn only claude    Claude Code, the Claude app, Anthropic and Claude’s websites, and nothing else
MacAgentHelper vpn test    looks which way each chosen app and website leaves, and from which country
MacAgentHelper vpn configure --apps \(VPNApp.routable.map(\.rawValue).joined(separator: ","))    or --vendors \(VPNVendor.allCases.map(\.rawValue).joined(separator: ",")) (choosing one clears the other)
  --kind wireguard|socks5|http|ssh|none  --endpoint HOST:PORT|MAC  --title TEXT  --secret-file NAME  --domains SITE,SITE
MacAgentHelper vpn run APP [--if-on] [-- ARGUMENTS]    starts the app so that its traffic goes through the VPN. Changes no settings
  --if-on also starts it when the VPN is off. For an alias: alias claude='MacAgentHelper vpn run claude --if-on --'
MacAgentHelper vpn task APP -- COMMAND [ARGUMENTS]    require a verified US exit for one local command and its children
  Use claude, codex or t3. Only HTTPS to chosen sites via the task proxy. Direct sockets are blocked, even when the VPN goes off.
  This does not cover separate apps, Docker containers or system services. To end the restriction, finish the command.
MacAgentHelper vpn env APP    the same variables, to put in front of a command you start yourself
Add --on MAC, --on MAC,MAC or --all to show, check, on, off, provider, app, site, only, test and configure. Every yes and no is listed with who did it: MacAgentHelper setup activity
\(VPNReport.covers) \(VPNReport.asks)
Only a person can add the VPN file, or choose what happens when the VPN drops: the main window → VPN.\(VPNFileKind.why.map { "\nKind wireguard: \($0)" } ?? "")
"""

extension Options {
    /// `vpn` or `vpn show` is a read: this Mac's own state in full, or what is known of the others. Nil: another action.
    mutating func vpnShow(_ on: String?) throws -> (verb: String, args: Arguments)? {
        guard let w = peek else { return ("vpn-state", [:]) }
        if w == "apps", on == nil { _ = pop(); let all = try flag("all"); return ("vpn-apps", all ? ["all": true] : [:]) }
        guard ["show", "env", "run"].contains(w) else { return nil }
        guard w == "show" else { throw usage("Use MacAgentHelper vpn \(w) without other options.", "MacAgentHelper vpn --help") }
        _ = pop(); let all = try flag("all")
        return on != nil || all ? ("show", ["topic": "vpn"]) : ("vpn-state", [:])
    }
    mutating func vpnArguments(_ a: inout Arguments) throws {
        // The short ways to one yes or no.
        if let w = peek, ["app", "site", "provider", "only"].contains(w) {
            _ = pop(); guard let name = pop() else { throw usage("Name \(w == "site" ? "a website" : w == "provider" ? "a provider" : "an app").", "MacAgentHelper vpn --help") }
            a["action"] = "choose"; if try flag("all") { a["on"] = "all" }; a["timeout_s"] = 30
            if w == "only" { guard name == "claude" else { throw usage("Use: MacAgentHelper vpn only claude", "MacAgentHelper vpn --help") }; a["only"] = "claude"; return }
            guard let word = pop()?.lowercased(), let yes = ["yes": true, "on": true, "true": true, "no": false, "off": false, "false": false][word] else { throw usage("End with yes or no.", "MacAgentHelper vpn \(w) \(name) yes") }
            a[w == "app" ? "apps" : w == "provider" ? "providers" : "sites"] = .object([name: .bool(yes)]); return
        }
        let action = try choice("action", ["check", "status", "on", "off", "configure", "test", "apps", "allow", "restore"])
        a["action"] = .string(action)
        if try flag("all") { a[action == "apps" ? "all" : "on"] = action == "apps" ? true : "all" }
        guard action == "configure" else { a["timeout_s"] = action == "off" ? 20 : ["allow", "restore"].contains(action) ? 170 : 30; return }
        a["kind"] = try options("kind", ["wireguard", "socks5", "http", "ssh", "none"]); a["by"] = try options("by", ["chosen", "apps", "vendors"])
        for (flag, key) in [("title", "title"), ("endpoint", "endpoint"), ("secret-file", "secret_file")] { a[key] = take(flag).map(JSONValue.string) }
        for key in ["apps", "vendors", "domains"] { a[key] = try list(key) }
        if let b = take("block-if-down") { guard let v = Bool(b) else { throw usage("Use --block-if-down=true or false.") }; a["block_if_down"] = .bool(v) }
        guard a.keys.contains(where: { !["action", "on", "owner", "require_live"].contains($0) }) else { throw usage("Name at least one thing to change.", "MacAgentHelper vpn --help") }
        try validateVPN(a)
    }
    private mutating func options(_ key: String, _ allowed: [String]) throws -> JSONValue? {
        guard let v = take(key) else { return nil }
        guard allowed.contains(v) else { throw usage("Unknown \(key).", "Choose \(allowed.joined(separator: ", ")).") }
        return .string(v)
    }
}

/// `vpn env`, `vpn run` and `vpn task`. Nil: another command.
func vpnStart(_ argv: [String], ask: (Request) throws -> Answer = { try Transport().send($0, timeout: $0.verb == "vpn" ? 35 : 10) }, portFor: (UInt16) throws -> UInt16 = VPNTask.portFor, start: ([String], [String: String]) throws -> Void = startInPlace) throws -> String? {
    guard argv.first == "vpn", argv.count > 1, ["env", "run", "task"].contains(argv[1]), !argv.contains("--help") || argv.contains("--") else { return nil }
    if argv[1] == "task" {
        try VPNTask.launch(Array(argv.dropFirst(2)), ask: ask, portFor: portFor, start: start)
        return ""
    }
    guard argv.count > 2, let app = VPNApp(rawValue: argv[2].lowercased()), let command = app.command else { throw usage("Name an app: \(VPNApp.routable.map(\.rawValue).joined(separator: ", ")). Nothing was started.") }
    var rest = Array(argv.dropFirst(3)), anyway = false; if rest.first == "--if-on" { anyway = true; rest.removeFirst() }
    if rest.first == "--" { rest.removeFirst() } else if !rest.isEmpty { throw usage("Put -- before the app’s own arguments. Nothing was started.", "MacAgentHelper vpn run \(app.id) -- …") }
    let add = try VPNLaunch.environment(for: app.id, ask: ask)
    guard !add.isEmpty || anyway && argv[1] == "run" else { throw Failure(.notMet, "The VPN is off, or not chosen for \(app.title). Nothing was started.", fix: "MacAgentHelper vpn show") }
    guard argv[1] == "run" else { return add.sorted { $0.key < $1.key }.map { "export \($0.key)='\($0.value)'" }.joined(separator: "\n") }
    try start([command] + rest, add); return ""
}
/// Becomes the app, in the same window and with everything else in the environment as it was.
func startInPlace(_ words: [String], _ add: [String: String]) throws {
    for (k, v) in add { setenv(k, v, 1) }
    var c = words.map { strdup($0) }; c.append(nil)
    execvp(words[0], &c)
    throw Failure(.notFound, "The command \(words[0]) was not found. Nothing was started.", fix: "Check that it is installed and on your PATH.")
}

private func validEndpoint(_ s: String) -> Bool {
    guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter || ".-_:[]".contains($0)) }) else { return false }
    guard let separator = s.lastIndex(of: ":") else { return safeID(s) }
    let host = s[..<separator], port = s[s.index(after: separator)...]
    guard !host.isEmpty, let number = UInt16(port), number != 0 else { return false }
    return !host.contains(":") || host.hasPrefix("[") && host.hasSuffix("]")
}
func validateVPN(_ a: Arguments) throws {
    let allowed: Set<String> = ["action", "kind", "title", "endpoint", "secret_file", "domains", "by", "apps", "vendors", "sites", "providers", "only", "all", "block_if_down", "on", "owner", "require_live", "request_id", "timeout_s", "attempt", "holder"]
    guard Set(a.keys).isSubset(of: allowed),
          a["secret_file"].map({ $0.string.map(safeID) == true && $0 != "." && $0 != ".." }) ?? true,
          a["endpoint"].map({ $0.string.map(validEndpoint) == true }) ?? true else {
        throw usage("Invalid VPN options.", "Use a host and port or a Mac’s id, and only the added file’s name.")
    }
}
