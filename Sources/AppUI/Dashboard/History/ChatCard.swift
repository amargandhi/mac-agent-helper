import SwiftUI
import HelperCore

/// Everything behind a disclosure is already here. Opening one never asks the helper again.
struct ChatCardView: View {
    let card: JobCard
    @State private var showTests = false
    var body: some View {
        let facts = CardWords.changes(card)
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: 8) { SideTitle(say("Job.changes")); FactGrid(facts: facts) }
        }
        if !card.commits.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                SideTitle(say("Job.commits"))
                CardRows(rows: card.commits) { commit in CardCommit(commit: commit).id(commit.sha) }
            }
        }
        if let last = card.tests.last {
            VStack(alignment: .leading, spacing: 6) {
                SideTitle(say("Job.tests"))
                Disclosure(title: CardWords.summary(card, last), isOpen: $showTests)
                if showTests {
                    ForEach(card.tests.suffix(JobCard.page)) { t in
                        Text(CardWords.test(t)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                    if card.next != nil { SideNote(say("Job.latest", min(JobCard.page, card.tests.count))) }
                }
            }
        }
        if !card.rules.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SideTitle(say("Job.rules"))
                CardRows(rows: card.rules) { r in
                    Text(PanelWords.join([r.name.map { SettingsWords.quote($0) }, CardWords.kind(r.kind)])).textSelection(.enabled)
                }
            }
        }
        if !card.gaps.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(card.gaps, id: \.self) { gap in SideNote(say("Job.gap.\(gap.rawValue)")) }
            }.font(ChartType.small)
        }
    }
}

private struct CardCommit: View {
    let commit: JobCard.Commit
    @State private var isOpen = false
    var body: some View {
        let c = commit, sha = HelperCore.Text.safe(c.sha, max: 12)
        let title = PanelWords.join([sha, CardWords.counts(c.files, c.added, c.removed)])
        Disclosure(title: title, isOpen: $isOpen).monospacedDigit().accessibilityLabel(say("Job.commitFiles", title))
        if isOpen {
            VStack(alignment: .leading, spacing: 4) {
                if let paths = c.paths, !paths.isEmpty {
                    CardRows(rows: paths) { path in
                        Text(SettingsWords.quote(path, max: 1024)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                } else { SideNote(c.files == 0 ? say("Job.noFiles") : say("Job.filesUnknown")) }
            }.padding(.leading, 18).padding(.bottom, 6).font(ChartType.small)
        }
    }
}

/// Even a long list of files only lays out one page at a time.
private struct CardRows<Item, Content: View>: View {
    let rows: [Item], row: (Item) -> Content
    @State private var page = 0
    var body: some View {
        let size = JobCard.page, last = max(0, rows.count - 1) / size, here = min(page, last)
        ForEach(here * size..<min(rows.count, (here + 1) * size), id: \.self) { i in row(rows[i]) }
        if last > 0 {
            HStack {
                Button(DashWords.back) { page = here - 1 }.disabled(here == 0)
                Text(say("Job.page", here + 1, last + 1)).monospacedDigit().foregroundStyle(PanelLook.quiet)
                Button(DashWords.forward) { page = here + 1 }.disabled(here == last)
            }.buttonStyle(.link).font(ChartType.small)
        }
    }
}

enum CardWords {
    static func counts(_ files: Int?, _ added: Int?, _ removed: Int?) -> String {
        PanelWords.join([files.map { say("Job.files", $0) }, added.map { say("Job.added", $0) }, removed.map { say("Job.removed", $0) }])
    }
    static func changes(_ card: JobCard) -> [ChatDetail.Fact] {
        var facts: [ChatDetail.Fact] = []
        if let s = card.start {
            let start = PanelWords.join([s.branch.map { SettingsWords.quote($0) }, s.head.map { HelperCore.Text.safe($0, max: 12) }, s.uncommitted.map { say("Job.uncommitted", $0) }])
            if !start.isEmpty { facts.append(.init(id: say("Job.start"), value: start)) }
        }
        if let c = card.changes {
            let changed = counts(c.files, c.added, c.removed)
            if !changed.isEmpty { facts.append(.init(id: say("Job.changed"), value: changed)) }
            let end = PanelWords.join([c.head.map { HelperCore.Text.safe($0, max: 12) }, c.uncommitted.map { say("Job.uncommitted", $0) }])
            if !end.isEmpty { facts.append(.init(id: say("Job.end"), value: end)) }
        }
        return facts
    }
    static func summary(_ card: JobCard, _ last: JobCard.Test) -> String {
        say("Job.summary", card.testsPassed, card.testsFailed, result(last.result))
    }
    static func test(_ t: JobCard.Test) -> String {
        let label = say("Job.run", t.id, family(t.family), result(t.result))
        return PanelWords.join([label, t.ran.map { say("Job.ran", $0) }, t.passed.map { say("Job.passed", $0) }, t.failed.map { say("Job.failed", $0) }, t.skipped.map { say("Job.skipped", $0) }])
    }
    static func result(_ r: JobCard.Result) -> String {
        switch r { case .passed: say("Job.pass"); case .failed: say("Job.fail"); case .unknown: ChatWords.notKnown }
    }
    static func family(_ f: JobCard.Family) -> String {
        switch f { case .swiftTesting: "Swift Testing"; case .xctest: "XCTest"; case .pytest: "pytest"; case .cargo: "Cargo"; case .javascript: "JavaScript"; case .go: "Go"; case .other: say("Job.other") }
    }
    static func kind(_ k: JobCard.Rule.Kind) -> String {
        switch k {
        case .user: say("Job.user")
        case .project: say("Job.project")
        case .memory: say("Job.memory")
        case .agents: say("Job.agents")
        case .skill: say("Job.skill")
        case .other: say("Job.other")
        }
    }
}
