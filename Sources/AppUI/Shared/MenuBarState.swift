import Foundation
import HelperCore

/// Everything the menu bar icon says, apart from how it is drawn. `MenuBarIcons` turns it into a picture.
public struct MenuBarState: Equatable, Sendable {
    public enum Work: String, Sendable, CaseIterable { case idle, work, unknown }
    /// `checking` before the first answer and when the last one is too old. `silent`: the helper did not answer. `unreadable`: it did, in a way this app cannot read.
    public enum Link: Sendable { case checking, live, silent, unreadable }
    /// The largest share of a limit in use, and whether some limits are not known.
    public struct Fullest: Equatable, Sendable { public var percent: Int, isUnderOne = false, period: String, isPartial: Bool }

    public var here = Work.unknown, elsewhere = Work.unknown
    /// The first thing that needs doing. One at most.
    public var action: Issue?
    public var link = Link.checking, icon = CataloguePanel.Icon.activity
    /// Agents at work. Nil while any Mac has no current reading, because the total would be wrong.
    public var count: Int?
    public var fullest: Fullest?

    /// One thing at a time, for all the Macs together: what needs the owner, then work, then what is not known, then rest. The words say which Mac.
    public var mark: MenuMark {
        switch link {
        case .silent, .unreadable: .attention       // the helper is the first thing in the order
        case .checking: .unknown
        case .live: action != nil ? .attention : icon == .alerts ? .idle : here == .work || elsewhere == .work ? .working : here == .unknown || elsewhere == .unknown ? .unknown : .idle
        }
    }
    /// A figure takes the place of the mark only when it is known and nothing needs the owner.
    public var drawing: MenuBarDrawing {
        guard link == .live, action == nil else { return .mark(mark) }
        return switch icon {
        case .number: count.map { .number(min($0, 10)) } ?? .mark(mark)
        case .usage: .ring(fullest.map(\.percent), isPartial: fullest?.isPartial ?? true)
        case .activity, .alerts: .mark(mark)
        }
    }
    /// For the tooltip and VoiceOver, which say the same.
    public var words: String {
        let said = switch link {
        case .silent: MenuBarWords.silent
        case .unreadable: MenuBarWords.unreadable
        case .checking: MenuBarWords.checking
        case .live:
            if let said = action.flatMap(MenuBarWords.lead) { said }   // the one thing to do, alone
            else { switch icon {
                case .activity: MenuBarWords.activity(here, elsewhere)
                case .number: count.map(MenuBarWords.working) ?? MenuBarWords.activity(here, elsewhere)
                case .usage: fullest.map(MenuBarWords.fullest) ?? MenuBarWords.usageUnknown
                case .alerts: MenuBarWords.open
            } }
        }
        return "\(AppName.current), \(said)"
    }
}
/// What can need the owner, in the order it is shown (the project’s own notes). The icon, the panel and the window all use this order.
/// `vpn`: failed, and nobody can say whether traffic is held back. `route`: failed, and known to be stopped or going direct.
public enum Issue: Int, CaseIterable, Comparable, Sendable { case helper, vpn, storage, backup, space, request, waiting, link, sync, route
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    static let onIcon = allCases.filter { $0 != .helper }
}

public enum MenuBarWords {
    static let silent = say("Icon.silent"), unreadable = say("Icon.unreadable"), checking = say("Icon.checking"), open = say("Icon.open"), usageUnknown = say("Icon.usageUnknown")
    static func lead(_ i: Issue) -> String? {
        switch i { case .request: say("Icon.lead.request"); case .waiting: say("Icon.lead.waiting"); case .vpn, .route: say("Icon.lead.vpn"); case .storage: say("Icon.lead.storage"); case .space: say("Icon.lead.space"); case .sync: say("Icon.lead.sync"); case .backup: say("Icon.lead.backup"); case .helper, .link: nil }
    }
    static func activity(_ here: MenuBarState.Work, _ elsewhere: MenuBarState.Work) -> String {
        switch (here, elsewhere) {
        case (.idle, .idle): say("Icon.activity.idle")
        case (.idle, .work): say("Icon.activity.idle.workingElsewhere")
        case (.idle, .unknown): say("Icon.activity.idle.workElsewhereUnknown")
        case (.work, .idle): say("Icon.activity.work")
        case (.work, .work): say("Icon.activity.work.workingHereAndElsewhere")
        case (.work, .unknown): say("Icon.activity.work.workingHereElsewhereUnknown")
        case (.unknown, .idle): say("Icon.activity.unknown")
        case (.unknown, .work): say("Icon.activity.unknown.workingElsewhereHereUnknown")
        case (.unknown, .unknown): say("Icon.activity.unknown.agentActivityUnknown")
        }
    }
    static func working(_ n: Int) -> String { n == 0 ? say("Icon.working") : say("Icon.working.nAgentsWorking", n) }
    static func fullest(_ f: MenuBarState.Fullest) -> String { let n = f.isUnderOne ? "<1%" : "\(f.percent)%"; return f.isPartial ? say("Icon.n", n) : say("Icon.n.ofLimitUsed", n, f.period) }
    public static let openDashboard = say("Icon.openDashboard")
    public static let settings = say("Icon.settings")
    public static let quit = say("Icon.quit", AppName.current)
    public static let about = say("Icon.about", AppName.current)
}

extension AppModel {
    /// A reading older than this says nothing about now, even if nobody has reported a fault.
    static let oldAfter: TimeInterval = 75
    public var menuBar: MenuBarState { menuBar(now: Date()) }
    func menuBar(now: Date) -> MenuBarState {
        var s = MenuBarState(); s.icon = panel.icon
        if case .down = connection { s.link = isUnreadable ? .unreadable : .silent; return s }
        guard let fleet, connection == .live, let lastGoodRead, now.timeIntervalSince(lastGoodRead) < Self.oldAfter else { return s }
        let f = PanelFacts(fleet, panel: panel, now: now)
        s.link = .live; s.here = f.work(fleet.macs.filter { $0.id == f.me?.id }); s.elsewhere = f.work(fleet.macs.filter { $0.id != f.me?.id })
        s.count = !fleet.macs.isEmpty && fleet.macs.allSatisfy(f.live) ? f.workingRuns(fleet.macs).count : nil
        s.action = Issue.onIcon.first { f.has($0) }
        if panel.icon == .usage { s.fullest = f.fullest }
        return s
    }
}
