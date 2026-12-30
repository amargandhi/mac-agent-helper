import SwiftUI
import HelperCore

/// Which chats went round in circles: each with a line that has a loop for every sign, and the signs in words. No score, only what the record says.
struct LookCircles: View {
    let store: DashStore, picture: LookPicture
    static let most = 6
    @State private var isWhole = false
    var body: some View {
        let p = picture, isCalm = p.circlesTotal == 0
        LookFrame(store) {
            LookFigure(value: Figures.number(p.circlesTotal), title: LookWords.circles, detail: [DashWords.chats(p.chats), p.dates], isGlad: isCalm)
            if p.circles.count == p.circlesTotal, !isCalm { LookSigns(chats: p.circles) }
        } picture: {
            if !isCalm {
                VStack(alignment: .leading, spacing: 2) { ForEach(p.circles.prefix(isWhole ? p.circles.count : Self.most)) { c in LookCircleRow(store: store, chat: c, isSmooth: false) } }
                if p.circles.count > Self.most, !isWhole { Button(say("Chats.more", p.circles.count - Self.most)) { isWhole = true }.buttonStyle(.link) }
            }
            if !p.smooth.isEmpty {
                LookTitle(LookWords.smooth).padding(.top, isCalm ? 0 : 14)
                VStack(alignment: .leading, spacing: 2) { ForEach(p.smooth.prefix(isCalm ? Self.most : 4)) { c in LookCircleRow(store: store, chat: c, isSmooth: true) } }
            }
        }
        .task(id: p.circles.map(\.id) + p.smooth.map(\.id)) { await store.look.want(p.circles.map(\.id) + p.smooth.map(\.id)) }
    }
}
/// In how many of them each sign was seen.
private struct LookSigns: View {
    let chats: [LookChat]
    static func kinds(_ all: [LookChat]) -> [(kind: LookSign.Kind, count: Int)] { LookSign.Kind.allCases.map { k in (k, all.count { $0.signs.contains { $0.kind == k } }) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 } }
    private static func name(_ k: LookSign.Kind) -> String { switch k { case .tools: say("Look.sign.tools.some"); case .prompts: say("Look.sign.prompts.many"); default: LookWords.sign(LookSign(k)) } }
    var body: some View {
        LazyVGrid(columns: LookEnds.columns, spacing: 0) { ForEach(Self.kinds(chats), id: \.kind) { k in HStack(spacing: 9) { Text(Self.name(k.kind)).lineLimit(1); Spacer(minLength: 8); Text(Figures.number(k.count)).fontWeight(.semibold) }.frame(height: 30).accessibilityElement(children: .combine) } }
    }
}
private struct LookCircleRow: View {
    let store: DashStore, chat: LookChat, isSmooth: Bool
    var body: some View {
        let c = chat, line = store.look.lines[c.id]?.chat, name = c.project.map(ChatClean.project), title = line?.title ?? name ?? ChatWords.chat
        let under = isSmooth ? PanelWords.join([name, c.activeSeconds.map { say("Look.worked", Figures.span($0)) }]) : ([name].compactMap(\.self) + c.signs.map(LookWords.sign)).map { $0.replacing(" ", with: "\u{a0}") }.joined(separator: "\u{a0}· ")
        TileButton { store.showChat(c.id) } label: {
            HStack(spacing: 14) {
                LookPath(loops: isSmooth ? 0 : LookSign.count(c.signs), ink: c.project.map { store.model.tones[$0] } ?? ProjectInk.others).frame(width: 76, height: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(under).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(c.tokens.map(Figures.tokens) ?? ChatWords.dash).monospacedDigit().foregroundStyle(PanelLook.quiet).fixedSize()
            }
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([title, name])).accessibilityValue(PanelWords.join([isSmooth ? nil : c.signs.map(LookWords.sign).joined(separator: ", "), c.tokens.map(PanelWords.tokens)])).accessibilityAddTraits(.isButton).accessibilityAction { store.showChat(c.id) }
    }
}
/// The way a chat went: straight on, or once round for each sign.
struct LookPath: View {
    let loops: Int, ink: Color
    var body: some View {
        ZStack {
            LoopLine(loops: min(5, loops)).stroke(ink, style: .init(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            GeometryReader { g in Circle().fill(ink).frame(width: 7, height: 7).position(x: g.size.width - 3.5, y: LoopLine.base(g.size.height, loops)) }
        }
        .accessibilityHidden(true)
    }
}
struct LoopLine: Shape {
    let loops: Int
    /// The loops stand on the line. Without any the line goes through the middle, level with the words.
    static func base(_ height: CGFloat, _ loops: Int) -> CGFloat { loops > 0 ? height - 5 : height / 2 }
    func path(in r: CGRect) -> Path {
        let y = r.minY + Self.base(r.height, loops), left = r.minX + 1.5, right = r.maxX - 4
        return Path { p in
            p.move(to: .init(x: left, y: y))
            if loops > 0 {
                let size = min(7.5, (r.height - 7) / 2), step = min(15, (right - left - 2 * size - 4) / CGFloat(loops)), from = left + (right - left - step * CGFloat(loops)) / 2, steps = 28 * loops
                for i in 0...steps { let a = CGFloat(i) / 28 * 2 * .pi; p.addLine(to: .init(x: from + step * a / (2 * .pi) + size * sin(a), y: y - size * (1 - cos(a)))) }
            }
            p.addLine(to: .init(x: right, y: y))
        }
    }
}
