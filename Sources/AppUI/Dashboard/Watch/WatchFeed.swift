import Foundation
import HelperCore

/// The readings of every Mac, from the helper of this one. One question for each Mac is always on its way, and is answered when something is new.
@MainActor final class WatchFeed: WatchFeeding {
    private weak var model: AppModel?
    private var jobs: [String: (ask: WatchAsk, task: Task<Void, Never>, sent: Bool)] = [:]
    private var receive: (@MainActor (LiveWindow) -> Void)?
    var hasSensors = true
    init(_ m: AppModel) { model = m }

    func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) {
        guard let model else { return stop() }
        receive = take
        // An unrelated Mac leaving must not tear down healthy viewers or lose their marks.
        for (id, job) in jobs where !macs.contains(where: { $0.id == id && $0.isMe == (job.ask.mac == nil) }) {
            stop(id)
        }
        for m in macs where jobs[m.id] == nil {
            let ask = WatchAsk(mac: m.isMe ? nil : m.id)
            let task = Task { [weak self, weak model] in
                guard !Task.isCancelled, let model else { return }
                self?.jobs[m.id]?.sent = true
                await Self.follow(m, ask, model, { self?.hasSensors ?? false }, { self?.receive?($0) })
            }
            jobs[m.id] = (ask, task, false)
        }
    }
    /// The helper hears at once that nobody looks any more. If that word is lost, its feed ends by itself.
    func stop() {
        receive = nil
        for id in jobs.keys { stop(id) }
    }
    private func stop(_ id: String) {
        guard let job = jobs.removeValue(forKey: id) else { return }
        job.task.cancel()
        guard job.sent, let model else { return }
        let ask = job.ask
        Task { await model.watchEnds(ask) }
    }
    func viewer(_ id: String) -> String? { jobs[id]?.ask.viewer }

    private static func retry(_ seconds: Int?) -> Double { Double(min(5, max(1, seconds ?? 3))) }

    static func delay(after part: LiveWindow) -> Double {
        guard part.stale, let seconds = part.retryAfter, seconds > 0 else { return 0 }
        return retry(seconds)
    }

    /// Keep one cursor for the next request. Forward a reset just once, even
    /// when replacing the graph leaves the same points or no points at all.
    static func merge(_ part: LiveWindow, into all: inout LiveWindow, isOlder: Bool) -> LiveWindow? {
        let was = all
        all.merge(part)
        if isOlder { all.noWatch = true }
        all.retryAfter = nil   // A countdown alone changes nothing on the page.
        if part.reset == true {
            var replacement = all
            replacement.reset = true
            return replacement
        }
        return all == was ? nil : all
    }

    private static func follow(_ m: WatchMac, _ ask: WatchAsk, _ model: AppModel, _ hasSensors: @MainActor () -> Bool, _ take: @MainActor (LiveWindow) -> Void) async {
        var all = LiveWindow(mac: m.id), isOlder = false
        while !Task.isCancelled {
            let began = ContinuousClock.now; var pause = 0.0
            do {
                // The helper on this Mac can be an older one while an update goes in. Then the ordinary readings are shown.
                let part = isOlder ? try await model.live(m.id, local: m.isMe, after: all.cursor) : try await model.watch(m.id, ask.args(all.cursor == nil ? nil : all, sensors: hasSensors()))
                guard !Task.isCancelled else { return }
                // A disconnected peer can answer at once with a stale window and a retry hint.
                pause = delay(after: part)
                if let update = merge(part, into: &all, isOlder: isOlder) { take(update) }
            } catch {
                guard !Task.isCancelled else { return }
                let f = error as? Failure
                if f?.code == .usage, !isOlder { isOlder = true; continue }
                if !all.stale { all.stale = true; take(all) }
                pause = retry(f?.retryAfter)
            }
            do { try await Task.sleep(until: max(began + .milliseconds(500), .now + .seconds(pause)), tolerance: .milliseconds(100), clock: .continuous) } catch { return }
        }
    }
}
