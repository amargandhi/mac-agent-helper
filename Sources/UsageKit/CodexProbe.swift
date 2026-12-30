import Foundation
import HelperCore

/// One signed-in Codex, asked through its own app-server.
struct CodexProbe: UsageProbe {
    /// The only methods this app may ever call. Others can spend credits or send email.
    enum Method: String { case initialize, initialized, account = "account/read", limits = "account/rateLimits/read" }
    let home: String?
    let tool: String?
    let proxy: ProxyConfig
    var provider: Provider { .codex }
    var slot: String { "codex:" + (home ?? "default") }

    /// nil when Codex keeps its sign-in in the keychain: then nothing here shows a change of account.
    var mark: String? { loginSaved ? "\(tool ?? "") \(Self.date(loginFile))" : nil }

    func read(_ ask: Ask) async -> ProbeResult {
        guard let tool else { return .init(signIn: .signedOut(why: "The Codex command is not installed on this Mac.", worthShowing: false), limits: .notAsked) }
        let me = self
        let before = mark, result = await Blocking.run { me.readNow(tool, due: ask.due) }
        // Whose answer was that: the old account's or the new one's?
        return mark == before ? result : .init(signIn: .couldNotCheck("The Codex sign-in changed during the check."), limits: .notAsked)
    }

    private func readNow(_ tool: String, due: (String) -> Bool) -> ProbeResult {
        var signIn = SignIn.couldNotCheck("Codex did not say which account is signed in.")
        do {
            let p = try LineProcess(tool, ["app-server"], env: ChildSettings.environment(home.map { ["CODEX_HOME": $0] } ?? [:], app: .codex, proxy: proxy), cwd: ChildSettings.folder, timeout: 25)
            defer { p.close() }
            guard try call(p, 1, .initialize, ["clientInfo": ["name": "agent_helper", "title": "Mac Agent Helper", "version": "1.0"]])["result"] is [String: Any] else { return .init(signIn: .couldNotCheck("This version of Codex did not accept the check."), limits: .notAsked) }
            try p.send(["method": Method.initialized.rawValue])
            signIn = Self.signIn(try call(p, 2, .account, ["refreshToken": false]), loginSaved: loginSaved)
            guard case .account(let who) = signIn, due(who.id) else { return .init(signIn: signIn, limits: .notAsked) }
            let reply = try call(p, 3, .limits, nil)
            if let m = (reply["error"] as? [String: Any])?["message"] as? String, Refusal.signInExpired(m) {
                return .init(signIn: .signedOut(why: "Codex on this Mac has a saved sign-in that no longer works. Sign in again.", worthShowing: true), limits: .notAsked)
            }
            return .init(signIn: signIn, limits: Self.agreed(Self.limits(reply), who: who))
        } catch {
            if case .account = signIn { return .init(signIn: signIn, limits: .failed("Codex did not give its limits.")) }
            return .init(signIn: signIn, limits: .notAsked)
        }
    }

    private func call(_ p: LineProcess, _ id: Int, _ method: Method, _ params: [String: Any]?) throws -> [String: Any] {
        var message: [String: Any] = ["id": id, "method": method.rawValue]
        if let params { message["params"] = params }
        try p.send(message)
        return try p.wait { ($0["id"] as? Int) == id && $0["method"] == nil }
    }

    /// Only asks whether the file is there, and its date. It is never opened.
    private var loginFile: String { (home ?? NSHomeDirectory() + "/.codex") + "/auth.json" }
    private var loginSaved: Bool { FileManager.default.fileExists(atPath: loginFile) }

    static func signIn(_ reply: [String: Any], loginSaved: Bool) -> SignIn {
        guard let result = reply["result"] as? [String: Any] else { return .couldNotCheck("Codex did not say which account is signed in.") }
        guard result.keys.contains("account") else { return .couldNotCheck("Codex did not say which account is signed in.") }
        guard let account = result["account"] as? [String: Any] else {
            if result["requiresOpenaiAuth"] as? Bool == false { return .signedOut(why: "Codex uses another service on this Mac and needs no sign-in.", worthShowing: false) }
            return loginSaved ? .signedOut(why: "Codex is not signed in, although a sign-in is saved on this Mac. Open Codex to check.", worthShowing: true) : .signedOut(why: "Codex is signed out on this Mac.", worthShowing: false)
        }
        switch account["type"] as? String {
        case "chatgpt": break
        case "apiKey": return .unnamed(why: "Codex uses an API key on this Mac, so it has no account limits to show.")
        case "amazonBedrock", "gcp": return .unnamed(why: "Codex uses another company's service on this Mac, so it has no account limits to show.")
        default: return .unnamed(why: "Codex is signed in here in a way this app does not know.")
        }
        let workspace = (result["workspaceRouting"] as? [String: Any])?["chatgptAccountId"] as? String
        let who = Identity(provider: .codex, email: account["email"] as? String, organisationID: workspace, organisation: (account["workspaceName"] as? String).map { Text.safe($0) }, plan: (account["planType"] as? String).map { Text.safe($0, max: 30) }, userID: result["userId"] as? String)
        return who.isKnown ? .account(who) : .unnamed(why: "Codex is signed in here, but does not say to which account.")
    }

    /// Two parts of one program that name different accounts: nobody's figures, and nobody's permission, until they agree.
    static func agreed(_ limits: LimitsResult, who: Identity) -> LimitsResult {
        let terms: Terms? = switch limits { case .read(_, _, let t): t; case .unavailable(_, let t): t; default: nil }
        guard let a = terms?.account, let w = who.organisationID, a != w else { return limits }
        return .failed("Codex gave the limits of another account.")
    }
    static func limits(_ reply: [String: Any]) -> LimitsResult {
        if let e = reply["error"] as? [String: Any] {
            let m = e["message"] as? String ?? ""
            let code = ClaudeLimits.number(e["code"])
            if code == 429 || Refusal.matches(m) { return .refused(Refusal.codex, after: Refusal.delay(e)) }
            return .failed(code == -32601 ? "This version of Codex has no limits check." : "Codex could not fetch its limits.")
        }
        guard let result = reply["result"] as? [String: Any] else { return .failed("Codex gave an answer this app cannot read.") }
        // One bad limit does not take the others with it.
        var sets = (result["rateLimitsByLimitId"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
        if let one = result["rateLimits"] as? [String: Any] { let id = one["limitId"] as? String ?? "codex"; if sets[id] == nil { sets[id] = one } }
        let out = windows(sets), terms = Terms(paid: paid(sets["codex"]), allowed: result["ordinaryUsageAllowed"] as? Bool, account: result["accountId"] as? String, credits: credits(result["rateLimitResetCredits"]), plan: (sets["codex"]?["planType"] as? String).flatMap { $0.isEmpty || $0 == "unknown" ? nil : Text.safe($0, max: 30) })
        return out.allSatisfy { $0.usedPercent == nil } ? .unavailable("Codex gave no limits for this account.", terms: terms) : .read(out, source: "codex app-server", terms: terms)
    }
    /// Resets that can be used once, until they expire. Their names and texts are not kept, and their ids only as a hash. Nothing here ever uses one.
    static func credits(_ v: Any?) -> Terms.Credits? {
        guard let s = v as? [String: Any], let n = ClaudeLimits.number(s["availableCount"]), (0...10_000).contains(n) else { return nil }
        let list = (s["credits"] as? [[String: Any]])?.prefix(200).compactMap { c -> Terms.Credits.One? in
            guard let id = c["id"] as? String, !id.isEmpty else { return nil }; func time(_ k: String) -> Date? { ClaudeLimits.number(c[k]).flatMap(ClaudeLimits.moment) }
            return .init(id: Text.shortHash(id), state: (c["status"] as? String).flatMap { ["available", "redeeming", "redeemed"].contains($0) ? $0 : nil } ?? "unknown", granted: time("grantedAt"), expires: time("expiresAt"))
        }
        return .init(available: Int(n), listed: list)
    }
    /// Whether Codex goes on with paid credits once the limit is used up. nil when it does not say.
    static func paid(_ set: [String: Any]?) -> Bool? {
        if set?["spendControlReached"] as? Bool == true { return false }
        guard let c = set?["credits"] as? [String: Any], let has = c["hasCredits"] as? Bool else { return nil }
        guard has || c["unlimited"] as? Bool == true else { return false }
        return set?["spendControlReached"] as? Bool == false ? true : nil          // credits, but nobody said whether they may be spent
    }
    static func windows(_ sets: [String: [String: Any]]) -> [LimitWindow] {
        var out: [LimitWindow] = []
        for (key, set) in sets.sorted(by: { ($0.key == "codex" ? "" : $0.key) < ($1.key == "codex" ? "" : $1.key) }) {
            for slot in ["primary", "secondary"] {
                guard let w = set[slot] as? [String: Any] else { continue }
                let minutes = ClaudeLimits.number(w["windowDurationMins"]).flatMap { $0 >= 1 && $0 < 1e6 ? $0 : nil }
                let (id, title) = name(minutes: minutes, slot: slot)
                let extra = key == "codex" ? nil : Text.safe(set["limitName"] as? String ?? key, max: 40)
                var window = LimitWindow(id: extra == nil ? id : "\(id)-\(Text.slug(key))", title: extra.map { "\(title), \($0)" } ?? title, usedPercent: ClaudeLimits.percent(w["usedPercent"]), resetsAt: ClaudeLimits.number(w["resetsAt"]).flatMap(ClaudeLimits.moment), durationSeconds: minutes.map { $0 * 60 })
                if extra != nil { window.extra = true }
                if out.contains(where: { $0.id == window.id }) { window.id += "-\(slot)"; window.title += slot == "primary" ? ", main limit" : ", second limit" }     // two of the same length are still two limits
                if !out.contains(where: { $0.id == window.id }) { out.append(window) }
            }
        }
        return out
    }

    static func name(minutes: Double?, slot: String) -> (String, String) {
        guard let m = minutes, m > 0 else { return (slot, slot == "primary" ? "Main limit" : "Second limit") }
        // Some versions of Codex say 299 and 10079 minutes for 5 hours and a week.
        func whole(_ unit: Double) -> Int? { let n = (m / unit).rounded(); return n >= 1 && abs(m - n * unit) <= 1 ? Int(n) : nil }
        if let d = whole(1440) { return d == 7 ? ("week", "Week") : ("\(d)d", d == 1 ? "1 day" : "\(d) days") }
        if let h = whole(60) { return ("\(h)h", h == 1 ? "1 hour" : "\(h) hours") }
        let n = Int(m.rounded()); return ("\(n)m", "\(n) min")
    }
}
