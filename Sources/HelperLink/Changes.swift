import Foundation

private struct FeedKey: Hashable, Sendable {
    let name: String, type: ObjectIdentifier
    init<T>(_ query: Query<T>) { name = query.key; type = ObjectIdentifier(T.self) }
}

/// Termination can race both registration and the arrival of an answer on the actor.
private final class Ticket: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    var stopped: Bool { lock.withLock { ended } }
    func stop() { lock.withLock { ended = true } }
}

/// Only the hub touches these. The key includes T, as two readers can ask for different parts of the same answer.
private class Entry {
    let pace: Pace
    var generation = UUID(), timer: Task<Void, Never>?, alarm = UUID(), reading: Task<Void, Never>?
    var pending = false, count = 0
    let wake: (isolated ChangeHub) -> Void
    init(_ pace: Pace, wake: @escaping (isolated ChangeHub) -> Void) { self.pace = pace; self.wake = wake }
    deinit { timer?.cancel(); reading?.cancel() }
}
private final class Feed<T: Decodable & Sendable>: Entry {
    struct Listener {
        let ticket: Ticket, continuation: AsyncThrowingStream<Reply<T>, Error>.Continuation
        var since: Revision?
    }
    var listeners: [ObjectIdentifier: Listener] = [:] { didSet { count = listeners.count } }
    var latest: Reply<T>?, base: Revision?, missingIcons = 0
    init(_ query: Query<T>) { super.init(query.pace) { hub in hub.wake(query) } }
}

package actor ChangeHub {
    nonisolated let session: LinkSession
    private let now: @Sendable () -> TimeInterval, sleep: @Sendable (TimeInterval) async throws -> Void
    private var feeds: [FeedKey: Entry] = [:]
    package private(set) var watch: SignalWatch?
    private var watchID = UUID()
    private let queue = DispatchQueue(label: "HelperLink.signals")
    private var cached: (value: Capabilities, until: TimeInterval)?, version = 0
    package private(set) var readsBegun = 0, mostUnderWay = 0, picturesGiven = 0, replaced = 0
    package var subscribers: Int { feeds.values.reduce(0) { $0 + $1.count } }
    package var watching: Bool { watch != nil }

    init(_ session: LinkSession, now: @escaping @Sendable () -> TimeInterval, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        self.session = session; self.now = now; self.sleep = sleep
    }
    func forget() { cached = nil; version &+= 1 }
    func capabilities() async throws -> Capabilities {
        if let cached, now() < cached.until { return cached.value }
        let start = version
        do {
            let value = try await session.features()
            if start == version { cached = (value, now() + 60) }
            return value
        } catch { forget(); throw error }
    }

    nonisolated func stream<T>(_ query: Query<T>, since: Revision?) -> AsyncThrowingStream<Reply<T>, Error> {
        let (stream, output) = AsyncThrowingStream<Reply<T>, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let ticket = Ticket()
        output.onTermination = { [weak self] _ in
            ticket.stop()
            Task { await self?.leave(query, ticket) }
        }
        Task { await join(query, .init(ticket: ticket, continuation: output, since: since)) }
        // The consumer keeps even a temporary Client's hub alive. The continuation held by the hub points back only weakly.
        return AsyncThrowingStream(unfolding: { [self] in
            defer { withExtendedLifetime(self) {} }
            var iterator = stream.makeAsyncIterator()
            return try await iterator.next()
        })
    }

    private func join<T>(_ q: Query<T>, _ listener: Feed<T>.Listener) {
        guard !listener.ticket.stopped else { return }
        let key = FeedKey(q), feed = feeds[key] as? Feed<T> ?? Feed(q)
        prune(feed)
        let first = feed.listeners.isEmpty, id = ObjectIdentifier(listener.ticket)
        feeds[key] = feed; feed.listeners[id] = listener
        if first {
            feed.base = q.takesSince ? listener.since : nil
            if q.pace.watches { updateWatch() }
            if feed.reading == nil { begin(q, feed) }
        } else if let picture = feed.latest {
            give(picture, to: id, in: feed)
        } else if feed.base != listener.since {
            // A reader without this mark needs the whole picture even if the outstanding read says unchanged.
            feed.base = nil
            if feed.reading == nil { begin(q, feed) }
        }
    }
    private func leave<T>(_ q: Query<T>, _ ticket: Ticket) {
        let key = FeedKey(q)
        guard let feed = feeds[key] as? Feed<T>, feed.listeners[ObjectIdentifier(ticket)] != nil else { return }
        prune(feed)
        if feed.count == 0 {
            if feed.reading == nil { feeds[key] = nil }
            updateWatch()
        }
    }
    private func prune<T>(_ feed: Feed<T>) {
        guard feed.count > 0 else { return }
        for (id, listener) in feed.listeners where listener.ticket.stopped { feed.listeners[id] = nil }
        guard feed.count == 0 else { return }
        feed.generation = UUID(); feed.timer?.cancel(); feed.timer = nil; feed.reading?.cancel()
        feed.latest = nil; feed.base = nil; feed.pending = false; feed.missingIcons = 0
        // Keep the slot until the old exchange ends, even if cancellation cannot interrupt it.
    }

    private func updateWatch(signal: UUID? = nil) {
        guard signal == nil || signal == watchID else { return }
        let gone = watch?.isGone == true
        // Replacing a gone watch cancels its delayed signal. Give it here, once.
        defer {
            if gone || signal != nil {
                for entry in feeds.values where entry.count > 0 && entry.pace.watches { entry.wake(self) }
            }
        }
        let needed = feeds.values.contains { $0.count > 0 && $0.pace.watches }
        if let watch, needed, !gone, watch.isSignals || !FileManager.default.fileExists(atPath: session.endpoint.signal.deletingLastPathComponent().path) { return }
        watch?.cancel(); watch = nil; watchID = UUID()
        guard needed else { return }
        watch = SignalWatch(socket: session.endpoint.socket.path, queue: queue) { [weak self, watchID] in Task { await self?.updateWatch(signal: watchID) } }
    }
    package func signal() { updateWatch(signal: watchID) }
    fileprivate func wake<T>(_ q: Query<T>) {
        guard let feed = feeds[FeedKey(q)] as? Feed<T>, feed.count > 0 else { return }
        if feed.reading != nil { feed.pending = true } else { begin(q, feed) }
    }
    private func begin<T>(_ q: Query<T>, _ feed: Feed<T>) {
        guard feed.reading == nil, feed.listeners.values.contains(where: { !$0.ticket.stopped }) else { return }
        feed.timer?.cancel(); feed.timer = nil; feed.pending = false
        let generation = feed.generation, since = feed.base, started = now(), session = session, id = Client.newID()
        let after = feed.latest?.problem == nil ? feed.latest?.value.flatMap(q.cursor) : nil
        readsBegun += 1
        feed.reading = Task { [weak self] in
            let result: Result<Reply<T>, Problem>
            do {
                try Task.checkCancellation()
                result = .success(try await session.read(q, since: since, after: after, id: id))
            } catch { result = .failure(error as? Problem ?? .unreadable) }
            await self?.end(q, generation, started, id, result)
        }
        mostUnderWay = max(mostUnderWay, feeds.values.filter { $0.reading != nil }.count)
    }
    private func end<T>(_ q: Query<T>, _ generation: UUID, _ started: TimeInterval, _ id: String, _ result: Result<Reply<T>, Problem>) async {
        let key = FeedKey(q)
        guard let feed = feeds[key] as? Feed<T> else { return }
        if q.pace.watches {
            updateWatch()
            if case .success(let a) = result, a.problem == nil { await watch?.followHelper() }
        }
        feed.reading = nil; prune(feed)
        guard feed.count > 0 else { feeds[key] = nil; updateWatch(); return }
        guard generation == feed.generation else { begin(q, feed); return }
        var reply: Reply<T>
        switch result {
        case .success(let answer): reply = answer
        case .failure(let p): reply = Reply(Answer(req: id, outcome: .notDone), value: nil); reply.problem = p
        }
        feed.missingIcons = q.pace == .icon && reply.problem?.reason == .featureMissing ? feed.missingIcons + 1 : 0
        if let p = reply.problem {
            forget()
            guard p.temporary || (q.pace == .request && p.code == .unconfirmed) || (1...3).contains(feed.missingIcons) else { finish(feed, key, p); return }
            feed.base = nil
            if feed.latest?.problem == nil {
                reply.value = feed.latest?.value; reply.freshness = reply.value == nil ? .unknown : .lastKnown
                reply.revision = nil; reply.health = .unknown; reply.ageSeconds = nil
                publish(reply, feed)
            }
        } else {
            if reply.isUnchanged {
                if feed.base == nil { feed.pending = true }
            } else if q.pace == .live, let mac = feed.latest?.liveMac, mac != reply.liveMac {
                // The cursor belongs to the previous Mac. Ask in full on the next beat.
                feed.latest = nil; feed.base = nil
            } else if let value = reply.value {
                let previous = feed.latest
                let next = q.merge(previous?.problem == nil ? previous?.value : nil, value)
                reply.value = next; feed.base = reply.revision
                let same = previous.flatMap { old in old.value.map { v in
                    if let mark = reply.revision { return old.revision == mark }
                    return q.same(v, next)
                } } ?? false
                if !same || previous?.problem != nil { publish(reply, feed) }
                if let state = next as? RequestState, state.state != .unknown { finish(feed, key, nil); return }
            }
            if feed.pending { begin(q, feed); return }
        }
        guard var delay = delay(q.pace, started, reply.problem) else { return }
        // A signal came while this read was failing: most likely the helper is just starting.
        if reply.problem != nil, feed.pending { delay = min(3, delay) }
        let alarm = UUID(), sleep = sleep; feed.alarm = alarm
        feed.timer = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            if !Task.isCancelled { await self?.ring(q, alarm) }
        }
    }
    private func ring<T>(_ q: Query<T>, _ alarm: UUID) {
        guard let feed = feeds[FeedKey(q)] as? Feed<T>, feed.timer != nil, feed.alarm == alarm else { return }
        begin(q, feed)
    }
    private func delay(_ pace: Pace, _ started: TimeInterval, _ problem: Problem?) -> TimeInterval? {
        let seconds: TimeInterval
        switch pace {
        case .viewer: seconds = 3
        case .background, .icon:
            if problem?.reason == .featureMissing { return 3 }
            if let watch, watch.isSignals && watch.follows && problem == nil { return nil }
            seconds = 20
        case .summary: seconds = watch?.isSignals == true ? 15 : 20
        case .series: seconds = 60
        case .live:
            if let problem { seconds = Double(min(5, max(1, problem.retryAfter ?? 4))) }
            else { seconds = max(0.25, 0.5 - (now() - started)) }
        case .request: seconds = 2
        }
        return problem?.reason == .helperMissing ? max(3, seconds) : seconds
    }
    private func give<T>(_ reply: Reply<T>, to id: ObjectIdentifier, in feed: Feed<T>) {
        guard let listener = feed.listeners[id], !listener.ticket.stopped else { return }
        if let mark = listener.since, reply.problem == nil, reply.revision == mark { return }
        feed.listeners[id]?.since = nil
        switch listener.continuation.yield(reply) {
        case .terminated: return
        case .dropped: replaced += 1
        default: break
        }
        picturesGiven += 1
    }
    private func publish<T>(_ reply: Reply<T>, _ feed: Feed<T>) {
        feed.latest = reply
        for id in feed.listeners.keys { give(reply, to: id, in: feed) }
    }
    private func finish<T>(_ feed: Feed<T>, _ key: FeedKey, _ problem: Problem?) {
        feeds[key] = nil
        for listener in feed.listeners.values { listener.continuation.finish(throwing: problem) }
        updateWatch()
    }
}

private extension Problem {
    var temporary: Bool {
        if reason == .unreadable || reason == .featureMissing || [.usage, .ownerOnly, .notYours].contains(code) { return false }
        return [.helperMissing, .replyLost, .shellBlocked].contains(reason) || code == .peerDown || code == .stale || retry == .safe
    }
}
