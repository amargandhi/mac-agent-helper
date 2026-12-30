import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What History says in words: the head, the foot, the first prompt and the last reply of a chat.
@MainActor @Suite struct HistoryWordsTests {
    private let now = Date(timeIntervalSince1970: 1_798_300_000)

    @Test func aChatWithoutATitleHasItsAppAndTime() {
        var f = RunFact(mac: "pro", run: "a", provider: .codex); f.app = "Codex exec"; f.project = "Website"; f.started = now
        let l = ChatLine(f, title: nil, names: .init(), now: now); #expect(l.isUntitled && l.title.contains("Codex") && l.title.contains(where: \.isNumber) && !l.title.contains("Website"))
    }
    @Test func aChatBeginsAndEndsInItsOwnWords() throws {
        let c = DashPreview.run.store(at: now).chats, w = try #require(c.said); #expect(w.first?.isEmpty == false && w.last?.isEmpty == false)
        // Those of one chat are never shown with another.
        let other = try #require(c.rows.first { $0.id != c.detail?.id && !$0.isSub && $0.id.hasPrefix("pro/") && $0.fold.isEmpty }); c.choose([other.id]); #expect(c.said != w)
    }
    @Test func whatFitsIsWholeAndWhatDoesNotEndsAtAWord() {
        let long = "One review of three pages with several findings that go on for quite a while, longer than two short lines can ever hold in a card."
        #expect(FitLines.cut("Two words", lines: 2, width: 300) == "Two words" && FitLines.cut(long, lines: 2, width: 0) == long)
        let cut = FitLines.cut(long, lines: 2, width: 300), part = String(cut.dropLast()); #expect(cut.hasSuffix("…") && long.hasPrefix(part) && long.dropFirst(part.count).first.map { !$0.isLetter } == true && part.count > 60)
        let one = FitLines.cut(String(repeating: "x", count: 900), lines: 2, width: 300); #expect(one.hasSuffix("…") && one.count > 20 && one.count < 200)
        // Languages without spaces have words too.
        let zh = String(repeating: "请仔细检查时间线和设置窗口的颜色并告诉我结果", count: 6), c = FitLines.cut(zh, lines: 2, width: 300); #expect(c.hasSuffix("…") && c.count > 30 && c.count < zh.count)
    }
    @Test func nothingFoundHasNoGraphAndNoDashes() {
        let c = DashPreview.noMatch.store(at: now).chats; #expect(c.projects.allSatisfy { c.tokens(of: $0) != 0 })
    }
    @Test func theFootSaysOneThing() {
        let f = DashPreview.agents.store(at: now).chats.foot; #expect(!f.words.localizedCaseInsensitiveContains("sub-agent"))
    }
    @Test func theFilmsHaveHistoryAndAChat() { let n = ReplayScene.all.map(\.name); #expect(n.contains("history") && n.contains("chat")) }
}
