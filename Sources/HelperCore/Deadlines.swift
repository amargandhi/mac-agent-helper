import Darwin
import Foundation

/// Calls back when a time is over, from one thread of its own.
/// macOS shares at most 64 threads out among all concurrent queues of a program, `.global()` among them, and `Task.sleep` gets its timer there too.
/// When jobs that hang hold all of those, none of their deadlines would ever pass.
public final class Deadlines: @unchecked Sendable {
    public static let shared = Deadlines()
    private let events = kqueue(), lock = NSLock(), spare = DispatchQueue(label: "com.agenthelper.deadlines", qos: .userInitiated)
    private var waiting: [UInt64: @Sendable () -> Void] = [:], last: UInt64 = 0

    init() {
        guard events >= 0 else { return }
        let t = Thread { [events, weak self] in
            var due = [kevent64_s](repeating: kevent64_s(), count: 32)
            while true {
                let n = kevent64(events, nil, 0, &due, Int32(due.count), 0, nil)
                if n < 0, errno != EINTR { return }
                for i in 0..<Int(max(0, n)) { self?.fire(due[i].ident) }
            }
        }
        t.name = "com.agenthelper.deadlines"; t.qualityOfService = .userInitiated; t.stackSize = 256 << 10; t.start()
    }
    private func fire(_ id: UInt64) { lock.withLock { waiting.removeValue(forKey: id) }?() }

    /// `f` runs once, unless it is called off first. It must not block: every other deadline waits behind it.
    /// `asleep`: the time this Mac is asleep counts too.
    @discardableResult public func after(_ seconds: Double, slack: Double = 0.1, asleep: Bool = false, _ f: @escaping @Sendable () -> Void) -> UInt64 {
        func ns(_ s: Double) -> Int64 { Int64(min(max(s, 0), 1e9) * 1e9) }      // no more than 30 years
        let id = lock.withLock { last += 1; waiting[last] = f; return last }
        var e = kevent64_s(ident: id, filter: Int16(EVFILT_TIMER), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_NSECONDS) | UInt32(NOTE_LEEWAY) | (asleep ? UInt32(NOTE_MACH_CONTINUOUS_TIME) : 0),
                           data: ns(seconds), udata: 0, ext: (0, UInt64(ns(slack))))
        if kevent64(events, &e, 1, nil, 0, 0, nil) != 0 { spare.asyncAfter(deadline: .now() + .nanoseconds(Int(ns(seconds)))) { [weak self] in self?.fire(id) } }      // no room for one: a serial queue does not depend on the 64 either
        return id
    }
    public func cancel(_ id: UInt64) {
        guard lock.withLock({ waiting.removeValue(forKey: id) }) != nil else { return }
        var e = kevent64_s(ident: id, filter: Int16(EVFILT_TIMER), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: 0, ext: (0, 0)); _ = kevent64(events, &e, 1, nil, 0, 0, nil)
    }
    /// How many deadlines wait now. Only the tests ask.
    var waitingCount: Int { lock.withLock { waiting.count } }
}

/// Work that can hang on a drive or a service. It gets a thread also when the 64 that queues share are stuck, and never takes one of those.
/// macOS gives every serial queue a thread of its own while it works, up to 512 in all.
public enum OwnThread {
    public static func run(_ qos: DispatchQoS = .utility, _ f: @escaping @Sendable () -> Void) { DispatchQueue(label: "com.agenthelper.own", qos: qos, autoreleaseFrequency: .workItem).async(execute: f) }
}
