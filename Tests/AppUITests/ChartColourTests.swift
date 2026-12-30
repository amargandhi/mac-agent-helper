import AppKit
import HelperCore
import Observation
import Synchronization
import Testing
@testable import AppUI

struct ChartColourTests {
    @Test func hexRoundTrip() {
        let samples: [(UInt32, String)] = [(0, "#000000"), (0x00A0F1, "#00A0F1"), (0xFFFFFF, "#FFFFFF")]
        for (value, text) in samples {
            #expect(ChartColours.hex(value) == text)
            #expect(ChartColours.rgb(text) == value)
            #expect(Lab(value).ns.hex == value)
        }
    }

    @Test func invalidValuesDoNotDiscardOtherChoices() {
        for value in ["", "112233", "#123", "#00000000", "#GG0000", "#+12345", "#12345 "] {
            #expect(ChartColours.rgb(value) == nil)
        }
        let colours = ChartColours(["claude": "#BAD", "codex": "#102030", "account:a": "#ABCDEX",
                                    "account:": "#333333", "google": "#FFFFFF"])
        #expect(colours.picked == [.codex: 0x102030])
        #expect(colours.accounts.isEmpty)
    }

    @MainActor @Test func onlyChangedChoicesInvalidateViews() {
        let store = ChartColourStore()
        let notified = Mutex(false)
        withObservationTracking {
            _ = store.value.picked
        } onChange: {
            notified.withLock { $0 = true }
        }
        store.replace(ChartColours(nil))
        let unchanged = notified.withLock { $0 }
        #expect(!unchanged)
        store.replace(ChartColours(["account:a": "#336699"]))
        let changed = notified.withLock { $0 }
        #expect(changed)
    }

    @MainActor @Test func catalogueUpdatesBothMapsAndResetPreservesLayout() throws {
        let previous = Colours.store.value
        defer { Colours.store.replace(previous) }
        let model = AppModel(previewFleet: .init(me: "test", macs: [], accounts: [], needs: [], events: []), series: [:])
        let layout = CataloguePanel(size: .compact, group: .account)
        let chosen = layout.settingColour("claude", to: 0x102030)
            .settingColour("codex", to: 0x405060)
            .settingColour("antigravity", to: 0x007080)
            .settingColour("account:claude/a", to: 0x123456)
        model.panel = try layout.changed(by: chosen.changes(from: layout))
        #expect(Colours.picked == [.claude: 0x102030, .codex: 0x405060, .google: 0x007080])
        #expect(Colours.accounts == ["claude/a": 0x123456])
        #expect(Colours.both(.google).light == Lab(0x007080).readable(dark: false))

        let cleared = chosen.settingColour("account:claude/a", to: nil)
        model.panel = try chosen.changed(by: cleared.changes(from: chosen))
        #expect(Colours.accounts.isEmpty)
        #expect(Colours.picked[.claude] == 0x102030)
        model.panel = chosen
        let reset = chosen.settingColour(nil, to: nil)
        model.panel = try chosen.changed(by: reset.changes(from: chosen))
        #expect(model.panel == layout)
        #expect(Colours.picked.isEmpty)
        #expect(Colours.accounts.isEmpty)
    }

    @Test func fourAccountsOfAnyProductAreApartAndReadable() {
        let products = ["claude", "codex", "antigravity", "grok", "gemini", "openai", "copilot", "deepseek", "kimi", "something-new"]
        for id in products { for dark in [false, true] {
            let all = (0..<4).map { n in let c = Colours.both(.of(brand: id, n)); return dark ? c.dark : c.light }
            for (i, a) in all.enumerated() {
                #expect(a.contrast(Lab(dark ? 0x202124 : 0xF7F7F8)) >= 3, "\(id) \(i) dark \(dark)")
                for b in all[(i + 1)...] { #expect(a.apart(b) >= 0.05, "\(id) \(i) dark \(dark)") }
            }
        } }
    }

    /// An account's shade is never the red of a fault, and never next to black where its maker's colour is not.
    @Test func noShadeIsAFaultOrBlack() {
        for id in ["claude", "codex", "antigravity", "gemini", "copilot", "mistral"] { for n in 1..<4 { for c in [Colours.both(.of(brand: id, n)).light, Colours.both(.of(brand: id, n)).dark] {
            let turn = (atan2(c.b, c.a) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360); #expect(turn >= 31.5 && turn <= 345.5 && c.l > 0.27, "\(id) \(n) \(turn) \(c.l)")
        } } }
    }

    @Test func productsWithoutAccountsHaveTheirOwnColourAndCanBePicked() {
        #expect(Set(["claude", "codex", "antigravity", "grok", "gemini"].map { Colours.both(.of(brand: $0)).light.ns.hex }).count == 5)
        #expect(Hue.of(brand: "antigravity") == Hue.of(.antigravity) && Hue.of(brand: nil) == .plain)
        #expect(ChartColours(["grok": "#102030"]).picked == [.grok: 0x102030])
    }

    @Test func everyProductSeenCanHaveItsColourChosen() {
        func row(_ model: String, _ p: Provider) -> UsageRow { .init(id: model, title: model, provider: p, figures: .init(), share: 0.1) }
        let seen = AppModel.makers([row("claude-opus-5-6", .claude), row("gpt-6-codex", .codex), row("grok-code-2", .codex), row("gemini-3-pro", .claude), row("qwen3-coder", .claude), row("a-model-nobody-knows", .claude)])
        #expect(seen.map(\.id) == ["claude", "codex", "grok", "gemini", "qwen"])
        let mine = [AccountUsage(id: "A", provider: .codex, displayName: "A", limits: .unknown("test", source: "test"))]
        let c = ColourChoices(known: mine, seen: seen, colours: ChartColours(["kimi": "#112233"]))
        #expect(c.products.map(\.id) == ["codex", "claude", "grok", "gemini", "qwen", "kimi"] && c.picked == ["kimi": 0x112233])
        #expect(ColourChoices(known: [], colours: ChartColours(nil)).products.map(\.id) == Provider.allCases.map(\.rawValue))
        #expect(Brand.providers.allSatisfy { CatalogueRules.colourProducts.contains($0.id) })
    }

    @Test func choicesUseChartStepsAndKeepOverridesForAbsentAccounts() {
        func account(_ name: String, _ provider: Provider) -> AccountUsage {
            .init(id: name, provider: provider, displayName: name, limits: .unknown("test", source: "test"))
        }
        let known = [account("Z", .claude), account("B", .codex), account("A", .claude)]
        let choices = ColourChoices(known: known, colours: ChartColours(["account:Z": "#112233", "account:C": "#223344"]))
        #expect(Set(choices.accounts.filter { $0.id != "B" }.map(\.step)) == [0, 1] && choices.accounts.first { $0.id == "B" }?.step == 0)
        #expect(choices.accounts.first?.own == 0x112233)
        #expect(choices.hasOtherOverrides)
    }
}
