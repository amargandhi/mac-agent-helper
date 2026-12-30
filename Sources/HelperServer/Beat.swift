import AppKit
import Darwin
import Foundation
import HelperCore

/// When which job runs. One beat wakes the Mac for all of them: every 15 seconds while somebody works or waits here, once a minute at rest. Pure, so a day can be tried in a moment.
/// Every time in here is from a clock that goes on in sleep and that nobody can set.
struct Beat: Sendable {
    static let busy: TimeInterval = 15, rest: TimeInterval = 57      // with its slack never more than a minute from one to the next
    struct Job: Sendable {
        var seconds: Double, slows: Double
        let isLook: Bool
        var last: Double?
        var next: Double, hasRun = false, isRunning = false, run = 0, left = 0
    }
    private(set) var jobs: [Job] = []

    mutating func add(_ seconds: Double, first: Double, slows: Double = 1, isLook: Bool = false) -> Int { jobs.append(Job(seconds: seconds, slows: slows, isLook: isLook, next: first)); return jobs.count - 1 }
    /// Rebase from the last start, so shortening takes effect now and lengthening cancels the earlier due time.
    mutating func interval(_ i: Int, _ seconds: Double) {
        guard jobs[i].seconds != seconds || jobs[i].slows != 1 else { return }
        jobs[i].seconds = seconds; jobs[i].slows = 1
        if let last = jobs[i].last { jobs[i].next = last + seconds }
    }
    mutating func reconsider(_ i: Int, _ now: Double) { jobs[i].next = min(jobs[i].next, now) }
    /// Those that run now. One that is still busy is not started again, and holds up nobody else.
    mutating func due(_ now: Double, heavy: Bool, resting: Bool = false) -> [Int] {
        jobs.indices.filter { i in
            // Three resting beats take 171s, plus or minus the 3s sleep tolerance.
            let early = resting && jobs[i].seconds == 180 ? Self.busy : Self.busy / 2
            guard jobs[i].left < 3, !jobs[i].isRunning, jobs[i].next <= now + (jobs[i].hasRun ? early : 1) else { return false }
            jobs[i].last = now; jobs[i].run += 1; jobs[i].isRunning = true; jobs[i].hasRun = true; jobs[i].next = now + jobs[i].seconds * (heavy ? jobs[i].slows : 1); return true
        }
    }
    mutating func ended(_ i: Int) { jobs[i].isRunning = false }
    mutating func leave(_ i: Int) { jobs[i].left += 1; ended(i) }
    mutating func returned(_ i: Int) { jobs[i].left -= 1 }
    /// Something happened: what this Mac is like is read at once, whatever the time.
    mutating func hurry(_ now: Double) { for i in jobs.indices where jobs[i].isLook { jobs[i].next = min(jobs[i].next, now) } }
    /// How long to sleep, and how much later is fine. Both together end on one shared beat, so no reading is ever older than the beat says.
    func pause(_ now: Double, resting: Bool) -> (seconds: Double, slack: Double) {
        let beat = resting ? Self.rest : Self.busy, slack = resting ? 3.0 : 2, next = (((now + slack) / beat).rounded(.down) + 1) * beat - slack
        // The first round of each job comes at its own time, once.
        if let first = jobs.filter({ !$0.hasRun }).map(\.next).min(), first < next { return (max(0.5, first - now), 1) }
        return (next - now, slack)
    }
}

/// What macOS tells, so nothing has to be looked at more often for it: a drive came or went, the Mac got hot, or memory is short.
final class MacNews: @unchecked Sendable {
    private var seen: [(NotificationCenter, NSObjectProtocol)] = [], pressure: (any DispatchSourceMemoryPressure)?
    private var relieved: ContinuousClock.Instant?
    func start(_ f: @escaping @Sendable () -> Void) {
        let ws = NSWorkspace.shared.notificationCenter, d = NotificationCenter.default
        for (c, n) in [(ws, NSWorkspace.didMountNotification), (ws, NSWorkspace.didUnmountNotification), (d, ProcessInfo.thermalStateDidChangeNotification), (d, .NSProcessInfoPowerStateDidChange)] { seen.append((c, c.addObserver(forName: n, object: nil, queue: nil) { _ in f() })) }
        let p = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))
        p.setEventHandler { [weak self] in
            f()
            guard let self, !p.data.intersection([.warning, .critical]).isEmpty else { return }
            let now = ContinuousClock.now
            if let relieved = self.relieved, now - relieved < .seconds(60) { return }
            self.relieved = now
            Task.detached(priority: .utility) {
                await Database.mainConnection?.shrink()
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        p.resume(); pressure = p
    }
    func stop() { for (c, o) in seen { c.removeObserver(o) }; seen = []; pressure?.cancel(); pressure = nil }
}

/// Whether the program this helper was started from is still in its place. Somebody who drags the app to the Trash wants it gone, and somebody who drags a new
/// one over it wants the new one, but macOS lets the old program run on until the next login: with the Mac kept awake, the VPN on and the new app asking an
/// old helper. Our own installer stops the helper before it moves anything.
struct OwnPlace: Sendable {
    enum Now: Sendable { case same, gone, replaced }
    typealias Look = (id: [UInt64]?, gone: Bool)
    private let path: String?, first: [UInt64]?, read: @Sendable (String) -> Look
    private var before = Now.same
    init(path: String? = Self.started(), read: @escaping @Sendable (String) -> Look = { OwnPlace.file($0) }) { self.path = path; self.read = read; first = path.flatMap { read($0).id } }
    private static func started() -> String? {
        var n: UInt32 = 0; _NSGetExecutablePath(nil, &n); var b = [CChar](repeating: 0, count: Int(n))
        return _NSGetExecutablePath(&b, &n) == 0 ? String(cString: b) : nil
    }
    private static func file(_ path: String) -> Look {
        var s = stat(); guard stat(path, &s) == 0 else { return (nil, errno == ENOENT || errno == ENOTDIR) }
        return ([UInt64(bitPattern: Int64(s.st_dev)), s.st_ino], false)
    }
    /// Asks the drive that the program is on, which may never answer. So never with a lock held.
    func ask() -> Look? { first == nil ? nil : path.map(read) }
    mutating func look() -> Now { note(ask()) }
    /// What two looks one after the other agree on. A folder that cannot be read says nothing.
    mutating func note(_ look: Look?) -> Now {
        guard let f = look, let first else { return .same }
        let now: Now = f.gone ? .gone : f.id.map { $0 != first } == true ? .replaced : .same
        defer { before = now }; return now == before ? now : .same
    }
}
