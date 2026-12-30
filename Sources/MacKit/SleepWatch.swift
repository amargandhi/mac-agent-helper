import AppKit
import Darwin
import Foundation
import HelperCore
import IOKit
import IOKit.pwr_mgt
import notify

/// macOS must get its answer even if all the Swift workers are busy.
final class SleepGate: Sendable {
    private let queue = DispatchQueue(label: "agenthelper.sleep.limit", qos: .userInitiated), limit: Double
    init(limit: Double = 1.8) { self.limit = limit }

    func hold(_ work: @escaping @Sendable () async -> Void, allow: @escaping @Sendable () -> Void) {
        ask({ await work(); return false }, reply: { _ in allow() })
    }
    /// nil means the timer answered first.
    func ask(_ work: @escaping @Sendable () async -> Bool, reply: @escaping @Sendable (Bool?) -> Void) {
        Reply(queue: queue, limit: limit, reply: reply).start(work)
    }

    /// Only the winner takes the answer, even if cancellation ends the work at once.
    private final class Reply: @unchecked Sendable {
        private let timer: DispatchSourceTimer
        private let lock = NSLock()
        private var reply: (@Sendable (Bool?) -> Void)?
        init(queue: DispatchQueue, limit: Double, reply: @escaping @Sendable (Bool?) -> Void) {
            self.reply = reply
            timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.schedule(deadline: .now() + limit, leeway: .nanoseconds(0))
        }
        func start(_ work: @escaping @Sendable () async -> Bool) {
            lock.withLock {
                let task = Task(priority: .high) { let answer = await work(); self.finish(answer) }
                timer.setEventHandler { self.finish(nil, cancel: task) }
                timer.activate()
            }
        }
        private func finish(_ value: Bool?, cancel task: Task<Void, Never>? = nil) {
            let answer = lock.withLock { defer { reply = nil }; return reply }
            guard let answer else { return }
            timer.cancel(); answer(value); task?.cancel()
        }
    }
}

/// Give a network that keeps changing longer to settle.
struct MoveJudge: Sendable {
    private var last: String?, moves: [Double] = []
    private(set) var offline = false
    mutating func woke(at place: String) { last = place; offline = false }
    mutating func path(online: Bool, place: String, now: Double) -> Double? {
        guard online else { offline = true; return nil }
        let moved = offline || (last != nil && last != place)
        last = place; offline = false
        guard moved else { return nil }
        moves.removeAll { now - $0 >= 600 }; moves.append(now)
        return [2.0, 2, 30, 60, 120][min(moves.count - 1, 4)]
    }
}

/// Keep sleep and changes of network together so one wake gives one call.
final class SleepWatch: @unchecked Sendable {
    enum Asked: Sendable { case restart, shutdown, logout, cancelled }
    private let lock = NSLock(), gate: SleepGate, question: SleepGate
    private var keep: (@Sendable () async -> Bool)?, askedAt: Date?, missed = 0
    private let readBits: @Sendable () -> Int?, readLid: @Sendable () -> Bool?, readPlace: @Sendable () -> String
    private var leaving: (@Sendable (MacLife) async -> Void)?, back: (@Sendable (BackAgain) async -> Void)?
    private var asleep = false, since = 0.0, judge = MoveJudge(), wait: Task<Void, Never>?, end: MacLife?
    private var registration: Registration?

    init(limit: Double = 1.8, askLimit: Double = 8, capabilities: @escaping @Sendable () -> Int?, lidClosed: @escaping @Sendable () -> Bool?, place: @escaping @Sendable () -> String) {
        gate = SleepGate(limit: limit); question = SleepGate(limit: askLimit); readBits = capabilities; readLid = lidClosed; readPlace = place
    }
    func follow(leaving: @escaping @Sendable (MacLife) async -> Void, back: @escaping @Sendable (BackAgain) async -> Void) {
        lock.withLock { self.leaving = leaving; self.back = back }
    }
    func askBeforeSleep(_ keep: @escaping @Sendable () async -> Bool) { lock.withLock { self.keep = keep } }
    func power(_ message: UInt32, allow: @escaping @Sendable () -> Void, refuse: (@Sendable () -> Void)? = nil) {
        switch message {
        case 0xe000_0270:
            guard let ask = lock.withLock({ askedAt = Date(); return keep }) else { allow(); return }
            question.ask(ask) { [weak self] result in
                guard let self else { allow(); return }
                let no = self.lock.withLock {
                    guard self.keep != nil else { return false }
                    if let result { self.missed = 0; return result }
                    guard self.missed < 3 else { return false }
                    self.missed += 1; return true
                }
                if no, let refuse { refuse() } else { allow() }
            }
        case 0xe000_0280:
            let at = Date()
            let (say, idle) = lock.withLock { () -> ((@Sendable (MacLife) async -> Void)?, Bool) in
                guard !asleep, let leaving else { return (nil, false) }
                asleep = true; since = ProcessInfo.processInfo.systemUptime; wait?.cancel(); wait = nil
                defer { askedAt = nil }
                return (leaving, askedAt.map { (0...60).contains(at.timeIntervalSince($0)) } ?? false)
            }
            guard let say else { allow(); return }
            gate.hold({ [readLid] in
                var life = MacLife(state: .asleep, because: readLid() == true ? .lid : nil, at: at)
                life.asked = idle; await say(life)
            }, allow: allow)
        case 0xe000_0300: look(); darkLook()
        default: break
        }
    }
    /// Up again without its screen, for a moment only: a job that arrived over the network needs a hold before macOS lets go again.
    private func darkLook() {
        guard let ask = lock.withLock({ asleep ? keep : nil }) else { return }
        Task(priority: .high) { _ = await ask() }
    }
    /// The ordinary look every 15 seconds can fall between the last word and the sleep itself, when everything is still on.
    /// This clock stands still during sleep, so 20 seconds on it mean that the Mac is up again, or never went.
    func lookNow(now: Double = ProcessInfo.processInfo.systemUptime) { if lock.withLock({ asleep && now - since >= 20 }) { look() } }
    func look() {
        guard lock.withLock({ asleep }) else { return }
        // A dark wake need not bring the screen back. The property is undocumented and may go away.
        if let bits = readBits(), bits & 2 == 0 { return }
        let place = readPlace()
        let say = lock.withLock { () -> (@Sendable (BackAgain) async -> Void)? in
            guard asleep else { return nil }
            asleep = false; judge.woke(at: place)
            return back
        }
        if let say { Task { await say(.woke) } }
    }
    func path(online: Bool, now: Double = ProcessInfo.processInfo.systemUptime) {
        guard lock.withLock({ !asleep }) else { return }
        let place = online ? readPlace() : ""
        lock.withLock {
            guard !asleep, let seconds = judge.path(online: online, place: place, now: now) else { return }
            wait?.cancel()
            wait = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                await self?.settled()
            }
        }
    }
    private func settled() async {
        let say = lock.withLock { () -> (@Sendable (BackAgain) async -> Void)? in
            guard !Task.isCancelled else { return nil }
            wait = nil
            return asleep || judge.offline ? nil : back
        }
        await say?(.moved)
    }
    func asked(_ e: Asked) {
        lock.withLock {
            let now = Date()
            switch e {
            case .restart, .shutdown: end = MacLife(state: .off, because: e == .restart ? .restart : .shutdown, at: now)
            case .logout:
                if let end, end.state == .off, now.timeIntervalSince(end.at) < 600 { return }
                end = MacLife(state: .signedOut, because: .logout, at: now)
            case .cancelled: end = nil
            }
        }
    }
    func ending(now: Date = Date()) -> MacLife? {
        lock.withLock { guard let end, now.timeIntervalSince(end.at) < 600 else { return nil }; return end }
    }

    func start() {
        lock.withLock { if registration == nil { registration = Registration(self) } }
    }
    func stop() {
        let old = lock.withLock {
            wait?.cancel(); wait = nil; asleep = false; judge = MoveJudge(); end = nil
            leaving = nil; back = nil; keep = nil; askedAt = nil; missed = 0
            defer { registration = nil }; return registration
        }
        old?.stop()
    }
    deinit { stop() }

    /// Keep the IOKit context alive until queued messages and any outstanding answer have finished.
    private final class Registration: @unchecked Sendable {
        private let queue = DispatchQueue(label: "agenthelper.sleep", qos: .userInitiated)
        private let lock = NSLock()
        private weak var target: SleepWatch?
        private var watch: SleepWatch? { lock.withLock { target } }
        private var power: io_connect_t = 0, port: IONotificationPortRef?, note: io_object_t = 0
        private var tokens: [Int32] = [], screen: NSObjectProtocol?

        init(_ watch: SleepWatch) {
            target = watch
            power = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { context, _, message, argument in
                guard let context else { return }
                let r = Unmanaged<Registration>.fromOpaque(context).takeUnretainedValue(), id = Int(bitPattern: argument)
                if let watch = r.watch { watch.power(message, allow: { IOAllowPowerChange(r.power, id) }, refuse: { IOCancelPowerChange(r.power, id) }) }
                else if message == 0xe000_0270 || message == 0xe000_0280 { IOAllowPowerChange(r.power, id) }
            }, &note)
            if let port { IONotificationPortSetDispatchQueue(port, queue) }
            let names: [(String, Asked)] = [("restartinitiated", .restart), ("shutdownInitiated", .shutdown), ("logoutInitiated", .logout), ("logoutcancelled", .cancelled)]
            for (name, event) in names {
                var token: Int32 = 0
                if notify_register_dispatch("com.apple.system.loginwindow." + name, &token, queue, { [weak self] _ in self?.watch?.asked(event) }) == 0 { tokens.append(token) }
            }
            screen = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { [weak self] _ in self?.watch?.look() }
        }
        func stop() {
            lock.withLock { target = nil }
            for token in tokens { notify_cancel(token) }
            if let screen { NSWorkspace.shared.notificationCenter.removeObserver(screen) }
            if power != 0 { IODeregisterForSystemPower(&note) }
            if let port { IONotificationPortDestroy(port) }
            queue.async { withExtendedLifetime(self) {} }
        }
        deinit { if power != 0 { IOServiceClose(power) } }
    }

    private static func property(_ key: String) -> CFTypeRef? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }; defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, key as CFString, nil, 0)?.takeRetainedValue()
    }
    static func capabilities() -> Int? { property("System Capabilities") as? Int }
    static func lidClosed() -> Bool? { property("AppleClamshellState") as? Bool }

    /// A UDP connect chooses a local address without sending anything. The last half of IPv6 can change on its own.
    static func place() -> String {
        ["192.0.2.1", "2001:db8::1"].compactMap { host -> String? in
            var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
            hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV; hints.ai_socktype = SOCK_DGRAM
            guard getaddrinfo(host, "9", &hints, &list) == 0, let list else { return nil }
            defer { freeaddrinfo(list) }
            let d = list.pointee, fd = socket(d.ai_family, SOCK_DGRAM, 0)
            guard fd >= 0 else { return nil }; defer { close(fd) }
            guard connect(fd, d.ai_addr, d.ai_addrlen) == 0 else { return nil }
            var local = sockaddr_storage(), size = socklen_t(MemoryLayout<sockaddr_storage>.size)
            return withUnsafeMutablePointer(to: &local) { p in
                guard p.withMemoryRebound(to: sockaddr.self, capacity: 1, { getsockname(fd, $0, &size) }) == 0 else { return nil }
                if d.ai_family == AF_INET {
                    let address = p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    return withUnsafeBytes(of: address) { $0.map { String($0) }.joined(separator: ".") }
                }
                let address = p.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                return withUnsafeBytes(of: address) { bytes in
                    stride(from: 0, to: 8, by: 2).map { String(UInt16(bigEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt16.self)), radix: 16) }.joined(separator: ":")
                }
            }
        }.joined(separator: " ")
    }
}
