import SwiftUI
import HelperCore

/// What a person pastes into an agent to have their own work looked back over. It names the exact commands, and nothing is sent from here.
enum ReviewRequest: Equatable {
    case week, month, project(String), chats([String], from: Date? = nil)
    /// What the list shows: its period, and its filters in words.
    case shown(ChatSpan, only: [String])

    /// The shortest range MacAgentHelper has that holds all of it.
    private var range: String {
        switch self {
        case .week: "7d"; case .month: "month"; case .project: "30d"
        case .chats(_, let from): from.map { d in let days = Date().timeIntervalSince(d) / 86400; return days < 7 ? "7d" : days < 30 ? "30d" : "90d" } ?? "30d"
        case .shown(let s, _): switch s { case .day: "today"; case .week: "7d"; case .month: "30d"; case .quarter, .year: "90d" }
        }
    }
    private var about: String {
        switch self {
        case .week: say("ReviewRequest.week.myAgentsWorkIn"); case .month: say("ReviewRequest.month.myAgentsWorkThis"); case .project(let p): say("ReviewRequest.project.myAgentsWorkOn", p)
        case .chats(let ids, _): say("ReviewRequest.chats.idsCountOfMy", ids.count)
        case .shown(let s, let only): only.isEmpty ? say("ReviewRequest.shown", Self.period(s)) : say("ReviewRequest.shown.only", Self.period(s), Figures.list(only))
        }
    }
    private var title: String { switch self { case .week: say("ReviewRequest.week.last7Days"); case .month: say("ReviewRequest.month.thisMonth"); case .project(let p): p; case .chats: say("ReviewRequest.chats.chosenChats"); case .shown(let s, _): Self.period(s) } }
    /// Its facts reach back 90 days, so a year is not promised.
    private static func period(_ s: ChatSpan) -> String { ChatWords.span(s == .year ? .quarter : s) }
    /// Quoted for a shell, because a project may have any name.
    private static func quoted(_ s: String) -> String { "'" + s.replacing("'", with: "'\\''") + "'" }

    var text: String {
        let project = if case .project(let p) = self { " --project \(Self.quoted(p))" } else { "" }, days = if case .chats(_, let from?) = self { String(min(3650, max(1, Int((Date().timeIntervalSince(from) / 86400).rounded(.up)) + 1))) } else { switch range { case "today": "1"; case "7d": "7"; case "90d": "90"; default: "31" } }
        let named = if case .chats(let ids, _) = self { "\n" + say("ReviewRequest.only") + "\n" + ids.map { "run:\($0)" }.joined(separator: "\n") + "\n" } else { "" }
        return """
        Please review \(about), using Mac Agent Helper on this Mac.
        \(named)
        1. Read the facts: MacAgentHelper review --range \(range)\(project) --json
        2. Look at single chats when you need to: MacAgentHelper runs --all-macs --days \(days) --json
        3. Summarise what changed, what stopped and why, and where to resume unfinished work. Do not score chats. Keep to my own accounts, limits and Macs, as the facts give them. What is not known is not zero: say so.
        4. Save it, so that I can answer each finding: MacAgentHelper review save --title \(Self.quoted(title)) --range \(range)\(project) < review.json
           MacAgentHelper review --help shows the fields. Every finding needs the IDs it rests on. Leave out paths, file names, addresses and words from chats.

        Only read and save the review. Change nothing else.
        """
    }
}

/// The button that copies such a request, for a period, a project or what is on screen.
struct AskMenu: View {
    let store: DashStore; var showsList = false, isIcon = false
    @State private var copied: Task<Void, Never>?
    @State private var isCopied = false
    var body: some View {
        let projects = store.chats.projectNames
        Menu {
            if showsList { Button(ChatWords.theseChats) { copy(store.chats.request) }; Divider() }
            Button(ChatWords.thisWeek) { copy(.week) }; Button(ChatWords.thisMonth) { copy(.month) }
            if !projects.isEmpty { Menu(ChatWords.oneProject) { ForEach(projects, id: \.self) { p in Button(p) { copy(.project(p)) } } } }
        } label: { if isCopied { Label(ChatWords.requestCopied, systemImage: Symbols.chosen).labelStyle(.titleAndIcon) } else if isIcon { Label(ChatWords.ask, systemImage: "sparkles") } else { Text(ChatWords.ask) } }
            .menuIndicator(isIcon ? .hidden : .automatic).fixedSize().help(ChatWords.askHelp)
    }
    private func copy(_ r: ReviewRequest) {
        store.copyRequest(r); copied?.cancel(); isCopied = true; AccessibilityNotification.Announcement(ChatWords.requestCopied).post()
        copied = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { isCopied = false } }
    }
}
