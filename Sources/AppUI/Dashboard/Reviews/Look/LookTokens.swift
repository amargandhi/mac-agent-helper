import SwiftUI
import HelperCore

/// Where the tokens went and what came of it: all of them as one wide bar, then the same for each project on one scale.
struct LookTokens: View {
    let store: DashStore, picture: LookPicture
    @State private var lit: LookOutcome?
    var body: some View {
        let p = picture, whole = p.whole(tokens: true), sum = whole.reduce(0) { $0 + $1.amount }
        LookFrame(store) {
            LookFigure(value: p.tokens.map(Figures.tokens) ?? ChatWords.dash, title: DashWords.tokens, detail: [DashWords.chats(p.chats), p.dates], note: LookWords.whole)
            LookEnds(picture: p, parts: p.parts, lit: $lit) { $0.tokens.map(Figures.tokens) ?? ChatWords.dash }
        } picture: {
            if sum > 0 {
                VStack(alignment: .leading, spacing: 12) {
                    LookTitle(p.tokensDone.map { LookWords.tokensDone(DashWords.share($0)) } ?? LookWords.cameOfIt)
                    LookBar(slices: whole, of: sum, height: 34, lit: lit)
                }
                .accessibilityElement(children: .combine).accessibilityValue(p.parts.map { "\(LookWords.outcome($0.outcome)) \($0.tokens.map(Figures.tokens) ?? ChatWords.notKnown)" }.joined(separator: ", ")).padding(.bottom, 10)
            }
            LookTitle(LookWords.byProject)
            LookProjects(store: store, picture: p, lit: lit, byTokens: true)
        }
        LookBehind(store: store, ids: p.chats(of: lit, byTokens: true), lit: lit, count: lit == nil ? nil : p.parts.first { $0.outcome == lit }?.chats)
    }
}
