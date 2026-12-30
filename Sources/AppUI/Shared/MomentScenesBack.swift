import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Found it, he reads it with you, all answered.
extension MomentScenes {
    static func back(_ s: MotionStage) -> [Scene] {
        [("found", AnyView(Found(s: s)), [(1, 1.8), (2, 0.5), (3, 1.7), (4, 0.3), (5, 1.6)]),
         ("found-still", AnyView(Found(s: s, isQuiet: true)), [(1, 1.7)]),
         ("found-words", AnyView(FoundIn(s: s)), [(1, 1.7), (2, 0.4)]),
         ("review-read", AnyView(Review(s: s)), [(1, 1.9)]),
         ("review-wide", AnyView(Review(s: s, width: 1180)), [(1, 1.9)]),
         ("review-stopped", AnyView(Review(s: s)), [(1, 0.3), (9, 0.6)]),
         ("review-still", AnyView(Review(s: s, isQuiet: true)), [(1, 0.6)]),
         ("review-answered", AnyView(Review(s: s)), [(1, 1.9), (4, 0.6), (2, 1.5), (3, 0.8)]),
         ("review-last", AnyView(Review(s: s, isOld: true)), [(1, 0.4), (2, 1.5), (3, 0.8)]),
         ("review-back", AnyView(Review(s: s, isOld: true)), [(1, 0.4), (2, 0.55), (3, 0.9)])]
    }
    /// Results arrive, the second is clicked, the first is clicked half way, and the arrow keys go down.
    private struct Found: View { let s: MotionStage; var isQuiet = false
        @State private var store = DashPreview.messages.store
        @State private var play: FoundPlay?
        var body: some View {
            ZStack { if s.step > 0, let play { HitsList(store: store, chats: store.chats, found: play) } }.frame(width: 640, height: 190)
                .onAppear { let q = isQuiet; play = FoundPlay(stage: MomentStage(defaults: nil, quiet: { q }), quiet: { q }) }
                .onChange(of: s.step) { _, n in
                    guard let play, let h = store.history.hits else { return }
                    switch n {
                    case 1: FoundPlay.last = nil; play.arrived(store.history, seen: true)
                    case 2, 3: let x = h[n == 2 ? 1 : 0]; play.clicked(x.id, seen: true); store.open(hit: x)
                    case 4: play.stepped(to: h[1].id); store.open(hit: h[1])
                    case 5: play.stepped(to: h[0].id); store.open(hit: h[0])
                    default: break
                    }
                }
        } }
    static let samples: [(text: String, words: String)] = [
        ("“The build stops at signing. There is no signing certificate in the keychain of a session over SSH, so I left that step out.”", "signing certificate"),
        ("“这台电脑的签名证书已经过期，所以构建停在签名这一步。请先更新证书，再重新开始构建。”", "签名 证书"),
        ("“署名の証明書がキーチェーンにありません。ビルドは署名の手順で止まりました。”", "署名 キーチェーン"),
        ("“Le café fermé a gardé la clé, et le Café d’à côté aussi.”", "cafe cle"),
        ("“The longest name in this folder is averyveryverylongnameofafilethatnobodywouldevertypebyhandandthatdoesnotfitinoneline.mov, and it is fine.”", "averyveryverylongnameofafilethatnobodywouldevertypebyhandandthatdoesnotfitinoneline"),
        ("“Nothing here has the words.”", "keychain")]
    private struct FoundIn: View { let s: MotionStage
        var body: some View {
            VStack(alignment: .leading, spacing: 14) { ForEach(Array(MomentScenes.samples.enumerated()), id: \.offset) { i, x in
                let t = FoundText.marked(x.text, x.words)
                ZStack(alignment: .topLeading) { if s.step == 1 { FoundWords(text: t, colour: ProviderInk.color([Provider.claude, .codex, .antigravity][i % 3]), way: .lifts) {}.transition(.identity) }
                    Text(t).font(.system(size: 13)).lineLimit(3).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true) }
            } }.padding(20).frame(width: 420, alignment: .leading)
        } }
    /// A review with five findings, on the real page. 4 answers all but one, 2 the last one, 3 takes that back, 9 presses a key.
    private struct Review: View { let s: MotionStage; var width: CGFloat = 860, isOld = false, isQuiet = false
        @State private var store = DashPreview.reviews.store
        @State private var stage: MomentStage?
        var body: some View {
            ZStack { if s.step > 0, let stage { ReviewsPage(store: store).environment(\.filmStage, stage) } }.frame(width: width, height: 720)
                .onAppear { let q = isQuiet, m = MomentStage(defaults: nil, quiet: { q }); if isOld { _ = m.begin(.reviewRead, seen: true, once: "film"); m.end() }; stage = m; store.reviews.keep([MomentScenes.review(isOld ? 4 : 0)]) }
                .onChange(of: s.step) { _, n in switch n {
                    case 2: store.reviews.keep([MomentScenes.review(5)])
                    case 3, 4: store.reviews.keep([MomentScenes.review(4)])
                    case 9: if let w = NSApp.windows.last(where: { $0.isVisible }), let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 113) { NSApp.postEvent(e, atStart: true) }
                    default: if n == 1, s.step == 1, !isOld { store.reviews.keep([MomentScenes.review(0)]) } } }
        } }
    static func review(_ answered: Int) -> SavedReview {
        let now = Date(); var a = ChatPreview.reviews(now)[0]; a.id = "film"
        a.findings = [a.findings[0], a.findings[1], a.findings[2], .init(id: "f4", claim: "Two chats about the same export ran side by side on the Studio and the mini.", suggestion: "Ask one agent to look for work that is under way first.", evidence: ["mac:mini"]), .init(id: "f5", claim: "The longest chat of the week read the same 40 files eleven times.", suggestion: "Start a new chat when the subject changes.", evidence: [])]
        for i in a.findings.indices { a.findings[i].answer = i < answered ? ["agreed", "done"][i % 2] : nil }; return a
    }
}
