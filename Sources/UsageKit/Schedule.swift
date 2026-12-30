import Foundation
import HelperCore

/// When an account may be asked again.
enum Schedule {
    static let shortest: TimeInterval = 60
    /// The Mac that read an account last asks again first. The others wait this long, so that they hear its answer and need not ask themselves.
    static let turn: TimeInterval = 120
    /// While work goes on and a limit is close, runs out fast or ends soon, or somebody watches.
    static let active: TimeInterval = 300
    /// While somebody watches an account in heavy use. No provider says how often it may be asked, and one refusal costs half an hour without figures, so this stays well over
    /// the minute that a check by hand waits. Codex writes its limits into the chat after each turn: those are read every few seconds and start no program.
    static func watched(_ p: Provider) -> TimeInterval { switch p { case .claude, .antigravity: 180; case .codex: active } }
    /// While Codex's own chats give newer figures, its program is asked only this often, to be sure whose they are.
    static let sureEvery: TimeInterval = 3600
    static func backOff(refusals: Int) -> TimeInterval { min(4 * 3600, 1800 * pow(2, Double(max(0, refusals - 1)))) }
    /// A check that keeps failing is tried less often: the first failure changes nothing, then twice as long each time, up to an hour.
    static func gap(_ a: AccountRow, every minutes: Int) -> TimeInterval {
        let usual = max(shortest, Double(minutes) * 60); return max(usual, min(3600, usual * pow(2, Double(min(6, max(0, a.failures - 1))))))
    }
    /// To find out which of two accounts this is, only a provider's own request to wait is respected.
    static func mayProve(_ a: AccountRow?, now: Date) -> Bool { a?.notBefore.map { now >= $0 } ?? true }

    struct Work: Sendable { var lastAt: Date?; var isWorking: Bool }

    /// The probe can name any account of this provider. Read the interval once before its synchronous due check.
    static func work(_ rows: [AccountRow], unnamed: String? = nil, provider: Provider, now: Date, _ db: isolated Database) throws -> [String: Work] {
        let accounts = rows.filter { $0.provider == provider && $0.failures == 0 && $0.readAt.map { (0...86400).contains(now.timeIntervalSince($0)) } == true }
        guard let oldest = accounts.compactMap(\.readAt).min(),
              let saved = try db.get("usage_coverage"),
              let cover = try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(saved.utf8)),
              let to = cover.to, (0...UsageCoverage.Mac.delay).contains(now.timeIntervalSince(to)),
              try !db.run("SELECT 1 x FROM sqlite_master WHERE name='usage_request'").isEmpty else { return [:] }
        // UsageCounter saves the start of its chat file listing in usage_coverage.to, even when no file changed.
        let found = try db.run("""
            SELECT r.account,n.text,max(r.at) at FROM usage_request r INDEXED BY usage_request_at
            LEFT JOIN usage_name n ON n.id=r.account
            WHERE r.at>=? AND r.at<=? AND r.provider=(SELECT id FROM usage_name WHERE text=?) GROUP BY r.account
            """, [.real(oldest.timeIntervalSince1970), .real(now.timeIntervalSince1970), .text(provider.rawValue)])
        var last = [String: Date](), unknown: Date?, newest: Date?, result = [String: Work]()
        for r in found {
            guard let at = r["at"]?.double else { continue }
            let date = Date(timeIntervalSince1970: at)
            newest = max(newest ?? date, date)
            if r["account"]?.int == 0 { unknown = date }
            else if let id = r["text"]?.string { last[id] = date }
        }
        for a in accounts {
            guard let read = a.readAt else { continue }
            let at: Date?
            if a.id == unnamed {
                // Any request of this provider could be this place's, even one with no account.
                // Only silence is evidence. Activity cannot identify whose window is nearing its reset.
                if let newest, newest >= read { continue }
                at = nil
            } else {
                guard unknown.map({ $0 <= read }) ?? true else { continue }
                var ids = [a.id]
                if let said = a.said { ids.append(said) }
                if let native = a.native { ids.append("\(provider.rawValue)/\(native)") }
                at = ids.compactMap({ last[$0] }).max()
            }
            if let at, at >= read {
                result[a.id] = Work(lastAt: at, isWorking: now.timeIntervalSince(at) <= 600)
            } else if cover.filesLeft == 0, cover.complete || cover.from.map({ $0 <= read }) == true {
                // Only a bound is needed for rest. Never treat it as evidence of recent work.
                result[a.id] = Work(lastAt: read.addingTimeInterval(-120), isWorking: false)
            }
        }
        return result
    }

    static let quietEvery: TimeInterval = 3600
    /// The provider is late with a reset: its answer from after it still gave the old period. For the first hour it is asked again as often as an account at work, or one that is looked at. At rest the usual interval stays.
    static func isLate(_ a: AccountRow, now: Date) -> Bool {
        guard let read = a.readAt else { return false }
        return a.windows.contains { $0.resetsAt.map { $0 <= now && read >= $0 && now.timeIntervalSince($0) < quietEvery } == true }
    }
    /// Nothing was used since the last reading, on any Mac this one hears of, and no limit was reset: the figures still hold. They do not while the provider is late itself and its answer
    /// from after the reset still gives the old period. Then the usual interval stays, for the first hour after the reset.
    static func isQuiet(_ a: AccountRow, _ work: Work?, now: Date) -> Bool {
        guard let work, !work.isWorking, a.failures == 0, let last = work.lastAt, let read = a.readAt else { return false }
        return read.timeIntervalSince(last) >= 120 && !a.windows.contains { $0.resetsAt.map { $0 <= now && (read < $0 || now.timeIntervalSince($0) < quietEvery) } == true }
    }
    /// Heavy use: at this rate the limit is reached within an hour, or a tenth of it goes between two ordinary checks.
    static func isFast(_ b: LimitBurn?, every minutes: Int) -> Bool {
        guard let b, b.minutes >= 1, b.points >= 2, let used = b.readings.last?.used, used < 100 else { return false }
        return b.perHour >= 100 - used || b.perHour * Double(minutes) / 60 >= 10
    }
    /// `heard`: when another Mac read it, newer than here. `later`: another Mac read it last and asks first. `fast`: see `isFast`.
    static func due(_ a: AccountRow?, fresh: Bool, every minutes: Int, now: Date, work: Work? = nil, heard: Date? = nil, later: Bool = false, fast: Bool = false, watched: Bool = false) -> Bool {
        guard let a, let asked = a.askedAt else { return true }
        if let wait = a.notBefore, now < wait { return false }
        let since = now.timeIntervalSince(asked)
        if since < 0 { return true }                                    // the clock was put back
        if fresh { return since >= shortest }
        // Another Mac can spare a question for up to an hour, and for three where nobody works. After a reset allow the provider its usual minute.
        if let heard, heard > asked, heard <= now, since < sureEvery || since < 3 * sureEvery && isQuiet(a, work, now: now),
           a.failures == 0, a.refusals == 0, a.notBefore == nil, a.problem == nil,
           !a.windows.contains(where: { $0.resetsAt.map { asked < $0 && $0 <= now && heard.timeIntervalSince($0) < shortest } == true }) {
            if later, now.timeIntervalSince(heard) < shortest + turn { return false }
            var copy = a; copy.askedAt = heard; copy.readAt = heard
            // What is still from before a reset here is no late answer of the provider: the other Mac has read the new period.
            copy.windows.removeAll { $0.resetsAt.map { heard.timeIntervalSince($0) >= shortest } == true }
            return due(copy, fresh: false, every: minutes, now: later ? now - turn : now, work: work, fast: fast, watched: watched)
        }
        // A limit was reset since the last look, so what is shown is known to be over. Once for each reset, and a minute after it, as the provider can be late itself: a look that fails has its own waits.
        if a.failures == 0, since >= shortest, a.windows.contains(where: { $0.resetsAt.map { asked < $0 + shortest && now.timeIntervalSince($0) >= shortest + (later ? turn : 0) } == true }) { return true }
        // The Mac whose turn it is looks a minute after the reset. Until then an ordinary check here would only be one more.
        if later, a.failures == 0, a.windows.contains(where: { $0.resetsAt.map { asked < $0 && (0..<shortest + turn).contains(now.timeIntervalSince($0)) } == true }) { return false }
        let usual = gap(a, every: minutes)
        let chat = a.source == SeenLimits.source ? a.readAt.map { now.timeIntervalSince($0) } : nil
        let isHeavy = fast || a.windows.contains { $0.isShared && $0.isCurrent(at: now) && (80..<100).contains($0.usedPercent ?? 0) }
        let isLate = minutes <= 15 && isLate(a, now: now)
        if a.failures == 0, a.notBefore == nil, chat.map({ $0 >= 300 }) ?? true {
            if let work, work.isWorking,
               isLate || a.windows.contains(where: { w in
                   guard let used = w.usedPercent, used < 100, w.isCurrent(at: now) else { return false }
                   // Respect an explicit slower cadence and old readings.
                   if minutes <= 15, w.isShared, isHeavy || watched { return true }
                   return w.resetsAt.map { $0.timeIntervalSince(now) <= 3600 } ?? false
               }) { return since >= min(usual, (isHeavy || isLate) && watched && minutes <= 15 ? Self.watched(a.provider) : active) }
            if watched, isLate { return since >= min(usual, Self.watched(a.provider)) }
        }
        if let chat, a.failures == 0, a.allowed != false, chat < usual { return since >= sureEvery }
        if isQuiet(a, work, now: now) { return since >= max(usual, quietEvery) }
        return since >= usual
    }

    /// The row after an attempt. A failure never touches the last good figures.
    static func after(_ old: AccountRow, _ result: LimitsResult, now: Date) -> AccountRow {
        var a = old
        switch result {
        case .notAsked: return a
        case .read(let windows, let source, let terms):
            a.windows = merge(a.windows, from: a.readAt, windows, now: now); a.source = source; a.readAt = now; a.problem = nil; a.refusals = 0; a.failures = 0; a.damaged = nil; a.notBefore = nil
            a.paid = terms.paid; a.allowed = terms.allowed; a.permissionAt = now
            let had = a.resets
            a.resets = Dictionary(windows.compactMap { w in w.resetsAt.map { (w.id, max($0, w.resetPassed(at: now) ? had[w.id] ?? $0 : $0)) } }, uniquingKeysWith: { x, _ in x })
        case .refused(let why, let after):
            a.refusals += 1; a.failures = 0; a.problem = why; a.notBefore = now.addingTimeInterval(max(backOff(refusals: a.refusals), after ?? 0))
        case .unavailable(let why, let terms):
            a.problem = why; a.refusals = 0; a.failures += 1; a.notBefore = nil
            if let terms { a.paid = terms.paid; a.allowed = terms.allowed; a.permissionAt = now }
        case .failed(let why):
            a.problem = why; a.refusals = 0; a.failures += 1; a.notBefore = nil
        }
        a.askedAt = now
        return a
    }
    /// One limit missing from an answer has not gone away, so its last figure stays, with its own time. It goes once it has been reset, or after a day.
    /// An answer of another Mac can bring such a figure too, and then the newer of the two stays.
    /// A provider can give the period before once more, after the new one. What had ended when it was given says nothing of the one that goes on.
    static func merge(_ old: [LimitWindow], from read: Date?, _ new: [LimitWindow], now: Date) -> [LimitWindow] {
        func kept(_ o: LimitWindow) -> LimitWindow? {
            guard o.usedPercent != nil, !o.resetPassed(at: now), let at = o.readAt ?? read, now.timeIntervalSince(at) < 86400 else { return nil }
            var o = o; o.readAt = at; return o
        }
        return new.map { n in
            guard let mine = old.first(where: { $0.id == n.id }).flatMap(kept) else { return n }
            return n.usedPercent == nil || n.resetPassed(at: now) || n.readAt.map { $0 < mine.readAt! } == true ? mine : n
        } + old.filter { o in !new.contains { $0.id == o.id } }.compactMap(kept)
    }
}
