import Foundation
import HelperCore

/// What macOS leaves to the person, and to nobody else.
@MainActor enum LeftToPerson {
    static func wantsAlerts(_ s: SettingsStore) -> Bool { s.field("notify.on")?.value?.bool == true }
    static func isNeeded(_ s: SettingsStore) -> Bool { s.system.helperBlocked || wantsAlerts(s) && [.notAsked, .off].contains(s.system.alerts) }
}
/// What the window does by itself, and what its main button does. The window only draws it.
extension SetupGuide {
    /// Nothing can be asked before the helper may run.
    func isHeld(_ s: SettingsStore) -> Bool { s.isDown && s.system.helperBlocked && !canGoOn }
    /// When the window opens, and when the helper answers for the first time.
    func load(_ s: SettingsStore, now: Date = Date()) async {
        guard !loadingChoices else { return }
        loadingChoices = true; defer { loadingChoices = false }
        s.window = window; await s.loadChoices(); begin(s); plan(s); follow(s); await s.model.refresh(); plan(s)
        // An agent has just finished, and macOS leaves something to the person.
        if let at = s.report?.progress?.finishedAt, abs(at.timeIntervalSince(now)) < 600, LeftToPerson.isNeeded(s) { go(.agent) }
    }
    /// Always refresh on return. An edit revision alone misses progress, drives and expired requests.
    func live(_ s: SettingsStore, visit id: UUID, pause: @MainActor () async -> Void = {
        try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(400))
    }) async {
        guard !s.model.isPreview, visit == id, !Task.isCancelled else { return }
        // If another visit is still loading, take a fresh reading after it finishes.
        await s.inTurn("setup/visit") {
            guard visit == id, !Task.isCancelled else { return }
            await load(s)
        }
        var looks = 0
        while visit == id, !Task.isCancelled {
            await pause()
            guard visit == id, !Task.isCancelled else { return }
            looks += 1; await look(s, others: looks % 5 == 0)
        }
    }

    /// The opening read or the page signal already asks immediately. Keep following the agent independently
    /// of the slower checks on other Macs.
    func liveAgent(_ s: SettingsStore, visit id: UUID, pause: @MainActor () async -> Void = {
        try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(200))
    }) async {
        guard !s.model.isPreview else { return }
        while visit == id, page == .agent, !Task.isCancelled {
            await pause()
            guard visit == id, page == .agent, !Task.isCancelled else { return }
            await s.loadReport()
        }
    }

    /// One look. `others`: also at the Macs whose switch was still off.
    func look(_ s: SettingsStore, others: Bool, now: Date = Date()) async {
        if s.isDown || LeftToPerson.isNeeded(s) { Task { await s.system.load() } }      // macOS may take long, and the page goes on
        // Until the helper has answered, the first reading is asked again on these ticks, further apart each time: a reply that failed, and one that was
        // cancelled without a word (the mini, 30 December 2026, stood at "Checking…" for good). An incompatible helper leaves the manual retry.
        if !canGoOn, !s.isDown, !s.isOlder {
            let since = firstReadSince ?? now; firstReadSince = since
            if !isWaitingLong, now.timeIntervalSince(since) >= Self.longWait { isWaitingLong = true }
            if !loadingChoices, now >= nextFirstRead {
                firstReads += 1; nextFirstRead = now.addingTimeInterval(Self.firstReadPause(after: firstReads))
                await load(s)
                return
            }
        }
        if others {
            let before = visit
            await lookAgain(s)
            guard visit == before, !Task.isCancelled else { return }
        }
        if canGoOn, page != .agent, !isSaving { await s.loadReport(); plan(s); follow(s); lookForDrive(s) }
    }

    /// What the main button does now.
    enum Move: Equatable {
        case install(then: Page), next(Page)
        /// The agent's run left something undone: the agent's part is tried again.
        case retry
        case finish
        /// The end, with something left to say. `again`: a choice is still not saved.
        case close(again: Bool)
        /// An agent is at work, or asks something above.
        case wait
    }
    func move(_ s: SettingsStore) -> Move {
        if page == .done { return .close(again: !failed.isEmpty || endFailure != nil) }
        if let n = next { return page == .ask(.macs) && others.now == nil && !toInstall(s).isEmpty ? .install(then: n) : .next(n) }
        switch page { case .agent: break; case .side, .far: return .wait; default: return .finish }
        guard s.report?.waiting == nil else { return .wait }
        let p = s.report?.progress
        if p?.failed?.isEmpty == false { return .retry }
        return endsWithAgent || p.map { $0.finishedAt != nil || $0.stoppedAt != nil } == true ? .finish : .wait
    }
}
