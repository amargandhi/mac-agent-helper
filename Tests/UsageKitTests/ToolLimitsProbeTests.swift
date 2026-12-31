import Foundation
import HelperCore
import Testing
@testable import UsageKit

/// `t3 usage limits` in the shape T3 Code really answers (checked on a real one), with made-up accounts.
struct ToolLimitsProbeTests {
    private let always = Ask(last: nil, due: { _ in true })
    private func iso(_ d: Date) -> String { d.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) }
    private func t3(_ checked: Date = Date()) -> Data {
        Data("""
        {"readAt":"\(iso(checked))","cached":true,"accounts":[
        {"id":"made-up-key-1","driver":"githubCopilot","displayName":"GitHub Copilot","email":"Someone@Example.invalid","plan":"Pro+","sourceLabel":null,
         "limits":{"checkedAt":"\(iso(checked))","windows":[{"id":"premium_interactions","kind":"monthly","label":"Premium","usedPercent":39,"remainingPercent":61}]}},
        {"id":"made-up-key-2","driver":"githubCopilot","displayName":"GitHub Copilot","email":null,"plan":"Business",
         "limits":{"checkedAt":"\(iso(checked))","windows":[{"id":"chat","kind":"monthly","usedPercent":5}]}},
        {"id":"made-up-key-3","driver":"opencode","displayName":"OpenCode","plan":"Go",
         "limits":{"checkedAt":"\(iso(checked))","windows":[{"id":"five_hour","kind":"session","usedPercent":12,"windowDurationMins":300}]}},
        {"id":"made-up-key-4","driver":"codex","email":"other@example.invalid","limits":{"checkedAt":"\(iso(checked))","windows":[{"id":"primary","kind":"weekly","usedPercent":21}]}}
        ],"quotaSources":[],"notices":[]}
        """.utf8)
    }
    private func probe(_ p: Provider, _ i: Int, t3 data: Data?, muse: (@Sendable (Date) -> Data?)? = nil) -> ToolLimitsProbe {
        ToolLimitsProbe(provider: p, index: i, t3: T3Limits { data }, muse: muse)
    }

    @Test func anAccountT3NamesIsThatAccount() async throws {
        let r = await probe(.copilot, 1, t3: t3()).read(always)
        guard case .account(let who) = r.signIn else { Issue.record("not named: \(r.signIn)"); return }
        #expect(who.provider == .copilot && who.email == "someone@example.invalid" && who.plan == "Pro+")
        guard case .read(let windows, let source, let terms) = r.limits else { Issue.record("no limits"); return }
        #expect(windows.map(\.id) == ["premium"] && windows.first?.usedPercent == 39 && source == "t3" && terms.plan == "Pro+")
    }

    @Test func withoutAnAddressTheFiguresStayWithThisMac() async throws {
        let second = await probe(.copilot, 2, t3: t3()).read(always)
        guard case .unnamed = second.signIn else { Issue.record("a second Copilot account was named: \(second.signIn)"); return }
        guard case .read(let w, _, _) = second.limits else { Issue.record("no limits"); return }
        #expect(w.first?.usedPercent == 5)
        let open = await probe(.opencode, 1, t3: t3()).read(always)
        guard case .unnamed = open.signIn, case .read(let o, _, _) = open.limits else { Issue.record("\(open)"); return }
        #expect(o.first?.id == "session" && o.first?.durationSeconds == 300 * 60)
    }

    @Test func noAccountThereIsNoLineAndNobodySignedOut() async throws {
        for r in [await probe(.copilot, 3, t3: t3()).read(always), await probe(.opencode, 1, t3: nil).read(always)] {
            guard case .signedOut(_, let show) = r.signIn, case .notAsked = r.limits else { Issue.record("\(r)"); continue }
            #expect(!show)
        }
    }

    /// T3 reads them itself. Old figures are not this moment's.
    @Test func oldFiguresAreNotTakenAsNew() async throws {
        let r = await probe(.copilot, 1, t3: t3(Date().addingTimeInterval(-3 * 3600))).read(always)
        guard case .account = r.signIn, case .failed = r.limits else { Issue.record("\(r)"); return }
    }

    @Test func limitsThatAreNotDueAreNotAsked() async throws {
        let r = await probe(.copilot, 1, t3: t3()).read(Ask(last: nil, due: { _ in false }))
        guard case .account = r.signIn, case .notAsked = r.limits else { Issue.record("\(r)"); return }
    }

    @Test func museAsksItsOwnCommandOnlyWhenT3HasNoMuseAccount() async throws {
        let now = Date(), asOf = Int64(now.timeIntervalSince1970 * 1000) - 1000
        let cli: @Sendable (Date) -> Data? = { _ in Data(#"{"schemaVersion":1,"allowance":{"asOfMs":\#(asOf),"tier":"Muse Code Pro","weekly":{"usedPercent":42}}}"#.utf8) }
        let r = await probe(.muse, 1, t3: t3(), muse: cli).read(always)
        guard case .unnamed = r.signIn, case .read(let w, let source, let terms) = r.limits else { Issue.record("\(r)"); return }
        #expect(w.map(\.id) == ["weekly"] && w.first?.usedPercent == 42 && source == ToolLimitsProbe.museSource && terms.plan == "Muse Code Pro")
        let broken = await probe(.muse, 1, t3: nil, muse: { _ in Data("not json".utf8) }).read(always)
        guard case .failed = broken.limits else { Issue.record("\(broken)"); return }
        // A Muse account in T3 wins, and the command is never run.
        let named = Data(#"{"cached":true,"accounts":[{"driver":"muse","email":"m@example.invalid","limits":{"checkedAt":"\#(iso(now))","windows":[{"kind":"weekly","usedPercent":9}]}}]}"#.utf8)
        let t = await probe(.muse, 1, t3: named, muse: { _ in Issue.record("Muse's command was run"); return nil }).read(always)
        guard case .account(let who) = t.signIn, case .read(let tw, _, _) = t.limits else { Issue.record("\(t)"); return }
        #expect(who.email == "m@example.invalid" && tw.first?.usedPercent == 9)
    }

    @Test func oneAnswerFromT3ServesEveryProbeOfACheck() async throws {
        let calls = Counter(), data = t3()
        let shared = T3Limits { calls.add(); return data }
        for p in ToolLimitsProbe.providers { for i in 1...ToolLimitsProbe.most { _ = await ToolLimitsProbe(provider: p, index: i, t3: shared, muse: nil).read(always) } }
        #expect(calls.value == 1)
    }

    @Test func theFactoryMakesTheseProbesAndNoOldRowsAreLeft() {
        let tools = ProviderProbes.Tools(find: { _ in nil }, google: { GoogleProbe(tools: [], app: false, proxy: $0) }, t3: T3Limits { nil })
        let probes = ProviderProbes.probes(SignInFolders(home: "/made-up", extraClaude: []), Config(macID: "test", macTitle: "Test"), tools: tools)
        for p in ToolLimitsProbe.providers {
            #expect(probes.filter { $0.provider == p }.map(\.slot) == (1...ToolLimitsProbe.most).map { "\(p.rawValue):tool-\($0)" })
        }
        // Read the same way, never as a second, account-less row as well.
        let rows = AllowanceParser.t3(t3(), now: Date())
        #expect(Set(rows.map(\.product)) == ["copilot", "opencode"], "the parser still reads them, for the probes")
        let text = String(decoding: (try? JSONEncoder().encode(rows)) ?? Data(), as: UTF8.self)
        #expect(!text.contains("example.invalid") && !text.contains("made-up-key"))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
