import Foundation
import HelperCore

/// Everything the panel draws, worked out once and comparable. The panel is redrawn only where this has changed.
struct PanelPicture: Equatable {
    /// The line about a new version, and what went wrong with it.
    var update: UpdateFlow.Line?, updateProblem: String?
    var allowances: [AllowanceRow] = []
    enum Phase: Equatable { case reading, noAccounts, ready }
    /// Colour follows the level. Words always say it too.
    enum Level: Int, Comparable { case old = 0, calm, fast, critical; static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue } }

    struct Meter: Equatable, Identifiable {
        var id: String, title: String
        var used: Double?            // nil is unknown
        var elapsed: Double?         // how much of the period has gone
        var level: Level
        var percent: String, resets: String?
        var lastRead: String?        // only when the provider's last answer left this one out
        var to: Date?, until: String?      // when it starts again, and that in short: "Fri 08:12"
        var hue = Hue.plain, allowance: Allowance?
        var weeklyReset: LimitReset?
        var words: String {
            if let allowance { return allowance.words }
            guard let used, level != .old else { return W.t("row.unknown") }
            return W.t("row.noreset", ["left": F.percent(100 - used)])
        }
        var current: Double? { level == .old ? nil : used }
        var lost: Double { allowance?.lost ?? 0 }
        var short = ""               // the limit in a word, beside its figure: "Week"
        /// The limit as the row calls it, on its card too.
        var name: String { short.isEmpty ? title : short }
        /// How fast it goes, in the last hours before a reset.
        var pace: String? { allowance.flatMap { $0.isLive && !$0.isCapped ? $0.paceLines.line : nil } }
        /// The bar has the line for even use.
        var isPaced: Bool { used.map { $0 < 99.5 } == true && elapsed.map { $0 > 1 && $0 < 99 } == true }
        var figure = "", said = ""   // the same share as the owner wants it: "38%" and "38% used", or "62%" and "62% left"
    }
    /// A Mac beside an account: its small picture and its short name.
    struct Mark: Equatable, Identifiable { var id: String, name: String, code: String?, symbol: String }
    /// A sign-in that ended: whose, and on which Mac. Pressing it leads to signing in again.
    struct SignIn: Equatable, Identifiable { var provider: Provider, mac: String, text: String; var id: String { "signin/\(provider.rawValue)/\(mac)" }; var stop: PanelStop { .signIn(provider, mac: mac) } }
    struct Account: Equatable, Identifiable {
        var id: String, provider: Provider, name: String
        var tightest: Meter?, meters: [Meter]
        /// The limit its row is about: the one the whole list shows, or its tightest. One without the list's limit shows the one it has, and says which. Nil: nothing is known.
        var shown: Meter?
        var isOther = false          // `shown` is not the limit the list is headed by
        /// Another limit that is nearly or all gone while the row shows something else. It stops the account first, so the second line says it.
        var pressing: Meter?
        var warning: String?         // a sign-in that stopped working
        var line: String             // for the window: period and reset
        var macs: String             // for the window: who uses it
        var about: String            // for the window: product, plan and where it is signed in
        var foot: String             // last line of the open card, only when something is missing
        var isOld: Bool
        var note: String?            // in place of a figure nobody has: why, or where to see it
        var app: String?             // the maker's own app, which the note opens
        var isNamesake = false       // another maker's account has the same name, so under a Mac the product is said as well
        var product = ""             // under the name: "Claude Max", or the plan alone when the name is the maker's own
        var marks: [Mark] = []       // the Macs it is on. None with one Mac, where it would say nothing
        var reset: String?, readAt: String?    // when the tightest starts again, or when it was last read if that is old
        var address = ""             // only in the open card
        /// What decides whether more agents help, on every limit of the account.
        mutating func know(agents: Int?, room: Bool?) {
            for i in meters.indices { meters[i].allowance?.agents = agents; meters[i].allowance?.macsHaveRoom = room }
            tightest?.allowance?.agents = agents; tightest?.allowance?.macsHaveRoom = room
        }
        /// Nothing can be done with it until this limit starts again. Of two that are all used, the one that takes longer.
        var stop: Meter? { meters.filter { ($0.current ?? 0) >= 100 }.max { ($0.to ?? .distantPast) < ($1.to ?? .distantPast) } }
        /// `list`: what every row is about. `meter`: that limit of this account, and `other` the one it shows without it.
        mutating func show(_ list: PanelChart.List, _ meter: Meter?, other: Meter? = nil) {
            let own = meter?.used == nil && other?.used != nil ? nil : meter
            shown = list == .first ? tightest ?? meters.first : own ?? other; isOther = list != .first && own == nil && other != nil
            pressing = list == .first || (shown?.used ?? 0) >= 100 ? nil : meters.filter { $0.id != shown?.id && ($0.current ?? 0) >= Self.isNearlyGone }.max { $0.used! < $1.used! }
        }
        static let isNearlyGone = 85.0
        var needsAttention: Bool { warning != nil || meters.contains { $0.lost >= 3 } }
        var graph: Meter? {
            if let tightest, tightest.allowance != nil, tightest.current != nil { return tightest }
            return meters.first { $0.current != nil && $0.allowance != nil }
        }
        var places: [String] = []            // the ids of the Macs that use it
    }
    struct Agent: Equatable, Identifiable {
        enum State: Int, Equatable { case waiting, quiet, working }
        var id: String, provider: Provider?
        var name: String, mac: String
        var state: State, word: String       // "Waiting for you", "Quiet for 22 min", "6 min"
        var help: String                     // how it is run and what it is doing
        var pid: Int32?, host: String        // pid only when its app is on this Mac
        var brands: ChatBrands
    }
    struct Mac: Equatable, Identifiable {
        var id: String, title: String, symbol: String
        var answer: String, level: Level     // is it ready for agents. Colour only for Limited and Unavailable
        var reason: String?                  // one at most, in full
        var why: String?                     // the same in two or three words, under the name. A Mac that is away says since when. Nil: ready, or the helper is down
        var code: String?                    // Apple's code for the exact model, for its picture
        var short = ""                       // the same answer in the panel, where a Mac that does not reply says since when
        var seen: String?                    // when a Mac that is away was last heard of
        var isMine = false                   // the one the person sits at, where there are others
        /// How full it is, in three calm steps. Three is a normal day. Nil when nobody knows.
        var steps: Int? { switch level { case .old: nil; case .calm: 1; case .fast: 2; case .critical: 3 } }
        /// Whether another agent can start there. A Mac with room can have work of its own, so it is never called idle.
        enum Space: Equatable, CaseIterable { case room, limited, full, noNetwork, away, unknown }
        /// Nil: the helper is down, which is said once at the top.
        var space: Space?
/// The same four words in the menu and in the main window.
        var word: String? { switch space { case .room: Room.Answer.yes.title; case .limited: Room.Answer.tight.title; case .full, .noNetwork: Room.Answer.no.title; case .unknown, .away: Room.Answer.unknown.title; case nil: nil } }
    }
    /// A Mac with the accounts signed in on it, for the panel arranged by Mac. A figure here is the account's own, on however many Macs it is.
    struct MacGroup: Equatable, Identifiable {
        var mac: Mac, work: String           // the projects agents work on there, or nothing
        var isSilent: Bool
        var agents = Rows<Agent>(), accounts: [Account] = [], signIns: [SignIn] = []
        /// All that work there, for the line under its name. None where the panel shows no agents.
        var working: [Agent] = []
        var id: String { mac.id }
        var weeklyReset: LimitReset?
        var words: String { PanelWords.join([mac.word, mac.seen, work]) }
        /// None of its accounts can be used now: the limit that starts again first. Nil while one can, or while one of them is not known.
        var stop: Meter? { let all = accounts.map(\.stop); return all.isEmpty || all.contains { $0 == nil } ? nil : all.compactMap(\.self).min { ($0.to ?? .distantFuture) < ($1.to ?? .distantFuture) } }
    }
    /// The day in one line. Saving is only spoken of when chats may be lost.
    struct History: Equatable {
        var chats: String?                   // nil when they have not all been counted
        var saved: String, level = Level.calm
        var detail: String?                  // what went wrong
        var isOff = false                    // nothing is being saved, as the owner chose
        var isSetupLeft = false              // nothing is saved because the first set-up was left half-way: the row opens it
        var working: String?                 // "4 working"
        var line: String { let l = PanelWords.join([chats, working]); return l.isEmpty ? PanelWords.history : l }
        /// Nothing is counted yet, so the row has only its name.
        var isNamed: Bool { chats == nil && working == nil }
        var trouble: String? { level >= .fast ? PanelWords.join([saved, detail]) : nil }
        var isCounted = false                // one of the things behind "Show all" at the top
    }
    struct Item: Equatable, Identifiable { var id: String, head: String, text: String, asked: String; var mac: String?; var key = "", until: String?
        /// The app on this Mac in which it was asked, and else the chat in this window. nil: not known.
        var app: Fix?, chat: String?
        var row: String { "need/\(mac ?? "")/\(id)" } }
    enum Fix: Equatable { case startHelper, openAgent(pid: Int32, host: String), read, settings(String), freeSpace, dashboard, linkRemove(String), linkAllow(String) }      // linkRemove, linkAllow: a Mac's hardware ID
    struct Alert: Equatable {
        var id: String, symbol: String
        /// The part of the app it is about. Its icon is shown in place of `symbol`.
        var part: Part?
        var level: Level, title: String
        var lines: [String] = []
        var button: String, fix: Fix
        var items: [Item] = []
        /// What a press would act on, down to the words of the question: a run can ask something else under the same id.
        var asks: String { "\(id) \(button) \(fix) \(app.map { "\($0)" } ?? "") \(items.first.map { $0.row + " " + $0.asked } ?? "")" }
        var issue = Issue.helper
        var mac: String?, agent: String?     // what it is about, for the window
        var app: Fix?, appButton = ""        // the app that holds the agent asking, offered once the request has been read
    }

    /// Tokens and the API estimate for today. The other days are in the window.
    struct Spend: Equatable {
        var words: String
        /// Nil for another day or another time zone, so yesterday is never called today. What is missing is said, never taken for nothing used.
        init?(_ r: UsageReport?, now: Date = Date()) {
            guard let r, PanelFacts.isToday(r, now) else { return nil }
            let n = r.total.tokens.total, all = r.countedThroughEnd(now) && (n > 0 || r.coverage.macs.allSatisfy { $0.filesLeft == 0 })
            words = all ? PanelWords.join([PanelWords.tokens(n), n > 0 ? PanelWords.cost(r.total.cost) : nil]) : PanelWords.join([n > 0 ? PanelWords.tokens(n) : nil, PanelWords.notCounted])
        }
    }
    /// A switch in the footer.
    struct Control: Equatable {
        var state = PanelWords.unknown
        var part: Part
        var isOn = false, level = Level.old, help = ""
        var title = ""              // what it is, or for Keep awake what its first choice does
        var timer: String?          // "42 min left", while a timer runs
    }
    /// One line about storage or backups, for owners who add it.
    struct Line: Equatable { var part: Part, title: String, word: String, level = Level.calm }
    /// A list, cut to what the owner asked for.
    struct Rows<T: Equatable & Identifiable>: Equatable {
        var all: [T] = [], most = Int.max
        func shown(_ whole: Bool) -> ArraySlice<T> { whole || all.count <= most ? all[...] : all.prefix(most) }
    }

    /// What the owner's catalogue says to show. The alert always shows.
    struct Layout: Equatable {
        /// The parts between the alert and the footer, in order.
        var middle: [CataloguePanel.Section] = [], controls: [CataloguePanel.Section] = []
        var showsGraphs = true, isCompact = false, left = false
        var group = CataloguePanel.Group.account
        // Kept with the rows so a retained, closed panel does not observe the live fleet or catalogue.
        var details: [CataloguePanel.Detail]?
        var listSlot: Int?
        var weekStyle: PanelChart.Style?
        /// There is a choice between by Mac and by account.
        var isChoice = false
        /// The side the fixed switch stands on, and whether there is anything it can arrange. Unlike `group` it knows graphs without a list.
        var side = CataloguePanel.Group.account, isOffered = false
        /// `macs`: how many there are to arrange by.
        init(_ p: CataloguePanel = .init(), macs: Int = 0) {
            details = p.details; weekStyle = p.weekStyle; listSlot = p.listGraph(macs: macs)
            group = p.grouped(macs: macs); isChoice = macs > 1 && p.shows(.macs) && p.shows(.usage)
            side = p.side(macs: macs); isOffered = macs > 1 && (p.shows(.macs) || p.shows(.usage) || p.charts.contains(where: \.kind.isLimit))
            middle = p.sections.filter { [.usage, .agents, .macs, .history, .today, .storage, .backups].contains($0) }
            // By Mac, one list stands for all three, where the first of them was. The agents are inside their Mac.
            if group == .mac, let i = middle.firstIndex(where: { $0 == .usage || $0 == .macs }) { middle[i] = .macs; middle = middle.enumerated().filter { $0.offset == i || ![.usage, .agents, .macs].contains($0.element) }.map(\.element) }
            // By account there are three lists: the accounts, the Macs with their room, and the agents, each with its Mac. An account never says who works with it.
            if p.leavesOutMacs(macs: macs) { middle.removeAll { $0 == .macs } }
            if p.isStandard, let i = middle.firstIndex(of: .history) { middle.remove(at: i); middle.insert(.history, at: 0) }      // the day comes first
            controls = p.sections.filter { [.awake, .vpn, .sync].contains($0) }
            showsGraphs = p.shows(.graph); isCompact = p.size == .compact; left = p.limits == .left
        }
    }

    var layout = Layout()
    var phase: Phase = .reading
    var down = false
    /// Which rows there are, whatever they say. Only a change here opens or closes a place in the panel.
    var rows: [String] { [alert.map { "!" + ($0.items.first?.id ?? $0.id) } ?? ""] + agents.all.map(\.id) + ["-"] + accounts.all.map(\.id) + ["-"] + macs.all.map(\.id) + ["-"] + groups.all.flatMap { [$0.id] + $0.accounts.map(\.id) + $0.agents.all.map(\.id) + $0.signIns.map(\.id) } + others.map(\.id) + signIns.map(\.id) }
    var alert: Alert?, alerts = 0       // how many things need looking at in all
    var accounts = Rows<Account>(), agents = Rows<Agent>(), macs = Rows<Mac>()
    var groups = Rows<MacGroup>(), others: [Account] = []      // by Mac, and the accounts on none of them that still need a look
    var history: History?
    var snoozed: [Item] = []           // put off by the owner. Folded away, and never counted
    var signIns: [SignIn] = []          // "Sign in to Claude again on “Air”"
    var agentsNote = ""                 // beside the heading
    var syncFailed = false
    var awakeHeld = false              // Keep awake was asked for or needs a look. That it follows the agents by itself is not news
    var graphs: [Graph] = []            // above the list, up to three of them
    var graph: Graph? { graphs.first }
    var list = PanelChart.List.first     // which limit every row of the list is about
    var spend: Spend?, storage: Line?, backups: Line?
    var awake = Control(part: .awakeOff, title: PanelWords.keepAwake), vpn = Control(part: .vpnOff, title: PanelWords.vpn), sync = Control(part: .sync, title: PanelWords.sync)
}

/// The parts of the picture that change apart. PanelStore keeps each in a property of its own, so a view that reads one part is not drawn again when another changes.
extension PanelPicture {
    struct AccountsPart: Equatable { var accounts: Rows<Account>, others: [Account], signIns: [SignIn], allowances: [AllowanceRow] }
    struct AlertPart: Equatable { var alert: Alert?; var alerts: Int, snoozed: [Item] }
    struct ControlsPart: Equatable { var awake: Control, vpn: Control, sync: Control; var storage: Line?, backups: Line?, spend: Spend?, update: UpdateFlow.Line?, updateProblem: String?; var awakeHeld: Bool, syncFailed: Bool }
    /// How the panel is laid out, and whether the helper answers: nearly every row reads these.
    struct FramePart: Equatable { var layout: Layout, phase: Phase, down: Bool, list: PanelChart.List }
    var accountsPart: AccountsPart { .init(accounts: accounts, others: others, signIns: signIns, allowances: allowances) }
    var alertPart: AlertPart { .init(alert: alert, alerts: alerts, snoozed: snoozed) }
    var controlsPart: ControlsPart { .init(awake: awake, vpn: vpn, sync: sync, storage: storage, backups: backups, spend: spend, update: update, updateProblem: updateProblem, awakeHeld: awakeHeld, syncFailed: syncFailed) }
    var framePart: FramePart { .init(layout: layout, phase: phase, down: down, list: list) }
    /// Everything that is in none of the parts.
    var restPart: PanelPicture {
        let blank = PanelPicture(); var r = self
        r.accounts = blank.accounts; r.others = blank.others; r.signIns = blank.signIns; r.allowances = blank.allowances
        r.alert = blank.alert; r.alerts = blank.alerts; r.snoozed = blank.snoozed
        r.awake = blank.awake; r.vpn = blank.vpn; r.sync = blank.sync; r.storage = blank.storage; r.backups = blank.backups; r.spend = blank.spend
        r.update = blank.update; r.updateProblem = blank.updateProblem; r.awakeHeld = blank.awakeHeld; r.syncFailed = blank.syncFailed
        r.layout = blank.layout; r.phase = blank.phase; r.down = blank.down; r.list = blank.list
        return r
    }
}
