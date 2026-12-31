import Foundation
import Testing
import HelperCore
@testable import AppUI

/// Install run, 30 December 2026: Escape left a first set-up before Finish, the window flew to the menu bar as if saved, and nothing was ever saved.
@Suite(.serialized) @MainActor struct SetupLeaveTests {
    private func memory() throws -> (UserDefaults, String) { let n = "setup-leave-\(UUID().uuidString)"; return (try #require(UserDefaults(suiteName: n)), n) }

    @Test func onlyAnswersNobodyWasToldOfStopAQuietClose() {
        #expect(SetupGuide.mayCloseQuietly(hasChanges: false, isFinished: false))
        #expect(!SetupGuide.mayCloseQuietly(hasChanges: true, isFinished: false))
        #expect(SetupGuide.mayCloseQuietly(hasChanges: true, isFinished: true))
        #expect(SetupGuide.mayCloseQuietly(hasChanges: true, isFinished: false, isAgain: true))      // opened again: the settings stay as they are
        #expect(SetupGuide.mayCloseQuietly(hasChanges: true, isFinished: false, isTold: true))
    }

    /// The first close says nothing is saved and keeps the answers. Going on returns to the question; a second close then goes.
    @Test func leavingWithAnswersSaysSoAndKeepsThem() throws {
        let (m, name) = try memory(); defer { m.removePersistentDomain(forName: name) }
        let s = SettingsStore(model: .preview(.calm), preview: .first); _ = try #require(s.report); _ = try #require(s.config)
        let g = SetupGuide(memory: m); g.begin(s); #expect(g.canGoOn)
        g.go(.ask(.history)); g.change(.history, s) { $0.keeps = true; $0.shape = .one }
        #expect(!g.leave()); #expect(g.page == .done && g.isLeaving && !g.isFinished)
        #expect(SetupGuide.isUnfinished(in: m) && SetupGuide.isLeft(done: false, in: m) && !SetupGuide.isLeft(done: true, in: m))
        g.goOn(); #expect(g.page == .ask(.history) && !g.isLeaving && g.draft.keeps == true)
        #expect(!g.leave()); #expect(g.leave())      // told once: the window may go, and the draft stays
        #expect(SetupGuide.isUnfinished(in: m))
        let again = SetupGuide(memory: m); again.begin(s); #expect(again.page == .ask(.history) && again.draft.keeps == true)
    }

    @Test func nothingChosenClosesQuietly() throws {
        let (m, name) = try memory(); defer { m.removePersistentDomain(forName: name) }
        let s = SettingsStore(model: .preview(.calm), preview: .first), g = SetupGuide(memory: m); g.begin(s)
        #expect(g.leave()); #expect(!g.isLeaving)
    }

    /// Saving off because set-up was left: History, the saving strip and the panel say so and offer to go on.
    @Test func savingOffAfterALeftSetUpOffersToGoOn() {
        let off = HistoryReport(mac: "pro", on: false, state: "off", message: "Nothing is saved until you choose what to keep.", status: CopiesStatus(), fields: [], next: nil, waitingFor: nil, endSignals: [:], earlier: nil, changes: [], paused: false)
        let plain = SavingLine(off, problem: nil, now: Date()), left = SavingLine(off, problem: nil, now: Date(), setupLeft: true)
        #expect(plain.act == .choose && left.act == .setup && left.isOff && left.needsYou && left.detail == SettingsWords.resumeDetail)
        // Neon's line in that state only; plain off keeps its own.
        #expect(left.title == ChatWords.offSetupLeft && plain.title == ChatWords.notSaved && left.title == Language.current.text("Saving.offSetupLeft", []))
        let r: JSONValue = ["state": "off", "counts": ["versions": 0, "waiting": 0]], l = Language.current
        #expect(HistorySaid.line(r, setupLeft: true)?.more == l.text("Settings.resumeDetail", []) && HistorySaid.line(r)?.more == l.text("Helper.hist.off.none", []))
        #expect(HistorySaid.line(r, setupLeft: true)?.title == l.text("Saving.offSetupLeft", []) && HistorySaid.line(r)?.title == l.text("Helper.hist.off", []))
        // History in Settings shows it as its title.
        #expect(CopiesState(r, setupLeft: true).title == l.text("Saving.offSetupLeft", [])?.trimmingCharacters(in: [".", "。"]))
    }

    /// Closing before Finish, and a first reading that takes long, say Neon's words; the buttons stay as they were.
    @Test func leavingAndWaitingHaveTheirOwnWords() {
        let en = Language("en-GB")
        #expect(SetupUnfinished.leavingWords.title == SetupWord.leftEarlyTitle && SetupUnfinished.leavingWords.body == SetupWord.leftEarlyBody)
        #expect(en.text("Setup.leftEarly.title", []) == "Set-up is not finished" && en.text("Setup.leftEarly.body", []) == "Nothing is saved yet. Your choices are kept. Finish set-up to start saving.")
        #expect(SetupMacs.reading(isWaitingLong: false) == SettingsWords.checkingHelper && SetupMacs.reading(isWaitingLong: true) == SetupWord.waitingHelper)
        #expect(en.text("Setup.waitingHelper", []) == "Still waiting for a reply from the background helper.")
    }
}
