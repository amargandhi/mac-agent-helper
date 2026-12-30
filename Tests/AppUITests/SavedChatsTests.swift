import Foundation
import Testing
import HelperCore
@testable import AppUI

@MainActor @Suite struct SavedChatsTests {
    /// What stands in the way comes first and is the only line with a colour, and the old copies are always said to stay.
    @Test func aMoveIsSaidBeforeItStarts() {
        let fine = SavedWords.move(SettingsPreview.moving()), full = SavedWords.move(SettingsPreview.moving("full")), away = SavedWords.move(SettingsPreview.moving("away"))
        #expect(fine.allSatisfy { $0.level == .calm } && fine[0].text.contains("6,630") && fine[0].text.contains("Work SSD") && fine.contains { $0.text.contains("mini") } && fine.last?.text == KeptSaid.t("planMoveStays"))
        #expect(full.first?.level == .fast && full.count { $0.level != .calm } == 1 && full.count > 1); #expect(away.count == 1 && away[0].level == .fast)
    }
    /// What goes is one bold line and that it can come back one quiet line. The last copies stand on the line of their own choice.
    @Test func lastCopiesAreNamed() {
        let stays = SavedWords.clear(SettingsPreview.clearing()), goes = SavedWords.clear(SettingsPreview.clearing(lastOnes: true)); for l in [stays, goes] { #expect(l.count == 2 && l[0].isMain && !l[1].isMain && l.allSatisfy { $0.level == .calm }) }
        #expect(stays[0].text.contains(say("Count.chats", SettingsPreview.clearing().goes.chats)) && SavedWords.last(SettingsPreview.clearing())?.contains("41") == true)
        var none = SettingsPreview.clearing(); none.goes = .init(); #expect(SavedWords.clear(none).map(\.text) == [KeptSaid.t("clearNothing")]); none.last = .init(); #expect(SavedWords.last(none) == nil)
    }
    /// Only the plan on the screen can be done: one that was made for another choice is not.
    @Test func aPlanIsForOneChoice() {
        var asked = ClearChoice(), planned = ClearChoice(); planned.place = "unas"; #expect(planned.asks(asked)); asked.days = 90; #expect(!planned.asks(asked)); planned.days = 90; #expect(planned.asks(asked)); asked.lastOnes = true; #expect(!planned.asks(asked))
    }
    @Test func whatWasClearedIsListedNewestFirst() async {
        var p = SettingsPreview.ready; p.live["history/cleared"] = SettingsPreview.cleared(SettingsPreview.held.reversed()); let f = SavedFlow(); await f.load(SettingsStore(model: .preview(.calm), preview: p)); #expect(f.cleared.map(\.id) == ["x_2", "x_1"])
    }
    @Test func lengthsReadAsWords() { #expect(SavedWords.days(90) == "90 days" && SavedWords.time(760).contains("13") && SavedWords.time(20).contains("20")) }
    /// A plan that cannot go is an answer, not an error.
    @Test func aRefusedPlanStillComes() async throws {
        let s = SettingsStore(model: .preview(.calm), preview: .ready); let c = try await s.answer("history", ["what": "clear"]).data, m = try await s.answer("history", ["what": "move"]).data; #expect(c != nil && m != nil)
    }
}
