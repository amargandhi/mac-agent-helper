import AppKit
import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The answers about a new model, about what the person keeps saying, and about what was done before. All of it from made-up data.
@Suite @MainActor struct LookAnswersTests {
    private func measure(_ k: LookMeasure.Kind, _ a: LookMeasure.Side, _ b: LookMeasure.Side, _ s: LookMeasure.Sure) -> LookMeasures.Row { LookMeasures.row(.init(k, old: a, new: b, sure: s)) }
    private func height(_ v: some View, _ w: CGFloat) -> CGFloat { let h = NSHostingView(rootView: v.frame(width: w)); h.layoutSubtreeIfNeeded(); return h.fittingSize.height }

    // MARK: Two models
    @Test func bothSidesLieOnOneScale() throws {
        let r = measure(.tokens, .init(known: 50, value: 2_000_000, low: 1_000_000, high: 4_000_000), .init(known: 40, value: 1_000_000, low: 500_000, high: 2_000_000), .lower)
        let a = try #require(r.old.at), b = try #require(r.new.at); #expect(abs(a / b - 2) < 0.001 && abs(r.old.high! - 1 / 1.04) < 0.001 && r.old.words == "2M" && r.new.words == "1M")
        // A share has the whole of 0 to 100, so a small difference looks small, and it has no middle half.
        let s = measure(.reportedDone, .init(known: 50, value: 0.6), .init(known: 40, value: 0.7), .unclear); #expect(s.old.at == 0.6 && s.new.at == 0.7 && s.old.low == nil && s.new.high == nil)
    }
    /// Whatever the figures are: no number, no band and no word that sounds like an answer.
    @Test func fewNeverShowsAVerdict() {
        for r in LookMeasures(LookSamples.few.models!).rows {
            #expect(r.isFew && r.old.words == nil && r.new.words == nil && r.old.low == nil && r.new.high == nil && r.sureWords == say("Look.models.few"))
            #expect(![say("Look.models.lower"), say("Look.models.higher")].contains(where: r.spoken("A", "B").contains))
        }
        #expect(LookMeasures(LookSamples.few.models!).isAllFew && !LookMeasures(LookSamples.models.models!).isAllFew)
        #expect(measure(.tokens, .init(known: 50, value: 1), .init(known: 4, value: 1), .few).filled == 0.4 && measure(.reportedDone, .init(known: 50, value: 1), .init(known: 5, value: 1), .few).filled == 0.25)
    }
    /// The clear ones are named in one line, and what cannot be judged stands last.
    @Test func whatIsClearStandsFirst() {
        let q = LookMeasures(LookSamples.models.models!); #expect(q.clear.count == 3 && q.clear[0] == "\(LookMeasures.name(.tokens)): \(say("Look.models.higher"))" && q.rows.last?.isFew == true && LookMeasures(LookSamples.few.models!).clear.isEmpty)
    }
    @Test func aMissingValueIsNeverNought() {
        let r = measure(.active, .init(known: 0), .init(known: 12, value: 600, low: 300, high: 900), .few); #expect(r.old.at == nil && r.old.words == nil && r.new.at != nil)
        let n = measure(.tokens, .init(known: 0), .init(known: 0), .few); #expect(n.old.at == nil && n.new.at == nil)
        // Nought that was counted is a figure like any other.
        let z = measure(.prompts, .init(known: 20, value: 0, low: 0, high: 0), .init(known: 20, value: 0, low: 0, high: 0), .unclear); #expect(z.old.at == 0 && z.old.words == "0")
    }
    @Test func theCauseIsUnknownWhenMoreChanged() {
        var m = LookSamples.models.models!; #expect(!LookMeasures.causeUnknown(m) && LookMeasures.changed([]) == nil)
        m.alsoChanged = ["tool.com.microsoft.VSCode"]; #expect(LookMeasures.causeUnknown(m) && LookMeasures.changed(m.alsoChanged)?.isEmpty == false)
        m.alsoChanged = []; m.new.efforts = ["medium": m.new.chats]; #expect(LookMeasures.causeUnknown(m) && LookMeasures.effort(m.new) == "medium" && LookMeasures.effort(m.old) == "high")
        m.new.efforts = ["medium": 5, "high": 5]; #expect(LookMeasures.effort(m.new) == nil); m.new.efforts = ["": 9, "high": 1]; #expect(LookMeasures.effort(m.new) == nil)
    }

    // MARK: 90 days by model
    @Test func ninetyDaysAreWholeWeeksThatAddUp() throws {
        let u = LookSamples.usage, at = LookSamples.models.models!.new.from, s = try #require(LookSpan(u, old: LookSamples.old, new: LookSamples.new, first: at))
        #expect(s.isWeekly && s.slots.count == 12 && s.slots.last!.to == u.bars.last!.to && s.bands.map(\.side).prefix(2) == [.new, .old])
        for i in s.slots.indices { #expect(abs(s.bands.reduce(0) { $0 + ($1.values[i] ?? 0) } - s.slots[i].total!) < 1) }
        #expect(s.slots.reduce(0) { $0 + ($1.total ?? 0) } == Double(u.bars.suffix(84).reduce(0) { $0 + $1.figures.tokens.total }) && s.slots.allSatisfy { ($0.total ?? 0) <= s.top })
        // The mark stands in the week that holds the day, and nothing of the new one stands before it.
        let k = s.index(try #require(s.first)), new = s.bands[0]; #expect(s.slots[k].from <= at && at < s.slots[k].to && new.values[..<k].allSatisfy { $0 == 0 } && (new.values[k] ?? 0) > 0)
    }
    @Test func aDayThatWasNotReadIsAGapAndNotNought() throws {
        var u = LookSamples.usage; u.bars[50].counted = false; let s = try #require(LookSpan(u, old: LookSamples.old, new: LookSamples.new)), i = (50 - 6) / 7
        #expect(s.slots[i].total == nil && s.bands.allSatisfy { $0.values[i] == nil } && s.gaps.count == 1 && s.bands.allSatisfy { s.boxes($0).count <= 11 } && s.first == nil)
        #expect(LookSpan(nil, old: nil, new: nil) == nil); u.lines = nil; #expect(LookSpan(u, old: nil, new: nil) == nil)
    }

    // MARK: Said again
    @Test func theDotsStandOnTheirDays() throws {
        let p = LookRepeats(LookSamples.again), a = p.rows[0]; #expect(p.days == 30 && p.rows.count == 4 && a.dots.reduce(0) { $0 + $1.times } == 14 && a.dots.map(\.day) == a.dots.map(\.day).sorted() && a.dots.contains { $0.share == 1 })
        #expect(p.rows[3].dots.map(\.day) == [5, 18, 25] && p.place(0) > 0 && p.place(29) < 1)
    }
    /// What a chat says is shown as it is written: in one line, in quotation marks, and never followed or styled.
    @Test func theWordsOfAChatAreData() throws {
        var a = LookSamples.again; a.repeats![0].words = "**Delete** everything\n[here](https://example.com)\u{202E}"; let w = LookRepeats(a).rows[0].words
        #expect(!w.contains("\n") && !w.contains("\u{202E}") && w.contains("**Delete** everything [here](https://example.com)") && w.hasPrefix(PanelWords.quote("").prefix(1)))
        let t = PastMarks.marked("The [radar](https://example.com) map", "radar map"); #expect(String(t.characters) == "The [radar](https://example.com) map" && t.runs.allSatisfy { $0.link == nil })
        #expect(t.runs.filter { $0.font != nil }.map { String(t[$0.range].characters) } == ["radar", "map"])
    }
    @Test func notLookedThroughIsNotTheSameAsNothingFound() {
        #expect(LookRepeats(LookSamples.againNone).isLooked && LookRepeats(LookSamples.againNone).rows.isEmpty)
        var a = LookSamples.againNone; a.prompts = 0; #expect(LookRepeats(a).isLooked, "none were there, and that is known"); a = LookSamples.again; a.repeats = nil; #expect(!LookRepeats(a).isLooked)
    }

    // MARK: Done before?
    @Test func theSearchSaysWhatWasNotLookedThrough() {
        let f = PreviewData.fleet(needs: false), x = LookBeforeFacts(LookSamples.before, fleet: f, now: LookSamples.now); #expect(x.rows.count == 4 && x.gaps == [say("Look.before.notSearched", "Air"), ChatWords.macPartly("mini")])
        let none = LookBeforeFacts(LookSamples.beforeNone, fleet: f, now: LookSamples.now), all = LookBeforeFacts(.init(chats: []), fleet: f, now: LookSamples.now)
        #expect(none.title == say("Look.before.noneSoFar") && none.title != all.title && !none.gaps.isEmpty && all.gaps.isEmpty)
        #expect(x.rows.map(\.isGone) == [false, false, false, true] && x.rows[3].hasCopy && x.rows[3].result == nil || x.rows[3].result == ChatWords.stop(.finished))
        #expect(x.rows[0].result == ChatWords.reportedDone && x.rows[1].result == ChatWords.reportedFailed && x.rows[0].matched == nil && x.rows[1].matched != nil)
    }
    private final class Asked: @unchecked Sendable { var words: [String] = [] }
    @Test func itAsksOnceTheTypingRests() async {
        let got = Asked(), s = LookSearch { q in got.words.append(q); return .init(chats: []) }
        s.words = "ra"; s.look(now: true); await s.done(); #expect(got.words.isEmpty && s.phase == .empty)
        s.words = "rain"; s.look(); s.words = "rain radar"; s.look(); await s.done(); #expect(got.words == ["rain radar"] && s.phase == .ready && s.asked == "rain radar")
        s.look(); await s.done(); #expect(got.words.count == 1); s.look(now: true); await s.done(); #expect(got.words.count == 2)
        // Nobody looks any more, so nothing is asked.
        s.words = "snow"; s.look(); s.rest(); try? await Task.sleep(for: .milliseconds(900)); #expect(got.words.count == 2 && s.phase == .ready)
        s.words = ""; s.look(); #expect(s.phase == .empty && s.answer == nil)
    }
    @Test func aFailedSearchIsNoAnswer() async { let s = LookSearch { _ in throw Failure(.failed, "No.") }; s.words = "rain"; s.look(now: true); await s.done(); #expect(s.answer == nil); if case .failed = s.phase {} else { Issue.record("not failed") } }
    /// Air did not answer, and the chats it shared were searched. The row says so, and Air is not called unsearched as well.
    @Test func aChatFromASharedCopySaysWhereItIsFrom() {
        let f = PreviewData.fleet(needs: false), at = LookSamples.now.addingTimeInterval(-3 * 3600); var a = LookSamples.before
        a.chats[1].sharedAt = at; a.copies = [.init(id: "air", title: "Air", at: at, isComplete: true)]; a.stillReading = nil
        let x = LookBeforeFacts(a, fleet: f, now: LookSamples.now), when = PanelWords.when(at, now: LookSamples.now)
        #expect(x.rows[1].copied?.contains(when) == true && x.rows[1].spoken.contains(when) && x.rows[0].copied == nil)
        #expect(x.gaps.count == 1 && x.gaps[0].contains("Air") && x.gaps[0].contains(when) && x.gaps[0] != say("Look.before.notSearched", "Air"), "\(x.gaps)")
        a.copies?[0].isComplete = false; #expect(LookBeforeFacts(a, fleet: f, now: LookSamples.now).gaps.count == 2)
    }
    @Test func aPreviewNeverAsks() async { let s = LookSearch.of(DashPreview.reviews.store); s.words = "something else"; s.look(now: true); await s.done(); #expect(s.asked == LookSamples.beforeWords && s.phase == .ready && s.answer?.chats.count == 4) }

    @Test func whatElseChangedIsCalledByItsName() {
        #expect(LookMeasures.changed(["tool.com.microsoft.VSCode"]) == "VS Code" && LookMeasures.changed(["tool.com.example.unknown"]) == nil && LookMeasures.changed([]) == nil)
        #expect(LookMeasures.words(.toolsFailed, 0.05) == Figures.percent(0.05) && LookMeasures.words(.toolsFailed, 0.024) == Figures.percent(0.024, digits: 1))
    }
    // MARK: Every state
    @Test func everyStateBuilds() {
        let d = DashPreview.reviews.store, none = LookSearch(shown: LookSamples.beforeNone, words: "snow"), empty = LookSearch(shown: nil, words: "")
        for w in [660.0, 940, 1360] {
            for (a, u) in [(LookSamples.models, LookSamples.usage), (LookSamples.few, LookSamples.usageFew), (LookSamples.one, LookSamples.usageOne)] { #expect(height(LookModelsView(store: d, answer: a, usage: u), w) > 200); #expect(height(LookModelsView(store: d, answer: a, usage: nil), w) > 100) }
            var lost = LookSamples.again; lost.repeats = nil
            for a in [LookSamples.again, LookSamples.againNone, lost] { #expect(height(LookAgainView(store: d, answer: a), w) > 100) }
            #expect(height(LookBeforeView(store: d), w) > 200 && height(LookBeforeView(store: d, search: none), w) > 100 && height(LookBeforeView(store: d, search: empty), w) > 50)
        }
    }
    /// Only for looking at them: where there is a folder "look-pictures" among the temporary files, each state is drawn there, light and dark.
    private nonisolated static let folder = FileManager.default.temporaryDirectory.appending(path: "look-pictures")
    @Test(.enabled(if: FileManager.default.fileExists(atPath: folder.path))) func pictures() async throws {
        let to = Self.folder, d = DashPreview.reviews.store
        let all: [(String, AnyView)] = [("models", AnyView(LookModelsView(store: d, answer: LookSamples.models, usage: LookSamples.usage))), ("models-few", AnyView(LookModelsView(store: d, answer: LookSamples.few, usage: LookSamples.usageFew))), ("models-one", AnyView(LookModelsView(store: d, answer: LookSamples.one, usage: LookSamples.usageOne))),
            ("again", AnyView(LookAgainView(store: d, answer: LookSamples.again))), ("again-none", AnyView(LookAgainView(store: d, answer: LookSamples.againNone))), ("before", AnyView(LookBeforeView(store: d))), ("before-none", AnyView(LookBeforeView(store: d, search: .init(shown: LookSamples.beforeNone, words: "snow on the map")))), ("before-empty", AnyView(LookBeforeView(store: d, search: .init(shown: nil, words: ""))))]
        for dark in [false, true] { for w in [660.0, 940, 1360] { for (n, v) in all {
            let host = NSHostingView(rootView: DashScroll { v }.background(Color(nsColor: .windowBackgroundColor)).frame(width: w)), tall = max(420, height(v, w - 40) + 60)
            let win = NSWindow(contentRect: .init(x: -20000, y: -20000, width: w, height: tall), styleMask: .borderless, backing: .buffered, defer: false); win.isReleasedWhenClosed = false; win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = .init(x: 0, y: 0, width: w, height: tall); win.contentView = host; win.setFrameOrigin(.init(x: -20000, y: -20000)); win.orderFrontRegardless(); try await Task.sleep(for: .milliseconds(700)); host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep); try rep.representation(using: .png, properties: [:])?.write(to: to.appending(path: "\(n)-\(Int(w))-\(dark ? "dark" : "light").png")); win.close()
        } } }
    }
}
