import Foundation
import Testing
@testable import AppUI
import HelperCore

private let startOfNews = Date(timeIntervalSince1970: 1_800_000_000)
private func item(_ kind: NoticeKind, _ code: String) -> Notice {
    var n = Notice(kind, code, id: "item-" + code, at: startOfNews, until: startOfNews + 600)
    switch kind {
    case .finished: n.tool = "codex"; n.project = "Meadow"; n.minutes = 32
    case .limits, .expiring: n.provider = "codex"; n.window = code == "unused" ? "week" : "5h"; n.left = 82; n.resetsAt = startOfNews + 3600
    case .provider: n.provider = "codex"
    default: break
    }
    return n
}

// The helper hands each group out once. Looking at a window leaves Keep awake alone.
@MainActor private final class NewsDesk: NewsSource, NoticeSource, NoticeCentre {
    var groups: [NoticeGroup] = [], actions: [String] = [], early: [Bool] = [], checks = 0, asked = 0, looking = false
    var allowed = NoticeAccess(isAllowed: true, desktop: true, sound: true)
    var shown: [(id: String, title: String, body: String, sound: Bool)] = [], removed: [String] = [], requests: [NoticeText] = []
    func put(_ notices: [Notice], sound: Bool = true) { groups.append(NoticeGroup(id: "g\(groups.count)", notices: notices, sound: sound)) }
    func isReady() -> Bool { checks += 1; return !groups.isEmpty }
    func news(_ action: String, early: Bool) async -> [NoticeGroup]? {
        actions.append(action); self.early.append(early)
        if action == "seen" { groups.removeAll { $0.notices.first?.known != .awake }; return [] }
        guard action == "take" else { return nil }; defer { groups = [] }; return groups
    }
    func access() async -> NoticeAccess { asked += 1; return allowed }
    func add(_ id: String, _ text: NoticeText) async throws { requests.append(text) }
    func remove(_ ids: [String]) { removed += ids }
    func sender(with batch: NoticeSender? = nil) -> NewsSender {
        NewsSender(source: self, isLookedAt: { self.looking }, isBusy: { [weak batch] in batch?.isGathering == true }, access: { await self.access() },
                   show: { self.shown.append(($0, $1, $2, $3)) }, remove: { self.remove($0) })
    }
    func settle() async { for _ in 0..<300 { await Task.yield() } }

    // One local request, with the same clock for the helper and the sender.
    var now = startOfNews, waiting: CheckedContinuation<Void, Never>?, notes = NoticeLedger(), needs: [NeedItem] = []
    var clock: NoticeClock { NoticeClock(now: { self.now }, sleep: { seconds in
        await withCheckedContinuation { self.waiting = $0 }; try Task.checkCancellation(); self.now += seconds
    }) }
    func wake() { let c = waiting; waiting = nil; c?.resume() }
    var desk: NeedDesk { NeedDesk(source: "a", state: .live, at: now, on: true) }
    var fleet: FleetSnapshot {
        var m = MacSnapshot(id: "a", title: "Willow", takenAt: now); m.desk = desk
        return FleetSnapshot(me: "a", macs: [m], accounts: [], needs: needs, events: [])
    }
    func list(of mac: String?) async -> NoticeList? { NoticeList(needs: needs, desk: desk) }
    func ledger(_ action: String, _ l: NoticeLedger?) async -> (ledger: NoticeLedger, did: Bool)? { if let l { notes = l }; return (notes, true) }
    func gather(_ batch: NoticeSender) async {
        batch.update(fleet, isLive: true); await settle()
        var q = NeedItem(id: "n1", mac: "a", text: "PaintTheHedges", by: "codex", ref: nil, createdAt: now)
        q.source = "a"; q.to = "a"; q.kind = NeedItem.asked; needs = [q]; batch.update(fleet, isLive: true); await settle()
    }
}

@MainActor @Suite struct NewsTests {
    private let titles: [(NoticeKind, String, String)] = [
        (.finished, "finished", "News.finished"), (.finished, "limit", "News.finished.limit"), (.finished, "error", "News.finished.error"), (.finished, "stopped", "News.finished.stopped"),
        (.expiring, "unused", "News.expiring"), (.limits, "used_up", "News.limits.usedUp"), (.limits, "reset", "News.limits.reset"),
        (.drive, "missing", "News.drive.missing"), (.drive, "low", "News.drive.low"), (.mac, "away", "News.mac"), (.provider, "incident", "News.provider")
    ]
    private let reasons = ["heat": "Notifier.heat.thisMacIsHot", "battery": "Notifier.battery.theBatteryIsLow", "battery_unknown": "Notifier.battery_unknown.theBatteryLevelIs", "low_power": "Notifier.low_power.lowPowerModeIs", "mains": "Helper.awake.clears.mains", "other": "Notifier.other.thisMacMaySleep", "refused": "Notifier.other.thisMacMaySleep"]
    private func check(_ title: String, _ body: String, _ code: String) {
        #expect(title.isEmpty == false && title != code && body != code, "\(code)")
        for key in ["News.", "Notice.", "Notifier.", "Panel.", "item-", "%1$", "used_up", "battery_unknown", "low_power"] { #expect((title + body).contains(key) == false, "\(code) \(key)") }
    }
    @Test func everyKindAndCodeHasWordsInTheCurrentLanguage() {
        for (kind, code, key) in titles {
            let text = NewsWords.text([item(kind, code)], now: startOfNews); check(text.title, text.body, code)
            #expect(text.title == say(key) && text.body.isEmpty == false, "\(code)")
        }
        for (code, key) in reasons {
            let text = NewsWords.text([item(.awake, code)], now: startOfNews); check(text.title, text.body, code)
            #expect(text.title == say("Notifier.keepAwakePaused") && text.body == say(key))
        }
        let need = NoticeText(new: 1, returning: 0); check(need.title, need.body, NeedItem.asked); #expect(need.title == say("Notice.title", 1))
        let fallback = NewsWords.text([item(.need, NeedItem.asked)], now: startOfNews); check(fallback.title, fallback.body, NeedItem.asked)
    }
    @Test(arguments: ["en-GB", "zh-Hans", "ja"]) func everyLanguageHasItsOwnWordsForTheCodes(_ code: String) throws {
        // NewsWords uses Language.current. Check the catalogue too, as a missing translation falls back to English.
        let l = Language(code, in: .module), forms = try LanguageTests.texts(LanguageTests.folder.appending(path: "\(code).xcstrings"))
        let keys = titles.map { $0.2 } + Array(reasons.values) + ["News.drive.low.body", "News.drive.missing.body", "News.mac.body", "Notifier.keepAwakePaused", "Panel.period.fiveHours", "Panel.period.week", "Panel.resets", "News.left", "News.many", "News.more", "Notice.title", "Notice.body", "Notice.body.youAskedToSee.one", "Notice.body.youAskedToSee.more"]
        for key in keys {
            let own = try #require(forms[key], "\(code) \(key)"); #expect(own.isEmpty == false && own.values.allSatisfy { !$0.isEmpty && $0 != key })
            let values: [any Sayable]
            switch key { case "News.many", "News.more", "Notice.title": values = [3]; case "News.left": values = ["82%"]; case "Panel.resets": values = ["15:00"]; case "Notice.body": values = [AppName.current]; default: values = [] }
            let words = try #require(l.text(key, values), "\(code) \(key)"); #expect(words.isEmpty == false && words != key && words.contains("%1$") == false)
        }
    }
    @Test func oneTitleCountsAllAndFourLinesIncludeTheRest() {
        let all = [item(.drive, "low"), item(.mac, "away"), item(.drive, "missing"), item(.provider, "incident"), item(.finished, "error"), item(.limits, "reset")]
        for count in [2, 4, 5, 6] {
            let text = NewsWords.text(Array(all.prefix(count)), now: startOfNews), lines = text.body.components(separatedBy: "\n")
            #expect(text.title == say("News.many", count) && text.title.contains(String(count))); #expect(lines.count == min(count, 4))
            let shown = count > 4 ? 3 : count
            for (line, n) in zip(lines, all.prefix(shown)) { #expect(line.contains(NewsWords.one(n, startOfNews).title)) }
            if count > 4 { #expect(lines.last == say("News.more", count - shown) && lines.last?.contains(String(count - shown)) == true) }
        }
    }
    @Test func nothingReadyAsksNobodyAndReadyNewsIsShownOnce() async {
        let d = NewsDesk(), sender = d.sender(); sender.update(isPaused: false); await d.settle()
        #expect(d.checks > 0 && d.actions.isEmpty && d.asked == 0 && d.shown.isEmpty)
        let n = item(.drive, "low"), text = NewsWords.one(n, startOfNews); d.put([n])
        sender.update(isPaused: false); await d.settle(); sender.update(isPaused: false); await d.settle()
        #expect(d.actions == ["take"] && d.early == [false] && d.asked == 1 && d.shown.count == 1)
        #expect(d.shown.first?.title == text.title && d.shown.first?.body == text.body)
    }
    @Test func lookingMarksTheNewsSeenWithoutShowingIt() async {
        for open in [true, false] {
            let d = NewsDesk(), sender = d.sender(); d.put([item(.mac, "away")]); d.looking = open
            if open { sender.update(isPaused: false) } else { sender.looked() }; await d.settle()
            #expect(d.actions.first == "seen" && d.groups.isEmpty && d.shown.isEmpty && d.asked == 0)
        }
    }
    @Test func refusedPermissionShowsNothing() async {
        let d = NewsDesk(), sender = d.sender(); d.allowed.isAllowed = false; d.put([item(.drive, "low")])
        sender.update(isPaused: false); await d.settle(); #expect(d.asked == 1 && d.shown.isEmpty)
    }
    @Test(arguments: [true, false], [true, false]) func soundNeedsBothTheGroupAndMacOS(_ group: Bool, _ system: Bool) async {
        let d = NewsDesk(), sender = d.sender(); d.allowed.sound = system; d.put([item(.finished, "finished")], sound: group)
        sender.update(isPaused: false); await d.settle(); #expect(d.shown.map(\.sound) == [group && system])
    }
    @Test func notificationCentreAndLockScreenAloneAreSilent() async {
        for centre in [true, false] {
            let d = NewsDesk(), sender = d.sender(); d.allowed = NoticeAccess(isAllowed: true, centre: centre, lockScreen: !centre, sound: true)
            d.put([item(.drive, "low")]); sender.update(isPaused: false); await d.settle(); #expect(d.shown.map(\.sound) == [false])
        }
    }
    @Test func keepAwakeHasItsOwnIdAndGoesWhenThePauseEnds() async {
        let d = NewsDesk(), sender = d.sender(); d.put([item(.awake, "heat")]); d.put([item(.drive, "missing")])
        sender.update(isPaused: true); await d.settle()
        #expect(d.shown.count == 2 && d.shown.first?.id == "awake" && d.shown.last?.id != "awake" && d.removed.isEmpty)
        sender.update(isPaused: false); await d.settle(); #expect(d.removed == ["awake"])
    }
    @Test(arguments: [false, true]) func newsWaitsForARequestAndGoesWithItAsExtraLines(_ paused: Bool) async throws {
        let d = NewsDesk(), batch = NoticeSender(source: d, centre: d, state: NoticeState(), clock: d.clock, isLookedAt: { false }, reread: {})
        let sender = d.sender(with: batch); batch.also = { await sender.along() }; batch.settled = { sender.update(isPaused: paused) }
        defer { d.wake() }; await d.gather(batch); try #require(batch.isGathering && d.waiting != nil)
        let extra = [item(.drive, "missing"), item(.mac, "away")]; if paused { d.put([item(.awake, "heat")]) }
        d.put(extra); sender.update(isPaused: paused); await d.settle()
        #expect(d.checks > 0 && d.actions.isEmpty && d.requests.isEmpty && d.shown.isEmpty)
        d.wake(); await d.settle()
        #expect(d.actions.first == "take" && d.early.first == true && d.requests.count == 1)
        #expect(d.shown.map(\.id) == (paused ? ["awake"] : []))
        if !paused { #expect(d.actions == ["take"]) }
        let t = try #require(d.requests.first), own = NoticeText(new: 1, returning: 0)
        #expect(t.title == own.title && t.body == own.body + "\n" + NewsWords.lines(extra, startOfNews)); #expect(t.body.contains("PaintTheHedges") == false)
        let ledger = String(decoding: try Wire.encoder().encode(d.notes), as: UTF8.self)
        #expect(d.notes.delivery?.members == ["a/n1"] && ledger.contains("PaintTheHedges") == false && ledger.contains("Willow") == false)
    }
    /// The menu opens at once with the page in it, and what the page says is put in when it is known.
    @Test func theMenuOfAnAccountEndsWithItsStatusPage() async throws {
        let s = PanelPreview.busy.store, name = "news.\(UUID().uuidString)", o = OpenAccountStore(defaults: try #require(UserDefaults(suiteName: name))); defer { UserDefaults().removePersistentDomain(forName: name) }
        await StatusPages.shared.look(["claude", "codex", "antigravity"], s.model)
        for (id, note) in [("claude/a", say("Status.working")), ("codex/a", say("Status.incident.named", "Slower answers in Codex")), ("antigravity/a", say("Status.part"))] {
            let m = PanelMenu(); OpenAccountMenu.fill(m, id, s, o); let i = try #require(m.items.last); #expect(i.title == say("Status.page") && i.subtitle == note && i.isEnabled, "\(id)")
        }
    }
    @Test func settingsEndsWithAboutAndItsTwoPlainLinks() {
        #expect(SettingsTab.window.contains(.notifications) && SettingsTab.window.last == .about)
        let urls = AboutTab.links.map { $0.to }
        #expect(urls.map(\.absoluteString).sorted() == ["https://x.com/amargandhi", "https://github.com/amargandhi"].sorted())
        #expect(urls.allSatisfy { $0.query == nil && $0.fragment == nil })
    }

    /// Taking the notification of Keep awake away is asked for once, and again only after one was shown.
    @Test func keepAwakeIsTakenAwayOnceAndAgainAfterEachOne() async {
        let desk = NewsDesk(), sender = desk.sender()
        for _ in 0..<5 { sender.update(isPaused: false); await desk.settle() }; #expect(desk.removed == ["awake"])      // from before this start
        desk.put([item(.awake, "heat")]); sender.update(isPaused: true); await desk.settle(); #expect(desk.shown.map(\.id) == ["awake"] && desk.removed == ["awake"])
        sender.update(isPaused: true); await desk.settle(); #expect(desk.removed == ["awake"])
        for _ in 0..<3 { sender.update(isPaused: false); await desk.settle() }; #expect(desk.removed == ["awake", "awake"])
        // It comes when the pause is over already. The next reading takes it away.
        desk.put([item(.awake, "battery")]); sender.update(isPaused: false); await desk.settle(); #expect(desk.shown.count == 2 && desk.removed.count == 2)
        for _ in 0..<3 { sender.update(isPaused: false); await desk.settle() }; #expect(desk.removed.count == 3)
    }
    /// The mailbox is looked at while it is on or has notes to take away, and once more after that.
    @Test func theMailboxIsOnlyLookedAtWhileItHasSomethingToDo() {
        final class Box { var e: MailErrand? }
        let b = Box(); var turn = MailTurn { b.e }; func isNeeded() -> Bool { turn.isNeeded() }
        #expect(isNeeded()); #expect(!isNeeded() && !isNeeded())
        b.e = MailErrand(on: false, mine: nil, others: [], drop: []); #expect(!isNeeded())
        b.e?.on = true; #expect(isNeeded() && isNeeded())
        b.e?.on = false; b.e?.drop = ["a.note"]; #expect(isNeeded() && isNeeded())
        b.e?.drop = []; #expect(isNeeded()); #expect(!isNeeded())
        b.e?.on = true; #expect(isNeeded()); b.e = nil; #expect(isNeeded()); #expect(!isNeeded())
    }
}
