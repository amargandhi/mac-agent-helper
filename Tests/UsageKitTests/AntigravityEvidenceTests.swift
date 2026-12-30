import Foundation
import HelperCore
import Testing
@testable import UsageKit

@Suite struct AntigravityEvidenceTests {
    private let ana = "Signed in as ana@example.com (Google OAuth)."
    private let usage = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.75}]}]}}}"#

    /// Replay the output and exit separately. nil means stdout closed but the child never finished.
    private func replay(_ replies: [(String, Int32?)], due: Bool = true) -> ProbeResult {
        var n = 0
        let result = GoogleProbe.readNow(Ask(last: nil, due: { _ in due })) { args, budget in
            #expect(args == (n == 1 ? ["usage", "--json"] : ["login", "--status"]))
            #expect(budget > 0 && budget <= (n == 1 ? 20 : 10))
            guard n < replies.count else { Issue.record("Unexpected extra command"); return (Data(), nil) }
            let (text, code) = replies[n]; n += 1
            return (Data(text.utf8), code)
        }
        #expect(n == replies.count)
        return result
    }

    @Test func onlySuccessfulTerminationCounts() {
        for code: Int32? in [1, 17, -1, nil] {
            let result = replay([(ana, 0), (usage, code)])
            guard case .account = result.signIn, case .failed(let why) = result.limits else {
                Issue.record("Accepted usage without a successful exit"); continue
            }
            #expect(why == (code == nil ? GoogleProbe.noAnswer : GoogleProbe.askTool))
        }
    }

    @Test func aNamedReplyNeedsNoFurtherCommand() {
        let named = #"{"account":{"email":"ANA@example.com"},"remaining_fraction":1}"#
        let good = replay([(ana, 0), (named, 0)])
        guard case .account(let who) = good.signIn, case .read(let w, _, _) = good.limits else {
            Issue.record("A confirmed reply should be usable"); return
        }
        #expect(who.email == "ana@example.com" && w.first?.usedPercent == 0)
        let other = replay([(ana, 0), (#"{"email":"bea@example.com","remaining_fraction":1}"#, 0)])
        guard case .couldNotCheck = other.signIn, case .failed = other.limits else { Issue.record("Conflicting accounts"); return }
    }

    @Test func unnamedUsageNeedsTheSameAccountOnBothSides() {
        let good = replay([(ana, 0), (usage, 0), (ana, 0)])
        guard case .account = good.signIn, case .read(let w, _, _) = good.limits else { Issue.record("Matching checks"); return }
        #expect(w.first?.usedPercent == 25)
        let checks: [(String, Int32?)] = [
            ("Signed in as bea@example.com (Google OAuth).", 0), ("Not signed in.", 1),
            ("Signed in with a key.", 0), (ana, 2), (ana, nil), (ana + "\n" + ana, 0)
        ]
        for after in checks {
            let result = replay([(ana, 0), (usage, 0), after])
            guard case .couldNotCheck = result.signIn, case .failed = result.limits else {
                Issue.record("Unverified figures were accepted"); continue
            }
        }
    }

    @Test func invalidUsageCannotSupplyAFigureOrTriggerAnotherCommand() {
        for text in [
            "{", #"{"error":"failed","remaining_fraction":1}"#, #"{"status":"ERROR","remaining_fraction":1}"#,
            #"{"success":false,"remaining_fraction":1}"#,
            #"{"command":{"name":"other","data":{"remaining_fraction":1}}}"#,
            #"{"command":{"name":"usage","data":{"error":"failed","remaining_fraction":1}}}"#,
            #"{"email":"ana@example.com","account":{"email":"bea@example.com"},"remaining_fraction":1}"#,
            #"{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":false}]}]}"#,
            #"{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0},{"window":"5h","remaining_fraction":1}]}]}"#,
            #"{"groups":[{"name":"Gemini","buckets":[{"window":"unknown","remaining_fraction":1}]}]}"#
        ] {
            let result = replay([(ana, 0), (text, 0)])
            guard case .failed = result.limits else { Issue.record("Invalid usage was accepted"); continue }
        }
    }

    @Test func noExtraCommandsForSignOutOldVersionsOrWhenNotDue() {
        guard case .notAsked = replay([(ana, 0)], due: false).limits,
              case .signedOut = replay([("Not signed in.", 1)]).signIn,
              case .couldNotCheck = replay([(ana, -1)]).signIn,
              case .couldNotCheck = replay([(ana, 1)]).signIn,
              case .couldNotCheck = replay([(ana, 2)]).signIn,
              case .couldNotCheck = replay([(ana + "\nSigned in as bea@example.com.", 0)]).signIn,
              case .unavailable = replay([("", 2), (#"{"remaining_fraction":0}"#, 0)]).limits else {
            Issue.record("Unexpected login or legacy result"); return
        }
        let old = replay([("", 2), (usage, 0)])
        guard case .unnamed = old.signIn, case .read(let w, _, _) = old.limits else { Issue.record("Lost old usage"); return }
        #expect(w.first?.usedPercent == 25)
    }

    @Test(arguments: ["fail", "switch"])
    func failedCommandAndAccountChangeKeepTheDatedReading(_ mode: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appending(path: "agy")
        let script = """
        #!/bin/sh
        cd "${0%/*}" || exit 9
        if [ "$*" = "login --status" ]; then
            if [ -f switched ]; then echo 'Signed in as bea@example.com.'; else echo '\(ana)'; fi
            exit 0
        fi
        [ "$*" = "usage --json" ] || exit 9
        if [ -f fail ]; then echo '{"remaining_fraction":1}'; exit 7; fi
        if [ -f switch ]; then : > switched; echo '{"remaining_fraction":1}'; exit 0; fi
        echo '\(usage)'
        """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let (_, context) = try EngineTests().engine([], dir)
        let clock = Clock(), probe = GoogleProbe(tool: tool.path, app: false, proxy: ProxyConfig())
        let engine = UsageEngine(context, probes: { _ in [probe] }, clock: { clock.now })
        let first = try #require(await engine.accounts(fresh: true).first)
        #expect(first.limits.state == .live && first.limits.value?.first?.usedPercent == 25)
        try Data().write(to: dir.appending(path: mode))
        clock.pass(61)
        let rows = await engine.accounts(fresh: true)
        let prior = try #require(rows.first)
        #expect(rows.count == 1 && prior.id == first.id)
        #expect(prior.limits.state == .lastKnown && prior.limits.at == first.limits.at)
        #expect(prior.limits.value == first.limits.value && prior.forecasts.isEmpty)
        if mode == "switch" { #expect(FileManager.default.fileExists(atPath: dir.appending(path: "switched").path)) }
    }
}
