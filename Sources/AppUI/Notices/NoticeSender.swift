import Foundation
import HelperCore

/// Tells the owner once that an agent asked for something, on the one Mac they chose. Whatever is unsure stays silent: the request is in the menu either way.
@MainActor public final class NoticeSender {
    static let gather: TimeInterval = 10, tooOld: TimeInterval = 300
    private struct Member { var key: String, occasion: String, source: String, mac: String, born: Date, isReminder: Bool }
    private final class Batch { var members: [Member] = []; var isClosed = false }

    private let source: NoticeSource, centre: NoticeCentre, clock: NoticeClock, state: NoticeState
    /// The panel is open or the app is in front, so the owner sees the list itself.
    private let isLookedAt: () -> Bool, reread: () async -> Void
    private var fleet: FleetSnapshot?, isLive = false, isAsleep = false
    private var ledger: NoticeLedger?, isWorking = false, isStale = false, isSaving = false, needsSaving = false
    /// Macs whose list was current last time. The first list after a gap was there before, so it interrupts nobody.
    private var known: Set<String> = []
    private var batch: Batch?, wait: Task<Void, Never>?, timer: (at: Date, task: Task<Void, Never>)?

    public init(source: NoticeSource, centre: NoticeCentre, state: NoticeState, clock: NoticeClock? = nil, isLookedAt: @escaping () -> Bool, reread: @escaping () async -> Void) {
        self.source = source; self.centre = centre; self.state = state; self.clock = clock ?? NoticeClock(); self.isLookedAt = isLookedAt; self.reread = reread
    }

    /// Other news that is due goes along with a notification about requests, so that several at once are one. `settled`: there is none being put together any more.
    public var also: (() async -> [Notice])?, settled: (() -> Void)?
    public var isGathering: Bool { batch != nil }
    /// This Mac shows requests. An older helper has no switch for each kind.
    private static func tells(_ d: NeedDesk) -> Bool { d.receives && d.kinds?.contains(NoticeKind.need.rawValue) != false }

    // MARK: What happens around it
    /// After every reading, good or not.
    public func update(_ f: FleetSnapshot?, isLive: Bool) {
        fleet = f; self.isLive = isLive
        if let m = f?.macs.first, let d = m.desk, let a = m.setup?.asked, a.isOpen, a.until > clock.now() { fleet!.needs.append(.settings(a.id, at: a.at, desk: d, mac: m.id)) }
        work()
    }
    /// Everything that notification was about waits in Set-up.
    public func isAboutSettings(_ id: String) -> Bool { ledger?.delivery.map { d in d.id == id && !d.members.isEmpty && d.members.allSatisfy { $0.contains("/" + NeedItem.settings) } } ?? false }
    /// The owner opened the panel or the app.
    public func looked() { drop(consume: true); withdraw(); save() }
    public func willSleep() { isAsleep = true; quiet() }
    public func didWake() { isAsleep = false; quiet() }
    /// The owner clicked notification `id`. Looks first, so what is shown is true now.
    public func clicked(_ id: String) async {
        await reread(); if ledger == nil { ledger = await source.ledger("read", nil)?.ledger }
        let d = ledger?.delivery; state.review = NoticeReview(d?.id == id ? d!.members : [], in: fleet, isLive: isLive, now: clock.now()); looked()
    }

    // MARK: Looking at the list
    /// One pass at a time. A reading that comes during one is looked at after it.
    private func work() {
        isStale = true; guard !isWorking else { return }; isWorking = true
        Task {
            while isStale {
                isStale = false
                if ledger == nil { ledger = await source.ledger("read", nil)?.ledger; guard ledger != nil else { break } }
                if !ledger!.isUpgraded { centre.remove([NoticeText.old]); ledger!.isUpgraded = true; save() }
                look()
            }
            isWorking = false
        }
    }
    /// The Macs whose list can be trusted now, by installation. Two routes to one Mac are one Mac.
    private var current: [String: MacSnapshot] {
        guard isLive, let f = fleet else { return [:] }
        return Dictionary(f.macs.filter { $0.needsState == .live && $0.desk?.source.isEmpty == false }.map { ($0.desk!.source, $0) }, uniquingKeysWith: { a, _ in a })
    }
    private func look() {
        guard !isAsleep, ledger != nil else { return }
        let now = clock.now(), macs = current, before = ledger!
        guard let me = fleet?.macs.first?.desk, Self.tells(me), macs[me.source] != nil else { quiet(); withdraw(); if ledger != before { save() }; return }
        if !fits(ledger!.delivery?.members ?? []) { withdraw() }
        let open = Set(fleet!.needs.filter { $0.clearedAt == nil }.map(\.key))
        ledger!.causes = ledger!.causes.mapValues { $0.filter { k in macs[String(k.prefix { $0 != "/" })] == nil || open.contains(k) } }.filter { !$0.value.isEmpty }
        known.formIntersection(macs.keys); var next: Date?
        for n in fleet!.needs.sorted(by: { ($0.createdAt, $0.key) < ($1.createdAt, $1.key) }) {
            guard n.kind == NeedItem.asked, n.to == me.source, let s = n.source, let m = macs[s], m.id == n.mac, m.desk?.sendsTo == me.source, n.clearedAt == nil else { continue }
            if let t = n.snoozedUntil, t > now { next = min(next ?? t, t) }
            guard let what = n.occasion(at: now), !ledger!.considered.contains(what), batch?.members.contains(where: { $0.occasion == what }) != true else { continue }
            let member = Member(key: n.key, occasion: what, source: s, mac: n.mac, born: n.snoozedUntil ?? n.createdAt, isReminder: n.snoozedUntil != nil)
            // Others that wait for the same thing were told of already, or are in the menu already.
            let isRepeat = !member.isReminder && n.cause.map { c in ledger!.causes[c]?.contains { k in k != n.key && batch?.members.contains { $0.key == k } != true } == true } == true
            if let c = n.cause, ledger!.causes[c]?.contains(n.key) != true { ledger!.causes[c, default: []].append(n.key) }
            if !known.contains(s) || isRepeat || isLookedAt() || batch?.isClosed == true || !ledger!.mayTry(at: now) || now.timeIntervalSince(member.born) > Self.tooOld { consume([member]) } else { join(member) }
        }
        known.formUnion(macs.keys); remind(at: next); if ledger != before { save() }
    }
    private func consume(_ m: [Member]) { ledger?.considered.append(contentsOf: m.map(\.occasion)); if let n = ledger?.considered.count, n > 400 { ledger!.considered.removeFirst(n - 400) } }      // far more than can be recent
    /// One at a time, newest last, so an older list never lands on a newer one.
    private func save() {
        needsSaving = true; guard !isSaving else { return }; isSaving = true
        Task { while needsSaving, let l = ledger { needsSaving = false; _ = await source.ledger("keep", l) }; isSaving = false }
    }
    private func drop(consume isSeen: Bool) { if isSeen, let b = batch { consume(b.members) }; let had = batch != nil; batch = nil; wait?.cancel(); wait = nil; if had { settled?() } }
    private func quiet() { known = []; drop(consume: true); timer?.task.cancel(); timer = nil }
    /// One timer, for the snooze that ends first. It keeps no Mac awake.
    private func remind(at t: Date?) {
        guard t != timer?.at else { return }; timer?.task.cancel(); timer = nil; guard let t else { return }
        timer = (t, Task { [weak self, clock] in
            guard (try? await clock.sleep(max(0, t.timeIntervalSince(clock.now())) + 0.05)) != nil, !Task.isCancelled, let self else { return }
            timer = nil; await reread(); work()
        })
    }

    // MARK: Telling
    /// Ten seconds from the first, however many follow.
    private func join(_ m: Member) {
        if let batch { batch.members.append(m); return }
        let b = Batch(); b.members = [m]; batch = b
        wait = Task { [weak self, clock] in guard (try? await clock.sleep(Self.gather)) != nil, !Task.isCancelled else { return }; await self?.decide(b) }
    }
    /// Every one of them is waiting now, on a list that is current.
    private func fits(_ keys: [String]) -> Bool {
        let macs = current, now = clock.now(), due = Set((fleet?.needs ?? []).filter { $0.isDue(at: now) }.map(\.key))
        return keys.allSatisfy { k in due.contains(k) && macs[String(k.prefix { $0 != "/" })] != nil }
    }
    private func decide(_ b: Batch) async {
        guard batch === b else { return }; b.isClosed = true
        func isOff() -> Bool { batch !== b || isLookedAt() || isAsleep }
        func silent() { if batch === b { drop(consume: true); save() } }
        let access = await centre.access(); guard !isOff(), access.canShow else { return silent() }
        // Straight from each Mac, because the picture on screen can be a minute old. One that does not answer is left out, and the others are not.
        guard let mine = await source.list(of: nil), Self.tells(mine.desk) else { return silent() }
        var lists = [mine.desk.source: mine]
        for m in b.members where lists[m.source] == nil { if let l = await source.list(of: m.mac), l.desk.source == m.source { lists[m.source] = l } }
        let now = clock.now()
        let left = b.members.filter { m in
            guard now.timeIntervalSince(m.born) <= Self.tooOld, let l = lists[m.source], l.desk.sendsTo == mine.desk.source else { return false }
            return l.needs.contains { $0.key == m.key && $0.occasion(at: now) == m.occasion } && fits([m.key])
        }
        guard !isOff(), !left.isEmpty, var l = ledger, l.mayTry(at: now), fleet?.macs.first?.desk?.receives == true else { return silent() }
        let old = l.delivery, new = NoticeLedger.Delivery(id: UUID().uuidString, members: left.map(\.key), at: now); l.delivery = new; l.considered.append(contentsOf: b.members.map(\.occasion))
        // The try is written down first. If the app stops here, it has had its try.
        guard let kept = await source.ledger("try", l) else { return silent() }
        guard kept.did else { ledger?.delivery = kept.ledger.delivery; return silent() }
        ledger?.delivery = new; if let old { centre.remove([old.id]) }
        guard !isOff(), fits(new.members) else { silent(); return await end(new.id, "withdrawn") }
        var text = NoticeText(new: left.filter { !$0.isReminder }.count, returning: left.filter(\.isReminder).count, sound: mine.desk.sound && access.desktop && access.sound)
        if let also { text.also = NewsWords.lines(await also()) }
        do { try await centre.add(new.id, text); state.trouble = nil } catch { state.trouble = NoticeState.unavailable; silent(); return await end(new.id, "failed") }
        let isGone = isOff() || !fits(new.members) || ledger?.delivery?.outcome == "withdrawn"; silent()
        if isGone { centre.remove([new.id]) }; await end(new.id, isGone ? "withdrawn" : "accepted")
    }
    private func end(_ id: String, _ outcome: String) async { guard ledger?.delivery?.id == id else { return }; ledger!.delivery!.outcome = outcome; _ = await source.ledger("end", ledger) }
    /// Takes the notice back. A corrected one is never sent.
    private func withdraw() {
        guard let d = ledger?.delivery, ["reserved", "accepted"].contains(d.outcome) else { return }
        centre.remove([d.id]); ledger!.delivery!.outcome = "withdrawn"; let l = ledger; Task { _ = await source.ledger("end", l) }
    }
}
