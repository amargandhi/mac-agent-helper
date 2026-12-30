import SwiftUI
import HelperCore

/// What one Mac can do on GitHub: one line, and one row for each repository. The app never signs in, pushes or runs the command it shows.
struct GitHubPicture: Equatable, Identifiable {
    struct Row: Equatable, Identifiable { var id: String, name: String, work: String, push: String, isLoose: Bool }
    var id: String, title: String
    var who: String                       // the account, or GitHub's name while there is none
    var fact = ""                         // one thing only: the first that is true
    var needsPerson = false               // only a sign-in that GitHub refuses. All else is a normal day
    var commands: [String] = []           // what a person runs on that Mac
    var rows: [Row] = [], more = 0, notes: [String] = []
    static let most = 12

    /// nil: not asked yet, or a Mac whose version cannot say.
    init?(_ m: GitHubMac, title: String, now: Date = Date()) {
        guard m.triedAt != nil else { return nil }
        id = m.id; self.title = title
        let active = m.logins.filter(\.active), stopped = active.filter { $0.state == .stopped }, here = m.repos.filter { !$0.copies.isEmpty }, loose = here.filter(\.isLoose), can = here.filter { $0.push == .yes }.count
        // Another Mac sends these as text, so they are cleaned here once more.
        let names = active.compactMap { l in l.name.isEmpty ? nil : Text.safe(l.host == "github.com" ? l.name : "\(l.name) (\(l.host))", max: 60) }
        who = names.isEmpty ? MacsWords.github : PanelWords.list(names)
        needsPerson = !stopped.isEmpty; commands = stopped.compactMap(\.fix)
        // The sign-in is asked once a day. What is older, or was not answered, is not called working.
        let works = active.filter { $0.state == .works }, isCurrent = m.gh == .ready && m.why == nil && works.count == active.count && !works.isEmpty && m.checkedAt.map { abs(now.timeIntervalSince($0)) < 26 * 3600 } ?? false
        fact = if needsPerson { MacsWords.gitAgain } else if !loose.isEmpty { MacsWords.gitOpen(loose.count) } else if m.gh == .absent { MacsWords.gitNoTool } else if m.gh == .ready && active.isEmpty && m.why == .noLogin { MacsWords.gitNoLogin }
            else if isCurrent { can > 0 ? MacsWords.gitCanPush(can) : MacsWords.gitWorks } else if m.why != nil, let at = works.compactMap(\.at).max() { MacsWords.gitWorked(Figures.when(at, now: now)) } else { MacsWords.gitNoAnswer }
        let all = here.sorted { ($0.isLoose ? 0 : 1, $0.name.lowercased()) < ($1.isLoose ? 0 : 1, $1.name.lowercased()) }
        rows = all.prefix(Self.most).map { r in .init(id: r.id, name: Text.safe(r.name, max: 200), work: Self.work(r), push: Self.push(r.push), isLoose: r.isLoose) }
        more = all.count - rows.count
        notes = [here.contains { $0.push == .likely && $0.pushWhy == .otherLogin } ? MacsWords.gitLikelyWhy : nil, m.noAddress.flatMap { $0 > 0 ? MacsWords.gitNoAddress($0) : nil }, m.notLooked.flatMap { $0 > 0 ? MacsWords.gitNotChecked($0) : nil }].compactMap(\.self)
    }
    private static func push(_ p: GitHubRepo.Push) -> String { switch p { case .yes: MacsWords.gitYes; case .likely: MacsWords.gitLikely; case .no: MacsWords.gitNo; case .unknown: MacsWords.gitUnknown } }
    /// The branch only when there is one copy: with more, each has its own.
    private static func work(_ r: GitHubRepo) -> String {
        let files = r.copies.compactMap(\.uncommitted), n = files.reduce(0, +), commits = r.commits, more = r.moreCopies ?? 0, branch = r.copies.count == 1 && more == 0 ? r.copies[0].branch.map { Text.safe($0, max: 40) } : nil
        let isRead = more == 0 && files.count == r.copies.count && commits != nil && r.copies.allSatisfy { ($0.notCompared ?? 0) == 0 }
        return PanelWords.join([branch, n > 0 ? MacsWords.gitFiles(n) : nil, commits.flatMap { $0 > 0 ? MacsWords.gitCommits($0) : nil }, r.elsewhere.flatMap { $0 > 0 ? MacsWords.gitElsewhere($0) : nil }, n == 0 && commits == 0 && isRead ? MacsWords.gitNothing : nil, more > 0 ? MacsWords.gitCopies(more) : nil])
    }
    var spoken: String { PanelWords.join([title, MacsWords.github, who == MacsWords.github ? nil : who, fact.isEmpty ? nil : fact]) }
}

/// The line. On one Mac it stands under the accounts; with all of them there is one for each Mac.
struct GitHubLine: View {
    let picture: GitHubPicture; var mac: MacNow?, isLive = true      // mac: one line among those of all Macs
    let press: () -> Void
    var body: some View {
        let p = picture
        ListRow(spoken: p.spoken, press: press) {
            if let mac { MacPicture(code: mac.code, symbol: mac.symbol, size: 20).opacity(isLive ? 1 : 0.55) } else { Image(systemName: Symbols.repository).foregroundStyle(PanelLook.quiet).opacity(isLive ? 1 : 0.55) }
        } name: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mac == nil ? MacsWords.github : p.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if p.who != MacsWords.github { Text(p.who).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1) }
            }
        } under: { EmptyView() } end: {
            HStack(spacing: 8) {
                Text(p.fact).font(ChartType.small).foregroundStyle(p.needsPerson ? PanelLook.text(.fast) : PanelLook.quiet).lineLimit(1).monospacedDigit()
                Image(systemName: Symbols.disclosure).imageScale(.small).foregroundStyle(PanelLook.quiet)
            }
        }
    }
}
/// The rest, in a part of its own that opens.
struct GitHubTile: View {
    let picture: GitHubPicture
    var body: some View {
        let p = picture
        VStack(alignment: .leading, spacing: 14) {
            ForEach(p.commands, id: \.self) { c in
                VStack(alignment: .leading, spacing: 4) {
                    Text(MacsWords.gitCommand(p.title)).foregroundStyle(PanelLook.quiet)
                    HStack(spacing: 8) { Text(c).font(.system(.body, design: .monospaced)).lineLimit(2).textSelection(.enabled); Spacer(minLength: 4); CopyText(title: DashWords.copy, help: MacsWords.gitCommand(p.title), text: c) }
                }
            }
            if !p.rows.isEmpty {
                VStack(alignment: .leading, spacing: 10) { ForEach(p.rows) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).fontWeight(r.isLoose ? .medium : .regular).lineLimit(1).truncationMode(.tail).textSelection(.enabled).help(r.name)
                            if !r.work.isEmpty { Text(r.work).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                        }
                        Spacer(minLength: 8)
                        Text(r.push).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                } }
            }
            if p.more > 0 { Text(MacsWords.more(p.more)).font(ChartType.small).foregroundStyle(PanelLook.quiet) }
            if p.rows.isEmpty, p.commands.isEmpty, !p.fact.isEmpty { TileNote(p.fact) }
            ForEach(p.notes, id: \.self) { TileNote($0) }
        }
    }
}
