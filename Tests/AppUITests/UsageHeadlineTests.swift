import AppKit
import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The bold total of the Tokens page: one choice of the unit for it, the graph, the providers and the shares.
@Suite @MainActor struct UsageHeadlineTests {
    private let start = Catalogue.seeded.start

    private func picture(_ r: UsageReport) -> UsagePicture {
        UsagePicture(r, rows: r.rows, left: r.rowsLeftOut, group: r.query.by ?? .project, isOld: false, problem: nil, isDown: false, me: nil, now: r.to)
    }
    /// One day with a part and a row for each provider.
    private func day(_ parts: [(Provider, UsageFigures)]) -> UsagePicture {
        var total = UsageFigures(); for p in parts { total += p.1 }
        let end = start.addingTimeInterval(86400)
        let bar = UsageBar(from: start, to: end, figures: total, parts: parts.map { .init(provider: $0.0, figures: $0.1) }, counted: true)
        let rows = parts.map { UsageRow(id: $0.0.rawValue, title: $0.0.title, provider: $0.0, figures: $0.1, share: Double($0.1.tokens.total) / Double(max(1, total.tokens.total))) }
        return picture(.init(query: .init(.days7, by: .provider), from: start, to: end, zone: "UTC", hourly: false, total: total, bars: [bar], rows: rows))
    }
    private func used(_ tokens: Int, usd: Double) -> UsageFigures { .init(tokens: .init(output: tokens), cost: .init(usd: usd, priced: tokens)) }
    private func unpriced(_ tokens: Int) -> UsageFigures { .init(tokens: .init(output: tokens), cost: .init(unpriced: tokens)) }

    /// The fault of the review: tokens in bold above a graph of the price.
    @Test func overAGraphOfThePriceStandsThePrice() throws {
        let s = DashPreview.cost.store(at: ChartSamples.now), p = s.usage, r = try #require(s.reads.usage(s.query))
        #expect(s.measure == .cost && p.headline(.cost) == PanelWords.costWords(r.total.cost) && p.headline(.cost) != p.total)
        #expect(p.headline(.cost) == p.text(.cost, at: 1) && p.values[.cost] == r.total.cost.usd)
        #expect(p.headline(.tokens) == p.total && p.headline(.tokens) == Figures.tokens(r.total.tokens.total))
        // The whole estimate is in the graph, the providers and the rows, before any of them is rounded.
        let usd = try #require(r.total.cost.usd)
        #expect(abs(p.sources(by: .cost).reduce(0) { $0 + ($1.figures.cost.usd ?? 0) } - usd) < 0.01)
        #expect(abs(p.bars.reduce(0) { $0 + $1.value(.cost) } - usd) < 0.01)
        #expect(abs((p.all(.cost).first?.total ?? 0) - usd) < 0.01)
    }

    @Test(arguments: [DashPreview.usage, .cost, .byModel, .days, .hours, .oneProject]) func theUnitChangesNothingElse(_ page: DashPreview) throws {
        let s = page.store(at: ChartSamples.now), place = s.place, query = s.query, way = s.usageWay
        for m in [UsagePicture.Measure.cost, .tokens, .cost] {
            s.measure = m; s.draw()
            #expect(s.place == place && s.query == query && s.usageWay == way && s.measure == m)
            let p = s.usage, r = try #require(s.reads.usage(query))
            #expect(p.headline(m) == (m == .cost ? PanelWords.costWords(r.total.cost) : Figures.tokens(r.total.tokens.total)))
            // Largest first, in the chosen unit, for the providers and for the rows.
            let amounts = p.sources(by: m).map { m.of($0.figures) }; #expect(amounts == amounts.sorted(by: >) && Set(p.sources(by: m).map(\.id)) == Set(p.providers.map(\.id)))
            for x in p.sources(by: m) { let w = p.sourceWords(x, m); #expect(w.figure == (m == .cost ? PanelWords.costWords(x.figures.cost) : m.text(m.of(x.figures)))) }
        }
    }

    @Test func aPeriodAndAFilterKeepTheUnit() {
        let s = DashPreview.cost.store(at: ChartSamples.now)
        s.pick(range: .days7); #expect(s.measure == .cost)
        s.pick(group: .model); #expect(s.measure == .cost)
        s.only(UsageFilter(group: .provider, id: Provider.claude.rawValue, title: Provider.claude.title)); #expect(s.measure == .cost && s.place.filters.count == 1)
        s.back(); #expect(s.measure == .cost && s.place.filters.isEmpty)
    }

    // MARK: Prices that are missing

    @Test func withoutAPriceThereIsNoAmountAndNoShare() throws {
        let p = day([(.claude, unpriced(900)), (.codex, unpriced(100))])
        #expect(p.costUnknown && p.headline(.cost) == PanelWords.costWords(.init(unpriced: 1000)) && !p.headline(.cost).contains("0"))
        for x in p.providers { let w = p.sourceWords(x, .cost); #expect(p.share(x, .cost) == nil && w.figure == "–" && !w.line.contains("0%") && !w.line.contains("$0")) }
        #expect(p.rows(by: .cost)?.map { $0.shareWords(.cost) } == ["–", "–"] && p.rows(by: .tokens)?.map { $0.shareWords(.tokens) } == ["90%", "10%"])
        #expect(p.shareWords(p.bars[0], .cost) == "–" && p.shareWords(p.bars[0], .tokens) == "100%")
        #expect(p.share(p.providers[0], .tokens) == Figures.percent(0.9, digits: 1))
    }
    @Test func aProviderWithoutAPriceComesLastAndSaysSo() throws {
        let p = day([(.codex, unpriced(900)), (.claude, used(100, usd: 3))]), known = try #require(p.sources(by: .cost).first), other = try #require(p.sources(by: .cost).last)
        #expect(p.sources(by: .tokens).first?.provider == .codex && known.provider == .claude && other.provider == .codex)
        #expect(p.headline(.cost) == say("Panel.money.atLeast", Figures.dollars(3)))
        // Claude is all of what has a price, and that is not all of it.
        #expect(p.share(known, .cost)?.hasSuffix(say("Usage.partial")) == true && p.share(other, .cost) == nil)
        #expect(p.sourceWords(other, .cost).figure == "–" && p.sourceWords(known, .cost).figure == PanelWords.costWords(known.figures.cost))
    }
    @Test func whereOnlyItsOwnPricesAreMissingTheShareIsTheLeast() throws {
        var mixed = used(100, usd: 2); mixed += unpriced(50)
        let p = day([(.claude, mixed), (.codex, used(100, usd: 1))]), claude = try #require(p.providers.first { $0.provider == .claude }), codex = try #require(p.providers.first { $0.provider == .codex })
        // Two thirds, and more of its own could only raise it: rounded down.
        #expect(p.share(claude, .cost) == UsageText.least(Figures.percent(0.666, digits: 1)))
        #expect(p.share(codex, .cost) == PanelWords.join([Figures.percent(1.0 / 3, digits: 1), say("Usage.partial")]))
        #expect(p.sourceWords(claude, .cost).figure == say("Panel.money.atLeast", Figures.dollars(2)) && p.sourceWords(codex, .cost).figure == Figures.dollars(1))
        // Tokens are all counted, so their shares are exact.
        #expect(p.share(claude, .tokens) == Figures.percent(0.6, digits: 1) && p.share(codex, .tokens) == Figures.percent(0.4, digits: 1))
    }
    /// The table beside the cards says the same of the same provider: exact, the least, or a part.
    @Test func theTableIsAsSureAsTheCards() throws {
        let partial = say("Usage.partial"), least = UsageText.least("")
        func sure(_ s: String) -> Int { s.hasSuffix(partial) ? 2 : s.contains(least.trimmingCharacters(in: .whitespaces)) ? 1 : 0 }
        var mixed = used(100, usd: 2); mixed += unpriced(50)
        let pages = [day([(.codex, unpriced(900)), (.claude, used(100, usd: 3))]), day([(.claude, mixed), (.codex, used(100, usd: 1))]), day([(.claude, used(100, usd: 3)), (.codex, used(50, usd: 1))]),
                     day([(.claude, mixed), (.codex, used(100, usd: 0))])]
        for (p, want) in zip(pages, [[2], [1, 2], [0, 0], [2, 0]]) {
            // Nothing here was read from the cache.
            for m in [UsagePicture.Measure.tokens, .new, .cost] {
                let rows = try #require(p.rows(by: m)); var seen: [Int] = []
                for x in p.sources(by: m) {
                    let row = try #require(rows.first { $0.provider == x.provider })
                    if let card = p.share(x, m) { seen.append(sure(card)); #expect(sure(card) == sure(row.shareWords(m)), "\(card) and \(row.shareWords(m))") } else { #expect(row.shareWords(m) == "–") }
                    #expect(m != .cost || p.sourceWords(x, m).figure == row.cost || row.costUnknown)
                }
                #expect(m == .cost ? seen == want : seen.allSatisfy { $0 == 0 })
            }
            #expect(sure(p.allWords(.cost)) == (p.price.isFloor ? 2 : 0) && sure(p.shareWords(p.bars[0], .cost)) == sure(p.allWords(.cost)) && p.allWords(.tokens) == DashWords.share(1))
        }
        // The case of the review: all of the known price, and not all there was.
        #expect(pages[0].rows(by: .cost)?.first?.shareWords(.cost) == PanelWords.join([DashWords.share(1), partial]))
        #expect(pages[1].rows(by: .cost)?.first?.shareWords(.cost) == UsageText.least(Figures.percent(0.66)))
    }
    @Test func whileDaysAreMissingNoShareOfThePriceIsExact() throws {
        let s = DashPreview.costPart.store(at: ChartSamples.now), p = s.usage, partial = say("Usage.partial"); #expect(p.isPartial && s.measure == .cost && !p.price.isFloor)
        let rows = try #require(p.rows(by: .cost)); #expect(rows.count > 1 && rows.allSatisfy { $0.shareWords(.cost).hasSuffix(partial) } && p.allWords(.cost).hasSuffix(partial))
        for x in p.sources(by: .cost) {
            var c = x.figures.cost; c.incomplete = true
            #expect(p.share(x, .cost)?.hasSuffix(partial) == true && p.sourceWords(x, .cost).figure == say("Panel.money.atLeast", PanelWords.money(c)) && p.sourceWords(x, .tokens).line.hasSuffix(PanelWords.cost(c)))
        }
        for b in p.bars where b.tokens != nil { #expect(p.shareWords(b, .cost).hasSuffix(partial)) }
        for r in rows { var c = r.price; c.incomplete = true; #expect(r.cost == PanelWords.costWords(c)) }
        // The words stand in their column whole, or at the size a narrow table has.
        #expect(UsageRows.share(p, .cost, false) >= ChartType.width(p.allWords(.cost), size: 13) && UsageRows.share(p, .tokens, false) == UsageRows.share)
    }
    /// Use that costs nothing is known to cost nothing. That is not the same as no price.
    @Test func aFreeModelIsNought() throws {
        let p = day([(.claude, used(100, usd: 4)), (.codex, used(100, usd: 0))]), free = try #require(p.sources(by: .cost).last)
        #expect(free.provider == .codex && p.sourceWords(free, .cost).figure == Figures.dollars(0) && !p.costUnknown && p.rows(by: .cost)?.last?.shareWords(.cost) == DashWords.share(0))
    }
    @Test func whileHoursAreMissingTheAmountIsTheLeast() {
        let p = DashPreview.counting.store(at: ChartSamples.now).usage
        #expect(p.isPartial && p.headline(.cost) == p.figures[.cost] && p.headline(.cost) == UsageText.least(Figures.dollars(p.values[.cost] ?? 0)))
        let none = DashPreview.uncounted.store(at: ChartSamples.now).usage
        #expect(none.headline(.cost) == PanelWords.notCounted && none.headline(.tokens) == PanelWords.notCounted && UsagePicture().headline(.cost) == "–")
    }

    // MARK: How it begins

    private func memory() throws -> (UserDefaults, String) { let n = "headline-\(UUID().uuidString)"; return (try #require(UserDefaults(suiteName: n)), n) }

    @Test func itBeginsWithTokensAndAfterAChoiceWithTheChoice() throws {
        let (d, n) = try memory(); defer { d.removePersistentDomain(forName: n) }
        func open(_ part: DashPart = .tokens) -> DashStore { DashStore(model: AppModel(socket: "/nowhere.s"), part: part, defaults: d) }
        #expect(DashStore.usualMeasure(nil) == .tokens && open().measure == .tokens)
        d.set("cost", forKey: DashStore.usualKey); #expect(open().measure == .cost)
        d.set("tokens", forKey: DashStore.usualKey); #expect(open().measure == .tokens)
        // Neither what no headline can be nor what nobody knows.
        for odd in ["new", "cached", "euros", ""] { d.set(odd, forKey: DashStore.usualKey); #expect(open().measure == .tokens, "\(odd)") }
    }
    /// What is picked on the page is for this look. The choice in Settings is not changed by it, and a new one there holds from the next look.
    @Test func thePageKeepsItsOwnPickUntilSettingsSaysOtherwise() throws {
        let (d, n) = try memory(); defer { d.removePersistentDomain(forName: n) }
        let s = DashStore(model: AppModel(socket: "/nowhere.s"), part: .tokens, defaults: d)
        s.measure = .cost; #expect(d.string(forKey: DashStore.usualKey) == nil)
        s.go(.limits); s.go(.tokens); #expect(s.measure == .cost)
        s.go(.providerSettings); d.set("cost", forKey: DashStore.usualKey); s.go(.tokens); #expect(s.measure == .cost)
        s.go(.providerSettings); d.set("tokens", forKey: DashStore.usualKey); s.go(.tokens); #expect(s.measure == .tokens)
        // Overview shows tokens, so its way here does too.
        d.set("cost", forKey: DashStore.usualKey); s.go(.now); s.showTokens(.week); #expect(s.measure == .tokens && s.part == .tokens)
        // For that visit only.
        s.pick(range: .days30); #expect(s.measure == .tokens)
        s.go(.now); s.go(.tokens); #expect(s.measure == .cost)
        s.go(.now); s.showTokens(.week); s.showTokens(.today); #expect(s.measure == .tokens); s.back(); s.back(); #expect(s.part == .now); s.go(.tokens); #expect(s.measure == .cost)
        // The person's own pick comes back as well, and one made during the visit stays.
        s.measure = .cached; s.go(.now); s.showTokens(.week); s.go(.limits); s.go(.tokens); #expect(s.measure == .cached)
        s.go(.now); s.showTokens(.week); s.measure = .new; s.go(.now); s.go(.tokens); #expect(s.measure == .new)
        // A new choice in Settings beats both.
        s.go(.now); s.showTokens(.week); s.go(.providerSettings); d.set("tokens", forKey: DashStore.usualKey); s.go(.tokens); #expect(s.measure == .tokens)
    }
    @Test func theMenuHasTheTwoAndWhateverIsOn() {
        #expect(UsageHeadline.choices(.tokens) == [.tokens, .cost] && UsageHeadline.choices(.cost) == [.tokens, .cost] && UsageHeadline.choices(.cached) == [.tokens, .cost, .cached])
        #expect(Set(UsagePicture.Measure.allCases.map(\.title)).count == UsagePicture.Measure.allCases.count)
    }

    // MARK: Room

    /// The longest totals fit beside the graph in the narrowest window that has it there.
    @Test(arguments: [UsageCost(usd: 98_765.43, priced: 1, unpriced: 1), UsageCost(unpriced: 1), UsageCost(usd: 653, priced: 1)]) func theTotalIsWholeInItsColumn(_ c: UsageCost) {
        let words = PanelWords.costWords(c), size = (words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 42 * 0.45, weight: .semibold)])
        let layout = UsageMain.layout, column = (layout.least - layout.gap) * layout.share
        #expect(size.width + 8 + 14 <= column, "\(words): \(size.width) in \(column)")
    }
    @Test(arguments: [360.0, 560, 720, 1000]) func thePageIsNoWiderThanItsWindow(_ width: Double) {
        for page in [DashPreview.usage, .cost] {
            let s = page.store(at: ChartSamples.now), host = NSHostingView(rootView: UsageSources(store: s, picture: s.usage).frame(width: width))
            host.layoutSubtreeIfNeeded(); #expect(host.fittingSize.width <= width + 0.5 && host.fittingSize.height > 60, "\(page) \(width): \(host.fittingSize)")
        }
    }
}
