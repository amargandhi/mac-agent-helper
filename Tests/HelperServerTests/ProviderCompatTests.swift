import Foundation
import Testing
@testable import HelperServer
import HelperCore

private func account(_ id: String, _ p: Provider, on mac: String = "pro") -> AccountUsage {
    AccountUsage(id: id, provider: p, displayName: "Made up \(p.rawValue)", signedInOn: [mac], limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: 30, resetsAt: Date().addingTimeInterval(3600), durationSeconds: 18000)], state: .live, at: Date(), source: "made up"))
}
private func text(_ v: JSONValue?) -> String { v.map { String(decoding: (try? Wire.encoder().encode($0)) ?? Data(), as: UTF8.self) } ?? "" }

/// A Mac on 1.0.1 or older reads only Claude, Codex and Antigravity. Whatever this Mac answers it leaves the rest out (OlderMacs.swift).
@Suite struct OlderMacTests {
    private func rig(mini version: String?) async throws -> Rig {
        let r = try await Rig(peer: Rig.far)
        r.w.accounts = [account("claude/a", .claude), account("grok/b", .grok), account("gemini/c", .gemini)]
        if let version { r.w.peers = [MacSnapshot(id: "mini", title: "Mini", appVersion: version)] }
        await r.fill(); return r
    }
    private func snapshot(_ r: Rig, via mac: String?, as p: PeerInfo = Rig.far) async -> String { text(await r.ask("snapshot", ["scope": "fleet"], as: p, via: mac).data) }

    @Test func aMacOn101IsNotSentANewerProvider() async throws {
        let r = try await rig(mini: "1.0.1"); defer { r.done() }
        let s = await snapshot(r, via: "mini")
        #expect(s.contains("claude/a"))
        #expect(!s.contains("grok/b") && !s.contains("gemini/c"))
    }
    @Test func aMacOn100IsTreatedTheSame() async throws {
        let r = try await rig(mini: "1.0.0"); defer { r.done() }
        let s = await snapshot(r, via: "mini")
        #expect(s.contains("claude/a") && !s.contains("grok/b"))
    }
    @Test func aNewerMacIsSentEverything() async throws {
        let r = try await rig(mini: "1.0.2"); defer { r.done() }
        let s = await snapshot(r, via: "mini")
        #expect(s.contains("claude/a") && s.contains("grok/b") && s.contains("gemini/c"))
    }
    @Test func aMacNotHeardFromIsTakenAsOld() async throws {
        let r = try await rig(mini: nil); defer { r.done() }
        let s = await snapshot(r, via: "mini")
        #expect(s.contains("claude/a") && !s.contains("grok/b"))
    }
    /// Only answers to another Mac are filtered. The app and agents here see every provider.
    @Test func answersOnThisMacAreWhole() async throws {
        let r = try await rig(mini: "1.0.1"); defer { r.done() }
        let s = await snapshot(r, via: nil, as: Rig.app)
        #expect(s.contains("grok/b") && s.contains("gemini/c"))
    }
    @Test func rowsAndListsAreTakenOutAndTheRestStays() throws {
        let drop = OlderMacs.unknown(to: "1.0.1")
        #expect(drop == Set(["grok", "gemini", "opencode", "copilot", "muse"]))
        #expect(OlderMacs.unknown(to: "1.0.2").isEmpty && OlderMacs.unknown(to: "2").isEmpty && OlderMacs.unknown(to: nil) == drop)
        let v: JSONValue = .object([
            "rows": .array([.object(["provider": "claude", "n": 1]), .object(["provider": "grok", "n": 2]), .object(["provider": "Surfshark", "n": 3])]),
            "query": .object(["providers": .array(["claude", "muse"])]),
            "one": .object(["provider": "opencode"]),
            "deep": .array([.object(["inner": .array([.object(["provider": "copilot"]), .object(["provider": "codex"])])])]),
            "tool": "gemini"
        ])
        let out = try #require(OlderMacs.without(drop, in: v))
        #expect(out == .object([
            "rows": .array([.object(["provider": "claude", "n": 1]), .object(["provider": "Surfshark", "n": 3])]),
            "query": .object(["providers": .array(["claude"])]),
            "deep": .array([.object(["inner": .array([.object(["provider": "codex"])])])]),
            "tool": "gemini"
        ]))
        #expect(OlderMacs.without(drop, in: .object(["rows": .array([.object(["provider": "claude"])])])) == nil)
        #expect(OlderMacs.without([], in: v) == nil)
        // The answer itself is never taken away, even when it is one row.
        #expect(OlderMacs.without(drop, in: .object(["provider": "grok"])) == nil)
    }
}

/// Records the question and answers nothing, so only what was asked is looked at.
private final class AskedCounter: HistoryService, UsageCounting, @unchecked Sendable {
    private let lock = NSLock(); private var _asked: UsageQuery?
    var asked: UsageQuery? { lock.withLock { _asked } }
    func countUsage(deadline: TimeInterval) async -> Bool { false }
    func usage(_ q: UsageQuery, prices: PriceBook?, macs others: [String: String], now: Date) async throws -> UsageReport { lock.withLock { _asked = q }; throw Failure(.failed, "made up") }
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "made up") }
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}
    func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}

/// accounts.shown: a hidden provider is left out of what a person or an agent here is shown, and only that. A provider asked for by name is shown.
@Suite struct HiddenProviderTests {
    private func rig(history: HistoryService? = nil, hidden: [String]? = ["grok"]) async throws -> Rig {
        let r = try await Rig(history: history)
        try await r.ctx.config.update { $0.hiddenProviders = hidden }
        r.w.accounts = [account("claude/a", .claude), account("grok/b", .grok)]
        await r.fill(); return r
    }
    private func all(_ a: Answer) -> String { a.text + "\n" + text(a.data) + "\n" + text(Wire.value(a.facts)) }

    @Test func showLimitsLeavesAHiddenProviderOut() async throws {
        let r = try await rig(); defer { r.done() }
        let a = all(await r.ask("show", ["topic": "usage"]))
        #expect(a.contains("claude/a"))
        #expect(!a.contains("grok/b") && !a.contains("Made up grok"))
        #expect(a.contains(ShownWords.hidden([.grok])))
    }
    @Test func showAndShowFleetLeaveItOut() async throws {
        let r = try await rig(); defer { r.done() }
        for (verb, args) in [("now", [:]), ("show", ["topic": "now"]), ("show", ["topic": "fleet"])] as [(String, Args)] {
            let a = all(await r.ask(verb, args))
            #expect(a.contains("claude/a") || a.contains("Claude"), "\(verb) \(args)")
            #expect(!a.contains("grok/b") && !a.contains("Made up grok"), "\(verb) \(args)")
            #expect(a.contains(ShownWords.hidden([.grok])), "\(verb) \(args)")
        }
    }
    @Test func askedForByNameItIsShown() async throws {
        let r = try await rig(); defer { r.done() }
        let a = all(await r.ask("show", ["topic": "usage", "provider": "grok"]))
        #expect(a.contains("grok/b") && !a.contains("claude/a") && !a.contains(ShownWords.hidden([.grok])))
        let named = all(await r.ask("show", ["topic": "usage", "id": "grok/b"]))
        #expect(named.contains("grok/b"))
        #expect(await r.ask("show", ["topic": "usage", "provider": "zeta"]).error?.code == .usage)
    }
    @Test func nothingHiddenShowsEveryProvider() async throws {
        let r = try await rig(hidden: nil); defer { r.done() }
        let a = all(await r.ask("show", ["topic": "usage"]))
        #expect(a.contains("claude/a") && a.contains("grok/b") && !a.contains("Hidden"))
    }
    /// Hiding is only for what is shown here. The readings go on, the app hides by itself, and another Mac hides by its own setting.
    @Test func readingsTheAppAndOtherMacsAreNotTouched() async throws {
        let r = try await rig(); defer { r.done() }
        #expect(await r.hub.mergedAccounts().contains { $0.id == "grok/b" })
        #expect(all(await r.ask("show", ["topic": "usage"], as: Rig.app)).contains("grok/b"))
        #expect(text(await r.ask("snapshot", ["scope": "fleet"], as: Rig.app).data).contains("grok/b"))
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", appVersion: "1.0.2")]; await r.hub.refreshPeers()
        #expect(text(await r.ask("snapshot", ["scope": "fleet"], as: Rig.far, via: "mini").data).contains("grok/b"))
    }
    @Test func usageAsksOnlyForTheProvidersShown() async throws {
        let h = AskedCounter(), r = try await rig(history: h); defer { r.done() }
        _ = await r.ask("usage")
        #expect(h.asked?.selectedProviders == Provider.allCases.filter { $0 != .grok })
        _ = await r.ask("usage", ["provider": "grok"])
        #expect(h.asked?.selectedProviders == [.grok])
        _ = await r.ask("usage", ["providers": .array(["claude", "grok"])])
        #expect(h.asked?.selectedProviders == [.claude, .grok])
        _ = await r.ask("usage", as: Rig.app)
        #expect(h.asked?.selectedProviders == nil)
    }
    @Test func theFactsFileForAgentsLeavesItOut() async throws {
        let r = try await rig(); defer { r.done() }
        let f = await r.hub.fleet()
        #expect(f.accounts.contains { $0.provider == .grok })
        var m = f.macs[0]; m.allowances = [ProviderAllowance(product: "grok", source: "cli"), ProviderAllowance(product: "muse", source: "cli")]; var g = f; g.macs[0] = m
        let shown = Router.shownToAgents(["grok"])(g)
        #expect(!shown.accounts.contains { $0.provider == .grok } && shown.accounts.contains { $0.provider == .claude })
        // The facts file has no allowances at all. Other answers leave out those of a hidden provider.
        #expect(Shown(hidden: ["grok"]).fleet(g).macs[0].allowances?.map(\.product) == ["muse"])
        #expect(Shown(only: .grok).fleet(g).macs[0].allowances?.map(\.product) == ["grok"])
        #expect(!shown.macs.flatMap(\.accounts).contains { $0.provider == .grok })
        #expect(Router.shownToAgents(nil)(g).accounts.contains { $0.provider == .grok })
    }
}
