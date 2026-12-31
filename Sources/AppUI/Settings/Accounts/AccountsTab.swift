import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct AccountsTab: View {
    @Environment(SettingsStore.self) private var store
    private var folders: [String] { store.config?.extraClaudeConfigDirs ?? [] }
    private let key = SettingsStore.key("accounts.folders")
    var body: some View {
        SettingsPage {
            SettingsCard { AccountLines() }
            SettingsCard { UsualMeasure() }
            WaitingPrices()
            StatusCard()
            ShownProviders()
            Deeper {
            SettingsCard(SettingsWords.usage) {
                FieldLine("accounts.check_every_min", symbol: "gauge.with.dots.needle.33percent", title: SettingsWords.readLimits)
                PriceLines()
            }
            SettingsCard(SettingsWords.folders, note: SettingsWords.foldersDetail) {
                ForEach(folders, id: \.self) { f in SettingsLine(ShortPath.of(f), icon: { LineSymbol("folder") }) { RemoveButton(name: ShortPath.of(f)) { Task { await save(folders.filter { $0 != f }) } } } }
                SettingsLine(folders.isEmpty ? SettingsWords.noFolders : "", keys: [key]) { ActButton(SettingsWords.addFolder, key: key) { await add() } }
            }
            }
        }
        .task(id: store.isWatched) { if store.isWatched { await store.loadPrices() } }
    }
    private func add() async {
        guard let u = await FilePicker.hiddenFolder(message: SettingsWords.chooseClaudeFolder, prompt: SettingsWords.useFolder, startingAt: NSHomeDirectory()) else { return }
        let p = u.standardizedFileURL.path(percentEncoded: false), clean = p.hasSuffix("/") ? String(p.dropLast()) : p
        if !folders.contains(clean) { await save(folders + [clean]) }
    }
    private func save(_ list: [String]) async { await store.choose(["accounts.folders": .array(list.map { .string($0) })]) }
}

/// What the total on the Tokens page begins with. Kept on this Mac, as the choice belongs to its window.
private struct UsualMeasure: View {
    @Environment(SettingsStore.self) private var store
    @AppStorage(DashStore.usualKey) private var kept = UsagePicture.Measure.tokens.rawValue
    @State private var shown = UsagePicture.Measure.tokens      // for pictures, which keep nothing
    var body: some View {
        let isPreview = store.model.isPreview, title = say("Settings.tokensTotal")
        SettingsLine(title, say("Settings.tokensTotal.note"), icon: { LineSymbol("number") }) {
            Picker(title, selection: Binding { isPreview ? shown : UsagePicture.Measure(rawValue: kept) ?? .tokens } set: { if isPreview { shown = $0 } else { kept = $0.rawValue } }) {
                ForEach(UsagePicture.Measure.headlines, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().fixedSize()
        }
    }
}
/// What the automatic price check did last, and the prices that wait for the owner.
struct Prices: Sendable, Equatable {
    struct Waiting: Identifiable, Sendable, Equatable { var id: String, provider: Provider, name: String, now: String?, new: String, source: String, from: String? = nil
        /// The day has come, and the new price is what is paid now.
        var hasBegun = false
    }
    var checkedAt: Date?, changed = 0, waiting: [Waiting] = []
    init(checkedAt: Date? = nil, changed: Int = 0, waiting: [Waiting] = []) { self.checkedAt = checkedAt; self.changed = changed; self.waiting = waiting }
    init(_ data: JSONValue, now: Date = Date()) throws {
        if let a = data["auto"], a != .null { let auto = try Wire.decode(CatalogueAuto.self, from: a); checkedAt = auto.at; changed = auto.changed }
        let models = try data["models"].map { try Wire.decode([CatalogueModel].self, from: $0) } ?? []
        waiting = models.flatMap { m in (m.proposed ?? []).map { p in Waiting(id: m.proposalID(p), provider: m.provider, name: HelperCore.Text.safe(m.name, max: 40), now: m.price(at: now).map(PriceSaid.words), new: PriceSaid.words(p), source: HelperCore.Text.safe(p.source, max: 80), from: PriceSaid.day(p), hasBegun: PriceSaid.hasBegun(p, now)) } }
    }
}
private struct PriceLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let p = store.prices
        FieldLine("prices.auto", detail: SettingsWords.join(SettingsWords.autoPricesDetail, store.field("prices.auto")?.value?.bool == false ? nil : p.map { $0.checkedAt.map { SettingsWords.pricesChecked(When.at($0), p?.changed ?? 0) } ?? SettingsWords.pricesNever }))
        if let f = store.problems["prices"] { ProblemNote(f).padding(.horizontal, SettingsLook.pad).padding(.bottom, 6) }
    }
}
/// A price that waits for a yes. Only then is it on the page.
private struct WaitingPrices: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let all = store.prices?.waiting, !all.isEmpty { SettingsCard(SettingsWords.usage) { ForEach(all) { line($0) } } }
    }
    @State private var asked: Prices.Waiting?
    /// The line says that a price waits and from when. Both prices in full stand in the question, where the choice is made.
    private func line(_ w: Prices.Waiting) -> some View {
        let key = "price/" + w.id
        return SettingsLine(w.name, w.from.map { say(w.hasBegun ? "Price.since" : "Price.waits", $0) }, keys: [key], icon: { ProviderIcon(provider: w.provider, size: PanelLook.icon) }) {
            Button(SettingsWords.usePrice + "…") { asked = w }.fixedSize().disabled(store.running.contains(key)).accessibilityLabel("\(SettingsWords.usePrice), \(w.name)")
        }
        .help(w.source)
        .confirmationDialog(say("Price.ask", w.name), isPresented: Binding { asked?.id == w.id } set: { if !$0 { asked = nil } }) {
            Button(SettingsWords.usePrice) { Task { await store.run(key, "catalogue-accept", ["id": .string(w.id)]); await store.loadPrices() } }
        } message: { Text([w.now.map(SettingsWords.priceNow), SettingsWords.priceNew(w.new), w.source].compactMap(\.self).joined(separator: "\n")) }
    }
}
