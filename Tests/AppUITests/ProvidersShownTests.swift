import Foundation
import HelperCore
import Testing
@testable import AppUI

/// The five newer providers are drawn as the first three are, and `accounts.shown` hides any of them from every screen and nothing more.
@Suite(.serialized) @MainActor struct ProvidersShownTests {
    static let newer: [Provider] = [.grok, .gemini, .opencode, .copilot, .muse]
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func account(_ id: String, _ p: Provider) -> AccountUsage {
        AccountUsage(id: id, provider: p, displayName: p.title, signedInOn: ["pro"], limits: .init([LimitWindow(id: "week", title: "Week", usedPercent: 30, resetsAt: now + 86400, durationSeconds: 604_800)], state: .live, at: now, source: "test"))
    }
    private func run(_ id: String, _ tool: String) -> AgentRun { AgentRun(id: id, pid: 1, tool: tool, host: "Terminal", project: nil, startedAt: now, cpuPercent: 1, busy: true) }
    private func fleet(_ accounts: [AccountUsage], allowances: [ProviderAllowance] = [], agents: [AgentRun] = []) -> FleetSnapshot {
        var mac = MacSnapshot(id: "pro", title: "Pro", agents: agents); mac.accounts = accounts; mac.allowances = allowances
        return FleetSnapshot(me: "pro", macs: [mac], accounts: accounts, needs: [], events: [])
    }

    // MARK: Names, pictures and colours

    @Test func everyProviderHasABrandAPictureAndItsMakersColour() {
        for p in Provider.allCases {
            #expect(Brand.of(p).id == p.rawValue, "\(p)")                 // Muse Code had none, and Brand.of stopped the app
            #expect(Brand.icon(of: p).title == p.title, "\(p)")           // the picture says the name the rows say
            #expect(Colours.shipped[.init(rawValue: p.rawValue)] != nil || Colours.products[p.rawValue] != nil, "\(p) has only a made-up colour")
        }
        #expect(Brand.icon(of: .grok).id == "grok-build" && Brand.of(.muse).maker == Brand["meta"]?.maker)
        #expect(Brand.maker(ofModel: "muse-spark")?.id == "meta")         // a Meta model is still Meta's, wherever it ran
    }
    @Test func greyMakersAreApart() {
        let grok = Colours.both(Hue.of(.grok)), open = Colours.both(Hue.of(.opencode))
        #expect(grok.light.apart(open.light) > 0.08 && grok.dark.apart(open.dark) > 0.08)
    }

    // MARK: What is drawn

    @Test func nothingHiddenChangesNothing() {
        let f = fleet(Provider.allCases.map { account("\($0.rawValue)/a", $0) })
        #expect(ProvidersShown().fleet(f) == f && ProvidersShown(nil).all == Provider.allCases)
    }
    @Test func aHiddenProviderIsLeftOutOfEveryPartOfTheSnapshot() {
        let f = fleet([account("claude/a", .claude), account("grok/unnamed-pro", .grok), account("copilot/a", .copilot)],
                      allowances: [.init(product: "grok", source: "cli"), .init(product: "amp", source: "t3")], agents: [run("1", "grok"), run("2", "claude"), run("3", "something")])
        let s = ProvidersShown(hidden: [.grok]), d = s.fleet(f)
        #expect(d.accounts.map(\.id) == ["claude/a", "copilot/a"] && d.macs[0].accounts.map(\.id) == ["claude/a", "copilot/a"])
        #expect(d.macs[0].agents.map(\.id) == ["2", "3"])                // a tool that is no provider is kept
        #expect(d.macs[0].allowances?.map(\.product) == ["amp"])
        #expect(s.all == Provider.allCases.filter { $0 != .grok } && !s.shows(id: "grok/unnamed-pro") && s.shows(id: "claude/a") && s.shows(id: "mac"))
    }
    @Test func theSettingIsReadAsTheHelperKeepsIt() {
        var c = Config(macID: "pro", macTitle: "Pro"); c.hiddenProviders = ["gemini", "muse", "not-yet-known"]
        #expect(ProvidersShown(c).hidden == [.gemini, .muse])
        #expect(ProvidersShown(shownValue: .array(["claude", "codex"])).all == [.claude, .codex])
        #expect(ProvidersShown(shownValue: nil).all == Provider.allCases && ProvidersShown(shownValue: "all").all == Provider.allCases)
    }

    // MARK: Tokens and cost

    @Test func aQuestionAboutTokensLeavesTheHiddenOut() {
        let q = UsageQuery(.days7, compare: false), s = ProvidersShown(hidden: [.codex, .muse])
        #expect(ProvidersShown().usage(q) == q)
        #expect(s.usage(q).providers == Provider.allCases.filter { $0 != .codex && $0 != .muse } && s.usage(q).provider == nil)
        var two = q; two.providers = [.claude, .codex]
        #expect(s.usage(two).provider == .claude && s.usage(two).providers == nil)     // one left is asked for as one, as the helper writes it
        var one = q; one.provider = .codex
        #expect(s.usage(one) == one)                                                   // asked for by name
        #expect(ProvidersShown(hidden: Set(Provider.allCases)).usage(q) == q)          // the helper takes no empty list
    }
    @Test func theDashboardOffersOnlyTheProvidersShown() {
        let d = DashPreview.usage.store(at: now)
        d.model.previewHides([.grok, .gemini])
        #expect(d.allProviders == Provider.allCases.filter { $0 != .grok && $0 != .gemini })
        #expect(d.visibleProviders == Set(d.allProviders) && d.query.providers == nil && d.query.provider == nil)
        d.showProviders([.claude, .codex, .grok])
        #expect(d.visibleProviders == [.claude, .codex] && d.query.providers == [.claude, .codex])
    }

    // MARK: Screens

    @Test func thePanelDrawsEveryProviderAsItDrawsTheFirstThree() throws {
        let rows = PanelPreview.everyProvider.store.picture.accounts.all
        #expect(Set(rows.map(\.provider)) == Set(Provider.allCases))
        for p in Self.newer { let r = try #require(rows.first { $0.provider == p }); #expect(r.name == p.title) }
        #expect(rows.first { $0.provider == .grok }?.meters.isEmpty == false && rows.first { $0.provider == .muse }?.meters.count == 2)
        #expect(PanelPreview.everyProvider.store.picture.allowances.isEmpty)           // Grok Build's own reading is in its account, not drawn twice
    }
    @Test func thePanelLeavesHiddenProvidersOut() {
        let p = PanelPreview.providersHidden.store.picture
        #expect(!p.accounts.all.contains { [.codex, .grok, .copilot].contains($0.provider) })
        #expect(Set(p.accounts.all.map(\.provider)) == [.claude, .antigravity, .gemini, .opencode, .muse])
    }
    @Test func limitsShowEveryProviderAndHideTheHidden() {
        let every = Set(DashPreview.everyProvider.store(at: now).accounts.rows.map(\.account.provider))
        #expect(every.isSuperset(of: Set(Self.newer)))
        let hidden = Set(DashPreview.providersHidden.store(at: now).accounts.rows.map(\.account.provider))
        #expect(hidden.isDisjoint(with: [.codex, .grok, .copilot]) && hidden.isSuperset(of: [.gemini, .opencode, .muse]))
    }
    @Test func showingAgainNeedsNoNewReading() {
        let m = PanelPreview.everyProvider.store.model
        m.previewHides([.opencode]); #expect(m.fleet?.accounts.contains { $0.provider == .opencode } == false)
        m.show(.init()); #expect(m.fleet?.accounts.contains { $0.provider == .opencode } == true)
    }

    // MARK: Other providers

    @Test func anAllowanceGoesOnceItsProviderHasAnAccount() {
        let readings: [ProviderAllowance] = [.init(product: "grok", source: "cli"), .init(product: "muse", source: "cli"), .init(product: "amp", source: "t3")]
        let alone = AllowanceRow.rows(fleet([account("claude/a", .claude)], allowances: readings), down: false, now: now).map(\.reading.product)
        #expect(alone == ["grok", "muse", "amp"])                                       // no account yet: still shown, as before
        let drawn = AllowanceRow.rows(fleet([account("grok/unnamed-pro", .grok)], allowances: readings), down: false, now: now).map(\.reading.product)
        #expect(drawn == ["muse", "amp"])
        let muse = AllowanceRow.rows(fleet([], allowances: readings), down: false, now: now).first { $0.reading.product == "muse" }
        #expect(muse?.icon.title == "Muse Code" && muse?.brand.id == "muse")
    }

    // MARK: Menu bar

    @Test func aHiddenProvidersLimitTakesNoRoomInTheMenuBar() {
        let m = PanelPreview.everyProvider.store.model
        let strip = MenuStrip([StripItem(.used, of: "claude/a"), StripItem(.used, of: "grok/unnamed-pro"), StripItem(.cpu)])
        #expect(StripFacts(m, strip: strip).picture.cells.count == 3)
        m.previewHides([.grok])
        #expect(StripFacts(m, strip: strip).picture.cells.map(\.item.of) == ["claude/a", StripItem(.cpu).of])
    }

    // MARK: Settings

    @Test func theSwitchesNeverLeaveNoneAndSayWhatIsShown() {
        let all = Provider.allCases.map { JSONValue.string($0.rawValue) }
        #expect(ShownProviders.next("grok", on: false, nil, all: all) == .array(all.filter { $0 != "grok" }))
        #expect(ShownProviders.next("claude", on: false, .array(["claude"]), all: all) == .array(["claude"]))
        #expect(ShownProviders.next("muse", on: true, .array(["claude"]), all: all) == .array(["claude", "muse"]))
    }
    @Test func aChangeInSettingsIsDrawnAtOnce() async {
        let m = PanelPreview.everyProvider.store.model, s = SettingsStore(model: m, preview: .hiding)
        #expect(s.field(ShownProviders.id)?.value == .array(["claude", "antigravity", "gemini", "opencode", "muse"]))
        _ = await s.choose([ShownProviders.id: .array(["claude", "muse"])])
        #expect(m.shown.all == [.claude, .muse] && Set(m.fleet?.accounts.map(\.provider) ?? []) == [.claude, .muse])
    }
}
