import SwiftUI
import HelperCore

/// One agent at work: what it is on, where, and for how long. A click opens the app holding it on this Mac, or else the window.
struct PanelAgentRow: View {
    let store: PanelStore, agent: PanelPicture.Agent; var isNested = false      // under its Mac, which is then not said again
    var body: some View {
        PanelListRow(store: store, stop: .agent(agent.id), name: agent.name, spoken: PanelWords.join([agent.name, isNested ? nil : agent.mac, agent.word]), font: PanelLook.innerName, isAmongOpeners: isNested) {
            ChatIcon(brands: agent.brands, size: PanelLook.smallIcon)
        } under: {} end: {
            // Only when the row is full does the Mac's name give way. What the agent does is always whole.
            HStack(spacing: 0) { if !isNested, !agent.mac.isEmpty { Text(agent.mac).frame(minWidth: Self.macWidth(agent, in: store.width), alignment: .trailing); Text(verbatim: " · ").fixedSize() }; Text(agent.word).fixedSize().layoutPriority(1) }.font(PanelLook.second).foregroundStyle(agent.state == .waiting ? Look.warnText : PanelLook.quiet).monospacedDigit().lineLimit(1)
        }
        .padding(.leading, isNested ? 30 : 0).help(agent.help)
    }
    /// The room of the Mac's name in a panel this wide: all of it, or what the agent's name and its time leave, and never less than a short name needs. A row left to itself gives each side a share and cuts "Pro" beside empty room.
    static func macWidth(_ a: PanelPicture.Agent, in width: CGFloat) -> CGFloat {
        let row = width - 2 * (PanelLook.inset + 2 + 8) - 34 - 16      // the insets, the icon with its gap, and the gaps on both sides of the free room
        return min(ChartType.width(a.mac), max(64, row - ChartType.width(a.name, size: 13) - ChartType.width(" · " + a.word) - 2))
    }
}
