import SwiftUI
import HelperCore

/// The chats an answer rests on: icon, title, what came of it, tokens and when. A press opens the chat, and Back returns here.
struct LookChats: View {
    let store: DashStore, ids: [String]
    var body: some View {
        let look = store.look, waits = ids.contains { look.lines[$0] == nil && !look.isMissing($0) }, all = ids.compactMap { look.lines[$0] }
        VStack(alignment: .leading, spacing: 0) {
            if waits, all.isEmpty { ForEach(0..<min(3, ids.count), id: \.self) { _ in RowShape() } }
            else { ForEach(all) { l in LookChatRow(line: l, project: l.chat.project.map { (ChatClean.project($0), store.model.tones[$0]) }) { store.showChat(l.id) } } }
        }
        .task(id: ids) { await look.want(ids) }
    }
}
enum ChatClean { static func project(_ s: String) -> String { HelperCore.Text.safe(s, max: 60) } }
struct LookChatRow: View {
    let line: LookLine, project: (name: String, ink: Color)?, open: () -> Void
    @State private var width: CGFloat = 700
    var body: some View {
        let c = line.chat, isWide = width >= 620
        TileButton(action: open) {
            HStack(spacing: 10) {
                ChatIcon(brands: c.brands, size: 20)
                Text(c.title).font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(c.isUntitled ? PanelLook.quiet : .primary)
                Spacer(minLength: 12)
                if isWide, let project { HStack(spacing: 6) { Circle().fill(project.ink).frame(width: 7, height: 7); Text(project.name).lineLimit(1) }.foregroundStyle(PanelLook.quiet).frame(width: 130, alignment: .leading) }
                Text(LookWords.outcome(line.outcome)).foregroundStyle(PanelLook.quiet).lineLimit(1).frame(width: isWide ? 132 : nil, alignment: .leading)
                Text(c.count < 0 ? ChatWords.dash : c.tokens).monospacedDigit().lineLimit(1).frame(width: 52, alignment: .trailing)
                Text(c.when).monospacedDigit().foregroundStyle(PanelLook.quiet).lineLimit(1).frame(width: 74, alignment: .trailing)
            }
            .frame(height: 34)
        }
        .accessibilityElement(children: .combine).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
