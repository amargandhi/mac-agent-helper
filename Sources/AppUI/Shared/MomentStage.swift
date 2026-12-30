import QuartzCore
import Foundation

/// The rare moments of the project’s own notes. `seconds`: how long each has the stage.
enum Moment: String, CaseIterable, Sendable {
    case found, reviewRead, reviewAnswered, lastBit, freshWeek, nightShift, copied, rollCall, needle, secondWind
    var seconds: Double { switch self { case .found, .lastBit, .nightShift: 1.8; case .reviewRead, .secondWind: 1.6; case .copied: 1.4; case .reviewAnswered, .freshWeek, .rollCall, .needle: 1.2 } }
}
/// One moment at a time in the whole app, only where somebody looks, and each fact once. No clock: the time is looked at when somebody asks.
@MainActor final class MomentStage {
    static let shared = MomentStage()
    private let defaults: UserDefaults?, clock: () -> Double, quiet: @MainActor () -> Bool
    private var until = 0.0, told: [String: Date]
    static let key = "moments.told", most = 300
    init(defaults: UserDefaults? = .standard, clock: @escaping () -> Double = CACurrentMediaTime, quiet: @escaping @MainActor () -> Bool = { Motion.isQuiet }) {
        self.defaults = defaults; self.clock = clock; self.quiet = quiet; told = defaults?.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    }
    /// True: play it now, and the stage is taken. False: show the end picture at once. `seen`: somebody can see the place now. `once`: the fact, so that it is never told twice.
    func begin(_ m: Moment, seen: Bool, once fact: String? = nil) -> Bool {
        guard seen, !(fact.map { wasTold(m, $0) } ?? false) else { return false }
        let now = clock(), isQuiet = quiet(); guard isQuiet || now >= until else { return false }      // the stage is taken: not told, so it may come at the next look
        if let fact { keep(m, fact) }
        if isQuiet { return false }
        until = now + m.seconds; return true
    }
    /// Known, and not to be told any more: another of its kind stood for it.
    func pass(_ m: Moment, _ facts: [String]) { for f in facts where !wasTold(m, f) { keep(m, f) } }
    /// A click, a key or a closed window: the stage is free again.
    func end() { until = 0 }
    func wasTold(_ m: Moment, _ fact: String) -> Bool { told["\(m.rawValue)/\(fact)"] != nil }
    private func keep(_ m: Moment, _ fact: String) {
        told["\(m.rawValue)/\(fact)"] = Date(); if told.count > Self.most { for k in told.sorted(by: { $0.value < $1.value }).prefix(told.count - Self.most) { told[k.key] = nil } }
        defaults?.set(told, forKey: Self.key)
    }
}
