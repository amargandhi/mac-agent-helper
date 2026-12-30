import Foundation
import HelperCore
import Synchronization
import Testing
@testable import AppUI

@MainActor @Suite struct ClosedPanelRestTests {
    @Test func onlyDiscardingTheClosedHostReleasesItsRowsAndGraphs() throws {
        let store = PanelPreview.graphSet.store
        store.willOpen()
        let rows = store.picture.rows, charts = store.picture.graphs.map(\.chart)
        try #require(charts.count == 3)
        let spoken = store.picture.graphs.flatMap(\.bars).map(\.spoken)
        try #require(!spoken.isEmpty)
        final class Held { weak var row: Ahead? }
        let prepared = Held()
        prepared.row = store.ahead(.account("claude/a"))
        store.places[.window] = .zero
        store.graphCursor.replay.track = ReplayTrack(columns: 100)
        store.discardClosedPicture()
        #expect(store.picture.rows == rows && prepared.row != nil)
        store.didClose()
        #expect(store.picture.graphs.count == 3 && prepared.row != nil)
        store.discardClosedPicture()
        #expect(prepared.row == nil && store.places.isEmpty)
        #expect(store.graphCursor.replay.track == nil)
        #expect(store.picture == PanelPicture())
        store.willOpen()
        #expect(store.picture.rows == rows)
        #expect(store.picture.graphs.map(\.chart) == charts)
        #expect(store.picture.graphs.flatMap(\.bars).map(\.spoken) == spoken)
        store.didClose()
    }

    @Test func reopeningWithoutANewReadingRestoresWarnings() throws {
        for sample in [PanelPreview.request, .unreadable, .approval, .trouble] {
            let store = sample.store
            store.willOpen()
            let warning = try #require(store.picture.alert)
            let words = store.model.menuBar.words, changes = store.model.changes
            store.didClose()
            store.discardClosedPicture()
            #expect(store.model.menuBar.words == words)
            store.willOpen()
            #expect(store.model.changes == changes)
            #expect(store.picture.alert?.asks == warning.asks)
            #expect(store.picture.alert?.title == warning.title)
            #expect(store.arrived == nil)
            store.didClose()
        }
    }

    @Test func aRequestArrivingDuringRestIsMarkedOnce() throws {
        let store = PanelPreview.busy.store
        store.willOpen()
        store.didClose()
        store.discardClosedPicture()
        let next = try #require(PanelPreview.needsYou.store.model.fleet)
        store.model.fleet = next
        store.willOpen()
        #expect(store.arrived == "n")
        store.didClose()
        store.discardClosedPicture()
        store.willOpen()
        #expect(store.arrived == nil && store.picture.alert != nil)
        store.didClose()
    }

    @Test func noDashboardDoesNotCreateAStoreAtRest() {
        var created = 0
        func makeStore() -> DashStore { created += 1; return DashPreview.overview.store }
        let hidden = AppRoots.hidesSidebar(nil, store: makeStore())
        #expect(hidden == nil && created == 0)
    }

    @Test func cancelledOpeningDoesNotAskForLayout() async throws {
        let requests = Mutex(0)
        let path = NSTemporaryDirectory() + "panel-\(UUID().uuidString.prefix(8)).s"
        let helper = try TinyHelper(path) { request in
            requests.withLock { $0 += 1 }
            return Answer(req: request.id)
        }
        defer { helper.stop() }
        let model = AppModel(socket: path)
        let opening = Task { @MainActor in await model.loadPanelLayout() }
        opening.cancel()
        await opening.value
        let afterClose = requests.withLock { $0 }
        #expect(afterClose == 0)
        await model.loadPanelLayout()
        let afterReopen = requests.withLock { $0 }
        #expect(afterReopen == 1)
    }
}
