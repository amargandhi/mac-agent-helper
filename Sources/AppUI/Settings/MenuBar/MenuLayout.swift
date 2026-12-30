import Foundation
import HelperCore

/// The parts of the panel that can be placed.
enum MenuPart: String, CaseIterable, Identifiable {
    case accounts = "usage", agents, macs, history, today, storage, backups, awake, vpn, sync
    var id: String { rawValue }
    var section: CataloguePanel.Section { .init(rawValue: rawValue)! }
    var isSwitch: Bool { self == .awake || self == .vpn || self == .sync }
    static func group(of p: MenuPart) -> [MenuPart] { offered.filter { $0.isSwitch == p.isSwitch } }
    /// The lines of the page. By Mac, one line stands for the Macs and the accounts under them. The History line says when chats were saved, so the older line for that is only offered to somebody who has it.
    static func sections(isByMac: Bool, in all: [CataloguePanel.Section]) -> [MenuPart] { allCases.filter { !$0.isSwitch && !(isByMac && ($0 == .accounts || $0 == .agents)) && ($0 != .backups || all.contains(.backups)) } }
    static var offered: [MenuPart] { allCases.filter { $0 != .vpn || VPNFileKind.shown } }
}
enum MenuLayout {
    /// The graph in an open account. "Graphs" is the first card of the page, and another thing.
    static let openGraph = SettingsWords.graphsDetail.trimmingCharacters(in: [".", "。"])
    /// The lines in the order they are shown, with the ones that are off under the ones that are on.
    static func order(of group: [MenuPart], in all: [CataloguePanel.Section]) -> [MenuPart] { all.compactMap { s in group.first { $0.section == s } } + group.filter { !all.contains($0.section) } }

    /// A new place among its own kind. Everything this page does not show stays where it is.
    static func moving(_ p: MenuPart, to index: Int, in kept: [CataloguePanel.Section], isByMac: Bool = false) -> [CataloguePanel.Section] {
        if isByMac {      // the accounts and agents go where their Macs go
            let one = joined(kept); return moving(p, to: index, in: one).flatMap { $0 == .macs ? kept.filter { [.usage, .agents, .macs].contains($0) } : [$0] }
        }
        let all = kept, mine = Set(MenuPart.group(of: p).map(\.section)); var order = all.filter(mine.contains)
        guard let from = order.firstIndex(of: p.section) else { return all }
        order.remove(at: from); order.insert(p.section, at: min(max(0, index), order.count))
        var next = order.makeIterator(); return all.map { mine.contains($0) ? next.next()! : $0 }
    }
    /// The Macs, their accounts and their agents as the one part they are by Mac, where the panel draws them.
    static func joined(_ all: [CataloguePanel.Section]) -> [CataloguePanel.Section] {
        guard let i = all.firstIndex(where: { $0 == .usage || $0 == .macs }) else { return all }
        return all.enumerated().compactMap { $0.offset == i ? .macs : [.usage, .agents, .macs].contains($0.element) ? nil : $0.element }
    }
    static func setting(_ s: CataloguePanel.Section, on: Bool, in all: [CataloguePanel.Section]) -> [CataloguePanel.Section] { on == all.contains(s) ? all : on ? all + [s] : all.filter { $0 != s } }
}
extension SettingsWords {
    static let arrangement = say("Settings.arrangement"), byMacDetail = say("Settings.byMacDetail"), byAccountDetail = say("Settings.byAccountDetail.agents"), oneMacNote = say("Settings.oneMacNote")
    static let spacing = say("Settings.spacing"), comfortable = say("Settings.comfortable"), compact = say("Settings.compact"), preview = say("Settings.preview"), previewSpoken = say("Settings.previewSpoken")
    static let shows = say("Settings.shows"), needsYou = say("Settings.needsYou"), whenNeeded = say("Settings.whenNeeded"), graphs = say("Settings.graphs"), graphsDetail = say("Settings.graphsDetail")
    static let macsAndAccounts = say("Settings.macsAndAccounts"), macsAndAccountsDetail = say("Settings.macsAndAccountsDetail"), agentsInMac = say("Settings.agentsInMac"), agentsInMacDetail = say("Settings.agentsInMacDetail")
    static let extrasNote = VPNFileKind.shown ? say("Settings.extrasNote") : say("Settings.extrasNote.keepAwakeAlsoShows"), restore = say("Settings.restore")
    static let limitsShown = say("Settings.limitsShown"), limitUsed = say("Settings.limitUsed"), limitLeft = say("Settings.limitLeft")
    static func part(_ p: MenuPart) -> String { switch p { case .accounts: say("Settings.part.accounts"); case .agents: PanelWords.agents; case .macs: PanelWords.macs; case .history: PanelWords.history; case .today: PanelWords.today; case .storage: PanelWords.storage; case .backups: PanelWords.backup; case .awake: PanelWords.keepAwake; case .vpn: PanelWords.vpn; case .sync: PanelWords.sync } }
    static func partDetail(_ p: MenuPart) -> String { switch p { case .accounts: say("Settings.partDetail.accounts"); case .agents: say("Settings.partDetail.agents"); case .macs: say("Settings.partDetail.macs"); case .history: say("Settings.partDetail.history"); case .today: say("Settings.partDetail.today"); case .storage: say("Settings.partDetail.storage"); case .backups: say("Settings.partDetail.backups"); case .awake: say("Settings.partDetail.awake"); case .vpn: say("Settings.partDetail.vpn"); case .sync: say("Settings.partDetail.sync") } }
    static let moveUp = say("Settings.moveUp"), moveDown = say("Settings.moveDown"), move = say("Settings.move")
    static func movedTo(_ t: String, _ i: Int, _ n: Int) -> String { say("Settings.movedTo", t, i, n) }
    static let celebrate = say("Settings.celebrateResets"), celebrateDetail = say("Settings.celebrateResets.detail")
    static let order = say("Settings.order")
    static func order(_ s: PanelChart.Sort) -> String { switch s { case .own: say("Settings.order.own"); case .closest: say("Settings.order.closest"); case .reset: say("Settings.order.reset") } }
    static let inEachList = say("Settings.inEachList"), rowsShown = say("Settings.rowsShown"), allRows = say("Settings.allRows"), onlyNeeded = say("Settings.onlyNeeded"), opened = say("Settings.opened"), closed = say("Settings.closed"), hiddenStillCounts = say("Settings.hiddenStillCounts")
    static func onlyNeededDetail(_ l: CataloguePanel.List) -> String { switch l { case .usage: say("Settings.onlyNeededDetail.usage"); case .agents: say("Settings.onlyNeededDetail.agents"); case .macs: say("Settings.onlyNeededDetail.macs") } }
    static func listLine(rows: Int?, needed: Bool, hidden: Int) -> String { join(rows.map { say("Settings.listLine", $0) } ?? say("Settings.listLine.allRows"), needed ? say("Settings.listLine.whenNeeded") : nil, hidden > 0 ? say("Settings.listLine.hidden", hidden) : nil) }
    static func mark(_ m: MenuMark) -> String { switch m { case .working: say("Settings.mark.working"); case .idle: say("Settings.mark.idle"); case .attention: say("Settings.mark.attention"); case .unknown: say("Settings.mark.unknown") } }
    static let iconMissing = say("Settings.iconMissing"), iconMissingHelp = say("Settings.iconMissingHelp", app)
}
