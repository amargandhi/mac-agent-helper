import Foundation
import HelperCore

/// Something that went well and is worth one small look: seldom, once, and only when it is known to be true. Never a notification, never beside something that needs the person.
enum GoodNews: Equatable {
    /// A chat's title, and how long its agent really worked. Only from the tool's own record that it finished.
    case finished(String, seconds: Double)
    /// A limit of days or weeks, used to the last bit. Nothing of it was wasted.
    case usedUp(String)
    case updated(String), firstSaved
    /// This Mac stayed up all night for its work, held by us, and has been let go. The seconds are measured.
    case keptAwake(seconds: Double)
    /// What the face does beside it.
    var act: FaceAct { if case .keptAwake = self { .nightShift } else { .wellDone } }
    /// News that waits gives way only to what comes more seldom.
    var rarity: Int { switch self { case .firstSaved: 5; case .usedUp: 4; case .keptAwake: 3; case .finished: 2; case .updated: 1 } }
    var words: String {
        switch self { case .keptAwake(let s): say("Panel.news.keptAwake", PanelWords.span(s)); case .finished(let t, let s): say("Panel.news.finished", t, PanelWords.span(s)); case .usedUp(let a): say("Panel.news.usedUp", a); case .updated(let v): say("Panel.news.updated", v); case .firstSaved: say("Panel.news.firstSaved") }
    }
}
/// Finds it in the readings the app has anyway. What was true when it first looked is no news, so nobody is told on the first day what they have known for weeks.
struct GoodNewsWatch {
    /// `night`: since when this Mac is held awake by us without a break. What an older version kept has no such line.
    struct Memory: Codable, Equatable { var version = "", used: [String: Date] = [:], hasSaved = false; var night: Night?, nightTold: Date? }
    struct Night: Codable, Equatable { var since: Date, last: Date }
    var memory: Memory?
    private var busy: [String: Date] = [:]
    /// Work shorter than this is an ordinary day.
    static let long = 45 * 60.0
    /// The account the latest used-up limit belongs to.
    private(set) var about: String?
    /// The last time it was read that we hold this Mac awake. Kept more exactly than in the memory, which is written every five minutes at most.
    private var held: Date?
    init(memory: Memory? = nil) { self.memory = memory; held = memory?.night?.last }

    /// `ended`: an agent that worked for a long time has stopped, here or on another Mac. That it finished is still to be asked.
    mutating func look(_ f: FleetSnapshot, version: String, now: Date = Date()) -> (news: GoodNews?, ended: Bool) {
        let isFirst = memory == nil; var m = memory ?? Memory(), news: GoodNews?
        func tell(_ n: GoodNews) { if n.rarity >= news?.rarity ?? 0 { news = n } }
        // An update. Going back to an older one is none.
        if version != m.version, !version.isEmpty { if !m.version.isEmpty, version.compare(m.version, options: .numeric) == .orderedDescending { tell(.updated(version)) }; m.version = version }
        // The first chat that was saved here.
        if let b = f.macs.first(where: { $0.id == f.me })?.backup, !m.hasSaved, b.sources.contains(where: { $0.saved > 0 }) { m.hasSaved = true; if !isFirst { tell(.firstSaved) } }
        // A long limit that has come to its end. The same period is told once, though its reset is given a few seconds earlier or later each time.
        let names = AccountNames.short(f.accounts); m.used = m.used.filter { $0.value > now.addingTimeInterval(-3600) }
        for a in f.accounts where a.limits.state == .live {
            for w in a.limits.value ?? [] where w.extra != true && (w.durationSeconds ?? 0) >= 86400 && w.isCurrent(at: now) && (w.usedPercent ?? 0) >= 100 {
                guard let r = w.resetsAt else { continue }; let key = a.id + "/" + w.id
                if let told = m.used[key], abs(told.timeIntervalSince(r)) < 3600 { continue }
                m.used[key] = r; if !isFirst { tell(.usedUp(names[a.id] ?? a.provider.title)); about = a.id }
            }
        }
        memory = m
        // Who has been at work without a break since when.
        var ended = false
        for mac in f.macs where mac.state == .live {
            let at = Dictionary(mac.agents.filter(\.busy).map { ("\(mac.id)/\($0.id)", $0) }) { a, _ in a }
            for (id, since) in busy where id.hasPrefix(mac.id + "/") && at[id] == nil {
                busy[id] = nil; let isAsking = mac.agents.first { "\(mac.id)/\($0.id)" == id }?.load?.waiting == true
                if now.timeIntervalSince(since) >= Self.long, !isAsking { ended = true }
            }
            for id in at.keys where busy[id] == nil { busy[id] = now }
        }
        return (news, ended)
    }
    /// Shorter than this is no night, two readings further apart leave out too much, and by this hour a person is asleep.
    static let night = 5 * 3600.0, gap = 600.0, deep = 4
    /// Asked at each reading, also one in which nothing has changed. Only what was read counts: with a longer gap between two readings, or an unknown state, it begins anew.
    /// Told once it has ended, for the time up to the last reading that said so, and at most once a day.
    mutating func night(_ f: FleetSnapshot, now: Date = Date(), calendar: Calendar = .current) -> GoodNews? {
        guard memory != nil else { return nil }; let was = memory!.night
        func begin() { held = now; memory!.night = .init(since: now, last: now) }
        func forget() { held = nil; if was != nil { memory!.night = nil } }
        guard let on = Self.isHeld(f) else { forget(); return nil }
        guard let was, let last = held else { if on { begin() }; return nil }
        let isNear = now.timeIntervalSince(last) <= Self.gap && now >= last
        guard !on else { if !isNear { begin() } else { held = now; if now.timeIntervalSince(was.last) >= 300 { memory!.night!.last = now } }; return nil }
        forget(); let long = last.timeIntervalSince(was.since)
        guard isNear, long >= Self.night, let four = calendar.nextDate(after: was.since.addingTimeInterval(-1), matching: .init(hour: Self.deep, minute: 0, second: 0), matchingPolicy: .nextTime), four <= last,
              memory!.nightTold.map({ !calendar.isDate($0, inSameDayAs: now) }) ?? true else { return nil }
        memory!.nightTold = now; return .keptAwake(seconds: long)
    }
    /// Whether our helper holds this Mac awake. What another app holds does not count. Nil when nobody can say: no live reading, or macOS did not confirm it.
    static func isHeld(_ f: FleetSnapshot) -> Bool? {
        guard let mac = f.macs.first(where: { $0.id == f.me }), mac.state == .live, let r = mac.awake?.report else { return nil }
        return r.mac ? true : r.state == .unknown || r.others == nil || r.reasons.contains { $0.state == .unconfirmed } ? nil : false
    }
    /// The newest chat that the tool says is finished, was at work for long and has ended just now. Without a title there is nothing to say.
    static func finished(_ p: RunFactPage, now: Date) -> GoodNews? {
        let r = p.runs.filter { $0.stop == .finished && ($0.activeSeconds ?? 0) >= long && (($0.stopAt ?? $0.ended).map { abs(now.timeIntervalSince($0)) < 600 } ?? false) }.max { ($0.stopAt ?? $0.ended ?? .distantPast) < ($1.stopAt ?? $1.ended ?? .distantPast) }
        return r.flatMap { r in p.titles?[r.run].map { .finished(Text.safe($0, max: 48), seconds: r.activeSeconds ?? 0) } }
    }
}
/// Keeps the one piece of news until the panel is next opened.
@MainActor final class GoodNewsDesk {
    private var watch: GoodNewsWatch, seen = -1, read = Date.distantPast, asks: Task<Void, Never>?, lastLong = Date.distantPast
    private let defaults: UserDefaults
    private(set) var next: (news: GoodNews, at: Date)?
    /// The account whose limit was used up, when that is the news.
    var about: String? { watch.about }
    /// For the menu bar, which gives one glad blink.
    var came: (() -> Void)?
    static let key = "goodNews"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults; watch = .init(memory: defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(GoodNewsWatch.Memory.self, from: $0) }) }
    func look(_ m: AppModel, version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") {
        guard !m.isPreview, m.connection == .live, let f = m.fleet else { return }
        let was = watch.memory, isNew = m.changes != seen; var news: GoodNews?, ended = false
        if isNew { seen = m.changes; (news, ended) = watch.look(f, version: version) }
        if let at = m.lastGoodRead, at != read { read = at; if let n = watch.night(f, now: at), n.rarity > news?.rarity ?? 0 { news = n } }      // also a reading in which nothing has changed
        guard isNew || watch.memory != was || news != nil else { return }
        if watch.memory != was, let d = try? JSONEncoder().encode(watch.memory) { defaults.set(d, forKey: Self.key) }
        if let news { keep(news) } else if ended, asks == nil, lastLong.timeIntervalSinceNow < -2 * 3600 { ask(m) }
    }
    /// One question to the helper, and one more a little later when its record is not written yet.
    private func ask(_ m: AppModel) {
        asks = Task { [weak self] in
            defer { self?.asks = nil }
            for wait in [20.0, 90] {
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(5)); guard !Task.isCancelled else { return }
                let now = Date(); var q = RunQuery(from: now.addingTimeInterval(-86400), to: now, limit: 50); q.stop = RunStop.finished.rawValue
                guard case .object(var a) = Wire.value(q) else { return }; a["titles"] = true
                guard let d = try? await m.ask("run-facts", a).data, let p = try? await AppModel.offMain({ try Wire.decode(RunFactPage.self, from: d) }) else { continue }
                if let n = GoodNewsWatch.finished(p, now: now) { self?.lastLong = now; self?.keep(n); return }
            }
        }
    }
    /// What waits gives way only to something as rare or rarer.
    func keep(_ n: GoodNews, now: Date = Date()) { if let next, next.news.rarity > n.rarity, now.timeIntervalSince(next.at) < Self.fresh { return }; next = (n, now); came?() }
    static let fresh = 12 * 3600.0
    /// Taken once. After half a day it is no news any more.
    func take(now: Date = Date()) -> GoodNews? { defer { next = nil }; return next.flatMap { now.timeIntervalSince($0.at) < Self.fresh ? $0.news : nil } }
}
