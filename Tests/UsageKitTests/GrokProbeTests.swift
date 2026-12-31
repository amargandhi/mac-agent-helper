import Foundation
import HelperCore
import Testing
@testable import UsageKit

/// Grok Build's own answers, in the shape `grok` 2.0.21 gives them. Accounts and figures are made up.
struct GrokProbeTests {
    private typealias Reply = (text: Data, code: Int32?)
    private static let signedOut = #"{"status":"unauthenticated","isAuthenticated":false,"hasAccessToken":false,"hasRefreshToken":false,"message":"Not logged in"}"#
    private static func signedIn(_ email: String? = "Someone@Example.invalid", user: Any? = 123, team: Any? = "t-9") -> String {
        var o: [String: Any] = ["status": "authenticated", "isAuthenticated": true, "hasAccessToken": true, "hasRefreshToken": true, "message": "Logged in"]
        if let email { o["userEmail"] = email }; if let user { o["userId"] = user }; if let team { o["teamId"] = team }
        return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }
    private static let usage = #"{"status":"ok","plan":"SuperGrok","period":"weekly","usedPercent":41.5,"partialFailure":null,"resetsAt":"2027-01-04T12:00:00Z"}"#

    /// Answers in turn, and remembers what was asked.
    private final class Tool: @unchecked Sendable {
        var replies: [[String]: [Reply]], asked: [[String]] = []
        init(_ r: [[String]: [Reply]]) { replies = r }
        func answer(_ args: [String], _ budget: TimeInterval) throws -> Reply {
            asked.append(args)
            guard var list = replies[args], !list.isEmpty else { throw CocoaError(.executableNotLoadable) }
            let r = list.removeFirst(); if !list.isEmpty { replies[args] = list }
            return r
        }
    }
    private func reply(_ s: String, _ code: Int32? = 0) -> Reply { (Data(s.utf8), code) }
    private func ask(due: Bool = true) -> Ask { Ask(last: nil, due: { _ in due }) }

    @Test func signedOutAsThisMacSaysItIsNeverAskedForFigures() {
        let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedOut)]])
        let r = GrokProbe.readNow(ask(), answer: tool.answer)
        guard case .signedOut(_, let showing) = r.signIn, case .notAsked = r.limits else { Issue.record("\(r)"); return }
        #expect(!showing && tool.asked == [GrokProbe.isSignedIn])
    }

    @Test func namedAccountGetsItsFiguresWhenStillSignedInAfterwards() throws {
        let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedIn()), reply(Self.signedIn())], GrokProbe.usage: [reply(Self.usage)]])
        let r = GrokProbe.readNow(ask(), answer: tool.answer)
        guard case .account(let who) = r.signIn, case .read(let windows, let source, let terms) = r.limits else { Issue.record("\(r)"); return }
        #expect(who.provider == .grok && who.email == "someone@example.invalid" && who.organisationID == "t-9" && who.userID == nil)
        #expect(who.id.hasPrefix("grok/") && source == GrokProbe.source && terms.plan == "SuperGrok")
        #expect(windows.map(\.usedPercent) == [41.5] && windows.first?.durationSeconds == 604800)
        #expect(tool.asked == [GrokProbe.isSignedIn, GrokProbe.usage, GrokProbe.isSignedIn])
    }

    @Test func aChangeOfAccountDuringTheCheckKeepsNoFigures() {
        let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedIn()), reply(Self.signedIn("other@example.invalid"))], GrokProbe.usage: [reply(Self.usage)]])
        let r = GrokProbe.readNow(ask(), answer: tool.answer)
        guard case .couldNotCheck = r.signIn, case .failed = r.limits else { Issue.record("\(r)"); return }
    }

    @Test func signedInWithoutDetailsIsUnnamedAndItsFiguresStayWithTheMac() {
        // "Logged in (unable to fetch user details)": no email and no user id.
        let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedIn(nil, user: nil, team: "t-9"))], GrokProbe.usage: [reply(Self.usage)]])
        final class Seen: @unchecked Sendable { var ids: [String] = [] }
        let seen = Seen()
        let r = GrokProbe.readNow(Ask(last: nil, due: { seen.ids.append($0); return true }), answer: tool.answer)
        let asked = seen.ids
        guard case .unnamed = r.signIn, case .read = r.limits else { Issue.record("\(r)"); return }
        #expect(asked == [GrokProbe.slot] && tool.asked == [GrokProbe.isSignedIn, GrokProbe.usage])
    }

    @Test func aUserIdNamesTheAccountWhenThereIsNoEmail() {
        guard case .account(let who) = GrokProbe.who(reply(Self.signedIn(nil, user: 42, team: nil))) else { Issue.record("not named"); return }
        #expect(who.email == nil && who.userID == "42" && who.isKnown)
    }

    @Test func notDueAsksOnlyWhoItIs() {
        let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedIn())]])
        let r = GrokProbe.readNow(ask(due: false), answer: tool.answer)
        guard case .account = r.signIn, case .notAsked = r.limits else { Issue.record("\(r)"); return }
        #expect(tool.asked == [GrokProbe.isSignedIn])
    }

    @Test func aTeamThatMetersItsOwnTurnsHasNoFiguresButWorkGoesOn() {
        let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedIn())], GrokProbe.usage: [reply("Usage limits are managed by your team.\n")]])
        let r = GrokProbe.readNow(ask(), answer: tool.answer)
        guard case .unavailable(_, let terms) = r.limits else { Issue.record("\(r)"); return }
        #expect(terms?.allowed == true)
    }

    @Test func failuresAreNeverZero() {
        for (text, code) in [("Error: Grok's background service can't report usage yet", Int32(1)), (#"{"status":"ok","usedPercent":true,"partialFailure":null}"#, 0), ("429 Too Many Requests", 1)] {
            let tool = Tool([GrokProbe.isSignedIn: [reply(Self.signedIn(nil, user: nil, team: nil))], GrokProbe.usage: [reply(text, code)]])
            let r = GrokProbe.readNow(ask(), answer: tool.answer)
            if case .read = r.limits { Issue.record("figures from \(text)") }
            if text.hasPrefix("429") { guard case .refused = r.limits else { Issue.record("\(r)"); continue } }
        }
    }

    @Test func unclearOrMissingAnswersAreNotASignIn() {
        #expect(GrokProbe.who(reply("Not logged in: token expired", 1)) == .signedOut)
        #expect(GrokProbe.who(reply("Welcome to Grok", 0)) == .unclear)
        #expect(GrokProbe.who(reply(Self.signedIn(), 2)) == .unclear)
        #expect(GrokProbe.who(reply("", nil)) == .noAnswer)
        // An id that could be anything is not kept.
        guard case .unnamed = GrokProbe.who(reply(Self.signedIn(nil, user: String(repeating: "x", count: 300), team: nil))) else { Issue.record("kept a long id"); return }
        let r = GrokProbe.readNow(ask(), answer: Tool([:]).answer)
        guard case .couldNotCheck = r.signIn else { Issue.record("\(r)"); return }
    }

    @Test func childSettingsDropEverythingThatCouldPickAnotherAccount() {
        let e = GrokProbe.environment(from: ["GROK_HOME": "/x", "GROK_CODE_XAI_API_KEY": "k", "XAI_API_KEY": "k", "CURSOR_API_KEY": "k", "OTEL_EXPORTER_OTLP_HEADERS": "h", "HOME": "/Users/me", "LANG": "en_GB.UTF-8"])
        #expect(e["HOME"] == "/Users/me" && e["LANG"] == "en_GB.UTF-8" && e["GROK_DISABLE_AUTOUPDATER"] == "1")
        #expect(!e.keys.contains { $0.hasPrefix("XAI") || $0.hasPrefix("CURSOR") || $0.hasPrefix("OTEL") || ["GROK_HOME", "GROK_CODE_XAI_API_KEY"].contains($0) })
    }

    @Test func notInstalledIsSignedOutAndShownOnlyWithTheApp() async {
        let none = await GrokProbe(tools: [], app: false, proxy: ProxyConfig()).read(ask())
        let app = await GrokProbe(tools: [], app: true, proxy: ProxyConfig()).read(ask())
        guard case .signedOut(_, false) = none.signIn, case .signedOut(_, true) = app.signIn else { Issue.record("\(none) \(app)"); return }
    }
}
