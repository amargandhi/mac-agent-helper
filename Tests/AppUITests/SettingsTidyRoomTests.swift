import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// Room at the least size of a window, and the edge the last notes of the set-up share.
@Suite(.serialized) @MainActor struct SettingsTidyRoomTests {
    /// The least Settings window is 640 by 460 and its tabs take 88 of that. A page that asks for more is centred, and loses its top and its end.
    @Test(arguments: [SettingsTab.general, .menubar]) func aPageFitsUnderTheTabsOfTheLeastWindow(_ tab: SettingsTab) {
        let room = CGSize(width: 640, height: 460 - 88)
        let store = SettingsStore(model: .preview(.calm), preview: .ready)
        let host = NSHostingController(rootView: SettingsRoot(store: store, navigator: SettingsNavigator(tab: tab))); host.sizingOptions = []
        let size = host.sizeThatFits(in: room)
        #expect(size.width <= room.width + 0.5 && size.height <= room.height + 0.5, "\(size)")
    }
    /// Calm sentences stay in the middle. A warning or work among several notes makes them a list with one edge.
    @Test func onlyAListWithAMarkSharesAnEdge() {
        typealias Line = SetupPromise.Line
        let calm = Line(text: "a"), warning = Line(text: "b", level: .fast), busy = Line(text: "c", isBusy: true)
        #expect(!SetupPromise.leads([]) && !SetupPromise.leads([calm]) && !SetupPromise.leads([calm, calm]) && !SetupPromise.leads([warning]))
        #expect(SetupPromise.leads([calm, warning]) && SetupPromise.leads([calm, busy]) && SetupPromise.leads([calm, warning, calm]))
    }
    /// The page still says all of it, in the order it had: what is saved, who cannot reach the drive, who asks for itself.
    @Test func theLastPageKeepsEveryNoteInItsOrder() throws {
        let store = SettingsStore(model: .preview(.calm), preview: .three)
        var draft = SetupDraft(); draft.keeps = true; draft.shape = .one; draft.shared = "/Volumes/Archive/AgentHelper"
        let guide = SetupGuide(page: .last, draft: draft, known: [], isAgain: false, far: SettingsPreview.far()), now = Date()
        let facts = PlacesFacts(guide: guide, store: store, r: try #require(store.report)), drive = try #require(facts.drive)
        try #require(!facts.unreached.isEmpty)
        var wanted = [SetupPromise.Line(text: try #require(guide.promise(store, now))), .init(text: SetupWord.unreachedLast(facts.unreached.map(guide.title), drive.title), level: .fast)]
        if !facts.willAsk.isEmpty { wanted.append(.init(text: SetupWord.othersAsk(facts.willAsk.map(guide.title)))) }
        #expect(SetupPromise.lines(guide, store, now) == wanted)
    }
}
