import AppKit
import HelperCore
import Observation

/// Only the helper contacts a maker. Opening a menu or the Providers page asks for the visible pages.
@MainActor @Observable final class StatusPages {
    static let shared = StatusPages()
    private(set) var said: [String: ProviderStatus] = [:]
    private var pending: [String: (task: Task<ProviderStatus?, Never>, waiters: Int)] = [:]
    private var generation = 0
    private let clock: () -> Date
    init(clock: @escaping () -> Date = { Date() }) { self.clock = clock }

    func stop() {
        generation &+= 1
        for read in pending.values { read.task.cancel() }
        pending.removeAll()
        said.removeAll()
    }

    private struct Reply: Decodable, Sendable { let providers: [ProviderStatus] }
    func look(_ ids: [String], _ m: AppModel) async {
        guard !Task.isCancelled else { return }
        if m.pretends("provider-status") { for id in ids { said[id] = Self.madeUp(id) }; return }
        // A typed read does not schedule a fleet refresh after each answer.
        await look(ids) { id in
            let reply = try? await m.typed(Reply.self, "provider-status", ["provider": .string(id), "look": true], timeout: AppModel.patience("provider-status"))
            guard let rows = reply?.providers, rows.count == 1 else { return nil }
            return rows.first
        }
    }

    typealias Fetch = @MainActor @Sendable (String) async -> ProviderStatus?
    func look(_ ids: [String], fetch: @escaping Fetch) async {
        let turn = generation
        var reads: [[ProviderPage]] = []
        for id in ids {
            guard let p = ProviderPage.byID[id], p.isRead else { continue }
            if let i = reads.firstIndex(where: { $0.first?.page == p.page }) {
                if !reads[i].contains(p) { reads[i].append(p) }
            } else { reads.append([p]) }
        }
        guard !reads.isEmpty else { return }
        if reads.count == 1 { await read(reads[0], turn, fetch); return }

        // Publish each answer as it arrives, with at most two pages in flight.
        await withTaskGroup(of: Void.self) { group in
            for (index, aliases) in reads.enumerated() {
                if index >= 2 { await group.next() }
                guard !Task.isCancelled, generation == turn else { break }
                group.addTask { await self.read(aliases, turn, fetch) }
            }
        }
    }

    /// A menu opened during a card read needs to wait for its own answer, even for a shared page.
    private func read(_ aliases: [ProviderPage], _ turn: Int, _ fetch: @escaping Fetch) async {
        guard let p = aliases.first, turn == generation, !Task.isCancelled else { return }
        let task = pending[p.page]?.task ?? Task { () -> ProviderStatus? in
            guard !Task.isCancelled, let s = await fetch(p.id), s.id == p.id, s.page == p.page else { return nil }
            return s
        }
        pending[p.page] = (task, (pending[p.page]?.waiters ?? 0) + 1)
        let answer = await task.value
        guard turn == generation, let read = pending[p.page] else { return }
        if read.waiters == 1 { pending[p.page] = nil } else { pending[p.page]?.waiters -= 1 }
        guard !Task.isCancelled else { return }
        if answer?.why == "off" { stop(); return }
        let now = clock()
        for alias in aliases {
            var s = answer ?? ProviderStatus(alias)
            s.id = alias.id; s.note = alias.note
            said[alias.id] = Self.current(s, at: now) ? s : nil
        }
    }

    private static func current(_ s: ProviderStatus, at now: Date) -> Bool {
        guard let at = s.at else { return s.state == .unknown }
        return (0..<ProviderStatus.holds).contains(now.timeIntervalSince(at))
    }
    func expire() {
        let now = clock()
        for (id, s) in said where !Self.current(s, at: now) { said[id] = nil }
    }
    func nextExpiry(_ ids: [String]) -> Date? {
        ids.compactMap { said[$0]?.at }.min()?.addingTimeInterval(ProviderStatus.holds)
    }

    /// Small and quiet: working, an incident in the maker's own words, or not known. nil: this one cannot be read, or reading is off.
    func note(_ id: String, enabled: Bool = true) -> String? {
        guard let p = ProviderPage.byID[id] else { return nil }
        if p.note == "part" { return say("Status.part") }
        guard enabled, p.isRead else { return nil }
        guard let s = said[id], Self.current(s, at: clock()) else { return pending[p.page] != nil ? say("Status.checking") : nil }
        switch s.state {
        case .working: return say("Status.working")
        case .incident: return s.title.map { say("Status.incident.named", HelperCore.Text.safe($0, max: 80)) } ?? say("Status.incident")
        case .unknown: return s.why == "off" ? nil : say("Status.unknown")
        }
    }
    /// The address is ours, never one that came with an answer.
    static func open(_ id: String) { if let p = ProviderPage.byID[id] { NSWorkspace.shared.open(p.link) } }
    private static func madeUp(_ id: String) -> ProviderStatus? { ProviderPage.byID[id].map { var s = ProviderStatus($0); s.at = Date(); s.state = id == "codex" ? .incident : id == "claude" ? .working : .unknown; s.title = id == "codex" ? "Slower answers in Codex" : nil; return s } }
}
