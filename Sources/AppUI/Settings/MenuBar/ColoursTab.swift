import SwiftUI
import HelperCore

struct ColoursTab: View {
    @Environment(SettingsStore.self) private var store
    @State private var seen: [Brand] = []
    @State private var asks = false

    var body: some View {
        SettingsPage {
            if let failure = store.problems[MenuBarTab.key] { ProblemNote(failure) }
            ColourPage(
                choices: ColourChoices(known: store.model.fleet?.accounts ?? [], seen: seen, colours: Colours.store.value, providers: store.model.shown.all),
                pick: { change($0.id, $1) },
                pickAccount: { change("account:" + $0, $1) },
                reset: { asks = true }
            )
            .confirmationDialog(ConnectWords.coloursAsk, isPresented: $asks) { Button(W.t("colours.reset"), role: .destructive) { change(nil, nil) } }
        }
        .task { seen = await store.model.makersSeen() }
    }

    private func change(_ key: String?, _ rgb: UInt32?) {
        Task {
            await store.arrange(store.model.panel.settingColour(key, to: rgb))
        }
    }
}

extension CataloguePanel {
    /// A nil key resets every colour, including choices for accounts on another Mac.
    func settingColour(_ key: String?, to rgb: UInt32?) -> Self {
        var next = self
        var values = colours ?? [:]
        if let key { values[key] = rgb.map(ChartColours.hex) }
        else { values.removeAll() }
        next.colours = values.isEmpty ? nil : values
        return next
    }
}

extension ColourChoices {
    /// Those with an account first, then the makers of the models that were used, then any that already has a colour of its own. Before there is anything to see, the ones an account can be added for.
    init(known: [AccountUsage], seen: [Brand] = [], colours: ChartColours, providers: [Provider] = Provider.allCases) {
        let mine = providers.filter { p in known.contains { $0.provider == p } }.map(Brand.of), chosen = colours.picked.keys.map(\.rawValue).sorted().compactMap { Brand[$0] }
        for b in mine + seen + chosen + (mine.isEmpty && seen.isEmpty ? providers.map(Brand.of) : []) where CatalogueRules.colourProducts.contains(b.id) && !products.contains(b) { products.append(b) }
        for (f, hex) in colours.picked { picked[f.rawValue] = hex }
        let hues = ChartColours.hues(known, own: colours.accounts)
        for account in known {
            guard let hue = hues[account.id] else { continue }
            accounts.append(.init(id: account.id, name: HelperCore.Text.safe(account.displayName, max: 320),
                                  provider: account.provider, step: hue.step, own: hue.own))
        }
        hasOtherOverrides = colours.accounts.count > accounts.filter { $0.own != nil }.count
    }
}

extension AppModel {
    /// Whose models were used in the last 30 days, on every Mac that answers. Empty when it cannot be known now.
    func makersSeen() async -> [Brand] {
        guard let r = try? await ask("usage", ["range": .string(UsageRange.days30.rawValue), "by": .string(UsageGroup.model.rawValue), "compare": false]), let d = r.data,
              let u = try? await Self.offMain({ try Wire.decode(UsageReport.self, from: d) }) else { return [] }
        return Self.makers(u.rows ?? [])
    }
    /// The one whose colour the row has, so what stands in Settings is what is drawn.
    nonisolated static func makers(_ rows: [UsageRow]) -> [Brand] {
        var out: [Brand] = []
        for r in rows { if let b = ProviderInk.product(Brand.maker(ofModel: r.id), r.provider), !out.contains(b) { out.append(b) } }
        return out
    }
}
