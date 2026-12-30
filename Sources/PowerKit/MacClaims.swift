import Foundation
import HelperCore
import IOKit.pwr_mgt

/// Everything Keep awake asks of macOS to stay awake, and the clock and timers that go with it. The tests have a made-up Mac here that can refuse, forget and hang.
struct MacClaims: Sendable {
    var make: @Sendable (_ kind: Assertion.Kind, _ name: String, _ seconds: Double) -> (IOReturn, IOPMAssertionID)
    var drop: @Sendable (IOPMAssertionID) -> Void
    /// nil: macOS did not say.
    var read: @Sendable () -> OtherHolders.Read?
    /// Seconds on a clock that nobody can set. Time asleep counts.
    var steady: @Sendable () -> Double
    var after: @Sendable (Double, @escaping @Sendable () -> Void) -> UInt64
    var cancel: @Sendable (UInt64) -> Void

    static let real = MacClaims(
        make: { kind, name, seconds in
            let p: [String: Any] = [
                kIOPMAssertionTypeKey: kind.type, kIOPMAssertionNameKey: name, kIOPMAssertionLevelKey: kIOPMAssertionLevelOn,
                kIOPMAssertionTimeoutKey: seconds.rounded(.up) + 1,      // macOS counts whole seconds, and can end one up to a second early. We let go on time ourselves
                kIOPMAssertionTimeoutActionKey: kIOPMAssertionTimeoutActionRelease,
            ]
            var id: IOPMAssertionID = 0; let rc = IOPMAssertionCreateWithProperties(p as CFDictionary, &id); return (rc, id)
        },
        drop: { IOPMAssertionRelease($0) }, read: { OtherHolders.read() }, steady: { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 },
        after: { Deadlines.shared.after($0, slack: 0.05, asleep: true, $1) }, cancel: { Deadlines.shared.cancel($0) })
}

/// The engine renews its own claims. Should it stand still, in a question to macOS that never comes back, they would run out in the middle of the work.
/// Then these take over, from a thread of their own, until it looks again: for half an hour after its last look at most, and never past the end somebody chose.
/// By that time the helper has started itself again. So a stuck helper cannot keep a Mac awake for ever.
final class SpareClaims: @unchecked Sendable {
    struct One: Equatable { var reason: String, kind: Assertion.Kind, until: Double? }      // until: on the steady clock
    static let most = WorkSigns.blind, before = 120.0
    let queue = DispatchQueue(label: "agenthelper.awake.spare", qos: .userInitiated); private let mac: MacClaims, lock = NSLock()
    private var list: [One] = [], lookedAt = 0.0, timer: (at: Double, id: UInt64)?, held: [Assertion] = []
    init(_ mac: MacClaims) { self.mac = mac }
    deinit { if let timer { mac.cancel(timer.id) } }
    var isWaiting: Bool { lock.withLock { timer != nil } }
    var count: Int { lock.withLock { held.count } }

    /// The engine has looked and holds `list` itself, the first of it until `ends`.
    func looked(_ list: [One], ends: Double?, now: Double) {
        let old = lock.withLock { () -> [Assertion] in
            self.list = list; lookedAt = now; arm(list.isEmpty ? nil : ends.map { $0 - Self.before }, now)
            defer { held = [] }; return held
        }
        withExtendedLifetime(old) {}      // let go of without the lock: that is a question to macOS as well
    }
    /// With the lock held.
    private func arm(_ at: Double?, _ now: Double) {
        if let at, let timer, abs(timer.at - at) < 1, timer.at > now { return }
        if let timer { mac.cancel(timer.id) }; timer = nil
        guard let at else { return }
        timer = (at, mac.after(max(0.02, at - now)) { [weak self] in self?.queue.async { self?.take() } })
    }
    private func take() {
        let (list, looked) = lock.withLock { timer = nil; return (self.list, lookedAt) }
        let now = mac.steady(), end = looked + Self.most; var new: [Assertion] = [], left = 0.0, missed = false
        for x in list {
            let s = min(x.until ?? end, end) - now; guard s > 1 else { continue }; left = max(left, s)
            if let a = try? Assertion(reason: x.reason, seconds: s, kind: x.kind, mac: mac) { new.append(a) } else { missed = true }
        }
        let old = lock.withLock { () -> [Assertion] in
            guard lookedAt == looked else { return new }      // the engine was quicker
            if missed { arm(now + 15, now) } else if left > Assertion.longest { arm(now + Assertion.longest - 235, now) }
            defer { held = new }; return held
        }
        withExtendedLifetime(old) {}
    }
}
