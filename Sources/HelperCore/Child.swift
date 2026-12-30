import Foundation

/// Lets so many in at a time. The rest are suspended, first come first served.
public final class Turns: @unchecked Sendable {
    private let lock = NSLock(); private var free: Int, line: [(ticket: Int, go: CheckedContinuation<Bool, Never>)] = [], first = 0, last = 0, gone: Set<Int> = []
    public init(_ n: Int) { free = n }
    public func enter() async { _ = await wait(number()) }
    /// For work that nobody needs once its caller has gone. false: the caller went while it waited, so it has no place and must not `leave`.
    public func enterUnlessCancelled() async -> Bool {
        let ticket = number()
        let isIn = await withTaskCancellationHandler { await wait(ticket) } onCancel: { drop(ticket) }
        lock.withLock { _ = gone.remove(ticket) }; return isIn
    }
    private func number() -> Int { lock.withLock { last += 1; return last } }
    private func wait(_ ticket: Int) async -> Bool {
        await withCheckedContinuation { c in
            let now: Bool? = lock.withLock {
                if gone.contains(ticket) { return false }
                if free > 0 { free -= 1; return true }
                line.append((ticket, c)); return nil
            }
            if let now { c.resume(returning: now) }
        }
    }
    private func drop(_ ticket: Int) {
        let c = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            gone.insert(ticket)
            guard let i = line[first...].firstIndex(where: { $0.ticket == ticket }) else { return nil }
            return line.remove(at: i).go
        }
        c?.resume(returning: false)
    }
    public func leave() {
        lock.lock(); var next: CheckedContinuation<Bool, Never>?
        if first < line.count { next = line[first].go; first += 1; if first == line.count { line = []; first = 0 } } else { free += 1 }
        lock.unlock(); next?.resume(returning: true)
    }
}

extension Pipe {
    /// nil when no more files can be opened. `Pipe()` then gives one with nothing in it: reading it reads this process's own input, and writing to it crashes.
    public static func whole() -> Pipe? {
        let p = Pipe(), a = p.fileHandleForReading.fileDescriptor, b = p.fileHandleForWriting.fileDescriptor
        func isPipe(_ f: Int32) -> Bool { var s = stat(); return fstat(f, &s) == 0 && s.st_mode & S_IFMT == S_IFIFO }
        return a != b && isPipe(a) && isPipe(b) ? p : nil
    }
}

/// One program for `Shell.run`. The kernel says when it writes and when it ends, so no thread waits for it. All state is touched on `q` only.
final class Child: @unchecked Sendable {
    private let p: Process, q = DispatchQueue(label: "com.agenthelper.child", qos: .utility)
    private var done: ((ShellResult) -> Void)?, text = [Data(), Data()], reading: [Int: DispatchSourceRead] = [:], ended = false, tooMuch = false, timedOut = false, timers: [DispatchSourceTimer] = []
    private let pipe: () -> Pipe?, most: Int      // more than any program here has to say
    init(_ p: Process, pipe: @escaping () -> Pipe? = Pipe.whole, most: Int = 256_000_000, _ done: @escaping (ShellResult) -> Void) { self.p = p; self.pipe = pipe; self.most = most; self.done = done }

    func cancelRead() { q.async { [self] in
        guard done != nil, !timedOut else { return }
        timedOut = true; stopReading()
        if !ended && p.isRunning { kill(p.processIdentifier, SIGKILL) }
    } }
    func start(_ input: Data?, timeout: TimeInterval, deadline: ContinuousClock.Instant? = nil) { q.async { [self] in
        if let deadline, timeout <= 0 || ContinuousClock.now >= deadline {
            let d = done; done = nil; d?(.init(status: 1, out: "", err: "", timedOut: true)); return
        }
        guard let o = pipe(), let r = pipe(), let i = input == nil ? .some(nil) : pipe().map(Optional.some) else {
            let d = done; done = nil; d?(.init(status: 127, out: "", err: "Too many files are open here, so the program was not started. Try again in a minute.", timedOut: false)); return
        }
        p.standardOutput = o; p.standardError = r; p.standardInput = i ?? FileHandle.nullDevice
        p.terminationHandler = { [self] _ in q.async { self.ended = true; self.after(3) { self.stopReading() }; self.finish() } }
        do { try p.run() } catch { p.terminationHandler = nil; let d = done; done = nil; d?(.init(status: 127, out: "", err: "\(error.localizedDescription)", timedOut: false)); return }
        for (n, h) in [o.fileHandleForReading, r.fileHandleForReading].enumerated() {
            // Read here and not by DispatchIO, which reads ahead without end: a program that never stops writing would fill the memory and keep its own time limit waiting.
            let f = h.fileDescriptor, from = DispatchSource.makeReadSource(fileDescriptor: f, queue: q); _ = fcntl(f, F_SETFL, O_NONBLOCK)
            from.setEventHandler { [self] in read(n, f) }; from.setCancelHandler { try? h.close() }; reading[n] = from; from.resume()
        }
        if let input, let i {
            let h = i.fileHandleForWriting, io = DispatchIO(type: .stream, fileDescriptor: h.fileDescriptor, queue: q) { _ in try? h.close() }
            io.write(offset: 0, data: input.withUnsafeBytes { DispatchData(bytes: $0) }, queue: q) { end, _, _ in if end { io.close(flags: .stop) } }
        }
        if let deadline {
            let left = (deadline - ContinuousClock.now).components
            let remaining = Double(left.seconds) + Double(left.attoseconds) / 1e18
            after(max(0, min(timeout, remaining))) { [self] in cancelRead() }
            return
        }
        after(timeout) { [self] in
            guard done != nil, !tooMuch else { return }
            timedOut = true; if ended { stopReading(); return }      // it ended, but not all it had to say came in time
            end()
        }
    } }
    /// A megabyte at most, then others on the queue have their turn.
    private func read(_ n: Int, _ f: Int32) {
        for _ in 0..<16 {
            let got = withUnsafeTemporaryAllocation(byteCount: 65_536, alignment: 1) { b in let c = Darwin.read(f, b.baseAddress, b.count); if c > 0 { text[n].append(contentsOf: b[..<c]) }; return c }
            if got > 0 { guard text[0].count + text[1].count > most else { continue }; tooMuch = true; text = [Data(), Data()]; stopReading(); return end() }
            if got < 0, errno == EINTR { continue }; if got < 0, errno == EAGAIN { return }
            reading.removeValue(forKey: n)?.cancel(); return finish()
        }
    }
    private func stopReading() { for x in reading.values { x.cancel() }; reading = [:]; finish() }
    private func end() { p.terminate(); after(2) { [self] in if p.isRunning { kill(p.processIdentifier, SIGKILL) } } }
    private func after(_ s: TimeInterval, _ f: @escaping () -> Void) {
        let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now() + s, leeway: .milliseconds(Int(max(1, min(500, s * 20))))); t.setEventHandler(handler: f); t.resume(); timers.append(t)
    }
    /// Over when it has ended and both pipes are empty. Something it started may still hold a pipe: that is waited for 3 seconds, and what came is kept.
    private func finish() {
        guard ended, reading.isEmpty, let d = done else { return }
        done = nil; timers.forEach { $0.cancel() }; timers = []; p.terminationHandler = nil
        if tooMuch { return d(.init(status: p.terminationStatus == 0 ? 1 : p.terminationStatus, out: "", err: "The program wrote more than \(most / 1_000_000) MB, so it was stopped and nothing it wrote was used.", timedOut: timedOut)) }
        d(.init(status: p.terminationStatus, out: String(decoding: text[0], as: UTF8.self), err: String(decoding: text[1], as: UTF8.self), timedOut: timedOut))
    }
}

/// Waits for a program that was started with `Process`. `waitUntilExit` may not be used for that: it turns the run loop of its thread, and on a
/// thread of Swift's own the news that the program ended can go past it. It then waited for ever, woke the Mac many times a second, and no
/// chat was counted any more until the helper was started again.
public final class ProgramEnd: @unchecked Sendable {
    private let ended = DispatchSemaphore(value: 0), process: Process
    /// Before `run()`.
    public init(_ p: Process) { process = p; p.terminationHandler = { [ended] _ in ended.signal() } }
    /// How it ended: its own number, or -1 when a signal ended it. nil: it was still there after `seconds`, and was stopped.
    public func code(within seconds: Double = .infinity) -> Int32? {
        if !wait(seconds) {
            guard process.isRunning else { return number }          // only the news of its end is late
            process.terminate(); if !wait(2), process.isRunning { kill(process.processIdentifier, SIGKILL); _ = wait(2) }
            return nil
        }
        return number
    }
    /// No longer needed. One that does not listen is ended two seconds later, so they never pile up. Nobody waits for it.
    public func stop() {
        guard process.isRunning else { return }; process.terminate()
        Deadlines.shared.after(2) { [self] in if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    }
    /// For a program whose output has ended already, so it has only to go.
    public var isGood: Bool { code(within: 10) == 0 }
    private var number: Int32 { process.terminationReason == .exit ? process.terminationStatus : -1 }
    /// Can be asked again: the news is put back.
    private func wait(_ seconds: Double) -> Bool {
        if seconds == .infinity { ended.wait() } else if ended.wait(timeout: .now() + seconds) == .timedOut { return false }
        ended.signal(); return true
    }
}
