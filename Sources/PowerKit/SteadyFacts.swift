import Foundation
import HelperCore

/// One reading that fails, a clock that somebody sets or a loose plug must not let go of a Mac that is at work, nor hold one for ever.
struct SteadyFacts: Sendable {
    static let battery = 60.0, halfDay = 43200.0, loose = 60.0
    private var power: (known: AwakeWorld.Power, at: Double)?, clock: (now: Date, up: Double)?
    private var ends: [String: (said: Date, counts: Date, meant: Double, seen: Double)] = [:], over: (was: AwakeInterruption, at: Double)?

    /// A battery does not run down in a minute, and a Mac without one does not get one. For that long the last good reading counts, and after it the battery is unknown.
    mutating func power(_ p: AwakeWorld.Power?, up: Double) -> AwakeWorld.Power? {
        if let p, !p.battery || p.mains == true || p.mains == false && p.percent != nil { power = (p, up); return p }
        // A partial reading can still say the plug was pulled. Never replace it with an old mains reading.
        if let p { power = nil; return p }
        if let power, !power.known.battery || (0..<Self.battery).contains(up - power.at) { return power.known }
        return nil
    }
    /// By how much somebody has set the clock since the last look. The time this Mac was asleep is no change, nor is a second or two.
    mutating func moved(_ now: Date, up: Double) -> Double {
        defer { clock = (now, up) }
        guard let clock else { return 0 }; let by = now.timeIntervalSince(clock.now) - (up - clock.up); return abs(by) > 2 ? by : 0
    }
    /// An end time stays that time when the clock is put right by minutes or hours. Half a day or more means that the date was wrong. Then what was left of the time counts.
    mutating func end(_ id: String, _ until: Date, now: Date, up: Double) -> Date {
        guard var e = ends[id], e.said == until || e.counts == until else {
            if ends.count > 200 { ends = [:] }
            ends[id] = (until, until, up + until.timeIntervalSince(now), up); return until
        }
        let real = now.addingTimeInterval(e.meant - up)
        // First seen more than a week off: then the date was wrong at that moment, and not now.
        e.counts = abs(real.timeIntervalSince(e.said)) >= Self.halfDay && e.meant - e.seen <= PowerEngine.longest + 1 ? real : e.said
        ends[id] = e; return e.counts
    }
    /// One interruption is one notification. A loose plug would send one every second, so what comes back within a minute is the same one.
    mutating func interrupted(_ why: String?, was: AwakeInterruption?, now: Date, up: Double) -> AwakeInterruption? {
        guard let why else { if let was { over = (was, up) }; return nil }
        if let over, (0..<Self.loose).contains(up - over.at) { var i = over.was; i.why = why; return i }
        return AwakeInterruption(id: "i_" + UUID().uuidString.prefix(6).lowercased(), at: now, why: why)
    }
}

/// Conditions ask services of macOS that can take for ever: VPN, Wi-Fi, windows, sound. They are asked on a thread of their own, so a rule with one of them cannot stop everything else.
/// After `most` seconds it goes on with the answer before, for `keeps` seconds, and then without one. Power and heat are always read afresh.
final class WorldReader: @unchecked Sendable {
    static let asks: Set<String> = ["app", "screen", "network", "vpn", "audio", "usb", "bluetooth", "idle", "job"]
    private let lock = NSCondition(), most: Double, keeps: Double
    private var asking = false, late = false, last: (world: AwakeWorld, at: Double)?, tell: (@Sendable () -> Void)?
    init(most: Double = 2, keeps: Double = 120) { self.most = most; self.keeps = keeps }
    /// Called when an answer came that nobody waited for any longer.
    var changed: (@Sendable () -> Void)? { get { lock.withLock { tell } } set { lock.withLock { tell = newValue } } }

    func read(_ watch: AwakeWatching, _ using: Set<AwakeCondition>) -> AwakeWorld {
        guard using.contains(where: { Self.asks.contains($0.kind) }) else { return watch.world(using: using) }
        lock.lock()
        if !asking {
            asking = true; late = false
            Thread.detachNewThread { [self] in
                let w = watch.world(using: using); lock.lock(); last = (w, ProcessInfo.processInfo.systemUptime); asking = false; let news = late ? tell : nil; lock.broadcast(); lock.unlock(); news?()
            }
            let end = Date() + most; while asking, lock.wait(until: end) {}      // only the first question waits
            if !asking, let last { lock.unlock(); return last.world }
        }
        late = true; let old = last.flatMap { ProcessInfo.processInfo.systemUptime - $0.at < keeps ? $0.world : nil }; lock.unlock()
        var w = old ?? AwakeWorld(); let now = watch.sleepReading(); w.power = now.power; w.heat = now.heat; w.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled; return w
    }
}
