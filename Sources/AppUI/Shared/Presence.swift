import AppKit

/// Whether somebody is at this Mac. A window that is left open asks less often while nobody is, and at once when somebody is back.
@MainActor final class Presence {
    /// Without a key press or a movement for `away`, nobody is taken to be here. After `long` they are taken to be gone for longer.
    static let away: TimeInterval = 120, long: TimeInterval = 600
    /// No page waits longer than this because nobody is here.
    static let page: TimeInterval = 60
    /// Keys pressed in other apps are not told to this one, so a longer wait looks this often whether somebody is back.
    static let glance: TimeInterval = 20
    /// Seconds since the last input. nil when macOS does not say, and then somebody is here.
    var idle: @MainActor () -> TimeInterval? = {
        guard Presence.hasScreen, let any = CGEventType(rawValue: ~0) else { return nil }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
    /// Without a sign-in on the screen, as over the network, there is no input to ask about. It does not change while the app runs.
    private static let hasScreen = CGSessionCopyCurrentDictionary() != nil
    var sleep: @Sendable (_ seconds: TimeInterval, _ tolerance: TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0), tolerance: .seconds($1)) }
    /// A copy, an update or the like is on its way, by the newest picture. It is followed as ever, whoever is here. The pages go on when it begins.
    var isUnderWay = false { didSet { if isUnderWay, !oldValue { for (id, w) in waits where id != Self.picture { w.cancel() } } } }
    /// Input is only listened for while a wait depends on it.
    private(set) var isListening = false
    /// The wait of the live picture, which a change in the helper ends too. The pages wait on.
    static let picture = UUID()
    /// Goes up with every reading of the live picture. The live figures drawn over it rest until then and are read with it, so that neither is older than the other.
    private(set) var round = 0
    private var live: Set<UUID> = []
    private var waits: [UUID: Task<Void, Never>] = [:], monitors: [Any] = [], observers: [NSObjectProtocol] = []

    /// Nobody is here, and nothing goes on that is watched without a hand on the mouse.
    var isAway: Bool { !isUnderWay && (idle() ?? 0) >= Self.away }
    /// From one reading of the live picture to the next. nil: as often as ever. With a slow answer the longer one still stays under the 75 s after which the menu bar calls a picture old.
    var wait: TimeInterval? { isAway ? (idle() ?? 0) < Self.long ? 20 : 45 : nil }

    /// The pause of a page between two reads: `seconds`, and up to a minute while nobody is here and nothing of what it shows is under way.
    func pause(_ seconds: TimeInterval, unless isBusy: () -> Bool = { false }) async {
        await sleep(seconds, 0)
        if seconds < Self.page, isAway, !isBusy(), !Task.isCancelled { await rest(Self.page - seconds) }
    }
    /// Ends when the time is up, when somebody is back, or when the task that waits is cancelled.
    func rest(_ seconds: TimeInterval, as id: UUID = UUID()) async {
        let wait = Task { [sleep] in
            guard id == Self.picture else { return await sleep(seconds, 1) }      // the pages go on with the picture
            var left = seconds
            while left > 0, !Task.isCancelled {
                let s = min(left, Self.glance); await sleep(s, 1); left -= s
                if !isAway { return }
            }
        }
        waits[id] = wait; listen()
        await withTaskCancellationHandler { await wait.value } onCancel: { wait.cancel() }
        waits[id] = nil; if waits.isEmpty { deafen() }
    }
    /// The rest of live figures that were asked for in `round`. False: nobody has to rest, because somebody is here or a newer picture came meanwhile.
    func restWithPicture(since old: Int) async -> Bool {
        guard isAway, old == round else { return false }
        let id = UUID(); live.insert(id); await rest(Self.page, as: id); live.remove(id); return true
    }
    func next() { round += 1; for id in live { waits[id]?.cancel() } }
    func changed() { waits[Self.picture]?.cancel() }
    /// Everything that waited longer goes on now.
    func back() { deafen(); for w in waits.values { w.cancel() } }

    /// macOS tells of movements and clicks in every app without a permission. Keys only in this app: typing elsewhere is seen at the next glance.
    private func listen() {
        guard !isListening else { return }
        isListening = true
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in MainActor.assumeIsolated { self?.back() } }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves.union([.keyDown, .flagsChanged, .mouseEntered]), handler: { [weak self] e in MainActor.assumeIsolated { self?.back() }; return e }) { monitors.append(m) }
        let all = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(all.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { guard let self, !self.isAway else { return }; self.back() } })
        }
    }
    private func deafen() {
        guard isListening else { return }
        isListening = false
        for m in monitors { NSEvent.removeMonitor(m) }; monitors = []
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }; observers = []
    }
}
