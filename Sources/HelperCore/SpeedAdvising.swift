import Foundation

private func figure(_ n: Double?) -> Double? {
    guard let n, n.isFinite, n >= 0 else { return nil }
    return n
}

private extension SpeedAdvice.Limit {
    init(_ p: LimitPace, _ speed: SpeedFacts?) {
        self.init(id: p.windowID)
        guard let s = speed, figure(s.ordinary) != nil, figure(s.fast) != nil else { return }
        now = figure(s.ordinary + s.fast)
        func fast(_ g: Double) -> Double? {
            guard g > 0, figure(s.ordinaryAsFast) != nil else { return nil }
            return figure(s.ordinaryAsFast * g + s.fast)
        }
        allFast = fast(s.gain.middle); allFastLow = fast(s.gain.low); allFastHigh = fast(s.gain.high)
        if s.gain.middle > 0, s.gain.middle.isFinite, figure(s.fastAsOrdinary) != nil {
            allOrdinary = figure(s.ordinary + s.fastAsOrdinary / s.gain.middle)
        }
        hours = bound(p, allFast)
    }

    /// How long work at `rate` fits into what the forecast leaves. The forecast already has its own pace in it, which can be below that of the last half hour.
    /// Where an offer ends before the reset, both count at their mean until then.
    func bound(_ p: LimitPace, _ rate: Double?) -> Double? {
        guard let left = figure(p.leftAtReset), let now, let rate else { return nil }
        var mean = 1.0
        if let turn = p.turnsAt, let by = figure(p.turnsBy), let reset = p.resetsAt, turn > p.at, turn < reset {
            let after = reset.timeIntervalSince(turn) / reset.timeIntervalSince(p.at); mean = 1 - after + after * by
        }
        let more = rate * mean - min(now * mean, figure(p.pace) ?? .infinity)
        return more >= 0.05 ? figure(left / more) : nil
    }
}

public extension SpeedAdvice {
    static func work(_ paces: [LimitPace], facts: [PaceFacts], room: Bool?, now: Date) -> SpeedAdvice? {
        guard !paces.isEmpty else { return nil }
        var a = SpeedAdvice(.unknown, at: now)
        a.agentsFirst = room
        func unknown(_ why: Why) -> SpeedAdvice { a.why = why; return a }
        let matched = paces.map { p in facts.first { $0.windowID == p.windowID } }
        a.limits = paces.indices.map { Limit(paces[$0], matched[$0]?.speed) }
        let present = paces.indices.compactMap { i in a.limits[i].now.map { (index: i, use: $0) } }
        let main = present.max { $0.use < $1.use }
        let speed = main.flatMap { matched[$0.index]?.speed }
        let used = paces.indices.filter { i in
            guard let main, main.use > 0, a.limits[i].now == 0, let s = matched[i]?.speed else { return true }
            return s.ordinaryAsFast != 0 || s.fast != 0
        }
        if let s = speed {
            let total = s.ordinary + s.fastAsOrdinary
            if total > 0, total.isFinite, s.fastAsOrdinary >= 0 { a.fastShare = s.fastAsOrdinary / total }
            if s.gain.low > 0, s.gain.low <= s.gain.middle, s.gain.middle <= s.gain.high, s.gain.high.isFinite { a.gain = s.gain }
            if used.contains(where: { paces[$0].confidence == .low || matched[$0]?.speed?.gain.isLearned == false }) { a.confidence = .low }
            else if used.allSatisfy({ paces[$0].confidence == .good && matched[$0]?.speed?.gain.isLearned == true }) { a.confidence = .good }
            else { a.confidence = .fair }
        }

        if paces.contains(where: { $0.code == .usedUp }) { return unknown(.usedUp) }
        let included = figure(speed?.rate?.included)
        if included == 0 { a.code = .costsMoney; return a }
        if matched.allSatisfy({ $0?.speed == nil }) { return unknown(facts.compactMap(\.noSpeed).first ?? .noPace) }
        if paces.allSatisfy({ $0.code == .idle }) || (present.count == paces.count && main?.use == 0) { return unknown(.noWork) }
        guard let included else { return unknown(speed == nil ? .noPace : .noMultiplier) }

        var windows: [(pace: LimitPace, limit: Limit, left: Double, reset: Date, time: Double)] = []
        for i in used {
            let p = paces[i], l = a.limits[i]
            guard let left = figure(p.leftAtReset), let reset = p.resetsAt, reset > now,
                  let time = figure(reset.timeIntervalSince(now) / 3600),
                  l.now != nil, l.allFast != nil, l.allFastLow != nil, l.allFastHigh != nil else {
                return unknown(matched[i]?.noSpeed ?? .noPace)
            }
            windows.append((p, l, left, reset, time))
        }
        if included <= 1 { a.code = .sameRate; a.until = speed?.rate?.until; return a }
        guard let save = windows.filter({ $0.left >= 3 }).min(by: { $0.reset < $1.reset }) else {
            a.code = .stay; a.limitID = windows.min { $0.left < $1.left }?.limit.id; return a
        }
        a.savesID = save.limit.id; a.until = save.reset

        func fit(_ rate: KeyPath<Limit, Double?>) -> (hours: Double, id: String?) {
            var hours = save.time, id: String?
            for w in windows {
                guard let bound = w.limit.bound(w.pace, w.limit[keyPath: rate]), bound < hours else { continue }
                // A shorter window starts afresh if its allowance lasts until its own reset.
                if w.reset < save.reset && bound >= w.time { continue }
                hours = bound; id = w.limit.id
            }
            return (hours, id)
        }
        let mid = fit(\.allFast)
        a.hours = mid.hours; a.limitID = mid.id
        a.hoursLow = fit(\.allFastHigh).hours; a.hoursHigh = fit(\.allFastLow).hours
        if let short = windows.first(where: { $0.reset > save.reset && $0.left < 1 }) {
            a.code = .endsTooEarly; a.limitID = short.limit.id
        } else if mid.hours >= 0.95 * save.time { a.code = .fits }
        else if mid.hours >= 0.25 { a.code = .fitsPart }
        else { a.code = mid.id == save.limit.id ? .stay : .endsTooEarly }
        return a
    }
}
