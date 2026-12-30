import AppKit
import Foundation
import HelperCore
import SwiftUI
import Testing
@testable import AppUI

@Suite(.serialized) @MainActor struct PanelRefreshTests {
    private func isolatedStore(_ model: AppModel) -> PanelStore {
        let store = PanelStore(model: model)
        store.past = SinceYouLooked(defaults: nil)
        store.stage = MomentStage(defaults: nil, quiet: { true })
        store.desk = GoodNewsDesk(defaults: UserDefaults(suiteName: "test.panel.refresh")!)
        return store
    }

    @Test func commandRIsOnePressAndLeavesVoiceOverKeysAlone() {
        #expect(PanelKeys.meaning(of: 15, "r", .command, isRepeat: false) == .press(.refreshUsage))
        #expect(PanelKeys.meaning(of: 15, "r", .command, isRepeat: true) == .nothing)
        #expect(PanelKeys.meaning(of: 15, "r", [.command, .option, .control], isRepeat: false) == nil)
        #expect(PanelKeys.meaning(of: 15, "r", [], isRepeat: false) == nil)
    }

    @Test func refreshIsReachableInBothListsAndWithoutAList() {
        for example in [PanelPreview.byAccount, .busy, .oneMac, .firstRun, .waiting, .helperDown, .narrow, .short] {
            let store = example.store
            let layout = store.model.panel
            #expect(store.stops.filter { $0 == .refreshUsage }.count == 1)
            for _ in store.stops where store.cursor != .refreshUsage { store.press(.next) }
            #expect(store.cursor == .refreshUsage)
            store.press(.activate)
            #expect(store.pressed == .refreshUsage && store.model.panel == layout)
            #expect(!store.refreshingUsage)
            // In the footer, beside the settings: the footer still fits the panel with it.
            #expect(Array(store.stops.suffix(4)) == [.refreshUsage, .settings, .more, .quit])
            let footer = NSHostingView(rootView: PanelControls(store: store).fixedSize())
            #expect(footer.fittingSize.width <= store.width && footer.fittingSize.height >= 28)
        }
        let inert = PanelStore(picture: PanelPreview.byAccount.store.model)
        #expect(!inert.stops.contains(.refreshUsage))
    }

    @Test func onePressRefreshesVisibleTotalsAndWeeklyLinesOnce() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "pr-\(UUID().uuidString.prefix(8)).s"
        let fleet = try #require(PanelPreview.graph.store.model.fleet)
        let chart = PanelChart(.tokens, .today), report = PreviewUse.report(chart, Date())
        let server = try TinyHelper(path) { request in
            seen.add(request)
            switch request.verb {
            case "snapshot": return Answer(req: request.id, data: Wire.value(fleet))
            case "usage": return Answer(req: request.id, data: Wire.value(report))
            case "series":
                let value = seen.count("now") == 0 ? 10.0 : 20.0
                let rows = (request.args["names"]?.items ?? []).compactMap(\.string).map {
                    Series(id: $0, title: "", unit: "%", points: [.init(at: Date(), value: value)])
                }
                return Answer(req: request.id, data: Wire.value(rows))
            default: return Answer(req: request.id)
            }
        }
        defer { server.stop() }
        let model = AppModel(socket: path)
        model.fleet = fleet; model.connection = .live
        model.panel = .init(sections: [.usage, .macs, .today], group: .account)
        model.panel.charts = [.init(.week, style: .lines), chart, .init(.cost, .today)]
        model.graph = GraphReading(query: report.query, report: report, at: Date())
        let store = isolatedStore(model)
        model.onRefresh = { [weak store] in store?.update(animated: false) }
        store.willOpen()
        defer { store.didClose() }
        for _ in 0..<200 where store.weekSeries.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!store.weekSeries.isEmpty)
        #expect(seen.count("series") == 1 && seen.count("usage") == 0)
        let layout = model.panel
        store.activate(.refreshUsage)
        store.press(.refreshUsage)
        #expect(store.refreshingUsage)
        for _ in 0..<250 where store.refreshingUsage { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!store.refreshingUsage && model.usageRefreshNote != nil)
        #expect(seen.count("now") == 1 && seen.last("now")?.args["require_live"] == true)
        #expect(seen.count("snapshot") == 1)
        #expect(seen.count("usage") == 1 && seen.last("usage")?.args["lines"] == true)
        #expect(seen.count("series") == 2 && store.weekSeries.values.first?.points.last?.value == 20)
        #expect(seen.count("sync") == 0 && seen.count("copies") == 0 && model.panel == layout)
    }

    @Test(arguments: [true, false])
    func aSeparateTodayTotalIsOnlyReadWhenShown(_ shown: Bool) async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "pr-\(UUID().uuidString.prefix(8)).s"
        let fleet = try #require(PanelPreview.byAccount.store.model.fleet)
        let report = PanelPreview.today(Date())
        let server = try TinyHelper(path) { request in
            seen.add(request)
            switch request.verb {
            case "snapshot": return Answer(req: request.id, data: Wire.value(fleet))
            case "usage": return Answer(req: request.id, data: Wire.value(report))
            default: return Answer(req: request.id)
            }
        }
        defer { server.stop() }
        let model = AppModel(socket: path)
        model.fleet = fleet; model.connection = .live; model.today = report
        model.panel = .init(sections: shown ? [.usage, .today] : [.usage], chart: .init(.off))
        let store = isolatedStore(model)
        store.willOpen()
        defer { store.didClose() }
        store.press(.refreshUsage)
        for _ in 0..<250 where store.refreshingUsage { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!store.refreshingUsage && seen.count("now") == 1)
        #expect(seen.count("usage") == (shown ? 1 : 0))
        #expect(seen.count("series") == 0 && seen.last("usage")?.args["lines"] == nil)
    }

    @Test func closingBeforeThePressRunsLeavesNoPanelWork() async throws {
        let seen = Seen(), path = NSTemporaryDirectory() + "pr-\(UUID().uuidString.prefix(8)).s"
        let server = try TinyHelper(path) { request in seen.add(request); return Answer(req: request.id) }
        defer { server.stop() }
        let model = AppModel(socket: path)
        model.fleet = PanelPreview.byAccount.store.model.fleet; model.connection = .live
        model.panel = .init(sections: [.usage], chart: .init(.off))
        let store = isolatedStore(model)
        store.willOpen()
        store.press(.refreshUsage)
        store.didClose()
        store.press(.refreshUsage)
        await Task.yield()
        #expect(!store.refreshingUsage && seen.count("now") == 0)
        #expect(seen.count("usage") == 0 && seen.count("series") == 0)
    }
}
