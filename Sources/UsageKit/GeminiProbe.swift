import Foundation
import HelperCore

/// Gemini CLI says whose Google account it signed in with, and gives no limits anywhere this app may look.
///
/// Who: `~/.gemini/google_accounts.json`, `{"active": email or null, "old": [emails]}`, which Gemini CLI writes when someone signs in with Google and
/// empties when they sign out. It holds no secret. Only `active` is read. How it signs in: `security.auth.selectedType` in `~/.gemini/settings.json`
/// (`selectedAuthType` before), one of oauth-personal, gemini-api-key, vertex-ai, cloud-shell, compute-default-credentials, gateway. Nothing else in
/// that file is looked at. `oauth_creds.json` and the keychain entry are never opened.
///
/// Limits: in version 0.71 only `/stats` inside a chat shows them, asked of Google's Code Assist service (`retrieveUserQuota`) with the
/// sign-in's own token. No command prints them, so the token would have to be read, and it is not. The limits are unavailable.
struct GeminiProbe: UsageProbe {
    /// `~/.gemini`, and `~/.cache/.gemini`, where a run in Gemini CLI's `sandbox-exec` keeps the same files.
    let folder: String, sandbox: String
    var provider: Provider { .gemini }
    var slot: String { Self.slot }
    /// HistoryKit counts the chats in both folders under this name.
    static let slot = "gemini:default"
    static let source = "gemini google_accounts.json"
    /// The ways in that are a Google account of the person's own.
    static let google: Set<String> = ["oauth-personal", "LOGIN_WITH_GOOGLE"]

    init(home: String) { folder = home + "/.gemini"; sandbox = home + "/.cache/.gemini" }

    var accounts: String { folder + "/google_accounts.json" }
    var settings: String { folder + "/settings.json" }
    var mark: String? { [accounts, sandbox + "/google_accounts.json", settings].map(Self.date).joined(separator: "|") }

    func read(_ ask: Ask) async -> ProbeResult {
        let active = Self.active(accounts) ?? Self.active(sandbox + "/google_accounts.json")
        return Self.result(auth: Self.auth(settings), hasAccounts: active != nil, email: active ?? nil)
    }

    /// `hasAccounts`: Gemini CLI wrote its list of accounts. `email`: the one signed in now, as it wrote it.
    static func result(auth: String?, hasAccounts: Bool, email: String?) -> ProbeResult {
        if let auth, !google.contains(auth) {
            // An API key or a cloud project's credentials: it works, but no file says whose. Any address left from an earlier Google sign-in is not this one.
            return .init(signIn: .unnamed(why: GeminiWords.otherSignIn), limits: .unavailable(GeminiWords.noLimits))
        }
        if let email { return .init(signIn: .account(Identity(provider: .gemini, email: email)), limits: .unavailable(GeminiWords.noLimits)) }
        // Signed in with Google once, now signed out, or never set up.
        return .init(signIn: .signedOut(why: auth == nil && !hasAccounts ? GeminiWords.notSetUp : GeminiWords.signedOut, worthShowing: auth != nil), limits: .notAsked)
    }

    /// The address in `active`. nil: no such file. `.some(nil)`: none, or nothing that looks like one.
    static func active(_ path: String) -> String?? {
        guard let d = small(path) else { return nil }
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return .some(nil) }
        return .some((o["active"] as? String).flatMap(email))
    }
    static func email(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.utf8.count <= 254 else { return nil }
        return t.wholeMatch(of: #/[a-zA-Z0-9._%+\-]{1,100}@[a-zA-Z0-9\-]+(?:\.[a-zA-Z0-9\-]+)+/#).map { String($0.0) }
    }
    /// How Gemini CLI signs in, from its settings. nil when they do not say, or cannot be read: they may have comments in them.
    static func auth(_ path: String) -> String? {
        guard let d = small(path), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        let chosen = ((o["security"] as? [String: Any])?["auth"] as? [String: Any])?["selectedType"] ?? o["selectedAuthType"]
        return (chosen as? String).flatMap { $0.utf8.count <= 64 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } ? $0 : nil }
    }
    private static func small(_ path: String) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: (1 << 20) + 1), d.count <= 1 << 20 else { return nil }
        return d
    }
}

/// What a person reads about Gemini CLI. Neon writes these words: each is a marked placeholder until then.
enum GeminiWords {
    static let signedOut = "Gemini CLI was signed in with Google on this Mac, but is now signed out."          // Gemini CLI was signed in with Google and is not now
    static let notSetUp = "Gemini CLI has not been signed in on this Mac yet."            // Gemini CLI has not been signed in on this Mac
    static let otherSignIn = "Gemini CLI uses an API key or Google Cloud on this Mac, so it has no named account."      // signed in with an API key or cloud credentials, so no account is named
    static let noLimits = "Gemini CLI only shows its limits in a chat with /stats, so this app cannot read them."            // Gemini CLI shows its limits only inside a chat (/stats), so none are read
}
