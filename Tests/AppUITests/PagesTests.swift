import Foundation
import Testing
import HelperCore
@testable import AppUI

/// The insides of the Macs and Accounts pages.
@Suite struct PagesTests {
    // MARK: Macs
    @Test @MainActor func everyMacIsComparedOnTheSameThings() throws {
        let l = DashPreview.mac.store.macs.lines; try #require(l.count == 3)
        #expect(l.map(\.working) == ["2", "2", "Unknown"] && l.map(\.connection) == ["Wi-Fi", "Ethernet", "Unknown"])
        #expect(l[0].accounts.map(\.provider) == [.claude, .codex, .antigravity] && l[0].accountsNote == nil); #expect(l[0].freeNote.hasSuffix("above minimum"))
        // A Mac that does not reply has no figures, and is not said to have no accounts.
        #expect(l[2].free == DashWords.unknown && l[2].freeNote.isEmpty && l[2].accounts.isEmpty && l[2].accountsNote == DashWords.unknown)
    }
    @Test @MainActor func vpnAndKeepAwakeShowOnlyWhileOn() throws {
        let s = DashPreview.mac.store; #expect(s.macs.awake?.isAwake == true && s.macs.facts.contains { $0.id == DashWords.vpnFor })
        var f = try #require(s.model.fleet); let i = try #require(f.macs.firstIndex { $0.id == "pro" }); f.macs[i].proxy?.state = .off; f.macs[i].awake?.awake = false; f.macs[i].awake?.holds = []; f.macs[i].awake?.otherHolders = []; f.macs[i].awake?.report = nil; s.model.fleet = f; s.draw()
        #expect(s.macs.awake == nil && !s.macs.facts.contains { $0.id == DashWords.vpnFor } && s.macs.isLive)
    }
    @Test @MainActor func aDriveSharedByTwoMacsIsShownOnce() throws {
        let s = DashPreview.mac.store, p = s.macs.storage; #expect(p.shared.count == 1 && p.shared.first?.about.contains("Pro and mini") == true); #expect(!p.drives.isEmpty && p.drives.allSatisfy { $0.macID == "pro" && $0.driveID != p.shared[0].driveID })
        #expect(p.chosen == nil); let nas = try #require(p.shared.first); s.pick(drive: nas.id); #expect(s.macs.storage.chosen?.id == nas.id)
        // It belongs to no one Mac, so it stays open when another Mac is picked. A Mac's own drive does not.
        s.open(mac: "mini"); #expect(s.macs.storage.chosen?.id == nas.id && s.macs.storage.shared.count == 1); s.pick(drive: s.macs.storage.drives[0].id); #expect(s.macs.storage.chosen != nil && s.macs.storage.space?.model.trace.isEmpty == false)
        s.open(mac: "pro"); #expect(s.macs.storage.chosen == nil); s.pick(drive: s.macs.storage.drives[0].id); s.pick(drive: nil); #expect(s.macs.storage.chosen == nil)
    }
    @Test @MainActor func aDriveUnderItsMinimumIsFirstAndSaysSo() throws {
        let s = DashPreview.mac.store; var f = try #require(s.model.fleet); let last = try #require(s.macs.storage.drives.last), i = try #require(f.macs[0].drives.firstIndex { $0.id == last.driveID }); f.macs[0].drives[i].freeBytes = 1_000_000_000
        s.model.fleet = f; s.draw(); let d = try #require(s.macs.storage.drives.first); #expect(d.id == last.id && d.level > .calm && d.note.contains("minimum"))
    }
    private static func mac(_ id: String, _ tools: [ToolVersion]?, os: String = "macOS 27.2", state: Freshness = .live) -> MacSnapshot { var m = PreviewData.fleet(needs: false).macs[0]; m.id = id; m.title = id; m.state = state; m.osVersion = os; m.tools = tools; return m }
    private static func tools(_ all: [MacSnapshot], of id: String) -> ToolsPicture { var f = PreviewData.fleet(needs: false); f.macs = all; f.me = all[0].id; return ToolsPicture(PanelFacts(f), all.first { $0.id == id }!) }
    private static func claude(_ v: String) -> ToolVersion { .init(id: "claude", title: "Claude Code", version: v, kind: .command) }
    private static let node = ToolVersion(id: "node", title: "Node", version: "24.1.0", kind: .command)

    @Test func aDifferenceIsMarkedAndOnlyDifferencesAreListed() throws {
        let p = Self.tools([Self.mac("one", [Self.claude("2.1.9"), Self.node]), Self.mac("two", [Self.claude("2.1.8"), Self.node]), Self.mac("three", [Self.claude("2.1.8")])], of: "one")
        #expect(p.columns.map(\.title) == ["one", "two", "three"] && p.differences.map(\.title) == ["Claude Code", "Node"] && p.notRead == nil)
        #expect(p.differences.last?.values == ["24.1.0", "24.1.0", MacsWords.notInstalled])
        let rows = try #require(p.groups.first { $0.title == MacsWords.commands }).rows; #expect(rows.map(\.mark) == ["2.1.8 on two and three", "Not installed on three"])
        #expect(p.groups.first { $0.title == MacsWords.developer }?.rows.map(\.title) == [MacsWords.system])
    }
    @Test func aMacThatCannotSayIsNeverDifferent() {
        // One does not reply, one runs an older version of the app, and one could not read this command.
        let p = Self.tools([Self.mac("one", [Self.claude("2.1.9")]), Self.mac("two", [Self.claude("")]), Self.mac("old", nil), Self.mac("away", [Self.claude("1.0.0")], os: "macOS 26.4", state: .lastKnown)], of: "one")
        #expect(p.differences.isEmpty && p.groups.flatMap(\.rows).allSatisfy { $0.mark == nil }); #expect(p.columns.map(\.id) == ["one", "two"] && p.notRead == MacsWords.notRead("old and away"))
        // What it had when it last replied can still be read, with its age.
        let away = Self.tools([Self.mac("one", [Self.claude("2.1.9")]), Self.mac("away", [Self.claude("1.0.0")], state: .lastKnown)], of: "away"); #expect(away.isKnown && away.checkedAt != nil && away.groups.first?.rows.first?.version == "1.0.0" && !away.canCompare)
        #expect(!Self.tools([Self.mac("one", nil)], of: "one").isKnown)
    }

    // MARK: Past periods
    private static let now = Date(timeIntervalSince1970: 1_798_000_000), week = 604_800.0
    /// `ago`: how many weeks before now it reset.
    private static func period(_ ago: Double, _ most: Double?, whole: Bool = true, account: String = "claude/a", full: Double? = nil) -> LimitPeriod {
        let end = now.addingTimeInterval(-ago * week); var p = LimitPeriod(account: account, window: "week", from: end.addingTimeInterval(-week), resetsAt: end, complete: whole); p.most = most; p.first100 = full.map { end.addingTimeInterval(-$0 * 3600) }; return p
    }
    private static func past(_ all: [LimitPeriod]) -> PastPeriods { PastPeriods(all, account: "claude/a", window: "week", seconds: week, now: now) }

    @Test func pastWeeksSayWhatWasUsedAndLost() {
        let p = Self.past([Self.period(0.5, 60), Self.period(1.5, 100, full: 30), Self.period(2.5, 30), Self.period(-0.5, 44), Self.period(0.5, 99, account: "claude/b")])      // in any order, with the running one and another account
        #expect(p.bars.map(\.used) == [30, 100, 60] && p.bars.map(\.id) == [0, 1, 2] && p.bars.map(\.lost) == [70, 0, 40]); #expect(p.bars[0].spoken.contains("70% unused") && p.bars[1].spoken.contains("all used by"))
        #expect(p.title == AccountsWords.pastLost("36%"))
        #expect(Self.past((0..<4).map { Self.period(Double($0) + 0.5, 100) }).title == AccountsWords.pastAll); #expect(Self.past((0..<4).map { Self.period(Double($0) + 0.5, 97) }).title == AccountsWords.pastLost("3%"))
    }
    @Test func aWeekReadInPartNeverSaysWhatWasLost() {
        let p = Self.past([Self.period(0.5, 40, whole: false), Self.period(1.5, 100, whole: false), Self.period(2.5, 50)])
        #expect(p.bars[2].lost == nil && p.bars[2].spoken.contains("not read in full") && !p.bars[2].spoken.contains("lost")); #expect(p.bars[1].isReached && p.bars[1].lost == 0); #expect(p.title.isEmpty)
    }
    @Test func aWeekNobodyReadKeepsItsPlace() {
        let p = Self.past([Self.period(0.5, 40), Self.period(3.5, 20)]); #expect(p.bars.map(\.used) == [20, nil, nil, 40]); #expect(p.bars[1].spoken.contains("not read in full"))
        #expect(Self.past([]).isEmpty && Self.past([Self.period(0.5, nil)]).isEmpty); #expect(Self.past((0..<30).map { Self.period(Double($0) + 0.5, 50) }).bars.count == 12)
    }
    @Test @MainActor func tokensStandInTheirProvidersPlaceAndAGapIsNeverNought() {
        let p = DashPreview.usage.store.usage; #expect(p.bars.allSatisfy { b in b.tokens == nil || abs(b.value(.new) + b.value(.cached) - b.tokens!) < 1 })
        for i in p.bars.indices { let s = p.stack(i, .new); #expect(abs(s.reduce(0) { $0 + $1.value } - p.bars[i].value(.new)) <= max(1, p.bars[i].value(.new) * 0.002)) }
        #expect(DashPreview.uncounted.store.usage.bars.allSatisfy { $0.tokens == nil } && !DashPreview.uncounted.store.usage.figures.isEmpty)
    }
    @Test @MainActor func pastWeeksStayWhateverLimitIsChosen() {
        let s = DashPreview.weeks.store; #expect(s.accounts.hasPast && s.accounts.past.bars.count == 9); s.show(account: "claude/a", meter: "5h"); #expect(s.accounts.past.bars.count == 9)
        // Before the first answer nothing is said to be missing.
        let fresh = DashStore(model: s.model, part: .limits); fresh.draw(force: true); #expect(fresh.accounts.past.isEmpty && fresh.accounts.pastProblem == nil)
    }

    // MARK: Tokens
    @Test @MainActor func tokensCanBeSplitByApp() throws {
        let s = DashPreview.byApp.store; #expect(DashStore.groups.contains(.app) && s.query.by == .app && s.query.app == nil); #expect(s.usage.rows?.map(\.title) == ["T3 Code", "Terminal", "Claude app", "App not known"])
        let first = try #require(s.usage.rows?.first); s.only(first); #expect(s.query.app == "T3 Code" && s.place.group == .project); s.back(); #expect(s.query.app == nil && s.place.group == .app)
    }
}

/// The line about GitHub says one thing, and only a refused sign-in asks for the person.
struct GitHubPictureTests {
    static let now = Date(timeIntervalSince1970: 1_798_000_000)
    @MainActor static func mac(_ i: Int) -> GitHubMac { PagesPreview.gitHub("m\(i)", i, now) }
    @Test @MainActor func workThatWasNotPushedIsNormal() throws {
        let p = try #require(GitHubPicture(Self.mac(0), title: "Pro", now: Self.now))
        #expect(p.who == "sam-taylor"); #expect(p.fact == MacsWords.gitOpen(2)); #expect(!p.needsPerson && p.commands.isEmpty)
        #expect(p.rows.map(\.isLoose) == [true, true, false, false, false]); #expect(p.rows.first { $0.name == "friends/shared-notes" }?.push == MacsWords.gitNo); #expect(p.rows.first { $0.name == "friends/map-tiles" }?.push == MacsWords.gitLikely)
        #expect(p.notes == [MacsWords.gitLikelyWhy, MacsWords.gitNoAddress(1), MacsWords.gitNotChecked(6)])
    }
    @Test @MainActor func aCommitOnSeveralCopiesCountsOnce() throws {
        let work = try #require(GitHubPicture(Self.mac(0), title: "Pro", now: Self.now)?.rows.first { $0.name == "sam-taylor/recipes" }?.work)
        #expect(work.contains(MacsWords.gitCommits(9)) && !work.contains(MacsWords.gitCommits(12))); #expect(!work.contains("task-1") && work.contains(MacsWords.gitCopies(5)))
    }
    @Test @MainActor func aRefusedSignInComesFirstAndHasItsCommand() throws {
        let p = try #require(GitHubPicture(Self.mac(1), title: "mini", now: Self.now))
        #expect(p.needsPerson && p.fact == MacsWords.gitAgain); #expect(p.commands == ["gh auth login --hostname github.com"])
    }
    @Test @MainActor func aMacWithoutTheCommandIsNoWarning() throws {
        var m = Self.mac(2); let loose = try #require(GitHubPicture(m, title: "Air", now: Self.now)); #expect(loose.fact == MacsWords.gitOpen(1) && !loose.needsPerson && loose.who == MacsWords.github)
        m.repos = []; #expect(GitHubPicture(m, title: "Air", now: Self.now)?.fact == MacsWords.gitNoTool)
    }
    /// The account may push, but git signs in with something else. Nobody tried it, so no words on the page may say that it can.
    @Test @MainActor func likelyIsNeverAYes() throws {
        let m = Self.mac(3), p = try #require(GitHubPicture(m, title: "x", now: Self.now)); #expect(m.repos.allSatisfy { $0.push == .likely })
        #expect(p.fact == MacsWords.gitWorks && p.rows.allSatisfy { $0.push == MacsWords.gitLikely } && p.notes.contains(MacsWords.gitLikelyWhy))
        for l in ["en-GB", "zh-Hans", "ja"] { let w = Language(l, in: .module), yes = try #require(w.text("Macs.git.yes", [])), likely = try #require(w.text("Macs.git.likely", [])); #expect(!likely.localizedCaseInsensitiveContains(yes), "\(l): \(likely)") }
        #expect(GitHubPicture(Self.mac(4), title: "x", now: Self.now)?.fact == MacsWords.gitCanPush(2))
    }
    /// What GitHub said long ago, or did not say now, is not said as if it were so now.
    @Test @MainActor func anOldAnswerIsNotSaidAsNow() throws {
        var m = Self.mac(4); m.why = .offline; let at = try #require(m.logins[0].at); #expect(GitHubPicture(m, title: "x", now: Self.now)?.fact == MacsWords.gitWorked(Figures.when(at, now: Self.now)))
        m.logins[0].state = .unknown; #expect(GitHubPicture(m, title: "x", now: Self.now)?.fact == MacsWords.gitNoAnswer)
        #expect(GitHubPicture(Self.mac(4), title: "x", now: Self.now.addingTimeInterval(3 * 86400))?.fact == MacsWords.gitNoAnswer)
    }
    /// Another Mac sends names and servers as text.
    @Test @MainActor func aStrangeNameOrServerDoesNoHarm() throws {
        var m = Self.mac(1); m.logins[0].host = "github.com; echo x"; m.logins[0].name = "sam\u{202E}\ntaylor"; m.repos[0].name = "a/b\u{202E}\nc"
        let p = try #require(GitHubPicture(m, title: "x", now: Self.now)); #expect(p.commands.isEmpty)
        #expect(([p.who] + p.rows.map(\.name)).allSatisfy { !$0.unicodeScalars.contains { $0.value == 0x202E || $0.value == 10 } })
    }
    @Test @MainActor func nothingIsSaidOfAMacThatWasNotAsked() { #expect(GitHubPicture(GitHubMac(id: "x", title: "x"), title: "x") == nil) }
    /// What was not read is not called nothing.
    @Test @MainActor func notReadIsNotNothing() throws {
        var m = Self.mac(3); #expect(GitHubPicture(m, title: "x", now: Self.now)?.rows.first?.work.contains(MacsWords.gitNothing) == true)
        for i in m.repos.indices { m.repos[i].unpushed = nil; m.repos[i].copies[0].unpushed = nil }
        #expect(GitHubPicture(m, title: "x", now: Self.now)?.rows.contains { $0.work.contains(MacsWords.gitNothing) } == false)
    }
}
