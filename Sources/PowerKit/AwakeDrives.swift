import Foundation
import HelperCore

/// Keeps the chosen drives from going to sleep, while we keep the Mac awake. The smallest touch that reaches the drive itself is one short hidden file, written again every two minutes and removed afterwards.
/// A drive that has stopped answering is left alone: there is never a second touch before the first one has come back.
final class AwakeDrives: @unchecked Sendable {
    static let file = ".mac-agent-helper-awake", mark = "Mac Agent Helper keeps this drive awake. Safe to delete.\n"
    private struct One { var path: String, turn = 0, done: Date? = nil, problem: String? = nil }
    private let lock = NSLock(), every: TimeInterval, slow: TimeInterval, touch: @Sendable (String, String) -> String?, clear: @Sendable (String, String) -> Void
    // A stopped hold may still be writing or clearing. Reserve the path until it returns,
    // even if a new hold has already replaced the old one in drives.
    private var busy: [String: Date] = [:]
    private var drives: [String: One] = [:], timer: DispatchSourceTimer?, turns = 0
    var changed: (@Sendable () -> Void)?
    /// nil from `touch` is success; otherwise what is wrong, in words.
    init(every: TimeInterval = 120, slow: TimeInterval = 20, markers: AwakeDriveMarker? = nil,
         touch: @escaping @Sendable (String) -> String? = AwakeDrives.touch,
         clear: @escaping @Sendable (String) -> Void = AwakeDrives.clear) {
        self.every = every; self.slow = slow
        if let markers {
            self.touch = { id, p in markers.touch(p, drive: id) }
            self.clear = { id, p in markers.clear(p, drive: id) }
        } else {
            self.touch = { _, p in touch(p) }; self.clear = { _, p in clear(p) }
        }
    }
    var isRunning: Bool { lock.withLock { timer != nil } }

    /// `paths`: drive id → where it is, only the ones that are here. Empty: stop, and leave nothing behind.
    func keep(_ paths: [String: String]) {
        let (fresh, old) = lock.withLock { () -> ([String], [String: String]) in
            let left = drives.filter { paths[$0.key] != $0.value.path }, new = paths.filter { drives[$0.key]?.path != $0.value }.map(\.key)
            for id in left.keys { drives[id] = nil }; for id in new { drives[id] = One(path: paths[id]!) }
            if drives.isEmpty { timer?.cancel(); timer = nil } else if timer == nil {
                let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility)); t.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(Int(every * 100))); t.setEventHandler { [weak self] in self?.round() }; t.resume(); timer = t
            }
            return (new, left.filter { $0.value.done != nil && $0.value.problem == nil }.mapValues(\.path))
        }
        tidy(old)
        for id in fresh { start(id) }
    }
    private func round() { for id in lock.withLock({ Array(drives.keys) }) { start(id) } }
    private func start(_ id: String) {
        guard let (path, turn) = lock.withLock({ () -> (String, Int)? in
            guard let d = drives[id], busy[d.path] == nil else { return nil }
            turns += 1; busy[d.path] = Date(); drives[id]!.turn = turns
            return (d.path, turns)
        }) else { return }
        // On a thread of its own: a dead drive can hold it for ever, and then only it is lost.
        let touch = touch, clear = clear
        Thread.detachNewThread { [weak self] in
            let wrong = touch(id, path)
            var news = false
            let accepted = self.map { me in
                me.lock.withLock {
                    guard let d = me.drives[id], d.turn == turn else { return false }
                    me.busy[path] = nil
                    me.drives[id]!.problem = wrong
                    if wrong == nil { me.drives[id]!.done = Date() }
                    news = d.problem != wrong || d.done == nil
                    return true
                }
            } ?? false
            if !accepted {
                if wrong == nil { clear(id, path) }
                self?.finished(path)
            }
            if news { self?.changed?() }
        }
    }
    private func finished(_ path: String) {
        let next = lock.withLock {
            busy[path] = nil
            return drives.first { $0.value.path == path && $0.value.turn == 0 }?.key
        }
        if let next { start(next) }
    }
    func tidy(_ paths: [String]) { for p in paths { tidy(["": p]) } }
    func tidy(_ paths: [String: String]) {
        for (id, p) in paths {
            let reserved = lock.withLock {
                guard busy[p] == nil, !drives.values.contains(where: { $0.path == p }) else { return false }
                busy[p] = Date(); return true
            }
            if reserved { let clear = clear; Thread.detachNewThread { [weak self] in clear(id, p); self?.finished(p) } }
        }
    }
    /// What to say about one drive. nil: it is not being kept awake now.
    func state(_ id: String) -> (state: AwakeDrive.State, note: String?)? {
        lock.withLock {
            guard let d = drives[id] else { return nil }
            if let b = busy[d.path], Date().timeIntervalSince(b) > slow { return (.unavailable, "This drive is not answering. It is left alone until it does.") }
            if let p = d.problem { return (.unavailable, p) }; return (d.done == nil ? .waiting : .on, nil)
        }
    }
    deinit { timer?.cancel() }

    // Folder-only entry points for the synthetic drive fixtures.
    @Sendable static func touch(_ folder: String) -> String? { AwakeDriveMarker().touch(folder) }
    @Sendable static func clear(_ folder: String) { AwakeDriveMarker().clear(folder) }
}
