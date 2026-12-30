import Foundation
import HelperCore

/// Keeps `Paths.iconSignal` up to date: written at the start and when what the menu bar icon shows has changed, never as a heartbeat.
final class IconSignalWriter: @unchecked Sendable {
    private let hub: Hub, file: URL, lock = NSLock()
    private var task: Task<Void, Never>?, stopped = false
    /// One beat writes the host, the agents, the drives and more, one shortly after the other. They are looked at together: when the beat says it is over, or after this time.
    private let together: Double
    private(set) var looks = 0, late = 0      // how often the signal was worked out, and how often the time had to be waited out
    init(hub: Hub, file: URL, together: Double = 0.3) { self.hub = hub; self.file = file; self.together = together }

    func start() {
        task = Task(executorPreference: Lanes.work) { [self] in
            var last: IconSignal?
            while !Task.isCancelled {
                let stamp = hub.changes.stamp(Hub.iconParts), (now, until) = await hub.icon(); lock.withLock { looks += 1 }
                if now != last { do { if try write(now) { last = now } } catch { FileHandle.standardError.write(Data("Could not write the icon signal: \(error)\n".utf8)) } }
                do {
                    try await hub.changes.next(Hub.iconParts, after: stamp, within: min(3600, max(0.1, until.timeIntervalSinceNow + 0.05)))
                } catch { return }
                // Only coalesce with a beat when an icon part actually changed; a deadline wakeup (snooze/notice/staleness) has no beat end to wait for.
                if hub.changes.stamp(Hub.iconParts) != stamp, await !hub.beatEnd.wait(together) { lock.withLock { late += 1 } }
            }
        }
    }
    /// Takes the file away, so nobody reads an old one as current.
    func stop() { task?.cancel(); lock.lock(); defer { lock.unlock() }; stopped = true; try? FileManager.default.removeItem(at: file) }

    private func write(_ s: IconSignal) throws -> Bool {
        let d = try Wire.encoder().encode(s), folder = file.deletingLastPathComponent(), tmp = folder.appending(path: ".icon.\(getpid())")
        lock.lock(); defer { lock.unlock() }; guard !stopped else { return false }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { _ = unlink(tmp.path) }
        try PlainFile.write(d, to: tmp.path)
        guard rename(tmp.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
    }
}

/// Says that a beat is over to the one who gathers what it wrote. Without that he goes on when his time is up, which costs the Mac a waking of its own.
final class BeatEnd: @unchecked Sendable {
    private let lock = NSLock(); private var waiting: (go: CheckedContinuation<Bool, Never>, timer: UInt64?, turn: Int)?, turn = 0
    func say() { end(true, nil) }
    var isAwaited: Bool { lock.withLock { waiting != nil } }
    /// False: the time was up first, or another one waits now.
    func wait(_ seconds: Double) async -> Bool {
        end(false, nil); let mine = lock.withLock { turn += 1; return turn }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                lock.withLock { waiting = (c, nil, mine) }
                let t = Deadlines.shared.after(seconds, slack: seconds / 3) { [weak self] in self?.end(false, mine) }
                if !lock.withLock({ if waiting?.turn == mine { waiting?.timer = t; return true }; return false }) { Deadlines.shared.cancel(t) }
                if Task.isCancelled { end(false, mine) }
            }
        } onCancel: { end(false, mine) }
    }
    private func end(_ said: Bool, _ only: Int?) {
        guard let w = lock.withLock({ () -> (go: CheckedContinuation<Bool, Never>, timer: UInt64?, turn: Int)? in guard let w = waiting, only == nil || w.turn == only else { return nil }; waiting = nil; return w }) else { return }
        if let t = w.timer { Deadlines.shared.cancel(t) }; w.go.resume(returning: said)
    }
}
