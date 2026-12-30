import SwiftUI
import HelperCore

/// One Mac: Apple's picture of it, its name, whether it is ready for agents, and what works there. Why it is not stands under its name in a few words, and in full in the tooltip.
struct PanelMacRow: View {
    let store: PanelStore, mac: PanelPicture.Mac; var work = ""
    /// Those that work there, on a line of their own that says what they are.
    var agents: [PanelPicture.Agent] = []
    /// By Mac it opens in place. In a list of Macs alone it leads to the window. Nil: that.
    var isOpen: Bool?
    /// The accounts folded away under it, by name: what can be worked with there.
    var accounts: [PanelPicture.Account] = []
    /// None of them can be used now, until this limit starts again.
    var stop: PanelPicture.Meter?
    /// Behind the name, or before the work when the name takes the line for itself.
    private var mine: String? { mac.isMine ? GraphWords.thisMac : nil }
    private var isShort: Bool { mac.title.count < 20 }
    var body: some View {
        let under = isShort ? "" : mine ?? "", hasWork = !agents.isEmpty
        PanelListRow(store: store, stop: .mac(mac.id), name: mac.title, spoken: PanelWords.join([mac.title, mine, mac.word, mac.space == nil ? nil : mac.space == .away ? mac.why : mac.reason ?? mac.why, work.isEmpty ? nil : PanelWords.agentsAre(work), PanelWords.list(accounts.map(\.name))]), renames: ("mac", mac.id), tag: isShort ? mine : nil, lines: 3, opens: isOpen.map { .init(isOpen: $0, isMarked: true) }) {
            MacPicture(code: mac.code, symbol: mac.symbol, size: 28).frame(height: 20).away(mac.steps == nil)
        } under: {
            // It stays while the row is open: it says why nothing can start there, and no row under it does.
            if let why = mac.why { Text(why).lineLimit(1).truncationMode(.tail).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 2) }
            // While it is open its agents and accounts are rows of their own, and nothing is said twice.
            if !under.isEmpty || hasWork || !accounts.isEmpty {
                Unfolds(isOpen: isOpen != true || !isShort && mac.isMine, soft: 6) {
                    // Two lines, each under its own word: an agent and an account can have the same icon, and are not the same thing.
                    VStack(alignment: .leading, spacing: 3) {
                        let working = hasWork && isOpen != true
                        if working { HStack(spacing: 8) { if !under.isEmpty { Text(under).lineLimit(1).fixedSize() }; MacAgents(agents: agents); Spacer(minLength: 0) } }
                        if !accounts.isEmpty || !working, !under.isEmpty || !accounts.isEmpty {
                            HStack(spacing: 8) {
                                if !working, !under.isEmpty { Text(under).lineLimit(1).fixedSize() }
                                if !accounts.isEmpty { FoldedAccounts(accounts: accounts).layoutPriority(1).away(stop == nil && mac.steps == nil) }
                                Spacer(minLength: 0)
                                if let stop { HStack(spacing: 6) { Text(PanelWords.usedUp); if let t = stop.until { ResetTime(t) } }.foregroundStyle(Color.primary).monospacedDigit().fixedSize().layoutPriority(2) }
                            }
                        }
                    }
                }
                .transition(.second)
            }
        } end: {
            RoomMark(mac: mac)
        }
        .help([mac.reason ?? "", PanelWords.list(accounts.map(\.name))].filter { !$0.isEmpty }.joined(separator: "\n")).asksMenu { PanelMenus.mac(store, mac.id) }
    }
}
/// The agents on a Mac, under their own word so that nobody takes them for its accounts: two by name, and how many more.
struct MacAgents: View {
    let agents: [PanelPicture.Agent]
    var body: some View {
        var seen = Set<String>(); let all = agents.filter { seen.insert($0.name).inserted }
        ViewThatFits(in: .horizontal) { names(all, 2); names(all, 1); names(all, 1, isCut: true) }.lineLimit(1)
    }
    private static func more(_ n: Int) -> String { "+" + Figures.number(n) }
    func names(_ all: [PanelPicture.Agent], _ most: Int, isCut: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(PanelWords.agents).fontWeight(.medium).fixedSize()
            // The mark of a second maker stands three points out over its icon, and the name keeps clear of it.
            ForEach(all.prefix(most)) { a in HStack(spacing: 4) { ChatIcon(brands: a.brands, size: 12).padding(.trailing, a.brands.owner == nil ? 0 : 3); Text(a.name).fixedSize(horizontal: !isCut, vertical: false) } }
            if agents.count > min(most, all.count) { Text(verbatim: Self.more(agents.count - min(most, all.count))).monospacedDigit().fixedSize() }
        }
    }
}
/// Whether agents can work on this Mac now: a word, and a shape that says the same in black and white. Over them all stands the question once, as the heading.
/// An answer is as strong as the figures of the accounts, so it is what the eye finds first in the row. Only where there is none, or the Mac is away, is it quiet.
struct RoomMark: View {
    let mac: PanelPicture.Mac
    static func symbol(_ s: PanelPicture.Mac.Space) -> String { switch s { case .room: "checkmark.circle.fill"; case .limited: "circle.lefthalf.filled"; case .full: "minus.circle"; case .noNetwork: "wifi.slash"; case .away: "antenna.radiowaves.left.and.right.slash"; case .unknown: Symbols.unknown } }
    static func isAnswer(_ s: PanelPicture.Mac.Space) -> Bool { s == .room || s == .limited || s == .full || s == .noNetwork }
    var body: some View {
        if let s = mac.space {
            let isAnswer = Self.isAnswer(s)
            HStack(spacing: 5) {
                Text(mac.word ?? PanelWords.unknown).font(isAnswer ? PanelLook.innerName : PanelLook.second).monospacedDigit().lineLimit(1).fixedSize()
                Image(systemName: Self.symbol(s)).font(.system(size: isAnswer ? 13 : 11, weight: .medium)).frame(width: 14)
                    .foregroundStyle(s == .room ? AnyShapeStyle(Hue.mac.solid) : isAnswer ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet))
            }
            .foregroundStyle(isAnswer ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet))
        }
    }
}
/// The accounts of a Mac that is folded, under their own word: two by name with their maker's icon, and how many more. Those that can be used come first, and one that is all used is pale, as its own row is.
private struct FoldedAccounts: View {
    let accounts: [PanelPicture.Account]
    var body: some View {
        let all = accounts.enumerated().sorted { ($0.element.stop == nil ? 0 : 1, $0.offset) < ($1.element.stop == nil ? 0 : 1, $1.offset) }.map(\.element)
        ViewThatFits(in: .horizontal) { names(all, 2); if all.count > 1 { names(all, 1) }; names(all, 1, isCut: true) }.lineLimit(1)
    }
    private func names(_ all: [PanelPicture.Account], _ most: Int, isCut: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(PanelWords.accounts).fontWeight(.medium).fixedSize()
            ForEach(all.prefix(most)) { a in HStack(spacing: 4) { ProviderIcon(provider: a.provider, size: 12); Text(a.name).fixedSize(horizontal: !isCut, vertical: false) }.opacity(a.stop == nil ? 1 : 0.55) }
            if all.count > most { Text(verbatim: "+" + Figures.number(all.count - most)).monospacedDigit().fixedSize() }
        }
    }
}
/// Storage or backups, for owners who add them. Opens their settings.
struct PanelLineRow: View {
    let store: PanelStore, stop: PanelStop, line: PanelPicture.Line
    @Environment(\.panelSizes) private var sizes
    var body: some View {
        PanelRow(store: store, stop: stop) {
            HStack(spacing: PanelLook.iconGap) {
                Image(part: line.part).foregroundStyle(PanelLook.quiet).frame(width: PanelLook.icon).accessibilityHidden(true)
                Text(line.title).lineLimit(1); Spacer(minLength: 10)
                Text(line.word).font(PanelLook.second).foregroundStyle(line.level == .calm ? .primary : PanelLook.text(line.level)).monospacedDigit().lineLimit(1).layoutPriority(1)
            }
            .padding(.horizontal, PanelLook.pad).frame(maxWidth: .infinity, minHeight: sizes.row, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
