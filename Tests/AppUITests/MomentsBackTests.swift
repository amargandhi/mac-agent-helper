import AppKit
import SwiftUI
import Synchronization
import Testing
import HelperCore
@testable import AppUI
import struct SwiftUI.Text

/// Moments 1 to 3 of the project’s own notes: found it, he reads it with you, all answered.
@Suite(.serialized) @MainActor struct FoundWordsTests {
    /// Where each line of a text lies, and where its found words are.
    final class Seen: Sendable { let lines = Mutex<[CGRect]>([]), found = Mutex<[CGRect]>([]) }
    private func note(_ l: Text.Layout?, _ s: Seen) { guard let l else { return }; let x = l.map(\.typographicBounds.rect), y = FoundPlaces.of(l); s.lines.withLock { $0 = x }; s.found.withLock { $0 = y } }
    private func look(_ t: some View, _ s: Seen) -> some View { t.overlayPreferenceValue(Text.LayoutKey.self) { a in let _ = note(a.first?.layout, s); Color.clear } }
    private func marks(_ a: AttributedString) -> some View { FoundWords.copy(a) }
    private func row(_ a: AttributedString) -> some View { Text(a).font(.system(size: 13)).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
    private func draw(_ v: some View) -> CGImage? { let r = ImageRenderer(content: v); r.scale = 2; return r.cgImage }
    private func same(_ a: [CGRect], _ b: [CGRect]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0.minX - $1.minX) < 0.6 && abs($0.maxX - $1.maxX) < 0.6 && abs($0.minY - $1.minY) < 0.6 && abs($0.maxY - $1.maxY) < 0.6 } }

    /// The text that carries the marks has the same words, the same bold ones, the same lines and the same height as the one that the row shows, at every width.
    @Test func theMarksLieWhereTheWordsAre() {
        for s in MomentScenes.samples { let a = FoundText.marked(s.text, s.words)
            for w in stride(from: 150.0, through: 700, by: 11) {
                let old = Seen(), new = Seen()
                let one = draw(look(row(a), old).frame(width: w, alignment: .leading)), two = draw(ZStack(alignment: .topLeading) { look(marks(a), new); row(a) }.frame(width: w, alignment: .leading))
                let x = old.lines.withLock { $0 }, y = new.lines.withLock { $0 }
                #expect(!x.isEmpty && same(x, y), "\(s.words) at \(w): \(x) \(y)"); #expect(one?.height == two?.height && one?.width == two?.width, "\(s.words) at \(w)")
            }
        }
    }
    @Test func everyFoundWordHasOneMark() {
        func places(_ i: Int, _ w: Double) -> [CGRect] { let s = MomentScenes.samples[i], seen = Seen(); _ = draw(look(marks(FoundText.marked(s.text, s.words)), seen).frame(width: w, alignment: .leading)); return seen.found.withLock { $0 } }
        #expect(places(0, 700).count == 2)            // signing, then signing certificate with only a space between them
        #expect(places(1, 700).count == 3)            // 签名证书 side by side is one mark, then 签名, then 证书
        #expect(places(2, 700).count == 3); #expect(places(3, 700).count == 3)      // café, clé, Café: with or without their accents
        let long = places(4, 240); #expect(long.count >= 2 && Set(long.map(\.minY)).count == long.count, "\(long)")       // broken over lines: one mark in each
        #expect(places(5, 700).isEmpty)               // the words are not in this piece
        for i in 0..<5 { for r in places(i, 420) { #expect(r.width > 8 && r.height > 12 && r.height < 26 && r.minX > -4, "\(i) \(r)") } }
    }
    /// At rest, and again when the mark has gone, the row is drawn as it was.
    @Test func theRowAtRestIsWhatItWas() throws {
        let s = DashPreview.messages.store, h = try #require(s.history.hits?.first), p = FoundPlay(stage: MomentStage(defaults: nil, quiet: { false }), quiet: { false }); FoundPlay.last = nil
        func shot() -> Data? { draw(HitRow(store: s, chats: s.chats, hit: h, words: s.history.hitsFor, isSaved: false, found: p) {}.frame(width: 600)).flatMap { NSBitmapImageRep(cgImage: $0).tiffRepresentation } }
        let before = shot(); p.stepped(to: h.id); _ = shot(); p.stop(); #expect(before != nil && shot() == before)
    }
    @Test func theFirstResultPlaysOnceForNewWords() throws {
        var now = 100.0, quiet = false; FoundPlay.last = nil
        let s = DashPreview.messages.store, stage = MomentStage(defaults: nil, clock: { now }, quiet: { quiet }), p = FoundPlay(stage: stage, quiet: { quiet }), h = s.history, ids = try #require(h.hits).map(\.id)
        p.arrived(h, seen: false); #expect(p.mark == nil)                                            // nobody looks: it may come at the next look
        p.arrived(h, seen: true); #expect(p.mark?.id == ids[0] && p.mark?.way == .lifts)
        let m = try #require(p.mark); p.gone(m); #expect(p.mark == nil); now += 10; p.arrived(h, seen: true); #expect(p.mark == nil)      // the page is visited again: no news
        var other = h; other.hitsFor = "keychain"; other.hits = []; p.arrived(other, seen: true); #expect(p.mark == nil)
        other.hits = h.hits; _ = stage.begin(.needle, seen: true); p.arrived(other, seen: true); #expect(p.mark == nil); now += 10; p.arrived(other, seen: true); #expect(p.mark?.id == ids[0])
        p.stop(); quiet = true; other.hitsFor = "signing"; p.arrived(other, seen: true); #expect(p.mark?.way == .fades); p.stop()
    }
    @Test func aClickPlaysThereAndTheKeysOnlyShow() throws {
        FoundPlay.last = nil; let s = DashPreview.messages.store, p = FoundPlay(stage: MomentStage(defaults: nil, clock: { 5 }, quiet: { false }), quiet: { false }), ids = try #require(s.history.hits).map(\.id)
        p.arrived(s.history, seen: true); let first = try #require(p.mark); p.clicked(ids[1], seen: true); #expect(p.mark?.id == ids[1] && p.mark?.way == .lifts)
        p.gone(first); #expect(p.mark?.id == ids[1])                 // the end of an older one takes nothing away
        p.stepped(to: ids[0]); #expect(p.mark?.id == ids[0] && p.mark?.way == .stands); p.stepped(to: nil); #expect(p.mark == nil); p.clicked(ids[0], seen: false); #expect(p.mark == nil)
    }
    /// It holds without any movement, goes by itself and leaves nothing behind.
    @Test func theHoldIsStill() async throws {
        let s = MomentScenes.samples[0]; var left = false
        let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 460, height: 90), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        w.contentView = NSHostingView(rootView: FoundWords(text: FoundText.marked(s.text, s.words), colour: .orange, way: .lifts) { left = true }.frame(width: 440)); w.orderFrontRegardless(); w.displayIfNeeded()
        func find(_ v: NSView) -> FoundView? { (v as? FoundView) ?? v.subviews.lazy.compactMap(find).first }
        let v = try #require(w.contentView.flatMap(find)); #expect(v.isMoving && !left && v.hitTest(.init(x: 5, y: 5)) == nil)
        var stood = false; for _ in 0..<6000 where !left { try await Task.sleep(for: .milliseconds(5)); if !v.isMoving, !left { stood = true } }; #expect(stood && left)
        try await Task.sleep(for: .seconds(0.6)); #expect(!v.isMoving)
    }
}
@Suite(.serialized) @MainActor struct ReviewMomentTests {
    private func review(_ answers: [String?], id: String = "r1", daysAgo: Double = 1) -> ReviewsPicture.Review {
        let now = Date(), f = answers.enumerated().map { ReviewsPicture.Finding(id: "f\($0)", claim: "c", suggestion: nil, chats: [], limits: [], macs: [], answer: $1) }
        return .init(id: id, title: "t", under: "", when: "", by: .claude, period: "", summary: nil, findings: f, open: f.count { $0.answer == nil }, at: now.addingTimeInterval(-daysAgo * 86400), from: now, to: now)
    }
    private func stage(quiet: Bool = false, _ d: UserDefaults? = nil) -> MomentStage { MomentStage(defaults: d, quiet: { quiet }) }
    private func open(_ r: ReviewsPicture.Review) -> [String] { r.findings.filter { $0.answer == nil }.map(\.id) }

    @Test func aNewReviewIsReadOnce() throws {
        let name = "moments-back-tests-\(UUID().uuidString)", d = try #require(UserDefaults(suiteName: name)); defer { d.removePersistentDomain(forName: name) }
        let r = review([nil, "agreed", nil, nil]), m = ReviewMoment(stage: stage(d)); m.opened(r, seen: true, lines: 4)
        #expect(m.act == .reads(3) && m.plays && m.hasPlace && m.order == ["f0": 0, "f2": 1, "f3": 2] && m.phase == .waits && !m.isStill)
        m.stop(); #expect(m.isStill && !m.plays && m.phase == .rest && m.act == .reads(3))
        // Later visits, also after a restart: he is not there.
        for s in [stage(d), stage(d)] { let n = ReviewMoment(stage: s); n.opened(r, seen: true, lines: 4); #expect(n.act == nil && n.isStill && n.order.isEmpty && !n.hasPlace) }
    }
    private func stage(_ d: UserDefaults) -> MomentStage { stage(quiet: false, d) }
    @Test func onlyAReviewThatIsNewOpenAndSeen() {
        func plays(_ r: ReviewsPicture.Review, seen: Bool = true, _ s: MomentStage?) -> Bool { let m = ReviewMoment(stage: s); m.opened(r, seen: seen, lines: 4); defer { m.stop() }; return m.act != nil }
        #expect(plays(review([nil]), stage())); #expect(!plays(review([nil], daysAgo: 7.1), stage())); #expect(!plays(review(["done", "agreed"]), stage())); #expect(!plays(review([]), stage())); #expect(!plays(review([nil]), nil))
        let s = stage(); #expect(!plays(review([nil]), seen: false, s)); #expect(!s.wasTold(.reviewRead, "r1")); #expect(plays(review([nil]), s))
        let t = stage(); _ = t.begin(.found, seen: true); #expect(!plays(review([nil]), t) && !t.wasTold(.reviewRead, "r1"))
    }
    @Test func quietItIsAllThereAtOnce() {
        let s = stage(quiet: true), m = ReviewMoment(stage: s); m.opened(review([nil, nil]), seen: true, lines: 4); #expect(m.act == .reads(2) && !m.plays && m.isStill && m.order.isEmpty && s.wasTold(.reviewRead, "r1"))
        let n = ReviewMoment(stage: s); n.opened(review([nil, nil]), seen: true, lines: 4); #expect(n.act == nil)
    }
    /// At most six, and no more than stand in the window, in the order of reading, the last two together. The last is whole at 600 ms.
    @Test func theFindingsComeInTheOrderOfReading() {
        let nine = review(Array(repeating: nil, count: 9)), m = ReviewMoment(stage: stage()); m.opened(nine, seen: true, lines: 6); #expect(m.order.count == 6 && m.order["f5"] == 5 && m.order["f6"] == nil && m.act == .reads(6)); m.stop()
        let n = ReviewMoment(stage: stage()); n.opened(nine, seen: true, lines: 4); #expect(n.order.count == 4 && n.act == .reads(4)); n.stop()
        #expect((0..<6).map { Int((ComesToRead.wait($0) * 10).rounded()) } == [0, 1, 2, 3, 4, 4] && ComesToRead.wait(5) + ComesToRead.seconds < Moment.reviewRead.seconds)
        // It can be clicked from the first frame, and an interruption makes it whole wherever it is.
        #expect(Coming(p: 0, isWhole: false).ink > 0 && Coming(p: 0, isWhole: false).ink < 0.01 && Coming(p: 0.3, isWhole: false).ink == 0.3 && Coming(p: 0.3, isWhole: true).ink == 1)
    }
    private func soon(_ f: () -> Bool) async throws -> Bool { for _ in 0..<6000 where !f() { try await Task.sleep(for: .milliseconds(5)) }; return f() }
    @Test func itEndsByItself() async throws {
        let m = ReviewMoment(stage: stage()); m.opened(review([nil, nil]), seen: true, lines: 4); #expect(try await soon { m.phase == .comes })
        for _ in 0..<3000 where !m.isStill { try await Task.sleep(for: .milliseconds(10)) }; #expect(m.isStill && m.plays && m.act == .reads(2))
    }
    /// A review that was opened before, with one finding left, and the answer given here.
    private func nearlyDone(_ s: MomentStage, _ r: ReviewsPicture.Review, asked: Bool = true) -> ReviewMoment { let m = ReviewMoment(stage: s); _ = s.begin(.reviewRead, seen: true, once: r.id); s.end(); m.opened(r, seen: true, lines: 4); if asked { m.asked(open(r).map { ReviewMoment.row(r.id, $0) }) }; return m }

    @Test func heIsGladWhenTheLastAnswerIsKept() async throws {
        let s = stage(), a = review(["agreed", nil]), b = review(["agreed", "done"]), m = nearlyDone(s, a); #expect(m.act == nil)
        m.changed(b, from: open(a), to: open(b), seen: true); #expect(m.tick == "f1" && !m.isDrawn && !m.isStill); #expect(try await soon { m.isDrawn }); #expect(m.act == .wellDone && m.plays)
        // Taken back half way: his eyes open and the tick is whole. Given again: nothing.
        m.changed(a, from: [], to: open(a), seen: true); #expect(m.isStill && !m.plays && m.tick == nil && m.act == .wellDone)
        m.changed(b, from: open(a), to: [], seen: true); #expect(m.isStill && m.tick == nil && !m.plays)
        let n = nearlyDone(s, a); n.changed(b, from: open(a), to: [], seen: true); #expect(n.isStill && n.act == nil)       // told once for this review
    }
    @Test func notForAnAnswerFromElsewhereOrAReviewOfOne() {
        let a = review(["agreed", nil]), b = review(["agreed", "done"])
        let far = nearlyDone(stage(), a, asked: false); far.changed(b, from: ["f1"], to: [], seen: true); #expect(far.act == nil && far.isStill)
        let one = nearlyDone(stage(), review([nil])); one.changed(review(["done"]), from: ["f0"], to: [], seen: true); #expect(one.act == nil && one.isStill)
        let more = nearlyDone(stage(), review([nil, nil])); more.changed(a, from: ["f0", "f1"], to: ["f1"], seen: true); #expect(more.act == nil && more.isStill)
        let done = ReviewMoment(stage: stage()); done.opened(b, seen: true, lines: 4); done.asked([ReviewMoment.row("r1", "f1")]); done.changed(a, from: [], to: ["f1"], seen: true); done.changed(b, from: ["f1"], to: [], seen: true); #expect(done.act == nil && done.isStill)
        let q = nearlyDone(stage(quiet: true), a); q.changed(b, from: ["f1"], to: [], seen: true); #expect(q.act == .wellDone && !q.plays && q.isStill && q.tick == nil)
    }
}
