import Foundation
import HelperCore

/// Who is signed in, as the provider's own command reports it.
struct Identity: Sendable, Equatable {
    var provider: Provider
    var email: String?
    var organisationID: String?
    var organisation: String?
    var plan: String?
    var userID: String?             // only used when there is no email
    var id: String { "\(provider.rawValue)/" + Text.shortHash("\(email ?? userID.map { "user/" + $0 } ?? "")|\(organisationID ?? organisation ?? "")") }
    /// Without any of these, two different people would look like one account.
    var isKnown: Bool { [email, userID, organisationID].contains { $0?.isEmpty == false } }
}

enum SignIn: Sendable {
    case account(Identity)
    /// worthShowing: a login is saved but no longer works, or the account cannot be named, so the owner should know.
    case signedOut(why: String, worthShowing: Bool)
    /// The tool works here, but does not say whose account it is. Its figures stay with this Mac: no account, no sign-in time, no total.
    case unnamed(why: String)
    case couldNotCheck(String)
}

enum LimitsResult: Sendable {
    case read([LimitWindow], source: String, terms: Terms = Terms())
    case refused(String, after: TimeInterval? = nil)   // asked too often: back off, for as long as it said if it did
    case unavailable(String, terms: Terms? = nil)      // the provider gives no figures for this account. It can still say whether work may go on
    case failed(String)
    case notAsked
    /// Only a named answer can settle a change between workspaces with the same name.
    var saysWho: Bool {
        let terms: Terms? = switch self { case .read(_, _, let t): t; case .unavailable(_, let t): t; default: nil }
        return terms?.account?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}

/// What the provider said besides the figures. nil when it did not say.
struct Terms: Sendable, Equatable {
    var paid: Bool?                 // work past the limit is charged to paid credits
    var allowed: Bool?              // ordinary work may go on, whatever the percentages look like
    var account: String?            // the provider's own id for the account these figures are for. Kept as a hash
    var credits: Credits? = nil     // resets it gave that can be used once. nil: it did not say
    var plan: String? = nil         // the plan these figures are for. The sign-in can still name the one from before a change
    struct Credits: Sendable, Equatable { var available: Int, listed: [One]?; struct One: Sendable, Equatable { var id: String, state: String, granted: Date?, expires: Date? } }
}
struct ProbeResult: Sendable { var signIn: SignIn; var limits: LimitsResult }

/// One place an account can be signed in: a provider and its settings folder.
protocol UsageProbe: Sendable {
    var provider: Provider { get }
    var slot: String { get }
    /// Changes whenever the sign-in may have changed, so a check that would only repeat itself can be left out. Made from file dates;
    /// no sign-in file is ever opened. nil when there is nothing to go by.
    var mark: String? { get }
    /// Without a mark: how long its last answer about who is signed in holds while nothing else is wanted. Each question starts a program.
    var holds: TimeInterval { get }
    /// Asks who is signed in, then reads the limits only if they are due for that account.
    func read(_ ask: Ask) async -> ProbeResult
}
extension UsageProbe {
    var mark: String? { nil }
    var holds: TimeInterval { 0 }
    static func date(_ path: String) -> String { var s = stat(); return stat(path, &s) == 0 ? "\(s.st_ino) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)" : "none" }
}
struct Ask: Sendable {
    var last: String?                               // the account that was signed in here last time
    var due: @Sendable (String) -> Bool             // may this account's limits be asked for now?
}

enum Refusal {
    /// What an account says when its provider would not be asked. Another Mac reads it in the same words and waits too.
    static let claude = "Claude refused the check: asked too often.", codex = "Codex refused the check: asked too often."
    /// There are limits and none were given. Nobody said why, so only the Mac that got this answer waits.
    static let noLimits = "Claude gave no limits this time."
    /// How long another Mac still leaves this account alone, by what it says about it. Never longer than a day.
    static func wait(_ why: String?) -> TimeInterval? {
        guard let why, [claude, codex].contains(where: why.contains), let m = why.firstMatch(of: #/Next try in (\d{1,4}) min\./#), let n = Double(m.1), n > 0 else { return nil }
        return min(86400, n * 60)
    }
    /// Words the providers use when a check itself was asked for too often.
    static func matches(_ message: String) -> Bool {
        let m = message.lowercased()
        return has(429, m) || ["too many requests", "rate limited", "rate_limit", "rate-limited", "try again later", "overloaded"].contains { m.contains($0) }
    }
    /// A number on its own, so "Record 4290" is not a refusal.
    private static func has(_ code: Int, _ m: String) -> Bool { m.range(of: "(^|[^0-9a-z])\(code)($|[^0-9a-z])", options: .regularExpression) != nil }
    /// How long the provider asks to be left alone, when it says so in a field of its own.
    static func delay(_ error: [String: Any]) -> TimeInterval? {
        [error, error["data"] as? [String: Any] ?? [:]].lazy.flatMap { box in ["retryAfterSeconds", "retry_after_seconds", "retryAfter", "retry_after"].lazy.compactMap { ClaudeLimits.number(box[$0]) } }.first { $0 > 0 && $0 <= 7 * 86400 }
    }
    static func signInExpired(_ message: String) -> Bool {
        let m = message.lowercased()
        return has(401, m) || m.contains("token_expired") || m.contains("sign in again") || m.contains("signing in again") || m.contains("authentication required")
    }
}

enum Blocking {
    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in OwnThread.run { c.resume(returning: work()) } }
    }
}
