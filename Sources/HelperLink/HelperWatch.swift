import Darwin
import Foundation

@MainActor package final class HelperWatch {
    private let watch: SignalWatch
    package var isGone: Bool { watch.isGone }

    package init?(socket: String, changed: @escaping () -> Void) {
        guard let w = SignalWatch(socket: socket, queue: .main, changed: { MainActor.assumeIsolated { changed() } }) else { return nil }
        watch = w
    }
    package func followHelper() async { await watch.followHelper() }
}

/// Says when to read again, without a timer. The helper rewrites one small file, alone in its folder, when what the icon shows changes,
/// and when it starts or stops cleanly. The kernel reports a crash. An older helper has only its data folder to watch.
package final class SignalWatch: @unchecked Sendable {
    private let folder: DispatchSourceFileSystemObject, socket: String, queue: DispatchQueue
    private let lock = NSRecursiveLock()     // changed can itself cancel the watch
    private var changed: (@Sendable () -> Void)?
    private var helper: DispatchSourceProcess?, waiting = false, gone = false
    package let isSignals: Bool
    package var isGone: Bool { lock.withLock { gone } }
    package var follows: Bool { lock.withLock { helper != nil } }

    package init?(socket: String, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        let endpoint = Endpoint(socket: socket), own = Darwin.open(endpoint.signal.deletingLastPathComponent().path, O_EVTONLY)
        let fd = own >= 0 ? own : Darwin.open(endpoint.home.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.socket = socket; self.queue = queue; self.changed = changed; isSignals = own >= 0
        folder = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        folder.setCancelHandler { close(fd) }
        folder.setEventHandler { [weak self] in self?.folderChanged() }
        folder.resume()
    }
    deinit { cancel() }
    package func cancel() {
        lock.withLock { changed = nil; folder.cancel(); helper?.cancel(); helper = nil }
    }

    private func folderChanged() {
        lock.withLock {
            if !folder.data.isDisjoint(with: [.delete, .rename]) { gone = true }
            soon()
        }
    }
    /// One write makes several events. They count as one.
    private func soon() {
        guard changed != nil, !waiting else { return }
        waiting = true
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.waiting = false; self.changed?() }
        }
    }
    /// The process behind the socket is looked up off the main thread, because a stuck helper would hold the call.
    package func followHelper() async {
        guard lock.withLock({ changed != nil && helper == nil }) else { return }; let path = socket
        guard let pid = try? await Transport.offMain({ Transport.pid(of: path) }) else { return }
        lock.withLock {
            guard changed != nil, helper == nil else { return }
            let p = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            p.setEventHandler { [weak self] in self?.exited() }
            p.resume(); helper = p
        }
    }
    private func exited() { lock.withLock { helper?.cancel(); helper = nil; soon() } }
}
