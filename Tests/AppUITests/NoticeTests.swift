import Foundation
import Testing
import UserNotifications
@testable import AppUI
import HelperCore

/// A clock that moves only when a test moves it.
@MainActor private final class Hands {
    var now = Date(timeIntervalSince1970: 1_800_000_000); private var sleeping: [(at: Date, go: CheckedContinuation<Void, Never>)] = []
    var clock: NoticeClock { NoticeClock(now: { self.now }, sleep: { s in let t = self.now.addingTimeInterval(s); await withCheckedContinuation { self.sleeping.append((t, $0)) }; try Task.checkCancellation() }) }
    func settle() async { for _ in 0..<300 { await Task.yield() } }
    func pass(_ s: TimeInterval) async { await settle(); now += s; let due = sleeping.filter { $0.at <= now }; sleeping.removeAll { $0.at <= now }; due.forEach { $0.go.resume() }; await settle() }
    func end() { sleeping.forEach { $0.go.resume() }; sleeping = [] }
}
@MainActor private final class Centre: NoticeCentre {
    var allowed = NoticeAccess(isAllowed: true, desktop: true, centre: true, lockScreen: true, sound: true), sent: [(id: String, text: NoticeText)] = [], shown: Set<String> = [], removed: [String] = [], isFailing = false, gate: CheckedContinuation<Void, Never>?, isSlow = false, asked = 0
    func access() async -> NoticeAccess { asked += 1; return allowed }
    func add(_ id: String, _ text: NoticeText) async throws { if isSlow { await withCheckedContinuation { gate = $0 } }; if isFailing { throw Failure(.failed, "no") }; sent.append((id, text)); shown.insert(id) }
    func remove(_ ids: [String]) { removed += ids; shown.subtract(ids) }
}
/// The helpers of three Macs and this one's notes.
@MainActor private final class Helpers: NoticeSource {
    var lists: [String: NoticeList] = [:], ledger: NoticeLedger? = NoticeLedger(), silent: Set<String> = [], settings: NeedItem?
    func list(of mac: String?) async -> NoticeList? { guard !silent.contains(mac ?? "a"), var l = lists[mac ?? "a"] else { return nil }; if mac == nil, let settings { l.needs.append(settings) }; return l }
    func ledger(_ action: String, _ l: NoticeLedger?) async -> (ledger: NoticeLedger, did: Bool)? {
        guard var k = ledger else { return nil }
        switch action {
        case "keep": k.considered = l!.considered; k.causes = l!.causes; k.isUpgraded = l!.isUpgraded
        case "try": guard k.mayTry(at: l!.delivery!.at) else { return (k, false) }; k.delivery = l!.delivery; k.considered = l!.considered
        case "end": guard k.delivery?.id == l!.delivery?.id else { return (k, false) }; k.delivery!.outcome = l!.delivery!.outcome
        default: break }
        ledger = k; return (k, true)
    }
}
@MainActor private final class Desk {
    let hands = Hands(), centre = Centre(), helpers = Helpers(), state = NoticeState(); var isLookedAt = false, isLive = true, settings: SetupRequest?, sender: NoticeSender!, reads = 0
    init(on: Bool = true, sound: Bool = false) {
        for m in ["a", "b", "c"] { helpers.lists[m] = NoticeList(needs: [], desk: NeedDesk(source: "S" + m, state: .live, at: hands.now, on: on, target: m == "a" ? "local" : "Sa", sound: sound)) }
        start()
    }
    func start() { sender = NoticeSender(source: helpers, centre: centre, state: state, clock: hands.clock, isLookedAt: { [unowned self] in isLookedAt }, reread: { [unowned self] in reads += 1; sender.update(fleet, isLive: isLive) }) }
    var fleet: FleetSnapshot {
        var macs = ["a", "b", "c"].map { id in var m = MacSnapshot(id: id, title: id); m.state = helpers.silent.contains(id) ? .lastKnown : .live; m.desk = helpers.lists[id]!.desk; if m.state != .live { m.desk!.state = .lastKnown }; return m }
        if let settings { macs[0].setup = SetupGlance(access: "run", chosen: 0, total: 1, left: [], progress: nil, agentChanges: [], asked: settings) }
        return FleetSnapshot(me: "a", macs: macs, accounts: [], needs: ["a", "b", "c"].flatMap { helpers.lists[$0]!.needs }, events: [])
    }
    func read() async { sender.update(fleet, isLive: isLive); await hands.settle() }
    @discardableResult func ask(_ id: String, on m: String = "a", cause: String? = nil, kind: String? = "request", to: String? = "Sa", by: String = "claude") -> String {
        var n = NeedItem(id: id, mac: m, text: "secret words", by: by, ref: "/secret", createdAt: hands.now, clearedAt: nil, snoozedUntil: nil); n.kind = kind; n.source = "S" + m; n.to = to; n.cause = cause; helpers.lists[m]!.needs.append(n); return n.key
    }
    func clear(_ id: String, on m: String = "a") { helpers.lists[m]!.needs.removeAll { $0.id == id } }
    func snooze(_ id: String, _ s: TimeInterval) { let i = helpers.lists["a"]!.needs.firstIndex { $0.id == id }!; helpers.lists["a"]!.needs[i].snoozedUntil = hands.now + s }
    func pass(_ s: TimeInterval) async { await hands.pass(s) }
    var titles: [String] { centre.sent.map(\.text.title) }
}

@MainActor @Suite struct NoticeTests {
    /// Choices an agent asks for are a request too. They are answered in Set-up.
    @Test func settingsAnAgentAsksForNotifyOnce() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); let a = SetupRequest(by: "codex", run: nil, fields: [], each: false, at: d.hands.now); d.settings = a; d.helpers.settings = .settings(a.id, at: a.at, desk: d.helpers.lists["a"]!.desk, mac: "")
        await d.read(); await d.pass(10); #expect(d.titles == [say("Notice.title", 1)]); let id = d.centre.sent[0].id
        #expect(d.sender.isAboutSettings(id) && !d.sender.isAboutSettings("other")); await d.read(); await d.pass(30); #expect(d.titles.count == 1)
        d.settings!.state = .approved; await d.read(); #expect(d.centre.shown.isEmpty)
    }
    @Test func twoRequestsAreOneNotice() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("1"); await d.read(); await d.pass(6); d.ask("2"); await d.read(); await d.pass(3.9); #expect(d.centre.sent.isEmpty)
        await d.pass(0.1); #expect(d.titles == [say("Notice.title", 2)] && d.centre.sent[0].text.sound == false && d.centre.shown.count == 1)
        await d.pass(2); d.clear("1"); await d.read(); #expect(d.centre.shown.isEmpty && d.titles.count == 1)                      // taken back, never corrected
        await d.pass(290); d.ask("3"); await d.read(); await d.pass(30); #expect(d.titles.count == 1)                             // within fifteen minutes: the menu only
        await d.pass(600); d.ask("4"); await d.read(); await d.pass(10); #expect(d.titles == [say("Notice.title", 2), say("Notice.title", 1)])
    }
    @Test func nothingWrittenByAnyoneIsInIt() {
        for t in [NoticeText(new: 1, returning: 0, sound: true), NoticeText(new: 0, returning: 1, sound: true), NoticeText(new: 0, returning: 3), NoticeText(new: 2, returning: 1, sound: true)] {
            let c = t.content; #expect(c.subtitle.isEmpty && c.userInfo.isEmpty && c.attachments.isEmpty && c.badge == nil && c.threadIdentifier == "requests" && c.categoryIdentifier == "requests" && c.interruptionLevel == .active)
            #expect((c.sound != nil) == (t.new > 0 && t.sound)); #expect(c.title.split(separator: " ").count <= 6 && c.body.split(separator: " ").count <= 12)
        }
        #expect(NoticeText(new: 1, returning: 0).content.title == say("Notice.title", 1) && NoticeText(new: 2, returning: 1).content.title == say("Notice.title", 3)); #expect(NoticeText(new: 0, returning: 1).content.body == "You asked to see this request again.")
        let k = NoticeText.categories.first!; #expect(NoticeText.categories.count == 1 && k.actions.isEmpty && k.hiddenPreviewsBodyPlaceholder == NoticeText.hidden && k.options.isEmpty)
    }
    @Test func onlyAnAgentsRequestSentHere() async {
        let d = Desk(); defer { d.hands.end() }; await d.read()
        d.ask("move", kind: nil, to: nil, by: NeedItem.helper); d.ask("old", kind: nil); d.ask("quiet", to: nil); d.ask("elsewhere", to: "Sb"); d.ask("there", on: "b"); d.helpers.lists["b"]!.desk.target = "Sc"      // that Mac now sends elsewhere
        await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty && d.centre.asked == 0)
        d.ask("yes", on: "c"); await d.read(); await d.pass(10); #expect(d.titles == [say("Notice.title", 1)])
    }
    @Test func soundIsOneChoiceAndForNewRequests() async {
        for (sound, allowed, want) in [(true, NoticeAccess(isAllowed: true, desktop: true, sound: true), true), (true, NoticeAccess(isAllowed: true, desktop: true), false), (true, NoticeAccess(isAllowed: true, centre: true, sound: true), false), (false, NoticeAccess(isAllowed: true, desktop: true, sound: true), false)] {
            let d = Desk(sound: sound); d.centre.allowed = allowed; await d.read(); d.ask("1"); await d.read(); await d.pass(10); #expect(d.centre.sent.first?.text.sound == want); d.hands.end()
        }
    }
    @Test func whatWasThereBeforeInterruptsNobody() async {
        let d = Desk(); defer { d.hands.end() }; d.ask("1"); d.ask("2", on: "b"); await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty)       // at launch
        d.helpers.silent = ["b"]; await d.read(); d.ask("3", on: "b"); d.helpers.silent = []; await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty)       // a Mac that comes back
        d.helpers.lists["a"]!.desk.on = false; await d.read(); d.ask("4"); await d.read(); d.helpers.lists["a"]!.desk.on = true; await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty)       // switched on again
        d.sender.willSleep(); d.ask("5"); await d.pass(60); d.sender.didWake(); await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty)       // after sleep
        d.ask("6"); await d.read(); await d.pass(10); #expect(d.titles == [say("Notice.title", 1)])
        d.hands.end(); d.start(); await d.read(); await d.pass(20); #expect(d.titles.count == 1)       // the app again
    }
    @Test func aSnoozeComesBackOnceAndSilently() async {
        let d = Desk(sound: true); defer { d.hands.end() }; d.ask("1"); await d.read()
        d.snooze("1", 600); await d.read(); await d.pass(300); d.snooze("1", 3600); await d.read(); await d.pass(400); #expect(d.centre.sent.isEmpty)       // the later time replaced the first
        await d.pass(3201); #expect(d.reads > 0); await d.pass(10); #expect(d.titles == [say("Notice.title", 1)] && d.centre.sent[0].text == NoticeText(new: 0, returning: 1) && !d.centre.sent[0].text.sound)
        await d.read(); await d.pass(3000); #expect(d.titles.count == 1)
        d.snooze("1", 60); await d.read(); d.clear("1"); await d.read(); await d.pass(80); #expect(d.titles.count == 1)       // settled first
        d.ask("2"); await d.pass(400); await d.read(); d.snooze("2", 60); await d.read(); d.sender.willSleep(); await d.pass(70); d.sender.didWake(); await d.read(); await d.pass(30); #expect(d.titles.count == 1)       // slept through
    }
    @Test func theSameWaitInterruptsOnce() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("1", cause: "drive/x"); d.ask("2", on: "b", cause: "drive/x"); await d.read(); await d.pass(10); #expect(d.titles == [say("Notice.title", 2)])
        await d.pass(1000); d.clear("1"); d.ask("3", cause: "drive/x"); await d.read(); await d.pass(10); #expect(d.titles.count == 1)
        d.helpers.silent = ["b"]; d.clear("3"); await d.read(); d.helpers.silent = []; await d.read(); d.ask("4", cause: "drive/x"); await d.read(); await d.pass(10); #expect(d.titles.count == 1)       // 2 still waits
        d.clear("2", on: "b"); d.clear("4"); await d.read(); d.ask("5", cause: "drive/x"); await d.read(); await d.pass(10); #expect(d.titles.count == 2)
    }
    @Test func lookingIsEnough() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("1"); await d.read(); await d.pass(5); d.sender.looked(); await d.pass(10); #expect(d.centre.sent.isEmpty)
        d.isLookedAt = true; d.ask("2"); await d.read(); d.isLookedAt = false; await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty)
        d.ask("3"); await d.read(); await d.pass(10); #expect(d.centre.shown.count == 1); d.sender.looked(); #expect(d.centre.shown.isEmpty)
    }
    @Test func whateverChangesInTheTenSecondsCounts() async {
        func one(_ change: (Desk) -> Void) async -> Int { let d = Desk(); await d.read(); d.ask("1"); await d.read(); change(d); await d.pass(10); let n = d.centre.sent.count; d.hands.end(); return n }
        #expect(await one { _ in } == 1); #expect(await one { $0.clear("1") } == 0); #expect(await one { $0.snooze("1", 60) } == 0)       // only the helper knows yet
        #expect(await one { $0.helpers.lists["a"]!.desk.on = false } == 0); #expect(await one { $0.helpers.lists["a"]!.desk.target = "Sb" } == 0); #expect(await one { $0.centre.allowed.isAllowed = false } == 0); #expect(await one { $0.centre.allowed = NoticeAccess(isAllowed: true) } == 0)
        #expect(await one { $0.helpers.silent = ["a"] } == 0); #expect(await one { $0.helpers.ledger = nil } == 0); #expect(await one { $0.isLookedAt = true } == 0)
        // A Mac that stops answering takes only its own with it.
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("1"); d.ask("2", on: "b"); await d.read(); d.helpers.silent = ["b"]; await d.pass(10); #expect(d.titles == [say("Notice.title", 1)])
    }
    @Test func aNoticeThatIsLateIsTakenBack() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("1"); await d.read(); d.centre.isSlow = true; await d.pass(10); d.clear("1"); await d.read(); d.centre.gate?.resume(); await d.hands.settle()
        #expect(d.centre.sent.count == 1 && d.centre.shown.isEmpty && d.helpers.ledger?.delivery?.outcome == "withdrawn")
    }
    @Test func aFailureIsSaidOnceAndNotTriedAgain() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("1"); d.centre.isFailing = true; await d.read(); await d.pass(10); #expect(d.state.trouble == NoticeState.unavailable && d.helpers.ledger?.delivery?.outcome == "failed")
        d.centre.isFailing = false; await d.read(); await d.pass(1000); await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty); d.ask("2"); await d.read(); await d.pass(10); #expect(d.titles.count == 1 && d.state.trouble == nil)
    }
    @Test func aCrashAfterTheTryStillCounts() async {
        let d = Desk(); defer { d.hands.end() }; let k = d.ask("1"); d.helpers.ledger!.delivery = .init(id: "x", members: [k], at: d.hands.now); await d.read(); d.ask("2"); await d.read(); await d.pass(20); #expect(d.centre.sent.isEmpty)
        #expect(d.centre.removed.contains("needs-you")); let n = d.centre.removed.filter { $0 == "needs-you" }.count; d.hands.end(); d.start(); await d.read(); #expect(d.centre.removed.filter { $0 == "needs-you" }.count == n)
    }
    @Test func aRouteOrANameIsNotAMac() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); d.ask("same"); d.ask("same", on: "b"); await d.read(); await d.pass(10); #expect(d.titles == [say("Notice.title", 2)])      // one id, two Macs
        let e = Desk(); defer { e.hands.end() }; e.helpers.lists["c"]!.desk.source = "Sb"; await e.read(); e.ask("1", on: "b"); await e.read(); await e.pass(10); #expect(e.titles == [say("Notice.title", 1)])      // two routes, one Mac
    }
    @Test func aClickShowsWhatItWasAbout() async {
        let d = Desk(); defer { d.hands.end() }; await d.read(); let one = d.ask("1"); await d.pass(1); let two = d.ask("2"), far = d.ask("3", on: "b"); await d.read(); await d.pass(10); let id = d.centre.sent[0].id
        await d.sender.clicked(id); #expect(d.state.review?.first == one && d.state.review?.items.count == 3 && d.centre.shown.isEmpty)
        d.clear("1"); d.snooze("2", 60); d.helpers.silent = ["b"]; await d.sender.clicked(id); let r = d.state.review!
        #expect(r.first == nil); #expect(r.items.first { $0.id == one }?.standing == .cleared); #expect(r.items.first { $0.id == two }?.standing == .snoozed(d.hands.now + 60)); #expect(r.items.first { $0.id == far }?.standing == .unknown(lastChecked: d.fleet.macs[1].desk?.at))
        await d.sender.clicked("another"); #expect(d.state.review == NoticeReview([], in: nil, isLive: false, now: d.hands.now))       // no longer known, and nothing else is picked instead
        d.hands.end(); d.start(); d.helpers.silent = []; await d.sender.clicked(id); #expect(d.state.review?.items.count == 3)       // opened by the click
    }
    @Test func settingsSayTheOneThingInTheWay() {
        let all = NoticeAccess(isAllowed: true, desktop: true, centre: true, lockScreen: true, sound: true); func say(_ f: (inout NoticeAccess) -> Void) -> String? { var a = all; f(&a); return a.exception(wantsSound: true) }
        #expect(say { _ in } == nil && say { $0.isAllowed = nil } == nil && say { $0.isAllowed = false } == "Notifications are off in System Settings." && say { $0.desktop = false } == "Desktop alerts are off."); #expect(say { $0.desktop = false; $0.lockScreen = false } == "Notification Centre only." && say { $0.desktop = false; $0.centre = false } == "Lock Screen only.")
        #expect(say { $0 = NoticeAccess(isAllowed: true) } == "No notification locations selected." && say { $0.sound = false } == "Sound is off in System Settings."); var quiet = all; quiet.sound = false; #expect(quiet.exception(wantsSound: false) == nil)
    }
}
