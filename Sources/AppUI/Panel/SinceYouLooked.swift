import SwiftUI
import HelperCore

/// What the person last saw of each long limit, so that the panel can start from there when they look again: used up to the last bit, or started again while nobody was there. See the project’s own notes, 4 and 5.
/// A few dozen bytes for each account, written when the panel closes and only when they changed. Without `defaults` nothing is read or written.
@MainActor final class SinceYouLooked {
    /// One limit of a day or longer: the share used, 0 to 100, and when it starts again.
    struct Seen: Codable, Equatable { var used: Double, reset: Date }
    /// A row that shows a limit now. `mac`: the Mac it stands under, by Mac.
    struct Row: Equatable { var account: String, meter: String, mac: String?; var key: String { SinceYouLooked.key(account, meter) } }
    /// The one row that plays. It stands at `used` until the beat, then goes to the true figure. `run` counts the openings that played: a new one draws the row anew, so nothing runs backwards to where it starts. 0: it came while the panel was open. Once it is done the figure is an ordinary one again.
    struct Play: Equatable { var row: Row, moment: Moment, used = 0.0, isHeld = false, isDone = false, run = 0, fact = "" }

    private(set) var last: [String: Seen]
    /// What was true at the latest look at the facts, while the panel is open.
    private var now: [String: Seen] = [:]
    private let defaults: UserDefaults?
    static let key = "panel.lastSeen", long = 86400.0
    init(defaults: UserDefaults? = .standard) { self.defaults = defaults; last = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:] }

    nonisolated static func key(_ account: String, _ meter: String) -> String { account + "/" + meter }
    /// Only what a live reading says of a limit of a day or longer. All else is not known, and so it is not here.
    static func facts(_ f: FleetSnapshot, now: Date = Date()) -> [String: Seen] {
        var out: [String: Seen] = [:]
        for a in f.accounts where a.limits.state == .live { for w in a.limits.value ?? [] where w.extra != true && (w.durationSeconds ?? 0) >= long && w.isCurrent(at: now) { if let u = w.usedPercent, let r = w.resetsAt { out[key(a.id, w.id)] = Seen(used: min(100, max(0, u)), reset: r) } } }
        return out
    }
    /// The panel opens. `rows` in their order on screen. The last bit goes before a fresh week, and the topmost row before the others.
    func opens(_ facts: [String: Seen], rows: [Row], only: [Moment] = [.lastBit, .freshWeek], told: (Moment, String) -> Bool) -> Play? { now = facts; return Self.pick(rows, from: last, to: facts, only: only, told: told) }
    /// The facts have changed under the eyes of the person. The figures move by themselves; only the last bit is a moment.
    func changes(_ facts: [String: Seen], rows: [Row], told: (Moment, String) -> Bool) -> Play? {
        guard facts != now else { return nil }; let was = now; now = was.merging(facts) { $1 }; return Self.pick(rows, from: was, to: facts, only: [.lastBit], told: told)
    }
    /// The panel closes: this is what was seen. A limit that has no live reading now keeps what is known of it.
    func closes(_ facts: [String: Seen], at now: Date = Date()) {
        var new = last.filter { $0.value.reset > now.addingTimeInterval(-45 * Self.long) }
        // The same reset is given a few seconds earlier or later each time.
        for (k, v) in facts { if let o = new[k], o.used == v.used, abs(o.reset.timeIntervalSince(v.reset)) < 60 { continue }; new[k] = v }
        self.now = [:]; guard new != last else { return }; last = new
        if let defaults, let d = try? JSONEncoder().encode(new) { defaults.set(d, forKey: Self.key) }
    }
    static func pick(_ rows: [Row], from last: [String: Seen], to facts: [String: Seen], only: [Moment], told: (Moment, String) -> Bool) -> Play? {
        func first(_ m: Moment, _ fits: (Seen, Seen) -> Bool) -> Play? {
            guard only.contains(m) else { return nil }
            for r in rows { if let was = last[r.key], let new = facts[r.key], fits(was, new), !fact(r.key, new.reset).near.contains(where: { told(m, $0) }) { return Play(row: r, moment: m, used: was.used, fact: fact(r.key, new.reset).name) } }
            return nil
        }
        return first(.lastBit) { $0.used < 99.5 && $1.used >= 100 } ?? first(.freshWeek) { $1.reset.timeIntervalSince($0.reset) >= 3600 && $1.used <= $0.used - 10 }
    }
    /// The period by the hour of its end, and the hours beside it: a reset a few seconds later may fall in the next one.
    static func fact(_ key: String, _ reset: Date) -> (name: String, near: [String]) { let h = Int((reset.timeIntervalSince1970 / 3600).rounded(.down)); return ("\(key)/\(h)", (h - 1...h + 1).map { "\(key)/\($0)" }) }
}

// MARK: The hooks in a row

extension PanelStore {
    /// What plays in the row of this limit, if anything does.
    func play(_ account: String, _ meter: String) -> SinceYouLooked.Play? { since.flatMap { $0.row.account == account && $0.row.meter == meter ? $0 : nil } }
}
/// The figure of a row. It says the true one to VoiceOver from the first frame. Under a Mac there is no bar, so the strokes stand at the figure.
struct SeenFigure: View {
    let store: PanelStore, account: String, mac: String?, meter: PanelPicture.Meter, used: Double, words: String, colour: Color, isLeft: Bool, hasStrokes: Bool
    var body: some View {
        let p = store.play(account, meter.id), waits = p?.isHeld == true
        Group {
            // It counts with its bar, in the same time. It lies over the room of the true figure, so that no number on the way has the row, and the list around it, laid out again.
            if let p, p.run > 0, !p.isDone { Text(words).monospacedDigit().hidden().overlay(alignment: .trailing) { Counting(from: p.used, to: used, waits: waits, seconds: p.moment == .freshWeek ? 0.6 : 0.35, isLeft: isLeft) } }      // as long as Motion.refill and Motion.count
            else { CountingText(words, value: used) }
        }
        .font(.system(size: 13)).accessibilityElement(children: .ignore).accessibilityLabel(words)
        .overlay(alignment: .trailing) { if hasStrokes, let p, p.moment == .lastBit, !p.isHeld, p.row.mac == mac { BarStrokes(colour: colour) } }
        .id(p?.run ?? 0).transition(.identity)
    }
    /// Asked of the bar's own curve 24 times a second. No eye reads digits faster, and as a figure of SwiftUI's animation, set anew for each frame, it cost three times as much.
    struct Counting: View {
        let from: Double, to: Double, waits: Bool, seconds: Double, isLeft: Bool
        @State private var at = 0.0
        var body: some View {
            Text(PanelWords.percent({ isLeft ? 100 - $0 : $0 }(Self.value(at, from, to)))).monospacedDigit().fixedSize().transaction { $0.animation = nil }
                .task(id: waits) {
                    guard !waits else { return }; let begin = CACurrentMediaTime(), curve = Spring(duration: seconds, bounce: 0)
                    while !Task.isCancelled { let t = CACurrentMediaTime() - begin; at = t >= seconds * 1.6 ? 1 : curve.value(target: 1, time: t); if at >= 1 { return }; try? await Task.sleep(for: .milliseconds(42), tolerance: .milliseconds(4)) }
                }
        }
        /// To the nearest: the bar looks full a little before it is, and the figure must not stand at 99 then.
        static func value(_ at: Double, _ from: Double, _ to: Double) -> Double { at <= 0 ? from : at >= 1 ? to : (from + (to - from) * at).rounded() }
    }
}
/// The bar of a row.
struct SeenBar: View {
    let store: PanelStore, account: String, meter: PanelPicture.Meter, used: Double, colour: Color, isLeft: Bool
    var body: some View {
        let p = store.play(account, meter.id)
        LimitBar(used: (p?.isHeld == true ? p!.used : used) / 100, colour: colour, even: meter.elapsed.map { $0 / 100 }, isLeft: isLeft, bursts: p?.moment == .lastBit).id(p?.run ?? 0).transition(.identity)
    }
}
/// The time of the next reset comes in when a week that started again has gone back.
struct SeenReset: ViewModifier {
    let store: PanelStore, account: String, meter: String?
    func body(content: Content) -> some View {
        let p = meter.flatMap { store.play(account, $0) }, waits = p?.moment == .freshWeek && p?.isHeld == true
        content.opacity(waits ? 0 : 1).animation(waits ? nil : .easeOut(duration: 0.2).delay(0.5), value: waits).id(p?.run ?? 0).transition(.identity)
    }
}
