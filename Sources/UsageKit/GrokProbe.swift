import Foundation
import HelperCore

/// Grok Build's own command says who is signed in (`grok whoami --format json`) and how much of the plan is used (`grok usage --json`).
/// Nothing else is run or opened: not its sign-in files, not its sessions, not a prompt.
///
/// `whoami` follows `agent status`: `isAuthenticated`, `hasAccessToken` and `hasRefreshToken` are true or false, never the tokens themselves,
/// and when the account server answers it adds `userEmail`, `userId` and `teamId`. Only those three can name an account.
struct GrokProbe: UsageProbe {
    let tools: [String], app: Bool, proxy: ProxyConfig
    var provider: Provider { .grok }
    var slot: String { Self.slot }
    /// As often as Antigravity's: each question starts a program.
    var holds: TimeInterval { 870 }
    /// HistoryKit counts this Mac's Grok Build chats under the same folder, so they join this sign-in's account.
    static let slot = "grok:default", source = "grok usage"
    /// The only two things this ever runs. Neither starts a sign-in, a session or an update.
    static let isSignedIn = ["whoami", "--format", "json"], usage = ["usage", "--json"]

    // Neon's lines: every line below is shown to a person.
    static let notInstalled = "Grok Build is not installed on this Mac."
    static let askTool = "Grok Build is signed in, but this app could not read its usage or tell which account it is."
    static let askApp = "Only the Grok Build desktop app is on this Mac. Without the grok command, its limits cannot be read."
    static let signedOut = "Grok Build is signed out on this Mac."
    static let noAnswer = "Grok Build did not answer in time when asked for its account or usage."
    static let unconfirmed = "The Grok Build account could not be confirmed, or it changed during the check. No figures are shown."
    static let team = "This account's team manages its usage, so Grok Build gives no figures. Work is not affected."

    init(tool: String?, app: Bool? = nil, proxy: ProxyConfig) { self.init(tools: tool.map { [$0] } ?? [], app: app, proxy: proxy) }
    init(tools: [String] = Provider.grok.commands(), app: Bool? = nil, proxy: ProxyConfig) {
        self.tools = tools; self.proxy = proxy
        self.app = app ?? ["/Applications", NSHomeDirectory() + "/Applications"].contains { FileManager.default.fileExists(atPath: $0 + "/Grok Build.app") }
    }

    func read(_ ask: Ask) async -> ProbeResult {
        guard let tool = tools.first else { return .init(signIn: .signedOut(why: app ? Self.askApp : Self.notInstalled, worthShowing: app), limits: .notAsked) }
        let env = Self.environment()
        return await Blocking.run {
            Self.readNow(ask) { args, timeout in try Capture.answer(tool, args, env: env, cwd: ChildSettings.folder, timeout: timeout) }
        }
    }

    /// Settings inherited from whatever started the helper could point the command at another account or another home, so they are dropped.
    /// Grok Build has no place in the VPN's list of apps, so it goes the way the helper itself goes.
    static func environment(from: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var e = from.filter { key, _ in !["GROK", "XAI", "CURSOR", "OTEL"].contains { key.uppercased().hasPrefix($0) } }
        let home = NSHomeDirectory()
        e["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:\(home)/.npm-global/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        e["GROK_DISABLE_AUTOUPDATER"] = "1"; e["NO_COLOR"] = "1"
        return e
    }

    static func readNow(_ ask: Ask, answer: ([String], TimeInterval) throws -> (text: Data, code: Int32?)) -> ProbeResult {
        let first: Who
        do { first = who(try answer(isSignedIn, 10)) } catch { return .init(signIn: .couldNotCheck(noAnswer), limits: .notAsked) }
        let signIn: SignIn
        switch first {
        case .noAnswer: return .init(signIn: .couldNotCheck(noAnswer), limits: .notAsked)
        case .unclear: return .init(signIn: .couldNotCheck(unconfirmed), limits: .notAsked)
        case .signedOut: return .init(signIn: .signedOut(why: signedOut, worthShowing: false), limits: .notAsked)
        case .unnamed: signIn = .unnamed(why: askTool)
        case .account(let who): signIn = .account(who)
        }
        let id = if case .account(let who) = signIn { who.id } else { slot }
        guard ask.due(id) else { return .init(signIn: signIn, limits: .notAsked) }

        let reply: (text: Data, code: Int32?)
        do { reply = try answer(usage, 20) } catch { return .init(signIn: signIn, limits: .failed(noAnswer)) }
        guard let code = reply.code else { return .init(signIn: signIn, limits: .failed(noAnswer)) }
        let text = String(data: reply.text.prefix(4096), encoding: .utf8) ?? ""
        if code != 0 {
            if Refusal.matches(text) { return .init(signIn: signIn, limits: .refused(askTool)) }
            return .init(signIn: signIn, limits: .failed(askTool))
        }
        // A team that meters its own turns says so in a sentence, with no figures. Work goes on; the limit is somebody else's.
        if text.contains("managed by your team") { return .init(signIn: signIn, limits: .unavailable(team, terms: Terms(allowed: true))) }
        guard let row = AllowanceParser.grok(reply.text, now: Date()), !row.windows.isEmpty else { return .init(signIn: signIn, limits: .failed(askTool)) }

        // The figures do not say whose they are. They are kept only when the same account is still signed in afterwards.
        if case .account(let before) = signIn {
            guard let again = try? answer(isSignedIn, 10), case .account(let after) = who(again), after.id == before.id else {
                return .init(signIn: .couldNotCheck(unconfirmed), limits: .failed(askTool))
            }
        }
        return .init(signIn: signIn, limits: .read(row.windows, source: source, terms: Terms(plan: row.plan)))
    }

    enum Who: Equatable { case account(Identity), unnamed, signedOut, unclear, noAnswer }

    /// Reads only the fields that name the account. The token fields are true or false and are never kept.
    static func who(_ reply: (text: Data, code: Int32?)) -> Who {
        guard reply.code != nil else { return .noAnswer }
        guard reply.text.count < 1 << 16, let o = (try? JSONSerialization.jsonObject(with: reply.text)) as? [String: Any] else {
            // Older builds answer in words only. "Not logged in" is the one sentence that is sure.
            let line = String(data: reply.text.prefix(512), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return line.hasPrefix("Not logged in") ? .signedOut : .unclear
        }
        let signedIn = o["isAuthenticated"] as? Bool
        let status = (o["status"] as? String)?.lowercased()
        if signedIn == false || status == "unauthenticated" || status == "logged_out" { return .signedOut }
        guard signedIn == true, reply.code == 0 else { return .unclear }
        let email = (o["userEmail"] ?? o["email"]).flatMap(Self.email)
        let user = (o["userId"] ?? o["user_id"]).flatMap(Self.plainID)
        let team = (o["teamId"] ?? o["team_id"]).flatMap(Self.plainID)
        let who = Identity(provider: .grok, email: email, organisationID: team, userID: email == nil ? user : nil)
        return who.email != nil || who.userID != nil ? .account(who) : .unnamed
    }
    private static func email(_ v: Any) -> String? {
        guard let s = v as? String, s.utf8.count <= 200 else { return nil }
        return s.wholeMatch(of: #/[a-zA-Z0-9._%+\-]{1,100}@[a-zA-Z0-9\-]+(?:\.[a-zA-Z0-9\-]+)+/#).map { String($0.0).lowercased() }
    }
    /// A number or a short id of letters, digits and -_. Anything longer could be something that must not be kept.
    private static func plainID(_ v: Any) -> String? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { let i = n.int64Value; return i > 0 && Double(i) == n.doubleValue ? String(i) : nil }
        guard let s = v as? String, (1...64).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 }) else { return nil }
        return s
    }
}
